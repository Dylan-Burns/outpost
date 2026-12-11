package pmtiles

import (
	"bytes"
	"context"
	"encoding/binary"
	"io"
	"log"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"
)

// The map cutter runs inside the phone app, where a panic or a runaway
// allocation ends the whole app. Whatever a map server sends, it must come
// back as an error.

func TestADirectoryClaimingTooManyEntriesIsRefused(t *testing.T) {
	var b bytes.Buffer
	tmp := make([]byte, binary.MaxVarintLen64)
	b.Write(tmp[:binary.PutUvarint(tmp, 1<<40)]) // a trillion entries, in a few bytes
	b.Write([]byte{1, 2, 3})
	done := make(chan error, 1)
	go func() {
		defer func() {
			if p := recover(); p != nil {
				done <- nil
				t.Errorf("panicked: %v", p)
			}
		}()
		_, err := DeserializeEntries(&b, NoCompression)
		done <- err
	}()
	select {
	case err := <-done:
		if err == nil && !t.Failed() {
			t.Error("a directory that cannot hold its entries was accepted")
		}
	case <-time.After(5 * time.Second):
		t.Fatal("still reading a directory that cannot hold its entries")
	}
}

func TestAnUnknownCompressionIsAnError(t *testing.T) {
	defer func() {
		if p := recover(); p != nil {
			t.Errorf("panicked: %v", p)
		}
	}()
	if _, err := DeserializeEntries(bytes.NewBuffer([]byte{0}), Compression(9)); err == nil {
		t.Error("an unknown compression was accepted")
	}
}

func TestAShortArchiveIsAnErrorNotAPanic(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.ServeContent(w, r, "x.pmtiles", time.Time{}, strings.NewReader("PMTiles"))
	}))
	defer srv.Close()
	defer func() {
		if p := recover(); p != nil {
			t.Errorf("panicked: %v", p)
		}
	}()
	Client = srv.Client()
	defer func() { Client = http.DefaultClient }()
	out := filepath.Join(t.TempDir(), "out.pmtiles")
	err := Extract(context.Background(), log.New(io.Discard, "", 0), srv.URL, "x.pmtiles", -1, 5, "", "0,0,1,1", out, 1, 0.05, false)
	if err == nil {
		t.Error("a 7-byte archive was accepted")
	}
}

// A count under the limit still must not reserve memory for entries the
// data does not hold (second review).
func TestAClaimedCountReservesNothingUpFront(t *testing.T) {
	var b bytes.Buffer
	tmp := make([]byte, binary.MaxVarintLen64)
	b.Write(tmp[:binary.PutUvarint(tmp, maxDirectoryBytes/4)])
	b.Write([]byte{1, 2, 3})
	var before, after runtime.MemStats
	runtime.ReadMemStats(&before)
	_, err := DeserializeEntries(&b, NoCompression)
	runtime.ReadMemStats(&after)
	if err == nil {
		t.Error("a directory that cannot hold its entries was accepted")
	}
	if grew := after.TotalAlloc - before.TotalAlloc; grew > 4<<20 {
		t.Errorf("reserved %d MB for a 13-byte directory", grew>>20)
	}
}
