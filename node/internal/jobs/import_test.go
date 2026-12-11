package jobs

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"

	"github.com/Dylan-Burns/outpost/node/internal/kiwix"
	"github.com/Dylan-Burns/outpost/node/internal/state"
)

// libraryEngine stands in for the library: it opens any file whose name
// does not contain "broken".
type libraryEngine struct{ books []string }

func (l *libraryEngine) SetBooks(_ context.Context, paths []string) (int, error) {
	l.books = nil
	var bad []string
	for _, p := range paths {
		if strings.Contains(filepath.Base(p), "broken") {
			bad = append(bad, filepath.Base(p))
		} else {
			l.books = append(l.books, filepath.Base(p))
		}
	}
	if len(bad) > 0 {
		return len(l.books), &kiwix.OpenError{Files: bad}
	}
	return len(l.books), nil
}

func (l *libraryEngine) Serve(ctx context.Context, _ int, ready func()) error {
	ready()
	<-ctx.Done()
	return ctx.Err()
}

// zimFile writes a file that starts like a ZIM archive.
func zimFile(t *testing.T, name string) string {
	t.Helper()
	p := filepath.Join(t.TempDir(), name)
	if err := os.WriteFile(p, append([]byte{0x5A, 0x49, 0x4D, 0x04}, make([]byte, 4096)...), 0o644); err != nil {
		t.Fatal(err)
	}
	return p
}

func withLibrary(f *fixture) *libraryEngine {
	eng := &libraryEngine{}
	f.m.Kiwix = &kiwix.Manager{ZimDir: f.m.Paths.Zim, Library: filepath.Join(f.dir, "library.xml"), Engine: eng}
	return eng
}

func TestImportAddsAnArchive(t *testing.T) {
	f := newFixture(t)
	eng := withLibrary(f)
	id, err := f.m.Import(context.Background(), zimFile(t, "Field Manual.zim"))
	if err != nil {
		t.Fatal(err)
	}
	if id != ImportedPrefix+"field-manual.zim" {
		t.Fatalf("id %q", id)
	}
	if _, err := os.Stat(filepath.Join(f.m.Paths.Zim, "field-manual.zim")); err != nil {
		t.Fatal("the archive was not copied into the library folder")
	}
	if len(eng.books) != 1 || eng.books[0] != "field-manual.zim" {
		t.Fatalf("the library serves %v", eng.books)
	}
	if _, err := f.m.Import(context.Background(), zimFile(t, "field manual.zim")); err == nil || !strings.Contains(err.Error(), "already") {
		t.Fatalf("importing it again: %v", err)
	}
}

// Review focus 5: a file that is not a ZIM archive, or one the library
// cannot open, is refused and nothing is left behind.
func TestImportRefusesWhatIsNotAnArchive(t *testing.T) {
	f := newFixture(t)
	withLibrary(f)
	text := filepath.Join(t.TempDir(), "notes.zim")
	os.WriteFile(text, []byte("just some text, renamed"), 0o644)
	if _, err := f.m.Import(context.Background(), text); err == nil || !strings.Contains(err.Error(), "not a ZIM archive") {
		t.Fatalf("a text file: %v", err)
	}
	if _, err := f.m.Import(context.Background(), zimFile(t, "broken.zim")); err == nil || !strings.Contains(err.Error(), "could not open") {
		t.Fatalf("an archive the library cannot open: %v", err)
	}
	entries, _ := os.ReadDir(f.m.Paths.Zim)
	if len(entries) != 0 {
		t.Fatalf("left behind: %v", entries)
	}
	f.m.Store.View(func(s *state.State) {
		if len(s.Installed) != 0 {
			t.Fatalf("recorded: %v", s.Installed)
		}
	})
}

func TestImportRefusesWhenFull(t *testing.T) {
	f := newFixture(t)
	withLibrary(f)
	f.m.Free = func(string) (uint64, uint64, error) { return 10, 1 << 30, nil }
	if _, err := f.m.Import(context.Background(), zimFile(t, "a.zim")); err == nil || !strings.Contains(err.Error(), "not enough disk space") {
		t.Fatalf("importing with no room: %v", err)
	}
}

// An archive the person added themselves is theirs: changing what is chosen
// from the catalog, or a new catalog, never takes it away.
func TestImportedArchiveSurvivesTheSelection(t *testing.T) {
	f := newFixture(t)
	withLibrary(f)
	id, err := f.m.Import(context.Background(), zimFile(t, "mine.zim"))
	if err != nil {
		t.Fatal(err)
	}
	if err := f.m.Apply([]string{"good"}); err != nil {
		t.Fatal(err)
	}
	f.m.Store.View(func(s *state.State) {
		for _, j := range s.Jobs {
			if j.ItemID == id {
				t.Fatalf("a job was queued for the imported archive: %+v", j)
			}
		}
	})
	// It can still be removed on purpose.
	if err := f.m.Enqueue(id, "remove"); err != nil {
		t.Fatal(err)
	}
	f.waitJob(t, id, "remove", state.JobDone)
	if _, err := os.Stat(filepath.Join(f.m.Paths.Zim, "mine.zim")); !errors.Is(err, os.ErrNotExist) {
		t.Fatal("the removed archive is still there")
	}
}

// Review focus 2: the device fills up while an archive downloads. The job
// fails with a plain message, nothing half-done is kept, and the node can
// start again.
func TestInstallWhenTheDiskFills(t *testing.T) {
	f := newFixture(t)
	withLibrary(f)
	f.m.DL.Transfer = func(_ context.Context, _, partPath string, _ int64, _ Progress) error {
		os.WriteFile(partPath, make([]byte, 100), 0o644)
		return fmt.Errorf("write %s: %w", partPath, syscall.ENOSPC)
	}
	if err := f.m.Enqueue("good", "install"); err != nil {
		t.Fatal(err)
	}
	j := f.waitJob(t, "good", "install", state.JobFailed)
	if !strings.Contains(j.Error, "not enough disk space") {
		t.Fatalf("job error %q", j.Error)
	}
	for _, d := range []string{f.m.Paths.Zim, f.m.Paths.Downloads} {
		if entries, _ := os.ReadDir(d); len(entries) != 0 {
			t.Fatalf("left in %s: %v", d, entries)
		}
	}
	if _, err := state.Open(filepath.Join(f.dir, "state.json")); err != nil {
		t.Fatalf("the state cannot be read after the failure: %v", err)
	}
}
