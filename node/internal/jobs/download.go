package jobs

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"strconv"
	"strings"
	"sync/atomic"
	"syscall"
	"time"
)

// ErrDiskFull means the device filled up during a download. What had
// arrived is removed, so the space is free again.
var ErrDiskFull = errPermanent{errors.New("not enough disk space: the device filled up during the download. Remove something under Content, then try again")}

// ErrChecksum means the bytes downloaded do not match the catalog's SHA-256.
var ErrChecksum = errors.New("checksum mismatch: the downloaded file is not the one the catalog names")

// errPermanent marks errors a retry cannot fix.
type errPermanent struct{ error }

func (e errPermanent) Unwrap() error { return e.error }

// Permanent marks an error that trying again will not fix, so the job fails
// at once instead of waiting to try again.
func Permanent(err error) error { return errPermanent{err} }

// IsPermanent reports whether err should not be retried.
func IsPermanent(err error) bool {
	var p errPermanent
	return errors.As(err, &p) || errors.Is(err, ErrChecksum) || errors.Is(err, context.Canceled)
}

// Downloader fetches files over HTTPS with resume and integrity checks.
type Downloader struct {
	Client      *http.Client
	UserAgent   string
	IdleTimeout time.Duration // abort a transfer that stalls this long
	// AllowHTTP permits plain http URLs (tests only).
	AllowHTTP bool
	// Transfer, when set, brings a file's bytes to partPath instead of this
	// downloader's own HTTP code: the Apple app hands large downloads to the
	// system, which carries on while the phone is locked. The downloader
	// still checks the size and SHA-256 of what arrives.
	Transfer func(ctx context.Context, url, partPath string, size int64, progress Progress) error
	// HeldBy reports how many bytes of partPath the system's transfer holds
	// (running, or kept to resume), which are not in the .part file.
	HeldBy func(partPath string) int64
	// Discard stops the system's transfer to partPath and drops what it
	// holds: the item is no longer wanted.
	Discard func(partPath string)
}

// Held is how much of partPath has arrived: the .part file, and what the
// system's transfer holds.
func (d *Downloader) Held(partPath string) int64 {
	var n int64
	if st, err := os.Stat(partPath); err == nil {
		n = st.Size()
	}
	if d != nil && d.HeldBy != nil {
		n += d.HeldBy(partPath)
	}
	return n
}

// NewDownloader returns a downloader whose redirects must stay on https.
func NewDownloader(userAgent string) *Downloader {
	d := &Downloader{UserAgent: userAgent, IdleTimeout: 60 * time.Second}
	d.Client = &http.Client{
		Transport: &http.Transport{
			Proxy:                 http.ProxyFromEnvironment,
			TLSHandshakeTimeout:   20 * time.Second,
			ResponseHeaderTimeout: 60 * time.Second,
			IdleConnTimeout:       90 * time.Second,
			MaxIdleConnsPerHost:   4,
		},
		CheckRedirect: func(req *http.Request, via []*http.Request) error {
			if len(via) >= 10 {
				return errors.New("too many redirects")
			}
			if req.URL.Scheme != "https" && !d.AllowHTTP {
				return errPermanent{fmt.Errorf("refusing redirect to non-https URL %s", req.URL.Redacted())}
			}
			return nil
		},
	}
	return d
}

// Progress receives the bytes on disk and the expected total (0 if unknown).
type Progress func(done, total int64)

// Fetch downloads url into partPath, resuming from whatever partPath holds,
// and checks the SHA-256 of the whole file when wantSHA is not empty. On a
// checksum mismatch partPath is removed so the next attempt starts over.
func (d *Downloader) Fetch(ctx context.Context, url, partPath, wantSHA string, size int64, progress Progress) error {
	return d.FetchResuming(ctx, url, partPath, wantSHA, size, progress, nil)
}

// FetchResuming is Fetch with a second callback. Before a transfer resumes,
// the bytes already on disk are read back and hashed, which takes minutes for
// a large file; rereading receives how far that has got, so the person
// waiting can be shown that work is being done.
func (d *Downloader) FetchResuming(ctx context.Context, url, partPath, wantSHA string, size int64, progress, rereading Progress) error {
	return d.fetch(ctx, url, partPath, wantSHA, size, 0, progress, rereading)
}

// FetchUpTo is Fetch for a file whose exact size is not known, only that it
// is at most max bytes: a server that sends more is cut off and the partial
// file removed.
func (d *Downloader) FetchUpTo(ctx context.Context, url, partPath, wantSHA string, max int64, progress Progress) error {
	return d.fetch(ctx, url, partPath, wantSHA, 0, max, progress, nil)
}

func (d *Downloader) fetch(ctx context.Context, url, partPath, wantSHA string, size, max int64, progress, rereading Progress) error {
	if !strings.HasPrefix(url, "https://") && !(d.AllowHTTP && strings.HasPrefix(url, "http://")) {
		return errPermanent{fmt.Errorf("refusing non-https URL")}
	}
	if d.Transfer != nil {
		return d.fetchByTransfer(ctx, url, partPath, wantSHA, size, max, progress, rereading)
	}
	f, err := os.OpenFile(partPath, os.O_RDWR|os.O_CREATE, 0o644)
	if err != nil {
		return errPermanent{err}
	}
	defer f.Close()

	// Hash whatever is already on disk so a resumed file is still verified
	// end to end.
	h := sha256.New()
	have, err := rehash(ctx, h, f, rereading)
	if err != nil {
		return err
	}
	if (size > 0 && have > size) || (max > 0 && have > max) {
		// Longer than the catalog says: start over.
		if err := f.Truncate(0); err != nil {
			return err
		}
		f.Seek(0, io.SeekStart)
		h.Reset()
		have = 0
	}
	if size <= 0 || have < size {
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
		if err != nil {
			return errPermanent{err}
		}
		if d.UserAgent != "" {
			req.Header.Set("User-Agent", d.UserAgent)
		}
		if have > 0 {
			req.Header.Set("Range", "bytes="+strconv.FormatInt(have, 10)+"-")
		}
		resp, err := d.Client.Do(req)
		if err != nil {
			return err
		}
		defer resp.Body.Close()
		switch {
		case resp.StatusCode == http.StatusPartialContent && have > 0:
			if !rangeStartsAt(resp.Header.Get("Content-Range"), have) {
				return fmt.Errorf("server sent an unexpected range %q", resp.Header.Get("Content-Range"))
			}
		case resp.StatusCode == http.StatusOK:
			if have > 0 { // server ignored the range: start over
				if err := f.Truncate(0); err != nil {
					return err
				}
				h.Reset()
				have = 0
			}
		case resp.StatusCode == http.StatusRequestedRangeNotSatisfiable && have > 0:
			// The file may already be complete; fall through to verification.
		case resp.StatusCode == http.StatusNotFound || resp.StatusCode == http.StatusGone || resp.StatusCode == http.StatusForbidden:
			return errPermanent{fmt.Errorf("the server answered %s", resp.Status)}
		default:
			return fmt.Errorf("the server answered %s", resp.Status)
		}
		if resp.StatusCode != http.StatusRequestedRangeNotSatisfiable {
			if _, err := f.Seek(have, io.SeekStart); err != nil {
				return err
			}
			total := size
			if total <= 0 && resp.ContentLength > 0 {
				total = have + resp.ContentLength
			}
			body := &idleReader{r: resp.Body, timeout: d.IdleTimeout, cancel: func() { resp.Body.Close() }}
			buf := make([]byte, 256*1024)
			last := time.Now()
			for {
				n, rerr := body.Read(buf)
				if n > 0 {
					if _, werr := f.Write(buf[:n]); werr != nil {
						if errors.Is(werr, syscall.ENOSPC) {
							f.Close()
							os.Remove(partPath)
							return ErrDiskFull
						}
						return errPermanent{fmt.Errorf("writing to disk: %w", werr)}
					}
					h.Write(buf[:n])
					have += int64(n)
					if size > 0 && have > size {
						f.Truncate(0)
						return errPermanent{errors.New("the server sent more data than the catalog lists")}
					}
					if max > 0 && have > max {
						f.Close()
						os.Remove(partPath)
						return errPermanent{errors.New("the server sent more data than the file can be")}
					}
					if progress != nil && time.Since(last) > 250*time.Millisecond {
						progress(have, total)
						last = time.Now()
					}
				}
				if rerr == io.EOF {
					break
				}
				if rerr != nil {
					if ctx.Err() != nil {
						return ctx.Err()
					}
					return rerr
				}
			}
			if progress != nil {
				progress(have, total)
			}
		}
	}
	if err := f.Sync(); err != nil {
		return err
	}
	if size > 0 && have != size {
		return fmt.Errorf("download ended early (%d of %d bytes)", have, size)
	}
	if wantSHA != "" {
		got := hex.EncodeToString(h.Sum(nil))
		if !strings.EqualFold(got, wantSHA) {
			f.Close()
			os.Remove(partPath)
			return ErrChecksum
		}
	}
	return nil
}

// rehash feeds everything in f to h and returns how much there was. It stops
// when ctx ends, so cancelling does not have to wait for a long read.
func rehash(ctx context.Context, h io.Writer, f *os.File, report Progress) (int64, error) {
	var existing int64
	if st, err := f.Stat(); err == nil {
		existing = st.Size()
	}
	buf := make([]byte, 1<<20)
	var read int64
	last := time.Now()
	for {
		if err := ctx.Err(); err != nil {
			return read, err
		}
		n, err := f.Read(buf)
		if n > 0 {
			h.Write(buf[:n])
			read += int64(n)
			if report != nil && time.Since(last) > 250*time.Millisecond {
				report(read, existing)
				last = time.Now()
			}
		}
		if err == io.EOF {
			break
		}
		if err != nil {
			return read, err
		}
	}
	if report != nil && read > 0 {
		report(read, existing)
	}
	return read, nil
}

func rangeStartsAt(cr string, off int64) bool {
	// "bytes 100-199/200"
	cr = strings.TrimSpace(cr)
	if !strings.HasPrefix(cr, "bytes ") {
		return false
	}
	rest := cr[len("bytes "):]
	dash := strings.IndexByte(rest, '-')
	if dash < 0 {
		return false
	}
	start, err := strconv.ParseInt(rest[:dash], 10, 64)
	return err == nil && start == off
}

// idleReader aborts a body read that makes no progress for timeout.
type idleReader struct {
	r       io.Reader
	timeout time.Duration
	cancel  func()
}

func (ir *idleReader) Read(p []byte) (int, error) {
	if ir.timeout <= 0 {
		return ir.r.Read(p)
	}
	t := time.AfterFunc(ir.timeout, ir.cancel)
	n, err := ir.r.Read(p)
	if !t.Stop() && err != nil {
		return n, fmt.Errorf("the transfer stalled for %v", ir.timeout)
	}
	return n, err
}

// FetchSmall downloads a small file (at most limit bytes) into memory.
func (d *Downloader) FetchSmall(ctx context.Context, url string, limit int64) ([]byte, error) {
	if !strings.HasPrefix(url, "https://") && !(d.AllowHTTP && strings.HasPrefix(url, "http://")) {
		return nil, errPermanent{fmt.Errorf("refusing non-https URL")}
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return nil, err
	}
	if d.UserAgent != "" {
		req.Header.Set("User-Agent", d.UserAgent)
	}
	resp, err := d.Client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	switch {
	case resp.StatusCode == http.StatusNotFound || resp.StatusCode == http.StatusGone || resp.StatusCode == http.StatusForbidden:
		return nil, errPermanent{fmt.Errorf("the server answered %s", resp.Status)}
	case resp.StatusCode != http.StatusOK:
		return nil, fmt.Errorf("the server answered %s", resp.Status)
	}
	b, err := io.ReadAll(io.LimitReader(resp.Body, limit+1))
	if err != nil {
		return nil, err
	}
	if int64(len(b)) > limit {
		return nil, errors.New("response too large")
	}
	return b, nil
}

// fetchByTransfer has Transfer bring the file, then checks it as fetch does.
func (d *Downloader) fetchByTransfer(ctx context.Context, url, partPath, wantSHA string, size, max int64, progress, rereading Progress) (err error) {
	// What the app kept to resume the transfer is of no use once the file is
	// checked, either way.
	defer func() {
		if err == nil || errors.Is(err, ErrChecksum) || errors.Is(err, ErrDiskFull) {
			os.Remove(partPath + ".resume")
			os.Remove(partPath + ".resume-url")
		}
	}()
	// A file the app finished while the node was not running is used as it is.
	if f, err := os.Open(partPath); err == nil {
		h := sha256.New()
		have, err := rehash(ctx, h, f, rereading)
		f.Close()
		if err != nil {
			return err
		}
		if have > 0 && (size <= 0 || have == size) && (wantSHA == "" || strings.EqualFold(hex.EncodeToString(h.Sum(nil)), wantSHA)) {
			if progress != nil {
				progress(have, have)
			}
			return nil
		}
		os.Remove(partPath)
	}
	// The system's transfer is watched as it runs: one that passes what the
	// file can be is stopped then, not after it has filled the disk.
	limit, why := size, "the server sent more data than the catalog lists"
	if max > 0 && (limit <= 0 || max < limit) {
		limit, why = max, "the server sent more data than the file can be"
	}
	tctx, cancel := context.WithCancel(ctx)
	defer cancel()
	var over atomic.Bool
	watch := func(done, total int64) {
		if limit > 0 && done > limit {
			if over.CompareAndSwap(false, true) {
				cancel()
			}
			return
		}
		if progress != nil {
			progress(done, total)
		}
	}
	if err := d.Transfer(tctx, url, partPath, size, watch); err != nil || over.Load() {
		if over.Load() {
			if d.Discard != nil {
				d.Discard(partPath)
			}
			os.Remove(partPath)
			os.Remove(partPath + ".resume")
			os.Remove(partPath + ".resume-url")
			return errPermanent{errors.New(why)}
		}
		if ctx.Err() != nil {
			return ctx.Err()
		}
		if errors.Is(err, syscall.ENOSPC) {
			os.Remove(partPath)
			return ErrDiskFull
		}
		return err
	}
	st, err := os.Stat(partPath)
	if err != nil {
		return fmt.Errorf("the download did not arrive: %w", err)
	}
	switch {
	case max > 0 && st.Size() > max:
		os.Remove(partPath)
		return errPermanent{errors.New("the server sent more data than the file can be")}
	case size > 0 && st.Size() > size:
		os.Remove(partPath)
		return errPermanent{errors.New("the server sent more data than the catalog lists")}
	case size > 0 && st.Size() < size:
		return fmt.Errorf("download ended early (%d of %d bytes)", st.Size(), size)
	}
	if wantSHA != "" {
		f, err := os.Open(partPath)
		if err != nil {
			return err
		}
		h := sha256.New()
		_, err = rehash(ctx, h, f, rereading)
		f.Close()
		if err != nil {
			return err
		}
		if !strings.EqualFold(hex.EncodeToString(h.Sum(nil)), wantSHA) {
			os.Remove(partPath)
			return ErrChecksum
		}
	}
	return nil
}
