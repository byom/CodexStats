# Build both Windows packages with Python 3.9+ and the .NET 10 SDK.
# -VerifyOnly checks the existing archives without running dotnet.
[CmdletBinding()]
param([switch]$VerifyOnly)

$ErrorActionPreference = 'Stop'
$scriptPath = Join-Path $PSScriptRoot 'Tools/publish.py'
$arguments = @($scriptPath)
if ($VerifyOnly) { $arguments += '--verify-only' }

if (Get-Command py -CommandType Application -ErrorAction SilentlyContinue) {
    & py -3 @arguments
} elseif (Get-Command python3 -CommandType Application -ErrorAction SilentlyContinue) {
    & python3 @arguments
} elseif (Get-Command python -CommandType Application -ErrorAction SilentlyContinue) {
    & python @arguments
} else {
    throw 'Install Python 3.9 or later and add it to PATH.'
}
exit $LASTEXITCODE
