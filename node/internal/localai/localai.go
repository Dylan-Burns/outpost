// Package localai runs the assistant's models as files kept on the device.
// The Apple app uses it in place of Ollama, which cannot run on an iPhone:
// the catalog names a model file (GGUF) for each model, this package
// downloads and checks it like any other download, and a Runner supplied by
// the app (llama.cpp) answers with it. Prompts, sources, notes and checks
// are the assistant's own code in package ai, unchanged.
package localai

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"strings"
	"sync"

	"github.com/Dylan-Burns/outpost/node/internal/ai"
	"github.com/Dylan-Burns/outpost/node/internal/catalog"
	"github.com/Dylan-Burns/outpost/node/internal/fsutil"
	"github.com/Dylan-Burns/outpost/node/internal/jobs"
)

// Runner runs a model file. In the Apple app it is llama.cpp.
type Runner interface {
	// Load reads the model file into memory with a context of that many tokens.
	Load(path string, contextTokens int) error
	// Unload frees the loaded model.
	Unload()
	// Chat answers the messages (JSON: [{"role","content"}]) with the
	// sampling options (JSON, Ollama's names), calling onToken with each
	// piece of text until it returns false.
	Chat(messagesJSON, optionsJSON string, onToken func(string) bool) error
}

// Interrupter is a Runner that can stop an answer from any goroutine; the
// stop holds until a model is loaded again.
type Interrupter interface{ Interrupt() }

// Engine is an ai.Engine for model files on the device.
type Engine struct {
	Dir     string // where model files are kept
	PartDir string // where downloads are kept until they are checked
	DL      *jobs.Downloader
	Catalog func() *catalog.Catalog
	Run     Runner // nil: no model can run here (the simulator); Version fails
	Name    string // what Version reports, e.g. "llama.cpp b13146"
	// Free reports the free and total bytes where Dir is; nil means
	// fsutil.DiskSpace.
	Free func(path string) (free, total uint64, err error)

	mu     sync.Mutex // held while a model loads or answers: one at a time
	loaded string     // file name of the loaded model, "" for none

	// The answer being written, so that Unload and Delete can stop it
	// instead of waiting for it to finish.
	stopMu     sync.Mutex
	stopChat   context.CancelCauseFunc
	interrupts uint64 // how many times an answer was stopped; one asked for before the latest does not begin
	reason     error  // why the latest one was
}

// ErrOutOfMemory ends an answer that was stopped because the model had to
// be unloaded: the device was short of memory, or the app left the screen.
var ErrOutOfMemory = errors.New("The assistant ran out of memory on this device")

// ErrLeftScreen ends an answer that was stopped because the app left the
// screen (iOS frees the model then).
var ErrLeftScreen = errors.New("The answer stopped because Outpost left the screen. Ask again to get it")

// ErrModelRemoved ends an answer whose model was being deleted.
var ErrModelRemoved = errors.New("The answer stopped because its model was removed")

// reserve is the space kept free on the device beyond the model file.
const reserve = 512 << 20

// maxFile is the largest a model's file may be: the catalog's size is
// Ollama's, which differs a little from the file's, so it is a bound, not
// the exact size.
func maxFile(it *catalog.Item) int64 {
	if it.Size <= 0 {
		return 64 << 30
	}
	return it.Size + it.Size/4 + 16<<20
}

// interrupt stops the answer being written, if any.
func (e *Engine) interrupt() { e.interruptWith(ErrModelRemoved) }

// interruptWith stops the answer being written, or about to be, with why.
func (e *Engine) interruptWith(reason error) {
	e.stopMu.Lock()
	e.interrupts++
	e.reason = reason
	if e.stopChat != nil {
		e.stopChat(reason)
	}
	e.stopMu.Unlock()
}

var errNotHere = errors.New("this model is not available on this device")

// permanent marks an error that trying again will not fix.
func permanent(err error) error { return jobs.Permanent(err) }

// item finds the catalog's model of that name that has a file to download.
func (e *Engine) item(name string) (*catalog.Item, error) {
	for _, it := range e.Catalog().Items {
		if it.Kind == catalog.KindModel && it.Model == name {
			if it.URL == "" || it.File == "" || it.SHA256 == "" {
				return nil, permanent(errNotHere)
			}
			it := it
			return &it, nil
		}
	}
	return nil, permanent(fmt.Errorf("the catalog has no model %q", name))
}

func (e *Engine) path(it *catalog.Item) (string, error) {
	return fsutil.Within(e.Dir, it.File)
}

// Version says what runs the models, or fails when nothing can.
func (e *Engine) Version(context.Context) (string, error) {
	if e.Run == nil {
		return "", errors.New("models cannot run on this device")
	}
	return e.Name, nil
}

// List returns the models whose files are present.
func (e *Engine) List(context.Context) ([]ai.Model, error) {
	var out []ai.Model
	for _, it := range e.Catalog().Items {
		if it.Kind != catalog.KindModel || it.File == "" {
			continue
		}
		p, err := fsutil.Within(e.Dir, it.File)
		if err != nil {
			continue
		}
		if st, err := os.Stat(p); err == nil && st.Mode().IsRegular() {
			out = append(out, ai.Model{Name: it.Model, Size: st.Size()})
		}
	}
	return out, nil
}

// Pull downloads a model's file, resuming what an earlier attempt left, and
// installs it only once its SHA-256 matches the catalog's.
func (e *Engine) Pull(ctx context.Context, name string, progress func(done, total int64)) error {
	it, err := e.item(name)
	if err != nil {
		return err
	}
	dest, err := e.path(it)
	if err != nil {
		return permanent(err)
	}
	part, err := fsutil.Within(e.PartDir, it.File+".part")
	if err != nil {
		return permanent(err)
	}
	for _, d := range []string{e.Dir, e.PartDir} {
		if err := os.MkdirAll(d, 0o755); err != nil {
			return permanent(err)
		}
	}
	limit := maxFile(it)
	free := e.Free
	if free == nil {
		free = fsutil.DiskSpace
	}
	have := e.DL.Held(part)
	if f, _, err := free(e.Dir); err == nil && int64(f)+have < limit+reserve {
		return permanent(fmt.Errorf("not enough disk space: %s needed, %s free", gigabytes(limit+reserve-have), gigabytes(int64(f))))
	}
	// The catalog's size is Ollama's, which differs a little from the
	// file's: it bounds the download, and the SHA-256 proves the file.
	if err := e.DL.FetchUpTo(ctx, it.URL, part, it.SHA256, limit, progress); err != nil {
		if low := strings.ToLower(err.Error()); ctx.Err() == nil && (strings.Contains(low, "not enough disk space") || strings.Contains(low, "no space left")) {
			os.Remove(part)
			return jobs.ErrDiskFull
		}
		return err
	}
	return os.Rename(part, dest)
}

func gigabytes(n int64) string { return fmt.Sprintf("%.1f GB", float64(n)/1e9) }

// Delete removes a model's file, unloading it first.
func (e *Engine) Delete(_ context.Context, name string) error {
	it, err := e.item(name)
	if err != nil {
		return nil // nothing of ours to remove
	}
	e.interrupt()
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.loaded == it.File {
		e.unloadLocked()
	}
	p, err := e.path(it)
	if err != nil {
		return err
	}
	if err := os.Remove(p); err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	return nil
}

// OneModelAtATime reports that the engine holds one model in memory: the
// assistant names topics with the model that answers.
func (e *Engine) OneModelAtATime() bool { return true }

// Warm loads a model so the first question does not wait for it.
func (e *Engine) Warm(_ context.Context, model string) error {
	e.mu.Lock()
	defer e.mu.Unlock()
	return e.loadLocked(model)
}

// Unload frees the loaded model: the system is short of memory.
func (e *Engine) Unload() { e.UnloadFor(ErrOutOfMemory) }

// UnloadFor frees the loaded model, ending an answer in progress, or one
// still loading its model, with why.
func (e *Engine) UnloadFor(reason error) {
	e.interruptWith(reason)
	// The runner stops at once, even part-way through reading a long
	// question in: the model is about to be unloaded, so a stop that holds
	// until the next load is right.
	if r, ok := e.Run.(Interrupter); ok {
		r.Interrupt()
	}
	e.mu.Lock()
	defer e.mu.Unlock()
	e.unloadLocked()
}

func (e *Engine) unloadLocked() {
	if e.loaded != "" && e.Run != nil {
		e.Run.Unload()
	}
	e.loaded = ""
}

func (e *Engine) loadLocked(model string) error {
	if e.Run == nil {
		return errors.New("models cannot run on this device")
	}
	it, err := e.item(model)
	if err != nil {
		return err
	}
	if e.loaded == it.File {
		return nil
	}
	p, err := e.path(it)
	if err != nil {
		return err
	}
	if _, err := os.Stat(p); err != nil {
		return fmt.Errorf("the model %s has not been downloaded", model)
	}
	e.unloadLocked()
	n, _ := ai.AnswerOptions["num_ctx"].(int)
	if err := e.Run.Load(p, n); err != nil {
		return err
	}
	e.loaded = it.File
	return nil
}

// Chat answers with Outpost's answer settings.
func (e *Engine) Chat(ctx context.Context, model string, msgs []ai.Message, onToken func(string) error) error {
	opts := ai.AnswerOpts()
	// No reasoning block, as through Ollama: the runner asks models that
	// think (Qwen3) not to.
	opts["think"] = false
	return e.chat(ctx, model, msgs, opts, onToken)
}

func (e *Engine) chat(ctx context.Context, model string, msgs []ai.Message, opts map[string]any, onToken func(string) error) error {
	if msgs == nil {
		msgs = []ai.Message{}
	}
	mj, err := json.Marshal(msgs)
	if err != nil {
		return err
	}
	oj, err := json.Marshal(opts)
	if err != nil {
		return err
	}
	e.stopMu.Lock()
	seen := e.interrupts
	e.stopMu.Unlock()
	e.mu.Lock()
	defer e.mu.Unlock()
	if err := ctx.Err(); err != nil {
		return err // the person has gone: do not load a model for nobody
	}
	if err := e.loadLocked(model); err != nil {
		return err
	}
	cctx, cancel := context.WithCancelCause(ctx)
	defer cancel(nil)
	e.stopMu.Lock()
	if e.interrupts != seen {
		// A warning came while the model loaded (when memory is tightest):
		// the answer does not start, and the Unload waiting frees the model.
		reason := e.reason
		e.stopMu.Unlock()
		return reason
	}
	e.stopChat = cancel
	e.stopMu.Unlock()
	defer func() {
		e.stopMu.Lock()
		e.stopChat = nil
		e.stopMu.Unlock()
	}()
	var stopped error
	err = e.Run.Chat(string(mj), string(oj), func(tok string) bool {
		if cctx.Err() != nil {
			stopped = context.Cause(cctx)
			return false
		}
		if err := onToken(tok); err != nil {
			stopped = err
			return false
		}
		return true
	})
	if cause := context.Cause(cctx); errors.Is(cause, ErrOutOfMemory) || errors.Is(cause, ErrLeftScreen) || errors.Is(cause, ErrModelRemoved) {
		return cause
	}
	if stopped != nil {
		return stopped
	}
	return err
}

// TopicsWith asks the model to name the articles that would answer a question.
func (e *Engine) TopicsWith(model string) ai.Topics {
	return ai.TopicsFrom(func(ctx context.Context, msgs []ai.Message, opts map[string]any, onToken func(string) error) error {
		opts["think"] = false
		return e.chat(ctx, model, msgs, opts, onToken)
	})
}
