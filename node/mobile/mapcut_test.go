package mobile

import (
	"bytes"
	"context"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/Dylan-Burns/outpost/node/mobile/internal/pmtiles"
)

// The map cutter inside the app cuts from a planet build served over HTTP,
// as the pmtiles program does on a computer.
func TestCutFromAPlanetOverHTTP(t *testing.T) {
	planet := testPlanet(t, 3)
	var ranges int
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Range") != "" {
			ranges++
		}
		http.ServeContent(w, r, "planet.pmtiles", time.Time{}, bytes.NewReader(planet))
	}))
	defer srv.Close()
	out := filepath.Join(t.TempDir(), "world.pmtiles")
	if err := cutMap(nil)(context.Background(), srv.URL+"/builds/planet.pmtiles", "", 1, out); err != nil {
		t.Fatalf("cut: %v", err)
	}
	got, err := os.ReadFile(out)
	if err != nil {
		t.Fatal(err)
	}
	if len(got) < 127 || string(got[:7]) != "PMTiles" || got[7] != 3 {
		t.Fatalf("the cut is not a PMTiles v3 archive (%d bytes)", len(got))
	}
	h, err := pmtiles.DeserializeHeader(got[:pmtiles.HeaderV3LenBytes])
	if err != nil || h.MaxZoom != 1 || h.AddressedTilesCount != 5 {
		t.Fatalf("cut to zoom 1 holds max zoom %d and %d tiles (%v), want 1 and 5", h.MaxZoom, h.AddressedTilesCount, err)
	}
	if ranges == 0 {
		t.Fatal("the planet was not read with range requests")
	}
}
