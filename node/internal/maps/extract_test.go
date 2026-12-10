package maps

import (
	"context"
	"errors"
	"os"
	"path/filepath"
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
