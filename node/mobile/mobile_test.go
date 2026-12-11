package mobile

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/Dylan-Burns/outpost/node/internal/fsutil"
	"github.com/Dylan-Burns/outpost/node/internal/jobs"
	"github.com/Dylan-Burns/outpost/node/internal/localai"
)

// fakeHost stands in for the app: it records what the node asks of it.
type fakeHost struct {
	mu      sync.Mutex
	sets    []string
	starts  []int
	stops   int
	lib     net.Listener
	pdfCall int

	root          string
	transfers     []string
	cancels       []string
	blockTransfer chan struct{}
	held          int64
	discards      []string
	interrupts    int
}

func (h *fakeHost) LibrarySetBooks(pathsByLine string) (string, error) {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.sets = append(h.sets, pathsByLine)
	return "", nil
}

func (h *fakeHost) LibraryStart(port int, root string) error {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.starts = append(h.starts, port)
	h.root = root
	// Like the real engine: starting it again replaces what was running.
	if h.lib != nil {
		h.lib.Close()
		h.lib = nil
	}
	ln, err := net.Listen("tcp", "127.0.0.1:"+itoa(port))
	if err != nil {
		return err
	}
	h.lib = ln
	// Like the real engine: nothing outside the root.
	go http.Serve(ln, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !strings.HasPrefix(r.URL.Path, root+"/") {
			http.NotFound(w, r)
			return
		}
		io.WriteString(w, "library page")
	}))
	return nil
}

func (h *fakeHost) LibraryStop() {
	// Like the real engine, stopping takes a moment.
	time.Sleep(150 * time.Millisecond)
	h.mu.Lock()
	defer h.mu.Unlock()
	h.stops++
	if h.lib != nil {
		h.lib.Close()
		h.lib = nil
	}
}

func (h *fakeHost) PDFPages(body []byte) (string, error) {
	h.mu.Lock()
	h.pdfCall++
	h.mu.Unlock()
	return `["page one"]`, nil
}

func (h *fakeHost) Transfer(url, partPath string, size int64, sink ProgressSink) error {
	h.mu.Lock()
	h.transfers = append(h.transfers, url)
	block := h.blockTransfer
	h.mu.Unlock()
	if block != nil {
		<-block
		return errors.New("cancelled")
	}
	sink.Progress(5, 5)
	return os.WriteFile(partPath, []byte("hello"), 0o644)
}

func (h *fakeHost) TransferCancel(partPath string) {
	h.mu.Lock()
	h.cancels = append(h.cancels, partPath)
	if h.blockTransfer != nil {
		close(h.blockTransfer)
		h.blockTransfer = nil
	}
	h.mu.Unlock()
}

func (h *fakeHost) TransferHeld(string) int64 { h.mu.Lock(); defer h.mu.Unlock(); return h.held }
func (h *fakeHost) TransferDiscard(partPath string) {
	h.mu.Lock()
	h.discards = append(h.discards, partPath)
	h.mu.Unlock()
}
func (h *fakeHost) FreeSpace(string) int64 { return 7_000_000_000_000 }

func TestFreeSpaceComesFromTheHost(t *testing.T) {
	useHostSpace(&fakeHost{})
	t.Cleanup(func() { fsutil.SetFreeSpace(nil) })
	if free, _, _ := fsutil.DiskSpace(t.TempDir()); free != 7_000_000_000_000 {
		t.Fatalf("free %d, want the host's", free)
	}
}

func (h *fakeHost) LLMInterrupt() { h.mu.Lock(); h.interrupts++; h.mu.Unlock() }

// The node's downloads and models reach the app's calls for them: how much
// a transfer holds, discarding it, and stopping an answer at once.
func TestHostCallsAreWired(t *testing.T) {
	h := &fakeHost{held: 42}
	dl := jobs.NewDownloader("test")
	useHost(dl, h)
	if got := dl.Held(filepath.Join(t.TempDir(), "x.part")); got != 42 {
		t.Fatalf("held %d, want what the app holds (42)", got)
	}
	dl.Discard("/d/x.part")
	if len(h.discards) != 1 || h.discards[0] != "/d/x.part" {
		t.Fatalf("discards %v", h.discards)
	}
	var r localai.Runner = hostRunner{h}
	r.(localai.Interrupter).Interrupt()
	if h.interrupts != 1 {
		t.Fatal("the runner's interrupt did not reach the app")
	}
}

func (h *fakeHost) LLMLoad(string, int) error               { return errors.New("no models in tests") }
func (h *fakeHost) LLMUnload()                              {}
func (h *fakeHost) LLMChat(string, string, TokenSink) error { return errors.New("no models in tests") }

func itoa(n int) string { b, _ := json.Marshal(n); return string(b) }

func start(t *testing.T) (*Node, *fakeHost, string) {
	t.Helper()
	dir := t.TempDir()
	h := &fakeHost{}
	n, err := Start(&Config{DataDir: dir, Version: "1.6.0-test", Site: "https://127.0.0.1:1", MemBytes: 6 << 30,
		DeviceName: "Test iPhone", DeviceKind: "iPhone"}, h)
	if err != nil {
		t.Fatalf("Start: %v", err)
	}
	t.Cleanup(n.Stop)
	return n, h, dir
}

func get(t *testing.T, n *Node, url string) (int, map[string]any, error) {
	t.Helper()
	req, _ := http.NewRequest("GET", url, nil)
	req.Header.Set("Cookie", "outpost_owner="+n.OwnerToken())
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		return 0, nil, err
	}
	defer resp.Body.Close()
	var m map[string]any
	json.NewDecoder(resp.Body).Decode(&m)
	return resp.StatusCode, m, nil
}

func TestStartServesTheDashboard(t *testing.T) {
	n, _, _ := start(t)
	if !strings.HasPrefix(n.DashboardURL(), "http://127.0.0.1:") || !strings.HasPrefix(n.LibraryURL(), "http://127.0.0.1:") {
		t.Fatalf("URLs %q %q", n.DashboardURL(), n.LibraryURL())
	}
	if len(n.OwnerToken()) < 40 || len(n.ReaderToken()) < 40 || n.OwnerToken() == n.ReaderToken() {
		t.Fatal("the tokens are short or the same")
	}
	code, st, err := get(t, n, n.DashboardURL()+"/api/status")
	if err != nil || code != 200 || st["embedded"] != true || st["signedIn"] != true || st["nodeName"] != "Test iPhone" {
		t.Fatalf("status: %d %v %v", code, st, err)
	}
	// The app's allowance, not the computer's memory, is what the wizard sees.
	code, sys, _ := get(t, n, n.DashboardURL()+"/api/system")
	if code != 200 {
		t.Fatalf("system: %d", code)
	}
	if mem := sys["system"].(map[string]any)["memBytes"]; mem != float64(6<<30) {
		t.Fatalf("memBytes %v, want the configured allowance", mem)
	}
}

func TestSuspendResume(t *testing.T) {
	n, h, _ := start(t)
	waitFor(t, func() bool { h.mu.Lock(); defer h.mu.Unlock(); return h.lib != nil }, "the library to start")
	before := n.DashboardURL()
	n.Suspend()
	if _, _, err := get(t, n, before+"/api/status"); err == nil {
		t.Fatal("the dashboard still answers while suspended")
	}
	h.mu.Lock()
	stops := h.stops
	h.mu.Unlock()
	if stops == 0 {
		t.Fatal("the library was not stopped on suspend")
	}
	if err := n.Resume(); err != nil {
		t.Fatal(err)
	}
	if n.DashboardURL() != before {
		t.Fatalf("the address moved from %s to %s although the port was free", before, n.DashboardURL())
	}
	if code, _, err := get(t, n, n.DashboardURL()+"/api/status"); err != nil || code != 200 {
		t.Fatalf("after resume: %d %v", code, err)
	}
	waitFor(t, func() bool { h.mu.Lock(); defer h.mu.Unlock(); return len(h.starts) >= 2 }, "the library to start again")
}

func TestResumeWhenThePortIsTaken(t *testing.T) {
	n, _, _ := start(t)
	before := n.DashboardURL()
	n.Suspend()
	taker, err := net.Listen("tcp", strings.TrimPrefix(before, "http://"))
	if err != nil {
		t.Fatalf("could not take the port: %v", err)
	}
	defer taker.Close()
	if err := n.Resume(); err != nil {
		t.Fatal(err)
	}
	if n.DashboardURL() == before {
		t.Fatal("the address did not move although the port was taken")
	}
	if code, _, err := get(t, n, n.DashboardURL()+"/api/status"); err != nil || code != 200 {
		t.Fatalf("at the new address: %d %v", code, err)
	}
}

func TestLibraryGoesThroughTheHost(t *testing.T) {
	n, h, _ := start(t)
	waitFor(t, func() bool { h.mu.Lock(); defer h.mu.Unlock(); return len(h.starts) >= 1 && len(h.sets) >= 1 }, "the library to be set up")
	// The library origin serves what the app's library engine serves.
	req, _ := http.NewRequest("GET", n.LibraryURL()+"/", nil)
	req.Header.Set("Cookie", "outpost_reader="+n.ReaderToken())
	waitFor(t, func() bool {
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			return false
		}
		b, _ := io.ReadAll(resp.Body)
		resp.Body.Close()
		return string(b) == "library page"
	}, "the library page through the node")
}

func TestStopLetsGo(t *testing.T) {
	n, h, _ := start(t)
	url := n.DashboardURL()
	n.Stop()
	n.Stop() // twice is harmless
	if _, _, err := get(t, n, url+"/api/status"); err == nil {
		t.Fatal("the dashboard answers after Stop")
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.lib != nil {
		t.Fatal("the library is still running after Stop")
	}
}

func waitFor(t *testing.T, ok func() bool, what string) {
	t.Helper()
	deadline := time.Now().Add(10 * time.Second)
	for !ok() {
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for %s", what)
		}
		time.Sleep(50 * time.Millisecond)
	}
}

// Stop wins over a Resume that arrives at the same moment: nothing is left
// serving afterwards.
func TestStopWhileResuming(t *testing.T) {
	for i := 0; i < 8; i++ {
		n, h, _ := start(t)
		n.Suspend()
		var wg sync.WaitGroup
		wg.Add(2)
		go func() { defer wg.Done(); n.Resume() }()
		go func() { defer wg.Done(); n.Stop() }()
		wg.Wait()
		n.Stop()
		if _, _, err := get(t, n, n.DashboardURL()+"/api/status"); err == nil {
			t.Fatalf("round %d: the dashboard answers after Stop", i)
		}
		waitFor(t, func() bool { h.mu.Lock(); defer h.mu.Unlock(); return h.lib == nil }, "the library to stop")
	}
}

// A Resume that comes while a Suspend is still finishing leaves the
// library running, not stopped by the old one on its way out.
func TestResumeDuringSuspend(t *testing.T) {
	for i := 0; i < 8; i++ {
		n, h, _ := start(t)
		waitFor(t, func() bool { h.mu.Lock(); defer h.mu.Unlock(); return h.lib != nil }, "the library to start")
		var wg sync.WaitGroup
		wg.Add(2)
		go func() { defer wg.Done(); n.Suspend() }()
		go func() { defer wg.Done(); time.Sleep(time.Millisecond); n.Resume() }()
		wg.Wait()
		n.Resume() // in case the Resume came first and the Suspend second
		if code, _, err := get(t, n, n.DashboardURL()+"/api/status"); err != nil || code != 200 {
			t.Fatalf("round %d: the dashboard does not answer: %d %v", i, code, err)
		}
		waitFor(t, func() bool { h.mu.Lock(); defer h.mu.Unlock(); return h.lib != nil }, "the library to run again")
		time.Sleep(300 * time.Millisecond)
		h.mu.Lock()
		running := h.lib != nil
		h.mu.Unlock()
		if !running {
			t.Fatalf("round %d: the library was stopped again after Resume", i)
		}
		n.Stop()
	}
}

// Downloads go through the app's transfer service, and a cancelled job
// cancels the app's transfer too.
func TestTransferGoesThroughTheHost(t *testing.T) {
	h := &fakeHost{}
	transfer := hostTransfer(h)
	part := filepath.Join(t.TempDir(), "x.part")
	var seen int64
	if err := transfer(context.Background(), "https://example.org/x", part, 5, func(done, _ int64) { seen = done }); err != nil {
		t.Fatal(err)
	}
	if b, _ := os.ReadFile(part); string(b) != "hello" || seen != 5 {
		t.Fatalf("file %q progress %d", b, seen)
	}
	h.blockTransfer = make(chan struct{})
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() { done <- transfer(ctx, "https://example.org/y", part, 5, nil) }()
	time.Sleep(100 * time.Millisecond)
	cancel()
	select {
	case err := <-done:
		if !errors.Is(err, context.Canceled) {
			t.Fatalf("cancelled transfer returned %v", err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("the transfer was not cancelled")
	}
	if len(h.cancels) != 1 || h.cancels[0] != part {
		t.Fatalf("cancels %v", h.cancels)
	}
}

// gomobile hands a Go object to the app by a number it gets by hashing the
// value: every object the node passes to the Host must be hashable, or the
// node panics the first time it downloads or answers.
func TestSinksAreHashable(t *testing.T) {
	h := &recordingHost{fakeHost: &fakeHost{}}
	part := filepath.Join(t.TempDir(), "x.part")
	if err := hostTransfer(h)(context.Background(), "https://example.org/x", part, 5, func(int64, int64) {}); err != nil {
		t.Fatal(err)
	}
	r := hostRunner{h}
	r.Chat("[]", "{}", func(string) bool { return true })
	for _, v := range h.passed {
		func() {
			defer func() {
				if recover() != nil {
					t.Errorf("%T cannot be hashed, so gomobile cannot pass it to the app", v)
				}
			}()
			m := map[any]bool{}
			m[v] = true
		}()
	}
	if len(h.passed) != 2 {
		t.Fatalf("passed %d objects, want 2", len(h.passed))
	}
}

// recordingHost keeps the objects the node passes to the app.
type recordingHost struct {
	*fakeHost
	passed []any
}

func (h *recordingHost) Transfer(url, partPath string, size int64, sink ProgressSink) error {
	h.passed = append(h.passed, sink)
	return h.fakeHost.Transfer(url, partPath, size, sink)
}

func (h *recordingHost) LLMChat(m, o string, sink TokenSink) error {
	h.passed = append(h.passed, sink)
	return nil
}

// A ZIM file opened from Files goes into the library.
func TestImportGoesIntoTheLibrary(t *testing.T) {
	n, h, dir := start(t)
	src := filepath.Join(t.TempDir(), "Field Manual.zim")
	os.WriteFile(src, append([]byte{0x5A, 0x49, 0x4D, 0x04}, make([]byte, 1000)...), 0o644)
	if err := n.ImportZIM(src); err != nil {
		t.Fatal(err)
	}
	want := filepath.Join(dir, "content", "zim", "field-manual.zim")
	waitFor(t, func() bool {
		h.mu.Lock()
		defer h.mu.Unlock()
		return len(h.sets) > 0 && strings.Contains(h.sets[len(h.sets)-1], want)
	}, "the library to list the imported archive")
	if err := n.ImportZIM(filepath.Join(t.TempDir(), "missing.zim")); err == nil {
		t.Fatal("importing a file that is not there succeeded")
	}
}

// post sends a write as the dashboard does: with the owner's pass, from its
// origin, with the CSRF token.
func post(t *testing.T, n *Node, path, body string) int {
	t.Helper()
	_, st, err := get(t, n, n.DashboardURL()+"/api/status")
	if err != nil {
		t.Fatal(err)
	}
	req, _ := http.NewRequest("POST", n.DashboardURL()+path, strings.NewReader(body))
	req.Header.Set("Cookie", "outpost_owner="+n.OwnerToken())
	req.Header.Set("Origin", n.DashboardURL())
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("X-CSRF-Token", st["csrf"].(string))
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	return resp.StatusCode
}

// Another app on the device that finds the library engine's port gets
// nothing: the engine serves only under a secret root (Review focus 4).
func TestTheLibraryEngineIsPrivate(t *testing.T) {
	n, h, _ := start(t)
	waitFor(t, func() bool { h.mu.Lock(); defer h.mu.Unlock(); return h.lib != nil }, "the library to start")
	h.mu.Lock()
	addr, root := h.lib.Addr().String(), h.root
	h.mu.Unlock()
	if len(root) < 40 {
		t.Fatalf("the root %q is not a secret", root)
	}
	resp, err := http.Get("http://" + addr + "/")
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != 404 {
		t.Fatalf("the engine's port without the root: %d", resp.StatusCode)
	}
	// Through the node, with the reader's pass, the library still opens.
	req, _ := http.NewRequest("GET", n.LibraryURL()+"/", nil)
	req.Header.Set("Cookie", "outpost_reader="+n.ReaderToken())
	resp, err = http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	b, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if string(b) != "library page" {
		t.Fatalf("through the node: %q", b)
	}
}

// The library's secret root is always the same length and kind of text,
// whatever the random bytes were.
func TestLibraryRootIsAlwaysLong(t *testing.T) {
	seen := map[string]bool{}
	for i := 0; i < 500; i++ {
		r, err := newRoot()
		if err != nil {
			t.Fatal(err)
		}
		if len(r) != 50 || !strings.HasPrefix(r, "/k") || strings.Trim(r[2:], "0123456789abcdef") != "" || seen[r] {
			t.Fatalf("root %q", r)
		}
		seen[r] = true
	}
}
