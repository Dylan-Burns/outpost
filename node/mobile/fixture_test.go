package mobile

import (
	"io"
	"net/http"
	"os"
	"path/filepath"
	"testing"

	"github.com/Dylan-Burns/outpost/node/mobile/fixture"
)

// httpHost is the fake app with downloads that really download.
type httpHost struct{ *fakeHost }

func (h httpHost) Transfer(url, partPath string, size int64, sink ProgressSink) error {
	resp, err := http.Get(url)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	f, err := os.Create(partPath)
	if err != nil {
		return err
	}
	n, err := io.Copy(f, resp.Body)
	f.Close()
	sink.Progress(n, n)
	return err
}

// The node in test mode takes its catalog from the fixture, signed with the
// fixture's key, and installs what it offers from 127.0.0.1.
func TestStartWithATestCatalog(t *testing.T) {
	w, err := fixture.Start(t.TempDir(), "../../app/OutpostTests/Fixtures/small.zim", "")
	if err != nil {
		t.Fatal(err)
	}
	defer w.Close()
	host := httpHost{&fakeHost{}}
	dir := t.TempDir()
	n, err := Start(&Config{DataDir: dir, Version: "test", Site: w.URL, TestKey: w.Key, DeviceKind: "iPhone", MemBytes: 6 << 30}, host)
	if err != nil {
		t.Fatal(err)
	}
	defer n.Stop()
	code, cat, _ := get(t, n, n.DashboardURL()+"/api/catalog")
	items := cat["catalog"].(map[string]any)["items"].([]any)
	if code != 200 || len(items) != 3 {
		t.Fatalf("catalog: %d, %d items", code, len(items))
	}
	body := `{"nodeName":"T","apps":{"library":true,"maps":true,"assistant":false},"selection":{"wikipedia":"","tiers":{"medicine":"essential"},"regions":[],"models":[],"extra":["map-assets","map-world"]}}`
	if code := post(t, n, "/api/setup/complete", body); code != 200 {
		t.Fatalf("setup: %d", code)
	}
	waitFor(t, func() bool {
		_, jobs, _ := get(t, n, n.DashboardURL()+"/api/jobs")
		list, _ := jobs["jobs"].([]any)
		done := 0
		for _, j := range list {
			st := j.(map[string]any)["state"]
			if st == "failed" {
				t.Fatalf("a job failed: %v", j)
			}
			if st == "done" {
				done++
			}
		}
		return done == 3
	}, "the three installs")
	if _, err := os.Stat(filepath.Join(dir, "content", "maps", "map-world.pmtiles")); err != nil {
		t.Fatal("the world map was not cut")
	}
	waitFor(t, func() bool {
		host.mu.Lock()
		defer host.mu.Unlock()
		return len(host.sets) > 0 && filepath.Base(host.sets[len(host.sets)-1]) == "outpost-test_2026-12.zim"
	}, "the library to serve the archive")

	// The internet goes, and the app starts again: everything is still there.
	w.Offline()
	n.Stop()
	host2 := httpHost{&fakeHost{}}
	n2, err := Start(&Config{DataDir: dir, Version: "test", Site: w.URL, TestKey: w.Key, DeviceKind: "iPhone"}, host2)
	if err != nil {
		t.Fatalf("starting again offline: %v", err)
	}
	defer n2.Stop()
	waitFor(t, func() bool {
		host2.mu.Lock()
		defer host2.mu.Unlock()
		return len(host2.sets) > 0 && filepath.Base(host2.sets[len(host2.sets)-1]) == "outpost-test_2026-12.zim"
	}, "the library to serve the archive after starting again offline")
}
