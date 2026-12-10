# pmtiles (trimmed)

The files in this folder are from github.com/protomaps/go-pmtiles v1.31.2 (`pmtiles/`), BSD-3-Clause
(see `LICENSE`), copied so the Apple app can cut map regions without starting the pmtiles program.

Only what `Extract` needs is kept: `bitmap.go`, `directory.go`, `extract.go`, `region.go` and
`tile_id.go` unchanged except where noted below. Two files are Outpost's own:

- `bucket.go`: only the plain HTTP(S) bucket. The upstream file also reads from S3, Google Cloud Storage
  and Azure; their SDKs add about 30 MB to the app and are never used to cut from the public planet build.
  The HTTP client is a variable, `Client`, so the node can use its own (https-only redirects).
- `progressbar.go`: writes nowhere; the node watches the size of the file being written instead.

`extract.go`: the one log line that used go-humanize prints plain byte counts instead.
