package jobs

import (
	"context"
	"errors"
	"os"
	"sync"
	"sync/atomic"
	"testing"

	"github.com/Dylan-Burns/outpost/node/internal/state"
)

// In the app the system holds what has arrived of a download, not the .part
// file. Resuming it after a relaunch asks for room only for the rest: the
// space already used by what arrived is not asked for twice.
func TestResumedTransferNeedsRoomOnlyForTheRest(t *testing.T) {
	f := newFixture(t)
	withLibrary(f)
	size := f.m.Catalog().Item("good").Size
	f.m.Reserve = 1 << 20
	f.m.Free = func(string) (uint64, uint64, error) { return uint64(size/2 + f.m.Reserve), 1 << 40, nil }
	f.m.DL.HeldBy = func(string) int64 { return size/2 + 1 }
	var called atomic.Bool
	f.m.DL.Transfer = func(context.Context, string, string, int64, Progress) error {
		called.Store(true)
		return errPermanent{errors.New("stop here")}
	}
	f.m.Enqueue("good", "install")
	j := f.waitJob(t, "good", "install", state.JobFailed)
	if !called.Load() {
		t.Fatalf("the resumed download was refused before it started: %q", j.Error)
	}
}

// Removing an item whose download the system is still doing (or keeps to
// resume) stops it and frees what it holds.
func TestRemoveDiscardsTheSystemsTransfer(t *testing.T) {
	f := newFixture(t)
	withLibrary(f)
	var mu sync.Mutex
	var discarded []string
	f.m.DL.Discard = func(part string) { mu.Lock(); discarded = append(discarded, part); mu.Unlock() }
	f.m.Enqueue("good", "remove")
	f.waitJob(t, "good", "remove", state.JobDone)
	mu.Lock()
	defer mu.Unlock()
	if len(discarded) != 1 || discarded[0] == "" {
		t.Fatalf("discarded %v, want the item's .part", discarded)
	}
	if _, err := os.Stat(discarded[0]); !errors.Is(err, os.ErrNotExist) {
		t.Fatal("the .part is still there")
	}
}
