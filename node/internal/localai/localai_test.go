package localai

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/Dylan-Burns/outpost/node/internal/ai"
	"github.com/Dylan-Burns/outpost/node/internal/catalog"
	"github.com/Dylan-Burns/outpost/node/internal/jobs"
)

// fakeRunner stands in for llama.cpp.
type fakeRunner struct {
	mu      sync.Mutex
	loads   []string
	unloads int
	chats   []string // messages JSON of each chat
	opts    []string
	reply   []string
}

func (f *fakeRunner) Load(path string, contextTokens int) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	if contextTokens <= 0 {
		return errors.New("no context size")
	}
	f.loads = append(f.loads, filepath.Base(path))
	return nil
}

func (f *fakeRunner) Unload() {
	f.mu.Lock()
	f.unloads++
	f.mu.Unlock()
}

func (f *fakeRunner) Chat(messagesJSON, optionsJSON string, onToken func(string) bool) error {
	f.mu.Lock()
	f.chats = append(f.chats, messagesJSON)
	f.opts = append(f.opts, optionsJSON)
	reply := f.reply
	f.mu.Unlock()
	for _, t := range reply {
		if !onToken(t) {
			return nil
		}
	}
	return nil
}

// modelFile is the stand-in model file the test server serves.
var modelFile = []byte(strings.Repeat("GGUF test model bytes. ", 4000))

func setup(t *testing.T, handler http.HandlerFunc) (*Engine, *fakeRunner, string) {
	t.Helper()
	srv := httptest.NewServer(handler)
	t.Cleanup(srv.Close)
	sum := sha256.Sum256(modelFile)
	c := &catalog.Catalog{Items: []catalog.Item{
		{ID: "model-tiny", Kind: catalog.KindModel, Model: "tiny:1b", URL: srv.URL + "/tiny.gguf", File: "tiny.gguf", SHA256: hex.EncodeToString(sum[:]), Size: 999},
		{ID: "model-other", Kind: catalog.KindModel, Model: "other:1b", URL: srv.URL + "/tiny.gguf", File: "other.gguf", SHA256: hex.EncodeToString(sum[:])},
		{ID: "model-ollama-only", Kind: catalog.KindModel, Model: "big:70b"},
	}}
	dl := jobs.NewDownloader("test")
	dl.AllowHTTP = true
	dir := t.TempDir()
	r := &fakeRunner{reply: []string{"Hello", " there", "."}}
	e := &Engine{Dir: filepath.Join(dir, "models"), PartDir: filepath.Join(dir, "downloads"), DL: dl,
		Catalog: func() *catalog.Catalog { return c }, Run: r, Name: "llama.cpp test",
		// Plenty of room, whatever the machine running the tests has: a
		// model with no size in the catalog may be up to the 64 GB limit.
		Free: func(string) (uint64, uint64, error) { return 1 << 40, 2 << 40, nil }}
	return e, r, dir
}

func serveModel(w http.ResponseWriter, r *http.Request) {
	http.ServeContent(w, r, "tiny.gguf", time0, strings.NewReader(string(modelFile)))
}

func TestPullVerifies(t *testing.T) {
	e, _, _ := setup(t, serveModel)
	ctx := context.Background()
	if err := e.Pull(ctx, "tiny:1b", nil); err != nil {
		t.Fatalf("Pull: %v", err)
	}
	models, err := e.List(ctx)
	if err != nil || len(models) != 1 || models[0].Name != "tiny:1b" || models[0].Size != int64(len(modelFile)) {
		t.Fatalf("List after Pull: %v %v", models, err)
	}

	// One byte different: refused, and nothing is left that could be loaded.
	bad := append([]byte(nil), modelFile...)
	bad[100] ^= 1
	e2, _, dir := setup(t, func(w http.ResponseWriter, r *http.Request) {
		http.ServeContent(w, r, "tiny.gguf", time0, strings.NewReader(string(bad)))
	})
	err = e2.Pull(ctx, "tiny:1b", nil)
	if !errors.Is(err, jobs.ErrChecksum) {
		t.Fatalf("Pull of a changed file: %v, want ErrChecksum", err)
	}
	if _, err := os.Stat(filepath.Join(dir, "models", "tiny.gguf")); !errors.Is(err, os.ErrNotExist) {
		t.Fatal("a file that failed its checksum was installed")
	}
	if models, _ := e2.List(ctx); len(models) != 0 {
		t.Fatalf("List lists a file that failed its checksum: %v", models)
	}
	if _, err := os.Stat(filepath.Join(dir, "downloads", "tiny.gguf.part")); !errors.Is(err, os.ErrNotExist) {
		t.Fatal("a download that failed its checksum was kept")
	}
}

func TestPullResumes(t *testing.T) {
	var ranges []string
	var mu sync.Mutex
	var calls atomic.Int32
	e, _, _ := setup(t, func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		ranges = append(ranges, r.Header.Get("Range"))
		mu.Unlock()
		if calls.Add(1) == 1 {
			// Send half, then drop the connection.
			w.Header().Set("Content-Length", strconv.Itoa(len(modelFile)))
			w.WriteHeader(200)
			w.Write(modelFile[:len(modelFile)/2])
			w.(http.Flusher).Flush()
			conn, _, _ := w.(http.Hijacker).Hijack()
			conn.Close()
			return
		}
		serveModel(w, r)
	})
	ctx := context.Background()
	if err := e.Pull(ctx, "tiny:1b", nil); err == nil {
		t.Fatal("the first Pull should fail when the connection drops")
	}
	if err := e.Pull(ctx, "tiny:1b", nil); err != nil {
		t.Fatalf("second Pull: %v", err)
	}
	mu.Lock()
	defer mu.Unlock()
	if len(ranges) != 2 || ranges[1] != "bytes="+strconv.Itoa(len(modelFile)/2)+"-" {
		t.Fatalf("ranges asked for: %q", ranges)
	}
}

func TestPullWithoutAFile(t *testing.T) {
	e, _, _ := setup(t, serveModel)
	err := e.Pull(context.Background(), "big:70b", nil)
	if err == nil || err.Error() != "this model is not available on this device" || !jobs.IsPermanent(err) {
		t.Fatalf("Pull of a model with no file: %v", err)
	}
}

func TestChatLoadsOnce(t *testing.T) {
	e, r, _ := setup(t, serveModel)
	ctx := context.Background()
	for _, m := range []string{"tiny:1b", "other:1b"} {
		if err := e.Pull(ctx, m, nil); err != nil {
			t.Fatal(err)
		}
	}
	var got strings.Builder
	msgs := []ai.Message{{Role: "user", Content: "hi"}}
	for i := 0; i < 2; i++ {
		got.Reset()
		if err := e.Chat(ctx, "tiny:1b", msgs, func(s string) error { got.WriteString(s); return nil }); err != nil {
			t.Fatal(err)
		}
	}
	if got.String() != "Hello there." {
		t.Fatalf("answer %q", got.String())
	}
	if len(r.loads) != 1 || r.loads[0] != "tiny.gguf" || r.unloads != 0 {
		t.Fatalf("loads %v unloads %d after two chats with one model", r.loads, r.unloads)
	}
	if err := e.Chat(ctx, "other:1b", msgs, func(string) error { return nil }); err != nil {
		t.Fatal(err)
	}
	if len(r.loads) != 2 || r.loads[1] != "other.gguf" || r.unloads != 1 {
		t.Fatalf("loads %v unloads %d after switching model", r.loads, r.unloads)
	}
	// The answer is generated with Outpost's answer settings.
	var opts map[string]any
	json.Unmarshal([]byte(r.opts[0]), &opts)
	if opts["temperature"] != 0.2 || opts["num_predict"] != float64(450) || opts["stop"] == nil {
		t.Fatalf("options passed to the runner: %s", r.opts[0])
	}
	var sent []ai.Message
	json.Unmarshal([]byte(r.chats[0]), &sent)
	if len(sent) != 1 || sent[0].Content != "hi" {
		t.Fatalf("messages passed to the runner: %s", r.chats[0])
	}
}

func TestChatStopsWhenAsked(t *testing.T) {
	e, _, _ := setup(t, serveModel)
	ctx := context.Background()
	e.Pull(ctx, "tiny:1b", nil)
	stop := errors.New("the person closed the page")
	n := 0
	err := e.Chat(ctx, "tiny:1b", []ai.Message{{Role: "user", Content: "hi"}}, func(string) error { n++; return stop })
	if !errors.Is(err, stop) || n != 1 {
		t.Fatalf("Chat returned %v after %d tokens, want the caller's error after 1", err, n)
	}
}

func TestChatWithAModelNotDownloaded(t *testing.T) {
	e, r, _ := setup(t, serveModel)
	err := e.Chat(context.Background(), "tiny:1b", nil, func(string) error { return nil })
	if err == nil || len(r.loads) != 0 {
		t.Fatalf("Chat with no file: err %v, loads %v", err, r.loads)
	}
}

func TestDeleteAndVersion(t *testing.T) {
	e, r, _ := setup(t, serveModel)
	ctx := context.Background()
	e.Pull(ctx, "tiny:1b", nil)
	e.Chat(ctx, "tiny:1b", nil, func(string) error { return nil })
	if err := e.Delete(ctx, "tiny:1b"); err != nil {
		t.Fatal(err)
	}
	if models, _ := e.List(ctx); len(models) != 0 || r.unloads != 1 {
		t.Fatalf("after Delete: %v, unloads %d", models, r.unloads)
	}
	if v, err := e.Version(ctx); v != "llama.cpp test" || err != nil {
		t.Fatalf("Version: %q %v", v, err)
	}
	e.Run = nil
	if _, err := e.Version(ctx); err == nil {
		t.Fatal("Version with no runner should fail, so the assistant shows notes only")
	}
}

var _ ai.Engine = (*Engine)(nil)

// blockingRunner writes a token every 50 ms until it is told to stop.
type blockingRunner struct {
	fakeRunner
	started chan struct{}
}

func (b *blockingRunner) Chat(_, _ string, onToken func(string) bool) error {
	close(b.started)
	for i := 0; i < 400; i++ { // 20 seconds if never stopped
		if !onToken("word ") {
			return errors.New("stopped by the caller")
		}
		time.Sleep(50 * time.Millisecond)
	}
	return nil
}

// A memory warning in the middle of an answer frees the model at once,
// instead of waiting for the answer to finish (Review focus 3).
func TestUnloadDuringAnAnswer(t *testing.T) {
	e, _, _ := setup(t, serveModel)
	ctx := context.Background()
	if err := e.Pull(ctx, "tiny:1b", nil); err != nil {
		t.Fatal(err)
	}
	r := &blockingRunner{started: make(chan struct{})}
	e.Run = r
	done := make(chan error, 1)
	go func() { done <- e.Chat(ctx, "tiny:1b", nil, func(string) error { return nil }) }()
	<-r.started
	start := time.Now()
	e.Unload()
	if time.Since(start) > time.Second {
		t.Fatalf("Unload waited %v for the answer to finish", time.Since(start))
	}
	select {
	case err := <-done:
		if !errors.Is(err, ErrOutOfMemory) {
			t.Fatalf("the interrupted answer ended with %v, want ErrOutOfMemory", err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("the answer kept going after the model was unloaded")
	}
	if r.unloads != 1 {
		t.Fatalf("the runner was unloaded %d times, want 1", r.unloads)
	}
}

// A request the person has already left does not load a model.
func TestChatAfterCancelDoesNothing(t *testing.T) {
	e, r, _ := setup(t, serveModel)
	e.Pull(context.Background(), "tiny:1b", nil)
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if err := e.Chat(ctx, "tiny:1b", nil, func(string) error { return nil }); !errors.Is(err, context.Canceled) {
		t.Fatalf("Chat with a cancelled request: %v", err)
	}
	if len(r.loads) != 0 {
		t.Fatal("a cancelled request loaded the model")
	}
}

// A server that sends far more than the model should be is cut off, not
// left to fill the device.
func TestPullRefusesAnOversizedFile(t *testing.T) {
	huge := strings.Repeat("x", 40<<20)
	e, _, dir := setup(t, func(w http.ResponseWriter, r *http.Request) {
		http.ServeContent(w, r, "tiny.gguf", time0, strings.NewReader(huge))
	})
	err := e.Pull(context.Background(), "tiny:1b", nil)
	if err == nil || !jobs.IsPermanent(err) || !strings.Contains(err.Error(), "more data") {
		t.Fatalf("Pull of an oversized file: %v", err)
	}
	if _, err := os.Stat(filepath.Join(dir, "downloads", "tiny.gguf.part")); !errors.Is(err, os.ErrNotExist) {
		t.Fatal("the oversized download was left on the device")
	}
}

func TestPullChecksSpace(t *testing.T) {
	e, _, _ := setup(t, serveModel)
	e.Free = func(string) (uint64, uint64, error) { return 1 << 20, 1 << 30, nil }
	err := e.Pull(context.Background(), "tiny:1b", nil)
	if err == nil || !jobs.IsPermanent(err) || !strings.Contains(err.Error(), "not enough disk space") {
		t.Fatalf("Pull with no room: %v", err)
	}
}

// The device fills while a model downloads through the app: the job is told
// at once, with the message that says what to do.
func TestPullWhenTheDeviceFills(t *testing.T) {
	e, _, _ := setup(t, serveModel)
	e.DL.Transfer = func(context.Context, string, string, int64, jobs.Progress) error {
		return errors.New("not enough disk space on this device")
	}
	if err := e.Pull(context.Background(), "tiny:1b", nil); !errors.Is(err, jobs.ErrDiskFull) {
		t.Fatalf("Pull on a full device: %v", err)
	}
}

// slowLoader takes a while to load, as a large model does.
type slowLoader struct {
	fakeRunner
	loading chan struct{}
	release chan struct{}
	chatted bool
}

func (s *slowLoader) Load(path string, n int) error {
	close(s.loading)
	<-s.release
	return s.fakeRunner.Load(path, n)
}

func (s *slowLoader) Chat(m, o string, onToken func(string) bool) error {
	s.chatted = true
	return s.fakeRunner.Chat(m, o, onToken)
}

// A memory warning while the model is still loading is not lost: the
// answer does not start, and the model is freed as soon as it has loaded
// (Review focus 3).
func TestMemoryWarningDuringLoad(t *testing.T) {
	e, _, _ := setup(t, serveModel)
	if err := e.Pull(context.Background(), "tiny:1b", nil); err != nil {
		t.Fatal(err)
	}
	r := &slowLoader{loading: make(chan struct{}), release: make(chan struct{})}
	e.Run = r
	done := make(chan error, 1)
	go func() { done <- e.Chat(context.Background(), "tiny:1b", nil, func(string) error { return nil }) }()
	<-r.loading
	unloaded := make(chan struct{})
	go func() { e.Unload(); close(unloaded) }()
	time.Sleep(50 * time.Millisecond)
	close(r.release)
	if err := <-done; !errors.Is(err, ErrOutOfMemory) {
		t.Fatalf("the answer after a warning during the load: %v", err)
	}
	if r.chatted {
		t.Fatal("the model answered after the warning")
	}
	<-unloaded
	if r.unloads != 1 {
		t.Fatalf("unloads %d, want 1", r.unloads)
	}
}

// Leaving the screen stops an answer with words that say so, not with a
// claim that memory ran out.
func TestUnloadForAReason(t *testing.T) {
	e, _, _ := setup(t, serveModel)
	e.Pull(context.Background(), "tiny:1b", nil)
	r := &blockingRunner{started: make(chan struct{})}
	e.Run = r
	done := make(chan error, 1)
	go func() { done <- e.Chat(context.Background(), "tiny:1b", nil, func(string) error { return nil }) }()
	<-r.started
	e.UnloadFor(ErrLeftScreen)
	if err := <-done; !errors.Is(err, ErrLeftScreen) {
		t.Fatalf("the answer after leaving the screen: %v", err)
	}
}

// Answers are asked for without a reasoning block, as through Ollama
// ("think": false): Qwen3 otherwise spends its answer thinking.
func TestChatAsksNotToThink(t *testing.T) {
	e, r, _ := setup(t, serveModel)
	e.Pull(context.Background(), "tiny:1b", nil)
	e.Chat(context.Background(), "tiny:1b", nil, func(string) error { return nil })
	var opts map[string]any
	json.Unmarshal([]byte(r.opts[0]), &opts)
	if opts["think"] != false {
		t.Fatalf("options passed to the runner: %s", r.opts[0])
	}
}

// A model download the system already holds part of needs room only for
// the rest.
func TestPullResumedNeedsRoomOnlyForTheRest(t *testing.T) {
	e, _, _ := setup(t, serveModel)
	e.Free = func(string) (uint64, uint64, error) { return 1 << 20, 1 << 30, nil }
	e.DL.HeldBy = func(string) int64 { return 1 << 40 }
	if err := e.Pull(context.Background(), "tiny:1b", nil); err != nil && strings.Contains(err.Error(), "not enough disk space") {
		t.Fatalf("Pull with most of the model already held: %v", err)
	}
}

// readingRunner is reading a long prompt in, which only an interrupt stops.
type readingRunner struct {
	fakeRunner
	reading     chan struct{}
	interrupted chan struct{}
	once        sync.Once
}

func (r *readingRunner) Chat(string, string, func(string) bool) error {
	close(r.reading)
	<-r.interrupted
	return nil
}

func (r *readingRunner) Interrupt() { r.once.Do(func() { close(r.interrupted) }) }

// Leaving the screen while a long question is read in stops the reading at
// once, rather than after it (the prompt can take many seconds).
func TestUnloadInterruptsTheRunner(t *testing.T) {
	e, _, _ := setup(t, serveModel)
	e.Pull(context.Background(), "tiny:1b", nil)
	r := &readingRunner{reading: make(chan struct{}), interrupted: make(chan struct{})}
	e.Run = r
	go e.Chat(context.Background(), "tiny:1b", nil, func(string) error { return nil })
	<-r.reading
	done := make(chan struct{})
	go func() { e.UnloadFor(ErrLeftScreen); close(done) }()
	select {
	case <-done:
	case <-time.After(3 * time.Second):
		r.Interrupt() // let the test end
		t.Fatal("UnloadFor waited for the prompt to be read in")
	}
}

func TestOneModelAtATime(t *testing.T) {
	var e any = &Engine{}
	if o, ok := e.(interface{ OneModelAtATime() bool }); !ok || !o.OneModelAtATime() {
		t.Fatal("the device engine does not say it holds one model at a time")
	}
}
