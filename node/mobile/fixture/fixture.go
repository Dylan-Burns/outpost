// Package fixture builds and serves a small Outpost world for the Apple
// app's end-to-end tests: a catalog signed with a key made for the test,
// one archive, the map's fonts and icons, a small planet map to cut from,
// and (when given) a model file. It is served over plain HTTP on 127.0.0.1;
// the node accepts that only in its test mode.
package fixture

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"sync/atomic"
	"time"

	"github.com/Dylan-Burns/outpost/node/mobile/internal/pmtiles"
)

// World is a running fixture.
type World struct {
	URL     string // e.g. http://127.0.0.1:51234
	Key     string // the test key's public half, one OpenSSH line
	dir     string
	srv     *http.Server
	offline atomic.Bool
}

// Offline makes every request fail from now on, as if the internet had gone.
func (w *World) Offline() { w.offline.Store(true) }

// Close stops serving.
func (w *World) Close() { w.srv.Close() }

// Start builds the world in dir from the archive at zim (and the model file
// at model, if not ""), and serves it on 127.0.0.1.
func Start(dir, zim, model string) (*World, error) {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return nil, err
	}
	w := &World{URL: "http://" + ln.Addr().String(), dir: dir}
	if err := w.build(zim, model); err != nil {
		ln.Close()
		return nil, err
	}
	files := http.FileServer(http.Dir(dir))
	w.srv = &http.Server{Handler: http.HandlerFunc(func(rw http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/offline" {
			w.Offline()
			io.WriteString(rw, "offline\n")
			return
		}
		if w.offline.Load() {
			// Like a network that has gone: the connection just ends.
			if hj, ok := rw.(http.Hijacker); ok {
				if c, _, err := hj.Hijack(); err == nil {
					c.Close()
					return
				}
			}
			http.Error(rw, "offline", http.StatusServiceUnavailable)
			return
		}
		files.ServeHTTP(rw, r)
	}), ReadHeaderTimeout: 10 * time.Second}
	go w.srv.Serve(ln)
	return w, nil
}

func (w *World) build(zim, model string) error {
	for _, d := range []string{"catalog/v1", "files", "builds"} {
		if err := os.MkdirAll(filepath.Join(w.dir, d), 0o755); err != nil {
			return err
		}
	}
	keyFile := filepath.Join(w.dir, "test_ed25519")
	os.Remove(keyFile)
	os.Remove(keyFile + ".pub")
	if out, err := exec.Command("ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "outpost-test", "-f", keyFile).CombinedOutput(); err != nil {
		return fmt.Errorf("ssh-keygen: %v: %s", err, out)
	}
	pub, err := os.ReadFile(keyFile + ".pub")
	if err != nil {
		return err
	}
	w.Key = strings.TrimSpace(string(pub))

	zimItem, err := w.copyIn(zim, "outpost-test_2026-12.zim")
	if err != nil {
		return err
	}
	zimItem["id"], zimItem["kind"], zimItem["title"] = "test-archive", "zim", "Outpost test archive"
	zimItem["book"], zimItem["publisher"], zimItem["license"] = "outpost-test", "Outpost", "CC0"

	assets, err := w.assets()
	if err != nil {
		return err
	}
	if err := os.WriteFile(filepath.Join(w.dir, "builds", "planet.pmtiles"), Planet(3), 0o644); err != nil {
		return err
	}
	items := []map[string]any{
		zimItem, assets,
		{"id": "map-world", "kind": "map-world", "title": "World overview", "size": 4096, "maxzoom": 2},
	}
	if model != "" {
		m, err := w.copyIn(model, "test-model.gguf")
		if err != nil {
			return err
		}
		m["id"], m["kind"], m["title"], m["model"] = "model-test", "model", "Test model", "test:15m"
		m["ramGB"], m["rank"], m["license"] = 1, 1, "MIT"
		items = append(items, m)
	}
	cat := map[string]any{
		"schema": 1, "sequence": time.Now().Unix(), "generated": time.Now().UTC().Format(time.RFC3339),
		"mapBuild": w.URL + "/builds/planet.pmtiles",
		"categories": []map[string]any{{
			"id": "medicine", "name": "Medicine & first aid", "description": "A test subject.", "icon": "medical",
			"kind": "tiered", "tiers": map[string][]string{"essential": {"test-archive"}, "standard": {"test-archive"}, "comprehensive": {"test-archive"}},
		}},
		"items": items,
	}
	data, err := json.MarshalIndent(cat, "", " ")
	if err != nil {
		return err
	}
	catFile := filepath.Join(w.dir, "catalog", "v1", "catalog.json")
	if err := os.WriteFile(catFile, data, 0o644); err != nil {
		return err
	}
	os.Remove(catFile + ".sig")
	if out, err := exec.Command("ssh-keygen", "-Y", "sign", "-q", "-f", keyFile, "-n", "outpost-catalog", catFile).CombinedOutput(); err != nil {
		return fmt.Errorf("signing the catalog: %v: %s", err, out)
	}
	return nil
}

// copyIn copies a file into files/ under name and describes it.
func (w *World) copyIn(src, name string) (map[string]any, error) {
	b, err := os.ReadFile(src)
	if err != nil {
		return nil, err
	}
	if err := os.WriteFile(filepath.Join(w.dir, "files", name), b, 0o644); err != nil {
		return nil, err
	}
	sum := sha256.Sum256(b)
	return map[string]any{"url": w.URL + "/files/" + name, "file": name, "sha256": hex.EncodeToString(sum[:]), "size": len(b)}, nil
}

// assets packs a minimal set of map fonts and icons, as the real one is laid out.
func (w *World) assets() (map[string]any, error) {
	files := map[string]string{
		"fonts/Noto Sans Regular/0-255.pbf": "",
		"sprites/v4/light.json":             "{}",
		"sprites/v4/light.png":              "png",
	}
	names := make([]string, 0, len(files))
	for n := range files {
		names = append(names, n)
	}
	sort.Strings(names)
	var buf bytes.Buffer
	gz := gzip.NewWriter(&buf)
	tw := tar.NewWriter(gz)
	for _, n := range names {
		body := files[n]
		if err := tw.WriteHeader(&tar.Header{Name: n, Mode: 0o644, Size: int64(len(body)), Typeflag: tar.TypeReg}); err != nil {
			return nil, err
		}
		tw.Write([]byte(body))
	}
	tw.Close()
	gz.Close()
	p := filepath.Join(w.dir, "files", "map-assets.tar.gz")
	if err := os.WriteFile(p, buf.Bytes(), 0o644); err != nil {
		return nil, err
	}
	item, err := w.copyIn(p, "map-assets.tar.gz")
	if err != nil {
		return nil, err
	}
	item["id"], item["kind"], item["title"] = "map-assets", "map-assets", "Map fonts and icons"
	return item, nil
}

// Planet builds a small clustered PMTiles archive, as the planet build is:
// every tile from zoom 0 to maxzoom, stored in tile-id order.
func Planet(maxzoom uint8) []byte {
	type tile struct {
		id   uint64
		data []byte
	}
	var tiles []tile
	for z := uint8(0); z <= maxzoom; z++ {
		n := uint32(1) << z
		for x := uint32(0); x < n; x++ {
			for y := uint32(0); y < n; y++ {
				tiles = append(tiles, tile{pmtiles.ZxyToID(z, x, y), []byte(fmt.Sprintf("tile %d/%d/%d", z, x, y))})
			}
		}
	}
	sort.Slice(tiles, func(a, b int) bool { return tiles[a].id < tiles[b].id })
	var data []byte
	var entries []pmtiles.EntryV3
	for _, tl := range tiles {
		entries = append(entries, pmtiles.EntryV3{TileID: tl.id, Offset: uint64(len(data)), Length: uint32(len(tl.data)), RunLength: 1})
		data = append(data, tl.data...)
	}
	root := pmtiles.SerializeEntries(entries, pmtiles.Gzip)
	meta, _ := pmtiles.SerializeMetadata(map[string]interface{}{"name": "test planet"}, pmtiles.Gzip)
	h := pmtiles.HeaderV3{
		SpecVersion: 3, Clustered: true, InternalCompression: pmtiles.Gzip, TileCompression: pmtiles.NoCompression,
		TileType: pmtiles.Mvt, MinZoom: 0, MaxZoom: maxzoom,
		MinLonE7: -1800000000, MinLatE7: -850000000, MaxLonE7: 1800000000, MaxLatE7: 850000000,
		AddressedTilesCount: uint64(len(tiles)), TileEntriesCount: uint64(len(tiles)), TileContentsCount: uint64(len(tiles)),
	}
	h.RootOffset = pmtiles.HeaderV3LenBytes
	h.RootLength = uint64(len(root))
	h.MetadataOffset = h.RootOffset + h.RootLength
	h.MetadataLength = uint64(len(meta))
	h.LeafDirectoryOffset = h.MetadataOffset + h.MetadataLength
	h.TileDataOffset = h.LeafDirectoryOffset
	h.TileDataLength = uint64(len(data))
	out := pmtiles.SerializeHeader(h)
	out = append(out, root...)
	out = append(out, meta...)
	return append(out, data...)
}
