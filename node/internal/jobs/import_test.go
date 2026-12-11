package jobs

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"syscall"
	"testing"

	"github.com/Dylan-Burns/outpost/node/internal/catalog"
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

// The app's transfer reports a full device in words, not as ENOSPC: the
// node still recognises it, and also when the device is simply out of room
// whatever the error says.
func TestDiskFullFromTheApp(t *testing.T) {
	f := newFixture(t)
	withLibrary(f)
	f.m.DL.Transfer = func(context.Context, string, string, int64, Progress) error {
		return errors.New("not enough disk space on this device")
	}
	f.m.Enqueue("good", "install")
	if j := f.waitJob(t, "good", "install", state.JobFailed); !strings.Contains(j.Error, "Remove something under Content") || j.Attempts != 1 {
		t.Fatalf("job error %q after %d attempts, want the disk-full message at once", j.Error, j.Attempts)
	}
	g := newFixture(t)
	withLibrary(g)
	g.m.DL.Transfer = func(context.Context, string, string, int64, Progress) error {
		return errors.New("The operation couldn’t be completed.")
	}
	var calls atomic.Int32
	g.m.Free = func(string) (uint64, uint64, error) {
		if calls.Add(1) == 1 {
			return 1 << 30, 1 << 30, nil // room before the download starts
		}
		return 0, 1 << 30, nil // none after it failed
	}
	g.m.Reserve = 1 << 20
	g.m.Enqueue("good", "install")
	if j := g.waitJob(t, "good", "install", state.JobFailed); !strings.Contains(j.Error, "Remove something under Content") || j.Attempts != 1 {
		t.Fatalf("job error %q after %d attempts with no room left", j.Error, j.Attempts)
	}
}

// A file the person adds cannot take the name of a catalog file: the two
// would share a download and a place in the library.
func TestImportRefusesACatalogName(t *testing.T) {
	f := newFixture(t)
	withLibrary(f)
	if _, err := f.m.Import(context.Background(), zimFile(t, "good_2026-01.zim")); err == nil || !strings.Contains(err.Error(), "catalog") {
		t.Fatalf("importing a catalog file's name: %v", err)
	}
}

// Two imports of the same file at once: one is added, the other is told.
func TestImportTwiceAtOnce(t *testing.T) {
	f := newFixture(t)
	withLibrary(f)
	src := zimFile(t, "twice.zim")
	errs := make(chan error, 2)
	for i := 0; i < 2; i++ {
		go func() { _, err := f.m.Import(context.Background(), src); errs <- err }()
	}
	a, b := <-errs, <-errs
	if (a == nil) == (b == nil) {
		t.Fatalf("both or neither succeeded: %v / %v", a, b)
	}
}

// Another archive the library cannot open does not make a good import fail.
func TestImportWithAnotherBrokenArchive(t *testing.T) {
	f := newFixture(t)
	withLibrary(f)
	// Its name contains the new one's ("broken-a.zim" holds "a.zim").
	os.WriteFile(filepath.Join(f.m.Paths.Zim, "broken-a.zim"), []byte("x"), 0o644)
	f.m.Store.Update(func(s *state.State) error {
		s.Installed["imported:broken-a.zim"] = state.Installed{ID: "imported:broken-a.zim", Kind: "zim", File: "broken-a.zim"}
		return nil
	})
	if _, err := f.m.Import(context.Background(), zimFile(t, "a.zim")); err != nil {
		t.Fatalf("a good import failed because of another archive: %v", err)
	}
}

// On a computer (no app transfers) a passing network error with little
// space left is retried as before; the download is kept to resume.
func TestLowSpaceOnAComputerStillRetries(t *testing.T) {
	f := newFixture(t)
	f.fails.Store(2) // two 503s, then the file
	var calls atomic.Int32
	f.m.Free = func(string) (uint64, uint64, error) {
		if calls.Add(1) == 1 {
			return 1 << 30, 1 << 30, nil
		}
		return 0, 1 << 30, nil
	}
	f.m.Reserve = 1 << 20
	f.m.Enqueue("good", "install")
	j := f.waitJob(t, "good", "install", state.JobDone, state.JobFailed)
	if j.Attempts < 2 {
		t.Fatalf("a network error on a computer failed at once (%q); it should be tried again", j.Error)
	}
}

// A map region cut that fills the device says so, at once.
func TestMapCutWhenTheDiskFills(t *testing.T) {
	f := newFixture(t)
	withLibrary(f)
	f.m.Extract = func(_ context.Context, _, _ string, _ int, out string) error {
		os.WriteFile(out, make([]byte, 50), 0o644)
		return fmt.Errorf("write %s: %w", out, syscall.ENOSPC)
	}
	f.addWorld(t)
	f.m.Enqueue("world", "install")
	j := f.waitJob(t, "world", "install", state.JobFailed)
	if !strings.Contains(j.Error, "Remove something under Content") || j.Attempts != 1 {
		t.Fatalf("job error %q after %d attempts", j.Error, j.Attempts)
	}
}

// addWorld gives the fixture's catalog a world map and a planet to cut it from.
func (f *fixture) addWorld(t *testing.T) {
	t.Helper()
	c := *f.m.Catalog()
	c.Items = append(append([]catalog.Item(nil), c.Items...), catalog.Item{ID: "world", Kind: catalog.KindMapWorld, Title: "World", Size: 100, MaxZoom: 2})
	c.MapBuild = "https://example.invalid/planet.pmtiles"
	parsed := mustIndex(t, &c)
	f.m.Catalog = func() *catalog.Catalog { return parsed }
}
