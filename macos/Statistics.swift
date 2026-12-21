import Foundation
import IOKit

// One sample per second, requested from the page. No server or persistent monitoring process.
final class Statistics {
    private let queue = DispatchQueue(label: "Spatial.statistics", qos: .utility)
    private var lastCPU: (Double, Double)?

    func sample(_ completion: @escaping ([String: Any]) -> Void) {
        queue.async {
            var result: [String: Any] = ["ok": false, "reason": "측정 준비 중"]
            if let percent = self.cpu() {
                let processes = self.processes()
                result = ["ok": true, "ncpu": ProcessInfo.processInfo.activeProcessorCount,
                          "cpu": ["busy": percent], "mem": self.memory(), "top": processes.top]
                result["browser"] = processes.webKit
                result["gpu"] = self.gpu()
            }
            let value = result
            DispatchQueue.main.async { completion(value) }
        }
    }

    private func cpu() -> Double? {
        var load = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: load) / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &load) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return nil }
        let ticks = load.cpu_ticks
        let busy = Double(ticks.0) + Double(ticks.1) + Double(ticks.3)
        let total = busy + Double(ticks.2)
        defer { lastCPU = (busy, total) }
        guard let prev = lastCPU, total > prev.1, busy >= prev.0 else { return nil }
        return (busy - prev.0) * 100 / (total - prev.1)
    }

    private func memory() -> [String: UInt64] {
        var result = ["total": ProcessInfo.processInfo.physicalMemory]
        var vm = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: vm) / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        if status == KERN_SUCCESS {
            let used = UInt64(vm.internal_page_count) + UInt64(vm.wire_count) + UInt64(vm.compressor_page_count)
            let purgeable = UInt64(vm.purgeable_count)
            result["used"] = (used - min(used, purgeable)) * UInt64(getpagesize())
        }
        return result
    }

    private func gpu() -> [String: Any]? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { return nil }
            defer { IOObjectRelease(service) }
            guard let stats = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any], let percent = stats["Device Utilization %"] as? NSNumber else { continue }
            var result: [String: Any] = ["device": percent]
            result["mem"] = stats["In use system memory"] as? NSNumber
            return result
        }
    }

    private func processes() -> (top: [[String: Any]], webKit: [String: Any]?) {
        let task = Process(), pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/bin/ps")
        task.arguments = ["-A", "-r", "-o", "pid=,pcpu=,rss=,comm="]
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        task.environment = ["LC_ALL": "C"]
        do { try task.run() } catch { return ([], nil) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        var cpu = 0.0, memory = 0
        var top: [[String: Any]] = []
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let row = line.split(maxSplits: 3, whereSeparator: \.isWhitespace)
            guard row.count == 4, let pid = Int32(row[0]), pid != task.processIdentifier,
                  let percent = Double(row[1]), let rss = Int(row[2]) else { continue }
            let name = (String(row[3]) as NSString).lastPathComponent
            if name.hasPrefix("com.apple.WebKit.") || pid == getpid() {
                cpu += percent
                memory += rss * 1024
            }
            if top.count < 3 { top.append(["name": name, "cpu": percent]) }
        }
        return (top, memory == 0 ? nil : ["label": "Spatial·WebKit 전체", "cpu": cpu, "mem": memory])
    }
}
