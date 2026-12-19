import os
#if os(macOS)
import Darwin
import Foundation
#endif

nonisolated enum ImageProcessingMemory {
    static var availableBytes: UInt64? {
        #if os(iOS) && !targetEnvironment(simulator)
        UInt64(os_proc_available_memory())
        #else
        nil
        #endif
    }

    #if os(macOS)
    static var macAvailableBytes: UInt64? {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var statistics = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &statistics) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }

        let pageSize = UInt64(getpagesize())
        let reclaimable =
            UInt64(statistics.free_count) + UInt64(statistics.purgeable_count)
            + UInt64(statistics.external_page_count)
        let internalPages = UInt64(statistics.internal_page_count)
        let purgeablePages = UInt64(statistics.purgeable_count)
        let usedPages =
            (internalPages > purgeablePages ? internalPages - purgeablePages : 0)
            + UInt64(statistics.wire_count) + UInt64(statistics.compressor_page_count)
        let total = ProcessInfo.processInfo.physicalMemory
        let usedBytes = usedPages * pageSize
        return min(reclaimable * pageSize, total > usedBytes ? total - usedBytes : 0)
    }
    #endif
}
