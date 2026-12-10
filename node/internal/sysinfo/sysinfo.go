// Package sysinfo reports the host's hardware so the wizard can warn about
// disk space and suggest AI models that fit in memory.
package sysinfo

import (
	"os"
	"os/exec"
	"runtime"
	"strings"
	"time"
)

// Info describes the host.
type Info struct {
	OS       string `json:"os"`
	Arch     string `json:"arch"`
	CPU      string `json:"cpu"`
	Cores    int    `json:"cores"`
	MemBytes uint64 `json:"memBytes"`
	GPU      string `json:"gpu,omitempty"`
	Hostname string `json:"hostname"`
	Uptime   int64  `json:"uptimeSeconds"`
}

// Override, when set, has the last word on what Collect reports. The Apple
// app sets it: an app is allowed less memory than the device has, and the
// device's name is not its host name.
var Override func(*Info)

var started = time.Now()

// Collect gathers what it can; missing facts are left empty.
func Collect() Info {
	in := Info{OS: runtime.GOOS, Arch: runtime.GOARCH, Cores: runtime.NumCPU(), Uptime: int64(time.Since(started).Seconds())}
	in.Hostname, _ = os.Hostname()
	probe(&in)
	if Override != nil {
		Override(&in)
	}
	return in
}

// nvidiaGPU asks NVIDIA's own tool, which its driver installs on Linux and
// on Windows alike.
func nvidiaGPU() string {
	out, err := exec.Command("nvidia-smi", "--query-gpu=name", "--format=csv,noheader").Output()
	if err != nil {
		return ""
	}
	return strings.TrimSpace(strings.Split(string(out), "\n")[0])
}
