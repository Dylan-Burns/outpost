//go:build darwin

package sysinfo

import "golang.org/x/sys/unix"

// probeApple reads memory and processor from the kernel directly. This file
// covers iPhone and iPad as well as the Mac: no program can be started
// there, and a sandboxed Mac app may not start sysctl either.
func probeApple(in *Info) {
	if n, err := unix.SysctlUint64("hw.memsize"); err == nil {
		in.MemBytes = n
	}
	if s, err := unix.Sysctl("machdep.cpu.brand_string"); err == nil {
		in.CPU = s
	}
}
