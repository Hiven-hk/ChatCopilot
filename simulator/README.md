# 阶段 A · Windows 高保真模拟器（无 Mac 环境）

> 生成日期：2026-12-26。本目录是在 **没有 Mac / Xcode** 条件下，对 iOS 主体 App 与阶段 B 键盘只读候选链路做的可执行模拟。
> **硬边界**：这不是 iOS 编译，不是真机运行，不是 IPA，不产任何签名产物；键盘 entitlements、App Group group ID 保持、内存上限、7 天续签仍须在 iPhone 上实测（阶段 B 首要核验项 B0）。

## 1. 一键运行

```bash
cd output/phase-a
python simulator/serve.py --port 8790
```

浏览器打开 **http://127.0.0.1:8790**（仅监听 127.0.0.1）。无需 pip 依赖，Python 3.11+ 标准库即可。

端到端契约验收：

```bash
python -m unittest discover -s server/tests -t . -v   # 15 项（A1–A7 + 8 接口 + 契约/评分口径回归）
python simulator/test_simulator.py                     # 4 项（页面 / 契约 / 门控 / outbox）
```

## 2. 模拟覆盖了什么

| 组件 | 对应真实实现 | 模拟方式 |
| --- | --- | --- |
| 左侧 iPhone 界面 | `ios/ChatCopilot/ChatCopilot/ContentView.swift` | 1:1 复刻卡片结构、演练样例、同意开关、阶段/语气、5 候选、历史/设置、拦截/错误态 |
| 请求契约 | `APIClient.swift` | 同源 `/api/*` 进程内直连真实 `server/app.py` Gateway，headers 与 snake_case 请求体完全一致 |
| 生成与安全 | `stage.py` / `rag.py` / `llm.py` / `safety.py` | 直接调用真实代码，演练模式离线、在线模式真实跑 M1–M6 门控与 G6/G7 |
| App Group 共享层 | 阶段 B `M3` | `simulator/.app_group/outbox.json` 原子写（tmp + rename），主体写、键盘只读 |
| 键盘扩展 | 阶段 B `M2`（合规主路径） | 右侧面板只读 `outbox/` 展示 1–2 条候选，点击模拟 `insertText`；**零外网请求计数器恒为 0**，不上传草稿、不启动其他 App；参照 GitHub 同类方案补充三态高度（120/216/380pt）、撤销上次插入、键盘状态自检三步指引 |
| 信号/评分展示 | 04 五维标签 + 03 §3 评分 | 展示 `analysis`（G/C/R 徽标）与候选 `score`，对应 `server/ranking.py` 确定性排序 |
| 监视器 | 脱敏审计 `audit_log` | 显示 API / APP_GROUP / UI 事件与 outbox JSON，日志不含对话明文 |

## 3. 本次模拟实际发现并修复的缺陷

1. **客户端/服务端 consent 契约不一致（阻断级）**：Swift `APIClient` 按 05 文档发送 `context_upload` / `history_retention_days` / `corpus_opt_in`，而服务端 `_consent_from` 与 `_feedback` 只读 camelCase，导致真机联调必然返回 `40302`。已改为 snake_case 优先、兼容 camelCase，并新增 `test_swift_client_contract_snake_case_consent` 回归测试。
2. **模拟代理吞掉业务错误码**：`serve.py` 将 `ApiError` 当作内部异常返回 500，掩盖 42201/40302/40301。已单独捕获 `ApiError` 并保留原状态码与错误体，4 项 E2E 测试通过。

## 4. 没有 Mac 时如何拿到真机可安装包

本机 Windows 无法运行 `xcodebuild` / `codesign`。可行云端路径（按「先主体 + AI，后自签部署」顺序执行）：

| 方案 | 能做什么 | 不能做什么 / 限制 |
| --- | --- | --- |
| **GitHub Actions 云端编译校验**（本目录 `.github/workflows/ios-simulator-build.yml`） | 推到仓库后由 `macos-latest` 执行无签名模拟器编译，验证 Swift 源码与 `project.pbxproj` 是否可编译，**不需要 Apple 账号与证书**；公开仓库免费 | 不产出可安装 IPA，不验证真机权限/内存/签名 |
| **Codemagic 云端未签名 IPA**（本目录 `codemagic.yaml`） | 云端用 `iphoneos` SDK 编译并打包未签名 `ChatCopilot-unsigned.ipa`；免费个人方案每月含一定 macOS 构建分钟数（以当期官方为准） | 未签名 IPA 不能直接装 iPhone，须在 Windows 侧签 |
| **Windows 侧签安装**（Sideloadly / AltServer + 免费 Apple ID） | 用你自己的免费 Apple ID 给上述 IPA 重签并安装到 iPhone；开启开发者模式；**7 天有效、3 App 上限、每周 10 App ID 上限**，到期用同 Apple ID + 同 Bundle ID 重签可保留沙盒数据 | 快捷指令只能打开续签工具和提醒，**不能跨 App 自动点 Refresh All**；不是「免费永久续签」；阶段 B 的 B0 仍需真机核验 |

> 一旦进入阶段 B（键盘扩展），`App Groups` entitlement 是否在云端未签名编译与 Windows 侧签后保留、是否额外消耗 App ID，**必须以真机 B0 核验结果为准**，不得以模拟器 outbox 通过代替。

## 5. 当前阻塞与未验证项

- 语料授权登记为 **0**，RAG 与离线缓存库实际为空，不得以占位话术填充。
- iOS 工程尚未在 Xcode 编译；所有时延、内存、成本与 B0 为设计推导，待真机实测。
- 未产出 IPA、未做任何自签或安装部署。
