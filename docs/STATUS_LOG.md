# TypeZero 工程现状与架构演进日志 (v0.6.17 封版与四级回归体系基线)

## 版本演进摘要 (v0.4.5 → v0.6.17)

| 版本 | 核心里程碑 | 验收与分发状态 |
| :--- | :--- | :--- |
| **v0.6.17+qa** | **标准化 T0–T3 四级自动化回归测试与发版门禁体系**：① 拆解 `TypeZeroKit` 与纯净生产入口，正式版安装包剥离 3,200 行测试代码；② 基于 Swift 6 原生 `swift-testing`、JSON 黄金语料库、零依赖 `sRGB` 视觉快照（`SnapshotVerifier`）与 `StubURLProtocol` 构建 6 大维度回归网；③ 植入轻量 Witness 钩子测透协调器异步竞态、回车抢发防重贴、200 轮混沌压测与 Mach RSS `<18MB` 内存门禁；④ `cloud/` 升级 `node:test` 补齐 `/api/asr/ws` 二进制流式限流、`20s` 尾句宽限期与 SSE 断流计费防护；⑤ 固化 `Justfile` + `qa.sh`（按 `git diff` 自动升降级 T0~T3）+ `SwiftLint/Gitleaks/ShellCheck/Lychee` + 6 处版本号单一真相源与 Staple 后自动回写 Cask SHA-256 | ✅ 0 warnings · Swift 22 组套件 (150+ 断言) + Cloud 18 项全绿 |
| **v0.6.15+fix** | **纠错自学习防投毒与同音场景纠偏 (`feat/fix-autolearn-pinyin`)**：① `AppState.swift` (`scheduleAutoLearnObservation`) 改为双采样稳定防抖防抓拍 macOS 拼音未上屏态；② `PersonalLexiconStore.swift` 增加 IME 拼音片段拦截、单字别名拦截、音近相关性准入门禁与启动自动清污；③ `DictationCoreContract.swift` + `PolishEngine.swift` 在云端 LLM 生效时暂缓 `.autoLearned` 盲目直替、防毒词劫持 `<raw_speech>`，并加固自定义 `<user_style>` 下的同音直改底线；④ `ContextInjector.swift` 新增 `polishSceneTag` 为 IDE/AI 编程工具注入领域上下文（改动文件：`PersonalLexiconStore.swift`、`DictationCoreContract.swift`、`ContextInjector.swift`、`PolishEngine.swift`、`AppState.swift`、`SelfTestSuite.swift`） | ✅ 0 warnings · 87/87 通过 · 已合入 `main` |
| **v0.4.10** | **语义自然分段（告别文字墙）**：将黄金分段节奏调优为每段约 2~3 句（50~85 字），超 65 字且存在语义层次切换即自动 `\n` 自然分段，补充纯语义分段 Few-Shot；全多行输入框（飞书/微信/IDE/浏览器）通过剪贴板原子粘贴安全框内换行不误发；`package-dmg.sh` 固化 `ScreenCapture-Notary` 自动探测 + `stapler validate` 硬门禁 | ✅ 0 warnings · 44/44 通过 · Apple 公证 `Accepted` · 官网与 GitHub 同步上线 |
| **v0.4.9** | **小波段 3 级智能跟随**：按 PID 自动开启 Chromium/Electron `AXManualAccessibility`，构建「L1 精准光标 → L2 聚焦输入框矩形 → L3 激活窗口内鼠标近场」3 级锚定阶梯（贴近 Dock 自动翻至输入框上方）与首帧异步预定位；正式启用独立官网域名 `https://typezero.mykkai.com/`（含旧址 301、中/英/日三语 + `/vs-typeless/` & `/vs-shandianshuo/` 对比页、Google & Bing Sitemap 收录） | ✅ 0 warnings · 44/44 通过 · Apple 公证 `Accepted` |
| **v0.4.8** | 智能分段基础策略、句中反悔自我纠正折叠、反过度编辑保真与三场景（聊天/邮件/代码）自适应润色 | ✅ 已封版 |
| **v0.4.7** | 听写期间自动静音系统外放、松手瞬间无损恢复（严格尊重用户原有静音状态） | ✅ 已封版 |
| **v0.4.6** | `0ms` 热麦预录防吞首字、`0.1s` 尾音保护、Two-Pass Seed-ASR 与国内大模型直连免代理通道 | ✅ 已封版 |
| **v0.4.5** | 新增 OpenAI (`gpt-4o-mini-transcribe` / `gpt-4o-transcribe`) & Groq (`whisper-large-v3-turbo`) 云端语音识别与断网自动零丢字切换本地 SenseVoice FP32 | ✅ 已封版 |

---

## 一、 当前产品与系统状态总览

**TypeZero** 是一款基于纯原生 Swift + C++ 构建的 macOS 极低延迟 AI 语音输入与结构化排版应用，核心体验对标 **Typeless**、**Wispr Flow** 与 **豆包输入法**，主打 **「火山豆包流式大模型 2.0 (`Seed-ASR`) 声学双擎 + 本机 886MB 满血 FP32 离线热备 + 云端亚秒级 SSE 结构化整理 + 模糊声韵专属词库」**。

| 核心模块 | 当前生产配置与实现状态 | 实测性能 / 质量基线 |
| :--- | :--- | :--- |
| **声学听写双擎底座 (ASR)** | **主力**：火山豆包流式语音大模型 2.0 (`Seed-ASR` / `volc.seedasr.sauc.duration`，TLS 会话预热 + `60ms` 极速抢首帧 + 屏幕/剪贴板/上文动态优选 Top 65 热词）；**离线满血热备**：内嵌 C++ `sherpa-onnx` + 本机 `886MB SenseVoice FP32` 无损模型 | 真声实测收尾定稿仅 **`121ms`**，专有名词声学一次命中；飞机无网或弱网断连时 **`0` 丢字自动无缝接管**回本机 FP32 |
| **原生前端流式打字机** | 独立 `.userInteractive` 实时线程 + **iPhone 高刷级单字弹出 (`11ms–18ms`, 首字 `0ms` 瞬发)** + 云端直通零扣字 + **说话中途 `<=6` 字局部回退自纠错** | 彻底拆除旧离线防抖减速锁，还原豆包手机端颗颗瞬跳与边说边改错手感 |
| **悬浮音波微胶囊** | 零文字极简胶囊；后台异步 `7Hz` AX 光标坐标采样（`35ms` IPC 硬超时）+ 主线程 `60fps` 纯内存磁吸插值 + `AudioLevelBus` 弹道包络 `120Hz` 三层正弦波 | 录音全程顶层 SwiftUI `AppState` **`0` 次重绘**，彻底消除主线程卡顿与帧率抖动 |
| **云端意图整理引擎** | 默认主力 **DeepSeek 官方 `deepseek-flash` (`DeepSeek-V4.1-Flash`)**，兼容 **火山方舟 `Doubao-Seed-2.1-lite`** 与百炼；强制 `thinking: disabled` + 静态前缀缓存 + 连接预热 | 热连接首包 **`TTFT ~232–319ms`**；支持最长公共前缀零闪烁保留（Prefix-Preserving SSE Morph） |
| **Typeless 级智能排版** | 融合光标前文 `<preceding_text>` 续接、三向列表状态机（有序 `1. 2.` / 无序 `- ` / 行内顿号）、意群跃迁分段、现代键盘阿拉伯数字 ITN 与反过度浓缩保护 | 自动拦截 Markdown 编辑器 `Shift+Return` 列表自动续行导致的 `2. 2.` 双倍序号 |
| **个人专属词库系统** | 独立本地 JSON 存储（与 Git 源码物理隔离）+ **模糊声韵母骨架索引 (`zh/z`, `sh/s`, `ing/in`, `n/l`)** + 独立词边界缩写纠偏 + **多段改字自学习 (`NLTokenizer` 词边界对齐)** + **选中语音改写永久入库** | 召回耗时 **`<0.5ms`**；配备分类胶囊筛选、行内原地修改、改名撞车自动合并去重、高频使用度动态加权与跨句记忆 |
| **安全存储与权限签名** | 多服务商独立 macOS Keychain 密钥槽位（DeepSeek / 火山互不覆盖）；本机开发者证书自动签名 + Hardened Runtime 麦克风 Entitlement | 重新编译热替换后 macOS 辅助功能（TCC）与麦克风权限持久有效，无需反复重授 |

---

## 二、 第一阶段已攻克的核心工程难关记录

1. **修饰键污染合成输入隔离**：采用 `.privateState` 事件源并强制清零 `CGEventFlags(rawValue: 0)`，同时为所有自发合成事件打上专属硬件签名 `0x545A_5359`（`"TZSY"`），彻底解决物理按住/点按 `Fn` 时污染退格键或误判组合键导致第二次按键停止失灵的问题。
2. **Tap-to-Toggle 快门级启停状态机**：首次点按松开即免提连续口述，录音中再次按下触发键在 **按下沿 (`0ms`)** 即刻快门刹停，`Esc` 一键取消并自动回撤当次草稿。
3. **Electron / Chromium 跨进程输入兼容**：绕过 Chromium 对 `AXSelectedText` 假返回 `.success` 的陷阱，采用零修饰符 Unicode `CGEvent` 流式注入 + `Shift+Return` 安全框内软换行 + 剪贴板快照无损回滚兜底。
4. **Markdown 智能编辑器双倍列表序号抑制**：针对 Antigravity / Notion / 飞书等编辑器在列表行按 `Shift+Return` 自动补全 `2. ` / `3. ` 的行为，实现流式行首探测跳过与终态真实 DOM 值对账去重，消除 `2. 2. ` 重复字符。
5. **隐藏思维链延迟排雷**：查明 `deepseek-flash` 默认开启 `effort: high` 思维链（空耗 `~1000ms`），显式注入 `"thinking": {"type": "disabled"}` 并将动态变量后移至 `user` 消息以 100% 命中静态 `system` KV Cache，首包延迟提速 **5.3 倍**。
6. **25dB 耳语自动增益 (Whisper Boost AGC)**：内置软拐点自动增益放大（最高 `7.5x` 线性增益配 `tanh` 软限幅防爆音），支持深夜或办公室极低音量气声口述。
7. **失焦安全救生舱 (Safety Vault)**：当光标未聚焦在任何可编辑输入框时，自动将整理结果存入系统剪贴板并保留最近 5 条菜单栏一键回放记录，永不丢稿。

---

## 三、 代码质量与健壮性基线

- **编译器与 AST 静态硬门禁**：Swift 6 工具链强制 `-warnings-as-errors`，配合 `SwiftLint --strict` 全库清零并拦截 `try!`、`as!` 与强制解包（0 violations / 50+ files）；`Gitleaks`、`ShellCheck`、`Lychee` 与 `VERSION` 6 处元数据对账在 `<1s` 内完成静态阻断。
- **跨进程与 FFI 崩溃防御**：跨进程 `AXUIElement` / `AXValue` 指针均通过 `CFGetTypeID` 验型并设 `35ms` IPC 硬超时；`CSherpaOnnx` C 桥接层经空指针、零帧与连续解码 RSS 压测验证无泄漏。
- **四级自适应回归测试门禁（`just qa` / `./scripts/qa.sh`）**：按 `git diff` 改动路径自动路由 `T0`（`<1s` 静态/网页死链）→ `T1`（`~4s` 核心单测、JSON 黄金语料库与 `sRGB` 视觉快照）→ `T2`（Release `-O` 全量、协调器异步竞态、200 轮混沌压测 RSS `<18MB`、Cloud WebSocket 并发与 `.app` 纯净验签）→ `T3`（真机双擎延迟 SLA、Apple 公证 Staple、自动同步 Cask SHA-256 与线上探针），并与 `wt.sh check/merge` 无缝联动。

---

## 四、 后续可选演进方向（待按需启动）

1. **跨语种直译模式 (`Fn + Shift`)**：按住组合键直接说中文，实时流式输出地道英文技术 Prompt 或商务邮件。
2. **语音快捷指令展开 (Voice Snippets)**：口述短触发词直接展开高频长段模板或固定签名档。
3. **刘海灵动岛皮肤选项 (Notch Mode)**：提供贴合 MacBook 刘海屏边缘的原生黑色流体胶囊可选外观。
4. **端侧 C++ 热词声学偏置深化**：在个人词库基础上进一步探索端侧解码图级偏置与自动高频新词发现。
