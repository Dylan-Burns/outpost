package server

import (
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
)

// sendfileSpy is a response writer that, like a real connection, takes a
// fast path when handed a reader, and notes whether that reader is a file.
type sendfileSpy struct {
	*httptest.ResponseRecorder
	gotFile bool
}

func (s *sendfileSpy) ReadFrom(r io.Reader) (int64, error) {
	inner := r
	if lr, ok := r.(*io.LimitedReader); ok {
		inner = lr.R
	}
	if _, ok := inner.(*os.File); ok {
		s.gotFile = true
	}
	return io.Copy(s.ResponseRecorder, struct{ io.Reader }{r})
}

// The Mac app's sandbox lets the node open its maps but refuses sendfile(2)
// on them: the headers went out and the body never came, so the map stayed
// blank. Files are copied instead, which is just as quick for map tiles.
func TestMapFilesAreNotHandedToSendfile(t *testing.T) {
	dir := t.TempDir()
	maps, assets := filepath.Join(dir, "maps"), filepath.Join(dir, "assets")
	os.MkdirAll(maps, 0o755)
	os.MkdirAll(filepath.Join(assets, "sprites"), 0o755)
	os.WriteFile(filepath.Join(maps, "a.pmtiles"), []byte("PMTILES-DATA-0123456789"), 0o644)
	os.WriteFile(filepath.Join(assets, "sprites", "dark.json"), []byte(`{"x":1}`), 0o644)
	s := &Server{MapsDir: maps, AssetsDir: assets}

	for _, c := range []struct {
		name, rng, want string
		serve           func(w http.ResponseWriter, r *http.Request)
		path, key, val  string
	}{
		{"whole map", "", "PMTILES-DATA-0123456789", s.handleMapFile, "/maps/files/a.pmtiles", "file", "a.pmtiles"},
		{"part of a map", "bytes=8-11", "DATA", s.handleMapFile, "/maps/files/a.pmtiles", "file", "a.pmtiles"},
		{"an asset", "", `{"x":1}`, s.handleMapAsset, "/maps/assets/sprites/dark.json", "path", "sprites/dark.json"},
	} {
		r := httptest.NewRequest("GET", c.path, nil)
		r.SetPathValue(c.key, c.val)
		if c.rng != "" {
			r.Header.Set("Range", c.rng)
		}
		w := &sendfileSpy{ResponseRecorder: httptest.NewRecorder()}
		c.serve(w, r)
		if w.Body.String() != c.want {
			t.Errorf("%s: body %q, want %q", c.name, w.Body.String(), c.want)
		}
		if w.gotFile {
			t.Errorf("%s: the file itself went to the connection, which would use sendfile", c.name)
		}
	}
}
