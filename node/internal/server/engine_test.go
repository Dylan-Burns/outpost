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

// oneAtATime is an engine that holds one model in memory, as the app's is.
type oneAtATime struct{ fakeAI }

func (oneAtATime) OneModelAtATime() bool { return true }

// Where one model is held at a time, the answering model also names the
// topics: two models would each be loaded, in turn, for every question.
func TestTopicsModel(t *testing.T) {
	e := newEnv(t)
	e.s.AI = fakeAI{}
	if got := e.s.topicsModel("big", "small"); got != "small" {
		t.Fatalf("with Ollama the smallest model names topics; got %q", got)
	}
	e.s.AI = oneAtATime{}
	if got := e.s.topicsModel("big", "small"); got != "big" {
		t.Fatalf("on a device the answering model names topics; got %q", got)
	}
}
