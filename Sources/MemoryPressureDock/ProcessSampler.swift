import AppKit
import Darwin

struct ProcessEntry: Identifiable {
    let id: String          // 集約キー（.app のパス）または "pid:<pid>"
    let name: String
    let bytes: UInt64       // phys_footprint（アクティビティモニタの「メモリ」と同じ指標）
    let cpuPercent: Double  // 全コアを使い切りで100（全体のCPU使用率と同じ基準）。前回の集計との差分から求める（初回は0）
    let processCount: Int
    let isAggregatedApp: Bool
}

struct ProcessSample {
    let topMemory: [ProcessEntry]
    let topCPU: [ProcessEntry]
    let cpuAvailable: Bool     // 前回の集計がなく、CPU使用率をまだ求められないときはfalse
    let readableCount: Int
    let unreadableCount: Int   // 権限がなく使用量を読めなかったプロセス数
}

/// プロセスごとのメモリ使用量とCPU使用率を集計する。重い処理なのでバックグラウンドで呼ぶ。
/// CPU使用率は、`proc_pid_rusage`のCPU時間（user＋system）を前回の呼び出しと比べた差分から求める。
///
/// 集約ルール:
/// 1. 実行ファイルのパスが `xxx.app/` の内側にあるプロセスは、パス上で最も外側の `.app` に属する
///    （例: Chrome のヘルパーは `/Applications/Google Chrome.app/Contents/Frameworks/.../Helpers/...` にある）。
/// 2. 1 に当てはまらないプロセスは、親をたどって最初に見つかる `.app` のプロセスに属する
///    （例: 自作アプリの中で動くシェル、エージェント、開発サーバー）。
/// 3. どちらでも決まらないもの（親が launchd の CLI、システムの XPC サービスなど）は個別に扱う。
///    親子関係のない WebKit の WebContent などは、公開 API では所属を判定できないのでここに入る。
final class ProcessSampler {
    private var nameCache: [String: String] = [:]
    private var previousCPU: [pid_t: UInt64] = [:]   // pidごとのCPU時間（ナノ秒）
    private var previousTime: UInt64?                 // 前回の集計時刻（ナノ秒）

    private static let timebase: mach_timebase_info_data_t = {
        var t = mach_timebase_info_data_t()
        mach_timebase_info(&t)
        return t
    }()

    private static func nanoseconds(_ ticks: UInt64) -> UInt64 {
        ticks &* UInt64(timebase.numer) / UInt64(timebase.denom)
    }

    /// 前回の集計を捨てる。次の集計はCPU使用率を出さず、その次から出す。
    func reset() {
        previousCPU = [:]
        previousTime = nil
    }

    func sample(limit: Int = 3) -> ProcessSample {
        let pids = Self.allPIDs().filter { $0 > 0 }
        var paths: [pid_t: String] = [:]
        var parents: [pid_t: pid_t] = [:]
        for pid in pids {
            if let path = Self.executablePath(of: pid) { paths[pid] = path }
            if let ppid = Self.parentPID(of: pid) { parents[pid] = ppid }
        }
        var groups: [String: (name: String, bytes: UInt64, cpuNanos: UInt64, count: Int, isApp: Bool)] = [:]
        var readable = 0
        var unreadable = 0
        let now = Self.nanoseconds(mach_absolute_time())
        let elapsed = previousTime.map { now &- $0 }
        var currentCPU: [pid_t: UInt64] = [:]

        for pid in pids {
            guard let usage = Self.usage(of: pid) else { unreadable += 1; continue }
            let footprint = usage.footprint
            // 前回の集計がないとき（初回）は差分を取れないので0にする。
            // 前回の集計の後に始まったプロセスは、CPU時間の全体が今回の分になる。
            let cpuNanos = usage.cpuNanos
            currentCPU[pid] = cpuNanos
            let cpuDelta: UInt64 = elapsed == nil ? 0 : cpuNanos &- min(previousCPU[pid] ?? 0, cpuNanos)
            readable += 1
            let path = paths[pid]
            if let bundle = Self.owningAppBundle(of: pid, paths: paths, parents: parents) {
                let name = appName(for: bundle)
                var g = groups[bundle] ?? (name, 0, 0, 0, true)
                g.bytes += footprint
                g.cpuNanos += cpuDelta
                g.count += 1
                groups[bundle] = g
            } else {
                let name = path.map { ($0 as NSString).lastPathComponent } ?? Self.shortName(of: pid) ?? "PID \(pid)"
                groups["pid:\(pid)"] = (name, footprint, cpuDelta, 1, false)
            }
        }

        previousCPU = currentCPU
        previousTime = now

        let coreCount = Double(max(ProcessInfo.processInfo.processorCount, 1))
        let entries = groups.map { key, g in
            let percent = elapsed.map { $0 > 0 ? Double(g.cpuNanos) / Double($0) * 100 / coreCount : 0 } ?? 0
            return ProcessEntry(id: key, name: g.name, bytes: g.bytes, cpuPercent: percent,
                                processCount: g.count, isAggregatedApp: g.isApp)
        }
        let topMemory = entries.sorted { $0.bytes > $1.bytes }.prefix(limit)
        let topCPU = entries.sorted { $0.cpuPercent > $1.cpuPercent }.prefix(limit)
        return ProcessSample(topMemory: Array(topMemory), topCPU: Array(topCPU), cpuAvailable: elapsed != nil,
                             readableCount: readable, unreadableCount: unreadable)
    }

    private func appName(for bundlePath: String) -> String {
        if let cached = nameCache[bundlePath] { return cached }
        let name = FileManager.default.displayName(atPath: bundlePath)
            .replacingOccurrences(of: ".app", with: "", options: [.anchored, .backwards])
        nameCache[bundlePath] = name
        return name
    }

    static func outermostAppBundle(in path: String) -> String? {
        guard let range = path.range(of: ".app/") else { return nil }
        return String(path[path.startIndex..<path.index(range.lowerBound, offsetBy: 4)])
    }

    /// 自分のパス、なければ親をたどって、最初に見つかる `.app` を返す。
    /// 親をたどる段数に上限を置き、親子関係が壊れていても無限に回らないようにする。
    static func owningAppBundle(of pid: pid_t, paths: [pid_t: String], parents: [pid_t: pid_t]) -> String? {
        var current = pid
        for _ in 0..<64 {
            if let path = paths[current], let bundle = outermostAppBundle(in: path) { return bundle }
            guard let parent = parents[current], parent > 1, parent != current else { return nil }
            current = parent
        }
        return nil
    }

    /// 親のPID。他のユーザーのプロセスでも読める`PROC_PIDT_SHORTBSDINFO`を使う。
    /// ターミナルのシェルの親は、多くの場合root権限で動く`login`で、`PROC_PIDTBSDINFO`ではその先のアプリまでたどれない。
    static func parentPID(of pid: pid_t) -> pid_t? {
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        let n = proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size)
        return n == size ? pid_t(info.pbsi_ppid) : nil
    }

    private static func allPIDs() -> [pid_t] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 128)
        let n = pids.withUnsafeMutableBufferPointer {
            proc_listallpids($0.baseAddress, Int32($0.count * MemoryLayout<pid_t>.stride))
        }
        guard n > 0 else { return [] }
        return Array(pids.prefix(Int(n)))
    }

    private static func usage(of pid: pid_t) -> (footprint: UInt64, cpuNanos: UInt64)? {
        var info = rusage_info_v4()
        let r = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        guard r == 0 else { return nil }
        return (info.ri_phys_footprint, nanoseconds(info.ri_user_time &+ info.ri_system_time))
    }

    private static func executablePath(of pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 4096)
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        return n > 0 ? String(cString: buf) : nil
    }

    private static func shortName(of pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 256)
        let n = proc_name(pid, &buf, UInt32(buf.count))
        return n > 0 ? String(cString: buf) : nil
    }
}
