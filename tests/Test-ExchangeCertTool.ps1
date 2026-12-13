#Requires -Version 5.1
<#
    Offline self-check for ExchangeCertTool.ps1. Needs no Exchange and changes nothing:
    the Exchange cmdlets are mocked, DNS lookups are mocked, no certificate or private key is created
    (the X509 tests use public certificates from the local Trusted Root store, read-only).

        powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File .\tests\Test-ExchangeCertTool.ps1

    Exit code 0 = all checks passed.
#>
$ErrorActionPreference = 'Stop'
$tool = Join-Path $PSScriptRoot '..\ExchangeCertTool.ps1'
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('certtool-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $tmp | Out-Null
$script:Failures = 0
function Assert-That([string]$Name, [bool]$Ok) {
    if ($Ok) { Write-Host "PASS  $Name" -ForegroundColor Green } else { Write-Host "FAIL  $Name" -ForegroundColor Red; $script:Failures++ }
}

# ---------------------------------------------------------------------------------------------
# Fake Exchange organisation: EX01 + EX02, old Let's Encrypt certificate on IIS, hybrid pinned to it
# ---------------------------------------------------------------------------------------------
$oldTls = "<I>CN=R11, O=Let's Encrypt, C=US<S>CN=mail.contoso.com"
function New-MockCert($Thumb, $Subject, $Issuer, $Services, $Days, [bool]$SelfSigned = $false, [string[]]$Domains = @()) {
    [pscustomobject]@{ Thumbprint = $Thumb; Subject = $Subject; Issuer = $Issuer; Services = $Services; NotAfter = (Get-Date).AddDays($Days)
        IsSelfSigned = $SelfSigned; CertificateDomains = $Domains; Status = 'Valid'; PrivateKeyExportable = $true; HasPrivateKey = $true }
}
function Reset-MockOrg {
    $global:Calls = New-Object System.Collections.Generic.List[string]
    $global:Org = @{
        Certs      = @{}
        Transport  = @{ EX01 = 'SELF1'; EX02 = 'SELF2' }
        Auth       = 'AUTH1'
        AuthNext   = $null
        AuthNextDate = $null
        Send       = @([pscustomobject]@{ Identity = 'Outbound to Office 365'; TlsCertificateName = $oldTls; SourceTransportServers = @('EX01', 'EX02'); Fqdn = 'mail.contoso.com' })
        Receive    = @{}
        Hybrid     = $oldTls
        Pop        = @{ EX01 = 'mail.contoso.com'; EX02 = 'mail.contoso.com' }
        PopConn    = @()     # ExternalConnectionSettings, e.g. 'mail.contoso.com:995:SSL'
        NewCert    = (New-MockCert 'NEW1' 'CN=mail.contoso.com' "CN=R12, O=Let's Encrypt, C=US" 'None' 89 $false @('mail.contoso.com', 'autodiscover.contoso.com'))
    }
    foreach ($s in 'EX01', 'EX02') {
        $Org.Certs[$s] = New-Object System.Collections.ArrayList   # List[object] breaks @() on PowerShell 5.1 build 26100
        [void]$Org.Certs[$s].Add((New-MockCert 'OLD1' 'CN=mail.contoso.com' "CN=R11, O=Let's Encrypt, C=US" 'IIS, SMTP' 10 $false @('mail.contoso.com', 'autodiscover.contoso.com')))
        [void]$Org.Certs[$s].Add((New-MockCert "SELF$($s.Substring(3))" "CN=$s" "CN=$s" 'IIS, SMTP' 1500 $true @($s.ToLower())))
        [void]$Org.Certs[$s].Add((New-MockCert 'AUTH1' 'CN=Microsoft Exchange Server Auth Certificate' 'CN=Microsoft Exchange Server Auth Certificate' 'SMTP' 1000 $true))
        [void]$Org.Certs[$s].Add((New-MockCert 'OTHER1' 'CN=legacy.contoso.com' 'CN=Some CA' 'None' 200 $false @('legacy.contoso.com')))
        $Org.Receive[$s] = @(
            [pscustomobject]@{ Identity = "$s\Default Frontend $s"; TlsCertificateName = $(if ($s -eq 'EX01') { $oldTls } else { $null }); Bindings = @('0.0.0.0:25'); TransportRole = 'FrontendTransport'; Fqdn = "$($s.ToLower()).contoso.local" }
            [pscustomobject]@{ Identity = "$s\Client Frontend $s"; TlsCertificateName = $null; Bindings = @('0.0.0.0:587'); TransportRole = 'FrontendTransport'; Fqdn = "$($s.ToLower()).contoso.local" }
        )
    }
}
Reset-MockOrg

function global:Get-ExchangeServer { 'EX01', 'EX02' | ForEach-Object { [pscustomobject]@{ Name = $_; Fqdn = "$($_.ToLower()).contoso.local"; ServerRole = 'Mailbox'; AdminDisplayVersion = 'Version 15.2 (Build 1544.4)' } } }
function global:Get-AuthConfig { [pscustomobject]@{ CurrentCertificateThumbprint = $Org.Auth; PreviousCertificateThumbprint = $null; NextCertificateThumbprint = $Org.AuthNext; NextCertificateEffectiveDate = $Org.AuthNextDate } }
function global:Get-TransportService { [CmdletBinding()] param($Identity) [pscustomobject]@{ InternalTransportCertificateThumbprint = $Org.Transport["$Identity"] } }
function global:Set-TransportService { [CmdletBinding()] param($Identity, $InternalTransportCertificateThumbprint) $Calls.Add("Set-TransportService $Identity"); $Org.Transport["$Identity"] = $InternalTransportCertificateThumbprint }
function global:Get-ExchangeCertificate {
    [CmdletBinding()] param($Server, $Thumbprint)
    $list = @($Org.Certs["$Server"])
    if ($Thumbprint) { $c = $list | Where-Object { $_.Thumbprint -eq $Thumbprint }; if (-not $c) { throw "certificate $Thumbprint not found on $Server" }; return $c }
    $list
}
function global:Import-ExchangeCertificate {
    [CmdletBinding()] param($Server, $FileData, $Password, $PrivateKeyExportable)
    $Calls.Add("Import-ExchangeCertificate $Server")
    $c = $Org.NewCert.PSObject.Copy(); [void]$Org.Certs["$Server"].Add($c); $c
}
function global:Enable-ExchangeCertificate {
    [CmdletBinding()] param($Server, $Thumbprint, $Services, [switch]$Force)
    $Calls.Add("Enable-ExchangeCertificate $Server $Thumbprint $($Services -join ',')")
    foreach ($c in $Org.Certs["$Server"]) {
        if ($c.Thumbprint -eq $Thumbprint) { $c.Services = (@(("$($c.Services)" -split '\s*,\s*') + @($Services) | Where-Object { $_ -and $_ -ne 'None' } | Select-Object -Unique) -join ', ') }
        elseif (@($Services) -contains 'IIS' -and -not $c.IsSelfSigned) { $c.Services = (@(("$($c.Services)" -split '\s*,\s*') | Where-Object { $_ -ne 'IIS' }) -join ', ') }
    }
}
function global:Remove-ExchangeCertificate { [CmdletBinding(SupportsShouldProcess)] param($Server, $Thumbprint) $Calls.Add("Remove-ExchangeCertificate $Server $Thumbprint"); $Org.Certs["$Server"].Remove(($Org.Certs["$Server"] | Where-Object { $_.Thumbprint -eq $Thumbprint })) }
function global:Export-ExchangeCertificate { [CmdletBinding()] param($Server, $Thumbprint, [switch]$BinaryEncoded, $Password) $Calls.Add("Export-ExchangeCertificate $Server"); , [byte[]](1..200) }
function global:New-ExchangeCertificate { [CmdletBinding()] param() $Calls.Add('New-ExchangeCertificate') }
function global:Set-AuthConfig {
    [CmdletBinding(SupportsShouldProcess)] param($NewCertificateThumbprint, $NewCertificateEffectiveDate, [switch]$PublishCertificate, [switch]$ClearPreviousCertificate, [switch]$Force)
    if ($NewCertificateThumbprint) { $Calls.Add("Set-AuthConfig -NewCertificateThumbprint $NewCertificateThumbprint"); $Org.AuthNext = $NewCertificateThumbprint; $Org.AuthNextDate = $NewCertificateEffectiveDate }
    if ($PublishCertificate) { $Calls.Add('Set-AuthConfig -PublishCertificate'); $Org.Auth = $Org.AuthNext; $Org.AuthNext = $null; $Org.AuthNextDate = $null }
    if ($ClearPreviousCertificate) { $Calls.Add('Set-AuthConfig -ClearPreviousCertificate') }
}
function global:Get-SendConnector { [CmdletBinding()] param($Identity) if ($Identity) { $Org.Send | Where-Object { $_.Identity -eq "$Identity" } } else { $Org.Send } }
function global:Set-SendConnector { [CmdletBinding()] param($Identity, $TlsCertificateName) $Calls.Add("Set-SendConnector $Identity"); ($Org.Send | Where-Object { $_.Identity -eq "$Identity" }).TlsCertificateName = $TlsCertificateName }
function global:Get-ReceiveConnector {
    [CmdletBinding()] param($Server, $Identity)
    if ($Identity) { return ($Org.Receive.Values | ForEach-Object { $_ } | Where-Object { $_.Identity -eq "$Identity" }) }
    $Org.Receive["$Server"]
}
function global:Set-ReceiveConnector { [CmdletBinding()] param($Identity, $TlsCertificateName) $Calls.Add("Set-ReceiveConnector $Identity"); ($Org.Receive.Values | ForEach-Object { $_ } | Where-Object { $_.Identity -eq "$Identity" }).TlsCertificateName = $TlsCertificateName }
function global:Get-HybridConfiguration { [CmdletBinding()] param() if ($null -ne $Org.Hybrid) { [pscustomobject]@{ TlsCertificateName = $Org.Hybrid } } }
function global:Set-HybridConfiguration { [CmdletBinding()] param($TlsCertificateName) $Calls.Add('Set-HybridConfiguration'); $Org.Hybrid = $TlsCertificateName }
function global:Get-AcceptedDomain { [pscustomobject]@{ DomainName = 'contoso.com'; DomainType = 'Authoritative'; Default = $true }; [pscustomobject]@{ DomainName = 'fabrikam.com'; DomainType = 'Authoritative'; Default = $false } }
function global:Get-PopSettings { [CmdletBinding()] param($Server) [pscustomobject]@{ X509CertificateName = $Org.Pop["$Server"]; ExternalConnectionSettings = @($Org.PopConn); InternalConnectionSettings = @() } }
function global:Get-ImapSettings { [CmdletBinding()] param($Server) [pscustomobject]@{ X509CertificateName = $Org.Pop["$Server"]; ExternalConnectionSettings = @($Org.PopConn); InternalConnectionSettings = @() } }
function global:Set-PopSettings { [CmdletBinding()] param($Server, $X509CertificateName) $Calls.Add("Set-PopSettings $Server"); $Org.Pop["$Server"] = $X509CertificateName }
function global:Set-ImapSettings { [CmdletBinding()] param($Server, $X509CertificateName) $Calls.Add("Set-ImapSettings $Server"); $Org.Pop["$Server"] = $X509CertificateName }
function global:Get-ClientAccessService { [CmdletBinding()] param($Identity) [pscustomobject]@{ AutoDiscoverServiceInternalUri = 'https://autodiscover.contoso.com/Autodiscover/Autodiscover.xml' } }
foreach ($v in 'Owa', 'Ecp', 'WebServices', 'Oab', 'ActiveSync', 'Mapi') {
    Set-Item -Path "function:global:Get-${v}VirtualDirectory" -Value { [CmdletBinding()] param($Server, [switch]$ADPropertiesOnly) [pscustomobject]@{ InternalUrl = 'https://mail.contoso.com/x'; ExternalUrl = 'https://mail.contoso.com/x' } }
}

# ---------------------------------------------------------------------------------------------
# Load the tool (functions + hidden window)
# ---------------------------------------------------------------------------------------------
. $tool -LoadOnly -LogDirectory $tmp
$script:Unattended = $true          # confirmations are automatic, no message boxes
$script:CfTokenFile = Join-Path $tmp 'cf.dpapi'
$script:RenewalProfileFile = Join-Path $tmp 'renewal.json'
$script:AuthRotationFile = Join-Path $tmp 'auth-rotation.json'   # never the real %LOCALAPPDATA%
$script:HybridAppScriptPath = Join-Path $tmp 'hybridapp\ConfigureExchangeHybridApplication.ps1'
$script:SettingsFile = Join-Path $tmp 'settings.json'
$env:POSHACME_HOME = Join-Path $tmp 'pa'   # empty: keeps the real Posh-ACME folder out of the tests
New-Item -ItemType Directory -Path $env:POSHACME_HOME | Out-Null
$logText = { Get-Content -LiteralPath $script:LogFile -Raw }
$script:RealFindAcme = ${function:Find-AcmeSavedCertificates}   # kept before a test replaces it with a mock

# DNS is mocked: contoso.com MX = mail.contoso.com (these servers), fabrikam.com MX = old.fabrikam.com
$script:MockTlsa = @{}
function Resolve-PublicName { param($Name, $Type) switch ($Name) { 'contoso.com' { [pscustomobject]@{ Type = 'MX'; NameExchange = 'mail.contoso.com' } } 'fabrikam.com' { [pscustomobject]@{ Type = 'MX'; NameExchange = 'contoso-com.mail.protection.outlook.com' } } } }
function Get-PublicTlsa { param($Name) if ($script:MockTlsa.ContainsKey($Name)) { return , @($script:MockTlsa[$Name]) }; , @() }
function Get-RemoteTlsCertificate { param($HostName, $Port, $SniName, [switch]$StartTls, $TimeoutMs) $s = ($HostName -split '\.')[0].ToUpper(); $iis = $Org.Certs[$s] | Where-Object { -not $_.IsSelfSigned -and $_.Services -match 'IIS' } | Select-Object -First 1; [pscustomobject]@{ Thumbprint = $iis.Thumbprint; Subject = $iis.Subject; NotAfter = $iis.NotAfter; Protocol = 'Tls12' } }

# ---------------------------------------------------------------------------------------------
# Window and plumbing
# ---------------------------------------------------------------------------------------------
Assert-That 'window builds and every action button exists' (@($script:ActionButtons | Where-Object { -not $script:ui[$_] }).Count -eq 0)
Assert-That 'new option controls exist' ([bool]($script:ui.PopImapCheck -and $script:ui.AuthRenewButton -and $script:ui.RestartButton -and $script:ui.CsrCreateButton))
Assert-That 'Write-Log writes nothing to the pipeline' (@(Write-Log 'pipeline test').Count -eq 0)
$global:DryWhileRunning = $null
Invoke-UiAction 'dry run lock test' { $global:DryWhileRunning = $script:ui.DryRunCheck.IsEnabled }
Assert-That 'Dry run checkbox is locked while an action runs, unlocked after' ($global:DryWhileRunning -eq $false -and $script:ui.DryRunCheck.IsEnabled)
Update-ServerList
Assert-That 'hidden ListBox: all servers selected' (@(Get-SelectedServers).Count -eq 2)
$script:ui.ServerList.SelectedItems.Clear(); [void]$script:ui.ServerList.SelectedItems.Add('EX02')
Assert-That 'hidden ListBox: selection by name' ((@(Get-SelectedServers) -join ',') -eq 'EX02')
$script:ui.ServerList.SelectAll()

# ---------------------------------------------------------------------------------------------
# DER / DANE helpers against public root certificates (read-only)
# ---------------------------------------------------------------------------------------------
function Get-DerTlv([int]$Tag, [byte[]]$Content) {
    $n = $Content.Length
    $len = if ($n -lt 128) { @($n) } elseif ($n -lt 256) { @(0x81, $n) } else { @(0x82, ($n -shr 8), ($n -band 255)) }
    , [byte[]](@($Tag) + $len + $Content)
}
$roots = @(Get-ChildItem Cert:\LocalMachine\Root | Where-Object { $_.PublicKey.Oid.Value -eq '1.2.840.113549.1.1.1' -and (ConvertTo-HexString $_.PublicKey.EncodedParameters.RawData) -eq '0500' } | Select-Object -First 15)
$spkiOk = $roots.Count -gt 0
foreach ($r in $roots) {
    $alg = Get-DerTlv 0x30 ([byte[]](0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01, 0x05, 0x00))
    $expected = Get-DerTlv 0x30 ([byte[]]($alg + (Get-DerTlv 0x03 ([byte[]](@(0) + $r.PublicKey.EncodedKeyValue.RawData)))))
    if ((ConvertTo-HexString (Get-CertSpki $r)) -ne (ConvertTo-HexString $expected)) { $spkiOk = $false; Write-Host "  SPKI mismatch: $($r.Subject)" }
}
Assert-That "Get-CertSpki matches an independently built SPKI ($($roots.Count) RSA root certificates)" $spkiOk

$leafCert = $roots[0]; $caCert = $roots[1]
$sha = { param([byte[]]$b) ConvertTo-HexString ([System.Security.Cryptography.SHA256]::Create().ComputeHash($b)) }
$spkiHash = & $sha (Get-CertSpki $leafCert)
Assert-That 'TLSA parse: Google format' ((ConvertFrom-TlsaData "3 1 1 $($spkiHash.ToLower())").Data -eq $spkiHash)
Assert-That 'TLSA parse: Cloudflare format' ((ConvertFrom-TlsaData "3 1 1 ( $spkiHash )").Data -eq $spkiHash)
Assert-That 'TLSA parse: RFC 3597 format' ((ConvertFrom-TlsaData "\# 35 030101$spkiHash").MatchType -eq 1)
Assert-That 'TLSA 3 1 1 matches the leaf' (Test-TlsaMatch -Record (ConvertFrom-TlsaData "3 1 1 $spkiHash") -Leaf $leafCert -CaCerts @())
Assert-That 'TLSA 3 1 1 of another key does not match' (-not (Test-TlsaMatch -Record (ConvertFrom-TlsaData "3 1 1 $(& $sha (Get-CertSpki $caCert))") -Leaf $leafCert -CaCerts @()))
Assert-That 'TLSA 2 0 1 matches a CA of the chain' (Test-TlsaMatch -Record (ConvertFrom-TlsaData "2 0 1 $(& $sha $caCert.RawData)") -Leaf $leafCert -CaCerts @($caCert))
Assert-That 'TLSA 3 0 2 (SHA-512 of the certificate) matches' (Test-TlsaMatch -Record (ConvertFrom-TlsaData "3 0 2 $(ConvertTo-HexString ([System.Security.Cryptography.SHA512]::Create().ComputeHash($leafCert.RawData)))") -Leaf $leafCert -CaCerts @())

# ---------------------------------------------------------------------------------------------
# Inventory: Auth certificate checks
# ---------------------------------------------------------------------------------------------
$Org.Certs['EX02'].Remove(($Org.Certs['EX02'] | Where-Object { $_.Thumbprint -eq 'AUTH1' })) | Out-Null
($Org.Certs['EX01'] | Where-Object { $_.Thumbprint -eq 'AUTH1' }).NotAfter = (Get-Date).AddDays(30)
Update-Inventory
$log = & $logText
Assert-That 'Auth: missing server is reported' ($log -match 'Auth \(OAuth\) certificate AUTH1 is missing on EX02')
Assert-That 'Auth: expiry within 60 days is reported' ($log -match 'Renew it soon')
$Calls.Clear()
$script:ui.DryRunCheck.IsChecked = $true
Invoke-AuthCertificate
Assert-That 'Auth renewal (dry run) logs New-ExchangeCertificate and changes nothing' (((& $logText) -match "\[DRY RUN\] New-ExchangeCertificate -Server EX0[12] .*-SubjectName 'cn=Microsoft Exchange Server Auth Certificate'") -and $Calls.Count -eq 0)
($Org.Certs['EX01'] | Where-Object { $_.Thumbprint -eq 'AUTH1' }).NotAfter = (Get-Date).AddDays(900)
Invoke-AuthCertificate
Assert-That 'Auth copy (dry run) when only a server misses it' (((& $logText) -match '\[DRY RUN\] Export-ExchangeCertificate -Server EX01 -Thumbprint AUTH1') -and $Calls.Count -eq 0)
# Get-AuthConfig failing must not look like "no Auth certificate" (that would replace a working one)
$realAuthConfig = ${function:global:Get-AuthConfig}
function global:Get-AuthConfig { [CmdletBinding()] param() throw 'session lost' }
$script:ui.DryRunCheck.IsChecked = $false
$Calls.Clear(); $e = $null
try { Invoke-AuthCertificate } catch { $e = $_.Exception.Message }
Assert-That 'Auth: Get-AuthConfig failure stops the button, nothing created' ($e -match 'Get-AuthConfig did not answer' -and @($Calls -like 'New-ExchangeCertificate*').Count -eq 0 -and @($Calls -like 'Set-AuthConfig*').Count -eq 0)
Set-Item -Path function:global:Get-AuthConfig -Value $realAuthConfig
$script:ui.DryRunCheck.IsChecked = $true

# Rotation: a still-valid Auth certificate is staged as "next" for 49 hours (Microsoft's procedure), not switched now
Reset-MockOrg
foreach ($sv in 'EX01', 'EX02') { ($Org.Certs[$sv] | Where-Object Thumbprint -eq 'AUTH1').NotAfter = (Get-Date).AddDays(30) }
Update-Inventory
$mark = (& $logText).Length; $Calls.Clear()
Invoke-AuthCertificate
$runLog = (& $logText).Substring($mark)
Assert-That 'Auth rotation (dry run): valid certificate -> scheduled 49 h ahead, no publish' ($runLog -match "\[DRY RUN\] Set-AuthConfig -NewCertificateThumbprint <new> -NewCertificateEffectiveDate '[0-9-]+ [0-9:]+'.*switches by itself" -and $runLog -notmatch 'PublishCertificate' -and $Calls.Count -eq 0)
foreach ($sv in 'EX01', 'EX02') { ($Org.Certs[$sv] | Where-Object Thumbprint -eq 'AUTH1').NotAfter = (Get-Date).AddDays(1) }
Update-Inventory
$mark = (& $logText).Length
Invoke-AuthCertificate
Assert-That 'Auth rotation (dry run): under 3 days left -> replaced immediately (publish + clear)' ((& $logText).Substring($mark) -match '\[DRY RUN\] Set-AuthConfig -NewCertificateThumbprint <new> -NewCertificateEffectiveDate \(Get-Date\) -Force; Set-AuthConfig -PublishCertificate')

# live: create, copy, stage; no publish, no restarts, current stays AUTH1
foreach ($sv in 'EX01', 'EX02') { ($Org.Certs[$sv] | Where-Object Thumbprint -eq 'AUTH1').NotAfter = (Get-Date).AddDays(30) }
$realNew = ${function:global:New-ExchangeCertificate}; $realImp = ${function:global:Import-ExchangeCertificate}
function global:New-ExchangeCertificate { [CmdletBinding()] param($Server, $KeySize, $PrivateKeyExportable, $SubjectName, $FriendlyName, $DomainName, $Services)
    $Calls.Add("New-ExchangeCertificate $Server"); $c = New-MockCert 'AUTH2' 'CN=Microsoft Exchange Server Auth Certificate' 'CN=Microsoft Exchange Server Auth Certificate' 'None' 1825 $true; [void]$Org.Certs["$Server"].Add($c); $c }
function global:Import-ExchangeCertificate { [CmdletBinding()] param($Server, $FileData, $Password, $PrivateKeyExportable)
    $Calls.Add("Import-ExchangeCertificate $Server"); $c = (@($Org.Certs.Values | ForEach-Object { $_ }) | Where-Object Thumbprint -eq 'AUTH2' | Select-Object -First 1).PSObject.Copy(); [void]$Org.Certs["$Server"].Add($c); $c }
Update-Inventory
$script:ui.DryRunCheck.IsChecked = $false; $Calls.Clear(); $mark = (& $logText).Length
Invoke-AuthCertificate
$runLog = (& $logText).Substring($mark)
$hrs = if ($Org.AuthNextDate) { ([datetime]$Org.AuthNextDate - (Get-Date)).TotalHours } else { 0 }
Assert-That 'Auth rotation live: AUTH2 on both servers, staged as next ~49 h ahead, AUTH1 still current' ($Org.Auth -eq 'AUTH1' -and $Org.AuthNext -eq 'AUTH2' -and $hrs -gt 48.5 -and $hrs -lt 49.1 -and @($Org.Certs['EX01'] | Where-Object Thumbprint -eq 'AUTH2').Count -eq 1 -and @($Org.Certs['EX02'] | Where-Object Thumbprint -eq 'AUTH2').Count -eq 1)
Assert-That 'Auth rotation live: no publish, no clear, no restarts' (@($Calls -like 'Set-AuthConfig -Publish*').Count -eq 0 -and @($Calls -like 'Set-AuthConfig -Clear*').Count -eq 0 -and $runLog -notmatch 'MSExchangeServiceHost restarted' -and $runLog -match 'Scheduled: AUTH2 becomes the current Auth certificate')
Assert-That 'Auth rotation live (hybrid): asks for the upload before the switch' ($runLog -match 'Exchange Online needs the new Auth certificate before ')
$Calls.Clear(); $mark = (& $logText).Length
Invoke-AuthCertificate
Assert-That 'Auth rotation: already scheduled -> no second certificate' ((& $logText).Substring($mark) -match 'is already scheduled' -and @($Calls -like 'New-ExchangeCertificate*').Count -eq 0)
$Org.AuthNextDate = (Get-Date).AddDays(-2); $mark = (& $logText).Length
Update-Inventory
Assert-That 'inventory: overdue scheduled Auth certificate is reported' ((& $logText).Substring($mark) -match 'was due on .* but Exchange has not made it current yet')
# Exchange switched by itself: inventory says so; the button recycles OWA/ECP (no service restart) and forgets the rotation
$rotSaved = Test-Path -LiteralPath $script:AuthRotationFile
$Org.Auth = 'AUTH2'; $Org.AuthNext = $null; $Org.AuthNextDate = $null
$mark = (& $logText).Length
Update-Inventory
Assert-That 'Auth rotation: state remembered, switch detected by the inventory' ($rotSaved -and (& $logText).Substring($mark) -match 'Exchange has switched to the scheduled Auth certificate AUTH2')
function Invoke-Command { param($ComputerName, $ScriptBlock, $ArgumentList, $ErrorAction) $Calls.Add("Invoke-Command $ComputerName $($ArgumentList -join ',')") }
$Calls.Clear(); $mark = (& $logText).Length
Invoke-AuthCertificate
Assert-That 'Auth switch follow-up: OWA/ECP recycled on both servers without restarting services, rotation forgotten' (@($Calls -like 'Invoke-Command *.contoso.local False').Count -eq 2 -and @($Calls -like 'New-ExchangeCertificate*').Count -eq 0 -and -not (Test-Path -LiteralPath $script:AuthRotationFile) -and (& $logText).Substring($mark) -match 'rotation to AUTH2 completed')
Remove-Item function:Invoke-Command
Set-Item -Path function:global:New-ExchangeCertificate -Value $realNew; Set-Item -Path function:global:Import-ExchangeCertificate -Value $realImp
$script:ui.DryRunCheck.IsChecked = $true
Reset-MockOrg
Reset-MockOrg
Update-Inventory

# ---------------------------------------------------------------------------------------------
# Mail flow checks (hybrid name, MX dropped, DANE)
# ---------------------------------------------------------------------------------------------
$sb = New-Object System.Text.StringBuilder; $w = New-Object System.Collections.Generic.List[string]
$script:State.BlockingIssues = @()
$Org.Hybrid = '<I>CN=R11, O=Let''s Encrypt, C=US<S>CN=hybrid.contoso.com'
$script:MockTlsa['_25._tcp.mail.contoso.com'] = @(ConvertFrom-TlsaData "3 1 1 $(& $sha (Get-CertSpki $caCert))")
Add-MailFlowChecks -Report $sb -Warnings $w -Leaf $leafCert -Names @('mail.contoso.com')
$bi = @($script:State.BlockingIssues) -join ' | '
Assert-That 'blocks: hybrid name not on the new certificate' ($bi -match 'Hybrid: the new certificate does not contain hybrid\.contoso\.com')
Assert-That 'blocks: DANE record does not match the new certificate' ($bi -match "DANE: no TLSA record of _25\._tcp\.mail\.contoso\.com.*3 1 1 $spkiHash")
Assert-That 'no MX block while the MX name stays on the certificate' (@($script:State.BlockingIssues | Where-Object { $_ -like 'MX mail.contoso.com*' }).Count -eq 0)
$sb = New-Object System.Text.StringBuilder; $w = New-Object System.Collections.Generic.List[string]; $script:State.BlockingIssues = @()
Add-MailFlowChecks -Report $sb -Warnings $w -Leaf $leafCert -Names @('autodiscover.contoso.com')
Assert-That 'blocks: MX name dropped from the certificate' (@($script:State.BlockingIssues | Where-Object { $_ -like 'MX mail.contoso.com (contoso.com) is on the current certificate*' }).Count -eq 1)
$sb = New-Object System.Text.StringBuilder; $w = New-Object System.Collections.Generic.List[string]; $script:State.BlockingIssues = @()
$Org.Hybrid = $oldTls
$script:MockTlsa['_25._tcp.mail.contoso.com'] = @(ConvertFrom-TlsaData "3 1 1 $spkiHash")
Add-MailFlowChecks -Report $sb -Warnings $w -Leaf $leafCert -Names @('mail.contoso.com', 'autodiscover.contoso.com')
Assert-That 'no blocking issue when hybrid name, MX and DANE match' (@($script:State.BlockingIssues).Count -eq 0)
Assert-That 'report shows the DANE match' ($sb.ToString() -match 'DANE: a TLSA record of _25\._tcp\.mail\.contoso\.com matches')
$script:MockTlsa.Clear()

Update-InstalledCertList
$script:ui.InstalledCertCombo.SelectedIndex = [array]::IndexOf(@($script:InstalledChoices | ForEach-Object { $_.Thumbprint }), 'OLD1')
Invoke-UseInstalledCertificate
Assert-That 'installed certificate path: validates and runs the mail flow checks' ($script:State.Validated -and $script:State.NewThumb -eq 'OLD1' -and $script:ui.ValidationBox.Text -match '=== MAIL FLOW' -and $script:ui.ValidationBox.Text -match 'EKU and DANE checks skipped')
Reset-Validation

$script:State.MissingHosts = @('mail.contoso.com', 'ex01.contoso.local')
$script:State.BlockingIssues = @()
$blk = @(Get-RenewalBlockers -OldIis @(Get-CurrentIisCertificates))
Assert-That 'renewal blocker: a name the old certificate covered is missing' (($blk -join '|') -match 'does not cover mail\.contoso\.com' -and ($blk -join '|') -notmatch 'ex01\.contoso\.local')
$script:State.MissingHosts = @()

# ---------------------------------------------------------------------------------------------
# Renewal settings round trip
# ---------------------------------------------------------------------------------------------
$script:Le.UiMode = 'DNSPlugin'; $script:Le.Plugin = 'Route53'; $script:Le.Names = @('mail.contoso.com', 'autodiscover.contoso.com')
$script:Le.Provider = $script:AcmeProviders | Where-Object { $_.Server -eq 'LE_PROD' }
$script:ui.LePluginArgsBox.Text = "R53AccessKey=AKIA123`r`nR53SecretKey=secure:topsecret"
Save-RenewalProfile
$saved = Get-Content -LiteralPath $script:RenewalProfileFile -Raw
Assert-That 'renewal settings do not contain the plugin secret in clear text' ($saved -notmatch 'topsecret' -and $saved -notmatch 'AKIA123')
$script:ui.LePluginArgsBox.Text = ''; $script:ui.LeNamesBox.Text = ''
Set-RenewalUi -Settings (Get-RenewalProfile)
Assert-That 'renewal settings restore names, plugin and DPAPI arguments' ($script:ui.LeNamesBox.Text -match 'autodiscover\.contoso\.com' -and $script:ui.LeDnsPluginRadio.IsChecked -and $script:ui.LePluginArgsBox.Text -match 'secure:topsecret' -and (Get-AcmeProvider).Server -eq 'LE_PROD')

# ---------------------------------------------------------------------------------------------
# Unattended renewal, dry run: stops after the (dry) ACME step and changes nothing
# ---------------------------------------------------------------------------------------------
[ordered]@{ Version = 1; Saved = (Get-Date).ToString('s'); User = 'TEST\admin'; Provider = 'LE_PROD'; Names = @('mail.contoso.com', 'autodiscover.contoso.com')
    Mode = 'HTTP'; Plugin = ''; PluginArgs = ''; Webroot = (Join-Path $tmp 'webroot'); KeyLength = '2048'; Email = ''; Servers = @('EX01', 'EX02') } |
    ConvertTo-Json | Set-Content -LiteralPath $script:RenewalProfileFile -Encoding UTF8
$Live = $false; $RemoveOld = $false; $ForceRenew = $false; $RenewDays = 30
$Calls.Clear()
Invoke-UnattendedRenewal
Assert-That 'renew dry run: exit code 0, nothing changed' ($script:RenewExitCode -eq 0 -and $Calls.Count -eq 0 -and ((& $logText) -match 'Dry run: stopped after the ACME step'))

# ---------------------------------------------------------------------------------------------
# Unattended renewal, "live" against the mocks, reusing a certificate Posh-ACME already issued
# ---------------------------------------------------------------------------------------------
$dummyPfx = Join-Path $tmp 'fullchain.pfx'; [IO.File]::WriteAllBytes($dummyPfx, [byte[]](1..64))
function Find-AcmeSavedCertificates { [pscustomobject]@{ Path = $dummyPfx; Password = 'x'; MainDomain = 'mail.contoso.com'; Expires = (Get-Date).AddDays(89); Written = (Get-Date); Server = 'acme-v02.api.letsencrypt.org' } }
function Invoke-ValidatePfx {
    Reset-Validation
    $n = $Org.NewCert
    $script:State.NewCert = [pscustomobject]@{ Subject = $n.Subject; Issuer = $n.Issuer; Thumbprint = $n.Thumbprint; NotAfter = $n.NotAfter }
    $script:State.NewThumb = $n.Thumbprint; $script:State.NewNames = @($n.CertificateDomains); $script:State.PfxPath = $dummyPfx
    $script:State.PfxPassword = ConvertTo-SecureString 'x' -AsPlainText -Force; $script:State.MissingHosts = @(); $script:State.Verified = @{}
    $script:State.Validated = $true
}
$Live = $true
$Calls.Clear()
Invoke-UnattendedRenewal
$iisNow = @('EX01', 'EX02' | ForEach-Object { ($Org.Certs[$_] | Where-Object { -not $_.IsSelfSigned -and $_.Services -match 'IIS' }).Thumbprint })
Assert-That 'renew live: exit code 0' ($script:RenewExitCode -eq 0)
Assert-That 'renew live: new certificate imported and on IIS on both servers' (($iisNow -join ',') -eq 'NEW1,NEW1' -and @($Calls -like 'Import-ExchangeCertificate*').Count -eq 2)
Assert-That 'renew live: hybrid, send and pinned receive connector switched' ($Org.Hybrid -match 'R12' -and $Org.Send[0].TlsCertificateName -match 'R12' -and $Org.Receive['EX01'][0].TlsCertificateName -match 'R12')
Assert-That 'renew live: unpinned frontend connectors left alone' (-not $Org.Receive['EX02'][0].TlsCertificateName -and -not $Org.Receive['EX01'][1].TlsCertificateName)
Assert-That 'renew live: internal transport certificate untouched, old certificate kept' (@($Calls -like 'Set-TransportService*').Count -eq 0 -and @($Calls -like 'Remove-*').Count -eq 0)
$snapB = Get-ChildItem -LiteralPath $tmp -Filter 'Snapshot_*_before-StepB.json' | Sort-Object LastWriteTime | Select-Object -Last 1
Assert-That 'renew live: snapshot saved before Step B' ([bool]$snapB)

# ---------------------------------------------------------------------------------------------
# Rollback from the Step B snapshot
# ---------------------------------------------------------------------------------------------
$plan = @(Get-RollbackPlan -Snapshot (Get-Content -LiteralPath $snapB.FullName -Raw | ConvertFrom-Json))
$kinds = (@($plan | ForEach-Object { "$($_.Kind)" }) | Sort-Object) -join ','
Assert-That 'rollback plan: one row per command' (@($plan | Where-Object { $_ -is [array] }).Count -eq 0)
Assert-That "rollback plan: IIS x2, hybrid, send, receive ($kinds)" ($kinds -eq 'Hybrid,IIS,IIS,Receive,Send')
$Calls.Clear()
Invoke-Rollback -Path $snapB.FullName
$iisNow = @('EX01', 'EX02' | ForEach-Object { ($Org.Certs[$_] | Where-Object { -not $_.IsSelfSigned -and $_.Services -match 'IIS' }).Thumbprint })
Assert-That 'rollback: IIS and connectors back to the old certificate' (($iisNow -join ',') -eq 'OLD1,OLD1' -and $Org.Hybrid -eq $oldTls -and $Org.Send[0].TlsCertificateName -eq $oldTls -and $Org.Receive['EX01'][0].TlsCertificateName -eq $oldTls)
Assert-That 'rollback: nothing left to roll back' (@(Get-RollbackPlan -Snapshot (Get-Content -LiteralPath $snapB.FullName -Raw | ConvertFrom-Json)).Count -eq 0)

# ---------------------------------------------------------------------------------------------
# Renewal with -RemoveOld: removes only the previous IIS certificate
# ---------------------------------------------------------------------------------------------
$RemoveOld = $true
$Calls.Clear()
Invoke-UnattendedRenewal
$left = @('EX01', 'EX02' | ForEach-Object { $Org.Certs[$_] | ForEach-Object { $_.Thumbprint } }) | Select-Object -Unique
Assert-That 'renew -RemoveOld: OLD1 removed on both servers' ($script:RenewExitCode -eq 0 -and $left -notcontains 'OLD1' -and @($Calls -like 'Remove-ExchangeCertificate*').Count -eq 2)
Assert-That 'renew -RemoveOld: unrelated certificate and Auth certificate kept' ($left -contains 'OTHER1' -and $left -contains 'AUTH1')
$RemoveOld = $false; $Live = $false
$Calls.Clear()
Invoke-UnattendedRenewal
Assert-That 'renew: nothing to do when the certificate is fresh' ($script:RenewExitCode -eq 0 -and $Calls.Count -eq 0 -and ((& $logText) -match 'days left - nothing to do'))

# ---------------------------------------------------------------------------------------------
# Dry-run tools: POP/IMAP, rolling restart, CSR, Edge package
# ---------------------------------------------------------------------------------------------
$script:ui.DryRunCheck.IsChecked = $true
$Org.Pop['EX01'] = 'ex01.contoso.local'
$Calls.Clear()
Set-PopImapCertificateName -Server 'EX01'
Assert-That 'POP/IMAP (dry run): name not on the certificate is changed to one that is' (((& $logText) -match '\[DRY RUN\] Set-PopSettings -Server EX01 -X509CertificateName mail\.contoso\.com') -and $Calls.Count -eq 0)
Invoke-RollingRestart
Assert-That 'rolling restart (dry run) logs both servers' (((& $logText) -match '\[DRY RUN\] Invoke-Command -ComputerName ex02\.contoso\.local \{ iisreset /noforce \}') -and $Calls.Count -eq 0)
$script:ui.LeNamesBox.Text = "mail.contoso.com`r`nex01.contoso.local"
New-CertificateRequest
Assert-That 'CSR (dry run) accepts internal names for an internal CA' (((& $logText) -match "\[DRY RUN\] New-ExchangeCertificate -Server EX01 -GenerateRequest -SubjectName 'CN=mail\.contoso\.com' -DomainName mail\.contoso\.com,ex01\.contoso\.local") -and $Calls.Count -eq 0)

New-EdgePackage
$edgeDir = Get-ChildItem -LiteralPath $tmp -Directory -Filter 'EdgePackage_*' | Select-Object -First 1
$edgeScript = Join-Path $edgeDir.FullName 'Install-EdgeCertificate.ps1'
$t = $null; $e = $null
[void][System.Management.Automation.Language.Parser]::ParseFile($edgeScript, [ref]$t, [ref]$e)
$edgeText = Get-Content -LiteralPath $edgeScript -Raw
Assert-That 'Edge package: generated script parses' (-not $e)
Assert-That "Edge package: thumbprint and escaped TLS name (Let''s Encrypt) inserted" ($edgeText -match "\`$thumb = 'NEW1'" -and $edgeText -match "O=Let''s Encrypt" -and (Test-Path (Join-Path $edgeDir.FullName 'certificate.pfx')))

# ---------------------------------------------------------------------------------------------
# Rollback: self-signed IIS certificate and empty POP/IMAP names
# ---------------------------------------------------------------------------------------------
Reset-MockOrg
$script:ui.DryRunCheck.IsChecked = $false
$Org.Certs['EX02'].Remove(($Org.Certs['EX02'] | Where-Object { $_.Thumbprint -eq 'OLD1' }))   # EX02: only its self-signed certificate on IIS
$Org.Pop['EX02'] = ''
Save-ChangeSnapshot -Before 'Test'
$snapT = Get-ChildItem -LiteralPath $tmp -Filter 'Snapshot_*_before-Test.json' | Sort-Object LastWriteTime | Select-Object -Last 1
$snapObj = Get-Content -LiteralPath $snapT.FullName -Raw | ConvertFrom-Json
Assert-That 'snapshot v2: self-signed IIS certificate saved, CA certificate first' ($snapObj.Version -eq 2 -and (@($snapObj.Servers.EX02.Iis) -join ',') -eq 'SELF2' -and @($snapObj.Servers.EX01.Iis)[0] -eq 'OLD1')
# the change: NEW1 takes IIS on EX02, POP/IMAP get a name
($Org.Certs['EX02'] | Where-Object { $_.Thumbprint -eq 'SELF2' }).Services = 'SMTP'
$c = $Org.NewCert.PSObject.Copy(); $c.Services = 'IIS, SMTP'; [void]$Org.Certs['EX02'].Add($c)
$Org.Pop['EX02'] = 'mail.contoso.com'
$plan = @(Get-RollbackPlan -Snapshot $snapObj)
Assert-That 'rollback plan: back to the self-signed IIS certificate on EX02' (@($plan | Where-Object { $_.Kind -eq 'IIS' -and $_.Server -eq 'EX02' -and $_.Value -eq 'SELF2' }).Count -eq 1)
Assert-That 'rollback plan: empty POP and IMAP names restored as $null' (@($plan | Where-Object { $_.Kind -in 'Pop', 'Imap' -and $_.Server -eq 'EX02' -and $null -eq $_.Value -and $_.Text -match 'X509CertificateName \$null$' }).Count -eq 2)
Assert-That 'rollback plan: EX01 unchanged -> no rows for EX01' (@($plan | Where-Object { $_.Server -eq 'EX01' }).Count -eq 0)
$v1 = $snapObj | ConvertTo-Json -Depth 6 | ConvertFrom-Json; $v1.PSObject.Properties.Remove('Version')
Assert-That 'rollback plan: version 1 snapshot ("" = unknown) leaves POP/IMAP alone' (@(Get-RollbackPlan -Snapshot $v1 | Where-Object { $_.Kind -in 'Pop', 'Imap' }).Count -eq 0)
$v1.Servers.EX02.Pop = $null; $snapObj.Servers.EX02.Pop = $null
Assert-That 'rollback plan: POP name that could not be read is not restored' (@(Get-RollbackPlan -Snapshot $snapObj | Where-Object { $_.Kind -eq 'Pop' }).Count -eq 0)
Invoke-Rollback -Path $snapT.FullName
$iis2 = @($Org.Certs['EX02'] | Where-Object { $_.Services -match 'IIS' } | ForEach-Object { $_.Thumbprint })
Assert-That 'rollback live: EX02 IIS back on SELF2, POP/IMAP name cleared' ($iis2 -contains 'SELF2' -and @($Calls -like 'Enable-ExchangeCertificate EX02 SELF2 IIS').Count -eq 1 -and [string]::IsNullOrEmpty($Org.Pop['EX02']))
$script:ui.DryRunCheck.IsChecked = $true

# ---------------------------------------------------------------------------------------------
# CSR completion pairs the certificate with its request by PUBLIC KEY (keys are in memory only)
# ---------------------------------------------------------------------------------------------
Reset-MockOrg
$newReq = { param($k) New-Object System.Security.Cryptography.X509Certificates.CertificateRequest('CN=mail.contoso.com', $k, [System.Security.Cryptography.HashAlgorithmName]::SHA256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1) }
$keyA = [System.Security.Cryptography.RSA]::Create(2048); $keyB = [System.Security.Cryptography.RSA]::Create(2048)
$reqA = & $newReq $keyA; $reqB = & $newReq $keyB
$csrA = "-----BEGIN NEW CERTIFICATE REQUEST-----`r`n" + [Convert]::ToBase64String($reqA.CreateSigningRequest(), 'InsertLineBreaks') + "`r`n-----END NEW CERTIFICATE REQUEST-----"
$csrB = [Convert]::ToBase64String($reqB.CreateSigningRequest())
$issuedA = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 (, $reqA.CreateSelfSigned([DateTimeOffset]::Now, [DateTimeOffset]::Now.AddDays(30)).RawData)   # public part only
$placeB = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 (, $reqB.CreateSelfSigned([DateTimeOffset]::Now, [DateTimeOffset]::Now.AddDays(30)).RawData)
$cerPath = Join-Path $tmp 'issued.cer'; [IO.File]::WriteAllBytes($cerPath, $issuedA.RawData)
Assert-That 'CSR public key == issued certificate public key (DER parser)' ((ConvertTo-HexString (Get-CsrSpki $csrA)) -eq (ConvertTo-HexString (Get-CertSpki $issuedA)) -and (ConvertTo-HexString (Get-CsrSpki $csrB)) -ne (ConvertTo-HexString (Get-CertSpki $issuedA)))
function Add-Pending($Server, $Thumb, $Csr, $Raw) {
    $p = [pscustomobject]@{ Thumbprint = $Thumb; Subject = 'CN=mail.contoso.com'; Status = 'PendingRequest'; Services = 'None'; IsSelfSigned = $false; Issuer = 'CN=mail.contoso.com'; NotAfter = (Get-Date).AddDays(30); CertificateDomains = @('mail.contoso.com'); HasPrivateKey = $true; CertificateRequest = $Csr; RawData = $Raw }
    [void]$Org.Certs[$Server].Add($p)
}
# the same name requested on both servers: EX01 has key B (placeholder certificate), EX02 has key A (request text only)
Add-Pending 'EX01' 'PENDB' $null $placeB.RawData
Add-Pending 'EX02' 'PENDA' $csrA $null
$mark = (& $logText).Length; $Calls.Clear()
Complete-CertificateRequest -Path $cerPath
$runLog = (& $logText).Substring($mark)
Assert-That 'CSR complete (dry run): imported only where the key is (EX02), not EX01' ($runLog -match 'Matched by public key: the request on EX02' -and $runLog -match '\[DRY RUN\] Import-ExchangeCertificate -Server EX02' -and $runLog -notmatch 'Import-ExchangeCertificate -Server EX01' -and $Calls.Count -eq 0)
$script:ui.ServerList.SelectedItems.Clear(); [void]$script:ui.ServerList.SelectedItems.Add('EX01')
$e = $null; try { Complete-CertificateRequest -Path $cerPath } catch { $e = $_.Exception.Message }
Assert-That 'CSR complete: request with another public key is refused, nothing imported' ($e -match 'different public key' -and $Calls.Count -eq 0)
$script:ui.ServerList.SelectAll()
Reset-MockOrg
Add-Pending 'EX01' 'PEND1' $null $null; Add-Pending 'EX02' 'PEND2' $null $null   # keys unreadable on both
$e = $null; try { Complete-CertificateRequest -Path $cerPath } catch { $e = $_.Exception.Message }
Assert-That 'CSR complete: two requests with unreadable keys -> asks to select one server' ($e -match 'cannot tell which one' -and $Calls.Count -eq 0)
# live, name-only match on a server without the key: the key-less copy is removed again
Reset-MockOrg
Add-Pending 'EX01' 'PEND1' $null $null
$realImport = ${function:global:Import-ExchangeCertificate}
function global:Import-ExchangeCertificate { [CmdletBinding()] param($Server, $FileData) $Calls.Add("Import-ExchangeCertificate $Server"); [void]$Org.Certs["$Server"].Add([pscustomobject]@{ Thumbprint = $issuedA.Thumbprint; Subject = $issuedA.Subject; Status = 'Valid'; Services = 'None'; HasPrivateKey = $false; IsSelfSigned = $false; NotAfter = $issuedA.NotAfter; CertificateDomains = @() }) }
$script:ui.DryRunCheck.IsChecked = $false
$e = $null; try { Complete-CertificateRequest -Path $cerPath } catch { $e = $_.Exception.Message }
Assert-That 'CSR complete live: copy without private key removed, error raised' ($e -match 'could not be paired' -and @($Calls -like "Remove-ExchangeCertificate EX01 $($issuedA.Thumbprint)").Count -eq 1 -and -not ($Org.Certs['EX01'] | Where-Object { $_.Thumbprint -eq $issuedA.Thumbprint }))
Set-Item -Path function:global:Import-ExchangeCertificate -Value $realImport
$script:ui.DryRunCheck.IsChecked = $true
$keyA.Dispose(); $keyB.Dispose()
Reset-MockOrg

# ---------------------------------------------------------------------------------------------
# HAProxy package: generated script, then run for real with bash + openssl against a throwaway PFX
# ---------------------------------------------------------------------------------------------
New-HaproxyPackage
$hpDir = Get-ChildItem -LiteralPath $tmp -Directory -Filter 'HaproxyPackage_*' | Select-Object -First 1
$hpScript = Join-Path $hpDir.FullName 'install-haproxy-cert.sh'
$hpText = [IO.File]::ReadAllText($hpScript)
Assert-That 'HAProxy package: PFX + script, LF only, thumbprint and target filled in' ((Test-Path (Join-Path $hpDir.FullName 'certificate.pfx')) -and $hpText -notmatch "`r" -and $hpText -match "THUMB='NEW1'" -and $hpText -match '/etc/haproxy/certs/mail\.contoso\.com\.pem' -and $hpText -notmatch '__[A-Z]+__')
$bash = @("$env:ProgramFiles\Git\bin\bash.exe", "$env:ProgramFiles\Git\usr\bin\bash.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $bash) { Write-Host 'SKIP HAProxy script run: Git bash not found' -ForegroundColor Yellow }
else {
    $hp = ($hpDir.FullName -replace '\\', '/')
    $runSh = Join-Path $tmp 'hp-run.sh'
    $runText = @'
exec 2>&1
set -u
D="$1"; cd "$D"
# Use Git's own openssl (CI machines can have other openssl builds first on PATH, without a config for 'req').
for g in /mingw64/bin /usr/bin; do if [ -x "$g/openssl" ] || [ -x "$g/openssl.exe" ]; then export PATH="$g:$PATH"; break; fi; done
echo "openssl=$(command -v openssl) $(openssl version 2>&1)"
openssl req -x509 -newkey rsa:2048 -nodes -keyout k.pem -out c.pem -subj /CN=mail.contoso.com -days 2 >gen.log 2>&1 || { echo "openssl req failed:"; cat gen.log; }
openssl pkcs12 -export -inkey k.pem -in c.pem -out certificate.pfx -passout pass:t3st >>gen.log 2>&1 || { echo "openssl pkcs12 failed:"; cat gen.log; }
rm -f gen.log
rm -f k.pem
FP="$(openssl x509 -in c.pem -noout -fingerprint -sha1 | cut -d= -f2 | tr -d ':')"
# Windows test host only: Git bash maps %TEMP% to /tmp, which Git's native openssl.exe cannot open - use C:/ paths
mkdir -p w; export TMPDIR="$D/w"
sed -e "s/^THUMB=.*/THUMB='$FP'/" -e "s#^DIR=.*#DIR='$D'#" install-haproxy-cert.sh > run.sh
mkdir -p bin certs bak; printf '#!/bin/sh\nexit ${FAKE_HAPROXY_RC:-0}\n' > bin/haproxy; printf '#!/bin/sh\necho reloaded >> "%s/reload.log"\n' "$D" > bin/systemctl; chmod +x bin/*
echo "    bind :443 ssl crt $D/certs/" > haproxy.cfg
export PATH="$(cd "$D/bin" && pwd):$PATH" HAPROXY_CFG="$D/haproxy.cfg" BACKUP_DIR="$D/bak" PFXPASS=t3st
T="$D/certs/mail.pem"
bash run.sh --check "$T" >/dev/null 2>&1; echo "check=$? installed=$([ -f "$T" ] && echo y || echo n)"
echo old > "$T"
bash run.sh "$T" >/dev/null 2>&1; echo "install=$? reload=$(cat reload.log 2>/dev/null | wc -l | tr -d ' ') key=$(grep -c 'PRIVATE KEY-----' "$T") certfp=$(openssl x509 -in "$T" -noout -fingerprint -sha1 | cut -d= -f2 | tr -d ':') backups=$(ls bak | wc -l | tr -d ' ') incerts=$(ls certs | wc -l | tr -d ' ')"
echo "expect=$FP"
cp "$T" good.pem; echo older > "$T"
FAKE_HAPROXY_RC=1 bash run.sh "$T" >/dev/null 2>&1; echo "badcfg=$? restored=$(cat "$T")"
echo third > "$T"; bash run.sh --check "$T" >/dev/null 2>&1; FAKE_HAPROXY_RC=1 bash run.sh "$T" >/dev/null 2>&1; FAKE_HAPROXY_RC=1 bash run.sh "$T" >/dev/null 2>&1; echo "samesecond=$(ls bak | wc -l | tr -d ' ')"; ls bak | sort | tail -n +3 | while read f; do rm -f "bak/$f"; done
sed -i "s/^THUMB=.*/THUMB='0000'/" run.sh; bash run.sh --check "$T" >/dev/null 2>&1; echo "wrongthumb=$?"
sed -i "s/^THUMB=.*/THUMB='$FP'/" run.sh; cp good.pem "$T"; M="$(PATH=/usr/bin:/bin bash run.sh "$T" 2>&1)"; echo "nohaproxy=$? untouched=$(cmp -s good.pem "$T" && echo y || echo n) early=$(echo "$M" | grep -q 'Nothing was changed' && echo y || echo n) backups=$(ls bak | wc -l | tr -d ' ')"
rm -rf certificate.pfx good.pem "$T" bak w
'@
    [IO.File]::WriteAllText($runSh, ($runText -replace "`r`n", "`n"))
    $o = (& $bash $runSh.Replace('\', '/') $hp 2>&1 | Out-String)
    Write-Host $o.Trim()
    $exp = if ($o -match 'expect=([0-9A-F]+)') { $Matches[1] } else { 'none' }
    Assert-That 'HAProxy script --check: converts and verifies, installs nothing' ($o -match 'check=0 installed=n')
    Assert-That 'HAProxy script: installs PEM with key + right certificate, backup outside certs, reload' ($o -match "install=0 reload=1 key=2 certfp=$exp backups=1 incerts=1")
    Assert-That 'HAProxy script: haproxy -c failure restores the previous file' ($o -match 'badcfg=1 restored=older')
    Assert-That 'HAProxy script: wrong PFX (thumbprint) refused' ($o -match 'wrongthumb=1')
    Assert-That 'HAProxy script: two runs in the same second keep separate backups (never overwritten)' ($o -match 'samesecond=4')
    Assert-That 'HAProxy script: haproxy not installed -> stops before touching the file' ($o -match 'nohaproxy=1 untouched=y early=y backups=2')
}

# ---------------------------------------------------------------------------------------------
# Step D: Exchange Online connectors (name-only checks) - mocked Exchange Online cmdlets with prefix "Cloud"
# ---------------------------------------------------------------------------------------------
$wild = @('*.contoso.com', 'contoso.com')
Assert-That 'EXO names: exact name / wildcard value / host under wildcard certificate' (
    (Test-ExoNameCovered 'mail.contoso.com' @('mail.contoso.com') Inbound) -and (Test-ExoNameCovered '*.contoso.com' @('mail.contoso.com') Inbound) -and
    -not (Test-ExoNameCovered 'mail.contoso.com' $wild Inbound) -and (Test-ExoNameCovered 'mail.contoso.com' $wild Outbound) -and
    -not (Test-ExoNameCovered 'a.b.contoso.com' $wild Outbound) -and -not (Test-ExoNameCovered 'mail.fabrikam.com' @('mail.contoso.com') Outbound))
$inb = @(
    [pscustomobject]@{ Identity = 'Inbound from 1111'; ConnectorType = 'OnPremises'; ConnectorSource = 'HybridWizard'; TlsSenderCertificateName = 'mail.contoso.com' }
    [pscustomobject]@{ Identity = 'Gateway'; ConnectorType = 'OnPremises'; ConnectorSource = 'Default'; TlsSenderCertificateName = 'relay.fabrikam.net' }
    [pscustomobject]@{ Identity = 'IP only'; ConnectorType = 'OnPremises'; ConnectorSource = 'Default'; TlsSenderCertificateName = $null }
    [pscustomobject]@{ Identity = 'Partner'; ConnectorType = 'Partner'; ConnectorSource = 'Default'; TlsSenderCertificateName = 'partner.example' })
$outb = @(
    [pscustomobject]@{ Identity = 'Outbound to 1111'; ConnectorType = 'OnPremises'; ConnectorSource = 'HybridWizard'; TlsSettings = 'DomainValidation'; TlsDomain = 'mail.contoso.com' }
    [pscustomobject]@{ Identity = 'No validation'; ConnectorType = 'OnPremises'; ConnectorSource = 'Default'; TlsSettings = 'EncryptionOnly'; TlsDomain = $null })
$same = @(Get-ExoConnectorPlan -Inbound $inb -Outbound $outb -Names @('mail.contoso.com', 'autodiscover.contoso.com') -Subject 'CN=mail.contoso.com' -OwnNames @('mail.contoso.com'))
Assert-That 'EXO plan, same names (normal renewal): nothing to update' (@($same | Where-Object Action -eq 'UPDATE').Count -eq 0 -and $same.Count -eq 5)
$chg = @(Get-ExoConnectorPlan -Inbound $inb -Outbound $outb -Names $wild -Subject 'CN=*.contoso.com' -OwnNames @('mail.contoso.com'))
$upd = @($chg | Where-Object Action -eq 'UPDATE')
Assert-That 'EXO plan, mail.* -> wildcard: inbound updated to *.contoso.com, outbound host still covered' ($upd.Count -eq 1 -and $upd[0].Connector -eq 'Inbound from 1111' -and $upd[0].New -eq '*.contoso.com' -and ($chg | Where-Object Connector -eq 'Outbound to 1111').Action -eq 'OK')
Assert-That 'EXO plan: foreign gateway, IP-only and non-validating connectors left alone' ((@($chg | Where-Object { $_.Connector -in 'Gateway', 'IP only', 'No validation' -and $_.Action -eq 'SKIP' })).Count -eq 3)
$chg2 = @(Get-ExoConnectorPlan -Inbound $inb -Outbound $outb -Names @('smtp.contoso.com') -Subject 'CN=smtp.contoso.com' -OwnNames @('mail.contoso.com'))
Assert-That 'EXO plan, renamed host: inbound and outbound set to the new CN' ((@($chg2 | Where-Object { $_.Action -eq 'UPDATE' -and $_.New -eq 'smtp.contoso.com' })).Count -eq 2)

# Step C: hybrid configuration that differs from the hybrid send connector is aligned ('align')
$leTls = "<I>CN=YR2, O=Let's Encrypt, C=US<S>CN=mail.contoso.com"          # a certificate that is not installed
$newTls = "<I>CN=R12, O=Let's Encrypt, C=US<S>CN=mail.contoso.com"
Reset-MockOrg; Update-Inventory; Invoke-ValidatePfx
$Org.Hybrid = $leTls                                                         # send connector is pinned to OLD1 (installed)
$hy = @(Get-ConnectorPlan | Where-Object Type -eq 'Hybrid')[0]
Assert-That 'Step C: hybrid on a missing cert, send connector moving to new -> align to the new certificate' ($hy.Action -eq 'align' -and (Test-TlsNameEqual $hy.Target $newTls))
$Org.Send[0].TlsCertificateName = $newTls                                    # send connector already on the new certificate
$hy = @(Get-ConnectorPlan | Where-Object Type -eq 'Hybrid')[0]
Assert-That 'Step C: send connector already on new, hybrid elsewhere -> align (was "none" before)' ($hy.Action -eq 'align' -and (Test-TlsNameEqual $hy.Target $newTls))
$Org.Send[0].TlsCertificateName = "<I>CN=Gone CA<S>CN=mail.contoso.com"      # neither certificate installed
$hy = @(Get-ConnectorPlan | Where-Object Type -eq 'Hybrid')[0]
Assert-That 'Step C: neither certificate installed -> no change, says check manually' ($hy.Action -eq 'none' -and $hy.Note -match 'check both manually')
$Org.Send[0].TlsCertificateName = $oldTls; $Org.Hybrid = $oldTls
$hy = @(Get-ConnectorPlan | Where-Object Type -eq 'Hybrid')[0]
Assert-That 'Step C: hybrid equal to the send connector (old) -> normal update, no align' ($hy.Action -eq 'update' -and -not $hy.Target)
# live: only the hybrid row needs a change
$Org.Send[0].TlsCertificateName = $newTls; $Org.Hybrid = $leTls
$Org.Receive['EX01'][0].TlsCertificateName = $newTls
$script:ui.PinFrontendCheck.IsChecked = $false
$script:ui.DryRunCheck.IsChecked = $true; $Calls.Clear(); $mark = (& $logText).Length
Invoke-UpdateConnectors
Assert-That 'Step C align (dry run): logs Set-HybridConfiguration with the new name, changes nothing' ((& $logText).Substring($mark) -match "\[DRY RUN\] Set-HybridConfiguration -TlsCertificateName '<I>CN=R12, O=Let''s Encrypt, C=US<S>CN=mail\.contoso\.com'" -and $Calls.Count -eq 0 -and $Org.Hybrid -eq $leTls)
$script:ui.DryRunCheck.IsChecked = $false; $Calls.Clear(); $mark = (& $logText).Length
Invoke-UpdateConnectors
$runLog = (& $logText).Substring($mark)
Assert-That 'Step C align live: hybrid configuration now equals the send connector, rollback logged' ((Test-TlsNameEqual $Org.Hybrid $newTls) -and @($Calls -like 'Set-HybridConfiguration*').Count -eq 1 -and @($Calls -like 'Set-SendConnector*').Count -eq 0 -and $runLog -match "Rollback for HybridConfiguration: Set-HybridConfiguration -TlsCertificateName '<I>CN=YR2")
$snapC = Get-ChildItem -LiteralPath $tmp -Filter 'Snapshot_*_before-StepC.json' | Sort-Object LastWriteTime | Select-Object -Last 1
Invoke-Rollback -Path $snapC.FullName
Assert-That 'Step C align: rollback restores the previous hybrid value' ($Org.Hybrid -eq $leTls)
$script:ui.DryRunCheck.IsChecked = $true; $script:ui.PinFrontendCheck.IsChecked = $true
Reset-MockOrg

# Module discovery and one-click install for ExchangeOnlineManagement (fake module, fake Install-Module)
$modRoot = Join-Path $tmp 'mods'
function Get-ModuleSearchRoots { @($modRoot, (Join-Path $tmp 'mods7')) }   # never the real module folders
function New-FakeExoModule([string]$Root, [string]$Version) {
    $d = Join-Path $Root "ExchangeOnlineManagement\$Version"; New-Item -ItemType Directory -Path $d -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $d 'ExchangeOnlineManagement.psm1') -Value 'function Connect-ExchangeOnline { param($Prefix, [switch]$ShowBanner, $ErrorAction) $global:ExoConnect = "Prefix=$Prefix" }'
    Set-Content -LiteralPath (Join-Path $d 'ExchangeOnlineManagement.psd1') -Value "@{ RootModule = 'ExchangeOnlineManagement.psm1'; ModuleVersion = '$Version'; GUID = '$([guid]::NewGuid())'; FunctionsToExport = @('Connect-ExchangeOnline') }"
}
New-FakeExoModule (Join-Path $tmp 'mods7') '3.4.0'; New-FakeExoModule (Join-Path $tmp 'mods7') '3.9.2'
Assert-That 'module search: newest version found in the PowerShell 7 folder' ((Find-ModuleManifest 'ExchangeOnlineManagement') -match '3\.9\.2\\ExchangeOnlineManagement\.psd1$')
Remove-Item -LiteralPath (Join-Path $tmp 'mods7') -Recurse -Force
$e = $null; try { Import-ExoModule } catch { $e = $_.Exception.Message }
Assert-That 'module missing, unattended: clear error with the Install-Module command' ($e -match 'Install-Module ExchangeOnlineManagement -Scope CurrentUser' -and ((& $logText) -match 'ExchangeOnlineManagement not found'))
$keepConfirm = ${function:Confirm-Action}; $global:Installed = @()
function Confirm-Action { param($Message, $Title) $global:AskedTitle = $Title; $true }
function Install-Module { param($Name, $Scope, $Repository, [switch]$Force, [switch]$AllowClobber, $ErrorAction) $global:Installed += "$Name/$Scope"; New-FakeExoModule $modRoot '3.9.2' }
function Get-PackageProvider { [pscustomobject]@{ Name = 'NuGet'; Version = [version]'2.8.5.208' } }
function Get-InstalledModule { param($Name, $ErrorAction) [pscustomobject]@{ Version = '3.9.2'; InstalledLocation = "$modRoot\ExchangeOnlineManagement\3.9.2" } }
$script:Unattended = $false; $global:ExoConnect = $null
$e = $null; try { Connect-ExoSession } catch { $e = $_.Exception.Message }
$script:Unattended = $true
Assert-That 'module missing: asks, installs for CurrentUser, loads it and connects with prefix Cloud' ($AskedTitle -eq 'Install ExchangeOnlineManagement' -and ($Installed -join ',') -eq 'ExchangeOnlineManagement/CurrentUser' -and (Get-Module ExchangeOnlineManagement).Version -eq [version]'3.9.2' -and $ExoConnect -eq 'Prefix=Cloud')
Assert-That 'connect without connector cmdlets: reports the missing admin role' ($e -match 'needs an Exchange administrator role')
Remove-Module ExchangeOnlineManagement -Force -ErrorAction SilentlyContinue
Set-Item -Path function:Confirm-Action -Value $keepConfirm
Remove-Item function:Install-Module, function:Get-PackageProvider, function:Get-InstalledModule, function:Get-ModuleSearchRoots

# Step D end to end against mocked Exchange Online
$global:Cloud = @{ In = @($inb | ForEach-Object { $_.PSObject.Copy() }); Out = @($outb | ForEach-Object { $_.PSObject.Copy() }) }
function global:Get-CloudInboundConnector { [CmdletBinding()] param($Identity) if ($Identity) { $Cloud.In | Where-Object Identity -eq $Identity } else { $Cloud.In } }
function global:Get-CloudOutboundConnector { [CmdletBinding()] param($Identity) if ($Identity) { $Cloud.Out | Where-Object Identity -eq $Identity } else { $Cloud.Out } }
function global:Set-CloudInboundConnector { [CmdletBinding()] param($Identity, $TlsSenderCertificateName) $Calls.Add("EXO Set-InboundConnector $Identity"); ($Cloud.In | Where-Object Identity -eq $Identity).TlsSenderCertificateName = $TlsSenderCertificateName }
function global:Set-CloudOutboundConnector { [CmdletBinding()] param($Identity, $TlsDomain) $Calls.Add("EXO Set-OutboundConnector $Identity"); ($Cloud.Out | Where-Object Identity -eq $Identity).TlsDomain = $TlsDomain }
Reset-MockOrg
Update-Inventory
Invoke-ValidatePfx
$script:State.NewNames = $wild; $script:State.NewCert.Subject = 'CN=*.contoso.com'
$script:ui.DryRunCheck.IsChecked = $true; $Calls.Clear(); $mark = (& $logText).Length
Invoke-UpdateExoConnectors
$runLog = (& $logText).Substring($mark)
Assert-That 'Step D (dry run): logs Set-InboundConnector, changes nothing' ($runLog -match "\[DRY RUN\] Set-InboundConnector -Identity 'Inbound from 1111' -TlsSenderCertificateName '\*\.contoso\.com'" -and $Calls.Count -eq 0 -and $Cloud.In[0].TlsSenderCertificateName -eq 'mail.contoso.com')
$script:ui.DryRunCheck.IsChecked = $false; $Calls.Clear()
Invoke-UpdateExoConnectors
$snapD = Get-ChildItem -LiteralPath $tmp -Filter 'Snapshot_*_before-StepD.json' | Sort-Object LastWriteTime | Select-Object -Last 1
Assert-That 'Step D live: only the hybrid inbound connector changed, snapshot saved' ($Cloud.In[0].TlsSenderCertificateName -eq '*.contoso.com' -and $Cloud.In[1].TlsSenderCertificateName -eq 'relay.fabrikam.net' -and @($Calls).Count -eq 1 -and [bool]$snapD)
$planD = @(Get-RollbackPlan -Snapshot (Get-Content -LiteralPath $snapD.FullName -Raw | ConvertFrom-Json))
Assert-That 'Step D rollback plan: one Exchange Online row' ($planD.Count -eq 1 -and $planD[0].Kind -eq 'ExoInbound' -and $planD[0].Value -eq 'mail.contoso.com')
Invoke-Rollback -Path $snapD.FullName
Assert-That 'Step D rollback: Exchange Online inbound connector restored' ($Cloud.In[0].TlsSenderCertificateName -eq 'mail.contoso.com')
$keepTest = ${function:Test-ExoConnected}; function Test-ExoConnected { $false }
$mark = (& $logText).Length
$planNo = @(Get-RollbackPlan -Snapshot (Get-Content -LiteralPath $snapD.FullName -Raw | ConvertFrom-Json))
Assert-That 'Step D rollback without an Exchange Online session: warns to sign in, no cloud rows' ((& $logText).Substring($mark) -match 'click "Check Exchange Online connectors"' -and @($planNo | Where-Object { $_.Kind -like 'Exo*' }).Count -eq 0)
Set-Item -Path function:Test-ExoConnected -Value $keepTest
$script:ui.DryRunCheck.IsChecked = $true

# ---------------------------------------------------------------------------------------------
# Auth certificate -> Entra ID: public .cer export, Microsoft-signature gate, separate console window
# ---------------------------------------------------------------------------------------------
Reset-MockOrg
$authKey = [System.Security.Cryptography.RSA]::Create(2048)
$authReq = New-Object System.Security.Cryptography.X509Certificates.CertificateRequest('CN=Microsoft Exchange Server Auth Certificate', $authKey, [System.Security.Cryptography.HashAlgorithmName]::SHA256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
$authPub = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 (, $authReq.CreateSelfSigned([DateTimeOffset]::Now, [DateTimeOffset]::Now.AddYears(5)).RawData)
$authKey.Dispose()
foreach ($sv in 'EX01', 'EX02') { $a = $Org.Certs[$sv] | Where-Object Thumbprint -eq 'AUTH1'; $a | Add-Member -NotePropertyName RawData -NotePropertyValue $authPub.RawData -Force }
function global:Get-AuthServer { [CmdletBinding()] param() [pscustomobject]@{ Name = 'EvoSts - 1234'; ApplicationIdentifier = 'aaaa-bbbb' } }
$script:HybridAppScriptPath = Join-Path $tmp 'hybridapp\ConfigureExchangeHybridApplication.ps1'
$global:SigStatus = 'Valid'
function Get-AuthenticodeSignature { param($LiteralPath) [pscustomobject]@{ Status = $global:SigStatus; SignerCertificate = [pscustomobject]@{ Subject = 'CN=Microsoft Corporation, O=Microsoft Corporation, L=Redmond, S=Washington, C=US' } } }
function Invoke-WebRequest { param($Uri, $OutFile, [switch]$UseBasicParsing, $TimeoutSec) $Calls.Add("download $Uri"); Set-Content -LiteralPath $OutFile -Value '# fake' }
$global:Started = New-Object System.Collections.Generic.List[object]
function Start-Process { param($FilePath, $ArgumentList) $Started.Add(@{ File = $FilePath; Args = $ArgumentList }) }
$script:ui.DryRunCheck.IsChecked = $true; $Calls.Clear(); $mark = (& $logText).Length
Invoke-UploadAuthToEntra
$runLog = (& $logText).Substring($mark)
Assert-That 'Auth upload (dry run): commands logged, nothing exported, downloaded or started' ($runLog -match '\[DRY RUN\] \(new PowerShell window\) .*-UpdateCertificate -CertificateMethod File -CertificateInformation .*auth-current-AUTH1\.cer' -and $Calls.Count -eq 0 -and $Started.Count -eq 0 -and -not (Get-ChildItem -LiteralPath $tmp -Directory -Filter 'AuthCertUpload_*'))
$script:ui.DryRunCheck.IsChecked = $false
Invoke-UploadAuthToEntra
$upDir = Get-ChildItem -LiteralPath $tmp -Directory -Filter 'AuthCertUpload_*' | Select-Object -First 1
$cer = @(Get-ChildItem -LiteralPath $upDir.FullName -Filter '*.cer')
$cmd = if ($Started.Count) { [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String(@($Started[0].Args)[-1])) } else { '' }
Assert-That 'Auth upload: public certificate exported (no private key)' ($cer.Count -eq 1 -and (New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 (, [IO.File]::ReadAllBytes($cer[0].FullName))).Thumbprint -eq $authPub.Thumbprint -and -not (New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 (, [IO.File]::ReadAllBytes($cer[0].FullName))).HasPrivateKey)
Assert-That 'Auth upload: signed script downloaded and started in a new window (File mode)' ($Started.Count -eq 1 -and @($Started[0].Args) -contains '-NoExit' -and $cmd -match [regex]::Escape($script:HybridAppScriptPath) -and $cmd -match '-UpdateCertificate -CertificateMethod File -CertificateInformation' -and $cmd -match [regex]::Escape($cer[0].FullName))
$global:SigStatus = 'HashMismatch'; $Started.Clear(); Remove-Item -LiteralPath $script:HybridAppScriptPath -Force
$e = $null; try { Invoke-UploadAuthToEntra } catch { $e = $_.Exception.Message }
Assert-That 'Auth upload: script without a valid Microsoft signature is deleted and not run' ($e -match 'does not have a valid Microsoft signature' -and $Started.Count -eq 0 -and -not (Test-Path -LiteralPath $script:HybridAppScriptPath))
$global:SigStatus = 'Valid'
function global:Get-AuthConfig { [pscustomobject]@{ CurrentCertificateThumbprint = 'AUTH1'; PreviousCertificateThumbprint = $null; NextCertificateThumbprint = 'AUTH2'; NextCertificateEffectiveDate = (Get-Date).AddDays(2) } }
$e = $null; try { Invoke-UploadAuthToEntra } catch { $e = $_.Exception.Message }
Assert-That 'Auth upload: next Auth certificate missing on the servers -> stops, nothing started' ($e -match 'next Auth certificate AUTH2 was not found' -and $Started.Count -eq 0)
function global:Get-AuthConfig { [pscustomobject]@{ CurrentCertificateThumbprint = $Org.Auth; PreviousCertificateThumbprint = $null; NextCertificateThumbprint = $Org.AuthNext; NextCertificateEffectiveDate = $Org.AuthNextDate } }
Remove-Item function:Start-Process, function:Invoke-WebRequest, function:Get-AuthenticodeSignature
$script:ui.DryRunCheck.IsChecked = $true

# ---------------------------------------------------------------------------------------------
# Hybrid app check: dedicated app or shared service principal (read-only)
# ---------------------------------------------------------------------------------------------
$appId = '11111111-2222-3333-4444-555555555555'
$global:Evo = @([pscustomobject]@{ Name = 'EvoSts - 1234'; Realm = 'tenant-guid'; ApplicationIdentifier = $null })
$global:Ovr = @()
$global:Builds = @{ 'ex01.contoso.local' = '15.02.1748.024'; 'ex02.contoso.local' = '15.02.2562.017' }
$global:OAuth = [pscustomobject]@{ ResultType = 'Success'; Detail = [pscustomobject]@{ FullId = "L:$appId-AS:00000002-0000-0ff1-ce00-000000000000" } }
function global:Get-AuthServer { [CmdletBinding()] param() $global:Evo }
function global:Get-SettingOverride { [CmdletBinding()] param() $global:Ovr }
function global:Get-Mailbox { [CmdletBinding()] param($ResultSize, $RecipientTypeDetails) [pscustomobject]@{ Name = 'Alice'; PrimarySmtpAddress = 'alice@contoso.com' } }
function global:Test-OAuthConnectivity { [CmdletBinding()] param($Service, $TargetUri, $Mailbox) $Calls.Add("Test-OAuthConnectivity $Mailbox"); $global:OAuth }
function Invoke-Command { param($ComputerName, $ScriptBlock, $ArgumentList, $ErrorAction) $b = $global:Builds[$ComputerName]; if (-not $b) { throw "WinRM cannot reach $ComputerName" }; $b }
$global:Shown = $null
function Show-InfoBox { param($Message, $Title, $Icon) $global:Shown = @{ Message = $Message; Icon = $Icon } }

$bt = @{ '15.1.2507.55' = $true; '15.1.2507.44' = $false; '15.1.2375.37' = $false; '15.2.1258.39' = $false; '15.2.1544.25' = $true; '15.2.1544.14' = $false; '15.2.1748.24' = $true; '15.2.1748.10' = $false; '15.2.2562.17' = $true; '15.2.2562.41' = $true; '15.2.2600.5' = $true }
$bad = @($bt.Keys | Where-Object { (Test-HybridAppBuild -Version ([version]$_)) -ne $bt[$_] })
Assert-That 'hybrid app: supported builds (April 2025 HU per CU, SE) recognised, older ones not' (-not $bad -and "$(ConvertTo-ExchangeVersion '15.02.1748.024')" -eq '15.2.1748.24')

$Calls.Clear(); $mark = (& $logText).Length
$st = Get-HybridAppStatus -Full
Assert-That 'hybrid app: no app ID on evoSTS = shared service principal, fix = FullyConfigureExchangeHybridApplication, no live test' ($st.Verdict -eq 'Shared' -and ($st.Fixes -join ' ') -match '-FullyConfigureExchangeHybridApplication' -and ($st.Problems -join ' ') -match '31 October 2025' -and $Calls.Count -eq 0)

$global:Evo[0].ApplicationIdentifier = $appId
$st = Get-HybridAppStatus
Assert-That 'hybrid app: app ID but no setting override = incomplete, fix = New-SettingOverride' ($st.Verdict -eq 'Incomplete' -and ($st.Fixes -join ' ') -match 'New-SettingOverride -Name "EnableExchangeHybrid3PAppFeature" -Component "Global" -Section "ExchangeOnpremAsThirdPartyAppId"')

$global:Ovr = @([pscustomobject]@{ Name = 'EnableExchangeHybrid3PAppFeature'; ComponentName = 'Global'; SectionName = 'ExchangeOnpremAsThirdPartyAppId'; Parameters = @('Enabled=true'); Server = $null })
$Calls.Clear(); $global:Shown = $null; $mark = (& $logText).Length
Invoke-CheckHybridApp
$runLog = (& $logText).Substring($mark)
Assert-That 'hybrid app: app ID + override + supported builds + token with the app = DEDICATED, shown as information' ($runLog -match 'Hybrid uses the DEDICATED Exchange hybrid app \(app ID 11111111' -and $runLog -match 'Test-OAuthConnectivity: PASSED for alice@contoso\.com' -and $runLog -match 'EX02: build 15\.2\.2562\.17 - supports' -and $global:Shown.Icon -eq 'Information' -and $global:Shown.Message -match 'Nothing was changed')
Assert-That 'hybrid app check is read-only: only Test-OAuthConnectivity ran, no Set-/New-/Remove- cmdlet' (@($Calls).Count -eq 1 -and @($Calls -match '^(Set|New|Remove|Enable|Import)-').Count -eq 0)

$global:Builds['ex02.contoso.local'] = '15.01.2507.044'
$global:OAuth = [pscustomobject]@{ ResultType = 'Success'; Detail = [pscustomobject]@{ FullId = 'L:00000002-0000-0ff1-ce00-000000000000-AS:x' } }
$st = Get-HybridAppStatus -Full
Assert-That 'hybrid app: old build and a token without the dedicated app are reported' (@($st.Builds | Where-Object { $_.Server -eq 'EX02' -and $_.Supported -eq $false }).Count -eq 1 -and ($st.Problems -join ' ') -match 'Too old for the dedicated app: EX02 \(15\.1\.2507\.44\)' -and $st.Test -match 'not with the dedicated app')
$global:Builds.Remove('ex02.contoso.local')
$st = Get-HybridAppStatus -Full
Assert-That 'hybrid app: build not readable (no remoting) = unknown, not "too old"' (@($st.Builds | Where-Object { $_.Server -eq 'EX02' -and $null -eq $_.Supported }).Count -eq 1 -and ($st.Info -join ' ') -match 'Build not read on EX02')

$global:Evo = @()
$Org.Hybrid = $null
Assert-That 'hybrid app: no evoSTS and no hybrid configuration = not hybrid' ((Get-HybridAppStatus).Verdict -eq 'NotHybrid')
$Org.Hybrid = 'old'
Assert-That 'hybrid app: hybrid without an evoSTS auth server = no OAuth' ((Get-HybridAppStatus).Verdict -eq 'NoOAuth')

# the upload dialog warns when there is no dedicated app
$global:Evo = @([pscustomobject]@{ Name = 'EvoSts - 1234'; Realm = 'tenant-guid'; ApplicationIdentifier = $null })
function Confirm-Action { param($Message, $Title) $global:AskedMsg = $Message; $false }
$global:AskedMsg = ''
Invoke-UploadAuthToEntra
Assert-That 'Auth upload dialog: shared service principal is pointed out, cancel changes nothing' ($global:AskedMsg -match 'NOTE: Hybrid uses the legacy SHARED service principal' -and $global:AskedMsg -match 'Check hybrid app')
function Confirm-Action { param($Message, $Title) $global:AskedTitle = $Title; $true }

# the inventory logs a one-line result
$global:Evo[0].ApplicationIdentifier = $appId; $mark = (& $logText).Length
Update-Inventory
Assert-That 'inventory: one-line hybrid app result' ((& $logText).Substring($mark) -match 'Hybrid app: Hybrid uses the DEDICATED Exchange hybrid app')

# ---------------------------------------------------------------------------------------------
# Set up the dedicated hybrid app (Microsoft's script and Exchange are mocked)
# ---------------------------------------------------------------------------------------------
$origGetScript = ${function:Get-HybridAppScript}
function Get-HybridAppScript { Join-Path $tmp 'hybridapp\ConfigureExchangeHybridApplication.ps1' }
$global:Started = New-Object System.Collections.Generic.List[object]
function Start-Process { param($FilePath, $ArgumentList) $Started.Add(@{ File = $FilePath; Args = $ArgumentList }) }
function global:New-SettingOverride { [CmdletBinding()] param($Name, $Component, $Section, $Parameters, $Reason) $Calls.Add("New-SettingOverride $Name $Component $Section $($Parameters -join ',')") }
function global:Get-ExchangeDiagnosticInfo { [CmdletBinding()] param($Server, $Process, $Component, $Argument) $Calls.Add("Refresh $Server $Process $Component $Argument") }
$global:LocalName = 'EX01'; $global:LocalBuild = '15.2.1748.24'; $global:Core = $false; $global:Unreach = @()
$savedExPath = $env:ExchangeInstallPath; $env:ExchangeInstallPath = 'C:\Program Files\Microsoft\Exchange Server\V15\'
function Get-LocalServerName { $global:LocalName }
function Get-LocalExchangeBuild { [version]$global:LocalBuild }
function Test-ServerCore { $global:Core }
function Get-HybridAppUnreachable { $global:Unreach }
$startedCmd = { if ($Started.Count) { [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String(@($Started[-1].Args)[-1])) } else { '' } }

# Incomplete: app ID, no setting override -> the tool enables it itself
$global:Evo = @([pscustomobject]@{ Name = 'EvoSts - 1234'; Realm = 'tenant-guid'; ApplicationIdentifier = $appId }); $global:Ovr = @()
$script:ui.DryRunCheck.IsChecked = $true; $Calls.Clear(); $mark = (& $logText).Length
Invoke-SetupHybridApp
$runLog = (& $logText).Substring($mark)
Assert-That 'setup (dry run), app without override: New-SettingOverride and refresh per server logged, nothing changed' ($Calls.Count -eq 0 -and $runLog -match '\[DRY RUN\] New-SettingOverride -Name "EnableExchangeHybrid3PAppFeature"' -and $runLog -match '\[DRY RUN\] Get-ExchangeDiagnosticInfo -Server EX02 .*-Argument Refresh')
$script:ui.DryRunCheck.IsChecked = $false; $mark = (& $logText).Length
Invoke-SetupHybridApp
$runLog = (& $logText).Substring($mark)
Assert-That 'setup, app without override: override created with Microsoft''s values, both servers refreshed, undo logged' (@($Calls)[0] -eq 'New-SettingOverride EnableExchangeHybrid3PAppFeature Global ExchangeOnpremAsThirdPartyAppId Enabled=true' -and @($Calls -like 'Refresh EX0? Microsoft.Exchange.Directory.TopologyService VariantConfiguration Refresh').Count -eq 2 -and $runLog -match 'Rollback: Get-SettingOverride .*ExchangeOnpremAsThirdPartyAppId.*Remove-SettingOverride' -and $Started.Count -eq 0)

# Shared: all-in-one setup in a new EMS window, only where it can work
$global:Evo[0].ApplicationIdentifier = $null; $Calls.Clear(); $Started.Clear(); $global:Shown = $null
$global:LocalName = 'ADMINPC'
Invoke-SetupHybridApp
Assert-That 'setup, shared, not on an Exchange server: refused with the split-mode commands (tenant ID filled in), nothing started' ($Started.Count -eq 0 -and $global:Shown.Icon -eq 'Warning' -and $global:Shown.Message -match 'not an Exchange mailbox server' -and $global:Shown.Message -match '-CreateApplication -UpdateCertificate -CertificateMethod File' -and $global:Shown.Message -match '-ConfigureAuthServer .*-TenantId tenant-guid')
$global:LocalName = 'EX01'; $global:LocalBuild = '15.2.1748.10'; $global:Unreach = @('graph.microsoft.com'); $global:Shown = $null
Invoke-SetupHybridApp
Assert-That 'setup, shared: old local build and no HTTPS to Graph are both reported, nothing started' ($Started.Count -eq 0 -and $global:Shown.Message -match 'runs build 15\.2\.1748\.10' -and $global:Shown.Message -match 'No HTTPS connection from this server to graph\.microsoft\.com')
$global:LocalBuild = '15.2.1748.24'; $global:Unreach = @(); $global:Core = $true; $global:Shown = $null
Invoke-SetupHybridApp
Assert-That 'setup, shared: Server Core refused' ($Started.Count -eq 0 -and $global:Shown.Message -match 'Server Core')
$global:Core = $false
$script:ui.DryRunCheck.IsChecked = $true; $mark = (& $logText).Length
Invoke-SetupHybridApp
Assert-That 'setup, shared (dry run): all-in-one command logged, nothing started' ($Started.Count -eq 0 -and (& $logText).Substring($mark) -match '\[DRY RUN\] .*-FullyConfigureExchangeHybridApplication')
$script:ui.DryRunCheck.IsChecked = $false
Invoke-SetupHybridApp
$cmd = & $startedCmd
Assert-That 'setup, shared: Microsoft''s script runs -FullyConfigureExchangeHybridApplication in a new window that loads the EMS first' ($Started.Count -eq 1 -and @($Started[0].Args) -contains '-NoExit' -and $cmd -match 'RemoteExchange\.ps1''; Connect-ExchangeServer -auto' -and $cmd -match 'ConfigureExchangeHybridApplication\.ps1'' -FullyConfigureExchangeHybridApplication' -and $cmd.IndexOf('Connect-ExchangeServer') -lt $cmd.IndexOf('-FullyConfigure') -and $Calls.Count -eq 0)

# Dedicated: clean-up of the shared service principal, only after the live test passed
$global:Evo[0].ApplicationIdentifier = $appId
$global:Ovr = @([pscustomobject]@{ Name = 'EnableExchangeHybrid3PAppFeature'; ComponentName = 'Global'; SectionName = 'ExchangeOnpremAsThirdPartyAppId'; Parameters = @('Enabled=true'); Server = $null })
$global:Builds = @{ 'ex01.contoso.local' = '15.02.1748.024'; 'ex02.contoso.local' = '15.02.2562.017' }
$global:OAuth = [pscustomobject]@{ ResultType = 'Failure'; Detail = [pscustomobject]@{ FullId = '' } }
$Started.Clear(); $global:Shown = $null
Invoke-SetupHybridApp
Assert-That 'setup, dedicated but live test failing: clean-up NOT offered' ($Started.Count -eq 0 -and $global:Shown.Message -match 'live test did not pass')
$global:OAuth = [pscustomobject]@{ ResultType = 'Success'; Detail = [pscustomobject]@{ FullId = "L:$appId-AS:x" } }
Invoke-SetupHybridApp
$cmd = & $startedCmd
Assert-That 'setup, dedicated and working: clean-up of the shared service principal in a new window (no EMS needed)' ($Started.Count -eq 1 -and $cmd -match '-ResetFirstPartyServicePrincipalKeyCredentials' -and $cmd -notmatch 'Connect-ExchangeServer')

$global:Evo = @(); $Org.Hybrid = $null; $Started.Clear(); $Calls.Clear(); $global:Shown = $null
Invoke-SetupHybridApp
Assert-That 'setup, not hybrid: nothing to set up' ($Started.Count -eq 0 -and $Calls.Count -eq 0 -and $global:Shown.Message -match 'no hybrid app to set up')
Set-Item function:Get-HybridAppScript $origGetScript
$env:ExchangeInstallPath = $savedExPath
Remove-Item function:Start-Process, function:Get-LocalServerName, function:Get-LocalExchangeBuild, function:Test-ServerCore, function:Get-HybridAppUnreachable
$script:ui.DryRunCheck.IsChecked = $true; Reset-MockOrg
$global:Evo = @(); $global:Ovr = @()
Remove-Item function:Invoke-Command, function:Show-InfoBox
Reset-MockOrg

# ---------------------------------------------------------------------------------------------
# POP/IMAP host name: connection settings, wildcard certificates, name entered on tab 3
# ---------------------------------------------------------------------------------------------
Reset-MockOrg; Update-Inventory; Invoke-ValidatePfx
$script:ui.PopImapNameBox.Text = ''
$Org.PopConn = @('autodiscover.contoso.com:995:SSL')
$tg = Get-PopImapTarget -Server 'EX01' -Current 'ex01.contoso.local'
Assert-That 'POP/IMAP name: host from the POP/IMAP connection settings is preferred' ($tg.Name -eq 'autodiscover.contoso.com' -and $tg.Source -eq 'POP/IMAP connection settings')
$script:State.NewNames = @('*.contoso.com', 'contoso.com')
$Org.PopConn = @('imap.contoso.com:993:SSL')
Assert-That 'POP/IMAP name, wildcard certificate: host from the connection settings (no guess)' ((Get-PopImapTarget -Server 'EX01' -Current 'ex01.contoso.local').Name -eq 'imap.contoso.com')
$Org.PopConn = @(); $script:State.NewNames = @('*.contoso.com'); $mark = (& $logText).Length
$tg = Get-PopImapTarget -Server 'EX01' -Current 'ex01.contoso.local'
Assert-That 'POP/IMAP name, wildcard only and no hint: mail.<domain> with a warning' ($tg.Name -eq 'mail.contoso.com' -and (& $logText).Substring($mark) -match 'only wildcard names')
Invoke-ValidatePfx
$script:ui.PopImapNameBox.Text = 'autodiscover.contoso.com'; $Org.Pop['EX01'] = 'mail.contoso.com'
$script:ui.DryRunCheck.IsChecked = $true; $Calls.Clear(); $mark = (& $logText).Length
Set-PopImapCertificateName -Server 'EX01' -ServicesChanged $false
Assert-That 'POP/IMAP name entered on tab 3 wins over a current name that is also on the certificate' ((& $logText).Substring($mark) -match '\[DRY RUN\] Set-PopSettings -Server EX01 -X509CertificateName autodiscover\.contoso\.com   \(entered on tab 3\)')
$script:ui.PopImapNameBox.Text = 'pop.fabrikam.com'; $script:ui.PopImapCheck.IsChecked = $true
$e = $null; try { Invoke-EnableCertificate } catch { $e = $_.Exception.Message }
Assert-That 'POP/IMAP name not on the certificate: Step B refuses before changing anything' ($e -match "'pop\.fabrikam\.com' is not on the new certificate" -and $Calls.Count -eq 0 -and (& $logText).Substring($mark) -notmatch 'Enable-ExchangeCertificate')
$script:ui.PopImapNameBox.Text = ''; $script:ui.PopImapCheck.IsChecked = $false
Reset-MockOrg

# ---------------------------------------------------------------------------------------------
# Scheduled renewal task (Task Scheduler and the password prompt are mocked)
# ---------------------------------------------------------------------------------------------
if (-not (Test-Path -LiteralPath $script:RenewalProfileFile)) { @{ Saved = (Get-Date).ToString('s'); Names = @('mail.contoso.com'); Servers = @('EX01', 'EX02'); Provider = 'x'; Mode = 'HTTP' } | ConvertTo-Json | Set-Content -LiteralPath $script:RenewalProfileFile }
$me = "$env:USERDOMAIN\$env:USERNAME"
$global:Reg = New-Object System.Collections.Generic.List[object]; $global:Unreg = New-Object System.Collections.Generic.List[string]; $global:CredAsked = 0
$global:CredUser = $me
function Get-Credential { param($UserName, $Message) $global:CredAsked++; New-Object System.Management.Automation.PSCredential($global:CredUser, (ConvertTo-SecureString 'Sup3r-secret' -AsPlainText -Force)) }
function New-ScheduledTaskAction { param($Execute, $Argument, $WorkingDirectory) [pscustomobject]@{ Execute = $Execute; Arguments = $Argument } }
function New-ScheduledTaskTrigger { param([switch]$Daily, $At) [pscustomobject]@{ Daily = [bool]$Daily; At = $At } }
function New-ScheduledTaskSettingsSet { param([switch]$StartWhenAvailable, $ExecutionTimeLimit, $MultipleInstances) [pscustomobject]@{} }
function Register-ScheduledTask { param($TaskName, $Action, $Trigger, $Settings, $RunLevel, $User, $Password, $Description, [switch]$Force, $ErrorAction) $global:Reg.Add([pscustomobject]@{ Name = $TaskName; Args = $Action.Arguments; User = $User; Password = $Password; Trigger = $Trigger; RunLevel = $RunLevel }) }
function Get-ScheduledTask { param($TaskName, $ErrorAction) if ($TaskName -like '*(test)') { [pscustomobject]@{ State = 'Ready' } } }
function Unregister-ScheduledTask { param($TaskName, [switch]$Confirm, $ErrorAction) $global:Unreg.Add($TaskName) }
function Stop-ScheduledTask { param($TaskName, $ErrorAction) }
$global:TaskExit = 0
function Start-ScheduledTask { param($TaskName, $ErrorAction)
    Set-Content -LiteralPath (Join-Path $tmp ('CertRenew_{0:yyyyMMdd_HHmmss}_t.log' -f (Get-Date))) -Value @('Unattended renewal (DRY RUN - add -Live to make changes)', 'Exchange cmdlets available.', "Renewal run finished (exit code $global:TaskExit).")
    $global:TaskInfo = [pscustomobject]@{ LastRunTime = (Get-Date); LastTaskResult = $global:TaskExit } }
function Get-ScheduledTaskInfo { param($TaskName, $ErrorAction) $global:TaskInfo }
$script:RenewTaskCred = $null
$script:ui.LeTaskTimeBox.Text = '03:00'; $script:ui.LeTaskNotifyBox.Text = 'admin@contoso.com; ops@contoso.com'; $script:ui.LeTaskRemoveOldCheck.IsChecked = $true
$script:ui.DryRunCheck.IsChecked = $true; $mark = (& $logText).Length
New-RenewTask
Assert-That 'renewal task (dry run): command logged, nothing registered, no password asked' ((& $logText).Substring($mark) -match '\[DRY RUN\] Register-ScheduledTask .*-Renew -Live -RemoveOld -NotifyTo admin@contoso\.com,ops@contoso\.com' -and $Reg.Count -eq 0 -and $CredAsked -eq 0)
$script:ui.DryRunCheck.IsChecked = $false; $mark = (& $logText).Length
New-RenewTask
$r0 = $Reg[0]
Assert-That 'renewal task: registered daily 03:00 as the current user, highest, -Renew -Live, this script' ($Reg.Count -eq 1 -and $r0.Name -eq 'ExchangeCertTool renewal' -and $r0.User -eq $me -and $r0.RunLevel -eq 'Highest' -and $r0.Trigger.Daily -and $r0.Trigger.At.ToString('HH:mm') -eq '03:00' -and $r0.Args -match '-Renew -Live -RemoveOld' -and $r0.Args -match [regex]::Escape("-File `"$($script:ToolPath)`""))
Assert-That 'renewal task: password passed to Task Scheduler only, never logged' ($r0.Password -eq 'Sup3r-secret' -and (& $logText) -notmatch 'Sup3r-secret')
$script:RenewTaskCred = $null; $global:CredUser = 'OTHERDOMAIN\someone'
$e = $null; try { New-RenewTask } catch { $e = $_.Exception.Message }
Assert-That 'renewal task: another user is refused' ($e -match 'must run as' -and $Reg.Count -eq 1)
$global:CredUser = $me; $script:ui.LeTaskTimeBox.Text = '25:00'
$e = $null; try { New-RenewTask } catch { $e = $_.Exception.Message }
Assert-That 'renewal task: invalid time refused' ($e -match "is not HH:mm")
$script:ui.LeTaskTimeBox.Text = '03:00'
$Reg.Clear(); $mark = (& $logText).Length
Test-RenewTask
$runLog = (& $logText).Substring($mark)
Assert-That 'test run: temporary task WITHOUT -Live (with -ForceRenew), its log shown, then deleted' ($Reg.Count -eq 1 -and $Reg[0].Name -eq 'ExchangeCertTool renewal (test)' -and $Reg[0].Args -notmatch '-Live' -and $Reg[0].Args -match '-ForceRenew' -and -not $Reg[0].Trigger -and $runLog -match '\|.*Renewal run finished \(exit code 0\)' -and $runLog -match 'Test passed' -and $Unreg -contains 'ExchangeCertTool renewal (test)')
$global:TaskExit = 1; $Unreg.Clear(); $mark = (& $logText).Length
Start-Sleep -Seconds 1
Test-RenewTask
Assert-That 'test run failing (exit 1): reported as FAILED, temporary task still deleted' ((& $logText).Substring($mark) -match 'Test FAILED: exit code 1' -and $Unreg -contains 'ExchangeCertTool renewal (test)')
Remove-Item function:Get-Credential, function:New-ScheduledTaskAction, function:New-ScheduledTaskTrigger, function:New-ScheduledTaskSettingsSet, function:Register-ScheduledTask, function:Get-ScheduledTask, function:Unregister-ScheduledTask, function:Stop-ScheduledTask, function:Start-ScheduledTask, function:Get-ScheduledTaskInfo
$script:RenewTaskCred = $null; $script:ui.DryRunCheck.IsChecked = $true

# ---------------------------------------------------------------------------------------------
# -ForceRenew never "renews" to the certificate that is already on IIS
# ---------------------------------------------------------------------------------------------
$order = Join-Path $env:POSHACME_HOME 'acme-v02.api.letsencrypt.org\1\mail.contoso.com'
New-Item -ItemType Directory -Path $order -Force | Out-Null
[IO.File]::WriteAllBytes((Join-Path $order 'fullchain.pfx'), [byte[]](1..64))
[IO.File]::WriteAllBytes((Join-Path $order 'cert.cer'), $leafCert.RawData)   # public certificate only
@{ MainDomain = 'mail.contoso.com'; PfxPassB64U = 'eA'; CertExpires = (Get-Date).AddDays(80).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $order 'order.json')
$saved = @(& $script:RealFindAcme)
Assert-That 'saved ACME certificate: thumbprint read from cert.cer' ($saved.Count -eq 1 -and $saved[0].Thumbprint -eq $leafCert.Thumbprint)

$iisThumb = "$(($Org.Certs['EX01'] | Where-Object { -not $_.IsSelfSigned -and $_.Services -match 'IIS' } | Select-Object -First 1).Thumbprint)"
$Live = $false; $RemoveOld = $false; $ForceRenew = $true
function Find-AcmeSavedCertificates { [pscustomobject]@{ Path = $dummyPfx; Password = '***'; MainDomain = 'mail.contoso.com'; Expires = (Get-Date).AddDays(80); Written = (Get-Date); Server = 'acme-v02.api.letsencrypt.org'; Thumbprint = $iisThumb } }
$mark = (& $logText).Length; $Calls.Clear()
Invoke-UnattendedRenewal
$runLog = (& $logText).Substring($mark)
Assert-That "-ForceRenew: certificate already on IIS ($iisThumb) is not reused, a new one is requested" ($runLog -notmatch 'Reusing the certificate' -and $runLog -match 'Dry run: stopped after the ACME step' -and $Calls.Count -eq 0)

function Find-AcmeSavedCertificates { [pscustomobject]@{ Path = $dummyPfx; Password = '***'; MainDomain = 'mail.contoso.com'; Expires = (Get-Date).AddDays(80); Written = (Get-Date); Server = 'acme-v02.api.letsencrypt.org'; Thumbprint = $null } }
$mark = (& $logText).Length
Invoke-UnattendedRenewal
$runLog = (& $logText).Substring($mark)
Assert-That '-ForceRenew: saved certificate with unknown thumbprint is not reused' ($runLog -notmatch 'Reusing the certificate' -and $runLog -match 'Dry run: stopped after the ACME step')

# Validation says the reused PFX is the IIS certificate (e.g. cert.cer missing): rejected after validation too
function Find-AcmeSavedCertificates { [pscustomobject]@{ Path = $dummyPfx; Password = '***'; MainDomain = 'mail.contoso.com'; Expires = (Get-Date).AddDays(80); Written = (Get-Date); Server = 'acme-v02.api.letsencrypt.org'; Thumbprint = 'SOMETHINGELSE' } }
$Org.NewCert.Thumbprint = $iisThumb
$mark = (& $logText).Length
Invoke-UnattendedRenewal
$runLog = (& $logText).Substring($mark)
Assert-That '-ForceRenew: reused PFX that validates as the IIS certificate is dropped' ($runLog -match 'is the one already on IIS - not reused' -and $runLog -match 'Dry run: stopped after the ACME step')
$ForceRenew = $false

# ---------------------------------------------------------------------------------------------
# POP/IMAP: no restart when nothing changed
# ---------------------------------------------------------------------------------------------
$script:ui.DryRunCheck.IsChecked = $true
$Org.Pop['EX01'] = 'mail.contoso.com'
$script:State.NewNames = @('mail.contoso.com', 'autodiscover.contoso.com')
$mark = (& $logText).Length
Set-PopImapCertificateName -Server 'EX01' -ServicesChanged $false
$runLog = (& $logText).Substring($mark)
Assert-That 'POP/IMAP: names already on the certificate and services unchanged -> no restart' ($runLog -notmatch 'Restart the running POP3/IMAP4' -and $runLog -match 'services not restarted')
$mark = (& $logText).Length
Set-PopImapCertificateName -Server 'EX01' -ServicesChanged $true
Assert-That 'POP/IMAP: restart when the certificate was just enabled for POP/IMAP' ((& $logText).Substring($mark) -match '\[DRY RUN\] Restart the running POP3/IMAP4')

# ---------------------------------------------------------------------------------------------
# Certificate expiry report (tab 6 and -Report)
# ---------------------------------------------------------------------------------------------
Reset-MockOrg; Update-Inventory
$Org.Receive['EX02'] += [pscustomobject]@{ Identity = 'EX02\Partner TLS'; TlsCertificateName = '<I>CN=Gone CA<S>CN=gone.contoso.com'; Bindings = @('0.0.0.0:2526'); TransportRole = 'FrontendTransport'; Fqdn = 'gone.contoso.com' }
$rows = Get-ExpiryReport -WarnDays 30 -Endpoints @('lb.contoso.com')
$r = { param($item) @($rows | Where-Object { $_.Item -like $item }) }
Assert-That 'report: IIS certificate with 10 days left = WARN, listed once for both servers' (@(& $r 'CN=mail.contoso.com').Count -eq 1 -and (& $r 'CN=mail.contoso.com')[0].Status -eq 'WARN' -and (& $r 'CN=mail.contoso.com')[0].Where -eq 'EX01, EX02')
Assert-That 'report: Auth certificate listed (OK), self-signed and unused certificates left out' ((& $r 'Auth certificate (current)')[0].Status -eq 'OK' -and -not (& $r 'CN=EX01') -and -not (& $r 'CN=legacy.contoso.com'))
Assert-That 'report: connector pinned to a certificate that is not installed = CRITICAL' ((& $r 'Receive connector EX02\Partner TLS')[0].Status -eq 'CRITICAL' -and (& $r 'Send connector Outbound to Office 365')[0].Status -eq 'WARN')
Assert-That 'report: served certificate checked on 443 and 25 of each server and on the extra endpoint (default port 443)' ((& $r 'Served on ex01.contoso.local:443')[0].Status -eq 'WARN' -and @(& $r 'Served on ex02.contoso.local:25').Count -eq 1 -and @(& $r 'Served on lb.contoso.com:443').Count -eq 1)
Assert-That 'report: overall level is the worst item' ((Get-ReportLevel $rows) -eq 'CRITICAL' -and (Get-ExpiryStatus -Days 45 -WarnDays 30) -eq 'OK' -and (Get-ExpiryStatus -Days 3 -WarnDays 30) -eq 'CRITICAL' -and (Get-ExpiryStatus -Days -1 -WarnDays 30) -eq 'EXPIRED')

$global:Mail = New-Object System.Collections.Generic.List[object]
function Send-MailMessage { param($SmtpServer, $From, $To, $Subject, $Body, $Encoding, $ErrorAction) $Mail.Add(@{ To = $To; Subject = $Subject; Body = $Body }) }
$global:Rel = [pscustomobject]@{ Version = [version]'9.9.9'; Tag = 'v9.9.9'; Notes = 'notes'; Page = 'https://github.com/x/releases/v9.9.9'; Url = 'https://example/ExchangeCertTool.ps1'; ShaUrl = 'https://example/ExchangeCertTool.ps1.sha256' }
function Get-LatestRelease { if ($global:RelFail) { throw 'no internet' }; $global:Rel }
$NotifyTo = @('ops@contoso.com,boss@contoso.com'); $ReportOnlyProblems = $true; $WarnDays = 30; $ReportEndpoints = @()
Invoke-ExpiryReportRun
Assert-That '-Report: problems e-mailed to both addresses (split), exit code 1, newer tool version mentioned' ($Mail.Count -eq 1 -and $Mail[0].Subject -eq "[ExchangeCertTool] Certificate report: CRITICAL on $env:COMPUTERNAME" -and @($Mail[0].To).Count -eq 2 -and $script:ReportExitCode -eq 1 -and $Mail[0].Body -match 'ExchangeCertTool 9\.9\.9 is available')
Reset-MockOrg
foreach ($s in 'EX01', 'EX02') { ($Org.Certs[$s] | Where-Object Thumbprint -eq 'OLD1').NotAfter = (Get-Date).AddDays(200) }
$Mail.Clear()
Invoke-ExpiryReportRun
Assert-That '-Report -ReportOnlyProblems: all OK = no e-mail, exit code 0' ($Mail.Count -eq 0 -and $script:ReportExitCode -eq 0)
$ReportOnlyProblems = $false; $Mail.Clear()
Invoke-ExpiryReportRun
Assert-That '-Report without -ReportOnlyProblems: OK report e-mailed too' ($Mail.Count -eq 1 -and $Mail[0].Subject -match 'Certificate report: OK')
$NotifyTo = $null; $ReportOnlyProblems = $false
Reset-MockOrg; Update-ServerList; Update-Inventory

$global:Shown = $null
function Show-InfoBox { param($Message, $Title, $Icon) $global:Shown = @{ Message = $Message; Icon = $Icon; Title = $Title } }
$script:ui.ReportEndpointsBox.Text = 'lb.contoso.com:443, edge01.contoso.com:25'; $script:ui.ReportWarnDaysBox.Text = '21'
Invoke-ExpiryReportUi
$saved = Get-ToolSettings
Assert-That 'report (GUI): summary shown, endpoints and warn days remembered in settings.json' ($global:Shown.Title -eq 'Certificate report' -and $global:Shown.Message -match 'Result: WARNING' -and (@($saved.ReportEndpoints) -join ',') -eq 'lb.contoso.com:443,edge01.contoso.com:25' -and $saved.ReportWarnDays -eq 21)
$script:ui.ReportWarnDaysBox.Text = 'abc'
$e = $null; try { Invoke-ExpiryReportUi } catch { $e = $_.Exception.Message }
Assert-That 'report (GUI): invalid warn days refused' ($e -match 'must be a number')
$script:ui.ReportWarnDaysBox.Text = '30'

$global:Reg = New-Object System.Collections.Generic.List[object]
$me = "$env:USERDOMAIN\$env:USERNAME"
function Get-Credential { param($UserName, $Message) New-Object System.Management.Automation.PSCredential($me, (ConvertTo-SecureString 'Sup3r-secret' -AsPlainText -Force)) }
function New-ScheduledTaskAction { param($Execute, $Argument, $WorkingDirectory) [pscustomobject]@{ Arguments = $Argument } }
function New-ScheduledTaskTrigger { param([switch]$Daily, $At) [pscustomobject]@{ At = $At } }
function New-ScheduledTaskSettingsSet { param([switch]$StartWhenAvailable, $ExecutionTimeLimit, $MultipleInstances) [pscustomobject]@{} }
function Register-ScheduledTask { param($TaskName, $Action, $Trigger, $Settings, $RunLevel, $User, $Password, $Description, [switch]$Force, $ErrorAction) $global:Reg.Add([pscustomobject]@{ Name = $TaskName; Args = $Action.Arguments; User = $User; At = $Trigger.At }) }
function Get-ScheduledTask { param($TaskName, $ErrorAction) }
$script:RenewTaskCred = $null
$script:ui.ReportNotifyBox.Text = 'ops@contoso.com'; $script:ui.ReportTimeBox.Text = '07:30'; $script:ui.ReportOnlyProblemsCheck.IsChecked = $true
$script:ui.DryRunCheck.IsChecked = $true; $mark = (& $logText).Length
New-ReportTask
Assert-That 'report task (dry run): logged, nothing registered' ((& $logText).Substring($mark) -match "\[DRY RUN\] Register-ScheduledTask -TaskName 'ExchangeCertTool certificate report'.*-Report -WarnDays 30 -ReportEndpoints lb\.contoso\.com:443,edge01\.contoso\.com:25 -ReportOnlyProblems -NotifyTo ops@contoso\.com" -and $Reg.Count -eq 0)
$script:ui.DryRunCheck.IsChecked = $false
New-ReportTask
Assert-That 'report task: registered daily 07:30 as the current user with -Report, password never logged' ($Reg.Count -eq 1 -and $Reg[0].Name -eq 'ExchangeCertTool certificate report' -and $Reg[0].User -eq $me -and $Reg[0].At.ToString('HH:mm') -eq '07:30' -and $Reg[0].Args -match '-Report -WarnDays 30' -and (& $logText) -notmatch 'Sup3r-secret')
$script:ui.ReportNotifyBox.Text = ''
$e = $null; try { New-ReportTask } catch { $e = $_.Exception.Message }
Assert-That 'report task: an e-mail address is required' ($e -match 'at least one e-mail address')
Remove-Item function:Get-Credential, function:New-ScheduledTaskAction, function:New-ScheduledTaskTrigger, function:New-ScheduledTaskSettingsSet, function:Register-ScheduledTask, function:Get-ScheduledTask, function:Send-MailMessage
$script:RenewTaskCred = $null; $script:ui.DryRunCheck.IsChecked = $true

# ---------------------------------------------------------------------------------------------
# Self-update from GitHub releases (GitHub is mocked; the install runs for real on a copy of the script)
# ---------------------------------------------------------------------------------------------
$upd = Join-Path $tmp 'upd'; New-Item -ItemType Directory -Path $upd | Out-Null
$realToolPath = $script:ToolPath
$script:ToolPath = Join-Path $upd 'ExchangeCertTool.ps1'
Copy-Item -LiteralPath $realToolPath -Destination $script:ToolPath
$origText = Get-Content -LiteralPath $script:ToolPath -Raw
$newText = $origText -replace "\`$script:ToolVersion = '[\d.]+'", "`$script:ToolVersion = '9.9.9'"
$srv = Join-Path $upd 'server'; New-Item -ItemType Directory -Path $srv | Out-Null
[IO.File]::WriteAllText((Join-Path $srv 'ExchangeCertTool.ps1'), $newText)
$goodSha = (Get-FileHash -LiteralPath (Join-Path $srv 'ExchangeCertTool.ps1') -Algorithm SHA256).Hash
Set-Content -LiteralPath (Join-Path $srv 'ExchangeCertTool.ps1.sha256') -Value "$goodSha  ExchangeCertTool.ps1"
function Invoke-WebRequest { param($Uri, $OutFile, [switch]$UseBasicParsing, $TimeoutSec, $ErrorAction) Copy-Item -LiteralPath (Join-Path $srv (Split-Path $Uri -Leaf)) -Destination $OutFile }
$global:Answer = 'Yes'; $global:Prompts = 0
function Show-UpdatePrompt { param($Message) $global:Prompts++; $global:LastPrompt = $Message; $global:Answer }
$global:Rel.Version = [version]$script:ToolVersion
$global:Shown = $null
Invoke-UpdateCheck
Assert-That 'update: same version -> "latest version", no prompt' ($Prompts -eq 0 -and $global:Shown.Message -match 'is the latest version')
$global:Rel.Version = [version]'9.9.9'
Set-Content -LiteralPath (Join-Path $srv 'ExchangeCertTool.ps1.sha256') -Value ('0' * 64)
$e = $null; try { Invoke-UpdateCheck } catch { $e = $_.Exception.Message }
Assert-That 'update: SHA-256 mismatch -> refused, script unchanged, no backup' ($e -match 'SHA-256 mismatch' -and (Get-Content -LiteralPath $script:ToolPath -Raw) -eq $origText -and -not (Get-ChildItem -LiteralPath $upd -Filter '*.bak'))
Set-Content -LiteralPath (Join-Path $srv 'ExchangeCertTool.ps1.sha256') -Value "$goodSha  ExchangeCertTool.ps1"
$global:Rel.Version = [version]'9.9.8'
$e = $null; try { Invoke-UpdateCheck } catch { $e = $_.Exception.Message }
Assert-That 'update: file whose version string differs from the release -> refused' ($e -match 'is not version 9\.9\.8' -and (Get-Content -LiteralPath $script:ToolPath -Raw) -eq $origText)
$global:Rel.Version = [version]'9.9.9'; $mark = (& $logText).Length
Invoke-UpdateCheck
$bak = "$($script:ToolPath).v$($script:ToolVersion).bak"
Assert-That 'update: verified file installed, previous version kept as .bak, rollback command logged' ((Get-Content -LiteralPath $script:ToolPath -Raw) -eq $newText -and (Test-Path -LiteralPath $bak) -and (Get-Content -LiteralPath $bak -Raw) -eq $origText -and (& $logText).Substring($mark) -match 'Rollback: Copy-Item .*\.bak' -and $global:LastPrompt -match 'notes')
$global:Prompts = 0
Invoke-UpdateCheck
Assert-That 'update: a second check in the same session does not install again (the .bak stays the old version)' ($Prompts -eq 0 -and (Get-Content -LiteralPath $bak -Raw) -eq $origText -and (& $logText) -match 'already installed')
$script:UpdateInstalled = $null
Copy-Item -LiteralPath $bak -Destination $script:ToolPath -Force
$global:Answer = 'Cancel'
Invoke-UpdateCheck
$global:Prompts = 0; $mark = (& $logText).Length
Invoke-UpdateCheck -Startup
Assert-That 'update: "skip this version" is remembered at start, "Check for updates" still offers it' ((Get-ToolSettings).SkipVersion -eq '9.9.9' -and $Prompts -eq 0 -and (& $logText).Substring($mark) -match 'you chose to skip it')
Invoke-UpdateCheck
Assert-That 'update: manual check still prompts for a skipped version' ($Prompts -eq 1)
$global:RelFail = $true; $mark = (& $logText).Length
Invoke-UpdateCheck -Startup
$e = $null; try { Invoke-UpdateCheck } catch { $e = $_.Exception.Message }
Assert-That 'update: GitHub unreachable -> quiet at start, error on manual check' ((& $logText).Substring($mark) -match 'Update check skipped' -and $e -match 'Could not check for updates')
$global:RelFail = $false
$script:ToolPath = $realToolPath
Remove-Item function:Invoke-WebRequest, function:Show-UpdatePrompt, function:Get-LatestRelease, function:Show-InfoBox

# ---------------------------------------------------------------------------------------------
# Exchange URLs (namespace)
# ---------------------------------------------------------------------------------------------
Reset-MockOrg; Reset-Validation; Update-ServerList; Update-Inventory
$global:Vd = @{}
foreach ($s in 'EX01', 'EX02') { foreach ($v in 'Owa', 'Ecp', 'WebServices', 'Oab', 'ActiveSync', 'Mapi') {
    $path = @{ Owa = '/owa'; Ecp = '/ecp'; WebServices = '/EWS/Exchange.asmx'; Oab = '/OAB'; ActiveSync = '/Microsoft-Server-ActiveSync'; Mapi = '/mapi' }[$v]
    $Vd["$s|$v"] = [pscustomobject]@{ Identity = "$s\$v (Default Web Site)"; InternalUrl = "https://$($s.ToLower()).contoso.local$path"; ExternalUrl = $(if ($v -eq 'Mapi') { $null } else { "https://mail.contoso.com$path" }) } } }
foreach ($v in 'Owa', 'Ecp', 'WebServices', 'Oab', 'ActiveSync', 'Mapi') {
    Set-Item -Path "function:global:Get-${v}VirtualDirectory" -Value ([scriptblock]::Create("[CmdletBinding()] param(`$Server, [switch]`$ADPropertiesOnly) `$global:Vd[""`$Server|$v""]"))
    Set-Item -Path "function:global:Set-${v}VirtualDirectory" -Value ([scriptblock]::Create("[CmdletBinding()] param(`$Identity, `$InternalUrl, `$ExternalUrl) `$Calls.Add(""Set-${v}VirtualDirectory `$Identity int=`$InternalUrl ext=`$ExternalUrl"")"))
}
$global:Oa = @{ EX01 = [pscustomobject]@{ Identity = 'EX01\Rpc (Default Web Site)'; InternalHostname = 'ex01.contoso.local'; ExternalHostname = 'mail.contoso.com'; InternalClientsRequireSsl = $false; ExternalClientsRequireSsl = $true; ExternalClientAuthenticationMethod = 'Ntlm'; SSLOffloading = $false }
                EX02 = [pscustomobject]@{ Identity = 'EX02\Rpc (Default Web Site)'; InternalHostname = 'mail.contoso.com'; ExternalHostname = $null; InternalClientsRequireSsl = $true; ExternalClientsRequireSsl = $true; ExternalClientAuthenticationMethod = $null; SSLOffloading = $false } }
function global:Get-OutlookAnywhere { [CmdletBinding()] param($Server, [switch]$ADPropertiesOnly) $global:Oa["$Server"] }
function global:Set-OutlookAnywhere { [CmdletBinding()] param($Identity, $InternalHostname, $ExternalHostname, $InternalClientsRequireSsl, $ExternalClientsRequireSsl, $ExternalClientAuthenticationMethod) $Calls.Add("Set-OutlookAnywhere $Identity int=$InternalHostname ext=$ExternalHostname intSsl=$InternalClientsRequireSsl extSsl=$ExternalClientsRequireSsl auth=$ExternalClientAuthenticationMethod") }
function global:Set-ClientAccessService { [CmdletBinding()] param($Identity, $AutoDiscoverServiceInternalUri) $Calls.Add("Set-ClientAccessService $Identity $AutoDiscoverServiceInternalUri") }
function Resolve-DnsName { param($Name, $Type, $ErrorAction) [pscustomobject]@{ IPAddress = '10.0.0.10' } }
$global:Shown = $null
function Show-InfoBox { param($Message, $Title, $Icon) $global:Shown = @{ Message = $Message; Icon = $Icon; Title = $Title } }
$script:ui.UrlNameBox.Text = ''; $script:ui.UrlAutodiscoverBox.Text = ''; $script:ui.UrlFillEmptyCheck.IsChecked = $false
$plan = Get-UrlPlan -Name 'mail.contoso.com' -AutodiscoverName 'autodiscover.contoso.com' -CertNames @('mail.contoso.com', 'autodiscover.contoso.com') -Servers @('EX01', 'EX02')
$pr = { param($s, $o, $k) @($plan | Where-Object { $_.Server -eq $s -and $_.Object -eq $o -and $_.Setting -eq $k })[0] }
Assert-That 'URLs: internal .local URL -> change (path kept), URL on the certificate -> ok, empty ExternalUrl -> leave' ((& $pr 'EX01' 'EWS' 'InternalUrl').Action -eq 'change' -and (& $pr 'EX01' 'EWS' 'InternalUrl').Target -eq 'https://mail.contoso.com/EWS/Exchange.asmx' -and (& $pr 'EX01' 'EWS' 'ExternalUrl').Action -eq 'ok' -and (& $pr 'EX02' 'MAPI' 'ExternalUrl').Action -eq 'leave')
Assert-That 'URLs: Autodiscover SCP on the certificate -> ok; Outlook Anywhere internal host .local -> change, empty external -> leave' ((& $pr 'EX01' 'Autodiscover' 'SCP (AutoDiscoverServiceInternalUri)').Action -eq 'ok' -and (& $pr 'EX01' 'Outlook Anywhere' 'OA InternalHostname').Action -eq 'change' -and (& $pr 'EX02' 'Outlook Anywhere' 'OA ExternalHostname').Action -eq 'leave')
$Calls.Clear()
Invoke-UrlCheck
Assert-That 'Check URLs: names prefilled from the IIS certificate, 13 settings to fix, nothing changed' ($script:ui.UrlNameBox.Text -eq 'mail.contoso.com' -and $script:ui.UrlAutodiscoverBox.Text -eq 'autodiscover.contoso.com' -and $global:Shown.Message -match '^13 of ' -and $Calls.Count -eq 0)
$script:ui.DryRunCheck.IsChecked = $true; $mark = (& $logText).Length
Invoke-UrlFix
Assert-That 'Fix URLs (dry run): commands logged, nothing changed, no rollback file' ($Calls.Count -eq 0 -and (& $logText).Substring($mark) -match "\[DRY RUN\] Set-OwaVirtualDirectory -Identity 'EX01\\Owa \(Default Web Site\)' -InternalUrl 'https://mail\.contoso\.com/owa'" -and -not (Get-ChildItem -LiteralPath $tmp -Filter 'Rollback-URLs_*'))
$script:ui.DryRunCheck.IsChecked = $false
Invoke-UrlFix
$rbf = Get-ChildItem -LiteralPath $tmp -Filter 'Rollback-URLs_*.ps1' | Select-Object -First 1
$rbt = if ($rbf) { Get-Content -LiteralPath $rbf.FullName -Raw } else { '' }
Assert-That 'Fix URLs: 13 changes, Outlook Anywhere keeps InternalClientsRequireSsl False, PowerShell vdir never touched' ($Calls.Count -eq 13 -and @($Calls -like 'Set-OutlookAnywhere EX01*int=mail.contoso.com*intSsl=False*').Count -eq 1 -and @($Calls -like '*PowerShell*').Count -eq 0 -and @($Calls -like 'Set-MapiVirtualDirectory*ext=https*').Count -eq 0)
Assert-That 'Fix URLs: rollback script with the old values' ($rbt -match "Set-OwaVirtualDirectory -Identity 'EX01\\Owa \(Default Web Site\)' -InternalUrl 'https://ex01\.contoso\.local/owa'" -and $rbt -match "Set-OutlookAnywhere -Identity 'EX01\\Rpc \(Default Web Site\)' -InternalHostname 'ex01\.contoso\.local' -InternalClientsRequireSsl \`$false")
$Calls.Clear(); $script:ui.UrlFillEmptyCheck.IsChecked = $true
Invoke-UrlFix
Assert-That 'Fix URLs with "fill empty external": MAPI ExternalUrl and OA external host set too' (@($Calls -like 'Set-MapiVirtualDirectory EX02*ext=https://mail.contoso.com/mapi').Count -eq 1 -and @($Calls -like 'Set-OutlookAnywhere EX02*ext=mail.contoso.com*auth=Negotiate').Count -eq 1)
$sug = Get-NamespaceSuggestion -CertNames @('contoso.com', '*.contoso.com') -Servers @('EX01', 'EX02')
Assert-That 'namespace suggestion: certificate with the bare domain first -> the host the URLs already use (mail.contoso.com), autodiscover.contoso.com from the SCP' ($sug.Name -eq 'mail.contoso.com' -and $sug.Autodiscover -eq 'autodiscover.contoso.com')
$saveVd = $global:Vd; $global:Vd = @{}
function global:Get-ClientAccessService { [CmdletBinding()] param($Identity) [pscustomobject]@{ AutoDiscoverServiceInternalUri = 'https://ex01.contoso.local/Autodiscover/Autodiscover.xml' } }
$sug = Get-NamespaceSuggestion -CertNames @('contoso.com', '*.contoso.com') -Servers @('EX01', 'EX02')
Assert-That 'namespace suggestion: no usable URLs, wildcard certificate -> mail.contoso.com / autodiscover.contoso.com, never the bare domain' ($sug.Name -eq 'mail.contoso.com' -and $sug.Autodiscover -eq 'autodiscover.contoso.com')
$sug = Get-NamespaceSuggestion -CertNames @('contoso.com', 'webmail.contoso.com') -Servers @('EX01')
Assert-That 'namespace suggestion: bare domain + another host -> the other host' ($sug.Name -eq 'webmail.contoso.com')
$global:Vd = $saveVd
function global:Get-ClientAccessService { [CmdletBinding()] param($Identity) [pscustomobject]@{ AutoDiscoverServiceInternalUri = 'https://autodiscover.contoso.com/Autodiscover/Autodiscover.xml' } }
$script:State.Validated = $true; $script:State.NewNames = @('contoso.com', '*.contoso.com'); $script:ui.UrlNameBox.Text = 'contoso.com'; $script:ui.UrlAutodiscoverBox.Text = 'contoso.com'; $global:Shown = $null
Invoke-UrlCheck
Assert-That 'Check URLs with the bare mail domain as namespace and Autodiscover: warned in the dialog' ($global:Shown.Message -match '^WARNING:' -and $global:Shown.Message -match 'contoso\.com is your mail domain itself' -and $global:Shown.Message -match 'Outlook expects autodiscover\.contoso\.com')
Reset-Validation
$script:ui.UrlFillEmptyCheck.IsChecked = $false; $script:ui.UrlNameBox.Text = 'owa.fabrikam.com'; $Calls.Clear()
$e = $null; try { Invoke-UrlFix } catch { $e = $_.Exception.Message }
Assert-That 'Fix URLs: a name that is not on the certificate is refused' ($e -match "'owa\.fabrikam\.com' is not on the certificate" -and $Calls.Count -eq 0)
$script:ui.UrlNameBox.Text = ''; $script:ui.UrlAutodiscoverBox.Text = ''; $script:ui.DryRunCheck.IsChecked = $true

# ---------------------------------------------------------------------------------------------
# Server security: TLS settings, Extended Protection; Kerberos ASA; Health Checker
# ---------------------------------------------------------------------------------------------
$goodTls = [ordered]@{}
foreach ($pr2 in 'TLS 1.0', 'TLS 1.1', 'TLS 1.2', 'TLS 1.3') { foreach ($sd in 'Server', 'Client') { $goodTls["$pr2 $sd Enabled"] = $(if ($pr2 -eq 'TLS 1.2') { 1 } elseif ($pr2 -eq 'TLS 1.3') { $null } else { 0 }); $goodTls["$pr2 $sd DisabledByDefault"] = $(if ($pr2 -in 'TLS 1.0', 'TLS 1.1') { 1 } else { $null }) } }
foreach ($k in 'v4.0.30319', 'WOW6432Node\v4.0.30319', 'v2.0.50727', 'WOW6432Node\v2.0.50727') { foreach ($v in 'SystemDefaultTlsVersions', 'SchUseStrongCrypto') { $goodTls[".NET $k $v"] = 1 } }
# Like real remoting results: PSComputerName and RunspaceId differ per server and must not be reported.
function New-RemoteTls($Values, $Computer) { $o = [ordered]@{}; foreach ($kv in $Values.GetEnumerator()) { $o[$kv.Key] = $kv.Value }; $o.PSComputerName = $Computer; $o.RunspaceId = [guid]::NewGuid(); [pscustomobject]$o }
$global:Tls = @{ EX01 = (New-RemoteTls $goodTls 'ex01.contoso.local'); EX02 = (New-RemoteTls $goodTls 'ex02.contoso.local') }
function Get-ServerTlsSettings { param($Server) $global:Tls[$Server] }
$rows = Get-TlsReport -Servers @('EX01', 'EX02')
Assert-That 'TLS: correctly configured servers -> no FAIL/WARN; remoting properties (PSComputerName, RunspaceId) not compared' (-not @($rows | Where-Object { $_.Check -match 'PSComputerName|RunspaceId' }) -and @($rows | Where-Object { $_.Status -in 'FAIL', 'WARN' }).Count -eq 0 -and @($rows | Where-Object { $_.Check -eq 'TLS 1.0 Server' -and $_.Status -eq 'OK' }).Count -eq 2)
$bad = [ordered]@{}; foreach ($kv in $goodTls.GetEnumerator()) { $bad[$kv.Key] = $kv.Value }
$bad['.NET WOW6432Node\v4.0.30319 SchUseStrongCrypto'] = $null; $bad['TLS 1.2 Client Enabled'] = 0
$global:Tls.EX02 = [pscustomobject]$bad
$rows = Get-TlsReport -Servers @('EX01', 'EX02')
Assert-That 'TLS: TLS 1.2 client disabled and missing 32-bit SchUseStrongCrypto -> FAIL; difference between servers -> WARN' (@($rows | Where-Object { $_.Server -eq 'EX02' -and $_.Check -eq 'TLS 1.2 Client' -and $_.Status -eq 'FAIL' }).Count -eq 1 -and @($rows | Where-Object { $_.Server -eq 'EX02' -and $_.Check -eq '.NET WOW6432Node\v4.0.30319 SchUseStrongCrypto' -and $_.Status -eq 'FAIL' }).Count -eq 1 -and @($rows | Where-Object { $_.Server -eq '(all)' -and $_.Check -eq 'TLS 1.2 Client' -and $_.Detail -match 'EX01=on, EX02=off' }).Count -eq 1)

# Fix TLS settings
Assert-That 'TLS fix plan: correct server -> nothing to change' (@(Get-TlsFixPlan $global:Tls.EX01).Count -eq 0)
$fp = @(Get-TlsFixPlan $global:Tls.EX02)
Assert-That 'TLS fix plan: only the failing values - TLS 1.2 Client Enabled 0 -> 1 and DisabledByDefault explicitly 0 (as Microsoft''s commands), 32-bit SchUseStrongCrypto not set -> 1; TLS 1.0/1.1 never' ($fp.Count -eq 3 -and @($fp | Where-Object { $_.Key -eq 'TLS 1.2 Client DisabledByDefault' -and $_.New -eq 0 }).Count -eq 1 -and @($fp | Where-Object { $_.Key -eq 'TLS 1.2 Client Enabled' -and $_.Old -eq 0 -and $_.New -eq 1 -and $_.Path -like '*SCHANNEL\Protocols\TLS 1.2\Client' }).Count -eq 1 -and @($fp | Where-Object { $_.Key -eq '.NET WOW6432Node\v4.0.30319 SchUseStrongCrypto' -and $null -eq $_.Old -and $_.Path -eq 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\.NETFramework\v4.0.30319' }).Count -eq 1 -and -not @($fp | Where-Object { $_.Key -match 'TLS 1\.[01]' }))
$dbdOn = [ordered]@{}; foreach ($kv in $goodTls.GetEnumerator()) { $dbdOn[$kv.Key] = $kv.Value }; $dbdOn['TLS 1.2 Server DisabledByDefault'] = 1; $dbdOn['TLS 1.0 Server Enabled'] = 1
$fp2 = @(Get-TlsFixPlan ([pscustomobject]$dbdOn))
Assert-That 'TLS fix plan: TLS 1.2 DisabledByDefault 1 -> 0 (Enabled already 1 is kept); TLS 1.0 enabled is left alone' ($fp2.Count -eq 1 -and $fp2[0].Key -eq 'TLS 1.2 Server DisabledByDefault' -and $fp2[0].New -eq 0)
$global:TlsWrites = @()
function Set-ServerTlsValues { param($Server, $Changes) $global:TlsWrites += $Server; $o = [ordered]@{}; foreach ($pp in $global:Tls[$Server].PSObject.Properties) { $o[$pp.Name] = $pp.Value }; foreach ($c in $Changes) { $o[$c.Key] = $c.New }; $global:Tls[$Server] = [pscustomobject]$o }
$global:Shown = $null; $script:ui.DryRunCheck.IsChecked = $true; $mark = (& $logText).Length
Invoke-TlsFix
Assert-That 'Fix TLS (dry run): plan logged, nothing written' ($global:TlsWrites.Count -eq 0 -and (& $logText).Substring($mark) -match '\[DRY RUN\] EX02: .*TLS 1\.2\\Client\\Enabled = 1')
$script:ui.DryRunCheck.IsChecked = $false; $mark = (& $logText).Length
Invoke-TlsFix
$log = (& $logText).Substring($mark)
# The rollback script this run wrote (named in its log), not an older one.
function Get-TlsRollbackText($Log) { if ($Log -match 'Rollback script: (.+?Rollback-TLS_\d+_\d+\.ps1)') { Get-Content -LiteralPath $Matches[1] -Raw } }
$rbt = Get-TlsRollbackText $log
Assert-That 'Fix TLS (live): only EX02 written and re-checked, restart asked for, rollback script restores 0 and removes the value that was not set' ($global:TlsWrites -join ',' -eq 'EX02' -and @(Get-TlsFixPlan $global:Tls.EX02).Count -eq 0 -and $Shown.Message -match 'RESTART EX02' -and $rbt -match "Name 'Enabled' -Value 0" -and $rbt -match "Remove-ItemProperty -LiteralPath 'HKLM:\\SOFTWARE\\WOW6432Node\\Microsoft\\\.NETFramework\\v4\.0\.30319' -Name 'SchUseStrongCrypto'" -and $log -match 'Rollback script')
$noTls12 = [ordered]@{}; foreach ($kv in $goodTls.GetEnumerator()) { $noTls12[$kv.Key] = $kv.Value }; $noTls12['TLS 1.2 Server Enabled'] = $null; $noTls12['TLS 1.2 Client Enabled'] = $null
$global:Tls.EX03 = [pscustomobject]$noTls12
$rows = Get-TlsReport -Servers @('EX01', 'EX02', 'EX03')
Assert-That 'TLS check after the fix: EX02 Enabled=1/DisabledByDefault=0, EX01 DisabledByDefault not set, EX03 TLS 1.2 at the Windows default -> no WARN/FAIL' (@($rows | Where-Object { $_.Status -in 'FAIL', 'WARN' }).Count -eq 0)
$global:Tls.Remove('EX03')
$global:TlsWrites = @()
Invoke-TlsFix
Assert-That 'Fix TLS: everything correct -> nothing written, says so' ($global:TlsWrites.Count -eq 0 -and $Shown.Message -match 'nothing to fix' -and $Shown.Icon -eq 'Information')
function Get-ServerTlsSettings { param($Server) if ($Server -eq 'EX01') { throw 'WinRM cannot complete the operation' }; $global:Tls[$Server] }
Invoke-TlsFix
Assert-That 'Fix TLS: a server that cannot be read -> named in a WARNING box, not "all correct"' ($Shown.Message -match 'Could not read EX01' -and $Shown.Icon -eq 'Warning')
function Get-ServerTlsSettings { param($Server) $global:Tls[$Server] }
$global:Tls.EX02 = [pscustomobject]$bad
function Set-ServerTlsValues { param($Server, $Changes) $global:TlsWrites += $Server }
$global:TlsWrites = @(); $mark = (& $logText).Length
Invoke-TlsFix
$log = (& $logText).Substring($mark)
Assert-That 'Fix TLS: value still wrong after writing (e.g. a GPO puts it back) -> error, but restart still asked for and the old values saved' ($log -match 'EX02: written, but not verified: after writing, still wrong: TLS 1\.2 Client Enabled' -and $Shown.Message -match 'RESTART EX02' -and $Shown.Icon -eq 'Warning' -and (Get-TlsRollbackText $log) -match "Name 'Enabled' -Value 0")
function Set-ServerTlsValues { param($Server, $Changes) throw 'Access is denied' }
$mark = (& $logText).Length
Invoke-TlsFix
$log = (& $logText).Substring($mark)
Assert-That 'Fix TLS: write fails (maybe half-way) -> error, no restart asked, old values still saved in the rollback script' ($log -match 'EX02: Access is denied - it may be partly changed' -and $Shown.Message -notmatch 'RESTART' -and $Shown.Icon -eq 'Warning' -and (Get-TlsRollbackText $log) -match "Name 'Enabled' -Value 0")
Remove-Item function:Set-ServerTlsValues
$script:ui.DryRunCheck.IsChecked = $true
$global:Tls.EX02 = [pscustomobject]$bad

$global:Ep = @{ EX01 = @([pscustomobject]@{ Path = 'Default Web Site/EWS'; TokenChecking = 'Allow' }, [pscustomobject]@{ Path = 'Exchange Back End/EWS'; TokenChecking = 'Require' })
                EX02 = @([pscustomobject]@{ Path = 'Default Web Site/EWS'; TokenChecking = 'Allow' }) }
function Get-ServerEpSettings { param($Server) $global:Ep[$Server] }
$global:Oa.EX01.SSLOffloading = $true
$rows = Get-EpReport -Servers @('EX01', 'EX02') -Endpoints @('lb.contoso.com', 'ex01.contoso.local:443', 'edge.contoso.com:25')
Assert-That 'Extended Protection: SSL offloading with EP -> FAIL; load balancer with another certificate -> FAIL; Exchange endpoint -> OK; port 25 skipped' (@($rows | Where-Object { $_.Check -eq 'SSL offloading' -and $_.Server -eq 'EX01' -and $_.Status -eq 'FAIL' }).Count -eq 1 -and @($rows | Where-Object { $_.Server -eq 'lb.contoso.com:443' -and $_.Status -eq 'FAIL' }).Count -eq 1 -and @($rows | Where-Object { $_.Server -eq 'ex01.contoso.local:443' -and $_.Status -eq 'OK' }).Count -eq 1 -and -not @($rows | Where-Object { $_.Server -like 'edge*' }))
$global:Oa.EX01.SSLOffloading = $false; $global:Ep.EX02 = @([pscustomobject]@{ Path = 'Default Web Site/EWS'; TokenChecking = 'None' })
$rows = Get-EpReport -Servers @('EX01', 'EX02') -Endpoints @()
Assert-That 'Extended Protection: on for EX01, off for EX02 -> WARN' (@($rows | Where-Object { $_.Server -eq '(all)' -and $_.Status -eq 'WARN' -and $_.Detail -match 'ON on EX01, OFF on EX02' }).Count -eq 1)
# CVE-2026-145693: the OWA CSP outbound rule, found by what it does (any name), only where it reaches OWA
$ahOk = "<configuration><system.webServer><globalModules><add name='RewriteModule' image='rewrite.dll'/></globalModules></system.webServer><location path='Default Web Site/owa'><system.webServer><rewrite><outboundRules><rule name='EEMS M2.1 OWA CSP'><match serverVariable='RESPONSE_Content_Security_Policy' pattern='(.*)'/><action type='Rewrite' value=""{R:1}; script-src-attr 'none'""/></rule></outboundRules></rewrite></system.webServer></location></configuration>"
$ahEcp = "<configuration><location path='Default Web Site/ecp'><system.webServer><rewrite><outboundRules><rule name='CSP'><match serverVariable='RESPONSE_Content-Security-Policy'/></rule></outboundRules></rewrite></system.webServer></location></configuration>"
$global:OwaCfg = @{ EX01 = @([pscustomobject]@{ File = 'C:\Windows\System32\inetsrv\config\applicationHost.config'; Xml = $ahOk })
                    EX02 = @([pscustomobject]@{ File = 'C:\Windows\System32\inetsrv\config\applicationHost.config'; Xml = $ahEcp }, [pscustomobject]@{ File = 'C:\Exchange\FrontEnd\HttpProxy\owa\web.config'; Xml = "<configuration><system.webServer><rewrite><outboundRules><rule name='EOMT OWA CSP - outbound' enabled='false'><match serverVariable='RESPONSE_Content-Security-Policy'/></rule></outboundRules></rewrite></system.webServer></configuration>" }) }
function Get-ServerOwaConfigs { param($Server) $global:OwaCfg[$Server] }
$gesMock = ${function:global:Get-ExchangeServer}
function global:Get-ExchangeServer { 'EX01', 'EX02' | ForEach-Object { [pscustomobject]@{ Name = $_; Fqdn = "$($_.ToLower()).contoso.local"; ServerRole = 'Mailbox'; AdminDisplayVersion = 'Version 15.2 (Build 1544.4)'; MitigationsEnabled = $true; MitigationsBlocked = $(if ($_ -eq 'EX02') { @('M2', 'M2.1.0', 'M1') } else { @() }) } } }
$rows = Get-OwaCveReport -Servers @('EX01', 'EX02')
$ex2 = "$(@($rows | Where-Object Server -eq 'EX02').Detail)"
Assert-That 'CVE-2026-145693: EEMS CSP rule on Default Web Site/owa -> OK; rule only on /ecp or disabled -> FAIL with URL Rewrite missing, unblock of M2 only, EOMT command' (@($rows | Where-Object { $_.Server -eq 'EX01' -and $_.Status -eq 'OK' -and $_.Detail -match "'EEMS M2\.1 OWA CSP' \(Default Web Site/owa\)" }).Count -eq 1 -and @($rows | Where-Object { $_.Server -eq 'EX02' -and $_.Status -eq 'FAIL' }).Count -eq 1 -and $ex2 -match 'no enabled outbound' -and $ex2 -match 'URL Rewrite module' -and $ex2 -match "MitigationsBlocked @\{Remove='M2','M2\.1\.0'\}" -and $ex2 -match 'EOMT\.ps1 -CVE "CVE-2026-42897"')
$global:Shown = $null; $script:ui.ExtraEndpointsBox.Text = ''; $script:ui.ReportEndpointsBox.Text = ''
function Confirm-Action { param($Message, $Title) $global:AskedMsg = $Message; $global:Shown = @{ Message = $Message; Title = $Title; Icon = 'Warning' }; $false }
$script:Unattended = $false; Invoke-SecurityCheck; $script:Unattended = $true   # the offer to apply is GUI-only
Assert-That 'Server security check: CVE-2026-145693 FAIL listed first with the side effects, and offers to apply the mitigation' ($global:Shown.Message -match '^FAIL EX02 CVE-2026-145693' -and $global:Shown.Message -match 'Print Calendar' -and $global:AskedMsg -match 'Apply the CVE-2026-145693 mitigation on EX02 now\?')
Set-Item function:global:Get-ExchangeServer $gesMock
Assert-That 'Server security check: summary shown with the problems and points to Fix TLS settings' ($global:Shown.Title -eq 'Server security check' -and $global:Shown.Icon -eq 'Warning' -and $global:Shown.Message -match 'TLS 1\.2 Client' -and $global:Shown.Message -match 'Fix TLS settings\.\.\.')
function Confirm-Action { param($Message, $Title) $global:AskedTitle = $Title; $true }
# Apply CVE-2026-145693 mitigation: EX01 already mitigated -> skipped; EX02 gets EOMT's rule
$ahRw = "<configuration><system.webServer><globalModules><add name='RewriteModule' image='rewrite.dll'/></globalModules></system.webServer></configuration>"
$owaRule = "<configuration><system.webServer><rewrite><outboundRules><rule name='EOMT OWA CSP - outbound' preCondition='EOMT OWA SPA HTML shell - precondition'><match serverVariable='RESPONSE_Content_Security_Policy' pattern='(.*)'/><action type='Rewrite' value=""{R:1}; script-src-attr 'none'""/></rule></outboundRules></rewrite></system.webServer></configuration>"
$global:OwaCfg.EX02 = @([pscustomobject]@{ File = 'C:\Windows\System32\inetsrv\config\applicationHost.config'; Xml = $ahRw })
$global:OwaWrites = @()
function Add-ServerOwaCspRule { param($Server) $global:OwaWrites += $Server; $global:OwaCfg[$Server] = @($global:OwaCfg[$Server]) + [pscustomobject]@{ File = 'C:\Exchange\FrontEnd\HttpProxy\owa\web.config'; Xml = $owaRule } }
$global:Shown = $null; $script:ui.DryRunCheck.IsChecked = $true; $mark = (& $logText).Length
Invoke-OwaCveMitigation
Assert-That 'CVE mitigation (dry run): EX02 planned, EX01 already mitigated, nothing written' ($global:OwaWrites.Count -eq 0 -and (& $logText).Substring($mark) -match "\[DRY RUN\] EX02: add outbound rule 'EOMT OWA CSP - outbound'" -and (& $logText).Substring($mark) -match 'EX01: already mitigated')
$script:ui.DryRunCheck.IsChecked = $false; $mark = (& $logText).Length
Invoke-OwaCveMitigation
$log = (& $logText).Substring($mark)
$rbt = if ($log -match 'Rollback script: (.+?Rollback-OwaCsp_\d+_\d+\.ps1)') { Get-Content -LiteralPath $Matches[1] -Raw }
Assert-That 'CVE mitigation (live): only EX02 written and verified, rollback removes the rule and the preCondition on EX02' ($global:OwaWrites -join ',' -eq 'EX02' -and $global:Shown.Icon -eq 'Information' -and $global:Shown.Message -match '1 server\(s\) changed' -and $rbt -match "ex02\.contoso\.local" -and $rbt -match "AtElement @\{ name = 'EOMT OWA CSP - outbound' \}" -and $rbt -match "AtElement @\{ name = 'EOMT OWA SPA HTML shell - precondition' \}")
$global:OwaWrites = @()
Invoke-OwaCveMitigation
Assert-That 'CVE mitigation: all mitigated -> nothing written, says so' ($global:OwaWrites.Count -eq 0 -and $global:Shown.Message -match 'nothing to do')
$global:OwaCfg.EX02 = @([pscustomobject]@{ File = 'C:\Windows\System32\inetsrv\config\applicationHost.config'; Xml = '<configuration/>' })
Invoke-OwaCveMitigation
Assert-That 'CVE mitigation: no URL Rewrite module -> skipped with a warning, nothing written' ($global:OwaWrites.Count -eq 0 -and $global:Shown.Icon -eq 'Warning' -and $global:Shown.Message -match 'EX02: the IIS URL Rewrite module is not installed')
$script:ui.DryRunCheck.IsChecked = $true
Remove-Item function:Add-ServerOwaCspRule
# Remove CVE-2026-145693 mitigation: only the EOMT-named rule (EX02); EX01's EEMS rule is left alone
$global:OwaCfg.EX02 = @([pscustomobject]@{ File = 'C:\Windows\System32\inetsrv\config\applicationHost.config'; Xml = $ahRw }, [pscustomobject]@{ File = 'C:\Exchange\FrontEnd\HttpProxy\owa\web.config'; Xml = $owaRule })
$global:OwaRemoved = @()
function Remove-ServerOwaCspRule { param($Server) $global:OwaRemoved += $Server; $global:OwaCfg[$Server] = @($global:OwaCfg[$Server] | Where-Object { $_.File -notlike '*owa\web.config' }) }
$mark = (& $logText).Length
Invoke-OwaCveRevert
Assert-That 'Remove CVE mitigation (dry run): EX02 planned, EX01 (EEMS rule) not touched, nothing removed' ($global:OwaRemoved.Count -eq 0 -and (& $logText).Substring($mark) -match "\[DRY RUN\] EX02: remove outbound rule 'EOMT OWA CSP - outbound'" -and (& $logText).Substring($mark) -match "EX01: no rule 'EOMT OWA CSP - outbound'")
$script:ui.DryRunCheck.IsChecked = $false
Invoke-OwaCveRevert
Assert-That 'Remove CVE mitigation (live): EX02 removed and verified, warns that OWA on EX02 is not protected' ($global:OwaRemoved -join ',' -eq 'EX02' -and $global:Shown.Icon -eq 'Warning' -and $global:Shown.Message -match 'removed on 1 server' -and $global:Shown.Message -match 'OWA on EX02 is NOT protected')
$global:OwaRemoved = @()
Invoke-OwaCveRevert
Assert-That 'Remove CVE mitigation: no EOMT rule left -> nothing removed, says so' ($global:OwaRemoved.Count -eq 0 -and $global:Shown.Message -match 'nothing to remove')
$script:ui.DryRunCheck.IsChecked = $true
Remove-Item function:Remove-ServerOwaCspRule

$global:Asa = @{ EX01 = 'Latest: 11/1/2026 10:00:00 AM, CONTOSO\EXASA$'; EX02 = '' }
function global:Get-ClientAccessService { [CmdletBinding()] param($Identity, [switch]$IncludeAlternateServiceAccountCredentialStatus) [pscustomobject]@{ AutoDiscoverServiceInternalUri = 'https://autodiscover.contoso.com/Autodiscover/Autodiscover.xml'; AlternateServiceAccountConfiguration = $global:Asa["$Identity"] } }
$global:Spn = @{ 'http/mail.contoso.com' = @('Checking domain DC=contoso,DC=com', 'CN=EXASA,CN=Computers,DC=contoso,DC=com', '        http/mail.contoso.com', 'Existing SPN found!'); 'http/autodiscover.contoso.com' = @('Checking domain DC=contoso,DC=com', 'No such SPN found.') }
function Invoke-SetSpn { param($Spn) $global:Spn[$Spn] }
$rep = Get-AsaReport -Servers @('EX01', 'EX02') -Names @('mail.contoso.com', 'autodiscover.contoso.com')
Assert-That 'ASA: credential missing on EX02 -> FAIL; SPN on the ASA -> OK; SPN not registered -> FAIL with the setspn command' (@($rep.Rows | Where-Object { $_.Check -eq 'ASA missing' -and $_.Server -eq 'EX02' -and $_.Status -eq 'FAIL' }).Count -eq 1 -and @($rep.Rows | Where-Object { $_.Check -eq 'SPN http/mail.contoso.com' -and $_.Status -eq 'OK' }).Count -eq 1 -and @($rep.Rows | Where-Object { $_.Check -eq 'SPN http/autodiscover.contoso.com' -and $_.Detail -match 'setspn -S http/autodiscover\.contoso\.com CONTOSO\\EXASA\$' }).Count -eq 1 -and $rep.Account -eq 'CONTOSO\EXASA$')
$savedExPath = $env:ExchangeInstallPath; $env:ExchangeInstallPath = 'C:\Program Files\Microsoft\Exchange Server\V15\'
$global:Started = New-Object System.Collections.Generic.List[object]
function Start-Process { param($FilePath, $ArgumentList) $Started.Add(@{ File = $FilePath; Args = $ArgumentList }) }
$startedCmd = { if ($Started.Count) { [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String(@($Started[-1].Args)[-1])) } else { '' } }
$script:ui.DryRunCheck.IsChecked = $true; $mark = (& $logText).Length
Invoke-AsaRoll
Assert-That 'Roll ASA (dry run): command logged, nothing started' ($Started.Count -eq 0 -and (& $logText).Substring($mark) -match "\[DRY RUN\] .*RollAlternateServiceAccountPassword\.ps1' -ToEntireForest -GenerateNewPasswordFor 'CONTOSO\\EXASA\$'")
$script:ui.DryRunCheck.IsChecked = $false
Invoke-AsaRoll
$cmd = & $startedCmd
Assert-That 'Roll ASA: Exchange''s script in a new EMS window, for the whole forest' ($Started.Count -eq 1 -and $cmd -match 'Connect-ExchangeServer -auto' -and $cmd -match 'Scripts\\RollAlternateServiceAccountPassword\.ps1'' -ToEntireForest -GenerateNewPasswordFor ''CONTOSO\\EXASA\$''')
$global:Asa = @{ EX01 = ''; EX02 = '' }; $Started.Clear()
$e = $null; try { Invoke-AsaRoll } catch { $e = $_.Exception.Message }
Assert-That 'Roll ASA without an ASA: refused' ($e -match 'no ASA is configured' -and $Started.Count -eq 0)
$origSigned = ${function:Get-SignedMicrosoftScript}
function Get-SignedMicrosoftScript { param($Url, $Path) $Path }
Start-HealthChecker
$cmd = & $startedCmd
Assert-That 'Health Checker: signed script in a new EMS window for the selected servers, HTML report built and opened' ($Started.Count -eq 1 -and $cmd -match "HealthChecker\.ps1' -Server EX01,EX02 -OutputFilePath" -and $cmd -match '-BuildHtmlServersReport' -and $cmd -match 'Invoke-Item .*HealthChecker\.html')
Set-Item function:Get-SignedMicrosoftScript $origSigned
$env:ExchangeInstallPath = $savedExPath
function global:Get-ClientAccessService { [CmdletBinding()] param($Identity) [pscustomobject]@{ AutoDiscoverServiceInternalUri = 'https://autodiscover.contoso.com/Autodiscover/Autodiscover.xml' } }
foreach ($v in 'Owa', 'Ecp', 'WebServices', 'Oab', 'ActiveSync', 'Mapi') { Set-Item -Path "function:global:Get-${v}VirtualDirectory" -Value { [CmdletBinding()] param($Server, [switch]$ADPropertiesOnly) [pscustomobject]@{ InternalUrl = 'https://mail.contoso.com/x'; ExternalUrl = 'https://mail.contoso.com/x' } } }
Remove-Item function:Start-Process, function:Show-InfoBox, function:Resolve-DnsName, function:Get-ServerTlsSettings, function:Get-ServerEpSettings, function:Invoke-SetSpn
$script:ui.DryRunCheck.IsChecked = $true; Reset-MockOrg

# ---------------------------------------------------------------------------------------------
# Mail security: DANE (Cloudflare mocked), MTA-STS, TLS-RPT
# ---------------------------------------------------------------------------------------------
Reset-MockOrg; Reset-Validation; Update-ServerList; Update-Inventory
function New-TestCert([string]$Name) {
    $k = [System.Security.Cryptography.RSA]::Create(2048)
    $rq = New-Object System.Security.Cryptography.X509Certificates.CertificateRequest("CN=$Name", $k, [System.Security.Cryptography.HashAlgorithmName]::SHA256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
    $sb = New-Object System.Security.Cryptography.X509Certificates.SubjectAlternativeNameBuilder; $sb.AddDnsName($Name); $sb.AddDnsName('autodiscover.contoso.com'); $rq.CertificateExtensions.Add($sb.Build())
    $c = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 (, $rq.CreateSelfSigned([DateTimeOffset]::Now, [DateTimeOffset]::Now.AddDays(90)).RawData)
    $k.Dispose(); $c }
$oldX = New-TestCert 'mail.contoso.com'; $newX = New-TestCert 'mail.contoso.com'
$oldH = Get-Tlsa311 $oldX; $newH = Get-Tlsa311 $newX
$script:State.Validated = $true; $script:State.NewCert = $newX; $script:State.NewThumb = $newX.Thumbprint; $script:State.NewNames = @('mail.contoso.com', 'autodiscover.contoso.com')
$origRpn = ${function:Resolve-PublicName}; $origRtc = ${function:Get-RemoteTlsCertificate}
function Resolve-PublicName { param($Name, $Type) switch ("$Name|$Type") {
    'contoso.com|MX' { [pscustomobject]@{ Type = 'MX'; NameExchange = 'mail.contoso.com'; Preference = 10 } }
    'fabrikam.com|MX' { [pscustomobject]@{ Type = 'MX'; NameExchange = 'contoso-com.mail.protection.outlook.com'; Preference = 0 } }
    '_mta-sts.contoso.com|TXT' { [pscustomobject]@{ Type = 'TXT'; Strings = @('v=STSv1; id=20260101') } }
    '_smtp._tls.contoso.com|TXT' { [pscustomobject]@{ Type = 'TXT'; Strings = @('v=TLSRPTv1; rua=mailto:tls@contoso.com') } }
    'mail.contoso.com|A' { [pscustomobject]@{ Type = 'A'; IPAddress = '203.0.113.10' } } } }
$global:Served = $oldX; $global:PolErr = 'None'
function Get-RemoteTlsCertificate { param($HostName, $Port, $SniName, [switch]$StartTls, $TimeoutMs) [pscustomobject]@{ Thumbprint = $global:Served.Thumbprint; Subject = $global:Served.Subject; NotAfter = $global:Served.NotAfter; Certificate = $global:Served; PolicyErrors = $global:PolErr } }
$global:Policy = "version: STSv1`r`nmode: enforce`r`nmx: mail.contoso.com`r`nmax_age: 604800`r`n"
function Get-MtaStsPolicyText { param($Domain) $global:Policy }
$script:MockTlsa['_25._tcp.mail.contoso.com'] = @(ConvertFrom-TlsaData "3 1 1 $oldH")
$rows = Get-MailSecurityReport
$rr = { param($w, $c) @($rows | Where-Object { $_.Server -eq $w -and $_.Check -eq $c })[0] }
Assert-That 'DANE: record matches the certificate served now -> OK; new certificate without a record -> FAIL with the 3 1 1 record to publish' ((& $rr 'mail.contoso.com' 'DANE (now)').Status -eq 'OK' -and (& $rr 'mail.contoso.com' 'DANE (new certificate)').Status -eq 'FAIL' -and (& $rr 'mail.contoso.com' 'DANE (new certificate)').Detail -match "TLSA 3 1 1 $newH")
Assert-That 'MTA-STS: enforce policy covering the MX -> OK; TLS-RPT published -> OK; domain without policy -> INFO; EOP MX not treated as own' ((& $rr 'contoso.com' 'MTA-STS policy').Status -eq 'OK' -and (& $rr 'contoso.com' 'TLS-RPT').Status -eq 'OK' -and (& $rr 'fabrikam.com' 'MTA-STS').Status -eq 'INFO' -and (& $rr 'fabrikam.com' 'MX').Detail -match 'none on these servers')
$global:PolErr = 'RemoteCertificateNameMismatch'; $global:Policy = "version: STSv1`r`nmode: enforce`r`nmx: mx1.contoso.com`r`nmax_age: 604800`r`n"
$rows = Get-MailSecurityReport
Assert-That 'MTA-STS enforce: MX not in the policy and port 25 certificate not trusted for the MX name -> FAIL' ((& $rr 'contoso.com' 'MTA-STS policy').Status -eq 'FAIL' -and (& $rr 'mail.contoso.com' 'MTA-STS certificate').Status -eq 'FAIL')
$global:PolErr = 'None'
Assert-That 'MTA-STS mx patterns: *.domain covers one label only' ((Test-MtaStsMxMatch -Mx 'a.mail.protection.outlook.com' -Patterns @('*.mail.protection.outlook.com')) -and -not (Test-MtaStsMxMatch -Mx 'a.b.mail.protection.outlook.com' -Patterns @('*.mail.protection.outlook.com')))

$global:CfRecs = New-Object System.Collections.Generic.List[object]
$global:CfRecs.Add([pscustomobject]@{ id = 'r-old'; name = '_25._tcp.mail.contoso.com'; ttl = 3600; data = [pscustomobject]@{ usage = 3; selector = 1; matching_type = 1; certificate = $oldH.ToLower() } })
$global:CfRecs.Add([pscustomobject]@{ id = 'r-ca'; name = '_25._tcp.mail.contoso.com'; ttl = 3600; data = [pscustomobject]@{ usage = 2; selector = 1; matching_type = 1; certificate = 'ABCD' } })
$global:CfCalls = New-Object System.Collections.Generic.List[string]
function Invoke-CfApi { param($Path, $Method = 'GET', $Query, $Body, $Token)
    if ($Method -ne 'GET') { $global:CfCalls.Add("$Method $Path") }
    if ($Path -eq '/zones') { if ($Query.name -eq 'contoso.com') { return [pscustomobject]@{ result = @([pscustomobject]@{ id = 'z1'; name = 'contoso.com' }) } } else { return [pscustomobject]@{ result = @() } } }
    if ($Path -like '*/dnssec') { return [pscustomobject]@{ result = [pscustomobject]@{ status = 'active' } } }
    if ($Path -eq '/zones/z1/dns_records' -and $Method -eq 'GET') { return [pscustomobject]@{ result = @($global:CfRecs | Where-Object { $_.name -eq $Query.name }) } }
    if ($Method -eq 'POST') { $global:CfRecs.Add([pscustomobject]@{ id = 'r-new'; name = $Body.name; ttl = $Body.ttl; data = [pscustomobject]$Body.data }); return [pscustomobject]@{ success = $true } }
    if ($Method -eq 'DELETE') { $id = Split-Path $Path -Leaf; $global:CfRecs.Remove(@($global:CfRecs | Where-Object id -eq $id)[0]) | Out-Null; return [pscustomobject]@{ success = $true } } }
$script:ui.LeCfTokenBox.Password = 'test-token'
$script:ui.DryRunCheck.IsChecked = $true; $mark = (& $logText).Length
Invoke-DanePublish
Assert-That 'Publish TLSA (dry run): logged, nothing sent to Cloudflare' ($global:CfCalls.Count -eq 0 -and (& $logText).Substring($mark) -match "\[DRY RUN\] Cloudflare POST /zones/z1/dns_records  _25\._tcp\.mail\.contoso\.com TLSA 3 1 1 $newH")
$script:ui.DryRunCheck.IsChecked = $false
Invoke-DanePublish
$pub = @($global:CfRecs | Where-Object id -eq 'r-new')
Assert-That 'Publish TLSA: 3 1 1 record of the new certificate added, existing records kept' ($global:CfCalls.Count -eq 1 -and $pub.Count -eq 1 -and $pub[0].data.certificate -eq $newH.ToLower() -and $global:CfRecs.Count -eq 3)
$global:CfCalls.Clear(); Invoke-DanePublish
Assert-That 'Publish TLSA again: already published -> nothing sent' ($global:CfCalls.Count -eq 0)
$global:Shown = $null
function Show-InfoBox { param($Message, $Title, $Icon) $global:Shown = @{ Message = $Message; Icon = $Icon; Title = $Title } }
Invoke-DaneCleanup
Assert-That 'Remove old TLSA before the swap: the records of the served and the new certificate are both kept' ($global:CfCalls.Count -eq 0 -and $global:CfRecs.Count -eq 3)
$global:Served = $newX
Invoke-DaneCleanup
Assert-That 'Remove old TLSA after the swap: only the old 3 1 1 record is deleted, the CA record (2 1 1) stays, rollback logged' ($global:CfCalls.Count -eq 1 -and $global:CfCalls[0] -eq 'DELETE /zones/z1/dns_records/r-old' -and @($global:CfRecs | Where-Object id -eq 'r-ca').Count -eq 1 -and (& $logText) -match "Rollback: re-create _25\._tcp\.mail\.contoso\.com TLSA 3 1 1 $($oldH.ToLower())")
$global:Served = $oldX; $global:CfCalls.Clear()
Invoke-DaneCleanup
Assert-That 'Remove old TLSA: the served certificate has no record -> nothing removed' ($global:CfCalls.Count -eq 0)

$script:ui.MtaStsReportBox.Text = 'tls-reports@contoso.com'; $script:ui.MtaStsEnforceCheck.IsChecked = $false
New-MtaStsFiles
$md = Get-ChildItem -LiteralPath $tmp -Directory -Filter 'MtaSts_*' | Select-Object -First 1
$polC = [IO.File]::ReadAllText((Join-Path $md.FullName 'contoso.com\.well-known\mta-sts.txt')); $polF = [IO.File]::ReadAllText((Join-Path $md.FullName 'fabrikam.com\.well-known\mta-sts.txt'))
$readme = Get-Content -LiteralPath (Join-Path $md.FullName 'README-DNS.txt') -Raw
Assert-That 'MTA-STS files: policy per domain with CRLF, mode testing, MX lines (EOP as *.mail.protection.outlook.com), DNS records with TLS-RPT' ($polC -eq "version: STSv1`r`nmode: testing`r`nmx: mail.contoso.com`r`nmax_age: 86400`r`n" -and $polF -match 'mx: \*\.mail\.protection\.outlook\.com' -and $readme -match '_mta-sts\.contoso\.com\s+TXT\s+"v=STSv1; id=\d{14}"' -and $readme -match '_smtp\._tls\.fabrikam\.com\s+TXT\s+"v=TLSRPTv1; rua=mailto:tls-reports@contoso\.com"')
$script:ui.LeCfTokenBox.Password = ''
Remove-Item function:Invoke-CfApi, function:Get-MtaStsPolicyText
# Cloudflare token: saved as soon as "Remember" is ticked (before: only after a successful test), so it survives the restart of a self-update
Remove-Item -LiteralPath $script:CfTokenFile -ErrorAction SilentlyContinue
$script:ui.LeCfTokenBox.Password = 'cf-secret-1'; $script:ui.LeCfRememberCheck.IsChecked = $true
$script:ui.LeCfTokenBox.Password = ''; $script:ui.LeCfRememberCheck.IsChecked = $false; $saved1 = Test-Path -LiteralPath $script:CfTokenFile
$script:ui.LeCfTokenBox.Password = 'cf-secret-1'; $script:ui.LeCfRememberCheck.IsChecked = $true; $script:ui.LeCfTokenBox.Password = ''
Restore-CfToken
Assert-That 'Cloudflare token: saved when "Remember" is ticked, restored after a restart, removed when unticked' (-not $saved1 -and $script:ui.LeCfTokenBox.Password -eq 'cf-secret-1' -and $script:ui.LeCfRememberCheck.IsChecked -and (Get-Content -LiteralPath $script:CfTokenFile -Raw) -notmatch 'cf-secret')
$script:ui.LeCfRememberCheck.IsChecked = $false; $script:ui.LeCfTokenBox.Password = ''
Set-Item function:Resolve-PublicName $origRpn; Set-Item function:Get-RemoteTlsCertificate $origRtc
$script:MockTlsa = @{}

# ---------------------------------------------------------------------------------------------
# Graph API flow readiness and free/busy test
# ---------------------------------------------------------------------------------------------
$script:ui.DryRunCheck.IsChecked = $true; Reset-MockOrg; Update-ServerList; Update-Inventory
$global:Evo = @([pscustomobject]@{ Name = 'EvoSts - 1234'; Realm = 'tenant-guid'; ApplicationIdentifier = $appId; AuthMetadataUrl = 'https://login.windows.net/tenant-guid/federationmetadata/2007-06/federationmetadata.xml' })
$global:Ovr = @([pscustomobject]@{ Name = 'EnableExchangeHybrid3PAppFeature'; ComponentName = 'Global'; SectionName = 'ExchangeOnpremAsThirdPartyAppId'; Parameters = @('Enabled=true'); Server = $null })
$global:OAuth = [pscustomobject]@{ ResultType = 'Success'; Detail = [pscustomobject]@{ FullId = "L:$appId-AS:x" } }
$global:FileBuilds = @{ EX01 = '15.2.2562.41'; EX02 = '15.2.2562.17' }
function Get-ExchangeFileBuild { param($Server) [version]$global:FileBuilds[$Server] }
function Get-AllInOneBlockers { }
$g = Get-GraphFlowStatus
Assert-That 'Graph: a server below 15.2.2562.41 -> not ready (FAIL for EX02 only)' (-not $g.Ready -and @($g.Rows | Where-Object { $_.Check -eq 'Build for Graph' -and $_.Status -eq 'FAIL' }).Count -eq 1 -and @($g.Rows | Where-Object { $_.Server -eq 'EX02' -and $_.Status -eq 'FAIL' }).Count -eq 1)
$e = $null; try { Invoke-GraphEnable } catch { $e = $_.Exception.Message }
Assert-That 'Enable Graph flow while not ready: refused' ($e -match 'Not ready for the Graph API flow' -and $e -match 'EX02')
$global:FileBuilds.EX02 = '15.2.2562.45'
$g = Get-GraphFlowStatus
Assert-That 'Graph: dedicated app + all servers 15.2.2562.41+ + Global cloud -> ready, not yet enabled' ($g.Ready -and -not $g.Enabled)
$savedExPath = $env:ExchangeInstallPath; $env:ExchangeInstallPath = 'C:\Program Files\Microsoft\Exchange Server\V15\'
$global:Started = New-Object System.Collections.Generic.List[object]
function Start-Process { param($FilePath, $ArgumentList) $Started.Add(@{ File = $FilePath; Args = $ArgumentList }) }
$origGetScript = ${function:Get-HybridAppScript}
function Get-HybridAppScript { Join-Path $tmp 'hybridapp\ConfigureExchangeHybridApplication.ps1' }
$mark = (& $logText).Length
Invoke-GraphEnable
Assert-That 'Enable Graph flow (dry run): logged, nothing started' ($Started.Count -eq 0 -and (& $logText).Substring($mark) -match '\[DRY RUN\] .*-FullyConfigureExchangeHybridApplication')
$script:ui.DryRunCheck.IsChecked = $false
Invoke-GraphEnable
$cmd = if ($Started.Count) { [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String(@($Started[-1].Args)[-1])) } else { '' }
Assert-That 'Enable Graph flow: Microsoft''s all-in-one script in a new EMS window' ($Started.Count -eq 1 -and $cmd -match 'Connect-ExchangeServer' -and $cmd -match '-FullyConfigureExchangeHybridApplication')
$global:Ovr += [pscustomobject]@{ Name = 'EnableRouteThroughMSGraphFeature'; ComponentName = 'SettingOverride'; SectionName = 'RouteThroughMSGraph'; Parameters = @('Enabled=true'); Server = $null }
$Started.Clear(); $global:Shown = $null
Invoke-GraphEnable
Assert-That 'Graph flow already enabled: nothing started' ($Started.Count -eq 0 -and $global:Shown.Message -match 'already enabled' -and (Get-GraphFlowStatus).Enabled)
$global:Evo[0].AuthMetadataUrl = 'https://login.chinacloudapi.cn/tenant-guid/federationmetadata/2007-06/federationmetadata.xml'
Assert-That 'Graph: 21Vianet cloud -> not ready' (-not (Get-GraphFlowStatus).Ready)
$global:Evo[0].AuthMetadataUrl = 'https://login.windows.net/tenant-guid/federationmetadata/2007-06/federationmetadata.xml'

$global:Ioc = @([pscustomobject]@{ Name = 'HybridIOC - 1234'; Enabled = $true; TargetAddressDomains = @('contoso.mail.onmicrosoft.com'); DiscoveryEndpoint = 'https://autodiscover-s.outlook.com/autodiscover/autodiscover.svc' })
function global:Get-IntraOrganizationConnector { [CmdletBinding()] param() $global:Ioc }
function global:Get-OrganizationRelationship { [CmdletBinding()] param() [pscustomobject]@{ Name = 'O365 to On-premises - 1234'; Enabled = $true; DomainNames = @('contoso.mail.onmicrosoft.com'); FreeBusyAccessEnabled = $true; FreeBusyAccessLevel = 'LimitedDetails'; TargetSharingEpr = $null } }
function Test-HttpsReachable { param($Url) $true }
$origRpn2 = ${function:Resolve-PublicName}; $origExoOn = ${function:Test-ExoConnected}
function Resolve-PublicName { param($Name, $Type) if ("$Name|$Type" -eq 'mail.contoso.com|A') { [pscustomobject]@{ Type = 'A'; IPAddress = '203.0.113.10' } } }
$global:ExoOn = $false
function Test-ExoConnected { $global:ExoOn }
$rows = Get-FreeBusyReport
$fr = { param($w, $c) @($rows | Where-Object { $_.Server -eq $w -and $_.Check -like $c })[0] }
Assert-That 'free/busy: dedicated app + OAuth, IOC enabled and reachable, EWS URL in public DNS -> OK; cloud side not checked without sign-in' ((& $fr 'on-premises' 'Hybrid app / OAuth').Status -eq 'OK' -and (& $fr 'on-premises' 'IOC *').Status -eq 'OK' -and (& $fr 'on-premises' 'EWS ExternalUrl').Status -eq 'OK' -and (& $fr 'Exchange Online' 'Exchange Online side').Status -eq 'INFO')
$global:Ioc = @()
$global:ExoOn = $true
function global:Get-CloudIntraOrganizationConnector { [CmdletBinding()] param() [pscustomobject]@{ Name = 'HybridIOC - 5678'; Enabled = $false; TargetAddressDomains = @('contoso.com'); DiscoveryEndpoint = 'https://mail.contoso.com/autodiscover/autodiscover.svc' } }
function global:Get-CloudMailbox { [CmdletBinding()] param($ResultSize, $RecipientTypeDetails) [pscustomobject]@{ PrimarySmtpAddress = 'cloud@contoso.com' } }
function global:Test-CloudOAuthConnectivity { [CmdletBinding()] param($Service, $TargetUri, $Mailbox) $global:CloudOAuthArgs = "$Service $TargetUri $Mailbox"; [pscustomobject]@{ ResultType = 'Error' } }
$rows = Get-FreeBusyReport
Assert-That 'free/busy: no IOC on-premises -> FAIL; cloud IOC disabled and cloud OAuth test failing -> FAIL (signed in)' ((& $fr 'on-premises' 'IntraOrganizationConnector').Status -eq 'FAIL' -and (& $fr 'Exchange Online' 'IOC *').Status -eq 'FAIL' -and (& $fr 'Exchange Online' 'OAuth to on-premises').Status -eq 'FAIL' -and $global:CloudOAuthArgs -eq 'EWS https://mail.contoso.com/x cloud@contoso.com')
Set-Item function:Resolve-PublicName $origRpn2; Set-Item function:Test-ExoConnected $origExoOn
Remove-Item function:global:Get-CloudIntraOrganizationConnector, function:global:Get-CloudMailbox, function:global:Test-CloudOAuthConnectivity
Set-Item function:Get-HybridAppScript $origGetScript
$env:ExchangeInstallPath = $savedExPath
Remove-Item function:Start-Process, function:Show-InfoBox, function:Test-HttpsReachable, function:Get-AllInOneBlockers, function:Get-ExchangeFileBuild
$global:Evo = @(); $global:Ovr = @(); $script:ui.DryRunCheck.IsChecked = $true; Reset-MockOrg

# ---------------------------------------------------------------------------------------------
# Tab 7: cloud mailboxes without an on-premises object (Exchange Online, Graph and the sync server mocked)
# ---------------------------------------------------------------------------------------------
$origCx = ${function:Connect-ExoSession}; $origUpn = ${function:Get-OnPremUpnSuffixes}
function Connect-ExoSession { }
function Get-OnPremUpnSuffixes { @('contoso.com', 'contoso.local') }
function global:Get-AcceptedDomain { foreach ($d in 'contoso.com', 'fabrikam.com', 'contoso.mail.onmicrosoft.com') { [pscustomobject]@{ DomainName = $d; DomainType = 'Authoritative'; Default = ($d -eq 'contoso.com') } } }
$g = @{ Anna = 'aaaaaaaa-1111-1111-1111-111111111111'; Arch = 'abababab-1111-1111-1111-111111111111'; Bob = 'bbbbbbbb-2222-2222-2222-222222222222'; Carl = 'cccccccc-3333-3333-3333-333333333333'; Dora = 'dddddddd-4444-4444-4444-444444444444'; Eve = 'eeeeeeee-5555-5555-5555-555555555555'; Shared = '5a5a5a5a-6666-6666-6666-666666666666'; Fred = 'f0f0f0f0-7777-7777-7777-777777777777'; Gina = '9a9a9a9a-8888-8888-8888-888888888888'; Hank = 'abcdabcd-9999-9999-9999-999999999999'; Ivan = '1e1e1e1e-aaaa-aaaa-aaaa-aaaaaaaaaaaa'; IvanAd = '2d2d2d2d-bbbb-bbbb-bbbb-bbbbbbbbbbbb'; FredAd = '3c3c3c3c-cccc-cccc-cccc-cccccccccccc'; Jill = '4b4b4b4b-dddd-dddd-dddd-dddddddddddd'; Ken = '5f5f5f5f-eeee-eeee-eeee-eeeeeeeeeeee' }
function New-CloudMbx($Name, $Alias, $Upn, $Type, $Guid, [string[]]$Extra = @(), $Arch = '', $ArchStatus = 'None', [switch]$Synced) {
    [pscustomobject]@{ Name = $Name; DisplayName = "$Name (Cloud)"; Alias = $Alias; UserPrincipalName = $Upn; PrimarySmtpAddress = $Upn; RecipientTypeDetails = $Type; ExchangeGuid = $Guid
        ArchiveGuid = $Arch; ArchiveStatus = $ArchStatus; IsDirSynced = [bool]$Synced; LegacyExchangeDN = "/o=ExchangeLabs/ou=Exchange Administrative Group (FYDIBOHF23SPDLT)/cn=Recipients/cn=$Alias"
        EmailAddresses = @("SMTP:$Upn", "smtp:$Alias@contoso.onmicrosoft.com") + $Extra }
}
function Reset-CloudOrg {
    $global:CloudMbx = @(
        (New-CloudMbx 'Anna Smith' 'anna' 'anna@contoso.com' 'UserMailbox' $g.Anna @('smtp:a.smith@fabrikam.com', 'SPO:SPO_x@SPO_y', 'SIP:anna@contoso.com', 'X500:/o=Old/cn=anna') $g.Arch 'Active'),
        (New-CloudMbx 'Bob Jones' 'bob' 'bob@contoso.com' 'UserMailbox' $g.Bob),
        (New-CloudMbx 'Carl Admin' 'carl' 'carl@contoso.com' 'UserMailbox' $g.Carl),
        (New-CloudMbx 'Dora Old' 'dora' 'dora@contoso.com' 'UserMailbox' $g.Dora @('smtp:dora@contoso.mail.onmicrosoft.com')),
        (New-CloudMbx 'Eve Other' 'eve' 'eve@other.org' 'UserMailbox' $g.Eve),
        (New-CloudMbx 'Info' 'info' 'info@contoso.com' 'SharedMailbox' $g.Shared),
        (New-CloudMbx 'Ivan Petrov' 'ivan' 'ivan@contoso.com' 'UserMailbox' $g.Ivan),
        (New-CloudMbx 'Jill Mail' 'jill' 'jill@contoso.com' 'UserMailbox' $g.Jill),
        (New-CloudMbx 'Ken Both' 'ken' 'ken@contoso.com' 'UserMailbox' $g.Ken),
        (New-CloudMbx 'Fred Synced' 'fred' 'fred@contoso.com' 'UserMailbox' $g.Fred @('smtp:fred@contoso.mail.onmicrosoft.com') -Synced),
        (New-CloudMbx 'Gina Done' 'gina' 'gina@contoso.com' 'UserMailbox' $g.Gina -Synced),
        (New-CloudMbx 'Hank Twice' 'hank' 'hank@contoso.com' 'UserMailbox' $g.Hank -Synced))
    $global:Entra = @{
        'anna@contoso.com' = @{ id = 'u-anna'; onPremisesImmutableId = $null; onPremisesSyncEnabled = $null; roles = @() }
        'bob@contoso.com'  = @{ id = 'u-bob'; onPremisesImmutableId = $null; onPremisesSyncEnabled = $null; roles = @() }
        'carl@contoso.com' = @{ id = 'u-carl'; onPremisesImmutableId = $null; onPremisesSyncEnabled = $null; roles = @('Exchange Administrator') }
        'dora@contoso.com' = @{ id = 'u-dora'; onPremisesImmutableId = 'T2xkQW5jaG9yPT0='; onPremisesSyncEnabled = $null; roles = @() }
        'eve@other.org'    = @{ id = 'u-eve'; onPremisesImmutableId = $null; onPremisesSyncEnabled = $null; roles = @() }
        'info@contoso.com' = @{ id = 'u-info'; onPremisesImmutableId = $null; onPremisesSyncEnabled = $null; roles = @() }
        'ivan@contoso.com' = @{ id = 'u-ivan'; onPremisesImmutableId = $null; onPremisesSyncEnabled = $null; roles = @() }
        'jill@contoso.com' = @{ id = 'u-jill'; onPremisesImmutableId = $null; onPremisesSyncEnabled = $null; roles = @() }
        'ken@contoso.com'  = @{ id = 'u-ken'; onPremisesImmutableId = $null; onPremisesSyncEnabled = $null; roles = @() } }
    $global:OnPremUsers = @(
        [pscustomobject]@{ Name = 'Ivan Petrov'; UserPrincipalName = 'ivan@contoso.local'; WindowsEmailAddress = 'ivan@contoso.com'; SamAccountName = 'ipetrov'; RecipientTypeDetails = 'User'; DistinguishedName = 'CN=Ivan Petrov,OU=Lab,DC=contoso,DC=local'; Guid = $g.IvanAd; FirstName = 'Ivan'; Title = 'Engineer'; Department = '' },
        [pscustomobject]@{ Name = 'Jill Mail'; UserPrincipalName = 'jill@contoso.com'; WindowsEmailAddress = 'jill@contoso.com'; SamAccountName = 'jill'; RecipientTypeDetails = 'MailUser'; DistinguishedName = 'CN=Jill Mail,OU=Staff,DC=contoso,DC=local'; Guid = 'a1a1a1a1-0000-0000-0000-000000000001' },
        [pscustomobject]@{ Name = 'Ken Both'; UserPrincipalName = 'ken@contoso.com'; WindowsEmailAddress = 'ken@contoso.com'; SamAccountName = 'ken'; RecipientTypeDetails = 'UserMailbox'; DistinguishedName = 'CN=Ken Both,OU=Staff,DC=contoso,DC=local'; Guid = 'a1a1a1a1-0000-0000-0000-000000000002' },
        [pscustomobject]@{ Name = 'Fred Synced'; UserPrincipalName = 'fred@contoso.com'; WindowsEmailAddress = ''; SamAccountName = 'fred'; RecipientTypeDetails = 'User'; DistinguishedName = 'CN=Fred Synced,OU=Staff,DC=contoso,DC=local'; Guid = $g.FredAd },
        [pscustomobject]@{ Name = 'Hank Twice'; UserPrincipalName = 'hank@contoso.com'; WindowsEmailAddress = 'hank@contoso.com'; SamAccountName = 'hank'; RecipientTypeDetails = 'UserMailbox'; DistinguishedName = 'CN=Hank Twice,OU=Staff,DC=contoso,DC=local'; Guid = 'a1a1a1a1-0000-0000-0000-000000000003' })
    $global:AdFacts = @{
        $g.IvanAd = [pscustomobject]@{ Dn = 'CN=Ivan Petrov,OU=Lab,DC=contoso,DC=local'; ObjectGuid = $g.IvanAd; ConsistencyGuid = ''; MemberOf = @() }
        $g.FredAd = [pscustomobject]@{ Dn = 'CN=Fred Synced,OU=Staff,DC=contoso,DC=local'; ObjectGuid = $g.FredAd; ConsistencyGuid = ''; MemberOf = @() } }
    $global:CsContainers = @('OU=Staff,DC=contoso,DC=local'); $global:CsGroups = @(); $global:CsResult = '{"result":"Success","details":{}}'; $global:OnDemand = $null
    $global:AdMoves = @(); $global:AdGroupAdds = @()
    $global:EntraExtra = @()
    $global:Features = @{ blockSoftMatchEnabled = $false; blockCloudObjectTakeoverThroughHardMatchEnabled = $false }
    $global:OnPremRecipients = @([pscustomobject]@{ Name = 'Bob Jones (routing)'; RecipientTypeDetails = 'MailContact'; Addresses = @('bob@contoso.com') })
    $global:RemoteMbx = @{ 'gina@contoso.com' = [pscustomobject]@{ UserPrincipalName = 'gina@contoso.com'; ExchangeGuid = $g.Gina; Guid = 'a1a1a1a1-0000-0000-0000-000000000004' } }; $global:Patches = @(); $global:SetRemoteFail = $false
    $global:SyncInfo = [pscustomobject]@{ Staging = $false; CycleEnabled = $true; NextSyncUtc = (Get-Date).AddMinutes(25); Anchor = 'mS-DS-ConsistencyGuid'
        Partitions = @([pscustomobject]@{ Name = 'DC=contoso,DC=local'; Include = @('OU=Staff,DC=contoso,DC=local'); Exclude = @('OU=NoSync,OU=Staff,DC=contoso,DC=local') }) }
}
function global:Get-CloudMailbox { [CmdletBinding()] param($Identity, $ResultSize, $Filter, $RecipientTypeDetails)
    if ($Identity) { $CloudMbx | Where-Object { $_.PrimarySmtpAddress -eq $Identity } }
    else { $global:CloudFilters += $Filter; $want = $Filter -eq 'IsDirSynced -eq $true'; $CloudMbx | Where-Object { [bool]$_.IsDirSynced -eq $want } } }
function global:Get-CloudUser { [CmdletBinding()] param($Identity) [pscustomobject]@{ FirstName = 'Anna'; LastName = 'Smith'; Title = 'Buyer'; Department = 'Sales'; City = 'Springfield'; Phone = '' } }
function global:Get-Recipient { [CmdletBinding()] param($Filter, $ResultSize) foreach ($r in $OnPremRecipients) { foreach ($a in $r.Addresses) { if ($Filter -eq "EmailAddresses -eq 'smtp:$a'") { $r } } } }
function global:Get-User { [CmdletBinding()] param($Identity, $Filter, $ResultSize)
    if ($Filter -match "^(\w+) -eq '(.*)'$") { $prop = $Matches[1]; $val = $Matches[2] -replace "''", "'"; $OnPremUsers | Where-Object { $val -and "$($_.$prop)" -eq $val } } }
function global:Enable-RemoteMailbox { [CmdletBinding()] param($Identity, $Alias, $PrimarySmtpAddress, $RemoteRoutingAddress, $DisplayName, $DomainController, [switch]$Shared, [switch]$Room, [switch]$Equipment)
    $global:EnRm = $PSBoundParameters; $Calls.Add("Enable-RemoteMailbox $Identity"); [pscustomobject]@{ DistinguishedName = $Identity; OriginatingServer = 'DC02.contoso.local' } }
function Get-AdUserFacts { param([string]$Guid) if ($global:AdFacts.ContainsKey($Guid)) { $global:AdFacts[$Guid] } else { throw "AD object $Guid not found (mock)." } }
function Move-AdObjectToOu { param([string]$Dn, [string]$OuDn) $global:AdMoves += "$Dn -> $OuDn"; $Calls.Add("Move $Dn") }
function Add-AdGroupMemberDn { param([string]$GroupDn, [string]$MemberDn) $global:AdGroupAdds += "$MemberDn -> $GroupDn"; $Calls.Add("AddGroup $MemberDn") }
function global:Get-OrganizationalUnit { [CmdletBinding()] param($Identity, [switch]$SingleNodeOnly)
    $dn = switch ($Identity) { 'contoso.local/Staff' { 'OU=Staff,DC=contoso,DC=local' } 'contoso.local/Staff/NoSync' { 'OU=NoSync,OU=Staff,DC=contoso,DC=local' } default { throw "OU $Identity not found" } }
    [pscustomobject]@{ DistinguishedName = $dn } }
function global:New-RemoteMailbox { [CmdletBinding()] param($Name, $Alias, $UserPrincipalName, $SamAccountName, $PrimarySmtpAddress, $RemoteRoutingAddress, $OnPremisesOrganizationalUnit, $DisplayName, $FirstName, $LastName, $Password, [switch]$Shared, [switch]$Room, [switch]$Equipment, [switch]$ResetPasswordOnNextLogon)
    $global:NewRm = $PSBoundParameters; $Calls.Add("New-RemoteMailbox $UserPrincipalName")
    [pscustomobject]@{ DistinguishedName = "CN=$Name,$OnPremisesOrganizationalUnit"; Guid = '0f0f0f0f-1234-4321-abcd-0123456789ab'; OriginatingServer = 'DC01.contoso.local' } }
function global:Set-RemoteMailbox { [CmdletBinding()] param($Identity, $ExchangeGuid, $ArchiveGuid, $EmailAddressPolicyEnabled, $EmailAddresses, $DomainController)
    if ($SetRemoteFail) { throw 'The operation could not be performed (mock).' }
    $global:SetRm = $PSBoundParameters; $Calls.Add("Set-RemoteMailbox $Identity") }
function global:Set-User { [CmdletBinding()] param($Identity, $FirstName, $LastName, $Initials, $Title, $Department, $Company, $Office, $Phone, $MobilePhone, $Fax, $StreetAddress, $City, $StateOrProvince, $PostalCode, $CountryOrRegion, $DomainController) $global:SetUsr = $PSBoundParameters; $Calls.Add("Set-User $Identity") }
function global:Get-RemoteMailbox { [CmdletBinding()] param($Identity, $ResultSize) if ($ResultSize) { $RemoteMbx.Values } elseif ($RemoteMbx.ContainsKey($Identity)) { $RemoteMbx[$Identity] } }
function Get-SyncServerInfo { param($Server) $global:SyncInfo }
function Connect-GraphSession { param($Scopes) $global:GraphScopes = $Scopes }
function Test-GraphConnected { $true }
function Invoke-Graph { param([string]$Uri, [string]$Method = 'GET', $Body)
    if ($Method -eq 'PATCH') { $id = ($Uri -split '/')[-1]; $global:Patches += "$id=$($Body.onPremisesImmutableId)"; foreach ($k in @($global:Entra.Keys)) { if ($global:Entra[$k].id -eq $id) { $global:Entra[$k].onPremisesImmutableId = $Body.onPremisesImmutableId } }; return }
    if ($Uri -like '*/provisionOnDemand') { $global:OnDemand = @{ Uri = $Uri; Body = $Body }; return [pscustomobject]@{ key = $global:CsResult } }
    if ($Uri -like "*servicePrincipals?*applicationTemplateId eq '1a4721b3-e57f-4451-ae87-ef078703ec94'*") { return [pscustomobject]@{ value = @([pscustomobject]@{ id = 'sp-1'; displayName = 'contoso.local' }) } }
    if ($Uri -like '*/servicePrincipals/sp-1/synchronization/jobs') { return [pscustomobject]@{ value = @([pscustomobject]@{ id = 'AD2AADProvisioning.abc'; templateId = 'AD2AADProvisioning'; schedule = [pscustomobject]@{ state = 'Active' }; status = [pscustomobject]@{ code = 'Active'; quarantine = $null } }) } }
    if ($Uri -like '*/beta/servicePrincipals/sp-1/synchronization/jobs/AD2AADProvisioning.abc/schema') { return [pscustomobject]@{ synchronizationRules = @([pscustomobject]@{ id = 'rule-1'; objectMappings = @([pscustomobject]@{ sourceObjectName = 'user' }); containerFilter = [pscustomobject]@{ includedContainers = $global:CsContainers }; groupFilter = [pscustomobject]@{ includedGroups = $global:CsGroups } }) } }
    if ($Uri -like '*/directory/onPremisesSynchronization') { return [pscustomobject]@{ value = @([pscustomobject]@{ features = [pscustomobject]$Features }) } }
    if ($Uri -match "onPremisesImmutableId eq '([^']+)'") { $a = [uri]::UnescapeDataString($Matches[1]); return [pscustomobject]@{ value = @(@($global:Entra.Values) + @($EntraExtra) | Where-Object { $_.onPremisesImmutableId -eq $a } | ForEach-Object { [pscustomobject]@{ id = $_.id; userPrincipalName = $_.upn } }) } }
    if ($Uri -match "principalId eq '([^']+)'") {
        $pid2 = $Matches[1]
        if ($Uri -like '*roleEligibilitySchedules*') { throw 'needs P2 (mock)' }
        $u = @($global:Entra.Values | Where-Object { $_.id -eq $pid2 })[0]
        return [pscustomobject]@{ value = @($u.roles | ForEach-Object { [pscustomobject]@{ roleDefinition = [pscustomobject]@{ displayName = $_ } } }) } }
    if ($Uri -match '/users/([^?]+)\?') { $k = [uri]::UnescapeDataString($Matches[1]); $e = $global:Entra[$k]; return [pscustomobject]@{ id = $e.id; userPrincipalName = $k; onPremisesImmutableId = $e.onPremisesImmutableId; onPremisesSyncEnabled = $e.onPremisesSyncEnabled } }
    throw "unexpected Graph call $Method $Uri" }
function Select-CloudRow([string[]]$Smtp) { $script:ui.CloudGrid.SelectedItems.Clear(); foreach ($rv in @($script:ui.CloudGrid.ItemsSource)) { if ($Smtp -contains "$($rv['PrimarySmtpAddress'])") { [void]$script:ui.CloudGrid.SelectedItems.Add($rv) } } }
$cr = { param($s) @($script:CloudRows | Where-Object PrimarySmtpAddress -eq $s)[0] }

Reset-CloudOrg
$parts = $SyncInfo.Partitions
Assert-That 'cloud: OU scope - inside an included container = in scope; excluded child = out; other OU = out; other domain = unknown' ((Test-OuInSyncScope 'OU=Sales,OU=Staff,DC=contoso,DC=local' $parts) -eq $true -and (Test-OuInSyncScope 'OU=NoSync,OU=Staff,DC=contoso,DC=local' $parts) -eq $false -and (Test-OuInSyncScope 'OU=Lab,DC=contoso,DC=local' $parts) -eq $false -and $null -eq (Test-OuInSyncScope 'OU=X,DC=fabrikam,DC=com' $parts))
$addr = @(Get-CloudLinkAddresses -Mailbox $CloudMbx[0] -RemoteRouting 'anna@contoso.mail.onmicrosoft.com')
Assert-That 'cloud: addresses - primary first, aliases, SIP and X500 kept, tenant onmicrosoft.com and SPO dropped, routing address and LegacyExchangeDN X500 added' ($addr[0] -ceq 'SMTP:anna@contoso.com' -and $addr -contains 'smtp:a.smith@fabrikam.com' -and $addr -contains 'SIP:anna@contoso.com' -and $addr -contains 'X500:/o=Old/cn=anna' -and -not ($addr -match 'contoso\.onmicrosoft\.com|SPO:') -and $addr -contains 'smtp:anna@contoso.mail.onmicrosoft.com' -and $addr -match '^X500:/o=ExchangeLabs' -and @($addr -cmatch '^SMTP:').Count -eq 1)
Assert-That 'cloud: source anchor = Base64 of the objectGUID bytes' ((ConvertTo-SourceAnchor ([guid]'0f0f0f0f-1234-4321-abcd-0123456789ab')) -eq [Convert]::ToBase64String(([guid]'0f0f0f0f-1234-4321-abcd-0123456789ab').ToByteArray()))

$script:ui.SyncServerBox.Text = 'SYNC01'; $script:ui.CloudGraphCheck.IsChecked = $true; $script:ui.CloudEngineCombo.SelectedIndex = 0; $Calls.Clear(); $global:CloudFilters = @()
Find-CloudOnlyMailboxes
Assert-That 'cloud find: cloud-only mailboxes plus synced ones without an on-premises remote mailbox (the one that has one is skipped), read-only' ($CloudFilters -contains 'IsDirSynced -eq $false' -and $CloudFilters -contains 'IsDirSynced -eq $true' -and $script:CloudRows.Count -eq 11 -and -not (& $cr 'gina@contoso.com') -and $Calls.Count -eq 0)
Assert-That 'cloud find: no AD user -> New AD user' ((& $cr 'anna@contoso.com').OnPremises -eq 'New AD user')
$iv = & $cr 'ivan@contoso.com'
Assert-That 'cloud find: AD user found by its mail attribute -> Existing AD user, Ready (soft match), warns about the different UPN and that it is outside the sync scope' ($iv.Kind -eq 'Existing' -and $iv.Status -eq 'Ready (soft match)' -and $iv.OnPremDn -eq 'CN=Ivan Petrov,OU=Lab,DC=contoso,DC=local' -and $iv.Notes -match 'UPN is ivan@contoso\.local' -and $iv.Notes -match 'outside the sync scope')
Assert-That 'cloud find: existing AD user - hard match anchor = its objectGUID (no mS-DS-ConsistencyGuid)' ($iv.Anchor -eq (ConvertTo-SourceAnchor ([guid]$g.IvanAd)))
Assert-That 'cloud find: on-premises mail user -> Blocked, says Disable-MailUser first' ((& $cr 'jill@contoso.com').Status -eq 'Blocked' -and (& $cr 'jill@contoso.com').Notes -match 'Disable-MailUser')
Assert-That 'cloud find: on-premises mailbox as well -> Blocked (mailbox in both places)' ((& $cr 'ken@contoso.com').Status -eq 'Blocked' -and (& $cr 'ken@contoso.com').Notes -match 'both places')
Assert-That 'cloud find: synced user never mail-enabled on-premises -> Ready (already synced)' ((& $cr 'fred@contoso.com').Status -eq 'Ready (already synced)' -and (& $cr 'fred@contoso.com').OnPremises -eq 'Synced, no on-prem object' -and (& $cr 'fred@contoso.com').OnPremDn -eq 'CN=Fred Synced,OU=Staff,DC=contoso,DC=local')
Assert-That 'cloud find: synced user with an on-premises mailbox -> Blocked (both places)' ((& $cr 'hank@contoso.com').Status -eq 'Blocked' -and (& $cr 'hank@contoso.com').Notes -match 'both places')
$global:EntraExtra = @(@{ id = 'u-ivan-ad'; upn = 'ivan@contoso.onmicrosoft.com'; onPremisesImmutableId = (ConvertTo-SourceAnchor ([guid]$g.IvanAd)) })
Find-CloudOnlyMailboxes
Assert-That 'cloud find: existing AD user already synced as a second Entra user (anchor search URL-encoded) -> Blocked' ((& $cr 'ivan@contoso.com').Status -eq 'Blocked' -and (& $cr 'ivan@contoso.com').Notes -match 'SECOND user ivan@contoso\.onmicrosoft\.com')
$global:EntraExtra = @()
$ctxC = @{ Engine = 'Connect'; Sync = $SyncInfo }; $cgF = [pscustomobject]@{ ObjectGuid = $g.IvanAd; ConsistencyGuid = $g.Ivan }
Assert-That 'cloud anchor: mS-DS-ConsistencyGuid when set; objectGUID when the sync server anchors on objectGUID; Cloud Sync uses mS-DS-ConsistencyGuid' ((Get-SourceAnchorFor $cgF $ctxC) -eq (ConvertTo-SourceAnchor ([guid]$g.Ivan)) -and (Get-SourceAnchorFor $cgF @{ Engine = 'Connect'; Sync = [pscustomobject]@{ Anchor = 'objectGUID' } }) -eq (ConvertTo-SourceAnchor ([guid]$g.IvanAd)) -and (Get-SourceAnchorFor $cgF @{ Engine = 'Cloud' }) -eq (ConvertTo-SourceAnchor ([guid]$g.Ivan)))
$st = Get-CloudScopeStep -ContainerDn 'OU=Lab,DC=contoso,DC=local' -Ctx $ctxC -Existing
$e = $null; try { [void](Get-CloudScopeStep -ContainerDn 'OU=Lab,DC=contoso,DC=local' -TargetOu 'OU=NoSync,OU=Staff,DC=contoso,DC=local' -Ctx $ctxC -Existing) } catch { $e = $_.Exception.Message }
Assert-That 'cloud scope: existing user outside the scope - no OU entered -> no step (warns to move it); target OU outside the scope -> refused' ($null -eq $st -and (& $logText) -match 'move it into a synchronized OU' -and $e -match 'not in the Entra Connect sync scope either')
Assert-That 'cloud find: plain user -> Ready (soft match), routing address built from the *.mail.onmicrosoft.com accepted domain, archive GUID kept' ((& $cr 'anna@contoso.com').Status -eq 'Ready (soft match)' -and (& $cr 'anna@contoso.com').RemoteRouting -eq 'anna@contoso.mail.onmicrosoft.com' -and (& $cr 'anna@contoso.com').ArchiveGuid -eq $g.Arch)
Assert-That 'cloud find: on-premises routing contact with the address -> Blocked, says to remove the contact' ((& $cr 'bob@contoso.com').Status -eq 'Blocked' -and (& $cr 'bob@contoso.com').Notes -match 'MailContact.*remove it')
Assert-That 'cloud find: user with an Exchange admin role -> Blocked (matching), names the role' ((& $cr 'carl@contoso.com').Status -eq 'Blocked (matching)' -and (& $cr 'carl@contoso.com').Notes -match 'Exchange Administrator')
Assert-That 'cloud find: old onPremisesImmutableId -> soft match refused (InvalidSoftMatch), Ready (hard match); existing mail.onmicrosoft.com address reused' ((& $cr 'dora@contoso.com').Status -eq 'Ready (hard match)' -and (& $cr 'dora@contoso.com').Notes -match 'InvalidSoftMatch' -and (& $cr 'dora@contoso.com').RemoteRouting -eq 'dora@contoso.mail.onmicrosoft.com')
Assert-That 'cloud find: UPN suffix and primary domain not on-premises -> Blocked' ((& $cr 'eve@other.org').Status -eq 'Blocked' -and (& $cr 'eve@other.org').Notes -match 'UPN suffix other\.org' -and (& $cr 'eve@other.org').Notes -match 'not an accepted domain')
Assert-That 'cloud find: shared mailbox -> Ready (soft match)' ((& $cr 'info@contoso.com').Status -eq 'Ready (soft match)')
$Features.blockSoftMatchEnabled = $true
Find-CloudOnlyMailboxes
Assert-That 'cloud find: tenant blocks soft match -> plain user offered as hard match' ((& $cr 'anna@contoso.com').Status -eq 'Ready (hard match)' -and (& $cr 'anna@contoso.com').Notes -match 'BlockSoftMatchEnabled')
$Features.blockCloudObjectTakeoverThroughHardMatchEnabled = $true
Find-CloudOnlyMailboxes
Assert-That 'cloud find: both blocks on -> Blocked (matching)' ((& $cr 'anna@contoso.com').Status -eq 'Blocked (matching)')
$Features.blockSoftMatchEnabled = $false; $Features.blockCloudObjectTakeoverThroughHardMatchEnabled = $false
$script:ui.CloudGraphCheck.IsChecked = $false
Find-CloudOnlyMailboxes
Assert-That 'cloud find without Graph: warns that roles and matching blocks are unknown' ((& $cr 'anna@contoso.com').Status -eq 'Ready (soft match)' -and (& $cr 'anna@contoso.com').Notes -match 'Entra ID not checked')
$script:ui.CloudGraphCheck.IsChecked = $true; Find-CloudOnlyMailboxes

# Link
$script:ui.CloudOuBox.Text = 'contoso.local/Staff'; $script:ui.CloudSoftRadio.IsChecked = $true
$script:ui.CloudPasswordBox.Password = 'Mock-Pw.Only4Tests'
$e = $null; Select-CloudRow 'anna@contoso.com', 'info@contoso.com'; try { Invoke-CloudMailboxLink } catch { $e = $_.Exception.Message }
Assert-That 'cloud link: two rows selected -> refused (one user at a time)' ($e -match 'exactly one')
Select-CloudRow 'anna@contoso.com'
$script:ui.DryRunCheck.IsChecked = $true; $Calls.Clear()
Invoke-CloudMailboxLink
Assert-That 'cloud link dry run: nothing created, commands logged, password not logged' ($Calls.Count -eq 0 -and (& $cr 'anna@contoso.com').Status -like 'Dry run*' -and (& $logText) -match '\[DRY RUN\] New-RemoteMailbox' -and (& $logText) -notmatch 'Mock-Pw')
$script:ui.DryRunCheck.IsChecked = $false; $Calls.Clear(); $mark = (& $logText).Length
$script:ui.CloudOuBox.Text = 'contoso.local/Staff/NoSync'; $e = $null; Select-CloudRow 'anna@contoso.com'
try { Invoke-CloudMailboxLink } catch { $e = $_.Exception.Message }
Assert-That 'cloud link: OU outside the Entra Connect sync scope -> refused before any change' ($e -match 'not in the Entra Connect sync scope' -and $Calls.Count -eq 0)
$script:ui.CloudOuBox.Text = 'contoso.local/Staff'; $SyncInfo.Staging = $true; $e = $null; Select-CloudRow 'anna@contoso.com'
try { Invoke-CloudMailboxLink } catch { $e = $_.Exception.Message }
Assert-That 'cloud link: sync server in staging mode -> refused' ($e -match 'staging mode' -and $Calls.Count -eq 0)
$SyncInfo.Staging = $false
$script:ui.CloudPasswordBox.Password = 'short'; $e = $null; Select-CloudRow 'anna@contoso.com'
try { Invoke-CloudMailboxLink } catch { $e = $_.Exception.Message }
Assert-That 'cloud link: user mailbox without a usable initial password -> refused' ($e -match 'initial password' -and $Calls.Count -eq 0)
$script:ui.CloudPasswordBox.Password = 'Mock-Pw.Only4Tests'
$e = $null; Select-CloudRow 'bob@contoso.com'; try { Invoke-CloudMailboxLink } catch { $e = $_.Exception.Message }
Assert-That 'cloud link: blocked row (routing contact) -> refused with the reason' ($e -match 'Not linked' -and $e -match 'MailContact' -and $Calls.Count -eq 0)
$e = $null; Select-CloudRow 'carl@contoso.com'; $script:ui.CloudHardRadio.IsChecked = $true; try { Invoke-CloudMailboxLink } catch { $e = $_.Exception.Message }
Assert-That 'cloud link: admin-role user, hard match -> refused too' ($e -match 'Exchange Administrator' -and $Calls.Count -eq 0 -and $Patches.Count -eq 0)
$script:ui.CloudSoftRadio.IsChecked = $true
Select-CloudRow 'anna@contoso.com'
Invoke-CloudMailboxLink
$log = (& $logText).Substring($mark)
Assert-That 'cloud link soft (live): New-RemoteMailbox with name, alias, UPN, logon, primary, routing, OU DN, names and a SecureString password' ($Calls[0] -eq 'New-RemoteMailbox anna@contoso.com' -and $NewRm.Name -eq 'Anna Smith' -and $NewRm.Alias -eq 'anna' -and $NewRm.SamAccountName -eq 'anna' -and $NewRm.PrimarySmtpAddress -eq 'anna@contoso.com' -and $NewRm.RemoteRoutingAddress -eq 'anna@contoso.mail.onmicrosoft.com' -and $NewRm.OnPremisesOrganizationalUnit -eq 'OU=Staff,DC=contoso,DC=local' -and $NewRm.FirstName -eq 'Anna' -and $NewRm.Password -is [securestring] -and -not $NewRm.Shared)
Assert-That 'cloud link soft (live): Set-RemoteMailbox on the same DC with the cloud ExchangeGuid and ArchiveGuid, policy off, all addresses' ("$($SetRm.ExchangeGuid)" -eq $g.Anna -and "$($SetRm.ArchiveGuid)" -eq $g.Arch -and $SetRm.EmailAddressPolicyEnabled -eq $false -and $SetRm.DomainController -eq 'DC01.contoso.local' -and @($SetRm.EmailAddresses)[0] -ceq 'SMTP:anna@contoso.com' -and @($SetRm.EmailAddresses) -contains 'smtp:a.smith@fabrikam.com')
Assert-That 'cloud link soft (live): cloud profile copied with Set-User (non-empty values only), no Graph change' ($SetUsr.Title -eq 'Buyer' -and $SetUsr.Department -eq 'Sales' -and -not $SetUsr.ContainsKey('Phone') -and $Patches.Count -eq 0)
Assert-That 'cloud link soft (live): rollback logged with the warning, password never logged, row says run delta sync' ($log -match 'Rollback \(ONLY before the next directory sync\): Remove-RemoteMailbox' -and $log -notmatch 'Mock-Pw' -and (& $cr 'anna@contoso.com').Status -like 'Linked on-premises*run a delta sync*' -and $AdMoves.Count -eq 0 -and $AdGroupAdds.Count -eq 0)
$Calls.Clear(); $script:ui.CloudHardRadio.IsChecked = $true; Select-CloudRow 'dora@contoso.com'; $mark = (& $logText).Length
Invoke-CloudMailboxLink
$anchorExpected = ConvertTo-SourceAnchor ([guid]'0f0f0f0f-1234-4321-abcd-0123456789ab')
Assert-That 'cloud link hard (live): signs in with User.ReadWrite.All, sets onPremisesImmutableId of the cloud user to the new objectGUID anchor and reads it back' ($GraphScopes -contains 'User.ReadWrite.All' -and $Patches -contains "u-dora=$anchorExpected" -and $global:Entra['dora@contoso.com'].onPremisesImmutableId -eq $anchorExpected)
Assert-That 'cloud link hard (live): rollback restores the old immutableId' ((& $logText).Substring($mark) -match "onPremisesImmutableId = 'T2xkQW5jaG9yPT0='")
$Calls.Clear(); $script:ui.CloudSoftRadio.IsChecked = $true; Select-CloudRow 'info@contoso.com'
Invoke-CloudMailboxLink
Assert-That 'cloud link shared mailbox: New-RemoteMailbox -Shared without a password' ($NewRm.Shared -and -not $NewRm.ContainsKey('Password') -and "$($SetRm.ExchangeGuid)" -eq $g.Shared)
$SetRemoteFail = $true; $e = $null; $Calls.Clear(); Select-CloudRow 'info@contoso.com'
try { Invoke-CloudMailboxLink } catch { $e = $_.Exception.Message }
Assert-That 'cloud link: ExchangeGuid step fails -> error says to fix or delete the new user BEFORE the next sync' ($e -match 'BEFORE the next directory sync' -and $e -match 'Remove-RemoteMailbox')
$SetRemoteFail = $false

# Link an existing AD user (outside the scope, moved into the OU entered) and a synced user that was never mail-enabled
$script:ui.CloudSoftRadio.IsChecked = $true; $script:ui.CloudOuBox.Text = 'contoso.local/Staff'; $script:ui.CloudPasswordBox.Clear()
$script:ui.DryRunCheck.IsChecked = $true; $Calls.Clear(); Select-CloudRow 'ivan@contoso.com'
Invoke-CloudMailboxLink
Assert-That 'cloud link existing user dry run: nothing changed, Enable-RemoteMailbox and the move logged' ($Calls.Count -eq 0 -and (& $logText) -match '\[DRY RUN\] Enable-RemoteMailbox -Identity .CN=Ivan Petrov' -and (& $logText) -match "\[DRY RUN\] Move 'CN=Ivan Petrov,OU=Lab")
$script:ui.DryRunCheck.IsChecked = $false; $Calls.Clear(); $global:SetUsr = $null; $mark = (& $logText).Length; Select-CloudRow 'ivan@contoso.com'
Invoke-CloudMailboxLink
$log = (& $logText).Substring($mark)
Assert-That 'cloud link existing user (live): Enable-RemoteMailbox on the AD user (alias, primary, routing) - no new user, no password' ($Calls[0] -eq 'Enable-RemoteMailbox CN=Ivan Petrov,OU=Lab,DC=contoso,DC=local' -and $EnRm.Alias -eq 'ivan' -and $EnRm.PrimarySmtpAddress -eq 'ivan@contoso.com' -and $EnRm.RemoteRoutingAddress -eq 'ivan@contoso.mail.onmicrosoft.com' -and -not ($Calls -match 'New-RemoteMailbox'))
Assert-That 'cloud link existing user (live): ExchangeGuid on the same DC, only profile values empty in AD copied, then moved into the synchronized OU last' ("$($SetRm.ExchangeGuid)" -eq $g.Ivan -and $SetRm.DomainController -eq 'DC02.contoso.local' -and $SetUsr.Department -eq 'Sales' -and -not $SetUsr.ContainsKey('Title') -and -not $SetUsr.ContainsKey('FirstName') -and $SetUsr.ContainsKey('LastName') -and $Calls[-1] -eq 'Move CN=Ivan Petrov,OU=Lab,DC=contoso,DC=local' -and $AdMoves -contains 'CN=Ivan Petrov,OU=Lab,DC=contoso,DC=local -> OU=Staff,DC=contoso,DC=local')
Assert-That 'cloud link existing user (live): rollback = Disable-RemoteMailbox and move back; row keeps the new DN' ($log -match "Rollback \(ONLY before the next directory sync\): Disable-RemoteMailbox -Identity 'CN=Ivan Petrov,OU=Lab" -and $log -match "Move-ADObject -Identity 'CN=Ivan Petrov,OU=Staff,DC=contoso,DC=local' -TargetPath 'OU=Lab,DC=contoso,DC=local'" -and (& $cr 'ivan@contoso.com').OnPremDn -eq 'CN=Ivan Petrov,OU=Staff,DC=contoso,DC=local')
$Calls.Clear(); $script:ui.CloudHardRadio.IsChecked = $true; $global:Patches = @(); Select-CloudRow 'ivan@contoso.com'
Invoke-CloudMailboxLink
Assert-That 'cloud link existing user, hard match (live): onPremisesImmutableId = the AD user objectGUID anchor' ($Patches -contains "u-ivan=$(ConvertTo-SourceAnchor ([guid]$g.IvanAd))")
$global:Entra['ivan@contoso.com'].onPremisesImmutableId = $null; $script:ui.CloudSoftRadio.IsChecked = $true
$Calls.Clear(); $global:SetUsr = $null; $global:Patches = @(); $global:AdMoves = @(); $mark = (& $logText).Length; Select-CloudRow 'fred@contoso.com'
Invoke-CloudMailboxLink
$log = (& $logText).Substring($mark)
Assert-That 'cloud link synced user (live): Enable-RemoteMailbox + ExchangeGuid only - no matching, no Graph, no profile copy, no move' ($Calls[0] -eq 'Enable-RemoteMailbox CN=Fred Synced,OU=Staff,DC=contoso,DC=local' -and "$($SetRm.ExchangeGuid)" -eq $g.Fred -and $Patches.Count -eq 0 -and $null -eq $SetUsr -and $AdMoves.Count -eq 0 -and $log -match 'Disable-RemoteMailbox' -and (& $cr 'fred@contoso.com').Status -like 'Linked on-premises*')

# Delta sync
function Invoke-Command { param($ComputerName, $ScriptBlock, $ErrorAction) $global:IcTarget = $ComputerName; $global:IcText = "$ScriptBlock"; [pscustomobject]@{ Result = 'Success' } }
$global:IcTarget = $null; $script:ui.DryRunCheck.IsChecked = $true
Invoke-CloudDeltaSync
Assert-That 'cloud delta sync: dry run -> nothing started' ($null -eq $IcTarget)
$script:ui.DryRunCheck.IsChecked = $false
Invoke-CloudDeltaSync
Assert-That 'cloud delta sync (live): Start-ADSyncSyncCycle -PolicyType Delta on the sync server' ($IcTarget -eq 'SYNC01' -and $IcText -match 'Start-ADSyncSyncCycle -PolicyType Delta')
Remove-Item function:Invoke-Command

# Verify (the hard-match test above gave Dora the same mock anchor - clear it)
$global:Entra['dora@contoso.com'].onPremisesImmutableId = 'T2xkQW5jaG9yPT0='
$newGuid = '0f0f0f0f-1234-4321-abcd-0123456789ab'
$RemoteMbx['anna@contoso.com'] = [pscustomobject]@{ ExchangeGuid = $g.Anna; Guid = $newGuid }
Select-CloudRow 'anna@contoso.com'
Invoke-CloudMailboxVerify
Assert-That 'cloud verify: not synchronized yet -> Not linked yet' ((& $cr 'anna@contoso.com').Status -eq 'Not linked yet' -and (& $cr 'anna@contoso.com').Notes -match 'not synchronized from AD yet')
$CloudMbx[0].IsDirSynced = $true; $global:Entra['anna@contoso.com'].onPremisesSyncEnabled = $true; $global:Entra['anna@contoso.com'].onPremisesImmutableId = (ConvertTo-SourceAnchor ([guid]$newGuid))
Select-CloudRow 'anna@contoso.com'; Invoke-CloudMailboxVerify
Assert-That 'cloud verify: synced, same ExchangeGuid on both sides, one Entra user -> Linked' ((& $cr 'anna@contoso.com').Status -eq 'Linked' -and (& $cr 'anna@contoso.com').Notes -match $g.Anna)
$CloudMbx[0].IsDirSynced = $false; $global:Entra['anna@contoso.com'].onPremisesSyncEnabled = $null; $global:Entra['anna@contoso.com'].onPremisesImmutableId = $null
$global:EntraExtra = @(@{ id = 'u-dup'; upn = 'anna1234@contoso.onmicrosoft.com'; onPremisesImmutableId = (ConvertTo-SourceAnchor ([guid]$newGuid)) })
Select-CloudRow 'anna@contoso.com'; Invoke-CloudMailboxVerify
Assert-That 'cloud verify: failed match (Entra created a second user for the AD user) -> reported with the duplicate UPN' ((& $cr 'anna@contoso.com').Notes -match 'SECOND user anna1234@contoso\.onmicrosoft\.com')
$CloudMbx[0].ExchangeGuid = '99999999-9999-9999-9999-999999999999'
Select-CloudRow 'anna@contoso.com'; Invoke-CloudMailboxVerify
Assert-That 'cloud verify: cloud ExchangeGuid changed -> stop warning' ((& $cr 'anna@contoso.com').Notes -match 'ExchangeGuid changed')

# Entra Cloud Sync
$script:ui.CloudEngineCombo.SelectedIndex = 1; $global:CsContainers = @('OU=Staff,DC=contoso,DC=local'); $global:CsGroups = @(); $global:GraphScopes = @()
$mark = (& $logText).Length
Find-CloudOnlyMailboxes
$log = (& $logText).Substring($mark)
Assert-That 'cloud sync engine: configuration read with Graph (template service principal, job, beta schema), scope logged, Connect Sync server not used' ($GraphScopes -contains 'Synchronization.Read.All' -and $GraphScopes -contains 'Application.Read.All' -and $log -match "Cloud Sync configuration 'contoso.local': job Active" -and $log -match 'scope: OUs OU=Staff' -and $log -notmatch 'Entra Connect on SYNC01')
$csx = @{ Engine = 'Cloud'; CloudSync = @(Get-CloudSyncInfo) }
$grp = 'CN=SyncUsers,OU=Groups,DC=contoso,DC=local'
$s1 = Test-ObjectInSyncScope -ContainerDn 'OU=Sales,OU=Staff,DC=contoso,DC=local' -Ctx $csx; $s2 = Test-ObjectInSyncScope -ContainerDn 'OU=Lab,DC=contoso,DC=local' -Ctx $csx
$csx.CloudSync[0].Containers = @(); $csx.CloudSync[0].Groups = @($grp)
$s3 = Test-ObjectInSyncScope -ContainerDn 'OU=Lab,DC=contoso,DC=local' -Ctx $csx; $s4 = Test-ObjectInSyncScope -ContainerDn 'OU=Lab,DC=contoso,DC=local' -MemberOf @($grp) -Ctx $csx
Assert-That 'cloud sync scope: OU filter (sub-OU in, other OU out); group filter (direct member in, else out with the group to add)' ($s1.InScope -eq $true -and $s2.InScope -eq $false -and $s3.InScope -eq $false -and $s3.Group -eq $grp -and $s4.InScope -eq $true)
$global:CsContainers = @(); $global:CsGroups = @($grp); $Calls.Clear(); $global:AdGroupAdds = @()
$CloudMbx[0].ExchangeGuid = $g.Anna; $script:ui.CloudPasswordBox.Password = 'Mock-Pw.Only4Tests'; Select-CloudRow 'anna@contoso.com'
Invoke-CloudMailboxLink
Assert-That 'cloud sync link (live, group scoping): new AD user created, then added to the scoping group as the last step; row says Sync now' ($Calls[0] -eq 'New-RemoteMailbox anna@contoso.com' -and $Calls[-1] -eq 'AddGroup CN=Anna Smith,OU=Staff,DC=contoso,DC=local' -and $AdGroupAdds -contains "CN=Anna Smith,OU=Staff,DC=contoso,DC=local -> $grp" -and (& $cr 'anna@contoso.com').Status -like '*Sync now*')
$newGuid = '0f0f0f0f-1234-4321-abcd-0123456789ab'
$global:AdFacts[$newGuid] = [pscustomobject]@{ Dn = 'CN=Anna Smith,OU=Staff,DC=contoso,DC=local'; ObjectGuid = $newGuid; ConsistencyGuid = ''; MemberOf = @() }
$global:OnDemand = $null; $e = $null; Select-CloudRow 'anna@contoso.com'
try { Invoke-CloudDeltaSync } catch { $e = $_.Exception.Message }
Assert-That 'cloud sync now: AD user not in the scoping group -> refused (on-demand ignores the scope; the next cycle would delete the cloud user)' ($e -match 'not in the Cloud Sync scope' -and $e -match 'ignores the scope' -and $null -eq $OnDemand)
$global:AdFacts[$newGuid].MemberOf = @($grp)
$script:ui.DryRunCheck.IsChecked = $true; Select-CloudRow 'anna@contoso.com'; Invoke-CloudDeltaSync
Assert-That 'cloud sync now: dry run -> nothing provisioned' ($null -eq $OnDemand)
$script:ui.DryRunCheck.IsChecked = $false; Select-CloudRow 'anna@contoso.com'; Invoke-CloudDeltaSync
$sub = @($OnDemand.Body.parameters)[0]
Assert-That 'cloud sync now (live): provisionOnDemand on the job with the user rule and the AD user DN, Synchronization.ReadWrite.All' ($OnDemand.Uri -like '*/servicePrincipals/sp-1/synchronization/jobs/AD2AADProvisioning.abc/provisionOnDemand' -and $sub.ruleId -eq 'rule-1' -and @($sub.subjects)[0].objectId -eq 'CN=Anna Smith,OU=Staff,DC=contoso,DC=local' -and @($sub.subjects)[0].objectTypeName -eq 'user' -and $GraphScopes -contains 'Synchronization.ReadWrite.All')
$global:CsResult = '{"result":"Failure","details":{"errorCode":"AzureActiveDirectoryCannotUpdateObjectsMasteredOnPremises"}}'; $e = $null; Select-CloudRow 'anna@contoso.com'
try { Invoke-CloudDeltaSync } catch { $e = $_.Exception.Message }
Assert-That 'cloud sync now: provisioning failure -> error with the details' ($e -match 'Provisioning on demand failed' -and $e -match 'AzureActiveDirectoryCannotUpdateObjectsMasteredOnPremises')
$e = $null; Select-CloudRow 'bob@contoso.com'; try { Invoke-CloudDeltaSync } catch { $e = $_.Exception.Message }
Assert-That 'cloud sync now: row without a known AD user -> asks to link it first' ($e -match 'link it first')
$script:ui.CloudEngineCombo.SelectedIndex = 0

Set-Item function:Connect-ExoSession $origCx; Set-Item function:Get-OnPremUpnSuffixes $origUpn
Remove-Item function:Get-SyncServerInfo, function:Connect-GraphSession, function:Test-GraphConnected, function:Invoke-Graph, function:Get-AdUserFacts, function:Move-AdObjectToOu, function:Add-AdGroupMemberDn
Remove-Item function:global:Get-CloudMailbox, function:global:Get-CloudUser, function:global:Get-Recipient, function:global:Get-User, function:global:Get-OrganizationalUnit, function:global:New-RemoteMailbox, function:global:Set-RemoteMailbox, function:global:Set-User, function:global:Get-RemoteMailbox, function:global:Enable-RemoteMailbox
function global:Get-AcceptedDomain { [pscustomobject]@{ DomainName = 'contoso.com'; DomainType = 'Authoritative'; Default = $true }; [pscustomobject]@{ DomainName = 'fabrikam.com'; DomainType = 'Authoritative'; Default = $false } }
$script:ui.DryRunCheck.IsChecked = $true; $script:ui.CloudPasswordBox.Clear(); Reset-MockOrg

# ---------------------------------------------------------------------------------------------
# Server maintenance (tab 8 / -Maintenance): EX01 + EX02 in DAG1, run on EX01
# ---------------------------------------------------------------------------------------------
function New-MockHostInfo {
    [pscustomobject]@{ Build = '15.2.2562.17'; DotNetRelease = 533320; Vc = [ordered]@{ '2012' = [version]'11.0.61030'; '2013' = [version]'12.0.40664' }
        PowerPlan = [pscustomobject]@{ Guid = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'; Name = 'High performance' }; KeepAlive = 1800000; PendingReboot = @()
        EditionId = 'ServerStandard'; ProductName = 'Windows Server 2022 Standard'; RamMB = 65536; PageFileAuto = $false
        PageFiles = @([pscustomobject]@{ Name = 'C:\pagefile.sys'; InitialSize = 16384; MaximumSize = 16384 })
        PageFileUsage = @([pscustomobject]@{ Name = 'C:\pagefile.sys'; AllocatedBaseSize = 16384; CurrentUsage = 100; PeakUsage = 200 })
        SystemDrive = 'C:'; SystemFreeMB = 50000; Event2004 = 0; NicPower = @() }
}
function Reset-MockMaint {
    $global:Calls = New-Object System.Collections.Generic.List[string]
    $global:Mt = @{
        Comp       = [ordered]@{ ServerWideOffline = 'Active'; HubTransport = 'Active'; FrontendTransport = 'Active'; Monitoring = 'Active'; RecoveryActionsEnabled = 'Active'; ForwardSyncDaemon = 'Inactive'; ProvisioningRps = 'Inactive' }
        Node       = @{ EX01 = 'Up'; EX02 = 'Up' }
        Dag        = 'DAG1'; DagServers = @('EX01', 'EX02')
        Policy     = 'IntrasiteOnly'; MoveNow = $false
        Copies     = @([pscustomobject]@{ Name = 'DB01\EX01'; DatabaseName = 'DB01'; MailboxServer = 'EX01'; Status = 'Mounted'; CopyQueueLength = 0; ReplayQueueLength = 0 }
                       [pscustomobject]@{ Name = 'DB01\EX02'; DatabaseName = 'DB01'; MailboxServer = 'EX02'; Status = 'Healthy'; CopyQueueLength = 0; ReplayQueueLength = 0 })
        Queues     = @(); Stopped = @(); Info = (New-MockHostInfo); Installer = @{}; Exit = @{}
    }
    Remove-Item -Path (Join-Path $tmp 'Maintenance_EX01*.json') -ErrorAction SilentlyContinue
}
Reset-MockMaint
$keepExServer = ${function:global:Get-ExchangeServer}; $keepConfirm = ${function:Confirm-Action}
function global:Get-ExchangeServer { [CmdletBinding()] param($Identity) 'EX01', 'EX02' | Where-Object { -not $Identity -or $_ -eq "$Identity" } | ForEach-Object { [pscustomobject]@{ Name = $_; Fqdn = "$($_.ToLower()).contoso.local"; ServerRole = 'Mailbox'; AdminDisplayVersion = 'Version 15.2 (Build 2562.17)' } } }
function global:Get-MailboxServer { [CmdletBinding()] param($Identity) [pscustomobject]@{ Name = "$Identity"; DatabaseAvailabilityGroup = $Mt.Dag; DatabaseCopyAutoActivationPolicy = $Mt.Policy; DatabaseCopyActivationDisabledAndMoveNow = $Mt.MoveNow } }
function global:Set-MailboxServer {
    [CmdletBinding()] param($Identity, $DatabaseCopyActivationDisabledAndMoveNow, $DatabaseCopyAutoActivationPolicy)
    if ($PSBoundParameters.ContainsKey('DatabaseCopyAutoActivationPolicy')) { $Calls.Add("Set-MailboxServer Policy $DatabaseCopyAutoActivationPolicy"); $Mt.Policy = $DatabaseCopyAutoActivationPolicy }
    if ($PSBoundParameters.ContainsKey('DatabaseCopyActivationDisabledAndMoveNow')) {
        $Calls.Add("Set-MailboxServer MoveNow $DatabaseCopyActivationDisabledAndMoveNow"); $Mt.MoveNow = $DatabaseCopyActivationDisabledAndMoveNow
        if ($DatabaseCopyActivationDisabledAndMoveNow) { foreach ($c in $Mt.Copies) { $c.Status = $(if ($c.MailboxServer -eq 'EX01') { 'Healthy' } else { 'Mounted' }) } }
    }
}
function global:Get-DatabaseAvailabilityGroup { [CmdletBinding()] param($Identity) [pscustomobject]@{ Name = "$Identity"; Servers = $Mt.DagServers } }
function global:Get-MailboxDatabaseCopyStatus { [CmdletBinding()] param($Identity, $Server) $Mt.Copies | Where-Object { -not $Server -or $_.MailboxServer -eq $Server } }
function global:Get-ServerComponentState { [CmdletBinding()] param($Identity, $Component) @($Mt.Comp.Keys) | Where-Object { -not $Component -or $_ -eq $Component } | ForEach-Object { [pscustomobject]@{ Component = $_; State = $Mt.Comp[$_] } } }
function global:Set-ServerComponentState { [CmdletBinding()] param($Identity, $Component, $State, $Requester) $Calls.Add("Set-ServerComponentState $Component $State $Requester"); $Mt.Comp[$Component] = $State }
function global:Redirect-Message { [CmdletBinding(SupportsShouldProcess)] param($Server, $Target) $Calls.Add("Redirect-Message $Server $Target") }
function global:Get-Queue { [CmdletBinding()] param($Server) $Mt.Queues }
function global:Get-ClusterNode { [CmdletBinding()] param($Name) $Mt.Node.Keys | Where-Object { -not $Name -or $_ -eq $Name } | ForEach-Object { [pscustomobject]@{ Name = $_; State = $Mt.Node[$_] } } }
function global:Suspend-ClusterNode { [CmdletBinding()] param($Name) $Calls.Add("Suspend-ClusterNode $Name"); $Mt.Node[$Name] = 'Paused' }
function global:Resume-ClusterNode { [CmdletBinding()] param($Name) $Calls.Add("Resume-ClusterNode $Name"); $Mt.Node[$Name] = 'Up' }
function Get-MaintLocalServer { 'EX01' }
function Test-MaintElevated { $true }
function Get-MaintHostInfo { $Mt.Info }
function Get-MaintStoppedServices { @($Mt.Stopped) }
function Restart-MaintService { param($Name) $Calls.Add("Restart-Service $Name") }
function Start-MaintService { param($Name) $Calls.Add("Start-Service $Name") }
function Get-MaintInstallerInfo { param($Path) $Mt.Installer[$Path] }
function Start-MaintInstaller { param($Path, $Arguments) $Calls.Add("Install $(Split-Path $Path -Leaf) $($Arguments -join ' ')"); $Mt.Exit[$Path] }
function Set-MaintPowerPlan { $Calls.Add('PowerPlan') }
function Set-MaintKeepAlive { $Calls.Add('KeepAlive') }
function Set-MaintPageFile { param($SizeMB) $Calls.Add("PageFile $SizeMB") }
function Restart-MaintComputer { $Calls.Add('REBOOT') }
function Invoke-MaintRebalance { param($Script, $DagName) $Calls.Add("Rebalance $DagName") }
function Wait-Ui { param($Seconds) }
$mOpts = @{ PartnerServer = ''; DagName = ''; MaxQueueLength = 0; TimeoutMinutes = 1; DotNetInstaller = ''; Vc2012Installer = ''; Vc2013Installer = ''; PageFileMB = 0; Rebalance = $false }
$mStep = { param($Step, $Opts = $mOpts) $e = $null; try { Invoke-MaintStep -Step $Step -Options $Opts } catch { $e = $_.Exception.Message }; $e }
$mRow = { param($Check) @($script:MaintRows | Where-Object { $_.Check -eq $Check })[0] }
$stateFile = Join-Path $tmp 'Maintenance_EX01.json'

Assert-That 'tab 8 buttons exist' ([bool]($script:ui.MaintDotNetBrowse -and $script:ui.MaintVc2012Browse -and $script:ui.MaintVc2013Browse -and $script:ui.MaintPreflightButton -and $script:ui.MaintEnterButton -and $script:ui.MaintPrereqButton -and $script:ui.MaintTuningButton -and $script:ui.MaintStatusButton -and $script:ui.MaintExitButton))
$t = Get-MaintTopology
Assert-That 'maintenance topology: partner discovered from the DAG, FQDN as redirect target' ($t.Dag -eq 'DAG1' -and $t.Partner -eq 'EX02' -and $t.PartnerFqdn -eq 'ex02.contoso.local')
Assert-That 'maintenance topology: -PartnerServer FQDN override' ((Get-MaintTopology -PartnerServer 'ex02.contoso.local').Partner -eq 'EX02')
$Mt.DagServers = @('EX01', 'EX02', 'EX03'); $e = $null; try { Get-MaintTopology } catch { $e = $_.Exception.Message }
Assert-That 'maintenance topology: 3-member DAG without -PartnerServer -> refused' ($e -match '2 other member')
$Mt.DagServers = @('EX01', 'EX02')

# Pre-flight
$e = & $mStep 'PreFlight'
Assert-That 'pre-flight: healthy DAG -> exit code 0, nothing changed' ($null -eq $e -and $script:MaintExitCode -eq 0 -and $Calls.Count -eq 0 -and (& $mRow 'Copy DB01\EX02').Status -eq 'OK')
$Mt.Copies[1].CopyQueueLength = 5; $Mt.Node.EX02 = 'Down'; $Mt.Info.EditionId = 'ServerStandardEval'
$e = & $mStep 'PreFlight'
Assert-That 'pre-flight: copy queue above the limit and a node Down -> FAIL, exit code 1' ($script:MaintExitCode -eq 1 -and (& $mRow 'Copy DB01\EX02').Status -eq 'FAIL' -and @($script:MaintRows | Where-Object { $_.Check -eq 'Cluster node' -and $_.Status -eq 'FAIL' }).Count -eq 1)
Assert-That 'pre-flight: Evaluation edition -> WARN' ((& $mRow 'OS edition').Status -eq 'WARN' -and (& $mRow 'OS edition').Detail -match 'EVALUATION')
$e = & $mStep 'Enter'
Assert-That 'enter: unhealthy DAG -> refused, nothing changed' ($e -match 'NOT entered' -and $script:MaintExitCode -eq 2 -and $Calls.Count -eq 0 -and -not (Test-Path $stateFile))
Reset-MockMaint

# Enter
$script:ui.DryRunCheck.IsChecked = $true
$e = & $mStep 'Enter'
Assert-That 'enter (dry run): nothing changed, no state file' ($null -eq $e -and $Calls.Count -eq 0 -and -not (Test-Path $stateFile) -and $Mt.Comp.ServerWideOffline -eq 'Active')
$script:ui.DryRunCheck.IsChecked = $false
$e = & $mStep 'Enter'
$want = 'Set-ServerComponentState HubTransport Draining Maintenance', 'Restart-Service MSExchangeTransport', 'Redirect-Message EX01 ex02.contoso.local', 'Suspend-ClusterNode EX01', 'Set-MailboxServer MoveNow True', 'Set-MailboxServer Policy Blocked', 'Set-ServerComponentState ServerWideOffline Inactive Maintenance'
Assert-That 'enter (live): drain, restart transport, redirect to the partner, suspend, move, block, ServerWideOffline - in that order' ($null -eq $e -and ($Calls -join '|') -eq ($want -join '|'))
$st = Get-Content $stateFile -Raw | ConvertFrom-Json
Assert-That 'enter (live): state file keeps the activation policy from before (IntrasiteOnly)' ($st.AutoActivationPolicy -eq 'IntrasiteOnly' -and $st.Server -eq 'EX01')
Assert-That 'tab 8 status line: server, DAG, partner, IN MAINTENANCE MODE' ($script:ui.MaintStateText.Text -match 'EX01' -and $script:ui.MaintStateText.Text -match 'DAG1' -and $script:ui.MaintStateText.Text -match 'ex02\.contoso\.local' -and $script:ui.MaintStateText.Text -match 'IN MAINTENANCE MODE')
Assert-That 'enter (live): maintenance state verified, exit code 0' ($script:MaintExitCode -eq 0 -and (& $mRow 'ServerWideOffline').Status -eq 'OK' -and (& $mRow 'Monitoring').Status -eq 'OK' -and @($script:MaintRows | Where-Object { $_.Check -eq 'Cluster node' -and $_.Server -eq 'EX01' -and $_.Status -eq 'OK' -and $_.Detail -match 'Paused' }).Count -eq 1)
$Calls.Clear(); $e = & $mStep 'Enter'
Assert-That 'enter again: already in maintenance -> only checks' ($null -eq $e -and $Calls.Count -eq 0 -and (& $logText) -match 'already in maintenance mode')
$Mt.Comp.ServerWideOffline = 'Active'; $Calls.Clear(); $e = & $mStep 'Enter'
$st = Get-Content $stateFile -Raw | ConvertFrom-Json
Assert-That 'enter re-run after an interrupted Enter: saved policy not overwritten with Blocked; done steps skipped' ($st.AutoActivationPolicy -eq 'IntrasiteOnly' -and $Calls -notcontains 'Suspend-ClusterNode EX01' -and $Calls -notcontains 'Set-MailboxServer Policy Blocked' -and $Calls[-1] -like '*ServerWideOffline Inactive*')

# Prerequisites
$Mt.Comp.ServerWideOffline = 'Active'; $Calls.Clear()
$e = & $mStep 'Prereqs'
Assert-That 'prerequisites outside maintenance mode -> refused' ($e -match 'not in maintenance mode' -and $Calls.Count -eq 0)
$Mt.Comp.ServerWideOffline = 'Inactive'
$pkg = Join-Path $tmp 'pkg'; New-Item -ItemType Directory -Path "$pkg\2012", "$pkg\2013" -Force | Out-Null
$net = "$pkg\ndp481-x86-x64-allos-enu.exe"; $v12 = "$pkg\2012\vcredist_x64.exe"; $v13 = "$pkg\2013\vcredist_x64.exe"
foreach ($f in $net, $v12, $v13) { Set-Content -LiteralPath $f -Value 'x' }
$Mt.Installer[$net] = [pscustomobject]@{ SignatureOk = $true; Signer = 'Microsoft Corporation'; ProductVersion = '4.8.09032.0' }
$Mt.Installer[$v12] = [pscustomobject]@{ SignatureOk = $true; Signer = 'Microsoft Corporation'; ProductVersion = '11.0.61030.0' }
$Mt.Installer[$v13] = [pscustomobject]@{ SignatureOk = $true; Signer = 'Microsoft Corporation'; ProductVersion = '12.0.40664.0' }
$Mt.Info.DotNetRelease = 528449; $Mt.Info.Vc['2012'] = [version]'11.0.50727'; $Mt.Info.Vc['2013'] = $null
$pOpts = $mOpts.Clone(); $pOpts.DotNetInstaller = $net; $pOpts.Vc2012Installer = $v12; $pOpts.Vc2013Installer = $v13
$Mt.Exit[$net] = 3010; $Mt.Exit[$v12] = 0; $Mt.Exit[$v13] = 1638
$e = & $mStep 'Prereqs' $pOpts
Assert-That 'prerequisites (live): .NET /q /norestart, then VC++ 2012 and 2013 /install /quiet /norestart' ($null -eq $e -and ($Calls -join '|') -eq 'Install ndp481-x86-x64-allos-enu.exe /q /norestart|Install vcredist_x64.exe /install /quiet /norestart|Install vcredist_x64.exe /install /quiet /norestart')
$log = & $logText
Assert-That 'prerequisites: 3010 = reboot needed, 1638 = already installed, .NET Windows Update reminder' ($log -match 'REBOOT required \(exit code 3010\)' -and $log -match 'exit code 1638' -and $log -match 'only shows up in Windows Update after the reboot')
$Calls.Clear(); $Mt.Exit[$net] = 5100
$e = & $mStep 'Prereqs' $pOpts
Assert-That 'prerequisites: unknown exit code -> stop, nothing else run' ($e -match 'exit code 5100' -and $Calls.Count -eq 1)
$Calls.Clear(); $Mt.Exit[$net] = 0; $Mt.Installer[$v13].ProductVersion = '14.38.33135.0'
$e = & $mStep 'Prereqs' $pOpts
Assert-That 'prerequisites: VC++ 2015-2022 (v14) given for 2013 -> refused before anything runs' ($e -match 'not 12\.x' -and $Calls.Count -eq 0)
$Mt.Installer[$v13].ProductVersion = '12.0.40664.0'; $Mt.Installer[$v12].SignatureOk = $false
$e = & $mStep 'Prereqs' $pOpts
Assert-That 'prerequisites: installer without a Microsoft signature -> refused' ($e -match 'no valid Microsoft signature' -and $Calls.Count -eq 0)
$Mt.Installer[$v12].SignatureOk = $true; $Mt.Info = New-MockHostInfo

# Page file plan and tuning
$p8 = Get-MaintPageFilePlan -Info ([pscustomobject]@{ RamMB = 8192 }); $p8f = Get-MaintPageFilePlan -Info ([pscustomobject]@{ RamMB = 8192 }) -PageFileMB 4096; $p64 = Get-MaintPageFilePlan -Info ([pscustomobject]@{ RamMB = 65536 })
Assert-That 'page file plan: < 32 GB system-managed (or the size given), >= 32 GB fixed 25 %' ($p8.SizeMB -eq 0 -and $p8.LowRam -and $p8f.SizeMB -eq 4096 -and $p64.SizeMB -eq 16384 -and -not $p64.LowRam)
$Calls.Clear(); $e = & $mStep 'Tuning'
Assert-That 'tuning: everything already set -> nothing changed' ($null -eq $e -and $Calls.Count -eq 0 -and (& $logText) -match 'nothing to change')
$Mt.Info.RamMB = 8192; $Mt.Info.PageFiles = @([pscustomobject]@{ Name = 'C:\pagefile.sys'; InitialSize = 2048; MaximumSize = 2048 }); $Mt.Info.PowerPlan = [pscustomobject]@{ Guid = '381b4222-f694-41f0-9685-ff5bb260df2e'; Name = 'Balanced' }; $Mt.Info.KeepAlive = $null
$e = & $mStep 'Tuning'
Assert-That 'tuning (8 GB RAM, fixed 2 GB page file): power plan, KeepAliveTime, page file back to system-managed + low-RAM warning' ($null -eq $e -and ($Calls -join '|') -eq 'PowerPlan|KeepAlive|PageFile 0' -and (& $logText) -match 'below Exchange')
$Calls.Clear(); $Mt.Info = New-MockHostInfo; $Mt.Info.RamMB = 131072; $Mt.Info.PageFileAuto = $true; $Mt.Info.PageFileUsage[0].AllocatedBaseSize = 4096; $Mt.Info.SystemFreeMB = 20000
$e = & $mStep 'Tuning'
Assert-That 'tuning: not enough free space for the 32 GB page file -> refused, nothing changed' ($e -match 'Not enough free space' -and $Calls.Count -eq 0)
$Mt.Comp.ServerWideOffline = 'Active'; $e = & $mStep 'Tuning'
Assert-That 'tuning outside maintenance mode -> refused' ($e -match 'not in maintenance mode')
$Mt.Comp.ServerWideOffline = 'Inactive'; $Mt.Info = New-MockHostInfo

# Reboot: never without a Yes
$Mt.Info.PendingReboot = @('Windows Update'); $Calls.Clear()
function Confirm-Action { param($Message, $Title) $false }
Invoke-MaintRebootPrompt
Assert-That 'reboot pending, answer No -> not restarted' ($Calls.Count -eq 0 -and (& $logText) -match 'Not restarted')
function Confirm-Action { param($Message, $Title) $true }
$script:ui.DryRunCheck.IsChecked = $true; Invoke-MaintRebootPrompt
Assert-That 'reboot pending, Yes in dry run -> not restarted' ($Calls.Count -eq 0)
$script:ui.DryRunCheck.IsChecked = $false; Invoke-MaintRebootPrompt
Assert-That 'reboot pending, Yes (live) -> restarted' (($Calls -join '|') -eq 'REBOOT')
Set-Item -Path function:Confirm-Action -Value $keepConfirm; $Mt.Info = New-MockHostInfo

# Status and Exit
$Calls.Clear(); $e = & $mStep 'Status'
Assert-That 'status in maintenance: read-only, node Paused OK' ($null -eq $e -and $Calls.Count -eq 0 -and @($script:MaintRows | Where-Object { $_.Check -eq 'Cluster node' -and $_.Server -eq 'EX01' -and $_.Status -eq 'OK' }).Count -eq 1)
$Mt.Stopped = @('MSExchangeFrontendTransport'); $xOpts = $mOpts.Clone(); $xOpts.Rebalance = $true; $keepExPath = $env:ExchangeInstallPath; $env:ExchangeInstallPath = $tmp
$e = & $mStep 'Exit' $xOpts
$want = 'Start-Service MSExchangeFrontendTransport', 'Set-ServerComponentState ServerWideOffline Active Maintenance', 'Resume-ClusterNode EX01', 'Set-MailboxServer Policy IntrasiteOnly', 'Set-MailboxServer MoveNow False', 'Set-ServerComponentState HubTransport Active Maintenance', 'Restart-Service MSExchangeTransport', 'Rebalance DAG1'
Assert-That 'exit (live): start stopped services, online, resume, saved policy restored, transport back, rebalance' ($null -eq $e -and ($Calls -join '|') -eq ($want -join '|'))
Assert-That 'exit: ForwardSyncDaemon / ProvisioningRps Inactive is INFO, exit code 0' ($script:MaintExitCode -eq 0 -and (& $mRow 'Component ForwardSyncDaemon').Status -eq 'INFO' -and (& $mRow 'Server components').Status -eq 'OK')
Assert-That 'exit: state file closed as .done.json' (-not (Test-Path $stateFile) -and @(Get-ChildItem $tmp -Filter 'Maintenance_EX01_*.done.json').Count -eq 1)
$env:ExchangeInstallPath = $keepExPath
Reset-MockMaint; $Mt.Comp.ServerWideOffline = 'Inactive'; $Mt.Comp.HubTransport = 'Draining'; $Mt.Node.EX01 = 'Paused'; $Mt.Policy = 'Blocked'; $Mt.MoveNow = $true
$e = & $mStep 'Exit'
Assert-That 'exit without a state file -> Unrestricted with a warning' ($null -eq $e -and $Calls -contains 'Set-MailboxServer Policy Unrestricted' -and (& $logText) -match 'Unrestricted will be set')

Set-Item -Path function:global:Get-ExchangeServer -Value $keepExServer
Remove-Item function:global:Get-MailboxServer, function:global:Set-MailboxServer, function:global:Get-DatabaseAvailabilityGroup, function:global:Get-MailboxDatabaseCopyStatus, function:global:Get-ServerComponentState, function:global:Set-ServerComponentState, function:global:Redirect-Message, function:global:Get-Queue, function:global:Get-ClusterNode, function:global:Suspend-ClusterNode, function:global:Resume-ClusterNode
$script:ui.DryRunCheck.IsChecked = $true; Reset-MockOrg

# ---------------------------------------------------------------------------------------------
Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
if ($script:Failures) { Write-Host "`n$($script:Failures) check(s) FAILED" -ForegroundColor Red; exit 1 }
Write-Host "`nAll checks passed." -ForegroundColor Green
exit 0
