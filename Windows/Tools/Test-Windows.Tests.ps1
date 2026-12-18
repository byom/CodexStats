#requires -Version 5.1
# Run from the project root with pwsh -NoProfile -File Windows/Tools/Test-Windows.Tests.ps1 [-PackageDirectory dist]
# No Windows desktop or SDK required. Never run the test fixtures or extracted packages here.
param([string]$PackageDirectory)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3.0
. (Join-Path $PSScriptRoot 'Test-Windows.ps1')

$checks = 0
function Assert-Check([bool]$Condition, [string]$Label) {
    if (!$Condition) { throw "Failed $Label" }
    $script:checks++
}

# A partial PE header and bundle metadata only. The marker intentionally crosses a read boundary.
function Write-TestBinary([string]$Path, [int]$MachineId, [switch]$FrameworkDependent, [switch]$Console) {
    $writer = [IO.BinaryWriter]::new([IO.File]::Create($Path))
    try {
        $writer.Write([uint16]0x5A4D)
        $writer.BaseStream.Position = 0x3C
        $writer.Write([uint32]128)
        $writer.BaseStream.Position = 128
        $writer.Write([uint32]0x4550)
        $writer.Write([uint16]$MachineId)
        $writer.BaseStream.Position = 128 + 24
        $writer.Write([uint16]0x20B)
        $writer.BaseStream.Position += 66
        $writer.Write([uint16](2 + [int]$Console.IsPresent))
        $config = '{"runtimeOptions":{"tfm":"net10.0","includedFrameworks":[{"name":"Microsoft.NETCore.App","version":"10.0.2"}]}}'
        if ($FrameworkDependent) { $config = $config.Replace('includedFrameworks', 'frameworks') }
        $writer.BaseStream.Position = 512
        $writer.Write([Text.Encoding]::UTF8.GetBytes($config))
        $writer.BaseStream.Position = 65512
        $writer.Write([long]66000)
        $writer.Write([Convert]::FromBase64String('ixICuWphIDhye5MCFNegMhP1uebvrjMY7jstziSzaq4='))
        $writer.BaseStream.Position = 66000
        $writer.Write(6); $writer.Write(0); $writer.Write(1); $writer.Write('fixture')
        $writer.BaseStream.Position += 16
        $writer.Write([long]512); $writer.Write([long]$config.Length)
    } finally { $writer.Dispose() }
}

function Get-CodexStatsHostArchitecture { 'x64' }
function Invoke-CodexStatsSmoke([Diagnostics.ProcessStartInfo]$StartInfo) {
    $script:captured = $StartInfo
    if ($scenario -eq 'failure') { return 9 }
    $runtime = [IO.Path]::Combine($StartInfo.EnvironmentVariables['DOTNET_BUNDLE_EXTRACT_BASE_DIR'], 'nested')
    [void][IO.Directory]::CreateDirectory($runtime)
    foreach ($name in 'av_libglesv2.dll','libHarfBuzzSharp.dll','libSkiaSharp.dll','e_sqlite3.dll') {
        $id = if ($scenario -eq 'mixed' -and $name -eq 'e_sqlite3.dll') { 0xAA64 } else { 0x8664 }
        Write-TestBinary ([IO.Path]::Combine($runtime, $name)) $id
    }
    return 0
}

$box = [IO.Directory]::CreateDirectory([IO.Path]::Combine([IO.Path]::GetTempPath(), ('自检 测试 ' + [guid]::NewGuid().ToString('N'))))
try {
    $file = [IO.Path]::Combine($box.FullName, 'CodexStats.exe')
    $originalHome = $env:CODEX_HOME
    $scenario = 'success'
    Write-TestBinary $file 0x8664
    $steps = @(Test-CodexStatsWindows $box.FullName)
    Assert-Check ($steps.Count -eq 6 -and !$steps.Where({ !$_.Passed })) 'isolated smoke success'
    Assert-Check ($captured.Arguments -eq '--self-test' -and !$captured.UseShellExecute) 'only --self-test'
    Assert-Check ($captured.WorkingDirectory -match 'Codex 验收 ' -and ![IO.Directory]::Exists($captured.WorkingDirectory)) 'temporary copy cleaned'
    Assert-Check ($captured.EnvironmentVariables['CODEX_HOME'] -eq [IO.Path]::Combine($captured.WorkingDirectory, '.codex') -and $env:CODEX_HOME -eq $originalHome) 'child-only environment'
    Assert-Check (!$captured.EnvironmentVariables.ContainsKey('OPENAI_API_KEY')) 'no secrets passed'
    $scenario = 'mixed'
    $steps = @(Test-CodexStatsWindows $box.FullName)
    Assert-Check (!$steps[-1].Passed -and $steps[-1].Name -eq '原生依赖') 'wrong native dependency'
    $scenario = 'failure'
    $steps = @(Test-CodexStatsWindows $box.FullName)
    Assert-Check (!$steps[-1].Passed -and $steps[-1].Detail.Contains('退出码 9')) 'exit code'
    $captured = $null
    Write-TestBinary $file 0xAA64
    Assert-Check ((Get-CodexStatsMachine $file -Gui) -eq 'arm64') 'ARM64 PE'
    foreach ($case in 'wrong-arch','console','framework','invalid','absent') {
        if ($case -eq 'console') { Write-TestBinary $file 0x8664 -Console }
        if ($case -eq 'framework') { Write-TestBinary $file 0x8664 -FrameworkDependent }
        if ($case -eq 'invalid') { [IO.File]::WriteAllText($file, 'broken') }
        if ($case -eq 'absent') { [IO.File]::Delete($file) }
        $steps = @(Test-CodexStatsWindows $box.FullName)
        Assert-Check (!$steps[-1].Passed -and $null -eq $captured) "reject $case before launch"
    }
    $report = [IO.Path]::Combine($box.FullName, '报告.html')
    $steps += [pscustomobject]@{ Passed = $true; Name = '<test>'; Detail = '<script>' }
    Write-CodexStatsReport $report $steps
    $html = [IO.File]::ReadAllText($report)
    Assert-Check (!$html.Contains($box.FullName) -and $html.Contains('自动检查未通过') -and $html.Contains('人工验收')) 'private report'
    Assert-Check ($html.Contains('&lt;script&gt;') -and !$html.Contains('<script>')) 'static HTML'
    $blocked = $false
    try { Write-CodexStatsReport $report $steps } catch { $blocked = $true }
    Assert-Check ($blocked -and [IO.File]::ReadAllText($report) -eq $html) 'no overwrite'

    $sample = [IO.Path]::Combine($box.FullName, '示例 日志')
    New-CodexStatsSamples $sample
    $logs = [IO.Path]::Combine($sample, 'sessions')
    Assert-Check ([IO.Directory]::GetFiles($logs).Length -eq 2) 'two sample files'
    foreach ($id in 'unit-sample','live-sample') {
        $data = [IO.File]::ReadAllLines([IO.Path]::Combine($logs, "$id.jsonl")) | ForEach-Object { ConvertFrom-Json $_ }
        $tokens = $data[3].payload.usage
        $count = $tokens.input_tokens + $tokens.output_tokens
        if ($id -eq 'unit-sample') {
            Assert-Check ($count -eq 100000000 -and $data[4].payload.duration_ms -eq 25000) 'completed 1 yi'
        } else {
            Assert-Check ($count -eq 123456789 -and $data.Count -eq 4) 'open 1.23 yi'
        }
    }
    foreach ($path in $sample,([IO.Path]::Combine($box.FullName, '.codex'))) {
        $blocked = $false
        try { New-CodexStatsSamples $path } catch { $blocked = $true }
        Assert-Check $blocked 'no replacement or Codex home'
    }

    if ($PackageDirectory) {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        foreach ($arch in 'x64','arm64') {
            $archives = @(Get-ChildItem -LiteralPath $PackageDirectory -File -Filter "Codex-Stats-*-Windows-$arch.zip")
            Assert-Check ($archives.Count -gt 0) "$arch packages found"
            foreach ($archive in $archives) {
                $zip = [IO.Compression.ZipFile]::OpenRead($archive.FullName)
                try {
                    $entry = $zip.GetEntry($archive.BaseName + '/CodexStats.exe')
                    [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $file, $true)
                } finally { $zip.Dispose() }
                Assert-Check ((Get-CodexStatsMachine $file -Gui) -eq $arch) "$arch GUI"
                $runtime = Get-CodexStatsRuntime $file
                Assert-Check ($runtime -match '^10\.') "$arch .NET"
                Write-Host "$($archive.Name) · $arch · .NET $runtime"
            }
        }
    }
    Write-Host "$checks checks passed. No Windows executable was launched."
} finally { $box.Delete($true) }
