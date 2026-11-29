#Requires -Version 5.1
<#
    Static analysis of ExchangeCertTool.ps1 with PSScriptAnalyzer and ..\PSScriptAnalyzerSettings.psd1.
    Exit code 0 = no Error/Warning findings. Installs PSScriptAnalyzer for the current user if it is missing.

        powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\Invoke-Lint.ps1
#>
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
if (-not (Get-Module -ListAvailable PSScriptAnalyzer)) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    Write-Host 'Installing PSScriptAnalyzer for the current user...'
    Install-Module PSScriptAnalyzer -Scope CurrentUser -Force -AllowClobber
}
Import-Module PSScriptAnalyzer
Write-Host "PSScriptAnalyzer $((Get-Module PSScriptAnalyzer).Version)"
$findings = @(Invoke-ScriptAnalyzer -Path (Join-Path $root 'ExchangeCertTool.ps1') -Settings (Join-Path $root 'PSScriptAnalyzerSettings.psd1'))
foreach ($f in $findings) {
    $msg = '{0}:{1}: [{2}] {3}: {4}' -f $f.ScriptName, $f.Line, $f.Severity, $f.RuleName, $f.Message
    Write-Host $msg -ForegroundColor $(if ("$($f.Severity)" -eq 'Error') { 'Red' } else { 'Yellow' })
    if ($env:GITHUB_ACTIONS) { Write-Host "::$(if ("$($f.Severity)" -eq 'Error') { 'error' } else { 'warning' }) file=ExchangeCertTool.ps1,line=$($f.Line),title=$($f.RuleName)::$($f.Message -replace '\r?\n', ' ')" }
}
if ($findings.Count) { Write-Host "`n$($findings.Count) finding(s)." -ForegroundColor Red; exit 1 }
Write-Host 'No findings.' -ForegroundColor Green
exit 0
