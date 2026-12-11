//go:build !windows

package fsutil

import "syscall"

// diskSpace reports the bytes available to unprivileged users and the total
// size of the filesystem holding path.
func diskSpace(path string) (free, total uint64, err error) {
	var st syscall.Statfs_t
	if err := syscall.Statfs(path, &st); err != nil {
		return 0, 0, err
	}
	bs := uint64(st.Bsize)
	return uint64(st.Bavail) * bs, uint64(st.Blocks) * bs, nil
}

// IsBusy reports whether err means another program has the file open. Only
// Windows refuses a rename or a delete for that reason.
func IsBusy(err error) bool { return false }

func retryBusy(fn func() error) error { return fn() }
