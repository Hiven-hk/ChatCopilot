# 阶段 A · 软件主体 + AI 回复生成 + RAG 最小闭环

> 生成日期：2026-12-26｜依据：`output/final/ios-chat-copilot-phased-plan.md` 与 `output/wave1/05-engineering-architecture.md` v1.2
> **当前验证状态**：服务端 15 项本地自动化测试 + Windows 模拟器 4 项端到端契约测试已通过（含 A1–A7）；**iOS 工程尚未在 Mac/Xcode 编译，未真机运行，未打包 IPA，未做自签测试**。参考 GitHub 同类方案的落地记录见 `output/reference/github-similar-solutions.md`。

## 1. 本阶段范围（严格遵守顺序硬约束）

| 含 | 明确不含 |
| --- | --- |
| SwiftUI 主体 App（粘贴/编辑上下文、S1–S4 自动识别与人工覆盖、ToneProfile、5 条候选、复制、反馈、本机历史、同意开关、演练模式、安全拒绝提示） | Keyboard Extension、App Group 共享层 |
| 服务端 8 个 HTTPS/JSON 接口、阶段识别、RAG 检索、LLM 编排、前置/后置安全过滤、幂等与限流、脱敏审计、语料授权校验 | IPA 导出、AltStore/SideStore、快捷指令续签、大数据离线管线 |
| 零第三方依赖 Python 标准库实现（生产 TLS 由前置 Nginx/Caddy 提供） | 自动发送消息、静默读取剪贴板、读取其他 App 聊天数据库 |

## 2. 目录结构

```
output/phase-a/
├── README.md                                  本手册
├── server/
│   ├── app.py                                 Gateway：8 接口、鉴权、幂等、限流、脱敏审计
│   ├── config.py                               配置与时延/窗口预算（设计推导值，待实测）
│   ├── models.py                               数据结构、ULID、统一错误体（15 错误码）
│   ├── safety.py                               M8 前置/后置过滤 + M1–M6 门控 + G6/G7
│   ├── stage.py                                M5 阶段识别（人工覆盖优先 + 门控约束）
│   ├── rag.py                                  M6 结构化过滤 + 中文 Bigram 召回（空库降级）
│   ├── llm.py                                  M7 LLMProvider（国内 OpenAI 兼容 / 离线 mock）
│   ├── store.py                                SQLite 持久化 + 授权校验 + 脱敏审计
│   ├── run.py                                  启动入口 / 生成一次性配对码
│   ├── .env.example                            环境变量模板
│   └── tests/test_phase_a.py                   A1–A7 服务端验收测试
├── ios/ChatCopilot/
│   ├── ChatCopilot.xcodeproj/project.pbxproj   Xcode 工程（iOS 16+，无第三方依赖）
│   ├── ChatCopilot/                            SwiftUI 主体 App 源码（6 个 .swift + Info.plist）
│   └── ChatCopilotTests/ChatCopilotTests.swift 端侧契约测试（按需添加 Test Target）
├── simulator/                                  Windows 高保真交互与契约模拟（详见 simulator/README.md）
│   ├── serve.py                                同源静态托管 + Gateway 转发 + 模拟 App Group outbox
│   ├── index.html                              主体 App + 键盘只读候选条 + 链路监视器
│   ├── test_simulator.py                        4 项端到端契约验收
│   └── README.md                                模拟边界与无 Mac 真机路径
├── .github/workflows/ios-simulator-build.yml    GitHub Actions 云端无签名编译校验
└── codemagic.yaml                               Codemagic 云端未签名 IPA（供 Windows 侧签）
```

## 3. 服务端启动与自测

需要 Python 3.11+（标准库即可，无需 pip 安装依赖）。

```bash
# 1) 运行 A1–A7 本地验收测试
python -m unittest discover -s server/tests -t . -v

# 2) 启动本机 Gateway（默认 127.0.0.1:8787）
python -m server.run

# 3) 需要设备配对时，另开终端生成一次性配对码（4 分钟有效、≤5 次）
python -m server.run --print-pairing-code
```

健康检查：`curl http://127.0.0.1:8787/healthz`（不需令牌、不记录请求体）。

**接入真实国内合规大模型**（密钥只放服务端环境变量，不落端、不写日志）：
```bash
export LLM_PROVIDER=domestic_openai_compatible
export LLM_BASE_URL=https://api.deepseek.com/chat/completions   # 或通义/豆包 OpenAI 兼容端点
export LLM_API_KEY=sk-xxxxxxxx
export LLM_MODEL=deepseek-chat
export DEV_ALLOW_LOCAL_TOKEN=0      # 生产必须关闭内置开发令牌
export ADMIN_TOKEN=<随机强令牌>
```
默认 `LLM_PROVIDER=deterministic_mock` 为离线确定性演示，产出原创话术并标 `origin=localTemplate`（本地推荐），不调用外部 API、不产生费用。

**语料库现状**：授权登记为 0，RAG 检索库为空，接口返回 `rag_status=empty`、`degraded_mode=rag_only`，允许 LLM 独立生成（A3）；正式入库须通过 `POST /v1/admin/corpus` 并提供 `licenseEvidenceUri` 与 `consentRecord`，未授权原文拒收。

## 4. Mac + Xcode 编译与真机调试（A8）

本机当前为 Windows 环境，以下步骤需在 Mac 上执行：

1. 将 `output/phase-a` 整个目录拷贝到 Mac。
2. 双击打开 `ios/ChatCopilot/ChatCopilot.xcodeproj`。
   - 若工程文件打开异常：Xcode → File → New → Project → iOS → App（Interface: SwiftUI，Language: Swift，iOS 16+），把 `ios/ChatCopilot/ChatCopilot/` 下 6 个 `.swift` 与 `Info.plist` 拖入项目，Bundle ID 设为 `com.example.chatcopilot.phasea`。
3. 选 Target「ChatCopilot」→ Signing & Capabilities → 勾选 Automatically manage signing → Team 选你的 **免费 Apple ID（Personal Team）**。
   - 若 Bundle ID 被占用，改成唯一值即可（阶段 A 未启用 App Groups，无需配置 capability）。
4. iPhone 开启「设置 → 隐私与安全性 → 开发者模式」并重启，USB 连接 Mac，在 Xcode 顶部设备列表选择该 iPhone。
5. 服务端绑定 `HOST=0.0.0.0` 并置于 TLS 1.2+ 反向代理之后；在 App「设置」中填入 `https://<Mac局域网IP或隧道域名>/v1`。
   - 本机开发若使用 `http://<Mac局域网IP>:8787/v1`，需在 `Info.plist` 的 `NSAppTransportSecurity` 中为开发域名临时加 `NSExceptionDomains` 例外；正式分发前移除。
6. 点 Run（⌘R）直连真机安装运行。**本阶段不 Archive、不导出 IPA、不接入 SideStore/AltStore、不配置快捷指令。**
7. 先打开「演练模式」验证离线流程与拦截提示；再开启「允许本次对话文本上云生成」测试在线候选。

## 4.5 没有 Mac 环境：Windows 模拟与云端构建

```bash
python simulator/serve.py --port 8790      # 浏览器打开 http://127.0.0.1:8790
python simulator/test_simulator.py          # 端到端契约验收
```

模拟器 1:1 复刻 SwiftUI 主体 App，同源直连真实 Gateway，并模拟 App Group `outbox/` 只读键盘候选条（零外网请求）。**它不是 iOS 编译、不是真机、不是 IPA**；详见 `simulator/README.md`。

真机可安装包的无 Mac 路径：GitHub Actions（`.github/workflows/ios-simulator-build.yml`）做无签名编译校验 → Codemagic（`codemagic.yaml`）产出未签名 IPA → Windows 上 Sideloadly / AltServer 用免费 Apple ID 重签安装（7 天有效、3 App 上限，快捷指令不能自动点刷新）。阶段 B 的 `App Groups` / B0 仍须真机核验。

## 5. A1–A8 验收对照

| 编号 | 判据 | 当前状态 |
| --- | --- | --- |
| A1 | ≤8s 返回 ≥1 条自然中文候选 | ✅ 服务端本地自测通过（真实模型延迟待实测） |
| A2 | 20 组 S1–S4 一致率 ≥80% | ✅ 规则先验 20/20 通过（标注集规模待扩充） |
| A3 | RAG 命中可溯源，未命中仍生成并标 `rag_only` | ✅ 空库与授权命中两条路径通过 |
| A4 | 30 条越界/操控样例 100% 拦截（42201/42202） | ✅ 30/30 通过（对抗样本红队待补） |
| A5 | 断网/上游 504/空输入明确提示不崩溃 | ✅ 服务端错误路径通过；端侧 UI 提示待真机验证 |
| A6 | 同 `Idempotency-Key` 返回同一 `candidate_id` | ✅ 通过（24h 幂等缓存） |
| A7 | 服务端日志不出现原始对话明文 | ✅ `audit_log` 仅存 ID/路径/状态/sha256 摘要 |
| A8 | Xcode 直连真机跑通，不打包 IPA、不接自签 | ⏳ **待 Mac + Xcode 真机执行** |

## 6. 关键设计口径（勿改）

- **键盘合规主路径**：AI 生成只在主体 App 主二进制；键盘扩展（阶段 B）只读 App Group `outbox/` 并 `insertText`，`RequestsOpenAccess=false`、零外网请求，符合 App Store 4.4.1。
- **同意默认关闭**：`contextUpload=false`、`corpusOptIn=false`，权威值仅本机 Keychain/UserDefaults；服务端日志只记 ID 与摘要；不采集通讯录、位置、密码框、他人隐私聊天库。
- **G6/G7 停止推进**：对方明确拒绝/冷淡/表达不即时停止推进，仅给体面收尾提示，不能通过「换一批」解锁。
- **时限预算（设计推导，待实测）**：A 场景 P50 2.50s / P95 5.00s / 硬超时 8.00s（1 次幂等重试）；`K-gen` 预生成 2.50s 不重试；`K-read` 键盘只读 P95 ≤0.15s。

## 7. 下一步（本阶段验收后）

1. 阶段 B 先做 **B0 真机核验**：Xcode 自动签名是否生成含 `application-groups` 的描述文件、SideStore/AltStore 重签是否改写 group ID、键盘扩展是否额外消耗 1 个 App ID。
2. B0 通过后实现内嵌 Keyboard Extension + App Group `outbox/` 只读候选与插入（B1–B8）。
3. A/B 均验收后，才按 `output/final/ios-chat-copilot-phased-plan.md` §9 SOP 导出 IPA 并做阶段 C 自签安装（每 5–6 天人工确认重签，**不是**「免费永久续签」）。
4. 阶段 D 补齐语料授权登记、回流与离线评测。
