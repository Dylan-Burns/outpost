package mobile

import (
	"context"
	"errors"
	"io"
	"log"
	"net/http"
	"strings"

	"github.com/Dylan-Burns/outpost/node/internal/maps"
	"github.com/Dylan-Burns/outpost/node/mobile/internal/pmtiles"
)

// cutMap is the map cutter inside the app: the pmtiles program's own
// extraction, called as a function. client makes its range requests; nil
// means the default client.
func cutMap(client *http.Client) maps.Extractor {
	if client != nil {
		pmtiles.Client = client
	}
	return func(ctx context.Context, build, geometry string, maxzoom int, out string) error {
		i := strings.LastIndexByte(build, '/')
		if i < 0 || !strings.HasPrefix(build, "http") {
			return errors.New("the map build must be a web address")
		}
		if maxzoom < 0 || maxzoom > 20 {
			return errors.New("the map's zoom must be from 0 to 20")
		}
		quiet := log.New(io.Discard, "", 0)
		// The same settings the node gives the program: 4 downloads at
		// once, and the program's default overfetch.
		return pmtiles.Extract(ctx, quiet, build[:i], build[i+1:], -1, int8(maxzoom), geometry, "", out, 4, 0.05, false)
	}
}
