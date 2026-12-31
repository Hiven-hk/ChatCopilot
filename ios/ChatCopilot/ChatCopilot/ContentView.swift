import SwiftUI
import UIKit

struct ContentView: View {
    @State private var targetText = ""
    @State private var recentText = ""
    @State private var manualStage: StageLabel? = nil
    @State private var replyStyle: OfflineTemplateEngine.ReplyStyle = .auto
    @State private var tone = ToneProfile()
    @State private var consent = LocalStore.shared.consent
    @State private var rehearsal = LocalStore.shared.rehearsalMode
    @State private var baseURL = LocalStore.shared.baseURL
    @State private var pairingCode = ""
    @State private var pairMessage = ""
    @State private var connectionMessage = ""

    @State private var candidates: [CandidatePayload] = []
    @State private var stageInfo: StageInfo?
    @State private var signalAnalysis: SignalAnalysis?
    @State private var degradedMode = "none"
    @State private var ragStatus = "unknown"
    @State private var conversationId = ""
    @State private var blockedMessage: String?
    @State private var errorMessage: String?
    @State private var isLoading = false
    @State private var copiedId: String?
    @State private var showingSettings = false
    @State private var showingHistory = false
    /// 演练模式每次点生成递增，用于轮转风格与候选池，避免同一句输入每次都一样
    @State private var rehearsalTick = 0
    // 大模型直连（手机直接调用厂商接口，不经过自建服务端）
    @State private var directBaseURL = ""
    @State private var directModel = ""
    @State private var directAPIKey = ""
    @State private var directPresetIndex = 0
    @State private var directTestMessage = ""
    @State private var kbConfigMessage = ""
    @State private var directReady = LocalStore.shared.hasDirectLLM

    private let store = LocalStore.shared

    private let llmPresets: [(name: String, baseURL: String, model: String)] = [
        ("DeepSeek", "https://api.deepseek.com/chat/completions", "deepseek-chat"),
        ("通义千问", "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions", "qwen-plus"),
        ("智谱 GLM", "https://open.bigmodel.cn/api/paas/v4/chat/completions", "glm-4-flash"),
        ("豆包（火山方舟）", "https://ark.cn-beijing.volces.com/api/v3/chat/completions", ""),
        ("自定义", "", "")
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    headerCard
                    consentCard
                    rehearsalSamplesCard
                    contextCard
                    toneCard
                    actionRow
                    resultArea
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("聊天回复助手")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    HStack {
                        Button("历史") { showingHistory = true }
                        Button("设置") { showingSettings = true }
                    }
                }
            }
            .sheet(isPresented: $showingSettings) { settingsView }
            .sheet(isPresented: $showingHistory) { historyView }
        }
        // 点空白处收起键盘（与微信一致）；落在输入框上的点击照常唤起键盘
        .background(TapOutsideDismissKeyboard().frame(width: 1, height: 1))
    }

    // MARK: - 顶部状态

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("主体 App · 生成与决策中心", systemImage: "bubble.left.and.text.bubble.right")
                    .font(.headline)
                Spacer()
                Toggle("演练模式", isOn: $rehearsal)
                    .labelsHidden()
                    .onChange(of: rehearsal) { _, v in
                        store.rehearsalMode = v
                        if v { clearResults() }
                    }
            }
            Text(rehearsal
                 ? "演练模式：无联网、不调用 AI、不发送，仅展示本地离线模板候选。"
                 : "正常工作：仅本主体 App 出网生成；不会自动发送，不会读取其他 App 聊天记录。")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("键盘用法：把对方消息粘贴到输入框 → 切到「聊天回复助手」键盘自动出 5 条候选 → 点一条直接替换；键盘零外网、无需完全访问。")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - 同意开关（权威值仅本机）

    private var consentCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("隐私与授权").font(.subheadline.weight(.semibold))
            Toggle("允许本次对话文本上云生成", isOn: Binding(
                get: { consent.contextUpload },
                set: { consent.contextUpload = $0; store.consent = consent }
            ))
            .font(.footnote)
            Text(consent.contextUpload
                 ? "已授权：仅本次主动粘贴的内容会经 HTTPS 发送至你配置的服务端或大模型厂商，不发送其他内容。"
                 : "默认关闭：不发送任何文本，服务端将拒绝上云请求（40302），可切「演练模式」离线体验。")
                .font(.caption2)
                .foregroundStyle(.secondary)
            HStack {
                Text("历史保留")
                Picker("", selection: Binding(
                    get: { consent.historyRetentionDays },
                    set: { consent.historyRetentionDays = $0; store.consent = consent }
                )) {
                    Text("不保留 (0天)").tag(0)
                    Text("7 天").tag(7)
                    Text("30 天").tag(30)
                }
                .pickerStyle(.segmented)
            }
            Toggle("允许匿名反馈进入语料候选池（默认关）", isOn: Binding(
                get: { consent.corpusOptIn },
                set: { consent.corpusOptIn = $0; store.consent = consent }
            ))
            .font(.caption)
        }
        .padding(12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - 演练样例

    private var rehearsalSamplesCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("演练样例（离线，点选即填入）").font(.subheadline.weight(.semibold))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(RehearsalSample.all) { sample in
                        Button(sample.title) {
                            targetText = sample.target
                            recentText = sample.recent.joined(separator: "\n")
                            manualStage = sample.stage == .UNKNOWN ? nil : sample.stage
                            clearResults()
                        }
                        .font(.caption)
                        .buttonStyle(.bordered)
                    }
                }
            }
        }
        .padding(12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - 上下文输入

    private var contextCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("对方最新回复").font(.subheadline.weight(.semibold))
                Spacer()
                Button("粘贴") {
                    // 仅用户主动点击时读取剪贴板，不静默读取
                    if let s = UIPasteboard.general.string { targetText = s }
                }
                .font(.caption)
                .buttonStyle(.bordered)
            }
            TextEditor(text: $targetText)
                .frame(minHeight: 70)
                .padding(6)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
                .onChange(of: targetText) { _, _ in blockedMessage = nil }

            HStack {
                Text("连续上下文（可选，每行一条）").font(.caption.weight(.semibold))
                Spacer()
                Button("粘贴") {
                    if let s = UIPasteboard.general.string { recentText = s }
                }
                .font(.caption)
                .buttonStyle(.bordered)
            }
            TextEditor(text: $recentText)
                .frame(minHeight: 70)
                .padding(6)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
                .font(.footnote)

            HStack {
                Text("阶段").font(.caption.weight(.semibold))
                Picker("", selection: $manualStage) {
                    Text("自动识别").tag(Optional<StageLabel>.none)
                    ForEach([StageLabel.S1, .S2, .S3, .S4, .S5, .S6, .S7, .S8, .S9]) { Text($0.displayName).tag(Optional($0)) }
                }
                .pickerStyle(.menu)
            }
            HStack {
                Text("话术体系").font(.caption.weight(.semibold))
                Picker("", selection: $replyStyle) {
                    ForEach(OfflineTemplateEngine.ReplyStyle.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.menu)
            }
            Text("已加载 S1–S9 全阶段模板 + 迷男 M3 / 冷读术 / 温和推拉 / 稳定陪伴风格，每次至少 5 条候选。")
                .font(.caption2).foregroundStyle(.secondary)
            Text("选了具体话术体系（冷读术 / M3 吸引 / M3 舒适 / 温和推拉 / 稳定陪伴）时：大模型会按该体系生成并优先把贴合体系的候选排前面；离线演练也会先识别对方意图/情绪、回引对方原话片段再拼装候选。")
                .font(.caption2).foregroundStyle(.secondary)
            Text("演练模式每点一次「演练生成」会自动轮换话术体系与候选池，同一句输入也能换出新候选。")
                .font(.caption2).foregroundStyle(.secondary)
            Text("阶段由最新回复与连续上下文信号判定，不按轮次硬切；明确拒绝/冷淡时强制停止推进，手动覆盖不能绕过门控。")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - 语气画像

    private var toneCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("语气画像（仅离散数值，不含真实姓名/身份）").font(.subheadline.weight(.semibold))
            slider("温暖", value: $tone.warmth)
            slider("幽默", value: $tone.humor)
            slider("直接", value: $tone.directness)
            slider("正式", value: $tone.formality)
        }
        .padding(12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private func slider(_ title: String, value: Binding<Double>) -> some View {
        HStack {
            Text(title).font(.caption).frame(width: 40, alignment: .leading)
            Slider(value: value, in: 0...1, step: 0.1)
            Text(String(format: "%.1f", value.wrappedValue)).font(.caption2).frame(width: 28)
        }
    }

    // MARK: - 操作

    private var actionRow: some View {
        HStack(spacing: 10) {
            Button(action: { Task { await generate() } }) {
                if isLoading {
                    ProgressView().frame(maxWidth: .infinity)
                } else {
                    Label(rehearsal ? "演练生成（离线）" : (directReady ? "生成候选（大模型直连）" : "生成候选"), systemImage: "sparkles")
                        .frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(isLoading || targetText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || blockedMessage != nil)

            Button("清空") { clearResults(); targetText = ""; recentText = "" }
                .buttonStyle(.bordered)
        }
    }

    // MARK: - 结果区

    @ViewBuilder
    private var resultArea: some View {
        if let blockedMessage {
            VStack(alignment: .leading, spacing: 8) {
                Label("已停止推进", systemImage: "hand.raised.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.orange)
                Text(blockedMessage).font(.footnote)
                Text("尊重对方边界；「换一批」不可解锁拦截。如需调整语境，请修改输入后重新生成。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
        }
        if let errorMessage {
            VStack(alignment: .leading, spacing: 6) {
                Label("本次未完成生成", systemImage: "exclamationmark.triangle")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.red)
                Text(errorMessage).font(.footnote)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        }
        if let stageInfo {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("识别阶段: \(stageInfo.stage.displayName)")
                    Text(String(format: "%.0f%%", stageInfo.confidence * 100))
                    Text("来源: \(stageInfo.source)")
                    Spacer()
                }
                if let a = signalAnalysis {
                    Text("信号 \(a.signals.joined(separator: ",")) · 场景 \(a.scenes.joined(separator: ",")) · 风险 \(a.risk)")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            .font(.caption)
            .padding(10)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10))
        }
        if !candidates.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("候选话术（\(candidates.count) 条）").font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("RAG: \(ragStatus) · 降级: \(degradedMode)")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                ForEach(candidates) { c in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(c.styleTag).font(.caption.weight(.semibold))
                            Text(c.stage.shortName).font(.caption2).padding(.horizontal, 5)
                                .background(.blue.opacity(0.12), in: Capsule())
                            Text(c.origin.displayName).font(.caption2).foregroundStyle(.secondary)
                            Spacer()
                        }
                        Text(c.text).font(.body)
                        HStack(spacing: 8) {
                            Button(copiedId == c.id ? "已复制" : "复制（不自动发送）") {
                                UIPasteboard.general.string = c.text
                                copiedId = c.id
                                appendHistory(text: c.text, stage: c.stage.rawValue)
                                Task { try? await APIClient.shared.sendFeedback(
                                    conversationId: c.conversationId, candidateId: c.id,
                                    action: "copied", stage: c.stage,
                                    corpusOptIn: consent.corpusOptIn) }
                            }
                            .font(.caption)
                            .buttonStyle(.bordered)
                            Button("不合适") {
                                Task { try? await APIClient.shared.sendFeedback(
                                    conversationId: c.conversationId, candidateId: c.id,
                                    action: "rejected", stage: c.stage,
                                    corpusOptIn: false) }
                            }
                            .font(.caption)
                            .buttonStyle(.borderless)
                        }
                        if !c.retrievedCorpusIds.isEmpty {
                            Text("溯源: \(c.retrievedCorpusIds.joined(separator: ", "))")
                                .font(.caption2).foregroundStyle(.tertiary)
                        }
                    }
                    .padding(12)
                    .background(.background, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(.quaternary))
                }
            }
        }
    }

    // MARK: - 设置与历史

    private var settingsView: some View {
        NavigationStack {
            Form {
                Section("大模型直连（不用电脑，手机直接调用）") {
                    Picker("厂商预设", selection: $directPresetIndex) {
                        ForEach(0..<llmPresets.count, id: \.self) { i in
                            Text(llmPresets[i].name).tag(i)
                        }
                    }
                    .onChange(of: directPresetIndex) { _, i in
                        let preset = llmPresets[i]
                        if !preset.baseURL.isEmpty {
                            directBaseURL = preset.baseURL
                            store.directLLMBaseURL = preset.baseURL
                        }
                        if !preset.model.isEmpty {
                            directModel = preset.model
                            store.directLLMModel = preset.model
                        }
                    }
                    HStack(spacing: 8) {
                        TextField("接口地址（…/chat/completions）", text: $directBaseURL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .onChange(of: directBaseURL) { _, v in store.directLLMBaseURL = v }
                        Button("粘贴") {
                            if let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                                directBaseURL = text
                                store.directLLMBaseURL = text
                            }
                        }
                        .font(.caption)
                        .buttonStyle(.bordered)
                    }
                    HStack(spacing: 8) {
                        TextField("模型 ID，如 doubao-seed-2-2-turbo-261215", text: $directModel)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .onChange(of: directModel) { _, v in store.directLLMModel = v; directTestMessage = "" }
                        Button("粘贴") {
                            if let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                                directModel = text
                                store.directLLMModel = text
                                directTestMessage = ""
                            }
                        }
                        .font(.caption)
                        .buttonStyle(.bordered)
                    }
                    HStack(spacing: 8) {
                        SecureField("API Key 密钥（不是名称）", text: $directAPIKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .onChange(of: directAPIKey) { _, v in store.directLLMAPIKey = v; directTestMessage = "" }
                        Button("粘贴") {
                            if let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                                directAPIKey = text
                                store.directLLMAPIKey = text
                                directTestMessage = ""
                            }
                        }
                        .font(.caption)
                        .buttonStyle(.bordered)
                    }
                    Button("测试大模型直连") {
                        directTestMessage = "测试中…"
                        Task {
                            do {
                                directTestMessage = try await APIClient.shared.testDirectConnection()
                                if rehearsal {
                                    rehearsal = false
                                    store.rehearsalMode = false
                                    directTestMessage += "（已自动关闭首页的演练模式）"
                                }
                            } catch {
                                directTestMessage = "直连失败：\(error.localizedDescription)"
                            }
                        }
                    }
                    if !directTestMessage.isEmpty {
                        Text(directTestMessage).font(.caption)
                    }
                    Button("复制大模型配置给键盘（含 Key）") {
                        let payload: [String: String] = [
                            "base_url": store.directLLMBaseURL,
                            "model": store.directLLMModel,
                            "api_key": store.directLLMAPIKey
                        ]
                        if store.hasDirectLLM,
                           let data = try? JSONSerialization.data(withJSONObject: payload),
                           let str = String(data: data, encoding: .utf8) {
                            UIPasteboard.general.string = str
                            kbConfigMessage = "已复制配置到剪贴板：切到聊天键盘，长按「AI 生成」即可导入，之后点「AI 生成」直接在键盘里出 5 条大模型候选"
                        } else {
                            kbConfigMessage = "请先填好上面的 接口地址 / 模型 ID / API Key 三项，再点这里"
                        }
                    }
                    if !kbConfigMessage.isEmpty {
                        Text(kbConfigMessage).font(.caption)
                    }
                    Text("模型名填「模型 ID」（如 doubao-seed-2-2-turbo-261215、deepseek-chat、glm-4-flash），豆包也可填接入点 ID（ep-…），不要填 API Key 的「名称」。API Key 只存本机钥匙串并直接 HTTPS 发给厂商。先点「测试大模型直连」确认通了；回首页后必须关掉「演练模式」、打开「允许本次对话文本上云生成」，按钮变成「生成候选（大模型直连）」才会调用大模型。想直接在聊天键盘里生成：点下面「复制大模型配置给键盘」，到键盘里长按「AI 生成」导入，之后复制对方消息 → 点「AI 生成」即可（需在系统设置里给键盘开「允许完全访问」）。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("自建服务端地址（可选，两种方式二选一）") {
                    TextField("http://192.168.1.20:8787/v1 或 https://你的域名/v1", text: $baseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .onChange(of: baseURL) { _, v in store.baseURL = v }
                    Button("测试连接") {
                        Task {
                            do {
                                let info = try await APIClient.shared.healthCheck()
                                let status = info["status"] as? String ?? "unknown"
                                let rule = info["rule_version"] as? String ?? "-"
                                connectionMessage = "连接成功：status=\(status) · \(rule)"
                            } catch {
                                connectionMessage = "连接失败：\(error.localizedDescription)"
                            }
                        }
                    }
                    if !connectionMessage.isEmpty { Text(connectionMessage).font(.caption) }
                    Text("填你部署的 output/phase-a/server 地址：手机和电脑同一 Wi‑Fi 用 http://电脑IP:8787/v1；公网用 https://域名/v1。不部署服务端就留空：配了上面的「大模型直连」优先走直连，再没有就用演练模式离线。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("设备配对（可选，不用导入文件）") {
                    TextField("一次性配对码", text: $pairingCode)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                    Button("配对并保存令牌到本机 Keychain") {
                        Task {
                            do {
                                _ = try await APIClient.shared.pair(pairingCode: pairingCode)
                                pairMessage = "配对成功，令牌仅存本机 Keychain"
                            } catch {
                                pairMessage = error.localizedDescription
                            }
                        }
                    }
                    if !pairMessage.isEmpty { Text(pairMessage).font(.caption) }
                    Text("配对码在电脑上执行 python run.py --print-pairing-code 获取（4 分钟内有效）。服务端保持默认 DEV_ALLOW_LOCAL_TOKEN=1 时可跳过配对；这里不需要导入任何文件（BariStore 的配对文件是签名用的，与 App 无关）。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("本机数据") {
                    Button("清除本机同意标记、令牌与历史", role: .destructive) {
                        consent = ConsentFlags()
                        store.clearAllLocalData()
                        clearResults()
                    }
                }
                Section("键盘启用（无需完全访问）") {
                    Text("iPhone：设置 → 通用 → 键盘 → 键盘 → 添加新键盘 → 选「聊天回复助手」。用法：把对方消息粘贴到输入框，切到该键盘自动出 5 条候选，点一条直接替换。密码框等安全输入框由系统强制使用系统键盘。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("版本") {
                    Text("主体 App + AI 生成 + 离线键盘 · schema v1")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("设置").toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { showingSettings = false } }
            }
            .onAppear {
                directBaseURL = store.directLLMBaseURL
                directModel = store.directLLMModel
                directAPIKey = store.directLLMAPIKey
                if directBaseURL.isEmpty {
                    directPresetIndex = 0
                } else if let idx = llmPresets.firstIndex(where: { $0.baseURL == directBaseURL && !$0.baseURL.isEmpty }) {
                    directPresetIndex = idx
                } else {
                    directPresetIndex = llmPresets.count - 1
                }
            }
            .onDisappear { directReady = store.hasDirectLLM }
        }
    }

    private var historyView: some View {
        NavigationStack {
            List {
                if store.localHistory.isEmpty {
                    Text("本机暂无历史记录。").foregroundStyle(.secondary)
                } else {
                    ForEach(store.localHistory) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.text).font(.footnote)
                            Text("\(item.createdAt) · \(item.stage ?? "-")")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("本机历史").toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { showingHistory = false } }
            }
        }
    }

    // MARK: - 生成逻辑

    private func clearResults() {
        AppGroupOutbox.clear()
        candidates = []
        stageInfo = nil
        signalAnalysis = nil
        blockedMessage = nil
        errorMessage = nil
        degradedMode = "none"
        ragStatus = "unknown"
        rehearsalTick = 0
    }

    private func appendHistory(text: String, stage: String) {
        let item = HistoryMessage(id: "local_" + UUID().uuidString, role: "self", text: text,
                                  source: "userTyped", createdAt: ISO8601DateFormatter().string(from: Date()),
                                  stage: stage)
        store.localHistory = [item] + store.localHistory
    }

    private func parseRecent() -> [IncomingMessage] {
        recentText.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .prefix(30)
            .map { line in
                if line.hasPrefix("我:") || line.hasPrefix("我：") {
                    return IncomingMessage(role: "self", text: String(line.dropFirst(2).trimmingCharacters(in: .whitespaces)))
                }
                let text = line.hasPrefix("对方:") || line.hasPrefix("对方：")
                    ? String(line.dropFirst(3).trimmingCharacters(in: .whitespaces)) : line
                return IncomingMessage(role: "counterpart", text: text)
            }
    }

    @MainActor
    private func generate() async {
        clearResults()
        let target = targetText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return }

        // 演练模式：完全离线，不调用大模型，仅展示端侧模板候选
        if rehearsal {
            generateRehearsal(target: target)
            return
        }
        guard consent.contextUpload else {
            errorMessage = "未授权上下文上云。请打开上方「允许本次对话文本上云生成」，或使用「演练模式」离线体验；本次未发送任何内容。"
            return
        }
        // 配了大模型直连就优先走直连（不需要电脑和自建服务端）
        if store.hasDirectLLM {
            await generateDirect(target: target)
            return
        }
        guard !baseURL.isEmpty else {
            errorMessage = "还没配置生成方式：到「设置 → 大模型直连」填 API Key，或部署服务端后填服务端地址；也可以打开演练模式离线体验。"
            return
        }

        isLoading = true
        defer { isLoading = false }
        let hint: StageHint? = manualStage.map { StageHint(stage: $0.rawValue, source: "manual", confidence: 1.0) }
        do {
            let (resp, degraded) = try await APIClient.shared.fetchCandidates(
                target: target, recent: parseRecent(), stageHint: hint,
                tone: tone, consent: consent, style: replyStyle.rawValue)
            conversationId = resp.conversationId
            stageInfo = resp.stage
            signalAnalysis = resp.analysis
            candidates = resp.candidates
            ragStatus = resp.ragStatus
            degradedMode = degraded
            syncOutbox()
        } catch let err as APIError {
            switch err {
            case .blocked(_, let msg, let alt):
                blockedMessage = alt ?? msg
            default:
                errorMessage = err.localizedDescription
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// 手机直连大模型：端侧判阶段 → 调用厂商 OpenAI 兼容接口 → 过滤风险输出 → 渲染候选。
    /// 不经过自建服务端；密钥只在本机 Keychain，直接 HTTPS 发给厂商。
    private func generateDirect(target: String) async {
        isLoading = true
        defer { isLoading = false }
        let recent = parseRecent()
        let stage = OfflineTemplateEngine.classify(target: target, recent: recent, manual: manualStage)
        do {
            let result = try await APIClient.shared.generateDirect(
                target: target, recent: recent, stage: stage, tone: tone,
                style: replyStyle.rawValue, count: 5)
            let received: [(String, String)] = Array(zip(result.texts, result.styles))
            // 选了具体话术体系（冷读 / 迷男 M3 / 温和推拉 / 稳定陪伴）时，把更贴合该体系的候选排前面
            let pairs: [(String, String)]
            if replyStyle == .auto {
                pairs = received
            } else {
                let markers = APIClient.styleMarkers(for: replyStyle.rawValue)
                pairs = received.enumerated().sorted { a, b in
                    let sa = markers.filter { a.element.0.contains($0) }.count
                    let sb = markers.filter { b.element.0.contains($0) }.count
                    return sa == sb ? a.offset < b.offset : sa > sb
                }.map { $0.element }
            }
            guard !pairs.isEmpty else {
                errorMessage = "模型没有返回可用候选，请再点一次生成。"
                return
            }
            stageInfo = StageInfo(stage: stage, confidence: 0.85, source: "direct_llm", rationaleCodes: ["LOCAL_STAGE_LEXICON"])
            signalAnalysis = SignalAnalysis(signals: [], scenes: [], risk: "low")
            conversationId = "direct_local"
            ragStatus = "none"
            degradedMode = "direct_llm · \(result.model)"
            candidates = pairs.enumerated().map { i, pair in
                CandidatePayload(
                    id: "direct_\(i)", conversationId: "direct_local", text: pair.0,
                    styleTag: pair.1, stage: stage, origin: .aiCloud, confidence: nil,
                    score: nil, retrievedCorpusIds: [],
                    safetyVerdict: SafetyVerdict(verdict: "allow", checkedLayers: ["client_filter"],
                                                reasonCodes: [], safeAlternative: nil, ruleVersion: "direct_v1"),
                    createdAt: ISO8601DateFormatter().string(from: Date()), expiresAt: nil)
            }
            syncOutbox()
        } catch let err as APIError {
            if case .blocked(_, let msg, let alt) = err { blockedMessage = alt ?? msg }
            else { errorMessage = err.localizedDescription }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// 离线演练：端侧全阶段原创模板引擎（S1–S9 + UNKNOWN，含迷男/冷读/泡学风格标签），含安全门控、阶段判定与语气适配。
    /// 完全离线、不调用 AI、不发送；与服务端 deterministic_mock 同口径，不替代服务端完整规则。
    private func generateRehearsal(target: String) {
        let recent = parseRecent()
        // 每点一次轮换：话术体系（自动时在 6 种风格间轮转）与候选池偏移，同一句输入也能换出新候选
        let tick = rehearsalTick
        rehearsalTick += 1
        let rotation: [OfflineTemplateEngine.ReplyStyle] = [
            .auto, .coldRead, .m3Attract, .m3Comfort, .pushPullSoft, .dailyCompanion
        ]
        let effectiveStyle: OfflineTemplateEngine.ReplyStyle = replyStyle == .auto
            ? rotation[tick % rotation.count]
            : replyStyle
        let result = OfflineTemplateEngine.generate(
            target: target, recent: recent, manual: manualStage, tone: tone, count: 5,
            style: effectiveStyle, offset: tick)
        let stage = result.stage
        stageInfo = StageInfo(stage: stage, confidence: 0.9, source: "offline_template", rationaleCodes: ["LOCAL_STAGE_LEXICON"])
        signalAnalysis = SignalAnalysis(signals: [], scenes: [], risk: "low")
        conversationId = "rehearsal_local"
        ragStatus = "empty"
        degradedMode = "local_template · \(effectiveStyle.displayName)"
        candidates = zip(result.texts, result.styles).enumerated().map { i, pair in
            CandidatePayload(
                id: "local_template_\(i)", conversationId: "rehearsal_local", text: pair.0,
                styleTag: pair.1, stage: stage, origin: .localTemplate, confidence: nil,
                score: nil, retrievedCorpusIds: [],
                safetyVerdict: SafetyVerdict(verdict: "allow", checkedLayers: ["rehearsal_rules"],
                                            reasonCodes: [], safeAlternative: nil, ruleVersion: "rehearsal_v1"),
                createdAt: ISO8601DateFormatter().string(from: Date()), expiresAt: nil)
        }
        syncOutbox()
    }

    /// 主体 App 唯一写入 App Group 的位置：键盘只读，不联网。
    private func syncOutbox() {
        guard !candidates.isEmpty, blockedMessage == nil else {
            AppGroupOutbox.clear()
            return
        }
        _ = AppGroupOutbox.write(
            conversationId: conversationId,
            stage: stageInfo?.stage.rawValue,
            candidates: candidates.prefix(5).map {
                ($0.id, $0.text, $0.styleTag, $0.stage.rawValue, $0.origin.displayName)
            }
        )
    }
}

#Preview { ContentView() }

/// 点空白处收起键盘（与微信一致）：在宿主窗口上挂一个不吞触摸的点击手势。
/// 落在输入控件（UITextView / UITextField）及其子视图上的点击交还系统处理，其余位置收起键盘。
private struct TapOutsideDismissKeyboard: UIViewRepresentable {
    final class Host: UIView {
        var onMove: ((UIWindow?) -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            onMove?(window)
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private var tap: UITapGestureRecognizer?

        @objc func handleTap() {
            UIApplication.shared.sendAction(
                #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var view = touch.view
            while let current = view {
                if current is UITextView || current is UITextField { return false }
                view = current.superview
            }
            return true
        }

        // 允许与输入框的双击/长按选择手势同时识别，避免影响全选、选词
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        func attach(to window: UIWindow?) {
            if let old = tap {
                old.view?.removeGestureRecognizer(old)
                tap = nil
            }
            guard let window else { return }
            let recognizer = UITapGestureRecognizer(target: self, action: #selector(handleTap))
            recognizer.cancelsTouchesInView = false
            recognizer.delegate = self
            window.addGestureRecognizer(recognizer)
            tap = recognizer
        }

        deinit {
            if let old = tap { old.view?.removeGestureRecognizer(old) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> Host {
        let view = Host()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.onMove = { [weak coordinator = context.coordinator] window in
            coordinator?.attach(to: window)
        }
        return view
    }

    func updateUIView(_ uiView: Host, context: Context) {}
}
