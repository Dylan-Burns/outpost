package main

import "testing"

func TestModelfileForGGUF(t *testing.T) {
	name, modelfile := modelfileFor("/models/Qwen3-1.7B-Q4_K_M.gguf")
	if name != "gguf-qwen3-1.7b-q4_k_m" {
		t.Fatalf("name %q", name)
	}
	if modelfile != "FROM /models/Qwen3-1.7B-Q4_K_M.gguf\n" {
		t.Fatalf("Modelfile %q", modelfile)
	}
	if n, _ := modelfileFor("/m/Meta Llama+3.1 (8B).gguf"); n != "gguf-meta-llama-3.1-8b" {
		t.Fatalf("name with odd characters: %q", n)
	}
}
