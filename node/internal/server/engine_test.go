package server

import (
	"context"
	"net/http"
	"testing"

	"github.com/Dylan-Burns/outpost/node/internal/ai"
)

// fakeAI is an assistant engine that is not Ollama.
type fakeAI struct{ version string }

func (f fakeAI) Version(context.Context) (string, error)  { return f.version, nil }
func (f fakeAI) List(context.Context) ([]ai.Model, error) { return nil, nil }
func (f fakeAI) Delete(context.Context, string) error     { return nil }
func (f fakeAI) Warm(context.Context, string) error       { return nil }
func (f fakeAI) TopicsWith(string) ai.Topics              { return nil }
func (f fakeAI) Pull(context.Context, string, func(done, total int64)) error {
	return nil
}
func (f fakeAI) Chat(context.Context, string, []ai.Message, func(string) error) error {
	return nil
}

func TestStatusWithAnyEngine(t *testing.T) {
	e := newEnv(t)
	e.s.AI = fakeAI{version: "test 1"}
	code, body := e.do(http.MethodGet, "/api/status", "", nil)
	if code != 200 || body["aiAvailable"] != true || body["aiVersion"] != "test 1" {
		t.Fatalf("status %d: aiAvailable=%v aiVersion=%v", code, body["aiAvailable"], body["aiVersion"])
	}
}
