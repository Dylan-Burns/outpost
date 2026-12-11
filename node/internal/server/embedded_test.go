package server

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"regexp"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/Dylan-Burns/outpost/node/internal/kiwix"
)

const (
	testOwner  = "owner-token-0123456789abcdefghijklmnopqrstuv"
	testReader = "reader-token-0123456789abcdefghijklmnopqrstu"
)

func embeddedEnv(t *testing.T) *env {
	e := newEnv(t)
	e.s.OwnerToken, e.s.ReaderToken = testOwner, testReader
	return e
}

func cookie(name, value string) map[string]string {
	return map[string]string{"Cookie": name + "=" + value}
}

func TestOwnerIsAdmin(t *testing.T) {
	e := embeddedEnv(t)
	owner := cookie(ownerCookie, testOwner)
	code, st := e.do("GET", "/api/status", "", owner)
	if code != 200 || st["embedded"] != true || st["signedIn"] != true || st["claimed"] != true {
		t.Fatalf("status %d: %v", code, st)
	}
	csrf, _ := st["csrf"].(string)
	if len(csrf) != 43 {
		t.Fatalf("csrf %q", csrf)
	}
	if code, _ := e.do("GET", "/api/system", "", owner); code != 200 {
		t.Fatalf("GET /api/system as owner: %d", code)
	}
	body := `{"nodeName":"My iPhone","checkForUpdates":true}`
	if code, m := e.do("PUT", "/api/settings", body, map[string]string{"Cookie": owner["Cookie"], "X-CSRF-Token": csrf}); code != 200 {
		t.Fatalf("PUT /api/settings as owner: %d %v", code, m)
	}
	if code, _ := e.do("PUT", "/api/settings", body, map[string]string{"Cookie": owner["Cookie"], "X-CSRF-Token": "wrong"}); code != 403 {
		t.Fatalf("PUT /api/settings with a wrong CSRF token: %d, want 403", code)
	}
}

// Another app on the device that finds the port gets nothing (Review focus 4).
func TestStrangerGetsNothing(t *testing.T) {
	e := embeddedEnv(t)
	routes := []string{
		"GET /api/library", "GET /api/search", "GET /api/maps", "GET /maps/files/x.pmtiles", "GET /maps/assets/fonts/x",
		"GET /api/assistant", "POST /api/assistant/chat",
		"POST /api/setup/claim", "POST /api/login", "POST /api/logout",
		"GET /api/catalog", "POST /api/selection", "POST /api/setup/complete", "GET /api/jobs",
		"POST /api/jobs/x/cancel", "POST /api/jobs/x/retry", "POST /api/jobs/clear", "POST /api/updates/apply",
		"POST /api/catalog/refresh", "GET /api/system", "PUT /api/settings", "POST /api/password",
		"POST /api/imports/remove",
	}
	// Every route the server registers is in the list above, so one added
	// later cannot be forgotten here.
	src, err := os.ReadFile("server.go")
	if err != nil {
		t.Fatal(err)
	}
	registered := len(regexp.MustCompile(`mux\.HandleFunc\(`).FindAll(src, -1))
	if want := len(routes) + 2; registered != want { // + GET /api/status and GET /
		t.Fatalf("server.go registers %d routes; this test knows %d. Add the new route to the list.", registered, want)
	}
	for _, withCookie := range []map[string]string{nil, cookie(ownerCookie, "not-the-token"), cookie(readerCookie, testReader)} {
		for _, r := range routes {
			method, path, _ := strings.Cut(r, " ")
			body := ""
			if method != "GET" {
				body = "{}"
			}
			code, _ := e.do(method, path, body, withCookie)
			if code != 401 && code != 404 {
				t.Errorf("%s with %v: %d, want 401 or 404", r, withCookie, code)
			}
		}
	}
	// The library origin too.
	resp, err := http.Get(e.lib.URL + "/")
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != 401 {
		t.Fatalf("library without a cookie: %d, want 401", resp.StatusCode)
	}
	// And the two addresses a stranger may see say nothing private.
	if code, st := e.do("GET", "/api/status", "", nil); code != 200 || st["signedIn"] != false || st["csrf"] != nil {
		t.Fatalf("status for a stranger: %d %v", code, st)
	}
}

func TestReaderReadsOnly(t *testing.T) {
	e := embeddedEnv(t)
	req, _ := http.NewRequest("GET", e.lib.URL+"/", nil)
	req.Header.Set("Cookie", readerCookie+"="+testReader)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	// No library engine runs in this test, so "admitted" is the starting page (503), not 401.
	if resp.StatusCode != 503 {
		t.Fatalf("library with the reader's pass: %d, want 503 (admitted, engine not running)", resp.StatusCode)
	}
	if code, _ := e.do("GET", "/api/system", "", cookie(readerCookie, testReader)); code != 401 {
		t.Fatalf("GET /api/system with the reader's pass: %d, want 401", code)
	}
}

func TestTokensIgnoredOnAComputer(t *testing.T) {
	e := newEnv(t)
	code, st := e.do("GET", "/api/status", "", cookie(ownerCookie, ""))
	if code != 200 || st["signedIn"] != false || st["embedded"] != nil {
		t.Fatalf("status on a computer: %d %v", code, st)
	}
	if code, _ := e.do("GET", "/api/system", "", cookie(ownerCookie, "x")); code != 401 {
		t.Fatalf("GET /api/system with an owner cookie on a computer: %d, want 401", code)
	}
}

func TestCatalogOffersAPocketSelectionInTheApp(t *testing.T) {
	e := embeddedEnv(t)
	code, body := e.do("GET", "/api/catalog", "", cookie(ownerCookie, testOwner))
	pocket, ok := body["pocket"].(map[string]any)
	if code != 200 || !ok || pocket["tiers"] == nil || pocket["extra"] == nil {
		t.Fatalf("GET /api/catalog in the app: %d pocket=%v", code, body["pocket"])
	}
	c := newEnv(t)
	c.claim()
	if _, body := c.do("GET", "/api/catalog", "", nil); body["pocket"] != nil {
		t.Fatal("a node on a computer offered a pocket selection")
	}
}

// A junk cookie planted ahead of the real one does not lock the owner out.
func TestPlantedOwnerCookieDoesNotLockOut(t *testing.T) {
	e := embeddedEnv(t)
	hdr := map[string]string{"Cookie": ownerCookie + "=junk; " + ownerCookie + "=" + testOwner}
	if code, _ := e.do("GET", "/api/system", "", hdr); code != 200 {
		t.Fatalf("owner behind a planted cookie: %d, want 200", code)
	}
	e.s.ReaderToken = ""
	if code, _ := e.do("GET", "/api/system", "", cookie(readerCookie, "")); code != 401 {
		t.Fatalf("an empty reader cookie against an empty token: %d, want 401", code)
	}
}

// The pages say "this iPhone" and never offer the website's updates: the app
// is updated from the App Store.
func TestStatusInTheApp(t *testing.T) {
	e := embeddedEnv(t)
	e.s.DeviceKind = "iPhone"
	e.s.latest, e.s.latestAt = "9.9.9", time.Now() // as if the website named a newer release
	_, st := e.do("GET", "/api/status", "", cookie(ownerCookie, testOwner))
	if st["deviceKind"] != "iPhone" || st["latestVersion"] != "" {
		t.Fatalf("deviceKind %v latestVersion %v", st["deviceKind"], st["latestVersion"])
	}
}

// An archive added from a file is removed on purpose, from Content; nothing
// else can be removed this way.
func TestRemoveImported(t *testing.T) {
	e := embeddedEnv(t)
	owner := cookie(ownerCookie, testOwner)
	_, st := e.do("GET", "/api/status", "", owner)
	hdr := map[string]string{"Cookie": owner["Cookie"], "X-CSRF-Token": st["csrf"].(string)}
	if code, m := e.do("POST", "/api/imports/remove", `{"id":"imported:field-manual.zim"}`, hdr); code != 200 {
		t.Fatalf("removing an imported archive: %d %v", code, m)
	}
	if code, _ := e.do("POST", "/api/imports/remove", `{"id":"wikipedia_en_top_maxi"}`, hdr); code != 400 {
		t.Fatalf("removing a catalog item this way: %d, want 400", code)
	}
}

// The library page the reader sees comes from the engine under its secret
// root, with the root taken out of the page; the engine's own port answers
// nothing without the root.
func TestLibraryUnderASecretRoot(t *testing.T) {
	const root = "/ksecret0123456789"
	engine := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !strings.HasPrefix(r.URL.Path, root+"/") {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Type", "text/html")
		w.Write([]byte(`<a href="` + root + `/content/water/A/Next">next</a> page ` + strings.TrimPrefix(r.URL.Path, root)))
	}))
	defer engine.Close()
	port, _ := strconv.Atoi(engine.URL[strings.LastIndexByte(engine.URL, ':')+1:])
	e := embeddedEnv(t)
	e.s.Kiwix = &kiwix.Manager{Port: port, Root: root, Engine: readyEngine{}}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go e.s.Kiwix.Run(ctx)
	for !e.s.Kiwix.Running() {
		time.Sleep(10 * time.Millisecond)
	}
	req, _ := http.NewRequest("GET", e.lib.URL+"/content/water/A/Boiling", nil)
	req.Header.Set("Cookie", readerCookie+"="+testReader)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	b, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != 200 || string(b) != `<a href="/content/water/A/Next">next</a> page /content/water/A/Boiling` {
		t.Fatalf("library page: %d %q", resp.StatusCode, b)
	}
	stranger, err := http.Get(engine.URL + "/content/water/A/Boiling")
	if err != nil {
		t.Fatal(err)
	}
	stranger.Body.Close()
	if stranger.StatusCode != 404 {
		t.Fatalf("the engine's port without the root: %d", stranger.StatusCode)
	}
}

// readyEngine is a library engine that is simply there.
type readyEngine struct{}

func (readyEngine) SetBooks(context.Context, []string) (int, error) { return 0, nil }
func (readyEngine) Serve(ctx context.Context, _ int, ready func()) error {
	ready()
	<-ctx.Done()
	return ctx.Err()
}

// Right after the app starts, the library's server answers before its books
// are in. A search then says the library is still opening, so the page can
// wait, instead of a false "nothing found".
func TestSearchWhileTheLibraryOpens(t *testing.T) {
	engine := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Error(w, "no book", http.StatusBadRequest) // as libkiwix answers with no books
	}))
	defer engine.Close()
	port, _ := strconv.Atoi(engine.URL[strings.LastIndexByte(engine.URL, ':')+1:])
	e := embeddedEnv(t)
	dir := t.TempDir()
	e.s.Kiwix = &kiwix.Manager{Port: port, ZimDir: dir, Library: dir + "/library.xml", Engine: readyEngine{}}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go e.s.Kiwix.Run(ctx)
	for !e.s.Kiwix.Running() {
		time.Sleep(10 * time.Millisecond)
	}
	owner := cookie(ownerCookie, testOwner)
	code, m := e.do("GET", "/api/search?q=water", "", owner)
	if code != http.StatusServiceUnavailable || m["opening"] != true {
		t.Fatalf("search before the books are in: %d %v", code, m)
	}
	if err := e.s.Kiwix.Rebuild(ctx, nil); err != nil {
		t.Fatal(err)
	}
	if code, m := e.do("GET", "/api/search?q=water", "", owner); code != 200 {
		t.Fatalf("search once the books are in: %d %v", code, m)
	}
}
