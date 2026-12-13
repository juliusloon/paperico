# Paperico Mac App

v1.4.0 是独立 SwiftUI 应用。PDF、解析结构、化学实体与反应、对话和笔记由原生代码持久化；解析与模型请求
直连用户配置的服务。运行 App 不需要 Python。App 最低支持 macOS 15（26+ 呈现液态玻璃，
旧系统自动落到系统材质），构建需要 Xcode 26+。

## 构建、运行和验证

在仓库根目录运行：

```bash
./script/build_and_run.sh             # 构建、启动
./script/build_and_run.sh --verify    # 确认新进程已运行
./script/build_and_run.sh --build-only
./script/build_and_run.sh --debug
./script/build_and_run.sh --logs
./script/build_and_run.sh --telemetry
./script/check.sh                     # 核心回归 + App 构建
./script/check.sh --with-backend      # 额外检查旧 API 组件
```

脚本为本次运行选择标准路径的 Xcode，不修改系统的 xcode-select 设置。
需要验证 Release 时可设置 `PAPERICO_CONFIGURATION=Release`；`PAPERICO_DERIVED_DATA` 可指定已有构建目录。

构建日志位于 `macos/build/build-local.log`；Debug bundle 位于
`macos/build/DerivedData-Local/Build/Products/Debug/Paperico.app`。
也可打开 `Paperico.xcodeproj`，选择 Paperico / My Mac 后运行。

App 保持单一工作台。`⌘1` 论文库、`⌘2` 方法索引、`⌘3` 阅读器、`⌘4` / `⌘,` 设置；重复按键或关闭窗口后触发均可复用/重新打开当前窗口。关闭窗口（`❌` / `⌘W`）仅关闭窗口本身，应用与后台任务/MCP 服务继续驻留；点击 Dock 图标重新打开窗口，`⌘M` 最小化到 Dock，仅 `⌘Q` 完全退出应用。
Swift 文件由工程的文件系统同步组自动发现，增删源码不需要重新生成 pbxproj。

SwiftPM 包仅服务于核心测试：

```bash
# Xcode 已选中时，可独立运行：
swift test --package-path macos
./script/check_markdown_rendering.sh
```

它不替代 App 的 Xcode target。原生回归使用临时目录和合成数据，不读取真实论文库，
也不调用模型或 MinerU。
Markdown 渲染回归在隐藏的 SwiftUI 容器中重放流式表格，覆盖不完整行、列数变化与窄面板，验证实际视图不会越界。

## 代码边界

- `App/PapericoApp.swift`：场景与命令；`AppModel.swift`：依赖装配与启动；
  `AppEnvironment.swift`：工作台和设置场景共用的依赖注入。
- `Stores/`：按 Settings、Projects、Papers、Reader、Chat 分文件组织。
- `Core/PaperLibrary.swift`：串行本地业务事务；LibraryIndex / LibraryFiles：格式与 IO。
- `Core/PaperPipeline.swift`、`JobGate.swift`：分阶段处理、取消、重试与并发许可。
- `Core/ChatService.swift`、`AnalysisEngine.swift`：证据上下文与分析请求。
- `Pages/Reader/PaperDocumentView.swift`：离线正文与原生交互桥；`ReaderDivider.swift`：屏幕坐标分隔柄输入。
- `reader-renderer/`：Markdown / KaTeX 源码、固定依赖与生成脚本；`Resources/Reader/`：已打包的离线资源。
- `Pages/LibraryManagementSheet.swift`：主工作台内的处理任务与回收站浮层；`Pages/Reader/`：阅读器。
- `Components/LocalPaperImage.swift`：后台下采样与有上限的本地图像缓存。

详细的数据、状态和已知限制见 [架构分析](../docs/architecture.md)。

## 数据与凭据

数据根目录位于 App 沙盒的 `Application Support/Paperico/`，包含 `library.json`（schema v3）、`knowledge/entities.json`、`pdfs/`、`papers/<id>/`（含 `sources.json` 与 `chem/` 化学修订/推荐范围/反应记录）、`mineru_output/`、`analyses/` 与 `logs/`。普通服务设置、阅读偏好与快捷键用 UserDefaults；四项凭据（AI API Key、MinerU Token、Chem Key 与 MCP Token）统一存入 Keychain。App Sandbox 授权网络客户端和用户选定文件读写。

阅读外观中的背景透明度与玻璃透明度分别保存，拖动即时生效；玻璃控件供 build
确认组件材质，文字与图标不随之变淡。PDF 阅读进度包含页内位置，逻辑链与目录共用章节层级。
逻辑链与节点笔记编辑框使用原生玻璃组件，直接拖动右下角调节大小；历史对话右键可改名或删除。

删除先移入回收站，数据持续保留；回收站支持逐篇确认永久删除全部关联文件，没有自动清空。
云端解析任务保存 ID；“继续处理”复用已有任务或解析结果，“重新解析 PDF”提交新任务。
处理任务浮层显示上传、排队、页数与下载进度。MinerU 返回 `pending` 时继续等待同一任务，
不因本地观察窗口结束而报解析失败，也不占用上传许可。实际开始解析后单独计算处理超时。
`mineru_output/<id>/cloud-status.json` 保存最后状态、错误与请求 trace ID，不保存凭据或签名结果链接。
旧后端 SQLite / Fernet 与新版数据
独立，目前没有自动导入迁移。请保留旧目录和数据库。

## DMG

```bash
./macos/scripts/make_dmg.sh CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=
```

Release bundle 位于 `macos/build/DerivedData-Release/Build/Products/Release/`，DMG 位于
`macos/build/Paperico-1.4.0.dmg`。本地临时签名不等同于 Developer ID 签名和公证。
正式分发可设置 `PAPERICO_SIGN_IDENTITY`，并自行完成所需的公证流程。

## MCP 连接

在「设置 → MCP 连接」启用只读服务，复制服务地址、访问 Token 或通用 JSON 配置。
任何支持 Streamable HTTP 和 Bearer 认证的 MCP 客户端均可连接。
提供 11 个只读工具（含 `get_chemistry`）及 6 类论文资源；默认关闭，要求 App 保持运行（关闭窗口不停止服务）。
使用方式、调研修正与后续路线见 [MCP 文档](../docs/mcp.md)。

## 钥匙串授权

AI API Key、MinerU Token 和 MCP Token 存在一个受保护的钥匙串记录中。启动时静默读取，
需要授权时显示「解锁已保存凭据」，由 macOS 系统窗口接收登录/钥匙串密码；应用不收集密码。
同一运行中的设置、解析与 MCP 共享读取结果，已解锁的记录不会分别再次读取；取消授权会结束
本次尝试。旧版独立条目在全部成功读取后迁入统一记录，迁移失败保留原值和旧条目；未授权的
其他密钥不会被新保存覆盖。旧条目各自的权限或应用签名变化仍可能使系统要求重新授权，
首次迁移不能保证只有一个系统确认窗口。本版本采用 ad-hoc 签名。

## 关于、版本更新与方法分组

「设置 → 关于」显示应用版本、构建号、作者、MIT 许可与项目链接，并提供正式版本检查和自动检查开关。
自动检查每天最多一次，发现新版本后提醒并打开发布页下载；检查失败不会打断阅读。
应用菜单提供「关于 Paperico」与「检查更新」，都复用工作台内的关于页。

方法索引显示全部预设分组，包括空分组。分组支持新建、改名、删除和拖入条目，
名称不能重复；删除分组会删除其中所有索引条目，并在确认框中明确说明。
分组与条目移动保存在本机论文库，论文原文和解析证据仍然保留。

论文与方法条目共用行内编辑控件。右键条目可进入多选、编辑或删除，右键分组可改名或删除；
卡片和分组不显示悬浮操作按钮。底部导航使用矢量 Paperico 字标，颜色随当前强调色变化。

新论文分析收到全部当前方法分组和已有方法清单；模型建议只可使用有效分组，
已有条目沿用其稳定 ID 和用户编辑后的名称、分组，类别相同不会自动合并。
论文作者/出版信息和参考文献不进入翻译与逻辑链请求，原始块仍保留；
References 后的 Methods、Appendix 和扩展图表仍会进入正文翻译。分析先生成正文，以原始 ID 为键返回各节点，
缺块、重复编号、原文片段与编号错位或缺译文会使分析失败；新请求逐项回传原文开头用于核对。
长文按原始节点和文本量分段完整翻译，完成后再生成全局总结与方法索引；每个请求只生成一次。
失败时保留所有分段原始响应和已完成译文，完整性检查通过后才能标为就绪。
默认输出预算为 65,536 tokens，全文请求还会按原文量
估算需要的容量，并受服务端输出上限限制；连续空白或方法条目循环异常会中止并保留原始响应。
无标准标题的文献使用保守规则，分类无法保证零误判。

### 化学阅读工作台、正文编辑与关系库（1.4.0）

从左下角 Paperico 悬浮菜单或「工作台」菜单切换论文库（`⌘1`）、方法索引（`⌘2`）、阅读器（`⌘3`）和设置（`⌘4` / `⌘,`）。方法索引每行直接显示名称、完整定义、分组和来源论文。点击来源回到论文，点击侧栏分组或环图筛选方法。

#### 论文库、文献关系与反应库

- 「论文」「文献关系」「反应库」共享左侧文献集和领域筛选。论文列表支持用 `⌘F` 搜索标题、作者、DOI、领域、方法、分子代号、分子式、SMILES 或实验结果；支持导出 BibTeX（`.bib`）、RIS（`.ris`）书目与批量 Markdown 笔记（`.md`）。点击分子数和实验数可直接进入阅读器对应标签页。
- 领域环图按当前文献集的标签次数计算，每篇论文的同一标签只计一次。一篇论文可属于多个领域。点击扇区或图例筛选，再点一次取消。排名前六的领域单独着色，点击「其他」可查看其余领域。
- 「文献关系」展示中心论文及直接关联的文献。点击外围节点切换中心，点击中心打开论文。节点数字为联系数，颜色采用该论文在领域图例中排名最前的标签，箭头指向下游。每组最多显示八篇关联文献，窄图最多六篇，可换组或切换到清单。展开关联依据可核对、接受或驳回。上下游推断需要两端原文依据，领域等元数据联系只打开论文。
- 「反应库」支持在「反应条目」与「分子与子结构」间切换，提供卡片/表格视图与本地 RDKit SMARTS/SMILES 子结构检索，并支持导出筛选后的反应（`.csv` / `.tsv` / `.json`）与分子（`.sdf` / `.smi` / `.csv`）。

#### 阅读器、内联正文编辑与分角色模型

- 顶部按钮可切换 PDF、原文与双语，右键点语言按钮可选译文。PDF 连续滚动，页面延伸至窗口上下边缘，浮动工具不占用阅读高度。可用页码两侧的箭头翻页，点击缩放百分比恢复适合宽度。
- 支持内联正文编辑（`编辑正文`）：直接修改原文、译文、图表题注、LaTeX 与通俗解释；支持块多选合并、拆分、切换标题、删除、撤销以及选中块重新翻译；由 `ReaderExitGuard` 在导航、关窗与退出前统一保护未保存草稿。
- 在「设置 → 快捷键」可录入新组合键或恢复默认。`⌥L` 展开或收起论文逻辑链（PDF 或窄窗口中切换目录），`⌥R` 展开或收起论文信息与问答，`⌥2` 切换文本与 PDF 阅读，`⌥1` 在文本模式切换双语与原文。
- 文本精读时，段落、图表左侧的证据链会标出分子和实验。点击标记在右上方查看详情，底部保留问答（被截断的笔记草稿可点击续写完成）。点击「加入提问」可将证据附到输入框上方，发送前可移除。拖动分隔线可调整高度，窄窗点右下角按钮展开详情与问答。
- 实验按已记录的原文块定位。分子依据原文块、图表位置、名称和本篇内唯一的字母数字代号匹配，并结合文本内联抽取与内置催化剂词典（`Resources/Chemistry/catalysts.json`）及本地 RDKit 结构计算。右上角证据目录可跳到首个匹配位置。无法定位的条目和补充材料记录仍在目录中，均不强行标到正文。目录与段旁标记仅显示当前源文件版本中未被驳回的记录。
- 点击「识别与任务」查看模型根据文字与图注推荐的页码，原图可能在相邻页。预览并确认范围后才会提交 Chem。整页漏检时可框选一个分子。设置中的「PDF 解析」可保存独立 Chem Key 存入钥匙串；「AI 模型」支持按 `translation`、`summary`、`chat`、`notes` 四个角色覆盖模型与参数（`notes` 角色会钳位思考强度 `<= low`）。任务保存本地确认范围和远程 ID，可停止本地等待并续接。
