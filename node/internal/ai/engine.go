package ai

import (
	"context"
	"strings"
)

// Engine is what runs the assistant's models. On a computer it is Ollama
// (*Client); in the Apple app it runs model files inside the app.
type Engine interface {
	// Version says what the engine is, or fails when it is not there.
	Version(ctx context.Context) (string, error)
	// List returns the installed models.
	List(ctx context.Context) ([]Model, error)
	// Pull installs a model by its catalog name.
	Pull(ctx context.Context, name string, progress func(done, total int64)) error
	// Delete removes an installed model.
	Delete(ctx context.Context, name string) error
	// Warm loads a model so the first question does not wait for it.
	Warm(ctx context.Context, model string) error
	// Chat streams an answer, calling onToken for each piece of text.
	Chat(ctx context.Context, model string, msgs []Message, onToken func(string) error) error
	// TopicsWith asks the model to name the articles that would answer a question.
	TopicsWith(model string) Topics
}

var _ Engine = (*Client)(nil)

// ChatFunc runs one chat with the given sampling options.
type ChatFunc func(ctx context.Context, msgs []Message, opts map[string]any, onToken func(string) error) error

// AnswerOpts returns the options an answer is generated with: AnswerOptions
// and the stop that keeps a model from copying a source marker back out.
func AnswerOpts() map[string]any {
	opts := map[string]any{"stop": []string{srcMarker}}
	for k, v := range AnswerOptions {
		opts[k] = v
	}
	return opts
}

// TopicsFrom builds the topic finder for any engine from its chat.
func TopicsFrom(chat ChatFunc) Topics {
	return func(ctx context.Context, q string) []string {
		var b strings.Builder
		prompt := topicsPrompt
		if TopicsStyle == "v2" {
			prompt = topicsPrompt2
		}
		err := chat(ctx, []Message{{Role: "system", Content: prompt}, {Role: "user", Content: scrub(q, "")}},
			// The same context size as answers: Ollama reloads a model
			// whenever it changes, 2 to 5 seconds each time on a CPU.
			map[string]any{"temperature": 0, "num_ctx": AnswerOptions["num_ctx"], "num_predict": 48},
			func(s string) error { b.WriteString(s); return nil })
		if err != nil {
			return nil
		}
		var out []string
		for _, line := range strings.Split(b.String(), "\n") {
			t := strings.TrimSpace(topicLineRE.ReplaceAllString(strings.TrimSpace(line), ""))
			t = strings.NewReplacer("_", " ", "-", " ").Replace(t)
			if len(t) < 3 || len(t) > 60 || strings.Count(t, " ") > 6 || strings.HasSuffix(t, ":") {
				continue
			}
			out = append(out, t)
			if len(out) == 3 {
				break
			}
		}
		return out
	}
}
