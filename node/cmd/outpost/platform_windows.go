package main

import (
	"context"
	"errors"
	"io"
	"os"
	"os/signal"
	"path/filepath"
	"syscall"
	"time"

	"golang.org/x/sys/windows/registry"
	"golang.org/x/sys/windows/svc"
	"golang.org/x/sys/windows/svc/mgr"
)

const exeSuffix = ".exe"

// serviceName names the Windows service. It must match $Service in
// install.ps1.
const serviceName = "Outpost"

// settingsKey is where install.ps1 keeps the node's settings, under
// HKEY_LOCAL_MACHINE: only administrators can change what is there. The
// values carry the same names as the environment variables.
const settingsKey = `SOFTWARE\Outpost`

func defaultDataDir() string {
	root := os.Getenv("ProgramData")
	if root == "" {
		root = `C:\ProgramData`
	}
	return filepath.Join(root, "Outpost")
}

// defaultBinDir is the folder this program is in: the installer puts the
// library and map tools next to it.
func defaultBinDir() string {
	exe, err := os.Executable()
	if err != nil {
		return "."
	}
	return filepath.Dir(exe)
}

func machineSetting(key string) string {
	// Always the 64-bit side of the registry, where the installer writes.
	k, err := registry.OpenKey(registry.LOCAL_MACHINE, settingsKey, registry.QUERY_VALUE|registry.WOW64_64KEY)
	if err != nil {
		return ""
	}
	defer k.Close()
	v, _, err := k.GetStringValue(key)
	if err != nil {
		return ""
	}
	return v
}

// adminCommand is the line that runs an outpost command as an administrator.
// It names the program in full; nothing is added to the PATH on Windows.
func adminCommand(sub string) string {
	exe, err := os.Executable()
	if err != nil {
		exe = `C:\Program Files\Outpost\bin\outpost.exe`
	}
	return `& "` + exe + `" ` + sub + "   (in a PowerShell window opened with \"Run as administrator\")"
}

const elevateHint = `use a PowerShell window opened with "Run as administrator"`

// runNode runs fn until it returns or the system asks the node to stop.
// Started by Windows as a service, it answers the service manager and logs
// to a file in the data directory; started by hand it behaves as on any
// other system and logs to the terminal.
func runNode(dataDir string, fn func(ctx context.Context, logw io.Writer) int) int {
	if is, err := svc.IsWindowsService(); err != nil || !is {
		ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
		defer stop()
		return fn(ctx, os.Stderr)
	}
	logw := io.Discard
	if f := openLog(dataDir); f != nil {
		defer f.Close()
		logw = f
	}
	code := 0
	h := &service{run: func(ctx context.Context) int { return fn(ctx, logw) }, code: &code}
	if err := svc.Run(serviceName, h); err != nil {
		return 1
	}
	return code
}

// logLimit is the size at which the service's log is set aside for a new
// one. One older log is kept.
const logLimit = 8 << 20

// openLog opens the service's log, outpost.log in the data directory. A
// service has no terminal and Windows keeps no journal for it.
func openLog(dataDir string) *os.File {
	if err := os.MkdirAll(dataDir, 0o750); err != nil {
		return nil
	}
	p := filepath.Join(dataDir, "outpost.log")
	if st, err := os.Stat(p); err == nil && st.Size() > logLimit {
		os.Remove(p + ".1")
		os.Rename(p, p+".1")
	}
	f, err := os.OpenFile(p, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o640)
	if err != nil {
		return nil
	}
	return f
}

// service lets the Windows service manager start and stop the node.
type service struct {
	run  func(ctx context.Context) int
	code *int
}

// stopPatience is how long the node is given to finish what it is writing
// once Windows asks it to stop.
const stopPatience = 15 * time.Second

func (s *service) Execute(_ []string, requests <-chan svc.ChangeRequest, status chan<- svc.Status) (bool, uint32) {
	status <- svc.Status{State: svc.StartPending}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	done := make(chan int, 1)
	go func() { done <- s.run(ctx) }()
	status <- svc.Status{State: svc.Running, Accepts: svc.AcceptStop | svc.AcceptShutdown}
	for {
		select {
		case code := <-done:
			// The node stopped by itself, which it only does when it cannot
			// run (a port taken, a folder it may not write). Saying so lets
			// Windows start it again, as the installer asks it to.
			*s.code = code
			if code == 0 {
				return false, 0
			}
			return true, uint32(code)
		case r := <-requests:
			switch r.Cmd {
			case svc.Interrogate:
				status <- r.CurrentStatus
			case svc.Stop, svc.Shutdown:
				status <- svc.Status{State: svc.StopPending, WaitHint: uint32(stopPatience / time.Millisecond)}
				cancel()
				select {
				case <-done:
				case <-time.After(stopPatience):
				}
				return false, 0
			}
		}
	}
}

// systemService reports how to stop and start the installed service, when
// this command runs as an administrator on a machine where that service is
// running. Both are nil otherwise: there is then nothing to pause.
func systemService() (stop func() error, start func()) {
	m, err := mgr.Connect() // refused to anyone but an administrator
	if err != nil {
		return nil, nil
	}
	s, err := m.OpenService(serviceName)
	if err != nil {
		m.Disconnect()
		return nil, nil
	}
	release := func() {
		s.Close()
		m.Disconnect()
	}
	st, err := s.Query()
	if err != nil || st.State == svc.Stopped {
		release()
		return nil, nil
	}
	stop = func() error {
		if _, err := s.Control(svc.Stop); err != nil {
			// Still starting or already stopping: wait for it all the same.
			if st, qerr := s.Query(); qerr != nil || (st.State != svc.StopPending && st.State != svc.StartPending) {
				return err
			}
		}
		for i := 0; i < 120; i++ {
			st, err := s.Query()
			if err != nil {
				return err
			}
			if st.State == svc.Stopped {
				return nil
			}
			if st.State == svc.Running && i > 0 && i%20 == 0 {
				s.Control(svc.Stop) // it was still starting when first asked
			}
			time.Sleep(250 * time.Millisecond)
		}
		return errors.New("Windows did not stop the service")
	}
	return stop, func() {
		s.Start()
		release()
	}
}

// keepOwner has nothing to do on Windows: a file made in the data directory
// takes that folder's access list, which already lets the service use it.
func keepOwner(dataDir string, files ...string) {}
