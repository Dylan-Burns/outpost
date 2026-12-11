package catalog

import (
	"strings"
	"testing"
)

// Plain http is accepted only on this device's own loopback address, and
// only in the Apple app's test mode.
func TestLoopbackHTTPOnlyWhenAllowed(t *testing.T) {
	sha := strings.Repeat("a", 64)
	doc := []byte(`{"schema":1,"sequence":1,"generated":"x","mapBuild":"http://127.0.0.1:9/p.pmtiles","categories":[],"items":[
		{"id":"z","kind":"zim","title":"Z","size":1,"url":"http://127.0.0.1:9/z.zim","file":"z.zim","sha256":"` + sha + `"}]}`)
	if _, err := Parse(doc); err == nil {
		t.Fatal("http accepted outside test mode")
	}
	AllowLoopbackHTTP = true
	defer func() { AllowLoopbackHTTP = false }()
	if _, err := Parse(doc); err != nil {
		t.Fatalf("loopback http refused in test mode: %v", err)
	}
	other := []byte(strings.Replace(string(doc), "http://127.0.0.1:9/z.zim", "http://example.org/z.zim", 1))
	if _, err := Parse(other); err == nil {
		t.Fatal("http to another host accepted in test mode")
	}
}
