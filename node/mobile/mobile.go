// Package mobile is the Outpost node as a library, for the Apple app. It is
// built with gomobile into OutpostCore.xcframework. The app starts the node
// with Start and hands it a Host: the few things only the app can do on an
// iPhone, where no other program may be started (the library engine, the
// PDF reader, the model runner). Everything else is the node's own code.
//
// Only types gomobile can carry cross this boundary: strings, numbers,
// booleans, byte slices, and interfaces.
package mobile

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/Dylan-Burns/outpost/node/internal/auth"
	"github.com/Dylan-Burns/outpost/node/internal/catalog"
	"github.com/Dylan-Burns/outpost/node/internal/fsutil"
	"github.com/Dylan-Burns/outpost/node/internal/jobs"
	"github.com/Dylan-Burns/outpost/node/internal/kiwix"
	"github.com/Dylan-Burns/outpost/node/internal/localai"
	"github.com/Dylan-Burns/outpost/node/internal/release"
	"github.com/Dylan-Burns/outpost/node/internal/server"
	"github.com/Dylan-Burns/outpost/node/internal/sshsig"
	"github.com/Dylan-Burns/outpost/node/internal/state"
	"github.com/Dylan-Burns/outpost/node/internal/sysinfo"
)

// Config is what the app tells the node when it starts it.
type Config struct {
	DataDir    string // the node's folder, inside the app's container
	Version    string // the app's version
	Site       string // the Outpost website; "" for https://projectoutpost.org
	MemBytes   int64  // the memory the app may use; 0 to measure the device's
	DeviceName string // e.g. "Dylan's iPhone"; the node's name on first start
	DeviceKind string // "iPhone", "iPad" or "Mac"
	HasLLM     bool   // whether models can run here (false in the simulator)
	LLMName    string // what runs them, e.g. "llama.cpp b13146"
	// TestKey, set only by the app's end-to-end tests, is the public key of
	// a test catalog served on 127.0.0.1 at Site. The node then takes its
	// catalog from there instead of the one built in, and accepts plain
	// http on 127.0.0.1. The app passes it only in debug builds.
	TestKey string
}

// Host is the app. One object implements all of it. Calls may come from
// any thread.
type Host interface {
	// LibrarySetBooks makes exactly these ZIM files (full paths, one per
	// line) the library, and returns the base names of those that would not
	// open, one per line.
	LibrarySetBooks(pathsByLine string) (string, error)
	// LibraryStart runs the library's web server on 127.0.0.1:port, serving
	// everything under root (a secret path: other apps on the device can
	// reach the port), and returns once it is listening.
	LibraryStart(port int, root string) error
	// LibraryStop stops it.
	LibraryStop()
	// PDFPages returns the text of each page of a PDF, as a JSON list.
	PDFPages(body []byte) (string, error)
	// LLMLoad loads a model file with a context of that many tokens.
	LLMLoad(path string, contextTokens int) error
	// LLMUnload frees the loaded model.
	LLMUnload()
	// LLMChat answers the messages (JSON) with the options (JSON), passing
	// each piece of text to sink until it returns false.
	LLMChat(messagesJSON, optionsJSON string, sink TokenSink) error
	// Transfer downloads url to partPath with the system's background
	// transfer service, which carries on while the device is locked, and
	// returns when the whole file is there. size is 0 when not known. A call
	// for a partPath already being transferred joins that transfer.
	Transfer(url, partPath string, size int64, sink ProgressSink) error
	// TransferCancel stops the transfer to partPath, if any, keeping what
	// arrived so that it can resume.
	TransferCancel(partPath string)
	// TransferHeld returns how many bytes of partPath the system holds for
	// it (a transfer under way, or kept to resume), 0 if none.
	TransferHeld(partPath string) int64
	// TransferDiscard stops the transfer to partPath and drops what it
	// holds: the file is no longer wanted.
	TransferDiscard(partPath string)
	// LLMInterrupt stops the answer being written at once, from any thread,
	// before the model is unloaded.
	LLMInterrupt()
	// FreeSpace returns the bytes free at path for downloads the person
	// asked for, as the system counts them (space it would free on request
	// included), or -1 if it cannot tell.
	FreeSpace(path string) int64
}

// ProgressSink receives how much of a transfer has arrived.
type ProgressSink interface {
	Progress(done, total int64)
}

// TokenSink receives an answer as it is written.
type TokenSink interface {
	// Token takes the next piece of text, and returns false to stop.
	Token(text string) bool
}

// Node is a running node.
type Node struct {
	cfg    Config
	host   Host
	logger *log.Logger
	logw   io.Closer

	srv *server.Server
	jm  *jobs.Manager
	kw  *kiwix.Manager
	ai  *localai.Engine

	ctx    context.Context // the node's whole life
	cancel context.CancelFunc
	wg     sync.WaitGroup // the node's own goroutines

	mu        sync.Mutex
	dashPort  int
	libPort   int
	kiwixPort int
	serving   bool
	stopServe context.CancelFunc
	served    chan struct{} // closed when ServeOn and the library have stopped
	stopped   bool
}

// Start starts a node on cfg.DataDir.
func Start(cfg *Config, host Host) (*Node, error) {
	if cfg == nil || host == nil {
		return nil, errors.New("outpost: Start needs a configuration and a host")
	}
	c := *cfg
	if c.DataDir == "" {
		return nil, errors.New("outpost: no data folder")
	}
	if c.Site == "" {
		c.Site = release.SiteURL
	}
	if c.Version == "" {
		c.Version = "dev"
	}
	dirs := map[string]string{
		"zim": filepath.Join(c.DataDir, "content", "zim"), "maps": filepath.Join(c.DataDir, "content", "maps"),
		"assets": filepath.Join(c.DataDir, "content", "map-assets"), "downloads": filepath.Join(c.DataDir, "downloads"),
		"kiwix": filepath.Join(c.DataDir, "kiwix"), "catalog": filepath.Join(c.DataDir, "catalog"),
		"models": filepath.Join(c.DataDir, "models"),
	}
	for k, d := range dirs {
		if k == "assets" {
			continue // created when the assets are installed
		}
		if err := os.MkdirAll(d, 0o755); err != nil {
			return nil, fmt.Errorf("outpost: cannot create %s: %w", d, err)
		}
	}
	logw, err := openLog(c.DataDir)
	if err != nil {
		return nil, err
	}
	logger := log.New(logw, "", log.LstdFlags)

	store, err := state.Open(filepath.Join(c.DataDir, "state.json"))
	if err != nil {
		logw.Close()
		return nil, fmt.Errorf("outpost: state: %w", err)
	}
	// On first start the node takes the device's name.
	store.Update(func(s *state.State) error {
		if !s.SetupComplete && s.Settings.NodeName == "Outpost" && c.DeviceName != "" {
			name := c.DeviceName
			if len(name) > 60 {
				name = name[:60]
			}
			s.Settings.NodeName = name
		}
		return nil
	})
	keyLine, embedded, embeddedSig := release.PublicKey, catalog.Embedded, catalog.EmbeddedSig
	dl := jobs.NewDownloader("Outpost/" + c.Version + " (" + c.DeviceKind + "; +" + c.Site + ")")
	useHost(dl, host)
	useHostSpace(host)
	catURL := strings.TrimRight(c.Site, "/") + "/catalog/v1/catalog.json"
	if c.TestKey != "" {
		// Test mode: the fixture's catalog, signed with the fixture's key.
		catalog.AllowLoopbackHTTP = true
		dl.AllowHTTP = true
		keyLine = c.TestKey
		ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
		embedded, err = dl.FetchSmall(ctx, catURL, 32<<20)
		if err == nil {
			embeddedSig, err = dl.FetchSmall(ctx, catURL+".sig", 64<<10)
		}
		cancel()
		kept := filepath.Join(dirs["catalog"], "test-catalog.json")
		if err == nil {
			// Kept, so the app can start again with the fixture gone.
			os.WriteFile(kept, embedded, 0o644)
			os.WriteFile(kept+".sig", embeddedSig, 0o644)
		} else if b, rerr := os.ReadFile(kept); rerr == nil {
			if sig, serr := os.ReadFile(kept + ".sig"); serr == nil {
				embedded, embeddedSig, err = b, sig, nil
			}
		}
		if err != nil {
			logw.Close()
			return nil, fmt.Errorf("outpost: the test catalog: %w", err)
		}
		logger.Printf("test mode: catalog and key from %s", c.Site)
	}
	key, err := sshsig.ParsePublicKey(keyLine)
	if err != nil {
		logw.Close()
		return nil, err
	}
	prov, err := catalog.NewProvider(key, embedded, embeddedSig, dirs["catalog"], catURL, dl.FetchSmall)
	if err != nil {
		logw.Close()
		return nil, err
	}

	sysinfo.Override = func(in *sysinfo.Info) {
		if c.MemBytes > 0 {
			in.MemBytes = uint64(c.MemBytes)
		}
		if c.DeviceName != "" {
			in.Hostname = c.DeviceName
		}
		if c.DeviceKind != "" {
			in.CPU = strings.TrimSpace(c.DeviceKind + " " + in.CPU)
		}
	}

	kiwixPort, err := freePort()
	if err != nil {
		logw.Close()
		return nil, err
	}
	root, err := newRoot()
	if err != nil {
		logw.Close()
		return nil, err
	}
	kw := &kiwix.Manager{ZimDir: dirs["zim"], Library: filepath.Join(dirs["kiwix"], "library.xml"), Port: kiwixPort,
		Logger: logger, Engine: hostLibrary{host, root}, Root: root}
	engine := &localai.Engine{Dir: dirs["models"], PartDir: dirs["downloads"], DL: dl, Catalog: prov.Current, Name: c.LLMName}
	if c.HasLLM {
		engine.Run = hostRunner{host}
	}
	jm := &jobs.Manager{
		Store: store, Catalog: prov.Current, DL: dl, Kiwix: kw, AI: engine, Logger: logger,
		Paths:   jobs.Paths{Zim: dirs["zim"], Maps: dirs["maps"], MapAssets: dirs["assets"], Downloads: dirs["downloads"]},
		Extract: cutMap(dl.Client),
	}
	owner, err := auth.NewToken()
	if err != nil {
		logw.Close()
		return nil, err
	}
	reader, err := auth.NewToken()
	if err != nil {
		logw.Close()
		return nil, err
	}
	srv := &server.Server{
		Version: c.Version, Store: store, Catalog: prov, Jobs: jm, Kiwix: kw, AI: engine, Logger: logger,
		DataDir: c.DataDir, MapsDir: dirs["maps"], AssetsDir: dirs["assets"],
		SiteURL:   strings.TrimRight(c.Site, "/"),
		SetupCode: func() string { return "" }, ClearSetupCode: func() {},
		OwnerToken: owner, ReaderToken: reader, DeviceKind: c.DeviceKind,
		PDFExtract: hostPDF(host),
	}

	n := &Node{cfg: c, host: host, logger: logger, logw: logw, srv: srv, jm: jm, kw: kw, ai: engine, kiwixPort: kiwixPort}
	n.ctx, n.cancel = context.WithCancel(context.Background())
	n.goRun(func() { jm.Run(n.ctx) })
	n.goRun(func() { srv.RunPDFIndex(n.ctx) })
	n.goRun(func() { catalogRefresher(n.ctx, store, prov, logger) })
	if err := n.listen(); err != nil {
		n.Stop()
		return nil, err
	}
	logger.Printf("Outpost %s on %s (%s): dashboard on %s, library on %s, data in %s",
		c.Version, c.DeviceName, c.DeviceKind, n.DashboardURL(), n.LibraryURL(), c.DataDir)
	return n, nil
}

func (n *Node) goRun(f func()) {
	n.wg.Add(1)
	go func() {
		defer n.wg.Done()
		f()
	}()
}

// listen opens the dashboard and library listeners, on the ports used
// before when they are free and on new ones when not, and starts serving.
func (n *Node) listen() error {
	n.mu.Lock()
	if n.serving || n.stopped {
		n.mu.Unlock()
		return nil
	}
	prev := n.served
	n.mu.Unlock()
	// A Suspend may still be finishing: wait for its servers and library to
	// stop, or the library it stops on its way out would be the new one.
	if prev != nil {
		select {
		case <-prev:
		case <-time.After(15 * time.Second):
			return errors.New("outpost: the previous servers did not stop")
		}
	}
	n.mu.Lock()
	defer n.mu.Unlock()
	if n.serving || n.stopped {
		return nil
	}
	dash, err := listenOn(n.dashPort)
	if err != nil {
		return err
	}
	lib, err := listenOn(n.libPort)
	if err != nil {
		dash.Close()
		return err
	}
	n.dashPort = dash.Addr().(*net.TCPAddr).Port
	n.libPort = lib.Addr().(*net.TCPAddr).Port
	n.srv.LibraryPort = n.libPort
	// The library engine's own port, if another program took it meanwhile.
	if !portFree(n.kiwixPort) {
		if p, err := freePort(); err == nil {
			n.kiwixPort = p
			n.kw.SetPort(p)
		}
	}
	ctx, cancel := context.WithCancel(n.ctx)
	n.stopServe = cancel
	served := make(chan struct{})
	n.served = served
	n.serving = true
	var wg sync.WaitGroup
	wg.Add(2)
	go func() {
		defer wg.Done()
		if err := n.srv.ServeOn(ctx, dash, lib); err != nil {
			n.logger.Printf("server: %v", err)
		}
	}()
	go func() {
		defer wg.Done()
		n.kw.Run(ctx)
	}()
	go func() {
		wg.Wait()
		close(served)
	}()
	return nil
}

// listenOn listens on 127.0.0.1:port, or on any free port when that one
// cannot be had (or port is 0).
func listenOn(port int) (net.Listener, error) {
	if port != 0 {
		if ln, err := net.Listen("tcp", "127.0.0.1:"+strconv.Itoa(port)); err == nil {
			return ln, nil
		}
	}
	return net.Listen("tcp", "127.0.0.1:0")
}

func freePort() (int, error) {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return 0, err
	}
	defer ln.Close()
	return ln.Addr().(*net.TCPAddr).Port, nil
}

func portFree(port int) bool {
	ln, err := net.Listen("tcp", "127.0.0.1:"+strconv.Itoa(port))
	if err != nil {
		return false
	}
	ln.Close()
	return true
}

// DashboardURL is where the dashboard is served now.
func (n *Node) DashboardURL() string {
	n.mu.Lock()
	defer n.mu.Unlock()
	return "http://127.0.0.1:" + strconv.Itoa(n.dashPort)
}

// LibraryURL is where the library's pages are served now.
func (n *Node) LibraryURL() string {
	n.mu.Lock()
	defer n.mu.Unlock()
	return "http://127.0.0.1:" + strconv.Itoa(n.libPort)
}

// OwnerToken is the value of the outpost_owner cookie the dashboard's web
// view must carry. It changes every time the node starts.
func (n *Node) OwnerToken() string { return n.srv.OwnerToken }

// ReaderToken is the value of the outpost_reader cookie the reader's web
// view must carry.
func (n *Node) ReaderToken() string { return n.srv.ReaderToken }

// Suspend closes the listeners and stops the library, for when the app
// leaves the screen: iOS takes listening sockets from a suspended app.
// Downloads keep their state and continue on Resume. The loaded model is
// freed.
func (n *Node) Suspend() {
	n.mu.Lock()
	if !n.serving {
		n.mu.Unlock()
		return
	}
	n.serving = false
	stop, served := n.stopServe, n.served
	n.mu.Unlock()
	stop()
	select {
	case <-served:
	case <-time.After(10 * time.Second):
		n.logger.Printf("suspend: the servers took more than 10 seconds to stop")
	}
	n.ai.UnloadFor(localai.ErrLeftScreen)
}

// Resume listens again, on the same ports when they are free. The URLs may
// have changed: read them again afterwards.
func (n *Node) Resume() error { return n.listen() }

// ImportZIM copies a ZIM file the person opened (from Files, or a Mac's
// Finder) into the library. A file that is not an archive the library can
// open is refused, and nothing of it is kept.
func (n *Node) ImportZIM(path string) error {
	_, err := n.jm.Import(n.ctx, path)
	return err
}

// FreeMemory unloads the model, for when the system is short of memory.
func (n *Node) FreeMemory() { n.ai.Unload() }

// Busy reports whether a download or install is still to finish.
func (n *Node) Busy() bool {
	busy := false
	n.srv.Store.View(func(s *state.State) {
		for _, j := range s.Jobs {
			if state.Pending(j.State) {
				busy = true
			}
		}
	})
	return busy
}

// Stop stops the node. It cannot be started again: call Start.
func (n *Node) Stop() {
	n.mu.Lock()
	if n.stopped {
		n.mu.Unlock()
		return
	}
	// Marked first, so a Resume arriving now does not start anything.
	n.stopped = true
	n.mu.Unlock()
	n.Suspend()
	n.cancel()
	done := make(chan struct{})
	go func() { n.wg.Wait(); close(done) }()
	select {
	case <-done:
	case <-time.After(10 * time.Second):
		n.logger.Printf("stop: the node took more than 10 seconds to stop")
	}
	n.logw.Close()
}

// --- the host's parts, as the node's interfaces -------------------------

// hostLibrary is the library engine inside the app (libkiwix).
type hostLibrary struct {
	h    Host
	root string
}

func (l hostLibrary) SetBooks(_ context.Context, paths []string) (int, error) {
	failed, err := l.h.LibrarySetBooks(strings.Join(paths, "\n"))
	if err != nil {
		return 0, err
	}
	var bad []string
	for _, f := range strings.Split(failed, "\n") {
		if f = strings.TrimSpace(f); f != "" {
			bad = append(bad, f)
		}
	}
	if len(bad) > 0 {
		return len(paths) - len(bad), &kiwix.OpenError{Files: bad}
	}
	return len(paths), nil
}

func (l hostLibrary) Serve(ctx context.Context, port int, ready func()) error {
	if err := l.h.LibraryStart(port, l.root); err != nil {
		return err
	}
	ready()
	<-ctx.Done()
	l.h.LibraryStop()
	return ctx.Err()
}

// hostPDF reads PDFs with the system's own reader (PDFKit).
func hostPDF(h Host) func(ctx context.Context, body []byte) ([]string, error) {
	return func(_ context.Context, body []byte) ([]string, error) {
		out, err := h.PDFPages(body)
		if err != nil {
			return nil, err
		}
		var pages []string
		if err := json.Unmarshal([]byte(out), &pages); err != nil {
			return nil, fmt.Errorf("the PDF reader's answer: %w", err)
		}
		return pages, nil
	}
}

// hostRunner runs models with llama.cpp inside the app.
type hostRunner struct{ h Host }

func (r hostRunner) Load(path string, contextTokens int) error {
	return r.h.LLMLoad(path, contextTokens)
}
func (r hostRunner) Unload()    { r.h.LLMUnload() }
func (r hostRunner) Interrupt() { r.h.LLMInterrupt() }

// useHostSpace has the node count free space as the system does.
func useHostSpace(h Host) {
	fsutil.SetFreeSpace(func(path string) (uint64, bool) {
		if n := h.FreeSpace(path); n >= 0 {
			return uint64(n), true
		}
		return 0, false
	})
}

// useHost has the app's background transfer service bring downloads.
func useHost(dl *jobs.Downloader, h Host) {
	dl.Transfer = hostTransfer(h)
	dl.HeldBy = h.TransferHeld
	dl.Discard = h.TransferDiscard
}
func (r hostRunner) Chat(messagesJSON, optionsJSON string, onToken func(string) bool) error {
	return r.h.LLMChat(messagesJSON, optionsJSON, &tokenSink{onToken})
}

// hostTransfer hands downloads to the app's background transfer service;
// cancelling the job cancels the transfer.
func hostTransfer(h Host) func(ctx context.Context, url, partPath string, size int64, progress jobs.Progress) error {
	return func(ctx context.Context, url, partPath string, size int64, progress jobs.Progress) error {
		done := make(chan error, 1)
		go func() { done <- h.Transfer(url, partPath, size, &progressSink{progress}) }()
		select {
		case err := <-done:
			return err
		case <-ctx.Done():
			h.TransferCancel(partPath)
			select {
			case <-done:
			case <-time.After(10 * time.Second):
			}
			return ctx.Err()
		}
	}
}

// progressSink and tokenSink are pointers to structs, not func types:
// gomobile hands an object to the app by hashing it, and a func cannot be
// hashed.
type progressSink struct{ f jobs.Progress }

func (p *progressSink) Progress(done, total int64) {
	if p.f != nil {
		p.f(done, total)
	}
}

type tokenSink struct{ f func(string) bool }

func (t *tokenSink) Token(text string) bool { return t.f(text) }

// --- the node's own housekeeping ----------------------------------------

// logLimit is the size at which the log starts again.
const logLimit = 8 << 20

func openLog(dataDir string) (io.WriteCloser, error) {
	p := filepath.Join(dataDir, "outpost.log")
	if st, err := os.Stat(p); err == nil && st.Size() > logLimit {
		os.Rename(p, p+".old")
	}
	f, err := os.OpenFile(p, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600)
	if err != nil {
		return nil, fmt.Errorf("outpost: log: %w", err)
	}
	return f, nil
}

// catalogRefresher fetches the signed catalog now and then, as the node on a
// computer does.
func catalogRefresher(ctx context.Context, store *state.Store, prov *catalog.Provider, logger *log.Logger) {
	delay := 30 * time.Second
	for {
		select {
		case <-ctx.Done():
			return
		case <-time.After(delay):
		}
		delay = 12 * time.Hour
		var allowed bool
		store.View(func(s *state.State) { allowed = s.Settings.CheckForUpdates })
		if !allowed {
			continue
		}
		rctx, cancel := context.WithTimeout(ctx, 2*time.Minute)
		changed, err := prov.Refresh(rctx)
		cancel()
		if err != nil {
			delay = time.Hour // offline is normal; try again later
			continue
		}
		if changed {
			logger.Printf("catalog updated to sequence %d", prov.Current().Sequence)
		}
	}
}

// newRoot is the secret path the library engine serves under: other apps on
// the device can find its port, but not this. 24 random bytes, in hex.
func newRoot() (string, error) {
	b := make([]byte, 24)
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	return "/k" + hex.EncodeToString(b), nil
}
