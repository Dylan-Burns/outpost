//go:build !windows

package sysinfo

import (
	"bufio"
	"os"
	"os/exec"
	"runtime"
	"strconv"
	"strings"
)

// probe fills in memory, processor and graphics card.
func probe(in *Info) {
	switch runtime.GOOS {
	case "linux":
		if f, err := os.Open("/proc/meminfo"); err == nil {
			sc := bufio.NewScanner(f)
			for sc.Scan() {
				if strings.HasPrefix(sc.Text(), "MemTotal:") {
					fs := strings.Fields(sc.Text())
					if len(fs) >= 2 {
						kb, _ := strconv.ParseUint(fs[1], 10, 64)
						in.MemBytes = kb * 1024
					}
				}
			}
			f.Close()
		}
		if f, err := os.Open("/proc/cpuinfo"); err == nil {
			sc := bufio.NewScanner(f)
			for sc.Scan() {
				if k, v, ok := strings.Cut(sc.Text(), ":"); ok && strings.TrimSpace(k) == "model name" {
					in.CPU = strings.TrimSpace(v)
					break
				}
			}
			f.Close()
		}
		in.GPU = linuxGPU()
	case "darwin":
		if out, err := exec.Command("sysctl", "-n", "hw.memsize").Output(); err == nil {
			in.MemBytes, _ = strconv.ParseUint(strings.TrimSpace(string(out)), 10, 64)
		}
		if out, err := exec.Command("sysctl", "-n", "machdep.cpu.brand_string").Output(); err == nil {
			in.CPU = strings.TrimSpace(string(out))
		}
	}
}

func linuxGPU() string {
	if s := nvidiaGPU(); s != "" {
		return s
	}
	out, err := exec.Command("lspci").Output()
	if err != nil {
		return ""
	}
	for _, l := range strings.Split(string(out), "\n") {
		if strings.Contains(l, "VGA compatible controller") || strings.Contains(l, "3D controller") || strings.Contains(l, "Display controller") {
			if _, v, ok := strings.Cut(l, ": "); ok {
				return strings.TrimSpace(v)
			}
		}
	}
	return ""
}
