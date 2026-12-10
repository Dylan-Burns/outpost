package sysinfo

import "testing"

// A sandboxed app cannot start sysctl, and an iPhone app cannot start
// anything: memory and processor must be read without another program.
func TestCollectOnAMac(t *testing.T) {
	t.Setenv("PATH", t.TempDir())
	in := Collect()
	if in.MemBytes < 1<<30 {
		t.Fatalf("MemBytes = %d, want over 1 GB", in.MemBytes)
	}
	if in.CPU == "" {
		t.Fatal("CPU is empty")
	}
}
