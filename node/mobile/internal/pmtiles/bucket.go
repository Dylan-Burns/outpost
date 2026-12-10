package pmtiles

// Trimmed for Outpost: only the plain HTTP(S) bucket is kept. The upstream
// file also reads from S3, Google Cloud Storage and Azure, which brings in
// their SDKs (about 30 MB of program) and is never used to cut a region from
// the public planet build.

import (
	"context"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"path"
	"strings"
)

// Bucket is an abstration over a plain HTTP bucket.
type Bucket interface {
	Close() error
	NewRangeReader(ctx context.Context, key string, offset int64, length int64) (io.ReadCloser, error)
	NewRangeReaderEtag(ctx context.Context, key string, offset int64, length int64, etag string) (io.ReadCloser, string, int, error)
}

// RefreshRequiredError is an error that indicates the etag has chanced on the remote file
type RefreshRequiredError struct {
	StatusCode int
}

func (m *RefreshRequiredError) Error() string {
	return fmt.Sprintf("HTTP error indicates file has changed: %d", m.StatusCode)
}

type HTTPClient interface {
	Do(req *http.Request) (*http.Response, error)
}

// Client makes the range requests. Outpost sets it to the node's own client,
// whose redirects must stay on https.
var Client HTTPClient = http.DefaultClient

type HTTPBucket struct {
	baseURL string
	client  HTTPClient
}

func (b HTTPBucket) NewRangeReader(ctx context.Context, key string, offset, length int64) (io.ReadCloser, error) {
	body, _, _, err := b.NewRangeReaderEtag(ctx, key, offset, length, "")
	return body, err
}

func (b HTTPBucket) NewRangeReaderEtag(ctx context.Context, key string, offset, length int64, etag string) (io.ReadCloser, string, int, error) {
	reqURL := b.baseURL + "/" + key

	req, err := http.NewRequestWithContext(ctx, "GET", reqURL, nil)
	if err != nil {
		return nil, "", 500, err
	}

	req.Header.Set("Range", fmt.Sprintf("bytes=%d-%d", offset, offset+length-1))
	if len(etag) > 0 {
		req.Header.Set("If-Match", etag)
	}

	resp, err := b.client.Do(req)
	if err != nil {
		if resp != nil {
			return nil, "", resp.StatusCode, err
		}
		return nil, "", 1, err
	}

	if resp.StatusCode != http.StatusOK && resp.StatusCode != http.StatusPartialContent {
		resp.Body.Close()
		if isRefreshRequiredCode(resp.StatusCode) {
			err = &RefreshRequiredError{resp.StatusCode}
		} else {
			err = fmt.Errorf("HTTP error: %d", resp.StatusCode)
		}
		return nil, "", resp.StatusCode, err
	}

	return resp.Body, resp.Header.Get("ETag"), resp.StatusCode, nil
}

func (b HTTPBucket) Close() error {
	return nil
}

func isRefreshRequiredCode(code int) bool {
	return code == http.StatusPreconditionFailed || code == http.StatusRequestedRangeNotSatisfiable
}

// NormalizeBucketKey splits an http(s) URL into its folder and file name.
func NormalizeBucketKey(bucket string, _ string, key string) (string, string, error) {
	if bucket != "" {
		return bucket, key, nil
	}
	if !strings.HasPrefix(key, "http") {
		return "", "", fmt.Errorf("only http(s) archives can be read here, not %q", key)
	}
	u, err := url.Parse(key)
	if err != nil {
		return "", "", err
	}
	dir, file := path.Split(u.Path)
	dir = strings.TrimSuffix(dir, "/")
	keyWithQuery := file
	if u.RawQuery != "" {
		keyWithQuery = keyWithQuery + "?" + u.RawQuery
	}
	return u.Scheme + "://" + u.Host + dir, keyWithQuery, nil
}

// OpenBucket opens an http(s) bucket.
func OpenBucket(_ context.Context, bucketURL string, _ string) (Bucket, error) {
	if !strings.HasPrefix(bucketURL, "http") {
		return nil, fmt.Errorf("only http(s) archives can be read here, not %q", bucketURL)
	}
	return HTTPBucket{bucketURL, Client}, nil
}
