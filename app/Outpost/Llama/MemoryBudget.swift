import Foundation
#if os(iOS)
import os
#endif

/// How much memory the app may use, which decides the AI models the wizard
/// offers. An iPhone gives an app far less than the phone has, and says how
/// much is left; a Mac gives it the whole machine.
enum MemoryBudget {
    /// The memory the app may use in all.
    static func allowance() -> Int64 {
        #if os(iOS)
        let left = Int64(os_proc_available_memory())
        if left > 0 { return left + footprint() }
        return Int64(ProcessInfo.processInfo.physicalMemory / 2)
        #else
        return Int64(ProcessInfo.processInfo.physicalMemory)
        #endif
    }

    /// The memory the app uses now, as the system counts it.
    static func footprint() -> Int64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int64(info.phys_footprint) : 0
    }
}
