# Codex Stats 1.2.0

本地桌面应用，按会话、轮次、项目和模型汇总 Codex 的执行时间、Token 和 API 估算费用。支持 Windows x64、Windows ARM64 和 Apple 芯片 Mac，无需登录、API Key 或后台服务。

Codex Stats 是独立的社区工具，不是 OpenAI 官方产品，也不与 OpenAI 关联。

**下载最新版**：[GitHub Releases](https://github.com/byom/CodexStats/releases/latest) · [使用指南](Docs/使用指南.html) · [发行说明](RELEASE_NOTES.md)

| 平台 | 下载 |
|---|---|
| macOS 14+，Apple 芯片 | [Codex-Stats-1.2-macOS-arm64.zip](https://github.com/byom/CodexStats/releases/download/v1.2.0/Codex-Stats-1.2-macOS-arm64.zip) |
| Windows x64 | [Codex-Stats-1.2-Windows-x64.zip](https://github.com/byom/CodexStats/releases/download/v1.2.0/Codex-Stats-1.2-Windows-x64.zip) |
| Windows ARM64 | [Codex-Stats-1.2-Windows-arm64.zip](https://github.com/byom/CodexStats/releases/download/v1.2.0/Codex-Stats-1.2-Windows-arm64.zip) |
| 源码 | [Codex-Stats-1.2-Source.zip](https://github.com/byom/CodexStats/releases/download/v1.2.0/Codex-Stats-1.2-Source.zip) |

安装包尚未进行 Apple 公证或 Windows Authenticode 签名，系统可能显示安全提示。发布包的 SHA-256 校验值见 [校验文件](https://github.com/byom/CodexStats/releases/download/v1.2.0/Codex-Stats-1.2-SHA256SUMS.txt)。

项目采用 [MIT License](LICENSE)。第三方依赖及其许可见随附的 NOTICE 文件。

## 界面截图

以下图片来自 Codex Stats 桌面程序，使用合成会话数据展示。

**用量概览**

![用量概览，展示执行时间、会话数、Token、费用估算和趋势图](Docs/screenshots/overview.png)

**实时监控**

![实时监控，展示进行中的任务、已记录 Token 和最近活动](Docs/screenshots/live-monitor.png)

**执行时间线**

![执行时间线，按本地时间展示会话执行区间和并行情况](Docs/screenshots/timeline.png)

[离线使用指南](Docs/使用指南.html) 包含八个可切换的示例界面、备份导入步骤、统计口径和隐私说明。示例使用合成日志。用户日志始终保留在选择的目录内。

## 版本变化

1.2.0 包含 1.1.1 的修复，可直接从 1.1 升级。

- **1.1.1**　统一两端的 API 价格表、缓存分项和计价规则，修正毫秒时间戳、会话来源别名和夏令时切换日的统计。优化中文路径和 WSL 路径处理，补齐异常索引恢复。
- **1.2**　增加实时监控和会话置顶，支持暂停刷新、打开最新轮次。看板、图表和列表在数值达到一亿时改用「亿」。优化重复查询和日志增量读取。

## 安装和启动

| 平台 | 分发包 | 使用方式 |
|---|---|---|
| Intel / AMD 的 64 位 Windows | `Codex-Stats-1.2-Windows-x64.zip` | 全部解压，双击 `CodexStats.exe` |
| ARM64 Windows | `Codex-Stats-1.2-Windows-arm64.zip` | 全部解压，双击 `CodexStats.exe` |
| Apple 芯片 Mac，macOS 14 及以上 | `Codex-Stats-1.2-macOS-arm64.zip` | 解压后，将 `Codex Stats.app` 放入个人「应用程序」目录 |

Windows 面向 Windows 10/11 的 64 位桌面环境。程序自带 .NET 10 运行时和原生依赖，首次启动可能需要在用户临时目录释放依赖文件。请保留同级的 HTML 指南和第三方许可。Windows 包未做 Authenticode 签名，Mac 应用为本地临时签名，未做 Apple 公证。在其他设备打开时可能出现系统安全提示。

升级前退出旧版。Windows 建议解压到新目录，macOS 可替换原应用。保留原来的统计目录和 Codex 日志。首次使用 1.2 打开每个旧来源时，应用需要重新读取一次日志以补齐最后活动时间，大目录可能需要等待。后续更新复用索引，未压缩日志通常只需读取新增部分。

## 使用

1. 「用量概览」默认展示最近 7 天的主会话，包含归档。可切换耗时、Token 和费用。点趋势柱形可以查看相应日期或小时的会话。下方列表跟随指标重新排名。
2. 在「耗时」图下点击「时间线」。默认显示累计执行最长的一天。选择其他日期可以查看并行任务。悬停蓝色或橙色时段可查看起止时间，点击时段可进入对应轮次。
3. 在「会话记录」中搜索标题、项目或模型，点击表头排序，点击会话查看每轮任务。筛选范围只显示符合条件的轮次，切换「完整会话」可查看全部轮次。点击柱形或一条明细可展开首 Token 等待、耗时、模型、工具调用及用量等信息。
4. 「项目统计」按完整目录归类。「模型用量」按请求模型归类。点击任一行可查看相关会话。
5. 「数据与计价」列出日志导入状态、数据缺口和价格基准。怀疑历史记录被重写时，可在此重建索引。

### 实时监控

- 打开侧栏「实时监控」，查看最近活动的 12 个会话，以及全部置顶和进行中的会话。监控使用当前来源的所有会话类型，独立于历史页面的日期、类型和项目筛选。点击图钉切换置顶，切换来源后分别保留。点击一行进入完整会话并展开最新一轮。
- 最新一轮未结束、未归档，且最近 15 分钟有日志活动时显示「进行中」。超过 15 分钟仍没有新记录时改为「缺少结束」，新活动或结束记录到达后重新判断。该判断无法识别 Codex 窗口当前选中的会话。
- 顶部显示进行最久的一轮、所有进行中轮次已经记录的 Token、缓存命中率和 API 估算。分布条按普通输入、缓存读取、缓存写入和模型输出分色。实时计时按秒更新，只作参考。历史耗时在收到结束或中断记录后结算，已记录的 Token 不会重复累计。
- 前台监听文件变化，并约每 5 秒检查一次文件信息。没有变化时跳过扫描。切到后台或最小化后暂停，回到前台后补读。手动暂停会冻结读数和计时，可按刷新快捷键获取新快照，再点「恢复刷新」继续。
- 若全部日志临时不可读，保留上次成功的快照。前台自动更新开启时，即使文件未变化也会在约 30 秒后重试。可手动刷新立即重试。

### 快捷键

| 功能 | Windows | macOS |
|---|---|---|
| 切换原有五个页面 | Ctrl + 1 至 5 | ⌘1 至 ⌘5 |
| 实时监控 | Ctrl + 6 | ⌘6 |
| 刷新 | Ctrl + R | ⌘R |
| 搜索会话 | Ctrl + F | 在会话记录中按 ⌘F |
| 返回上页 | Alt + ← 或 Esc | ⌘[ 或 Esc |
| 隐私模式 | Ctrl + Shift + P | ⇧⌘P |
| 选择日志目录 | Ctrl + O | 数据与计价 → 选择日志目录 |
| 导出当前 CSV | Ctrl + E | 点击导出 |
| 离线指南 | F1 | 帮助 → Codex Stats 使用指南 |

### 查看另一台电脑的日志

两端均可在「数据与计价 → 选择日志目录」中选择备份。可选含有 `sessions` 或 `archived_sessions` 的根目录、含有 `.codex` 的父目录，或直接选中两个会话目录之一。选择单个会话目录时会从其父目录读取并列的活动与归档记录。自选来源使用独立缓存，首次显示全部时间。「切回本机」恢复原来的范围。时间按当前电脑的时区显示。

建议先退出源电脑的 Codex，只复制所需会话目录及其子目录，按需带上同级的 `session_index.jsonl`、`state_*.sqlite` 还原名称。无需拷贝登录凭据与配置。Windows 原生盘符、扩展路径和 UNC 可识别，WSL Linux 项目保留大小写。日志目录不可用时，检查磁盘连接或切回本机。

### 统计规则

- 主会话含用户发起和独立委派的会话。子任务与自动审查分开显示。选择「全部类型」时会合计独立的线程。系统可能只保留分叉后的部分历史，子线程继承的同 ID 历史副本不再计时。
- 趋势和列表按本地时间将整轮归到开始日。日期范围含首尾两天。上期为紧邻的等长日期范围。单日按小时分组，长范围会按周或月归组。跨天会话的会话数按 ID 去重。
- 执行耗时优先取完成或中断事件中的 duration_ms，缺少该字段时使用开始与结束时间推算并标注约数。轮内的工具执行、等待、睡眠和可能发生的用户确认均包含在内。未结束或缺失结束事件的耗时留空，已记录的 Token 仍纳入统计。macOS 的轮间空闲仅在所有轮次结束信息完整时展示。
- 累计执行直接累加各轮时间，并行时可超过自然时长。去重用时将执行区间取并集。时间线以已筛选的轮次为基础再按本地午夜切分，重叠用时等于当天累计执行减去去重用时。时长极短的区间使用最小可见宽度，精确时间可悬停查看。
- Token 优先汇总 token_usage_record.usage。旧版日志缺少逐请求记录时使用相邻 token_count 的差值。累计快照不会与逐请求事件重复计入。模型输出、推理、缓存读取和写入都按记录分别显示，合计沿用日志中的 total_tokens。当原始总数与各分项不符时，界面保留总数并提示，环形图和费用采用分项。
- 同一轮若使用多个模型，Token 和费用按各模型独立计算，模型页面的轮次和耗时为涉及该模型的整轮数据，不能跨模型累加。命中率为缓存输入量除以输入量，环形图内的各项占比按输入加输出计算。
- 达到 100,000,000 时使用「亿」，最多保留两位小数，去掉末尾的零。例如 100,000,000 显示为 1亿，123,456,789 显示为 1.23亿，1,000,000,000 显示为 10亿。较小数值仍可使用 K（千）和 M（百万）。略低于一亿但会舍入至一亿时显示 `<1亿`。悬停可查看原值，导出 CSV 保留整数。
- 没有记录时显示「—」，部分缺价的费用显示 `*`。未计价部分不会以零费用计入。

### 价格和限制

费用为按 [OpenAI 官方 API 价格](https://developers.openai.com/api/docs/pricing/) 换算的美元估值，使用 2026-12-18 费率快照估算所有历史记录。它不反映实际订阅额度、积分消耗或账单。没有匹配价格的模型或档位保留 Token 数量。两端共用 [离线价格表](Sources/StatsCore/Resources/pricing-v1.json)，包含 22 个模型。双端计价逻辑分别见 `Sources/StatsCore/Pricing.swift` 和 `Windows/Core/Pricing.cs`，共用 [计价测试样例](Tests/Fixtures/pricing-v1.json)。当前版本没有联网自动更新费率。

普通输入扣除缓存命中量和单列的缓存写入量后计价，缓存读取与缓存写入按各自单价计入，写入默认以 30 分钟档估算。输出按输出价格计费。支持的模型在单次输入超过 272,000 Token 时使用长上下文价格。缺少速度档位时采用 Standard。不会另计图像、音视频、搜索及其他工具费用。旧版日志可能没有模型、档位、首 Token 时间或用量字段。受损文件、没有匹配开始事件的结束记录和大于 8 MiB 的异常统计记录会在「数据与计价」中显示数量。

### 数据、导出和移除

| 平台 | 默认来源 | 统计索引和偏好 |
|---|---|---|
| Windows | `%USERPROFILE%\.codex` | `%LOCALAPPDATA%\CodexStats` 下的独立 SQLite 索引和 `preferences.json` |
| macOS | `~/.codex` | `~/Library/Application Support/Codex Stats/` 下的 `usage-v1.sqlite` 和 `imports/`，偏好通过 UserDefaults 保存 |

- 启动进程中的 `CODEX_HOME` 优先于默认路径。本地读取普通 JSONL 和 Zstandard 压缩日志，以及可选的会话索引。仅云端存在的会话不会出现。
- 缓存只记录路径、标识符、时间、用量和统计字段。置顶偏好使用来源与会话标识的哈希值。标题保留在内存中，提问摘要仅在打开详情时按需读取。开启隐私模式后会清空摘要，匿名显示标题和项目。
- 会话 CSV 只导出当前筛选结果，普通模式下含标题与目录，隐私模式下使用匿名编号。逐轮 CSV 不含提问正文。CSV 使用 UTF-8 BOM 并转义引号和潜在公式前缀。
- 在两端手动重建时，若确认应用自建索引损坏，会先将索引及相关的 SQLite 辅助文件隔离到带 `.corrupt-` 的备份中。普通刷新和被锁定的数据库不会触发此操作。
- 退出后可删除应用及其专用缓存目录。不要删除 Codex 日志目录。应用不会注册开机自启或常驻服务。

## 维护和构建

所有命令均在本项目根目录执行。两个统计核心独立实现，使用同一套合成日志和预期结果约束关键统计口径。

| 目录 | 职责 |
|---|---|
| `Sources/StatsCore`、`Sources/CLogStream` | macOS 日志读取、SQLite 索引、统计和计价 |
| `Sources/CodexStats` | macOS SwiftUI / AppKit 界面 |
| `Windows/Core` | C# 日志、压缩、SQLite、缓存与计价 |
| `Windows/Desktop` | .NET 10 / Avalonia 图形界面、筛选、可视化和 CSV |
| `Tests/Fixtures/WindowsCodex` | 共用合成样本和逐轮预期值，两端测试临时生成活动和归档目录 |
| `Tests/StatsCoreTests`、`Windows/CoreTests`、`Windows/DesktopTests` | Swift 单元测试、C# 核心测试、离屏渲染与输入测试 |
| `Scripts`、`Windows/Tools` | 构建、离线文档、许可和发行校验 |
| `dist/` | 本地产物，已从 Git 中排除 |

### Windows

可直接用支持 .NET 10 的 Visual Studio 打开 [Windows/CodexStats.slnx](Windows/CodexStats.slnx)，将 CodexStats.Desktop 设为启动项目。开发需要 .NET 10 SDK。首次还原从 NuGet 获取依赖。桌面程序使用 Avalonia 11.3.24，数据层使用 Microsoft.Data.Sqlite 和 ZstdSharp.Port。发布脚本还需要 Python 3.9 或更新版本。最终用户无须安装这些开发工具。

```powershell
dotnet restore Windows/CodexStats.slnx --locked-mode
dotnet build Windows/CodexStats.slnx -c Release --no-restore
dotnet run --project Windows/CoreTests -c Release
dotnet run --project Windows/DesktopTests -c Release
dotnet run --project Windows/Desktop -c Release
```

在 PowerShell 运行 `./Windows/build.ps1` 生成两种架构的发行包，或在其他平台运行下列命令。脚本从独立目录锁定依赖、生成许可、打包并核对应用及原生 DLL 的架构、GUI 子系统、运行时、指南和 CRC。需要更新参考许可时运行 `python3 Windows/Tools/notices.py`。

```bash
python3 Windows/Tools/publish.py
python3 Windows/Tools/publish.py --verify-only
```

解压后可从程序所在目录运行本机自检。退出码 0 表示启动、绘图、临时日志、SQLite、压缩备份、隐私和离线切换通过。自检不会读取个人 Codex 日志。

```powershell
$check = Start-Process -FilePath .\CodexStats.exe -ArgumentList '--self-test' -Wait -PassThru
if ($check.ExitCode -ne 0) { throw "自检失败 $($check.ExitCode)" }
```

如需生成离线 HTML 验收报告和可导入的合成数据，可在解压后的目录运行以下命令。报告与样例目录必须尚不存在。样例包含 1亿、1.23亿 两轮用量，合计 223,456,789 Token、25 秒。自动自检不会读取个人会话。显示缩放与文件选择器等项目需要在 Windows 桌面确认。

```powershell
powershell.exe -NoProfile -File .\Test-Windows.ps1 -Manual -Report .\验收报告.html -SampleDirectory .\示例日志
```

维护时可在项目根目录执行 `pwsh -NoProfile -File Windows/Tools/Test-Windows.Tests.ps1 -PackageDirectory dist` 验证脚本及压缩包。该测试不会启动 Windows 可执行文件。

本次在 Apple 芯片 Mac 上完成逻辑测试、Avalonia 离屏交互、Windows 双架构交叉发布及包结构校验。Windows 真机的显卡、DPI、系统文件选择器和签名策略仍需在目标环境确认。

### macOS

需要 Swift、macOS SDK、make、curl 和 iconutil。首次构建从上游下载并校验 Zstandard 1.5.7，按 macOS 14 的部署目标编译静态库。发布包内含 BSD 许可和离线指南。安装脚本遇到同名应用时会保留已有安装。

```bash
Scripts/test.sh
Scripts/package.sh
Scripts/install.sh
```

发布脚本会在打包前调用应用的 `--self-test`。解压后可单独运行 `"Codex Stats.app/Contents/MacOS/CodexStats" --self-test`，用临时数据检查指南、价格表、渲染、监控、置顶和增量结算。

以下命令在 Debug 构建中使用。`--verify-import` 验证合成的 Windows 备份和来源切换。`--verify-live` 使用独立的临时日志和偏好，验证文件监听、暂停、后台、重试、隐私、导出及「亿」的显示边界。

```bash
swift build
.build/debug/CodexStats --verify-import
.build/debug/CodexStats --verify-live
```

本机存在真实日志时，还可运行 `--verify`、`--exercise` 和 `--previews`。这些命令会读取本机日志并在 `.build/check/` 保存检查结果，截图虽已匿名仍含真实用量。不要分发此目录。以下命令按独立测试索引的文件边界核对逐轮耗时和用量，需要 Python 3 与 zstd。省略环境变量时读取已安装应用的本机索引。

```bash
.build/debug/CodexStats --verify
CODEXSTATS_CHECK_DB="$PWD/.build/check/temp-index/usage-v1.sqlite" python3 Scripts/check-snapshot.py
```

### 文档与源码包

```bash
python3 Scripts/guide.py
python3 Scripts/source.py
(cd dist && shasum -a 256 -c Codex-Stats-1.2-SHA256SUMS.txt)
```

指南已附带，只有更新界面或说明后才需要重新生成。界面示例由 `Windows/DesktopTests` 从合成数据渲染。生成指南后再打包两端，避免帮助内容不一致。`Scripts/source.py` 只收集构建与维护所需文件，排除个人预览、缓存、日志、Git 记录和构建产物。
