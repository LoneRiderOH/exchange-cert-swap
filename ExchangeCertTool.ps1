<#
.SYNOPSIS
    Exchange Certificate Swap Tool - guided WPF GUI to replace the IIS/SMTP certificate on
    Exchange 2016/2019/SE mailbox servers, from a PFX file, a CSR or a free ACME certificate.

.DESCRIPTION
    WHERE TO RUN: on any Exchange mailbox server (or a machine with the Exchange Management Tools), in an elevated
    Windows PowerShell 5.1 window or the Exchange Management Shell:

        powershell.exe -STA -ExecutionPolicy Bypass -File .\ExchangeCertTool.ps1

    Workflow (one tab per step):
      1. Servers & inventory  - read-only: lists mailbox servers and every Exchange certificate, marks the
                                Auth and internal transport certificates. Buttons: renew/copy the Auth
                                certificate (staged 49 h rotation) and upload it to Entra ID (hybrid).
      1b. Free certificate    - optional: requests a certificate from Let's Encrypt, ZeroSSL, Google
                                Trust Services, SSL.com or Actalis with the Posh-ACME module (HTTP-01,
                                DNS-01 manual, Cloudflare or a DNS plugin) and loads the PFX into tab 2.
                                Also creates and tests the scheduled renewal task.
      2. New certificate      - read-only: opens the PFX, checks key/expiry/EKU/chain, checks that every
                                Exchange URL host name is covered, reports connectors that pin the old
                                certificate, and runs the mail flow checks (hybrid name, MX, DANE).
                                Alternatives: last ACME certificate, an installed certificate, or a CSR.
      3. Import & enable      - Step A imports the same PFX on every selected server. Step B enables it
                                for IIS + SMTP (optionally POP/IMAP) and keeps the internal transport
                                certificate unless asked. Step C updates connectors and the hybrid
                                configuration. Step D (hybrid) checks the Exchange Online connectors.
                                Also: rollback from snapshot, Edge Transport and HAProxy packages.
      4. Verify               - checks Exchange's view and the certificate actually served on HTTPS 443,
                                SMTP 25 STARTTLS, POP/IMAP and extra endpoints. Rolling restart.
      5. Remove old           - optional; refuses to remove certificates still in use (Auth, internal
                                transport, IIS, connectors, hybrid configuration, or unverified server).
      6. Admin tools          - certificate expiry report (and -Report task), Fix Exchange URLs, TLS and
                                Extended Protection checks, Health Checker, Kerberos ASA, DANE (TLSA via
                                Cloudflare), MTA-STS/TLS-RPT, hybrid Graph API readiness, free/busy test,
                                and self-update from GitHub releases.
      7. Cloud mailboxes      - finds Exchange Online mailboxes without an on-premises remote mailbox and,
                                one user at a time, gives them one with the cloud ExchangeGuid: a new AD
                                user (New-RemoteMailbox), an existing AD user that isn't synchronized
                                (Enable-RemoteMailbox, soft or hard match) or a synchronized user that
                                was never mail-enabled. Entra Connect Sync or Entra Cloud Sync; syncs
                                (delta cycle / provision on demand) and verifies the link.
      8. Maintenance          - patch cycle for THIS server in a DAG: pre-flight check, enter maintenance mode
                                (drain, redirect, move databases, ServerWideOffline), .NET 4.8.1 / VC++ 2012 / 2013
                                prerequisites, OS tuning (power plan, KeepAliveTime, page file), status, exit
                                maintenance mode and optional rebalance. Never reboots on its own (it asks).

    "Dry run" is ON by default: every command is written to the log and nothing is changed.
    Every action is logged to .\logs\CertSwap_<timestamp>.log (CertRenew_<timestamp>.log for -Renew).
    Secrets (PFX passwords, API tokens, task passwords) are never logged.

    Without the GUI, -Renew renews a free ACME certificate unattended, and -Report e-mails a certificate
    expiry report; both are meant for scheduled tasks. -Maintenance runs one step of tab 8 in the console.

.PARAMETER LogDirectory
    Folder for log files. Default: <script folder>\logs

.PARAMETER LoadOnly
    Define functions and build the window without connecting to Exchange or showing it.
    For testing:  . .\ExchangeCertTool.ps1 -LoadOnly

.PARAMETER Renew
    Unattended renewal (scheduled task): when the current IIS certificate has fewer than -RenewDays left,
    requests a new ACME certificate with the settings saved by the last successful request in the GUI
    (same Windows user), validates it and runs Step A, B, C and Verify. Stops before changing Exchange if
    a name or a mail flow check fails. Dry run unless -Live is given.

.PARAMETER Live
    With -Renew or -Maintenance: make the changes (without it, both only log what they would do).

.PARAMETER RemoveOld
    With -Renew: remove the previous IIS certificate after every server passed verification.

.PARAMETER RenewDays
    With -Renew: renew when the current certificate has fewer days left than this. Default 30.

.PARAMETER ForceRenew
    With -Renew: request a new certificate now, regardless of the days left. Never reuses the
    certificate that is already on IIS.

.PARAMETER NotifyTo
    With -Renew or -Report: e-mail address(es) that receive the run's log when a renewal ran, failed or was a dry run.
    Several addresses can be given as a list or as one comma-separated string.

.PARAMETER NotifyFrom
    With -Renew or -Report: sender address. Default: ExchangeCertTool@<default accepted domain>.

.PARAMETER SmtpServer
    With -Renew or -Report: SMTP server for the e-mail. Default: localhost (the Exchange server itself).

.PARAMETER Report
    Read-only certificate expiry report without the GUI (scheduled task): Exchange certificates, the Auth
    certificate, connector pins and what each server and extra endpoint serves. E-mailed with -NotifyTo.
    Exit code 0 = all OK, 1 = something expires soon or is wrong, 2 = the report failed.

.PARAMETER WarnDays
    With -Report: warn when fewer days are left. Default 30 (the Auth certificate: 60).

.PARAMETER ReportEndpoints
    With -Report: extra endpoints (host or host:port, default port 443), e.g. a load balancer or Edge:25.

.PARAMETER ReportOnlyProblems
    With -Report: send no e-mail when everything is OK.

.PARAMETER Maintenance
    Runs one step of the patch cycle for THIS server (tab 8) in the console, then exits:
      PreFlight  read-only: every database copy Healthy or Mounted with queues <= -MaxQueueLength, cluster nodes Up;
                 reports build, .NET, VC++ 2012/2013 x64, page file, power plan, KeepAliveTime, pending reboot,
                 OS edition (WARN on Evaluation) and NIC power saving
      Enter      HubTransport Draining, restart MSExchangeTransport, Redirect-Message to the partner, save the
                 activation policy to <logs>\Maintenance_<server>.json, Suspend-ClusterNode, move the databases and
                 block activation, wait until none is mounted here, ServerWideOffline Inactive, verify
      Prereqs    maintenance mode only: .NET 4.8.1, VC++ 2012 x64 (11.0.61030), VC++ 2013 x64 (12.0.40664) from
                 -DotNetInstaller / -Vc2012Installer / -Vc2013Installer, only when older; Microsoft-signed files only
      Tuning     maintenance mode only: High performance power plan, KeepAliveTime 1800000, page file
      Status     read-only: maintenance state, components, queues, services, DAG health and settings
      Exit       starts stopped automatic Exchange services (asks), ServerWideOffline Active, Resume-ClusterNode,
                 restores the activation policy, HubTransport Active, restart MSExchangeTransport, waits until the
                 copies are healthy; -Rebalance redistributes the DAG's databases
    Dry run unless -Live is given. Every change asks first (y/N). Exit code 0 = OK, 1 = FAIL items, 2 = error.

.PARAMETER PartnerServer
    With -Maintenance: the Redirect-Message target. Default: the other member of this server's DAG.

.PARAMETER DagName
    With -Maintenance: the DAG. Default: this server's DAG (Get-MailboxServer).

.PARAMETER MaxQueueLength
    With -Maintenance: highest CopyQueueLength / ReplayQueueLength counted as healthy. Default 0.

.PARAMETER TimeoutMinutes
    With -Maintenance Enter / Exit: how long to wait for the databases to move and the copies to get healthy. Default 15.

.PARAMETER DotNetInstaller
    With -Maintenance Prereqs: ndp481-x86-x64-allos-enu.exe (offline) or NDP481-Web.exe.

.PARAMETER Vc2012Installer
    With -Maintenance Prereqs: vcredist_x64.exe of VC++ 2012 Update 4 (not downloaded by the tool):
    https://download.microsoft.com/download/1/6/B/16B06F60-3B20-4FF2-B699-5E9B7962F9AE/VSU_4/vcredist_x64.exe

.PARAMETER Vc2013Installer
    With -Maintenance Prereqs: vcredist_x64.exe of VC++ 2013 (not downloaded by the tool): https://aka.ms/highdpimfc2013x64enu
    Windows Update never updates VC++ 2012/2013, and VC++ 2015-2022 (VC_redist.x64.exe, v14) does not satisfy Exchange.

.PARAMETER PageFileMB
    With -Maintenance Tuning, on servers with less than 32 GB RAM: a fixed page file size in MB (e.g. 16384 on 8 GB).
    Default 0 = system-managed. With 32 GB or more the tool always sets a fixed 25 % of RAM.

.PARAMETER Rebalance
    With -Maintenance Exit: run RedistributeActiveDatabases.ps1 -BalanceDbsByActivationPreference afterwards.

.EXAMPLE
    powershell.exe -STA -ExecutionPolicy Bypass -File .\ExchangeCertTool.ps1

    Starts the GUI in dry run.

.EXAMPLE
    powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File .\ExchangeCertTool.ps1 -Renew

    Dry run of the unattended renewal: logs what it would do and changes nothing.

.EXAMPLE
    powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File .\ExchangeCertTool.ps1 -Renew -Live -RemoveOld -NotifyTo admin@contoso.com

    What the scheduled renewal task runs (tab 1b creates it).

.EXAMPLE
    .\ExchangeCertTool.ps1 -Maintenance PreFlight
    .\ExchangeCertTool.ps1 -Maintenance Enter -Live
    .\ExchangeCertTool.ps1 -Maintenance Prereqs -Live -DotNetInstaller D:\ndp481-x86-x64-allos-enu.exe -Vc2012Installer D:\vc2012\vcredist_x64.exe -Vc2013Installer D:\vc2013\vcredist_x64.exe
    .\ExchangeCertTool.ps1 -Maintenance Tuning -Live
      (reboot, Windows Update, reboot)
    .\ExchangeCertTool.ps1 -Maintenance Status
    .\ExchangeCertTool.ps1 -Maintenance Exit -Live -Rebalance

    A full patch cycle in an elevated Exchange Management Shell on the server being patched.

.EXAMPLE
    powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File .\ExchangeCertTool.ps1 -Report -ReportEndpoints lb.contoso.com -ReportOnlyProblems -NotifyTo admin@contoso.com

    What the daily certificate report task runs (tab 6 creates it).

.LINK
    https://github.com/LoneRiderOH/exchange-cert-swap
#>
#Requires -Version 5.1
[CmdletBinding()]
param(
    [string]$LogDirectory,
    [switch]$LoadOnly,
    [switch]$Renew,
    [switch]$Live,
    [switch]$RemoveOld,
    [int]$RenewDays = 30,
    [switch]$ForceRenew,
    [string[]]$NotifyTo,
    [string]$NotifyFrom,
    [string]$SmtpServer = 'localhost',
    [switch]$Report,
    [int]$WarnDays = 30,
    [string[]]$ReportEndpoints,
    [switch]$ReportOnlyProblems,
    [ValidateSet('PreFlight', 'Enter', 'Prereqs', 'Tuning', 'Status', 'Exit')][string]$Maintenance,
    [string]$PartnerServer,
    [string]$DagName,
    [int]$MaxQueueLength = 0,
    [int]$TimeoutMinutes = 15,
    [string]$DotNetInstaller,
    [string]$Vc2012Installer,
    [string]$Vc2013Installer,
    [int]$PageFileMB = 0,
    [switch]$Rebalance
)

$ErrorActionPreference = 'Stop'
if (-not $LogDirectory) { $LogDirectory = Join-Path $PSScriptRoot 'logs' }
$script:ToolPath = $PSCommandPath   # the scheduled renewal task runs this file
$script:ToolVersion = '1.4.0'       # must match the GitHub release tag (vX.Y.Z); the updater checks it
$script:UpdateRepo = 'LoneRiderOH/exchange-cert-swap'

if ($PSVersionTable.PSEdition -eq 'Core') {
    throw 'Run this tool in Windows PowerShell 5.1 (powershell.exe), not PowerShell 7 - the Exchange cmdlets and WPF host require it.'
}

# WPF needs an STA thread. powershell.exe 5.1 is STA by default; relaunch if not.
if (-not $LoadOnly -and -not $Maintenance -and [Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    if ($Renew) { throw 'Run -Renew in an STA host: powershell.exe -STA -File .\ExchangeCertTool.ps1 -Renew ...' }
    $argList = @('-NoProfile', '-STA', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"", '-LogDirectory', "`"$LogDirectory`"")
    Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList $argList
    return
}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Data

# ---------------------------------------------------------------------------------------------
# State and logging
# ---------------------------------------------------------------------------------------------
$script:State = @{
    Servers      = @{}      # name -> @{ Fqdn; Version; InternalTransportThumb }
    Inventory    = @()
    AuthThumb    = $null
    AuthConfigRead = $false # Get-AuthConfig answered in the last inventory (Invoke-AuthCertificate needs it)
    AuthNextThumb  = $null  # staged ("next") Auth certificate and the date Exchange makes it current
    AuthNextDate   = $null
    PfxPath      = $null
    PfxPassword  = $null    # SecureString
    NewCert      = $null    # X509Certificate2 (leaf)
    NewThumb     = $null
    NewNames     = @()
    Validated    = $false
    MissingHosts = @()
    Verified     = @{}      # server -> $true when Exchange + HTTPS checks passed
    StagingThumbs = @()     # certificates issued by a staging ACME server in this session
    AuthOtherThumbs = @()   # previous / next Auth certificate (Get-AuthConfig)
    BlockingIssues = @()    # validation findings that would break mail flow (stop -Renew)
}
$script:ui = $null
$script:Window = $null
$script:Unattended = $false   # -Renew: no dialogs, confirmations are automatic
$script:ConsoleMode = $false  # -Maintenance: no window, confirmations are asked on the console (y/N)
$script:ConsoleLive = $false  # -Maintenance -Live
$script:ErrorCount = 0        # ERROR lines written so far (-Renew stops on new errors)

if (-not (Test-Path -LiteralPath $LogDirectory)) { New-Item -ItemType Directory -Path $LogDirectory -Force | Out-Null }
$script:LogFile = Join-Path $LogDirectory ('{0}_{1:yyyyMMdd_HHmmss}.log' -f $(if ($Renew) { 'CertRenew' } elseif ($Report) { 'CertReport' } elseif ($Maintenance) { "Maintenance_$env:COMPUTERNAME" } else { 'CertSwap' }), (Get-Date))

function Update-Ui {
    if ($script:Window) {
        $script:Window.Dispatcher.Invoke([Action] {}, [Windows.Threading.DispatcherPriority]::Background)
    }
}

function Write-Log {
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Message,
        [ValidateSet('INFO', 'WARN', 'ERROR', 'OK', 'CMD')][string]$Level = 'INFO'
    )
    $line = '{0:yyyy-MM-dd HH:mm:ss} [{1,-5}] {2}' -f (Get-Date), $Level, $Message
    Add-Content -LiteralPath $script:LogFile -Value $line -Encoding UTF8
    if ($Level -eq 'ERROR') { $script:ErrorCount++ }
    if ($script:ui -and $script:ui.LogBox -and -not $script:Unattended) {
        $script:ui.LogBox.AppendText($line + "`r`n")
        $script:ui.LogBox.ScrollToEnd()
        Update-Ui
    }
    else {
        $color = switch ($Level) { 'WARN' { 'Yellow' } 'ERROR' { 'Red' } 'OK' { 'Green' } 'CMD' { 'Cyan' } default { 'Gray' } }
        Write-Host $line -ForegroundColor $color
    }
}

function Test-DryRun {
    if ($script:ui -and $script:ui.DryRunCheck) { return [bool]$script:ui.DryRunCheck.IsChecked }
    return -not $script:ConsoleLive
}

# Logs the command; executes it only when dry run is off.
function Invoke-Step {
    param([Parameter(Mandatory)][string]$Description, [Parameter(Mandatory)][scriptblock]$Action)
    if (Test-DryRun) {
        Write-Log "[DRY RUN] $Description" CMD
        return
    }
    Write-Log $Description CMD
    & $Action
}

function ConvertTo-DataTable {
    param([object[]]$InputObject, [Parameter(Mandatory)][string[]]$Columns)
    $dt = New-Object System.Data.DataTable
    foreach ($c in $Columns) { [void]$dt.Columns.Add($c, [string]) }
    foreach ($o in @($InputObject)) {
        if ($null -eq $o) { continue }
        $row = $dt.NewRow()
        foreach ($c in $Columns) {
            $v = $o.$c
            if ($null -eq $v) { $row[$c] = '' }
            elseif ($v -is [datetime]) { $row[$c] = $v.ToString('yyyy-MM-dd HH:mm') }
            else { $row[$c] = "$v" }
        }
        $dt.Rows.Add($row)
    }
    , $dt
}

function Confirm-Action {
    param([string]$Message, [string]$Title = 'Confirm')
    if ($script:Unattended) { Write-Log "$Title - confirmed automatically (unattended run)."; return $true }
    if (-not $script:Window) {
        if (-not $script:ConsoleMode) { return $false }
        Write-Host "`n$Message`n" -ForegroundColor Yellow
        $ok = (Read-Host "$Title - continue? (y/N)") -match '^\s*(y|yes)\s*$'
        Write-Log "$Title - $(if ($ok) { 'confirmed' } else { 'declined' }) on the console."
        return $ok
    }
    $r = [System.Windows.MessageBox]::Show($script:Window, $Message, $Title,
        [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Warning)
    return ($r -eq [System.Windows.MessageBoxResult]::Yes)
}

# ---------------------------------------------------------------------------------------------
# Certificate helpers (no Exchange needed)
# ---------------------------------------------------------------------------------------------
function Read-PfxFile {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][securestring]$Password)
    $plain = (New-Object System.Net.NetworkCredential('', $Password)).Password
    $flags = [System.Security.Cryptography.X509Certificates.X509KeyStorageFlags]
    $coll = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2Collection
    # EphemeralKeySet only: the private key stays in memory and is never persisted to any
    # key store, CSP/KSP or smart card/token (e.g. SafeNet eToken). No fallback on purpose.
    if (-not [Enum]::IsDefined($flags, 'EphemeralKeySet')) {
        throw '.NET Framework 4.7.2 or newer is required to inspect the PFX without persisting its private key.'
    }
    try { $coll.Import($Path, $plain, $flags::EphemeralKeySet) }
    finally { $plain = $null }
    foreach ($c in $coll) { $c }
}

function Get-CertSanNames {
    param([Parameter(Mandatory)][System.Security.Cryptography.X509Certificates.X509Certificate2]$Certificate)
    $names = New-Object System.Collections.Generic.List[string]
    $ext = $Certificate.Extensions | Where-Object { $_.Oid.Value -eq '2.5.29.17' } | Select-Object -First 1
    if ($ext) {
        foreach ($line in ($ext.Format($true) -split "`r?`n")) {
            # "DNS Name=mail.contoso.com" (English) / "DNS-Name=..." (other locales)
            if ($line -match '^\s*DNS[^=]*=\s*(.+?)\s*$') { $names.Add($Matches[1].ToLowerInvariant()) }
        }
    }
    , $names.ToArray()
}

function Test-HostCovered {
    param([string]$HostName, [string[]]$CertNames)
    $h = $HostName.ToLowerInvariant()
    foreach ($n in $CertNames) {
        $n = $n.ToLowerInvariant()
        if ($n -eq $h) { return $true }
        if ($n.StartsWith('*.')) {
            $suffix = $n.Substring(1)   # ".contoso.com"
            if ($h.EndsWith($suffix) -and $h.Length -gt $suffix.Length) {
                $label = $h.Substring(0, $h.Length - $suffix.Length)
                if ($label -notmatch '\.') { return $true }   # wildcard covers exactly one label
            }
        }
    }
    return $false
}

function ConvertTo-NormalizedDn {
    param([string]$Dn)
    if (-not $Dn) { return '' }
    return ((($Dn -split '\s*,\s*') -join ',').Trim()).ToLowerInvariant()
}

# One DER element at $Offset: tag, start of its content, end (exclusive).
function Get-DerElement {
    param([byte[]]$Bytes, [int]$Offset)
    $len = [int]$Bytes[$Offset + 1]; $hdr = 2
    if ($len -band 0x80) {
        $n = $len -band 0x7F; $len = 0
        for ($k = 0; $k -lt $n; $k++) { $len = ($len * 256) + $Bytes[$Offset + 2 + $k] }
        $hdr += $n
    }
    [pscustomobject]@{ Tag = [int]$Bytes[$Offset]; Start = $Offset; Content = $Offset + $hdr; End = $Offset + $hdr + $len }
}

# DER SubjectPublicKeyInfo of a certificate (what DANE selector 1 hashes); .NET Framework has no API for it.
function Get-CertSpki {
    param([Parameter(Mandatory)][System.Security.Cryptography.X509Certificates.X509Certificate2]$Certificate)
    $b = $Certificate.RawData
    $p = (Get-DerElement $b (Get-DerElement $b 0).Content).Content          # into Certificate, then TBSCertificate
    if ((Get-DerElement $b $p).Tag -eq 0xA0) { $p = (Get-DerElement $b $p).End }   # [0] version
    for ($k = 0; $k -lt 5; $k++) { $p = (Get-DerElement $b $p).End }      # serial, signature, issuer, validity, subject
    $spki = Get-DerElement $b $p
    , [byte[]]$b[$spki.Start..($spki.End - 1)]
}

function ConvertTo-HexString { param([byte[]]$Bytes) [BitConverter]::ToString($Bytes) -replace '-', '' }

# DER SubjectPublicKeyInfo of a PKCS#10 certificate request (base64, PEM text or DER bytes).
function Get-CsrSpki {
    param([Parameter(Mandatory)]$Request)
    [byte[]]$b = if ($Request -is [byte[]]) { $Request } else {
        [Convert]::FromBase64String((("$Request" -replace '-----[^-]+-----', '') -replace '\s', ''))
    }
    $p = (Get-DerElement $b (Get-DerElement $b 0).Content).Content   # into CertificationRequest, then CertificationRequestInfo
    $p = (Get-DerElement $b $p).End                                   # version
    $p = (Get-DerElement $b $p).End                                   # subject
    $spki = Get-DerElement $b $p
    , [byte[]]$b[$spki.Start..($spki.End - 1)]
}

# Public key (hex of the SubjectPublicKeyInfo) of an Exchange pending request, or $null when it cannot be read.
# Windows keeps a placeholder certificate with the request's public key; the request text is the fallback.
function Get-PendingRequestKey {
    param($Pending)
    $x = ConvertTo-X509 $Pending
    if ($x) { try { return (ConvertTo-HexString (Get-CertSpki $x)) } catch { } }
    if ("$($Pending.CertificateRequest)") { try { return (ConvertTo-HexString (Get-CsrSpki "$($Pending.CertificateRequest)")) } catch { } }
    $null
}

# TLSA data as returned by DNS-over-HTTPS: "3 1 1 ab12..." (Google), "3 1 1 ( AB12... )" (Cloudflare), "\# 35 030101ab..." (RFC 3597).
function ConvertFrom-TlsaData {
    param([string]$Data)
    $d = "$Data".Trim()
    if ($d -match '^\\#\s+\d+\s+([0-9A-Fa-f\s]+)$') {
        $hex = $Matches[1] -replace '\s', ''
        if ($hex.Length -lt 8) { return $null }
        return [pscustomobject]@{ Usage = [Convert]::ToInt32($hex.Substring(0, 2), 16); Selector = [Convert]::ToInt32($hex.Substring(2, 2), 16)
            MatchType = [Convert]::ToInt32($hex.Substring(4, 2), 16); Data = $hex.Substring(6).ToUpperInvariant() }
    }
    if ($d -match '^(\d+)\s+(\d+)\s+(\d+)\s+(.+)$') {
        return [pscustomobject]@{ Usage = [int]$Matches[1]; Selector = [int]$Matches[2]; MatchType = [int]$Matches[3]; Data = ($Matches[4] -replace '[\s()]', '').ToUpperInvariant() }
    }
    $null
}

# True when a TLSA record matches: usage 1/3 = the certificate itself, 0/2 = a CA certificate of its chain.
function Test-TlsaMatch {
    param($Record, [System.Security.Cryptography.X509Certificates.X509Certificate2]$Leaf, [object[]]$CaCerts)
    $targets = if ($Record.Usage -in 1, 3) { @($Leaf) } else { @($CaCerts) }
    foreach ($c in $targets) {
        if (-not $c) { continue }
        [byte[]]$data = if ($Record.Selector -eq 1) { Get-CertSpki $c } else { $c.RawData }
        $value = switch ($Record.MatchType) {
            0 { ConvertTo-HexString $data }
            1 { ConvertTo-HexString ([System.Security.Cryptography.SHA256]::Create().ComputeHash($data)) }
            2 { ConvertTo-HexString ([System.Security.Cryptography.SHA512]::Create().ComputeHash($data)) }
            default { $null }
        }
        if ($value -and $value -eq $Record.Data) { return $true }
    }
    $false
}

# Public TLSA records via DNS-over-HTTPS (Resolve-DnsName cannot query TLSA). Empty array = none, $null = lookup failed.
function Get-PublicTlsa {
    param([Parameter(Mandatory)][string]$Name)
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $n = [uri]::EscapeDataString($Name)
    foreach ($u in "https://dns.google/resolve?name=$n&type=TLSA", "https://cloudflare-dns.com/dns-query?name=$n&type=TLSA") {
        try {
            $r = Invoke-RestMethod -Uri $u -Headers @{ Accept = 'application/dns-json' } -UseBasicParsing -TimeoutSec 8 -ErrorAction Stop
            return , @(@($r.Answer) | Where-Object { $_ -and [int]$_.type -eq 52 } | ForEach-Object { ConvertFrom-TlsaData "$($_.data)" } | Where-Object { $_ })
        }
        catch { }
    }
    $null
}

# X509Certificate2 (public part only) of an Exchange certificate object - live, or deserialized with RawData.
function ConvertTo-X509 {
    param($ExCert)
    if (-not $ExCert) { return $null }
    if ($ExCert -is [System.Security.Cryptography.X509Certificates.X509Certificate2]) { return $ExCert }
    try { if ($ExCert.RawData) { return (New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 (, [byte[]]$ExCert.RawData)) } } catch { }
    $null
}

# EKU OIDs of a certificate; 'any' when it has no EKU extension (valid for every purpose).
function Get-CertEkus {
    param([System.Security.Cryptography.X509Certificates.X509Certificate2]$Certificate)
    $e = $Certificate.Extensions | Where-Object { $_.Oid.Value -eq '2.5.29.37' } | Select-Object -First 1
    if (-not $e) { return , @('any') }
    , @($e.EnhancedKeyUsages | ForEach-Object { $_.Value })
}

function Get-RemoteTlsCertificate {
    param(
        [Parameter(Mandatory)][string]$HostName,
        [int]$Port = 443,
        [string]$SniName,
        [switch]$StartTls,
        [int]$TimeoutMs = 10000
    )
    if (-not $SniName) { $SniName = $HostName }
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $iar = $client.BeginConnect($HostName, $Port, $null, $null)
        if (-not $iar.AsyncWaitHandle.WaitOne($TimeoutMs)) { throw "Timeout connecting to ${HostName}:$Port" }
        $client.EndConnect($iar)
        $net = $client.GetStream()
        $net.ReadTimeout = $TimeoutMs
        $net.WriteTimeout = $TimeoutMs
        $banner = $null
        if ($StartTls) {
            $reader = New-Object System.IO.StreamReader($net, [System.Text.Encoding]::ASCII)
            $readReply = {
                $lines = New-Object System.Collections.Generic.List[string]
                while ($true) {
                    $l = $reader.ReadLine()
                    if ($null -eq $l) { throw 'SMTP connection closed by server' }
                    $lines.Add($l)
                    if ($l.Length -lt 4 -or $l[3] -ne '-') { break }
                }
                $lines.ToArray()
            }
            $send = { param($cmd) $b = [System.Text.Encoding]::ASCII.GetBytes("$cmd`r`n"); $net.Write($b, 0, $b.Length); $net.Flush() }
            $greet = @(& $readReply)
            if ($greet[0] -notmatch '^220') { throw "Unexpected SMTP banner: $($greet -join ' | ')" }
            $banner = $greet[0]
            & $send 'EHLO certcheck.local'
            $ehlo = @(& $readReply)
            if (-not ($ehlo -match 'STARTTLS')) { throw "Server did not offer STARTTLS. EHLO: $($ehlo -join ' | ')" }
            & $send 'STARTTLS'
            $st = @(& $readReply)
            if ($st[0] -notmatch '^220') { throw "STARTTLS rejected: $($st -join ' | ')" }
        }
        $script:__tlsPolicyErrors = $null
        $callback = [System.Net.Security.RemoteCertificateValidationCallback] {
            param($callbackSender, $callbackCert, $callbackChain, $sslErrors)   # signature of RemoteCertificateValidationCallback
            $script:__tlsPolicyErrors = $sslErrors
            return $true   # we only inspect the certificate; trust is reported, not enforced
        }
        $ssl = New-Object System.Net.Security.SslStream($net, $false, $callback)
        try {
            $ssl.AuthenticateAsClient($SniName, $null, [System.Security.Authentication.SslProtocols]::Tls12, $false)
            $remote = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2($ssl.RemoteCertificate)
            [pscustomobject]@{
                Host         = $HostName
                Port         = $Port
                Thumbprint   = $remote.Thumbprint
                Subject      = $remote.Subject
                NotAfter     = $remote.NotAfter
                Protocol     = "$($ssl.SslProtocol)"
                PolicyErrors = "$($script:__tlsPolicyErrors)"
                Banner       = $banner
                Certificate  = $remote
            }
        }
        finally { $ssl.Dispose() }
    }
    finally { $client.Close() }
}

# ---------------------------------------------------------------------------------------------
# Exchange helpers
# ---------------------------------------------------------------------------------------------
function Test-ExchangeAvailable { [bool](Get-Command Get-ExchangeServer -ErrorAction SilentlyContinue) }

function Assert-Exchange {
    if (-not (Test-ExchangeAvailable)) { throw 'Exchange cmdlets are not loaded. Run this tool on an Exchange server (or from the Exchange Management Shell).' }
}

function Assert-Validated {
    if (-not $script:State.Validated) { throw 'Validate the PFX on tab "2. New certificate" first.' }
}

# Works with live (snap-in) and deserialized (remote EMS) objects.
function Get-ServiceList { param($ExCert) @(("$($ExCert.Services)" -split '\s*,\s*') | Where-Object { $_ -and $_ -ne 'None' }) }
function Get-ExCertDomains { param($ExCert) @($ExCert.CertificateDomains | ForEach-Object { "$_" }) }

function Get-SelectedServers {
    if (-not $script:ui) { return @() }
    @($script:ui.ServerList.SelectedItems | ForEach-Object { "$_" })
}

function Get-ExchangeCertSafe {
    param([string]$Server, [string]$Thumbprint)
    try { return (Get-ExchangeCertificate -Server $Server -Thumbprint $Thumbprint -ErrorAction Stop) } catch { return $null }
}

function Get-ServerFqdn {
    param([string]$Server)
    if ($script:State.Servers.ContainsKey($Server) -and $script:State.Servers[$Server].Fqdn) { return $script:State.Servers[$Server].Fqdn }
    $Server
}

# The hybrid configuration object, or $null when the organization is not hybrid.
function Get-HybridConfigSafe {
    if (-not (Get-Command Get-HybridConfiguration -ErrorAction SilentlyContinue)) { return $null }
    try { Get-HybridConfiguration -ErrorAction Stop } catch { $null }
}

function Update-ServerList {
    Assert-Exchange
    $servers = @(Get-ExchangeServer | Where-Object { "$($_.ServerRole)" -match 'Mailbox' } | Sort-Object Name)
    $script:ui.ServerList.Items.Clear()
    $script:State.Servers = @{}
    foreach ($s in $servers) {
        $name = "$($s.Name)"
        $script:State.Servers[$name] = @{ Fqdn = "$($s.Fqdn)"; Version = "$($s.AdminDisplayVersion)"; InternalTransportThumb = $null }
        [void]$script:ui.ServerList.Items.Add($name)
        Write-Log ('Found mailbox server {0} ({1}, {2})' -f $name, $s.Fqdn, $s.AdminDisplayVersion)
    }
    $script:ui.ServerList.SelectAll()
    if (-not $servers) { Write-Log 'No Exchange mailbox servers found.' WARN }
}

function Update-Inventory {
    Assert-Exchange
    $servers = Get-SelectedServers
    if (-not $servers) { throw 'Select at least one server on tab 1.' }
    $authConfig = $null
    $script:State.AuthConfigRead = $false
    try {
        $authConfig = Get-AuthConfig -ErrorAction Stop
        $script:State.AuthConfigRead = $true
        $script:State.AuthThumb = "$($authConfig.CurrentCertificateThumbprint)"
        $script:State.AuthOtherThumbs = @("$($authConfig.PreviousCertificateThumbprint)", "$($authConfig.NextCertificateThumbprint)" | Where-Object { $_ })
        $script:State.AuthNextThumb = "$($authConfig.NextCertificateThumbprint)"
        $script:State.AuthNextDate = $null
        if ($script:State.AuthNextThumb -and $authConfig.NextCertificateEffectiveDate) { try { $script:State.AuthNextDate = [datetime]$authConfig.NextCertificateEffectiveDate } catch { } }
        Write-Log "Auth (OAuth) certificate: $($script:State.AuthThumb)"
    }
    catch { Write-Log "Get-AuthConfig failed: $($_.Exception.Message)" WARN }

    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($s in $servers) {
        try {
            $ts = Get-TransportService -Identity $s
            $script:State.Servers[$s].InternalTransportThumb = "$($ts.InternalTransportCertificateThumbprint)"
            Write-Log "${s}: internal transport certificate $($ts.InternalTransportCertificateThumbprint)"
        }
        catch { Write-Log "${s}: Get-TransportService failed: $($_.Exception.Message)" WARN }
        try {
            foreach ($c in @(Get-ExchangeCertificate -Server $s)) {
                $thumb = "$($c.Thumbprint)"
                $roles = @()
                if ($thumb -eq $script:State.AuthThumb) { $roles += 'Auth' }
                if ($thumb -eq $script:State.Servers[$s].InternalTransportThumb) { $roles += 'InternalTransport' }
                if ($script:State.NewThumb -and $thumb -eq $script:State.NewThumb) { $roles += 'NEW' }
                $notAfter = [datetime]$c.NotAfter
                $rows.Add([pscustomobject]@{
                        Server     = $s
                        Thumbprint = $thumb
                        Subject    = "$($c.Subject)"
                        Services   = (Get-ServiceList $c) -join ','
                        NotAfter   = $notAfter
                        DaysLeft   = [int][math]::Floor(($notAfter - (Get-Date)).TotalDays)
                        SelfSigned = "$($c.IsSelfSigned)"
                        Role       = $roles -join ','
                        Issuer     = "$($c.Issuer)"
                        Domains    = (Get-ExCertDomains $c) -join ', '
                    })
            }
        }
        catch { Write-Log "${s}: Get-ExchangeCertificate failed: $($_.Exception.Message)" ERROR }
    }
    $script:State.Inventory = $rows.ToArray()
    $script:ui.InventoryGrid.ItemsSource = (ConvertTo-DataTable $rows.ToArray() @('Server', 'Thumbprint', 'Subject', 'Services', 'NotAfter', 'DaysLeft', 'SelfSigned', 'Role', 'Issuer', 'Domains')).DefaultView
    Write-Log ("Inventory: {0} certificate(s) on {1} server(s)." -f $rows.Count, $servers.Count) OK
    if ($authConfig) { Test-AuthCertificate -Rows $rows.ToArray() -Servers $servers }
    try { Write-HybridAppStatus -Status (Get-HybridAppStatus) -Brief } catch { }
}

# Logs the Auth (OAuth) certificate's expiry and the servers that miss it.
function Test-AuthCertificate {
    param([object[]]$Rows, [string[]]$Servers)   # reads the Auth thumbprints from $script:State (set by Update-Inventory)
    $thumb = $script:State.AuthThumb
    $fix = 'Use "Renew / copy Auth certificate" on tab 1.'
    if (-not $thumb) { Write-Log "No Auth (OAuth) certificate is configured (Get-AuthConfig). OAuth (hybrid free/busy, OWA/ECP sign-in) needs one. $fix" WARN; return }
    $have = @($Rows | Where-Object { $_.Thumbprint -eq $thumb })
    $missing = @($Servers | Where-Object { $_ -notin @($have | ForEach-Object { $_.Server }) })
    if ($have) {
        $days = ($have | Measure-Object DaysLeft -Minimum).Minimum
        $msg = 'Auth (OAuth) certificate expires {0:yyyy-MM-dd} ({1} days left).' -f $have[0].NotAfter, $days
        if ($days -lt 0) { Write-Log "$msg EXPIRED: OAuth fails (hybrid free/busy, OWA/ECP sign-in). $fix" ERROR }
        elseif ($days -lt 60) { Write-Log "$msg Renew it soon. $fix" WARN }
        else { Write-Log $msg }
    }
    if ($missing) { Write-Log "The Auth (OAuth) certificate $thumb is missing on $($missing -join ', '): OAuth fails on those servers. $fix" WARN }
    $next = "$($script:State.AuthNextThumb)"; $nextDate = $script:State.AuthNextDate
    if ($next -and $next -ne $thumb) {
        $nextHave = @($Rows | Where-Object { $_.Thumbprint -eq $next } | ForEach-Object { $_.Server })
        $nextMissing = @($Servers | Where-Object { $_ -notin $nextHave })
        if ($nextDate -and $nextDate -lt (Get-Date).AddHours(-13)) {
            Write-Log ('The next Auth certificate {0} was due on {1:yyyy-MM-dd HH:mm}, but Exchange has not made it current yet. The AuthAdmin servicelet may not run: restart MSExchangeServiceHost on one server, then look for event 2014 (MSExchange AuthAdmin) and in <ExchangeInstallPath>\Logging\AuthAdminLogs.' -f $next, $nextDate) WARN
        }
        else { Write-Log ('Next Auth certificate {0} is scheduled: Exchange makes it current by itself on {1}.' -f $next, $(if ($nextDate) { $nextDate.ToString('yyyy-MM-dd HH:mm') } else { '(no date)' })) }
        if ($nextMissing) { Write-Log "The next Auth certificate $next is missing on $($nextMissing -join ', '): copy it before the switch. $fix" WARN }
    }
    $rot = Get-AuthRotationState
    if ($rot) {
        if ("$($rot.NewThumb)" -eq $thumb) { Write-Log "Exchange has switched to the scheduled Auth certificate $thumb. Recycle the OWA and ECP app pools on each server: click ""Renew / copy Auth certificate"" on tab 1 (it offers it)." WARN }
        elseif ("$($rot.NewThumb)" -ne $next) { Clear-AuthRotationState; Write-Log "The remembered Auth rotation to $($rot.NewThumb) is neither current nor next any more - forgotten." }
    }
}

function Get-ExchangeHostNames {
    param([string[]]$Servers)
    $found = New-Object System.Collections.Generic.List[object]
    $add = {
        param($Source, $Server, $Url)
        if (-not "$Url") { return }
        try {
            $h = ([uri]"$Url").Host
            if ($h) { $found.Add([pscustomobject]@{ Host = $h.ToLowerInvariant(); Source = $Source; Server = $Server }) }
        }
        catch { }
    }
    $vdirCmds = 'Get-OwaVirtualDirectory', 'Get-EcpVirtualDirectory', 'Get-WebServicesVirtualDirectory',
    'Get-OabVirtualDirectory', 'Get-ActiveSyncVirtualDirectory', 'Get-MapiVirtualDirectory'
    foreach ($s in $Servers) {
        foreach ($cmd in $vdirCmds) {
            try {
                foreach ($v in @(& $cmd -Server $s -ADPropertiesOnly -ErrorAction Stop)) {
                    $short = $cmd -replace '^Get-|VirtualDirectory$', ''
                    & $add "$short internal" $s $v.InternalUrl
                    & $add "$short external" $s $v.ExternalUrl
                }
            }
            catch { Write-Log "${s}: $cmd failed: $($_.Exception.Message)" WARN }
        }
        try { & $add 'Autodiscover SCP' $s (Get-ClientAccessService -Identity $s -ErrorAction Stop).AutoDiscoverServiceInternalUri }
        catch { Write-Log "${s}: Get-ClientAccessService failed: $($_.Exception.Message)" WARN }
    }
    $found.ToArray()
}

function Get-ConnectorTlsReport {
    param([string[]]$Servers, $NewIssuer, $NewSubject, [object[]]$OldCerts)
    $newKey = (ConvertTo-NormalizedDn $NewIssuer) + '|' + (ConvertTo-NormalizedDn $NewSubject)
    $items = New-Object System.Collections.Generic.List[object]
    try {
        foreach ($c in @(Get-SendConnector)) {
            if ("$($c.TlsCertificateName)") { $items.Add([pscustomobject]@{ Type = 'Send'; Identity = "$($c.Identity)"; Tls = "$($c.TlsCertificateName)" }) }
        }
    }
    catch { Write-Log "Get-SendConnector failed: $($_.Exception.Message)" WARN }
    foreach ($s in $Servers) {
        try {
            foreach ($c in @(Get-ReceiveConnector -Server $s)) {
                if ("$($c.TlsCertificateName)") { $items.Add([pscustomobject]@{ Type = 'Receive'; Identity = "$($c.Identity)"; Tls = "$($c.TlsCertificateName)" }) }
            }
        }
        catch { Write-Log "${s}: Get-ReceiveConnector failed: $($_.Exception.Message)" WARN }
    }
    $hc = Get-HybridConfigSafe
    if ($hc -and "$($hc.TlsCertificateName)") { $items.Add([pscustomobject]@{ Type = 'Hybrid'; Identity = 'HybridConfiguration'; Tls = "$($hc.TlsCertificateName)" }) }
    foreach ($i in $items) {
        $issuer = ''; $subject = ''
        if ($i.Tls -match '^<I>(.*?)<S>(.*)$') { $issuer = $Matches[1]; $subject = $Matches[2] }
        $key = (ConvertTo-NormalizedDn $issuer) + '|' + (ConvertTo-NormalizedDn $subject)
        $matchNew = ($key -eq $newKey)
        $oldThumbs = @($OldCerts | Where-Object { ((ConvertTo-NormalizedDn $_.Issuer) + '|' + (ConvertTo-NormalizedDn $_.Subject)) -eq $key } |
                Select-Object -ExpandProperty Thumbprint -Unique)
        $tlsNew = ("<I>{0}<S>{1}" -f $NewIssuer, $NewSubject) -replace "'", "''"
        if ($matchNew) { $status = 'OK - new certificate has the same issuer/subject, Exchange will pick it up' }
        elseif ($oldThumbs) { $status = 'ACTION - pinned to the OLD certificate; update before removing the old one' }
        else { $status = 'INFO - references a different certificate (not old, not new)' }
        $fix = switch ($i.Type) {
            'Send' { "Set-SendConnector -Identity '{0}' -TlsCertificateName '{1}'" -f ($i.Identity -replace "'", "''"), $tlsNew }
            'Hybrid' { "Set-HybridConfiguration -TlsCertificateName '{0}'" -f $tlsNew }
            default { "Set-ReceiveConnector -Identity '{0}' -TlsCertificateName '{1}'" -f ($i.Identity -replace "'", "''"), $tlsNew }
        }
        $i | Add-Member -NotePropertyName MatchesNew -NotePropertyValue $matchNew
        $i | Add-Member -NotePropertyName OldThumbprints -NotePropertyValue ($oldThumbs -join ',')
        $i | Add-Member -NotePropertyName Status -NotePropertyValue $status
        $i | Add-Member -NotePropertyName FixCommand -NotePropertyValue $fix
    }
    $items.ToArray()
}

# ---------------------------------------------------------------------------------------------
# Step 3C: SMTP connectors (TlsCertificateName)
# ---------------------------------------------------------------------------------------------
# Two TlsCertificateName values ("<I>issuer<S>subject") name the same certificate.
function Test-TlsNameEqual {
    param([string]$A, [string]$B)
    if ($B -notmatch '^<I>(.*?)<S>(.*)$') { return ($A -eq $B) }
    Test-TlsNameMatches $A $Matches[1] $Matches[2]
}

function Test-TlsNameMatches {
    param([string]$Tls, [string]$Issuer, [string]$Subject)
    if ($Tls -notmatch '^<I>(.*?)<S>(.*)$') { return $false }
    $ti = $Matches[1]; $ts = $Matches[2]
    ((ConvertTo-NormalizedDn $ti) -eq (ConvertTo-NormalizedDn $Issuer)) -and ((ConvertTo-NormalizedDn $ts) -eq (ConvertTo-NormalizedDn $Subject))
}

function Get-ConnectorPorts { param($Connector) @(@($Connector.Bindings) | ForEach-Object { ("$_" -split ':')[-1] } | Where-Object { $_ } | Select-Object -Unique) }

function Test-FrontendConnector {
    param($Connector, [string]$Port)
    ("$($Connector.TransportRole)" -match 'Frontend') -and ((Get-ConnectorPorts $Connector) -contains $Port)
}

# Builds the list of connector changes for the validated certificate.
# Action: 'update' = pinned to the old certificate, 'pin' = frontend connector without a pinned certificate,
# 'align' = hybrid configuration pinned to a different certificate than the hybrid send connector, 'none' = no change.
# Target = the TlsCertificateName to set (empty = the new certificate).
function Get-ConnectorPlan {
    Assert-Exchange; Assert-Validated
    $servers = Get-SelectedServers
    if (-not $servers) { throw 'Select at least one server on tab 1.' }
    $new = $script:State.NewCert
    if (-not $script:State.Inventory) { Update-Inventory }
    $oldCerts = @($script:State.Inventory | Where-Object { $_.SelfSigned -ne 'True' -and $_.Thumbprint -ne $script:State.NewThumb })
    $pinFrontend = [bool]$script:ui.PinFrontendCheck.IsChecked
    $pinClient = [bool]$script:ui.PinClientCheck.IsChecked
    $rows = New-Object System.Collections.Generic.List[object]
    $tlsNew = "<I>$($new.Issuer)<S>$($new.Subject)"
    $hybridSend = $null; $hybridSendAfter = $null

    $classify = {
        param([string]$Tls)
        if (Test-TlsNameMatches $Tls $new.Issuer $new.Subject) { return @('none', 'OK - already pinned to the new certificate (same issuer and subject)') }
        if ($oldCerts | Where-Object { Test-TlsNameMatches $Tls $_.Issuer $_.Subject }) { return @('update', 'Pinned to the OLD certificate - will be switched to the new one') }
        return @('none', 'Pinned to another certificate (not old, not new) - left alone')
    }

    try {
        foreach ($c in @(Get-SendConnector)) {
            $tls = "$($c.TlsCertificateName)"
            if (-not $tls) { continue }
            $a = & $classify $tls
            $rows.Add([pscustomobject]@{ Action = $a[0]; Type = 'Send'; Server = (@($c.SourceTransportServers | ForEach-Object { "$_" }) -join ','); Connector = "$($c.Identity)"
                    Ports = ''; Fqdn = "$($c.Fqdn)"; Current = $tls; Note = $a[1]; Target = '' })
            # The connector the HCW created for mail to Exchange Online, and its value after Step C
            if (-not $hybridSend -and ("$($c.CloudServicesMailEnabled)" -eq 'True' -or "$($c.Identity)" -like 'Outbound to Office 365*')) {
                $hybridSend = "$($c.Identity)"
                $hybridSendAfter = if ($a[0] -eq 'update' -or (Test-TlsNameMatches $tls $new.Issuer $new.Subject)) { $tlsNew } else { $tls }
            }
        }
    }
    catch { Write-Log "Get-SendConnector failed: $($_.Exception.Message)" WARN }

    # The HCW reads TlsCertificateName from the hybrid configuration when it (re)configures the connectors.
    $hc = Get-HybridConfigSafe
    if ($hc -and "$($hc.TlsCertificateName)") {
        $tls = "$($hc.TlsCertificateName)"
        $a = & $classify $tls
        $target = ''
        # The HCW starts from this value: if it differs from the hybrid send connector, a rerun would pin the
        # connectors back to it. Align it with the send connector's certificate when that one is installed (or new).
        if ($a[0] -ne 'update' -and $hybridSendAfter -and -not (Test-TlsNameEqual $tls $hybridSendAfter)) {
            $installed = (Test-TlsNameEqual $hybridSendAfter $tlsNew) -or [bool]@($script:State.Inventory | Where-Object { $_.SelfSigned -ne 'True' -and (Test-TlsNameMatches $hybridSendAfter $_.Issuer $_.Subject) })
            if ($installed) {
                $a = @('align', "Differs from the hybrid send connector '$hybridSend'. A Hybrid Configuration Wizard rerun starts from this value and would pin the connectors to it - will be set to the send connector's certificate: $hybridSendAfter")
                $target = $hybridSendAfter
            }
            else { $a = @('none', "Differs from the hybrid send connector '$hybridSend', and that connector's certificate is not installed on the selected servers either - check both manually") }
        }
        $rows.Add([pscustomobject]@{ Action = $a[0]; Type = 'Hybrid'; Server = ''; Connector = 'HybridConfiguration'; Ports = ''; Fqdn = ''; Current = $tls
                Note = "$($a[1]) (Hybrid Configuration Wizard setting)"; Target = $target })
    }

    foreach ($s in $servers) {
        try { $conns = @(Get-ReceiveConnector -Server $s) }
        catch { Write-Log "${s}: Get-ReceiveConnector failed: $($_.Exception.Message)" WARN; continue }
        foreach ($c in $conns) {
            $tls = "$($c.TlsCertificateName)"
            $ports = Get-ConnectorPorts $c
            $is25 = Test-FrontendConnector $c '25'
            $is587 = Test-FrontendConnector $c '587'
            if ($tls) { $a = & $classify $tls }
            elseif ($is25 -or $is587) {
                $fqdn = "$($c.Fqdn)"
                if ($fqdn -and (Test-HostCovered -HostName $fqdn -CertNames $script:State.NewNames)) {
                    $a = @('none', "OK - FQDN $fqdn is on the new certificate, so Exchange selects it automatically")
                }
                elseif (($is25 -and $pinFrontend) -or ($is587 -and $pinClient)) {
                    $a = @('pin', "Not pinned; FQDN $fqdn is not on the new certificate, so STARTTLS currently offers the server's own (usually self-signed) certificate - will pin the new one")
                }
                else { $a = @('none', "Not pinned; STARTTLS offers the certificate matching FQDN $fqdn (usually self-signed). Tick the option above to pin the new certificate.") }
            }
            else { continue }
            $rows.Add([pscustomobject]@{ Action = $a[0]; Type = 'Receive'; Server = $s; Connector = "$($c.Identity)"; Ports = ($ports -join ',')
                    Fqdn = "$($c.Fqdn)"; Current = $(if ($tls) { $tls } else { '(none)' }); Note = $a[1]; Target = '' })
        }
    }
    $rows.ToArray()
}

function Show-ConnectorPlan {
    param([object[]]$Plan)
    $script:ui.ConnectorGrid.ItemsSource = (ConvertTo-DataTable $Plan @('Action', 'Type', 'Server', 'Connector', 'Ports', 'Fqdn', 'Current', 'Note')).DefaultView
    $n = @($Plan | Where-Object { $_.Action -ne 'none' }).Count
    Write-Log ("Connector plan: {0} connector(s) listed, {1} to change." -f @($Plan).Count, $n)
}

function Update-ConnectorPreview { Show-ConnectorPlan -Plan @(Get-ConnectorPlan) }

function Invoke-UpdateConnectors {
    $plan = @(Get-ConnectorPlan)
    Show-ConnectorPlan -Plan $plan
    $todo = @($plan | Where-Object { $_.Action -ne 'none' })
    if (-not $todo) { Write-Log 'No connector needs a change.' OK; return }
    $new = $script:State.NewCert
    $thumb = $script:State.NewThumb
    $tlsNew = "<I>$($new.Issuer)<S>$($new.Subject)"

    # The certificate must be on the server and enabled for SMTP, or STARTTLS breaks (event 12014).
    $readyCache = @{}
    $isReady = {
        param([string]$Server)
        if (-not $readyCache.ContainsKey($Server)) {
            $c = Get-ExchangeCertSafe -Server $Server -Thumbprint $thumb
            $readyCache[$Server] = [bool]($c -and ((Get-ServiceList $c) -contains 'SMTP'))
        }
        $readyCache[$Server]
    }
    $blocked = New-Object System.Collections.Generic.List[object]
    foreach ($r in $todo) {
        $srvs = @($r.Server -split ',' | Where-Object { $_ })
        $notReady = @($srvs | Where-Object { -not (& $isReady $_) })
        if ($notReady) { $blocked.Add([pscustomobject]@{ Row = $r; Servers = $notReady }) }
    }
    if ($blocked.Count) {
        foreach ($b in $blocked) {
            Write-Log "$($b.Row.Connector): the new certificate is not enabled for SMTP on $($b.Servers -join ', ') yet - run Step A and Step B first$(if (Test-DryRun) { ' (dry run continues)' })." $(if (Test-DryRun) { 'WARN' } else { 'ERROR' })
        }
        if (-not (Test-DryRun)) { $todo = @($todo | Where-Object { $_ -notin @($blocked | ForEach-Object { $_.Row }) }) }
        if (-not $todo) { throw 'No connector can be changed until the new certificate is enabled for SMTP on the servers (tab 3, Step B).' }
    }

    $list = ($todo | ForEach-Object { "  [$($_.Action)] $($_.Type) $($_.Connector)$(if ($_.Target -and -not (Test-TlsNameEqual $_.Target $tlsNew)) { "  ->  $($_.Target)" })" }) -join "`n"
    $msg = "Set TlsCertificateName on these connectors to:`n  $tlsNew`n(rows marked '->' get the value shown instead)`n`n$list`n`nThe previous values are written to the log as rollback commands."
    if (Test-DryRun) { $msg += "`n`n(DRY RUN - nothing will be changed)" }
    if (-not (Confirm-Action $msg 'Update SMTP connectors')) { Write-Log 'Connector update cancelled.' WARN; return }
    try { Save-ChangeSnapshot -Before 'StepC' } catch { Write-Log "Could not save the rollback snapshot: $($_.Exception.Message)" WARN }

    $q = { param([string]$s) "'" + ($s -replace "'", "''") + "'" }
    foreach ($r in $todo) {
        $value = if ($r.Target) { $r.Target } else { $tlsNew }
        $cmd = switch ($r.Type) { 'Send' { 'Set-SendConnector' } 'Hybrid' { 'Set-HybridConfiguration' } default { 'Set-ReceiveConnector' } }
        $idArg = if ($r.Type -eq 'Hybrid') { '' } else { " -Identity $(& $q $r.Connector)" }
        $prev = if ($r.Current -and $r.Current -ne '(none)') { & $q $r.Current } else { '$null' }
        Write-Log "Rollback for $($r.Connector): $cmd$idArg -TlsCertificateName $prev"
        try {
            Invoke-Step "$cmd$idArg -TlsCertificateName $(& $q $value)" {
                if ($r.Type -eq 'Send') {
                    Set-SendConnector -Identity $r.Connector -TlsCertificateName $value -ErrorAction Stop
                    $now = "$((Get-SendConnector -Identity $r.Connector).TlsCertificateName)"
                }
                elseif ($r.Type -eq 'Hybrid') {
                    Set-HybridConfiguration -TlsCertificateName $value -ErrorAction Stop
                    $now = "$((Get-HybridConfiguration).TlsCertificateName)"
                }
                else {
                    Set-ReceiveConnector -Identity $r.Connector -TlsCertificateName $value -ErrorAction Stop
                    $now = "$((Get-ReceiveConnector -Identity $r.Connector).TlsCertificateName)"
                }
                if (Test-TlsNameEqual $now $value) { Write-Log "$($r.Connector): now uses $(if (Test-TlsNameEqual $value $tlsNew) { 'the new certificate' } else { $value })." OK }
                else { Write-Log "$($r.Connector): TlsCertificateName is '$now' after the change - check it manually." ERROR }
            }
        }
        catch { Write-Log "$($r.Connector): update FAILED: $($_.Exception.Message)" ERROR }
    }
    if (-not (Test-DryRun)) {
        Show-ConnectorPlan -Plan @(Get-ConnectorPlan)
        Write-Log 'Transport picks up connector changes automatically within a few minutes. Then run tab 4 (Verify) - SMTP port 25 should serve the new certificate.' INFO
    }
}

# Read-only checks that protect mail flow when the certificate changes: Client Authentication EKU, the name
# Exchange Online checks on hybrid mail, MX names that would drop off the certificate, and DANE TLSA records.
# Findings that would break mail flow also go to $script:State.BlockingIssues (they stop -Renew).
function Add-MailFlowChecks {
    param([System.Text.StringBuilder]$Report, $Warnings, [System.Security.Cryptography.X509Certificates.X509Certificate2]$Leaf, [object[]]$ExtraCerts, [string[]]$Names)
    $out = { param([string]$t = '') [void]$Report.AppendLine($t) }
    $block = { param([string]$m) $Warnings.Add($m); $script:State.BlockingIssues += $m }
    & $out '=== MAIL FLOW (EKU, hybrid, MX, DANE) ==='
    $old = @()
    try { $old = @(Get-CurrentIisCertificates | Where-Object { -not $Leaf -or $_.Thumbprint -ne $Leaf.Thumbprint }) } catch { }
    $oldNames = @($old | ForEach-Object { $_.Domains; if ("$($_.Subject)" -match '(?:^|,\s*)CN=([^,]+)') { $Matches[1].Trim() } } |
        Where-Object { $_ } | ForEach-Object { "$_".ToLowerInvariant() } | Select-Object -Unique)

    if ($Leaf) {
        $ekus = Get-CertEkus $Leaf
        $ekuText = if ($ekus -contains 'any') { '(no EKU extension = any purpose)' } else { (@($ekus | ForEach-Object { $f = (New-Object System.Security.Cryptography.Oid $_).FriendlyName; if ($f) { $f } else { $_ } }) -join ', ') }
        & $out "  EKU: $ekuText"
        if (-not (($ekus -contains '1.3.6.1.5.5.7.3.2') -or ($ekus -contains 'any'))) {
            $oldHad = $false
            foreach ($o in $old) {
                $x = ConvertTo-X509 (Get-ExchangeCertSafe -Server @($o.Servers)[0] -Thumbprint $o.Thumbprint)
                if ($x) { $e = Get-CertEkus $x; if (($e -contains '1.3.6.1.5.5.7.3.2') -or ($e -contains 'any')) { $oldHad = $true } }
            }
            if ($oldHad) { $Warnings.Add('The new certificate has no Client Authentication EKU, but the current one has. Exchange also presents this certificate as a client on outgoing SMTP, so partners that require mutual TLS (domain security) may reject it. Public CAs are phasing this EKU out.') }
            else { & $out '  [INFO] No Client Authentication EKU (normal for current public certificates).' }
        }
    }

    $hc = Get-HybridConfigSafe
    if ($hc -and "$($hc.TlsCertificateName)" -match '<S>(.*)$') {
        $subj = $Matches[1]
        $cn = if ($subj -match '(?:^|,\s*)CN=([^,]+)') { $Matches[1].Trim().ToLowerInvariant() } else { $null }
        $ok = if (-not $cn) { $true } elseif ($cn.StartsWith('*.')) { $Names -contains $cn } else { Test-HostCovered -HostName $cn -CertNames $Names }
        if (-not $cn) { & $out '  [INFO] Hybrid configuration found, but its certificate subject has no CN.' }
        elseif ($ok) { & $out "  [ OK ] Hybrid: $cn is on the new certificate (Exchange Online checks this name on mail from on-premises)." }
        else {
            $m = "Hybrid: the new certificate does not contain $cn. Exchange Online checks the on-premises certificate by name (inbound connector TlsSenderCertificateName, outbound connector TlsDomain), so hybrid mail flow fails until those names are changed. Run tab 3, Step D (Exchange Online connectors) right after Step C, or rerun the Hybrid Configuration Wizard with 'Update Secure Mail Certificate for connectors'."
            if ($script:Unattended) { & $block "$m Unattended renewals never change names." } else { $Warnings.Add($m) }
        }
    }

    $ca = @()
    if ($Leaf) {
        $ch = New-Object System.Security.Cryptography.X509Certificates.X509Chain
        $ch.ChainPolicy.RevocationMode = [System.Security.Cryptography.X509Certificates.X509RevocationMode]::NoCheck
        foreach ($e in @($ExtraCerts)) { if ($e) { [void]$ch.ChainPolicy.ExtraStore.Add($e) } }
        try { [void]$ch.Build($Leaf); $ca = @($ch.ChainElements | Select-Object -Skip 1 | ForEach-Object { $_.Certificate }) } catch { }
        $ca += @($ExtraCerts | Where-Object { $_ -and $_.Thumbprint -ne $Leaf.Thumbprint })
    }
    $domains = @()
    try {
        $domains = @(Get-AcceptedDomain | Where-Object { "$($_.DomainType)" -eq 'Authoritative' -and "$($_.DomainName)" -notmatch '\*' } |
            ForEach-Object { "$($_.DomainName)".ToLowerInvariant() } | Where-Object { $_ -notmatch $script:LeInternalNamePattern } | Select-Object -First 20)
    }
    catch { Write-Log "Get-AcceptedDomain failed: $($_.Exception.Message)" WARN }
    $doh = $true
    foreach ($d in $domains) {
        $mx = @(Resolve-PublicName -Name $d -Type MX | Where-Object { $_.Type -eq 'MX' } | ForEach-Object { "$($_.NameExchange)".TrimEnd('.').ToLowerInvariant() } | Select-Object -Unique)
        foreach ($m in $mx) {
            $onNew = Test-HostCovered -HostName $m -CertNames $Names
            $onOld = $oldNames.Count -and (Test-HostCovered -HostName $m -CertNames $oldNames)
            if ($onOld -and -not $onNew) { & $block "MX $m ($d) is on the current certificate but not on the new one. Senders that enforce TLS (MTA-STS, DANE, partner TLS) would fail once port 25 serves the new certificate."; continue }
            if (-not $onNew) { continue }   # this MX is not these servers (e.g. Exchange Online Protection or a mail gateway)
            if (-not $Leaf -or -not $doh) { continue }
            $recs = Get-PublicTlsa "_25._tcp.$m"
            if ($null -eq $recs) { $doh = $false; & $out '  [INFO] DANE check skipped: no HTTPS access to dns.google or cloudflare-dns.com.'; continue }
            if (-not $recs.Count) { & $out "  [ OK ] MX $m ($d) is on the new certificate; no DANE TLSA records."; continue }
            if (@($recs | Where-Object { Test-TlsaMatch -Record $_ -Leaf $Leaf -CaCerts $ca }).Count) { & $out "  [ OK ] DANE: a TLSA record of _25._tcp.$m matches the new certificate." }
            else {
                $hash = ConvertTo-HexString ([System.Security.Cryptography.SHA256]::Create().ComputeHash((Get-CertSpki $Leaf)))
                & $block "DANE: no TLSA record of _25._tcp.$m matches the new certificate. Publish '_25._tcp.$m TLSA 3 1 1 $hash' next to the existing record and wait for its TTL before Step B/C, or senders that validate DANE (including Exchange Online) stop delivering mail for $d."
            }
        }
    }
    if (-not $domains) { & $out '  [INFO] No accepted domains to check MX/DANE for.' }
    & $out ''
}

# ---------------------------------------------------------------------------------------------
# Step 2 alternatives: a certificate that is already installed, or one Posh-ACME saved earlier
# ---------------------------------------------------------------------------------------------
# One entry per CA-issued certificate found on the selected servers (from the inventory).
function Get-InstalledCertChoices {
    if (-not $script:State.Inventory) { Update-Inventory }
    $rows = @($script:State.Inventory | Where-Object { $_.SelfSigned -ne 'True' })
    foreach ($g in $rows | Group-Object Thumbprint) {
        $r = $g.Group[0]
        $onIis = @($g.Group | Where-Object { ($_.Services -split ',') -contains 'IIS' } | ForEach-Object { $_.Server })
        [pscustomobject]@{
            Thumbprint = $r.Thumbprint; Subject = $r.Subject; Issuer = $r.Issuer; NotAfter = $r.NotAfter
            Domains    = @("$($r.Domains)" -split '\s*,\s*' | Where-Object { $_ })
            Servers    = @($g.Group | ForEach-Object { $_.Server }); IisServers = $onIis
            Label      = ('{0}  exp {1:yyyy-MM-dd}  {2}  on {3}{4}' -f $r.Subject, $r.NotAfter, $r.Thumbprint.Substring(0, [Math]::Min(8, $r.Thumbprint.Length)),
                ((@($g.Group | ForEach-Object { $_.Server })) -join ', '), $(if ($onIis) { "  [IIS: $($onIis -join ', ')]" } else { '' }))
        }
    }
}

function Update-InventoryAndInstalled { Update-Inventory; Update-InstalledCertList }

function Update-InstalledCertList {
    Assert-Exchange
    $choices = @(Get-InstalledCertChoices | Sort-Object @{ e = { [bool]$_.IisServers.Count }; Descending = $true }, @{ e = { $_.NotAfter }; Descending = $true })
    $script:InstalledChoices = $choices
    $script:ui.InstalledCertCombo.Items.Clear()
    foreach ($c in $choices) { [void]$script:ui.InstalledCertCombo.Items.Add($c.Label) }
    if ($choices) { $script:ui.InstalledCertCombo.SelectedIndex = 0 }
    Write-Log "Found $($choices.Count) CA-issued certificate(s) installed on the selected servers."
}

# Uses a certificate that is already in Exchange (e.g. issued earlier and already bound to IIS)
# as the "new" certificate - no PFX needed for Step B/C, Verify and Remove old.
function Invoke-UseInstalledCertificate {
    Assert-Exchange
    if (-not $script:InstalledChoices) { Update-InstalledCertList }
    $i = $script:ui.InstalledCertCombo.SelectedIndex
    if ($i -lt 0 -or $i -ge @($script:InstalledChoices).Count) { throw 'No installed CA-issued certificate found on the selected servers.' }
    $c = $script:InstalledChoices[$i]
    $servers = @(Get-SelectedServers)

    $script:ui.PfxPathBox.Text = ''
    $script:ui.PfxPasswordBox.Password = ''
    Reset-Validation

    $sb = New-Object System.Text.StringBuilder
    $out = { param([string]$t = '') [void]$sb.AppendLine($t) }
    $errors = New-Object System.Collections.Generic.List[string]
    $warnings = New-Object System.Collections.Generic.List[string]
    $days = [int][math]::Floor(([datetime]$c.NotAfter - (Get-Date)).TotalDays)
    $cn = if ("$($c.Subject)" -match '(?:^|,\s*)CN=([^,]+)') { $Matches[1].Trim().ToLowerInvariant() } else { $null }
    $names = @(@($c.Domains | ForEach-Object { "$_".ToLowerInvariant() }) + @($cn) | Where-Object { $_ } | Select-Object -Unique)

    & $out '=== INSTALLED CERTIFICATE (no PFX) ==='
    & $out "Subject     : $($c.Subject)"
    & $out "Issuer      : $($c.Issuer)"
    & $out "Thumbprint  : $($c.Thumbprint)"
    & $out ("Expires     : {0:yyyy-MM-dd}  ({1} days left)" -f $c.NotAfter, $days)
    & $out "Names       : $($names -join ', ')"
    & $out ''
    & $out '=== WHERE IT IS ==='
    foreach ($s in $servers) {
        $row = $script:State.Inventory | Where-Object { $_.Server -eq $s -and $_.Thumbprint -eq $c.Thumbprint } | Select-Object -First 1
        if ($row) { & $out ("  {0,-12} present, services: {1}" -f $s, $(if ($row.Services) { $row.Services } else { 'None' })) }
        else { & $out ("  {0,-12} NOT present - Step A copies it from {1} (needs an exportable private key)" -f $s, ($c.Servers -join ', ')) }
    }
    & $out ''

    if ([datetime]$c.NotAfter -lt (Get-Date)) { $errors.Add('Certificate is EXPIRED.') }
    elseif ($days -lt 30) { $warnings.Add("Certificate expires in $days days.") }
    if ("$($c.Issuer)" -match '\(STAGING\)|Fake LE|Pebble|\bTest\b|Staging') { $errors.Add('This is a STAGING/test certificate - clients do not trust it.') }

    $missing = @()
    if ($servers) {
        & $out '=== HOST NAMES USED BY EXCHANGE ==='
        foreach ($g in (@(Get-ExchangeHostNames -Servers $servers) | Group-Object Host | Sort-Object Name)) {
            $ok = Test-HostCovered -HostName $g.Name -CertNames $names
            & $out ("  [{0}] {1}" -f $(if ($ok) { ' OK ' } else { 'MISS' }), $g.Name)
            if (-not $ok) { $missing += $g.Name }
        }
        if ($missing) { $warnings.Add("Not covered by the certificate: $($missing -join ', ')") }
        & $out ''
        $x509 = ConvertTo-X509 (Get-ExchangeCertSafe -Server @($c.Servers)[0] -Thumbprint $c.Thumbprint)
        if (-not $x509) { & $out '(EKU and DANE checks skipped: the certificate data is not available from Exchange.)' }
        try { Add-MailFlowChecks -Report $sb -Warnings $warnings -Leaf $x509 -Names $names }
        catch { Write-Log "Mail flow checks failed: $($_.Exception.Message)" WARN }
    }

    & $out '=== RESULT ==='
    foreach ($e in $errors) { & $out "  ERROR: $e" }
    foreach ($w in $warnings) { & $out "  WARN : $w" }
    if (-not $errors.Count) {
        & $out '  Using this certificate. Next: tab 3 (Step B/C as needed), tab 4 Verify, tab 5 Remove old.'
        $script:State.Validated = $true
        $script:State.NewCert = [pscustomobject]@{ Subject = "$($c.Subject)"; Issuer = "$($c.Issuer)"; Thumbprint = "$($c.Thumbprint)"; NotAfter = $c.NotAfter }
        $script:State.NewThumb = "$($c.Thumbprint)"
        $script:State.NewNames = $names
        $script:State.PfxPath = $null
        $script:State.PfxPassword = $null
        $script:State.MissingHosts = $missing
        $script:State.Verified = @{}
    }
    $script:ui.ValidationBox.Text = $sb.ToString()
    if ($errors.Count) { Write-Log "Installed certificate $($c.Thumbprint) cannot be used: $($errors -join ' ')" ERROR; return }
    Write-Log "Using installed certificate $($c.Thumbprint) ($($c.Subject)) as the new certificate - no PFX needed." OK
    try { Update-ConnectorPreview } catch { Write-Log "Connector preview failed: $($_.Exception.Message)" WARN }
}

function Get-PoshAcmeHome {
    if ($env:POSHACME_HOME) {
        $h = [Environment]::ExpandEnvironmentVariables($env:POSHACME_HOME)
        if (Test-Path -LiteralPath $h) { return $h }
    }
    Join-Path $env:LOCALAPPDATA 'Posh-ACME'
}

# Finds certificates Posh-ACME saved earlier (fullchain.pfx next to order.json), newest first.
function Find-AcmeSavedCertificates {
    $root = Get-PoshAcmeHome
    if (-not (Test-Path -LiteralPath $root)) { return @() }
    foreach ($pfx in @(Get-ChildItem -LiteralPath $root -Filter 'fullchain.pfx' -Recurse -File -ErrorAction SilentlyContinue)) {
        $orderFile = Join-Path $pfx.DirectoryName 'order.json'
        $pw = ''; $main = $pfx.Directory.Name; $expires = $null
        if (Test-Path -LiteralPath $orderFile) {
            try {
                $o = Get-Content -LiteralPath $orderFile -Raw | ConvertFrom-Json
                if ($o.PfxPassB64U) {
                    $b = "$($o.PfxPassB64U)".Replace('-', '+').Replace('_', '/')
                    switch ($b.Length % 4) { 2 { $b += '==' } 3 { $b += '=' } }
                    $pw = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($b))
                }
                elseif ($o.PfxPass) { $pw = "$($o.PfxPass)" }
                if ($o.MainDomain) { $main = "$($o.MainDomain)" }
                if ($o.CertExpires) { $expires = [datetime]::Parse("$($o.CertExpires)", [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AdjustToUniversal) }
            }
            catch { }
        }
        # Thumbprint from cert.cer (public certificate only - no private key is read or stored).
        $thumb = $null
        $cer = Join-Path $pfx.DirectoryName 'cert.cer'
        if (Test-Path -LiteralPath $cer) {
            try { $thumb = (New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 (, [IO.File]::ReadAllBytes($cer))).Thumbprint } catch { }
        }
        [pscustomobject]@{ Path = $pfx.FullName; Password = $pw; MainDomain = $main; Expires = $expires; Written = $pfx.LastWriteTime; Thumbprint = $thumb
            Server = (Split-Path (Split-Path (Split-Path $pfx.DirectoryName -Parent) -Parent) -Leaf) }
    }
}

function Invoke-LoadAcmeSaved {
    $found = @(Find-AcmeSavedCertificates | Sort-Object Written -Descending)
    if (-not $found) { throw "No certificate saved by Posh-ACME was found under $(Get-PoshAcmeHome) for $env:USERNAME. If it was issued under another Windows account, run the tool as that user, or use the installed certificate instead." }
    foreach ($f in $found) { Write-Log ("Posh-ACME certificate: {0}  ({1}, saved {2:yyyy-MM-dd HH:mm}{3})  {4}" -f $f.MainDomain, $f.Server, $f.Written, $(if ($f.Expires) { ", expires {0:yyyy-MM-dd}" -f $f.Expires } else { '' }), $f.Path) }
    $pick = $found[0]
    $script:ui.PfxPathBox.Text = $pick.Path
    $script:ui.PfxPasswordBox.Password = $pick.Password
    Write-Log "Loaded the newest Posh-ACME certificate ($($pick.MainDomain), $($pick.Server)). Validating..." OK
    Invoke-ValidatePfx
}

# ---------------------------------------------------------------------------------------------
# Step 2: validate PFX
# ---------------------------------------------------------------------------------------------
function Reset-Validation {
    if ($script:State.Validated) { Write-Log 'PFX path or password changed - validation reset, please validate again.' WARN }
    $script:State.Validated = $false
    $script:State.NewCert = $null
    $script:State.NewThumb = $null
    $script:State.BlockingIssues = @()
}

function Invoke-ValidatePfx {
    $path = $script:ui.PfxPathBox.Text.Trim().Trim('"')
    if (-not $path -or -not (Test-Path -LiteralPath $path)) { throw "PFX file not found: '$path'" }
    $pw = $script:ui.PfxPasswordBox.SecurePassword
    Reset-Validation

    $sb = New-Object System.Text.StringBuilder
    $errors = New-Object System.Collections.Generic.List[string]
    $warnings = New-Object System.Collections.Generic.List[string]
    $out = { param([string]$t = '') [void]$sb.AppendLine($t) }

    try { $certs = @(Read-PfxFile -Path $path -Password $pw) }
    catch { throw "Could not open PFX (wrong password or damaged file): $($_.Exception.Message)" }
    $leaf = $certs | Where-Object { $_.HasPrivateKey } | Select-Object -First 1
    if (-not $leaf) { throw 'The PFX contains no certificate with a private key - Exchange cannot use it.' }
    $others = @($certs | Where-Object { $_.Thumbprint -ne $leaf.Thumbprint })

    $sanNames = Get-CertSanNames $leaf
    $cn = $leaf.GetNameInfo([System.Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $false)
    $allNames = @($sanNames)
    if ($cn -and ($allNames -notcontains $cn.ToLowerInvariant())) { $allNames += $cn.ToLowerInvariant() }
    $daysLeft = [int][math]::Floor(($leaf.NotAfter - (Get-Date)).TotalDays)

    & $out '=== CERTIFICATE ==='
    & $out "File        : $path"
    & $out "Subject     : $($leaf.Subject)"
    & $out "Issuer      : $($leaf.Issuer)"
    & $out "Thumbprint  : $($leaf.Thumbprint)"
    & $out ("Valid       : {0:yyyy-MM-dd} -> {1:yyyy-MM-dd}  ({2} days left)" -f $leaf.NotBefore, $leaf.NotAfter, $daysLeft)
    try { & $out ("Key         : {0} {1} bit" -f $leaf.PublicKey.Oid.FriendlyName, $leaf.PublicKey.Key.KeySize) }
    catch { & $out ("Key         : {0}" -f $leaf.PublicKey.Oid.FriendlyName) }
    & $out "Private key : present"
    & $out "Chain certs in PFX: $($others.Count)"
    & $out "SAN names   : $($sanNames -join ', ')"
    & $out ''

    if ($leaf.Issuer -match '\(STAGING\)|Fake LE|Pebble|\bTest\b|Staging' -or @($script:State.StagingThumbs) -contains $leaf.Thumbprint) {
        $errors.Add('This is a STAGING/test certificate - clients do not trust it. Request it again from a production provider.')
    }
    if ($leaf.NotAfter -lt (Get-Date)) { $errors.Add('Certificate is EXPIRED.') }
    elseif ($leaf.NotBefore -gt (Get-Date)) { $errors.Add("Certificate is not valid yet (NotBefore $($leaf.NotBefore)).") }
    elseif ($daysLeft -lt 30) { $warnings.Add("Certificate expires in $daysLeft days.") }
    if (-not $sanNames) { $warnings.Add('Certificate has no Subject Alternative Names - modern clients ignore the CN.') }

    $eku = $leaf.Extensions | Where-Object { $_.Oid.Value -eq '2.5.29.37' } | Select-Object -First 1
    if ($eku) {
        $ekuOids = @($eku.EnhancedKeyUsages | ForEach-Object { $_.Value })
        if ($ekuOids -notcontains '1.3.6.1.5.5.7.3.1') { $errors.Add('Certificate lacks the Server Authentication EKU (1.3.6.1.5.5.7.3.1).') }
    }

    $chain = New-Object System.Security.Cryptography.X509Certificates.X509Chain
    $chain.ChainPolicy.RevocationMode = [System.Security.Cryptography.X509Certificates.X509RevocationMode]::NoCheck
    foreach ($o in $others) { [void]$chain.ChainPolicy.ExtraStore.Add($o) }
    if ($chain.Build($leaf)) { & $out 'Chain       : builds to a trusted root on this server' }
    else {
        $st = ($chain.ChainStatus | ForEach-Object { $_.StatusInformation.Trim() }) -join '; '
        $warnings.Add("Chain does not build to a trusted root on this server: $st")
    }
    & $out ''

    $script:State.MissingHosts = @()
    $servers = Get-SelectedServers
    if ((Test-ExchangeAvailable) -and $servers) {
        & $out "=== HOST NAMES USED BY EXCHANGE ($($servers -join ', ')) ==="
        $hosts = @(Get-ExchangeHostNames -Servers $servers)
        $missing = New-Object System.Collections.Generic.List[string]
        foreach ($g in ($hosts | Group-Object Host | Sort-Object Name)) {
            $covered = Test-HostCovered -HostName $g.Name -CertNames $allNames
            $src = (@($g.Group | ForEach-Object { "$($_.Server):$($_.Source)" } | Select-Object -Unique) -join ', ')
            & $out ("  [{0}] {1,-35} {2}" -f $(if ($covered) { ' OK ' } else { 'MISS' }), $g.Name, $src)
            if (-not $covered) { $missing.Add($g.Name) }
        }
        if (-not $hosts) { $warnings.Add('No InternalUrl/ExternalUrl values found on the virtual directories.') }
        $script:State.MissingHosts = $missing.ToArray()
        if ($missing.Count) { $warnings.Add("Not covered by the certificate: $($missing -join ', ') - clients using these names will get certificate errors.") }
        $internalOnly = @($missing | Where-Object { $_ -match '\.(local|lan|internal|corp|intra)$' -or $_ -notmatch '\.' })
        if ($internalOnly) { $warnings.Add("Public CAs cannot issue certificates for $($internalOnly -join ', '). Point those InternalUrl values at a public name on the certificate (split DNS), e.g. Set-WebServicesVirtualDirectory -Identity '<server>\EWS (Default Web Site)' -InternalUrl https://mail.<domain>/EWS/Exchange.asmx") }

        try {
            foreach ($d in @(Get-AcceptedDomain)) {
                $ad = "autodiscover.$($d.DomainName)".ToLowerInvariant()
                if ($ad -notlike '*.*.*' -or $ad -like '*.local') { continue }
                if (-not (Test-HostCovered -HostName $ad -CertNames $allNames)) {
                    & $out "  [INFO] $ad not on certificate (fine if Autodiscover uses SRV records or another name)"
                }
            }
        }
        catch { Write-Log "Get-AcceptedDomain failed: $($_.Exception.Message)" WARN }
        & $out ''

        & $out '=== CURRENT CERTIFICATES ON THE SERVERS ==='
        if (-not $script:State.Inventory) { Update-Inventory }
        $inv = @($script:State.Inventory | Where-Object { $servers -contains $_.Server })
        foreach ($r in ($inv | Where-Object { $_.Services -match 'IIS' })) {
            & $out ("  {0,-10} IIS cert {1}  {2}  exp {3:yyyy-MM-dd}  self-signed={4}" -f $r.Server, $r.Thumbprint, $r.Subject, $r.NotAfter, $r.SelfSigned)
        }
        foreach ($s in $servers) {
            if ($inv | Where-Object { $_.Server -eq $s -and $_.Thumbprint -eq $leaf.Thumbprint }) {
                & $out "  $s already has the new certificate imported."
            }
        }
        if ($script:State.AuthThumb -eq $leaf.Thumbprint) { $warnings.Add('The new certificate is the current Auth (OAuth) certificate?!') }
        & $out ''

        & $out '=== CONNECTORS WITH TlsCertificateName ==='
        $oldCerts = @($inv | Where-Object { $_.SelfSigned -ne 'True' -and $_.Thumbprint -ne $leaf.Thumbprint })
        $conns = @(Get-ConnectorTlsReport -Servers $servers -NewIssuer $leaf.Issuer -NewSubject $leaf.Subject -OldCerts $oldCerts)
        if (-not $conns) { & $out '  None - no connector pins a certificate. Nothing to update.' }
        foreach ($c in $conns) {
            & $out ("  {0} connector '{1}'" -f $c.Type, $c.Identity)
            & $out ("      TlsCertificateName: {0}" -f $c.Tls)
            & $out ("      {0}" -f $c.Status)
            if (-not $c.MatchesNew) { & $out ("      Fix (tab 3, Step C does this for you): {0}" -f $c.FixCommand) }
        }
        if ($conns | Where-Object { $_.Status -like 'ACTION*' }) { $warnings.Add('One or more connectors pin the OLD certificate - see the connector section.') }
        & $out ''
        try { Add-MailFlowChecks -Report $sb -Warnings $warnings -Leaf $leaf -ExtraCerts $others -Names $allNames }
        catch { Write-Log "Mail flow checks failed: $($_.Exception.Message)" WARN }
    }
    else {
        & $out '(Exchange not available or no server selected - host name and connector checks skipped.)'
        $warnings.Add('Exchange checks were skipped.')
    }

    & $out '=== RESULT ==='
    foreach ($e in $errors) { & $out "  ERROR: $e" }
    foreach ($w in $warnings) { & $out "  WARN : $w" }
    if (-not $errors.Count) {
        & $out ('  Certificate can be imported.' + $(if ($warnings.Count) { ' Review the warnings first.' } else { '' }))
        $script:State.Validated = $true
        $script:State.NewCert = $leaf
        $script:State.NewThumb = $leaf.Thumbprint
        $script:State.NewNames = $allNames
        $script:State.PfxPath = $path
        $script:State.PfxPassword = $pw
        $script:State.Verified = @{}
    }
    else { & $out '  Certificate is NOT usable - fix the errors above.' }

    $report = $sb.ToString()
    $script:ui.ValidationBox.Text = $report
    foreach ($l in ($report -split "`r?`n")) { if ($l) { Add-Content -LiteralPath $script:LogFile -Value "    | $l" -Encoding UTF8 } }
    if ($errors.Count) { Write-Log "Validation FAILED: $($errors -join ' ')" ERROR }
    else {
        Write-Log ("Validation passed for {0} ({1} warning(s))." -f $leaf.Thumbprint, $warnings.Count) OK
        if ((Test-ExchangeAvailable) -and (Get-SelectedServers)) {
            try { Update-ConnectorPreview } catch { Write-Log "Connector preview failed: $($_.Exception.Message)" WARN }
        }
    }
}

# ---------------------------------------------------------------------------------------------
# Step 3: import + enable
# ---------------------------------------------------------------------------------------------
# Step A when the certificate came from Exchange instead of a PFX: export it from a server that has it
# (needs an exportable private key) and import it on the selected servers that do not.
function Copy-InstalledCertificate {
    param([string[]]$Servers, [bool]$Exportable, [string]$Thumbprint)
    $thumb = if ($Thumbprint) { $Thumbprint } else { $script:State.NewThumb }
    $have = @(); $need = @()
    foreach ($s in $Servers) { if (Get-ExchangeCertSafe -Server $s -Thumbprint $thumb) { $have += $s } else { $need += $s } }
    if (-not $need) { Write-Log "Certificate $thumb is already on all selected servers - nothing to import. Continue with Step B / Step C." OK; return }
    if (-not $have) {
        $others = @($script:State.Servers.Keys | Where-Object { $_ -notin $Servers -and (Get-ExchangeCertSafe -Server $_ -Thumbprint $thumb) })
        $have = $others
    }
    $src = $null
    foreach ($s in $have) { $c = Get-ExchangeCertSafe -Server $s -Thumbprint $thumb; if ($c -and "$($c.PrivateKeyExportable)" -eq 'True') { $src = $s; break } }
    if (-not $src) {
        throw ("Certificate $thumb is missing on $($need -join ', ') and cannot be copied: its private key is not exportable on $($have -join ', '). " +
            'Load the original PFX instead (button "Load last Let''s Encrypt/ACME certificate" on tab 2, or Browse).')
    }
    Write-Log "Will copy certificate $thumb from $src to $($need -join ', ')."
    Invoke-Step "Export-ExchangeCertificate -Server $src -Thumbprint $thumb -BinaryEncoded -Password <random>; Import-ExchangeCertificate on $($need -join ', ')" {
        $pw = New-RandomSecurePassword
        $exp = Export-ExchangeCertificate -Server $src -Thumbprint $thumb -BinaryEncoded -Password $pw -ErrorAction Stop
        $bytes = if ($exp -is [byte[]]) { $exp } else { [byte[]]$exp.FileData }
        if (-not $bytes -or $bytes.Length -lt 100) { throw "Export from $src returned no data." }
        foreach ($s in $need) {
            try {
                Import-ExchangeCertificate -Server $s -FileData $bytes -Password $pw -PrivateKeyExportable:$Exportable -ErrorAction Stop | Out-Null
                if (Get-ExchangeCertSafe -Server $s -Thumbprint $thumb) { Write-Log "${s}: certificate copied from $src." OK }
                else { Write-Log "${s}: import returned no error, but the certificate is not visible." ERROR }
            }
            catch { Write-Log "${s}: import FAILED: $($_.Exception.Message)" ERROR }
        }
    }
    if (-not (Test-DryRun)) { Update-Inventory }
}

function Invoke-ImportCertificate {
    Assert-Exchange; Assert-Validated
    $servers = Get-SelectedServers
    if (-not $servers) { throw 'Select at least one server on tab 1.' }
    $thumb = $script:State.NewThumb
    $exportable = [bool]$script:ui.ExportableCheck.IsChecked
    $msg = "Import certificate`n  $($script:State.NewCert.Subject)`n  Thumbprint $thumb`n`ninto: $($servers -join ', ')"
    if ($script:State.MissingHosts.Count) { $msg += "`n`nWARNING: the certificate does NOT cover: $($script:State.MissingHosts -join ', ')" }
    if (Test-DryRun) { $msg += "`n`n(DRY RUN - nothing will be changed)" }
    if (-not (Confirm-Action $msg 'Import certificate')) { Write-Log 'Import cancelled.' WARN; return }

    if (-not $script:State.PfxPath) {
        Copy-InstalledCertificate -Servers $servers -Exportable $exportable
        return
    }
    $bytes = [System.IO.File]::ReadAllBytes($script:State.PfxPath)
    $pw = $script:State.PfxPassword
    foreach ($s in $servers) {
        try {
            if (Get-ExchangeCertSafe -Server $s -Thumbprint $thumb) { Write-Log "${s}: certificate $thumb already present - import skipped." OK; continue }
            Invoke-Step "Import-ExchangeCertificate -Server $s -FileData <$($bytes.Length) bytes of $($script:State.PfxPath)> -Password <hidden> -PrivateKeyExportable:`$$exportable" {
                Import-ExchangeCertificate -Server $s -FileData $bytes -Password $pw -PrivateKeyExportable:$exportable -ErrorAction Stop | Out-Null
                $check = Get-ExchangeCertSafe -Server $s -Thumbprint $thumb
                if (-not $check) { throw 'Import returned no error, but the certificate is not visible on the server.' }
                Write-Log "${s}: imported. Services: $((Get-ServiceList $check) -join ',')" OK
            }
        }
        catch { Write-Log "${s}: import FAILED: $($_.Exception.Message)" ERROR }
    }
    if (-not (Test-DryRun)) { Update-Inventory }
}

function Invoke-EnableCertificate {
    Assert-Exchange; Assert-Validated
    $servers = Get-SelectedServers
    if (-not $servers) { throw 'Select at least one server on tab 1.' }
    $thumb = $script:State.NewThumb
    $replaceInternal = [bool]$script:ui.ReplaceInternalCheck.IsChecked
    $popImap = [bool]$script:ui.PopImapCheck.IsChecked
    $services = @('IIS', 'SMTP') + @(if ($popImap) { 'POP', 'IMAP' })
    # A POP/IMAP name entered on tab 3 must be on the certificate - checked before anything changes.
    if ($popImap -and $script:ui.PopImapNameBox -and $script:ui.PopImapNameBox.Text.Trim()) { $null = Get-PopImapTarget -Server $servers[0] }

    if (-not (Test-DryRun)) {
        $notImported = @($servers | Where-Object { -not (Get-ExchangeCertSafe -Server $_ -Thumbprint $thumb) })
        if ($notImported) { throw "Certificate is not imported on: $($notImported -join ', '). Run step A first." }
    }
    $msg = "Enable certificate $thumb for $($services -join ' + ') on: $($servers -join ', ')`n`n" +
    "- The HTTPS binding of the Default Web Site (443) switches to the new certificate immediately.`n" +
    "- The Exchange Back End site (444) is not touched.`n" +
    "- Internal transport certificate: $(if ($replaceInternal) { 'WILL BE REPLACED' } else { 'kept (restored if Exchange replaces it)' })`n" +
    $(if ($popImap) { "- POP3/IMAP4: X509CertificateName is set to a name on the certificate if needed, and the POP/IMAP services are restarted.`n" } else { '' }) +
    "- The old certificate stays on the servers. The current configuration is saved first (tab 3, Roll back)."
    if (Test-DryRun) { $msg += "`n`n(DRY RUN - nothing will be changed)" }
    if (-not (Confirm-Action $msg 'Enable certificate')) { Write-Log 'Enable cancelled.' WARN; return }
    try { Save-ChangeSnapshot -Before 'StepB' } catch { Write-Log "Could not save the rollback snapshot: $($_.Exception.Message)" WARN }

    foreach ($s in $servers) {
        try {
            $before = "$((Get-TransportService -Identity $s).InternalTransportCertificateThumbprint)"
            Write-Log "${s}: internal transport certificate before: $before"
            $popImapBefore = @()
            if ($popImap) { $cur = Get-ExchangeCertSafe -Server $s -Thumbprint $thumb; if ($cur) { $popImapBefore = @(Get-ServiceList $cur) } }
            $popImapNew = $popImap -and -not (($popImapBefore -contains 'POP') -and ($popImapBefore -contains 'IMAP'))
            Invoke-Step "Enable-ExchangeCertificate -Server $s -Thumbprint $thumb -Services $($services -join ',') -Force" {
                Enable-ExchangeCertificate -Server $s -Thumbprint $thumb -Services $services -Force -ErrorAction Stop
            }
            if ($popImap) { Set-PopImapCertificateName -Server $s -ServicesChanged $popImapNew }
            if (Test-DryRun) {
                if (-not $replaceInternal) { Write-Log "[DRY RUN] ${s}: would restore internal transport certificate to $before if Enable-ExchangeCertificate replaced it." CMD }
                continue
            }
            $after = "$((Get-TransportService -Identity $s).InternalTransportCertificateThumbprint)"
            if ($after -eq $before) { Write-Log "${s}: internal transport certificate unchanged ($after)." OK }
            elseif ($replaceInternal) { Write-Log "${s}: internal transport certificate replaced: $before -> $after (as requested)." WARN }
            elseif ($before) {
                Invoke-Step "Set-TransportService -Identity $s -InternalTransportCertificateThumbprint $before   # restore" {
                    Set-TransportService -Identity $s -InternalTransportCertificateThumbprint $before -ErrorAction Stop
                }
                $now = "$((Get-TransportService -Identity $s).InternalTransportCertificateThumbprint)"
                if ($now -eq $before) { Write-Log "${s}: internal transport certificate restored to $before." OK }
                else { Write-Log "${s}: internal transport certificate is $now, expected $before - check manually." ERROR }
            }
            $c = Get-ExchangeCertSafe -Server $s -Thumbprint $thumb
            Write-Log "${s}: new certificate services now: $((Get-ServiceList $c) -join ',')" OK
        }
        catch { Write-Log "${s}: enable FAILED: $($_.Exception.Message)" ERROR }
    }
    if (-not (Test-DryRun)) {
        Update-Inventory
        Write-Log 'Next: tab 3 Step C (SMTP connectors), then tab 4 (Verify).' INFO
    }
}

# POP3/IMAP4 pick their certificate by X509CertificateName: point it at a name on the new certificate, then restart.
# Host names POP/IMAP clients are told to use on a server (ExternalConnectionSettings / InternalConnectionSettings,
# e.g. "mail.contoso.com:995:SSL"). Live objects have .Hostname, deserialized ones are strings.
function Get-PopImapHosts {
    param([string]$Server)
    $hosts = foreach ($kind in 'Pop', 'Imap') {
        try { $st = & "Get-${kind}Settings" -Server $Server -ErrorAction Stop } catch { continue }
        foreach ($cs in @(@($st.ExternalConnectionSettings) + @($st.InternalConnectionSettings))) {
            if (-not $cs) { continue }
            $h = if ($cs.PSObject.Properties['Hostname'] -and "$($cs.Hostname)") { "$($cs.Hostname)" } else { ("$cs" -split ':')[0] }
            if ($h.Trim()) { $h.Trim().ToLowerInvariant() }
        }
    }
    @($hosts | Select-Object -Unique)
}

# The X509CertificateName for POP/IMAP: the name entered on tab 3; else a host from the POP/IMAP connection
# settings that is on the certificate; else the current name if it is on the certificate; else the first
# non-wildcard name; else mail.<domain> from a wildcard (warned - enter the real name on tab 3).
function Get-PopImapTarget {
    param([string]$Server, [string]$Current)
    $names = @($script:State.NewNames)
    $typed = if ($script:ui -and $script:ui.PopImapNameBox) { $script:ui.PopImapNameBox.Text.Trim().ToLowerInvariant() } else { '' }
    if ($typed) {
        if ($typed -match '\*') { throw "POP/IMAP name '$typed': enter the host name clients use, not a wildcard." }
        if (-not (Test-HostCovered -HostName $typed -CertNames $names)) { throw "POP/IMAP name '$typed' is not on the new certificate ($($names -join ', '))." }
        return [pscustomobject]@{ Name = $typed; Source = 'entered on tab 3' }
    }
    foreach ($h in @(Get-PopImapHosts -Server $Server)) {
        if (Test-HostCovered -HostName $h -CertNames $names) { return [pscustomobject]@{ Name = $h; Source = 'POP/IMAP connection settings' } }
    }
    if ($Current -and (Test-HostCovered -HostName $Current -CertNames $names)) { return [pscustomobject]@{ Name = $Current.ToLowerInvariant(); Source = 'current setting' } }
    $plain = @($names | Where-Object { $_ -notmatch '\*' } | Select-Object -First 1)[0]
    if ($plain) { return [pscustomobject]@{ Name = "$plain".ToLowerInvariant(); Source = 'first name on the certificate' } }
    $guess = ("$(@($names)[0])" -replace '^\*\.', 'mail.').ToLowerInvariant()
    Write-Log "POP/IMAP on ${Server}: the certificate has only wildcard names and no POP/IMAP connection setting names a host - using $guess. If clients use another name, enter it on tab 3." WARN
    [pscustomobject]@{ Name = $guess; Source = 'guessed from the wildcard' }
}

function Set-PopImapCertificateName {
    param([string]$Server, [bool]$ServicesChanged = $true)   # ServicesChanged: the new certificate was just enabled for POP/IMAP
    $names = @($script:State.NewNames)
    $changed = $false
    foreach ($kind in 'Pop', 'Imap') {
        try { $cur = "$((& "Get-${kind}Settings" -Server $Server -ErrorAction Stop).X509CertificateName)" }
        catch { Write-Log "${Server}: Get-${kind}Settings failed: $($_.Exception.Message)" WARN; continue }
        $t = Get-PopImapTarget -Server $Server -Current $cur
        $keep = $cur -and (($cur.ToLowerInvariant() -eq $t.Name) -or ($t.Source -ne 'entered on tab 3' -and (Test-HostCovered -HostName $cur -CertNames $names)))
        if ($keep) { Write-Log "${Server}: ${kind} X509CertificateName $cur is on the new certificate." OK; continue }
        Write-Log "Rollback for ${Server} ${kind}: Set-${kind}Settings -Server $Server -X509CertificateName $(if ($cur) { $cur } else { '$null' })"
        Invoke-Step "Set-${kind}Settings -Server $Server -X509CertificateName $($t.Name)   ($($t.Source))" { & "Set-${kind}Settings" -Server $Server -X509CertificateName $t.Name -ErrorAction Stop }
        $changed = $true
    }
    if (-not $changed -and -not $ServicesChanged) {
        Write-Log "${Server}: POP/IMAP already use the new certificate - services not restarted."
        return
    }
    $fqdn = Get-ServerFqdn $Server
    Invoke-Step "Restart the running POP3/IMAP4 services on $fqdn" {
        foreach ($svc in @(Get-Service -ComputerName $fqdn -Name MSExchangePOP3, MSExchangePOP3BE, MSExchangeIMAP4, MSExchangeIMAP4BE -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Running' })) {
            try { $svc | Restart-Service -Force -ErrorAction Stop; Write-Log "${Server}: restarted $($svc.Name)." OK }
            catch { Write-Log "${Server}: could not restart $($svc.Name): $($_.Exception.Message)" WARN }
        }
    }
    if (-not $changed) { Write-Log "${Server}: POP/IMAP certificate names unchanged." }
}

# ---------------------------------------------------------------------------------------------
# Step 4: verify
# ---------------------------------------------------------------------------------------------
function Invoke-Verify {
    Assert-Exchange; Assert-Validated
    $servers = Get-SelectedServers
    if (-not $servers) { throw 'Select at least one server on tab 1.' }
    $thumb = $script:State.NewThumb
    $sni = @($script:State.NewNames | Where-Object { $_ -notmatch '\*' } | Select-Object -First 1)[0]
    if (-not $sni) { $sni = ($script:State.NewNames | Select-Object -First 1) -replace '^\*\.', 'mail.' }
    $rows = New-Object System.Collections.Generic.List[object]
    $addRow = { param($srv, $check, $result, $detail) $rows.Add([pscustomobject]@{ Server = $srv; Check = $check; Result = $result; Detail = $detail }); Write-Log ("{0}: {1} = {2} - {3}" -f $srv, $check, $result, $detail) $(if ($result -eq 'FAIL') { 'ERROR' } elseif ($result -eq 'PASS') { 'OK' } else { 'INFO' }) }

    foreach ($s in $servers) {
        $fqdn = $script:State.Servers[$s].Fqdn
        $exOk = $false; $httpsOk = $false

        $c = Get-ExchangeCertSafe -Server $s -Thumbprint $thumb
        if (-not $c) { & $addRow $s 'Exchange: certificate present' 'FAIL' 'Not imported on this server' }
        else {
            $svc = Get-ServiceList $c
            $exOk = ($svc -contains 'IIS') -and ($svc -contains 'SMTP')
            & $addRow $s 'Exchange: services' $(if ($exOk) { 'PASS' } else { 'FAIL' }) ("Services = {0}" -f ($svc -join ','))
        }

        try {
            $r = Get-RemoteTlsCertificate -HostName $fqdn -Port 443 -SniName $sni
            $httpsOk = ($r.Thumbprint -eq $thumb)
            $detail = "Served $($r.Thumbprint) ($($r.Subject), exp $($r.NotAfter.ToString('yyyy-MM-dd')), $($r.Protocol))"
            if (-not $httpsOk) { $detail += ' - IIS still serves another certificate. Check the Default Web Site 443 binding; if correct, run "iisreset /noforce" on the server in a quiet period.' }
            & $addRow $s "HTTPS ${fqdn}:443" $(if ($httpsOk) { 'PASS' } else { 'FAIL' }) $detail
        }
        catch { & $addRow $s "HTTPS ${fqdn}:443" 'FAIL' $_.Exception.Message }

        try {
            $r = Get-RemoteTlsCertificate -HostName $fqdn -Port 25 -SniName $fqdn -StartTls
            $pinnedNew = $false
            try {
                $pinnedNew = [bool](@(Get-ReceiveConnector -Server $s) | Where-Object {
                        (Test-FrontendConnector $_ '25') -and (Test-TlsNameMatches "$($_.TlsCertificateName)" $script:State.NewCert.Issuer $script:State.NewCert.Subject) })
            }
            catch { }
            if ($r.Thumbprint -eq $thumb) { & $addRow $s "SMTP ${fqdn}:25 STARTTLS" 'PASS' "Served new certificate ($($r.Protocol))" }
            elseif ($pinnedNew) {
                & $addRow $s "SMTP ${fqdn}:25 STARTTLS" 'FAIL' ("Served $($r.Thumbprint) ($($r.Subject)), but Default Frontend is pinned to the new certificate. Transport reloads connector settings after a few minutes - verify again; if it persists, restart MSExchangeFrontEndTransport in a quiet period.")
            }
            else {
                & $addRow $s "SMTP ${fqdn}:25 STARTTLS" 'INFO' ("Served $($r.Thumbprint) ($($r.Subject)). Default Frontend is not pinned to the new certificate, so Exchange offers the certificate matching the connector FQDN (usually self-signed). Use tab 3, Step C to pin the new certificate for internet senders.")
            }
        }
        catch { & $addRow $s "SMTP ${fqdn}:25 STARTTLS" 'INFO' "Could not probe: $($_.Exception.Message)" }

        # POP3S / IMAPS only when the new certificate is enabled for them (informational, like SMTP).
        foreach ($mp in @(@{ Svc = 'POP'; Port = 995; Cmd = 'Get-PopSettings' }, @{ Svc = 'IMAP'; Port = 993; Cmd = 'Get-ImapSettings' })) {
            if (-not $c -or (Get-ServiceList $c) -notcontains $mp.Svc) { continue }
            $check = "$($mp.Svc) ${fqdn}:$($mp.Port)"
            try {
                $r = Get-RemoteTlsCertificate -HostName $fqdn -Port $mp.Port -SniName $sni
                if ($r.Thumbprint -eq $thumb) { & $addRow $s $check 'PASS' "Served new certificate ($($r.Protocol))" }
                else { & $addRow $s $check 'FAIL' "Served $($r.Thumbprint) ($($r.Subject)) - check X509CertificateName ($($mp.Cmd)) and restart the service." }
            }
            catch { & $addRow $s $check 'INFO' "Could not probe (service stopped?): $($_.Exception.Message)" }
        }

        try {
            $it = "$((Get-TransportService -Identity $s).InternalTransportCertificateThumbprint)"
            & $addRow $s 'Internal transport cert' 'INFO' $(if ($it -eq $thumb) { "Now the NEW certificate ($it)" } else { "Unchanged: $it" })
        }
        catch { & $addRow $s 'Internal transport cert' 'INFO' $_.Exception.Message }

        $script:State.Verified[$s] = ($exOk -and $httpsOk)
    }

    $extra = @($script:ui.ExtraEndpointsBox.Text -split '[,;\s]+' | Where-Object { $_ })
    foreach ($ep in $extra) {
        $h = $ep; $p = 443
        if ($ep -match '^(.+):(\d+)$') { $h = $Matches[1]; $p = [int]$Matches[2] }
        try {
            $r = Get-RemoteTlsCertificate -HostName $h -Port $p -SniName $h
            $ok = ($r.Thumbprint -eq $thumb)
            # Extended Protection (default since Exchange 2019 CU14 / SE) binds Windows authentication to the TLS
            # certificate: a load balancer that re-encrypts with a different certificate breaks Outlook/EWS sign-in.
            & $addRow '(endpoint)' "TLS ${h}:$p" $(if ($ok) { 'PASS' } else { 'FAIL' }) ("Served $($r.Thumbprint) ($($r.Subject))" + $(if (-not $ok) { ' - NOT the new certificate. A load balancer or reverse proxy that terminates TLS needs the new certificate too. With Extended Protection (on by default since Exchange 2019 CU14 / SE), a different certificate on the load balancer breaks Windows authentication for Outlook, EWS and ActiveSync.' } else { '' }))
        }
        catch { & $addRow '(endpoint)' "TLS ${h}:$p" 'FAIL' $_.Exception.Message }
    }

    $script:ui.VerifyGrid.ItemsSource = (ConvertTo-DataTable $rows.ToArray() @('Server', 'Check', 'Result', 'Detail')).DefaultView
    $passed = @($servers | Where-Object { $script:State.Verified[$_] })
    Write-Log ("Verification: {0} of {1} server(s) passed (Exchange services + HTTPS)." -f $passed.Count, $servers.Count) $(if ($passed.Count -eq $servers.Count) { 'OK' } else { 'WARN' })
}

# ---------------------------------------------------------------------------------------------
# Step 5: remove old certificate
# ---------------------------------------------------------------------------------------------
function Update-OldCandidates {
    param([switch]$PassThru)
    Assert-Exchange; Assert-Validated
    $servers = Get-SelectedServers
    Update-Inventory
    $cands = @($script:State.Inventory | Where-Object { $servers -contains $_.Server -and $_.SelfSigned -ne 'True' -and $_.Thumbprint -ne $script:State.NewThumb })
    $conns = @(Get-ConnectorTlsReport -Servers $servers -NewIssuer $script:State.NewCert.Issuer -NewSubject $script:State.NewCert.Subject -OldCerts $cands)
    $rows = foreach ($c in $cands) {
        $blockers = @()
        if (-not $script:State.Verified[$c.Server]) { $blockers += 'server not verified on tab 4' }
        if ($c.Thumbprint -eq $script:State.AuthThumb) { $blockers += 'is the Auth certificate' }
        if (@($script:State.AuthOtherThumbs) -contains $c.Thumbprint) { $blockers += 'is the previous/next Auth certificate (Get-AuthConfig)' }
        if ($c.Thumbprint -eq $script:State.Servers[$c.Server].InternalTransportThumb) { $blockers += 'is the internal transport certificate' }
        if ($c.Services -match 'IIS') { $blockers += 'still bound to IIS' }
        $pinned = @($conns | Where-Object { -not $_.MatchesNew -and ($_.OldThumbprints -split ',') -contains $c.Thumbprint })
        if ($pinned) { $blockers += ('pinned by connector(s): ' + (($pinned | ForEach-Object { $_.Identity }) -join '; ')) }
        [pscustomobject]@{
            Server = $c.Server; Thumbprint = $c.Thumbprint; Subject = $c.Subject; NotAfter = $c.NotAfter
            Services = $c.Services; Removable = $(if ($blockers) { 'NO' } else { 'yes' }); Blockers = $blockers -join '; '
        }
    }
    $script:ui.OldGrid.ItemsSource = (ConvertTo-DataTable @($rows) @('Server', 'Thumbprint', 'Subject', 'NotAfter', 'Services', 'Removable', 'Blockers')).DefaultView
    Write-Log ("Old-certificate candidates: {0} (non-self-signed, not the new certificate)." -f @($rows).Count)
    if ($PassThru) { @($rows) }
}

function Invoke-RemoveOld {
    param([object[]]$Rows)   # rows from Update-OldCandidates (-Renew); default: the rows selected in the grid
    Assert-Exchange; Assert-Validated
    if ($Rows) { $targets = @($Rows | ForEach-Object { [pscustomobject]@{ Server = "$($_.Server)"; Thumbprint = "$($_.Thumbprint)"; Subject = "$($_.Subject)"; Blockers = "$($_.Blockers)" } }) }
    else {
        $sel = @($script:ui.OldGrid.SelectedItems)
        if (-not $sel) { throw 'Select one or more rows in the grid first.' }
        $targets = @(foreach ($rv in $sel) {
                [pscustomobject]@{ Server = "$($rv.Row['Server'])"; Thumbprint = "$($rv.Row['Thumbprint'])"; Subject = "$($rv.Row['Subject'])"; Blockers = "$($rv.Row['Blockers'])" }
            })
    }
    $blocked = @($targets | Where-Object { $_.Blockers })
    foreach ($b in $blocked) { Write-Log "$($b.Server): $($b.Thumbprint) NOT removable - $($b.Blockers)" WARN }
    $targets = @($targets | Where-Object { -not $_.Blockers })
    if (-not $targets) { throw 'None of the selected certificates can be removed safely (see Blockers column).' }

    $list = ($targets | ForEach-Object { "  $($_.Server): $($_.Thumbprint)  $($_.Subject)" }) -join "`n"
    $msg = "PERMANENTLY remove these certificates (including private keys) from the servers?`n`n$list`n`nMake sure you still have the old PFX if you may need to roll back."
    if (Test-DryRun) { $msg += "`n`n(DRY RUN - nothing will be changed)" }
    if (-not (Confirm-Action $msg 'Remove old certificate')) { Write-Log 'Removal cancelled.' WARN; return }

    foreach ($t in $targets) {
        try {
            Invoke-Step "Remove-ExchangeCertificate -Server $($t.Server) -Thumbprint $($t.Thumbprint) -Confirm:`$false" {
                Remove-ExchangeCertificate -Server $t.Server -Thumbprint $t.Thumbprint -Confirm:$false -ErrorAction Stop
                if (Get-ExchangeCertSafe -Server $t.Server -Thumbprint $t.Thumbprint) { throw 'certificate still present after removal' }
                Write-Log "$($t.Server): removed $($t.Thumbprint)." OK
            }
        }
        catch { Write-Log "$($t.Server): removal of $($t.Thumbprint) FAILED: $($_.Exception.Message)" ERROR }
    }
    Update-OldCandidates
}

# ---------------------------------------------------------------------------------------------
# Auth (OAuth) certificate - tab 1
# ---------------------------------------------------------------------------------------------
# Copies the current Auth certificate to servers that miss it, or (fewer than 60 days left) creates a new one,
# makes it current (Set-AuthConfig) and restarts the services that cache it. Follows Microsoft's documented procedure.
function Invoke-AuthCertificate {
    Assert-Exchange
    $servers = @(Get-SelectedServers)
    if (-not $servers) { throw 'Select at least one server on tab 1.' }
    Update-Inventory
    # Without an answer from Get-AuthConfig, "no Auth certificate" is unknown, not a fact: never replace a working one.
    if (-not $script:State.AuthConfigRead) {
        throw 'Get-AuthConfig did not answer (see the log), so the current Auth certificate is unknown. Nothing was changed. Check the Exchange connection and try again.'
    }
    $thumb = $script:State.AuthThumb
    # Follow-up of a scheduled rotation: Exchange has switched -> recycle the OWA/ECP app pools (Microsoft's last step).
    $rot = Get-AuthRotationState
    if ($rot -and $thumb -and "$($rot.NewThumb)" -eq $thumb) {
        $msg = "Exchange has made the scheduled Auth certificate $thumb current.`n`nRecycle the OWA and ECP app pools now on: $($servers -join ', ')?`n`n" +
        'They cache the Auth certificate (Microsoft recommends the recycle after the switch). OWA/ECP users may have to sign in again.'
        if (@($rot.Servers | Where-Object { $_ -notin $servers })) { $msg += "`n`nNot selected on tab 1, but part of the rotation: $(@($rot.Servers | Where-Object { $_ -notin $servers }) -join ', ')." }
        if (Test-DryRun) { $msg += "`n`n(DRY RUN - nothing will be changed)" }
        if (-not (Confirm-Action $msg 'Auth certificate switched: recycle app pools')) { Write-Log 'Cancelled - the app pools were not recycled.' WARN; return }
        $failed = Invoke-OwaEcpRecycle -Servers $servers
        if (-not (Test-DryRun) -and $failed -eq 0) { Clear-AuthRotationState; Write-Log "Auth certificate rotation to $thumb completed." OK }
        return
    }
    $have = @($script:State.Inventory | Where-Object { $thumb -and $_.Thumbprint -eq $thumb })
    $missing = @($servers | Where-Object { $_ -notin @($have | ForEach-Object { $_.Server }) })
    $days = if ($have) { ($have | Measure-Object DaysLeft -Minimum).Minimum } else { -1 }

    if ($have -and $days -ge 60) {
        if (-not $missing) { Write-Log "The Auth certificate is on all selected servers and valid for $days more days - nothing to do (it is renewed when fewer than 60 days are left)." OK; return }
        $msg = "Copy the Auth (OAuth) certificate $thumb to: $($missing -join ', ')?`n`nIt is exported from a server that has it (its private key must be exportable, which is the default for the Auth certificate)."
        if (Test-DryRun) { $msg += "`n`n(DRY RUN - nothing will be changed)" }
        if (-not (Confirm-Action $msg 'Copy Auth certificate')) { Write-Log 'Cancelled.' WARN; return }
        Copy-InstalledCertificate -Servers $servers -Thumbprint $thumb -Exportable $true
        return
    }

    $hybrid = [bool](Get-HybridConfigSafe)
    $offerUpload = {
        param([string]$When)
        Write-Log "Hybrid: Exchange Online needs the new Auth certificate $When (OAuth free/busy, MailTips, mailbox moves). Use ""Upload Auth certificate to Entra ID"" on tab 1, or rerun the Hybrid Configuration Wizard." WARN
        if (-not $script:Unattended -and (Confirm-Action "Upload the Auth certificates (current and next) to the dedicated Exchange hybrid app in Entra ID now?" 'Hybrid: upload Auth certificate')) { Invoke-UploadAuthToEntra }
    }

    # A rotation that is already scheduled: never create a second new certificate.
    $next = "$($script:State.AuthNextThumb)"; $nextDate = $script:State.AuthNextDate
    if ($next -and $next -ne $thumb -and $nextDate -and $nextDate -gt (Get-Date)) {
        Write-Log ('A new Auth certificate {0} is already scheduled: Exchange makes it current by itself on {1:yyyy-MM-dd HH:mm}. No new certificate is created.' -f $next, $nextDate) OK
        if (-not (Test-DryRun) -and "$((Get-AuthRotationState).NewThumb)" -ne $next) { Save-AuthRotationState -NewThumb $next -OldThumb $thumb -Effective $nextDate -Servers $servers }
        $nextMissing = @($servers | Where-Object { -not (Get-ExchangeCertSafe -Server $_ -Thumbprint $next) })
        if ($nextMissing) {
            $msg = "Copy the scheduled Auth certificate $next to: $($nextMissing -join ', ')?`n`nIt must be on every server before $($nextDate.ToString('yyyy-MM-dd HH:mm'))."
            if (Test-DryRun) { $msg += "`n`n(DRY RUN - nothing will be changed)" }
            if (Confirm-Action $msg 'Copy scheduled Auth certificate') { Copy-InstalledCertificate -Servers $servers -Thumbprint $next -Exportable $true }
        }
        if ($hybrid) { & $offerUpload "before $($nextDate.ToString('yyyy-MM-dd HH:mm'))" }
        return
    }

    # Microsoft's rotation: stage the new certificate as "next", effective in 49 hours; the AuthAdmin servicelet
    # (MSExchangeServiceHost, every 12 hours) makes it current on that date. Only when the current one is expired,
    # missing or about to expire is it replaced immediately.
    $schedule = [bool]($have -and -not $missing -and $days -ge 3)
    $effective = (Get-Date).AddHours(49)
    $src = $servers[0]
    $notSelected = @($script:State.Servers.Keys | Where-Object { $_ -notin $servers })
    $current = "Current Auth certificate: $(if ($thumb) { "$thumb ($days days left)" } else { 'none' })$(if ($missing -and $have) { "; missing on $($missing -join ', ')" })"
    if ($schedule) {
        $msg = "Schedule a new Auth (OAuth) certificate (Microsoft's rotation procedure):`n`n" +
        "1. New-ExchangeCertificate on $src (self-signed, exportable key)`n" +
        "2. Copy it to: $($servers -join ', ')`n" +
        "3. Set-AuthConfig -NewCertificateThumbprint <new> -NewCertificateEffectiveDate $($effective.ToString('yyyy-MM-dd HH:mm')) (in 49 hours)`n`n" +
        "Nothing changes for users now. Exchange makes the new certificate current by itself on that date (event 2014, MSExchange AuthAdmin). $current"
        if ($hybrid) { $msg += "`n`nHybrid: afterwards the tool offers to upload the current and the new certificate to Entra ID - before the switch, so OAuth keeps working." }
    }
    else {
        $msg = "Create a new Auth (OAuth) certificate and make it the current one NOW (the current one is expired, missing or expires in less than 3 days, so the 49-hour rotation is not possible):`n`n" +
        "1. New-ExchangeCertificate on $src (self-signed, exportable key)`n" +
        "2. Copy it to: $($servers -join ', ')`n" +
        "3. Set-AuthConfig -NewCertificateThumbprint <new> -NewCertificateEffectiveDate <now>, then -PublishCertificate and -ClearPreviousCertificate`n" +
        "4. Restart MSExchangeServiceHost and recycle the OWA and ECP app pools on each server`n`n$current"
        if ($hybrid) { $msg += "`n`nHybrid: OAuth to Exchange Online fails until the new certificate is uploaded - the tool offers to do it right afterwards." }
    }
    if ($notSelected) { $msg += "`n`nWARNING: not selected on tab 1: $($notSelected -join ', '). Every Exchange server needs the Auth certificate - select them all first." }
    if (Test-DryRun) { $msg += "`n`n(DRY RUN - nothing will be changed)" }
    if (-not (Confirm-Action $msg $(if ($schedule) { 'Schedule new Auth certificate' } else { 'Replace Auth certificate now' }))) { Write-Log 'Cancelled.' WARN; return }

    $new = Invoke-Step "New-ExchangeCertificate -Server $src -KeySize 2048 -PrivateKeyExportable `$true -SubjectName 'cn=Microsoft Exchange Server Auth Certificate' -FriendlyName 'Microsoft Exchange Server Auth Certificate' -DomainName @() -Services None" {
        New-ExchangeCertificate -Server $src -KeySize 2048 -PrivateKeyExportable $true -SubjectName 'cn=Microsoft Exchange Server Auth Certificate' `
            -FriendlyName 'Microsoft Exchange Server Auth Certificate' -DomainName @() -Services None -ErrorAction Stop
    }
    if (Test-DryRun) {
        Write-Log "[DRY RUN] copy the new certificate to $($servers -join ', ') (Export-ExchangeCertificate / Import-ExchangeCertificate)" CMD
        if ($schedule) {
            Write-Log "[DRY RUN] Set-AuthConfig -NewCertificateThumbprint <new> -NewCertificateEffectiveDate '$($effective.ToString('yyyy-MM-dd HH:mm'))'   (Exchange switches by itself; no publish, no restarts)" CMD
        }
        else {
            Write-Log '[DRY RUN] Set-AuthConfig -NewCertificateThumbprint <new> -NewCertificateEffectiveDate (Get-Date) -Force; Set-AuthConfig -PublishCertificate; Set-AuthConfig -ClearPreviousCertificate' CMD
            Write-Log '[DRY RUN] restart MSExchangeServiceHost and recycle MSExchangeOWAAppPool / MSExchangeECPAppPool on each server' CMD
        }
        if ($hybrid) { Write-Log '[DRY RUN] then offer: Upload Auth certificate to Entra ID (current + next)' CMD }
        return
    }
    $newThumb = "$(@($new | Where-Object { $_.Thumbprint })[0].Thumbprint)"
    if (-not $newThumb) { throw 'New-ExchangeCertificate returned no thumbprint.' }
    Write-Log "New Auth certificate $newThumb created on $src." OK
    Copy-InstalledCertificate -Servers $servers -Thumbprint $newThumb -Exportable $true
    $missingNew = @($servers | Where-Object { -not (Get-ExchangeCertSafe -Server $_ -Thumbprint $newThumb) })
    if ($missingNew) { throw "The new Auth certificate $newThumb is not on $($missingNew -join ', ') - Set-AuthConfig was NOT changed. Fix the copy (see the log), then use the button again." }

    if ($schedule) {
        Invoke-Step "Set-AuthConfig -NewCertificateThumbprint $newThumb -NewCertificateEffectiveDate '$($effective.ToString('yyyy-MM-dd HH:mm'))'" {
            Set-AuthConfig -NewCertificateThumbprint $newThumb -NewCertificateEffectiveDate $effective -Confirm:$false -ErrorAction Stop
        }
        $ac = Get-AuthConfig
        if ("$($ac.NextCertificateThumbprint)" -eq $newThumb -and "$($ac.CurrentCertificateThumbprint)" -eq $thumb) {
            Write-Log ('Scheduled: {0} becomes the current Auth certificate on {1:yyyy-MM-dd HH:mm}; until then {2} stays current. The AuthAdmin servicelet switches within 12 hours after that time (Application log: MSExchange AuthAdmin, event 2014).' -f $newThumb, $effective, $thumb) OK
            Save-AuthRotationState -NewThumb $newThumb -OldThumb $thumb -Effective $effective -Servers $servers
            Write-Log 'After the switch, the inventory on tab 1 says so and "Renew / copy Auth certificate" offers to recycle the OWA and ECP app pools (Microsoft recommends it). It also warns if the switch did not happen.'
        }
        else { Write-Log "Get-AuthConfig shows current $($ac.CurrentCertificateThumbprint) / next $($ac.NextCertificateThumbprint), expected current $thumb / next $newThumb - check it manually." ERROR }
        Update-Inventory
        if ($hybrid) { & $offerUpload "before $($effective.ToString('yyyy-MM-dd HH:mm'))" }
        return
    }

    if ($thumb) { Write-Log "Rollback (the old certificate stays installed): Set-AuthConfig -NewCertificateThumbprint $thumb -NewCertificateEffectiveDate (Get-Date) -Force; Set-AuthConfig -PublishCertificate" }
    $force = @{}
    if ((Get-Command Set-AuthConfig).Parameters.ContainsKey('Force')) { $force.Force = $true }
    Invoke-Step "Set-AuthConfig -NewCertificateThumbprint $newThumb -NewCertificateEffectiveDate (Get-Date) -Force" {
        Set-AuthConfig -NewCertificateThumbprint $newThumb -NewCertificateEffectiveDate (Get-Date) -Confirm:$false @force -ErrorAction Stop
    }
    Invoke-Step 'Set-AuthConfig -PublishCertificate' { Set-AuthConfig -PublishCertificate -Confirm:$false -ErrorAction Stop }
    Invoke-Step 'Set-AuthConfig -ClearPreviousCertificate' { Set-AuthConfig -ClearPreviousCertificate -Confirm:$false -ErrorAction Stop }
    $now = "$((Get-AuthConfig).CurrentCertificateThumbprint)"
    if ($now -eq $newThumb) { Write-Log "The Auth certificate is now $newThumb." OK } else { Write-Log "Get-AuthConfig shows $now, expected $newThumb - check it manually." ERROR }

    $null = Invoke-OwaEcpRecycle -Servers $servers -RestartServiceHost
    Clear-AuthRotationState
    Update-Inventory
    if ($hybrid) { & $offerUpload 'now' }
}

# ---------------------------------------------------------------------------------------------
# Auth rotation follow-up: a scheduled rotation is remembered, so the tool can offer the OWA/ECP app pool
# recycle that Microsoft recommends once Exchange has switched (the app pools cache the Auth certificate).
# ---------------------------------------------------------------------------------------------
$script:AuthRotationFile = Join-Path $env:LOCALAPPDATA 'ExchangeCertTool\auth-rotation.json'

function Save-AuthRotationState {
    param([string]$NewThumb, [string]$OldThumb, $Effective, [string[]]$Servers)
    $dir = Split-Path $script:AuthRotationFile
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [ordered]@{ NewThumb = $NewThumb; OldThumb = $OldThumb; Effective = $(if ($Effective) { ([datetime]$Effective).ToString('s') } else { '' }); Servers = @($Servers); Saved = (Get-Date).ToString('s') } |
        ConvertTo-Json | Set-Content -LiteralPath $script:AuthRotationFile -Encoding UTF8
}

function Get-AuthRotationState {
    if (-not (Test-Path -LiteralPath $script:AuthRotationFile)) { return $null }
    try { Get-Content -LiteralPath $script:AuthRotationFile -Raw | ConvertFrom-Json } catch { $null }
}

function Clear-AuthRotationState { Remove-Item -LiteralPath $script:AuthRotationFile -Force -ErrorAction SilentlyContinue }

# Recycles the OWA and ECP app pools (and optionally restarts MSExchangeServiceHost) on each server. Returns the number of failures.
function Invoke-OwaEcpRecycle {
    param([string[]]$Servers, [switch]$RestartServiceHost)
    $failed = 0
    foreach ($s in $Servers) {
        $fqdn = Get-ServerFqdn $s
        try {
            Invoke-Step "Invoke-Command -ComputerName $fqdn { $(if ($RestartServiceHost) { 'Restart-Service MSExchangeServiceHost; ' })recycle MSExchangeOWAAppPool, MSExchangeECPAppPool }" {
                Invoke-Command -ComputerName $fqdn -ErrorAction Stop -ArgumentList ([bool]$RestartServiceHost) -ScriptBlock {
                    param($restartHost)
                    if ($restartHost) { Restart-Service -Name MSExchangeServiceHost -Force -ErrorAction Stop }
                    Import-Module WebAdministration -ErrorAction Stop
                    foreach ($pool in 'MSExchangeOWAAppPool', 'MSExchangeECPAppPool') { try { Restart-WebAppPool -Name $pool -ErrorAction Stop } catch { Start-WebAppPool -Name $pool -ErrorAction Stop } }
                }
                Write-Log "${s}: $(if ($RestartServiceHost) { 'MSExchangeServiceHost restarted, ' })OWA/ECP app pools recycled." OK
            }
        }
        catch {
            $failed++
            Write-Log "${s}: restart failed ($($_.Exception.Message)). On the server run: $(if ($RestartServiceHost) { 'Restart-Service MSExchangeServiceHost; ' })Restart-WebAppPool MSExchangeOWAAppPool; Restart-WebAppPool MSExchangeECPAppPool" WARN
        }
    }
    $failed
}

# ---------------------------------------------------------------------------------------------
# Auth certificate -> dedicated Exchange hybrid app in Entra ID - tab 1
# Uses Microsoft's ConfigureExchangeHybridApplication.ps1 (CSS-Exchange), only with a valid Microsoft signature.
# It asks Y/N questions and refuses to run next to ExchangeOnlineManagement, so it runs in its own console window,
# in "File" mode with public-only .cer files (no Exchange Management Shell or private key needed there).
# ---------------------------------------------------------------------------------------------
$script:HybridAppScriptUrl = 'https://github.com/microsoft/CSS-Exchange/releases/latest/download/ConfigureExchangeHybridApplication.ps1'
$script:HybridAppScriptPath = Join-Path $env:LOCALAPPDATA 'ExchangeCertTool\ConfigureExchangeHybridApplication.ps1'

function Test-MicrosoftSignature {
    param([Parameter(Mandatory)][string]$Path)
    $sig = Get-AuthenticodeSignature -LiteralPath $Path
    $subject = "$($sig.SignerCertificate.Subject)"
    [pscustomobject]@{ Ok = ("$($sig.Status)" -eq 'Valid' -and $subject -match '(^|,\s*)O=Microsoft Corporation(\s*,|$)'); Status = "$($sig.Status)"; Signer = $subject }
}

function Get-SignedMicrosoftScript {
    param([Parameter(Mandatory)][string]$Url, [Parameter(Mandatory)][string]$Path)
    $path = $Path
    $fresh = (Test-Path -LiteralPath $path) -and ((Get-Item -LiteralPath $path).LastWriteTime -gt (Get-Date).AddDays(-7))
    if (-not $fresh) {
        New-Item -ItemType Directory -Path (Split-Path $path) -Force | Out-Null
        $tmp = "$path.download"
        Write-Log "Downloading $($Url)"
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -Uri $Url -OutFile $tmp -UseBasicParsing -TimeoutSec 60 -ErrorAction Stop
        Move-Item -LiteralPath $tmp -Destination $path -Force
    }
    $sig = Test-MicrosoftSignature -Path $path
    if (-not $sig.Ok) {
        Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
        throw "$(Split-Path $path -Leaf) does not have a valid Microsoft signature (status: $($sig.Status), signer: $($sig.Signer)). It was deleted and NOT run."
    }
    Write-Log "$(Split-Path $path -Leaf): Microsoft signature valid ($($sig.Signer -replace ',.*$', ''))." OK
    $path
}

function Get-HybridAppScript { Get-SignedMicrosoftScript -Url $script:HybridAppScriptUrl -Path $script:HybridAppScriptPath }

# Public part of an installed Exchange certificate as DER bytes, from the first server that has it.
function Get-ExchangeCertPublicBytes {
    param([Parameter(Mandatory)][string]$Thumbprint, [string[]]$Servers)
    foreach ($s in $Servers) {
        $x = ConvertTo-X509 (Get-ExchangeCertSafe -Server $s -Thumbprint $Thumbprint)
        if ($x) { return , [byte[]]$x.RawData }
    }
    $null
}

# ---------------------------------------------------------------------------------------------
# Dedicated Exchange hybrid app or the legacy shared service principal? (read-only) - tab 1
# Microsoft: the dedicated app is in use when (1) the evoSTS auth server has the app ID (ApplicationIdentifier),
# (2) the setting override Global\ExchangeOnpremAsThirdPartyAppId has Enabled=true (the HCW does not add it), and
# (3) every server runs a supported build. Test-OAuthConnectivity proves it: Detail.FullId contains the app ID.
# https://learn.microsoft.com/en-us/exchange/hybrid-deployment/deploy-dedicated-hybrid-app
# ---------------------------------------------------------------------------------------------
$script:HybridAppDocUrl = 'https://learn.microsoft.com/en-us/exchange/hybrid-deployment/deploy-dedicated-hybrid-app'
# Lowest build of each CU that supports the dedicated app (April 2025 HU; SE RTM). Later CUs (higher build) support it.
$script:HybridAppMinBuilds = @{ '15.1.2507' = 55; '15.2.1544' = 25; '15.2.1748' = 24; '15.2.2562' = 17 }
$script:HybridAppOverrideCmd = 'New-SettingOverride -Name "EnableExchangeHybrid3PAppFeature" -Component "Global" -Section "ExchangeOnpremAsThirdPartyAppId" -Parameters @("Enabled=true") -Reason "Enable dedicated Exchange hybrid app feature"; Get-ExchangeDiagnosticInfo -Process Microsoft.Exchange.Directory.TopologyService -Component VariantConfiguration -Argument Refresh'

# '15.02.1748.024' (ExSetup.exe file version) -> [version] 15.2.1748.24
function ConvertTo-ExchangeVersion {
    param([string]$Text)
    if ($Text -match '(\d+)\.(\d+)\.(\d+)\.(\d+)') { return [version]::new([int]$Matches[1], [int]$Matches[2], [int]$Matches[3], [int]$Matches[4]) }
    $null
}

function Test-HybridAppBuild {
    param([Parameter(Mandatory)][version]$Version)
    $key = '{0}.{1}.{2}' -f $Version.Major, $Version.Minor, $Version.Build
    if ($script:HybridAppMinBuilds.ContainsKey($key)) { return ($Version.Revision -ge $script:HybridAppMinBuilds[$key]) }
    if ($Version.Major -eq 15 -and $Version.Minor -eq 2) { return ($Version.Build -gt 2562) }
    if ($Version.Major -eq 15 -and $Version.Minor -eq 1) { return ($Version.Build -gt 2507) }
    $Version.Major -gt 15
}

# Installed build including Hotfix/Security Updates (AdminDisplayVersion shows the CU only).
function Get-ExchangeFileBuild {
    param([Parameter(Mandatory)][string]$Server)
    $v = Invoke-Command -ComputerName (Get-ServerFqdn $Server) -ErrorAction Stop -ScriptBlock {
        [Diagnostics.FileVersionInfo]::GetVersionInfo((Join-Path $env:ExchangeInstallPath 'Bin\ExSetup.exe')).FileVersion
    }
    $ver = ConvertTo-ExchangeVersion "$v"
    if (-not $ver) { throw "ExSetup.exe returned no version ('$v')." }
    $ver
}

function Get-HybridAppStatus {
    param([switch]$Full)   # -Full: also each server's build and a live Test-OAuthConnectivity
    $st = [pscustomobject]@{
        Verdict = 'Unknown'; Summary = ''; Hybrid = $false; AuthServers = @(); OverrideEnabled = $null; Builds = @(); Test = ''
        Problems = New-Object System.Collections.Generic.List[string]; Fixes = New-Object System.Collections.Generic.List[string]; Info = New-Object System.Collections.Generic.List[string]
    }
    $st.Hybrid = [bool](Get-HybridConfigSafe)
    if (-not (Get-Command Get-AuthServer -ErrorAction SilentlyContinue)) { $st.Summary = 'Get-AuthServer is not available.'; return $st }
    try { $evo = @(Get-AuthServer -ErrorAction Stop | Where-Object { "$($_.Name)" -like '*evoSTS*' }) }
    catch { $st.Summary = "Get-AuthServer failed: $($_.Exception.Message)"; return $st }
    $st.AuthServers = @($evo | ForEach-Object { [pscustomobject]@{ Name = "$($_.Name)"; Realm = "$($_.Realm)"; AppId = "$($_.ApplicationIdentifier)" } })
    if (Get-Command Get-SettingOverride -ErrorAction SilentlyContinue) {
        try {
            $ov = @(Get-SettingOverride -ErrorAction Stop | Where-Object { "$($_.ComponentName)" -eq 'Global' -and "$($_.SectionName)" -eq 'ExchangeOnpremAsThirdPartyAppId' })
            $on = @($ov | Where-Object { @($_.Parameters | ForEach-Object { "$_" }) -match '^\s*Enabled\s*=\s*true\s*$' })
            $st.OverrideEnabled = [bool]$on.Count
            $scoped = @($on | Where-Object { "$($_.Server)" })
            if ($scoped) { $st.Info.Add("The setting override applies only to: $(($scoped | ForEach-Object { "$($_.Server)" }) -join ', ').") }
        }
        catch { $st.Info.Add("Get-SettingOverride failed: $($_.Exception.Message)") }
    }

    if (-not $st.AuthServers) {
        if ($st.Hybrid) {
            $st.Verdict = 'NoOAuth'
            $st.Summary = 'Hybrid is configured, but OAuth with Exchange Online is not (no evoSTS auth server), so there is no hybrid app to upload the Auth certificate to.'
            $st.Fixes.Add("For free/busy, MailTips and photos with Exchange Online, run the Hybrid Configuration Wizard (OAuth), then set up the dedicated app: $($script:HybridAppDocUrl)")
        }
        else { $st.Verdict = 'NotHybrid'; $st.Summary = 'Not a hybrid organization with OAuth (no hybrid configuration, no evoSTS auth server). Nothing to do.' }
        return $st
    }
    $withApp = @($st.AuthServers | Where-Object { $_.AppId })
    $ids = ($withApp | ForEach-Object { $_.AppId } | Select-Object -Unique) -join ', '
    $broken = 'Free/busy, MailTips and profile photos between on-premises and Exchange Online do not work: since 31 October 2025 Exchange Online blocks EWS through the shared service principal.'
    if (-not $withApp) {
        $st.Verdict = 'Shared'
        $st.Summary = 'Hybrid uses the legacy SHARED service principal (the evoSTS auth server has no ApplicationIdentifier). The dedicated Exchange hybrid app is not set up.'
        $st.Problems.Add($broken)
        $st.Fixes.Add("Click ""Set up dedicated hybrid app"" on tab 1, or by hand: on a Mailbox server with outbound access to Microsoft Graph, run Microsoft's ConfigureExchangeHybridApplication.ps1 -FullyConfigureExchangeHybridApplication and sign in as a Global Administrator or Application Administrator. It creates the app, uploads the Auth certificate and enables the feature. $($script:HybridAppDocUrl)")
        if ($st.OverrideEnabled) { $st.Info.Add('The setting override is already enabled, but it has no effect without an app ID on the auth server.') }
    }
    elseif ($st.OverrideEnabled -eq $false) {
        $st.Verdict = 'Incomplete'
        $st.Summary = "The dedicated hybrid app is configured (app ID $ids), but the feature is NOT enabled: the setting override ExchangeOnpremAsThirdPartyAppId is missing, so Exchange still uses the shared service principal."
        $st.Problems.Add($broken)
        $st.Fixes.Add("Click ""Set up dedicated hybrid app"" on tab 1, or in an elevated Exchange Management Shell (the HCW does not do this): $($script:HybridAppOverrideCmd)")
    }
    elseif ($null -eq $st.OverrideEnabled) {
        $st.Verdict = 'Incomplete'
        $st.Summary = "The dedicated hybrid app is configured (app ID $ids), but whether the feature is enabled is unknown (Get-SettingOverride could not be read)."
        $st.Fixes.Add("Check: Get-SettingOverride | Where-Object SectionName -eq 'ExchangeOnpremAsThirdPartyAppId' | Format-List Name,Parameters,Server. If there is none: $($script:HybridAppOverrideCmd)")
    }
    else {
        $st.Verdict = 'Dedicated'
        $st.Summary = "Hybrid uses the DEDICATED Exchange hybrid app (app ID $ids)."
        $st.Info.Add('After every Auth certificate renewal, upload it to the app: "Upload Auth certificate to Entra ID" on tab 1.')
        $st.Info.Add('If not done yet, remove the old certificates from the shared service principal once (CVE-2025-53786): ConfigureExchangeHybridApplication.ps1 -ResetFirstPartyServicePrincipalKeyCredentials. This cannot be checked from on-premises, and rerunning the HCW OAuth option uploads them there again.')
    }
    $noApp = @($st.AuthServers | Where-Object { -not $_.AppId })
    if ($withApp -and $noApp) {
        if ($st.Verdict -eq 'Dedicated') { $st.Verdict = 'Incomplete' }
        $st.Problems.Add("These evoSTS auth servers have no app ID: $(($noApp | ForEach-Object { "$($_.Name) (realm $($_.Realm))" }) -join ', '). With several tenants, each needs its own dedicated app.")
    }

    if ($Full) {
        foreach ($s in @($script:State.Servers.Keys | Sort-Object)) {
            $v = $null; $err = ''
            try { $v = Get-ExchangeFileBuild -Server $s } catch { $err = $_.Exception.Message }
            $ok = if ($v) { Test-HybridAppBuild -Version $v } else { $null }
            $st.Builds += [pscustomobject]@{ Server = $s; Build = $(if ($v) { "$v" } else { '' }); Supported = $ok; Error = $err }
        }
        $old = @($st.Builds | Where-Object { $_.Supported -eq $false })
        if ($old) {
            $st.Problems.Add("Too old for the dedicated app: $(($old | ForEach-Object { "$($_.Server) ($($_.Build))" }) -join ', '). Hybrid features fail for mailboxes on these servers.")
            $st.Fixes.Add('Update those servers: Exchange 2016 CU23 or 2019 CU14/CU15 with the April 2025 Hotfix Update or later (15.1.2507.55 / 15.2.1544.25 / 15.2.1748.24), or Exchange SE.')
        }
        $unknown = @($st.Builds | Where-Object { $null -eq $_.Supported })
        if ($unknown) { $st.Info.Add("Build not read on $(($unknown | ForEach-Object { $_.Server }) -join ', ') (PowerShell remoting: $($unknown[0].Error)). On the server: (Get-Command ExSetup.exe).FileVersionInfo.FileVersion") }

        if ($withApp -and (Get-Command Test-OAuthConnectivity -ErrorAction SilentlyContinue)) {
            $mbx = $null
            try { $mbx = @(Get-Mailbox -ResultSize 1 -RecipientTypeDetails UserMailbox -ErrorAction Stop)[0] } catch { }
            if (-not $mbx) { $st.Test = 'Not run: no on-premises user mailbox found.' }
            else {
                $addr = "$($mbx.PrimarySmtpAddress)"
                try {
                    $r = Test-OAuthConnectivity -Service EWS -TargetUri 'https://outlook.office365.com' -Mailbox $addr -ErrorAction Stop
                    $used = if ("$($r.Detail.FullId)" -match 'L:(?<g>[0-9a-fA-F-]{36})-AS:') { $Matches['g'] } else { '' }
                    if ("$($r.ResultType)" -ne 'Success') {
                        $st.Test = "FAILED for $addr (ResultType $($r.ResultType))."
                        $st.Problems.Add("Test-OAuthConnectivity failed: Exchange could not get an OAuth token from Entra ID. Check that the Auth certificate is uploaded to the app (""Upload Auth certificate to Entra ID"") and that the server can reach login.microsoftonline.com.")
                    }
                    elseif ($used -and @($withApp | Where-Object { $_.AppId -eq $used })) { $st.Test = "PASSED for ${addr}: Exchange got an OAuth token with the dedicated app $used." }
                    else {
                        $st.Test = "Token received for $addr, but not with the dedicated app (app ID in the token: $(if ($used) { $used } else { 'none found' }))."
                        $st.Problems.Add('Exchange does not use the dedicated app yet. The setting override takes effect after the refresh command, or up to an hour later.')
                    }
                }
                catch {
                    $st.Test = "FAILED for ${addr}: $($_.Exception.Message)"
                    $st.Problems.Add('Test-OAuthConnectivity failed; see the log line above.')
                }
            }
        }
    }
    $st
}

function Write-HybridAppStatus {
    param([Parameter(Mandatory)]$Status, [switch]$Brief)
    $lvl = switch ($Status.Verdict) { 'Dedicated' { if ($Status.Problems.Count) { 'WARN' } else { 'OK' } } 'Shared' { 'WARN' } 'Incomplete' { 'WARN' } default { 'INFO' } }
    if ($Brief) {
        if ($Status.Verdict -in 'NotHybrid', 'Unknown') { return }
        Write-Log "Hybrid app: $($Status.Summary)$(if ($Status.Verdict -ne 'Dedicated') { ' Details and the fix: "Check hybrid app" on tab 1.' })" $lvl
        return
    }
    Write-Log "Hybrid app check: $($Status.Summary)" $lvl
    foreach ($a in $Status.AuthServers) { Write-Log "  Auth server $($a.Name): realm $($a.Realm), ApplicationIdentifier $(if ($a.AppId) { $a.AppId } else { '(none)' })" }
    if ($null -ne $Status.OverrideEnabled) { Write-Log "  Setting override ExchangeOnpremAsThirdPartyAppId (Enabled=true): $(if ($Status.OverrideEnabled) { 'present' } else { 'missing' })" }
    foreach ($b in $Status.Builds) {
        $txt = if ($b.Supported -eq $true) { 'supports the dedicated app' } elseif ($b.Supported -eq $false) { 'TOO OLD for the dedicated app' } else { "unknown ($($b.Error))" }
        Write-Log ('  {0}: build {1} - {2}' -f $b.Server, $(if ($b.Build) { $b.Build } else { '?' }), $txt) $(if ($b.Supported -eq $false) { 'WARN' } else { 'INFO' })
    }
    if ($Status.Test) { Write-Log "  Test-OAuthConnectivity: $($Status.Test)" $(if ($Status.Test -like 'PASSED*') { 'OK' } elseif ($Status.Test -like 'Not run*') { 'INFO' } else { 'WARN' }) }
    foreach ($x in $Status.Problems) { Write-Log "  Problem: $x" WARN }
    foreach ($x in $Status.Fixes) { Write-Log "  Fix: $x" }
    foreach ($x in $Status.Info) { Write-Log "  Note: $x" }
}

function Show-InfoBox {
    param([string]$Message, [string]$Title, [ValidateSet('Information', 'Warning')][string]$Icon = 'Information')
    if (-not $script:Window -or $script:Unattended) { return }
    [void][System.Windows.MessageBox]::Show($script:Window, $Message, $Title, [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::$Icon)
}

function Invoke-CheckHybridApp {
    Assert-Exchange
    Write-Log 'Checking whether hybrid uses the dedicated Exchange hybrid app (read-only; reads each server''s build through PowerShell remoting)...'
    $st = Get-HybridAppStatus -Full
    Write-HybridAppStatus -Status $st
    $txt = $st.Summary
    if ($st.Builds) { $txt += "`n`nServer builds:`n" + (($st.Builds | ForEach-Object { "  $($_.Server): $(if ($_.Build) { $_.Build } else { '?' })$(if ($_.Supported -eq $false) { '  <- too old' } elseif ($null -eq $_.Supported) { '  (not read)' })" }) -join "`n") }
    if ($st.Test) { $txt += "`n`nLive test (Test-OAuthConnectivity): $($st.Test)" }
    if ($st.Problems.Count) { $txt += "`n`nProblems:`n- " + ($st.Problems -join "`n- ") }
    if ($st.Fixes.Count) { $txt += "`n`nWhat to do:`n- " + ($st.Fixes -join "`n- ") }
    $txt += "`n`nNothing was changed. Details are in the log."
    $ok = $st.Verdict -in 'Dedicated', 'NotHybrid' -and -not $st.Problems.Count
    Show-InfoBox $txt 'Hybrid app check' $(if ($ok) { 'Information' } else { 'Warning' })
}

# ---------------------------------------------------------------------------------------------
# Set up the dedicated hybrid app - tab 1. What it does depends on Get-HybridAppStatus:
#   Incomplete (app ID, no setting override: typical after the HCW) -> New-SettingOverride + refresh, done by the tool
#   Shared (no app ID) -> Microsoft's script -FullyConfigureExchangeHybridApplication in a new EMS window
#                         (only on a supported Exchange mailbox server, not Server Core, with HTTPS to Graph/Entra ID)
#   Dedicated -> clean-up of the shared service principal (CVE-2025-53786), only after Test-OAuthConnectivity passed
# ---------------------------------------------------------------------------------------------
function Get-LocalServerName { $env:COMPUTERNAME }

function Get-LocalExchangeBuild {
    if (-not $env:ExchangeInstallPath) { return $null }
    ConvertTo-ExchangeVersion ([Diagnostics.FileVersionInfo]::GetVersionInfo((Join-Path $env:ExchangeInstallPath 'Bin\ExSetup.exe')).FileVersion)
}

function Test-ServerCore { "$((Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction SilentlyContinue).InstallationType)" -eq 'Server Core' }

# Any HTTP answer (also 401/404) means the endpoint is reachable; uses the system proxy like Microsoft's script.
function Test-HttpsReachable {
    param([Parameter(Mandatory)][string]$Url)
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    try { $r = [Net.WebRequest]::Create($Url); $r.Timeout = 15000; $resp = $r.GetResponse(); $resp.Close(); $true }
    catch [Net.WebException] { [bool]$_.Exception.Response }
    catch { $false }
}

function Get-HybridAppUnreachable {
    @('https://login.microsoftonline.com/common/v2.0/.well-known/openid-configuration', 'https://graph.microsoft.com/v1.0/') |
        Where-Object { -not (Test-HttpsReachable -Url $_) } | ForEach-Object { ([uri]$_).Host }
}

function Get-RemoteRoutingDomain {
    try { "$(@(Get-AcceptedDomain -ErrorAction Stop | Where-Object { "$($_.DomainName)" -like '*.mail.onmicrosoft.com' })[0].DomainName)" } catch { '' }
}

# Runs command lines in a new PowerShell window; -Ems loads the Exchange Management Shell there first.
function Start-ScriptWindow {
    param([Parameter(Mandatory)][string[]]$Commands, [string]$Title = 'ExchangeCertTool', [switch]$Ems, [string]$WorkDir)
    $q = { param([string]$s) "'" + ($s -replace "'", "''") + "'" }
    $lines = @("`$host.UI.RawUI.WindowTitle = $(& $q $Title)")
    if ($Ems) {
        if (-not $env:ExchangeInstallPath) { throw 'ExchangeInstallPath is not set: this is not an Exchange server, so the Exchange Management Shell cannot be loaded in the new window.' }
        $re = Join-Path $env:ExchangeInstallPath 'bin\RemoteExchange.ps1'
        $lines += ". $(& $q $re); Connect-ExchangeServer -auto -ClientApplication:ManagementShell"
    }
    if ($WorkDir) { $lines += "Set-Location $(& $q $WorkDir)" }
    $lines += $Commands
    $lines += "Write-Host ''; Write-Host 'Finished. Check the output above, then close this window.' -ForegroundColor Cyan"
    $body = $lines -join "`n"
    Write-Log "Starting a new PowerShell window: $($body -replace "`n", ' ; ')" CMD
    Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList @('-NoProfile', '-NoExit', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($body))) | Out-Null
}

function Start-HybridAppScriptWindow {
    param([Parameter(Mandatory)][string]$Arguments, [string]$Title = 'ConfigureExchangeHybridApplication', [switch]$Ems)
    $script = Get-HybridAppScript
    Start-ScriptWindow -Commands @("& '$($script -replace "'", "''")' $Arguments") -Title $Title -Ems:$Ems -WorkDir (Split-Path $script)
}

function Enable-HybridAppOverride {
    param([Parameter(Mandatory)]$Status)
    $ids = ($Status.AuthServers | Where-Object { $_.AppId } | ForEach-Object { $_.AppId } | Select-Object -Unique) -join ', '
    $servers = @($script:State.Servers.Keys | Sort-Object)
    $create = 'New-SettingOverride -Name "EnableExchangeHybrid3PAppFeature" -Component "Global" -Section "ExchangeOnpremAsThirdPartyAppId" -Parameters @("Enabled=true") -Reason "Enable dedicated Exchange hybrid app feature"'
    $refresh = 'Get-ExchangeDiagnosticInfo -Server <server> -Process Microsoft.Exchange.Directory.TopologyService -Component VariantConfiguration -Argument Refresh'
    $undo = "Get-SettingOverride | Where-Object { `$_.ComponentName -eq 'Global' -and `$_.SectionName -eq 'ExchangeOnpremAsThirdPartyAppId' } | Remove-SettingOverride -Confirm:`$false"
    $msg = "The dedicated hybrid app is configured (app ID $ids), but the feature is not enabled, so Exchange still uses the shared service principal.`n`nEnable it now? The tool runs:`n  $create`n  $refresh   (on $($servers -join ', '))`n`n" +
    "Exchange picks it up within minutes, in large organizations up to 60 minutes; free/busy, MailTips and photos may be unavailable meanwhile. Then click ""Check hybrid app"".`n`nUndo: $undo"
    if (Test-DryRun) { $msg += "`n`n(DRY RUN - nothing will be changed)" }
    if (-not (Confirm-Action $msg 'Enable the dedicated hybrid app')) { Write-Log 'Cancelled.' WARN; return }
    Invoke-Step $create {
        New-SettingOverride -Name 'EnableExchangeHybrid3PAppFeature' -Component 'Global' -Section 'ExchangeOnpremAsThirdPartyAppId' -Parameters @('Enabled=true') -Reason 'Enable dedicated Exchange hybrid app feature (ExchangeCertTool)' -ErrorAction Stop | Out-Null
    }
    Write-Log "Rollback: $undo" CMD
    foreach ($s in $servers) {
        try {
            Invoke-Step ($refresh -replace '<server>', $s) {
                Get-ExchangeDiagnosticInfo -Server $s -Process Microsoft.Exchange.Directory.TopologyService -Component VariantConfiguration -Argument Refresh -ErrorAction Stop | Out-Null
            }
        }
        catch { Write-Log "${s}: refresh failed ($($_.Exception.Message)); the server picks up the setting by itself within an hour." WARN }
    }
    if (-not (Test-DryRun)) { Write-Log 'Dedicated hybrid app enabled. In a few minutes click "Check hybrid app": the live test should show the app ID.' OK }
}

# Why Microsoft's all-in-one mode cannot run on this machine (empty = it can).
function Get-AllInOneBlockers {
    $local = Get-LocalServerName
    $blockers = New-Object System.Collections.Generic.List[string]
    if (-not $script:State.Servers.ContainsKey($local)) { $blockers.Add("This machine ($local) is not an Exchange mailbox server. Microsoft's all-in-one setup must run on one.") }
    else {
        $v = $null; try { $v = Get-LocalExchangeBuild } catch { }
        if (-not $v) { $blockers.Add("The Exchange build of $local could not be read (ExSetup.exe).") }
        elseif (-not (Test-HybridAppBuild -Version $v)) { $blockers.Add("$local runs build $v, which does not support the dedicated app. Install the latest Hotfix Update (at least April 2025) or Exchange SE first.") }
    }
    if (Test-ServerCore) { $blockers.Add('This is Windows Server Core; the all-in-one setup does not support it.') }
    $unreach = @(Get-HybridAppUnreachable)
    if ($unreach) { $blockers.Add("No HTTPS connection from this server to $($unreach -join ' and ') (needed for the sign-in and to create the app).") }
    $blockers.ToArray()   # unrolled on purpose: callers use @(Get-AllInOneBlockers)
}

function Start-HybridAppFullSetup {
    param([Parameter(Mandatory)]$Status)
    $blockers = @(Get-AllInOneBlockers)
    $tenants = @($Status.AuthServers | Where-Object { -not $_.AppId })
    $tenantNote = if ($tenants.Count -gt 1) { "`n`nThere are $($tenants.Count) tenants without an app ($(($tenants | ForEach-Object { $_.Realm }) -join ', ')): run the setup once per tenant and sign in with an account of that tenant each time." } else { '' }

    if ($blockers) {
        $tid = if ($tenants) { $tenants[0].Realm } else { '<tenantId>' }
        $rrd = Get-RemoteRoutingDomain; if (-not $rrd) { $rrd = '<tenant>.mail.onmicrosoft.com' }
        $split = "Split setup (Microsoft's ""Split execution configuration mode""):`n" +
        "  1. On any machine with internet access: export the Auth certificate (public .cer, as ""Upload Auth certificate to Entra ID"" does), then run`n" +
        "     .\ConfigureExchangeHybridApplication.ps1 -CreateApplication -UpdateCertificate -CertificateMethod File -CertificateInformation <auth.cer>`n" +
        "     and note the app ID it prints.`n" +
        "  2. In an elevated Exchange Management Shell on an updated mailbox server:`n" +
        "     .\ConfigureExchangeHybridApplication.ps1 -ConfigureAuthServer -ConfigureTargetSharingEpr -EnableExchangeHybridApplicationOverride -CustomAppId <appId> -TenantId $tid -RemoteRoutingDomain $rrd"
        Write-Log 'The all-in-one setup of the dedicated hybrid app cannot run here:' WARN
        foreach ($b in $blockers) { Write-Log "  $b" WARN }
        foreach ($l in ($split -split "`n")) { Write-Log $l }
        Show-InfoBox ("The all-in-one setup cannot run here:`n- " + ($blockers -join "`n- ") + "`n`nRun it on an updated Exchange mailbox server with internet access, or:`n`n$split$tenantNote`n`n$($script:HybridAppDocUrl)") 'Set up dedicated hybrid app' 'Warning'
        return
    }
    $args1 = '-FullyConfigureExchangeHybridApplication'
    $msg = "Hybrid uses the shared service principal, so free/busy, MailTips and photos with Exchange Online do not work.`n`nSet up the dedicated Exchange hybrid app now? The tool downloads Microsoft's ConfigureExchangeHybridApplication.ps1 (runs only with a valid Microsoft signature) and runs it in a new Exchange Management Shell window:`n  .\ConfigureExchangeHybridApplication.ps1 $args1`n`n" +
    "Sign in there as a Global Administrator or Application Administrator and answer its questions. Microsoft's script:`n" +
    "- creates the app ExchangeServerApp-<organization GUID> in Entra ID (you become its owner)`n- adds the EWS permission full_access_as_app with tenant-wide admin consent (and asks about Graph permissions)`n" +
    "- uploads the current and next Auth certificate`n- sets the app ID on the evoSTS auth server and creates the setting override`n- removes Auth certificates from the shared service principal`n`n" +
    "Exchange picks it up within up to 60 minutes; free/busy may be briefly unavailable. Then click ""Check hybrid app"". For a non-Global cloud (GCC High, 21Vianet...) run the script yourself with -AzureEnvironment.$tenantNote"
    if (Test-DryRun) { $msg += "`n`n(DRY RUN - nothing will be downloaded or run)" }
    if (-not (Confirm-Action $msg 'Set up dedicated hybrid app')) { Write-Log 'Cancelled.' WARN; return }
    if (Test-DryRun) { Write-Log "[DRY RUN] download and signature-check $($script:HybridAppScriptUrl); (new Exchange Management Shell window) .\ConfigureExchangeHybridApplication.ps1 $args1" CMD; return }
    Start-HybridAppScriptWindow -Arguments $args1 -Title 'Set up the dedicated Exchange hybrid app' -Ems
    Write-Log 'Sign in and answer the questions in the new window. When it has finished, wait a few minutes and click "Check hybrid app".' OK
}

function Start-SharedSpCleanup {
    Write-Log 'The dedicated hybrid app is in use. Checking it before offering the clean-up of the shared service principal...'
    $st = Get-HybridAppStatus -Full
    Write-HybridAppStatus -Status $st
    if ($st.Test -notlike 'PASSED*') {
        Show-InfoBox "The dedicated app is configured, but the live test did not pass:`n  $(if ($st.Test) { $st.Test } else { 'Test-OAuthConnectivity is not available.' })`n`nThe tool only offers removing the certificates from the shared service principal after the dedicated app is proven to work. See ""Check hybrid app"" and the log." 'Set up dedicated hybrid app' 'Warning'
        return
    }
    $old = @($st.Builds | Where-Object { $_.Supported -eq $false })
    $args1 = '-ResetFirstPartyServicePrincipalKeyCredentials'
    $msg = "The dedicated hybrid app works (live test passed). Nothing more needs to be set up.`n`nRecommended once (CVE-2025-53786): remove the Exchange Auth certificates that the Hybrid Configuration Wizard uploaded to the shared ""Office 365 Exchange Online"" service principal. Do it now? The tool runs Microsoft's script in a new window:`n  .\ConfigureExchangeHybridApplication.ps1 $args1`n`n" +
    "It removes ALL certificates (keyCredentials) from that service principal. Sign in as a Global Administrator. Hybrid Modern Authentication is not affected. Rerunning the HCW with the OAuth option uploads the certificate there again; run the clean-up again then."
    if ($old) { $msg += "`n`nNOTE: $(($old | ForEach-Object { $_.Server }) -join ', ') still run a build without dedicated-app support. Microsoft recommends the clean-up after all servers are updated." }
    if (Test-DryRun) { $msg += "`n`n(DRY RUN - nothing will be downloaded or run)" }
    if (-not (Confirm-Action $msg 'Clean up the shared service principal')) { Write-Log 'Cancelled. Nothing else to set up: the dedicated hybrid app is in use.' ; return }
    if (Test-DryRun) { Write-Log "[DRY RUN] download and signature-check $($script:HybridAppScriptUrl); (new PowerShell window) .\ConfigureExchangeHybridApplication.ps1 $args1" CMD; return }
    Start-HybridAppScriptWindow -Arguments $args1 -Title 'Clean up the shared service principal'
    Write-Log 'Sign in as a Global Administrator in the new window and confirm the clean-up there.' OK
}

function Invoke-SetupHybridApp {
    Assert-Exchange
    $st = Get-HybridAppStatus
    Write-Log "Set up dedicated hybrid app: $($st.Summary)"
    $missingApp = @($st.AuthServers | Where-Object { -not $_.AppId })
    switch ($st.Verdict) {
        'Unknown' { throw "The hybrid configuration could not be read: $($st.Summary)" }
        { $_ -in 'NotHybrid', 'NoOAuth' } { Show-InfoBox "$($st.Summary)`n`nThere is no hybrid app to set up." 'Set up dedicated hybrid app'; return }
        'Dedicated' { Start-SharedSpCleanup; return }
        default {
            if ($st.Verdict -eq 'Shared' -or $missingApp) { Start-HybridAppFullSetup -Status $st; return }
            if ($st.OverrideEnabled -eq $false) { Enable-HybridAppOverride -Status $st; return }
            throw "Whether the feature is enabled could not be read (Get-SettingOverride). $($st.Fixes -join ' ')"
        }
    }
}

function Invoke-UploadAuthToEntra {
    Assert-Exchange
    $ac = Get-AuthConfig -ErrorAction Stop
    $certs = [ordered]@{}
    if ("$($ac.CurrentCertificateThumbprint)") { $certs['current'] = "$($ac.CurrentCertificateThumbprint)" }
    if ("$($ac.NextCertificateThumbprint)" -and "$($ac.NextCertificateThumbprint)" -ne "$($ac.CurrentCertificateThumbprint)") { $certs['next'] = "$($ac.NextCertificateThumbprint)" }
    if (-not $certs.Count) { throw 'Get-AuthConfig shows no Auth certificate. Create one first with "Renew / copy Auth certificate".' }
    $servers = @(Get-SelectedServers) + @($script:State.Servers.Keys | Where-Object { $_ -notin @(Get-SelectedServers) })
    $hyb = Get-HybridAppStatus
    $dir = Join-Path (Split-Path $script:LogFile) ('AuthCertUpload_{0:yyyyMMdd_HHmmss}' -f (Get-Date))
    $files = [ordered]@{}
    foreach ($k in $certs.Keys) { $files[$k] = Join-Path $dir ("auth-$k-$($certs[$k]).cer") }
    $q = { param([string]$s) "'" + ($s -replace "'", "''") + "'" }
    $cmds = @($files.Values | ForEach-Object { "& $(& $q '<script>') -UpdateCertificate -CertificateMethod File -CertificateInformation $(& $q $_)" })
    $msg = "Upload the Auth certificate to the dedicated Exchange hybrid app in Entra ID (ExchangeServerApp-<organization GUID>)?`n`n" +
    "$(($certs.Keys | ForEach-Object { "  $($_): $($certs[$_])" }) -join "`n")`n`n" +
    "The tool exports the public certificates (no private key) to $dir, downloads Microsoft's ConfigureExchangeHybridApplication.ps1 (runs only with a valid Microsoft signature) and opens it in a new PowerShell window:`n  $($cmds -join "`n  ")`n`n" +
    'Sign in there with a Global Administrator or Application Administrator and answer its questions. The script also removes expired certificates from the app.'
    switch ($hyb.Verdict) {
        'Dedicated' { }
        'Shared' { $msg += "`n`nNOTE: $($hyb.Summary) There is no app to upload to yet - ""Check hybrid app"" on tab 1 shows how to set it up." }
        'Unknown' { $msg += "`n`nNOTE: it could not be checked whether the dedicated hybrid app is in use. $($hyb.Summary)" }
        default { $msg += "`n`nNOTE: $($hyb.Summary)" }
    }
    if (Test-DryRun) { $msg += "`n`n(DRY RUN - nothing will be exported, downloaded or run)" }
    if (-not (Confirm-Action $msg 'Upload Auth certificate to Entra ID')) { Write-Log 'Cancelled.' WARN; return }
    if (Test-DryRun) {
        foreach ($k in $certs.Keys) { Write-Log "[DRY RUN] export the public $k Auth certificate $($certs[$k]) to $($files[$k])" CMD }
        Write-Log "[DRY RUN] download and signature-check $($script:HybridAppScriptUrl)" CMD
        foreach ($c in $cmds) { Write-Log "[DRY RUN] (new PowerShell window) $c" CMD }
        return
    }
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    foreach ($k in $certs.Keys) {
        $bytes = Get-ExchangeCertPublicBytes -Thumbprint $certs[$k] -Servers $servers
        if (-not $bytes) { throw "The $k Auth certificate $($certs[$k]) was not found on $($servers -join ', ') - nothing was uploaded. Use ""Renew / copy Auth certificate"" first." }
        [IO.File]::WriteAllBytes($files[$k], $bytes)
        Write-Log "Exported the public $k Auth certificate to $($files[$k])." OK
    }
    $script = Get-HybridAppScript
    $body = (($files.Values | ForEach-Object { "& $(& $q $script) -UpdateCertificate -CertificateMethod File -CertificateInformation $(& $q $_)" }) -join "`n") +
    "`nWrite-Host ''; Write-Host 'Finished. Check the output above, then close this window.' -ForegroundColor Cyan"
    $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($body))
    Write-Log "Starting a new PowerShell window: $($body -replace "`n", ' ; ')" CMD
    Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList @('-NoProfile', '-NoExit', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', $enc) | Out-Null
    Write-Log 'Sign in and answer the questions in the new window. Afterwards test, for example: Test-OAuthConnectivity -Service EWS -TargetUri https://outlook.office365.com/ews/exchange.asmx -Mailbox <on-premises mailbox>' OK
}

# ---------------------------------------------------------------------------------------------
# Certificate request (CSR) for a commercial or internal CA - tab 2
# ---------------------------------------------------------------------------------------------
function New-CertificateRequest {
    Assert-Exchange
    $servers = @(Get-SelectedServers)
    if (-not $servers) { throw 'Select at least one server on tab 1.' }
    $src = $servers[0]
    $names = @(Get-LeNames -AllowInternal)
    $subject = "CN=$($names[0])"
    $friendly = 'Exchange {0} {1:yyyy-MM-dd}' -f $names[0], (Get-Date)
    $cmd = "New-ExchangeCertificate -Server $src -GenerateRequest -SubjectName '$subject' -DomainName $($names -join ',') -KeySize 2048 -PrivateKeyExportable `$true -FriendlyName '$friendly'"
    $msg = "Create a certificate request (CSR) on $src for:`n  $($names -join "`n  ")`n`nThe private key is created on $src and marked exportable, so Step A can copy the issued certificate to the other servers. The names come from the list on tab 1b."
    if (Test-DryRun) { Write-Log "[DRY RUN] $cmd" CMD; Write-Log '[DRY RUN] the request would be saved to a .req file you choose.' CMD; return }
    $dlg = New-Object Microsoft.Win32.SaveFileDialog
    $dlg.Filter = 'Certificate request (*.req)|*.req|All files (*.*)|*.*'
    $dlg.FileName = ($names[0] -replace '^\*\.', 'wildcard.') + '.req'
    if (-not $dlg.ShowDialog($script:Window)) { return }
    if (-not (Confirm-Action $msg 'Create CSR')) { Write-Log 'Cancelled.' WARN; return }
    $req = Invoke-Step $cmd {
        New-ExchangeCertificate -Server $src -GenerateRequest -SubjectName $subject -DomainName $names -KeySize 2048 -PrivateKeyExportable $true -FriendlyName $friendly -ErrorAction Stop
    }
    $req = (@($req | Where-Object { $_ }) | ForEach-Object { "$_" }) -join "`r`n"
    if (-not $req) { throw 'New-ExchangeCertificate returned no request text.' }
    [IO.File]::WriteAllText($dlg.FileName, $req, [Text.Encoding]::ASCII)
    Write-Log "CSR saved to $($dlg.FileName). Submit it to your CA (DigiCert, Sectigo, GlobalSign ...). Internal AD CS: certreq -submit -attrib ""CertificateTemplate:WebServer"" ""$($dlg.FileName)"" ""$([IO.Path]::ChangeExtension($dlg.FileName, '.cer'))"". Then click ""Complete pending request""." OK
}

# Imports the issued certificate on the server that holds the matching pending request, then uses it as the new certificate.
function Complete-CertificateRequest {
    param([string]$Path)   # issued certificate file; default: ask with a file dialog
    Assert-Exchange
    $servers = @(Get-SelectedServers)
    if (-not $servers) { throw 'Select at least one server on tab 1.' }
    if (-not $Path) {
        $dlg = New-Object Microsoft.Win32.OpenFileDialog
        $dlg.Filter = 'Issued certificate (*.cer;*.crt;*.p7b;*.pem)|*.cer;*.crt;*.p7b;*.pem|All files (*.*)|*.*'
        if (-not $dlg.ShowDialog($script:Window)) { return }
        $Path = $dlg.FileName
    }
    $bytes = [IO.File]::ReadAllBytes($Path)
    $type = [System.Security.Cryptography.X509Certificates.X509Certificate2]::GetCertContentType($bytes)
    # Opening a PFX here could store its private key on this machine - PFX files go through Browse instead.
    if ("$type" -in 'Pfx', 'Pkcs12') { throw 'This is a PFX file (with private key). Use "Browse..." for PFX files.' }
    $coll = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2Collection
    $coll.Import($bytes)
    $leaf = @($coll | Where-Object { $c = $_; -not ($coll | Where-Object { $_.Thumbprint -ne $c.Thumbprint -and $_.Issuer -eq $c.Subject }) }) | Select-Object -First 1
    if (-not $leaf) { throw 'No certificate found in the file.' }
    $cn = $leaf.GetNameInfo([System.Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $false)
    Write-Log "Issued certificate: $($leaf.Subject), issuer $($leaf.Issuer), thumbprint $($leaf.Thumbprint), expires $($leaf.NotAfter.ToString('yyyy-MM-dd'))."
    # Pair the certificate with its request by PUBLIC KEY: only the server holding that request has the private key.
    # Matching by name alone can import it on a server without the key (a second CSR for the same name elsewhere).
    $leafKey = ConvertTo-HexString (Get-CertSpki $leaf)
    $all = @(foreach ($s in $servers) {
            foreach ($p in @(Get-ExchangeCertificate -Server $s | Where-Object { "$($_.Status)" -eq 'PendingRequest' })) {
                $pcn = if ("$($p.Subject)" -match '(?:^|,\s*)CN=([^,]+)') { $Matches[1].Trim() } else { '' }
                [pscustomobject]@{ Server = $s; Thumbprint = "$($p.Thumbprint)"; Cn = $pcn; Key = (Get-PendingRequestKey $p) }
            }
        })
    $byKey = @($all | Where-Object { $_.Key -and $_.Key -eq $leafKey })
    if ($byKey) {
        $pending = @($byKey | Select-Object -First 1)
        Write-Log "Matched by public key: the request on $($pending[0].Server) belongs to this certificate." OK
    }
    else {
        $unknown = @($all | Where-Object { -not $_.Key -and $_.Cn -eq $cn })
        $sameCnKnown = @($all | Where-Object { $_.Key -and $_.Cn -eq $cn })
        if (-not $unknown) {
            if ($sameCnKnown) { throw "The pending request(s) for CN=$cn on $(($sameCnKnown | ForEach-Object { $_.Server } | Select-Object -Unique) -join ', ') have a different public key: this certificate was issued for a CSR made elsewhere (another server, or a request that was removed). Nothing was imported." }
            throw "No pending request for CN=$cn was found on $($servers -join ', '). Select the server where you created the CSR on tab 1."
        }
        $srvs = @($unknown | ForEach-Object { $_.Server } | Select-Object -Unique)
        if ($srvs.Count -gt 1) { throw "Pending requests for CN=$cn exist on $($srvs -join ', ') and their public keys cannot be read, so the tool cannot tell which one this certificate belongs to. Select only the server where you created this CSR on tab 1 (or remove the extra request with Remove-ExchangeCertificate). Nothing was imported." }
        $pending = @($unknown | Select-Object -First 1)
        Write-Log "The public key of the pending request on $($srvs[0]) could not be read - matched by name (CN=$cn) only." WARN
    }
    $msg = "Import $Path`n  $($leaf.Subject)`n`ninto the pending request on: $($pending[0].Server)"
    if (Test-DryRun) { $msg += "`n`n(DRY RUN - nothing will be changed)" }
    if (-not (Confirm-Action $msg 'Complete pending request')) { Write-Log 'Cancelled.' WARN; return }
    $done = $null
    $s = $pending[0].Server
    $existed = [bool](Get-ExchangeCertSafe -Server $s -Thumbprint $leaf.Thumbprint)
    try {
        Invoke-Step "Import-ExchangeCertificate -Server $s -FileData <$($bytes.Length) bytes of $Path>" {
            Import-ExchangeCertificate -Server $s -FileData $bytes -ErrorAction Stop | Out-Null
        }
        if (-not (Test-DryRun)) {
            $ex = Get-ExchangeCertSafe -Server $s -Thumbprint $leaf.Thumbprint
            if ($ex -and "$($ex.HasPrivateKey)" -ne 'False') { $done = $s; Write-Log "${s}: request completed - certificate $($leaf.Thumbprint) installed with its private key." OK }
            else {
                Write-Log "${s}: the certificate was imported but has no private key here - it does not belong to this server's request." ERROR
                if ($ex -and -not $existed) {
                    # Do not leave a key-less copy behind (it would be offered in the installed list and fail later).
                    Invoke-Step "Remove-ExchangeCertificate -Server $s -Thumbprint $($leaf.Thumbprint) -Confirm:`$false   # key-less copy" {
                        Remove-ExchangeCertificate -Server $s -Thumbprint $leaf.Thumbprint -Confirm:$false -ErrorAction Stop
                    }
                    Write-Log "${s}: removed the copy without a private key again." OK
                }
            }
        }
    }
    catch { Write-Log "${s}: import FAILED: $($_.Exception.Message)" ERROR }
    if (Test-DryRun) { return }
    if (-not $done) { throw 'The certificate could not be paired with a pending request (see the log).' }
    Write-Log 'If the CA sent an intermediate certificate, it must be in the Intermediate Certification Authorities store of every server (the chain check in tab 2 shows it).'
    Update-InventoryAndInstalled
    $idx = -1
    for ($k = 0; $k -lt @($script:InstalledChoices).Count; $k++) { if ($script:InstalledChoices[$k].Thumbprint -eq $leaf.Thumbprint) { $idx = $k } }
    if ($idx -lt 0) { throw "Certificate $($leaf.Thumbprint) is installed on $done but not in the installed list - pick it under ""Or installed""." }
    $script:ui.InstalledCertCombo.SelectedIndex = $idx
    Invoke-UseInstalledCertificate
}

# ---------------------------------------------------------------------------------------------
# Step D: Exchange Online hybrid connectors - tab 3 (optional, ExchangeOnlineManagement module)
# Exchange Online checks the on-premises certificate by NAME only: inbound connector TlsSenderCertificateName,
# outbound connector TlsDomain. A renewal with the same names needs no change there; this step only fixes names
# that the new certificate no longer covers. EXO cmdlets get the prefix "Cloud" so they cannot clash with on-premises.
# ---------------------------------------------------------------------------------------------
$script:ExoPrefix = 'Cloud'

function Test-ExoConnected { [bool](Get-Command "Get-$($script:ExoPrefix)InboundConnector" -ErrorAction SilentlyContinue) }

# Loads ExchangeOnlineManagement; offers to install it from the PowerShell Gallery when it is missing.
function Import-ExoModule {
    if (Get-Module ExchangeOnlineManagement) { return }
    $psd = Find-ModuleManifest 'ExchangeOnlineManagement'
    if (-not $psd) {
        Write-Log "ExchangeOnlineManagement not found for $env:USERDOMAIN\$env:USERNAME. Searched:" WARN
        foreach ($r in Get-ModuleSearchRoots) { Write-Log ("    {0}  {1}" -f $(if (Test-Path -LiteralPath $r) { '[exists] ' } else { '[missing]' }), $r) }
        $manual = 'In Windows PowerShell (powershell.exe) run:  Install-Module ExchangeOnlineManagement -Scope CurrentUser'
        if ($script:Unattended) { throw "The ExchangeOnlineManagement module is not installed. $manual" }
        $msg = "Step D needs Microsoft's ExchangeOnlineManagement module, which is not installed for $env:USERNAME on $env:COMPUTERNAME.`n`n" +
        "Install it now from the PowerShell Gallery?`n  Install-Module ExchangeOnlineManagement -Scope CurrentUser`n`n" +
        'This only installs a module on this computer and changes nothing in Exchange, so it also runs with Dry run on. Needs internet access to www.powershellgallery.com.'
        if (-not (Confirm-Action $msg 'Install ExchangeOnlineManagement')) { throw "The ExchangeOnlineManagement module is not installed. $manual - then click the button again." }
        Install-GalleryModule -Name 'ExchangeOnlineManagement'
        $psd = Find-ModuleManifest 'ExchangeOnlineManagement'
        if (-not $psd) { throw 'Install-Module finished, but ExchangeOnlineManagement was not found in the module folders (see the log).' }
    }
    try { Import-Module $psd -ErrorAction Stop }
    catch { throw "ExchangeOnlineManagement was found at $psd but could not be loaded: $($_.Exception.Message)  [If the files were copied from another machine, run: Get-ChildItem '$(Split-Path $psd)' -Recurse | Unblock-File]" }
    Write-Log "Loaded ExchangeOnlineManagement $((Get-Module ExchangeOnlineManagement).Version) from $psd." OK
}

# Installs a module for the current user from the PowerShell Gallery (Windows PowerShell 5.1: TLS 1.2 + NuGet provider first).
function Install-GalleryModule {
    param([Parameter(Mandatory)][string]$Name)
    Write-Log "Install-Module $Name -Scope CurrentUser -Repository PSGallery" CMD
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $nuget = Get-PackageProvider -ListAvailable -Name NuGet -ErrorAction SilentlyContinue | Where-Object { $_.Version -ge [version]'2.8.5.201' }
    if (-not $nuget) { Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Scope CurrentUser -Force | Out-Null }
    Install-Module $Name -Scope CurrentUser -Repository PSGallery -Force -AllowClobber -ErrorAction Stop
    $installed = @(Get-InstalledModule $Name -ErrorAction SilentlyContinue | Select-Object -First 1)
    Write-Log "$Name installed$(if ($installed) { ": $($installed[0].Version) in $($installed[0].InstalledLocation)" })." OK
}

function Connect-ExoSession {
    if (Test-ExoConnected) { return }
    if ($script:Unattended) { throw 'Exchange Online needs an interactive sign-in - not available in an unattended run.' }
    Import-ExoModule
    Write-Log 'Connecting to Exchange Online - sign in with an Exchange administrator of the tenant (read-only until you click Step D with Dry run off).'
    Connect-ExchangeOnline -Prefix $script:ExoPrefix -ShowBanner:$false -ErrorAction Stop
    if (-not (Test-ExoConnected)) { throw 'Connected, but the connector cmdlets are not available - the account needs an Exchange administrator role in Exchange Online.' }
    $script:ExoConnectedByTool = $true
    Write-Log 'Connected to Exchange Online.' OK
}

function Invoke-Exo { param([string]$Verb, [string]$Noun, [hashtable]$Params = @{}) & "$Verb-$($script:ExoPrefix)$Noun" @Params -ErrorAction Stop }

# Does a connector name value match the certificate names, the way Exchange Online compares them?
# Inbound (TlsSenderCertificateName): exact name, or "*.domain" = any certificate name in that domain.
# Outbound (TlsDomain): host name checked like a TLS client does (a *.domain certificate covers one label).
function Test-ExoNameCovered {
    param([string]$Value, [string[]]$Names, [ValidateSet('Inbound', 'Outbound')][string]$Kind)
    $v = "$Value".Trim().ToLowerInvariant()
    $n = @($Names | ForEach-Object { "$_".ToLowerInvariant() })
    if (-not $v) { return $true }
    if ($n -contains $v) { return $true }
    if ($v.StartsWith('*.')) { $suffix = $v.Substring(1); return [bool]@($n | Where-Object { $_.EndsWith($suffix) }) }
    if ($Kind -eq 'Outbound') { return (Test-HostCovered -HostName $v -CertNames $n) }
    $false
}

# The value the HCW sets: the subject CN of the certificate (e.g. mail.contoso.com or *.contoso.com).
function Get-CertTlsDomain {
    param([string]$Subject, [string[]]$Names)
    if ("$Subject" -match '(?:^|,\s*)CN=([^,]+)') { return $Matches[1].Trim().ToLowerInvariant() }
    "$(@($Names)[0])".ToLowerInvariant()
}

# One row per on-premises connector in Exchange Online. Action: UPDATE / OK / SKIP.
function Get-ExoConnectorPlan {
    param([object[]]$Inbound, [object[]]$Outbound, [string[]]$Names, [string]$Subject, [string[]]$OwnNames)
    $target = Get-CertTlsDomain -Subject $Subject -Names $Names
    $rows = New-Object System.Collections.Generic.List[object]
    $own = { param($v, $c) "$($c.ConnectorSource)" -eq 'HybridWizard' -or (Test-ExoNameCovered -Value $v -Names $OwnNames -Kind Outbound) -or (Test-ExoNameCovered -Value $v -Names $OwnNames -Kind Inbound) }
    foreach ($c in @($Inbound | Where-Object { $_ -and "$($_.ConnectorType)" -eq 'OnPremises' })) {
        $v = "$($c.TlsSenderCertificateName)"
        $row = [pscustomobject]@{ Action = 'OK'; Type = 'Inbound'; Connector = "$($c.Identity)"; Setting = 'TlsSenderCertificateName'; Current = $v; New = ''; Note = '' }
        if (-not $v) { $row.Action = 'SKIP'; $row.Note = 'No certificate name set (identified by IP address) - not affected.' }
        elseif (Test-ExoNameCovered -Value $v -Names $Names -Kind Inbound) { $row.Note = 'Matches the new certificate - no change needed.' }
        elseif (-not (& $own $v $c)) { $row.Action = 'SKIP'; $row.Note = 'Not created by the HCW and not one of the Exchange certificates - left alone.' }
        else { $row.Action = 'UPDATE'; $row.New = $target; $row.Note = 'The new certificate does not have this name - mail from on-premises would be rejected.' }
        $rows.Add($row)
    }
    foreach ($c in @($Outbound | Where-Object { $_ -and "$($_.ConnectorType)" -eq 'OnPremises' })) {
        $v = "$($c.TlsDomain)"
        $row = [pscustomobject]@{ Action = 'OK'; Type = 'Outbound'; Connector = "$($c.Identity)"; Setting = 'TlsDomain'; Current = $v; New = ''; Note = '' }
        if ("$($c.TlsSettings)" -ne 'DomainValidation' -or -not $v) { $row.Action = 'SKIP'; $row.Note = "TlsSettings = $(if ("$($c.TlsSettings)") { $c.TlsSettings } else { 'none' }) - the certificate name is not checked." }
        elseif (Test-ExoNameCovered -Value $v -Names $Names -Kind Outbound) { $row.Note = 'Covered by the new certificate - no change needed.' }
        elseif (-not (& $own $v $c)) { $row.Action = 'SKIP'; $row.Note = 'Not created by the HCW and not one of the Exchange certificates - left alone.' }
        else { $row.Action = 'UPDATE'; $row.New = $target; $row.Note = 'Not covered by the new certificate - mail from Exchange Online to on-premises would fail.' }
        $rows.Add($row)
    }
    $rows.ToArray()   # unrolled on purpose: callers use @(...)
}

# Names of the CA certificates the selected servers use for SMTP now (to recognise connectors that belong to Exchange).
function Get-OwnSmtpNames {
    @($script:State.Inventory | Where-Object { $_.SelfSigned -ne 'True' -and ($_.Services -split '\s*,\s*') -contains 'SMTP' } |
        ForEach-Object { "$($_.Domains)" -split '\s*,\s*' } | Where-Object { $_ } | Select-Object -Unique)
}

function Get-ExoConnectorPlanLive {
    Assert-Validated
    Connect-ExoSession
    if (-not $script:State.Inventory) { Update-Inventory }
    $in = @(Invoke-Exo Get InboundConnector); $out = @(Invoke-Exo Get OutboundConnector)
    $plan = Get-ExoConnectorPlan -Inbound $in -Outbound $out -Names @($script:State.NewNames) -Subject "$($script:State.NewCert.Subject)" -OwnNames (Get-OwnSmtpNames)
    $script:ui.ExoGrid.ItemsSource = (ConvertTo-DataTable $plan @('Action', 'Type', 'Connector', 'Setting', 'Current', 'New', 'Note')).DefaultView
    if (-not $plan) { Write-Log 'Exchange Online: no on-premises (hybrid) connectors found.' OK }
    foreach ($r in $plan) { Write-Log ("Exchange Online {0} connector '{1}': {2} = {3} -> {4}{5}" -f $r.Type, $r.Connector, $r.Setting, $(if ($r.Current) { $r.Current } else { '(empty)' }), $r.Action, $(if ($r.New) { " ($($r.New))" } else { '' })) $(if ($r.Action -eq 'UPDATE') { 'WARN' } else { 'INFO' }) }
    $plan
}

function Invoke-UpdateExoConnectors {
    $plan = @(Get-ExoConnectorPlanLive)
    $todo = @($plan | Where-Object { $_.Action -eq 'UPDATE' })
    if (-not $todo) { Write-Log 'Exchange Online: nothing to change - the hybrid connectors match the new certificate.' OK; return }
    $msg = "Change these Exchange Online connectors?`n`n$(($todo | ForEach-Object { "  $($_.Type) '$($_.Connector)': $($_.Setting) $($_.Current) -> $($_.New)" }) -join "`n")`n`n" +
    'Do this right after Step C (when Exchange on-premises presents the new certificate): with the new name, Exchange Online no longer accepts the old certificate. The current values are saved to a snapshot; "Roll back from snapshot" restores them.'
    if (Test-DryRun) { $msg += "`n`n(DRY RUN - nothing will be changed)" }
    if (-not (Confirm-Action $msg 'Step D: Exchange Online connectors')) { Write-Log 'Cancelled.' WARN; return }
    $snap = [ordered]@{ Version = 2; Created = (Get-Date).ToString('s'); Before = 'StepD'; NewThumbprint = $script:State.NewThumb; Servers = [ordered]@{}; Connectors = @()
        CloudConnectors = @($plan | Where-Object { $_.Action -ne 'SKIP' } | ForEach-Object { [ordered]@{ Type = $_.Type; Identity = $_.Connector; Setting = $_.Setting; Value = $_.Current } }) }
    $path = Join-Path (Split-Path $script:LogFile) ('Snapshot_{0:yyyyMMdd_HHmmss}_before-StepD.json' -f (Get-Date))
    $snap | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $path -Encoding UTF8
    Write-Log "Saved the Exchange Online connector settings to $path." OK
    $q = { param([string]$s) "'" + ($s -replace "'", "''") + "'" }
    foreach ($r in $todo) {
        $noun = "$($r.Type)Connector"
        Write-Log "Rollback: Set-$noun -Identity $(& $q $r.Connector) -$($r.Setting) $(& $q $r.Current)   (Exchange Online)"
        try {
            Invoke-Step "Set-$noun -Identity $(& $q $r.Connector) -$($r.Setting) $(& $q $r.New)   (Exchange Online)" {
                Invoke-Exo Set $noun @{ Identity = $r.Connector; $r.Setting = $r.New }
                $now = "$((Invoke-Exo Get $noun @{ Identity = $r.Connector }).($r.Setting))"
                if ($now -eq $r.New) { Write-Log "Exchange Online: $($r.Type) '$($r.Connector)' now has $($r.Setting) = $now." OK }
                else { Write-Log "Exchange Online: $($r.Type) '$($r.Connector)' shows $($r.Setting) = $now, expected $($r.New)." ERROR }
            }
        }
        catch { Write-Log "Exchange Online: $($r.Type) '$($r.Connector)' FAILED: $($_.Exception.Message)" ERROR }
    }
    if (-not (Test-DryRun)) { Write-Log 'Exchange Online connectors updated. Send a test message in both directions (cloud mailbox <-> on-premises mailbox) and check the message trace.' OK }
}

# ---------------------------------------------------------------------------------------------
# Rolling restart - tab 4
# ---------------------------------------------------------------------------------------------
function Invoke-RollingRestart {
    Assert-Exchange
    $servers = @(Get-SelectedServers)
    if (-not $servers) { throw 'Select at least one server on tab 1.' }
    # iisreset on the server that hosts this tool's Exchange session drops the session for a moment: do it last.
    $servers = @($servers | Where-Object { $_ -ne $env:COMPUTERNAME }) + @($servers | Where-Object { $_ -eq $env:COMPUTERNAME })
    $msg = "Restart IIS (iisreset /noforce) and the Microsoft Exchange Frontend Transport service, one server at a time:`n  $($servers -join "`n  ")`n`n" +
    'After each server the tool waits until HTTPS (443) answers again before the next one, and stops if a server does not come back. Clients on that server are disconnected for a moment.'
    if (Test-DryRun) { $msg += "`n`n(DRY RUN - nothing will be changed)" }
    if (-not (Confirm-Action $msg 'Rolling restart')) { Write-Log 'Cancelled.' WARN; return }
    foreach ($s in $servers) {
        $fqdn = Get-ServerFqdn $s
        Invoke-Step "Invoke-Command -ComputerName $fqdn { iisreset /noforce }" {
            Invoke-Command -ComputerName $fqdn -ErrorAction Stop -ScriptBlock { $o = & iisreset.exe /noforce 2>&1 | Out-String; if ($LASTEXITCODE) { throw "iisreset exit code ${LASTEXITCODE}: $o" } }
        }
        Invoke-Step "Restart-Service MSExchangeFrontEndTransport on $fqdn" {
            Get-Service -ComputerName $fqdn -Name MSExchangeFrontEndTransport -ErrorAction Stop | Restart-Service -Force -ErrorAction Stop
        }
        if (Test-DryRun) { continue }
        $deadline = (Get-Date).AddMinutes(3); $served = $null
        while (-not $served) {
            try { $served = Get-RemoteTlsCertificate -HostName $fqdn -Port 443 -TimeoutMs 5000 } catch { }
            if ($served) { break }
            if ((Get-Date) -gt $deadline) { throw "$s does not answer on port 443 three minutes after the restart - stopped; the remaining servers were not restarted." }
            Wait-Ui 5
        }
        $isNew = $script:State.NewThumb -and $served.Thumbprint -eq $script:State.NewThumb
        Write-Log ('{0}: back online, port 443 serves {1}{2}.' -f $s, $served.Thumbprint, $(if ($isNew) { ' (the new certificate)' } elseif ($script:State.NewThumb) { ' - NOT the new certificate' } else { '' })) $(if ($script:State.NewThumb -and -not $isNew) { 'WARN' } else { 'OK' })
    }
    Write-Log 'Rolling restart finished. Run the verification again.' OK
}

# ---------------------------------------------------------------------------------------------
# Rollback snapshots - tab 3 (saved before Step B and Step C)
# ---------------------------------------------------------------------------------------------
function Save-ChangeSnapshot {
    param([string]$Before)
    $servers = @(Get-SelectedServers)
    Update-Inventory
    # $null = could not be read (never restored); '' = was empty (restored as empty, snapshot version 2+)
    $x509Name = { param($cmd, $s) try { "$((& $cmd -Server $s -ErrorAction Stop).X509CertificateName)" } catch { $null } }
    $srv = [ordered]@{}
    foreach ($s in $servers) {
        $srv[$s] = [ordered]@{
            # Every certificate bound to IIS, CA-issued first - a self-signed one too, so a server that had no
            # public certificate yet can be rolled back to its self-signed certificate.
            Iis               = @($script:State.Inventory | Where-Object { $_.Server -eq $s -and ($_.Services -split ',') -contains 'IIS' } |
                    Sort-Object @{ e = { $_.SelfSigned -eq 'True' } } | ForEach-Object { $_.Thumbprint })
            InternalTransport = "$($script:State.Servers[$s].InternalTransportThumb)"
            Pop               = & $x509Name 'Get-PopSettings' $s
            Imap              = & $x509Name 'Get-ImapSettings' $s
        }
    }
    $conns = New-Object System.Collections.Generic.List[object]
    try { foreach ($c in @(Get-SendConnector)) { $conns.Add([ordered]@{ Type = 'Send'; Identity = "$($c.Identity)"; Tls = "$($c.TlsCertificateName)" }) } }
    catch { Write-Log "Get-SendConnector failed: $($_.Exception.Message)" WARN }
    foreach ($s in $servers) {
        try { foreach ($c in @(Get-ReceiveConnector -Server $s)) { $conns.Add([ordered]@{ Type = 'Receive'; Identity = "$($c.Identity)"; Tls = "$($c.TlsCertificateName)" }) } }
        catch { Write-Log "${s}: Get-ReceiveConnector failed: $($_.Exception.Message)" WARN }
    }
    $hc = Get-HybridConfigSafe
    $snap = [ordered]@{
        Version = 2; Created = (Get-Date).ToString('s'); Before = $Before; NewThumbprint = $script:State.NewThumb
        Servers = $srv; Connectors = $conns.ToArray(); Hybrid = $(if ($hc) { "$($hc.TlsCertificateName)" } else { $null })
    }
    $path = Join-Path (Split-Path $script:LogFile) ('Snapshot_{0:yyyyMMdd_HHmmss}_before-{1}.json' -f (Get-Date), $Before)
    $snap | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $path -Encoding UTF8
    Write-Log "Saved the current configuration to $path (tab 3, ""Roll back from snapshot"", restores it)." OK
}

# What has to change to get back to the snapshot. One row per command; Kind selects the cmdlet.
function Get-RollbackPlan {
    param([Parameter(Mandatory)]$Snapshot)
    $plan = New-Object System.Collections.Generic.List[object]
    $q = { param([string]$s) if ($s) { "'" + ($s -replace "'", "''") + "'" } else { '$null' } }
    $add = { param($Kind, $Server, $Identity, $Value, $Text) $plan.Add([pscustomobject]@{ Kind = $Kind; Server = $Server; Identity = $Identity; Value = $Value; Text = $Text }) }
    $version = 0; [void][int]::TryParse("$($Snapshot.Version)", [ref]$version)
    foreach ($p in @($Snapshot.Servers.PSObject.Properties)) {
        $s = $p.Name; $v = $p.Value
        $want = @(@($v.Iis) | Where-Object { $_ })[0]
        if ($want) {
            $certs = @(Get-ExchangeCertificate -Server $s)
            $cur = @($certs | Where-Object { (Get-ServiceList $_) -contains 'IIS' } | ForEach-Object { "$($_.Thumbprint)" })
            if ($cur -notcontains $want) {
                if ($certs | Where-Object { "$($_.Thumbprint)" -eq $want }) { & $add 'IIS' $s $null $want "Enable-ExchangeCertificate -Server $s -Thumbprint $want -Services IIS -Force" }
                else { Write-Log "${s}: the snapshot's IIS certificate $want is no longer installed (removed on tab 5?) - IIS cannot be rolled back on this server." ERROR }
            }
        }
        if ("$($v.InternalTransport)") {
            $cur = "$((Get-TransportService -Identity $s).InternalTransportCertificateThumbprint)"
            if ($cur -ne "$($v.InternalTransport)") { & $add 'Transport' $s $null "$($v.InternalTransport)" "Set-TransportService -Identity $s -InternalTransportCertificateThumbprint $($v.InternalTransport)" }
        }
        foreach ($kind in 'Pop', 'Imap') {
            $raw = $v.$kind
            if ($null -eq $raw) { continue }                    # not readable when the snapshot was taken
            $want = "$raw"
            if (-not $want -and $version -lt 2) { continue }    # version 1 stored '' for "empty" and "not readable"
            try { $cur = "$((& "Get-${kind}Settings" -Server $s -ErrorAction Stop).X509CertificateName)" }
            catch { Write-Log "${s}: Get-${kind}Settings failed: $($_.Exception.Message) - $kind not rolled back." WARN; continue }
            if ($cur -ne $want) {
                & $add $kind $s $null $(if ($want) { $want } else { $null }) "Set-${kind}Settings -Server $s -X509CertificateName $(& $q $want)"
            }
        }
    }
    foreach ($c in @($Snapshot.Connectors)) {
        $get = if ($c.Type -eq 'Send') { 'Get-SendConnector' } else { 'Get-ReceiveConnector' }
        try { $cur = "$((& $get -Identity $c.Identity -ErrorAction Stop).TlsCertificateName)" }
        catch { Write-Log "Connector '$($c.Identity)' not found - skipped." WARN; continue }
        if ($cur -ne "$($c.Tls)") {
            $val = if ("$($c.Tls)") { "$($c.Tls)" } else { $null }
            & $add $c.Type $null $c.Identity $val "Set-$($c.Type)Connector -Identity $(& $q $c.Identity) -TlsCertificateName $(& $q $val)"
        }
    }
    if (@($Snapshot.CloudConnectors).Count) {
        if (-not (Test-ExoConnected)) { Write-Log 'The snapshot contains Exchange Online connectors: click "Check Exchange Online connectors" on tab 3 to sign in, then roll back again to restore them.' WARN }
        else {
            foreach ($c in @($Snapshot.CloudConnectors)) {
                # Exchange Online rows: Server holds the setting name (TlsSenderCertificateName / TlsDomain)
                try { $cur = "$((Invoke-Exo Get "$($c.Type)Connector" @{ Identity = "$($c.Identity)" }).($c.Setting))" }
                catch { Write-Log "Exchange Online connector '$($c.Identity)' not found - skipped." WARN; continue }
                if ($cur -ne "$($c.Value)") { & $add "Exo$($c.Type)" $c.Setting $c.Identity "$($c.Value)" "Set-$($c.Type)Connector -Identity $(& $q $c.Identity) -$($c.Setting) $(& $q "$($c.Value)")   (Exchange Online)" }
            }
        }
    }
    if ($null -ne $Snapshot.Hybrid) {
        $hc = Get-HybridConfigSafe
        if ($hc -and "$($hc.TlsCertificateName)" -ne "$($Snapshot.Hybrid)") {
            $val = if ("$($Snapshot.Hybrid)") { "$($Snapshot.Hybrid)" } else { $null }
            & $add 'Hybrid' $null $null $val "Set-HybridConfiguration -TlsCertificateName $(& $q $val)"
        }
    }
    $plan.ToArray()
}

function Invoke-Rollback {
    param([string]$Path)
    Assert-Exchange
    if (-not $Path) {
        $dlg = New-Object Microsoft.Win32.OpenFileDialog
        $dlg.InitialDirectory = Split-Path $script:LogFile
        $dlg.Filter = 'Snapshot (Snapshot_*.json)|Snapshot_*.json|All files (*.*)|*.*'
        if (-not $dlg.ShowDialog($script:Window)) { return }
        $Path = $dlg.FileName
    }
    $snap = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    Write-Log "Rollback: comparing the current configuration with $Path (saved $($snap.Created), before $($snap.Before))."
    $plan = @(Get-RollbackPlan -Snapshot $snap)
    if (-not $plan) { Write-Log 'Nothing to roll back - the configuration matches the snapshot.' OK; return }
    $msg = "Restore this configuration from the snapshot?`n`n$(($plan | ForEach-Object { '  ' + $_.Text }) -join "`n")`n`nThe new certificate stays installed (and enabled for SMTP); only the settings above change."
    if (Test-DryRun) { $msg += "`n`n(DRY RUN - nothing will be changed)" }
    if (-not (Confirm-Action $msg 'Roll back')) { Write-Log 'Rollback cancelled.' WARN; return }
    foreach ($r in $plan) {
        try {
            Invoke-Step $r.Text {
                switch ($r.Kind) {
                    'IIS' { Enable-ExchangeCertificate -Server $r.Server -Thumbprint $r.Value -Services IIS -Force -ErrorAction Stop }
                    'Transport' { Set-TransportService -Identity $r.Server -InternalTransportCertificateThumbprint $r.Value -ErrorAction Stop }
                    'Pop' { Set-PopSettings -Server $r.Server -X509CertificateName $r.Value -ErrorAction Stop }
                    'Imap' { Set-ImapSettings -Server $r.Server -X509CertificateName $r.Value -ErrorAction Stop }
                    'Send' { Set-SendConnector -Identity $r.Identity -TlsCertificateName $r.Value -ErrorAction Stop }
                    'Receive' { Set-ReceiveConnector -Identity $r.Identity -TlsCertificateName $r.Value -ErrorAction Stop }
                    'Hybrid' { Set-HybridConfiguration -TlsCertificateName $r.Value -ErrorAction Stop }
                    'ExoInbound' { Invoke-Exo Set InboundConnector @{ Identity = $r.Identity; $r.Server = $r.Value } }
                    'ExoOutbound' { Invoke-Exo Set OutboundConnector @{ Identity = $r.Identity; $r.Server = $r.Value } }
                }
                Write-Log "Restored: $($r.Text)" OK
            }
        }
        catch { Write-Log "Rollback step failed: $($r.Text): $($_.Exception.Message)" ERROR }
    }
    if (-not (Test-DryRun)) { Update-Inventory; Write-Log 'Rollback done. Wait a few minutes for transport, restart services if needed (tab 4, Rolling restart), then verify.' OK }
}

# ---------------------------------------------------------------------------------------------
# Edge Transport package - tab 3 (Edge servers are not in AD, so the tool cannot reach them)
# ---------------------------------------------------------------------------------------------
$script:EdgeScriptTemplate = @'
<#
    Generated by ExchangeCertTool on __DATE__ for certificate __THUMB__
    (__SUBJECT__).

    Run on each Edge Transport server in an elevated Exchange Management Shell:
        .\Install-EdgeCertificate.ps1 -WhatIf                   # show what would happen
        .\Install-EdgeCertificate.ps1                           # import and enable for SMTP
        .\Install-EdgeCertificate.ps1 -UpdatePinnedConnectors   # also switch receive connectors that pin another certificate

    The internal transport (default SMTP) certificate is kept, so the Edge Subscription stays valid.
    Delete this folder when you are done: certificate.pfx contains the private key.
#>
param([switch]$WhatIf, [switch]$UpdatePinnedConnectors)
$ErrorActionPreference = 'Stop'
$thumb = '__THUMB__'
$tls = '__TLSNAME__'
$pfx = Join-Path $PSScriptRoot 'certificate.pfx'
$server = $env:COMPUTERNAME
function Invoke-EdgeStep([string]$Text, [scriptblock]$Action) {
    if ($WhatIf) { Write-Host "[WhatIf] $Text" -ForegroundColor Cyan } else { Write-Host $Text -ForegroundColor Cyan; & $Action }
}

$before = "$((Get-TransportService -Identity $server).InternalTransportCertificateThumbprint)"
Write-Host "Internal transport certificate (used by the Edge Subscription): $before"
if (Get-ExchangeCertificate -Thumbprint $thumb -ErrorAction SilentlyContinue) { Write-Host "Certificate $thumb is already imported." -ForegroundColor Green }
else {
    $pw = Read-Host 'PFX password' -AsSecureString
    Invoke-EdgeStep 'Import-ExchangeCertificate -FileData <certificate.pfx> -Password <hidden>' { Import-ExchangeCertificate -FileData ([IO.File]::ReadAllBytes($pfx)) -Password $pw | Out-Null }
}
Invoke-EdgeStep "Enable-ExchangeCertificate -Thumbprint $thumb -Services SMTP -Force" { Enable-ExchangeCertificate -Thumbprint $thumb -Services SMTP -Force }
if (-not $WhatIf) {
    $after = "$((Get-TransportService -Identity $server).InternalTransportCertificateThumbprint)"
    if ($before -and $after -ne $before) {
        Invoke-EdgeStep "Set-TransportService -Identity $server -InternalTransportCertificateThumbprint $before   # restore" {
            Set-TransportService -Identity $server -InternalTransportCertificateThumbprint $before
        }
    }
}
foreach ($c in @(Get-ReceiveConnector -Server $server)) {
    $cur = "$($c.TlsCertificateName)"
    if (-not $cur -or $cur -eq $tls) { continue }
    if ($UpdatePinnedConnectors) {
        Write-Host "Rollback: Set-ReceiveConnector -Identity '$($c.Identity)' -TlsCertificateName '$cur'"
        Invoke-EdgeStep "Set-ReceiveConnector -Identity '$($c.Identity)' -TlsCertificateName '$tls'" { Set-ReceiveConnector -Identity $c.Identity -TlsCertificateName $tls }
    }
    else { Write-Host "Connector '$($c.Identity)' pins $cur - run again with -UpdatePinnedConnectors to switch it to the new certificate." -ForegroundColor Yellow }
}
Write-Host 'Done. If port 25 still offers the old certificate, restart MSExchangeTransport in a quiet period. Then delete this folder.' -ForegroundColor Green
'@

function New-EdgePackage {
    Assert-Validated
    if (-not $script:State.PfxPath) { throw 'The Edge package needs the PFX file: Edge servers are not in Active Directory, so the certificate cannot be copied from Exchange. Load the PFX on tab 2.' }
    $dir = Join-Path (Split-Path $script:LogFile) ('EdgePackage_{0:yyyyMMdd_HHmmss}' -f (Get-Date))
    $msg = "Create a folder with a copy of the PFX and an install script for Edge Transport servers?`n`n  $dir`n`n" +
    'The PFX password is not stored - the script asks for it. Copy the folder to each Edge server, run Install-EdgeCertificate.ps1 in the Exchange Management Shell, then delete the folder.'
    if (-not (Confirm-Action $msg 'Edge Transport package')) { Write-Log 'Cancelled.' WARN; return }
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    Copy-Item -LiteralPath $script:State.PfxPath -Destination (Join-Path $dir 'certificate.pfx')
    $new = $script:State.NewCert
    $tls = "<I>$($new.Issuer)<S>$($new.Subject)"
    $text = $script:EdgeScriptTemplate.Replace('__DATE__', (Get-Date).ToString('yyyy-MM-dd HH:mm')).Replace('__THUMB__', $script:State.NewThumb)
    $text = $text.Replace('__SUBJECT__', ($new.Subject -replace '#>', '')).Replace('__TLSNAME__', ($tls -replace "'", "''"))
    [IO.File]::WriteAllText((Join-Path $dir 'Install-EdgeCertificate.ps1'), $text, (New-Object System.Text.UTF8Encoding($true)))
    Write-Log "Edge Transport package created: $dir (certificate.pfx + Install-EdgeCertificate.ps1). It contains the private key - delete it after use." OK
}

# ---------------------------------------------------------------------------------------------
# HAProxy package - tab 3 (a load balancer that terminates TLS needs the same certificate as Exchange)
# ---------------------------------------------------------------------------------------------
# The PFX is converted to HAProxy's PEM format ON the HAProxy host with openssl, so the private key is never
# written unencrypted on Windows. Written with LF line endings (this .ps1 is stored with CRLF).
$script:HaproxyScriptTemplate = @'
#!/usr/bin/env bash
# Generated by ExchangeCertTool on __DATE__ for certificate __THUMB__
# (__SUBJECT__).
#
# Installs the certificate on an HAProxy host that terminates TLS for Exchange. Run as root in this folder:
#   bash install-haproxy-cert.sh --check                  # convert and verify only, change nothing
#   bash install-haproxy-cert.sh                          # install to __TARGET__
#   bash install-haproxy-cert.sh /etc/haproxy/certs/x.pem # install to another file
# Environment: HAPROXY_CFG (default /etc/haproxy/haproxy.cfg), BACKUP_DIR (default /root/haproxy-cert-backups),
#              PFXPASS (PFX password; asked for when not set).
# The previous file is backed up OUTSIDE the certificate folder (HAProxy loads every file in a 'crt' folder).
# Delete this folder afterwards: certificate.pfx contains the private key.
set -euo pipefail
THUMB='__THUMB__'
NAME='__NAME__'
CHECK_ONLY=0
if [ "${1:-}" = "--check" ]; then CHECK_ONLY=1; shift; fi
TARGET="${1:-__TARGET__}"
CFG="${HAPROXY_CFG:-/etc/haproxy/haproxy.cfg}"
BACKUP_DIR="${BACKUP_DIR:-/root/haproxy-cert-backups}"
DIR="$(cd "$(dirname "$0")" && pwd)"
PFX="$DIR/certificate.pfx"
fail() { echo "ERROR: $*" >&2; exit 1; }
command -v openssl >/dev/null || fail "openssl is not installed."
[ -f "$PFX" ] || fail "certificate.pfx not found next to this script."
umask 077
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
if [ -z "${PFXPASS:-}" ]; then read -rsp "PFX password: " PFXPASS; echo; fi
export PFXPASS
# OpenSSL 3 needs -legacy for PFX files with older encryption (common for Windows/Posh-ACME exports).
p12() { openssl pkcs12 -in "$PFX" -passin env:PFXPASS "$@" 2>/dev/null || openssl pkcs12 -legacy -in "$PFX" -passin env:PFXPASS "$@"; }
p12 -clcerts -nokeys -out "$WORK/leaf.raw" || fail "cannot read certificate.pfx (wrong password?)"
p12 -cacerts -nokeys -out "$WORK/chain.raw" || true
p12 -nocerts -nodes -out "$WORK/key.raw" || fail "cannot read the private key from certificate.pfx"
unset PFXPASS
pem_certs() { sed -n '/-----BEGIN CERTIFICATE-----/,/-----END CERTIFICATE-----/p' "$1"; }
pem_certs "$WORK/leaf.raw" > "$WORK/leaf.pem"
FP="$(openssl x509 -in "$WORK/leaf.pem" -noout -fingerprint -sha1 | cut -d= -f2 | tr -d ':' | tr 'a-f' 'A-F')"
[ "$FP" = "$THUMB" ] || fail "certificate.pfx contains $FP, expected $THUMB."
openssl pkey -in "$WORK/key.raw" -out "$WORK/key.pem" 2>/dev/null || fail "the private key in certificate.pfx cannot be read."
[ "$(openssl x509 -in "$WORK/leaf.pem" -noout -pubkey | openssl sha256)" = "$(openssl pkey -in "$WORK/key.pem" -pubout | openssl sha256)" ] ||
    fail "the private key does not belong to the certificate."
{ cat "$WORK/leaf.pem"; [ -s "$WORK/chain.raw" ] && pem_certs "$WORK/chain.raw"; cat "$WORK/key.pem"; } > "$WORK/haproxy.pem"
echo "Certificate: $(openssl x509 -in "$WORK/leaf.pem" -noout -subject), $(openssl x509 -in "$WORK/leaf.pem" -noout -enddate)"
echo "Chain certificates: $(grep -c 'BEGIN CERTIFICATE' "$WORK/haproxy.pem") (including the certificate)"
if [ "$CHECK_ONLY" = 1 ]; then echo "Check OK - nothing was changed."; exit 0; fi
[ -f "$CFG" ] || fail "$CFG not found (set HAPROXY_CFG)."
command -v haproxy >/dev/null || fail "haproxy is not on PATH - run this on the HAProxy host. Nothing was changed."
if ! grep -qF "$TARGET" "$CFG" && ! grep -qF "$(dirname "$TARGET")" "$CFG"; then
    echo "WARNING: $CFG does not mention $TARGET or its folder. If HAProxy only passes TLS through (mode tcp), it needs no certificate."
fi
mkdir -p "$(dirname "$TARGET")" "$BACKUP_DIR"
BACKUP=""
if [ -f "$TARGET" ]; then
    BACKUP="$BACKUP_DIR/$(basename "$TARGET").$(date +%Y%m%d%H%M%S)"
    n=1; while [ -e "$BACKUP" ]; do BACKUP="$BACKUP_DIR/$(basename "$TARGET").$(date +%Y%m%d%H%M%S)-$n"; n=$((n+1)); done   # never overwrite an earlier backup
    cp -p "$TARGET" "$BACKUP"; echo "Backup: $BACKUP"
fi
cp "$WORK/haproxy.pem" "$TARGET.new"
chmod 600 "$TARGET.new"
mv -f "$TARGET.new" "$TARGET"
if ! haproxy -c -f "$CFG"; then
    echo "HAProxy configuration check FAILED - restoring the previous certificate." >&2
    if [ -n "$BACKUP" ]; then cp -p "$BACKUP" "$TARGET"; else rm -f "$TARGET"; fi
    exit 1
fi
if command -v systemctl >/dev/null; then systemctl reload haproxy; else service haproxy reload; fi
echo "Installed $TARGET and reloaded HAProxy."
echo "Check: echo | openssl s_client -connect 127.0.0.1:443 -servername $NAME 2>/dev/null | openssl x509 -noout -fingerprint -sha1"
echo "Then run tab 4 of ExchangeCertTool with this HAProxy as an extra endpoint, and delete this folder."
'@

function New-HaproxyPackage {
    Assert-Validated
    if (-not $script:State.PfxPath) { throw 'The HAProxy package needs the PFX file (HAProxy is not an Exchange server, so the certificate cannot be copied from Exchange). Load the PFX on tab 2, e.g. with "Load last Let''s Encrypt/ACME certificate".' }
    $names = @($script:State.NewNames)
    $name = @($names | Where-Object { $_ -notmatch '\*' } | Select-Object -First 1)[0]
    if (-not $name) { $name = (@($names)[0]) -replace '^\*\.', 'mail.' }
    $target = '/etc/haproxy/certs/{0}.pem' -f (($names | Select-Object -First 1) -replace '^\*\.', 'wildcard.')
    $dir = Join-Path (Split-Path $script:LogFile) ('HaproxyPackage_{0:yyyyMMdd_HHmmss}' -f (Get-Date))
    $msg = "Create a folder with a copy of the PFX and an install script for HAProxy?`n`n  $dir`n`n" +
    "Copy it to the HAProxy host and run: bash install-haproxy-cert.sh --check, then bash install-haproxy-cert.sh (default target $target).`n`n" +
    'The script converts the PFX with openssl on the HAProxy host, checks the thumbprint and the key, backs up the old file outside the certificate folder, runs haproxy -c and reloads (restores the old file if the check fails). The PFX password is not stored. Only needed if HAProxy terminates TLS (mode http / ssl crt); TCP passthrough needs nothing.'
    if (-not (Confirm-Action $msg 'HAProxy package')) { Write-Log 'Cancelled.' WARN; return }
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    Copy-Item -LiteralPath $script:State.PfxPath -Destination (Join-Path $dir 'certificate.pfx')
    $subject = ("$($script:State.NewCert.Subject)" -replace '[
\n]', ' ')
    $text = $script:HaproxyScriptTemplate.Replace('__DATE__', (Get-Date).ToString('yyyy-MM-dd HH:mm')).Replace('__THUMB__', "$($script:State.NewThumb)".ToUpperInvariant())
    $text = $text.Replace('__SUBJECT__', $subject).Replace('__NAME__', ($name -replace "'", '')).Replace('__TARGET__', $target)
    $text = $text -replace "`r`n", "`n"
    [IO.File]::WriteAllText((Join-Path $dir 'install-haproxy-cert.sh'), $text, (New-Object System.Text.UTF8Encoding($false)))
    Write-Log "HAProxy package created: $dir (certificate.pfx + install-haproxy-cert.sh). Copy it, e.g.: scp -r `"$dir`" root@<haproxy>:/root/  - then run bash install-haproxy-cert.sh --check on the HAProxy host. It contains the private key - delete it after use." OK
}

# ---------------------------------------------------------------------------------------------
# Free ACME certificates (Let's Encrypt, ZeroSSL, Google, SSL.com, Actalis) via Posh-ACME - tab "1b\"
# ---------------------------------------------------------------------------------------------
$script:Le = @{
    Mode       = $null      # 'HTTP' | 'DNSManual' | 'DNSPlugin'
    Plugin     = $null
    PluginArgs = $null
    Challenges = @()        # pending challenge objects (see New-LeChallenge)
    Names      = @()
}
$script:LeHttpPort = 80
$script:LeDnsResolvers = @('1.1.1.1', '8.8.8.8')
$script:LeWebConfig = @'
<?xml version="1.0" encoding="UTF-8"?>
<!-- Created by ExchangeCertTool for ACME HTTP-01 validation. Safe to delete. -->
<configuration>
  <system.webServer>
    <httpRedirect enabled="false" />
    <staticContent>
      <clear />
      <mimeMap fileExtension="." mimeType="text/plain" />
    </staticContent>
    <handlers>
      <clear />
      <add name="StaticFile" path="*" verb="GET,HEAD" modules="StaticFileModule" resourceType="Either" requireAccess="Read" />
    </handlers>
  </system.webServer>
</configuration>
'@

# Folders searched for Posh-ACME in addition to $env:PSModulePath. Windows PowerShell 5.1 does not see
# modules installed from PowerShell 7 (Documents\PowerShell\Modules), and a user-level PSModulePath
# environment variable or redirected Documents folder can hide the normal CurrentUser path.
function Get-ModuleSearchRoots {
    $docs = @([Environment]::GetFolderPath('MyDocuments'), (Join-Path $env:USERPROFILE 'Documents'))
    if ($env:OneDrive) { $docs += (Join-Path $env:OneDrive 'Documents') }
    $roots = @(Join-Path $PSScriptRoot 'Modules')   # portable copy: Save-Module <name> -Path .\Modules
    foreach ($d in ($docs | Where-Object { $_ } | Select-Object -Unique)) {
        $roots += (Join-Path $d 'WindowsPowerShell\Modules')
        $roots += (Join-Path $d 'PowerShell\Modules')
    }
    $roots += (Join-Path $env:ProgramFiles 'WindowsPowerShell\Modules')
    $roots += (Join-Path $env:ProgramFiles 'PowerShell\Modules')
    $roots += @($env:PSModulePath -split ';' | Where-Object { $_ })
    @($roots | Where-Object { $_ } | Select-Object -Unique)
}

# Path of the newest <Name>.psd1 in the module folders of Windows PowerShell, PowerShell 7, OneDrive and .\Modules, or $null.
# Windows PowerShell 5.1 does not search the PowerShell 7 folders itself, so modules installed from pwsh are found here too.
function Find-ModuleManifest {
    param([Parameter(Mandatory)][string]$Name)
    $found = New-Object System.Collections.Generic.List[object]
    foreach ($root in Get-ModuleSearchRoots) {
        $dir = Join-Path $root $Name
        if (-not (Test-Path -LiteralPath $dir -PathType Container)) { continue }
        foreach ($psd in @(Get-ChildItem -LiteralPath $dir -Filter "$Name.psd1" -Recurse -Depth 1 -File -ErrorAction SilentlyContinue)) {
            $ver = [version]'0.0'
            try { $ver = [version](Import-PowerShellDataFile -LiteralPath $psd.FullName).ModuleVersion } catch { }
            $found.Add([pscustomobject]@{ Path = $psd.FullName; Version = $ver })
        }
    }
    $best = $found | Sort-Object Version -Descending | Select-Object -First 1
    if ($best) { return $best.Path }
    return $null
}

function Find-PoshAcmeManifest { Find-ModuleManifest 'Posh-ACME' }

function Test-PoshAcme { [bool](Get-Command New-PAOrder -ErrorAction SilentlyContinue) -or [bool](Find-PoshAcmeManifest) }

function Write-PoshAcmeDiagnostics {
    Write-Log "Posh-ACME not found for $env:USERDOMAIN\$env:USERNAME (PowerShell $($PSVersionTable.PSVersion), $([IntPtr]::Size * 8)-bit). Searched:" WARN
    foreach ($r in Get-ModuleSearchRoots) { Write-Log ("    {0}  {1}" -f $(if (Test-Path -LiteralPath $r) { '[exists] ' } else { '[missing]' }), $r) }
    Write-Log 'Install it in WINDOWS PowerShell (powershell.exe, not pwsh) as the same user that runs this tool: Install-Module Posh-ACME -Scope CurrentUser. Offline: Save-Module Posh-ACME -Path <tool folder>\Modules on another machine and copy the folder.' WARN
}

function Import-PoshAcme {
    if (Get-Command New-PAOrder -ErrorAction SilentlyContinue) { return }
    $psd = Find-PoshAcmeManifest
    if (-not $psd) {
        Write-PoshAcmeDiagnostics
        throw 'The Posh-ACME module was not found. Click "Install Posh-ACME" (see the log for the folders searched).'
    }
    try { Import-Module $psd -Force -ErrorAction Stop }
    catch {
        $policy = (Get-ExecutionPolicy -List | Where-Object { "$($_.ExecutionPolicy)" -ne 'Undefined' } | ForEach-Object { "$($_.Scope)=$($_.ExecutionPolicy)" }) -join ', '
        throw "Posh-ACME was found at $psd but could not be loaded: $($_.Exception.Message)  [Execution policy: $policy. If the files were copied from another machine, run: Get-ChildItem '$(Split-Path $psd)' -Recurse | Unblock-File]"
    }
    $onPath = [bool](Get-Module -ListAvailable -Name Posh-ACME)
    Write-Log "Loaded Posh-ACME $((Get-Module Posh-ACME).Version) from $psd$(if (-not $onPath) { ' (not on PSModulePath - loaded by full path)' })."
}

function Update-LeModuleStatus {
    if (-not (Test-PoshAcme)) {
        $script:ui.LeModuleText.Text = 'Posh-ACME: NOT found (needed for free ACME certificates). See the log for the folders searched.'
        $script:ui.LeModuleText.Foreground = [System.Windows.Media.Brushes]::Firebrick
        Write-PoshAcmeDiagnostics
        return
    }
    try {
        Import-PoshAcme
        $v = (Get-Module Posh-ACME).Version
        $script:ui.LeModuleText.Text = "Posh-ACME: installed$(if ($v) { " ($v)" })."
        $script:ui.LeModuleText.ToolTip = (Get-Module Posh-ACME).ModuleBase
        $script:ui.LeModuleText.Foreground = [System.Windows.Media.Brushes]::DarkGreen
        $current = $script:ui.LePluginCombo.Text
        $script:ui.LePluginCombo.Items.Clear()
        foreach ($p in @(Get-PAPlugin | Where-Object { "$($_.ChallengeType)" -eq 'dns-01' -and $_.Name -ne 'Manual' } | Sort-Object Name)) {
            [void]$script:ui.LePluginCombo.Items.Add("$($p.Name)")
        }
        if ($current) { $script:ui.LePluginCombo.Text = $current }
    }
    catch {
        $script:ui.LeModuleText.Text = 'Posh-ACME: found, but it could not be loaded - see the log.'
        $script:ui.LeModuleText.Foreground = [System.Windows.Media.Brushes]::Firebrick
        Write-Log "Posh-ACME check failed: $($_.Exception.Message)" ERROR
    }
}

function Install-PoshAcme {
    $existing = Find-PoshAcmeManifest
    if ($existing) { Write-Log "Posh-ACME is already installed: $existing" OK; Update-LeModuleStatus; return }
    $msg = "Install the Posh-ACME module from the PowerShell Gallery for the current user ($env:USERNAME) on $env:COMPUTERNAME?`n`nNeeds internet access to www.powershellgallery.com."
    if (Test-DryRun) { $msg += "`n`n(DRY RUN - nothing will be changed)" }
    if (-not (Confirm-Action $msg 'Install Posh-ACME')) { Write-Log 'Install cancelled.' WARN; return }
    Invoke-Step 'Install-Module Posh-ACME -Scope CurrentUser -Repository PSGallery' {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $nuget = Get-PackageProvider -ListAvailable -Name NuGet -ErrorAction SilentlyContinue |
            Where-Object { $_.Version -ge [version]'2.8.5.201' }
        if (-not $nuget) { Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Scope CurrentUser -Force | Out-Null }
        Install-Module Posh-ACME -Scope CurrentUser -Repository PSGallery -Force -AllowClobber -ErrorAction Stop
        $installed = @(Get-InstalledModule Posh-ACME -ErrorAction SilentlyContinue | Select-Object -First 1)
        Write-Log "Posh-ACME installed$(if ($installed) { ": $($installed[0].Version) in $($installed[0].InstalledLocation)" })." OK
    }
    Update-LeModuleStatus
}

# ---------------------------------------------------------------------------------------------
# Cloudflare DNS (DNS-01 automatic) - uses the Posh-ACME "Cloudflare" plugin with a scoped API token
# ---------------------------------------------------------------------------------------------
$script:CfApi = 'https://api.cloudflare.com/client/v4'
$script:CfTokenFile = Join-Path $env:LOCALAPPDATA 'ExchangeCertTool\cloudflare-token.dpapi'

function Get-CfToken {
    $t = $script:ui.LeCfTokenBox.Password.Trim()
    if (-not $t) { throw 'Enter the Cloudflare API token.' }
    if ($t -match '\s') { throw 'The Cloudflare API token must not contain spaces.' }
    $t
}

function Invoke-CfApi {
    param([Parameter(Mandatory)][string]$Path, [string]$Method = 'GET', [hashtable]$Query, $Body, [Parameter(Mandatory)][string]$Token)
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $uri = $script:CfApi + $Path
    if ($Query) { $uri += '?' + (($Query.GetEnumerator() | ForEach-Object { '{0}={1}' -f $_.Key, [uri]::EscapeDataString("$($_.Value)") }) -join '&') }
    $p = @{ Uri = $uri; Method = $Method; Headers = @{ Authorization = "Bearer $Token" }; ContentType = 'application/json'; UseBasicParsing = $true; TimeoutSec = 30; ErrorAction = 'Stop' }
    if ($null -ne $Body) { $p.Body = ($Body | ConvertTo-Json -Compress -Depth 5) }
    try { Invoke-RestMethod @p }
    catch {
        $detail = $_.Exception.Message
        try {
            $resp = $_.Exception.Response
            if ($resp) {
                $sr = New-Object System.IO.StreamReader($resp.GetResponseStream()); $raw = $sr.ReadToEnd(); $sr.Close()
                $j = $raw | ConvertFrom-Json
                if ($j.errors) { $detail = (@($j.errors | ForEach-Object { "$($_.code): $($_.message)" }) -join '; ') }
            }
        }
        catch { }
        if ($_.ErrorDetails -and $_.ErrorDetails.Message) {
            try { $j = $_.ErrorDetails.Message | ConvertFrom-Json; if ($j.errors) { $detail = (@($j.errors | ForEach-Object { "$($_.code): $($_.message)" }) -join '; ') } } catch { }
        }
        throw "Cloudflare API $Method $Path failed: $detail"
    }
}

# Finds the deepest Cloudflare zone that contains $Name (same logic as the Posh-ACME plugin).
function Find-CfZone {
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Token)
    $pieces = ($Name -replace '^\*\.', '').Split('.')
    for ($i = 0; $i -lt ($pieces.Count - 1); $i++) {
        $candidate = $pieces[$i..($pieces.Count - 1)] -join '.'
        $r = Invoke-CfApi -Path '/zones' -Query @{ name = $candidate } -Token $Token
        if ($r.result -and @($r.result).Count -gt 0) { return @($r.result)[0] }
    }
    return $null
}

function Test-CloudflareSetup {
    param([switch]$Quiet)
    $token = Get-CfToken
    $names = @(Get-LeNames)
    $rows = New-Object System.Collections.Generic.List[object]
    $ok = $true

    try {
        $v = Invoke-CfApi -Path '/user/tokens/verify' -Token $token
        $rows.Add([pscustomobject]@{ Name = '(API token)'; Type = 'verify'; Record = "status: $($v.result.status)"; Value = ''; Status = $(if ("$($v.result.status)" -eq 'active') { 'PASS' } else { 'FAIL - token is not active' }) })
        if ("$($v.result.status)" -ne 'active') { $ok = $false }
    }
    catch {
        # Account-owned tokens cannot use /user/tokens/verify; the zone lookups below still prove they work.
        $rows.Add([pscustomobject]@{ Name = '(API token)'; Type = 'verify'; Record = ''; Value = ''; Status = "INFO - $($_.Exception.Message) (normal for account-owned tokens; zone checks below decide)" })
    }

    $zones = @{}
    foreach ($n in $names) {
        try {
            $z = Find-CfZone -Name $n -Token $token
            if (-not $z) {
                $rows.Add([pscustomobject]@{ Name = $n; Type = 'zone'; Record = ''; Value = ''; Status = 'FAIL - no Cloudflare zone found. The token needs Zone:Read for this zone, or the domain is not on Cloudflare DNS.' })
                $ok = $false; continue
            }
            $zones["$($z.id)"] = $z
            $rows.Add([pscustomobject]@{ Name = $n; Type = 'zone'; Record = "_acme-challenge.$($n -replace '^\*\.', '')"; Value = "zone $($z.name)"; Status = $(if ("$($z.status)" -eq 'active') { 'PASS' } else { "WARN - zone status is '$($z.status)'" }) })
        }
        catch { $rows.Add([pscustomobject]@{ Name = $n; Type = 'zone'; Record = ''; Value = ''; Status = "FAIL - $($_.Exception.Message)" }); $ok = $false }
    }

    foreach ($z in $zones.Values) {
        try {
            [void](Invoke-CfApi -Path "/zones/$($z.id)/dns_records" -Query @{ type = 'TXT'; per_page = 5 } -Token $token)
            $rows.Add([pscustomobject]@{ Name = $z.name; Type = 'DNS read'; Record = ''; Value = ''; Status = 'PASS' })
        }
        catch { $rows.Add([pscustomobject]@{ Name = $z.name; Type = 'DNS read'; Record = ''; Value = ''; Status = "FAIL - $($_.Exception.Message)" }); $ok = $false; continue }

        $testName = "_certtool-test-$([guid]::NewGuid().ToString('N').Substring(0, 8)).$($z.name)"
        if (Test-DryRun) {
            Write-Log "[DRY RUN] would create and delete TXT $testName in zone $($z.name) to prove DNS edit permission" CMD
            $rows.Add([pscustomobject]@{ Name = $z.name; Type = 'DNS edit'; Record = $testName; Value = ''; Status = 'SKIPPED - untick Dry run to test write access (creates and deletes one TXT record)' })
            continue
        }
        try {
            Write-Log "Cloudflare: create TXT $testName (write test)" CMD
            $created = Invoke-CfApi -Path "/zones/$($z.id)/dns_records" -Method POST -Body @{ type = 'TXT'; name = $testName; content = 'exchange-cert-tool write test'; ttl = 60 } -Token $token
            try {
                Write-Log "Cloudflare: delete TXT $testName" CMD
                [void](Invoke-CfApi -Path "/zones/$($z.id)/dns_records/$($created.result.id)" -Method DELETE -Token $token)
                $rows.Add([pscustomobject]@{ Name = $z.name; Type = 'DNS edit'; Record = $testName; Value = ''; Status = 'PASS (created and deleted a test TXT record)' })
            }
            catch {
                $rows.Add([pscustomobject]@{ Name = $z.name; Type = 'DNS edit'; Record = $testName; Value = ''; Status = "WARN - created but could not delete: $($_.Exception.Message). Delete it in the Cloudflare dashboard." })
            }
        }
        catch { $rows.Add([pscustomobject]@{ Name = $z.name; Type = 'DNS edit'; Record = $testName; Value = ''; Status = "FAIL - $($_.Exception.Message). The token needs Zone > DNS > Edit." }); $ok = $false }
    }

    foreach ($r in $rows) { Write-Log ("Cloudflare check {0} [{1}]: {2}" -f $r.Name, $r.Type, $r.Status) $(if ($r.Status -like 'FAIL*') { 'ERROR' } elseif ($r.Status -like 'PASS*') { 'OK' } else { 'INFO' }) }
    if (-not $Quiet) {
        $script:ui.LeGrid.ItemsSource = (ConvertTo-DataTable $rows.ToArray() @('Name', 'Type', 'Record', 'Value', 'Status')).DefaultView
        $script:ui.LeStatusText.Text = if ($ok) { 'Cloudflare token works for all names.' } else { 'Cloudflare check found problems - see the Status column.' }
    }
    if ($ok) { Save-CfToken }
    return $ok
}

function Save-CfToken {
    if (-not $script:ui.LeCfRememberCheck.IsChecked -or -not $script:ui.LeCfTokenBox.Password) {
        if (Test-Path -LiteralPath $script:CfTokenFile) { Remove-Item -LiteralPath $script:CfTokenFile -Force; Write-Log 'Removed the saved Cloudflare token.' }
        return
    }
    if (Test-Path -LiteralPath $script:CfTokenFile) {
        # Already saved? (called on every focus change and at close - keep the log quiet)
        try {
            $saved = (Get-Content -LiteralPath $script:CfTokenFile -Raw).Trim() | ConvertTo-SecureString
            if ((New-Object System.Net.NetworkCredential('', $saved)).Password -ceq $script:ui.LeCfTokenBox.Password) { return }
        }
        catch { }   # unreadable (another user's file): overwrite it below
    }
    $dir = Split-Path $script:CfTokenFile
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    # DPAPI (CurrentUser): only this Windows user on this machine can decrypt it.
    $script:ui.LeCfTokenBox.SecurePassword | ConvertFrom-SecureString | Set-Content -LiteralPath $script:CfTokenFile -Encoding ASCII
    Write-Log "Cloudflare token saved encrypted for $env:USERDOMAIN\$env:USERNAME ($script:CfTokenFile)."
}

function Restore-CfToken {
    if (-not (Test-Path -LiteralPath $script:CfTokenFile)) { return }
    try {
        $sec = Get-Content -LiteralPath $script:CfTokenFile -Raw | ForEach-Object { $_.Trim() } | ConvertTo-SecureString
        $script:ui.LeCfTokenBox.Password = (New-Object System.Net.NetworkCredential('', $sec)).Password
        $script:ui.LeCfRememberCheck.IsChecked = $true
        Write-Log 'Loaded the saved Cloudflare token.'
    }
    catch { Write-Log "Could not read the saved Cloudflare token (saved by another user?): $($_.Exception.Message)" WARN }
}

# Hint: are the names hosted on Cloudflare DNS? (public NS lookup, no token needed)
function Get-CfDnsHint {
    $names = @()
    try { $names = @(Get-LeNames) } catch { return }
    $onCf = @()
    foreach ($n in $names) {
        $pieces = ($n -replace '^\*\.', '').Split('.')
        for ($i = 0; $i -lt ($pieces.Count - 1); $i++) {
            $cand = $pieces[$i..($pieces.Count - 1)] -join '.'
            $ns = @(Resolve-PublicName -Name $cand -Type NS | Where-Object { $_.Type -eq 'NS' -and "$($_.Section)" -eq 'Answer' } | ForEach-Object { "$($_.NameHost)" })
            if ($ns) { if ($ns -match '\.ns\.cloudflare\.com$') { $onCf += $cand }; break }
        }
    }
    $onCf = @($onCf | Select-Object -Unique)
    if ($onCf) {
        Write-Log "Public DNS for $($onCf -join ', ') is hosted on Cloudflare - the ""DNS-01 automatic: Cloudflare"" option can create the TXT records for you." OK
        $script:ui.LeCfDetectedText.Text = "Detected: $($onCf -join ', ') uses Cloudflare DNS."
    }
}

function Get-LeMode {
    if ($script:ui.LeCfRadio.IsChecked) { return 'Cloudflare' }
    if ($script:ui.LeDnsManualRadio.IsChecked) { return 'DNSManual' }
    if ($script:ui.LeDnsPluginRadio.IsChecked) { return 'DNSPlugin' }
    return 'HTTP'
}

function Get-LeNames {
    param([switch]$AllowInternal)   # CSR for an internal CA
    $names = @($script:ui.LeNamesBox.Text -split '[\r\n,;\s]+' |
        ForEach-Object { $_.Trim().TrimEnd('.').ToLowerInvariant() } | Where-Object { $_ } | Select-Object -Unique)
    if (-not $names) { throw 'Enter at least one name for the certificate.' }
    foreach ($n in $names) {
        if ($n -notmatch '^(\*\.)?([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]{0,61}[a-z0-9]$') { throw "Not a valid DNS name: $n" }
        if (-not $AllowInternal -and $n -match '\.(local|lan|internal|corp|intra|localdomain|home|private)$') { throw "Public CAs cannot issue certificates for internal names: $n" }
    }
    if ($names.Count -gt 100) { throw "ACME certificates allow at most 100 names (you have $($names.Count))." }
    $names
}

function Resolve-PublicName {
    param([Parameter(Mandatory)][string]$Name, [string]$Type = 'A')
    foreach ($srv in $script:LeDnsResolvers) {
        try { return @(Resolve-DnsName -Name $Name -Type $Type -Server $srv -DnsOnly -QuickTimeout -ErrorAction Stop) }
        catch { }
    }
    return @()
}

function Get-LePublicAddress {
    param([string]$Name)
    $r = @(Resolve-PublicName -Name $Name -Type A)
    $ips = @($r | Where-Object { $_.Type -eq 'A' } | ForEach-Object { "$($_.IPAddress)" })
    $cname = @($r | Where-Object { $_.Type -eq 'CNAME' } | ForEach-Object { "$($_.NameHost)" }) | Select-Object -First 1
    if (-not $ips) { return 'NOT in public DNS' }
    ($(if ($cname) { "CNAME $cname -> " } else { '' })) + ($ips -join ', ')
}

$script:LeInternalNamePattern = '\.(local|lan|internal|corp|intra|localdomain|home|private)$'

# The CA-issued certificate(s) currently bound to IIS on the selected servers, from the inventory.
function Get-CurrentIisCertificates {
    Assert-Exchange
    $servers = Get-SelectedServers
    if (-not $servers) { throw 'Select at least one server on tab 1.' }
    if (-not $script:State.Inventory) { Update-Inventory }
    $rows = @($script:State.Inventory | Where-Object {
            $servers -contains $_.Server -and $_.SelfSigned -ne 'True' -and (($_.Services -split ',') -contains 'IIS') })
    foreach ($g in ($rows | Group-Object Thumbprint | Sort-Object @{ e = { $_.Count }; Descending = $true }, @{ e = { $_.Group[0].NotAfter }; Descending = $true })) {
        $r = $g.Group[0]
        [pscustomobject]@{
            Thumbprint = $r.Thumbprint; Subject = $r.Subject; NotAfter = $r.NotAfter; Issuer = $r.Issuer
            Servers    = @($g.Group | ForEach-Object { $_.Server })
            Domains    = @("$($r.Domains)" -split '\s*,\s*' | Where-Object { $_ })
        }
    }
}

function Set-LeNamesFromCurrentCert {
    param([switch]$Auto)
    $certs = @(Get-CurrentIisCertificates)
    if (-not $certs) {
        $m = 'No CA-issued certificate is bound to IIS on the selected servers (only self-signed).'
        if ($Auto) { Write-Log "$m Names not filled from a certificate." ; return $false }
        throw "$m Use ""Fill from Exchange URLs"" instead."
    }
    $names = New-Object System.Collections.Generic.List[string]
    $skipped = New-Object System.Collections.Generic.List[string]
    foreach ($c in $certs) {
        $cn = if ("$($c.Subject)" -match '(?:^|,\s*)CN=([^,]+)') { $Matches[1].Trim() } else { $null }
        foreach ($n in @($cn) + $c.Domains) {
            if (-not $n) { continue }
            $n = $n.Trim().TrimEnd('.').ToLowerInvariant()
            if ($n -match $script:LeInternalNamePattern -or $n -notmatch '\.' -or $n -match '^[\d.]+$') { if (-not $skipped.Contains($n)) { $skipped.Add($n) }; continue }
            if (-not $names.Contains($n)) { $names.Add($n) }
        }
        Write-Log ("Current IIS certificate on {0}: {1} {2}, expires {3:yyyy-MM-dd}, issuer {4}" -f ($c.Servers -join ', '), $c.Thumbprint, $c.Subject, $c.NotAfter, $c.Issuer)
    }
    if ($certs.Count -gt 1) { Write-Log "The selected servers use $($certs.Count) different certificates - the names of all of them were combined." WARN }
    foreach ($s in $skipped) { Write-Log "Skipping $s (internal name or IP - public CAs cannot issue for it)." WARN }
    if (-not $names.Count) {
        if ($Auto) { Write-Log 'The current certificate has no public names usable for a public CA.' WARN; return $false }
        throw 'The current certificate has no public names usable for a public CA.'
    }
    $script:ui.LeNamesBox.Text = ($names -join "`r`n")
    if (($names -match '^\*') -and $script:ui.LeHttpRadio.IsChecked) {
        $script:ui.LeDnsManualRadio.IsChecked = $true
        Write-Log 'The current certificate contains a wildcard name - switched the challenge type to DNS-01 (HTTP-01 cannot validate wildcards).' WARN
    }
    Write-Log "Filled $($names.Count) name(s) from the current certificate. Review the list before requesting." OK
    return $true
}

# Called after the inventory loads: fill the names only if the box is still empty.
function Invoke-LeAutoFill {
    if ($script:ui.LeNamesBox.Text.Trim()) { return }
    try {
        if (-not (Set-LeNamesFromCurrentCert -Auto)) { Set-LeNamesFromExchange }
        Get-CfDnsHint
    }
    catch { Write-Log "Could not pre-fill certificate names: $($_.Exception.Message)" WARN }
}

function Set-LeNamesFromExchange {
    Assert-Exchange
    $servers = Get-SelectedServers
    if (-not $servers) { throw 'Select at least one server on tab 1.' }
    $hosts = New-Object System.Collections.Generic.List[string]
    foreach ($h in @(Get-ExchangeHostNames -Servers $servers | Select-Object -ExpandProperty Host -Unique)) {
        if ($h -match $script:LeInternalNamePattern -or $h -notmatch '\.') {
            Write-Log "Skipping internal name $h (public CAs cannot issue for it)." WARN; continue
        }
        if (-not $hosts.Contains($h)) { $hosts.Add($h) }
    }
    try {
        foreach ($d in @(Get-AcceptedDomain)) {
            $ad = "autodiscover.$($d.DomainName)".ToLowerInvariant()
            if ($ad -match '\*' -or $hosts.Contains($ad)) { continue }
            if (@(Resolve-PublicName -Name $ad -Type A | Where-Object { $_.Type -in 'A', 'CNAME' }).Count) { $hosts.Add($ad) }
            else { Write-Log "$ad has no public DNS record - not added." }
        }
    }
    catch { Write-Log "Get-AcceptedDomain failed: $($_.Exception.Message)" WARN }
    if (-not $hosts.Count) { throw 'No public host names found on the Exchange virtual directories.' }
    $script:ui.LeNamesBox.Text = ($hosts -join "`r`n")
    foreach ($h in $hosts) { Write-Log ("  {0,-35} public DNS: {1}" -f $h, (Get-LePublicAddress $h)) }
    Write-Log "Filled $($hosts.Count) name(s) from Exchange URLs. Review the list before requesting." OK
}

function ConvertFrom-LePluginArgs {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '', Justification = 'Converts a plugin secret the admin typed (secure:...) INTO a SecureString for Posh-ACME; it is never logged.')]
    param([string]$Text)
    $h = @{}
    foreach ($line in ($Text -split "`r?`n")) {
        $l = $line.Trim()
        if (-not $l -or $l.StartsWith('#')) { continue }
        if ($l -notmatch '^([A-Za-z][A-Za-z0-9_]*)\s*=\s*(.*)$') { throw "Plugin argument lines must look like Name=Value (problem: '$($l.Split('=')[0])')." }
        $n = $Matches[1]; $v = $Matches[2].Trim()
        if ($v -match '^secure:(.*)$') { $h[$n] = ConvertTo-SecureString $Matches[1] -AsPlainText -Force }
        elseif ($v -match '^(?i:true|false)$') { $h[$n] = [bool]::Parse($v) }
        elseif ($v -match '^\[(.*)\]$') { $h[$n] = @($Matches[1] -split '\s*,\s*' | Where-Object { $_ }) }
        else { $h[$n] = $v }
    }
    $h
}

function Get-LeWebroots {
    $template = $script:ui.LeWebrootBox.Text.Trim()
    if (-not $template) { throw 'Enter the webroot path for HTTP-01.' }
    $servers = Get-SelectedServers
    if (-not $servers) { throw 'Select the servers on tab 1. The challenge file goes to every selected server, because a load balancer can send the CA''s validation request to any of them.' }
    foreach ($s in $servers) {
        $fqdn = if ($script:State.Servers.ContainsKey($s) -and $script:State.Servers[$s].Fqdn) { $script:State.Servers[$s].Fqdn } else { $s }
        [pscustomobject]@{ Server = $s; Fqdn = $fqdn; Root = (($template -replace '\{server\}', $s) -replace '\{fqdn\}', $fqdn) }
    }
}

function Write-LeChallengeFile {
    param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$Token, [Parameter(Mandatory)][string]$Content)
    if (-not (Test-Path -LiteralPath $Root)) { throw "Webroot not reachable: $Root" }
    $dir = Join-Path $Root '.well-known\acme-challenge'
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $wc = Join-Path $dir 'web.config'
    if (-not (Test-Path -LiteralPath $wc)) { [IO.File]::WriteAllText($wc, $script:LeWebConfig, $utf8) }
    $file = Join-Path $dir $Token
    [IO.File]::WriteAllText($file, $Content, $utf8)
    $file
}

function Invoke-LeHttpProbe {
    param([Parameter(Mandatory)][string]$Target, [Parameter(Mandatory)][string]$HostHeader, [Parameter(Mandatory)][string]$Token)
    $url = 'http://{0}:{1}/.well-known/acme-challenge/{2}' -f $Target, $script:LeHttpPort, $Token
    $req = [System.Net.HttpWebRequest]::Create($url)
    $req.Host = $HostHeader
    $req.AllowAutoRedirect = $false
    $req.Timeout = 10000
    $req.Proxy = $null
    $resp = $null
    try { $resp = $req.GetResponse() }
    catch {
        $ex = $_.Exception
        while ($ex -and -not ($ex -is [System.Net.WebException])) { $ex = $ex.InnerException }
        if ($ex -and $ex.Response) { $resp = $ex.Response }
        else { return [pscustomobject]@{ Ok = $false; Status = 'no response'; Body = ''; Detail = $_.Exception.Message } }
    }
    try {
        $code = [int]$resp.StatusCode
        $sr = New-Object System.IO.StreamReader($resp.GetResponseStream())
        $body = $sr.ReadToEnd(); $sr.Close()
        $loc = $resp.Headers['Location']
        [pscustomobject]@{ Ok = ($code -eq 200); Status = $code; Body = $body.Trim(); Detail = $(if ($loc) { "redirects to $loc" } else { '' }) }
    }
    finally { $resp.Close() }
}

function Get-LeProbeHint {
    param($Probe)
    if ($Probe.Ok) { return '' }
    switch -Regex ("$($Probe.Status)") {
        '^30\d' { return 'IIS redirects this path; CAs follow redirects only to the same name on 80/443. Check HTTP Redirect on Default Web Site.' }
        '^403' { return '"Require SSL" is probably set on Default Web Site - HTTP-01 needs plain HTTP on port 80.' }
        '^404' { return 'File not served - is the webroot path the physical path of Default Web Site?' }
        'no response' { return 'Port 80 not reachable from here (firewall, or IIS not listening on 80).' }
        default { return '' }
    }
}

function New-LeChallenge {
    param($Auth, [string]$Type)
    [pscustomobject]@{
        Fqdn      = "$($Auth.fqdn)"
        DnsId     = "$($Auth.DNSId)"
        Type      = $Type
        Token     = $(if ($Type -eq 'http-01') { "$($Auth.HTTP01Token)" } else { "$($Auth.DNS01Token)" })
        Url       = $(if ($Type -eq 'http-01') { "$($Auth.HTTP01Url)" } else { "$($Auth.DNS01Url)" })
        Record    = ''
        Value     = ''
        Files     = New-Object System.Collections.Generic.List[string]
        Published = $false
        Status    = 'pending'
    }
}

function Show-LeChallenges {
    $rows = foreach ($c in $script:Le.Challenges) {
        [pscustomobject]@{
            Name   = $c.Fqdn
            Type   = $c.Type
            Record = $(if ($c.Type -eq 'dns-01') { "$($c.Record)  (TXT)" } else { "http://$($c.DnsId)/.well-known/acme-challenge/$($c.Token)" })
            Value  = $c.Value
            Status = $c.Status
        }
    }
    $script:ui.LeGrid.ItemsSource = (ConvertTo-DataTable @($rows) @('Name', 'Type', 'Record', 'Value', 'Status')).DefaultView
    Update-Ui
}

function Wait-Ui {
    param([double]$Seconds)
    $end = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $end) { Update-Ui; Start-Sleep -Milliseconds 200 }
}

function Test-LeHttpSetup {
    $names = @(Get-LeNames | Where-Object { $_ -notmatch '^\*' })
    if (-not $names) { throw 'Only wildcard names entered - HTTP-01 cannot be used for wildcards.' }
    $roots = @(Get-LeWebroots)
    $token = 'certtool-test-' + [guid]::NewGuid().ToString('N').Substring(0, 12)
    $content = 'ok-' + [guid]::NewGuid().ToString('N')
    if (Test-DryRun) {
        foreach ($r in $roots) { Write-Log "[DRY RUN] would write test file $($r.Root)\.well-known\acme-challenge\$token and request it via http://$($r.Fqdn)/ for each name" CMD }
        Write-Log 'Untick Dry run to actually run the HTTP-01 test (it writes and then deletes a small text file).' INFO
        return
    }
    $rows = New-Object System.Collections.Generic.List[object]
    $files = New-Object System.Collections.Generic.List[string]
    try {
        foreach ($r in $roots) {
            try { $files.Add((Write-LeChallengeFile -Root $r.Root -Token $token -Content $content)); Write-Log "$($r.Server): wrote test file to $($r.Root)" }
            catch { $rows.Add([pscustomobject]@{ Name = $r.Server; Type = 'write'; Record = $r.Root; Value = ''; Status = "FAIL: $($_.Exception.Message)" }) }
        }
        foreach ($r in $roots) {
            foreach ($n in $names) {
                $p = Invoke-LeHttpProbe -Target $r.Fqdn -HostHeader $n -Token $token
                $ok = $p.Ok -and $p.Body -eq $content
                $status = if ($ok) { 'PASS' } else { "FAIL ($($p.Status)) $($p.Detail) $(Get-LeProbeHint $p)".Trim() }
                $rows.Add([pscustomobject]@{ Name = $n; Type = "via $($r.Server)"; Record = "http://$($r.Fqdn)/.well-known/acme-challenge/ (Host: $n)"; Value = ''; Status = $status })
                Write-Log ("HTTP-01 test {0} via {1}: {2}" -f $n, $r.Server, $status) $(if ($ok) { 'OK' } else { 'WARN' })
            }
        }
        foreach ($n in $names) {
            $pub = Get-LePublicAddress $n
            $rows.Add([pscustomobject]@{ Name = $n; Type = 'public DNS'; Record = $pub; Value = ''; Status = $(if ($pub -like 'NOT*') { 'FAIL - name must resolve publicly' } else { 'INFO - port 80 on this address must reach the Exchange servers' }) })
        }
    }
    finally {
        foreach ($f in $files) { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue }
        if ($files.Count) { Write-Log "Removed $($files.Count) test file(s)." }
    }
    $script:ui.LeGrid.ItemsSource = (ConvertTo-DataTable $rows.ToArray() @('Name', 'Type', 'Record', 'Value', 'Status')).DefaultView
    $script:ui.LeStatusText.Text = 'HTTP-01 test done. This checks IIS on each server from inside your network; it cannot prove that port 80 from the internet reaches Exchange (check your firewall / load balancer).'
}

# Free ACME certificate authorities supported by Posh-ACME (order = combo box order).
# EC-only endpoints (SSLCOM_ECC) are left out on purpose: Exchange needs RSA certificates.
$script:AcmeProviders = @(
    [pscustomobject]@{ Name = 'Let''s Encrypt'; Label = 'Let''s Encrypt - Staging (test, untrusted)'; Server = 'LE_STAGE'; Staging = $true; Eab = $false
        Help = 'No account needed. Use Staging first to prove the challenge works.'; Limits = '' }
    [pscustomobject]@{ Name = 'Let''s Encrypt'; Label = 'Let''s Encrypt - Production'; Server = 'LE_PROD'; Staging = $false; Eab = $false
        Help = 'No account needed.'; Limits = 'Let''s Encrypt allows 5 certificates for the same set of names per week.' }
    [pscustomobject]@{ Name = 'ZeroSSL'; Label = 'ZeroSSL'; Server = 'ZEROSSL_PROD'; Staging = $false; Eab = $true
        Help = 'Needs EAB credentials (only for the first request). Click "Get from e-mail" to generate them from the contact e-mail, or copy them from app.zerossl.com > Developer > EAB Credentials.'; Limits = '' }
    [pscustomobject]@{ Name = 'Google Trust Services'; Label = 'Google Trust Services - Staging (test, untrusted)'; Server = 'GOOGLE_STAGE'; Staging = $true; Eab = $true
        Help = 'Needs a Google Cloud project. In Cloud Shell: gcloud services enable publicca.googleapis.com ; gcloud config set api_endpoint_overrides/publicca https://preprod-publicca.googleapis.com/ ; gcloud publicca external-account-keys create  -> keyId = EAB key ID, b64MacKey = HMAC key. Staging keys only work on staging. Use within 7 days.'; Limits = '' }
    [pscustomobject]@{ Name = 'Google Trust Services'; Label = 'Google Trust Services - Production'; Server = 'GOOGLE_PROD'; Staging = $false; Eab = $true
        Help = 'Needs a Google Cloud project. In Cloud Shell: gcloud services enable publicca.googleapis.com ; gcloud publicca external-account-keys create  -> keyId = EAB key ID, b64MacKey = HMAC key. Use within 7 days.'; Limits = '' }
    [pscustomobject]@{ Name = 'SSL.com'; Label = 'SSL.com (RSA)'; Server = 'SSLCOM_RSA'; Staging = $false; Eab = $true
        Help = 'Needs a free SSL.com account. Copy the ACME credentials (account key = EAB key ID, HMAC key) from your SSL.com dashboard.'; Limits = '' }
    [pscustomobject]@{ Name = 'Actalis'; Label = 'Actalis'; Server = 'ACTALIS_PROD'; Staging = $false; Eab = $true
        Help = 'Needs a free Actalis account with the free ACME certificate product. Copy the EAB KID and HMAC key from the Actalis dashboard.'; Limits = '' }
)

function Get-AcmeProvider {
    $i = 0
    if ($script:ui -and $script:ui.LeProviderCombo -and $script:ui.LeProviderCombo.SelectedIndex -ge 0) { $i = $script:ui.LeProviderCombo.SelectedIndex }
    $script:AcmeProviders[$i]
}

function Update-AcmeProviderUi {
    $pr = Get-AcmeProvider
    $script:ui.LeEabPanel.Visibility = if ($pr.Eab) { 'Visible' } else { 'Collapsed' }
    $script:ui.LeZeroSslEabButton.Visibility = if ($pr.Server -eq 'ZEROSSL_PROD') { 'Visible' } else { 'Collapsed' }
    $script:ui.LeProviderHelpText.Text = $pr.Help
    $script:ui.LeTosCheck.Content = "I accept the $($pr.Name) subscriber agreement / terms of service"
    $script:ui.LeTosCheck.IsChecked = $false
    $script:ui.LeEabKidBox.Text = ''
    $script:ui.LeEabHmacBox.Password = ''
}

function Get-ZeroSslEab {
    $email = $script:ui.LeEmailBox.Text.Trim()
    if ($email -notmatch '^[^@\s]+@[^@\s]+\.[^@\s]+$') { throw 'Enter a valid contact e-mail first - ZeroSSL ties the EAB credentials to it.' }
    $msg = "Ask ZeroSSL (api.zerossl.com) for EAB credentials for $email?`n`nThis registers the address with ZeroSSL if it is new."
    if (Test-DryRun) { $msg += "`n`n(DRY RUN - ZeroSSL is not contacted)" }
    if (-not (Confirm-Action $msg 'ZeroSSL EAB')) { Write-Log 'Cancelled.' WARN; return }
    if (Test-DryRun) { Write-Log "[DRY RUN] POST https://api.zerossl.com/acme/eab-credentials-email email=$email" CMD; return }
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    Write-Log "POST https://api.zerossl.com/acme/eab-credentials-email email=$email" CMD
    $r = Invoke-RestMethod -Method Post -Uri 'https://api.zerossl.com/acme/eab-credentials-email' -Body @{ email = $email } -UseBasicParsing -TimeoutSec 30
    if (-not $r.success -or -not $r.eab_kid -or -not $r.eab_hmac_key) {
        throw "ZeroSSL did not return EAB credentials: $(($r | ConvertTo-Json -Compress -Depth 3) -replace '"eab_hmac_key":"[^"]*"', '"eab_hmac_key":"<hidden>"')"
    }
    $script:ui.LeEabKidBox.Text = "$($r.eab_kid)"
    $script:ui.LeEabHmacBox.Password = "$($r.eab_hmac_key)"
    Write-Log "ZeroSSL EAB credentials received (key ID $($r.eab_kid))." OK
}

function Start-LeRequest {
    $names = @(Get-LeNames)
    $mode = Get-LeMode
    if ($mode -eq 'HTTP' -and ($names -match '^\*')) { throw 'Wildcard names need DNS-01. Choose a DNS-01 option or remove the wildcard.' }
    $provider = Get-AcmeProvider
    if (-not $script:ui.LeTosCheck.IsChecked) { throw "Tick ""I accept the $($provider.Name) subscriber agreement"" first." }
    if ($script:Le.Challenges.Count) { throw 'A previous request still has challenges in place. Click "Continue" or "Clean up challenges" first.' }
    $email = $script:ui.LeEmailBox.Text.Trim()
    if ($email -and $email -notmatch '^[^@\s]+@[^@\s]+\.[^@\s]+$') { throw "Not a valid e-mail address: $email" }
    $acmeServer = $provider.Server
    $eabKid = $script:ui.LeEabKidBox.Text.Trim()
    $eabHmac = $script:ui.LeEabHmacBox.Password.Trim()
    if ($provider.Eab -and [bool]$eabKid -ne [bool]$eabHmac) { throw 'Enter both the EAB key ID and the EAB HMAC key (or neither, if an ACME account for this provider already exists).' }
    $keyLen = "$($script:ui.LeKeyCombo.SelectedItem.Content)"
    $plugin = $null; $pluginArgs = $null; $roots = @()
    if ($mode -eq 'Cloudflare') {
        $null = Get-CfToken
        if (-not (Test-DryRun)) {
            Write-Log 'Checking the Cloudflare token and zones before ordering...'
            if (-not (Test-CloudflareSetup -Quiet)) { throw 'The Cloudflare check failed - click "Test Cloudflare token" to see the details.' }
        }
        $mode = 'DNSPlugin'
        $plugin = 'Cloudflare'
        $pluginArgs = @{ CFToken = $script:ui.LeCfTokenBox.SecurePassword.Copy() }
    }
    elseif ($mode -eq 'DNSPlugin') {
        $plugin = $script:ui.LePluginCombo.Text.Trim()
        if (-not $plugin) { throw 'Choose a DNS plugin (e.g. Cloudflare, Route53, Azure).' }
        $pluginArgs = ConvertFrom-LePluginArgs $script:ui.LePluginArgsBox.Text
    }
    if ($mode -eq 'HTTP') { $roots = @(Get-LeWebroots) }

    $modeText = @{ HTTP = 'HTTP-01 (file in IIS)'; DNSManual = 'DNS-01 (you add TXT records)'; DNSPlugin = $(if ($plugin -eq 'Cloudflare') { 'DNS-01 automatic via Cloudflare API' } else { "DNS-01 via plugin $plugin" }) }[$mode]
    $msg = "Request a certificate from $($provider.Label)`n`n" +
    "Names:`n  $($names -join "`n  ")`n`nChallenge: $modeText`nKey: RSA $keyLen"
    if ($mode -eq 'HTTP') { $msg += "`n`nChallenge files will be written to:`n  $(($roots | ForEach-Object { $_.Root }) -join "`n  ")" }
    if ($provider.Limits) { $msg += "`n`n$($provider.Limits) Test with a staging provider first." }
    if (Test-DryRun) { $msg += "`n`n(DRY RUN - $($provider.Name) is not contacted, nothing is written)" }
    if (-not (Confirm-Action $msg "$($provider.Name) request")) { Write-Log 'Request cancelled.' WARN; return }

    if (Test-DryRun) {
        Write-Log "[DRY RUN] Set-PAServer $acmeServer" CMD
        Write-Log "[DRY RUN] New-PAAccount -AcceptTOS$(if ($email) { " -Contact $email" })$(if ($eabKid) { " -ExtAcctKID $eabKid -ExtAcctHMACKey <hidden>" }) (only if no account exists yet)" CMD
        Write-Log "[DRY RUN] New-PAOrder -Domain $($names -join ',') -KeyLength $keyLen -PfxPass <random> -Force" CMD
        switch ($mode) {
            'HTTP' { foreach ($r in $roots) { Write-Log "[DRY RUN] write <token> + web.config to $($r.Root)\.well-known\acme-challenge\" CMD } }
            'DNSManual' { Write-Log '[DRY RUN] show _acme-challenge TXT records for you to create, then wait for "Continue"' CMD }
            'DNSPlugin' { Write-Log "[DRY RUN] Publish-Challenge/Save-Challenge -Plugin $plugin -PluginArgs <$(@($pluginArgs.Keys) -join ', ')>" CMD }
        }
        Write-Log '[DRY RUN] Send-ChallengeAck, wait for validation, Submit-OrderFinalize, Complete-PAOrder, remove challenges, load fullchain.pfx into tab 2' CMD
        return
    }

    Import-PoshAcme
    Write-Log "Set-PAServer $acmeServer" CMD
    Set-PAServer $acmeServer
    $acct = Get-PAAccount
    if (-not $acct -or "$($acct.status)" -ne 'valid') {
        if ($provider.Eab -and -not $eabKid) {
            throw "$($provider.Name) needs EAB credentials to create the ACME account on this server. $($provider.Help)"
        }
        Write-Log "New-PAAccount -AcceptTOS$(if ($email) { " -Contact $email" })$(if ($eabKid) { " -ExtAcctKID $eabKid -ExtAcctHMACKey <hidden>" })" CMD
        $acctArgs = @{ AcceptTOS = $true; Force = $true }
        if ($email) { $acctArgs.Contact = $email }
        if ($eabKid) { $acctArgs.ExtAcctKID = $eabKid; $acctArgs.ExtAcctHMACKey = $eabHmac }
        $acct = New-PAAccount @acctArgs
    }
    elseif ($eabKid) { Write-Log "An ACME account for $($provider.Name) already exists ($($acct.id)) - the EAB credentials were not needed." }
    Write-Log "ACME account: $($acct.id) ($acmeServer)"

    Write-Log "New-PAOrder -Domain $($names -join ',') -KeyLength $keyLen -PfxPass <random> -Force" CMD
    $order = New-PAOrder -Domain $names -KeyLength $keyLen -PfxPassSecure (New-RandomSecurePassword) -FriendlyName ("Exchange {0} {1:yyyy-MM-dd}" -f $names[0], (Get-Date)) -Force
    Write-Log "Order $($order.Name) created, status $($order.status)."

    $script:Le.Provider = $provider
    if ($plugin -eq 'Cloudflare') { Save-CfToken }
    $script:Le.Mode = $mode; $script:Le.Plugin = $plugin; $script:Le.PluginArgs = $pluginArgs; $script:Le.Names = $names
    $script:Le.UiMode = Get-LeMode   # 'Cloudflare' is kept apart from other plugins for the renewal settings
    $challenges = New-Object System.Collections.Generic.List[object]
    try {
        foreach ($a in @($order | Get-PAAuthorization)) {
            if ("$($a.status)" -eq 'valid') { Write-Log "$($a.fqdn): already authorized (reused)." OK; continue }
            if ("$($a.status)" -ne 'pending') { throw "Authorization for $($a.fqdn) is '$($a.status)'." }
            if ($mode -eq 'HTTP') {
                if (-not $a.HTTP01Token) { throw "The CA offered no HTTP-01 challenge for $($a.fqdn)." }
                $c = New-LeChallenge $a 'http-01'
                $c.Value = Get-KeyAuthorization $c.Token
                foreach ($r in $roots) {
                    $c.Files.Add((Write-LeChallengeFile -Root $r.Root -Token $c.Token -Content $c.Value))
                    Write-Log "$($c.Fqdn): challenge file written on $($r.Server)."
                }
                foreach ($r in $roots) {
                    $p = Invoke-LeHttpProbe -Target $r.Fqdn -HostHeader $c.DnsId -Token $c.Token
                    if ($p.Ok -and $p.Body -eq $c.Value) { Write-Log "$($c.Fqdn): served correctly by $($r.Server)." OK }
                    else { Write-Log "$($c.Fqdn): NOT served correctly by $($r.Server) ($($p.Status) $($p.Detail)). $(Get-LeProbeHint $p)" WARN }
                }
            }
            else {
                if (-not $a.DNS01Token) { throw "The CA offered no DNS-01 challenge for $($a.fqdn)." }
                $c = New-LeChallenge $a 'dns-01'
                $c.Record = "_acme-challenge.$($c.DnsId)"
                $c.Value = Get-KeyAuthorization $c.Token -ForDNS
                if ($mode -eq 'DNSPlugin') {
                    Write-Log "Publish-Challenge $($c.DnsId) -Plugin $plugin" CMD
                    Publish-Challenge -Domain $c.DnsId -Account $acct -Token $c.Token -Plugin $plugin -PluginArgs $pluginArgs
                    $c.Published = $true
                }
            }
            $challenges.Add($c)
        }
        $script:Le.Challenges = $challenges.ToArray()
        if ($mode -eq 'DNSPlugin' -and $challenges.Count) {
            Write-Log "Save-Challenge -Plugin $plugin" CMD
            Save-Challenge -Plugin $plugin -PluginArgs $pluginArgs
        }
    }
    catch {
        $script:Le.Challenges = $challenges.ToArray()
        Clear-LeChallenges
        throw
    }
    Show-LeChallenges

    if ($mode -eq 'DNSManual' -and $challenges.Count) {
        $script:ui.LeStatusText.Text = 'Create these TXT records in your public DNS zone (one record per row; the same name can have two values). Then click "Check DNS records" and "Continue (records added)".'
        Write-Log 'Waiting for you to add the TXT records shown in the grid, then click "Continue (records added)".' WARN
        foreach ($c in $challenges) { Write-Log ("  TXT  {0}  =  {1}" -f $c.Record, $c.Value) }
        return
    }
    Complete-LeRequest
}

function New-RandomSecurePassword {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '', Justification = 'Wraps a freshly generated random password in a SecureString; the plain value exists only in memory.')]
    param()
    $bytes = New-Object byte[] 24
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
    ConvertTo-SecureString ([Convert]::ToBase64String($bytes) -replace '[+/=]', 'x') -AsPlainText -Force
}

function Test-LeDnsRecords {
    param([switch]$Quiet)
    $dns = @($script:Le.Challenges | Where-Object { $_.Type -eq 'dns-01' })
    if (-not $dns) { if (-not $Quiet) { throw 'No pending DNS-01 challenges.' } return $true }
    $all = $true
    foreach ($c in $dns) {
        $found = @()
        foreach ($srv in $script:LeDnsResolvers) {
            try { $found += @(Resolve-DnsName -Name $c.Record -Type TXT -Server $srv -DnsOnly -QuickTimeout -ErrorAction Stop | Where-Object { $_.Type -eq 'TXT' } | ForEach-Object { $_.Strings -join '' }) }
            catch { }
        }
        $ok = $found -contains $c.Value
        $c.Status = if ($ok) { 'TXT visible' } elseif ($found) { 'TXT found, wrong value' } else { 'TXT not visible yet' }
        if (-not $ok) { $all = $false }
        if (-not $Quiet) { Write-Log ("{0}: {1}" -f $c.Record, $c.Status) $(if ($ok) { 'OK' } else { 'WARN' }) }
    }
    Show-LeChallenges
    return $all
}

function Complete-LeRequest {
    Import-PoshAcme
    $order = Get-PAOrder -Refresh
    if (-not $order) { throw 'No current Posh-ACME order. Click "Request certificate" first.' }
    $pending = @($script:Le.Challenges)
    if (-not $pending -and "$($order.status)" -eq 'pending') { throw 'No challenges are in place for the current order. Click "Request certificate" again.' }
    $keepChallenges = $false
    try {
        if ($pending | Where-Object { $_.Type -eq 'dns-01' }) {
            Write-Log 'Waiting for the TXT records to appear in public DNS (up to 5 minutes)...'
            $deadline = (Get-Date).AddMinutes(5)
            while (-not (Test-LeDnsRecords -Quiet)) {
                if ((Get-Date) -gt $deadline) {
                    if ($script:Le.Mode -eq 'DNSManual') { $keepChallenges = $true; throw 'TXT records are still not visible on public resolvers. Check them, then click "Continue" again.' }
                    Write-Log 'TXT records not visible on public resolvers yet - asking the CA to validate anyway.' WARN
                    break
                }
                Wait-Ui 10
            }
        }
        foreach ($c in $pending) {
            Write-Log "Send-ChallengeAck $($c.Fqdn) ($($c.Type))" CMD
            Send-ChallengeAck -ChallengeUrl $c.Url
            $c.Status = 'submitted'
        }
        Show-LeChallenges

        $deadline = (Get-Date).AddMinutes(3)
        while ($true) {
            $auths = @($order | Get-PAAuthorization)
            $bad = @($auths | Where-Object { "$($_.status)" -in 'invalid', 'deactivated', 'expired', 'revoked' })
            foreach ($c in $pending) {
                $a = $auths | Where-Object { "$($_.fqdn)" -eq $c.Fqdn } | Select-Object -First 1
                if ($a) { $c.Status = "$($a.status)" }
            }
            Show-LeChallenges
            if ($bad) {
                $details = foreach ($b in $bad) {
                    $err = @($b.challenges | Where-Object { $_.error } | ForEach-Object { $_.error.detail }) -join '; '
                    "$($b.fqdn): $($b.status) - $err"
                }
                throw "$($script:Le.Provider.Name) validation failed:`n$($details -join "`n")"
            }
            if (-not @($auths | Where-Object { "$($_.status)" -ne 'valid' })) { break }
            if ((Get-Date) -gt $deadline) { throw 'Timed out waiting for the CA to validate the challenges.' }
            Wait-Ui 3
        }
        Write-Log 'All names validated.' OK

        $order = Get-PAOrder -Refresh
        $deadline = (Get-Date).AddMinutes(2)
        while ("$($order.status)" -eq 'pending') {
            if ((Get-Date) -gt $deadline) { throw 'Order did not become ready.' }
            Wait-Ui 2; $order = Get-PAOrder -Refresh
        }
        if ("$($order.status)" -eq 'ready') {
            Write-Log 'Submit-OrderFinalize' CMD
            $order | Submit-OrderFinalize
        }
        $deadline = (Get-Date).AddMinutes(3)
        $order = Get-PAOrder -Refresh
        while ("$($order.status)" -ne 'valid') {
            if ("$($order.status)" -eq 'invalid') { throw 'Order became invalid during finalization.' }
            if ((Get-Date) -gt $deadline) { throw "Timed out waiting for the certificate (order status $($order.status))." }
            Wait-Ui 3; $order = Get-PAOrder -Refresh
        }
        Write-Log 'Complete-PAOrder' CMD
        $cert = $order | Complete-PAOrder
        if (-not $cert -or -not $cert.PfxFullChain -or -not (Test-Path -LiteralPath $cert.PfxFullChain)) { throw 'Certificate issued, but fullchain.pfx was not found.' }
        Write-Log ("Certificate issued by {3}: {0}, thumbprint {1}, expires {2:yyyy-MM-dd}." -f $cert.Subject, $cert.Thumbprint, $cert.NotAfter, $script:Le.Provider.Label) OK
        if ($script:Le.Provider.Staging) { $script:State.StagingThumbs += "$($cert.Thumbprint)" }
        Write-Log "PFX: $($cert.PfxFullChain) (password kept by Posh-ACME: (Get-PAOrder '$($order.Name)').PfxPass)"
    }
    finally { if (-not $keepChallenges) { Clear-LeChallenges } }
    if (-not $script:Le.Provider.Staging) {
        try { Save-RenewalProfile } catch { Write-Log "Could not save the renewal settings: $($_.Exception.Message)" WARN }
    }

    $script:ui.PfxPathBox.Text = $cert.PfxFullChain
    $script:ui.PfxPasswordBox.Password = (New-Object System.Net.NetworkCredential('', $cert.PfxPass)).Password
    $script:ui.LeStatusText.Text = "Certificate issued. It was loaded into tab 2 and validated - continue there."
    $script:ui.MainTabs.SelectedIndex = 2
    Update-Ui
    Invoke-ValidatePfx
}

function Clear-LeChallenges {
    $list = @($script:Le.Challenges)
    if (-not $list) { Write-Log 'No challenges to clean up.'; return }
    $published = $false
    foreach ($c in $list) {
        foreach ($f in $c.Files) {
            try { Remove-Item -LiteralPath $f -Force -ErrorAction Stop; Write-Log "Removed challenge file $f" }
            catch { Write-Log "Could not remove $f : $($_.Exception.Message)" WARN }
        }
        if ($c.Type -eq 'dns-01' -and $c.Published -and $script:Le.Plugin) {
            try {
                Unpublish-Challenge -Domain $c.DnsId -Account (Get-PAAccount) -Token $c.Token -Plugin $script:Le.Plugin -PluginArgs $script:Le.PluginArgs
                $published = $true
            }
            catch { Write-Log "Unpublish-Challenge $($c.DnsId) failed: $($_.Exception.Message)" WARN }
        }
        elseif ($c.Type -eq 'dns-01' -and $script:Le.Mode -eq 'DNSManual') {
            Write-Log "You can delete the TXT record $($c.Record) = $($c.Value) now." INFO
        }
    }
    if ($published) {
        try { Save-Challenge -Plugin $script:Le.Plugin -PluginArgs $script:Le.PluginArgs; Write-Log 'DNS challenge records removed via plugin.' OK }
        catch { Write-Log "Save-Challenge (cleanup) failed: $($_.Exception.Message)" WARN }
    }
    $script:Le.Challenges = @()
}

function Show-LePluginParams {
    Import-PoshAcme
    $p = $script:ui.LePluginCombo.Text.Trim()
    if (-not $p) { throw 'Choose a plugin first.' }
    Write-Log "Parameters for plugin ${p}:"
    foreach ($l in ((Get-PAPlugin -Plugin $p -Params | Out-String -Width 200) -split "`r?`n")) { if ($l.Trim()) { Write-Log "  $l" } }
    Write-Log "Full guide: Get-PAPlugin $p -Guide   (https://poshac.me/docs/latest/Plugins/$p/)"
}

# ---------------------------------------------------------------------------------------------
# Unattended renewal (-Renew) for a scheduled task
# ---------------------------------------------------------------------------------------------
$script:RenewalProfileFile = Join-Path $env:LOCALAPPDATA 'ExchangeCertTool\renewal.json'

# Saved after every certificate issued by a production CA: what -Renew needs to request the next one.
# Secrets are not in it: the Cloudflare token has its own DPAPI file; plugin arguments are DPAPI-encrypted here.
function Save-RenewalProfile {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '', Justification = 'Plugin arguments go into a SecureString only to be DPAPI-encrypted with ConvertFrom-SecureString before saving.')]
    param()
    $mode = $script:Le.UiMode
    if ($mode -eq 'DNSManual') { Write-Log 'Automatic renewal (-Renew) cannot use DNS-01 manual. Use HTTP-01, Cloudflare or a DNS plugin to make renewals automatic.' INFO; return }
    if ($mode -eq 'Cloudflare' -and -not $script:ui.LeCfRememberCheck.IsChecked) { Write-Log 'For automatic renewal (-Renew), tick "Remember the token" on tab 1b and test the token once.' WARN }
    $argsText = $script:ui.LePluginArgsBox.Text.Trim()
    $p = [ordered]@{
        Version    = 1
        Saved      = (Get-Date).ToString('s')
        User       = "$env:USERDOMAIN\$env:USERNAME"
        Provider   = $script:Le.Provider.Server
        Names      = @($script:Le.Names)
        Mode       = $mode
        Plugin     = "$($script:Le.Plugin)"
        PluginArgs = $(if ($mode -eq 'DNSPlugin' -and $argsText) { ConvertTo-SecureString $argsText -AsPlainText -Force | ConvertFrom-SecureString } else { '' })
        Webroot    = $script:ui.LeWebrootBox.Text.Trim()
        KeyLength  = "$($script:ui.LeKeyCombo.SelectedItem.Content)"
        Email      = $script:ui.LeEmailBox.Text.Trim()
        Servers    = @(Get-SelectedServers)
    }
    $dir = Split-Path $script:RenewalProfileFile
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $p | ConvertTo-Json | Set-Content -LiteralPath $script:RenewalProfileFile -Encoding UTF8
    Write-Log "Renewal settings saved for -Renew: $script:RenewalProfileFile ($($p.Provider), $mode, $($p.Names.Count) name(s), servers $($p.Servers -join ', '))."
}

function Get-RenewalProfile {
    if (-not (Test-Path -LiteralPath $script:RenewalProfileFile)) {
        throw "No renewal settings found ($script:RenewalProfileFile). Request a certificate once in the GUI as $env:USERDOMAIN\$env:USERNAME from a production CA with HTTP-01, Cloudflare or a DNS plugin - the settings are saved when it is issued."
    }
    Get-Content -LiteralPath $script:RenewalProfileFile -Raw | ConvertFrom-Json
}

# Puts the saved settings into the (hidden) window, so Start-LeRequest runs exactly as from the GUI.
function Set-RenewalUi {
    param([Parameter(Mandatory)]$Settings)
    $ui = $script:ui
    $idx = -1
    for ($k = 0; $k -lt $script:AcmeProviders.Count; $k++) { if ($script:AcmeProviders[$k].Server -eq "$($Settings.Provider)") { $idx = $k } }
    if ($idx -lt 0 -or $script:AcmeProviders[$idx].Staging) { throw "The saved certificate authority '$($Settings.Provider)' is not a production CA of this tool." }
    $ui.LeProviderCombo.SelectedIndex = $idx
    $ui.LeTosCheck.IsChecked = $true   # accepted when the account was created in the GUI
    $ui.LeEmailBox.Text = "$($Settings.Email)"
    $ui.LeNamesBox.Text = (@($Settings.Names) -join "`r`n")
    foreach ($it in $ui.LeKeyCombo.Items) { if ("$($it.Content)" -eq "$($Settings.KeyLength)") { $ui.LeKeyCombo.SelectedItem = $it } }
    switch ("$($Settings.Mode)") {
        'HTTP' { $ui.LeHttpRadio.IsChecked = $true; if ("$($Settings.Webroot)") { $ui.LeWebrootBox.Text = "$($Settings.Webroot)" } }
        'Cloudflare' {
            if (-not $ui.LeCfTokenBox.Password) { throw 'No saved Cloudflare token for this user. In the GUI, paste the token, tick "Remember the token" and click "Test Cloudflare token".' }
            $ui.LeCfRadio.IsChecked = $true
        }
        'DNSPlugin' {
            $ui.LeDnsPluginRadio.IsChecked = $true
            $ui.LePluginCombo.Text = "$($Settings.Plugin)"
            if ("$($Settings.PluginArgs)") { $ui.LePluginArgsBox.Text = (New-Object System.Net.NetworkCredential('', (ConvertTo-SecureString "$($Settings.PluginArgs)"))).Password }
        }
        default { throw "Challenge type '$($Settings.Mode)' cannot run unattended." }
    }
}

# Reasons not to touch Exchange with the validated certificate during an unattended run.
function Get-RenewalBlockers {
    param([object[]]$OldIis)
    $oldNames = @($OldIis | ForEach-Object { $_.Domains; if ("$($_.Subject)" -match '(?:^|,\s*)CN=([^,]+)') { $Matches[1].Trim() } } | Where-Object { $_ } | ForEach-Object { "$_".ToLowerInvariant() })
    $lost = @($script:State.MissingHosts | Where-Object { $oldNames.Count -and (Test-HostCovered -HostName $_ -CertNames $oldNames) })
    if ($lost) { "the new certificate does not cover $($lost -join ', '), which the current certificate covers" }
    @($script:State.BlockingIssues)
}

function Send-RenewalReport {
    param([string]$Result, [string]$Subject)
    # From a scheduled task "-NotifyTo a@x,b@y" arrives as one string: split it.
    $to = @($NotifyTo | ForEach-Object { "$_" -split '[,;\s]+' } | Where-Object { $_ })
    if (-not $to) { return }
    $NotifyTo = $to
    $from = $NotifyFrom
    if (-not $from) {
        try { $d = "$((Get-AcceptedDomain | Where-Object { $_.Default } | Select-Object -First 1).DomainName)"; if ($d) { $from = "ExchangeCertTool@$d" } } catch { }
    }
    if (-not $from) { $from = "ExchangeCertTool@$env:USERDNSDOMAIN" }
    try {
        if (-not $Subject) { $Subject = "[ExchangeCertTool] Certificate renewal $Result on $env:COMPUTERNAME" }
        Send-MailMessage -SmtpServer $SmtpServer -From $from -To $NotifyTo -Subject $Subject `
            -Body (Get-Content -LiteralPath $script:LogFile -Raw) -Encoding UTF8 -ErrorAction Stop
        Write-Log "Report sent to $($NotifyTo -join ', ') via $SmtpServer." OK
    }
    catch { Write-Log "Could not send the report to $($NotifyTo -join ', ') via ${SmtpServer}: $($_.Exception.Message)" ERROR }
}

# ---------------------------------------------------------------------------------------------
# Exchange URLs (namespace) - tab 6. Sets InternalUrl/ExternalUrl of OWA, ECP, EWS, OAB, ActiveSync and MAPI,
# the Autodiscover SCP and the Outlook Anywhere host names to names on the certificate. URLs that are already
# on the certificate are left alone; empty ExternalUrls only on request. Never the PowerShell virtual directory.
# ---------------------------------------------------------------------------------------------
$script:UrlObjects = @(
    @{ Short = 'OWA'; Get = 'Get-OwaVirtualDirectory'; Set = 'Set-OwaVirtualDirectory'; Path = '/owa' }
    @{ Short = 'ECP'; Get = 'Get-EcpVirtualDirectory'; Set = 'Set-EcpVirtualDirectory'; Path = '/ecp' }
    @{ Short = 'EWS'; Get = 'Get-WebServicesVirtualDirectory'; Set = 'Set-WebServicesVirtualDirectory'; Path = '/EWS/Exchange.asmx' }
    @{ Short = 'OAB'; Get = 'Get-OabVirtualDirectory'; Set = 'Set-OabVirtualDirectory'; Path = '/OAB' }
    @{ Short = 'ActiveSync'; Get = 'Get-ActiveSyncVirtualDirectory'; Set = 'Set-ActiveSyncVirtualDirectory'; Path = '/Microsoft-Server-ActiveSync' }
    @{ Short = 'MAPI'; Get = 'Get-MapiVirtualDirectory'; Set = 'Set-MapiVirtualDirectory'; Path = '/mapi' }
)

function Test-InternalHostName { param([string]$HostName) $HostName -notmatch '\.' -or $HostName -match $script:LeInternalNamePattern }

function Get-NamespaceCertNames {
    if ($script:State.Validated -and @($script:State.NewNames).Count) { return @($script:State.NewNames | ForEach-Object { "$_".ToLowerInvariant() }) }
    @(Get-CurrentIisCertificates | ForEach-Object { $_.Domains } | Where-Object { $_ } | ForEach-Object { "$_".ToLowerInvariant() } | Select-Object -Unique)
}

function Get-UrlPlan {
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$AutodiscoverName, [string[]]$CertNames, [string[]]$Servers, [switch]$FillEmptyExternal)
    $rows = New-Object System.Collections.Generic.List[object]
    $row = {
        param($Server, $Object, $Setting, $Current, $Target, $SetCmd, $Identity, $Extra)
        $curHost = if ($Setting -like 'OA *') { "$Current" } elseif ($Current) { try { ([uri]"$Current").Host } catch { '' } } else { '' }
        $action = if (-not $Current) { if ($Setting -in 'ExternalUrl', 'OA ExternalHostname' -and -not $FillEmptyExternal) { 'leave' } else { 'set' } }
        elseif ($curHost -and -not (Test-InternalHostName $curHost) -and (Test-HostCovered -HostName $curHost -CertNames $CertNames)) { 'ok' }
        else { 'change' }
        $why = switch ($action) {
            'leave' { 'empty = not published externally (tick "Also fill empty external URLs" to set it)' }
            'ok' { 'already a name on the certificate' }
            'set' { 'empty' }
            default { if (Test-InternalHostName $curHost) { "internal name $curHost - public CAs cannot issue it" } else { "$curHost is not on the certificate" } }
        }
        $rows.Add([pscustomobject]@{ Server = $Server; Object = $Object; Setting = $Setting; Current = "$Current"; Target = $(if ($action -in 'set', 'change') { $Target } else { '' })
                Action = $action; Reason = $why; SetCmd = $SetCmd; Identity = $Identity; Extra = $Extra })
    }
    foreach ($s in $Servers) {
        foreach ($o in $script:UrlObjects) {
            try { $vds = @(& $o.Get -Server $s -ADPropertiesOnly -ErrorAction Stop) } catch { Write-Log "${s}: $($o.Get) failed: $($_.Exception.Message)" WARN; continue }
            foreach ($v in $vds) {
                foreach ($k in 'InternalUrl', 'ExternalUrl') {
                    $cur = "$($v.$k)"
                    $path = $o.Path; if ($cur) { try { $path = ([uri]$cur).AbsolutePath } catch { } }
                    & $row $s $o.Short $k $cur "https://$Name$path" $o.Set "$($v.Identity)" $null
                }
            }
        }
        try {
            $cas = Get-ClientAccessService -Identity $s -ErrorAction Stop
            & $row $s 'Autodiscover' 'SCP (AutoDiscoverServiceInternalUri)' "$($cas.AutoDiscoverServiceInternalUri)" "https://$AutodiscoverName/Autodiscover/Autodiscover.xml" 'Set-ClientAccessService' $s $null
        }
        catch { Write-Log "${s}: Get-ClientAccessService failed: $($_.Exception.Message)" WARN }
        if (Get-Command Get-OutlookAnywhere -ErrorAction SilentlyContinue) {
            try {
                foreach ($oa in @(Get-OutlookAnywhere -Server $s -ADPropertiesOnly -ErrorAction Stop)) {
                    & $row $s 'Outlook Anywhere' 'OA InternalHostname' "$($oa.InternalHostname)" $Name 'Set-OutlookAnywhere' "$($oa.Identity)" $oa
                    & $row $s 'Outlook Anywhere' 'OA ExternalHostname' "$($oa.ExternalHostname)" $Name 'Set-OutlookAnywhere' "$($oa.Identity)" $oa
                }
            }
            catch { Write-Log "${s}: Get-OutlookAnywhere failed: $($_.Exception.Message)" WARN }
        }
    }
    , $rows.ToArray()
}

function ConvertTo-PsLiteral { param($Value) if ($null -eq $Value -or "$Value" -eq '') { '$null' } else { "'" + ("$Value" -replace "'", "''") + "'" } }

function Get-UrlChangeCommand {
    param($Row, [switch]$Rollback)
    $v = if ($Rollback) { ConvertTo-PsLiteral $Row.Current } else { ConvertTo-PsLiteral $Row.Target }
    $id = ConvertTo-PsLiteral $Row.Identity
    switch -Wildcard ($Row.Setting) {
        'SCP*' { "Set-ClientAccessService -Identity $id -AutoDiscoverServiceInternalUri $v" }
        'OA InternalHostname' { "Set-OutlookAnywhere -Identity $id -InternalHostname $v -InternalClientsRequireSsl `$$(Get-OaRequireSsl $Row 'Internal')" }
        'OA ExternalHostname' { "Set-OutlookAnywhere -Identity $id -ExternalHostname $v -ExternalClientsRequireSsl `$$(Get-OaRequireSsl $Row 'External') -ExternalClientAuthenticationMethod $(Get-OaAuth $Row)" }
        default { "$($Row.SetCmd) -Identity $id -$($Row.Setting) $v" }
    }
}
function Get-OaRequireSsl { param($Row, [string]$Side) $x = "$($Row.Extra."${Side}ClientsRequireSsl")"; if ($x -eq 'False') { 'false' } else { 'true' } }
function Get-OaAuth { param($Row) $x = "$($Row.Extra.ExternalClientAuthenticationMethod)"; if ($x) { $x } else { 'Negotiate' } }

function Invoke-UrlChange {
    param($Row)
    $tgt = $Row.Target
    switch -Wildcard ($Row.Setting) {
        'InternalUrl' { & $Row.SetCmd -Identity $Row.Identity -InternalUrl $tgt -ErrorAction Stop }
        'ExternalUrl' { & $Row.SetCmd -Identity $Row.Identity -ExternalUrl $tgt -ErrorAction Stop }
        'SCP*' { Set-ClientAccessService -Identity $Row.Identity -AutoDiscoverServiceInternalUri $tgt -ErrorAction Stop }
        'OA InternalHostname' { Set-OutlookAnywhere -Identity $Row.Identity -InternalHostname $tgt -InternalClientsRequireSsl ((Get-OaRequireSsl $Row 'Internal') -eq 'true') -ErrorAction Stop }
        'OA ExternalHostname' { Set-OutlookAnywhere -Identity $Row.Identity -ExternalHostname $tgt -ExternalClientsRequireSsl ((Get-OaRequireSsl $Row 'External') -eq 'true') -ExternalClientAuthenticationMethod (Get-OaAuth $Row) -ErrorAction Stop }
    }
}

# Accepted (mail) domains - a namespace equal to one of them is the bare domain, usually the website.
function Get-AcceptedDomainNames { try { @(Get-AcceptedDomain -ErrorAction Stop | ForEach-Object { "$($_.DomainName)".ToLowerInvariant() } | Where-Object { $_ -notmatch '\*' }) } catch { @() } }

# Suggested namespace and Autodiscover name: the names the servers already use (if on the certificate),
# otherwise mail.<domain> / autodiscover.<domain> when the certificate covers them. Never the bare mail domain
# unless the certificate has nothing else.
function Get-NamespaceSuggestion {
    param([string[]]$CertNames, [string[]]$Servers)
    $domains = @(Get-AcceptedDomainNames)
    $ok = { param($h) $h -and -not (Test-InternalHostName $h) -and (Test-HostCovered -HostName $h -CertNames $CertNames) }
    $score = @{}; $scp = @{}
    foreach ($s in $Servers) {
        foreach ($o in $script:UrlObjects) {
            try {
                foreach ($v in @(& $o.Get -Server $s -ADPropertiesOnly -ErrorAction Stop)) {
                    foreach ($k in @(@('ExternalUrl', 2), @('InternalUrl', 1))) {
                        $h = ''; try { $h = ([uri]"$($v.($k[0]))").Host.ToLowerInvariant() } catch { }
                        if ((& $ok $h) -and $h -notlike 'autodiscover.*') { $score[$h] = [int]$score[$h] + $k[1] }
                    }
                }
            }
            catch { }
        }
        try { $h = ([uri]"$((Get-ClientAccessService -Identity $s -ErrorAction Stop).AutoDiscoverServiceInternalUri)").Host.ToLowerInvariant(); if (& $ok $h) { $scp[$h] = [int]$scp[$h] + 1 } } catch { }
    }
    # domain part of a host: drop the first label unless the host is an accepted domain itself
    $domainOf = { param($h) if ($domains -contains $h -or ($h -split '\.').Count -le 2) { $h } else { $h.Substring($h.IndexOf('.') + 1) } }
    $main = @($score.Keys | Sort-Object @{ e = { $domains -contains $_ } }, @{ e = { $score[$_] }; Descending = $true }, @{ e = { $_ } } | Select-Object -First 1)[0]
    if (-not $main) {
        $plain = @($CertNames | Where-Object { $_ -notmatch '^\*' -and $_ -notlike 'autodiscover.*' -and -not (Test-InternalHostName $_) })
        $main = @($plain | Where-Object { $_ -like 'mail.*' -and $domains -notcontains $_ })[0]
        if (-not $main) { $main = @($plain | Where-Object { $domains -notcontains $_ })[0] }
        if (-not $main) {
            $base = @(@($CertNames | Where-Object { $_ -match '^\*\.' } | ForEach-Object { $_.Substring(2) }) + @($plain)) | Where-Object { $_ } | Select-Object -First 1
            if ($base -and (& $ok "mail.$base")) { $main = "mail.$base" } else { $main = @($plain)[0] }
        }
    }
    $ad = @($scp.Keys | Where-Object { $_ -like 'autodiscover.*' } | Sort-Object @{ e = { $scp[$_] }; Descending = $true })[0]
    if (-not $ad -and $main) { $cand = 'autodiscover.' + (& $domainOf $main); if (& $ok $cand) { $ad = $cand } }
    if (-not $ad) { $ad = @($CertNames | Where-Object { $_ -like 'autodiscover.*' })[0] }
    if (-not $ad) { $ad = $main }
    [pscustomobject]@{ Name = "$main"; Autodiscover = "$ad" }
}

function Get-UrlOptions {
    $certNames = @(Get-NamespaceCertNames)
    if (-not $certNames) { throw 'No certificate names: validate the new certificate on tab 2, or make sure a CA certificate is bound to IIS.' }
    if (-not $script:ui.UrlNameBox.Text.Trim() -or -not $script:ui.UrlAutodiscoverBox.Text.Trim()) {
        $sug = Get-NamespaceSuggestion -CertNames $certNames -Servers @(Get-SelectedServers)
        if (-not $script:ui.UrlNameBox.Text.Trim()) { $script:ui.UrlNameBox.Text = $sug.Name }
        if (-not $script:ui.UrlAutodiscoverBox.Text.Trim()) { $script:ui.UrlAutodiscoverBox.Text = $sug.Autodiscover }
        Write-Log "Suggested namespace $($sug.Name), Autodiscover $($sug.Autodiscover) (from the URLs in use and the certificate names). Change them on tab 6 if they are not right."
    }
    $name = $script:ui.UrlNameBox.Text.Trim().ToLowerInvariant(); $adName = $script:ui.UrlAutodiscoverBox.Text.Trim().ToLowerInvariant()
    if (-not $name) { throw 'Enter the namespace (for example mail.contoso.com).' }
    foreach ($n in $name, $adName) {
        if ($n -notmatch '^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$') { throw "'$n' is not a host name." }
        if (-not (Test-HostCovered -HostName $n -CertNames $certNames)) { throw "'$n' is not on the certificate ($($certNames -join ', ')). Clients would get certificate warnings." }
    }
    $domains = @(Get-AcceptedDomainNames)
    $warn = @()
    if ($domains -contains $name) { $warn += "The namespace $name is your mail domain itself, which usually points to your website, not to Exchange. Exchange normally uses a host such as mail.$name." }
    if ($domains -contains $adName) { $warn += "Autodiscover $adName is the bare mail domain; Outlook expects autodiscover.$adName (and tries https://$adName/autodiscover first, which usually reaches the website)." }
    foreach ($w in $warn) { Write-Log $w WARN }
    [pscustomobject]@{ Name = $name; Autodiscover = $adName; CertNames = $certNames; FillEmpty = [bool]$script:ui.UrlFillEmptyCheck.IsChecked; Warnings = $warn }
}

function Write-UrlPlan {
    param([object[]]$Plan)
    foreach ($r in $Plan) {
        $lvl = switch ($r.Action) { 'change' { 'WARN' } 'set' { 'WARN' } default { 'INFO' } }
        Write-Log ('  {0,-6} {1}  {2} {3}: {4}{5}  ({6})' -f $r.Action.ToUpper(), $r.Server, $r.Object, $r.Setting, $(if ($r.Current) { $r.Current } else { '(empty)' }), $(if ($r.Target) { " -> $($r.Target)" }), $r.Reason) $lvl
    }
}

function Invoke-UrlCheck {
    Assert-Exchange
    $o = Get-UrlOptions
    $servers = @(Get-SelectedServers)
    Write-Log "Exchange URLs (read-only) for $($servers -join ', '): namespace $($o.Name), Autodiscover $($o.Autodiscover); certificate names: $($o.CertNames -join ', ')"
    $plan = Get-UrlPlan -Name $o.Name -AutodiscoverName $o.Autodiscover -CertNames $o.CertNames -Servers $servers -FillEmptyExternal:$o.FillEmpty
    Write-UrlPlan $plan
    $todo = @($plan | Where-Object { $_.Action -in 'set', 'change' })
    $msg = if ($todo) { "$($todo.Count) of $($plan.Count) URL settings are not on the certificate. ""Fix URLs"" would change them:`n`n" + (($todo | Select-Object -First 20 | ForEach-Object { "$($_.Server) $($_.Object) $($_.Setting): $(if ($_.Current) { $_.Current } else { '(empty)' })" }) -join "`n") + $(if ($todo.Count -gt 20) { "`n... (all in the log)" }) }
    else { "All $($plan.Count) URL settings use names on the certificate." }
    Write-Log $(if ($todo) { "$($todo.Count) URL setting(s) to fix." } else { 'All URLs use names on the certificate.' }) $(if ($todo) { 'WARN' } else { 'OK' })
    if ($o.Warnings) { $msg = "WARNING:`n$($o.Warnings -join "`n")`n`n$msg" }
    Show-InfoBox "$msg`n`nNothing was changed." 'Exchange URLs' $(if ($todo -or $o.Warnings) { 'Warning' } else { 'Information' })
}

function Invoke-UrlFix {
    Assert-Exchange
    $o = Get-UrlOptions
    $servers = @(Get-SelectedServers)
    $plan = Get-UrlPlan -Name $o.Name -AutodiscoverName $o.Autodiscover -CertNames $o.CertNames -Servers $servers -FillEmptyExternal:$o.FillEmpty
    $todo = @($plan | Where-Object { $_.Action -in 'set', 'change' })
    if (-not $todo) { Write-Log 'All URLs already use names on the certificate - nothing to change.' OK; Show-InfoBox 'All URLs already use names on the certificate - nothing to change.' 'Fix URLs'; return }
    $dns = @()
    foreach ($n in @($o.Name, $o.Autodiscover) | Select-Object -Unique) {
        try { $ips = @(Resolve-DnsName -Name $n -Type A -ErrorAction Stop | Where-Object { $_.IPAddress } | ForEach-Object { $_.IPAddress }); $dns += "  $n -> $(if ($ips) { $ips -join ', ' } else { '(no A record)' })" }
        catch { $dns += "  $n -> DOES NOT RESOLVE from this server. Create an internal DNS record (split DNS) pointing to the load balancer or the servers before changing InternalUrl, or internal clients fail." }
    }
    $msg = "$(if ($o.Warnings) { "WARNING:`n$($o.Warnings -join "`n")`n`n" })Change $($todo.Count) URL setting(s) on $($servers -join ', ') to $($o.Name) (Autodiscover: $($o.Autodiscover))?`n`n" +
    (($todo | Select-Object -First 15 | ForEach-Object { "$($_.Server) $($_.Object) $($_.Setting): $(if ($_.Current) { $_.Current } else { '(empty)' }) -> $($_.Target)" }) -join "`n") + $(if ($todo.Count -gt 15) { "`n... (all in the log)" }) +
    "`n`nDNS from this server:`n$($dns -join "`n")`n`nClients pick up the new URLs through Autodiscover (Outlook within hours). A rollback script with the old values is saved in the logs folder."
    if (Test-DryRun) { $msg += "`n`n(DRY RUN - nothing will be changed)" }
    if (-not (Confirm-Action $msg 'Fix Exchange URLs')) { Write-Log 'Cancelled.' WARN; return }
    $rbFile = Join-Path (Split-Path $script:LogFile) ('Rollback-URLs_{0:yyyyMMdd_HHmmss}.ps1' -f (Get-Date))
    $rb = New-Object System.Collections.Generic.List[string]
    $rb.Add("# Rollback of 'Fix URLs' ($(Get-Date -Format s)). Run in the Exchange Management Shell.")
    $fail = 0
    foreach ($r in $todo) {
        try {
            Invoke-Step (Get-UrlChangeCommand $r) { Invoke-UrlChange $r }
            $rb.Add((Get-UrlChangeCommand $r -Rollback))
        }
        catch { $fail++; Write-Log "$($r.Server) $($r.Object) $($r.Setting): $($_.Exception.Message)" ERROR }
    }
    if (Test-DryRun) { return }
    if ($rb.Count -gt 1) { Set-Content -LiteralPath $rbFile -Value $rb -Encoding UTF8; Write-Log "Rollback script: $rbFile" CMD }
    Write-Log "Fix URLs: $($todo.Count - $fail) changed, $fail failed. Check with ""Check URLs"" and tab 4 (Verify)." $(if ($fail) { 'WARN' } else { 'OK' })
}

# ---------------------------------------------------------------------------------------------
# Server security - tab 6: TLS settings (Schannel + .NET) compared across servers, Extended Protection,
# and Microsoft's Exchange Health Checker. The checks are read-only (registry and IIS configuration through remoting);
# "Fix TLS settings..." (Set-ServerTlsValues) WRITES Schannel and .NET registry values on the servers: asks first, follows Dry run.
# ---------------------------------------------------------------------------------------------
$script:HealthCheckerUrl = 'https://github.com/microsoft/CSS-Exchange/releases/latest/download/HealthChecker.ps1'

function Get-ServerTlsSettings {
    param([Parameter(Mandatory)][string]$Server)
    Invoke-Command -ComputerName (Get-ServerFqdn $Server) -ErrorAction Stop -ScriptBlock {
        $r = [ordered]@{}
        foreach ($pr in 'TLS 1.0', 'TLS 1.1', 'TLS 1.2', 'TLS 1.3') {
            foreach ($side in 'Server', 'Client') {
                $i = Get-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Control\SecurityProviders\SCHANNEL\Protocols\$pr\$side" -ErrorAction SilentlyContinue
                $r["$pr $side Enabled"] = if ($i -and $null -ne $i.Enabled) { [int64]$i.Enabled } else { $null }
                $r["$pr $side DisabledByDefault"] = if ($i -and $null -ne $i.DisabledByDefault) { [int64]$i.DisabledByDefault } else { $null }
            }
        }
        foreach ($k in 'Microsoft\.NETFramework\v4.0.30319', 'WOW6432Node\Microsoft\.NETFramework\v4.0.30319', 'Microsoft\.NETFramework\v2.0.50727', 'WOW6432Node\Microsoft\.NETFramework\v2.0.50727') {
            $i = Get-ItemProperty -Path "HKLM:\SOFTWARE\$k" -ErrorAction SilentlyContinue
            foreach ($v in 'SystemDefaultTlsVersions', 'SchUseStrongCrypto') { $r[".NET $($k -replace 'Microsoft\\.NETFramework\\', '') $v"] = if ($i -and $null -ne $i.$v) { [int64]$i.$v } else { $null } }
        }
        [pscustomobject]$r
    } | Select-Object -Property * -ExcludeProperty PSComputerName, RunspaceId, PSShowComputerName, PSSourceJobInstanceId
}

# Effective state of a protocol side: $true/$false; $null keys = Windows default (TLS 1.2 on, 1.0/1.1 on before Windows Server 2025).
function Get-TlsProtocolState {
    param($Settings, [string]$Protocol, [string]$Side)
    $en = $Settings."$Protocol $Side Enabled"; $dbd = $Settings."$Protocol $Side DisabledByDefault"
    if ($en -eq 0 -or $dbd -eq 1) { return 'off' }
    if ($null -eq $en -and $null -eq $dbd) { return 'default' }
    'on'
}

function Get-TlsReport {
    param([string[]]$Servers)
    $rows = New-Object System.Collections.Generic.List[object]
    $data = [ordered]@{}
    foreach ($s in $Servers) {
        try { $data[$s] = Get-ServerTlsSettings -Server $s }
        catch { $rows.Add([pscustomobject]@{ Server = $s; Status = 'WARN'; Check = 'read'; Detail = "Could not read the registry (PowerShell remoting): $($_.Exception.Message)" }); continue }
        $d = $data[$s]
        foreach ($side in 'Server', 'Client') {
            $st = Get-TlsProtocolState $d 'TLS 1.2' $side
            $rows.Add([pscustomobject]@{ Server = $s; Status = $(if ($st -eq 'off') { 'FAIL' } else { 'OK' }); Check = "TLS 1.2 $side"; Detail = $(if ($st -eq 'off') { 'DISABLED - Exchange needs TLS 1.2' } else { "enabled ($st)" }) })
            foreach ($old in 'TLS 1.0', 'TLS 1.1') {
                $st = Get-TlsProtocolState $d $old $side
                $rows.Add([pscustomobject]@{ Server = $s; Status = $(if ($st -eq 'off') { 'OK' } else { 'INFO' }); Check = "$old $side"; Detail = $(if ($st -eq 'off') { 'disabled' } else { "not disabled ($st). Microsoft recommends disabling TLS 1.0/1.1 once all clients and partners use TLS 1.2." }) })
            }
        }
        foreach ($k in 'v4.0.30319', 'WOW6432Node\.NETFramework\v4.0.30319') {
            foreach ($v in 'SystemDefaultTlsVersions', 'SchUseStrongCrypto') {
                $key = ".NET $($k -replace '\\\.NETFramework', '') $v"
                $val = $d.$key
                $rows.Add([pscustomobject]@{ Server = $s; Status = $(if ($val -eq 1) { 'OK' } else { 'FAIL' }); Check = $key; Detail = $(if ($val -eq 1) { '1' } elseif ($null -eq $val) { 'not set - Exchange needs 1, otherwise .NET may use old TLS versions (hybrid, mail flow and load balancer failures)' } else { "$val - Exchange needs 1" }) })
            }
        }
    }
    if ($data.Count -gt 1) {
        # Schannel by effective state, not raw values: the fix's Enabled=1/DisabledByDefault=0 equals TLS 1.2 left at the
        # Windows default (on). .NET by value. Remoting fields (PSComputerName, RunspaceId) are never compared.
        $cmp = [ordered]@{}
        foreach ($s in $data.Keys) {
            $c = [ordered]@{}
            foreach ($pr in 'TLS 1.0', 'TLS 1.1', 'TLS 1.2', 'TLS 1.3') {
                foreach ($side in 'Server', 'Client') { $st = Get-TlsProtocolState $data[$s] $pr $side; $c["$pr $side"] = if ($pr -eq 'TLS 1.2' -and $st -eq 'default') { 'on' } else { $st } }
            }
            foreach ($pp in @($data[$s].PSObject.Properties | Where-Object { $_.Name -like '.NET *' })) { $c[$pp.Name] = if ($null -eq $pp.Value) { 'not set' } else { "$($pp.Value)" } }
            $cmp[$s] = $c
        }
        foreach ($k in @($cmp[0].Keys)) {
            if (@($cmp.Keys | ForEach-Object { $cmp[$_][$k] } | Select-Object -Unique).Count -gt 1) {
                $rows.Add([pscustomobject]@{ Server = '(all)'; Status = 'WARN'; Check = $k; Detail = 'differs between servers: ' + ((@($cmp.Keys) | ForEach-Object { "$_=$($cmp[$_][$k])" }) -join ', ') + '. Different TLS settings behind one load balancer cause intermittent failures.' })
            }
        }
    }
    , $rows.ToArray()
}

# What "Fix TLS settings" would change on one server: only the values the check reports as FAIL, set to the values in
# Microsoft's "Exchange Server TLS configuration best practices" - TLS 1.2 enabled for Server and Client, and .NET
# Framework 4.x (64- and 32-bit) SystemDefaultTlsVersions = 1 and SchUseStrongCrypto = 1. TLS 1.0/1.1 are never
# changed: disabling them can break clients, printers and partner systems and needs its own planning.
$script:TlsProtocolPath = 'HKLM:\SYSTEM\CurrentControlSet\Control\SecurityProviders\SCHANNEL\Protocols'
function Get-TlsFixPlan {
    param($Settings)
    $plan = New-Object System.Collections.Generic.List[object]
    foreach ($side in 'Server', 'Client') {
        if ((Get-TlsProtocolState $Settings 'TLS 1.2' $side) -ne 'off') { continue }
        $path = "$($script:TlsProtocolPath)\TLS 1.2\$side"
        $en = $Settings."TLS 1.2 $side Enabled"; $dbd = $Settings."TLS 1.2 $side DisabledByDefault"
        if ($en -ne 1) { $plan.Add([pscustomobject]@{ Key = "TLS 1.2 $side Enabled"; Path = $path; Name = 'Enabled'; Old = $en; New = 1 }) }
        if ($dbd -ne 0) { $plan.Add([pscustomobject]@{ Key = "TLS 1.2 $side DisabledByDefault"; Path = $path; Name = 'DisabledByDefault'; Old = $dbd; New = 0 }) }
    }
    foreach ($k in @(@{ Label = 'v4.0.30319'; Path = 'HKLM:\SOFTWARE\Microsoft\.NETFramework\v4.0.30319' }, @{ Label = 'WOW6432Node\v4.0.30319'; Path = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\.NETFramework\v4.0.30319' })) {
        foreach ($v in 'SystemDefaultTlsVersions', 'SchUseStrongCrypto') {
            $cur = $Settings.".NET $($k.Label) $v"
            if ($cur -ne 1) { $plan.Add([pscustomobject]@{ Key = ".NET $($k.Label) $v"; Path = $k.Path; Name = $v; Old = $cur; New = 1 }) }
        }
    }
    $plan.ToArray()   # callers wrap it in @()
}

# Writes the planned values (DWORD) on one server; creates missing keys.
function Set-ServerTlsValues {
    param([Parameter(Mandatory)][string]$Server, [Parameter(Mandatory)][object[]]$Changes)
    $list = @($Changes | ForEach-Object { @{ Path = $_.Path; Name = $_.Name; Value = [int]$_.New } })
    Invoke-Command -ComputerName (Get-ServerFqdn $Server) -ErrorAction Stop -ArgumentList (, $list) -ScriptBlock {
        param($items)
        foreach ($c in $items) {
            if (-not (Test-Path -LiteralPath $c.Path)) { New-Item -Path $c.Path -Force -ErrorAction Stop | Out-Null }
            New-ItemProperty -LiteralPath $c.Path -Name $c.Name -Value $c.Value -PropertyType DWord -Force -ErrorAction Stop | Out-Null
        }
    }
}

function Get-TlsRollbackLine {
    param([string]$Server, $Change)
    $op = if ($null -eq $Change.Old) { "Remove-ItemProperty -LiteralPath '$($Change.Path)' -Name '$($Change.Name)' -ErrorAction SilentlyContinue" }
    else { "New-ItemProperty -LiteralPath '$($Change.Path)' -Name '$($Change.Name)' -Value $($Change.Old) -PropertyType DWord -Force | Out-Null" }
    "Invoke-Command -ComputerName '$(Get-ServerFqdn $Server)' -ScriptBlock { $op }"
}

# Tab 6 "Fix TLS settings...": per selected server, only the failing required values. Takes effect after a restart.
function Invoke-TlsFix {
    Assert-Exchange
    $servers = @(Get-SelectedServers)
    if (-not $servers) { throw 'Select at least one server on tab 1.' }
    Write-Log "Reading TLS settings on $($servers -join ', ')..."
    $plans = [ordered]@{}; $unread = @()
    foreach ($s in $servers) {
        try { $fp = @(Get-TlsFixPlan (Get-ServerTlsSettings -Server $s)); if ($fp.Count) { $plans[$s] = $fp } }
        catch { $unread += $s; Write-Log "${s}: could not read the registry (PowerShell remoting): $($_.Exception.Message)" WARN }
    }
    $note = "TLS 1.0 and TLS 1.1 are not changed. Disabling them can break old clients, printers and partner systems; follow Microsoft's 'Exchange Server TLS configuration best practices' for that."
    if (-not $plans.Count) {
        $m = if ($unread) { "Could not read $($unread -join ', '). Nothing to fix on the other servers." } else { 'TLS 1.2 and the .NET settings are already correct on all selected servers - nothing to fix.' }
        Write-Log $m $(if ($unread) { 'WARN' } else { 'OK' }); Show-InfoBox "$m`n`n$note" 'Fix TLS settings' $(if ($unread) { 'Warning' } else { 'Information' }); return
    }
    $lines = foreach ($s in $plans.Keys) { "${s}:"; foreach ($c in $plans[$s]) { "  $($c.Key): $(if ($null -eq $c.Old) { 'not set' } else { $c.Old }) -> $($c.New)" } }
    $msg = "Set the TLS values Exchange needs (Microsoft's Exchange TLS best practices)?`n`n$($lines -join "`n")`n`n" +
    "The values take effect only after the server is RESTARTED. Restart one server at a time (take it out of the load balancer first) - the tool does not restart anything.`n`n$note`n`nA rollback script with the old values is saved in the logs folder."
    if ($unread) { $msg = "Not readable (skipped): $($unread -join ', ')`n`n$msg" }
    if (Test-DryRun) { $msg += "`n`n(DRY RUN - nothing will be changed)" }
    if (-not (Confirm-Action $msg 'Fix TLS settings')) { Write-Log 'Cancelled.' WARN; return }
    $rb = New-Object System.Collections.Generic.List[string]
    $rb.Add("# Rollback of 'Fix TLS settings' ($(Get-Date -Format s)). Run as administrator; restart each server afterwards.")
    $done = @(); $fail = 0
    foreach ($s in $plans.Keys) {
        $ch = $plans[$s]
        try {
            Invoke-Step "${s}: $(($ch | ForEach-Object { "$($_.Path)\$($_.Name) = $($_.New)" }) -join '; ')" {
                # Old values first: a write that fails half-way has still changed the server.
                foreach ($c in $ch) { $rb.Add((Get-TlsRollbackLine -Server $s -Change $c)) }
                Set-ServerTlsValues -Server $s -Changes $ch
            }
        }
        catch { $fail++; Write-Log "${s}: $($_.Exception.Message) - it may be partly changed; its old values are in the rollback script." ERROR; continue }
        if (Test-DryRun) { continue }
        $done += $s
        try {
            $left = @(Get-TlsFixPlan (Get-ServerTlsSettings -Server $s))
            if ($left.Count) { throw "after writing, still wrong: $(($left | ForEach-Object Key) -join ', ')" }
        }
        catch { $fail++; Write-Log "${s}: written, but not verified: $($_.Exception.Message)" ERROR }
    }
    if (Test-DryRun) { return }
    if ($rb.Count -gt 1) {
        $rbFile = Join-Path (Split-Path $script:LogFile) ('Rollback-TLS_{0:yyyyMMdd_HHmmss}.ps1' -f (Get-Date))
        Set-Content -LiteralPath $rbFile -Value $rb -Encoding UTF8; Write-Log "Rollback script: $rbFile" CMD
    }
    $m = "Fix TLS settings: $($done.Count) server(s) changed$(if ($fail) { ", $fail error(s) (see the log)" })." + $(if ($done) { " RESTART $($done -join ', ') one at a time, then run the check again." }) + $(if ($unread) { " Not checked: $($unread -join ', ')." })
    $warn = $fail -or $unread
    Write-Log $m $(if ($warn) { 'WARN' } else { 'OK' })
    Show-InfoBox $m 'Fix TLS settings' $(if ($warn) { 'Warning' } else { 'Information' })
}

# Extended Protection (token checking) from applicationHost.config, Outlook Anywhere SSL offloading.
function Get-ServerEpSettings {
    param([Parameter(Mandatory)][string]$Server)
    Invoke-Command -ComputerName (Get-ServerFqdn $Server) -ErrorAction Stop -ScriptBlock {
        $cfg = [xml](Get-Content -LiteralPath "$env:windir\System32\inetsrv\config\applicationHost.config" -Raw)
        foreach ($loc in @($cfg.configuration.location)) {
            $p = "$($loc.path)"
            if ($p -notmatch '^(Default Web Site|Exchange Back End)/(OWA|ECP|EWS|Microsoft-Server-ActiveSync|OAB|mapi|Rpc|Autodiscover|PowerShell)$') { continue }
            $ep = $loc.'system.webServer'.security.authentication.windowsAuthentication.extendedProtection
            [pscustomobject]@{ Path = $p; TokenChecking = $(if ($ep -and "$($ep.tokenChecking)") { "$($ep.tokenChecking)" } else { 'None' }) }
        }
    }
}

function Get-EpReport {
    param([string[]]$Servers, [string[]]$Endpoints)
    $rows = New-Object System.Collections.Generic.List[object]
    $on = @{}
    foreach ($s in $Servers) {
        try { $vd = @(Get-ServerEpSettings -Server $s) }
        catch { $rows.Add([pscustomobject]@{ Server = $s; Status = 'WARN'; Check = 'Extended Protection'; Detail = "Could not read IIS configuration (PowerShell remoting): $($_.Exception.Message)" }); continue }
        $req = @($vd | Where-Object { $_.TokenChecking -in 'Allow', 'Require' })
        $on[$s] = [bool]$req
        $rows.Add([pscustomobject]@{ Server = $s; Status = 'INFO'; Check = 'Extended Protection'; Detail = $(if ($req) { "ON on $($req.Count) of $($vd.Count) virtual directories ($((($vd | Group-Object TokenChecking | ForEach-Object { "$($_.Name): $($_.Count)" }) -join ', ')))" } else { "OFF (no token checking on $($vd.Count) virtual directories). It is on by default since Exchange 2019 CU14 and protects against NTLM relay - see Microsoft's ExchangeExtendedProtectionManagement.ps1." }) })
        if ($req -and (Get-Command Get-OutlookAnywhere -ErrorAction SilentlyContinue)) {
            try {
                foreach ($oa in @(Get-OutlookAnywhere -Server $s -ADPropertiesOnly -ErrorAction Stop)) {
                    if ("$($oa.SSLOffloading)" -eq 'True') { $rows.Add([pscustomobject]@{ Server = $s; Status = 'FAIL'; Check = 'SSL offloading'; Detail = "Outlook Anywhere has SSLOffloading `$true. Extended Protection does not support SSL offloading: Outlook fails to connect. Set-OutlookAnywhere -Identity '$($oa.Identity)' -SSLOffloading `$false" }) }
                }
            }
            catch { }
        }
    }
    if (@($on.Values | Select-Object -Unique).Count -gt 1) { $rows.Add([pscustomobject]@{ Server = '(all)'; Status = 'WARN'; Check = 'Extended Protection'; Detail = "ON on $((@($on.Keys | Where-Object { $on[$_] })) -join ', '), OFF on $((@($on.Keys | Where-Object { -not $on[$_] })) -join ', '). Use the same setting on all servers behind a load balancer." }) }
    if ($on.Values -contains $true) {
        $iis = @(Get-CurrentIisCertificates)
        $thumbs = @($iis | ForEach-Object { "$($_.Thumbprint)" })
        foreach ($e in @($Endpoints | Where-Object { $_ })) {
            $h = "$e" -replace ':\d+$', ''; $port = if ("$e" -match ':(\d+)$') { [int]$Matches[1] } else { 443 }
            if ($port -in 25, 587) { continue }
            try {
                $r = Get-RemoteTlsCertificate -HostName $h -Port $port -TimeoutMs 10000
                $same = $thumbs -contains "$($r.Thumbprint)"
                $rows.Add([pscustomobject]@{ Server = "${h}:$port"; Status = $(if ($same) { 'OK' } else { 'FAIL' }); Check = 'Load balancer certificate'; Detail = $(if ($same) { "serves the Exchange certificate $($r.Thumbprint)" } else { "serves $($r.Subject) ($($r.Thumbprint)), not the certificate on Exchange IIS ($($thumbs -join ', ')). With Extended Protection, Windows authentication through it fails unless it passes TLS through or uses the same certificate." }) })
            }
            catch { $rows.Add([pscustomobject]@{ Server = "${h}:$port"; Status = 'WARN'; Check = 'Load balancer certificate'; Detail = "no TLS answer: $($_.Exception.Message)" }) }
        }
    }
    , $rows.ToArray()
}

# OWA zero-day CVE-2026-145693 (XSS through a crafted e-mail, exploited; Exchange SE, 2016, 2019; no security update yet,
# Dec 2026). Microsoft's mitigation is the one for CVE-2026-42897: an outbound IIS URL Rewrite rule that adds a
# Content-Security-Policy header to OWA responses, applied by the Emergency Mitigation Service (EEMS) or by EOMT.
# Detected by what the rule does, not by its name or the build: the names differ (EEMS vs EOMT), and on the November
# 2026 SU EEMS was reported to skip it, and EOMT (v26.11.10) skips every server on 15.2.2562.45+ as "code fix applied" -
# the fix for CVE-2026-42897, which does not cover this CVE. EOMT's rule: 'EOMT OWA CSP - outbound' in the OWA web.config,
# serverVariable RESPONSE_Content_Security_Policy, value "{R:1}; script-src-attr 'none'", for text/html OWA pages.
$script:OwaCve = 'CVE-2026-145693'
$script:OwaCveSideEffects = 'Known side effects until Microsoft''s fix: OWA Print Calendar fails, inline images may not show, the OWACalendar.Proxy health set may alert, published calendars may return error 500. Internet Explorer and Edge IE mode are not protected (no CSP).'

# applicationHost.config and the OWA web.config files (front end and back end), as text.
function Get-ServerOwaConfigs {
    param([Parameter(Mandatory)][string]$Server)
    Invoke-Command -ComputerName (Get-ServerFqdn $Server) -ErrorAction Stop -ScriptBlock {
        $files = @("$env:windir\System32\inetsrv\config\applicationHost.config")
        if ($env:ExchangeInstallPath) { $files += 'FrontEnd\HttpProxy\owa\web.config', 'ClientAccess\Owa\web.config' | ForEach-Object { Join-Path $env:ExchangeInstallPath $_ } }
        foreach ($f in $files) { if (Test-Path -LiteralPath $f) { [pscustomobject]@{ File = $f; Xml = [IO.File]::ReadAllText($f) } } }
    } | Select-Object File, Xml
}

# Outbound rewrite rules that set the Content-Security-Policy response header and reach OWA.
function Get-OwaCspRules {
    param([object[]]$Configs)
    foreach ($c in $Configs) {
        foreach ($r in @(([xml]$c.Xml).SelectNodes('//outboundRules/rule'))) {
            if ("$($r.match.serverVariable)" -notmatch 'Content[-_]Security[-_]Policy') { continue }   # EOMT/EEMS: RESPONSE_Content_Security_Policy
            $loc = $r.SelectSingleNode('ancestor::location')
            $path = if ($loc) { "$($loc.path)" } else { '' }
            if ($path -and $path -notmatch '^Default Web Site(/owa)?/?$') { continue }   # another site or virtual directory
            [pscustomobject]@{ Name = "$($r.name)"; Where = $(if ($path) { $path } else { $c.File }); Enabled = "$($r.enabled)" -ne 'false' }
        }
    }
}

# CSP rules reaching OWA and whether the IIS URL Rewrite module is installed, on one server.
function Get-OwaCveState {
    param([Parameter(Mandatory)][string]$Server)
    $cfg = @(Get-ServerOwaConfigs -Server $Server)
    $ah = @($cfg | Where-Object { $_.File -like '*applicationHost.config' })[0]
    [pscustomobject]@{ Rules = @(Get-OwaCspRules $cfg); Rewrite = [bool]($ah -and ([xml]$ah.Xml).SelectSingleNode("//globalModules/add[@name='RewriteModule']")) }
}

function Get-OwaCveReport {
    param([string[]]$Servers)
    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($s in $Servers) {
        try { $st = Get-OwaCveState -Server $s; $rules = $st.Rules; $rewrite = $st.Rewrite }
        catch { $rows.Add([pscustomobject]@{ Server = $s; Status = 'WARN'; Check = $script:OwaCve; Detail = "Could not read the IIS configuration (PowerShell remoting): $($_.Exception.Message)" }); continue }
        $on = @($rules | Where-Object Enabled)
        $ex = @(Get-ExchangeServer -Identity $s -ErrorAction SilentlyContinue | Where-Object { "$($_.Name)" -eq $s })[0]
        $blocked = @($ex.MitigationsBlocked | ForEach-Object { "$_" } | Where-Object { $_ -match '^M2(\.|$)' })
        $old = if ("$($script:State.Servers[$s].Version)" -match '15\.1 ') { ' Exchange 2016 is out of support: no security update will come, keep the mitigation.' } else { '' }
        if ($on) {
            $rows.Add([pscustomobject]@{ Server = $s; Status = 'OK'; Check = $script:OwaCve; Detail = "mitigated: outbound rule $(($on | ForEach-Object { "'$($_.Name)' ($($_.Where))" }) -join ', ') adds Content-Security-Policy to OWA.$old" })
            continue
        }
        $fix = @()
        if (-not $rewrite) { $fix += 'Install the IIS URL Rewrite module first - the mitigation needs it.' }
        $fix += "`"Apply $($script:OwaCve) mitigation...`" adds the same rule as EOMT (asks first, rollback script)."
        if ($blocked) { $fix += "EEMS mitigation blocked ($($blocked -join ', ')): Set-ExchangeServer -Identity $s -MitigationsBlocked @{Remove='$($blocked -join "','")'}." }
        if ($ex -and "$($ex.MitigationsEnabled)" -eq 'False') { $fix += "EEMS is off: Set-ExchangeServer -Identity $s -MitigationsEnabled `$true (needs a June 2026 build or newer and HTTPS to officeclient.microsoft.com)." }
        $fix += 'Or EOMT (https://aka.ms/UnifiedEOMT): .\EOMT.ps1 -CVE "CVE-2026-42897" - Microsoft: same mitigation as the May CVE, EOMT does not know the new ID. EOMT skips every server on 15.2.2562.45 (July 2026 SU) or newer with "Code fix applied" - that server is still NOT protected against this CVE.'
        $rows.Add([pscustomobject]@{ Server = $s; Status = 'FAIL'; Check = $script:OwaCve; Detail = "NOT mitigated: no$(if ($rules) { ' enabled' }) outbound URL Rewrite rule adds Content-Security-Policy to OWA. The OWA XSS zero-day is exploited and has no security update yet.$old $($fix -join ' ')" })
    }
    , $rows.ToArray()
}

# EOMT's rule for CVE-2026-42897 with EOMT's names, so EOMT and EEMS recognise it (microsoft/CSS-Exchange,
# Security/src/EOMT/Mitigations/CVE-2026-42897.ps1). Written to the OWA virtual directory's web.config.
$script:OwaCspRuleName = 'EOMT OWA CSP - outbound'
$script:OwaCspPreCondition = 'EOMT OWA SPA HTML shell - precondition'
$script:OwaSitePath = 'IIS:\Sites\Default Web Site\owa'

function Add-ServerOwaCspRule {
    param([Parameter(Mandatory)][string]$Server)
    Invoke-Command -ComputerName (Get-ServerFqdn $Server) -ErrorAction Stop -ArgumentList $script:OwaSitePath, $script:OwaCspRuleName, $script:OwaCspPreCondition -ScriptBlock {
        param($site, $rn, $pc)
        $ErrorActionPreference = 'Stop'
        Import-Module WebAdministration
        $root = 'system.webServer/rewrite/outboundRules'
        # A rule or preCondition with these names that did not count as the mitigation (disabled, half-written): replace it.
        if (Get-WebConfiguration -PSPath $site -Filter "$root/rule[@name='$rn']") { Remove-WebConfigurationProperty -PSPath $site -Filter $root -Name '.' -AtElement @{ name = $rn } }
        if (Get-WebConfiguration -PSPath $site -Filter "$root/preConditions/preCondition[@name='$pc']") { Remove-WebConfigurationProperty -PSPath $site -Filter "$root/preConditions" -Name '.' -AtElement @{ name = $pc } }
        Add-WebConfigurationProperty -PSPath $site -Filter "$root/preConditions" -Name '.' -Value @{ name = $pc; logicalGrouping = 'MatchAll'; patternSyntax = 'ECMAScript' }
        Add-WebConfigurationProperty -PSPath $site -Filter "$root/preConditions/preCondition[@name='$pc']" -Name '.' -Value @{ input = '{RESPONSE_CONTENT_TYPE}'; pattern = '^text/html' }
        Add-WebConfigurationProperty -PSPath $site -Filter "$root/preConditions/preCondition[@name='$pc']" -Name '.' -Value @{ input = '{REQUEST_URI}'; pattern = '^/owa/?($|\?|default\.aspx|projection\.aspx|readingPane\.aspx|popout\.aspx)' }
        Add-WebConfigurationProperty -PSPath $site -Filter $root -Name '.' -Value @{ name = $rn; preCondition = $pc; patternSyntax = 'ECMAScript'; stopProcessing = 'False' }
        $f = "$root/rule[@name='$rn']"
        Set-WebConfigurationProperty -PSPath $site -Filter "$f/match" -Name serverVariable -Value 'RESPONSE_Content_Security_Policy'
        Set-WebConfigurationProperty -PSPath $site -Filter "$f/match" -Name pattern -Value '(.*)'
        Set-WebConfigurationProperty -PSPath $site -Filter "$f/action" -Name type -Value 'Rewrite'
        Set-WebConfigurationProperty -PSPath $site -Filter "$f/action" -Name value -Value "{R:1}; script-src-attr 'none'"
    }
}

function Get-OwaCspRollbackLine {
    param([string]$Server)
    $rm = "Remove-WebConfigurationProperty -PSPath '$($script:OwaSitePath)' -Name '.' -ErrorAction SilentlyContinue"
    "Invoke-Command -ComputerName '$(Get-ServerFqdn $Server)' -ScriptBlock { Import-Module WebAdministration; $rm -Filter 'system.webServer/rewrite/outboundRules' -AtElement @{ name = '$($script:OwaCspRuleName)' }; $rm -Filter 'system.webServer/rewrite/outboundRules/preConditions' -AtElement @{ name = '$($script:OwaCspPreCondition)' } }"
}

# Tab 6 "Apply CVE-2026-145693 mitigation...": on the selected servers that don't have it. No restart needed.
function Invoke-OwaCveMitigation {
    Assert-Exchange
    $servers = @(Get-SelectedServers)
    if (-not $servers) { throw 'Select at least one server on tab 1.' }
    $title = "$($script:OwaCve) mitigation"
    Write-Log "Reading the OWA configuration on $($servers -join ', ')..."
    $todo = @(); $skip = @()
    foreach ($s in $servers) {
        try { $st = Get-OwaCveState -Server $s }
        catch { $skip += "${s}: could not read the IIS configuration (PowerShell remoting): $($_.Exception.Message)"; continue }
        if (@($st.Rules | Where-Object Enabled)) { Write-Log "${s}: already mitigated." OK; continue }
        if (-not $st.Rewrite) { $skip += "${s}: the IIS URL Rewrite module is not installed - install it first (https://www.iis.net/downloads/microsoft/url-rewrite)."; continue }
        $todo += $s
    }
    foreach ($x in $skip) { Write-Log $x WARN }
    if (-not $todo) {
        $m = if ($skip) { "Nothing applied.`n`n$($skip -join "`n")" } else { "All selected servers already have the $($script:OwaCve) mitigation - nothing to do." }
        Show-InfoBox $m $title $(if ($skip) { 'Warning' } else { 'Information' }); return
    }
    $msg = "Apply Microsoft's mitigation for $($script:OwaCve) on $($todo -join ', ')?`n`n" +
    "It is the rule EOMT creates for CVE-2026-42897 (Microsoft: the same mitigation): outbound URL Rewrite rule '$($script:OwaCspRuleName)' on Default Web Site/owa adds ""script-src-attr 'none'"" to the Content-Security-Policy of OWA's HTML pages. It works at once, without a restart.`n`n" +
    "$($script:OwaCveSideEffects)`n`nA rollback script is saved in the logs folder. Remove the mitigation once Microsoft's security update is installed."
    if ($skip) { $msg = "Skipped:`n$($skip -join "`n")`n`n$msg" }
    if (Test-DryRun) { $msg += "`n`n(DRY RUN - nothing will be changed)" }
    if (-not (Confirm-Action $msg $title)) { Write-Log 'Cancelled.' WARN; return }
    $rb = New-Object System.Collections.Generic.List[string]
    $rb.Add("# Rollback of the $title ($(Get-Date -Format s)). Run as administrator.")
    $done = @(); $fail = 0
    foreach ($s in $todo) {
        try {
            Invoke-Step "${s}: add outbound rule '$($script:OwaCspRuleName)' (Content-Security-Policy script-src-attr 'none') to Default Web Site/owa" {
                $rb.Add((Get-OwaCspRollbackLine $s))   # before writing: a write that fails half-way has still changed the server
                Add-ServerOwaCspRule -Server $s
            }
        }
        catch { $fail++; Write-Log "${s}: $($_.Exception.Message) - it may be partly changed; the rollback script removes it." ERROR; continue }
        if (Test-DryRun) { continue }
        $done += $s
        try { if (-not @((Get-OwaCveState -Server $s).Rules | Where-Object Enabled)) { throw 'the rule is not found after writing' } }
        catch { $fail++; Write-Log "${s}: written, but not verified: $($_.Exception.Message)" ERROR }
    }
    if (Test-DryRun) { return }
    if ($rb.Count -gt 1) {
        $rbFile = Join-Path (Split-Path $script:LogFile) ('Rollback-OwaCsp_{0:yyyyMMdd_HHmmss}.ps1' -f (Get-Date))
        Set-Content -LiteralPath $rbFile -Value $rb -Encoding UTF8; Write-Log "Rollback script: $rbFile" CMD
    }
    $m = "${title}: $($done.Count) server(s) changed$(if ($fail) { ", $fail error(s) (see the log)" })." + $(if ($skip) { " Skipped: $(($skip | ForEach-Object { ($_ -split ':')[0] }) -join ', ')." }) + ' Check that OWA opens, then run "Check TLS and Extended Protection" again.'
    $warn = $fail -or $skip
    Write-Log $m $(if ($warn) { 'WARN' } else { 'OK' })
    Show-InfoBox $m $title $(if ($warn) { 'Warning' } else { 'Information' })
}

function Remove-ServerOwaCspRule {
    param([Parameter(Mandatory)][string]$Server)
    Invoke-Command -ComputerName (Get-ServerFqdn $Server) -ErrorAction Stop -ArgumentList $script:OwaSitePath, $script:OwaCspRuleName, $script:OwaCspPreCondition -ScriptBlock {
        param($site, $rn, $pc)
        $ErrorActionPreference = 'Stop'
        Import-Module WebAdministration
        $root = 'system.webServer/rewrite/outboundRules'
        if (Get-WebConfiguration -PSPath $site -Filter "$root/rule[@name='$rn']") { Remove-WebConfigurationProperty -PSPath $site -Filter $root -Name '.' -AtElement @{ name = $rn } }
        if (Get-WebConfiguration -PSPath $site -Filter "$root/preConditions/preCondition[@name='$pc']") { Remove-WebConfigurationProperty -PSPath $site -Filter "$root/preConditions" -Name '.' -AtElement @{ name = $pc } }
    }
}

# Tab 6 "Remove CVE-2026-145693 mitigation...": removes only the EOMT-named rule (from this tool or EOMT); other rules, such
# as the Emergency Mitigation Service's, are left alone. Undo = "Apply ... mitigation..." again.
function Invoke-OwaCveRevert {
    Assert-Exchange
    $servers = @(Get-SelectedServers)
    if (-not $servers) { throw 'Select at least one server on tab 1.' }
    $title = "Remove $($script:OwaCve) mitigation"
    Write-Log "Reading the OWA configuration on $($servers -join ', ')..."
    $todo = @(); $skip = @()
    foreach ($s in $servers) {
        try { $st = Get-OwaCveState -Server $s }
        catch { $skip += "${s}: could not read the IIS configuration (PowerShell remoting): $($_.Exception.Message)"; continue }
        if (@($st.Rules | Where-Object Name -eq $script:OwaCspRuleName)) { $todo += $s } else { Write-Log "${s}: no rule '$($script:OwaCspRuleName)' - nothing to remove." }
    }
    foreach ($x in $skip) { Write-Log $x WARN }
    if (-not $todo) {
        $m = "No selected server has the rule '$($script:OwaCspRuleName)' - nothing to remove.$(if ($skip) { "`n`n$($skip -join "`n")" })"
        Show-InfoBox $m $title $(if ($skip) { 'Warning' } else { 'Information' }); return
    }
    $msg = "Remove the $($script:OwaCve) mitigation (rule '$($script:OwaCspRuleName)' on Default Web Site/owa) from $($todo -join ', ')?`n`n" +
    "OWA is then VULNERABLE again to an exploited zero-day. Remove it only after Microsoft's security update is installed, or when the mitigation breaks OWA and you accept the risk.`n`n" +
    "Other rules (for example the Emergency Mitigation Service's) are not touched. To undo, use ""Apply $($script:OwaCve) mitigation..."" again."
    if ($skip) { $msg = "Skipped:`n$($skip -join "`n")`n`n$msg" }
    if (Test-DryRun) { $msg += "`n`n(DRY RUN - nothing will be changed)" }
    if (-not (Confirm-Action $msg $title)) { Write-Log 'Cancelled.' WARN; return }
    $done = @(); $fail = 0; $still = @()
    foreach ($s in $todo) {
        try { Invoke-Step "${s}: remove outbound rule '$($script:OwaCspRuleName)' and its preCondition from Default Web Site/owa" { Remove-ServerOwaCspRule -Server $s } }
        catch { $fail++; Write-Log "${s}: $($_.Exception.Message)" ERROR; continue }
        if (Test-DryRun) { continue }
        try {
            $left = @((Get-OwaCveState -Server $s).Rules)
            if (@($left | Where-Object Name -eq $script:OwaCspRuleName)) { throw 'the rule is still there after removing' }
            $done += $s
            $other = @($left | Where-Object Enabled)
            if ($other) { $still += $s; Write-Log "${s}: still mitigated by $(($other | ForEach-Object { "'$($_.Name)'" }) -join ', ')." WARN }
        }
        catch { $fail++; Write-Log "${s}: removed, but not verified: $($_.Exception.Message)" ERROR }
    }
    if (Test-DryRun) { return }
    $m = "${title}: removed on $($done.Count) server(s)$(if ($fail) { ", $fail error(s) (see the log)" })." + $(if ($still) { " Still mitigated by another rule: $($still -join ', ')." }) + $(if (@($done | Where-Object { $_ -notin $still })) { " OWA on $((@($done | Where-Object { $_ -notin $still })) -join ', ') is NOT protected against $($script:OwaCve) now." })
    Write-Log $m WARN
    Show-InfoBox $m $title 'Warning'
}

function Write-CheckRows {
    param([object[]]$Rows, [string]$Title)
    $bad = @($Rows | Where-Object { $_.Status -in 'FAIL', 'WARN' })
    Write-Log "${Title}: $(@($Rows).Count) check(s), $(@($Rows | Where-Object Status -eq 'FAIL').Count) FAIL, $(@($Rows | Where-Object Status -eq 'WARN').Count) WARN." $(if (@($Rows | Where-Object Status -eq 'FAIL').Count) { 'ERROR' } elseif ($bad) { 'WARN' } else { 'OK' })
    foreach ($r in $Rows) { Write-Log ('  {0,-4} {1}  {2}: {3}' -f $r.Status, $r.Server, $r.Check, $r.Detail) $(switch ($r.Status) { 'FAIL' { 'ERROR' } 'WARN' { 'WARN' } 'OK' { 'OK' } default { 'INFO' } }) }
    $bad
}

function Invoke-SecurityCheck {
    Assert-Exchange
    $servers = @(Get-SelectedServers)
    if (-not $servers) { throw 'Select at least one server on tab 1.' }
    Write-Log "Server security check (read-only) on $($servers -join ', ')..."
    $tls = Get-TlsReport -Servers $servers
    $b1 = @(Write-CheckRows -Rows $tls -Title 'TLS settings')
    $eps = @($script:ui.ReportEndpointsBox.Text -split '[,;\s]+' | Where-Object { $_ }) + @($script:ui.ExtraEndpointsBox.Text -split '[,;\s]+' | Where-Object { $_ }) | Select-Object -Unique
    $ep = Get-EpReport -Servers $servers -Endpoints $eps
    $b2 = @(Write-CheckRows -Rows $ep -Title 'Extended Protection')
    $b3 = @(Write-CheckRows -Rows (Get-OwaCveReport -Servers $servers) -Title "OWA $($script:OwaCve)")
    $bad = @($b3) + @($b1) + @($b2)
    $txt = if ($bad) { (($bad | Select-Object -First 15 | ForEach-Object { "$($_.Status) $($_.Server) $($_.Check): $($_.Detail)" }) -join "`n`n") } else { "TLS settings, Extended Protection and the $($script:OwaCve) mitigation look fine on all selected servers." }
    $fixable = @($b1 | Where-Object { $_.Status -eq 'FAIL' -and $_.Check -match '^(TLS 1\.2 |\.NET )' })
    $hint = if ($fixable) { "`n`n""Fix TLS settings..."" can set the failing TLS 1.2 and .NET values (asks first, then needs a restart)." } else { '' }
    $cveFail = @($b3 | Where-Object Status -eq 'FAIL' | ForEach-Object Server)
    if ($cveFail -and -not $script:Unattended) {
        # Offer the fix right here; Invoke-OwaCveMitigation shows the details and asks once more.
        $q = "$txt$hint`n`n$($script:OwaCveSideEffects)`n`nNothing was changed so far. Apply the $($script:OwaCve) mitigation on $($cveFail -join ', ') now?"
        if (Confirm-Action $q 'Server security check') { Invoke-OwaCveMitigation }
        return
    }
    Show-InfoBox "$txt$hint`n`nAll results are in the log. Nothing was changed. For a full review, use ""Run Health Checker""." 'Server security check' $(if ($bad) { 'Warning' } else { 'Information' })
}

function Start-HealthChecker {
    Assert-Exchange
    $servers = @(Get-SelectedServers)
    if (-not $servers) { throw 'Select at least one server on tab 1.' }
    if (-not $env:ExchangeInstallPath) { throw 'Run this on an Exchange server: Health Checker needs the Exchange Management Shell.' }
    $dir = Join-Path (Split-Path $script:LogFile) ('HealthChecker_{0:yyyyMMdd_HHmmss}' -f (Get-Date))
    $msg = "Run Microsoft's Exchange Health Checker for $($servers -join ', ')?`n`nThe tool downloads HealthChecker.ps1 from the CSS-Exchange GitHub releases (runs only with a valid Microsoft signature) and runs it in a new Exchange Management Shell window, then builds its HTML report in:`n  $dir`n`nHealth Checker only reads. It checks builds and updates, TLS, Extended Protection, certificates, .NET, settings and known issues."
    if (-not (Confirm-Action $msg 'Run Health Checker')) { Write-Log 'Cancelled.' WARN; return }
    $path = Get-SignedMicrosoftScript -Url $script:HealthCheckerUrl -Path (Join-Path (Split-Path $script:HybridAppScriptPath) 'HealthChecker.ps1')
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $hc = "'" + ($path -replace "'", "''") + "'"
    Start-ScriptWindow -Title 'Exchange Health Checker' -Ems -WorkDir $dir -Commands @(
        "& $hc -Server $($servers -join ',') -OutputFilePath '$($dir -replace "'", "''")'",
        "& $hc -BuildHtmlServersReport -XMLDirectoryPath '$($dir -replace "'", "''")' -HtmlReportFile '$((Join-Path $dir 'HealthChecker.html') -replace "'", "''")'",
        "Invoke-Item '$((Join-Path $dir 'HealthChecker.html') -replace "'", "''")'")
    Write-Log "Health Checker runs in a new window; the HTML report opens when it finishes: $(Join-Path $dir 'HealthChecker.html')" OK
}

# ---------------------------------------------------------------------------------------------
# Kerberos for load-balanced namespaces: Alternate Service Account (ASA) - tab 6
# Every server behind the namespace needs the same ASA credential, and the namespace SPNs must be on the ASA.
# Rolling uses Exchange's own RollAlternateServiceAccountPassword.ps1 (in <ExchangeInstallPath>\Scripts).
# ---------------------------------------------------------------------------------------------
function Invoke-SetSpn { param([string]$Spn) @(& setspn.exe -Q $Spn 2>&1 | ForEach-Object { "$_" }) }

function Get-AsaReport {
    param([string[]]$Servers, [string[]]$Names)
    $rows = New-Object System.Collections.Generic.List[object]
    $acct = [ordered]@{}
    foreach ($s in $Servers) {
        try { $cas = Get-ClientAccessService -Identity $s -IncludeAlternateServiceAccountCredentialStatus -ErrorAction Stop }
        catch { $rows.Add([pscustomobject]@{ Server = $s; Status = 'WARN'; Check = 'ASA'; Detail = "Get-ClientAccessService failed: $($_.Exception.Message)" }); continue }
        $cfg = "$($cas.AlternateServiceAccountConfiguration)"
        $a = if ($cfg -match '([^\s,]+\\[^\s,]+\$)') { $Matches[1].ToUpperInvariant() } else { '' }
        $when = if ($cfg -match 'Latest:\s*([^,]+?)(,|$)') { $Matches[1].Trim() } else { '' }
        $acct[$s] = $a
        $rows.Add([pscustomobject]@{ Server = $s; Status = 'INFO'; Check = 'ASA credential'; Detail = $(if ($a) { "$a (latest: $(if ($when) { $when } else { '?' }))" } else { 'not set' }) })
    }
    $set = @($acct.Keys | Where-Object { $acct[$_] }); $unset = @($acct.Keys | Where-Object { -not $acct[$_] })
    $accounts = @($set | ForEach-Object { $acct[$_] } | Select-Object -Unique)
    if (-not $set) {
        $rows.Add([pscustomobject]@{ Server = '(all)'; Status = 'INFO'; Check = 'Kerberos'; Detail = $(if ($Servers.Count -gt 1) { 'No ASA: clients authenticate to the load-balanced namespace with NTLM. Optional; Kerberos (with an ASA) is recommended for larger organizations. Setup: https://learn.microsoft.com/en-us/exchange/architecture/client-access/kerberos-auth-for-load-balanced-client-access' } else { 'No ASA (not needed for a single server).' }) })
    }
    else {
        if ($unset) { $rows.Add([pscustomobject]@{ Server = ($unset -join ', '); Status = 'FAIL'; Check = 'ASA missing'; Detail = "These servers have no ASA credential while $($set -join ', ') have one. Clients that get a Kerberos ticket for the namespace fail to authenticate on them. ""Roll ASA credential"" copies it to all servers." }) }
        if ($accounts.Count -gt 1) { $rows.Add([pscustomobject]@{ Server = '(all)'; Status = 'FAIL'; Check = 'ASA account'; Detail = "Different ASA accounts: $($accounts -join ', '). All servers behind one namespace need the same account and password." }) }
        $asa = $accounts[0]
        foreach ($n in $Names) {
            $out = @(Invoke-SetSpn "http/$n")
            $holder = @($out | Where-Object { $_ -match '^CN=' } | ForEach-Object { ($_ -replace '^CN=([^,]+),.*$', '$1').ToUpperInvariant() })
            $asaShort = ($asa -replace '^.*\\', '' -replace '\$$', '').ToUpperInvariant()
            if (-not $holder) { $rows.Add([pscustomobject]@{ Server = '(AD)'; Status = 'FAIL'; Check = "SPN http/$n"; Detail = "not registered. Kerberos to $n fails back to NTLM. Register it on the ASA: setspn -S http/$n $asa" }) }
            elseif ($holder.Count -gt 1) { $rows.Add([pscustomobject]@{ Server = '(AD)'; Status = 'FAIL'; Check = "SPN http/$n"; Detail = "registered on several accounts ($($holder -join ', ')): duplicate SPNs break Kerberos. Keep it only on $asa." }) }
            elseif ($holder[0] -ne $asaShort) { $rows.Add([pscustomobject]@{ Server = '(AD)'; Status = 'FAIL'; Check = "SPN http/$n"; Detail = "registered on $($holder[0]), not on the ASA $asa." }) }
            else { $rows.Add([pscustomobject]@{ Server = '(AD)'; Status = 'OK'; Check = "SPN http/$n"; Detail = "on the ASA $asa" }) }
        }
    }
    [pscustomobject]@{ Rows = $rows.ToArray(); Account = $(if ($accounts.Count -eq 1) { $accounts[0] } else { '' }); Unset = $unset; Set = $set }
}

function Get-AsaNames {
    $n = @($script:ui.UrlNameBox.Text.Trim(), $script:ui.UrlAutodiscoverBox.Text.Trim()) | Where-Object { $_ }
    if (-not $n) { $n = @(Get-NamespaceCertNames | Where-Object { $_ -notmatch '^\*' }) }
    @($n | ForEach-Object { "$_".ToLowerInvariant() } | Select-Object -Unique)
}

function Invoke-AsaCheck {
    Assert-Exchange
    $servers = @(Get-SelectedServers)
    $names = Get-AsaNames
    Write-Log "Kerberos / ASA check (read-only) for $($servers -join ', '); namespace SPNs: $($names -join ', ')"
    $rep = Get-AsaReport -Servers $servers -Names $names
    $bad = @(Write-CheckRows -Rows $rep.Rows -Title 'Kerberos (ASA)')
    Show-InfoBox "$(if ($bad) { ($bad | ForEach-Object { "$($_.Status) $($_.Server) $($_.Check): $($_.Detail)" }) -join "`n`n" } else { ($rep.Rows | ForEach-Object { "$($_.Server) $($_.Check): $($_.Detail)" }) -join "`n" })`n`nNothing was changed." 'Kerberos (ASA)' $(if ($bad) { 'Warning' } else { 'Information' })
}

function Invoke-AsaRoll {
    Assert-Exchange
    $servers = @(Get-SelectedServers)
    $rep = Get-AsaReport -Servers $servers -Names @()
    if (-not $rep.Account) { throw "There is no single ASA account to roll ($(if ($rep.Set) { 'several accounts are in use' } else { 'no ASA is configured' })). Set up Kerberos first: https://learn.microsoft.com/en-us/exchange/architecture/client-access/kerberos-auth-for-load-balanced-client-access" }
    if (-not $env:ExchangeInstallPath) { throw 'Run this on an Exchange server: the roll script is in <ExchangeInstallPath>\Scripts.' }
    $roll = Join-Path $env:ExchangeInstallPath 'Scripts\RollAlternateServiceAccountPassword.ps1'
    $cmd = "& '$($roll -replace "'", "''")' -ToEntireForest -GenerateNewPasswordFor '$($rep.Account)' -Verbose"
    $msg = "Generate a new password for the ASA $($rep.Account) and distribute it to all Client Access services in the forest?$(if ($rep.Unset) { "`n`nThis also gives the credential to $($rep.Unset -join ', '), which have none now." })`n`nThe tool runs Exchange's own script in a new Exchange Management Shell window:`n  $cmd`n`nIt asks for confirmation there. Existing Kerberos tickets keep working until they expire. Run ""Check ASA"" afterwards."
    if (Test-DryRun) { $msg += "`n`n(DRY RUN - nothing will be run)" }
    if (-not (Confirm-Action $msg 'Roll ASA credential')) { Write-Log 'Cancelled.' WARN; return }
    if (Test-DryRun) { Write-Log "[DRY RUN] (new Exchange Management Shell window) $cmd" CMD; return }
    Start-ScriptWindow -Title 'Roll ASA credential' -Ems -WorkDir (Split-Path $roll) -Commands @($cmd)
    Write-Log 'Confirm the roll in the new window. Afterwards click "Check ASA".' OK
}

# ---------------------------------------------------------------------------------------------
# Mail security - tab 6: DANE (TLSA) for the MX hosts on these servers, MTA-STS and TLS-RPT.
# TLSA records can be published and cleaned up through the Cloudflare API (token from tab 1b).
# ---------------------------------------------------------------------------------------------
function Get-NewCertX509 {
    if (-not $script:State.Validated) { return $null }
    if ($script:State.NewCert -is [System.Security.Cryptography.X509Certificates.X509Certificate2]) { return $script:State.NewCert }
    foreach ($s in @($script:State.Servers.Keys)) { $x = ConvertTo-X509 (Get-ExchangeCertSafe -Server $s -Thumbprint $script:State.NewThumb); if ($x) { return $x } }
    $null
}

function Get-Tlsa311 { param([Parameter(Mandatory)]$Cert) ConvertTo-HexString ([System.Security.Cryptography.SHA256]::Create().ComputeHash((Get-CertSpki $Cert))) }

# Public authoritative accepted domains with their MX hosts; Own = the MX host is on these servers' certificate.
function Get-MailDomains {
    param([string[]]$CertNames)
    $doms = @()
    try {
        $doms = @(Get-AcceptedDomain -ErrorAction Stop | Where-Object { "$($_.DomainType)" -eq 'Authoritative' -and "$($_.DomainName)" -notmatch '\*' -and "$($_.DomainName)" -notlike '*.onmicrosoft.com' } |
            ForEach-Object { "$($_.DomainName)".ToLowerInvariant() } | Where-Object { -not (Test-InternalHostName $_) } | Select-Object -First 20)
    }
    catch { Write-Log "Get-AcceptedDomain failed: $($_.Exception.Message)" WARN }
    foreach ($d in $doms) {
        $mx = @(Resolve-PublicName -Name $d -Type MX | Where-Object { $_.Type -eq 'MX' } | Sort-Object Preference | ForEach-Object { "$($_.NameExchange)".TrimEnd('.').ToLowerInvariant() } | Select-Object -Unique)
        [pscustomobject]@{ Domain = $d; Mx = $mx; OwnMx = @($mx | Where-Object { $CertNames.Count -and (Test-HostCovered -HostName $_ -CertNames $CertNames) }) }
    }
}

function Get-PublicTxt { param([string]$Name) @(Resolve-PublicName -Name $Name -Type TXT | Where-Object { $_.Type -eq 'TXT' } | ForEach-Object { (@($_.Strings) -join '') }) }

function Get-MtaStsPolicyText {
    param([Parameter(Mandatory)][string]$Domain)
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    "$((Invoke-WebRequest -Uri "https://mta-sts.$Domain/.well-known/mta-sts.txt" -UseBasicParsing -TimeoutSec 15 -ErrorAction Stop).Content)"
}

function Test-MtaStsMxMatch { param([string]$Mx, [string[]]$Patterns) [bool]@($Patterns | Where-Object { $_ -eq $Mx -or ($_.StartsWith('*.') -and $Mx.EndsWith($_.Substring(1)) -and ($Mx.Substring(0, $Mx.Length - $_.Length + 1)) -notmatch '\.') }) }

function Get-MailSecurityReport {
    $rows = New-Object System.Collections.Generic.List[object]
    $add = { param($Where, $Status, $Check, $Detail) $rows.Add([pscustomobject]@{ Server = $Where; Status = $Status; Check = $Check; Detail = $Detail }) }
    $certNames = @(Get-NamespaceCertNames)
    $new = Get-NewCertX509
    $newHash = if ($new) { Get-Tlsa311 $new } else { '' }
    foreach ($d in @(Get-MailDomains -CertNames $certNames)) {
        if (-not $d.Mx) { & $add $d.Domain 'WARN' 'MX' 'no MX record in public DNS'; continue }
        & $add $d.Domain 'INFO' 'MX' "$($d.Mx -join ', ')$(if ($d.OwnMx) { " (on these servers: $($d.OwnMx -join ', '))" } else { ' (none on these servers - for example Exchange Online Protection or a mail gateway)' })"
        $served = @{}
        foreach ($m in $d.OwnMx) {
            try { $served[$m] = Get-RemoteTlsCertificate -HostName $m -Port 25 -StartTls -TimeoutMs 10000 } catch { & $add $m 'WARN' 'SMTP 25' "no STARTTLS answer: $($_.Exception.Message)" }
            $recs = Get-PublicTlsa "_25._tcp.$m"
            if ($null -eq $recs) { & $add $m 'INFO' 'DANE' 'not checked: dns.google and cloudflare-dns.com unreachable'; continue }
            if (-not $recs.Count) { & $add $m 'INFO' 'DANE' 'no TLSA records (DANE not used)'; continue }
            $txt = ($recs | ForEach-Object { "$($_.Usage) $($_.Selector) $($_.MatchType) $($_.Data.Substring(0, [Math]::Min(16, $_.Data.Length)))..." }) -join '; '
            if ($served[$m]) {
                $okNow = @($recs | Where-Object { Test-TlsaMatch -Record $_ -Leaf $served[$m].Certificate -CaCerts @() }).Count
                & $add $m $(if ($okNow) { 'OK' } else { 'FAIL' }) 'DANE (now)' $(if ($okNow) { "a TLSA record matches the certificate served on port 25 ($txt)" } else { "NO TLSA record matches the certificate served on port 25 ($($served[$m].Thumbprint)) - DANE senders (including Exchange Online) do not deliver to $m. Records: $txt" })
            }
            if ($newHash -and (-not $served[$m] -or $served[$m].Thumbprint -ne $new.Thumbprint)) {
                $hasNew = @($recs | Where-Object { Test-TlsaMatch -Record $_ -Leaf $new -CaCerts @() }).Count
                & $add $m $(if ($hasNew) { 'OK' } else { 'FAIL' }) 'DANE (new certificate)' $(if ($hasNew) { 'the new certificate already has a TLSA record' } else { "publish _25._tcp.$m TLSA 3 1 1 $newHash before Step B/C (""Publish TLSA"" does it on Cloudflare)" })
            }
        }
        $sts = @(Get-PublicTxt "_mta-sts.$($d.Domain)" | Where-Object { $_ -match '^v=STSv1' })
        if (-not $sts) { & $add $d.Domain 'INFO' 'MTA-STS' 'not published ("Create MTA-STS files" prepares it)' }
        else {
            try {
                $pol = Get-MtaStsPolicyText -Domain $d.Domain
                $mode = if ($pol -match '(?m)^mode:\s*(\S+)') { $Matches[1] } else { '?' }
                $pat = @([regex]::Matches($pol, '(?m)^mx:\s*(\S+)') | ForEach-Object { $_.Groups[1].Value.ToLowerInvariant() })
                $uncovered = @($d.Mx | Where-Object { -not (Test-MtaStsMxMatch -Mx $_ -Patterns $pat) })
                & $add $d.Domain $(if ($uncovered) { if ($mode -eq 'enforce') { 'FAIL' } else { 'WARN' } } else { 'OK' }) 'MTA-STS policy' "mode $mode, mx $($pat -join ', ')$(if ($uncovered) { "; NOT covering $($uncovered -join ', ') - senders $(if ($mode -eq 'enforce') { 'reject' } else { 'report' }) mail to it" })"
                foreach ($m in $d.OwnMx) {
                    if (-not $served[$m]) { continue }
                    $valid = "$($served[$m].PolicyErrors)" -in '', 'None' -and (Test-HostCovered -HostName $m -CertNames @(Get-CertSanNames $served[$m].Certificate))
                    if (-not $valid) { & $add $m $(if ($mode -eq 'enforce') { 'FAIL' } else { 'WARN' }) 'MTA-STS certificate' "port 25 serves $($served[$m].Subject), which is not a trusted certificate for $m ($($served[$m].PolicyErrors)). MTA-STS senders $(if ($mode -eq 'enforce') { 'do not deliver' } else { 'report failures' }). Run Step C (pin the certificate on Default Frontend)." }
                }
            }
            catch { & $add $d.Domain 'FAIL' 'MTA-STS policy' "the TXT record exists, but https://mta-sts.$($d.Domain)/.well-known/mta-sts.txt failed: $($_.Exception.Message)" }
        }
        $rpt = @(Get-PublicTxt "_smtp._tls.$($d.Domain)" | Where-Object { $_ -match '^v=TLSRPTv1' })
        & $add $d.Domain $(if ($rpt) { 'OK' } else { 'INFO' }) 'TLS-RPT' $(if ($rpt) { $rpt[0] } else { 'not published (daily TLS failure reports from senders)' })
    }
    , $rows.ToArray()
}

function Invoke-MailSecurityCheck {
    Assert-Exchange
    Write-Log 'Mail security check (read-only): MX, DANE, MTA-STS, TLS-RPT...'
    $rows = Get-MailSecurityReport
    $bad = @(Write-CheckRows -Rows $rows -Title 'Mail security')
    Show-InfoBox "$(if ($bad) { ($bad | Select-Object -First 12 | ForEach-Object { "$($_.Status) $($_.Server) $($_.Check): $($_.Detail)" }) -join "`n`n" } else { 'No problems found with DANE, MTA-STS and TLS-RPT.' })`n`nAll results are in the log. Nothing was changed." 'Mail security' $(if ($bad) { 'Warning' } else { 'Information' })
}

function Get-CfTlsaRecords {
    param([Parameter(Mandatory)]$Zone, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Token)
    @((Invoke-CfApi -Path "/zones/$($Zone.id)/dns_records" -Query @{ type = 'TLSA'; name = $Name } -Token $Token).result | Where-Object { $_ })
}

function Get-DaneTargets {
    $certNames = @(Get-NamespaceCertNames)
    @(Get-MailDomains -CertNames $certNames | ForEach-Object { $_.OwnMx } | Select-Object -Unique)
}

function Invoke-DanePublish {
    Assert-Exchange
    $new = Get-NewCertX509
    if (-not $new) { throw 'Validate the new certificate on tab 2 first: its TLSA record is published before Step B/C.' }
    $token = try { Get-CfToken } catch { throw 'Enter the Cloudflare API token on tab 1b (needs Zone.DNS edit). Without Cloudflare, publish the records shown by "Check DANE and MTA-STS" at your DNS host.' }
    $hash = Get-Tlsa311 $new
    $includeNew = [bool]$script:ui.DaneNewCheck.IsChecked
    $plan = New-Object System.Collections.Generic.List[object]
    foreach ($m in Get-DaneTargets) {
        $name = "_25._tcp.$m"
        $zone = Find-CfZone -Name $name -Token $token
        if (-not $zone) { Write-Log "${m}: not a Cloudflare zone for this token - publish $name TLSA 3 1 1 $hash at your DNS host." WARN; continue }
        $recs = @(Get-CfTlsaRecords -Zone $zone -Name $name -Token $token)
        if (@($recs | Where-Object { [int]$_.data.usage -eq 3 -and [int]$_.data.selector -eq 1 -and [int]$_.data.matching_type -eq 1 -and "$($_.data.certificate)".ToUpperInvariant() -eq $hash }).Count) { Write-Log "${name}: TLSA 3 1 1 for the new certificate is already published." OK; continue }
        if (-not $recs -and -not $includeNew) { Write-Log "${name}: no TLSA records - DANE is not used for $m (tick ""Also for MX hosts without DANE"" to start)." ; continue }
        $dnssec = ''
        try { $dnssec = "$((Invoke-CfApi -Path "/zones/$($zone.id)/dnssec" -Token $token).result.status)" } catch { }
        if (-not $recs -and $dnssec -ne 'active') { Write-Log "${name}: DNSSEC is '$dnssec' on $($zone.name) - TLSA records without DNSSEC are ignored. Enable DNSSEC first." WARN; continue }
        $plan.Add([pscustomobject]@{ Name = $name; Zone = $zone; Existing = $recs.Count })
    }
    if (-not $plan.Count) { Write-Log 'Nothing to publish.' OK; return }
    $msg = "Publish the TLSA record of the NEW certificate ($($new.Thumbprint)) on Cloudflare?`n`n$(($plan | ForEach-Object { "  $($_.Name)  TLSA 3 1 1 $hash   ($($_.Existing) existing record(s) stay)" }) -join "`n")`n`n" +
    'Existing records are kept, so DANE keeps working for the current certificate. Wait at least the TTL of the existing records (one hour to be safe) before Step B/C. After the swap, "Remove old TLSA records" deletes the records of the old certificate.'
    if (Test-DryRun) { $msg += "`n`n(DRY RUN - nothing will be changed)" }
    if (-not (Confirm-Action $msg 'Publish TLSA records')) { Write-Log 'Cancelled.' WARN; return }
    foreach ($r in $plan) {
        Invoke-Step "Cloudflare POST /zones/$($r.Zone.id)/dns_records  $($r.Name) TLSA 3 1 1 $hash" {
            $null = Invoke-CfApi -Path "/zones/$($r.Zone.id)/dns_records" -Method POST -Body @{ type = 'TLSA'; name = $r.Name; ttl = 3600; data = @{ usage = 3; selector = 1; matching_type = 1; certificate = $hash.ToLowerInvariant() } } -Token $token
            Write-Log "$($r.Name): TLSA 3 1 1 for the new certificate published." OK
        }
    }
    if (-not (Test-DryRun)) { Write-Log "Wait for the TTL of the old records (up to an hour), then run Step B/C. Check: ""Check DANE and MTA-STS"" shows 'the new certificate already has a TLSA record'." }
}

function Invoke-DaneCleanup {
    Assert-Exchange
    $token = try { Get-CfToken } catch { throw 'Enter the Cloudflare API token on tab 1b (needs Zone.DNS edit).' }
    $plan = New-Object System.Collections.Generic.List[object]
    foreach ($m in Get-DaneTargets) {
        $name = "_25._tcp.$m"
        $served = $null
        try { $served = Get-RemoteTlsCertificate -HostName $m -Port 25 -StartTls -TimeoutMs 10000 } catch { Write-Log "${m}: no STARTTLS answer - skipped: $($_.Exception.Message)" WARN; continue }
        $zone = Find-CfZone -Name $name -Token $token
        if (-not $zone) { continue }
        $recs = @(Get-CfTlsaRecords -Zone $zone -Name $name -Token $token)
        $hash = Get-Tlsa311 $served.Certificate
        $keep = @($hash); $newX = Get-NewCertX509; if ($newX) { $keep += Get-Tlsa311 $newX }   # never the record of the validated new certificate
        $mine = @($recs | Where-Object { [int]$_.data.usage -eq 3 -and [int]$_.data.selector -eq 1 -and [int]$_.data.matching_type -eq 1 })
        if (-not @($mine | Where-Object { "$($_.data.certificate)".ToUpperInvariant() -eq $hash }).Count) { Write-Log "${name}: the certificate served on port 25 now ($($served.Thumbprint)) has no 3 1 1 record - nothing is removed (publish it first)." WARN; continue }
        foreach ($old in @($mine | Where-Object { $keep -notcontains "$($_.data.certificate)".ToUpperInvariant() })) { $plan.Add([pscustomobject]@{ Name = $name; Zone = $zone; Record = $old }) }
    }
    if (-not $plan.Count) { Write-Log 'No old TLSA 3 1 1 records to remove.' OK; Show-InfoBox 'No old TLSA 3 1 1 records to remove.' 'Remove old TLSA records'; return }
    $msg = "Remove these TLSA records? Each MX host already serves a certificate that has its own record. The records of the served and of the validated new certificate, and other record types (2 x x for a CA), stay.`n`n$(($plan | ForEach-Object { "  $($_.Name)  TLSA 3 1 1 $("$($_.Record.data.certificate)".Substring(0, 16))..." }) -join "`n")"
    if (Test-DryRun) { $msg += "`n`n(DRY RUN - nothing will be changed)" }
    if (-not (Confirm-Action $msg 'Remove old TLSA records')) { Write-Log 'Cancelled.' WARN; return }
    foreach ($r in $plan) {
        Invoke-Step "Cloudflare DELETE /zones/$($r.Zone.id)/dns_records/$($r.Record.id)  ($($r.Name) TLSA 3 1 1 $($r.Record.data.certificate))" {
            $null = Invoke-CfApi -Path "/zones/$($r.Zone.id)/dns_records/$($r.Record.id)" -Method DELETE -Token $token
            Write-Log "Rollback: re-create $($r.Name) TLSA 3 1 1 $($r.Record.data.certificate) (TTL $($r.Record.ttl))" CMD
        }
    }
}

function New-MtaStsFiles {
    Assert-Exchange
    $rua = $script:ui.MtaStsReportBox.Text.Trim()
    if ($rua -and $rua -notmatch '^[^@\s]+@[^@\s]+\.[^@\s]+$') { throw "'$rua' is not an e-mail address." }
    $enforce = [bool]$script:ui.MtaStsEnforceCheck.IsChecked
    $doms = @(Get-MailDomains -CertNames @(Get-NamespaceCertNames) | Where-Object { $_.Mx })
    if (-not $doms) { throw 'No accepted domain with a public MX record found.' }
    $dir = Join-Path (Split-Path $script:LogFile) ('MtaSts_{0:yyyyMMdd_HHmmss}' -f (Get-Date))
    $id = Get-Date -Format 'yyyyMMddHHmmss'
    $mode = if ($enforce) { 'enforce' } else { 'testing' }
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add("MTA-STS and TLS-RPT for $(($doms | ForEach-Object { $_.Domain }) -join ', ') - created $(Get-Date -Format s) by ExchangeCertTool.")
    $lines.Add('')
    foreach ($d in $doms) {
        $pdir = Join-Path $dir "$($d.Domain)\.well-known"
        New-Item -ItemType Directory -Path $pdir -Force | Out-Null
        $mxLines = @($d.Mx | ForEach-Object { if ($_ -like '*.mail.protection.outlook.com') { 'mx: *.mail.protection.outlook.com' } else { "mx: $_" } } | Select-Object -Unique)
        $policy = (@('version: STSv1', "mode: $mode") + $mxLines + @("max_age: $(if ($enforce) { 604800 } else { 86400 })")) -join "`r`n"
        [IO.File]::WriteAllText((Join-Path $pdir 'mta-sts.txt'), $policy + "`r`n", (New-Object System.Text.UTF8Encoding($false)))
        $lines.Add("=== $($d.Domain) ===")
        $lines.Add("1. Host $($d.Domain)\.well-known\mta-sts.txt at https://mta-sts.$($d.Domain)/.well-known/mta-sts.txt")
        $lines.Add("   (needs a publicly trusted certificate for mta-sts.$($d.Domain); any web server or static hosting works).")
        $lines.Add('2. DNS records:')
        $lines.Add("   mta-sts.$($d.Domain)      A/CNAME   -> the web server from step 1")
        $lines.Add("   _mta-sts.$($d.Domain)     TXT       ""v=STSv1; id=$id""")
        if ($rua) { $lines.Add("   _smtp._tls.$($d.Domain)   TXT       ""v=TLSRPTv1; rua=mailto:$rua""") }
        $lines.Add("3. Change the id whenever the policy changes. Start with mode testing; switch to enforce after the TLS-RPT reports are clean.")
        if ($d.OwnMx) { $lines.Add("   Before enforce: $($d.OwnMx -join ', ') must serve a trusted certificate for that name on port 25 (tab 3 Step C).") }
        $lines.Add('')
    }
    Set-Content -LiteralPath (Join-Path $dir 'README-DNS.txt') -Value $lines -Encoding UTF8
    Write-Log "MTA-STS files created in $dir (mode $mode). Nothing was published - see README-DNS.txt there." OK
    foreach ($l in $lines) { Write-Log "  $l" }
    Show-InfoBox "Created in:`n$dir`n`n$(($lines | Select-Object -First 25) -join "`n")`n`nThese are files only - nothing was published or changed." 'MTA-STS and TLS-RPT'
}

# ---------------------------------------------------------------------------------------------
# Hybrid - tab 6: Graph API readiness of the dedicated hybrid app, and a free/busy configuration test.
# ---------------------------------------------------------------------------------------------
function Get-GraphFlowStatus {
    $hy = Get-HybridAppStatus -Full
    $rows = New-Object System.Collections.Generic.List[object]
    $add = { param($Where, $Status, $Check, $Detail) $rows.Add([pscustomobject]@{ Server = $Where; Status = $Status; Check = $Check; Detail = $Detail }) }
    $on = $null
    try {
        $on = [bool]@(Get-SettingOverride -ErrorAction Stop | Where-Object { "$($_.ComponentName)" -eq 'SettingOverride' -and "$($_.SectionName)" -eq 'RouteThroughMSGraph' -and (@($_.Parameters | ForEach-Object { "$_" }) -match '^\s*Enabled\s*=\s*true\s*$') }).Count
    }
    catch { }
    & $add '(org)' $(if ($hy.Verdict -eq 'Dedicated') { 'OK' } else { 'FAIL' }) 'Dedicated hybrid app' "$($hy.Summary)$(if ($hy.Verdict -ne 'Dedicated') { ' The Graph flow needs it: "Set up dedicated hybrid app" on tab 1.' })"
    foreach ($b in $hy.Builds) {
        $v = if ($b.Build) { [version]$b.Build } else { $null }
        $ok = $v -and $v.Major -eq 15 -and $v.Minor -eq 2 -and ($v.Build -gt 2562 -or ($v.Build -eq 2562 -and $v.Revision -ge 41))
        & $add $b.Server $(if ($ok) { 'OK' } elseif ($null -eq $v) { 'WARN' } else { 'FAIL' }) 'Build for Graph' $(if ($ok) { "$($b.Build)" } elseif ($null -eq $v) { "unknown ($($b.Error))" } else { "$($b.Build) - the Graph flow needs Exchange SE with the May 2026 Hotfix Update (15.2.2562.41) or later; this server keeps using EWS" })
    }
    $clouds = @()
    try { $clouds = @(Get-AuthServer -ErrorAction Stop | Where-Object { "$($_.Name)" -like '*evoSTS*' } | ForEach-Object { try { ([uri]"$($_.AuthMetadataUrl)").Host } catch { '' } }) } catch { }
    $nonGlobal = @($clouds | Where-Object { $_ -and $_ -notin 'login.windows.net', 'login.microsoftonline.com', 'accounts.accesscontrol.windows.net' })
    & $add '(org)' $(if ($nonGlobal) { 'FAIL' } else { 'OK' }) 'Cloud' $(if ($nonGlobal) { "Not Microsoft 365 Global ($($nonGlobal -join ', ')): the Graph flow is not supported there yet. Do not enable it." } else { 'Microsoft 365 Global' })
    & $add '(org)' 'INFO' 'Setting override RouteThroughMSGraph' $(if ($on) { 'Enabled=true: the Graph flow is ON' } elseif ($null -eq $on) { 'could not be read' } else { 'not set: the Graph flow is off (EWS is used)' })
    & $add '(org)' 'INFO' 'Features' 'With the Graph flow: free/busy and profile photos via Graph; MailTips partly (automatic replies only); archive in the cloud stays on EWS. Keep the EWS permission if you use those.'
    $ready = $hy.Verdict -eq 'Dedicated' -and -not $nonGlobal -and -not @($rows | Where-Object { $_.Check -eq 'Build for Graph' -and $_.Status -eq 'FAIL' })
    [pscustomobject]@{ Rows = $rows.ToArray(); Enabled = [bool]$on; Ready = $ready; Hybrid = $hy }
}

function Invoke-GraphCheck {
    Assert-Exchange
    Write-Log 'Graph API readiness of the hybrid app (read-only)...'
    $g = Get-GraphFlowStatus
    $bad = @(Write-CheckRows -Rows $g.Rows -Title 'Graph API flow')
    $head = if ($g.Enabled) { 'The Graph API flow is enabled.' } elseif ($g.Ready) { 'Ready for the Graph API flow. "Enable Graph API flow" adds the Graph permissions and the setting override with Microsoft''s script.' } else { 'Not ready for the Graph API flow:' }
    Show-InfoBox "$head`n`n$(($g.Rows | Where-Object { $_.Status -ne 'INFO' -or $_.Check -like 'Setting*' } | ForEach-Object { "$($_.Status) $($_.Server) $($_.Check): $($_.Detail)" }) -join "`n")`n`nNothing was changed." 'Graph API flow' $(if ($bad) { 'Warning' } else { 'Information' })
}

function Invoke-GraphEnable {
    Assert-Exchange
    $g = Get-GraphFlowStatus
    Write-CheckRows -Rows $g.Rows -Title 'Graph API flow' | Out-Null
    if ($g.Enabled) { Show-InfoBox 'The Graph API flow is already enabled. Nothing to do.' 'Enable Graph API flow'; return }
    if (-not $g.Ready) { throw "Not ready for the Graph API flow: $(($g.Rows | Where-Object Status -eq 'FAIL' | ForEach-Object { "$($_.Server) $($_.Check): $($_.Detail)" }) -join ' | ')" }
    $blockers = @(Get-AllInOneBlockers)
    if ($blockers) { throw "Microsoft's script cannot run here: $($blockers -join ' ') Run it on an updated Exchange SE mailbox server with internet access: .\ConfigureExchangeHybridApplication.ps1 -FullyConfigureExchangeHybridApplication" }
    $msg = "Enable the Graph API flow for hybrid features?`n`nThe tool runs Microsoft's ConfigureExchangeHybridApplication.ps1 -FullyConfigureExchangeHybridApplication again in a new Exchange Management Shell window (signature-checked). It reuses the existing app; answer YES when it asks about Graph API permissions (MailboxSettings.Read, MailTips.ReadBasic.All, Calendars.Read, ProfilePhoto.Read.All with admin consent) and confirm the setting override RouteThroughMSGraph.`n`nSign in as a Global Administrator or Application Administrator. The EWS permission stays (archive and MailTips still need it). Up to 60 minutes until Exchange uses it; then ""Test free/busy setup""."
    if (Test-DryRun) { $msg += "`n`n(DRY RUN - nothing will be downloaded or run)" }
    if (-not (Confirm-Action $msg 'Enable Graph API flow')) { Write-Log 'Cancelled.' WARN; return }
    if (Test-DryRun) { Write-Log '[DRY RUN] (new Exchange Management Shell window) .\ConfigureExchangeHybridApplication.ps1 -FullyConfigureExchangeHybridApplication  (answer Yes to Graph API permissions)' CMD; return }
    Start-HybridAppScriptWindow -Arguments '-FullyConfigureExchangeHybridApplication' -Title 'Enable the Graph API flow' -Ems
    Write-Log 'Answer Yes to the Graph API permissions in the new window. Afterwards "Check Graph API readiness" shows the setting override.' OK
}

function Get-FreeBusyReport {
    $rows = New-Object System.Collections.Generic.List[object]
    $add = { param($Where, $Status, $Check, $Detail) $rows.Add([pscustomobject]@{ Server = $Where; Status = $Status; Check = $Check; Detail = $Detail }) }
    $hy = Get-HybridAppStatus -Full
    & $add 'on-premises' $(if ($hy.Verdict -eq 'Dedicated' -and -not $hy.Problems.Count) { 'OK' } elseif ($hy.Verdict -in 'NotHybrid', 'NoOAuth') { 'INFO' } else { 'FAIL' }) 'Hybrid app / OAuth' "$($hy.Summary)$(if ($hy.Test) { " Live test: $($hy.Test)" })"
    $iocs = @()
    try { $iocs = @(Get-IntraOrganizationConnector -ErrorAction Stop) } catch { & $add 'on-premises' 'WARN' 'IntraOrganizationConnector' "could not be read: $($_.Exception.Message)" }
    $cloudIoc = @($iocs | Where-Object { @($_.TargetAddressDomains | ForEach-Object { "$_" }) -match '\.mail\.onmicrosoft\.com$' })
    if (-not $cloudIoc) { & $add 'on-premises' 'FAIL' 'IntraOrganizationConnector' 'none for <tenant>.mail.onmicrosoft.com: on-premises users cannot look up cloud free/busy with OAuth. Run the Hybrid Configuration Wizard (OAuth).' }
    foreach ($c in $cloudIoc) {
        $ep = "$($c.DiscoveryEndpoint)"
        $reach = if ($ep) { Test-HttpsReachable -Url $ep } else { $false }
        & $add 'on-premises' $(if ("$($c.Enabled)" -eq 'True' -and $reach) { 'OK' } else { 'FAIL' }) "IOC $($c.Name)" "Enabled $($c.Enabled); domains $(@($c.TargetAddressDomains) -join ', '); discovery $ep $(if ($reach) { '(reachable)' } else { '(NOT reachable from this server)' })"
    }
    try {
        foreach ($o in @(Get-OrganizationRelationship -ErrorAction Stop | Where-Object { @($_.DomainNames | ForEach-Object { "$_" }) -match '\.mail\.onmicrosoft\.com$' })) {
            & $add 'on-premises' $(if ("$($o.Enabled)" -eq 'True' -and "$($o.FreeBusyAccessEnabled)" -eq 'True') { 'OK' } else { 'WARN' }) "Organization relationship $($o.Name)" "Enabled $($o.Enabled); free/busy $($o.FreeBusyAccessEnabled) ($($o.FreeBusyAccessLevel)); TargetSharingEpr $(if ("$($o.TargetSharingEpr)") { $o.TargetSharingEpr } else { '(not set)' })"
        }
    }
    catch { }
    $ews = @()
    foreach ($s in @(Get-SelectedServers)) { try { $ews += @(Get-WebServicesVirtualDirectory -Server $s -ADPropertiesOnly -ErrorAction Stop | ForEach-Object { "$($_.ExternalUrl)" } | Where-Object { $_ }) } catch { } }
    $ews = @($ews | Select-Object -Unique)
    if (-not $ews) { & $add 'on-premises' 'FAIL' 'EWS ExternalUrl' 'not set on the selected servers: Exchange Online cannot reach on-premises mailboxes for free/busy ("Fix URLs" with "fill empty external").' }
    foreach ($u in $ews) {
        $h = ([uri]$u).Host
        $pub = @(Resolve-PublicName -Name $h -Type A | Where-Object { $_.Type -eq 'A' })
        & $add 'on-premises' $(if ($pub) { 'OK' } else { 'FAIL' }) 'EWS ExternalUrl' "$u - $(if ($pub) { "public DNS $(@($pub | ForEach-Object { $_.IPAddress }) -join ', ')" } else { 'NOT in public DNS: Exchange Online cannot reach it' })"
    }
    if (Test-ExoConnected) {
        try {
            foreach ($c in @(Invoke-Exo 'Get' 'IntraOrganizationConnector')) {
                & $add 'Exchange Online' $(if ("$($c.Enabled)" -eq 'True') { 'OK' } else { 'FAIL' }) "IOC $($c.Name)" "Enabled $($c.Enabled); domains $(@($c.TargetAddressDomains) -join ', '); discovery $($c.DiscoveryEndpoint)"
            }
            $mb = @(Invoke-Exo 'Get' 'Mailbox' @{ ResultSize = 1; RecipientTypeDetails = 'UserMailbox' })[0]
            if ($mb -and $ews) {
                $r = Invoke-Exo 'Test' 'OAuthConnectivity' @{ Service = 'EWS'; TargetUri = $ews[0]; Mailbox = "$($mb.PrimarySmtpAddress)" }
                & $add 'Exchange Online' $(if ("$($r.ResultType)" -eq 'Success') { 'OK' } else { 'FAIL' }) 'OAuth to on-premises' "Test-OAuthConnectivity from Exchange Online to $($ews[0]) as $($mb.PrimarySmtpAddress): $($r.ResultType)"
            }
        }
        catch { & $add 'Exchange Online' 'WARN' 'Exchange Online side' "could not be checked: $($_.Exception.Message)" }
    }
    else { & $add 'Exchange Online' 'INFO' 'Exchange Online side' 'not checked: sign in first with "Check Exchange Online connectors" on tab 3, then run this again.' }
    , $rows.ToArray()
}

function Invoke-FreeBusyTest {
    Assert-Exchange
    Write-Log 'Free/busy configuration test (read-only)...'
    $rows = Get-FreeBusyReport
    $bad = @(Write-CheckRows -Rows $rows -Title 'Free/busy (hybrid)')
    Show-InfoBox "$(if ($bad) { ($bad | ForEach-Object { "$($_.Status) $($_.Server) $($_.Check): $($_.Detail)" }) -join "`n`n" } else { 'The hybrid free/busy configuration looks fine.' })`n`nThis checks the configuration and OAuth; it does not look up a calendar. All results are in the log. Nothing was changed." 'Free/busy test' $(if ($bad) { 'Warning' } else { 'Information' })
}

# ---------------------------------------------------------------------------------------------
# Tab 7: Exchange Online mailboxes without an on-premises remote mailbox (created in the cloud, not through hybrid)
# Microsoft's fix (KB 3197393, RESOLVER.ADR.RecipientNotFound): give the mailbox an on-premises object whose
# ExchangeGuid is the cloud mailbox's, and let directory sync link the AD user to the existing cloud user.
#   New AD user       : New-RemoteMailbox (same name, alias and UPN), then soft or hard match at the first sync.
#   Existing AD user  : Enable-RemoteMailbox on the user that is not synchronized yet, then soft or hard match.
#   Already synced    : the AD user is synchronized but was never mail-enabled - Enable-RemoteMailbox, no matching.
# Soft match = primary SMTP address; hard match = the cloud user's onPremisesImmutableId set to the AD user's
# source anchor (mS-DS-ConsistencyGuid, else objectGUID) before the first sync. Works with Entra Connect Sync
# (sync server read over remoting, Start-ADSyncSyncCycle) and Entra Cloud Sync (configuration read with Microsoft
# Graph, provisionOnDemand - which ignores the scoping filters, so the scope is checked first).
# One user at a time, read-only checks first; every change asks, follows Dry run and logs its rollback.
# ---------------------------------------------------------------------------------------------
$script:CloudRows = @()
$script:CloudLinked = @{}
$script:GraphReadScopes = @('User.Read.All', 'RoleManagement.Read.Directory', 'OnPremDirectorySynchronization.Read.All')
$script:CloudSyncTemplateId = '1a4721b3-e57f-4451-ae87-ef078703ec94'   # AD2AAD application template (Entra Cloud Sync)
$script:CloudKindLabel = @{ New = 'New AD user'; Existing = 'Existing AD user'; Synced = 'Synced, no on-prem object' }

function Import-GraphModule {
    if (Get-Command Invoke-MgGraphRequest -ErrorAction SilentlyContinue) { return }
    $psd = Find-ModuleManifest 'Microsoft.Graph.Authentication'
    if (-not $psd) {
        $manual = 'In Windows PowerShell run:  Install-Module Microsoft.Graph.Authentication -Scope CurrentUser'
        $msg = "Checking Entra ID (admin roles, matching blocks, Cloud Sync) and hard match need Microsoft's Microsoft.Graph.Authentication module, which is not installed for $env:USERNAME on $env:COMPUTERNAME.`n`n" +
        "Install it now from the PowerShell Gallery?`n  Install-Module Microsoft.Graph.Authentication -Scope CurrentUser`n`n" +
        'This only installs a module on this computer and changes nothing in Exchange or Entra ID, so it also runs with Dry run on.'
        if (-not (Confirm-Action $msg 'Install Microsoft.Graph.Authentication')) { throw "The Microsoft.Graph.Authentication module is not installed. $manual" }
        Install-GalleryModule -Name 'Microsoft.Graph.Authentication'
        $psd = Find-ModuleManifest 'Microsoft.Graph.Authentication'
        if (-not $psd) { throw 'Install-Module finished, but Microsoft.Graph.Authentication was not found in the module folders.' }
    }
    Import-Module $psd -ErrorAction Stop
    Write-Log "Loaded Microsoft.Graph.Authentication $((Get-Module Microsoft.Graph.Authentication).Version)." OK
}

# Signs in to Microsoft Graph (interactive) unless the current session already has every scope.
function Connect-GraphSession {
    param([string[]]$Scopes = $script:GraphReadScopes)
    if ($script:Unattended) { throw 'Microsoft Graph needs an interactive sign-in - not available in an unattended run.' }
    Import-GraphModule
    $ctx = Get-MgContext
    if ($ctx -and -not @($Scopes | Where-Object { @($ctx.Scopes) -notcontains $_ })) { return }
    Write-Log "Signing in to Microsoft Graph (scopes: $($Scopes -join ', '))..."
    Connect-MgGraph -Scopes $Scopes -NoWelcome -ErrorAction Stop
    $ctx = Get-MgContext
    $missing = @($Scopes | Where-Object { @($ctx.Scopes) -notcontains $_ })
    if ($missing) { throw "Signed in to Microsoft Graph as $($ctx.Account), but without consent for: $($missing -join ', '). An administrator must grant them." }
    Write-Log "Connected to Microsoft Graph as $($ctx.Account) (tenant $($ctx.TenantId))." OK
}

function Test-GraphConnected { [bool]((Get-Command Get-MgContext -ErrorAction SilentlyContinue) -and (Get-MgContext)) }

function Invoke-Graph {
    param([string]$Uri, [string]$Method = 'GET', $Body)
    $p = @{ Method = $Method; Uri = $Uri; OutputType = 'PSObject'; ErrorAction = 'Stop' }
    if ($null -ne $Body) { $p.Body = ($Body | ConvertTo-Json -Depth 8 -Compress); $p.ContentType = 'application/json' }
    Invoke-MgGraphRequest @p
}

# 0 = Entra Connect Sync, 1 = Entra Cloud Sync.
function Get-CloudEngine { if ($script:ui.CloudEngineCombo -and [int]$script:ui.CloudEngineCombo.SelectedIndex -eq 1) { 'Cloud' } else { 'Connect' } }
function Get-CloudEngineName { param([string]$Engine) if ($Engine -eq 'Cloud') { 'Cloud Sync' } else { 'Entra Connect' } }

# Read scopes for tab 7; Cloud Sync also needs its service principals, jobs and schema.
function Get-CloudGraphScopes {
    $s = @($script:GraphReadScopes)
    if ((Get-CloudEngine) -eq 'Cloud') { $s += 'Application.Read.All', 'Synchronization.Read.All' }
    $s
}

# OPATH filter value: a quote inside it is doubled.
function ConvertTo-OPathValue { param([string]$Value) $Value -replace "'", "''" }

# Entra ID facts for one cloud user: id, immutableId, sync state, directory roles (assigned and eligible).
function Get-EntraUserFacts {
    param([string]$UserPrincipalName)
    $u = Invoke-Graph "https://graph.microsoft.com/v1.0/users/$([uri]::EscapeDataString($UserPrincipalName))?`$select=id,userPrincipalName,onPremisesImmutableId,onPremisesSyncEnabled"
    $roles = New-Object System.Collections.Generic.List[string]
    $rolesKnown = $true
    foreach ($kind in 'roleAssignments', 'roleEligibilitySchedules') {
        try {
            $r = Invoke-Graph "https://graph.microsoft.com/v1.0/roleManagement/directory/$kind`?`$filter=principalId eq '$($u.id)'&`$expand=roleDefinition"
            foreach ($a in @($r.value)) { $roles.Add("$($a.roleDefinition.displayName)$(if ($kind -eq 'roleEligibilitySchedules') { ' (eligible)' })") }
        }
        catch { if ($kind -eq 'roleAssignments') { $rolesKnown = $false } }   # eligibility needs Entra ID P2 - not readable is fine
    }
    [pscustomobject]@{ Id = "$($u.id)"; ImmutableId = "$($u.onPremisesImmutableId)"; SyncEnabled = [bool]$u.onPremisesSyncEnabled; Roles = $roles.ToArray(); RolesKnown = $rolesKnown }
}

# Entra ID users that already carry this source anchor (Base64 has + and /, so it is URL-encoded).
function Find-EntraUsersByAnchor {
    param([string]$Anchor)
    @((Invoke-Graph "https://graph.microsoft.com/v1.0/users?`$filter=onPremisesImmutableId eq '$([uri]::EscapeDataString($Anchor))'&`$select=id,userPrincipalName").value)
}

function Get-EntraSyncFeatures {
    $r = Invoke-Graph 'https://graph.microsoft.com/v1.0/directory/onPremisesSynchronization'
    $f = @($r.value)[0].features
    [pscustomobject]@{ BlockSoftMatch = [bool]$f.blockSoftMatchEnabled; BlockHardMatch = [bool]$f.blockCloudObjectTakeoverThroughHardMatchEnabled }
}

# UPN suffixes AD accepts: the forest's domains plus the alternative suffixes.
function Get-OnPremUpnSuffixes {
    $s = New-Object System.Collections.Generic.List[string]
    try { foreach ($d in [System.DirectoryServices.ActiveDirectory.Forest]::GetCurrentForest().Domains) { $s.Add("$($d.Name)".ToLowerInvariant()) } } catch { }
    try { foreach ($x in @(Get-UserPrincipalNamesSuffix -ErrorAction Stop)) { $s.Add("$x".ToLowerInvariant()) } } catch { }
    @($s | Select-Object -Unique)
}

# --- Active Directory through ADSI (no RSAT module needed) ---
function ConvertTo-AdsiPath { param([string]$Dn) 'LDAP://' + ($Dn -replace '/', '\/') }
function Get-ParentDn { param([string]$Dn) @($Dn -split '(?<!\\),', 2)[1] }

# DN, objectGUID, mS-DS-ConsistencyGuid and direct group memberships of one AD object.
function Get-AdUserFacts {
    param([string]$Guid)
    $e = [adsi]"LDAP://<GUID=$Guid>"
    try { $dn = "$($e.Properties['distinguishedName'].Value)" } catch { throw "AD object $Guid not readable: $($_.Exception.Message)" }
    if (-not $dn) { throw "AD object $Guid not found." }
    $cg = ''
    $raw = $e.Properties['mS-DS-ConsistencyGuid'].Value
    if ($raw -is [byte[]] -and $raw.Length -eq 16) { $cg = (New-Object System.Guid (, $raw)).ToString() }
    [pscustomobject]@{ Dn = $dn; ObjectGuid = $Guid; ConsistencyGuid = $cg; MemberOf = @($e.Properties['memberOf'] | ForEach-Object { "$_" }) }
}

function Move-AdObjectToOu {
    param([string]$Dn, [string]$OuDn)
    $o = [adsi](ConvertTo-AdsiPath $Dn)
    $o.psbase.MoveTo([adsi](ConvertTo-AdsiPath $OuDn))
}

function Add-AdGroupMemberDn {
    param([string]$GroupDn, [string]$MemberDn)
    $g = [adsi](ConvertTo-AdsiPath $GroupDn)
    $g.Add((ConvertTo-AdsiPath $MemberDn))
}

# The source anchor sync will use: mS-DS-ConsistencyGuid when set, else objectGUID (Entra Connect configured with
# objectGUID as anchor always uses objectGUID). Base64 of the GUID bytes = the cloud user's onPremisesImmutableId.
function ConvertTo-SourceAnchor { param([guid]$Guid) [Convert]::ToBase64String($Guid.ToByteArray()) }
function Get-SourceAnchorFor {
    param($AdFacts, [hashtable]$Ctx)
    $objectGuidOnly = $Ctx.Engine -ne 'Cloud' -and $Ctx.Sync -and $Ctx.Sync.Anchor -eq 'objectGUID'
    if (-not $objectGuidOnly -and $AdFacts.ConsistencyGuid) { ConvertTo-SourceAnchor ([guid]$AdFacts.ConsistencyGuid) } else { ConvertTo-SourceAnchor ([guid]$AdFacts.ObjectGuid) }
}

# --- Entra Connect Sync ---
# Sync server: scheduler, staging mode, source anchor attribute and the AD containers in scope.
function Get-SyncServerInfo {
    param([string]$Server)
    Invoke-Command -ComputerName $Server -ErrorAction Stop -ScriptBlock {
        Import-Module ADSync -ErrorAction Stop
        $sch = Get-ADSyncScheduler
        $anchor = "$((@((Get-ADSyncGlobalSettings).Parameters) | Where-Object Name -eq 'Microsoft.SynchronizationOption.AnchorAttribute').Value)"
        $parts = foreach ($c in @(Get-ADSyncConnector | Where-Object { $_.ConnectorTypeName -eq 'AD' })) {
            foreach ($p in @($c.Partitions)) {
                [pscustomobject]@{ Name = "$($p.DN)"; Include = @($p.ConnectorPartitionScope.ContainerInclusionList | ForEach-Object { "$_" }); Exclude = @($p.ConnectorPartitionScope.ContainerExclusionList | ForEach-Object { "$_" }) }
            }
        }
        [pscustomobject]@{ Staging = [bool]$sch.StagingModeEnabled; CycleEnabled = [bool]$sch.SyncCycleEnabled; NextSyncUtc = $sch.NextSyncCycleStartTimeInUTC; Anchor = $anchor; Partitions = @($parts) }
    }
}

# Is the OU inside a synchronized container (and not excluded)? $null = no partition knows the OU's domain.
function Test-OuInSyncScope {
    param([string]$OuDn, [object[]]$Partitions)
    $dn = ",$OuDn".ToLowerInvariant()
    $under = { param($c) $c = ",$c".ToLowerInvariant(); $dn -eq $c -or $dn.EndsWith($c) }
    foreach ($p in @($Partitions)) {
        if (-not (& $under $p.Name)) { continue }
        if (@($p.Exclude | Where-Object { & $under $_ })) { return $false }
        $inc = @($p.Include)
        return ((-not $inc.Count) -or [bool]@($inc | Where-Object { & $under $_ }))
    }
    $null
}

# --- Entra Cloud Sync (Microsoft Graph synchronization API) ---
# Every AD-to-Entra provisioning job: state, quarantine, the rule used for provisionOnDemand and the scope
# (containerFilter / groupFilter are only in the beta schema). Read-only.
function Get-CloudSyncInfo {
    $sps = @((Invoke-Graph "https://graph.microsoft.com/v1.0/servicePrincipals?`$filter=applicationTemplateId eq '$($script:CloudSyncTemplateId)'&`$select=id,displayName").value)
    if (-not $sps.Count) { throw 'No Entra Cloud Sync configuration found in the tenant (no service principal from the AD2AAD template).' }
    @(foreach ($sp in $sps) {
        $jobs = @((Invoke-Graph "https://graph.microsoft.com/v1.0/servicePrincipals/$($sp.id)/synchronization/jobs").value | Where-Object { "$($_.templateId)" -eq 'AD2AADProvisioning' -or "$($_.id)" -like 'AD2AADProvisioning.*' })
        foreach ($j in $jobs) {
            $schema = Invoke-Graph "https://graph.microsoft.com/beta/servicePrincipals/$($sp.id)/synchronization/jobs/$($j.id)/schema"
            $rule = @(@($schema.synchronizationRules) | Where-Object { @($_.objectMappings | Where-Object { "$($_.sourceObjectName)" -eq 'user' }).Count })[0]
            [pscustomobject]@{ SpId = "$($sp.id)"; Name = "$($sp.displayName)"; JobId = "$($j.id)"; State = "$($j.schedule.state)"; Status = "$($j.status.code)"
                Quarantined = [bool]$j.status.quarantine; RuleId = "$($rule.id)"
                Containers = @($rule.containerFilter.includedContainers | Where-Object { $_ } | ForEach-Object { "$_" })
                Groups = @($rule.groupFilter.includedGroups | Where-Object { $_ } | ForEach-Object { "$_" }) }
        }
    })
}

# The Cloud Sync configuration for an AD object: the one named after its domain, or the only one.
function Select-CloudSyncConfig {
    param([string]$Dn, [object[]]$Configs)
    $domain = (@([regex]::Matches($Dn, '(?i)(?:^|,)DC=([^,]+)') | ForEach-Object { $_.Groups[1].Value }) -join '.').ToLowerInvariant()
    $hit = @($Configs | Where-Object { "$($_.Name)".ToLowerInvariant() -eq $domain })
    if ($hit.Count) { return $hit[0] }
    if (@($Configs).Count -eq 1) { return @($Configs)[0] }
    $null
}

# Would an object in this container (with these direct group memberships) be synchronized?
# InScope: $true / $false / $null (unknown). Group: the Cloud Sync scoping group to add it to, if that fixes it.
function Test-ObjectInSyncScope {
    param([string]$ContainerDn, [string[]]$MemberOf = @(), [hashtable]$Ctx)
    $result = { param($in, $reason, $group = '', $cfg = $null) [pscustomobject]@{ InScope = $in; Reason = $reason; Group = $group; Config = $cfg } }
    if ($Ctx.Engine -eq 'Cloud') {
        $cfg = Select-CloudSyncConfig -Dn $ContainerDn -Configs $Ctx.CloudSync
        if (-not $cfg) { return (& $result $null "No Cloud Sync configuration found for the domain of $ContainerDn.") }
        $dn = ",$ContainerDn".ToLowerInvariant()
        $under = @($cfg.Containers | Where-Object { $c = ",$_".ToLowerInvariant(); $dn -eq $c -or $dn.EndsWith($c) })
        if (@($cfg.Containers).Count -and -not $under.Count) { return (& $result $false "Cloud Sync configuration '$($cfg.Name)' only synchronizes the OUs $($cfg.Containers -join '; ')." '' $cfg) }
        if (@($cfg.Groups).Count) {
            $mo = @($MemberOf | ForEach-Object { "$_".ToLowerInvariant() })
            if (-not @($cfg.Groups | Where-Object { $mo -contains "$_".ToLowerInvariant() }).Count) {
                return (& $result $false "Cloud Sync configuration '$($cfg.Name)' only synchronizes direct members of $($cfg.Groups -join '; ')." @($cfg.Groups)[0] $cfg)
            }
        }
        return (& $result $true '' '' $cfg)
    }
    if (-not $Ctx.Sync) { return (& $result $null 'Sync scope not checked (no Entra Connect Sync server entered).') }
    $in = Test-OuInSyncScope -OuDn $ContainerDn -Partitions $Ctx.Sync.Partitions
    if ($in -eq $true) { return (& $result $true '') }
    if ($in -eq $false) { return (& $result $false "$ContainerDn is not included (or is excluded) in the Entra Connect sync scope.") }
    & $result $null "No Entra Connect partition covers $ContainerDn - check the sync scope."
}

# What has to happen so the object is synchronized: nothing, add it to the Cloud Sync scoping group, or move it.
# New users: an OU outside the scope is refused. Existing users outside the scope may be moved to -TargetOu.
function Get-CloudScopeStep {
    param([string]$ContainerDn, [string[]]$MemberOf = @(), [string]$TargetOu, [hashtable]$Ctx, [switch]$Existing)
    $engine = Get-CloudEngineName $Ctx.Engine
    $s = Test-ObjectInSyncScope -ContainerDn $ContainerDn -MemberOf $MemberOf -Ctx $Ctx
    if ($s.InScope -eq $true) { return $null }
    if ($null -eq $s.InScope) { Write-Log $s.Reason WARN; return $null }
    if ($s.Group) { return [pscustomobject]@{ Kind = 'Group'; Target = $s.Group; Reason = $s.Reason } }
    if ($Existing -and $TargetOu) {
        $t = Test-ObjectInSyncScope -ContainerDn $TargetOu -MemberOf $MemberOf -Ctx $Ctx
        if ($t.InScope -eq $false) { throw "OU $TargetOu is not in the $engine sync scope either. $($t.Reason)" }
        if ($t.Group) { return [pscustomobject]@{ Kind = 'Group'; Target = $t.Group; Reason = $t.Reason } }
        return [pscustomobject]@{ Kind = 'Move'; Target = $TargetOu; Reason = $s.Reason }
    }
    if ($Existing) { Write-Log "The AD user is outside the $engine sync scope ($($s.Reason)). After the link, move it into a synchronized OU - the next sync then matches it." WARN; return $null }
    throw "OU $ContainerDn is not in the $engine sync scope - the user would never reach Entra ID. Pick an OU that is synchronized. $($s.Reason)"
}

function Invoke-CloudScopeStep {
    param($Step, [string]$Dn)
    if (-not $Step) { return $Dn }
    if ($Step.Kind -eq 'Group') {
        Invoke-Step "Add '$Dn' to the Cloud Sync scoping group '$($Step.Target)' (ADSI)" { Add-AdGroupMemberDn -GroupDn $Step.Target -MemberDn $Dn }
        if (-not (Test-DryRun)) { Write-Log "Rollback (before the next sync): Remove-ADGroupMember -Identity '$($Step.Target)' -Members '$Dn' -Confirm:`$false" CMD }
        return $Dn
    }
    $rdn = @($Dn -split '(?<!\\),', 2)[0]
    $old = Get-ParentDn $Dn
    Invoke-Step "Move '$Dn' to '$($Step.Target)' (ADSI)" { Move-AdObjectToOu -Dn $Dn -OuDn $Step.Target }
    $newDn = "$rdn,$($Step.Target)"
    if (-not (Test-DryRun)) { Write-Log "Rollback (before the next sync): Move-ADObject -Identity '$newDn' -TargetPath '$old'" CMD }
    $newDn
}

# --- Plans (read-only) ---
# The proxy addresses the on-premises object gets: every cloud SMTP/X500/SIP address except *.onmicrosoft.com
# (Exchange Online adds its own) - plus the remote routing address and the cloud mailbox's LegacyExchangeDN as X500.
function Get-CloudLinkAddresses {
    param($Mailbox, [string]$RemoteRouting)
    $list = New-Object System.Collections.Generic.List[string]
    $primary = "$($Mailbox.PrimarySmtpAddress)"
    $list.Add("SMTP:$primary")
    foreach ($a in @($Mailbox.EmailAddresses)) {
        $s = "$a"
        if ($s -notmatch '^(smtp|x500|sip):') { continue }
        if ($s -match '^smtp:' -and $s -match '@[^@]+\.onmicrosoft\.com$') { continue }
        if ($s -match '^smtp:(.+)$' -and $Matches[1] -eq $primary) { continue }
        $list.Add(($s -creplace '^SMTP:', 'smtp:'))
    }
    if ($RemoteRouting) { $list.Add("smtp:$RemoteRouting") }
    if ("$($Mailbox.LegacyExchangeDN)") { $list.Add("X500:$($Mailbox.LegacyExchangeDN)") }
    $seen = @{}
    @($list | Where-Object { $k = "$_".ToLowerInvariant(); if ($seen[$k]) { $false } else { $seen[$k] = $true; $true } })
}

# On-premises users that are this mailbox's person: same UPN, or the primary address as their mail attribute.
function Find-OnPremUsersFor {
    param([string]$Upn, [string]$Primary)
    $seen = [ordered]@{}
    foreach ($f in "UserPrincipalName -eq '$(ConvertTo-OPathValue $Upn)'", "WindowsEmailAddress -eq '$(ConvertTo-OPathValue $Primary)'") {
        foreach ($u in @(Get-User -Filter $f -ResultSize 5 -ErrorAction SilentlyContinue)) { $k = "$($u.Guid)"; if (-not $seen.Contains($k)) { $seen[$k] = $u } }
    }
    @($seen.Values)
}

# Why an on-premises object can't be used: $null = a plain AD user (User / DisabledUser) that can be mail-enabled.
function Get-OnPremUserProblem {
    param($OnPrem)
    $t = "$($OnPrem.RecipientTypeDetails)"
    switch -Regex ($t) {
        '^(User|DisabledUser)$' { return $null }
        '^Remote' { return "On-premises user '$($OnPrem.Name)' is already a $t, but the cloud mailbox isn't linked to it - check its sync scope, the sync errors and its ExchangeGuid." }
        '^MailUser$' { return "On-premises user '$($OnPrem.Name)' is a mail user. Enable-RemoteMailbox needs a user without Exchange attributes: run Disable-MailUser first (it removes its email addresses), then Find again." }
        'Mailbox$' { return "On-premises user '$($OnPrem.Name)' also has an on-premises $t - the mailbox exists in both places. Follow Microsoft's article 'How to recover when a mailbox exists in both Exchange Online and on-premises'; not handled here." }
        default { return "On-premises object '$($OnPrem.Name)' ($t) already uses this UPN or address." }
    }
}

# Shared part of every plan: routing address, addresses, accepted domain, conflicts, mailbox type.
function Get-CloudLinkBasics {
    param($Mailbox, [hashtable]$Ctx, [string]$OwnGuid, $Block)
    $primary = "$($Mailbox.PrimarySmtpAddress)"; $alias = "$($Mailbox.Alias)"
    $pDomain = ($primary -split '@')[-1].ToLowerInvariant()
    if ($Ctx.Accepted -notcontains $pDomain) { $Block.Add("The primary address domain $pDomain is not an accepted domain on-premises.") }
    $existing = @($Mailbox.EmailAddresses | Where-Object { "$_" -match '^smtp:.+@.+\.mail\.onmicrosoft\.com$' } | ForEach-Object { "$_" -replace '^smtp:', '' })
    $routing = if ($existing) { $existing[0] } elseif ($Ctx.RoutingDomain) { "$alias@$($Ctx.RoutingDomain)" } else { '' }
    if (-not $routing) { $Block.Add('No remote routing domain (*.mail.onmicrosoft.com) is an accepted domain on-premises - has the Hybrid Configuration Wizard run?') }
    $addresses = @(Get-CloudLinkAddresses -Mailbox $Mailbox -RemoteRouting $routing)
    foreach ($a in @($addresses | Where-Object { $_ -match '^smtp:' } | ForEach-Object { ($_ -split ':', 2)[1] })) {
        foreach ($r in @(Get-Recipient -Filter "EmailAddresses -eq 'smtp:$(ConvertTo-OPathValue $a)'" -ResultSize 5 -ErrorAction SilentlyContinue)) {
            if ($OwnGuid -and "$($r.Guid)" -eq $OwnGuid) { continue }
            $Block.Add("On-premises $($r.RecipientTypeDetails) '$($r.Name)' already has $a$(if ("$($r.RecipientTypeDetails)" -match 'Contact') { ' - often a contact made for mail routing: remove it (or its address) first' }).")
        }
    }
    if ("$($Mailbox.RecipientTypeDetails)" -notin 'UserMailbox', 'SharedMailbox', 'RoomMailbox', 'EquipmentMailbox') { $Block.Add("Mailbox type $($Mailbox.RecipientTypeDetails) is not supported here.") }
    $arch = "$($Mailbox.ArchiveGuid)"
    @{ Routing = $routing; Addresses = $addresses
        ArchiveGuid = $(if ("$($Mailbox.ArchiveStatus)" -eq 'Active' -and $arch -and $arch -ne [guid]::Empty.ToString()) { $arch } else { '' }) }
}

function New-CloudPlanObject {
    param($Mailbox, [hashtable]$Basics, [string]$Kind, [string]$Method, [string]$Status, [hashtable]$Extra, $Block, $SoftBlock, $HardBlock, $Warn)
    $alias = "$($Mailbox.Alias)"
    $o = [ordered]@{ Name = "$($Mailbox.Name)"; DisplayName = "$($Mailbox.DisplayName)"; Alias = $alias; Sam = $(if ($alias.Length -gt 20) { $alias.Substring(0, 20) } else { $alias })
        UserPrincipalName = "$($Mailbox.UserPrincipalName)"; PrimarySmtpAddress = "$($Mailbox.PrimarySmtpAddress)"
        Type = "$($Mailbox.RecipientTypeDetails)"; ExchangeGuid = "$($Mailbox.ExchangeGuid)"; ArchiveGuid = $Basics.ArchiveGuid
        RemoteRouting = $Basics.Routing; Addresses = $Basics.Addresses; Kind = $Kind; OnPremises = $script:CloudKindLabel[$Kind]; Method = $Method; Status = $Status
        Entra = $null; OnPremDn = ''; OnPremGuid = ''; OnPremUser = $null; AdFacts = $null; Anchor = ''
        Blockers = $Block.ToArray(); SoftBlockers = $SoftBlock.ToArray(); HardBlockers = $HardBlock.ToArray(); Warnings = $Warn.ToArray()
        Notes = (@($Block) + @($SoftBlock | ForEach-Object { "Soft: $_" }) + @($HardBlock | ForEach-Object { "Hard: $_" }) + @($Warn)) -join ' | ' }
    foreach ($k in @($Extra.Keys)) { $o[$k] = $Extra[$k] }
    [pscustomobject]$o
}

# Plan for a cloud-only mailbox (IsDirSynced = False): a new AD user, or an existing AD user that isn't synced.
function Get-CloudLinkPlan {
    param($Mailbox, [hashtable]$Ctx)
    $block = New-Object System.Collections.Generic.List[string]
    $softBlock = New-Object System.Collections.Generic.List[string]
    $hardBlock = New-Object System.Collections.Generic.List[string]
    $warn = New-Object System.Collections.Generic.List[string]
    $upn = "$($Mailbox.UserPrincipalName)"; $primary = "$($Mailbox.PrimarySmtpAddress)"; $alias = "$($Mailbox.Alias)"
    $kind = 'New'; $onp = $null; $ad = $null; $anchor = ''
    $cands = @(Find-OnPremUsersFor -Upn $upn -Primary $primary)
    if ($cands.Count -gt 1) { $block.Add("Several on-premises users match this mailbox ($(($cands | ForEach-Object { "'$($_.Name)' $($_.UserPrincipalName)" }) -join ', ')) - clean that up first.") }
    elseif ($cands.Count -eq 1) {
        $onp = $cands[0]
        $problem = Get-OnPremUserProblem $onp
        if ($problem) { $block.Add($problem) } else { $kind = 'Existing' }
    }
    if ($kind -eq 'Existing') {
        try { $ad = Get-AdUserFacts -Guid "$($onp.Guid)" }
        catch { $warn.Add("AD user not read ($($_.Exception.Message)): source anchor and sync scope unknown."); $hardBlock.Add('Source anchor of the AD user unknown.') }
        if ("$($onp.UserPrincipalName)" -and "$($onp.UserPrincipalName)" -ne $upn) { $warn.Add("The AD user's UPN is $($onp.UserPrincipalName): after the match the user signs in with that name (soft match uses the primary SMTP address).") }
        if ($ad) {
            $anchor = Get-SourceAnchorFor -AdFacts $ad -Ctx $Ctx
            $s = Test-ObjectInSyncScope -ContainerDn (Get-ParentDn $ad.Dn) -MemberOf $ad.MemberOf -Ctx $Ctx
            if ($s.InScope -eq $true) { $warn.Add('The AD user is already in the sync scope but not in Entra ID - probably a sync error (check the export errors); the next sync after the link tries again.') }
            elseif ($s.InScope -eq $false) { $warn.Add("The AD user is outside the sync scope ($($s.Reason))$(if ($s.Group) { ' - the link adds it to the scoping group' } else { ' - enter a synchronized OU to move it there, or move it yourself after the link' }).") }
        }
    }
    else {
        $uDomain = ($upn -split '@')[-1].ToLowerInvariant()
        if (@($Ctx.UpnSuffixes).Count -and $Ctx.UpnSuffixes -notcontains $uDomain) { $block.Add("The UPN suffix $uDomain is not a UPN suffix of the AD forest (add it in Active Directory Domains and Trusts).") }
        $sam = if ($alias.Length -gt 20) { $alias.Substring(0, 20) } else { $alias }
        if (-not $cands.Count) { foreach ($u in @(Get-User -Filter "SamAccountName -eq '$(ConvertTo-OPathValue $sam)'" -ResultSize 5 -ErrorAction SilentlyContinue)) { $block.Add("The logon name $sam is used by on-premises user '$($u.Name)'.") } }
    }
    $basics = Get-CloudLinkBasics -Mailbox $Mailbox -Ctx $Ctx -OwnGuid $(if ($onp) { "$($onp.Guid)" } else { '' }) -Block $block
    if ($Ctx.Features) {
        if ($Ctx.Features.BlockSoftMatch) { $softBlock.Add('The tenant blocks soft match (BlockSoftMatchEnabled).') }
        if ($Ctx.Features.BlockHardMatch) { $hardBlock.Add('The tenant blocks hard match takeover (BlockCloudObjectTakeoverThroughHardMatchEnabled).') }
    }
    else { $warn.Add('Entra ID not checked (sign in to Microsoft Graph): tenant matching blocks and admin roles unknown.') }
    $entra = $null
    if ($Ctx.Graph) {
        try { $entra = Get-EntraUserFacts -UserPrincipalName $upn } catch { $warn.Add("Entra ID user not read: $($_.Exception.Message)") }
        if ($entra) {
            if ($entra.SyncEnabled) { $block.Add('Entra ID says this user is already synchronized from AD.') }
            if ($entra.Roles.Count) { $r = "Has directory role(s): $($entra.Roles -join ', ') - Entra ID refuses to match admin accounts; remove the role(s) for the match and add them back afterwards."; $softBlock.Add($r); $hardBlock.Add($r) }
            elseif (-not $entra.RolesKnown) { $warn.Add('Directory roles not readable - Entra ID refuses to match accounts with admin roles.') }
            if ($entra.ImmutableId) { $softBlock.Add("Already has onPremisesImmutableId $($entra.ImmutableId) from an earlier sync - soft match would fail (InvalidSoftMatch); use hard match."); $warn.Add('Hard match replaces the old onPremisesImmutableId.') }
        }
        if ($anchor -and $entra) {
            try {
                foreach ($d in @(Find-EntraUsersByAnchor $anchor)) { if ("$($d.id)" -ne $entra.Id) { $block.Add("The AD user is already synchronized to Entra ID as a SECOND user $($d.userPrincipalName). Not handled here: decide which account keeps the mailbox, then remove the other one.") } }
            }
            catch { $warn.Add("Entra ID not searched for the AD user's anchor: $($_.Exception.Message)") }
        }
    }
    if ($Ctx.Engine -ne 'Cloud' -and $Ctx.Sync) {
        if ($Ctx.Sync.Anchor -and $Ctx.Sync.Anchor -notin 'mS-DS-ConsistencyGuid', 'objectGUID') { $hardBlock.Add("The sync server uses $($Ctx.Sync.Anchor) as source anchor - the tool only computes objectGUID / mS-DS-ConsistencyGuid anchors.") }
    }
    elseif ($Ctx.SyncError) { $warn.Add("Sync configuration not read: $($Ctx.SyncError)") }
    $method = if ($block.Count) { '' } elseif (-not $softBlock.Count) { 'Soft' } elseif (-not $hardBlock.Count) { 'Hard' } else { '' }
    $status = if ($block.Count) { 'Blocked' } elseif (-not $method) { 'Blocked (matching)' } else { "Ready ($($method.ToLowerInvariant()) match)" }
    New-CloudPlanObject -Mailbox $Mailbox -Basics $basics -Kind $kind -Method $method -Status $status -Block $block -SoftBlock $softBlock -HardBlock $hardBlock -Warn $warn `
        -Extra @{ Entra = $entra; OnPremUser = $onp; AdFacts = $ad; Anchor = $anchor; OnPremDn = $(if ($onp) { "$($onp.DistinguishedName)" } else { '' }); OnPremGuid = $(if ($onp) { "$($onp.Guid)" } else { '' }) }
}

# Plan for a mailbox whose user is already synchronized from AD, but the AD user was never mail-enabled
# (licensed in the cloud): Enable-RemoteMailbox + ExchangeGuid, no matching.
function Get-SyncedLinkPlan {
    param($Mailbox, [hashtable]$Ctx)
    $block = New-Object System.Collections.Generic.List[string]
    $none = New-Object System.Collections.Generic.List[string]
    $warn = New-Object System.Collections.Generic.List[string]
    $upn = "$($Mailbox.UserPrincipalName)"
    $onp = @(Get-User -Filter "UserPrincipalName -eq '$(ConvertTo-OPathValue $upn)'" -ResultSize 2 -ErrorAction SilentlyContinue)
    if (-not $onp.Count) { $block.Add("No on-premises user has the UPN $upn (alternate login ID?) - not handled here.") }
    elseif ($onp.Count -gt 1) { $block.Add("Several on-premises users have the UPN $upn.") }
    else { $problem = Get-OnPremUserProblem $onp[0]; if ($problem) { $block.Add($problem) } }
    $own = if ($onp.Count -eq 1) { $onp[0] } else { $null }
    $basics = Get-CloudLinkBasics -Mailbox $Mailbox -Ctx $Ctx -OwnGuid $(if ($own) { "$($own.Guid)" } else { '' }) -Block $block
    $status = if ($block.Count) { 'Blocked' } else { 'Ready (already synced)' }
    New-CloudPlanObject -Mailbox $Mailbox -Basics $basics -Kind 'Synced' -Method 'None' -Status $status -Block $block -SoftBlock $none -HardBlock $none -Warn $warn `
        -Extra @{ OnPremUser = $own; OnPremDn = $(if ($own) { "$($own.DistinguishedName)" } else { '' }); OnPremGuid = $(if ($own) { "$($own.Guid)" } else { '' }) }
}

function Get-CloudLinkContext {
    param([switch]$WithGraph)
    $engine = Get-CloudEngine
    $accepted = @(Get-AcceptedDomain -ErrorAction Stop | ForEach-Object { "$($_.DomainName)".ToLowerInvariant() })
    $ctx = @{ Engine = $engine; Accepted = $accepted; RoutingDomain = @($accepted | Where-Object { $_ -like '*.mail.onmicrosoft.com' })[0]; UpnSuffixes = @(Get-OnPremUpnSuffixes)
        Graph = $false; Features = $null; Sync = $null; CloudSync = $null; SyncError = '' }
    if ($WithGraph -or $engine -eq 'Cloud') {
        Connect-GraphSession -Scopes @(Get-CloudGraphScopes)
        $ctx.Graph = $true
        try { $ctx.Features = Get-EntraSyncFeatures } catch { Write-Log "Tenant sync features not read: $($_.Exception.Message)" WARN }
    }
    if ($engine -eq 'Cloud') {
        try {
            $ctx.CloudSync = @(Get-CloudSyncInfo)
            foreach ($c in $ctx.CloudSync) {
                $scope = if ($c.Containers.Count) { "OUs $($c.Containers -join '; ')" } elseif ($c.Groups.Count) { "direct members of $($c.Groups -join '; ')" } else { 'all users' }
                $bad = $c.Quarantined -or ($c.State -and $c.State -ne 'Active')
                Write-Log ("Cloud Sync configuration '{0}': job {1} ({2}){3}, scope: {4}." -f $c.Name, $c.State, $c.Status, $(if ($c.Quarantined) { ', QUARANTINED' }), $scope) $(if ($bad) { 'WARN' } else { 'INFO' })
            }
        }
        catch { $ctx.SyncError = $_.Exception.Message; Write-Log "Cloud Sync configuration not read: $($ctx.SyncError)" WARN }
        return $ctx
    }
    $srv = "$($script:ui.SyncServerBox.Text)".Trim()
    if ($srv) {
        try {
            $ctx.Sync = Get-SyncServerInfo -Server $srv
            $lvl = if ($ctx.Sync.Staging -or -not $ctx.Sync.CycleEnabled) { 'WARN' } else { 'INFO' }
            Write-Log ("Entra Connect on {0}: source anchor {1}, sync cycle {2}{3}, next sync {4} UTC." -f $srv, $ctx.Sync.Anchor, $(if ($ctx.Sync.CycleEnabled) { 'enabled' } else { 'DISABLED' }), $(if ($ctx.Sync.Staging) { ', STAGING MODE (exports nothing)' }), $ctx.Sync.NextSyncUtc) $lvl
        }
        catch { $ctx.SyncError = $_.Exception.Message; Write-Log "Sync server $srv not read: $($ctx.SyncError)" WARN }
    }
    $ctx
}

function Update-CloudGrid {
    $script:ui.CloudGrid.ItemsSource = (ConvertTo-DataTable @($script:CloudRows) @('Status', 'OnPremises', 'Name', 'UserPrincipalName', 'PrimarySmtpAddress', 'Type', 'Notes')).DefaultView
}

function Set-CloudRow { param($Row) $script:CloudRows = @($script:CloudRows | ForEach-Object { if ($_.PrimarySmtpAddress -eq $Row.PrimarySmtpAddress) { $Row } else { $_ } }); Update-CloudGrid }

# Tab 7 "Find mailboxes": cloud-only mailboxes, and synced mailboxes without an on-premises remote mailbox (read-only).
function Find-CloudOnlyMailboxes {
    Assert-Exchange
    Connect-ExoSession
    $ctx = Get-CloudLinkContext -WithGraph:([bool]$script:ui.CloudGraphCheck.IsChecked)
    Write-Log 'Reading Exchange Online mailboxes that are not synchronized from AD (IsDirSynced = False)...'
    $mbx = @(Invoke-Exo Get Mailbox @{ ResultSize = 'Unlimited'; Filter = 'IsDirSynced -eq $false' } | Where-Object { "$($_.RecipientTypeDetails)" -ne 'DiscoveryMailbox' })
    $rows = @(foreach ($m in $mbx) { Get-CloudLinkPlan -Mailbox $m -Ctx $ctx })
    Write-Log 'Reading synchronized Exchange Online mailboxes and the on-premises remote mailboxes, to find synced users that were never mail-enabled on-premises...'
    $known = @{}
    foreach ($r in @(Get-RemoteMailbox -ResultSize Unlimited -ErrorAction Stop)) { $known["$($r.UserPrincipalName)".ToLowerInvariant()] = 1; $known["$($r.ExchangeGuid)"] = 1 }
    $synced = @(Invoke-Exo Get Mailbox @{ ResultSize = 'Unlimited'; Filter = 'IsDirSynced -eq $true' } | Where-Object {
            "$($_.RecipientTypeDetails)" -ne 'DiscoveryMailbox' -and -not $known.ContainsKey("$($_.UserPrincipalName)".ToLowerInvariant()) -and -not $known.ContainsKey("$($_.ExchangeGuid)") })
    $rows += @(foreach ($m in $synced) { Get-SyncedLinkPlan -Mailbox $m -Ctx $ctx })
    $script:CloudRows = $rows
    Update-CloudGrid
    $ready = @($rows | Where-Object { $_.Status -like 'Ready*' }).Count
    Write-Log ("Mailboxes without an on-premises object: {0} (new AD user {1}, existing AD user {2}, already synced {3}); ready to link: {4}, blocked: {5}." -f $rows.Count,
        @($rows | Where-Object Kind -eq 'New').Count, @($rows | Where-Object Kind -eq 'Existing').Count, @($rows | Where-Object Kind -eq 'Synced').Count, $ready, ($rows.Count - $ready)) $(if ($rows.Count -eq $ready) { 'OK' } else { 'WARN' })
    foreach ($r in $rows) { Write-Log "  $($r.Status) [$($r.OnPremises)]: $($r.UserPrincipalName) [$($r.Type)]$(if ($r.Notes) { ' - ' + $r.Notes })" }
}

function Get-SelectedCloudRows {
    $keys = @($script:ui.CloudGrid.SelectedItems | ForEach-Object { "$($_['PrimarySmtpAddress'])" })
    @($script:CloudRows | Where-Object { $keys -contains $_.PrimarySmtpAddress })
}

# Profile attributes to copy from the cloud user. With -OnPrem only those that are empty in AD (AD wins after the match).
function Get-CloudProfileAttributes {
    param([string]$Upn, $OnPrem)
    $u = @(Invoke-Exo Get User @{ Identity = $Upn })[0]
    $attrs = [ordered]@{}
    foreach ($k in 'FirstName', 'LastName', 'Initials', 'Title', 'Department', 'Company', 'Office', 'Phone', 'MobilePhone', 'Fax', 'StreetAddress', 'City', 'StateOrProvince', 'PostalCode', 'CountryOrRegion') {
        if (-not ($u -and "$($u.$k)".Trim())) { continue }
        if ($OnPrem -and "$($OnPrem.$k)".Trim()) { continue }
        $attrs[$k] = "$($u.$k)".Trim()
    }
    $attrs
}

function Set-CloudLinkProfile {
    param($Attrs, [string]$Id, [string]$Dc, [string[]]$Skip = @())
    $up = @{ Identity = $Id }
    foreach ($k in $Attrs.Keys) { if ($k -notin $Skip) { $up[$k] = $Attrs[$k] } }
    if ($up.Count -lt 2) { return }
    if ($Dc) { $up.DomainController = $Dc }
    $shown = ($up.Keys | Where-Object { $_ -notin 'Identity', 'DomainController' } | ForEach-Object { "-$_ '$($up[$_])'" }) -join ' '
    try { Invoke-Step "Set-User -Identity '$Id' $shown" { Set-User @up -ErrorAction Stop } }
    catch { Write-Log "Profile attributes not copied: $($_.Exception.Message) - set them in AD before the sync, or the cloud values are cleared." WARN }
}

# Set-RemoteMailbox: the cloud mailbox's ExchangeGuid (and ArchiveGuid) and every address, policy off.
function Set-CloudLinkMailbox {
    param($Plan, [string]$Id, [string]$Dc, [string]$Undo)
    $sp = @{ Identity = $Id; ExchangeGuid = [guid]$Plan.ExchangeGuid; EmailAddressPolicyEnabled = $false; EmailAddresses = $Plan.Addresses }
    if ($Plan.ArchiveGuid) { $sp.ArchiveGuid = [guid]$Plan.ArchiveGuid }
    if ($Dc) { $sp.DomainController = $Dc }
    try {
        Invoke-Step "Set-RemoteMailbox -Identity '$Id' -ExchangeGuid $($Plan.ExchangeGuid)$(if ($Plan.ArchiveGuid) { " -ArchiveGuid $($Plan.ArchiveGuid)" }) -EmailAddressPolicyEnabled `$false -EmailAddresses $($Plan.Addresses -join ',')" { Set-RemoteMailbox @sp -ErrorAction Stop }
    }
    catch { throw "The on-premises object was mail-enabled, but setting ExchangeGuid failed: $($_.Exception.Message). Fix this BEFORE the next directory sync, or undo it ($Undo), otherwise Exchange Online may see a second mailbox request." }
}

function Invoke-CloudHardMatchStep {
    param($Plan, [string]$Anchor, $GraphFacts)
    $old = "$($GraphFacts.ImmutableId)"
    Invoke-Step "Graph: PATCH /users/$($GraphFacts.Id) onPremisesImmutableId = $Anchor" {
        [void](Invoke-Graph -Method PATCH -Uri "https://graph.microsoft.com/v1.0/users/$($GraphFacts.Id)" -Body @{ onPremisesImmutableId = $Anchor })
        $back = Get-EntraUserFacts -UserPrincipalName $Plan.UserPrincipalName
        if ($back.ImmutableId -ne $Anchor) { throw "onPremisesImmutableId reads back as '$($back.ImmutableId)', expected $Anchor." }
    }
    if (-not (Test-DryRun)) { Write-Log "Rollback (before the sync): Graph PATCH /users/$($GraphFacts.Id) onPremisesImmutableId = $(if ($old) { "'$old'" } else { 'null' })" CMD }
}

function Get-CloudTypeSwitch { param([string]$Type) switch ($Type) { 'SharedMailbox' { 'Shared' } 'RoomMailbox' { 'Room' } 'EquipmentMailbox' { 'Equipment' } default { '' } } }

function Get-CloudMatchText {
    param($Plan, [string]$Want, [string]$AnchorText)
    if ($Want -eq 'Hard') { return "`nEntra ID (Graph):`n- onPremisesImmutableId of the cloud user = $AnchorText, so the first sync hard-matches it.`n" }
    "`nThe first sync soft-matches the AD user to the cloud user by the primary SMTP address $($Plan.PrimarySmtpAddress).`n"
}

function Get-CloudScopeText {
    param($Step)
    if (-not $Step) { return '' }
    if ($Step.Kind -eq 'Group') { return "- Add the AD user to the Cloud Sync scoping group $($Step.Target) (last step - that brings it into scope)`n" }
    "- Move the AD user to $($Step.Target) (last step - that brings it into scope)`n"
}

# Tab 7 "Link selected...": one user at a time.
function Invoke-CloudMailboxLink {
    Assert-Exchange
    $sel = @(Get-SelectedCloudRows)
    if ($sel.Count -ne 1) { throw 'Select exactly one mailbox in the list (one user at a time).' }
    $want = if ($script:ui.CloudHardRadio.IsChecked) { 'Hard' } else { 'Soft' }
    # Fresh read: the list may be old.
    Connect-ExoSession
    $ctx = Get-CloudLinkContext -WithGraph:($want -eq 'Hard' -or [bool]$script:ui.CloudGraphCheck.IsChecked)
    $m = @(Invoke-Exo Get Mailbox @{ Identity = $sel[0].PrimarySmtpAddress })[0]
    if (-not $m) { throw "Exchange Online mailbox $($sel[0].PrimarySmtpAddress) not found." }
    $plan = if ($m.IsDirSynced) { Get-SyncedLinkPlan -Mailbox $m -Ctx $ctx } else { Get-CloudLinkPlan -Mailbox $m -Ctx $ctx }
    Set-CloudRow $plan
    if ($plan.Kind -eq 'Synced') { $want = 'None' }
    $mb = switch ($want) { 'Soft' { @($plan.SoftBlockers) } 'Hard' { @($plan.HardBlockers) } default { @() } }
    if ($plan.Blockers.Count -or $mb.Count) { throw "Not linked - fix this first:`n- $((@($plan.Blockers) + @($mb)) -join "`n- ")" }
    if ($want -ne 'None' -and $ctx.Engine -ne 'Cloud' -and $ctx.Sync -and $ctx.Sync.Staging) { throw 'The Entra Connect server is in staging mode and exports nothing - use the active sync server.' }
    $graphFacts = $plan.Entra
    if ($want -eq 'Hard') {
        Connect-GraphSession -Scopes @(@(Get-CloudGraphScopes) + 'User.ReadWrite.All')
        if (-not $graphFacts) { $graphFacts = Get-EntraUserFacts -UserPrincipalName $plan.UserPrincipalName }
    }
    $ouText = "$($script:ui.CloudOuBox.Text)".Trim()
    $ouDn = if ($ouText) { "$(@(Get-OrganizationalUnit -Identity $ouText -SingleNodeOnly -ErrorAction Stop)[0].DistinguishedName)" } else { '' }
    switch ($plan.Kind) {
        'New' { Invoke-CloudLinkNew -Plan $plan -Ctx $ctx -Want $want -OuDn $ouDn -GraphFacts $graphFacts }
        'Existing' { Invoke-CloudLinkExisting -Plan $plan -Ctx $ctx -Want $want -OuDn $ouDn -GraphFacts $graphFacts }
        'Synced' { Invoke-CloudLinkSynced -Plan $plan }
    }
}

function Complete-CloudLink {
    param($Plan, [string]$Dn, [string]$Guid, [string]$Want)
    if (-not (Test-DryRun) -and $Guid) { $script:CloudLinked[$Plan.PrimarySmtpAddress] = @{ Guid = $Guid; Dn = $Dn; Method = $Want } }
    if (-not (Test-DryRun)) { $Plan.OnPremDn = $Dn; $Plan.OnPremGuid = $Guid }
    $next = if ((Get-CloudEngine) -eq 'Cloud') { 'Sync now (Cloud Sync provisions it on demand)' } else { 'run a delta sync' }
    $Plan.Status = if (Test-DryRun) { 'Dry run - nothing changed' } else { "Linked on-premises - $next, then Verify" }
    Set-CloudRow $Plan
    Write-Log "$(if (Test-DryRun) { '[DRY RUN] ' })$($Plan.UserPrincipalName): on-premises object $(if (Test-DryRun) { 'would be ' })ready ($($Plan.OnPremises)$(if ($Want -ne 'None') { ", $Want match" })). Next: $next, then Verify." OK
}

# New AD user: New-RemoteMailbox in a synchronized OU.
function Invoke-CloudLinkNew {
    param($Plan, [hashtable]$Ctx, [string]$Want, [string]$OuDn, $GraphFacts)
    if (-not $OuDn) { throw "Enter the OU for the new AD user. It must be in the $(Get-CloudEngineName $Ctx.Engine) sync scope." }
    $scopeStep = Get-CloudScopeStep -ContainerDn $OuDn -Ctx $Ctx
    $isUser = $Plan.Type -eq 'UserMailbox'
    $initialPw = $script:ui.CloudPasswordBox.SecurePassword
    if ($isUser -and $initialPw.Length -lt 8) { throw 'Enter an initial password for the new AD user (at least 8 characters, AD password policy applies).' }
    $typeSwitch = Get-CloudTypeSwitch $Plan.Type
    $attrs = Get-CloudProfileAttributes -Upn $Plan.UserPrincipalName
    $pwNote = if ($isUser) { "`n- PASSWORD: with password hash sync, the AD password you entered REPLACES the user's current cloud password at the next sync. Tell the user$(if ($script:ui.CloudMustChangeCheck.IsChecked) { ' (must change it at next logon on-premises)' })." } else { "`n- $($Plan.Type): the AD account is created disabled, without a password." }
    $msg = "Link the Exchange Online mailbox of $($Plan.UserPrincipalName) to a NEW on-premises object ($Want match)?`n`n" +
    "On-premises (EMS):`n- New-RemoteMailbox $(if ($typeSwitch) { "-$typeSwitch " })'$($Plan.Name)' in $OuDn, UPN $($Plan.UserPrincipalName), alias $($Plan.Alias), logon $($Plan.Sam)`n" +
    "- Set-RemoteMailbox -ExchangeGuid $($Plan.ExchangeGuid)$(if ($Plan.ArchiveGuid) { " -ArchiveGuid $($Plan.ArchiveGuid)" }) (the cloud mailbox's - nothing new is created in the cloud)`n" +
    "- Addresses (email address policy off): $($Plan.Addresses -join ', ')`n" +
    "- Profile copied from the cloud: $(if ($attrs.Count) { $attrs.Keys -join ', ' } else { 'none' })`n" +
    (Get-CloudScopeText $scopeStep) +
    (Get-CloudMatchText -Plan $Plan -Want $Want -AnchorText "the new AD user's objectGUID (Base64)") +
    "`nAfter the match AD is the source: attributes set in AD overwrite the cloud values.$pwNote`n`n" +
    "Rollback: only BEFORE the next sync, delete the new AD user (logged). After the sync, deleting it deletes the cloud user and its mailbox - don't.`n`n" +
    'Then use Sync now and click Verify.'
    if ($Plan.Warnings.Count) { $msg = "WARNING:`n- $($Plan.Warnings -join "`n- ")`n`n$msg" }
    if (-not (Confirm-Action $msg "Link $($Plan.UserPrincipalName)")) { Write-Log 'Link cancelled.' WARN; return }

    $np = @{ Name = $Plan.Name; Alias = $Plan.Alias; UserPrincipalName = $Plan.UserPrincipalName; SamAccountName = $Plan.Sam; PrimarySmtpAddress = $Plan.PrimarySmtpAddress
        RemoteRoutingAddress = $Plan.RemoteRouting; OnPremisesOrganizationalUnit = $OuDn; DisplayName = $(if ($Plan.DisplayName) { $Plan.DisplayName } else { $Plan.Name }) }
    if ($attrs.FirstName) { $np.FirstName = $attrs.FirstName }
    if ($attrs.LastName) { $np.LastName = $attrs.LastName }
    if ($typeSwitch) { $np[$typeSwitch] = $true } else { $np.Password = $initialPw; if ($script:ui.CloudMustChangeCheck.IsChecked) { $np.ResetPasswordOnNextLogon = $true } }
    $script:CloudNewObj = $null
    Invoke-Step "New-RemoteMailbox $(if ($typeSwitch) { "-$typeSwitch " })-Name '$($np.Name)' -Alias $($np.Alias) -UserPrincipalName $($np.UserPrincipalName) -SamAccountName $($np.SamAccountName) -PrimarySmtpAddress $($np.PrimarySmtpAddress) -RemoteRoutingAddress $($np.RemoteRoutingAddress) -OnPremisesOrganizationalUnit '$OuDn'$(if (-not $typeSwitch) { ' -Password <entered, not logged>' })" {
        $script:CloudNewObj = New-RemoteMailbox @np -ErrorAction Stop
    }
    $id = if ($script:CloudNewObj) { "$($script:CloudNewObj.DistinguishedName)" } else { "CN=$($Plan.Name),$OuDn" }
    $dc = if ($script:CloudNewObj -and "$($script:CloudNewObj.OriginatingServer)") { "$($script:CloudNewObj.OriginatingServer)" } else { '' }
    $undo = "Remove-RemoteMailbox -Identity '$id' -Confirm:`$false"
    if (-not (Test-DryRun)) { Write-Log "Rollback (ONLY before the next directory sync): $undo   # after the sync this deletes the cloud user and mailbox" CMD }
    Set-CloudLinkMailbox -Plan $Plan -Id $id -Dc $dc -Undo $undo
    Set-CloudLinkProfile -Attrs $attrs -Id $id -Dc $dc -Skip 'FirstName', 'LastName'
    $guid = if ($script:CloudNewObj) { "$($script:CloudNewObj.Guid)" } else { '' }
    if ($Want -eq 'Hard') {
        $anchor = if ($guid) { ConvertTo-SourceAnchor ([guid]$guid) } else { '<Base64 of the new objectGUID>' }
        Invoke-CloudHardMatchStep -Plan $Plan -Anchor $anchor -GraphFacts $GraphFacts
    }
    $id = Invoke-CloudScopeStep -Step $scopeStep -Dn $id
    Complete-CloudLink -Plan $Plan -Dn $id -Guid $guid -Want $Want
}

# Existing AD user that is not synchronized yet: Enable-RemoteMailbox on it.
function Invoke-CloudLinkExisting {
    param($Plan, [hashtable]$Ctx, [string]$Want, [string]$OuDn, $GraphFacts)
    $dn = $Plan.OnPremDn
    if ($Want -eq 'Hard' -and -not $Plan.Anchor) { throw "The source anchor of $dn is unknown (AD user not read) - hard match is not possible." }
    $scopeStep = $null
    if ($Plan.AdFacts) { $scopeStep = Get-CloudScopeStep -ContainerDn (Get-ParentDn $dn) -MemberOf $Plan.AdFacts.MemberOf -TargetOu $OuDn -Ctx $Ctx -Existing }
    else { Write-Log "Sync scope of $dn not checked (AD user not read)." WARN }
    $typeSwitch = Get-CloudTypeSwitch $Plan.Type
    $attrs = Get-CloudProfileAttributes -Upn $Plan.UserPrincipalName -OnPrem $Plan.OnPremUser
    $msg = "Link the Exchange Online mailbox of $($Plan.UserPrincipalName) to the EXISTING AD user $dn ($Want match)?`n`n" +
    "On-premises (EMS):`n- Enable-RemoteMailbox $(if ($typeSwitch) { "-$typeSwitch " })'$dn' -Alias $($Plan.Alias) -PrimarySmtpAddress $($Plan.PrimarySmtpAddress) -RemoteRoutingAddress $($Plan.RemoteRouting)`n" +
    "- Set-RemoteMailbox -ExchangeGuid $($Plan.ExchangeGuid)$(if ($Plan.ArchiveGuid) { " -ArchiveGuid $($Plan.ArchiveGuid)" }) (the cloud mailbox's - nothing new is created in the cloud)`n" +
    "- Addresses (email address policy off): $($Plan.Addresses -join ', ')`n" +
    "- Profile values that are EMPTY in AD, copied from the cloud: $(if ($attrs.Count) { $attrs.Keys -join ', ' } else { 'none' })`n" +
    (Get-CloudScopeText $scopeStep) +
    (Get-CloudMatchText -Plan $Plan -Want $Want -AnchorText "the AD user's source anchor $($Plan.Anchor)") +
    "`nAfter the match AD is the source: AD values overwrite the cloud values, and with password hash sync the user's AD password replaces the cloud password.`n`n" +
    "Rollback: only BEFORE the next sync, Disable-RemoteMailbox on the AD user (logged; the user itself stays).`n`n" +
    'Then use Sync now and click Verify.'
    if ($Plan.Warnings.Count) { $msg = "WARNING:`n- $($Plan.Warnings -join "`n- ")`n`n$msg" }
    if (-not (Confirm-Action $msg "Link $($Plan.UserPrincipalName)")) { Write-Log 'Link cancelled.' WARN; return }

    $ep = @{ Identity = $dn; Alias = $Plan.Alias; PrimarySmtpAddress = $Plan.PrimarySmtpAddress; RemoteRoutingAddress = $Plan.RemoteRouting }
    if ($typeSwitch) { $ep[$typeSwitch] = $true }
    $script:CloudNewObj = $null
    Invoke-Step "Enable-RemoteMailbox $(if ($typeSwitch) { "-$typeSwitch " })-Identity '$dn' -Alias $($Plan.Alias) -PrimarySmtpAddress $($Plan.PrimarySmtpAddress) -RemoteRoutingAddress $($Plan.RemoteRouting)" {
        $script:CloudNewObj = Enable-RemoteMailbox @ep -ErrorAction Stop
    }
    $dc = if ($script:CloudNewObj -and "$($script:CloudNewObj.OriginatingServer)") { "$($script:CloudNewObj.OriginatingServer)" } else { '' }
    $undo = "Disable-RemoteMailbox -Identity '$dn' -Confirm:`$false"
    if (-not (Test-DryRun)) { Write-Log "Rollback (ONLY before the next directory sync): $undo" CMD }
    Set-CloudLinkMailbox -Plan $Plan -Id $dn -Dc $dc -Undo $undo
    Set-CloudLinkProfile -Attrs $attrs -Id $dn -Dc $dc
    if ($Want -eq 'Hard') { Invoke-CloudHardMatchStep -Plan $Plan -Anchor $Plan.Anchor -GraphFacts $GraphFacts }
    $dn = Invoke-CloudScopeStep -Step $scopeStep -Dn $dn
    Complete-CloudLink -Plan $Plan -Dn $dn -Guid $Plan.OnPremGuid -Want $Want
}

# AD user already synchronized (the cloud mailbox is IsDirSynced) but never mail-enabled on-premises.
function Invoke-CloudLinkSynced {
    param($Plan)
    $dn = $Plan.OnPremDn
    $typeSwitch = Get-CloudTypeSwitch $Plan.Type
    $msg = "Create the on-premises remote mailbox for $($Plan.UserPrincipalName)?`n`nThe AD user $dn is already synchronized to the cloud user, but was never mail-enabled on-premises.`n`n" +
    "On-premises (EMS):`n- Enable-RemoteMailbox $(if ($typeSwitch) { "-$typeSwitch " })'$dn' -Alias $($Plan.Alias) -PrimarySmtpAddress $($Plan.PrimarySmtpAddress) -RemoteRoutingAddress $($Plan.RemoteRouting)`n" +
    "- Set-RemoteMailbox -ExchangeGuid $($Plan.ExchangeGuid)$(if ($Plan.ArchiveGuid) { " -ArchiveGuid $($Plan.ArchiveGuid)" }) (the cloud mailbox's)`n" +
    "- Addresses (email address policy off): $($Plan.Addresses -join ', ')`n`n" +
    "No matching is needed. The next sync sends these Exchange attributes to the cloud user.`n`n" +
    'Rollback: only BEFORE the next sync, Disable-RemoteMailbox on the AD user (logged).'
    if (-not (Confirm-Action $msg "Link $($Plan.UserPrincipalName)")) { Write-Log 'Link cancelled.' WARN; return }
    $ep = @{ Identity = $dn; Alias = $Plan.Alias; PrimarySmtpAddress = $Plan.PrimarySmtpAddress; RemoteRoutingAddress = $Plan.RemoteRouting }
    if ($typeSwitch) { $ep[$typeSwitch] = $true }
    $script:CloudNewObj = $null
    Invoke-Step "Enable-RemoteMailbox $(if ($typeSwitch) { "-$typeSwitch " })-Identity '$dn' -Alias $($Plan.Alias) -PrimarySmtpAddress $($Plan.PrimarySmtpAddress) -RemoteRoutingAddress $($Plan.RemoteRouting)" {
        $script:CloudNewObj = Enable-RemoteMailbox @ep -ErrorAction Stop
    }
    $dc = if ($script:CloudNewObj -and "$($script:CloudNewObj.OriginatingServer)") { "$($script:CloudNewObj.OriginatingServer)" } else { '' }
    $undo = "Disable-RemoteMailbox -Identity '$dn' -Confirm:`$false"
    if (-not (Test-DryRun)) { Write-Log "Rollback (ONLY before the next directory sync): $undo" CMD }
    Set-CloudLinkMailbox -Plan $Plan -Id $dn -Dc $dc -Undo $undo
    Complete-CloudLink -Plan $Plan -Dn $dn -Guid $Plan.OnPremGuid -Want 'None'
}

# Tab 7 "Sync now...": Entra Connect - delta cycle on the sync server; Cloud Sync - provision the selected AD user
# on demand. On-demand provisioning ignores the scoping filters, so a user outside the scope is refused: the next
# regular cycle would take it out of scope again (and delete the matched cloud user).
function Invoke-CloudDeltaSync {
    if ((Get-CloudEngine) -ne 'Cloud') {
        $srv = "$($script:ui.SyncServerBox.Text)".Trim()
        if (-not $srv) { throw 'Enter the Entra Connect Sync server name (or run Start-ADSyncSyncCycle -PolicyType Delta there yourself).' }
        if (-not (Confirm-Action "Start a delta synchronization on $srv?`n`n  Start-ADSyncSyncCycle -PolicyType Delta`n`nAD changes must have replicated to the domain controller Entra Connect reads; if Verify still shows 'not synced', wait a few minutes and run it again." 'Delta sync')) { return }
        Invoke-Step "Invoke-Command -ComputerName $srv { Start-ADSyncSyncCycle -PolicyType Delta }" {
            $r = Invoke-Command -ComputerName $srv -ErrorAction Stop -ScriptBlock { Import-Module ADSync -ErrorAction Stop; Start-ADSyncSyncCycle -PolicyType Delta }
            Write-Log "Delta sync started on ${srv}: $($r.Result)" OK
        }
        return
    }
    $sel = @(Get-SelectedCloudRows)
    if ($sel.Count -ne 1) { throw 'Cloud Sync provisions one user on demand: select exactly one mailbox in the list.' }
    $row = $sel[0]
    $linked = $script:CloudLinked[$row.PrimarySmtpAddress]
    $guid = if ($row.OnPremGuid) { $row.OnPremGuid } elseif ($linked) { $linked.Guid } else { '' }
    if (-not $guid) { throw "No AD user is known for $($row.UserPrincipalName) yet - link it first." }
    Connect-GraphSession -Scopes @(@(Get-CloudGraphScopes) + 'Synchronization.ReadWrite.All')
    $ad = Get-AdUserFacts -Guid $guid
    $configs = @(Get-CloudSyncInfo)
    $s = Test-ObjectInSyncScope -ContainerDn (Get-ParentDn $ad.Dn) -MemberOf $ad.MemberOf -Ctx @{ Engine = 'Cloud'; CloudSync = $configs }
    if ($s.InScope -ne $true) { throw "$($ad.Dn) is not in the Cloud Sync scope: $($s.Reason) On-demand provisioning ignores the scope, and the next regular cycle would take the user out again - which deletes the matched cloud user. Bring it into scope first." }
    $cfg = $s.Config
    if (-not $cfg.RuleId) { throw "Cloud Sync configuration '$($cfg.Name)' has no user provisioning rule." }
    if (-not (Confirm-Action "Provision $($ad.Dn) on demand with Cloud Sync configuration '$($cfg.Name)'?`n`nMicrosoft Graph: provisionOnDemand (job $($cfg.JobId)). The provisioning service matches the AD user to the cloud user now instead of at the next cycle (about every 10-20 minutes).`n`nNeeds the Hybrid Identity Administrator role." 'Provision on demand')) { return }
    Invoke-Step "Graph: POST /servicePrincipals/$($cfg.SpId)/synchronization/jobs/$($cfg.JobId)/provisionOnDemand ($($ad.Dn))" {
        $body = @{ parameters = @(@{ ruleId = $cfg.RuleId; subjects = @(@{ objectId = $ad.Dn; objectTypeName = 'user' }) }) }
        $r = Invoke-Graph -Method POST -Uri "https://graph.microsoft.com/v1.0/servicePrincipals/$($cfg.SpId)/synchronization/jobs/$($cfg.JobId)/provisionOnDemand" -Body $body
        $res = $null
        try { $res = "$($r.key)" | ConvertFrom-Json } catch { }
        if ($res -and "$($res.result)" -eq 'Failure') { throw "Provisioning on demand failed: $($res.details | ConvertTo-Json -Compress -Depth 6)" }
        Write-Log "Provisioned on demand: $($ad.Dn) - $(if ($res) { $res.result } else { $r.key })" OK
    }
}

# Tab 7 "Verify selected": synced, same mailbox (ExchangeGuid), no duplicate user in Entra ID. Read-only.
function Invoke-CloudMailboxVerify {
    Assert-Exchange
    $sel = @(Get-SelectedCloudRows)
    if (-not $sel.Count) { throw 'Select one or more mailboxes in the list.' }
    Connect-ExoSession
    $graph = Test-GraphConnected
    foreach ($row in $sel) {
        $issues = New-Object System.Collections.Generic.List[string]
        $m = @(Invoke-Exo Get Mailbox @{ Identity = $row.PrimarySmtpAddress })[0]
        $linked = $script:CloudLinked[$row.PrimarySmtpAddress]
        $op = $null
        foreach ($idn in @($(if ($linked) { $linked.Dn }), $row.OnPremDn, $row.UserPrincipalName) | Where-Object { $_ }) {
            $op = @(Get-RemoteMailbox -Identity $idn -ErrorAction SilentlyContinue)[0]
            if ($op) { break }
        }
        if (-not $op) { $issues.Add('no on-premises remote mailbox') }
        elseif ("$($op.ExchangeGuid)" -ne "$($m.ExchangeGuid)") { $issues.Add("ExchangeGuid differs (on-premises $($op.ExchangeGuid), cloud $($m.ExchangeGuid))") }
        if (-not $m.IsDirSynced) { $issues.Add('cloud mailbox not synchronized from AD yet') }
        if ("$($m.ExchangeGuid)" -ne $row.ExchangeGuid) { $issues.Add("the cloud mailbox's ExchangeGuid changed ($($row.ExchangeGuid) -> $($m.ExchangeGuid)) - stop and check whether a new mailbox was created") }
        if ($graph -and $op) {
            try {
                $anchors = @(ConvertTo-SourceAnchor ([guid]"$($op.Guid)"))
                try { $ad = Get-AdUserFacts -Guid "$($op.Guid)"; if ($ad.ConsistencyGuid) { $anchors += ConvertTo-SourceAnchor ([guid]$ad.ConsistencyGuid) } } catch { }
                $f = Get-EntraUserFacts -UserPrincipalName $row.UserPrincipalName
                foreach ($a in @($anchors | Select-Object -Unique)) {
                    foreach ($d in @(Find-EntraUsersByAnchor $a)) { if ("$($d.id)" -ne $f.Id) { $issues.Add("Entra ID created a SECOND user $($d.userPrincipalName) for the AD user - the match failed (see the sync export errors); the mailbox is still on $($row.UserPrincipalName)") } }
                }
                if (-not $f.SyncEnabled) { $issues.Add('Entra ID: cloud user not synchronized yet') }
            }
            catch { Write-Log "Entra ID check for $($row.UserPrincipalName) failed: $($_.Exception.Message)" WARN }
        }
        $row.Status = if ($issues.Count) { 'Not linked yet' } else { 'Linked' }
        $row.Notes = if ($issues.Count) { $issues -join ' | ' } else { "Synced with AD, same mailbox (ExchangeGuid $($m.ExchangeGuid))." }
        Write-Log "$($row.UserPrincipalName): $($row.Status) - $($row.Notes)" $(if ($issues.Count) { 'WARN' } else { 'OK' })
    }
    Update-CloudGrid
}

# ---------------------------------------------------------------------------------------------
# Server maintenance (patching) - tab 8 and -Maintenance. Always THIS server (the one running the tool, elevated, with the
# Exchange cmdlets); the DAG partner is only read and used as the Redirect-Message target. Patch cycle:
#   PreFlight -> Enter -> Prereqs -> Tuning -> (manual reboot, Windows Update, reboot) -> Status -> Exit [-Rebalance]
# Every step reads the current state first and can be run again, also after a reboot. The state file
# <logs>\Maintenance_<server>.json keeps the DatabaseCopyAutoActivationPolicy from before Enter, so Exit restores it.
# Nothing here reboots on its own: the tool reports a pending reboot and asks.
# ---------------------------------------------------------------------------------------------
$script:MaintDotNetRelease = 533320                     # .NET Framework 4.8.1 (Release value)
$script:MaintVcTargets = [ordered]@{ '2012' = [version]'11.0.61030'; '2013' = [version]'12.0.40664' }
# Not downloaded automatically. Windows Update never updates these, and VC++ 2015-2022 (VC_redist.x64.exe, v14)
# does NOT satisfy Exchange. .NET 4.8.1: ndp481-x86-x64-allos-enu.exe (offline) or NDP481-Web.exe.
$script:MaintVcDownload = [ordered]@{
    '2012' = 'https://download.microsoft.com/download/1/6/B/16B06F60-3B20-4FF2-B699-5E9B7962F9AE/VSU_4/vcredist_x64.exe'
    '2013' = 'https://aka.ms/highdpimfc2013x64enu'
}
$script:MaintHighPerformance = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'
$script:MaintKeepAlive = 1800000
$script:MaintOkInactive = 'ForwardSyncDaemon', 'ProvisioningRps'   # normally Inactive on-premises, not an error
$script:MaintRows = New-Object System.Collections.Generic.List[object]   # all result rows of the current step (summary)
$script:MaintExitCode = 0

function Get-MaintLocalServer { $env:COMPUTERNAME }
function Test-MaintElevated { ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) }
function Get-MaintStateFile { Join-Path (Split-Path $script:LogFile) "Maintenance_$(Get-MaintLocalServer).json" }
function Get-MaintState {
    $f = Get-MaintStateFile
    if (Test-Path -LiteralPath $f) { Get-Content -LiteralPath $f -Raw | ConvertFrom-Json }
}

function New-MaintRow {
    param([string]$Server, [string]$Status, [string]$Check, [string]$Detail)
    [pscustomobject]@{ Server = $Server; Status = $Status; Check = $Check; Detail = $Detail }
}

# Write-CheckRows that also keeps the rows for the summary at the end of the step.
function Write-MaintRows {
    param([object[]]$Rows, [string]$Title)
    $Rows = @($Rows | Where-Object { $_ }); foreach ($r in $Rows) { $script:MaintRows.Add($r) }
    Write-CheckRows -Rows $Rows -Title $Title
}

# This server, its DAG and the redirect target. -PartnerServer / -DagName override what Exchange says.
function Get-MaintTopology {
    param([string]$PartnerServer, [string]$DagName)
    $me = Get-MaintLocalServer
    $mbx = Get-MailboxServer -Identity $me -ErrorAction Stop
    $dag = if ($DagName) { $DagName } else { "$($mbx.DatabaseAvailabilityGroup)" }
    if (-not $dag) { throw "$me is not in a DAG. Maintenance mode needs a DAG partner that takes over the databases." }
    $partner = if ($PartnerServer) { ($PartnerServer -split '\.')[0] } else { '' }
    if (-not $partner) {
        $others = @((Get-DatabaseAvailabilityGroup -Identity $dag -ErrorAction Stop).Servers | ForEach-Object { "$_" } | Where-Object { $_ -ne $me })
        if ($others.Count -ne 1) { throw "DAG $dag has $($others.Count) other member(s) ($($others -join ', ')). Give the redirect target (-PartnerServer or tab 8)." }
        $partner = $others[0]
    }
    if ($partner -eq $me) { throw 'The redirect target must be the partner server, not this server.' }
    $fqdn = "$((Get-ExchangeServer -Identity $partner -ErrorAction Stop).Fqdn)"
    if (-not $fqdn) { throw "No FQDN for $partner." }
    [pscustomobject]@{ Server = $me; Dag = $dag; Partner = $partner; PartnerFqdn = $fqdn }
}

# Local facts, read-only (one function so the tests can replace it).
function Get-MaintHostInfo {
    $nt = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    $apps = @(Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\Wow6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
            Where-Object { "$($_.DisplayName)" -match 'Visual C\+\+ 201[23]\b' -and "$($_.DisplayName)" -match 'x64' })
    $vc = [ordered]@{}
    foreach ($y in $script:MaintVcTargets.Keys) {
        $vc[$y] = @($apps | Where-Object { "$($_.DisplayName)" -match "Visual C\+\+ $y\b" } | ForEach-Object { try { [version]"$($_.DisplayVersion)" } catch { } } | Sort-Object -Descending)[0]
    }
    $pending = @()
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') { $pending += 'Component Based Servicing' }
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') { $pending += 'Windows Update' }
    if ((Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -Name PendingFileRenameOperations -ErrorAction SilentlyContinue).PendingFileRenameOperations) { $pending += 'pending file renames' }
    $scheme = "$(& powercfg.exe /getactivescheme)"
    $cs = Get-CimInstance -ClassName Win32_ComputerSystem
    $sysDrive = Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DeviceID='$env:SystemDrive'"
    $exSetup = if ($env:ExchangeInstallPath) { Join-Path $env:ExchangeInstallPath 'Bin\ExSetup.exe' } else { '' }
    [pscustomobject]@{
        Build          = $(if ($exSetup -and (Test-Path -LiteralPath $exSetup)) { [Diagnostics.FileVersionInfo]::GetVersionInfo($exSetup).FileVersion } else { '' })
        DotNetRelease  = [int](Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full' -ErrorAction SilentlyContinue).Release
        Vc             = $vc
        PowerPlan      = $(if ($scheme -match '([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\s*\(([^)]*)\)') { [pscustomobject]@{ Guid = $Matches[1]; Name = $Matches[2] } } else { [pscustomobject]@{ Guid = ''; Name = $scheme } })
        KeepAlive      = (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters' -Name KeepAliveTime -ErrorAction SilentlyContinue).KeepAliveTime
        PendingReboot  = $pending
        EditionId      = "$($nt.EditionID)"
        ProductName    = "$($nt.ProductName)"
        RamMB          = [int64]([int64]$cs.TotalPhysicalMemory / 1MB)
        PageFileAuto   = [bool]$cs.AutomaticManagedPagefile
        PageFiles      = @(Get-CimInstance -ClassName Win32_PageFileSetting | ForEach-Object { [pscustomobject]@{ Name = "$($_.Name)"; InitialSize = [int]$_.InitialSize; MaximumSize = [int]$_.MaximumSize } })
        PageFileUsage  = @(Get-CimInstance -ClassName Win32_PageFileUsage | ForEach-Object { [pscustomobject]@{ Name = "$($_.Name)"; AllocatedBaseSize = [int]$_.AllocatedBaseSize; CurrentUsage = [int]$_.CurrentUsage; PeakUsage = [int]$_.PeakUsage } })
        SystemDrive    = $env:SystemDrive
        SystemFreeMB   = [int64]([int64]$sysDrive.FreeSpace / 1MB)
        Event2004      = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = 2004; ProviderName = 'Microsoft-Windows-Resource-Exhaustion-Detector'; StartTime = (Get-Date).AddDays(-7) } -ErrorAction SilentlyContinue).Count
        NicPower       = @(Get-NetAdapter -ErrorAction SilentlyContinue | Get-NetAdapterPowerManagement -ErrorAction SilentlyContinue | ForEach-Object { [pscustomobject]@{ Name = "$($_.Name)"; AllowTurnOff = "$($_.AllowComputerToTurnOffDevice)" } })
    }
}

# Database copies (all servers) and cluster nodes. In maintenance, this server's node is expected to be Paused.
function Get-MaintDagRows {
    param([Parameter(Mandatory)]$Topo, [int]$MaxQueueLength = 0, [switch]$InMaintenance)
    $rows = New-Object System.Collections.Generic.List[object]
    try {
        foreach ($c in @(Get-MailboxDatabaseCopyStatus -Identity * -ErrorAction Stop)) {
            $st = "$($c.Status)"; $cq = [int64]$c.CopyQueueLength; $rq = [int64]$c.ReplayQueueLength
            $ok = $st -in 'Healthy', 'Mounted' -and $cq -le $MaxQueueLength -and $rq -le $MaxQueueLength
            $rows.Add((New-MaintRow "$($c.MailboxServer)" $(if ($ok) { 'OK' } else { 'FAIL' }) "Copy $($c.Name)" "$st, CopyQueueLength $cq, ReplayQueueLength $rq$(if (-not $ok) { " (needs Healthy or Mounted and queues <= $MaxQueueLength)" })"))
        }
    }
    catch { $rows.Add((New-MaintRow $Topo.Server 'FAIL' 'Database copies' "Get-MailboxDatabaseCopyStatus failed: $($_.Exception.Message)")) }
    try {
        Import-Module FailoverClusters -ErrorAction SilentlyContinue
        foreach ($n in @(Get-ClusterNode -ErrorAction Stop)) {
            $st = "$($n.State)"; $own = "$($n.Name)" -eq $Topo.Server
            $s = if ($st -eq 'Up') { 'OK' } elseif ($own -and $InMaintenance -and $st -eq 'Paused') { 'OK' } else { 'FAIL' }
            $rows.Add((New-MaintRow "$($n.Name)" $s 'Cluster node' "$st$(if ($own -and $InMaintenance -and $st -eq 'Paused') { ' (maintenance)' })"))
        }
    }
    catch { $rows.Add((New-MaintRow $Topo.Server 'FAIL' 'Cluster nodes' "Get-ClusterNode failed: $($_.Exception.Message)")) }
    $rows.ToArray()
}

# Exchange build, prerequisites and OS settings of this server (report only).
function Get-MaintHostRows {
    param([Parameter(Mandatory)]$Info, [string]$Server)
    $rows = New-Object System.Collections.Generic.List[object]
    $rows.Add((New-MaintRow $Server 'INFO' 'Exchange build' $(if ($Info.Build) { $Info.Build } else { 'ExSetup.exe not found' })))
    $r = $Info.DotNetRelease
    $rows.Add((New-MaintRow $Server $(if ($r -ge $script:MaintDotNetRelease) { 'OK' } else { 'WARN' }) '.NET Framework' "Release $r$(if ($r -ge $script:MaintDotNetRelease) { ' (4.8.1)' } elseif ($r -ge 528040) { ' (4.8) - Exchange SE wants 4.8.1' } else { ' - older than 4.8' })"))
    foreach ($y in $script:MaintVcTargets.Keys) {
        $v = $Info.Vc[$y]; $t = $script:MaintVcTargets[$y]
        $rows.Add((New-MaintRow $Server $(if ($v -and $v -ge $t) { 'OK' } else { 'WARN' }) "VC++ $y x64" "$(if ($v) { $v } else { 'not installed' })$(if (-not $v -or $v -lt $t) { " - Exchange needs $t ($($script:MaintVcDownload[$y]))" })"))
    }
    $rows.Add((New-MaintRow $Server $(if ($Info.PowerPlan.Guid -eq $script:MaintHighPerformance) { 'OK' } else { 'WARN' }) 'Power plan' "$($Info.PowerPlan.Name)$(if ($Info.PowerPlan.Guid -ne $script:MaintHighPerformance) { ' - Exchange wants High performance' })"))
    $rows.Add((New-MaintRow $Server $(if ($Info.KeepAlive -eq $script:MaintKeepAlive) { 'OK' } else { 'WARN' }) 'TCP KeepAliveTime' "$(if ($null -eq $Info.KeepAlive) { 'not set (2 hours)' } else { $Info.KeepAlive })$(if ($Info.KeepAlive -ne $script:MaintKeepAlive) { " - Exchange wants $($script:MaintKeepAlive) (30 minutes)" })"))
    foreach ($row in @(Get-MaintPageFileRows -Info $Info -Server $Server)) { $rows.Add($row) }
    $rows.Add((New-MaintRow $Server $(if ($Info.PendingReboot) { 'WARN' } else { 'OK' }) 'Pending reboot' $(if ($Info.PendingReboot) { "yes: $($Info.PendingReboot -join ', ')" } else { 'no' })))
    $eval = $Info.EditionId -match 'Eval'
    $rows.Add((New-MaintRow $Server $(if ($eval) { 'WARN' } else { 'OK' }) 'OS edition' "$($Info.ProductName) ($($Info.EditionId))$(if ($eval) { ' - EVALUATION edition: it expires and then shuts down every hour. Convert it (DISM /online /Set-Edition) or reinstall.' })"))
    foreach ($n in @($Info.NicPower)) {
        $rows.Add((New-MaintRow $Server $(if ($n.AllowTurnOff -eq 'Enabled') { 'WARN' } else { 'OK' }) "NIC power saving $($n.Name)" "$($n.AllowTurnOff)$(if ($n.AllowTurnOff -eq 'Enabled') { ' - Windows may turn the network adapter off; disable it in the adapter''s Power Management (not changed by the tool)' })"))
    }
    $rows.ToArray()
}

# Page file report: settings, Win32_PageFileUsage and Resource-Exhaustion-Detector (System 2004) in the last 7 days.
function Get-MaintPageFileRows {
    param([Parameter(Mandatory)]$Info, [string]$Server)
    $set = if ($Info.PageFileAuto) { 'system-managed' } else { (@($Info.PageFiles | ForEach-Object { "$($_.Name) $($_.InitialSize)-$($_.MaximumSize) MB" }) -join ', ') }
    $use = (@($Info.PageFileUsage | ForEach-Object { "$($_.Name): allocated $($_.AllocatedBaseSize) MB, in use $($_.CurrentUsage) MB, peak $($_.PeakUsage) MB" }) -join '; ')
    @(
        (New-MaintRow $Server 'INFO' 'Page file' "$set; RAM $([math]::Round($Info.RamMB / 1024, 1)) GB. $use")
        (New-MaintRow $Server $(if ($Info.Event2004) { 'WARN' } else { 'OK' }) 'Low memory (event 2004)' $(if ($Info.Event2004) { "$($Info.Event2004) Resource-Exhaustion-Detector event(s) in the last 7 days: the commit limit (RAM + page file) ran out. Make the page file bigger or system-managed, or add RAM." } else { 'none in the last 7 days' }))
    )
}

function Get-MaintComponentRows {
    param([Parameter(Mandatory)][string]$Server, [switch]$InMaintenance)
    $rows = New-Object System.Collections.Generic.List[object]
    $states = @(Get-ServerComponentState -Identity $Server -ErrorAction Stop)
    $get = { param($n) "$(@($states | Where-Object { "$($_.Component)" -eq $n })[0].State)" }
    if ($InMaintenance) {
        $swo = & $get 'ServerWideOffline'; $hub = & $get 'HubTransport'
        $rows.Add((New-MaintRow $Server $(if ($swo -eq 'Inactive') { 'OK' } else { 'FAIL' }) 'ServerWideOffline' $swo))
        $rows.Add((New-MaintRow $Server $(if ($hub -in 'Inactive', 'Draining') { 'OK' } else { 'FAIL' }) 'HubTransport' "$hub$(if ($hub -eq 'Inactive') { ' (ServerWideOffline overrides Draining - expected)' })"))
        foreach ($n in 'Monitoring', 'RecoveryActionsEnabled') { $v = & $get $n; $rows.Add((New-MaintRow $Server $(if ($v -eq 'Active') { 'OK' } else { 'WARN' }) $n "$v$(if ($v -eq 'Active') { ' (stays Active in maintenance - expected)' })")) }
    }
    else {
        $bad = @($states | Where-Object { "$($_.State)" -ne 'Active' -and "$($_.Component)" -notin $script:MaintOkInactive })
        foreach ($c in $bad) { $rows.Add((New-MaintRow $Server 'FAIL' "Component $($c.Component)" "$($c.State)")) }
        foreach ($c in @($states | Where-Object { "$($_.Component)" -in $script:MaintOkInactive -and "$($_.State)" -ne 'Active' })) { $rows.Add((New-MaintRow $Server 'INFO' "Component $($c.Component)" "$($c.State) (normal on-premises)")) }
        if (-not $bad) { $rows.Add((New-MaintRow $Server 'OK' 'Server components' "all Active$(if (@($states | Where-Object { "$($_.Component)" -in $script:MaintOkInactive })) { " except $($script:MaintOkInactive -join ' and ') (normal on-premises)" })")) }
    }
    $rows.ToArray()
}

function Get-MaintQueueRow {
    param([Parameter(Mandatory)][string]$Server)
    try {
        $busy = @(Get-Queue -Server $Server -ErrorAction Stop | Where-Object { [int64]$_.MessageCount -gt 0 -and "$($_.DeliveryType)" -notmatch 'Shadow' -and "$($_.Identity)" -notmatch '\\Poison$' })
        New-MaintRow $Server $(if ($busy) { 'WARN' } else { 'OK' }) 'Queues' $(if ($busy) { "not empty: $(($busy | ForEach-Object { "$($_.Identity) ($($_.MessageCount))" }) -join ', ')" } else { 'only empty, Shadow or Poison queues' })
    }
    catch { New-MaintRow $Server 'WARN' 'Queues' "Get-Queue failed: $($_.Exception.Message)" }
}

function Get-MaintStoppedServices { @(Get-CimInstance -ClassName Win32_Service -Filter "StartMode='Auto' AND State<>'Running'" | Where-Object { "$($_.Name)" -like 'MSExchange*' } | ForEach-Object { "$($_.Name)" }) }
function Restart-MaintService { param([string]$Name) Restart-Service -Name $Name -Force -ErrorAction Stop }
function Start-MaintService { param([string]$Name) Start-Service -Name $Name -ErrorAction Stop }
function Test-MaintInMaintenance { param([string]$Server) "$((Get-ServerComponentState -Identity $Server -Component ServerWideOffline -ErrorAction Stop).State)" -eq 'Inactive' }

# Polls until $Test returns $true or the timeout is reached; keeps the window responsive.
function Wait-MaintCondition {
    param([string]$What, [int]$TimeoutMinutes, [scriptblock]$Test)
    $deadline = (Get-Date).AddMinutes($TimeoutMinutes)
    while ($true) {
        $r = & $Test
        if ($r -eq $true) { return $true }
        if ((Get-Date) -gt $deadline) { return $false }
        Write-Log "Waiting for $What... ($r)"
        Wait-Ui 15
    }
}

function Assert-MaintChange {
    if (-not (Test-DryRun) -and -not (Test-MaintElevated)) { throw 'Run the tool elevated (as administrator) to change this server.' }
}

function Assert-MaintMode {
    param([string]$Server, [string]$What)
    if (-not (Test-MaintInMaintenance -Server $Server)) { throw "$Server is not in maintenance mode (ServerWideOffline is Active). $What only runs in maintenance mode - run Enter first." }
}

function Invoke-MaintPreflight {
    param([hashtable]$Options)
    $topo = Get-MaintTopology -PartnerServer $Options.PartnerServer -DagName $Options.DagName
    Write-Log "Pre-flight check (read-only) on $($topo.Server), DAG $($topo.Dag), redirect target $($topo.PartnerFqdn)."
    $dag = @(Write-MaintRows -Rows (Get-MaintDagRows -Topo $topo -MaxQueueLength $Options.MaxQueueLength) -Title 'DAG health')
    [void](Write-MaintRows -Rows (Get-MaintHostRows -Info (Get-MaintHostInfo) -Server $topo.Server) -Title "$($topo.Server) build and settings")
    if (@($dag | Where-Object Status -eq 'FAIL')) { Write-Log 'Pre-flight FAILED: fix the database copies / cluster nodes above before entering maintenance mode.' ERROR }
    else { Write-Log 'Pre-flight passed: the DAG is healthy, maintenance mode can be entered.' OK }
}

function Invoke-MaintEnter {
    param([hashtable]$Options)
    $topo = Get-MaintTopology -PartnerServer $Options.PartnerServer -DagName $Options.DagName
    $me = $topo.Server
    Assert-MaintChange
    $state = Get-MaintState
    if (Test-MaintInMaintenance -Server $me) {
        Write-Log "$me is already in maintenance mode (ServerWideOffline Inactive) - only checking." OK
        [void](Write-MaintRows -Rows (@(Get-MaintComponentRows -Server $me -InMaintenance) + @(Get-MaintQueueRow -Server $me)) -Title "$me maintenance state")
        return
    }
    $dag = @(Write-MaintRows -Rows (Get-MaintDagRows -Topo $topo -MaxQueueLength $Options.MaxQueueLength) -Title 'DAG health')
    if (@($dag | Where-Object Status -eq 'FAIL') -and -not $state) { throw 'The DAG is not healthy (see above) - maintenance mode NOT entered.' }
    if ($state) { Write-Log "State file from $($state.Entered): continuing an earlier Enter (saved activation policy: $($state.AutoActivationPolicy))." WARN }
    $msg = "Put $me into maintenance mode?`n`n" +
    "1. HubTransport Draining, restart MSExchangeTransport, Redirect-Message to $($topo.PartnerFqdn)`n2. Save the activation policy to $(Get-MaintStateFile)`n" +
    "3. Suspend-ClusterNode $me, move the active databases to the other DAG member and block activation`n4. Wait up to $($Options.TimeoutMinutes) min until no database is mounted here`n5. ServerWideOffline Inactive`n`n" +
    "Users on this server are moved to $($topo.Partner). Nothing is rebooted."
    if (Test-DryRun) { $msg += "`n`n(DRY RUN - nothing will be changed)" }
    if (-not (Confirm-Action $msg 'Enter maintenance mode')) { Write-Log 'Cancelled.' WARN; return }

    $comp = { param($n) "$((Get-ServerComponentState -Identity $me -Component $n -ErrorAction Stop).State)" }
    if ((& $comp 'HubTransport') -eq 'Active') {
        Invoke-Step "Set-ServerComponentState $me -Component HubTransport -State Draining -Requester Maintenance" { Set-ServerComponentState -Identity $me -Component HubTransport -State Draining -Requester Maintenance -ErrorAction Stop }
        Invoke-Step 'Restart-Service MSExchangeTransport' { Restart-MaintService 'MSExchangeTransport' }
    }
    else { Write-Log "HubTransport is already $(& $comp 'HubTransport')." OK }
    Invoke-Step "Redirect-Message -Server $me -Target $($topo.PartnerFqdn)" { Redirect-Message -Server $me -Target $topo.PartnerFqdn -Confirm:$false -ErrorAction Stop }
    $mbx = Get-MailboxServer -Identity $me -ErrorAction Stop
    if (-not $state) {
        $policy = "$($mbx.DatabaseCopyAutoActivationPolicy)"
        Invoke-Step "Save DatabaseCopyAutoActivationPolicy '$policy' to $(Get-MaintStateFile)" {
            [ordered]@{ Server = $me; Dag = $topo.Dag; Partner = $topo.PartnerFqdn; AutoActivationPolicy = $policy; Entered = (Get-Date).ToString('s') } |
                ConvertTo-Json | Set-Content -LiteralPath (Get-MaintStateFile) -Encoding UTF8
        }
    }
    Import-Module FailoverClusters -ErrorAction SilentlyContinue
    if ("$((Get-ClusterNode -Name $me -ErrorAction Stop).State)" -ne 'Paused') { Invoke-Step "Suspend-ClusterNode $me" { Suspend-ClusterNode -Name $me -ErrorAction Stop | Out-Null } }
    else { Write-Log "Cluster node $me is already Paused." OK }
    if (-not $mbx.DatabaseCopyActivationDisabledAndMoveNow) { Invoke-Step "Set-MailboxServer $me -DatabaseCopyActivationDisabledAndMoveNow `$true" { Set-MailboxServer -Identity $me -DatabaseCopyActivationDisabledAndMoveNow $true -ErrorAction Stop } }
    if ("$($mbx.DatabaseCopyAutoActivationPolicy)" -ne 'Blocked') { Invoke-Step "Set-MailboxServer $me -DatabaseCopyAutoActivationPolicy Blocked" { Set-MailboxServer -Identity $me -DatabaseCopyAutoActivationPolicy Blocked -ErrorAction Stop } }
    if (Test-DryRun) { Invoke-Step "Set-ServerComponentState $me -Component ServerWideOffline -State Inactive -Requester Maintenance (after no database is mounted here)" { }; return }

    $moved = Wait-MaintCondition -What "the databases to move off $me" -TimeoutMinutes $Options.TimeoutMinutes -Test {
        $m = @(Get-MailboxDatabaseCopyStatus -Server $me -ErrorAction Stop | Where-Object { "$($_.Status)" -eq 'Mounted' })
        if (-not $m) { $true } else { "still mounted: $(($m | ForEach-Object { "$($_.DatabaseName)" }) -join ', ')" }
    }
    if (-not $moved) { throw "Databases are still mounted on $me after $($Options.TimeoutMinutes) minutes - ServerWideOffline NOT set. Move them by hand (Move-ActiveMailboxDatabase -Server $me) and run Enter again." }
    Invoke-Step "Set-ServerComponentState $me -Component ServerWideOffline -State Inactive -Requester Maintenance" { Set-ServerComponentState -Identity $me -Component ServerWideOffline -State Inactive -Requester Maintenance -ErrorAction Stop }
    $rows = @(Get-MaintComponentRows -Server $me -InMaintenance) + @(Get-MaintDagRows -Topo $topo -MaxQueueLength ([int]::MaxValue) -InMaintenance | Where-Object { $_.Check -like 'Cluster node' }) + @(Get-MaintQueueRow -Server $me)
    [void](Write-MaintRows -Rows $rows -Title "$me maintenance state")
}

function Invoke-MaintExit {
    param([hashtable]$Options)
    $topo = Get-MaintTopology -PartnerServer $Options.PartnerServer -DagName $Options.DagName
    $me = $topo.Server
    Assert-MaintChange
    $stopped = @(Get-MaintStoppedServices)
    if ($stopped) {
        Write-Log "Automatic Exchange services not running: $($stopped -join ', ')" WARN
        if (Confirm-Action "These automatic Exchange services are not running on ${me}:`n  $($stopped -join "`n  ")`n`nStart them now?$(if (Test-DryRun) { "`n`n(DRY RUN - nothing will be changed)" })" 'Exchange services') {
            foreach ($n in $stopped) { try { Invoke-Step "Start-Service $n" { Start-MaintService $n } } catch { Write-Log "${n}: $($_.Exception.Message)" ERROR } }
        }
    }
    $state = Get-MaintState
    $policy = if ($state -and "$($state.AutoActivationPolicy)") { "$($state.AutoActivationPolicy)" } else { 'Unrestricted' }
    if (-not $state) { Write-Log "No state file ($(Get-MaintStateFile)): the activation policy from before maintenance is unknown - Unrestricted will be set." WARN }
    $msg = "Take $me out of maintenance mode?`n`n1. ServerWideOffline Active, Resume-ClusterNode $me`n2. DatabaseCopyAutoActivationPolicy $policy$(if (-not $state) { ' (no state file - default)' }), DatabaseCopyActivationDisabledAndMoveNow `$false`n" +
    "3. HubTransport Active, restart MSExchangeTransport`n4. Wait up to $($Options.TimeoutMinutes) min until the copies are healthy and the queues drained$(if ($Options.Rebalance) { "`n5. Rebalance the databases of $($topo.Dag) by activation preference" })"
    if (Test-DryRun) { $msg += "`n`n(DRY RUN - nothing will be changed)" }
    if (-not (Confirm-Action $msg 'Exit maintenance mode')) { Write-Log 'Cancelled.' WARN; return }

    $comp = { param($n) "$((Get-ServerComponentState -Identity $me -Component $n -ErrorAction Stop).State)" }
    if ((& $comp 'ServerWideOffline') -ne 'Active') { Invoke-Step "Set-ServerComponentState $me -Component ServerWideOffline -State Active -Requester Maintenance" { Set-ServerComponentState -Identity $me -Component ServerWideOffline -State Active -Requester Maintenance -ErrorAction Stop } }
    Import-Module FailoverClusters -ErrorAction SilentlyContinue
    if ("$((Get-ClusterNode -Name $me -ErrorAction Stop).State)" -eq 'Paused') { Invoke-Step "Resume-ClusterNode $me" { Resume-ClusterNode -Name $me -ErrorAction Stop | Out-Null } }
    $mbx = Get-MailboxServer -Identity $me -ErrorAction Stop
    if ("$($mbx.DatabaseCopyAutoActivationPolicy)" -ne $policy) { Invoke-Step "Set-MailboxServer $me -DatabaseCopyAutoActivationPolicy $policy" { Set-MailboxServer -Identity $me -DatabaseCopyAutoActivationPolicy $policy -ErrorAction Stop } }
    if ($mbx.DatabaseCopyActivationDisabledAndMoveNow) { Invoke-Step "Set-MailboxServer $me -DatabaseCopyActivationDisabledAndMoveNow `$false" { Set-MailboxServer -Identity $me -DatabaseCopyActivationDisabledAndMoveNow $false -ErrorAction Stop } }
    if ((& $comp 'HubTransport') -ne 'Active') {
        Invoke-Step "Set-ServerComponentState $me -Component HubTransport -State Active -Requester Maintenance" { Set-ServerComponentState -Identity $me -Component HubTransport -State Active -Requester Maintenance -ErrorAction Stop }
        Invoke-Step 'Restart-Service MSExchangeTransport' { Restart-MaintService 'MSExchangeTransport' }
    }
    if (Test-DryRun) { return }

    $healthy = Wait-MaintCondition -What 'the database copies to be healthy and the queues to drain' -TimeoutMinutes $Options.TimeoutMinutes -Test {
        $bad = @(Get-MailboxDatabaseCopyStatus -Identity * -ErrorAction Stop | Where-Object { "$($_.Status)" -notin 'Healthy', 'Mounted' -or [int64]$_.CopyQueueLength -gt $Options.MaxQueueLength -or [int64]$_.ReplayQueueLength -gt $Options.MaxQueueLength })
        if (-not $bad) { $true } else { "$(($bad | ForEach-Object { "$($_.Name) $($_.Status) $($_.CopyQueueLength)/$($_.ReplayQueueLength)" }) -join ', ')" }
    }
    if (-not $healthy) { Write-Log "The copies did not get healthy within $($Options.TimeoutMinutes) minutes - see below." WARN }
    $rows = @(Get-MaintComponentRows -Server $me) + @(Get-MaintDagRows -Topo $topo -MaxQueueLength $Options.MaxQueueLength)
    $bad = @(Write-MaintRows -Rows $rows -Title "$me after maintenance" | Where-Object Status -eq 'FAIL')
    if ($Options.Rebalance) {
        if ($bad) { Write-Log 'Rebalance skipped: fix the FAIL items first.' WARN }
        elseif (-not $env:ExchangeInstallPath) { Write-Log "Rebalance skipped: ExchangeInstallPath is not set. In the Exchange Management Shell run: & `$exscripts\RedistributeActiveDatabases.ps1 -DagName $($topo.Dag) -BalanceDbsByActivationPreference" WARN }
        else {
            $scripts = Join-Path "$env:ExchangeInstallPath" 'Scripts'   # = $exscripts in the Exchange Management Shell
            Invoke-Step "RedistributeActiveDatabases.ps1 -DagName $($topo.Dag) -BalanceDbsByActivationPreference" { Invoke-MaintRebalance -Script (Join-Path $scripts 'RedistributeActiveDatabases.ps1') -DagName $topo.Dag }
        }
    }
    if (-not $bad -and $state) {
        $done = Join-Path (Split-Path (Get-MaintStateFile)) ('Maintenance_{0}_{1:yyyyMMdd_HHmmss}.done.json' -f $me, (Get-Date))
        Move-Item -LiteralPath (Get-MaintStateFile) -Destination $done -Force
        Write-Log "Maintenance finished; state file kept as $done." OK
    }
}

function Invoke-MaintRebalance {
    param([string]$Script, [string]$DagName)
    & $Script -DagName $DagName -BalanceDbsByActivationPreference -Confirm:$false | Out-String | ForEach-Object { Write-Log $_.Trim() }
}

# Installer file: Microsoft signature and product version (one function so the tests can replace it).
function Get-MaintInstallerInfo {
    param([Parameter(Mandatory)][string]$Path)
    $sig = Test-MicrosoftSignature -Path $Path
    [pscustomobject]@{ SignatureOk = $sig.Ok; Signer = $sig.Signer; ProductVersion = "$((Get-Item -LiteralPath $Path).VersionInfo.ProductVersion)".Trim() }
}

function Start-MaintInstaller { param([string]$Path, [string[]]$Arguments) (Start-Process -FilePath $Path -ArgumentList $Arguments -Wait -PassThru -ErrorAction Stop).ExitCode }

# Runs one installer (Start-Process -Wait: calling the exe directly does not wait). Returns $true when a reboot is needed.
function Install-MaintPrereq {
    param([string]$Name, [string]$Path, [string[]]$Arguments)
    $script:MaintLastExit = $null
    Invoke-Step "${Name}: Start-Process '$Path' $($Arguments -join ' ') -Wait" { $script:MaintLastExit = Start-MaintInstaller -Path $Path -Arguments $Arguments }
    if ($null -eq $script:MaintLastExit) { return $false }   # dry run
    switch ($script:MaintLastExit) {
        0 { Write-Log "${Name}: installed." OK; return $false }
        { $_ -in 3010, 1641 } { Write-Log "${Name}: installed - REBOOT required (exit code $_)." WARN; return $true }
        1638 { Write-Log "${Name}: the same or a newer version is already installed (exit code 1638)." OK; return $false }
        default { throw "${Name}: the installer failed with exit code $_. Stopped - nothing else was installed." }
    }
}

function Invoke-MaintPrereqs {
    param([hashtable]$Options)
    $me = Get-MaintLocalServer
    Assert-MaintMode -Server $me -What 'Installing prerequisites'
    Assert-MaintChange
    $info = Get-MaintHostInfo
    $todo = @()
    if ($info.DotNetRelease -ge $script:MaintDotNetRelease) { Write-Log ".NET Framework 4.8.1 is installed (Release $($info.DotNetRelease))." OK }
    elseif (-not $Options.DotNetInstaller) { Write-Log ".NET Framework is Release $($info.DotNetRelease), older than 4.8.1: give the installer (ndp481-x86-x64-allos-enu.exe or NDP481-Web.exe)." WARN }
    else { $todo += @{ Name = '.NET Framework 4.8.1'; Key = 'NET'; Path = $Options.DotNetInstaller; Args = @('/q', '/norestart') } }
    foreach ($y in $script:MaintVcTargets.Keys) {
        $v = $info.Vc[$y]; $t = $script:MaintVcTargets[$y]; $p = $Options["Vc${y}Installer"]
        if ($v -and $v -ge $t) { Write-Log "VC++ $y x64 $v is installed (needs $t)." OK }
        elseif (-not $p) { Write-Log "VC++ $y x64 is $(if ($v) { $v } else { 'not installed' }), Exchange needs ${t}: give vcredist_x64.exe for $y ($($script:MaintVcDownload[$y])). Windows Update never updates it, and VC++ 2015-2022 does not count." WARN }
        else { $todo += @{ Name = "VC++ $y x64"; Key = $y; Path = $p; Args = @('/install', '/quiet', '/norestart') } }
    }
    if (-not $todo) { Write-Log 'Nothing to install.' OK; Invoke-MaintRebootPrompt; return }
    foreach ($t in $todo) {
        if (-not (Test-Path -LiteralPath $t.Path -PathType Leaf)) { throw "$($t.Name): installer not found: $($t.Path)" }
        $fi = Get-MaintInstallerInfo -Path $t.Path
        if (-not $fi.SignatureOk) { throw "$($t.Name): $($t.Path) has no valid Microsoft signature (signer: $($fi.Signer)). Not run." }
        if ($t.Key -eq 'NET') {
            if ((Split-Path $t.Path -Leaf) -notmatch '^ndp481' -or $fi.ProductVersion -notlike '4.8.*') { throw "$($t.Name): $(Split-Path $t.Path -Leaf) (version $($fi.ProductVersion)) is not the .NET Framework 4.8.1 installer (ndp481-x86-x64-allos-enu.exe or NDP481-Web.exe). Not run." }
        }
        else {
            $major = ($fi.ProductVersion -split '\.')[0]
            if ($major -ne "$($script:MaintVcTargets[$t.Key].Major)") { throw "$($t.Name): $(Split-Path $t.Path -Leaf) is version $($fi.ProductVersion), not $($script:MaintVcTargets[$t.Key].Major).x. VC++ 2015-2022 (v14, VC_redist.x64.exe) does NOT satisfy Exchange - use vcredist_x64.exe for $($t.Key) ($($script:MaintVcDownload[$t.Key])). Not run." }
        }
    }
    $msg = "Install on $me (maintenance mode)?`n`n$(($todo | ForEach-Object { "$($_.Name): $($_.Path)" }) -join "`n")`n`nInstallers run silently, one after the other, without a reboot. The tool stops at the first failure."
    if (Test-DryRun) { $msg += "`n`n(DRY RUN - nothing will be changed)" }
    if (-not (Confirm-Action $msg 'Install prerequisites')) { Write-Log 'Cancelled.' WARN; return }
    foreach ($t in $todo) {
        [void](Install-MaintPrereq -Name $t.Name -Path $t.Path -Arguments $t.Args)
        if ($t.Key -eq 'NET' -and -not (Test-DryRun)) {
            Write-Log 'After the reboot: the .NET Framework 4.8.1 cumulative update only shows up in Windows Update after the reboot - run Windows Update again. The first boot after a .NET upgrade is slow (10-30 minutes): .NET recompiles its assemblies in the background.' WARN
        }
    }
    Invoke-MaintRebootPrompt
}

# Page file target: RAM >= 32 GB fixed 25 % of RAM; below that system-managed, or the fixed size given (MB).
# Lesson learned: 25 % (2048 MB) on an 8 GB VM exhausted the commit limit and froze it.
function Get-MaintPageFilePlan {
    param([Parameter(Mandatory)]$Info, [int]$PageFileMB)
    if ($Info.RamMB -ge 32768) { return [pscustomobject]@{ SizeMB = [int][math]::Round($Info.RamMB / 4); Note = '25 % of RAM (Exchange guidance)'; LowRam = $false } }
    if ($PageFileMB -gt 0) { return [pscustomobject]@{ SizeMB = $PageFileMB; Note = 'fixed size you gave'; LowRam = $true } }
    [pscustomobject]@{ SizeMB = 0; Note = 'system-managed'; LowRam = $true }
}

function Set-MaintPowerPlan { & powercfg.exe /setactive $script:MaintHighPerformance; if ($LASTEXITCODE) { throw "powercfg /setactive failed (exit code $LASTEXITCODE)." } }
function Set-MaintKeepAlive { New-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters' -Name KeepAliveTime -PropertyType DWord -Value $script:MaintKeepAlive -Force -ErrorAction Stop | Out-Null }
function Set-MaintPageFile {
    param([int]$SizeMB)   # 0 = system-managed
    $cs = Get-CimInstance -ClassName Win32_ComputerSystem
    if ($SizeMB -le 0) { Set-CimInstance -InputObject $cs -Property @{ AutomaticManagedPagefile = $true } -ErrorAction Stop; return }
    if ($cs.AutomaticManagedPagefile) { Set-CimInstance -InputObject $cs -Property @{ AutomaticManagedPagefile = $false } -ErrorAction Stop }
    $name = "$env:SystemDrive\pagefile.sys"
    $pf = @(Get-CimInstance -ClassName Win32_PageFileSetting | Where-Object { "$($_.Name)" -eq $name })[0]
    if (-not $pf) { $pf = New-CimInstance -ClassName Win32_PageFileSetting -Property @{ Name = $name; InitialSize = [uint32]$SizeMB; MaximumSize = [uint32]$SizeMB } -ErrorAction Stop }
    Set-CimInstance -InputObject $pf -Property @{ InitialSize = [uint32]$SizeMB; MaximumSize = [uint32]$SizeMB } -ErrorAction Stop
}

function Invoke-MaintTuning {
    param([hashtable]$Options)
    $me = Get-MaintLocalServer
    Assert-MaintMode -Server $me -What 'OS tuning'
    Assert-MaintChange
    $before = Get-MaintHostInfo
    $plan = Get-MaintPageFilePlan -Info $before -PageFileMB $Options.PageFileMB
    if ($plan.LowRam) { Write-Log "$me has $([math]::Round($before.RamMB / 1024, 1)) GB RAM - below Exchange's memory requirements. The 25 % page file is NOT applied (on 8 GB it froze the VM: commit limit exhausted); Health Checker will keep flagging the page file." WARN }
    $todo = @()
    if ($before.PowerPlan.Guid -ne $script:MaintHighPerformance) { $todo += @{ Text = "Power plan: $($before.PowerPlan.Name) -> High performance"; Do = { Set-MaintPowerPlan } } }
    if ($before.KeepAlive -ne $script:MaintKeepAlive) { $todo += @{ Text = "TCP KeepAliveTime: $(if ($null -eq $before.KeepAlive) { 'not set' } else { $before.KeepAlive }) -> $($script:MaintKeepAlive)"; Do = { Set-MaintKeepAlive } } }
    $sysPf = "$($before.SystemDrive)\pagefile.sys"
    $fixedNow = -not $before.PageFileAuto -and @($before.PageFiles | Where-Object { $_.Name -eq $sysPf -and $_.InitialSize -eq $plan.SizeMB -and $_.MaximumSize -eq $plan.SizeMB }).Count -eq 1
    $pfOk = if ($plan.SizeMB) { $fixedNow } else { $before.PageFileAuto }
    if (-not $pfOk) {
        $cur = if ($before.PageFileAuto) { 'system-managed' } else { (@($before.PageFiles | ForEach-Object { "$($_.Name) $($_.InitialSize)-$($_.MaximumSize) MB" }) -join ', ') }
        if ($plan.SizeMB) {
            $alloc = [int](@($before.PageFileUsage | Where-Object { $_.Name -eq $sysPf } | ForEach-Object AllocatedBaseSize) | Measure-Object -Sum).Sum
            $need = $plan.SizeMB - $alloc
            if ($need -gt 0 -and $before.SystemFreeMB - $need -lt 2048) { throw "Not enough free space on $($before.SystemDrive) for a $($plan.SizeMB) MB page file: $($before.SystemFreeMB) MB free, $need MB more needed and 2048 MB must stay free. Nothing was changed." }
        }
        $sizeMb = $plan.SizeMB
        $todo += @{ Text = "Page file: $cur -> $(if ($sizeMb) { "$sysPf fixed $sizeMb MB ($($plan.Note))" } else { 'system-managed' }) (takes effect after a reboot)"; Do = [scriptblock]::Create("Set-MaintPageFile -SizeMB $sizeMb") }
    }
    if (-not $todo) { Write-Log 'Power plan, KeepAliveTime and page file are already set - nothing to change.' OK }
    else {
        $msg = "Change on $me (maintenance mode)?`n`n$(($todo | ForEach-Object { $_.Text }) -join "`n")"
        if (Test-DryRun) { $msg += "`n`n(DRY RUN - nothing will be changed)" }
        if (-not (Confirm-Action $msg 'OS tuning')) { Write-Log 'Cancelled.' WARN; return }
        foreach ($t in $todo) { Invoke-Step $t.Text $t.Do }
    }
    [void](Write-MaintRows -Rows (Get-MaintHostRows -Info (Get-MaintHostInfo) -Server $me) -Title "$me after tuning")
    Invoke-MaintRebootPrompt
}

# Status / verify (read-only): what to expect depends on whether the server is in maintenance mode.
function Invoke-MaintStatus {
    param([hashtable]$Options)
    $topo = Get-MaintTopology -PartnerServer $Options.PartnerServer -DagName $Options.DagName
    $me = $topo.Server
    $inMaint = Test-MaintInMaintenance -Server $me
    $state = Get-MaintState
    Write-Log "$me is $(if ($inMaint) { 'IN maintenance mode' } else { 'not in maintenance mode' })$(if ($state) { "; state file from $($state.Entered), saved activation policy $($state.AutoActivationPolicy)" })." $(if ($inMaint) { 'WARN' } else { 'OK' })
    $rows = @(Get-MaintComponentRows -Server $me -InMaintenance:$inMaint) + @(Get-MaintQueueRow -Server $me)
    $stopped = @(Get-MaintStoppedServices)
    $rows += New-MaintRow $me $(if ($stopped) { 'WARN' } else { 'OK' }) 'Automatic Exchange services' $(if ($stopped) { "not running: $($stopped -join ', ')" } else { 'all running' })
    [void](Write-MaintRows -Rows $rows -Title "$me state")
    [void](Write-MaintRows -Rows (Get-MaintDagRows -Topo $topo -MaxQueueLength $Options.MaxQueueLength -InMaintenance:$inMaint) -Title 'DAG health')
    [void](Write-MaintRows -Rows (Get-MaintHostRows -Info (Get-MaintHostInfo) -Server $me) -Title "$me build and settings")
}

function Restart-MaintComputer { Restart-Computer -Force -ErrorAction Stop }

# Never reboots on its own: reports a pending reboot and asks.
function Invoke-MaintRebootPrompt {
    $p = @((Get-MaintHostInfo).PendingReboot)
    if (-not $p) { Write-Log 'No reboot pending.' OK; return }
    Write-Log "A reboot is pending ($($p -join ', '))." WARN
    if (Confirm-Action "A reboot is pending on $(Get-MaintLocalServer) ($($p -join ', ')).`n`nRestart now? The server stays in maintenance mode; after the restart run Windows Update, restart again, then Status and Exit.$(if (Test-DryRun) { "`n`n(DRY RUN - nothing will be changed)" })" 'Restart server') {
        Invoke-Step "Restart-Computer $(Get-MaintLocalServer)" { Restart-MaintComputer }
    }
    else { Write-Log 'Not restarted. Restart the server yourself when you are ready.' WARN }
}

function Write-MaintSummary {
    param([string]$Step)
    $f = @($script:MaintRows | Where-Object Status -eq 'FAIL'); $w = @($script:MaintRows | Where-Object Status -eq 'WARN')
    Write-Log ('Summary ({0} on {1}): {2} OK, {3} WARN, {4} FAIL{5}.' -f $Step, (Get-MaintLocalServer), @($script:MaintRows | Where-Object Status -eq 'OK').Count, $w.Count, $f.Count, $(if ($script:MaintExitCode -eq 2) { ' - the step STOPPED with an error' })) $(if ($f -or $script:MaintExitCode -eq 2) { 'ERROR' } elseif ($w) { 'WARN' } else { 'OK' })
    foreach ($r in $f + $w) { Write-Log ('  {0,-4} {1}  {2}: {3}' -f $r.Status, $r.Server, $r.Check, $r.Detail) $(if ($r.Status -eq 'FAIL') { 'ERROR' } else { 'WARN' }) }
}

# One step, from tab 8 or -Maintenance. Exit code: 0 = no FAIL, 1 = FAIL items, 2 = the step stopped with an error.
function Invoke-MaintStep {
    param([Parameter(Mandatory)][ValidateSet('PreFlight', 'Enter', 'Prereqs', 'Tuning', 'Status', 'Exit')][string]$Step, [Parameter(Mandatory)][hashtable]$Options)
    $script:MaintRows.Clear(); $script:MaintExitCode = 0
    Write-Log "Server maintenance: $Step on $(Get-MaintLocalServer) ($(if (Test-DryRun) { 'DRY RUN' } else { 'LIVE' }))."
    try {
        Assert-Exchange
        switch ($Step) {
            'PreFlight' { Invoke-MaintPreflight -Options $Options }
            'Enter' { Invoke-MaintEnter -Options $Options }
            'Prereqs' { Invoke-MaintPrereqs -Options $Options }
            'Tuning' { Invoke-MaintTuning -Options $Options }
            'Status' { Invoke-MaintStatus -Options $Options }
            'Exit' { Invoke-MaintExit -Options $Options }
        }
        if (@($script:MaintRows | Where-Object Status -eq 'FAIL')) { $script:MaintExitCode = 1 }
    }
    catch { $script:MaintExitCode = 2; throw }
    finally { Write-MaintSummary -Step $Step; Update-MaintStateText -Options $Options }
}

# Tab 8 fields -> the same options the -Maintenance parameters give.
function Get-MaintUiOptions {
    $u = $script:ui
    $pf = $u.MaintPageFileBox.Text.Trim()
    if ($pf -and $pf -notmatch '^\d+$') { throw 'Fixed page file size: a number of MB, or empty for system-managed.' }
    @{ PartnerServer = $u.MaintPartnerBox.Text.Trim(); DagName = $u.MaintDagBox.Text.Trim(); MaxQueueLength = 0; TimeoutMinutes = 15
        DotNetInstaller = $u.MaintDotNetBox.Text.Trim(); Vc2012Installer = $u.MaintVc2012Box.Text.Trim(); Vc2013Installer = $u.MaintVc2013Box.Text.Trim()
        PageFileMB = $(if ($pf) { [int]$pf } else { 0 }); Rebalance = [bool]$u.MaintRebalanceCheck.IsChecked }
}

function Select-MaintInstaller {
    param($Box, [string]$Filter)
    $dlg = New-Object Microsoft.Win32.OpenFileDialog
    $dlg.Filter = $Filter
    if ($dlg.ShowDialog($script:Window)) { $Box.Text = $dlg.FileName }
}

# Tab 8 status line: this server, its DAG and partner, in maintenance or not (after every step).
function Update-MaintStateText {
    param([hashtable]$Options)
    if (-not ($script:ui -and $script:ui.MaintStateText)) { return }
    $t = $script:ui.MaintStateText
    try {
        $topo = Get-MaintTopology -PartnerServer $Options.PartnerServer -DagName $Options.DagName
        $in = Test-MaintInMaintenance -Server $topo.Server
        $t.Text = "$($topo.Server)  |  DAG $($topo.Dag)  |  partner $($topo.PartnerFqdn)  |  $(if ($in) { 'IN MAINTENANCE MODE' } else { 'not in maintenance mode' })"
        $t.Foreground = $(if ($in) { 'DarkOrange' } else { 'DarkGreen' })
    }
    catch { $t.Text = "$(Get-MaintLocalServer)  |  state unknown: $($_.Exception.Message)"; $t.Foreground = 'Firebrick' }
}

# ---------------------------------------------------------------------------------------------
# Tool settings (%LOCALAPPDATA%\ExchangeCertTool\settings.json) and self-update from GitHub releases - tab 6
# The update is downloaded from the latest release, checked against the release's SHA-256 file, parsed, its
# version string checked and - if this copy is Authenticode-signed - its signature and signer compared.
# The previous script is kept as <script>.v<version>.bak. Never automatic in unattended runs.
# ---------------------------------------------------------------------------------------------
$script:SettingsFile = Join-Path $env:LOCALAPPDATA 'ExchangeCertTool\settings.json'

function Get-ToolSettings {
    $d = [ordered]@{ CheckUpdates = $true; SkipVersion = ''; ReportEndpoints = @(); ReportWarnDays = 30 }
    if (Test-Path -LiteralPath $script:SettingsFile) {
        try { foreach ($pp in (Get-Content -LiteralPath $script:SettingsFile -Raw | ConvertFrom-Json).PSObject.Properties) { $d[$pp.Name] = $pp.Value } }
        catch { Write-Log "Settings file $($script:SettingsFile) is unreadable - using defaults: $($_.Exception.Message)" WARN }
    }
    [pscustomobject]$d
}

function Save-ToolSettings {
    param([Parameter(Mandatory)]$Settings)
    New-Item -ItemType Directory -Path (Split-Path $script:SettingsFile) -Force | Out-Null
    $Settings | ConvertTo-Json | Set-Content -LiteralPath $script:SettingsFile -Encoding UTF8
}

function ConvertTo-ToolVersion {
    param([string]$Text)
    if ($Text -match '(\d+)\.(\d+)\.(\d+)') { return [version]::new([int]$Matches[1], [int]$Matches[2], [int]$Matches[3]) }
    $null
}

function Get-LatestRelease {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $r = Invoke-RestMethod -Uri "https://api.github.com/repos/$($script:UpdateRepo)/releases/latest" -Headers @{ 'User-Agent' = 'ExchangeCertTool'; Accept = 'application/vnd.github+json' } -UseBasicParsing -TimeoutSec 10 -ErrorAction Stop
    $asset = @($r.assets | Where-Object { $_.name -eq 'ExchangeCertTool.ps1' })[0]
    $sha = @($r.assets | Where-Object { $_.name -eq 'ExchangeCertTool.ps1.sha256' })[0]
    [pscustomobject]@{ Version = ConvertTo-ToolVersion "$($r.tag_name)"; Tag = "$($r.tag_name)"; Notes = "$($r.body)"; Page = "$($r.html_url)"
        Url = "$($asset.browser_download_url)"; ShaUrl = "$($sha.browser_download_url)" }
}

# Yes = update, No = later, Cancel = skip this version. Separate function so the tests can answer it.
function Show-UpdatePrompt {
    param([string]$Message)
    if (-not $script:Window -or $script:Unattended) { return 'No' }
    "$([System.Windows.MessageBox]::Show($script:Window, $Message, 'ExchangeCertTool update', [System.Windows.MessageBoxButton]::YesNoCancel, [System.Windows.MessageBoxImage]::Question))"
}

function Install-ToolUpdate {
    param([Parameter(Mandatory)]$Release)
    $work = Join-Path ([IO.Path]::GetTempPath()) ('ExchangeCertTool-update-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Path $work | Out-Null
    try {
        $new = Join-Path $work 'ExchangeCertTool.ps1'; $shaFile = Join-Path $work 'ExchangeCertTool.ps1.sha256'
        Write-Log "Downloading $($Release.Url)"
        Invoke-WebRequest -Uri $Release.Url -OutFile $new -UseBasicParsing -TimeoutSec 60 -ErrorAction Stop
        Invoke-WebRequest -Uri $Release.ShaUrl -OutFile $shaFile -UseBasicParsing -TimeoutSec 30 -ErrorAction Stop
        $expected = if ((Get-Content -LiteralPath $shaFile -Raw) -match '([0-9A-Fa-f]{64})') { $Matches[1].ToUpperInvariant() } else { '' }
        $actual = (Get-FileHash -LiteralPath $new -Algorithm SHA256).Hash.ToUpperInvariant()
        if (-not $expected -or $expected -ne $actual) { throw "SHA-256 mismatch (expected '$expected', got $actual). The download was NOT installed." }
        $perr = $null; [void][System.Management.Automation.Language.Parser]::ParseFile($new, [ref]$null, [ref]$perr)
        if ($perr.Count) { throw "The downloaded script does not parse ($($perr[0].Message)). It was NOT installed." }
        $text = Get-Content -LiteralPath $new -Raw
        if ($text -notmatch "\`$script:ToolVersion = '(\d+\.\d+\.\d+)'" -or (ConvertTo-ToolVersion $Matches[1]) -ne $Release.Version) { throw "The downloaded script is not version $($Release.Version). It was NOT installed." }
        $curSig = Get-AuthenticodeSignature -LiteralPath $script:ToolPath
        if ("$($curSig.Status)" -eq 'Valid') {
            $newSig = Get-AuthenticodeSignature -LiteralPath $new
            if ("$($newSig.Status)" -ne 'Valid' -or "$($newSig.SignerCertificate.Subject)" -ne "$($curSig.SignerCertificate.Subject)") {
                throw "This copy is signed by $($curSig.SignerCertificate.Subject), but the download is not validly signed by the same signer (status $($newSig.Status)). It was NOT installed."
            }
        }
        $backup = "$($script:ToolPath).v$($script:ToolVersion).bak"
        Copy-Item -LiteralPath $script:ToolPath -Destination $backup -Force
        Copy-Item -LiteralPath $new -Destination $script:ToolPath -Force
        $script:UpdateInstalled = "$($Release.Version)"   # a second check in this session must not overwrite the .bak
        Write-Log "Updated $($script:ToolPath) from $($script:ToolVersion) to $($Release.Version) (SHA-256 $actual verified). Previous version kept as $backup." OK
        Write-Log "Rollback: Copy-Item -LiteralPath '$backup' -Destination '$($script:ToolPath)' -Force" CMD
    }
    finally { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
}

function Invoke-UpdateCheck {
    param([switch]$Startup)
    if ($script:UpdateInstalled) {
        Write-Log "Version $($script:UpdateInstalled) is already installed in $($script:ToolPath) - restart the tool to use it." WARN
        if (-not $Startup) { Show-InfoBox "Version $($script:UpdateInstalled) is already installed. Close the tool and start it again." 'Check for updates' }
        return
    }
    $rel = $null
    try { $rel = Get-LatestRelease }
    catch {
        if ($Startup) { Write-Log "Update check skipped (GitHub not reachable: $($_.Exception.Message))."; return }
        throw "Could not check for updates on GitHub: $($_.Exception.Message)"
    }
    $cur = ConvertTo-ToolVersion $script:ToolVersion
    if (-not $rel.Version -or $rel.Version -le $cur) {
        Write-Log "ExchangeCertTool $($script:ToolVersion) is the latest version." OK
        if (-not $Startup) { Show-InfoBox "ExchangeCertTool $($script:ToolVersion) is the latest version." 'Check for updates' }
        return
    }
    $settings = Get-ToolSettings
    if ($Startup -and "$($settings.SkipVersion)" -eq "$($rel.Version)") { Write-Log "Version $($rel.Version) is available ($($rel.Page)); you chose to skip it."; return }
    if (-not $rel.Url -or -not $rel.ShaUrl) { Write-Log "Version $($rel.Version) is available at $($rel.Page), but the release has no ExchangeCertTool.ps1 + .sha256 files - download it by hand." WARN; return }
    $notes = "$($rel.Notes)".Trim(); if ($notes.Length -gt 1500) { $notes = $notes.Substring(0, 1500) + ' ...' }
    Write-Log "ExchangeCertTool $($rel.Version) is available (this is $($script:ToolVersion)): $($rel.Page)" WARN
    $msg = "ExchangeCertTool $($rel.Version) is available (you have $($script:ToolVersion)).`n`n$notes`n`n" +
    "Update now? The tool downloads it from GitHub, checks its SHA-256, that it parses and its version$(if ("$((Get-AuthenticodeSignature -LiteralPath $script:ToolPath).Status)" -eq 'Valid') { ' and signature' }), keeps this version as a .bak file next to the script and restarts.`n`n" +
    "Yes = update now     No = remind me next time     Cancel = skip this version"
    switch (Show-UpdatePrompt $msg) {
        'Yes' {
            Install-ToolUpdate -Release $rel
            if ($script:Window -and -not $script:Unattended) {
                Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList @('-NoProfile', '-STA', '-ExecutionPolicy', 'Bypass', '-File', "`"$($script:ToolPath)`"") | Out-Null
                $script:Window.Close()
            }
        }
        'Cancel' { $settings.SkipVersion = "$($rel.Version)"; Save-ToolSettings $settings; Write-Log "Version $($rel.Version) skipped. ""Check for updates"" on tab 6 still offers it." }
        default { Write-Log 'Update postponed.' }
    }
}

# ---------------------------------------------------------------------------------------------
# Certificate expiry report - tab 6 and -Report (scheduled task, e-mail)
# Covers every certificate in use: Exchange certificates with services, the Auth certificate (current/next),
# what each server and each extra endpoint (load balancer, Edge, ...) really serves, and connector pins.
# ---------------------------------------------------------------------------------------------
$script:ReportTaskName = 'ExchangeCertTool certificate report'

# All mailbox servers into $script:State.Servers without the window (for -Report).
function Initialize-ServerState {
    $script:State.Servers = @{}
    foreach ($s in @(Get-ExchangeServer | Where-Object { "$($_.ServerRole)" -match 'Mailbox' } | Sort-Object Name)) {
        $script:State.Servers["$($s.Name)"] = @{ Fqdn = "$($s.Fqdn)"; Version = "$($s.AdminDisplayVersion)"; InternalTransportThumb = $null }
    }
}

function Get-ExpiryStatus {
    param([Nullable[int]]$Days, [int]$WarnDays)
    if ($null -eq $Days) { 'WARN' } elseif ($Days -lt 0) { 'EXPIRED' } elseif ($Days -le 7) { 'CRITICAL' } elseif ($Days -le $WarnDays) { 'WARN' } else { 'OK' }
}

function Get-ExpiryReport {
    param([int]$WarnDays = 30, [string[]]$Endpoints)
    $rows = New-Object System.Collections.Generic.List[object]
    $now = Get-Date
    $add = {
        param([string]$Item, [string]$Where, $NotAfter, [string]$Note, [int]$Warn = $WarnDays, [string]$Status)
        $days = if ($NotAfter) { [int][math]::Floor(([datetime]$NotAfter - $now).TotalDays) } else { $null }
        if (-not $Status) { $Status = Get-ExpiryStatus -Days $days -WarnDays $Warn }
        $rows.Add([pscustomobject]@{ Status = $Status; DaysLeft = $days; Expires = $(if ($NotAfter) { ([datetime]$NotAfter).ToString('yyyy-MM-dd') } else { '' }); Item = $Item; Where = $Where; Note = $Note })
    }
    $servers = @($script:State.Servers.Keys | Sort-Object)
    $auth = $null
    try { $auth = Get-AuthConfig -ErrorAction Stop } catch { & $add 'Auth certificate' '(organization)' $null "Get-AuthConfig failed: $($_.Exception.Message)" -Status 'WARN' }
    $cur = "$($auth.CurrentCertificateThumbprint)"; $next = "$($auth.NextCertificateThumbprint)"
    $seen = [ordered]@{}; $installed = @{}
    foreach ($s in $servers) {
        try { $certs = @(Get-ExchangeCertificate -Server $s -ErrorAction Stop) }
        catch { & $add 'Exchange certificates' $s $null "Get-ExchangeCertificate failed: $($_.Exception.Message)" -Status 'WARN'; continue }
        foreach ($c in $certs) {
            $t = "$($c.Thumbprint)"
            $key = (ConvertTo-NormalizedDn "$($c.Issuer)") + '|' + (ConvertTo-NormalizedDn "$($c.Subject)")
            if (-not $installed.ContainsKey($key)) { $installed[$key] = New-Object System.Collections.Generic.List[object] }
            $installed[$key].Add($c)
            $svc = @(Get-ServiceList $c)
            $role = if ($t -and $t -eq $cur) { 'Auth certificate (current)' } elseif ($t -and $t -eq $next) { 'Auth certificate (next)' } else { '' }
            if (-not $role -and ("$($c.IsSelfSigned)" -eq 'True' -or -not $svc)) { continue }   # Exchange's own self-signed ones; unused ones
            if (-not $seen.Contains($t)) { $seen[$t] = @{ Cert = $c; Role = $role; Servers = New-Object System.Collections.Generic.List[string]; Svc = ($svc -join ',') } }
            $seen[$t].Servers.Add($s)
        }
    }
    foreach ($t in $seen.Keys) {
        $e = $seen[$t]
        $item = if ($e.Role) { $e.Role } else { "$($e.Cert.Subject)" }
        & $add $item ($e.Servers -join ', ') $e.Cert.NotAfter "$t$(if ($e.Svc) { "; $($e.Svc)" })" -Warn $(if ($e.Role) { 60 } else { $WarnDays })
    }
    if ($auth -and -not $cur) { & $add 'Auth certificate' '(organization)' $null 'No Auth certificate is configured (Get-AuthConfig).' -Status 'CRITICAL' }
    elseif ($cur -and -not @($seen.Keys | Where-Object { $_ -eq $cur })) { & $add 'Auth certificate (current)' '(organization)' $null "$cur is not installed on any mailbox server." -Status 'CRITICAL' }

    # Connector and hybrid pins: the pinned certificate must be installed and valid.
    $pins = New-Object System.Collections.Generic.List[object]
    try { foreach ($c in @(Get-SendConnector -ErrorAction Stop)) { if ("$($c.TlsCertificateName)") { $pins.Add(@("Send connector $($c.Identity)", "$($c.TlsCertificateName)")) } } } catch { }
    foreach ($s in $servers) { try { foreach ($c in @(Get-ReceiveConnector -Server $s -ErrorAction Stop)) { if ("$($c.TlsCertificateName)") { $pins.Add(@("Receive connector $($c.Identity)", "$($c.TlsCertificateName)")) } } } catch { } }
    $hc = Get-HybridConfigSafe
    if ($hc -and "$($hc.TlsCertificateName)") { $pins.Add(@('Hybrid configuration', "$($hc.TlsCertificateName)")) }
    foreach ($pin in $pins) {
        if ($pin[1] -notmatch '^<I>(.*)<S>(.*)$') { continue }
        $key = (ConvertTo-NormalizedDn $Matches[1]) + '|' + (ConvertTo-NormalizedDn $Matches[2]); $subj = $Matches[2]
        $match = @($installed[$key] | Where-Object { $_ } | Sort-Object { [datetime]$_.NotAfter } -Descending)
        if (-not $match) { & $add $pin[0] '' $null "Pinned to $subj, which is not installed on any mailbox server: STARTTLS with this connector fails." -Status 'CRITICAL' }
        else { & $add $pin[0] '' $match[0].NotAfter "Pinned to $subj ($($match[0].Thumbprint))" }
    }

    # What is really served.
    $targets = New-Object System.Collections.Generic.List[string]
    foreach ($s in $servers) { $f = Get-ServerFqdn $s; $targets.Add("${f}:443"); $targets.Add("${f}:25") }
    foreach ($e in @($Endpoints | Where-Object { "$_".Trim() })) { $e = "$e".Trim(); if ($e -notmatch ':\d+$') { $e += ':443' }; $targets.Add($e) }
    foreach ($tg in $targets) {
        $h = $tg -replace ':\d+$', ''; $port = [int]($tg -replace '^.*:', '')
        try {
            $r = Get-RemoteTlsCertificate -HostName $h -Port $port -StartTls:($port -in 25, 587) -TimeoutMs 10000
            & $add "Served on ${h}:$port" '' $r.NotAfter "$($r.Subject) ($($r.Thumbprint))"
        }
        catch { & $add "Served on ${h}:$port" '' $null "No TLS answer: $($_.Exception.Message)" -Status 'WARN' }
    }
    , $rows.ToArray()
}

function Get-ReportLevel {
    param([object[]]$Rows)
    if (@($Rows | Where-Object { $_.Status -in 'EXPIRED', 'CRITICAL' }).Count) { 'CRITICAL' } elseif (@($Rows | Where-Object { $_.Status -eq 'WARN' }).Count) { 'WARNING' } else { 'OK' }
}

function Write-ExpiryReport {
    param([object[]]$Rows, [int]$WarnDays)
    $level = Get-ReportLevel $Rows
    Write-Log ("Certificate report: {0} - {1} item(s), {2} problem(s); warning below {3} days (60 for the Auth certificate)." -f $level, @($Rows).Count, @($Rows | Where-Object { $_.Status -ne 'OK' }).Count, $WarnDays) $(switch ($level) { 'OK' { 'OK' } 'WARNING' { 'WARN' } default { 'ERROR' } })
    foreach ($r in @($Rows | Sort-Object @{ Expression = { switch ($_.Status) { 'EXPIRED' { 0 } 'CRITICAL' { 1 } 'WARN' { 2 } default { 3 } } } }, DaysLeft)) {
        $line = '  {0,-8} {1,6} {2,-10}  {3}{4}  {5}' -f $r.Status, $(if ($null -ne $r.DaysLeft) { "$($r.DaysLeft)d" } else { '' }), $r.Expires, $r.Item, $(if ($r.Where) { " [$($r.Where)]" } else { '' }), $r.Note
        Write-Log $line $(switch ($r.Status) { 'OK' { 'INFO' } 'WARN' { 'WARN' } default { 'ERROR' } })
    }
    $level
}

function Get-ReportOptions {
    $wd = 0
    if (-not [int]::TryParse($script:ui.ReportWarnDaysBox.Text.Trim(), [ref]$wd) -or $wd -lt 1 -or $wd -gt 365) { throw "Warn days '$($script:ui.ReportWarnDaysBox.Text)' must be a number from 1 to 365." }
    $eps = @($script:ui.ReportEndpointsBox.Text -split '[,;\s]+' | Where-Object { $_ })
    foreach ($e in $eps) { if ($e -notmatch '^[A-Za-z0-9.-]+(:\d{1,5})?$') { throw "'$e' is not host or host:port." } }
    [pscustomobject]@{ WarnDays = $wd; Endpoints = $eps }
}

function Invoke-ExpiryReportUi {
    Assert-Exchange
    $o = Get-ReportOptions
    $s = Get-ToolSettings; $s.ReportEndpoints = $o.Endpoints; $s.ReportWarnDays = $o.WarnDays; Save-ToolSettings $s
    Write-Log "Certificate report (read-only): $(@($script:State.Servers.Keys).Count) server(s)$(if ($o.Endpoints) { ", extra endpoints $($o.Endpoints -join ', ')" })..."
    $rows = Get-ExpiryReport -WarnDays $o.WarnDays -Endpoints $o.Endpoints
    $level = Write-ExpiryReport -Rows $rows -WarnDays $o.WarnDays
    $bad = @($rows | Where-Object { $_.Status -ne 'OK' })
    $txt = "Result: $level ($(@($rows).Count) items checked)."
    if ($bad) { $txt += "`n`n" + (($bad | Select-Object -First 15 | ForEach-Object { "$($_.Status): $($_.Item)$(if ($_.Where) { " [$($_.Where)]" }) - $(if ($_.Expires) { "expires $($_.Expires) ($($_.DaysLeft) days)" } else { $_.Note })" }) -join "`n") }
    $txt += "`n`nThe full list is in the log. Nothing was changed."
    Show-InfoBox $txt 'Certificate report' $(if ($level -eq 'OK') { 'Information' } else { 'Warning' })
}

function Get-ReportTaskArguments {
    param([int]$WarnDays, [string[]]$Endpoints, [string[]]$NotifyTo, [switch]$OnlyProblems, [string]$LogDir)
    $a = @('-NoProfile', '-STA', '-ExecutionPolicy', 'Bypass', '-File', "`"$script:ToolPath`"", '-Report', '-WarnDays', "$WarnDays")
    if (@($Endpoints).Count) { $a += '-ReportEndpoints'; $a += (@($Endpoints) -join ',') }
    if ($OnlyProblems) { $a += '-ReportOnlyProblems' }
    if (@($NotifyTo).Count) { $a += '-NotifyTo'; $a += (@($NotifyTo) -join ',') }
    if ($LogDir) { $a += '-LogDirectory'; $a += "`"$LogDir`"" }
    $a -join ' '
}

function New-ReportTask {
    $o = Get-ReportOptions
    $time = $script:ui.ReportTimeBox.Text.Trim(); $at = [datetime]::MinValue
    if (-not [datetime]::TryParseExact($time, 'HH:mm', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$at)) { throw "Time '$time' is not HH:mm (for example 07:00)." }
    $mails = @($script:ui.ReportNotifyBox.Text -split '[,;\s]+' | Where-Object { $_ })
    if (-not $mails) { throw 'Enter at least one e-mail address for the report.' }
    foreach ($m in $mails) { if ($m -notmatch '^[^@\s]+@[^@\s]+\.[^@\s]+$') { throw "'$m' is not an e-mail address." } }
    $only = [bool]$script:ui.ReportOnlyProblemsCheck.IsChecked
    $taskArgs = Get-ReportTaskArguments -WarnDays $o.WarnDays -Endpoints $o.Endpoints -NotifyTo $mails -OnlyProblems:$only -LogDir (Split-Path $script:LogFile)
    $me = "$env:USERDOMAIN\$env:USERNAME"
    $existing = Get-ScheduledTask -TaskName $script:ReportTaskName -ErrorAction SilentlyContinue
    $msg = "$(if ($existing) { 'Replace' } else { 'Create' }) the scheduled task '$($script:ReportTaskName)'?`n`n  When: daily at $($at.ToString('HH:mm')), as $me (password asked next), highest privileges`n  Arguments: $taskArgs`n`n" +
    "It only reads: certificates, the Auth certificate, connector pins and what each server and endpoint serves, and e-mails $($mails -join ', ') $(if ($only) { 'when something expires within ' + $o.WarnDays + ' days or is wrong' } else { 'every day' })."
    if (Test-DryRun) { $msg += "`n`n(DRY RUN - nothing will be changed)" }
    if (-not (Confirm-Action $msg 'Certificate report task')) { Write-Log 'Cancelled.' WARN; return }
    Invoke-Step "Register-ScheduledTask -TaskName '$($script:ReportTaskName)' -User $me -Password <asked, not logged> -RunLevel Highest -Trigger (daily $($at.ToString('HH:mm'))) -Action powershell.exe $taskArgs" {
        Register-RenewTask -Name $script:ReportTaskName -Arguments $taskArgs -At $at -Description 'Daily certificate expiry report (ExchangeCertTool -Report). Read-only. Created by ExchangeCertTool.'
        Write-Log "Scheduled task '$($script:ReportTaskName)' $(if ($existing) { 'replaced' } else { 'created' }). Start it once in Task Scheduler to receive a test e-mail$(if ($only) { ' (only if there is a problem)' })." OK
    }
}

# -Report: read-only, no window. Exit code 0 = all OK, 1 = something expires soon or is wrong, 2 = the report failed.
function Invoke-ExpiryReportRun {
    $script:Unattended = $true
    $script:ReportExitCode = 2; $level = 'FAILED'
    try {
        Assert-Exchange
        Initialize-ServerState
        $eps = @($ReportEndpoints | ForEach-Object { "$_" -split '[,;\s]+' } | Where-Object { $_ })
        Write-Log "Certificate report for $(@($script:State.Servers.Keys).Count) mailbox server(s)$(if ($eps) { " and $($eps -join ', ')" }); warning below $WarnDays days."
        $rows = Get-ExpiryReport -WarnDays $WarnDays -Endpoints $eps
        $level = Write-ExpiryReport -Rows $rows -WarnDays $WarnDays
        try { $rel = Get-LatestRelease; if ($rel.Version -and $rel.Version -gt (ConvertTo-ToolVersion $script:ToolVersion)) { Write-Log "ExchangeCertTool $($rel.Version) is available (this is $($script:ToolVersion)): $($rel.Page). Update from the GUI, tab 6." WARN } } catch { }
        $script:ReportExitCode = if ($level -eq 'OK') { 0 } else { 1 }
    }
    catch { Write-Log "Certificate report failed: $($_.Exception.Message)" ERROR }
    if (-not ($ReportOnlyProblems -and $level -eq 'OK')) { Send-RenewalReport -Subject "[ExchangeCertTool] Certificate report: $level on $env:COMPUTERNAME" }
    else { Write-Log 'All OK - no e-mail (-ReportOnlyProblems).' }
}

# ---------------------------------------------------------------------------------------------
# Scheduled task for -Renew - tab 1b. Runs as the current user: renewal.json, the Posh-ACME account and the
# Cloudflare token are stored in this user's profile and encrypted for this user. The password goes to Task
# Scheduler only (needed to run whether the user is logged on or not, with network access to the other servers).
# ---------------------------------------------------------------------------------------------
$script:RenewTaskName = 'ExchangeCertTool renewal'

function Get-RenewTaskArguments {
    param([switch]$Live, [switch]$ForceRenew, [switch]$RemoveOld, [string[]]$NotifyTo, [string]$LogDir)
    $a = @('-NoProfile', '-STA', '-ExecutionPolicy', 'Bypass', '-File', "`"$script:ToolPath`"", '-Renew')
    if ($Live) { $a += '-Live' }
    if ($ForceRenew) { $a += '-ForceRenew' }
    if ($RemoveOld) { $a += '-RemoveOld' }
    if (@($NotifyTo).Count) { $a += '-NotifyTo'; $a += (@($NotifyTo) -join ',') }
    if ($LogDir) { $a += '-LogDirectory'; $a += "`"$LogDir`"" }
    $a -join ' '
}

function Get-RenewTaskOptions {
    $time = $script:ui.LeTaskTimeBox.Text.Trim()
    $at = [datetime]::MinValue
    if (-not [datetime]::TryParseExact($time, 'HH:mm', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$at)) { throw "Time '$time' is not HH:mm (for example 03:00)." }
    $mails = @($script:ui.LeTaskNotifyBox.Text -split '[,;\s]+' | Where-Object { $_ })
    foreach ($m in $mails) { if ($m -notmatch '^[^@\s]+@[^@\s]+\.[^@\s]+$') { throw "'$m' is not an e-mail address." } }
    [pscustomobject]@{ At = $at; NotifyTo = $mails; RemoveOld = [bool]$script:ui.LeTaskRemoveOldCheck.IsChecked }
}

function Get-RenewTaskCredential {
    if ($script:RenewTaskCred) { return $script:RenewTaskCred }   # kept in memory for this session only
    $me = "$env:USERDOMAIN\$env:USERNAME"
    $c = Get-Credential -UserName $me -Message "Password of $me for the scheduled task. It must run as this user (the tool's settings and secrets are encrypted for it). The password goes to Windows Task Scheduler only - this tool never logs or saves it."
    if (-not $c) { throw 'Cancelled - no password entered.' }
    $u = "$($c.UserName)"; if ($u -notmatch '\\') { $u = "$env:USERDOMAIN\$u" }
    if ($u -ne $me) { throw "The task must run as $me (the user that saved the renewal settings), not $u." }
    $script:RenewTaskCred = $c
    $c
}

function Register-RenewTask {
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Arguments, $At, [string]$Description)
    $cred = Get-RenewTaskCredential
    $me = "$env:USERDOMAIN\$env:USERNAME"
    $action = New-ScheduledTaskAction -Execute (Join-Path $PSHOME 'powershell.exe') -Argument $Arguments -WorkingDirectory (Split-Path $script:ToolPath)
    $set = New-ScheduledTaskSettingsSet -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Hours 2) -MultipleInstances IgnoreNew
    $p = @{ TaskName = $Name; Action = $action; Settings = $set; RunLevel = 'Highest'; User = $me; Password = $cred.GetNetworkCredential().Password; Description = $Description; Force = $true; ErrorAction = 'Stop' }
    if ($At) { $p.Trigger = New-ScheduledTaskTrigger -Daily -At $At }
    try { Register-ScheduledTask @p | Out-Null }
    catch { if ("$($_.Exception.Message)" -match 'password|logon|user name') { $script:RenewTaskCred = $null }; throw }
    finally { $p.Password = $null }
}

function New-RenewTask {
    $settings = Get-RenewalProfile
    $o = Get-RenewTaskOptions
    $taskArgs = Get-RenewTaskArguments -Live -RemoveOld:$o.RemoveOld -NotifyTo $o.NotifyTo -LogDir (Split-Path $script:LogFile)
    $me = "$env:USERDOMAIN\$env:USERNAME"
    $existing = Get-ScheduledTask -TaskName $script:RenewTaskName -ErrorAction SilentlyContinue
    $msg = "$(if ($existing) { 'Replace' } else { 'Create' }) the scheduled task '$($script:RenewTaskName)'?`n`n" +
    "  When: daily at $($o.At.ToString('HH:mm')), whether $me is logged on or not, highest privileges`n" +
    "  Program: $(Join-Path $PSHOME 'powershell.exe')`n  Arguments: $taskArgs`n`n" +
    "It renews when the IIS certificate has fewer than 30 days left, with the settings saved on $($settings.Saved) ($(@($settings.Names) -join ', '); servers $(@($settings.Servers) -join ', ')). Windows asks for the password of $me next.`n`nAfterwards click 'Test the task'."
    if (Test-DryRun) { $msg += "`n`n(DRY RUN - nothing will be changed)" }
    if (-not (Confirm-Action $msg 'Scheduled renewal task')) { Write-Log 'Cancelled.' WARN; return }
    $desc = 'Renews the Exchange certificate (ExchangeCertTool -Renew). Created by ExchangeCertTool.'
    Invoke-Step "Register-ScheduledTask -TaskName '$($script:RenewTaskName)' -User $me -Password <asked, not logged> -RunLevel Highest -Trigger (daily $($o.At.ToString('HH:mm'))) -Action powershell.exe $taskArgs" {
        Register-RenewTask -Name $script:RenewTaskName -Arguments $taskArgs -At $o.At -Description $desc
        Write-Log "Scheduled task '$($script:RenewTaskName)' $(if ($existing) { 'replaced' } else { 'created' }). Run 'Test the task' once to prove it works in the task's context." OK
    }
}

# One-off DRY RUN of the renewal through Task Scheduler (same user, same command without -Live, plus -ForceRenew):
# proves the task can start the script, load Exchange, read the renewal settings and secrets - changes nothing.
function Test-RenewTask {
    $null = Get-RenewalProfile
    $name = "$($script:RenewTaskName) (test)"
    $logDir = Split-Path $script:LogFile
    $taskArgs = Get-RenewTaskArguments -ForceRenew -LogDir $logDir
    $me = "$env:USERDOMAIN\$env:USERNAME"
    $msg = "Test the renewal as a scheduled task now?`n`nThe tool registers a temporary task '$name' as $me (password asked), starts it, waits up to 10 minutes, shows its log here and deletes the temporary task.`n`n  Arguments: $taskArgs`n`n" +
    'It runs WITHOUT -Live: nothing is requested from the CA and nothing changes in Exchange (this also works with Dry run on). -ForceRenew makes it go through the steps even when the certificate is not due.'
    if (-not (Confirm-Action $msg 'Test the renewal task')) { Write-Log 'Cancelled.' WARN; return }
    $start = (Get-Date).AddSeconds(-2)
    Write-Log "Register-ScheduledTask -TaskName '$name' -User $me -Password <not logged> (no trigger); Start-ScheduledTask" CMD
    Register-RenewTask -Name $name -Arguments $taskArgs -Description 'Temporary test of the ExchangeCertTool renewal task (dry run).'
    try {
        Start-ScheduledTask -TaskName $name -ErrorAction Stop
        Write-Log "Started '$name' - waiting for it to finish (up to 10 minutes)..."
        $deadline = (Get-Date).AddMinutes(10); $info = $null
        do {
            Wait-Ui 3
            $info = Get-ScheduledTaskInfo -TaskName $name -ErrorAction Stop
            $state = "$((Get-ScheduledTask -TaskName $name -ErrorAction Stop).State)"
            $done = $info.LastRunTime -and ([datetime]$info.LastRunTime -ge $start) -and $state -notin 'Running', 'Queued'
        } until ($done -or (Get-Date) -gt $deadline)
        if (-not $done) { try { Stop-ScheduledTask -TaskName $name -ErrorAction Stop } catch { }; Write-Log 'The test task did not finish within 10 minutes - stopped.' ERROR }
        $code = [int64]$info.LastTaskResult
        $log = Get-ChildItem -LiteralPath $logDir -Filter 'CertRenew_*.log' -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -ge $start } | Sort-Object LastWriteTime | Select-Object -Last 1
        if ($log) {
            Write-Log "--- Log of the test run: $($log.FullName) ---"
            foreach ($l in @(Get-Content -LiteralPath $log.FullName -Tail 40)) { Write-Log "  | $l" }
            Write-Log '--- end of the test run log ---'
        }
        else { Write-Log "The test run wrote no log to $logDir - the task could not start the script (check the path, that $me may log on as a batch job, and the execution policy)." ERROR }
        if ($done -and $code -eq 0 -and $log) { Write-Log "Test passed: the scheduled task runs as $me, loads Exchange and the renewal settings (exit code 0). The real task runs the same command with -Live." OK }
        elseif ($done) { Write-Log ('Test FAILED: exit code {0} (0x{0:X}). See the log above.' -f $code) ERROR }
    }
    finally {
        try { Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction Stop; Write-Log "Temporary task '$name' deleted." }
        catch { Write-Log "Could not delete the temporary task '$name': $($_.Exception.Message) - delete it in Task Scheduler." WARN }
    }
}

# Runs the GUI steps without the GUI. Sets $script:RenewExitCode: 0 = done or nothing to do, 1 = failed.
function Invoke-UnattendedRenewal {
    $script:Unattended = $true
    $script:RenewExitCode = 1
    $result = 'FAILED'
    try {
        Assert-Exchange
        $settings = Get-RenewalProfile
        New-MainWindow
        Register-UiEvents
        $ui = $script:ui
        $ui.DryRunCheck.IsChecked = -not $Live
        Write-Log ('Unattended renewal ({0}) for {1}; settings saved {2} by {3}.' -f $(if ($Live) { 'LIVE' } else { 'DRY RUN - add -Live to make changes' }), (@($settings.Names) -join ', '), $settings.Saved, $settings.User)

        Update-ServerList
        if (@($settings.Servers).Count) {
            $ui.ServerList.SelectedItems.Clear()
            foreach ($s in @($settings.Servers)) {
                if ($ui.ServerList.Items -contains $s) { [void]$ui.ServerList.SelectedItems.Add($s) } else { Write-Log "Server $s from the renewal settings is no longer a mailbox server - skipped." WARN }
            }
            foreach ($s in @($ui.ServerList.Items | Where-Object { $_ -notin @($settings.Servers) })) { Write-Log "Mailbox server $s is not in the renewal settings - it does not get the new certificate. Renew once in the GUI with all servers selected to include it." WARN }
        }
        if (-not @(Get-SelectedServers).Count) { throw 'None of the servers in the renewal settings exists.' }
        Update-Inventory
        $oldIis = @(Get-CurrentIisCertificates)
        if ($oldIis) {
            $days = [int][math]::Floor((($oldIis | ForEach-Object { [datetime]$_.NotAfter } | Measure-Object -Minimum).Minimum - (Get-Date)).TotalDays)
            Write-Log "Current IIS certificate(s): $(($oldIis | ForEach-Object { "$($_.Thumbprint) ($($_.Subject), exp $(([datetime]$_.NotAfter).ToString('yyyy-MM-dd')))" }) -join '; '). $days day(s) left."
            if (-not $ForceRenew -and $days -ge $RenewDays) {
                Write-Log "More than $RenewDays days left - nothing to do. (-ForceRenew renews anyway.)" OK
                $result = 'NOTNEEDED'; $script:RenewExitCode = 0; return
            }
        }
        else { Write-Log 'No CA-issued certificate is bound to IIS on the selected servers - requesting one.' WARN }

        # A certificate that an earlier run issued but did not finish installing (e.g. import failed) is reused, so
        # repeated failures do not use up the CA's rate limits (Let's Encrypt: 5 identical certificates per week).
        # Never the certificate that is already on IIS: with -ForceRenew it has more than -RenewDays left, and
        # "renewing" to it would change nothing. Without a known thumbprint, -ForceRenew does not reuse at all.
        $first = "$(@($settings.Names)[0])"
        $onIis = @($oldIis | ForEach-Object { "$($_.Thumbprint)" })
        Reset-Validation   # start from nothing: only a certificate validated in this run may be installed
        $reuse = @(Find-AcmeSavedCertificates | Where-Object {
                $_.MainDomain -eq $first -and $_.Server -notmatch 'stag|test|preprod' -and $_.Expires -and ($_.Expires - (Get-Date)).TotalDays -gt $RenewDays -and
                $(if ($_.Thumbprint) { $onIis -notcontains $_.Thumbprint } else { -not $ForceRenew }) } |
            Sort-Object Written -Descending | Select-Object -First 1)
        if ($reuse) {
            Write-Log "Reusing the certificate Posh-ACME issued on $($reuse[0].Written.ToString('yyyy-MM-dd HH:mm')) (expires $($reuse[0].Expires.ToString('yyyy-MM-dd'))): $($reuse[0].Path)" OK
            $ui.PfxPathBox.Text = $reuse[0].Path
            $ui.PfxPasswordBox.Password = $reuse[0].Password
            try { $null = Invoke-ValidatePfx } catch { Write-Log "The saved certificate could not be validated: $($_.Exception.Message)" WARN }
            if ($script:State.Validated -and $onIis -contains $script:State.NewThumb) {
                Write-Log "The saved certificate $($script:State.NewThumb) is the one already on IIS - not reused." WARN
                Reset-Validation
            }
            if (-not $script:State.Validated) { Write-Log 'The saved certificate is not usable - requesting a new one.' WARN }
        }
        if (-not $script:State.Validated) {
            Set-RenewalUi -Settings $settings
            $null = Start-LeRequest
            if (-not $Live) { Write-Log 'Dry run: stopped after the ACME step (nothing was requested). Steps A, B, C, Verify and removal run with -Live.' OK; $result = 'DRYRUN'; $script:RenewExitCode = 0; return }
        }
        if (-not $script:State.Validated) { throw 'The new certificate did not pass validation - see the log above.' }
        $blockers = @(Get-RenewalBlockers -OldIis $oldIis)
        if ($blockers) { throw "Stopped before changing Exchange: $($blockers -join ' | ')" }

        # Keep the decisions made in the GUI: only connectors pinned to the old certificate change (Step C);
        # POP/IMAP only if the old certificate served them.
        $ui.PinFrontendCheck.IsChecked = $false
        $ui.PinClientCheck.IsChecked = $false
        $oldThumbs = @($oldIis | ForEach-Object { $_.Thumbprint })
        $ui.PopImapCheck.IsChecked = [bool](@($script:State.Inventory | Where-Object { $_.Thumbprint -in $oldThumbs -and $_.Services -match 'POP|IMAP' }).Count)
        foreach ($step in @(@('Step A (import)', { Invoke-ImportCertificate }), @('Step B (enable)', { Invoke-EnableCertificate }), @('Step C (connectors)', { Invoke-UpdateConnectors }))) {
            $errorsBefore = $script:ErrorCount
            Write-Log "--- $($step[0]) ---"
            $null = & $step[1]
            if ($script:ErrorCount -gt $errorsBefore) { throw "$($step[0]) reported errors - stopped. The previous configuration is in the newest logs\Snapshot_*.json (GUI tab 3: Roll back)." }
        }
        if (-not $Live) { Write-Log 'Dry run: Steps A, B and C were logged above. Verify and removal run with -Live.' OK; $result = 'DRYRUN'; $script:RenewExitCode = 0; return }
        Write-Log '--- Verify ---'
        $null = Invoke-Verify
        $servers = @(Get-SelectedServers)
        if (@($servers | Where-Object { -not $script:State.Verified[$_] }).Count) {
            Write-Log 'Not every server serves the new certificate yet - checking again in 2 minutes.' WARN
            Wait-Ui 120
            $null = Invoke-Verify
        }
        $failed = @($servers | Where-Object { -not $script:State.Verified[$_] })
        if ($failed) { throw "Verification failed on $($failed -join ', '). The new certificate is enabled; check the HTTPS binding or run iisreset /noforce (GUI tab 4: Rolling restart)." }

        if ($RemoveOld) {
            Write-Log '--- Remove old certificate ---'
            $rows = @(Update-OldCandidates -PassThru | Where-Object { $_.Removable -eq 'yes' -and $_.Thumbprint -in $oldThumbs })
            if ($rows) { $null = Invoke-RemoveOld -Rows $rows } else { Write-Log 'No old certificate can be removed safely (see the Blockers in the log).' WARN }
        }
        else { Write-Log 'The old certificate is kept (-RemoveOld removes it after verification).' }
        $result = 'OK'
        $script:RenewExitCode = 0
        Write-Log 'Renewal completed.' OK
    }
    catch { Write-Log "Renewal FAILED: $($_.Exception.Message)" ERROR }
    finally { if ($result -ne 'NOTNEEDED') { Send-RenewalReport -Result $result } }
}

# ---------------------------------------------------------------------------------------------
# GUI
# ---------------------------------------------------------------------------------------------
[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Exchange Certificate Swap" Height="860" Width="1200" WindowStartupLocation="CenterScreen">
  <Window.Resources>
    <Style TargetType="Button"><Setter Property="Padding" Value="12,5"/><Setter Property="Margin" Value="0,0,8,0"/></Style>
    <Style TargetType="DataGrid">
      <Setter Property="IsReadOnly" Value="True"/><Setter Property="AutoGenerateColumns" Value="True"/>
      <Setter Property="CanUserAddRows" Value="False"/><Setter Property="HeadersVisibility" Value="Column"/>
      <Setter Property="GridLinesVisibility" Value="Horizontal"/><Setter Property="Margin" Value="0,8,0,0"/>
    </Style>
  </Window.Resources>
  <Grid Margin="10">
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="6"/><RowDefinition Height="200"/>
    </Grid.RowDefinitions>
    <DockPanel Grid.Row="0" Margin="0,0,0,8">
      <CheckBox x:Name="DryRunCheck" DockPanel.Dock="Right" IsChecked="True" VerticalAlignment="Center" FontWeight="Bold"
                Content="Dry run (log commands only, change nothing)"/>
      <TextBlock x:Name="StatusText" FontSize="15" FontWeight="Bold" VerticalAlignment="Center" Text="Exchange Certificate Swap"/>
    </DockPanel>

    <TabControl x:Name="MainTabs" Grid.Row="1">
      <TabItem Header="1. Servers &amp; inventory">
        <Grid Margin="8">
          <Grid.ColumnDefinitions><ColumnDefinition Width="230"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
          <DockPanel Grid.Column="0" Margin="0,0,10,0">
            <TextBlock DockPanel.Dock="Top" Text="Mailbox servers (multi-select):" Margin="0,0,0,4"/>
            <StackPanel DockPanel.Dock="Bottom" Margin="0,8,0,0">
              <Button x:Name="ReloadServersButton" Content="Reload server list" Margin="0,0,0,6"/>
              <Button x:Name="RefreshButton" Content="Refresh certificate inventory" Margin="0,0,0,6"/>
              <Button x:Name="AuthRenewButton" Content="Renew / copy Auth certificate..." Margin="0,0,0,6"
                      ToolTip="Copies the Auth (OAuth) certificate to selected servers that miss it. When fewer than 60 days are left it creates a new one and schedules it (Exchange makes it current by itself in 49 hours); if it is expired, missing or has less than 3 days left, it replaces it immediately."/>
              <Button x:Name="AuthUploadButton" Content="Upload Auth certificate to Entra ID..." Margin="0,0,0,6"
                      ToolTip="Hybrid only: uploads the current (and next) Auth certificate to the dedicated Exchange hybrid app in Entra ID with Microsoft's ConfigureExchangeHybridApplication.ps1, in a new PowerShell window. Needed after the Auth certificate was renewed."/>
              <Button x:Name="HybridAppCheckButton" Content="Check hybrid app (dedicated?)..." Margin="0,0,0,6"
                      ToolTip="Read-only: shows whether hybrid uses the dedicated Exchange hybrid app or the legacy shared service principal. Checks Get-AuthServer, the ExchangeOnpremAsThirdPartyAppId setting override and each server's build, then runs Test-OAuthConnectivity. Changes nothing."/>
              <Button x:Name="HybridAppSetupButton" Content="Set up dedicated hybrid app..." Margin="0"
                      ToolTip="Does the next step the check found: enables the feature (setting override) when the app already exists, runs Microsoft's all-in-one setup in a new Exchange Management Shell window when there is no app yet, or offers the clean-up of the shared service principal when the dedicated app works. Asks before every change."/>
            </StackPanel>
            <ListBox x:Name="ServerList" SelectionMode="Multiple"/>
          </DockPanel>
          <DockPanel Grid.Column="1">
            <TextBlock DockPanel.Dock="Top" TextWrapping="Wrap" Foreground="DimGray"
                       Text="Read-only. Role column: Auth = OAuth certificate, InternalTransport = default SMTP certificate, NEW = the validated PFX. The log warns when the Auth certificate expires within 60 days or is missing on a server."/>
            <DataGrid x:Name="InventoryGrid"/>
          </DockPanel>
        </Grid>
      </TabItem>

      <TabItem Header="1b. Free certificate (ACME)">
        <Grid Margin="8">
          <Grid.ColumnDefinitions><ColumnDefinition Width="480"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
          <DockPanel Grid.Column="0" Margin="0,0,10,0">
          <WrapPanel DockPanel.Dock="Bottom" Margin="0,8,0,0">
            <Button x:Name="LeTestHttpButton" Content="Test HTTP-01 setup" Margin="0,0,8,6"/>
            <Button x:Name="LeRequestButton" Content="Request certificate" FontWeight="Bold" Margin="0,0,8,6"/>
            <Button x:Name="LeCheckDnsButton" Content="Check DNS records" Margin="0,0,8,6"/>
            <Button x:Name="LeContinueButton" Content="Continue (records added)" Margin="0,0,8,6"/>
            <Button x:Name="LeCleanupButton" Content="Clean up challenges" Margin="0,0,8,6"/>
          </WrapPanel>
          <ScrollViewer VerticalScrollBarVisibility="Auto">
            <StackPanel Margin="0,0,8,0">
              <TextBlock TextWrapping="Wrap" Foreground="DimGray"
                         Text="Gets a free certificate from Let's Encrypt, ZeroSSL, Google, SSL.com or Actalis (via the Posh-ACME module) and hands the PFX to tab 2. Try a Staging provider first: it proves the challenge works without hitting rate limits. Staging certificates are untrusted and cannot be imported."/>
              <DockPanel Margin="0,8,0,0">
                <Button x:Name="LeRecheckModuleButton" DockPanel.Dock="Right" Content="Re-check" Margin="6,0,0,0"/>
                <Button x:Name="LeInstallModuleButton" DockPanel.Dock="Right" Content="Install Posh-ACME" Margin="8,0,0,0"/>
                <TextBlock x:Name="LeModuleText" VerticalAlignment="Center" TextWrapping="Wrap" Text="Posh-ACME: checking..."/>
              </DockPanel>
              <TextBlock Margin="0,10,0,2" Text="Certificate authority:"/>
              <ComboBox x:Name="LeProviderCombo"/>
              <TextBlock x:Name="LeProviderHelpText" Margin="0,4,0,0" TextWrapping="Wrap" Foreground="DimGray"/>
              <TextBlock Margin="0,8,0,2" Text="Contact e-mail for the ACME account (optional; required for ZeroSSL e-mail EAB):"/>
              <TextBox x:Name="LeEmailBox"/>
              <StackPanel x:Name="LeEabPanel" Margin="0,8,0,0" Visibility="Collapsed">
                <DockPanel>
                  <Button x:Name="LeZeroSslEabButton" DockPanel.Dock="Right" Content="Get from e-mail" Margin="8,0,0,0" Visibility="Collapsed"/>
                  <TextBlock VerticalAlignment="Center" Text="EAB key ID (KID):"/>
                </DockPanel>
                <TextBox x:Name="LeEabKidBox" Margin="0,2,0,0" FontFamily="Consolas"/>
                <TextBlock Margin="0,6,0,2" Text="EAB HMAC key (never logged; only needed for the first request):"/>
                <PasswordBox x:Name="LeEabHmacBox"/>
              </StackPanel>
              <CheckBox x:Name="LeTosCheck" Margin="0,6,0,0" Content="I accept the subscriber agreement"/>
              <TextBlock Margin="0,10,0,2" TextWrapping="Wrap"
                         Text="Names (one per line, first = subject). Pre-filled from the certificate currently on IIS:"/>
              <TextBox x:Name="LeNamesBox" Height="90" AcceptsReturn="True" VerticalScrollBarVisibility="Auto" FontFamily="Consolas"/>
              <WrapPanel Margin="0,4,0,0">
                <Button x:Name="LeFillCertButton" Content="Fill from current certificate" Margin="0,0,8,0"/>
                <Button x:Name="LeFillNamesButton" Content="Fill from Exchange URLs"/>
              </WrapPanel>
              <StackPanel Orientation="Horizontal" Margin="0,8,0,0">
                <TextBlock Text="RSA key size:" VerticalAlignment="Center" Margin="0,0,8,0"/>
                <ComboBox x:Name="LeKeyCombo" SelectedIndex="0" Width="90">
                  <ComboBoxItem Content="2048"/><ComboBoxItem Content="3072"/><ComboBoxItem Content="4096"/>
                </ComboBox>
              </StackPanel>
              <TextBlock Margin="0,12,0,4" FontWeight="Bold" Text="Challenge type:"/>
              <RadioButton x:Name="LeHttpRadio" GroupName="LeMode" IsChecked="True" Content="HTTP-01: file in IIS (port 80 from the internet must reach Exchange)"/>
              <TextBlock Margin="20,4,0,2" TextWrapping="Wrap" Text="Webroot of Default Web Site, written on every selected server ({server} and {fqdn} are replaced):"/>
              <TextBox x:Name="LeWebrootBox" Margin="20,0,0,0" FontFamily="Consolas" Text="\\{fqdn}\C$\inetpub\wwwroot"/>
              <RadioButton x:Name="LeDnsManualRadio" GroupName="LeMode" Margin="0,10,0,0" Content="DNS-01 manual: the tool shows TXT records, you create them"/>
              <RadioButton x:Name="LeCfRadio" GroupName="LeMode" Margin="0,6,0,0" Content="DNS-01 automatic: Cloudflare (API token)"/>
              <StackPanel Margin="20,4,0,0">
                <TextBlock x:Name="LeCfDetectedText" Foreground="DarkGreen" TextWrapping="Wrap"/>
                <TextBlock TextWrapping="Wrap" Foreground="DimGray"
                           Text="Create a token at dash.cloudflare.com > My Profile > API Tokens > Create Token > template 'Edit zone DNS'. Permissions: Zone > DNS > Edit and Zone > Zone > Read, for your zone(s). Wildcards work. The token is never logged."/>
                <DockPanel Margin="0,4,0,0">
                  <Button x:Name="LeCfTestButton" DockPanel.Dock="Right" Content="Test Cloudflare token" Margin="8,0,0,0"/>
                  <PasswordBox x:Name="LeCfTokenBox"/>
                </DockPanel>
                <CheckBox x:Name="LeCfRememberCheck" Margin="0,4,0,0" Content="Remember the token for this Windows user (DPAPI-encrypted)"/>
              </StackPanel>
              <RadioButton x:Name="LeDnsPluginRadio" GroupName="LeMode" Margin="0,8,0,0" Content="DNS-01 automatic: other DNS provider (Posh-ACME plugin)"/>
              <DockPanel Margin="20,4,0,2">
                <Button x:Name="LePluginParamsButton" DockPanel.Dock="Right" Content="Show parameters" Margin="8,0,0,0"/>
                <ComboBox x:Name="LePluginCombo" IsEditable="True"/>
              </DockPanel>
              <TextBlock Margin="20,2,0,2" TextWrapping="Wrap" Foreground="DimGray"
                         Text="Plugin arguments, one per line as Name=Value. Prefix secrets with secure: (CFToken=secure:abc123). Lists as [a,b]. Values are never logged or saved."/>
              <TextBox x:Name="LePluginArgsBox" Margin="20,0,0,0" Height="70" AcceptsReturn="True" FontFamily="Consolas" VerticalScrollBarVisibility="Auto"/>
              <TextBlock Margin="0,16,0,2" FontWeight="Bold" Text="Automatic renewal (scheduled task)"/>
              <TextBlock TextWrapping="Wrap" Foreground="DimGray"
                         Text="After a certificate was issued here (HTTP-01, Cloudflare or a DNS plugin), a daily task can renew it with -Renew -Live. It runs as you, because the renewal settings are encrypted for your user. 'Test the task' runs it once through Task Scheduler without -Live (changes nothing) and shows its log."/>
              <DockPanel Margin="0,6,0,0">
                <TextBlock DockPanel.Dock="Left" VerticalAlignment="Center" Text="Daily at (HH:mm):" Margin="0,0,6,0"/>
                <TextBox x:Name="LeTaskTimeBox" Width="60" Text="03:00" HorizontalAlignment="Left"/>
              </DockPanel>
              <TextBlock Margin="0,6,0,2" Text="E-mail the log after a renewal or failure to (optional, comma-separated):"/>
              <TextBox x:Name="LeTaskNotifyBox"/>
              <CheckBox x:Name="LeTaskRemoveOldCheck" Margin="0,6,0,0" Content="Remove the old certificate after every server passed verification (-RemoveOld)"/>
              <StackPanel Orientation="Horizontal" Margin="0,8,0,0">
                <Button x:Name="LeTaskCreateButton" Content="Create renewal task..."/>
                <Button x:Name="LeTaskTestButton" Content="Test the task..."/>
              </StackPanel>
            </StackPanel>
          </ScrollViewer>
          </DockPanel>
          <DockPanel Grid.Column="1">
            <TextBlock x:Name="LeStatusText" DockPanel.Dock="Top" TextWrapping="Wrap" Foreground="DimGray"
                       Text="Challenges, TXT records and test results appear here. The issued PFX is loaded into tab 2 automatically."/>
            <DataGrid x:Name="LeGrid"/>
          </DockPanel>
        </Grid>
      </TabItem>

      <TabItem Header="2. New certificate">
        <Grid Margin="8">
          <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
          <Grid.ColumnDefinitions><ColumnDefinition Width="110"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
          <TextBlock Text="PFX file:" VerticalAlignment="Center"/>
          <TextBox x:Name="PfxPathBox" Grid.Column="1" Margin="4"/>
          <Button x:Name="BrowseButton" Grid.Column="2" Content="Browse..." Margin="4"/>
          <TextBlock Grid.Row="1" Text="PFX password:" VerticalAlignment="Center"/>
          <PasswordBox x:Name="PfxPasswordBox" Grid.Row="1" Grid.Column="1" Margin="4"/>
          <WrapPanel Grid.Row="2" Grid.Column="1" Grid.ColumnSpan="2">
            <Button x:Name="ValidateButton" Margin="4" Content="Validate certificate against Exchange (read-only)"/>
            <Button x:Name="LoadAcmeButton" Margin="4" Content="Load last Let's Encrypt/ACME certificate"/>
          </WrapPanel>
          <TextBlock Grid.Row="3" Text="Or installed:" VerticalAlignment="Center" ToolTip="Use a certificate that is already in Exchange / bound to IIS - no PFX needed"/>
          <DockPanel Grid.Row="3" Grid.Column="1" Grid.ColumnSpan="2" Margin="0,4,0,0">
            <Button x:Name="UseInstalledButton" DockPanel.Dock="Right" Margin="4" Content="Use installed certificate"/>
            <Button x:Name="RefreshInstalledButton" DockPanel.Dock="Right" Margin="4" Content="Refresh"/>
            <ComboBox x:Name="InstalledCertCombo" Margin="4" FontFamily="Consolas"/>
          </DockPanel>
          <TextBlock Grid.Row="4" Text="Or CSR:" VerticalAlignment="Center" ToolTip="Commercial or internal CA (AD CS): create a request on the first selected server, then import the issued certificate"/>
          <WrapPanel Grid.Row="4" Grid.Column="1" Grid.ColumnSpan="2" Margin="0,4,0,0">
            <Button x:Name="CsrCreateButton" Margin="4" Content="Create CSR (names from tab 1b)..."/>
            <Button x:Name="CsrCompleteButton" Margin="4" Content="Complete pending request (.cer / .p7b)..."/>
          </WrapPanel>
          <TextBox x:Name="ValidationBox" Grid.Row="5" Grid.ColumnSpan="3" Margin="0,8,0,0" IsReadOnly="True" FontFamily="Consolas"
                   VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Auto" TextWrapping="NoWrap"/>
        </Grid>
      </TabItem>

      <TabItem Header="3. Import &amp; enable">
        <ScrollViewer VerticalScrollBarVisibility="Auto">
        <StackPanel Margin="12">
          <TextBlock TextWrapping="Wrap" Text="Step A imports the validated PFX into every selected server (the same PFX on each server, so all get the identical certificate and private key). Step B enables it for IIS and SMTP. The Exchange Back End website (port 444) keeps its self-signed certificate. Nothing is removed here - the old certificate stays until tab 5."/>
          <CheckBox x:Name="ExportableCheck" Margin="0,14,0,0" Content="Mark private key as exportable on the servers (only if you need to export it from Exchange later)"/>
          <CheckBox x:Name="ReplaceInternalCheck" Margin="0,6,0,0" Content="Also replace the internal transport (default SMTP) certificate - normally leave unchecked"/>
          <CheckBox x:Name="PopImapCheck" Margin="0,6,0,0" Content="Also enable it for POP3 and IMAP4 (only if clients use them: sets X509CertificateName if needed and restarts the POP/IMAP services)"/>
          <DockPanel Margin="20,4,0,0">
            <TextBlock DockPanel.Dock="Left" VerticalAlignment="Center" Margin="0,0,8,0" Text="POP/IMAP host name (X509CertificateName):"/>
            <TextBox x:Name="PopImapNameBox" Width="280" HorizontalAlignment="Left"
                     ToolTip="The name POP/IMAP clients connect to. Filled in when you tick POP/IMAP (from the POP/IMAP connection settings, the current setting or the certificate). Empty = chosen automatically. Must be on the new certificate."/>
          </DockPanel>
          <StackPanel Orientation="Horizontal" Margin="0,18,0,0">
            <Button x:Name="ImportButton" Content="Step A: Import PFX to selected servers"/>
            <Button x:Name="EnableButton" Content="Step B: Enable for IIS + SMTP"/>
          </StackPanel>
          <TextBlock Margin="0,18,0,0" TextWrapping="Wrap" Foreground="DimGray"
                     Text="Recommended: run every step once with 'Dry run' ticked and read the log, then untick 'Dry run' and run them for real."/>
          <TextBlock Margin="0,22,0,4" FontWeight="Bold" Text="Step C: SMTP connectors (TlsCertificateName)"/>
          <TextBlock TextWrapping="Wrap" Foreground="DimGray"
                     Text="Updates Send/Receive connectors and the hybrid configuration (HCW) that are pinned to the old certificate (e.g. hybrid 'Outbound to Office 365' and 'Default Frontend' set by the HCW), and can pin the new certificate on the frontend receive connectors. Without a pinned certificate, the 'Default Frontend' connector offers the certificate that matches its FQDN - usually the server's self-signed one - to internet senders. The connector FQDN is never changed (that can break Kerberos between Exchange servers). Run after Step B."/>
          <CheckBox x:Name="PinFrontendCheck" Margin="0,8,0,0" IsChecked="True" Content="Pin the new certificate on 'Default Frontend' receive connectors (port 25, internet mail / STARTTLS)"/>
          <CheckBox x:Name="PinClientCheck" Margin="0,4,0,0" Content="Also pin it on 'Client Frontend' receive connectors (port 587, authenticated SMTP submission)"/>
          <StackPanel Orientation="Horizontal" Margin="0,10,0,0">
            <Button x:Name="ConnectorPreviewButton" Content="Preview connector changes"/>
            <Button x:Name="ConnectorUpdateButton" Content="Step C: Update connectors"/>
          </StackPanel>
          <DataGrid x:Name="ConnectorGrid" Height="190"/>
          <TextBlock Margin="0,22,0,4" FontWeight="Bold" Text="Step D: Exchange Online connectors (hybrid, optional)"/>
          <TextBlock TextWrapping="Wrap" Foreground="DimGray"
                     Text="Exchange Online checks your certificate by name only (inbound connector TlsSenderCertificateName, outbound connector TlsDomain). With the same names nothing changes there - no Hybrid Configuration Wizard run needed. If the names changed, Step D sets them to the new certificate's name right after Step C. Needs the ExchangeOnlineManagement module and an Exchange administrator sign-in."/>
          <StackPanel Orientation="Horizontal" Margin="0,10,0,0">
            <Button x:Name="ExoCheckButton" Content="Check Exchange Online connectors"/>
            <Button x:Name="ExoUpdateButton" Content="Step D: Update Exchange Online connectors"/>
          </StackPanel>
          <DataGrid x:Name="ExoGrid" Height="110"/>
          <TextBlock Margin="0,22,0,4" FontWeight="Bold" Text="Roll back / Edge Transport / HAProxy"/>
          <TextBlock TextWrapping="Wrap" Foreground="DimGray"
                     Text="Steps B and C first save the current configuration to logs\Snapshot_*.json. Roll back restores the IIS certificate (also a self-signed one), internal transport certificate, connector and hybrid TlsCertificateName and POP/IMAP names from a snapshot (the old certificate must still be installed). The Edge and HAProxy packages are folders with the PFX and an install script for Edge Transport servers and for an HAProxy that terminates TLS - this tool cannot reach either."/>
          <StackPanel Orientation="Horizontal" Margin="0,10,0,0">
            <Button x:Name="RollbackButton" Content="Roll back from snapshot..."/>
            <Button x:Name="EdgePackageButton" Content="Create Edge Transport package..."/>
            <Button x:Name="HaproxyPackageButton" Content="Create HAProxy package..."/>
          </StackPanel>
        </StackPanel>
        </ScrollViewer>
      </TabItem>

      <TabItem Header="4. Verify">
        <DockPanel Margin="8">
          <StackPanel DockPanel.Dock="Top">
            <TextBlock Text="Extra TLS endpoints to probe, e.g. load balancer / public name (host or host:port, comma-separated):"/>
            <DockPanel Margin="0,4,0,0">
              <Button x:Name="RestartButton" DockPanel.Dock="Right" Margin="8,0,0,0" Content="Rolling restart..."
                      ToolTip="iisreset /noforce and restart Frontend Transport, one server at a time, waiting for port 443 between servers"/>
              <Button x:Name="VerifyButton" DockPanel.Dock="Right" Margin="8,0,0,0" Content="Run verification (read-only)"/>
              <TextBox x:Name="ExtraEndpointsBox"/>
            </DockPanel>
          </StackPanel>
          <DataGrid x:Name="VerifyGrid"/>
        </DockPanel>
      </TabItem>

      <TabItem Header="5. Remove old certificate">
        <DockPanel Margin="8">
          <StackPanel DockPanel.Dock="Top">
            <TextBlock TextWrapping="Wrap" Text="Optional. Lists non-self-signed certificates other than the new one. A row is removable only when its server passed verification and the certificate is not the Auth or internal transport certificate, not bound to IIS and not pinned by a connector."/>
            <StackPanel Orientation="Horizontal" Margin="0,8,0,0">
              <Button x:Name="LoadOldButton" Content="Load candidates"/>
              <Button x:Name="RemoveButton" Content="Remove selected..."/>
            </StackPanel>
          </StackPanel>
          <DataGrid x:Name="OldGrid" SelectionMode="Extended" SelectionUnit="FullRow"/>
        </DockPanel>
      </TabItem>

      <TabItem Header="6. Admin tools">
        <ScrollViewer VerticalScrollBarVisibility="Auto">
          <StackPanel Margin="8">
            <TextBlock TextWrapping="Wrap" Foreground="DimGray" Margin="0,0,0,8"
                       Text="Checks are read-only. Buttons ending in '...' change something: they ask first and follow Dry run (except the tool update, which only replaces this script file)."/>
            <GroupBox Header="Certificate expiry report" Padding="6" Margin="0,0,0,8">
              <StackPanel>
                <TextBlock TextWrapping="Wrap" Text="Every certificate in use: Exchange certificates, the Auth certificate, connector pins, and what each server (443, 25) and each extra endpoint really serves."/>
                <Grid Margin="0,6,0,0">
                  <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                  <Grid.RowDefinitions><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/></Grid.RowDefinitions>
                  <TextBlock Grid.Row="0" Text="Extra endpoints (host or host:port; load balancer, Edge :25 ...):" VerticalAlignment="Center" Margin="0,0,8,4"/>
                  <TextBox x:Name="ReportEndpointsBox" Grid.Row="0" Grid.Column="1" Margin="0,0,0,4"/>
                  <TextBlock Grid.Row="1" Text="Warn when fewer days left:" VerticalAlignment="Center" Margin="0,0,8,4"/>
                  <TextBox x:Name="ReportWarnDaysBox" Grid.Row="1" Grid.Column="1" Width="60" HorizontalAlignment="Left" Text="30" Margin="0,0,0,4"/>
                  <TextBlock Grid.Row="2" Text="Daily task at (HH:mm) / e-mail to:" VerticalAlignment="Center" Margin="0,0,8,4"/>
                  <StackPanel Grid.Row="2" Grid.Column="1" Orientation="Horizontal" Margin="0,0,0,4">
                    <TextBox x:Name="ReportTimeBox" Width="60" Text="07:00"/>
                    <TextBox x:Name="ReportNotifyBox" Width="320" Margin="8,0,0,0" ToolTip="One or more addresses, separated by ; or ,"/>
                  </StackPanel>
                  <CheckBox x:Name="ReportOnlyProblemsCheck" Grid.Row="3" Grid.Column="1" IsChecked="True" Content="E-mail only when something expires soon or is wrong"/>
                </Grid>
                <WrapPanel Margin="0,6,0,0">
                  <Button x:Name="ReportRunButton" Content="Run report now" Margin="0,0,8,0"/>
                  <Button x:Name="ReportTaskButton" Content="Create daily report task..."/>
                </WrapPanel>
              </StackPanel>
            </GroupBox>
            <GroupBox Header="Exchange URLs (namespace)" Padding="6" Margin="0,0,0,8">
              <StackPanel>
                <TextBlock TextWrapping="Wrap" Text="Sets InternalUrl/ExternalUrl of OWA, ECP, EWS, OAB, ActiveSync and MAPI, the Autodiscover SCP and the Outlook Anywhere host names to names on the certificate (selected servers). URLs already on the certificate stay as they are. Internal clients then need split DNS for this name."/>
                <StackPanel Orientation="Horizontal" Margin="0,6,0,0">
                  <TextBlock Text="Namespace:" VerticalAlignment="Center" Margin="0,0,6,0"/>
                  <TextBox x:Name="UrlNameBox" Width="220" ToolTip="Empty = suggested from the URLs already in use (if on the certificate), otherwise mail.&lt;domain&gt;. Not the bare mail domain - that is usually the website."/>
                  <TextBlock Text="Autodiscover:" VerticalAlignment="Center" Margin="12,0,6,0"/>
                  <TextBox x:Name="UrlAutodiscoverBox" Width="220"/>
                </StackPanel>
                <CheckBox x:Name="UrlFillEmptyCheck" Content="Also fill empty external URLs (publish these services to the internet)" Margin="0,6,0,0"/>
                <WrapPanel Margin="0,6,0,0">
                  <Button x:Name="UrlCheckButton" Content="Check URLs" Margin="0,0,8,0"/>
                  <Button x:Name="UrlFixButton" Content="Fix URLs..."/>
                </WrapPanel>
              </StackPanel>
            </GroupBox>
            <GroupBox Header="Server security" Padding="6" Margin="0,0,0,8">
              <StackPanel>
                <TextBlock TextWrapping="Wrap" Text="TLS 1.0/1.1/1.2 and the .NET strong-crypto settings on each selected server, compared across servers; Extended Protection, SSL offloading and whether load balancers (extra endpoints above and on tab 4) serve the Exchange certificate; the mitigation for the OWA zero-day CVE-2026-145693."/>
                <WrapPanel Margin="0,6,0,0">
                  <Button x:Name="SecurityCheckButton" Content="Check TLS and Extended Protection" Margin="0,0,8,0" ToolTip="Read-only. Also checks that each server has Microsoft's CVE-2026-145693 mitigation (outbound rule adding Content-Security-Policy to OWA) and says how to apply it."/>
                  <Button x:Name="TlsFixButton" Content="Fix TLS settings..." Margin="0,0,8,0" ToolTip="Sets only the failing required values on the selected servers: TLS 1.2 enabled, .NET 4.x SystemDefaultTlsVersions and SchUseStrongCrypto = 1. Never touches TLS 1.0/1.1. Needs a restart; saves a rollback script."/>
                  <Button x:Name="OwaCveFixButton" Content="Apply CVE-2026-145693 mitigation..." Margin="0,0,8,0" ToolTip="Adds Microsoft's OWA mitigation (the rule EOMT creates for CVE-2026-42897) on the selected servers that don't have it - also where EOMT skips the server. Asks first, follows Dry run, saves a rollback script. No restart."/>
                  <Button x:Name="OwaCveRevertButton" Content="Remove CVE-2026-145693 mitigation..." Margin="0,0,8,0" ToolTip="Removes the mitigation rule this tool or EOMT added ('EOMT OWA CSP - outbound') from the selected servers - OWA is then vulnerable again. Use it after Microsoft's security update, or if the mitigation breaks OWA. Asks first, follows Dry run."/>
                  <Button x:Name="HealthCheckerButton" Content="Run Health Checker..." ToolTip="Microsoft's HealthChecker.ps1 (signature-checked) in a new Exchange Management Shell window; read-only; opens its HTML report."/>
                </WrapPanel>
              </StackPanel>
            </GroupBox>
            <GroupBox Header="Kerberos for the load-balanced namespace (ASA)" Padding="6" Margin="0,0,0,8">
              <StackPanel>
                <TextBlock TextWrapping="Wrap" Text="Checks that all selected servers have the same Alternate Service Account credential and that the namespace SPNs (http/&lt;namespace&gt;) are registered on it. Rolling uses Exchange's own RollAlternateServiceAccountPassword.ps1."/>
                <WrapPanel Margin="0,6,0,0">
                  <Button x:Name="AsaCheckButton" Content="Check ASA" Margin="0,0,8,0"/>
                  <Button x:Name="AsaRollButton" Content="Roll ASA credential..."/>
                </WrapPanel>
              </StackPanel>
            </GroupBox>
            <GroupBox Header="Mail security: DANE, MTA-STS, TLS-RPT" Padding="6" Margin="0,0,0,8">
              <StackPanel>
                <TextBlock TextWrapping="Wrap" Text="For each accepted domain: MX hosts, TLSA records of the MX hosts on these servers (current and new certificate), the MTA-STS policy and TLS-RPT. TLSA records are published and removed through the Cloudflare token from tab 1b."/>
                <CheckBox x:Name="DaneNewCheck" Content="Publish TLSA also for MX hosts without DANE (starts using DANE; needs DNSSEC)" Margin="0,6,0,0"/>
                <StackPanel Orientation="Horizontal" Margin="0,6,0,0">
                  <TextBlock Text="TLS-RPT reports to:" VerticalAlignment="Center" Margin="0,0,6,0"/>
                  <TextBox x:Name="MtaStsReportBox" Width="260"/>
                  <CheckBox x:Name="MtaStsEnforceCheck" Content="MTA-STS mode enforce (default: testing)" VerticalAlignment="Center" Margin="12,0,0,0"/>
                </StackPanel>
                <WrapPanel Margin="0,6,0,0">
                  <Button x:Name="MailSecCheckButton" Content="Check DANE and MTA-STS" Margin="0,0,8,6"/>
                  <Button x:Name="DanePublishButton" Content="Publish TLSA for the new certificate (Cloudflare)..." Margin="0,0,8,6"/>
                  <Button x:Name="DaneCleanupButton" Content="Remove old TLSA records (Cloudflare)..." Margin="0,0,8,6"/>
                  <Button x:Name="MtaStsCreateButton" Content="Create MTA-STS / TLS-RPT files" Margin="0,0,8,6"/>
                </WrapPanel>
              </StackPanel>
            </GroupBox>
            <GroupBox Header="Hybrid: Graph API flow and free/busy" Padding="6" Margin="0,0,0,8">
              <StackPanel>
                <TextBlock TextWrapping="Wrap" Text="Graph API flow (Exchange SE May 2026 HU+): needs the dedicated hybrid app, all servers on 15.2.2562.41+, Microsoft 365 Global. Free/busy test: hybrid app and OAuth, IntraOrganizationConnector, organization relationship, EWS ExternalUrl in public DNS, and - when signed in to Exchange Online on tab 3 - the cloud side."/>
                <WrapPanel Margin="0,6,0,0">
                  <Button x:Name="GraphCheckButton" Content="Check Graph API readiness" Margin="0,0,8,0"/>
                  <Button x:Name="GraphEnableButton" Content="Enable Graph API flow..." Margin="0,0,8,0"/>
                  <Button x:Name="FreeBusyButton" Content="Test free/busy setup"/>
                </WrapPanel>
              </StackPanel>
            </GroupBox>
            <GroupBox Header="Tool updates" Padding="6" Margin="0,0,0,8">
              <StackPanel>
                <TextBlock x:Name="ToolVersionText" TextWrapping="Wrap"/>
                <CheckBox x:Name="UpdateAtStartCheck" Content="Check for updates when the tool starts" Margin="0,6,0,0"/>
                <Button x:Name="UpdateCheckButton" Content="Check for updates now" HorizontalAlignment="Left" Margin="0,6,0,0"/>
              </StackPanel>
            </GroupBox>
          </StackPanel>
        </ScrollViewer>
      </TabItem>
      <TabItem Header="7. Cloud mailboxes">
        <DockPanel Margin="8">
          <StackPanel DockPanel.Dock="Top">
            <TextBlock TextWrapping="Wrap" Text="Exchange Online mailboxes without an on-premises remote mailbox: on-premises senders get RecipientNotFound and you cannot manage them on-premises. For one user at a time the tool gives the mailbox its on-premises object with the cloud mailbox's ExchangeGuid - a new AD user (New-RemoteMailbox), an existing AD user that isn't synchronized yet (Enable-RemoteMailbox), or a synchronized AD user that was never mail-enabled - and lets directory sync link it to the cloud user: soft match by primary SMTP address, or hard match by setting the cloud user's onPremisesImmutableId first. Find and Verify are read-only."/>
            <Grid Margin="0,8,0,0">
              <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="240"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
              <Grid.RowDefinitions><RowDefinition/><RowDefinition/><RowDefinition/></Grid.RowDefinitions>
              <TextBlock Text="Sync engine:" VerticalAlignment="Center" Margin="0,0,6,4"/>
              <ComboBox x:Name="CloudEngineCombo" Grid.Column="1" SelectedIndex="0" Margin="0,0,12,4" ToolTip="Entra Connect Sync: the sync server is read over PowerShell remoting. Entra Cloud Sync: the configuration is read with Microsoft Graph.">
                <ComboBoxItem Content="Entra Connect Sync"/>
                <ComboBoxItem Content="Entra Cloud Sync"/>
              </ComboBox>
              <TextBlock Grid.Column="2" Text="Entra Connect Sync server:" VerticalAlignment="Center" Margin="0,0,6,4"/>
              <TextBox x:Name="SyncServerBox" Grid.Column="3" Margin="0,0,0,4" ToolTip="Entra Connect Sync only. Optional. Read through PowerShell remoting: sync scope, source anchor, staging mode; used for the delta sync."/>
              <TextBlock Grid.Row="1" Text="OU for AD users:" VerticalAlignment="Center" Margin="0,0,6,4"/>
              <TextBox x:Name="CloudOuBox" Grid.Row="1" Grid.Column="1" Grid.ColumnSpan="3" Margin="0,0,0,4" ToolTip="New AD users are created here. An existing AD user outside the sync scope is moved here (optional). Must be synchronized, e.g. contoso.com/Staff or OU=Staff,DC=contoso,DC=com"/>
              <TextBlock Grid.Row="2" Text="Initial AD password:" VerticalAlignment="Center" Margin="0,0,6,0"/>
              <PasswordBox x:Name="CloudPasswordBox" Grid.Row="2" Grid.Column="1" Margin="0,0,12,0" ToolTip="New AD users with a user mailbox only. Never logged. With password hash sync it replaces the user's cloud password at the next sync."/>
              <CheckBox x:Name="CloudMustChangeCheck" Grid.Row="2" Grid.Column="2" Grid.ColumnSpan="2" Content="User must change the password at next logon (on-premises)" VerticalAlignment="Center"/>
            </Grid>
            <WrapPanel Margin="0,8,0,0">
              <CheckBox x:Name="CloudGraphCheck" Content="Check Entra ID with Microsoft Graph (admin roles, matching blocks)" IsChecked="True" VerticalAlignment="Center" Margin="0,0,16,6"/>
              <TextBlock Text="Match:" VerticalAlignment="Center" Margin="0,0,6,6"/>
              <RadioButton x:Name="CloudSoftRadio" Content="Soft (primary SMTP)" IsChecked="True" GroupName="CloudMatch" VerticalAlignment="Center" Margin="0,0,10,6"/>
              <RadioButton x:Name="CloudHardRadio" Content="Hard (set onPremisesImmutableId)" GroupName="CloudMatch" VerticalAlignment="Center" Margin="0,0,0,6"/>
            </WrapPanel>
            <WrapPanel Margin="0,2,0,6">
              <Button x:Name="CloudFindButton" Content="Find mailboxes" Margin="0,0,8,0"/>
              <Button x:Name="CloudLinkButton" Content="Link selected..." Margin="0,0,8,0"/>
              <Button x:Name="CloudSyncButton" Content="Sync now..." Margin="0,0,8,0"/>
              <Button x:Name="CloudVerifyButton" Content="Verify selected"/>
            </WrapPanel>
          </StackPanel>
          <DataGrid x:Name="CloudGrid" SelectionMode="Extended" SelectionUnit="FullRow"/>
        </DockPanel>
      </TabItem>
      <TabItem Header="8. Maintenance">
        <ScrollViewer VerticalScrollBarVisibility="Auto">
          <StackPanel Margin="8">
            <TextBlock x:Name="MaintStateText" FontWeight="Bold" TextWrapping="Wrap" Margin="0,0,0,4"/>
            <TextBlock TextWrapping="Wrap" Foreground="DimGray" Margin="0,0,0,8"
                       Text="Patches the DAG member this tool runs on (not the tab 1 selection). The partner is only read and used as the Redirect-Message target. Run the steps in order; each one checks the current state first and can be run again after a reboot. Buttons ending in '...' ask first and follow Dry run. The tool never reboots on its own."/>
            <GroupBox Header="1. Pre-flight check (read-only)" Padding="6" Margin="0,0,0,8">
              <StackPanel>
                <TextBlock TextWrapping="Wrap" Text="All database copies Healthy or Mounted with empty queues, all cluster nodes Up. Also reports the build, .NET, VC++, page file, power plan, KeepAliveTime, NIC power saving, pending reboot and OS edition."/>
                <StackPanel Orientation="Horizontal" Margin="0,6,0,0">
                  <TextBlock Text="Partner:" VerticalAlignment="Center" Margin="0,0,6,0"/>
                  <TextBox x:Name="MaintPartnerBox" Width="220" ToolTip="Empty = the other member of this server's DAG. Only read and used as the Redirect-Message target."/>
                  <TextBlock Text="DAG:" VerticalAlignment="Center" Margin="12,0,6,0"/>
                  <TextBox x:Name="MaintDagBox" Width="160" ToolTip="Empty = this server's DAG (Get-MailboxServer)."/>
                  <TextBlock Text="(empty = discovered)" Foreground="DimGray" VerticalAlignment="Center" Margin="8,0,12,0"/>
                  <Button x:Name="MaintPreflightButton" Content="Run pre-flight check"/>
                </StackPanel>
              </StackPanel>
            </GroupBox>
            <GroupBox Header="2. Enter maintenance mode" Padding="6" Margin="0,0,0,8">
              <DockPanel>
                <Button x:Name="MaintEnterButton" DockPanel.Dock="Right" VerticalAlignment="Center" Margin="12,0,0,0" Content="Enter maintenance..."/>
                <TextBlock TextWrapping="Wrap" VerticalAlignment="Center" Text="Drains HubTransport and redirects queued mail to the partner, saves the activation policy (logs\Maintenance_&lt;server&gt;.json), pauses the cluster node, moves the active databases away and blocks activation, then sets ServerWideOffline Inactive. Refused when the DAG is not healthy."/>
              </DockPanel>
            </GroupBox>
            <GroupBox Header="3. Install prerequisites (maintenance mode only)" Padding="6" Margin="0,0,0,8">
              <StackPanel>
                <TextBlock TextWrapping="Wrap" Text="Each one is installed only when the installed version is older. Microsoft-signed installers only; nothing is downloaded. VC++ 2015-2022 does NOT satisfy Exchange, and Windows Update never updates VC++ 2012/2013."/>
                <Grid Margin="0,6,0,0">
                  <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
                  <Grid.RowDefinitions><RowDefinition/><RowDefinition/><RowDefinition/></Grid.RowDefinitions>
                  <TextBlock Text=".NET Framework 4.8.1:" VerticalAlignment="Center" Margin="0,0,6,4"/>
                  <TextBox x:Name="MaintDotNetBox" Grid.Column="1" Margin="0,0,4,4" ToolTip="ndp481-x86-x64-allos-enu.exe (offline) or NDP481-Web.exe."/>
                  <Button x:Name="MaintDotNetBrowse" Width="80" Grid.Column="2" Content="Browse..." Margin="0,0,0,4"/>
                  <TextBlock Grid.Row="1" Text="VC++ 2012 x64 (11.0.61030):" VerticalAlignment="Center" Margin="0,0,6,4"/>
                  <TextBox x:Name="MaintVc2012Box" Grid.Row="1" Grid.Column="1" Margin="0,0,4,4" ToolTip="vcredist_x64.exe of VC++ 2012 Update 4: https://download.microsoft.com/download/1/6/B/16B06F60-3B20-4FF2-B699-5E9B7962F9AE/VSU_4/vcredist_x64.exe"/>
                  <Button x:Name="MaintVc2012Browse" Width="80" Grid.Row="1" Grid.Column="2" Content="Browse..." Margin="0,0,0,4"/>
                  <TextBlock Grid.Row="2" Text="VC++ 2013 x64 (12.0.40664):" VerticalAlignment="Center" Margin="0,0,6,0"/>
                  <TextBox x:Name="MaintVc2013Box" Grid.Row="2" Grid.Column="1" Margin="0,0,4,4" ToolTip="vcredist_x64.exe of VC++ 2013: https://aka.ms/highdpimfc2013x64enu"/>
                  <Button x:Name="MaintVc2013Browse" Width="80" Grid.Row="2" Grid.Column="2" Content="Browse..." Margin="0,0,0,4"/>
                </Grid>
                <Button x:Name="MaintPrereqButton" Content="Install prerequisites..." HorizontalAlignment="Right" Margin="0,6,0,0"/>
              </StackPanel>
            </GroupBox>
            <GroupBox Header="4. OS tuning (maintenance mode only)" Padding="6" Margin="0,0,0,8">
              <DockPanel>
                <Button x:Name="MaintTuningButton" DockPanel.Dock="Right" VerticalAlignment="Center" Margin="12,0,0,0" Content="Apply OS tuning..."/>
                <StackPanel>
                  <TextBlock TextWrapping="Wrap" Text="High performance power plan, TCP KeepAliveTime 30 minutes and the page file: fixed 25 % of RAM with 32 GB or more; below 32 GB system-managed (25 % froze an 8 GB VM), or the fixed size you enter."/>
                  <StackPanel Orientation="Horizontal" Margin="0,6,0,0">
                    <TextBlock Text="Fixed page file below 32 GB RAM (MB):" VerticalAlignment="Center" Margin="0,0,6,0"/>
                    <TextBox x:Name="MaintPageFileBox" Width="80" ToolTip="Empty = system-managed. Ignored with 32 GB RAM or more."/>
                  </StackPanel>
                </StackPanel>
              </DockPanel>
            </GroupBox>
            <GroupBox Header="5. Reboot, Windows Update, reboot (you)" Padding="6" Margin="0,0,0,8">
              <TextBlock TextWrapping="Wrap" Foreground="DimGray" Text="Steps 3 and 4 ask about a pending reboot. After the reboot run Windows Update (the .NET 4.8.1 cumulative update only appears now) and reboot again. The first boot after a .NET upgrade takes 10-30 minutes. The server stays in maintenance mode."/>
            </GroupBox>
            <GroupBox Header="6. Verify and exit maintenance mode" Padding="6" Margin="0,0,0,8">
              <DockPanel>
                <Button x:Name="MaintExitButton" DockPanel.Dock="Right" VerticalAlignment="Center" Margin="12,0,0,0" Content="Exit maintenance..."/>
                <Button x:Name="MaintStatusButton" DockPanel.Dock="Right" VerticalAlignment="Center" Margin="12,0,0,0" Content="Status / verify" ToolTip="Read-only: maintenance state, components, queues, services, DAG health and settings."/>
                <StackPanel>
                  <TextBlock TextWrapping="Wrap" Text="Exit starts stopped Exchange services (asks), sets ServerWideOffline Active, resumes the node, restores the saved activation policy, turns transport back on and waits until the copies are healthy."/>
                  <CheckBox x:Name="MaintRebalanceCheck" Content="Rebalance the DAG's databases by activation preference afterwards" Margin="0,6,0,0"/>
                </StackPanel>
              </DockPanel>
            </GroupBox>
          </StackPanel>
        </ScrollViewer>
      </TabItem>
    </TabControl>

    <GridSplitter Grid.Row="2" HorizontalAlignment="Stretch" VerticalAlignment="Center" Height="4"/>
    <TextBox x:Name="LogBox" Grid.Row="3" IsReadOnly="True" FontFamily="Consolas" FontSize="11"
             VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Auto" TextWrapping="NoWrap"/>
  </Grid>
</Window>
'@

function New-MainWindow {
    $reader = New-Object System.Xml.XmlNodeReader $xaml
    $win = [Windows.Markup.XamlReader]::Load($reader)
    $ns = New-Object System.Xml.XmlNamespaceManager($xaml.NameTable)
    $ns.AddNamespace('x', 'http://schemas.microsoft.com/winfx/2006/xaml')
    $map = @{}
    foreach ($n in $xaml.SelectNodes('//*[@x:Name]', $ns)) {
        $name = $n.GetAttribute('Name', 'http://schemas.microsoft.com/winfx/2006/xaml')
        $map[$name] = $win.FindName($name)
    }
    $script:Window = $win
    $script:ui = $map
}

$script:ActionButtons = 'ReloadServersButton', 'RefreshButton', 'BrowseButton', 'ValidateButton', 'LoadAcmeButton', 'UseInstalledButton', 'RefreshInstalledButton', 'ImportButton', 'EnableButton', 'ConnectorPreviewButton', 'ConnectorUpdateButton', 'VerifyButton', 'LoadOldButton', 'RemoveButton',
'AuthRenewButton', 'CsrCreateButton', 'CsrCompleteButton', 'RollbackButton', 'EdgePackageButton', 'HaproxyPackageButton', 'AuthUploadButton', 'HybridAppCheckButton', 'HybridAppSetupButton', 'ReportRunButton', 'ReportTaskButton', 'UpdateCheckButton', 'UrlCheckButton', 'UrlFixButton', 'SecurityCheckButton', 'TlsFixButton', 'OwaCveFixButton', 'OwaCveRevertButton', 'HealthCheckerButton', 'AsaCheckButton', 'AsaRollButton', 'MailSecCheckButton', 'DanePublishButton', 'DaneCleanupButton', 'MtaStsCreateButton', 'GraphCheckButton', 'GraphEnableButton', 'FreeBusyButton', 'CloudFindButton', 'CloudLinkButton', 'CloudSyncButton', 'CloudVerifyButton', 'ExoCheckButton', 'ExoUpdateButton', 'LeTaskCreateButton', 'LeTaskTestButton', 'RestartButton',
'LeInstallModuleButton', 'LeRecheckModuleButton', 'LeZeroSslEabButton', 'LeCfTestButton', 'LeFillCertButton', 'LeFillNamesButton', 'LePluginParamsButton', 'LeTestHttpButton', 'LeRequestButton', 'LeCheckDnsButton', 'LeContinueButton', 'LeCleanupButton',
'MaintPreflightButton', 'MaintEnterButton', 'MaintPrereqButton', 'MaintTuningButton', 'MaintStatusButton', 'MaintExitButton', 'MaintDotNetBrowse', 'MaintVc2012Browse', 'MaintVc2013Browse',
'DryRunCheck'   # locked too: actions read Dry run at every step, and Write-Log lets the window take clicks mid-action

function Invoke-UiAction {
    param([string]$Name, [scriptblock]$Body)
    $script:Window.Cursor = [System.Windows.Input.Cursors]::Wait
    foreach ($b in $script:ActionButtons) { $script:ui[$b].IsEnabled = $false }
    Update-Ui
    try { & $Body }
    catch {
        Write-Log "$Name failed: $($_.Exception.Message)" ERROR
        [void][System.Windows.MessageBox]::Show($script:Window, $_.Exception.Message, "$Name failed",
            [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Error)
    }
    finally {
        foreach ($b in $script:ActionButtons) { $script:ui[$b].IsEnabled = $true }
        $script:Window.Cursor = $null
    }
}

function Update-ModeBanner {
    if (Test-DryRun) {
        $script:ui.StatusText.Text = 'Exchange Certificate Swap  -  DRY RUN (no changes)'
        $script:ui.StatusText.Foreground = [System.Windows.Media.Brushes]::DarkGreen
    }
    else {
        $script:ui.StatusText.Text = 'Exchange Certificate Swap  -  LIVE MODE (changes will be made)'
        $script:ui.StatusText.Foreground = [System.Windows.Media.Brushes]::Firebrick
    }
}

function Register-UiEvents {
    $ui = $script:ui
    $ui.DryRunCheck.Add_Checked({ Update-ModeBanner; Write-Log 'Dry run ON.' })
    $ui.DryRunCheck.Add_Unchecked({ Update-ModeBanner; Write-Log 'Dry run OFF - LIVE MODE.' WARN })
    $ui.ReloadServersButton.Add_Click({ Invoke-UiAction 'Reload servers' { Update-ServerList } })
    $ui.RefreshButton.Add_Click({ Invoke-UiAction 'Inventory' { Update-Inventory } })
    $ui.BrowseButton.Add_Click({
            $dlg = New-Object Microsoft.Win32.OpenFileDialog
            $dlg.Filter = 'Certificate (*.pfx;*.p12)|*.pfx;*.p12|All files (*.*)|*.*'
            if ($dlg.ShowDialog($script:Window)) { $script:ui.PfxPathBox.Text = $dlg.FileName }
        })
    $ui.PfxPathBox.Add_TextChanged({ Reset-Validation })
    $ui.LoadAcmeButton.Add_Click({ Invoke-UiAction 'Load ACME certificate' { Invoke-LoadAcmeSaved } })
    $ui.UseInstalledButton.Add_Click({ Invoke-UiAction 'Use installed certificate' { Invoke-UseInstalledCertificate } })
    $ui.RefreshInstalledButton.Add_Click({ Invoke-UiAction 'Refresh installed certificates' { Update-InventoryAndInstalled } })
    $ui.PfxPasswordBox.Add_PasswordChanged({ Reset-Validation })
    $ui.ValidateButton.Add_Click({ Invoke-UiAction 'Validate' { Invoke-ValidatePfx } })
    $ui.ImportButton.Add_Click({ Invoke-UiAction 'Import' { Invoke-ImportCertificate } })
    $ui.EnableButton.Add_Click({ Invoke-UiAction 'Enable' { Invoke-EnableCertificate } })
    $ui.ConnectorPreviewButton.Add_Click({ Invoke-UiAction 'Connector preview' { Update-ConnectorPreview } })
    $ui.ConnectorUpdateButton.Add_Click({ Invoke-UiAction 'Update connectors' { Invoke-UpdateConnectors } })
    $ui.VerifyButton.Add_Click({ Invoke-UiAction 'Verify' { Invoke-Verify } })
    $ui.LoadOldButton.Add_Click({ Invoke-UiAction 'Load candidates' { Update-OldCandidates } })
    $ui.RemoveButton.Add_Click({ Invoke-UiAction 'Remove' { Invoke-RemoveOld } })
    $ui.AuthRenewButton.Add_Click({ Invoke-UiAction 'Auth certificate' { Invoke-AuthCertificate } })
    $ui.AuthUploadButton.Add_Click({ Invoke-UiAction 'Upload Auth certificate' { Invoke-UploadAuthToEntra } })
    $ui.HybridAppCheckButton.Add_Click({ Invoke-UiAction 'Check hybrid app' { Invoke-CheckHybridApp } })
    $ui.HybridAppSetupButton.Add_Click({ Invoke-UiAction 'Set up dedicated hybrid app' { Invoke-SetupHybridApp } })
    $ui.ReportRunButton.Add_Click({ Invoke-UiAction 'Certificate report' { Invoke-ExpiryReportUi } })
    $ui.ReportTaskButton.Add_Click({ Invoke-UiAction 'Certificate report task' { New-ReportTask } })
    $ui.UpdateCheckButton.Add_Click({ Invoke-UiAction 'Check for updates' { Invoke-UpdateCheck } })
    $ui.UrlCheckButton.Add_Click({ Invoke-UiAction 'Check URLs' { Invoke-UrlCheck } })
    $ui.UrlFixButton.Add_Click({ Invoke-UiAction 'Fix URLs' { Invoke-UrlFix } })
    $ui.SecurityCheckButton.Add_Click({ Invoke-UiAction 'Server security check' { Invoke-SecurityCheck } })
    $ui.TlsFixButton.Add_Click({ Invoke-UiAction 'Fix TLS settings' { Invoke-TlsFix } })
    $ui.OwaCveFixButton.Add_Click({ Invoke-UiAction 'CVE-2026-145693 mitigation' { Invoke-OwaCveMitigation } })
    $ui.OwaCveRevertButton.Add_Click({ Invoke-UiAction 'Remove CVE-2026-145693 mitigation' { Invoke-OwaCveRevert } })
    $ui.HealthCheckerButton.Add_Click({ Invoke-UiAction 'Health Checker' { Start-HealthChecker } })
    $ui.AsaCheckButton.Add_Click({ Invoke-UiAction 'Check ASA' { Invoke-AsaCheck } })
    $ui.AsaRollButton.Add_Click({ Invoke-UiAction 'Roll ASA credential' { Invoke-AsaRoll } })
    $ui.MailSecCheckButton.Add_Click({ Invoke-UiAction 'Mail security check' { Invoke-MailSecurityCheck } })
    $ui.DanePublishButton.Add_Click({ Invoke-UiAction 'Publish TLSA' { Invoke-DanePublish } })
    $ui.DaneCleanupButton.Add_Click({ Invoke-UiAction 'Remove old TLSA records' { Invoke-DaneCleanup } })
    $ui.MtaStsCreateButton.Add_Click({ Invoke-UiAction 'MTA-STS files' { New-MtaStsFiles } })
    $ui.GraphCheckButton.Add_Click({ Invoke-UiAction 'Graph API readiness' { Invoke-GraphCheck } })
    $ui.GraphEnableButton.Add_Click({ Invoke-UiAction 'Enable Graph API flow' { Invoke-GraphEnable } })
    $ui.FreeBusyButton.Add_Click({ Invoke-UiAction 'Free/busy test' { Invoke-FreeBusyTest } })
    $ts = Get-ToolSettings
    $ui.MaintStateText.Text = "$(Get-MaintLocalServer)  |  run the pre-flight check or Status to read the DAG and maintenance state."
    $ui.ToolVersionText.Text = "This is ExchangeCertTool $($script:ToolVersion) ($($script:ToolPath)). Updates come from the GitHub releases of $($script:UpdateRepo)."
    $ui.UpdateAtStartCheck.IsChecked = [bool]$ts.CheckUpdates
    if (@($ts.ReportEndpoints).Count) { $ui.ReportEndpointsBox.Text = (@($ts.ReportEndpoints) -join ', ') }
    if ($ts.ReportWarnDays) { $ui.ReportWarnDaysBox.Text = "$($ts.ReportWarnDays)" }
    $ui.UpdateAtStartCheck.Add_Click({ $s = Get-ToolSettings; $s.CheckUpdates = [bool]$script:ui.UpdateAtStartCheck.IsChecked; Save-ToolSettings $s; Write-Log "Update check at start: $(if ($s.CheckUpdates) { 'on' } else { 'off' })." })
    $ui.CloudFindButton.Add_Click({ Invoke-UiAction 'Find mailboxes' { Find-CloudOnlyMailboxes } })
    $ui.CloudLinkButton.Add_Click({ Invoke-UiAction 'Link cloud mailbox' { Invoke-CloudMailboxLink } })
    $ui.CloudSyncButton.Add_Click({ Invoke-UiAction 'Sync now' { Invoke-CloudDeltaSync } })
    $ui.CloudEngineCombo.Add_SelectionChanged({ $script:ui.SyncServerBox.IsEnabled = ([int]$script:ui.CloudEngineCombo.SelectedIndex -eq 0) })
    $ui.CloudVerifyButton.Add_Click({ Invoke-UiAction 'Verify cloud mailboxes' { Invoke-CloudMailboxVerify } })
    $ui.ExoCheckButton.Add_Click({ Invoke-UiAction 'Exchange Online connectors' { [void](Get-ExoConnectorPlanLive) } })
    $ui.ExoUpdateButton.Add_Click({ Invoke-UiAction 'Step D' { Invoke-UpdateExoConnectors } })
    $ui.LeTaskCreateButton.Add_Click({ Invoke-UiAction 'Renewal task' { New-RenewTask } })
    $ui.LeTaskTestButton.Add_Click({ Invoke-UiAction 'Test renewal task' { Test-RenewTask } })
    $ui.PopImapCheck.Add_Checked({
            # Suggest the POP/IMAP host name (only when nothing was typed yet and a certificate is validated)
            if ($script:ui.PopImapNameBox.Text.Trim() -or -not $script:State.Validated -or -not (Test-ExchangeAvailable)) { return }
            try {
                $srv = @(Get-SelectedServers)[0]
                if (-not $srv) { return }
                $cur = "$((Get-PopSettings -Server $srv -ErrorAction Stop).X509CertificateName)"
                $t = Get-PopImapTarget -Server $srv -Current $cur
                $script:ui.PopImapNameBox.Text = $t.Name
                Write-Log "POP/IMAP host name suggested: $($t.Name) ($($t.Source)). Change it on tab 3 if clients use another name."
            }
            catch { Write-Log "Could not suggest a POP/IMAP name: $($_.Exception.Message)" WARN }
        })
    $script:Window.Add_Closed({ if ($script:ExoConnectedByTool) { try { Disconnect-ExchangeOnline -Confirm:$false -ErrorAction Stop } catch { } } })
    $ui.CsrCreateButton.Add_Click({ Invoke-UiAction 'Create CSR' { New-CertificateRequest } })
    $ui.CsrCompleteButton.Add_Click({ Invoke-UiAction 'Complete pending request' { Complete-CertificateRequest } })
    $ui.RollbackButton.Add_Click({ Invoke-UiAction 'Roll back' { Invoke-Rollback } })
    $ui.EdgePackageButton.Add_Click({ Invoke-UiAction 'Edge package' { New-EdgePackage } })
    $ui.HaproxyPackageButton.Add_Click({ Invoke-UiAction 'HAProxy package' { New-HaproxyPackage } })
    $ui.RestartButton.Add_Click({ Invoke-UiAction 'Rolling restart' { Invoke-RollingRestart } })
    $ui.MaintPreflightButton.Add_Click({ Invoke-UiAction 'Pre-flight check' { Invoke-MaintStep -Step PreFlight -Options (Get-MaintUiOptions) } })
    $ui.MaintEnterButton.Add_Click({ Invoke-UiAction 'Enter maintenance' { Invoke-MaintStep -Step Enter -Options (Get-MaintUiOptions) } })
    $ui.MaintPrereqButton.Add_Click({ Invoke-UiAction 'Install prerequisites' { Invoke-MaintStep -Step Prereqs -Options (Get-MaintUiOptions) } })
    $ui.MaintTuningButton.Add_Click({ Invoke-UiAction 'OS tuning' { Invoke-MaintStep -Step Tuning -Options (Get-MaintUiOptions) } })
    $ui.MaintStatusButton.Add_Click({ Invoke-UiAction 'Maintenance status' { Invoke-MaintStep -Step Status -Options (Get-MaintUiOptions) } })
    $ui.MaintExitButton.Add_Click({ Invoke-UiAction 'Exit maintenance' { Invoke-MaintStep -Step Exit -Options (Get-MaintUiOptions) } })
    $ui.MaintDotNetBrowse.Add_Click({ Select-MaintInstaller $script:ui.MaintDotNetBox '.NET Framework 4.8.1 (ndp481*.exe)|ndp481*.exe|All files (*.exe)|*.exe' })
    $ui.MaintVc2012Browse.Add_Click({ Select-MaintInstaller $script:ui.MaintVc2012Box 'VC++ redistributable (vcredist_x64.exe)|vcredist_x64.exe|All files (*.exe)|*.exe' })
    $ui.MaintVc2013Browse.Add_Click({ Select-MaintInstaller $script:ui.MaintVc2013Box 'VC++ redistributable (vcredist_x64.exe)|vcredist_x64.exe|All files (*.exe)|*.exe' })
    $ui.LeInstallModuleButton.Add_Click({ Invoke-UiAction 'Install Posh-ACME' { Install-PoshAcme } })
    $ui.LeFillNamesButton.Add_Click({ Invoke-UiAction 'Fill names' { Set-LeNamesFromExchange } })
    $ui.LeFillCertButton.Add_Click({ Invoke-UiAction 'Fill from certificate' { [void](Set-LeNamesFromCurrentCert) } })
    foreach ($pr in $script:AcmeProviders) { [void]$ui.LeProviderCombo.Items.Add($pr.Label) }
    $ui.LeProviderCombo.SelectedIndex = 0
    Update-AcmeProviderUi
    $ui.LeProviderCombo.Add_SelectionChanged({ Update-AcmeProviderUi })
    $ui.LeZeroSslEabButton.Add_Click({ Invoke-UiAction 'ZeroSSL EAB' { Get-ZeroSslEab } })
    $ui.LeCfTestButton.Add_Click({ Invoke-UiAction 'Cloudflare test' { $script:ui.LeCfRadio.IsChecked = $true; [void](Test-CloudflareSetup) } })
    $ui.LeCfTokenBox.Add_PasswordChanged({ if ($script:ui.LeCfTokenBox.Password) { $script:ui.LeCfRadio.IsChecked = $true } })
    Restore-CfToken
    # Save as soon as "Remember" is ticked or the token is edited, not only after a successful test or order: the tool
    # restarts after a self-update, and a token that was never saved was lost then.
    $ui.LeCfRememberCheck.Add_Checked({ Save-CfToken })
    $ui.LeCfRememberCheck.Add_Unchecked({ Save-CfToken })
    $ui.LeCfTokenBox.Add_LostFocus({ if ($script:ui.LeCfRememberCheck.IsChecked) { Save-CfToken } })
    $script:Window.Add_Closing({ if ($script:ui.LeCfRememberCheck.IsChecked) { Save-CfToken } })
    $ui.LeRecheckModuleButton.Add_Click({ Invoke-UiAction 'Re-check Posh-ACME' { Update-LeModuleStatus } })
    $ui.LePluginParamsButton.Add_Click({ Invoke-UiAction 'Plugin parameters' { Show-LePluginParams } })
    $ui.LeTestHttpButton.Add_Click({ Invoke-UiAction 'HTTP-01 test' { Test-LeHttpSetup } })
    $ui.LeRequestButton.Add_Click({ Invoke-UiAction 'Certificate request' { Start-LeRequest } })
    $ui.LeCheckDnsButton.Add_Click({ Invoke-UiAction 'Check DNS' { [void](Test-LeDnsRecords) } })
    $ui.LeContinueButton.Add_Click({ Invoke-UiAction 'Continue' {
                if (-not @($script:Le.Challenges).Count) { throw 'Nothing to continue - click "Request certificate" first.' }
                Complete-LeRequest } })
    $ui.LeCleanupButton.Add_Click({ Invoke-UiAction 'Clean up' { Clear-LeChallenges } })
    $script:Window.Add_ContentRendered({
            Update-LeModuleStatus
            if (Test-ExchangeAvailable) { Invoke-UiAction 'Load servers' { Update-ServerList; Update-Inventory; Update-InstalledCertList; Invoke-LeAutoFill } }
            else {
                Write-Log 'Exchange cmdlets not available - only PFX checks will work. Run on an Exchange server.' ERROR
                $script:ui.StatusText.Text = 'Exchange cmdlets NOT loaded - run on an Exchange server'
                $script:ui.StatusText.Foreground = [System.Windows.Media.Brushes]::Firebrick
            }
        })
}

# ---------------------------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------------------------
if ($LoadOnly) {
    New-MainWindow
    Register-UiEvents
    return
}

Write-Log "ExchangeCertTool $($script:ToolVersion) - Exchange Certificate Swap started by $env:USERDOMAIN\$env:USERNAME on $env:COMPUTERNAME. Log: $script:LogFile"
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { Write-Log 'Not running elevated - Exchange certificate cmdlets may fail. Use "Run as administrator".' WARN }

# Load Exchange cmdlets at script scope (dot-sourcing inside a function would hide them).
if (-not (Test-ExchangeAvailable)) {
    $remoteExchange = if ($env:ExchangeInstallPath) { Join-Path $env:ExchangeInstallPath 'bin\RemoteExchange.ps1' } else { $null }
    if ($remoteExchange -and (Test-Path -LiteralPath $remoteExchange)) {
        Write-Log "Connecting Exchange Management Shell via $remoteExchange ..."
        $ErrorActionPreference = 'Continue'
        try { . $remoteExchange; Connect-ExchangeServer -auto -ClientApplication:ManagementShell | Out-Null }
        catch { Write-Log "Connect-ExchangeServer failed: $($_.Exception.Message)" WARN }
        $ErrorActionPreference = 'Stop'
    }
}
if (-not (Test-ExchangeAvailable)) {
    try { Add-PSSnapin Microsoft.Exchange.Management.PowerShell.SnapIn -ErrorAction Stop; Write-Log 'Loaded Exchange snap-in.' }
    catch { Write-Log "Exchange snap-in not available: $($_.Exception.Message)" WARN }
}
if (Test-ExchangeAvailable) { Write-Log 'Exchange cmdlets available.' OK }

if ($Report) {
    Invoke-ExpiryReportRun
    Write-Log "Report run finished (exit code $script:ReportExitCode). Log: $script:LogFile"
    exit $script:ReportExitCode
}

if ($Maintenance) {
    $script:ConsoleMode = $true; $script:ConsoleLive = [bool]$Live
    $opts = @{ PartnerServer = $PartnerServer; DagName = $DagName; MaxQueueLength = $MaxQueueLength; TimeoutMinutes = $TimeoutMinutes
        DotNetInstaller = $DotNetInstaller; Vc2012Installer = $Vc2012Installer; Vc2013Installer = $Vc2013Installer; PageFileMB = $PageFileMB; Rebalance = [bool]$Rebalance }
    try { Invoke-MaintStep -Step $Maintenance -Options $opts }
    catch { Write-Log "Maintenance step $Maintenance stopped: $($_.Exception.Message)" ERROR }
    Write-Log "Maintenance step $Maintenance finished (exit code $script:MaintExitCode). Log: $script:LogFile"
    exit $script:MaintExitCode
}

if ($Renew) {
    Invoke-UnattendedRenewal
    Write-Log "Renewal run finished (exit code $script:RenewExitCode). Log: $script:LogFile"
    exit $script:RenewExitCode
}

New-MainWindow
$script:ui.LogBox.Text = (Get-Content -LiteralPath $script:LogFile -Raw)
Register-UiEvents
Update-ModeBanner
if ((Get-ToolSettings).CheckUpdates) {
    $script:Window.Add_ContentRendered({ Invoke-UiAction 'Update check' { Invoke-UpdateCheck -Startup } })
}
[void]$script:Window.ShowDialog()
Write-Log 'Tool closed.'
