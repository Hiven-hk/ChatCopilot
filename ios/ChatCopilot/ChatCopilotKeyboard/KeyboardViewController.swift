import UIKit

/// 最小诊断版键盘：不含 App Group、不含外网、不含复杂约束。
/// 仅用于确认「扩展能否被 BariStore 免费签名后成功加载」。
final class KeyboardViewController: UIInputViewController {
    override func loadView() {
        view = UIView()
        view.backgroundColor = UIColor(red: 0.94, green: 0.95, blue: 0.97, alpha: 1.0)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let label = UILabel()
        label.text = "诊断版键盘已加载"
        label.textAlignment = .center
        label.font = .systemFont(ofSize: 16, weight: .semibold)
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)

        let insert = UIButton(type: .system)
        insert.setTitle("插入测试文字", for: .normal)
        insert.translatesAutoresizingMaskIntoConstraints = false
        insert.addTarget(self, action: #selector(insertTest), for: .touchUpInside)
        view.addSubview(insert)

        let next = UIButton(type: .system)
        next.setTitle("切换键盘", for: .normal)
        next.translatesAutoresizingMaskIntoConstraints = false
        next.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        view.addSubview(next)

        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: view.topAnchor, constant: 24),
            label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            insert.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 16),
            insert.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            next.topAnchor.constraint(equalTo: insert.bottomAnchor, constant: 12),
            next.centerXAnchor.constraint(equalTo: view.centerXAnchor),
        ])
    }

    @objc private func insertTest() {
        textDocumentProxy.insertText("诊断成功")
    }
}
