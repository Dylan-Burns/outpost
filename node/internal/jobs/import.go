package jobs

import (
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"syscall"
	"time"

	"github.com/Dylan-Burns/outpost/node/internal/catalog"
	"github.com/Dylan-Burns/outpost/node/internal/fsutil"
	"github.com/Dylan-Burns/outpost/node/internal/kiwix"
	"github.com/Dylan-Burns/outpost/node/internal/state"
)

// ImportedPrefix starts the id of an archive the person added from a file
// (the Apple app's "Open ZIM file"), rather than from the catalog.
const ImportedPrefix = "imported:"

// zimMagic is how every ZIM file starts.
var zimMagic = []byte{0x5A, 0x49, 0x4D, 0x04}

var unsafeName = regexp.MustCompile(`[^a-z0-9._-]+`)

// importedName is the file name an imported archive is kept under.
func importedName(src string) string {
	base := strings.ToLower(strings.TrimSuffix(filepath.Base(src), filepath.Ext(src)))
	base = strings.Trim(unsafeName.ReplaceAllString(base, "-"), "-.")
	if base == "" {
		base = "archive"
	}
	if len(base) > 100 {
		base = base[:100]
	}
	return base + ".zim"
}

// Import copies a ZIM file into the library and returns its id. A file that
// is not a ZIM archive, or that the library cannot open, is refused and
// nothing of it is kept.
func (m *Manager) Import(ctx context.Context, src string) (string, error) {
	m.init()
	// One at a time: two imports of one file must not both pass the check
	// that it is not there yet.
	m.importMu.Lock()
	defer m.importMu.Unlock()
	f, err := os.Open(src)
	if err != nil {
		return "", err
	}
	defer f.Close()
	head := make([]byte, 4)
	if _, err := io.ReadFull(f, head); err != nil || string(head) != string(zimMagic) {
		return "", errors.New("this file is not a ZIM archive")
	}
	st, err := f.Stat()
	if err != nil {
		return "", err
	}
	name := importedName(src)
	id := ImportedPrefix + name
	dest, err := fsutil.Within(m.Paths.Zim, name)
	if err != nil {
		return "", err
	}
	// A catalog file of the same name would share its download and its
	// place in the library.
	for _, it := range m.Catalog().Items {
		if it.File == name {
			return "", fmt.Errorf("an archive named %s is in the catalog: add it from Content instead", name)
		}
	}
	var have bool
	m.Store.View(func(s *state.State) { _, have = s.Installed[id] })
	if _, err := os.Stat(dest); have || err == nil {
		return "", errors.New("this archive is already in the library")
	}
	if err := m.checkSpace(st.Size()); err != nil {
		return "", err
	}
	part, err := fsutil.Within(m.Paths.Downloads, "import-"+name+".part")
	if err != nil {
		return "", err
	}
	if err := copyFile(ctx, f, part); err != nil {
		os.Remove(part)
		if errors.Is(err, syscall.ENOSPC) {
			return "", ErrDiskFull
		}
		return "", err
	}
	if err := os.Rename(part, dest); err != nil {
		os.Remove(part)
		return "", err
	}
	err = m.Store.Update(func(s *state.State) error {
		s.Installed[id] = state.Installed{ID: id, Kind: catalog.KindZim, File: name, Size: st.Size(), InstalledAt: time.Now()}
		return nil
	})
	if err != nil {
		os.Remove(dest)
		return "", err
	}
	// The library must be able to open it; if not, it goes again.
	if m.Kiwix != nil && m.Kiwix.Available() {
		var re *kiwix.RebuildError
		if err := m.Kiwix.Rebuild(ctx, m.installedZims()); errors.As(err, &re) && re.Has(name) {
			m.Store.Update(func(s *state.State) error { delete(s.Installed, id); return nil })
			os.Remove(dest)
			m.Kiwix.Rebuild(ctx, m.installedZims())
			return "", fmt.Errorf("the library could not open %s: it may be damaged or incomplete", filepath.Base(src))
		}
	}
	m.logf("imported %s", name)
	return id, nil
}

// installedZims lists the file names of the installed archives.
func (m *Manager) installedZims() []string {
	var files []string
	m.Store.View(func(s *state.State) {
		for _, in := range s.Installed {
			if in.Kind == catalog.KindZim {
				files = append(files, in.File)
			}
		}
	})
	sort.Strings(files)
	return files
}

func copyFile(ctx context.Context, from *os.File, to string) error {
	if _, err := from.Seek(0, io.SeekStart); err != nil {
		return err
	}
	out, err := os.OpenFile(to, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0o644)
	if err != nil {
		return err
	}
	buf := make([]byte, 1<<20)
	for {
		if err := ctx.Err(); err != nil {
			out.Close()
			return err
		}
		n, rerr := from.Read(buf)
		if n > 0 {
			if _, werr := out.Write(buf[:n]); werr != nil {
				out.Close()
				return werr
			}
		}
		if rerr == io.EOF {
			break
		}
		if rerr != nil {
			out.Close()
			return rerr
		}
	}
	if err := out.Sync(); err != nil {
		out.Close()
		return err
	}
	return out.Close()
}
