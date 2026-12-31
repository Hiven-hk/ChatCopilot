import UIKit

/// 阶段 B · 自定义键盘扩展
/// 键盘自带两套界面：候选页（读输入框/剪贴板生成 5 条候选）和自带的字母/数字符号键盘（可直接编辑）。
/// 有配置且开启完全访问时可在键盘内直接调大模型生成（AI 生成）；否则走端侧离线模板。
final class KeyboardViewController: UIInputViewController {

    // MARK: - 状态

    private enum HeightState: String, CaseIterable {
        case compact, standard, expanded

        var points: CGFloat {
            switch self {
            case .compact: return 280
            case .standard: return 360
            case .expanded: return 440
            }
        }

        var title: String {
            switch self {
            case .compact: return "紧凑"
            case .standard: return "标准"
            case .expanded: return "展开"
            }
        }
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
    /// 键盘内「AI 生成」最近一次用的对方消息原文
    private var aiContext = ""
    private var isGeneratingAI = false

    // 自带键盘状态
    private var showingTyping = false
    // M1：Rime 拼音引擎状态
    private var rimeReady = false
    private var rimeInitStarted = false
    private var rimeStatus = ""
    private var langKeyButton: ActionButton?
    private var showingSymbols = false
    private var shiftOn = false
    private var deleteTimer: Timer?

    // MARK: - 视图

    private let statusLabel = UILabel()
    private let aiButton = ActionButton()
    private let modeButton = ActionButton()
    private let reloadButton = ActionButton()
    private let undoButton = ActionButton()
    private let heightButton = ActionButton()
    private let nextKeyboardButton = ActionButton()
    private let scrollView = UIScrollView()
    private let candidateStack = UIStackView()
    private let lettersPad = UIStackView()
    private let symbolsPad = UIStackView()
    private let bottomRow = UIStackView()
    private let panelToggleButton = ActionButton()
    private var letterKeys: [(ActionButton, String)] = []
    private var shiftButton: ActionButton?
    private var heightConstraint: NSLayoutConstraint?
    private var scrollBottom: NSLayoutConstraint?
    private var lettersBottom: NSLayoutConstraint?
    private var symbolsBottom: NSLayoutConstraint?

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
        aiButton.contentEdgeInsets = UIEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
        aiButton.onTap = { [weak self] in self?.aiTapped() }
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(aiLongPressed))
        longPress.minimumPressDuration = 0.6
        aiButton.addGestureRecognizer(longPress)

        configureChip(modeButton, title: "键盘")
        modeButton.onTap = { [weak self] in self?.modeTapped() }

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

        let controls = UIStackView(arrangedSubviews: [aiButton, modeButton, reloadButton, undoButton, heightButton, nextKeyboardButton])
        controls.axis = .horizontal
        controls.spacing = 5
        controls.alignment = .center
        controls.distribution = .fill
        controls.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(controls)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.showsVerticalScrollIndicator = true
        scrollView.alwaysBounceVertical = true
        scrollView.delaysContentTouches = false
        scrollView.isScrollEnabled = true
        scrollView.contentInsetAdjustmentBehavior = .never
        view.addSubview(scrollView)

        candidateStack.axis = .vertical
        candidateStack.spacing = 6
        candidateStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(candidateStack)

        bottomRow.axis = .horizontal
        bottomRow.spacing = 6
        bottomRow.alignment = .fill
        bottomRow.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bottomRow)

        buildLettersPad()
        buildSymbolsPad()
        buildBottomRow()

        scrollBottom = scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -54)
        lettersBottom = lettersPad.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -54)
        symbolsBottom = symbolsPad.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -54)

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

            lettersPad.topAnchor.constraint(equalTo: controls.bottomAnchor, constant: 6),
            lettersPad.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            lettersPad.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),
            lettersBottom!,

            symbolsPad.topAnchor.constraint(equalTo: controls.bottomAnchor, constant: 6),
            symbolsPad.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            symbolsPad.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),
            symbolsBottom!,

            bottomRow.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6),
            bottomRow.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6),
            bottomRow.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -8),
            bottomRow.heightAnchor.constraint(equalToConstant: 40),
        ])

        applyHeightState()
        applyModeState()
    }

    private func configureChip(_ button: ActionButton, title: String) {
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        button.backgroundColor = .white
        button.layer.cornerRadius = 6
        button.contentEdgeInsets = UIEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
    }

    private func keyButton(_ title: String, font: CGFloat) -> ActionButton {
        let btn = ActionButton()
        btn.setTitle(title, for: .normal)
        btn.titleLabel?.font = .systemFont(ofSize: font, weight: .regular)
        btn.backgroundColor = .white
        btn.layer.cornerRadius = 6
        btn.layer.shadowColor = UIColor.black.cgColor
        btn.layer.shadowOpacity = 0.06
        btn.layer.shadowOffset = CGSize(width: 0, height: 1)
        return btn
    }

    private func buildLettersPad() {
        lettersPad.axis = .vertical
        lettersPad.spacing = 5
        lettersPad.distribution = .fillEqually
        lettersPad.translatesAutoresizingMaskIntoConstraints = false
        lettersPad.isHidden = true
        view.addSubview(lettersPad)

        func makeRow() -> UIStackView {
            let line = UIStackView()
            line.axis = .horizontal
            line.spacing = 4
            line.distribution = .fillEqually
            return line
        }

        let row1 = makeRow()
        for ch in "qwertyuiop" {
            let key = keyButton(String(ch), font: 20)
            let chStr = String(ch)
            key.onTap = { [weak self] in self?.insertLetter(chStr) }
            letterKeys.append((key, chStr))
            row1.addArrangedSubview(key)
        }
        lettersPad.addArrangedSubview(row1)

        let row2 = makeRow()
        for ch in "asdfghjkl" {
            let key = keyButton(String(ch), font: 20)
            let chStr = String(ch)
            key.onTap = { [weak self] in self?.insertLetter(chStr) }
            letterKeys.append((key, chStr))
            row2.addArrangedSubview(key)
        }
        lettersPad.addArrangedSubview(row2)

        let row3 = makeRow()
        let shift = keyButton("⇧", font: 16)
        shift.backgroundColor = UIColor.systemGray5
        shift.onTap = { [weak self] in self?.toggleShift() }
        shiftButton = shift
        row3.addArrangedSubview(shift)
        for ch in "zxcvbnm" {
            let key = keyButton(String(ch), font: 20)
            let chStr = String(ch)
            key.onTap = { [weak self] in self?.insertLetter(chStr) }
            letterKeys.append((key, chStr))
            row3.addArrangedSubview(key)
        }
        let del = keyButton("⌫", font: 18)
        del.backgroundColor = UIColor.systemGray5
        del.onTap = { [weak self] in self?.deleteBackwardOnce() }
        attachRepeatDelete(del)
        row3.addArrangedSubview(del)
        lettersPad.addArrangedSubview(row3)

        let row4 = makeRow()
        for p in ["，", "。", "？", "！", "～", "："] {
            let key = keyButton(p, font: 18)
            let pStr = p
            key.onTap = { [weak self] in self?.textDocumentProxy.insertText(pStr) }
            row4.addArrangedSubview(key)
        }
        // 中/英：切到下一个输入法（通常是系统中文键盘）；第三方键盘无法内置拼音词库
        let langKey = keyButton("中/英", font: 13)
        langKey.backgroundColor = UIColor.systemGray5
        langKey.onTap = { [weak self] in self?.advanceToNextInputMode() }
        let rimePress = UILongPressGestureRecognizer(target: self, action: #selector(rimeSelfTestTriggered))
        rimePress.minimumPressDuration = 0.6
        langKey.addGestureRecognizer(rimePress)
        langKeyButton = langKey
        row4.addArrangedSubview(langKey)
        lettersPad.addArrangedSubview(row4)
    }

    private func buildSymbolsPad() {
        symbolsPad.axis = .vertical
        symbolsPad.spacing = 5
        symbolsPad.distribution = .fillEqually
        symbolsPad.translatesAutoresizingMaskIntoConstraints = false
        symbolsPad.isHidden = true
        view.addSubview(symbolsPad)

        let rows: [[String]] = [
            ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"],
            ["@", "#", "￥", "%", "&", "*", "-", "_", "+", "="],
            ["（", "）", "“", "”", "‘", "’", "、", "…", "/", "'"]
        ]
        for row in rows {
            let line = UIStackView()
            line.axis = .horizontal
            line.spacing = 4
            line.distribution = .fillEqually
            for key in row {
                let btn = keyButton(key, font: 18)
                let text = key
                btn.onTap = { [weak self] in self?.textDocumentProxy.insertText(text) }
                line.addArrangedSubview(btn)
            }
            symbolsPad.addArrangedSubview(line)
        }
        // 英文标点行：. , ? ! ; : ，自动补空格
        let engRow = UIStackView()
        engRow.axis = .horizontal
        engRow.spacing = 4
        engRow.distribution = .fillEqually
        for p in [".", ",", "?", "!", ";", ":", "~", "-"] {
            let btn = keyButton(p, font: 18)
            let text = p
            btn.onTap = { [weak self] in self?.insertEnglishPunctuation(text) }
            engRow.addArrangedSubview(btn)
        }
        symbolsPad.addArrangedSubview(engRow)
    }

    private func buildBottomRow() {
        panelToggleButton.setTitle("123", for: .normal)
        panelToggleButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        panelToggleButton.backgroundColor = .white
        panelToggleButton.layer.cornerRadius = 6
        panelToggleButton.onTap = { [weak self] in self?.panelToggleTapped() }

        let space = ActionButton()
        space.setTitle("空格", for: .normal)
        space.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
        space.backgroundColor = .white
        space.layer.cornerRadius = 6
        space.onTap = { [weak self] in self?.insertSpace() }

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
        attachRepeatDelete(del)

        [panelToggleButton, space, newline, send, del].forEach { bottomRow.addArrangedSubview($0) }
        panelToggleButton.widthAnchor.constraint(equalToConstant: 50).isActive = true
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
            hint.text = "用法：① 把对方消息粘贴到输入框后点「AI 生成」或直接出候选（不弹粘贴提示）；② 或长按对方消息复制后点「AI 生成」读剪贴板（首次会问是否允许粘贴；可在 设置→聊天回复助手→从其他App粘贴 设为「允许」免提示）。点「键盘」用自带键盘改字；「换一批」换风格；「撤销」还原原消息；「换行」只换行，「发送」＝回车发送。"
            candidateStack.addArrangedSubview(hint)
            return
        }
        let fontSize: CGFloat = heightState == .expanded ? 13.5 : 12.5
        let lines = heightState == .expanded ? 3 : 2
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
        statusText = "已插入 · 点其他候选可替换 · 点「键盘」可自己改字"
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
        refreshAutoShift()
    }

    // MARK: - 长按退格连续删除

    private func attachRepeatDelete(_ button: UIButton) {
        let lp = UILongPressGestureRecognizer(target: self, action: #selector(handleDeleteLongPress(_:)))
        lp.minimumPressDuration = 0.35
        button.addGestureRecognizer(lp)
    }

    @objc private func handleDeleteLongPress(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            deleteBackwardOnce()
            deleteTimer?.invalidate()
            deleteTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
                self?.deleteBackwardOnce()
            }
        case .ended, .cancelled, .failed:
            deleteTimer?.invalidate()
            deleteTimer = nil
        default:
            break
        }
    }

    // MARK: - 自带键盘：字母 / 数字符号

    private func modeTapped() {
        showingTyping.toggle()
        if showingTyping {
            showingSymbols = false
            shiftOn = atSentenceStart()
            applyShiftState()
            setupRimeIfNeeded()
        }
        applyModeState()
    }

    private func panelToggleTapped() {
        if !showingTyping {
            showingTyping = true
            showingSymbols = true
        } else if showingSymbols {
            showingSymbols = false
        } else {
            showingSymbols = true
        }
        applyModeState()
    }

    private func applyModeState() {
        scrollView.isHidden = showingTyping
        lettersPad.isHidden = !(showingTyping && !showingSymbols)
        symbolsPad.isHidden = !(showingTyping && showingSymbols)
        panelToggleButton.setTitle((showingTyping && showingSymbols) ? "ABC" : "123", for: .normal)
        modeButton.setTitle(showingTyping ? "候选" : "键盘", for: .normal)
    }

    private func insertLetter(_ ch: String) {
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        let out = shiftOn ? ch.uppercased() : ch
        // 智能加空格：英文句末标点后直接打字母，自动补一个空格
        var prefix = ""
        if let last = before.last, ".!?;:".contains(last) { prefix = " " }
        textDocumentProxy.insertText(prefix + out)
        if shiftOn {
            shiftOn = false
            applyShiftState()
        }
    }

    /// 光标是否在句首（空 / 换行 / 句末标点或中文句号之后）→ 英文首字母自动大写
    private func atSentenceStart() -> Bool {
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        let trimmed = before.trimmingCharacters(in: .whitespaces)
        guard let last = trimmed.last else { return true }
        return ".!?\n。！？".contains(last)
    }

    private func refreshAutoShift() {
        shiftOn = atSentenceStart()
        applyShiftState()
    }

    private func deleteBackwardOnce() {
        textDocumentProxy.deleteBackward()
        refreshAutoShift()
    }

    private func insertSpace() {
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        if let last = before.last, last == " " || last == "\n" { return }
        textDocumentProxy.insertText(" ")
        refreshAutoShift()
    }

    /// 英文标点：智能加空格（后面不是空格/换行就补一个空格），并触发句首大写
    private func insertEnglishPunctuation(_ text: String) {
        var out = text
        if ".!?,;:".contains(text) {
            let after = textDocumentProxy.documentContextAfterInput ?? ""
            if !(after.hasPrefix(" ") || after.hasPrefix("\n")) { out += " " }
        }
        textDocumentProxy.insertText(out)
        refreshAutoShift()
    }

    private func toggleShift() {
        shiftOn.toggle()
        applyShiftState()
    }

    private func applyShiftState() {
        shiftButton?.backgroundColor = shiftOn ? .systemBlue : UIColor.systemGray5
        shiftButton?.setTitleColor(shiftOn ? .white : .label, for: .normal)
        for (btn, ch) in letterKeys {
            btn.setTitle(shiftOn ? ch.uppercased() : ch, for: .normal)
        }
    }

    // MARK: - Rime 拼音引擎（M1：初始化 + 自检；长按「中/英」触发）

    private func setupRimeIfNeeded() {
        if rimeInitStarted { return }
        rimeInitStarted = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let shared = Bundle.main.url(forResource: "RimeShared", withExtension: nil) else {
                DispatchQueue.main.async { self?.rimeStatus = "缺 RimeShared 资源" }
                return
            }
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let userDir = docs.appendingPathComponent("Rime", isDirectory: true).path
            let ok = RimeBridge.shared().start(withSharedDataDir: shared.path, userDataDir: userDir)
            let err = RimeBridge.shared().lastError
            DispatchQueue.main.async {
                guard let self else { return }
                self.rimeReady = ok
                self.rimeStatus = ok ? "Rime 就绪" : (err ?? "Rime 初始化失败")
            }
        }
    }

    @objc private func rimeSelfTestTriggered() {
        if !rimeInitStarted {
            setupRimeIfNeeded()
            statusText = "Rime 初始化中（首次部署需几秒），稍后再长按「中/英」"
            render()
            return
        }
        guard rimeReady else {
            statusText = "Rime 未就绪：\(rimeStatus.isEmpty ? "部署中" : rimeStatus)"
            render()
            return
        }
        let cands = RimeBridge.shared().probePinyin("nihao")
        if cands.isEmpty {
            statusText = "Rime 自检失败：输入 nihao 无候选"
        } else {
            let preview = cands.prefix(6).joined(separator: " ")
            statusText = "Rime 自检 nihao → \(preview)"
        }
        render()
    }

    // MARK: - 键盘内 AI 生成（读剪贴板 → 大模型/离线 → 5 条候选）

    /// 类似微信输入法「问 AI」：优先读输入框里已粘贴的对方消息（不触发系统「允许粘贴」弹窗）；
    /// 输入框为空时才读剪贴板（复制后直接点，会弹一次系统确认）。
    private func aiTapped() {
        guard !isGeneratingAI else { return }
        let hostField = currentFieldText()
        let ctx: String
        if !hostField.isEmpty && hostField != lastInsertedText {
            ctx = String(hostField.prefix(300))
        } else if hasFullAccess,
                  let clip = UIPasteboard.general.string?
                    .trimmingCharacters(in: .whitespacesAndNewlines), !clip.isEmpty {
            ctx = String(clip.prefix(300))
        } else {
            statusText = hasFullAccess
                ? "先把对方消息粘贴到输入框，或复制后点「AI 生成」"
                : "把对方消息粘贴到输入框后点「AI 生成」；开「允许完全访问」才可读剪贴板"
            render()
            return
        }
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
        let stage = OfflineTemplateEngine.classify(target: ctx, recent: [], manual: nil)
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
                    context: ctx, styleName: style.displayName,
                    stageName: stage.displayName,
                    stageGuide: KeyboardLLMClient.stageGuidance[stage] ?? "",
                    config: cfg, count: 5)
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

    private func cycleHeight() {
        let all = HeightState.allCases
        let idx = all.firstIndex(of: heightState) ?? 1
        heightState = all[(idx + 1) % all.count]
        applyHeightState()
    }

    private func applyHeightState() {
        heightButton.setTitle(heightState.title, for: .normal)
        heightConstraint?.constant = heightState.points
        let inset: CGFloat = 8 + 40 + 6
        scrollBottom?.constant = -inset
        lettersBottom?.constant = -inset
        symbolsBottom?.constant = -inset
        view.setNeedsLayout()
        UIView.animate(withDuration: 0.18) {
            self.view.layoutIfNeeded()
            self.scrollView.layoutIfNeeded()
        } completion: { _ in
            self.scrollView.flashScrollIndicators()
        }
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
        setContentCompressionResistancePriority(.required, for: .vertical)
        textLabel.setContentCompressionResistancePriority(.required, for: .vertical)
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

    static let stageGuidance: [StageLabel: String] = [
        .S1: "自然破冰、轻松开场，不刻意、不油腻",
        .S2: "舒适的信息交换，接住对方的话并分享一点自己，配一个轻轻的回问",
        .S3: "温和的联系感与轻微暧昧升温，尊重节奏、不施压",
        .S4: "在对方已有积极信号时，轻松具体地提一个低压力邀约，允许被拒绝",
        .S5: "确认关系与专属感：真诚表达认真，不施压、给对方节奏",
        .S6: "稳定相处与日常磨合：照顾作息、分担小事、温和沟通",
        .S7: "长期经营与未来规划：聊以后与共同安排，尊重各自节奏",
        .S8: "矛盾修复与沟通：先接住情绪、道歉与澄清、约定慢慢说开",
        .S9: "深度陪伴与亲密信任：安静陪伴、接住疲惫与心事、珍惜信任",
        .UNKNOWN: "先顺着对方的话自然回应，保持轻松和好奇，不急着推进关系"
    ]

    static func generate(context: String, styleName: String, stageName: String, stageGuide: String,
                         config: KeyboardAIConfig, count: Int) async throws -> Reply {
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
        5. 结合整段对话上下文理解对方的意图与情绪（不只是最后一句），再按当前阶段组织回复；对方明确拒绝或冷淡时不推进。
        """
        let user = """
        对方消息或对话片段：
        \(context)

        当前阶段：\(stageName) —— \(stageGuide)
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
