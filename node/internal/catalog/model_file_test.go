package catalog

import (
	"strings"
	"testing"
)

func TestModelFilesAreChecked(t *testing.T) {
	sha := strings.Repeat("a", 64)
	doc := func(item string) []byte {
		return []byte(`{"schema":1,"sequence":1,"generated":"x","mapBuild":"","categories":[],"items":[` + item + `]}`)
	}
	ok := []string{
		`{"id":"model-a","kind":"model","title":"A","size":1,"model":"a:1b"}`,
		`{"id":"model-a","kind":"model","title":"A","size":1,"model":"a:1b","url":"https://huggingface.co/r/resolve/0123/a.gguf","file":"a.gguf","sha256":"` + sha + `"}`,
	}
	for _, it := range ok {
		if _, err := Parse(doc(it)); err != nil {
			t.Errorf("refused a good model item %s: %v", it, err)
		}
	}
	bad := []string{
		`{"id":"model-a","kind":"model","title":"A","size":1,"model":"a:1b","url":"http://huggingface.co/a.gguf","file":"a.gguf","sha256":"` + sha + `"}`,
		`{"id":"model-a","kind":"model","title":"A","size":1,"model":"a:1b","url":"https://h/a.gguf","file":"../a.gguf","sha256":"` + sha + `"}`,
		`{"id":"model-a","kind":"model","title":"A","size":1,"model":"a:1b","url":"https://h/a.gguf","file":"a.bin","sha256":"` + sha + `"}`,
		`{"id":"model-a","kind":"model","title":"A","size":1,"model":"a:1b","url":"https://h/a.gguf","file":"a.gguf"}`,
		`{"id":"model-a","kind":"model","title":"A","size":1,"model":"a:1b","file":"a.gguf","sha256":"` + sha + `"}`,
	}
	for _, it := range bad {
		if _, err := Parse(doc(it)); err == nil {
			t.Errorf("accepted a bad model item %s", it)
		}
	}
}
