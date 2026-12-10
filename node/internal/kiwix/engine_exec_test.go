//go:build !windows

package kiwix

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"
)

// script writes a shell script that stands in for one of the kiwix programs.
func script(t *testing.T, dir, name, body string) string {
	t.Helper()
	p := filepath.Join(dir, name)
	if err := os.WriteFile(p, []byte("#!/bin/sh\n"+body+"\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	return p
}

// The programs are started exactly as the node has always started them.
func TestExecEngineRunsThePrograms(t *testing.T) {
	dir := t.TempDir()
	log := filepath.Join(dir, "calls.log")
	// kiwix-manage: record the call; refuse files named bad.zim; write a library that shows it ran.
	manage := script(t, dir, "kiwix-manage", `echo "manage $*" >> `+log+`
case "$3" in *bad.zim) echo "cannot open" >&2; exit 1;; esac
echo "<library version=\"20110515\"><book path=\"$3\"/></library>" > "$1"`)
	serve := script(t, dir, "kiwix-serve", `echo "serve $*" >> `+log+`
exec sleep 30`)
	lib := filepath.Join(dir, "kiwix", "library.xml")
	os.MkdirAll(filepath.Dir(lib), 0o755)
	m := &Manager{ServeBin: serve, ManageBin: manage, ZimDir: dir, Library: lib, Port: 18999}

	err := m.Rebuild(context.Background(), []string{"good.zim", "bad.zim"})
	if err == nil || err.Error() != "could not add bad.zim to the library" {
		t.Fatalf("Rebuild: %v", err)
	}
	if m.Books() != 1 {
		t.Fatalf("Books() = %d, want 1", m.Books())
	}
	data, _ := os.ReadFile(lib)
	if !strings.Contains(string(data), "good.zim") {
		t.Fatalf("library file: %s", data)
	}
	if _, err := os.Stat(filepath.Join(filepath.Dir(lib), ".library.next.xml")); !errors.Is(err, os.ErrNotExist) {
		t.Fatal("the temporary library file was left behind")
	}

	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() { m.Run(ctx); close(done) }()
	deadline := time.Now().Add(5 * time.Second)
	for !m.Running() {
		if time.Now().After(deadline) {
			t.Fatal("kiwix-serve was not started")
		}
		time.Sleep(20 * time.Millisecond)
	}
	for { // let the script write its line
		if b, _ := os.ReadFile(log); strings.Contains(string(b), "serve ") || time.Now().After(deadline) {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	cancel()
	<-done
	calls, _ := os.ReadFile(log)
	tmp := filepath.Join(filepath.Dir(lib), ".library.next.xml")
	for _, want := range []string{
		"manage " + tmp + " add " + filepath.Join(dir, "good.zim"),
		"manage " + tmp + " add " + filepath.Join(dir, "bad.zim"),
		"serve --library " + lib + " --monitorLibrary --address 127.0.0.1 --port 18999 --nodatealiases --blockexternal --skipInvalid --threads 8 --searchLimit 50 --attachToProcess " + strconv.Itoa(os.Getpid()),
	} {
		if !strings.Contains(string(calls), want+"\n") {
			t.Errorf("missing call %q in:\n%s", want, calls)
		}
	}
}

// A kiwix-serve that cannot be started never counts as running.
func TestExecEngineThatCannotStart(t *testing.T) {
	dir := t.TempDir()
	manage := script(t, dir, "kiwix-manage", "exit 0")
	serve := filepath.Join(dir, "kiwix-serve")
	os.WriteFile(serve, []byte("not a program"), 0o644) // present, not executable
	m := &Manager{ServeBin: serve, ManageBin: manage, ZimDir: dir, Library: filepath.Join(dir, "library.xml"), Port: 18998}
	ctx, cancel := context.WithTimeout(context.Background(), 700*time.Millisecond)
	defer cancel()
	go m.Run(ctx)
	for ctx.Err() == nil {
		if m.Running() {
			t.Fatal("Running() is true for a kiwix-serve that could not be started")
		}
		time.Sleep(10 * time.Millisecond)
	}
}
