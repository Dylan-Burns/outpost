package kiwix

import (
	"context"
	"errors"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

type fakeEngine struct {
	mu     sync.Mutex
	sets   [][]string
	serves int
	hold   chan struct{}
}

func (f *fakeEngine) SetBooks(_ context.Context, paths []string) (int, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.sets = append(f.sets, append([]string(nil), paths...))
	return len(paths), nil
}

func (f *fakeEngine) Serve(ctx context.Context, _ int, ready func()) error {
	f.mu.Lock()
	f.serves++
	n := f.serves
	f.mu.Unlock()
	if n == 1 {
		return errors.New("first start fails") // never became ready
	}
	select {
	case <-f.hold: // the test lets the engine finish starting
	case <-ctx.Done():
		return ctx.Err()
	}
	ready()
	<-ctx.Done()
	return ctx.Err()
}

func TestRebuildUsesEngine(t *testing.T) {
	dir := t.TempDir()
	e := &fakeEngine{}
	m := &Manager{ZimDir: dir, Library: filepath.Join(dir, "library.xml"), Engine: e}
	err := m.Rebuild(context.Background(), []string{"a.zim", "../x.zim"})
	if err == nil || !strings.Contains(err.Error(), "../x.zim") {
		t.Fatalf("want an error naming ../x.zim, got %v", err)
	}
	if len(e.sets) != 1 || len(e.sets[0]) != 1 || e.sets[0][0] != filepath.Join(dir, "a.zim") {
		t.Fatalf("SetBooks got %v", e.sets)
	}
	if m.Books() != 1 {
		t.Fatalf("Books() = %d, want 1", m.Books())
	}
}

func TestRunRestartsEngine(t *testing.T) {
	dir := t.TempDir()
	e := &fakeEngine{hold: make(chan struct{})}
	m := &Manager{ZimDir: dir, Library: filepath.Join(dir, "library.xml"), Engine: e}
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() { m.Run(ctx); close(done) }()
	deadline := time.Now().Add(5 * time.Second)
	for {
		e.mu.Lock()
		n := e.serves
		e.mu.Unlock()
		if n >= 2 {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("the engine was not started again after it failed (Serve called %d times)", n)
		}
		time.Sleep(20 * time.Millisecond)
	}
	// Started but not yet listening: the library is not running.
	time.Sleep(50 * time.Millisecond)
	if m.Running() {
		t.Fatal("Running() is true before the engine said it was ready")
	}
	close(e.hold)
	for !m.Running() {
		if time.Now().After(deadline) {
			t.Fatal("Running() stayed false after the engine was ready")
		}
		time.Sleep(20 * time.Millisecond)
	}
	cancel()
	select {
	case <-done:
	case <-time.After(time.Second):
		t.Fatal("Run did not return within a second of cancelling")
	}
}

func TestAvailableWithEngine(t *testing.T) {
	m := &Manager{Engine: &fakeEngine{}}
	if !m.Available() {
		t.Fatal("a manager with an engine and no programs should be available")
	}
}

// The Apple app moves the library to a new port while other goroutines read
// its address (run with -race).
func TestPortChangesSafely(t *testing.T) {
	m := &Manager{Port: 1000}
	done := make(chan struct{})
	go func() {
		for i := 0; i < 1000; i++ {
			m.SetPort(2000 + i)
		}
		close(done)
	}()
	for i := 0; i < 1000; i++ {
		_ = m.Base()
	}
	<-done
	if m.Base() != "http://127.0.0.1:2999" {
		t.Fatalf("Base() = %s", m.Base())
	}
}

// The engine's web server starts before its books are given to it. Until the
// first Rebuild is done the library is not loaded, so a search then is not
// an honest "nothing found".
func TestLoadedOnlyOnceTheBooksAreIn(t *testing.T) {
	dir := t.TempDir()
	m := &Manager{ZimDir: dir, Library: filepath.Join(dir, "library.xml"), Engine: &fakeEngine{}}
	if m.Loaded() {
		t.Fatal("loaded before any books were given")
	}
	if err := m.Rebuild(context.Background(), []string{"a.zim"}); err != nil {
		t.Fatal(err)
	}
	if !m.Loaded() {
		t.Fatal("not loaded after the books were given")
	}
}
