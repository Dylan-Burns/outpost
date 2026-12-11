// Package fsutil holds small filesystem helpers shared by the node.
package fsutil

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
)

// WriteFileAtomic writes data to path via a temporary file, fsync and rename,
// so a power cut leaves either the old or the new content, never a mix.
func WriteFileAtomic(path string, data []byte, perm os.FileMode) error {
	dir := filepath.Dir(path)
	f, err := os.CreateTemp(dir, "."+filepath.Base(path)+".tmp-*")
	if err != nil {
		return err
	}
	tmp := f.Name()
	cleanup := func() { os.Remove(tmp) }
	if _, err := f.Write(data); err != nil {
		f.Close()
		cleanup()
		return err
	}
	if err := f.Chmod(perm); err != nil {
		f.Close()
		cleanup()
		return err
	}
	if err := f.Sync(); err != nil {
		f.Close()
		cleanup()
		return err
	}
	if err := f.Close(); err != nil {
		cleanup()
		return err
	}
	if err := Rename(tmp, path); err != nil {
		cleanup()
		return err
	}
	SyncDir(dir)
	return nil
}

// SyncDir fsyncs a directory so a rename inside it is durable. Errors are
// ignored: some filesystems do not support syncing directories.
func SyncDir(dir string) {
	if d, err := os.Open(dir); err == nil {
		d.Sync()
		d.Close()
	}
}

// Rename is os.Rename for a file something else may be reading. Windows
// refuses to replace a file while another program holds it open (a virus
// scanner looking at a file just written, kiwix-serve rereading its library),
// so there the rename is tried again for a few seconds before it is given up.
func Rename(from, to string) error {
	return retryBusy(func() error { return os.Rename(from, to) })
}

// Remove is os.Remove with the same patience as Rename.
func Remove(path string) error {
	return retryBusy(func() error { return os.Remove(path) })
}

// RemoveAll is os.RemoveAll with the same patience as Rename.
func RemoveAll(path string) error {
	return retryBusy(func() error { return os.RemoveAll(path) })
}

// SafeName reports whether name is a plain file name (no separators, no
// traversal, no hidden-file tricks) built from a conservative alphabet, and
// not one that Windows reads as a device or quietly renames.
func SafeName(name string) bool {
	if name == "" || len(name) > 200 || name == "." || name == ".." || strings.HasPrefix(name, ".") {
		return false
	}
	// Windows drops a trailing dot, and opens "nul", "con.zim" or "com1.txt"
	// as the device whatever folder they are asked for in.
	if strings.HasSuffix(name, ".") || deviceName(name) {
		return false
	}
	for _, r := range name {
		switch {
		case r >= 'a' && r <= 'z', r >= 'A' && r <= 'Z', r >= '0' && r <= '9':
		case r == '-' || r == '_' || r == '.':
		default:
			return false
		}
	}
	return true
}

// Within joins base and name and guarantees the result stays inside base.
func Within(base, name string) (string, error) {
	if !SafeName(name) {
		return "", errors.New("unsafe file name")
	}
	p := filepath.Join(base, name)
	if filepath.Dir(p) != filepath.Clean(base) {
		return "", errors.New("path escapes its directory")
	}
	return p, nil
}

// deviceName reports whether Windows would take name for a device: one of its
// reserved words, alone or before the first dot.
func deviceName(name string) bool {
	stem, _, _ := strings.Cut(name, ".")
	stem = strings.ToLower(stem)
	switch stem {
	case "con", "prn", "aux", "nul", "conin$", "conout$":
		return true
	}
	if len(stem) == 4 && (strings.HasPrefix(stem, "com") || strings.HasPrefix(stem, "lpt")) {
		return stem[3] >= '0' && stem[3] <= '9'
	}
	return false
}

var freeSpace atomic.Pointer[func(path string) (uint64, bool)]

// SetFreeSpace has DiskSpace report free space as f counts it, when f can
// tell: the Apple app counts as iOS does for downloads the person asked for,
// including space the system would free on request. nil goes back to the
// filesystem's own count.
func SetFreeSpace(f func(path string) (uint64, bool)) {
	if f == nil {
		freeSpace.Store(nil)
		return
	}
	freeSpace.Store(&f)
}

// DiskSpace reports the bytes free for the node's files and the total size
// of the filesystem holding path.
func DiskSpace(path string) (free, total uint64, err error) {
	free, total, err = diskSpace(path)
	if err != nil {
		return free, total, err
	}
	if f := freeSpace.Load(); f != nil {
		if n, ok := (*f)(path); ok {
			free = n
		}
	}
	return free, total, nil
}
