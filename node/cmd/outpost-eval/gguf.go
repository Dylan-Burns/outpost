package main

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
)

var nameRE = regexp.MustCompile(`[^a-z0-9._]+`)

// modelfileFor names an Ollama model made from exactly this GGUF file, and
// writes its Modelfile. With no TEMPLATE line Ollama reads the chat template
// from the file's own metadata, as llama.cpp in the Apple app does.
func modelfileFor(gguf string) (name, modelfile string) {
	base := strings.ToLower(strings.TrimSuffix(filepath.Base(gguf), filepath.Ext(gguf)))
	base = strings.Trim(nameRE.ReplaceAllString(base, "-"), "-.")
	return "gguf-" + base, "FROM " + gguf + "\n"
}

// ggufModel makes (or remakes) the Ollama model for a GGUF file and returns
// its name, so the eval scores the file the Apple app downloads.
func ggufModel(gguf string) (string, error) {
	abs, err := filepath.Abs(gguf)
	if err != nil {
		return "", err
	}
	if _, err := os.Stat(abs); err != nil {
		return "", err
	}
	name, modelfile := modelfileFor(abs)
	dir, err := os.MkdirTemp("", "outpost-eval-gguf")
	if err != nil {
		return "", err
	}
	defer os.RemoveAll(dir)
	mf := filepath.Join(dir, "Modelfile")
	if err := os.WriteFile(mf, []byte(modelfile), 0o644); err != nil {
		return "", err
	}
	out, err := exec.Command("ollama", "create", name, "-f", mf).CombinedOutput()
	if err != nil {
		return "", fmt.Errorf("ollama create %s: %v: %s", name, err, strings.TrimSpace(string(out)))
	}
	return name, nil
}
