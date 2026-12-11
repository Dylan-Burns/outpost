package kiwix

import (
	"context"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"
)

// In the Apple app the library engine serves everything under a secret
// root, so other apps on the device cannot read it. The node's own requests
// carry the root, and the paths it hands on do not.
func TestRootIsAddedAndRemoved(t *testing.T) {
	const root = "/k0123456789abcdef"
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !strings.HasPrefix(r.URL.Path, root+"/") {
			http.NotFound(w, r)
			return
		}
		switch strings.TrimPrefix(r.URL.Path, root) {
		case "/catalog/v2/entries":
			w.Write([]byte(`<feed><entry><title>Water</title><name>water</name><link type="text/html" href="` + root + `/content/water_2026-01"/></entry></feed>`))
		case "/search":
			w.Write([]byte(`<rss><channel><item><title>Boiling</title><link>` + root + `/content/water_2026-01/A/Boiling</link><description>boil</description><book><title>Water</title></book></item></channel></rss>`))
		default:
			http.NotFound(w, r)
		}
	}))
	defer srv.Close()
	port, _ := strconv.Atoi(srv.URL[strings.LastIndexByte(srv.URL, ':')+1:])
	m := &Manager{Port: port, Root: root}
	books, err := m.Catalog(context.Background())
	if err != nil || len(books) != 1 || books[0].Content != "water_2026-01" {
		t.Fatalf("catalog: %+v %v", books, err)
	}
	res, _, err := m.SearchIn(context.Background(), "boil", nil, 0, 10)
	if err != nil || len(res) != 1 || res[0].Path != "/content/water_2026-01/A/Boiling" {
		t.Fatalf("search: %+v %v", res, err)
	}
}
