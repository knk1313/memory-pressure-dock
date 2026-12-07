import MacSettingsUI
import SwiftUI

enum Format {
    static func bytes(_ value: UInt64?) -> String {
        guard let value else { return "取得できません" }
        return format(Int64(clamping: value), style: .memory)
    }
    static func percent(_ value: Double) -> String { String(format: "%.0f%%", value) }
    static func rate(_ bytesPerSecond: Double) -> String {
        format(Int64(bytesPerSecond.rounded()), style: .decimal) + "/秒"
    }
    static func bitsPerSecond(_ bps: Double) -> String {
        let mbps = bps / 1_000_000
        return mbps >= 100 ? String(format: "%.0f Mbps", mbps) : String(format: "%.1f Mbps", mbps)
    }
    /// 計測した 0 を「Zero KB」ではなく数字で出す（「取得できません」と区別するため）。
    private static func format(_ bytes: Int64, style: ByteCountFormatter.CountStyle) -> String {
        let f = ByteCountFormatter()
        f.countStyle = style
        f.allowsNonnumericFormatting = false
        return f.string(fromByteCount: bytes)
    }
}

struct PanelView: View {
    @ObservedObject var model: PanelModel
    var onQuit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            memorySection
            cpuSection
            networkSection
            HStack {
                Spacer()
                Button("終了", action: onQuit).buttonStyle(.settings)
            }
        }
        .padding(16)
        .frame(width: 360)
    }

    // MARK: メモリ

    private var memorySection: some View {
        SettingsSection("メモリ") {
            SettingsRow(title: "メモリプレッシャー") {
                HStack(spacing: 6) {
                    Circle().fill(Color(nsColor: model.pressure.color)).frame(width: 10, height: 10)
                        .accessibilityHidden(true)
                    Text(model.pressure.label).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            SettingsDivider()
            row("使用メモリ", usedText)
            SettingsDivider()
            row("スワップ使用量", Format.bytes(model.memory?.swapUsed))
            SettingsDivider()
            VStack(alignment: .leading, spacing: 6) {
                Text("メモリ使用量が多いアプリ・プロセス").font(.subheadline).fontWeight(.medium)
                processList(\.topMemory) { Format.bytes($0.bytes) }
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
        }
    }

    // MARK: CPU

    private var cpuSection: some View {
        SettingsSection("CPU", footer: "アプリ・プロセスの使用率は、1コアを使い切ると100%です。複数のコアを使うと100%を超えます。") {
            row("CPU使用率", model.cpuUsage.map(Format.percent) ?? "計測中…")
            SettingsDivider()
            VStack(alignment: .leading, spacing: 6) {
                Text("CPU使用率が高いアプリ・プロセス").font(.subheadline).fontWeight(.medium)
                if model.processes?.cpuAvailable == false {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text("計測中…").foregroundStyle(.secondary) }
                } else {
                    processList(\.topCPU) { Format.percent($0.cpuPercent) }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
        }
    }

    @ViewBuilder private func processList(_ keyPath: KeyPath<ProcessSample, [ProcessEntry]>,
                                          value: @escaping (ProcessEntry) -> String) -> some View {
        if let sample = model.processes {
            if sample[keyPath: keyPath].isEmpty {
                Text("取得できません").foregroundStyle(.secondary)
            } else {
                ForEach(Array(sample[keyPath: keyPath].enumerated()), id: \.element.id) { index, entry in
                    HStack {
                        Text("\(index + 1).").monospacedDigit().foregroundStyle(.secondary)
                        Text(entry.name).lineLimit(1).truncationMode(.middle)
                        if entry.processCount > 1 {
                            Text("(\(entry.processCount)プロセス)").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(value(entry)).monospacedDigit()
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        } else {
            HStack(spacing: 6) { ProgressView().controlSize(.small); Text("集計中…").foregroundStyle(.secondary) }
        }
    }

    private var usedText: String {
        guard let m = model.memory else { return "集計中…" }
        if m.used == nil && m.total == nil { return "取得できません" }
        return "\(Format.bytes(m.used)) / \(Format.bytes(m.total))"
    }

    // MARK: ネットワーク

    private var networkSection: some View {
        SettingsSection("ネットワーク", footer: "現在流れているデータ量です。回線の最大速度ではありません。") {
            row("接続状態", model.network?.stateLabel ?? "確認中…")
            SettingsDivider()
            row("接続種別", connectionKindText)
            SettingsDivider()
            row("下り通信量", downText)
            SettingsDivider()
            row("上り通信量", upText)
            SettingsDivider()
            SettingsRow(title: "接続を確認") {
                Button("確認") { model.runConnectivityCheck() }
                    .buttonStyle(.settings)
                    .disabled(isChecking)
            }
            checkResult
                .padding(.horizontal, 14).padding(.bottom, 8)
        }
    }

    private var isChecking: Bool { if case .measuring = model.check { return true } else { return false } }

    private var connectionKindText: String {
        guard let n = model.network else { return "確認中…" }
        guard n.state == .connected else { return "—" }
        var text = n.kind
        if let ssid = n.wifiName, !ssid.isEmpty { text += "（\(ssid)）" }
        if let iface = n.interfaceName { text += " · \(iface)" }
        return text
    }

    private var downText: String {
        switch model.throughput {
        case .measuring: return "計測中…"
        case .unavailable: return "取得できません"
        case .rate(let r): return Format.rate(r.down)
        }
    }

    private var upText: String {
        switch model.throughput {
        case .measuring: return "計測中…"
        case .unavailable: return "取得できません"
        case .rate(let r): return Format.rate(r.up)
        }
    }

    @ViewBuilder private var checkResult: some View {
        switch model.check {
        case .idle:
            Text("下り・上りの回線速度を約\(SpeedTest.maxRuntime)秒かけて測ります（Apple のサーバーへ数百MBを送受信します）")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .measuring(let startedAt):
            TimelineView(.periodic(from: startedAt, by: 1)) { context in
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("測定中… \(Int(context.date.timeIntervalSince(startedAt)))秒").monospacedDigit()
                }
            }
        case .success(let r):
            VStack(alignment: .leading, spacing: 6) {
                row("下り速度", Format.bitsPerSecond(r.downBitsPerSecond))
                row("上り速度", Format.bitsPerSecond(r.upBitsPerSecond))
                row("応答時間", r.baseRTTMilliseconds.map { "\(Int($0.rounded())) ms" } ?? "取得できません")
                Text("測定先: \(r.endpoint ?? "取得できません")").font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
        case .failure(let reason):
            Text("失敗: \(reason)").foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        case .timeout:
            Text("タイムアウト（\(Int(SpeedTest.timeout))秒以内に終わりませんでした）").foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        SettingsRow(title: label) {
            Text(value).monospacedDigit().foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }
}
