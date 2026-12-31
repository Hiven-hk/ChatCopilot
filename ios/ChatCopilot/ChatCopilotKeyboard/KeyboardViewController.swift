import UIKit

/// 阶段 B · 合规自定义键盘扩展
/// 零外网、RequestsOpenAccess=false、无需完全访问。
/// 自给自足：读取宿主输入框里已粘贴的对方消息 → 端侧离线引擎生成 5 条候选 → 点选替换输入框文本。
/// 不联网、不读聊天记录、不依赖 App Group；共享容器可达时（仅完全访问开启）优先展示主体 App 预生成候选。
final class KeyboardViewController: UIInputViewController {

    // MARK: - 状态

    private enum HeightState: String, CaseIterable {
        case compact, standard, expanded

        var points: CGFloat {
            switch self {
            case .compact: return 260
            case .standard: return 360
            case .expanded: return 520
            }
        }

        var title: String {
            switch self {
            case .compact: return "紧凑"
            case .standard: return "标准"
            case .expanded: return "展开"
            }
        }

        var showsQwerty: Bool { self == .expanded }
    }

    private enum Source {
        case none, inputField, sharedOutbox
    }

    /// 每次「换一批」轮换一种话术体系，保证换一批时有新鲜候选。
    private let styles: [OfflineTemplateEngine.ReplyStyle] = [
        .auto, .coldRead, .m3Attract, .m3Comfort, .pushPullSoft, .dailyCompanion
    ]

    private var heightState: HeightState = .standard
    private var source: Source = .none
    private var styleIndex = 0
    private var candidates: [(text: String, tag: String)] = []
    /// 用于生成候选的「对方消息」原文
    private var originalContext = ""
    /// 最近一次由本键盘插入到输入框的候选
    private var lastInsertedText = ""
    private var statusText = "把对方消息粘贴到输入框，自动出候选"
    private var showingNumbers = false
    /// 键盘内「AI 生成」最近一次用的对方消息原文
    private var aiContext = ""
    private var isGeneratingAI = false

    // MARK: - 视图

    private let statusLabel = UILabel()
    private let aiButton = ActionButton()
    private let reloadButton = ActionButton()
    private let undoButton = ActionButton()
    private let heightButton = ActionButton()
    private let nextKeyboardButton = ActionButton()
    private let scrollView = UIScrollView()
    private let candidateStack = UIStackView()
    private let numberPad = UIStackView()
    private let qwertyStack = UIStackView()
    private let bottomRow = UIStackView()
    private let numberToggleButton = ActionButton()
    private var heightConstraint: NSLayoutConstraint?
    private var scrollBottom: NSLayoutConstraint?
    private var padBottom: NSLayoutConstraint?

    override func loadView() {
        view = UIView()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.94, green: 0.95, blue: 0.97, alpha: 1.0)
        buildUI()
        reloadFromInput(resetStyle: true)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reloadFromInput(resetStyle: true)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // 部分宿主在 viewWillAppear 时还没把输入框文本交给键盘，出现后再补一次。
        if candidates.isEmpty {
            reloadFromInput(resetStyle: true)
        }
    }

    override func updateViewConstraints() {
        super.updateViewConstraints()
        if heightConstraint == nil {
            let c = view.heightAnchor.constraint(equalToConstant: heightState.points)
            c.isActive = true
            heightConstraint = c
        } else {
            heightConstraint?.constant = heightState.points
        }
    }

    // MARK: - UI 构建

    private func buildUI() {
        statusLabel.font = .systemFont(ofSize: 11, weight: .medium)
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 1
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(statusLabel)

        aiButton.setTitle("AI 生成", for: .normal)
        aiButton.setTitleColor(.white, for: .normal)
        aiButton.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        aiButton.backgroundColor = .systemBlue
        aiButton.layer.cornerRadius = 6
        aiButton.contentEdgeInsets = UIEdgeInsets(top: 4, left: 10, bottom: 4, right: 10)
        aiButton.onTap = { [weak self] in self?.aiTapped() }
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(aiLongPressed))
        longPress.minimumPressDuration = 0.6
        aiButton.addGestureRecognizer(longPress)

        configureChip(reloadButton, title: "换一批")
        reloadButton.onTap = { [weak self] in self?.reloadTapped() }

        configureChip(undoButton, title: "撤销")
        undoButton.onTap = { [weak self] in self?.undoTapped() }

        configureChip(heightButton, title: "标准")
        heightButton.onTap = { [weak self] in self?.cycleHeight() }

        configureChip(nextKeyboardButton, title: "🌐")
        nextKeyboardButton.titleLabel?.font = .systemFont(ofSize: 16)
        nextKeyboardButton.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        nextKeyboardButton.isHidden = !needsInputModeSwitchKey

        let controls = UIStackView(arrangedSubviews: [aiButton, reloadButton, undoButton, heightButton, nextKeyboardButton])
        controls.axis = .horizontal
        controls.spacing = 6
        controls.alignment = .center
        controls.distribution = .fill
        controls.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(controls)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.showsVerticalScrollIndicator = true
        scrollView.alwaysBounceVertical = true
        scrollView.delaysContentTouches = false
        view.addSubview(scrollView)

        candidateStack.axis = .vertical
        candidateStack.spacing = 6
        candidateStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(candidateStack)

        numberPad.axis = .vertical
        numberPad.spacing = 6
        numberPad.distribution = .fillEqually
        numberPad.translatesAutoresizingMaskIntoConstraints = false
        numberPad.isHidden = true
        view.addSubview(numberPad)
        buildNumberPad()

        qwertyStack.axis = .vertical
        qwertyStack.spacing = 6
        qwertyStack.translatesAutoresizingMaskIntoConstraints = false
        qwertyStack.isHidden = true
        view.addSubview(qwertyStack)

        bottomRow.axis = .horizontal
        bottomRow.spacing = 6
        bottomRow.alignment = .fill
        bottomRow.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bottomRow)

        buildQwerty()
        buildBottomRow()

        scrollBottom = scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -54)
        padBottom = numberPad.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -54)

        NSLayoutConstraint.activate([
            statusLabel.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            statusLabel.heightAnchor.constraint(equalToConstant: 14),

            controls.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 4),
            controls.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            controls.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            controls.heightAnchor.constraint(equalToConstant: 28),

            scrollView.topAnchor.constraint(equalTo: controls.bottomAnchor, constant: 6),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            scrollBottom!,

            candidateStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            candidateStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            candidateStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            candidateStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            candidateStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),

            numberPad.topAnchor.constraint(equalTo: controls.bottomAnchor, constant: 6),
            numberPad.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            numberPad.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            padBottom!,

            bottomRow.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6),
            bottomRow.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6),
            bottomRow.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -8),
            bottomRow.heightAnchor.constraint(equalToConstant: 40),

            qwertyStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6),
            qwertyStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6),
            qwertyStack.bottomAnchor.constraint(equalTo: bottomRow.topAnchor, constant: -6),
        ])

        applyHeightState()
    }

    private func configureChip(_ button: ActionButton, title: String) {
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        button.backgroundColor = .white
        button.layer.cornerRadius = 6
        button.contentEdgeInsets = UIEdgeInsets(top: 4, left: 10, bottom: 4, right: 10)
    }

    private func buildQwerty() {
        let rows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
        for row in rows {
            let line = UIStackView()
            line.axis = .horizontal
            line.spacing = 4
            line.distribution = .fillEqually
            for ch in row {
                let key = ActionButton()
                key.setTitle(String(ch), for: .normal)
                key.titleLabel?.font = .systemFont(ofSize: 17, weight: .regular)
                key.backgroundColor = .white
                key.layer.cornerRadius = 6
                key.layer.shadowColor = UIColor.black.cgColor
                key.layer.shadowOpacity = 0.08
                key.layer.shadowOffset = CGSize(width: 0, height: 1)
                key.heightAnchor.constraint(equalToConstant: 36).isActive = true
                let chText = String(ch)
                key.onTap = { [weak self] in self?.textDocumentProxy.insertText(chText) }
                line.addArrangedSubview(key)
            }
            qwertyStack.addArrangedSubview(line)
        }
    }

    private func buildNumberPad() {
        let rows = [["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"], [".", "0", "⌫"]]
        for row in rows {
            let line = UIStackView()
            line.axis = .horizontal
            line.spacing = 6
            line.distribution = .fillEqually
            for key in row {
                let btn = ActionButton()
                btn.setTitle(key, for: .normal)
                btn.titleLabel?.font = .systemFont(ofSize: 20, weight: .medium)
                btn.backgroundColor = .white
                btn.layer.cornerRadius = 6
                let keyText = key
                btn.onTap = { [weak self] in
                    guard let self else { return }
                    if keyText == "⌫" {
                        self.textDocumentProxy.deleteBackward()
                    } else {
                        self.textDocumentProxy.insertText(keyText)
                    }
                }
                line.addArrangedSubview(btn)
            }
            numberPad.addArrangedSubview(line)
        }
    }

    private func buildBottomRow() {
        numberToggleButton.setTitle("123", for: .normal)
        numberToggleButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        numberToggleButton.backgroundColor = .white
        numberToggleButton.layer.cornerRadius = 6
        numberToggleButton.onTap = { [weak self] in self?.toggleNumbers() }

        let space = ActionButton()
        space.setTitle("空格", for: .normal)
        space.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
        space.backgroundColor = .white
        space.layer.cornerRadius = 6
        space.onTap = { [weak self] in self?.textDocumentProxy.insertText(" ") }

        // 「换行」只插入行分隔符（U+2028），不触发微信的发送；「发送」等同回车＝发送
        let newline = ActionButton()
        newline.setTitle("换行", for: .normal)
        newline.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
        newline.backgroundColor = .white
        newline.layer.cornerRadius = 6
        newline.onTap = { [weak self] in self?.insertNewline() }

        let send = ActionButton()
        send.setTitle("发送", for: .normal)
        send.setTitleColor(.white, for: .normal)
        send.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        send.backgroundColor = .systemBlue
        send.layer.cornerRadius = 6
        send.onTap = { [weak self] in self?.textDocumentProxy.insertText("\n") }

        let del = ActionButton()
        del.setTitle("⌫", for: .normal)
        del.titleLabel?.font = .systemFont(ofSize: 18)
        del.backgroundColor = .white
        del.layer.cornerRadius = 6
        del.onTap = { [weak self] in self?.textDocumentProxy.deleteBackward() }

        [numberToggleButton, space, newline, send, del].forEach { bottomRow.addArrangedSubview($0) }
        numberToggleButton.widthAnchor.constraint(equalToConstant: 50).isActive = true
        newline.widthAnchor.constraint(equalToConstant: 56).isActive = true
        send.widthAnchor.constraint(equalToConstant: 64).isActive = true
        del.widthAnchor.constraint(equalToConstant: 46).isActive = true
    }

    // MARK: - 候选来源

    /// 依次尝试：共享容器（仅完全访问时可达）→ 输入框里已粘贴的对方消息 → 端侧离线引擎生成。
    private func reloadFromInput(resetStyle: Bool) {
        if resetStyle { styleIndex = 0 }
        // 键盘内 AI 生成后再次出现时保留当前候选（输入框是我们刚插入的候选）
        if !isGeneratingAI, !aiContext.isEmpty, !lastInsertedText.isEmpty,
           currentFieldText() == lastInsertedText, !candidates.isEmpty {
            render()
            return
        }

        if let payload = AppGroupOutbox.readFresh(), !payload.candidates.isEmpty {
            source = .sharedOutbox
            originalContext = ""
            lastInsertedText = ""
            candidates = payload.candidates.prefix(AppGroupOutbox.maxCandidates).map {
                ($0.text, $0.styleTag ?? $0.origin ?? "候选")
            }
            statusText = "候选 \(candidates.count) 条 · 来自主体 App 共享"
            render()
            return
        }

        let field = currentFieldText()
        let ctx: String
        if !field.isEmpty && field != lastInsertedText {
            ctx = field
            lastInsertedText = ""
        } else {
            ctx = originalContext
        }

        guard !ctx.isEmpty else {
            source = .none
            candidates = []
            originalContext = ""
            statusText = "把对方消息粘贴到输入框，自动出候选"
            render()
            return
        }

        originalContext = ctx
        source = .inputField
        let style = styles[styleIndex % styles.count]
        let result = OfflineTemplateEngine.generate(
            target: ctx, recent: [], manual: nil, tone: ToneProfile(), count: 5, style: style)
        candidates = zip(result.texts, result.styles).map { ($0, $1) }
        statusText = "候选 \(candidates.count) 条 · 输入框消息 · \(style.displayName)"
        render()
    }

    // MARK: - 渲染

    private func render() {
        statusLabel.text = statusText
        undoButton.isEnabled = !lastInsertedText.isEmpty || !originalContext.isEmpty
        aiButton.isEnabled = !isGeneratingAI
        aiButton.alpha = isGeneratingAI ? 0.6 : 1.0
        candidateStack.arrangedSubviews.forEach {
            candidateStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        guard !candidates.isEmpty else {
            let hint = UILabel()
            hint.font = .systemFont(ofSize: 12)
            hint.textColor = .secondaryLabel
            hint.numberOfLines = 0
            hint.text = "用法：在聊天里长按对方消息 → 复制 → 粘贴到下面的输入框 → 切到本键盘，这里自动出 5 条候选 → 点一条替换。\n点「换一批」换风格再出；点「撤销」把输入框还原成原消息。「换行」只换行不发送，「发送」＝回车发送。"
            candidateStack.addArrangedSubview(hint)
            return
        }
        let lines = heightState == .expanded ? 3 : 2
        let fontSize: CGFloat = heightState == .expanded ? 14 : 12.5
        for (index, item) in candidates.prefix(AppGroupOutbox.maxCandidates).enumerated() {
            let btn = CandidateButton(text: "[\(item.tag)] \(item.text)", lines: lines, fontSize: fontSize)
            btn.tag = index
            btn.onTap = { [weak self] in self?.choose(item.text) }
            candidateStack.addArrangedSubview(btn)
        }
    }

    // MARK: - 交互

    private func currentFieldText() -> String {
        (textDocumentProxy.documentContextBeforeInput ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func choose(_ text: String) {
        if source == .inputField {
            let current = currentFieldText()
            let toDelete: String
            if !lastInsertedText.isEmpty && current == lastInsertedText {
                toDelete = lastInsertedText
            } else if !originalContext.isEmpty && current == originalContext {
                toDelete = originalContext
            } else {
                toDelete = current
            }
            if !toDelete.isEmpty {
                for _ in 0..<Array(toDelete).count { textDocumentProxy.deleteBackward() }
            }
        }
        textDocumentProxy.insertText(text)
        lastInsertedText = text
        statusText = "已插入 · 点其他候选可替换 · 点「换一批」换风格"
        render()
    }

    private func undoTapped() {
        if !lastInsertedText.isEmpty {
            for _ in 0..<Array(lastInsertedText).count { textDocumentProxy.deleteBackward() }
            lastInsertedText = ""
            if !originalContext.isEmpty {
                textDocumentProxy.insertText(originalContext)
                statusText = "已撤销，输入框恢复为原消息"
            } else {
                statusText = "已撤销刚才的插入"
            }
        } else if !originalContext.isEmpty && currentFieldText() != originalContext {
            let cur = currentFieldText()
            for _ in 0..<Array(cur).count { textDocumentProxy.deleteBackward() }
            textDocumentProxy.insertText(originalContext)
            statusText = "已恢复为原消息"
        } else {
            statusText = "没有可撤销的操作"
        }
        render()
    }

    private func insertNewline() {
        // 微信输入框把 "\n" 当发送；这里用 Unicode 行分隔符 U+2028，只换行不触发发送
        textDocumentProxy.insertText("\u{2028}")
    }

    private func reloadTapped() {
        styleIndex += 1
        let style = styles[styleIndex % styles.count]
        let hostField = currentFieldText()
        if !hostField.isEmpty && hostField != lastInsertedText {
            aiContext = hostField
            originalContext = hostField
        }
        if !aiContext.isEmpty {
            runAI(ctx: aiContext, style: style)
        } else {
            reloadFromInput(resetStyle: false)
        }
    }

    // MARK: - 键盘内 AI 生成（读剪贴板 → 大模型/离线 → 5 条候选）

    /// 类似微信输入法「问 AI」：先在聊天里复制对方消息，点这里直接出 5 条候选，不用切 App。
    private func aiTapped() {
        guard !isGeneratingAI else { return }
        guard hasFullAccess else {
            statusText = "需先打开 允许完全访问（设置→通用→键盘→聊天回复助手）才能读剪贴板生成"
            render()
            return
        }
        guard let clip = UIPasteboard.general.string?
            .trimmingCharacters(in: .whitespacesAndNewlines), !clip.isEmpty else {
            statusText = "剪贴板是空的：先在聊天里长按对方消息 → 复制"
            render()
            return
        }
        let ctx = String(clip.prefix(300))
        aiContext = ctx
        originalContext = ctx
        lastInsertedText = ""
        source = .inputField
        runAI(ctx: ctx, style: styles[styleIndex % styles.count])
    }

    /// 长按「AI 生成」：从剪贴板导入 App 设置里复制的配置（base_url/model/api_key）。
    @objc private func aiLongPressed() {
        guard hasFullAccess else {
            statusText = "导入配置需要先打开「允许完全访问」"
            render()
            return
        }
        if KeyboardAIConfig.importFromClipboard() {
            let model = KeyboardAIConfig.load()?.model ?? "?"
            statusText = "已导入大模型配置：\(model) · 再点「AI 生成」即可"
        } else {
            statusText = "导入失败：先在 App 设置点「复制大模型配置给键盘」，再来长按「AI 生成」"
        }
        render()
    }

    private func runAI(ctx: String, style: OfflineTemplateEngine.ReplyStyle) {
        guard let cfg = KeyboardAIConfig.load() else {
            generateOffline(ctx: ctx, style: style)
            statusText = "候选 \(candidates.count) 条 · 离线模板 · \(style.displayName)（长按「AI」导入配置）"
            render()
            return
        }
        guard hasFullAccess else {
            generateOffline(ctx: ctx, style: style)
            statusText = "未开启完全访问，已用离线模板 · \(style.displayName)"
            render()
            return
        }
        isGeneratingAI = true
        statusText = "正在用大模型生成（\(cfg.model) · \(style.displayName)）…"
        render()
        Task { [weak self] in
            do {
                let res = try await KeyboardLLMClient.generate(
                    context: ctx, styleName: style.displayName, config: cfg, count: 5)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.isGeneratingAI = false
                    self.candidates = zip(res.texts, res.tags).map { ($0, $1) }
                    self.source = .inputField
                    self.statusText = "候选 \(self.candidates.count) 条 · 大模型 · \(res.model)"
                    self.render()
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.isGeneratingAI = false
                    self.generateOffline(ctx: ctx, style: style)
                    self.statusText = "大模型失败（\(error.localizedDescription)），已用离线模板"
                    self.render()
                }
            }
        }
    }

    private func generateOffline(ctx: String, style: OfflineTemplateEngine.ReplyStyle) {
        let result = OfflineTemplateEngine.generate(
            target: ctx, recent: [], manual: nil, tone: ToneProfile(), count: 5, style: style)
        candidates = zip(result.texts, result.styles).map { ($0, $1) }
        source = .inputField
    }

    private func toggleNumbers() {
        showingNumbers.toggle()
        numberToggleButton.setTitle(showingNumbers ? "ABC" : "123", for: .normal)
        scrollView.isHidden = showingNumbers
        numberPad.isHidden = !showingNumbers
    }

    private func cycleHeight() {
        let all = HeightState.allCases
        let idx = all.firstIndex(of: heightState) ?? 1
        heightState = all[(idx + 1) % all.count]
        applyHeightState()
    }

    private func applyHeightState() {
        heightButton.setTitle(heightState.title, for: .normal)
        qwertyStack.isHidden = !heightState.showsQwerty
        heightConstraint?.constant = heightState.points
        let inset: CGFloat = heightState.showsQwerty ? (8 + 40 + 6 + 120 + 6) : (8 + 40 + 6)
        scrollBottom?.constant = -inset
        padBottom?.constant = -inset
        UIView.animate(withDuration: 0.18) { self.view.layoutIfNeeded() }
        render()
    }
}

/// 轻量闭包按钮，避免为每个按键创建额外 target 对象。
private final class ActionButton: UIButton {
    var onTap: (() -> Void)?
    init() {
        super.init(frame: .zero)
        setTitleColor(.label, for: .normal)
        addTarget(self, action: #selector(fire), for: .touchUpInside)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
    @objc private func fire() { onTap?() }
}

/// 多行候选按钮：用 UIButton 承载，点按可靠；内部自绘多行标签。
private final class CandidateButton: UIButton {
    var onTap: (() -> Void)?
    private let textLabel = UILabel()

    init(text: String, lines: Int, fontSize: CGFloat) {
        super.init(frame: .zero)
        backgroundColor = .white
        layer.cornerRadius = 8
        layer.borderWidth = 1
        layer.borderColor = UIColor.systemBlue.withAlphaComponent(0.25).cgColor
        textLabel.text = text
        textLabel.numberOfLines = lines
        textLabel.lineBreakMode = .byTruncatingTail
        textLabel.font = .systemFont(ofSize: fontSize, weight: .medium)
        textLabel.textColor = .label
        textLabel.isUserInteractionEnabled = false
        textLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(textLabel)
        NSLayoutConstraint.activate([
            textLabel.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            textLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            textLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            textLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
        ])
        addTarget(self, action: #selector(fire), for: .touchUpInside)
        isAccessibilityElement = true
        accessibilityLabel = text
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.55 : 1.0 }
    }

    @objc private func fire() { onTap?() }
}


// MARK: - 键盘内大模型配置与调用（独立于主体 App，存在键盘自己的 UserDefaults）

struct KeyboardAIConfig {
    let baseURL: String
    let model: String
    let apiKey: String

    private static let defaults = UserDefaults.standard
    private static let kBase = "kb_llm_base"
    private static let kModel = "kb_llm_model"
    private static let kKey = "kb_llm_key"

    static func load() -> KeyboardAIConfig? {
        guard let base = defaults.string(forKey: kBase),
              let model = defaults.string(forKey: kModel),
              let key = defaults.string(forKey: kKey),
              !base.isEmpty, !model.isEmpty, !key.isEmpty else { return nil }
        return KeyboardAIConfig(baseURL: base, model: model, apiKey: key)
    }

    static func save(base: String, model: String, key: String) {
        defaults.set(base, forKey: kBase)
        defaults.set(model, forKey: kModel)
        defaults.set(key, forKey: kKey)
    }

    static func clear() {
        defaults.removeObject(forKey: kBase)
        defaults.removeObject(forKey: kModel)
        defaults.removeObject(forKey: kKey)
    }

    /// 读取剪贴板里 App 生成的 JSON：{"base_url": "...", "model": "...", "api_key": "..."}
    static func importFromClipboard() -> Bool {
        guard let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              let data = text.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let base = obj["base_url"] as? String,
              let model = obj["model"] as? String,
              let key = obj["api_key"] as? String else { return false }
        let b = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let m = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard b.hasPrefix("https://"), !m.isEmpty, !k.isEmpty else { return false }
        save(base: b, model: m, key: k)
        return true
    }
}

enum KeyboardLLMError: LocalizedError {
    case badConfig
    case http(Int, String)
    case badResponse

    var errorDescription: String? {
        switch self {
        case .badConfig: return "配置无效"
        case .http(let code, let detail):
            switch code {
            case 401: return "API Key 无效（401）"
            case 404: return "模型不存在或未开通（404）"
            case 429: return "额度/频率超限（429）"
            default: return "HTTP \(code) \(detail)"
            }
        case .badResponse: return "返回格式异常"
        }
    }
}

enum KeyboardLLMClient {
    struct Reply {
        let texts: [String]
        let tags: [String]
        let model: String
    }

    static func generate(context: String, styleName: String, config: KeyboardAIConfig, count: Int) async throws -> Reply {
        guard let url = URL(string: config.baseURL), config.baseURL.hasPrefix("https://") else {
            throw KeyboardLLMError.badConfig
        }
        let system = """
        你是一个中文聊天回复助手：根据对方最新发来的消息或对话片段，给出自然、真诚、尊重对方的回复候选。
        要求：
        1. 遵守你自身的安全规范；回复自然、真诚、尊重对方，贴合真实微信聊天语气。
        2. 每条 15–60 字，口语化；可少量用 emoji 或「～」；不要编号、不要解释、不要额外引号。
        3. 只输出一个 JSON 数组，不要其他文字，格式：[{"text":"回复内容","style_tag":"4字以内风格标签"}]，恰好 \(count) 条，角度有差异，紧扣对方具体内容，不要通用套话。
        4. 体现所选话术体系：冷读术＝观察式猜测不贴负面标签；M3 吸引＝好奇钩子轻松有存在感；M3 舒适＝共鸣拉近；温和推拉＝轻微调侃加肯定；稳定陪伴＝照顾式回应；自动＝按内容自然回应。
        """
        let user = """
        对方消息或对话片段：
        \(context)

        话术体系：\(styleName)
        请输出 \(count) 条候选的 JSON 数组。
        """
        let payload: [String: Any] = [
            "model": config.model,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user]
            ],
            "temperature": 0.85,
            "max_tokens": 1000,
            "stream": false
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 25
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: req)
        } catch {
            throw KeyboardLLMError.http(0, "网络错误")
        }
        guard let http = response as? HTTPURLResponse else { throw KeyboardLLMError.badResponse }
        guard (200..<300).contains(http.statusCode) else {
            let detail = String((String(data: data, encoding: .utf8) ?? "").prefix(120))
            throw KeyboardLLMError.http(http.statusCode, detail)
        }
        guard let rootObj = try? JSONSerialization.jsonObject(with: data),
              let root = rootObj as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String,
              let start = content.firstIndex(of: "["),
              let end = content.lastIndex(of: "]"),
              start <= end,
              let arrayObj = try? JSONSerialization.jsonObject(with: Data(content[start...end].utf8)),
              let array = arrayObj as? [[String: Any]] else { throw KeyboardLLMError.badResponse }

        var texts: [String] = []
        var tags: [String] = []
        for item in array {
            let text = (item["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let tag = (item["style_tag"] as? String ?? "大模型").trimmingCharacters(in: .whitespacesAndNewlines)
            texts.append(text)
            tags.append(tag.isEmpty ? "大模型" : String(tag.prefix(8)))
            if texts.count >= count { break }
        }
        guard !texts.isEmpty else { throw KeyboardLLMError.badResponse }
        return Reply(texts: texts, tags: tags, model: config.model)
    }
}
