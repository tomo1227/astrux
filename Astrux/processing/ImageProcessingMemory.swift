import os

nonisolated enum ImageProcessingMemory {
    static var availableBytes: UInt64? {
        #if os(iOS) && !targetEnvironment(simulator)
        UInt64(os_proc_available_memory())
        #else
        nil
        #endif
    }
}
