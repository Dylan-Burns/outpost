package pmtiles

import (
	"io"
	"log"
)

// The command-line tool draws a progress bar here. Inside the node the
// progress of a cut is the size of the file being written, which the node
// watches itself, so the bar writes nowhere.
func defaultBytesProgressbar(_ *log.Logger, _ int64, _ ...string) io.Writer { return io.Discard }
