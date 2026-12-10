//go:build !darwin && !windows

package sysinfo

func probeApple(*Info) {}
