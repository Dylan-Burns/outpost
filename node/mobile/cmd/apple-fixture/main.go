// Command apple-fixture serves a small Outpost world on 127.0.0.1 for the
// Apple app's end-to-end tests, and prints where it is and its test key:
//
//	go run ./cmd/apple-fixture -dir /tmp/fixture -zim ../../app/OutpostTests/Fixtures/small.zim [-model test.gguf] [-env file]
//
// With -env it also writes the two settings the tests read, as
// OUTPOST_FIXTURE_URL=... and OUTPOST_FIXTURE_KEY=... lines. It serves
// until stopped; GET /offline makes it act as if the internet had gone.
package main

import (
	"flag"
	"fmt"
	"os"
	"os/signal"

	"github.com/Dylan-Burns/outpost/node/mobile/fixture"
)

func main() {
	dir := flag.String("dir", "", "folder to build the fixture in")
	zim := flag.String("zim", "", "the archive to offer")
	model := flag.String("model", "", "a model file to offer (optional)")
	env := flag.String("env", "", "also write the settings to this file")
	flag.Parse()
	if *dir == "" || *zim == "" {
		flag.Usage()
		os.Exit(2)
	}
	w, err := fixture.Start(*dir, *zim, *model)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	// Quoted for the shell: the key has spaces in it.
	lines := fmt.Sprintf("OUTPOST_FIXTURE_URL='%s'\nOUTPOST_FIXTURE_KEY='%s'\n", w.URL, w.Key)
	fmt.Print(lines)
	if *env != "" {
		if err := os.WriteFile(*env, []byte(lines), 0o644); err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
	}
	stop := make(chan os.Signal, 1)
	signal.Notify(stop, os.Interrupt)
	<-stop
	w.Close()
}
