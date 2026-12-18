#requires -Version 5.1
<#
.SYNOPSIS
    在已解压的 Codex Stats 目录中运行离线自检。仅运行 --self-test，所有日志均为合成样本。
.EXAMPLE
    powershell.exe -NoProfile -File .\Test-Windows.ps1 -Manual -Report .\验收报告.html -SampleDirectory .\示例日志
#>
[CmdletBinding()]
param([switch]$Manual, [string]$Report, [string]$SampleDirectory)

function Get-CodexStatsHostArchitecture {
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT -or ![Environment]::Is64BitOperatingSystem) { return }
    # A 32-bit or emulated shell may report the process architecture instead of the OS.
    $arch = [Microsoft.Win32.Registry]::GetValue(
        'HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Control\Session Manager\Environment', 'PROCESSOR_ARCHITECTURE', '')
    if (!$arch) { $arch = $env:PROCESSOR_ARCHITEW6432 }
    if (!$arch) { $arch = $env:PROCESSOR_ARCHITECTURE }
    if ($arch -eq 'AMD64') { return 'x64' }
    if ($arch -eq 'ARM64') { return 'arm64' }
}

function Get-CodexStatsMachine([string]$Path, [switch]$Gui) {
    $reader = [IO.BinaryReader]::new([IO.File]::OpenRead($Path))
    try {
        if ($reader.ReadUInt16() -ne 0x5A4D) { throw 'DOS header' }
        $reader.BaseStream.Position = 0x3C
        $offset = $reader.ReadUInt32()
        $reader.BaseStream.Position = $offset
        if ($reader.ReadUInt32() -ne 0x4550) { throw 'PE header' }
        $machine = $reader.ReadUInt16()
        $reader.BaseStream.Position = $offset + 24
        if ($reader.ReadUInt16() -ne 0x20B) { throw 'PE32+' }
        if ($Gui) {
            $reader.BaseStream.Position = $offset + 24 + 68
            if ($reader.ReadUInt16() -ne 2) { throw 'GUI subsystem' }
        }
        if ($machine -eq 0x8664) { return 'x64' }
        if ($machine -eq 0xAA64) { return 'arm64' }
        throw 'Machine'
    } finally { $reader.Dispose() }
}

function Get-CodexStatsRuntime([string]$Path) {
    # Same .NET 6.0 bundle format as publish.py. Read runtimeconfig from the
    # manifest. A successful launch alone could have used an installed .NET.
    $reader = [IO.BinaryReader]::new([IO.File]::OpenRead($Path))
    try {
        $encoding = [Text.Encoding]::GetEncoding(28591)
        $marker = $encoding.GetString([Convert]::FromBase64String('ixICuWphIDhye5MCFNegMhP1uebvrjMY7jstziSzaq4='))
        $stream = $reader.BaseStream
        while ($true) {
            $start = $stream.Position
            $block = $encoding.GetString($reader.ReadBytes(65536))
            $index = $block.IndexOf($marker, [StringComparison]::Ordinal)
            if ($index -ge 0) { break }
            if ($stream.Position -ge $stream.Length) { throw 'Bundle marker' }
            $stream.Position -= $marker.Length - 1
        }
        $stream.Position = $start + $index - 8
        $header = $reader.ReadInt64()
        $stream.Position = $header
        if ($reader.ReadUInt32() -ne 6 -or $reader.ReadUInt32() -ne 0) { throw 'Bundle format' }
        [void]$reader.ReadInt32()  # file count
        [void]$reader.ReadString() # bundle id
        $stream.Position += 16     # deps.json location
        $offset = $reader.ReadInt64()
        $size = $reader.ReadInt64()
        if ($offset -lt 0 -or $size -lt 1 -or $size -gt 65536 -or $offset + $size -gt $header) { throw 'runtimeconfig' }
        $stream.Position = $offset
        $options = (ConvertFrom-Json -InputObject ([Text.Encoding]::UTF8.GetString($reader.ReadBytes($size)))).runtimeOptions
        if ($options.tfm -eq 'net10.0') {
            foreach ($framework in $options.includedFrameworks) {
                if ($framework.name -eq 'Microsoft.NETCore.App' -and $framework.version -match '^10\.\d+\.\d+$') {
                    return $framework.version
                }
            }
        }
        throw 'Self-contained runtime'
    } finally { $reader.Dispose() }
}

function New-CodexStatsStartInfo([string]$Folder) {
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.UseShellExecute = $false
    $info.FileName = [IO.Path]::Combine($Folder, 'CodexStats.exe')
    $info.WorkingDirectory = $Folder
    $info.Arguments = '--self-test'
    # Child-only settings. Do not inherit the user's Codex root, runtime hooks or API keys.
    $vars = $info.EnvironmentVariables
    $vars.Clear()
    foreach ($name in 'SystemRoot','windir','SystemDrive','PROCESSOR_ARCHITECTURE','NUMBER_OF_PROCESSORS') {
        $value = [Environment]::GetEnvironmentVariable($name)
        if ($value) { $vars[$name] = $value }
    }
    $vars['PATH'] = "$env:SystemRoot\System32;$env:SystemRoot"
    foreach ($name in 'TEMP','TMP','USERPROFILE','APPDATA','LOCALAPPDATA') { $vars[$name] = $Folder }
    $vars['CODEX_HOME'] = [IO.Path]::Combine($Folder, '.codex')
    $vars['DOTNET_BUNDLE_EXTRACT_BASE_DIR'] = [IO.Path]::Combine($Folder, 'runtime')
    foreach ($name in 'DOTNET_ROOT','DOTNET_ROOT_X64','DOTNET_ROOT_ARM64') {
        $vars[$name] = [IO.Path]::Combine($Folder, 'empty')
    }
    $vars['DOTNET_MULTILEVEL_LOOKUP'] = '0'
    return $info
}

function Invoke-CodexStatsSmoke([Diagnostics.ProcessStartInfo]$StartInfo) {
    $child = [Diagnostics.Process]::Start($StartInfo)
    try {
        if (!$child.WaitForExit(120000)) {
            $child.Kill()
            [void]$child.WaitForExit(10000)
            throw 'Timeout'
        }
        return $child.ExitCode
    } finally { $child.Dispose() }
}

function Test-CodexStatsWindows([string]$Folder) {
    $work = $null
    function New-Step([bool]$Passed, [string]$Name, [string]$Detail) {
        [pscustomobject]@{ Passed = $Passed; Name = $Name; Detail = $Detail }
    }
    try {
        $step = 'Windows 环境'
        $help = '请在 64 位 Windows 10 或 11 桌面上运行。'
        $arch = Get-CodexStatsHostArchitecture
        if (!$arch) { throw 'Platform' }
        New-Step $true $step "本机架构 $arch"

        $step = '独立测试目录'
        $help = '请完整解压，在同级目录保留 CodexStats.exe，并确认临时目录可写。'
        $temp = [IO.Path]::Combine([IO.Path]::GetTempPath(), ('Codex 验收 ' + [guid]::NewGuid().ToString('N')))
        if ([IO.Directory]::Exists($temp)) { throw 'Already exists' }
        $work = [IO.Directory]::CreateDirectory($temp)
        $info = New-CodexStatsStartInfo $work.FullName
        [IO.File]::Copy([IO.Path]::Combine($Folder, 'CodexStats.exe'), $info.FileName)
        New-Step $true $step '仅复制程序至含中文和空格的临时目录。'

        $step = '程序架构'
        $help = "请重新解压适用于 $arch 的 Windows 包。"
        $machine = Get-CodexStatsMachine $info.FileName -Gui
        if ($machine -ne $arch) { throw 'Architecture' }
        $version = [Diagnostics.FileVersionInfo]::GetVersionInfo($info.FileName).FileVersion
        if ($version -notmatch '^\d+(\.\d+){1,3}$') { $version = '' }
        New-Step $true $step "Codex Stats $version · $arch · Windows GUI"

        $step = '内置运行时'
        $help = '找不到自包含的 .NET 10 运行时声明，请核对发行包。'
        $runtime = Get-CodexStatsRuntime $info.FileName
        New-Step $true $step "Microsoft.NETCore.App $runtime · 单文件自包含"

        $step = '图形界面与合成日志'
        $help = '无法启动或等待超时，请检查系统策略、图形环境和临时目录权限。'
        $code = Invoke-CodexStatsSmoke $info
        if ($code -ne 0) {
            $help = "程序自检退出码 $code。请核对版本、显示环境及系统安全提示。"
            throw 'Smoke check'
        }
        New-Step $true $step '通过 --self-test，涵盖 CODEX_HOME、索引、压缩、隐私、监控、亿级用量显示与 CSV 精确值。'

        $step = '原生依赖'
        $help = '运行时未释放全部同架构依赖，请核对发行包及临时目录权限。'
        $runtimeDir = $info.EnvironmentVariables['DOTNET_BUNDLE_EXTRACT_BASE_DIR']
        foreach ($dll in 'av_libglesv2.dll','libHarfBuzzSharp.dll','libSkiaSharp.dll','e_sqlite3.dll') {
            $files = [IO.Directory]::GetFiles($runtimeDir, $dll, [IO.SearchOption]::AllDirectories)
            if ($files.Length -ne 1 -or (Get-CodexStatsMachine $files[0]) -ne $arch) { throw 'Native DLL' }
        }
        New-Step $true $step "绘图、字体与 SQLite 共 4 个动态库均为 $arch。"
    } catch {
        # Never include raw exception text, paths, environment variables or machine identifiers in the report.
        New-Step $false $step $help
    } finally {
        if ($work) {
            try { $work.Delete($true) }
            catch { New-Step $false '清理临时目录' '请在程序退出后检查临时目录中本次生成的「Codex 验收」文件夹。' }
        }
    }
}

function New-CodexStatsSamples([string]$Path) {
    $target = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path).TrimEnd([char[]]'\/')
    $parent = [IO.Path]::GetDirectoryName($target)
    if ($target.StartsWith('\\') -or !$parent -or ![IO.Directory]::Exists($parent) -or
        [IO.Directory]::Exists($target) -or [IO.File]::Exists($target) -or
        $target -match '(^|[\\/])(\.codex|sessions|archived_sessions)([\\/]|$)') { throw 'New local folder required' }
    $staging = [IO.Path]::Combine($parent, 'CodexStats-' + [guid]::NewGuid().ToString('N'))
    if ([IO.Directory]::Exists($staging)) { throw 'Already exists' }
    $now = [DateTime]::UtcNow
    function New-LogLine([int]$Seconds, [string]$Type, [hashtable]$Payload) {
        $ts = $now.AddSeconds($Seconds).ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [Globalization.CultureInfo]::InvariantCulture)
        [ordered]@{timestamp = $ts; type = $Type; payload = $Payload} | ConvertTo-Json -Depth 5 -Compress
    }
    $utf8 = [Text.UTF8Encoding]::new($false)
    try {
        $sessions = [IO.Directory]::CreateDirectory([IO.Path]::Combine($staging, 'sessions'))
        $index = foreach ($id in 'unit-sample','live-sample') {
            $live = $id -eq 'live-sample'
            $seconds = if ($live) { -5 } else { -60 }
            $title = if ($live) { '演示 · 实时监控' } else { '演示 · 单位核对' }
            $usage = if ($live) {
                @{input_tokens=110000000; cached_input_tokens=99000000; cache_write_input_tokens=1000000; output_tokens=13456789}
            } else {
                @{input_tokens=90000000; cached_input_tokens=45000000; cache_write_input_tokens=5000000; output_tokens=10000000}
            }
            $lines = @(
                New-LogLine $seconds 'session_meta' @{id=$id; cwd='C:\合成 示例\用量核对'}
                New-LogLine $seconds 'event_msg' @{type='task_started'; turn_id=$id}
                New-LogLine $seconds 'turn_context' @{turn_id=$id; model='gpt-5.4-mini'}
                New-LogLine ($seconds+4) 'token_usage_record' @{turn_id=$id; usage=$usage}
                if (!$live) { New-LogLine -35 'event_msg' @{type='task_complete'; turn_id=$id; duration_ms=25000} }
            )
            [IO.File]::WriteAllLines([IO.Path]::Combine($sessions.FullName, "$id.jsonl"), [string[]]$lines, $utf8)
            @{id=$id; thread_name=$title} | ConvertTo-Json -Compress
        }
        [IO.File]::WriteAllLines([IO.Path]::Combine($staging, 'session_index.jsonl'), [string[]]$index, $utf8)
        [IO.Directory]::Move($staging, $target) # Atomic, refuses to replace an existing folder.
    } finally {
        if ([IO.Directory]::Exists($staging)) { [IO.Directory]::Delete($staging, $true) }
    }
}

function Get-CodexStatsChecklist {
    '在干净的测试账户中解压匹配架构的包，确认未安装 .NET 10 时也能双击启动。'
    '使用合成日志核对默认 .codex 目录与 CODEX_HOME，切换来源并重启，确认置顶和偏好按来源保留。'
    '用 Ctrl + O 选择含中文与空格的备份，切回本机，核对文件选择器、取消操作和来源。'
    '在实时监控中追加事件，检查前台约 5 秒更新、后台暂停、已结束轮次耗时与累计用时。'
    '在会话记录中开启隐私模式，用 Ctrl + E 导出 CSV。检查标题、路径已隐藏，满 1 亿的 Token 以亿显示，CSV 保留原整数。'
    '切换 100%、150%、200% 缩放及不同显示器，检查文字、滚动、悬停和图表点击位置。'
}

function Write-CodexStatsReport([string]$Path, [object[]]$Steps) {
    $file = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    if ([IO.Path]::GetExtension($file) -ne '.html' -or $file.StartsWith('\\') -or
        [IO.Path]::GetFileName($file).Contains(':')) { throw 'Local HTML path required' }
    $ok = @($Steps | Where-Object { !$_.Passed }).Count -eq 0
    $outcome = if ($ok) { '自动检查通过' } else { '自动检查未通过' }
    $rows = foreach ($item in $Steps) {
        $tag = if ($item.Passed) { '<b>通过</b>' } else { '<b class="fail">失败</b>' }
        $title = [Net.WebUtility]::HtmlEncode($item.Name)
        $detail = [Net.WebUtility]::HtmlEncode($item.Detail)
        "<li>$tag<strong>$title</strong><div>$detail</div></li>"
    }
    $manualSteps = foreach ($line in Get-CodexStatsChecklist) { "<li><label><input type='checkbox'> $line</label></li>" }
    $html = @"
<!doctype html><html lang="zh-CN"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
<title>Codex Stats · Windows 验收</title>
<style>
*{box-sizing:border-box}body{max-width:810px;margin:4vh auto;padding:20px;color:#182942;background:#f3f6fa;font:15px/1.6 system-ui,"Microsoft YaHei",sans-serif}
small{font-weight:700;color:#2656bb;letter-spacing:.08em}h1{margin:.3em 0}h2{margin:1.5em 0 0}
ul{list-style:none;padding:6px 20px;background:white;border-radius:16px;border:1px solid #dce3ed}li{padding:14px 0;break-inside:avoid}li+li{border-top:1px solid #e2e9f2}
div,p{color:#52677f}b{float:right;border-radius:12px;padding:2px 10px;color:#096449;background:#dbf8eb;font-size:13px}b.fail{color:#9f3022;background:#ffe9e2}
section{display:grid;grid-template-columns:repeat(auto-fit,minmax(145px,1fr));gap:12px}section div{color:#284678;background:#e5edfd;padding:12px 16px;border-radius:12px}section strong{display:block;font-size:22px;line-height:1.3}
input{accent-color:#2656bb}label{cursor:pointer}@media print{body{background:white;margin:0;padding:0;font-size:12px}h2,section{break-after:avoid}li{padding:6px 0}}
</style><main><small>CODEX STATS · WINDOWS</small><h1>$outcome</h1>
<p>检查遇到失败会提前停止。报告不包含个人日志、路径或设备标识。</p>
<ul>$($rows -join '')</ul><h2>人工验收</h2>
<p>下列项目需单独核对，不计入自动检查。勾选后可打印留存，页面不会自动保存。</p>
<p>自检时加上 <code>-SampleDirectory .\示例日志</code> 可新建演示目录。使用 Ctrl + O 选中该目录，按全部时间查看，核对以下预期值。</p>
<section><div>已完成 · Token<strong>1 亿</strong></div><div>未结束 · Token<strong>1.23 亿</strong></div><div>总 Token<strong>2.23 亿</strong></div><div>累计执行<strong>25 秒</strong></div></section>
<p>会话 CSV 的总 Token 列应包含 100000000 和 123456789。第二个会话最近活动超过 15 分钟后停止计时，在补齐结束记录前不计入累计执行。</p>
<ul>$($manualSteps -join '')</ul></main></html>
"@
    $bytes = [Text.Encoding]::UTF8.GetBytes($html)
    $stream = [IO.File]::Open($file, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try { $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
}

# Allow the offline tests to load functions without launching a process.
if ($MyInvocation.InvocationName -eq '.') { return }
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$results = @(Test-CodexStatsWindows $PSScriptRoot)
if ($SampleDirectory -and !$results.Where({ !$_.Passed })) {
    try {
        New-CodexStatsSamples $SampleDirectory
        $results += [pscustomobject]@{ Passed = $true; Name = '合成示例'; Detail = '用 Ctrl + O 打开示例目录，核对 1 亿、1.23 亿与累计 25 秒。' }
    } catch {
        $results += [pscustomobject]@{ Passed = $false; Name = '合成示例'; Detail = '请在日志目录之外指定尚不存在的本机子目录。' }
    }
}
$failed = $false
foreach ($row in $results) {
    $status = if ($row.Passed) { '通过' } else { $failed = $true; '失败' }
    Write-Host "[$status] $($row.Name) · $($row.Detail)"
}
if ($Manual) {
    Write-Host '人工验收（需独立核对，不计入自动检查）'
    foreach ($line in Get-CodexStatsChecklist) { Write-Host "[ ] $line" }
}
if ($Report) {
    try { Write-CodexStatsReport $Report $results; Write-Host '已另存匿名 HTML 验收报告。' }
    catch { Write-Host '报告写入失败，请指定本机可写目录中尚不存在的 .html 文件。'; exit 2 }
}
if ($failed) { exit 1 }
exit 0
