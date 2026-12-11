package maps

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func TestExtractReportsAndChecks(t *testing.T) {
	out := filepath.Join(t.TempDir(), "region.pmtiles")
	ctx := context.Background()

	// A cutter that writes for a while: progress is reported, and it succeeds.
	var seen atomic.Int64
	slow := func(_ context.Context, build, geometry string, maxzoom int, out string) error {
		if build != "https://example.org/planet.pmtiles" || geometry != "g.json" || maxzoom != 9 {
			t.Errorf("cutter got %q %q %d", build, geometry, maxzoom)
		}
		if err := os.WriteFile(out, make([]byte, 100), 0o644); err != nil {
			return err
		}
		time.Sleep(1200 * time.Millisecond)
		if err := os.WriteFile(out, make([]byte, 200), 0o644); err != nil {
			return err
		}
		time.Sleep(1200 * time.Millisecond)
		return nil
	}
	if err := Extract(ctx, slow, "https://example.org/planet.pmtiles", "g.json", 9, out, func(n int64) { seen.Store(n) }); err != nil {
		t.Fatalf("Extract: %v", err)
	}
	if seen.Load() <= 0 {
		t.Fatal("progress was never reported")
	}

	// A cutter that fails: its half-written file is removed.
	failing := func(_ context.Context, _, _ string, _ int, out string) error {
		os.WriteFile(out, make([]byte, 500), 0o644)
		return errors.New("network went away")
	}
	err := Extract(ctx, failing, "b", "", 6, out, nil)
	if err == nil || !strings.Contains(err.Error(), "network went away") {
		t.Fatalf("want the cutter's error, got %v", err)
	}
	if _, statErr := os.Stat(out); !errors.Is(statErr, os.ErrNotExist) {
		t.Fatal("a failed cut left its file behind")
	}

	// A cutter that writes too little to be an archive.
	tiny := func(_ context.Context, _, _ string, _ int, out string) error {
		return os.WriteFile(out, make([]byte, 10), 0o644)
	}
	err = Extract(ctx, tiny, "b", "", 6, out, nil)
	if err == nil || !strings.Contains(err.Error(), "produced no archive") {
		t.Fatalf("want 'produced no archive', got %v", err)
	}
}

// Cancelling stops the wait even when the cutter is slow to notice.
func TestExtractStopsWhenCancelled(t *testing.T) {
	out := filepath.Join(t.TempDir(), "region.pmtiles")
	ctx, cancel := context.WithCancel(context.Background())
	stubborn := func(_ context.Context, _, _ string, _ int, out string) error {
		os.WriteFile(out, make([]byte, 500), 0o644)
		time.Sleep(3 * time.Second) // ignores ctx for a while
		return nil
	}
	go func() { time.Sleep(100 * time.Millisecond); cancel() }()
	start := time.Now()
	err := Extract(ctx, stubborn, "b", "", 6, out, nil)
	if !errors.Is(err, context.Canceled) {
		t.Fatalf("want context.Canceled, got %v", err)
	}
	if time.Since(start) > 4*time.Second {
		t.Fatal("Extract did not return after the cutter finished")
	}
	if _, statErr := os.Stat(out); !errors.Is(statErr, os.ErrNotExist) {
		t.Fatal("a cancelled cut left its file behind")
	}
}

// The pmtiles program is started exactly as the node has always started it.
func TestExecRunsThePMTilesProgram(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("the stand-in program is a shell script")
	}
	dir := t.TempDir()
	log := filepath.Join(dir, "calls.log")
	bin := filepath.Join(dir, "pmtiles")
	os.WriteFile(bin, []byte("#!/bin/sh\necho \"$*\" >> "+log+"\nhead -c 300 /dev/zero > \"$3\"\n"), 0o755)
	out := filepath.Join(dir, "r.pmtiles")
	if err := Extract(context.Background(), Exec(bin), "https://b/p.pmtiles", "g.json", 12, out, nil); err != nil {
		t.Fatal(err)
	}
	calls, _ := os.ReadFile(log)
	want := "extract https://b/p.pmtiles " + out + " --maxzoom=12 --download-threads=4 --region=g.json\n"
	if string(calls) != want {
		t.Fatalf("pmtiles was run with %q, want %q", calls, want)
	}
	err := Extract(context.Background(), Exec(filepath.Join(dir, "missing")), "b", "", 6, out, nil)
	if err == nil || err.Error() != "the pmtiles tool is not installed" {
		t.Fatalf("with no program: %v", err)
	}
	os.WriteFile(bin, []byte("#!/bin/sh\necho 'first line' >&2\necho 'fetch failed: 503' >&2\nexit 3\n"), 0o755)
	err = Extract(context.Background(), Exec(bin), "b", "", 6, out, nil)
	if err == nil || err.Error() != "pmtiles extract failed: exit status 3: fetch failed: 503" {
		t.Fatalf("with a failing program: %v", err)
	}
}
