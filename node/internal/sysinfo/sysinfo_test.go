package sysinfo

import "testing"

func TestOverride(t *testing.T) {
	Override = func(in *Info) { in.MemBytes = 42; in.Hostname = "Test iPhone" }
	defer func() { Override = nil }()
	in := Collect()
	if in.MemBytes != 42 || in.Hostname != "Test iPhone" {
		t.Fatalf("Override did not win: %+v", in)
	}
}
