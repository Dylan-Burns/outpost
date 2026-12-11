package fsutil

import (
	"os"
	"path/filepath"
	"runtime"
	"testing"
)

func TestSafeName(t *testing.T) {
	good := []string{"wikipedia_en_top_maxi_2026-01.zim", "map-us-ca.pmtiles", "a", "console.zim", "com.zim", "com10.zim", "null"}
	bad := []string{"", ".", "..", "../x", "a/b", ".hidden", "a b", "a\x00b", "é.zim", "a\\b",
		"nul", "NUL", "con.zim", "Aux.pmtiles", "com1", "LPT9.txt", "trailing.", "a:b", "C:x"}
	for _, g := range good {
		if !SafeName(g) {
			t.Errorf("%q should be safe", g)
		}
	}
	for _, b := range bad {
		if SafeName(b) {
			t.Errorf("%q should be unsafe", b)
		}
	}
}

func TestWriteFileAtomic(t *testing.T) {
	dir := t.TempDir()
	p := filepath.Join(dir, "state.json")
	if err := WriteFileAtomic(p, []byte("one"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := WriteFileAtomic(p, []byte("two"), 0o600); err != nil {
		t.Fatal(err)
	}
	b, _ := os.ReadFile(p)
	if string(b) != "two" {
		t.Fatalf("got %q", b)
	}
	st, _ := os.Stat(p)
	// Windows keeps no owner/group/other bits; there the folder's access list
	// is what keeps the file private.
	if runtime.GOOS != "windows" && st.Mode().Perm() != 0o600 {
		t.Fatalf("perm %v", st.Mode().Perm())
	}
	ents, _ := os.ReadDir(dir)
	if len(ents) != 1 {
		t.Fatalf("temp files left behind: %v", ents)
	}
}

func TestDiskSpace(t *testing.T) {
	free, total, err := DiskSpace(t.TempDir())
	if err != nil || total == 0 || free > total {
		t.Fatalf("free=%d total=%d err=%v", free, total, err)
	}
}

// The Apple app reports free space as iOS counts it for downloads the person
// asked for (space the system would free on request included); statfs does
// not count that.
func TestFreeSpaceFromTheHost(t *testing.T) {
	dir := t.TempDir()
	_, total, _ := DiskSpace(dir)
	SetFreeSpace(func(string) (uint64, bool) { return 123, true })
	t.Cleanup(func() { SetFreeSpace(nil) })
	free, total2, err := DiskSpace(dir)
	if err != nil || free != 123 || total2 != total {
		t.Fatalf("free %d total %d (want 123, %d): %v", free, total2, total, err)
	}
	SetFreeSpace(func(string) (uint64, bool) { return 0, false })
	if free, _, _ := DiskSpace(dir); free == 123 {
		t.Fatal("a host that cannot tell still overrode statfs")
	}
}
