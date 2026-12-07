import Darwin

/// 全体のCPU使用率。`host_processor_info`のティック数を前回と比べた差分から求める
/// （アクティビティモニタの「CPU負荷」のuser＋systemと同じ考え方）。
final class CPUSampler {
    private var previous: (busy: UInt64, total: UInt64)?

    func reset() { previous = nil }

    /// 0〜100の使用率。初回と、取得に失敗したときはnilを返す。
    func sample() -> Double? {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        let kr = host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount)
        guard kr == KERN_SUCCESS, let info else { return nil }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: info)),
                          vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride))
        }
        var busy: UInt64 = 0
        var total: UInt64 = 0
        for cpu in 0..<Int(cpuCount) {
            let base = cpu * Int(CPU_STATE_MAX)
            let user = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]))
            let system = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]))
            let nice = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))
            let idle = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]))
            busy += user + system + nice
            total += user + system + nice + idle
        }
        defer { previous = (busy, total) }
        guard let prev = previous, total > prev.total else { return nil }
        return Double(busy - prev.busy) / Double(total - prev.total) * 100
    }
}
