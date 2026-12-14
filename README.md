<p align="center">
  <img src="assets/readme/Paperico_Visuals_Tilted.jpg" width="100%" alt="Paperico 1.4 的视觉总览——统一论文库、双语精读、方法分组、文献关系图谱与化学反应库。">
</p>

<p align="center">
  <img src="./assets/readme/hero.svg" width="100%" alt="Paperico——本地优先、自带 Key 的 macOS 原生论文精读工作台。">
</p>

<div align="center">

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Release](https://img.shields.io/badge/download-v1.4.0-0A84FF)](https://github.com/juliusloon/paperico/releases)

[English](README.en.md) · 简体中文

</div>

## Paperico 是什么

Paperico 是一款 macOS 原生论文精读应用。导入 PDF，用 MinerU 恢复结构，然后原文与译文对照
阅读，配合逻辑链大纲、方法卡片、内联正文编辑、化学分子/反应工作台、文献关系图谱与全高
连续 PDF 阅读。提问时可附带选段、方法、图表或化学证据，回答中的有效 block 引用会直接
定位到对应证据。

论文库保存在你自己的沙盒中，API Key 存于 macOS 钥匙串，App 直连你配置的服务。
**本地优先、自带 Key、无中转服务器。**

<p align="center">
  <img src="assets/readme/Paperico_Homepage.jpg" width="100%" alt="Paperico 的统一论文库主界面：左侧项目导航与领域分布环图，顶部切换论文、文献关系与反应库三视图，正文展示继续阅读、进度环与分子/反应标记。">
</p>

## 核心差异

普通 PDF 阅读器优化的是"看清一份文档"；Paperico 把论文重组为带稳定 id 的类型化分块
逻辑链——大纲、译文、对话引用、方法卡片和批注共用同一套坐标。

- **读的是结构，不是页面。** MinerU 恢复标题、段落、图表、公式及其版面位置，出版元信息
  与参考文献被分离出正文链（并自动修正跨页/错位表头与无题注图注关联）。你在重排版的双语
  精读面上阅读（衬线正文、离线 KaTeX），支持直接进入内联正文编辑（改写文本/译文/题注/LaTeX、
  块合并/拆分/切换标题/删除与选中块重译），旁边是逻辑链大纲与段旁证据链，每次跳转都精确
  落到原文段落或全高连续 PDF 区域。
- **全文翻译，与原文对齐。** 短论文使用一次流式 LLM 请求；长论文分段翻译，完成后再
  结合全文生成 TL;DR、核心贡献、难度估计与方法索引；可在设置中按角色覆盖翻译、摘要、对话与
  笔记模型配置（笔记合成自动限制思考预算）。严格校验节点编号、原文开头、锚点召回与完整性，
  并确定性修复 JSON 未转义引号等异常；已完整保存的响应可本地恢复，无需重复调用模型。手动继续
  中断的长文任务时复用已校验分段，只生成尚未完成的部分。
- **回答钉在证据上。** 选中文本、图表、方法卡或化学分子/反应作为上下文提问；回答中的 block
  引用可以直接跳回来源段落，或在原始 PDF 中闪烁定位。方法实体跨整个论文库归并为你可持续
  整理的持久分组——可改名、可跨组拖动、可删除——而且每篇新论文都会参照你整理过的方法索引
  进行分析，一张方法卡列出它出现的每一篇论文与每一处段落；截断的笔记草稿可一键续写完成。
- **化学工作台与文献关系。** AI 模型先根据文本与图注推荐化学识别范围，由你按 PDF 物理页或
  单分子框选裁图确认后再提交至 `MinerU.Chem`（或结合内置催化剂词典与文本内联抽取）；本地
  RDKit 引擎实时计算 SVG 结构图、规范 SMILES 与分子式，支持跨文献「反应库」与 SMARTS/SMILES
  子结构检索，并在原生 Liquid Glass「文献关系」图谱中基于共享分子、方法、领域与上下游依据
  关联文献。
- **本地优先、自带 Key、为存续而设计。** 管线支持云端/化学任务断点续跑、排队任务不重新
  上传、应用重启后的中断对账、按内容哈希去重与可恢复的回收站；本地文件保存在沙盒，四项凭据
  统一保存在受保护的钥匙串；关闭窗口时应用在后台驻留（保持任务与 MCP 运行），仅 `⌘Q` 彻底退出；
  解析与 AI 请求会把内容直接发送给你配置的服务。
- **论文库会说 MCP。** 在「设置 → MCP 连接」打开默认关闭的 localhost 服务，为任何支持
  Streamable HTTP 的客户端提供 11 个只读工具（含 `get_chemistry`）
  和每篇论文的 6 类资源：元数据、摘要简报、双语正文块、对话、笔记与化学分子/反应。Bearer Token
  存于钥匙串，读取不触发任何付费调用，回收站内容对外部客户端封闭。

| | PDF 阅读器 / 翻译插件 | Chat-with-PDF 服务 | Paperico |
|---|---|---|---|
| 阅读面 | 固定页面，叠加翻译 | 片段查看器 | 重排版双语精读 + 全高连续 PDF + 内联正文编辑，块级精确互跳 |
| 论文理解 | — | 单文件问答 | TL;DR、贡献、难度、逻辑链、方法索引 |
| 问答证据 | — | 至多到页级 | block 引用 → 段落、化学证据或 PDF 区域 |
| 化学与反应 | — | — | 可控确认提交 + 本地 RDKit/子结构检索 + 反应/分子库 |
| 跨论文 | — | — | 方法分组 + 原生 Liquid Glass 文献关系图谱 + 反应库 |
| 笔记与导出 | 手工搬运 | 手工搬运 | 对话合成 Markdown（支持截断续写）、BibTeX/RIS、SDF/SMI/CSV/TSV/JSON |
| AI 代理访问 | — | — | 只读 MCP 服务器：11 个工具 + 6 类论文资源，localhost + 钥匙串 Token |
| 数据与模型 | 本地文件 | 厂商云 | 沙盒 + 钥匙串 + 你自己的端点（支持分角色模型覆盖） |

<p align="center">
  <img src="assets/readme/Paperico_Reading.jpg" width="100%" alt="Paperico 的双语精读界面：左侧逻辑链大纲与浮层导航，中间重排版双语正文、离线 KaTeX 公式、顶部内联编辑工具栏与段旁分子标记，右侧论文简报与证据对话面板。">
</p>

## 你能得到什么

- **统一论文库**：共享项目与领域筛选及领域分布环图，内置「论文」「文献关系」「反应库」三视图；支持搜索（含分子代号、分子式、SMILES）、排序、多选移动、PDF 去重、Zotero 导入，以及 BibTeX（`.bib`）、RIS（`.ris`）和批量 Markdown 笔记导出。
- **任务管理与分角色模型**：待处理与失败队列，支持停止、重新解析、复用段落重新翻译；支持按翻译、摘要、对话与笔记四个角色独立覆盖模型与参数。
- **双语精读与正文编辑**：原文与译文、逻辑链大纲、段旁分子/反应证据链、全高连续 PDFKit 原文阅读与进度记忆；支持内联编辑正文/译文/题注/LaTeX、多选块合并/拆分/标题切换/删除/撤销与选中块重译，阅读快捷键（默认 `⌥L` / `⌥R` / `⌥2` / `⌥1`）可在设置中自定义。
- **化学工作台与反应库**：按页或裁图确认后再提交 `MinerU.Chem`，支持独立 Chem Key 与断点恢复；内置催化剂词典与本地 RDKit 结构渲染/SMARTS/SMILES 子结构检索，区分化学与计算实验记录并支持分子/反应导出（`.sdf` / `.smi` / `.csv` / `.tsv` / `.json`）。
- **文献关系图谱**：多项目/多领域归属，原生 Liquid Glass 关系图与关系清单，关联共享分子、方法与领域，并支持审阅、接受或驳回带有两端原文依据的上下游推断。
- **证据问答**：可附带选段、方法、图表或化学证据；引用可定位到来源段落或 PDF 位置，并可在论文库模式下跨文献检索。
- **方法分组**：跨论文方法索引驻留在持久分组中（8 个预设分组，支持跨组拖动、重名校验）；你整理过的方法身份会指导新论文的分析。
- **笔记**：选择对话生成 Markdown 笔记，支持对截断草稿继续生成，并支持单篇或批量导出。
- **回收站**：删除后保留 PDF、解析结果、化学记录、对话和笔记，可随时恢复，也可逐篇确认后永久删除。
- **MCP**：默认关闭的 localhost 只读服务，提供 11 个工具（含 `get_chemistry`）、6 类论文资源与图像；在设置中复制客户端配置。详见 [连接说明](docs/mcp.md)。
- **原生桌面**：Liquid Glass、深浅色外观、自定义强调色、离线公式（KaTeX）与化学渲染（RDKit）、关窗后后台驻留并支持点击 Dock 唤起（仅 `⌘Q` 完全退出），以及带可选更新检查的关于页。

详见[更新说明](docs/releases/v1.4.0.md)与[仓库分析与架构说明](docs/architecture.md)。

<p align="center">
  <img src="assets/readme/Paperico_Methods.jpg" width="100%" alt="Paperico 的跨论文方法分组界面：左侧 8 个预设方法分组与方法分布环图，右侧按定义、出处论文与分组标签归并展示跨文献方法索引。">
</p>

## 运行

**安装**：从 [最新 Release](https://github.com/juliusloon/paperico/releases) 下载 dmg 安装即可。本 app 未使用 Developer ID
签名或 Apple 公证；正式分发的签名选项见 [macOS 开发说明](macos/README.md)。

**从源码构建**——需要 Xcode 26+；App 最低支持 macOS 15（26+ 呈现液态玻璃）；已验证环境为 macOS 27 / Xcode 27、Apple Silicon：

```bash
git clone https://github.com/juliusloon/paperico.git
cd paperico
./script/build_and_run.sh
```

脚本会构建并启动 App；若系统选中 Command Line Tools 而标准路径已安装 Xcode，脚本会
为本次构建自动选择 Xcode。也可以打开 `macos/Paperico.xcodeproj`，选择 Paperico →
My Mac → Run。Codex 的 Run 按钮使用同一脚本。

首次使用：

1. 在论文库导入 PDF。尚未配置服务时，论文保留在本地，状态为待解析。
2. 在「设置 → AI 模型」保存模型 Base URL、模型名与 API Key 并测试连通性；按需为翻译、摘要、对话或笔记角色配置覆盖参数。
3. 在「设置 → PDF 解析」配置 MinerU 云端 Token 或本地 Gradio 服务，并按需设置独立 Chem Key（用于化学结构识别）。
4. 配置完成后，从处理任务页开始解析；在阅读器中可确认推荐页码或框选裁图提交化学识别，或开启内联编辑调整正文与译文。
5. 阅读过程中点击回答的证据引用或段旁化学标记，可跳转到对应段落或全高 PDF 位置；使用 `⌘1`–`⌘4` 切换工作台页面。
6. 可选：在「设置 → MCP 连接」开启只读服务，让外部助手读取论文库；点击窗口关闭按钮（`❌` / `⌘W`）仅关闭窗口，App 与 MCP 服务继续在后台运行，点击 Dock 图标可随时重新打开窗口，仅 `⌘Q` 完全退出应用。

**本地优先不等于离线 AI**：使用云端 MinerU 会上传 PDF；模型端点会接收任务所需的论文文本和对话上下文。App 直连你配置的服务，Paperico 不提供中转服务器。

### 论文库问答（可选）

“允许对话参考论文库”默认关闭，关闭时对话只读取当前论文。开启后，助手可能按需把其他
论文的压缩摘要或原文块发送给你配置的模型服务；对话面板显示本轮查阅篇数与库内查询数。

在设置中测试连通性后，支持工具调用的模型可使用五个只读库内工具，最多执行 3 轮、8 次
工具调用；工具上下文合计最多 24,000 字符。工具无需开启 MCP，也不修改论文或笔记。
不支持或尚未验证工具能力的服务，使用本地关键词排序选取最多 4 篇论文的摘要，再发送一次
问答生成请求。若原先支持的服务拒绝工具，本轮显示错误，下一次提问改用兼容检索模式。

回答中的有效来源显示为论文、方法或证据引用；跨论文证据可从来源卡打开论文并定位，再返回
原对话。来源仅来自本轮实际提供给模型的内容。真实引用质量验收的启用方式见
[评测说明](macos/scripts/e2e/README.md)，真实 PDF 和生成报告保留在本地。

### 从 Zotero 迁移

适用 Zotero 7–10：

1. 在 Zotero 选择集合，导出格式选 **BibTeX**。
2. 勾选 **Export Files**，保留 `.bib` 和附件 PDF 的目录结构。
3. 在 Paperico 论文库点击“从 Zotero 导出导入”，选择文件夹与目标项目。

导入读取本地文件，不联网、不修改 Zotero。已配对的导出元数据视为手动信息；重复 PDF 或标识符
会跳过，未配对条目与损坏附件会在摘要中列出。导入后若服务已配置，解析/分析仍按正常数据流调用服务。

## 工作原理

<p align="center">
  <img src="./assets/readme/pipeline.svg" width="100%" alt="Paperico 的五阶段流程——导入 PDF 并做 SHA-256 去重；用 MinerU（云端或自托管）解析为类型化分块；流式 LLM 分析生成译文、角色与方法索引，长论文分段翻译后汇总；在逻辑链中精读并按证据引用提问，引用可跳回原文；把选中的回答沉淀为 Markdown 笔记——全部汇入本地沙盒论文库，可选开启的只读 MCP 服务。">
</p>

| 目录 | 职责 |
|---|---|
| `macos/Paperico/App/` | 启动、依赖注入、路由、主题和原生窗口生命周期 |
| `macos/Paperico/Stores/` | 按设置、项目、论文、阅读、对话和 MCP 拆分的可观察状态 |
| `macos/Paperico/Core/` | 本地持久化、任务闸门、处理管线、化学工作流、服务客户端与导出格式化 |
| `macos/Paperico/Pages/`、`Components/` | 页面、阅读器、关系图谱、反应库与通用控件 |
| `macos/Paperico/Resources/`、`reader-renderer/` | 离线 KaTeX/RDKit 资源、催化剂词典与正文中立渲染/编辑脚本 |
| `macos/MCP/` | 独立只读 MCP Server SwiftPM 包 |
| `macos/Tests/`、`macos/Package.swift` | 不启动 UI、不调用外部服务的核心与 MCP 回归测试 |
| `script/` | 仓库级构建、启动、验证入口 |
| `docs/` | 架构与版本说明 |

## 数据与升级

App 沙盒中的数据根目录：

```text
~/Library/Containers/com.paperico.native/Data/Library/Application Support/Paperico/
├── library.json          # 版本化项目、论文、领域、去重索引与回收站记录
├── knowledge/
│   └── entities.json     # 跨论文规范分子实体
├── pdfs/                 # 原始 PDF
├── papers/<id>/          # sources、blocks、entities、chat、notes 与 chem/（分子修订/推荐范围/反应记录）
├── mineru_output/<id>/   # 解析结果与图表
├── analyses/<id>/        # 分析原始响应
└── logs/                 # 可选诊断日志
```

服务配置、外观、阅读进度与快捷键保存在 UserDefaults；AI API Key、MinerU Token、Chem Key 与 MCP Token 统一保存在受保护的 macOS 钥匙串记录中。
存储错误会明确显示，损坏或未知版本的索引不会被当作空库覆盖。

1.4.0 将论文库升级到 schema v3（1.1.0 起曾升级至 schema v2），迁移前自动保留索引备份，旧版应用明确拒绝读取新版本索引。作者、年份、期刊和 DOI 在新解析完成后识别，已完成旧论文可通过右键或批量“识别元数据”回填；编辑条目可手动维护这些字段。

可读取原生迁移期间的无版本 JSON 索引。**旧 Python 后端的 SQLite 论文库、Fernet
密钥和原生论文库仍是两份独立数据，目前不会自动转换**；升级前请保留旧数据库和存储目录。
备份原生库时请复制整个数据根目录，包括回收站引用的数据；钥匙串凭据需要单独管理。

## 验证与打包

```bash
./script/check.sh                    # 原生核心测试 + 完整 App 构建
./script/check.sh --with-backend     # 加跑已有后端测试、lint 和 DTO 契约检查（退役快照存在时）
./script/build_and_run.sh --verify   # 构建、启动并确认进程运行
./macos/scripts/make_dmg.sh CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=
```

DMG 输出在 `macos/build/`。可在本地打包；仓库的 GitHub Actions 会运行 CI，并在推送版本标签时
构建 Release DMG，保留已上传的同名附件。默认构建使用临时签名，未经 Developer ID 签名或 Apple 公证；正式分发的签名
选项见 [macOS 开发说明](macos/README.md)。

贡献约定见 [CONTRIBUTING.md](CONTRIBUTING.md)，安全说明见 [SECURITY.md](SECURITY.md)。

[MIT](LICENSE) © 2026 juliusloon。
