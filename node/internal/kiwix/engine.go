package kiwix

import (
	"context"
	"errors"
	"fmt"
	"io"
	"log"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/Dylan-Burns/outpost/node/internal/fsutil"
)

// Engine is what serves the installed archives. On a computer it is the
// kiwix-serve and kiwix-manage programs; in the Apple app, libkiwix itself.
type Engine interface {
	// SetBooks makes exactly these ZIM files (full paths) the served set. It
	// returns how many opened and, when some did not, an *OpenError naming
	// them.
	SetBooks(ctx context.Context, paths []string) (int, error)
	// Serve runs the library's web server on 127.0.0.1:port until ctx ends
	// or the server fails. It calls ready once the server has started.
	Serve(ctx context.Context, port int, ready func()) error
}

// RebuildError names the archives the library could not add.
type RebuildError struct {
	Files []string // base names
}

func (e *RebuildError) Error() string {
	return fmt.Sprintf("could not add %s to the library", strings.Join(e.Files, ", "))
}

// Has reports whether name is among the archives that were not added.
func (e *RebuildError) Has(name string) bool {
	for _, f := range e.Files {
		if f == name {
			return true
		}
	}
	return false
}

// OpenError names the archives an engine could not open.
type OpenError struct {
	Files []string // base names
}

func (e *OpenError) Error() string {
	return "could not open " + strings.Join(e.Files, ", ")
}

func (m *Manager) engine() Engine {
	if m.Engine != nil {
		return m.Engine
	}
	return &execEngine{serveBin: m.ServeBin, manageBin: m.ManageBin, library: m.Library, logger: m.Logger}
}

// execEngine is the kiwix-tools programs: kiwix-manage writes the library
// file, kiwix-serve watches that file and serves what it lists.
type execEngine struct {
	serveBin, manageBin string
	library             string // library XML path
	logger              *log.Logger
}

const emptyLibrary = "<library version=\"20110515\"></library>\n"

func (e *execEngine) SetBooks(ctx context.Context, paths []string) (int, error) {
	tmp := filepath.Join(filepath.Dir(e.library), ".library.next.xml")
	os.Remove(tmp)
	if err := os.WriteFile(tmp, []byte(emptyLibrary), 0o644); err != nil {
		return 0, err
	}
	var failed []string
	count := 0
	for _, p := range paths {
		cctx, cancel := context.WithTimeout(ctx, 2*time.Minute)
		out, err := exec.CommandContext(cctx, e.manageBin, tmp, "add", p).CombinedOutput()
		cancel()
		if err != nil {
			if e.logger != nil {
				e.logger.Printf("kiwix: kiwix-manage could not add %s: %v %s", filepath.Base(p), err, strings.TrimSpace(string(out)))
			}
			failed = append(failed, filepath.Base(p))
			continue
		}
		count++
	}
	data, err := os.ReadFile(tmp)
	if err != nil {
		return 0, err
	}
	os.Remove(tmp)
	if err := fsutil.WriteFileAtomic(e.library, data, 0o644); err != nil {
		return 0, err
	}
	if len(failed) > 0 {
		return count, &OpenError{Files: failed}
	}
	return count, nil
}

func (e *execEngine) Serve(ctx context.Context, port int, ready func()) error {
	if _, err := os.Stat(e.library); errors.Is(err, os.ErrNotExist) {
		fsutil.WriteFileAtomic(e.library, []byte(emptyLibrary), 0o644)
	}
	cmd := exec.CommandContext(ctx, e.serveBin,
		"--library", e.library, "--monitorLibrary",
		"--address", "127.0.0.1", "--port", strconv.Itoa(port),
		"--nodatealiases", "--blockexternal", "--skipInvalid",
		"--threads", "8", "--searchLimit", "50",
		"--attachToProcess", strconv.Itoa(os.Getpid()))
	cmd.Stdout = io.Discard
	cmd.Stderr = io.Discard
	if e.logger != nil {
		cmd.Stderr = e.logger.Writer()
	}
	if err := cmd.Start(); err != nil {
		return err
	}
	ready()
	return cmd.Wait()
}
