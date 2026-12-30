import Foundation
import Darwin

enum AppLanguage { case chs, eng }

@main
struct ResourceStress {
    @MainActor static func cycle(_ n: Int) async throws {
        weak var audio: AudioManager?
        weak var sampler: MonitorUpdateScheduler?
        do {
            let a = AudioManager()
            let s = MonitorUpdateScheduler()
            audio = a
            sampler = s
            var ready = false
            a.onStateChanged = { ready = true }
            let mode = CommandLine.arguments[1]
            if ["all", "scheduler"].contains(mode) { s.start { _ in } }
            if ["all", "audio"].contains(mode) { a.start() }
            switch mode {
            case "power":
                let observer = BatteryPowerSourceObserver()
                observer.start {}
                observer.stop()
            case "battery": _ = BatteryMonitor.snapshot()
            case "network":
                var network = NetworkMonitor()
                _ = network.snapshot()
            case "storage": _ = StorageMonitor.snapshot()
            case "hardware": _ = HardwareMonitor.snapshot()
            default: break
            }
            if ["all", "audio"].contains(mode), n % 5 != 0 {
                let deadline = ContinuousClock.now + .seconds(4)
                while !ready && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
                precondition(ready)
            }
            s.stop()
            a.stop()
        }
        precondition(audio == nil && sampler == nil)
    }

    static func measure(_ iteration: Int) {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / 4)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        precondition(result == 0)
        var names: mach_port_name_array_t?
        var types: mach_port_type_array_t?
        var ports: mach_msg_type_number_t = 0, typeCount: mach_msg_type_number_t = 0
        precondition(mach_port_names(mach_task_self_, &names, &ports, &types, &typeCount) == KERN_SUCCESS)
        let states = UnsafeBufferPointer(start: types, count: Int(typeCount))
        let dead = states.filter { $0 & (UInt32(1) << (16 + MACH_PORT_RIGHT_DEAD_NAME)) != 0 }.count
        let recv = states.filter { $0 & (UInt32(1) << (16 + MACH_PORT_RIGHT_RECEIVE)) != 0 }.count
        vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: names)), vm_size_t(ports) * 4)
        vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: types)), vm_size_t(typeCount) * 4)
        var refs: mach_port_urefs_t = 0
        precondition(mach_port_get_refs(mach_task_self_, MachHost.port, mach_port_right_t(MACH_PORT_RIGHT_SEND), &refs) == KERN_SUCCESS)
        let fd = (0..<1024).filter { fcntl(Int32($0), F_GETFD) >= 0 }.count
        print("iteration=\(iteration) rssKiB=\(info.resident_size / 1024) fd=\(fd) ports=\(ports) hostRefs=\(refs) recv=\(recv) dead=\(dead)")
    }

    @MainActor static func main() async throws {
        guard CommandLine.arguments.count == 3, let n = Int(CommandLine.arguments[2]), n > 0,
              ["power", "audio", "scheduler", "battery", "network", "storage", "hardware", "all"].contains(CommandLine.arguments[1])
        else { fatalError("usage: ResourceStress all|power|audio|scheduler|battery|network|storage|hardware iterations") }
        // 第 0 轮用于预热。分开运行各模式，避免相互掩盖端口增长。
        for index in 0...n {
            try await cycle(index)
            if index % 50 == 0 {
                try await Task.sleep(for: .milliseconds(150))
                measure(index)
            }
        }
        try await Task.sleep(for: .milliseconds(500))
        measure(n)
    }
}
