package sysinfo

import (
	"strings"
	"unsafe"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
)

// memoryStatusEx is MEMORYSTATUSEX from the Windows headers.
type memoryStatusEx struct {
	length               uint32
	memoryLoad           uint32
	totalPhys            uint64
	availPhys            uint64
	totalPageFile        uint64
	availPageFile        uint64
	totalVirtual         uint64
	availVirtual         uint64
	availExtendedVirtual uint64
}

var globalMemoryStatusEx = windows.NewLazySystemDLL("kernel32.dll").NewProc("GlobalMemoryStatusEx")

// probe fills in memory, processor and graphics card.
func probe(in *Info) {
	var m memoryStatusEx
	m.length = uint32(unsafe.Sizeof(m))
	if r, _, _ := globalMemoryStatusEx.Call(uintptr(unsafe.Pointer(&m))); r != 0 {
		in.MemBytes = m.totalPhys
	}
	if k, err := registry.OpenKey(registry.LOCAL_MACHINE, `HARDWARE\DESCRIPTION\System\CentralProcessor\0`, registry.QUERY_VALUE); err == nil {
		if s, _, err := k.GetStringValue("ProcessorNameString"); err == nil {
			in.CPU = strings.TrimSpace(s)
		}
		k.Close()
	}
	if in.GPU = nvidiaGPU(); in.GPU == "" {
		in.GPU = displayAdapter()
	}
}

// displayAdapter reads the name of the first real graphics card from the
// list Windows keeps of display adapters.
func displayAdapter() string {
	const class = `SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}`
	k, err := registry.OpenKey(registry.LOCAL_MACHINE, class, registry.ENUMERATE_SUB_KEYS)
	if err != nil {
		return ""
	}
	defer k.Close()
	names, err := k.ReadSubKeyNames(-1)
	if err != nil {
		return ""
	}
	for _, n := range names {
		sub, err := registry.OpenKey(registry.LOCAL_MACHINE, class+`\`+n, registry.QUERY_VALUE)
		if err != nil {
			continue // "Properties" and the like are closed to the service account
		}
		desc, _, err := sub.GetStringValue("DriverDesc")
		sub.Close()
		desc = strings.TrimSpace(desc)
		if err != nil || desc == "" || strings.Contains(desc, "Basic Display") || strings.Contains(desc, "Remote Display") {
			continue
		}
		return desc
	}
	return ""
}
