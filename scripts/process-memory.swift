// Read-only process memory probe. RSS and physical footprint overlap; do not add them.
import Darwin
import Foundation

let pid = CommandLine.arguments.dropFirst().first.flatMap(Int32.init) ?? getpid()
var usage = rusage_info_v4()
let status = withUnsafeMutablePointer(to: &usage) { pointer in
    pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
        proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
    }
}
guard status == 0 else {
    fputs("proc_pid_rusage failed: \(errno)\n", stderr)
    exit(1)
}
let result: [String: UInt64] = ["pid": UInt64(pid), "residentBytes": usage.ri_resident_size,
                              "physicalFootprintBytes": usage.ri_phys_footprint,
                              "diskReadBytes": usage.ri_diskio_bytesread,
                              "diskWrittenBytes": usage.ri_diskio_byteswritten,
                              "lifetimePeakPhysicalFootprintBytes": usage.ri_lifetime_max_phys_footprint]
print(String(data: try JSONSerialization.data(withJSONObject: result, options: .sortedKeys), encoding: .utf8)!)
