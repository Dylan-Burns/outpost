package jobs

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

var body = []byte(strings.Repeat("an archive's bytes ", 5000))

func sum(b []byte) string { s := sha256.Sum256(b); return hex.EncodeToString(s[:]) }

// A transfer done by the app is checked by the node like any download: wrong
// bytes are never installed (Review focus 1).
func TestTransferIsVerified(t *testing.T) {
	part := filepath.Join(t.TempDir(), "x.zim.part")
	d := NewDownloader("t")
	calls := 0
	d.Transfer = func(_ context.Context, url, partPath string, size int64, _ Progress) error {
		calls++
		if url != "https://example.org/x.zim" || partPath != part || size != int64(len(body)) {
			t.Errorf("Transfer got %q %q %d", url, partPath, size)
		}
		bad := append([]byte(nil), body...)
		bad[10] ^= 1
		return os.WriteFile(partPath, bad, 0o644)
	}
	err := d.Fetch(context.Background(), "https://example.org/x.zim", part, sum(body), int64(len(body)), nil)
	if !errors.Is(err, ErrChecksum) || calls != 1 {
		t.Fatalf("Fetch with a wrong transfer: %v after %d calls", err, calls)
	}
	if _, err := os.Stat(part); !errors.Is(err, os.ErrNotExist) {
		t.Fatal("the wrong bytes were kept")
	}
	// The right bytes pass.
	d.Transfer = func(_ context.Context, _, partPath string, _ int64, p Progress) error {
		p(int64(len(body)), int64(len(body)))
		return os.WriteFile(partPath, body, 0o644)
	}
	var seen int64
	if err := d.Fetch(context.Background(), "https://example.org/x.zim", part, sum(body), int64(len(body)), func(done, _ int64) { seen = done }); err != nil {
		t.Fatal(err)
	}
	if seen != int64(len(body)) {
		t.Fatalf("progress %d", seen)
	}
}

// A file the app already finished (while the node was not running) is not
// fetched again.
func TestTransferIsUsedOnceBytesAreThere(t *testing.T) {
	part := filepath.Join(t.TempDir(), "x.zim.part")
	os.WriteFile(part, body, 0o644)
	d := NewDownloader("t")
	d.Transfer = func(context.Context, string, string, int64, Progress) error {
		t.Fatal("Transfer called for a file already complete")
		return nil
	}
	if err := d.Fetch(context.Background(), "https://example.org/x.zim", part, sum(body), int64(len(body)), nil); err != nil {
		t.Fatal(err)
	}
}

// The app's transfer is held to the same rules: https only, and a file of
// unknown size no larger than allowed.
func TestTransferRules(t *testing.T) {
	part := filepath.Join(t.TempDir(), "m.gguf.part")
	d := NewDownloader("t")
	d.Transfer = func(_ context.Context, _, partPath string, _ int64, _ Progress) error {
		return os.WriteFile(partPath, body, 0o644)
	}
	if err := d.Fetch(context.Background(), "http://example.org/x.zim", part, sum(body), 0, nil); err == nil || !IsPermanent(err) {
		t.Fatalf("plain http: %v", err)
	}
	err := d.FetchUpTo(context.Background(), "https://example.org/m.gguf", part, sum(body), 100, nil)
	if err == nil || !IsPermanent(err) || !strings.Contains(err.Error(), "more data") {
		t.Fatalf("too large: %v", err)
	}
	if _, err := os.Stat(part); !errors.Is(err, os.ErrNotExist) {
		t.Fatal("the oversized file was kept")
	}
}

// What the app kept to resume a transfer goes once the file is checked.
func TestResumeDataIsCleared(t *testing.T) {
	part := filepath.Join(t.TempDir(), "x.zim.part")
	os.WriteFile(part+".resume", []byte("resume"), 0o644)
	os.WriteFile(part+".resume-url", []byte("https://example.org/x.zim"), 0o644)
	d := NewDownloader("t")
	d.Transfer = func(_ context.Context, _, partPath string, _ int64, _ Progress) error {
		return os.WriteFile(partPath, body, 0o644)
	}
	if err := d.Fetch(context.Background(), "https://example.org/x.zim", part, sum(body), int64(len(body)), nil); err != nil {
		t.Fatal(err)
	}
	for _, f := range []string{part + ".resume", part + ".resume-url"} {
		if _, err := os.Stat(f); !errors.Is(err, os.ErrNotExist) {
			t.Fatalf("%s was kept", filepath.Base(f))
		}
	}
}
