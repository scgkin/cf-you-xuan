import SwiftUI
import AppKit

// CF优选：XIU2/CloudflareSpeedTest 的 macOS 原生图形壳子。
// 不修改测速核心，通过子进程调用内置 cfst 二进制，结果以 result.csv 为准。

struct Params: Codable, Equatable {
    var concurrency: Int
    var tries: Int
    var latencyMax: Int
    var latencyMin: Int = 5
    var lossMax: Double
    var speedMin: Double
    var count: Int
    var duration: Int

    var args: [String] {
        ["-n", "\(concurrency)", "-t", "\(tries)", "-tl", "\(latencyMax)",
         "-tll", "\(latencyMin)", "-tlr", String(format: "%.2f", lossMax),
         "-sl", String(format: "%.2f", speedMin), "-dn", "\(count)",
         "-dt", "\(duration)", "-p", "0"]
    }
}

struct Preset: Identifiable {
    let id: String
    let name: String
    let desc: String
    let params: Params
}

let presets: [Preset] = [
    Preset(id: "fast", name: "快速", desc: "先拿到一批可用 IP，日常随手测",
           params: Params(concurrency: 200, tries: 4, latencyMax: 200, lossMax: 0.20, speedMin: 0, count: 10, duration: 8)),
    Preset(id: "strict", name: "严选", desc: "延迟≤100ms、零丢包、速度≥5MB/s；全国通用，按你本地网络实测，可能较慢或无结果",
           params: Params(concurrency: 500, tries: 10, latencyMax: 100, lossMax: 0, speedMin: 5, count: 20, duration: 10)),
    Preset(id: "deep", name: "深度", desc: "更多候选、更长下载测速，重要节点细筛",
           params: Params(concurrency: 500, tries: 10, latencyMax: 150, lossMax: 0, speedMin: 3, count: 30, duration: 15)),
]

struct IPSource: Identifiable {
    let id: String
    let name: String
    let desc: String
    let url: String? // nil = 内置官方网段
}

// 候选 IP 库：第三方列表只作候选池，排名/地区标注不作数，最终以本地实测为准。
let ipSources: [IPSource] = [
    IPSource(id: "official", name: "Cloudflare 官方网段（内置）",
             desc: "官方 IPv4 地址段抽样，最稳，默认", url: nil),
    IPSource(id: "ipdb", name: "IPDB 最佳 CF",
             desc: "ymyuuu/IPDB · 代理/最佳CF候选", url: "https://raw.githubusercontent.com/ymyuuu/IPDB/main/bestcf.txt"),
    IPSource(id: "svip", name: "SVIP-S 高速优选",
             desc: "svip-s/cloudflare_ip · 陕西移动环境测", url: "https://raw.githubusercontent.com/svip-s/cloudflare_ip/main/best_ips.txt"),
    IPSource(id: "lancelot", name: "LancelotRar 电信前100",
             desc: "LancelotRar/best-cf-ips · 电信线路扫描", url: "https://raw.githubusercontent.com/LancelotRar/best-cf-ips/main/best-cf-ip-scanned-top100.txt"),
    IPSource(id: "cleanip", name: "CleanIP 三网聚合",
             desc: "cleanip.io · 电信/联通/移动社区候选", url: "https://cleanip.io/api/cf-best-ip?format=txt"),
    IPSource(id: "hubbylei", name: "Hubbylei 精选",
             desc: "hubbylei/bestcf · 独立精选清单", url: "https://raw.githubusercontent.com/hubbylei/bestcf/main/bestcf.txt"),
    IPSource(id: "ahang", name: "阿杭优选",
             desc: "ahang39/router · 带地区/测速注释", url: "https://raw.githubusercontent.com/ahang39/router/main/all.txt"),
    IPSource(id: "cfnew", name: "CFnew ProxyIP 实测库",
             desc: "byJoey/cfnew-ipdb · 官方网段社区实测，量大自动抽样", url: "https://raw.githubusercontent.com/byJoey/cfnew-ipdb/main/all.txt"),
]

struct ResultRow: Codable, Identifiable {
    var id: String { ip }
    let ip: String
    let sent: Int
    let recv: Int
    let loss: Double
    let latency: Double
    let speed: Double
    let colo: String
    var copyLine: String { "\(ip):443#\(colo)-\(String(format: "%.1f", speed))MBs" }
}

struct HistoryEntry: Codable, Identifiable {
    let id: String
    let time: Date
    let preset: String
    let results: [ResultRow]
    let proxyWarn: Bool
}

@MainActor
final class Runner: ObservableObject {
    @Published var running = false
    @Published var stage = ""
    @Published var current = 0
    @Published var total = 0
    @Published var available = 0
    @Published var message = ""
    @Published var results: [ResultRow] = []
    @Published var proxyWarn = false
    @Published var history: [HistoryEntry] = []
    @Published var elapsed = 0

    private var process: Process?
    private var cancelled = false
    private var buffer = ""
    private var timer: Timer?
    private var startedAt = Date()

    private var dataDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("CF优选")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    init() { loadHistory() }

    func start(preset: Preset, params: Params, sources: [IPSource]) {
        guard !running else { return }
        guard let res = Bundle.main.resourcePath else { message = "找不到 App 资源"; return }
        running = true
        cancelled = false
        stage = "拉取候选 IP 库"
        message = "正在拉取所选 IP 库…"
        Task { @MainActor in
            let (file, note) = await Self.buildCandidateFile(sources: sources, bundledIP: res + "/ip.txt", dir: dataDir)
            if cancelled { running = false; message = "已取消"; return }
            guard let ipFile = file else {
                running = false
                message = note
                return
            }
            if !note.isEmpty { message = note }
            launch(preset: preset, params: params, cfst: res + "/cfst", ipFile: ipFile)
        }
    }

    // 拉取所选 IP 库、提取 IPv4、去重；总量超上限时等距抽样。官方网段原样保留 CIDR。
    nonisolated static func buildCandidateFile(sources: [IPSource], bundledIP: String, dir: URL) async -> (String?, String) {
        var lines: [String] = []
        var seen = Set<String>()
        var notes: [String] = []
        for src in sources {
            if src.url == nil {
                if let text = try? String(contentsOfFile: bundledIP, encoding: .utf8) {
                    for l in text.components(separatedBy: .newlines) where !l.isEmpty && seen.insert(l).inserted {
                        lines.append(l)
                    }
                }
                continue
            }
            guard let url = URL(string: src.url!) else { continue }
            var req = URLRequest(url: url)
            req.timeoutInterval = 25
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
                      let text = String(data: data, encoding: .utf8) else {
                    notes.append("\(src.name) 拉取失败已跳过")
                    continue
                }
                var added = 0
                for ip in extractIPv4(text) where seen.insert(ip).inserted {
                    lines.append(ip); added += 1
                }
                notes.append("\(src.name) +\(added)")
            } catch {
                notes.append("\(src.name) 拉取失败已跳过")
            }
        }
        if lines.isEmpty { return (nil, "所选 IP 库全部拉取失败，检查网络后重试（测速前关代理，但拉库需要能连外网）") }
        let cap = 20000
        if lines.count > cap {
            let stride = Double(lines.count) / Double(cap)
            lines = (0..<cap).map { lines[Int(Double($0) * stride)] }
            notes.append("候选过多已抽样 \(cap)")
        }
        let out = dir.appendingPathComponent("candidates.txt")
        do {
            try lines.joined(separator: "\n").write(to: out, atomically: true, encoding: .utf8)
        } catch {
            return (nil, "写候选文件失败：\(error.localizedDescription)")
        }
        return (out.path, "候选池：" + notes.joined(separator: " · "))
    }

    nonisolated static func extractIPv4(_ text: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: #"\b(?:\d{1,3}\.){3}\d{1,3}\b"#) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            let ip = ns.substring(with: m.range)
            let ok = ip.components(separatedBy: ".").allSatisfy { (Int($0) ?? 999) <= 255 }
            return ok ? ip : nil
        }
    }

    private func launch(preset: Preset, params: Params, cfst: String, ipFile: String) {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cfst)

        let fmt = DateFormatter(); fmt.dateFormat = "yyyyMMdd-HHmmss"
        let runID = fmt.string(from: Date())
        let runDir = dataDir.appendingPathComponent("runs/\(runID)")
        try? FileManager.default.createDirectory(at: runDir, withIntermediateDirectories: true)
        let resultPath = runDir.appendingPathComponent("result.csv").path

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: cfst)
        proc.arguments = params.args + ["-f", ipFile, "-o", resultPath]
        proc.currentDirectoryURL = runDir
        var env = ProcessInfo.processInfo.environment
        for k in ["HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "http_proxy", "https_proxy", "all_proxy"] {
            env.removeValue(forKey: k)
        }
        proc.environment = env

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor in self?.onText(text) }
        }
        proc.terminationHandler = { [weak self] _ in
            Task { @MainActor in self?.finish(runID: runID, preset: preset, resultPath: resultPath) }
        }

        do {
            try proc.run()
        } catch {
            running = false
            message = "启动测速核心失败：\(error.localizedDescription)"
            return
        }
        process = proc
        running = true
        stage = "① 测延迟"
        current = 0; total = 0; available = 0
        proxyWarn = false
        message = "正在测延迟…"
        startedAt = Date(); elapsed = 0
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.elapsed = Int(Date().timeIntervalSince(self.startedAt))
            }
        }
    }

    func cancel() {
        cancelled = true
        guard let proc = process, proc.isRunning else {
            if running { message = "正在取消…" }
            return
        }
        proc.terminate()
        let pid = proc.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
            if proc.isRunning { kill(pid, SIGKILL) }
        }
    }

    private func onText(_ text: String) {
        buffer += text
        let parts = buffer.components(separatedBy: CharacterSet(charactersIn: "\r\n"))
        buffer = parts.last ?? ""
        for raw in parts.dropLast() { onLine(raw) }
    }

    private func onLine(_ raw: String) {
        let line = raw.replacingOccurrences(of: "\u{1B}\\[[0-9;]*[A-Za-z]", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty, running else { return }
        if line.contains("开始延迟测速") { stage = "① 测延迟"; message = "正在测延迟…" }
        if line.contains("开始下载测速") {
            stage = "② 测下载速度"; message = "正在测下载速度…"; current = 0; total = 0
        }
        if let m = line.range(of: #"(\d+)\s*/\s*(\d+)"#, options: .regularExpression) {
            let nums = line[m].components(separatedBy: "/").map { Int($0.trimmingCharacters(in: .whitespaces)) ?? 0 }
            if nums.count == 2 { current = nums[0]; total = nums[1] }
        }
        if let m = line.range(of: #"可用[:：]\s*(\d+)"#, options: .regularExpression) {
            available = Int(line[m].filter(\.isNumber)) ?? available
        }
    }

    private func finish(runID: String, preset: Preset, resultPath: String) {
        timer?.invalidate()
        running = false
        process = nil
        if cancelled {
            message = "已取消，本次结果不计入历史"
            return
        }
        let rows = Self.parseCSV(path: resultPath)
        if rows.isEmpty {
            message = "测完了，但没有 IP 达到这一档条件，换快速档或放宽条件再测"
            return
        }
        results = rows
        proxyWarn = rows.filter { $0.latency < 5 }.count * 2 >= rows.count
        message = "测完，共 \(rows.count) 个达标 IP"
        let entry = HistoryEntry(id: runID, time: Date(), preset: preset.id, results: rows, proxyWarn: proxyWarn)
        history.insert(entry, at: 0)
        if history.count > 50 { history = Array(history.prefix(50)) }
        saveHistory()
    }

    static func parseCSV(path: String) -> [ResultRow] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        var out: [ResultRow] = []
        for (i, line) in text.components(separatedBy: .newlines).enumerated() {
            if i == 0 || line.isEmpty { continue }
            let c = line.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            guard c.count >= 7, !c[0].isEmpty else { continue }
            out.append(ResultRow(ip: c[0], sent: Int(c[1]) ?? 0, recv: Int(c[2]) ?? 0,
                                 loss: Double(c[3]) ?? 0, latency: Double(c[4]) ?? 0,
                                 speed: Double(c[5]) ?? 0, colo: c[6]))
        }
        return out
    }

    private var historyURL: URL { dataDir.appendingPathComponent("history.json") }

    private func loadHistory() {
        guard let data = try? Data(contentsOf: historyURL),
              let entries = try? JSONDecoder().decode([HistoryEntry].self, from: data) else { return }
        history = entries
    }

    private func saveHistory() {
        if let data = try? JSONEncoder().encode(history) {
            try? data.write(to: historyURL, options: .atomic)
        }
    }

    func clearHistory() {
        history = []
        try? FileManager.default.removeItem(at: historyURL)
    }
}

struct ContentView: View {
    @StateObject private var runner = Runner()
    @State private var selected = "strict"
    @State private var proxyOff = false
    @State private var sortKey = "speed"
    @State private var toast = ""
    @State private var params = presets[1].params
    @AppStorage("selectedSources") private var selectedSourcesRaw = "official"

    var selectedSources: [IPSource] {
        let ids = Set(selectedSourcesRaw.split(separator: ",").map(String.init))
        let picked = ipSources.filter { ids.contains($0.id) }
        return picked.isEmpty ? [ipSources[0]] : picked
    }

    var preset: Preset { presets.first { $0.id == selected } ?? presets[1] }

    var sorted: [ResultRow] {
        switch sortKey {
        case "latency": return runner.results.sorted { $0.latency < $1.latency }
        case "loss": return runner.results.sorted { $0.loss < $1.loss }
        default: return runner.results.sorted { $0.speed > $1.speed }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                presetCards
                sourcePicker
                advancedParams
                proxyBar
                actions
                if runner.running || !runner.message.isEmpty { statusBox }
                if runner.proxyWarn { proxyWarnBox }
                resultsBox
                historyBox
                Text("结果只保存在这台 Mac 上 · 测速核心源仓库：github.com/XIU2/CloudflareSpeedTest v2.3.5（GPL-3.0），本 App 只是图形壳子")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            .padding(22)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(minWidth: 860, minHeight: 720)
        .overlay(alignment: .bottom) {
            if !toast.isEmpty {
                Text(toast).padding(.horizontal, 22).padding(.vertical, 11)
                    .background(Color.green, in: Capsule()).foregroundStyle(.white)
                    .padding(.bottom, 26).transition(.opacity)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 13)
                    .fill(LinearGradient(colors: [.orange, Color(red: 0.91, green: 0.36, blue: 0.02)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 48, height: 48)
                Image(systemName: "bolt.fill").foregroundStyle(.white).font(.title2)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("CF优选").font(.title.bold())
                Text("在你自己的网络上测 Cloudflare 最快 IP").foregroundStyle(.secondary).font(.callout)
            }
        }
    }

    private var presetCards: some View {
        HStack(spacing: 12) {
            ForEach(presets) { p in
                VStack(alignment: .leading, spacing: 7) {
                    Text(p.name).font(.headline)
                    Text(p.desc).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(15).frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
                .background(Color(nsColor: .controlBackgroundColor),
                            in: RoundedRectangle(cornerRadius: 16))
                .shadow(color: .black.opacity(0.06), radius: 8, y: 2)
                .overlay(RoundedRectangle(cornerRadius: 16)
                    .stroke(selected == p.id ? Color.orange : Color.secondary.opacity(0.18),
                            lineWidth: selected == p.id ? 2.5 : 1))
                .overlay(alignment: .topTrailing) {
                    if selected == p.id {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.orange).padding(10)
                    }
                }
                .onTapGesture {
                    if !runner.running { selected = p.id; params = p.params }
                }
            }
        }
    }

    private var sourcePicker: some View {
        DisclosureGroup("候选 IP 库（可多选，已选 \(selectedSources.count) 个）") {
            VStack(alignment: .leading, spacing: 9) {
                ForEach(ipSources) { src in
                    Toggle(isOn: Binding(
                        get: { selectedSources.contains { $0.id == src.id } },
                        set: { on in
                            var ids = Set(selectedSources.map(\.id))
                            if on { ids.insert(src.id) } else { ids.remove(src.id) }
                            if ids.isEmpty { ids = ["official"] }
                            selectedSourcesRaw = ids.sorted().joined(separator: ",")
                        })) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(src.name)
                            Text(src.desc).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Text("第三方列表的测试地区、运营商、排名可能失效，只作候选池；最终以你本地实测为准。拉库需要能连外网，测速前仍要关代理。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.top, 8)
            .disabled(runner.running)
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.05), radius: 7, y: 2)
    }

    private var advancedParams: some View {
        DisclosureGroup("高级参数（可改，选档位会自动填入）") {
            Grid(alignment: .leading, horizontalSpacing: 26, verticalSpacing: 10) {
                GridRow {
                    Stepper("并发 \(params.concurrency)", value: $params.concurrency, in: 10...1000, step: 10)
                    Stepper("延迟探测 \(params.tries) 次", value: $params.tries, in: 1...20)
                    Stepper("延迟上限 \(params.latencyMax)ms", value: $params.latencyMax, in: 20...1000, step: 10)
                }
                GridRow {
                    Stepper("丢包上限 \(Int(params.lossMax * 100))%",
                            value: $params.lossMax, in: 0...1, step: 0.05)
                    Stepper("速度下限 \(String(format: "%.1f", params.speedMin))MB/s",
                            value: $params.speedMin, in: 0...50, step: 0.5)
                    Stepper("下载测速 \(params.count) 个", value: $params.count, in: 1...100)
                }
                GridRow {
                    Stepper("单个测速 \(params.duration) 秒", value: $params.duration, in: 1...30)
                    Button("恢复本档默认") { params = preset.params }
                }
            }
            .padding(.top, 8)
            .disabled(runner.running)
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.05), radius: 7, y: 2)
    }

    private var proxyBar: some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: $proxyOff).labelsHidden()
            Text("测速前请先关闭代理 / VPN / TUN 增强模式（小火箭、Clash 等全部关掉），否则测出来的是代理的线路，不是你家宽带的。确认已关闭再勾选。")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(Color.yellow.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.yellow.opacity(0.5)))
    }

    private var actions: some View {
        HStack(spacing: 12) {
            Button {
                runner.start(preset: preset, params: params, sources: selectedSources)
            } label: {
                Text(proxyOff ? "开始优选" : "勾选上面确认后开始优选")
                    .font(.title3.bold()).frame(maxWidth: .infinity).padding(.vertical, 8)
            }
            .buttonStyle(.borderedProminent).tint(.orange)
            .disabled(!proxyOff || runner.running)
            if runner.running {
                Button("停止", role: .destructive) { runner.cancel() }
                    .buttonStyle(.bordered).controlSize(.large)
            }
        }
    }

    private var statusBox: some View {
        VStack(alignment: .leading, spacing: 9) {
            if runner.running {
                HStack {
                    Text(runner.stage).bold()
                    if runner.total > 0 {
                        Text("\(runner.current) / \(runner.total)" +
                             (runner.stage.contains("延迟") && runner.available > 0 ? " · 可用 \(runner.available)" : ""))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("已用 \(runner.elapsed / 60)分\(runner.elapsed % 60)秒").foregroundStyle(.secondary)
                }
                if runner.total > 0 {
                    ProgressView(value: Double(runner.current), total: Double(max(runner.total, 1)))
                        .tint(.orange)
                } else {
                    ProgressView().progressViewStyle(.linear).tint(.orange)
                }
            }
            if !runner.message.isEmpty { Text(runner.message) }
        }
        .padding(15)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
        .shadow(color: .black.opacity(0.05), radius: 7, y: 2)
    }

    private var proxyWarnBox: some View {
        Text("⚠️ 本次结果延迟异常低，很可能测速时代理没关干净，结果不可信。关掉代理后重新测。")
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.red.opacity(0.13), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.red.opacity(0.5)))
    }

    private var resultsBox: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("测速结果").font(.headline)
                Spacer()
                Picker("", selection: $sortKey) {
                    Text("按速度").tag("speed")
                    Text("按延迟").tag("latency")
                    Text("按丢包").tag("loss")
                }.pickerStyle(.segmented).frame(width: 240).labelsHidden()
            }
            if sorted.isEmpty {
                Text("还没有结果\n选好档位，关代理，点开始优选")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity).padding(.vertical, 30)
            } else {
                Table(sorted) {
                    TableColumn("IP 地址") { r in Text(r.ip).font(.system(.body, design: .monospaced)) }
                    TableColumn("平均延迟") { r in Text(String(format: "%.1f ms", r.latency)) }
                    TableColumn("丢包率") { r in Text(String(format: "%.0f%%", r.loss * 100)) }
                    TableColumn("下载速度") { r in
                        Text(String(format: "%.2f MB/s", r.speed)).foregroundStyle(.green).bold()
                    }
                    TableColumn("地区") { r in Text(r.colo) }
                    TableColumn("") { r in
                        Button("复制") { copy(r.copyLine) }.buttonStyle(.borderless)
                    }.width(52)
                }
                .frame(height: min(CGFloat(sorted.count) * 30 + 34, 380))
                HStack(spacing: 10) {
                    Button("复制前 5 个") { copyTop(5) }
                    Button("复制前 10 个") { copyTop(10) }
                    Button("复制全部") { copyTop(999) }
                    Button("导出 TXT") { exportFile(csv: false) }
                    Button("导出 CSV") { exportFile(csv: true) }
                }
            }
        }
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
        .shadow(color: .black.opacity(0.05), radius: 7, y: 2)
    }

    private var historyBox: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("历史记录").font(.headline)
                Spacer()
                Button("清空") { runner.clearHistory() }.buttonStyle(.borderless)
            }
            if runner.history.isEmpty {
                Text("暂无历史").foregroundStyle(.secondary)
            } else {
                ForEach(runner.history.prefix(10)) { e in
                    Button {
                        runner.results = e.results
                        runner.proxyWarn = e.proxyWarn
                        runner.message = "已载入历史结果（\(e.results.count) 个）"
                    } label: {
                        HStack {
                            Text("\(e.time.formatted(date: .abbreviated, time: .shortened)) · \(presetName(e.preset))" +
                                 (e.proxyWarn ? " · ⚠️疑似走代理" : ""))
                            Spacer()
                            Text("\(e.results.count) 个 · 最快 \(e.results.first?.ip ?? "") " +
                                 String(format: "%.1fMB/s", e.results.first?.speed ?? 0))
                                .foregroundStyle(.secondary)
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Divider()
                }
            }
        }
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
        .shadow(color: .black.opacity(0.05), radius: 7, y: 2)
    }

    private func presetName(_ id: String) -> String {
        presets.first { $0.id == id }?.name ?? id
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        toast = "已复制"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { toast = "" }
    }

    private func copyTop(_ n: Int) {
        copy(sorted.prefix(n).map(\.copyLine).joined(separator: "\n"))
    }

    private func exportFile(csv: Bool) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = csv ? "cf优选结果.csv" : "cf优选结果.txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let content: String
        if csv {
            content = "IP,已发送,已接收,丢包率,平均延迟,下载速度(MB/s),地区码\n" +
                sorted.map { "\($0.ip),\($0.sent),\($0.recv),\($0.loss),\($0.latency),\($0.speed),\($0.colo)" }
                    .joined(separator: "\n")
        } else {
            content = sorted.map(\.copyLine).joined(separator: "\n")
        }
        try? ("\u{FEFF}" + content).write(to: url, atomically: true, encoding: .utf8)
        toast = "已导出"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { toast = "" }
    }
}

@main
struct CFYouXuanApp: App {
    var body: some Scene {
        WindowGroup("CF优选") {
            ContentView()
        }
        .windowResizability(.contentMinSize)
    }
}
