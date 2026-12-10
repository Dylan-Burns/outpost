//go:build !windows

package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"os/signal"
	"runtime"
	"syscall"
	"time"
)

// What differs between Linux and macOS on one side and Windows on the other
// is kept in this file and in platform_windows.go.

const exeSuffix = ""

func defaultDataDir() string { return "/var/lib/outpost" }
func defaultBinDir() string  { return "/opt/outpost/bin" }

// machineSetting has nothing to add here: the installer's settings file is
// read into the environment by the service and by the outpost command.
func machineSetting(key string) string { return "" }

// launchdLabel names the macOS job. It must match LABEL in install.sh.
const launchdLabel = "org.outpost-offline.node"

// cliPath is the command the installer puts in a folder only root can change
// (CLI_DIR in install.sh). Messages name it in full: a short "outpost" is
// looked up along the PATH, and on some machines the folders early in the
// PATH can be written without a password.
const cliPath = "/opt/outpost/cli/outpost"

// adminCommand is the line that runs an outpost command as an administrator.
func adminCommand(sub string) string { return "sudo " + cliPath + " " + sub }

const elevateHint = "try with sudo"

// runNode runs fn until it returns or the system asks the node to stop.
func runNode(dataDir string, fn func(ctx context.Context, logw io.Writer) int) int {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	return fn(ctx, os.Stderr)
}

// systemService reports how to stop and start the installed service, when
// this command runs as root on a machine where that service is running.
// Both are nil otherwise: there is then nothing to pause.
func systemService() (stop func() error, start func()) {
	if os.Geteuid() != 0 {
		return nil, nil
	}
	switch runtime.GOOS {
	case "linux":
		if exec.Command("systemctl", "is-active", "--quiet", "outpost").Run() != nil {
			return nil, nil
		}
		stop = func() error {
			if out, err := exec.Command("systemctl", "stop", "outpost").CombinedOutput(); err != nil {
				return fmt.Errorf("%v %s", err, out)
			}
			return nil
		}
		return stop, func() { exec.Command("systemctl", "start", "outpost").Run() }
	case "darwin":
		target := "system/" + launchdLabel
		loaded := func() bool { return exec.Command("launchctl", "print", target).Run() == nil }
		if !loaded() {
			return nil, nil
		}
		stop = func() error {
			exec.Command("launchctl", "bootout", target).Run()
			// launchd lets go of the job a moment after it is told to.
			for i := 0; i < 40 && loaded(); i++ {
				time.Sleep(250 * time.Millisecond)
			}
			if loaded() {
				return errors.New("launchd did not stop the job")
			}
			return nil
		}
		return stop, func() {
			exec.Command("launchctl", "bootstrap", "system", "/Library/LaunchDaemons/"+launchdLabel+".plist").Run()
		}
	}
	return nil, nil
}

// keepOwner hands files that root just wrote in the data directory back to
// the service account that owns it.
func keepOwner(dataDir string, files ...string) {
	info, err := os.Stat(dataDir)
	if err != nil || os.Geteuid() != 0 {
		return
	}
	if sys, ok := info.Sys().(*syscall.Stat_t); ok {
		for _, f := range files {
			os.Chown(f, int(sys.Uid), int(sys.Gid))
		}
	}
}
