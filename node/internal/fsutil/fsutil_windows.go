package fsutil

import (
	"errors"
	"time"

	"golang.org/x/sys/windows"
)

// diskSpace reports the bytes available to the account the node runs as and
// the total size of the volume holding path.
func diskSpace(path string) (free, total uint64, err error) {
	p, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return 0, 0, err
	}
	if err := windows.GetDiskFreeSpaceEx(p, &free, &total, nil); err != nil {
		return 0, 0, err
	}
	return free, total, nil
}

// IsBusy reports whether err means another program has the file open, which
// on Windows stops it being renamed, replaced or deleted. "Access is denied"
// counts: it is what Windows answers for a file that is mapped into memory,
// as kiwix-serve maps its archives, and for one that is open while it is on
// its way to being deleted.
func IsBusy(err error) bool {
	return errors.Is(err, windows.ERROR_SHARING_VIOLATION) || errors.Is(err, windows.ERROR_LOCK_VIOLATION) ||
		errors.Is(err, windows.ERROR_USER_MAPPED_FILE) || errors.Is(err, windows.ERROR_ACCESS_DENIED)
}

// busyPatience is how long a rename or delete is tried again. A virus scanner
// lets go of a new file within a second or two.
const busyPatience = 4 * time.Second

// retryBusy runs fn until it stops failing for a reason that passes by
// itself.
func retryBusy(fn func() error) error {
	wait := 10 * time.Millisecond
	deadline := time.Now().Add(busyPatience)
	for {
		err := fn()
		if err == nil || !IsBusy(err) || time.Now().After(deadline) {
			return err
		}
		time.Sleep(wait)
		if wait < 320*time.Millisecond {
			wait *= 2
		}
	}
}
