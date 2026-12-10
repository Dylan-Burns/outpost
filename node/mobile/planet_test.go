package mobile

import (
	"fmt"
	"sort"
	"testing"

	"github.com/Dylan-Burns/outpost/node/mobile/internal/pmtiles"
)

// testPlanet builds a small clustered PMTiles archive, as the planet build
// is: every tile from zoom 0 to maxzoom, tiles stored in tile-id order.
func testPlanet(t *testing.T, maxzoom uint8) []byte {
	t.Helper()
	type tile struct {
		id   uint64
		data []byte
	}
	var tiles []tile
	for z := uint8(0); z <= maxzoom; z++ {
		n := uint32(1) << z
		for x := uint32(0); x < n; x++ {
			for y := uint32(0); y < n; y++ {
				id := pmtiles.ZxyToID(z, x, y)
				tiles = append(tiles, tile{id, []byte(fmt.Sprintf("tile %d/%d/%d", z, x, y))})
			}
		}
	}
	sort.Slice(tiles, func(a, b int) bool { return tiles[a].id < tiles[b].id })
	var data []byte
	var entries []pmtiles.EntryV3
	for _, tl := range tiles {
		entries = append(entries, pmtiles.EntryV3{TileID: tl.id, Offset: uint64(len(data)), Length: uint32(len(tl.data)), RunLength: 1})
		data = append(data, tl.data...)
	}
	root := pmtiles.SerializeEntries(entries, pmtiles.Gzip)
	meta, err := pmtiles.SerializeMetadata(map[string]interface{}{"name": "test planet"}, pmtiles.Gzip)
	if err != nil {
		t.Fatal(err)
	}
	h := pmtiles.HeaderV3{
		SpecVersion: 3, Clustered: true, InternalCompression: pmtiles.Gzip, TileCompression: pmtiles.NoCompression,
		TileType: pmtiles.Mvt, MinZoom: 0, MaxZoom: maxzoom,
		MinLonE7: -1800000000, MinLatE7: -850000000, MaxLonE7: 1800000000, MaxLatE7: 850000000,
		AddressedTilesCount: uint64(len(tiles)), TileEntriesCount: uint64(len(tiles)), TileContentsCount: uint64(len(tiles)),
	}
	h.RootOffset = pmtiles.HeaderV3LenBytes
	h.RootLength = uint64(len(root))
	h.MetadataOffset = h.RootOffset + h.RootLength
	h.MetadataLength = uint64(len(meta))
	h.LeafDirectoryOffset = h.MetadataOffset + h.MetadataLength
	h.TileDataOffset = h.LeafDirectoryOffset
	h.TileDataLength = uint64(len(data))
	out := pmtiles.SerializeHeader(h)
	out = append(out, root...)
	out = append(out, meta...)
	return append(out, data...)
}
