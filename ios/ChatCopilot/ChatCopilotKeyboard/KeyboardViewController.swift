import UIKit

/// 阶段 B · 合规自定义键盘扩展
/// 零外网请求、RequestsOpenAccess=false、无需完全访问；
/// 仅只读 App Group outbox 展示主体 App 预生成候选，点击 insertText 插入。
final class KeyboardViewController: UIInputViewController {

    private enum HeightState: String, CaseIterable {
        case compact, standard, expanded
        var points: CGFloat {
            switch self {
            case .compact: return 120
            case .standard: return 216
            case .expanded: return 380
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

    private var heightState: HeightState = .standard
    private var heightConstraint: NSLayoutConstraint?
    private var candidates: [AppGroupOutbox.Candidate] = []
    private var lastInsertedText = ""
    private var outboxStatus = "等待主体 App 生成候选"

    private let statusLabel = UILabel()
    private let heightButton = ActionButton()
    private let undoButton = ActionButton()
    private let nextKeyboardButton = ActionButton()
    private let candidateStack = UIStackView()
    private let qwertyStack = UIStackView()
    private let bottomRow = UIStackView()

    override func loadView() {
        view = UIView()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.94, green: 0.95, blue: 0.97, alpha: 1.0)
        buildUI()
        reloadOutbox()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reloadOutbox()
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

        heightButton.setTitle("标准", for: .normal)
        heightButton.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        heightButton.onTap = { [weak self] in self?.cycleHeight() }

        undoButton.setTitle("撤销", for: .normal)
        undoButton.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        undoButton.isEnabled = false
        undoButton.onTap = { [weak self] in self?.undoLastInsert() }

        nextKeyboardButton.setTitle("🌐", for: .normal)
        nextKeyboardButton.titleLabel?.font = .systemFont(ofSize: 18)
        nextKeyboardButton.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        nextKeyboardButton.isHidden = !needsInputModeSwitchKey

        let header = UIStackView(arrangedSubviews: [statusLabel, undoButton, heightButton, nextKeyboardButton])
        header.axis = .horizontal
        header.spacing = 8
        header.alignment = .center
        header.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(header)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            header.heightAnchor.constraint(equalToConstant: 30),
        ])

        candidateStack.axis = .vertical
        candidateStack.spacing = 6
        candidateStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(candidateStack)
        NSLayoutConstraint.activate([
            candidateStack.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 6),
            candidateStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            candidateStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
        ])

        qwertyStack.axis = .vertical
        qwertyStack.spacing = 6
        qwertyStack.translatesAutoresizingMaskIntoConstraints = false
        qwertyStack.isHidden = true
        view.addSubview(qwertyStack)
        NSLayoutConstraint.activate([
            qwertyStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6),
            qwertyStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6),
        ])

        buildQwerty()
        buildBottomRow()
        view.addSubview(bottomRow)
        bottomRow.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            bottomRow.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6),
            bottomRow.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6),
            bottomRow.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -8),
            bottomRow.heightAnchor.constraint(equalToConstant: 40),
        ])
        applyHeightState()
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
                key.onTap = { [weak self] in self?.insertText(String(ch)) }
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
        oneTwoThree.onTap = { [weak self] in self?.insertText("123") }

        let space = ActionButton()
        space.setTitle("空格", for: .normal)
        space.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
        space.backgroundColor = .white
        space.layer.cornerRadius = 6
        space.onTap = { [weak self] in self?.insertText(" ") }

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

        bottomRow.axis = .horizontal
        bottomRow.spacing = 6
        bottomRow.distribution = .fill
        [oneTwoThree, space, ret, del].forEach { bottomRow.addArrangedSubview($0) }
        space.widthAnchor.constraint(equalTo: oneTwoThree.widthAnchor, multiplier: 3).isActive = true
    }

    // MARK: - 只读 outbox 与候选渲染

    private func reloadOutbox() {
        candidates = []
        if let payload = AppGroupOutbox.readFresh() {
            candidates = payload.candidates
            let stage = payload.activeStage ?? "-"
            outboxStatus = "候选 \(candidates.count) 条 · 阶段 \(stage) · 只读"
        } else {
            outboxStatus = AppGroupOutbox.containerURL() == nil
                ? "未检测到共享容器（请在主体 App 内复制）"
                : "暂无有效候选（请先在主体 App 生成）"
        }
        renderStatus()
        renderCandidates()
    }

    private func renderStatus() {
        let access = hasFullAccess ? "完全访问：开" : "完全访问：关"
        statusLabel.text = "聊天回复助手 · \(access) · \(outboxStatus)"
        undoButton.isEnabled = !lastInsertedText.isEmpty
    }

    private func renderCandidates() {
        candidateStack.arrangedSubviews.forEach {
            candidateStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        if candidates.isEmpty {
            let hint = UILabel()
            hint.font = .systemFont(ofSize: 12)
            hint.textColor = .secondaryLabel
            hint.numberOfLines = 2
            hint.text = "先在「聊天回复助手」粘贴对方最新回复并生成候选，再切回本键盘一键插入。键盘不联网、不读取聊天记录。"
            candidateStack.addArrangedSubview(hint)
            return
        }
        let limit = heightState == .compact ? 2 : 3
        for c in candidates.prefix(limit) {
            let btn = ActionButton()
            btn.backgroundColor = .white
            btn.layer.cornerRadius = 8
            btn.layer.borderWidth = 1
            btn.layer.borderColor = UIColor.systemBlue.withAlphaComponent(0.25).cgColor
            var cfg = UIButton.Configuration.plain()
            cfg.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10)
            cfg.titleAlignment = .leading
            btn.configuration = cfg
            btn.titleLabel?.font = .systemFont(ofSize: heightState == .expanded ? 14 : 12, weight: .medium)
            btn.titleLabel?.numberOfLines = heightState == .expanded ? 3 : 2
            btn.titleLabel?.lineBreakMode = .byTruncatingTail
            let tag = c.styleTag ?? c.origin ?? "候选"
            btn.setTitle("[\(tag)] \(c.text)", for: .normal)
            btn.onTap = { [weak self] in
                self?.insertCandidate(c.text)
            }
            candidateStack.addArrangedSubview(btn)
        }
    }

    private func insertText(_ text: String) {
        textDocumentProxy.insertText(text)
    }

    private func insertCandidate(_ text: String) {
        guard !text.isEmpty else { return }
        lastInsertedText = text
        textDocumentProxy.insertText(text)
        renderStatus()
    }

    private func undoLastInsert() {
        guard !lastInsertedText.isEmpty else { return }
        let count = Array(lastInsertedText).count
        for _ in 0..<count { textDocumentProxy.deleteBackward() }
        lastInsertedText = ""
        renderStatus()
    }

    private func cycleHeight() {
        let all = HeightState.allCases
        let idx = all.firstIndex(of: heightState) ?? 1
        heightState = all[(idx + 1) % all.count]
        applyHeightState()
    }

    private func applyHeightState() {
        heightButton.setTitle("\(heightState.title) \(Int(heightState.points))", for: .normal)
        qwertyStack.isHidden = heightState == .compact
        heightConstraint?.constant = heightState.points
        UIView.animate(withDuration: 0.18) { self.view.layoutIfNeeded() }
        renderCandidates()
        renderStatus()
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
