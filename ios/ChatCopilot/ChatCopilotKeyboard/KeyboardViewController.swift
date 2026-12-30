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
            case .compact: return 240
            case .standard: return 340
            case .expanded: return 480
            }
        }

        var title: String {
            switch self {
            case .compact: return "紧凑"
            case .standard: return "标准"
            case .expanded: return "展开"
            }
        }

        var showsBottomRow: Bool { self != .compact }
        var showsQwerty: Bool { self == .expanded }
    }

    private enum Source {
        case none, inputField, sharedOutbox
    }

    /// 每次「重算」轮换一种话术体系，保证换一批时有新鲜候选。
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

    // MARK: - 视图

    private let statusLabel = UILabel()
    private let reloadButton = ActionButton()
    private let undoButton = ActionButton()
    private let heightButton = ActionButton()
    private let nextKeyboardButton = ActionButton()
    private let scrollView = UIScrollView()
    private let candidateStack = UIStackView()
    private let qwertyStack = UIStackView()
    private let bottomRow = UIStackView()
    private var heightConstraint: NSLayoutConstraint?
    private var candidatesBottomConstraint: NSLayoutConstraint?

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

        configureChip(reloadButton, title: "重算")
        reloadButton.onTap = { [weak self] in self?.reloadTapped() }

        configureChip(undoButton, title: "撤销")
        undoButton.onTap = { [weak self] in self?.undoTapped() }

        configureChip(heightButton, title: "标准")
        heightButton.onTap = { [weak self] in self?.cycleHeight() }

        configureChip(nextKeyboardButton, title: "🌐")
        nextKeyboardButton.titleLabel?.font = .systemFont(ofSize: 16)
        nextKeyboardButton.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        nextKeyboardButton.isHidden = !needsInputModeSwitchKey

        let controls = UIStackView(arrangedSubviews: [reloadButton, undoButton, heightButton, nextKeyboardButton])
        controls.axis = .horizontal
        controls.spacing = 6
        controls.alignment = .center
        controls.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(controls)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.showsVerticalScrollIndicator = true
        scrollView.alwaysBounceVertical = true
        view.addSubview(scrollView)

        candidateStack.axis = .vertical
        candidateStack.spacing = 6
        candidateStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(candidateStack)

        qwertyStack.axis = .vertical
        qwertyStack.spacing = 6
        qwertyStack.translatesAutoresizingMaskIntoConstraints = false
        qwertyStack.isHidden = true
        view.addSubview(qwertyStack)

        bottomRow.axis = .horizontal
        bottomRow.spacing = 6
        bottomRow.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bottomRow)

        buildQwerty()
        buildBottomRow()

        candidatesBottomConstraint = scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -8)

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
            candidatesBottomConstraint!,

            candidateStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            candidateStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            candidateStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            candidateStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            candidateStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),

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
                key.onTap = { [weak self] in self?.textDocumentProxy.insertText(String(ch)) }
                line.addArrangedSubview(key)
            }
            qwertyStack.addArrangedSubview(line)
        }
    }

    private func buildBottomRow() {
        let oneTwoThree = ActionButton()
        oneTwoThree.setTitle("123", for: .normal)
        oneTwoThree.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        oneTwoThree.backgroundColor = .white
        oneTwoThree.layer.cornerRadius = 6
        oneTwoThree.onTap = { [weak self] in self?.textDocumentProxy.insertText("123") }

        let space = ActionButton()
        space.setTitle("空格", for: .normal)
        space.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
        space.backgroundColor = .white
        space.layer.cornerRadius = 6
        space.onTap = { [weak self] in self?.textDocumentProxy.insertText(" ") }

        let ret = ActionButton()
        ret.setTitle("换行", for: .normal)
        ret.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
        ret.backgroundColor = .white
        ret.layer.cornerRadius = 6
        ret.onTap = { [weak self] in self?.textDocumentProxy.insertText("\n") }

        let del = ActionButton()
        del.setTitle("⌫", for: .normal)
        del.titleLabel?.font = .systemFont(ofSize: 18)
        del.backgroundColor = .white
        del.layer.cornerRadius = 6
        del.onTap = { [weak self] in self?.textDocumentProxy.deleteBackward() }

        [oneTwoThree, space, ret, del].forEach { bottomRow.addArrangedSubview($0) }
        space.widthAnchor.constraint(equalTo: oneTwoThree.widthAnchor, multiplier: 3).isActive = true
    }

    // MARK: - 候选来源

    /// 依次尝试：共享容器（仅完全访问时可达）→ 输入框里已粘贴的对方消息 → 端侧离线引擎生成。
    private func reloadFromInput(resetStyle: Bool) {
        if resetStyle { styleIndex = 0 }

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

        let field = (textDocumentProxy.documentContextBeforeInput ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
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
        if let reason = OfflineTemplateEngine.blockedReason(for: ctx) {
            source = .none
            candidates = []
            statusText = "已拦截：\(reason)"
            render()
            return
        }

        let style = styles[styleIndex % styles.count]
        let result = OfflineTemplateEngine.generate(
            target: ctx, recent: [], manual: nil, tone: ToneProfile(), count: 5, style: style)
        source = .inputField
        candidates = zip(result.texts, result.styles).map { ($0, $1) }
        statusText = "候选 \(candidates.count) 条 · 输入框消息 · \(style.displayName)"
        render()
    }

    // MARK: - 渲染

    private func render() {
        statusLabel.text = statusText
        undoButton.isEnabled = !lastInsertedText.isEmpty
        candidateStack.arrangedSubviews.forEach {
            candidateStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        guard !candidates.isEmpty else {
            let hint = UILabel()
            hint.font = .systemFont(ofSize: 12)
            hint.textColor = .secondaryLabel
            hint.numberOfLines = 0
            hint.text = "用法：把对方最新回复粘贴到输入框 → 本键盘自动出 5 条候选 → 点一条直接替换。\n键盘不联网、不读聊天记录、无需完全访问；点「重算」换风格再出一批。"
            candidateStack.addArrangedSubview(hint)
            return
        }
        let lines = heightState == .expanded ? 3 : 2
        let fontSize: CGFloat = heightState == .expanded ? 14 : 12.5
        for item in candidates.prefix(AppGroupOutbox.maxCandidates) {
            let btn = CandidateButton(text: "[\(item.tag)] \(item.text)", lines: lines, fontSize: fontSize)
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
        textDocumentProxy.insertText(text)
        lastInsertedText = text
        statusText = "已插入 · 点其他候选可替换 · 点「重算」换一批"
        render()
    }

    private func undoTapped() {
        guard !lastInsertedText.isEmpty else { return }
        for _ in 0..<Array(lastInsertedText).count { textDocumentProxy.deleteBackward() }
        lastInsertedText = ""
        if !originalContext.isEmpty {
            textDocumentProxy.insertText(originalContext)
        }
        statusText = "已撤销，输入框恢复为原消息"
        render()
    }

    private func reloadTapped() {
        styleIndex += 1
        reloadFromInput(resetStyle: false)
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
        bottomRow.isHidden = !heightState.showsBottomRow
        heightConstraint?.constant = heightState.points
        let bottomInset: CGFloat
        switch heightState {
        case .compact: bottomInset = 8
        case .standard: bottomInset = 8 + 40 + 6
        case .expanded: bottomInset = 8 + 40 + 6 + 120 + 6
        }
        candidatesBottomConstraint?.constant = -bottomInset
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

/// 多行候选按钮：左侧对齐、两到三行展示完整话术。
private final class CandidateButton: UIControl {
    var onTap: (() -> Void)?
    private let label = UILabel()

    init(text: String, lines: Int, fontSize: CGFloat) {
        super.init(frame: .zero)
        backgroundColor = .white
        layer.cornerRadius = 8
        layer.borderWidth = 1
        layer.borderColor = UIColor.systemBlue.withAlphaComponent(0.25).cgColor
        label.text = text
        label.numberOfLines = lines
        label.lineBreakMode = .byTruncatingTail
        label.font = .systemFont(ofSize: fontSize, weight: .medium)
        label.textColor = .label
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
        ])
        addTarget(self, action: #selector(fire), for: .touchUpInside)
        isAccessibilityElement = true
        accessibilityLabel = text
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.6 : 1.0 }
    }

    @objc private func fire() { onTap?() }
}
