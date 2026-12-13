# Exchange Certificate Swap

[![CI](https://github.com/LoneRiderOH/exchange-cert-swap/actions/workflows/ci.yml/badge.svg)](https://github.com/LoneRiderOH/exchange-cert-swap/actions/workflows/ci.yml) [![Latest release](https://img.shields.io/github/v/release/LoneRiderOH/exchange-cert-swap)](https://github.com/LoneRiderOH/exchange-cert-swap/releases/latest)

A single-file PowerShell **WPF GUI** for replacing the public IIS/SMTP certificate on on-premises **Exchange Server 2016, 2019 and Subscription Edition** mailbox servers. The certificate can come from:
- a PFX file;
- a CSR completed by a commercial or internal CA;
- a **free certificate** from Let's Encrypt, ZeroSSL, Google Trust Services, SSL.com or Actalis.

It covers the whole process: inventory, validation, import, enable, SMTP connectors and hybrid, verification, rollback, safe removal of the old certificate and automatic renewal. Tab 6 adds tools around the certificate: an expiry report by e-mail, fixing Exchange URLs, TLS/Extended Protection/Kerberos checks, DANE and MTA-STS, and hybrid Graph/free-busy checks. The tool updates itself from GitHub releases. **Dry run** is on by default.

![Main window](docs/main-window.png)

**Contents:** [Features](#features) · [Requirements](#requirements) · [Quick start](#quick-start) · [Step-by-step](#step-by-step) · [Certificate already issued or installed](#certificate-already-issued-or-installed) · [CSR](#commercial-or-internal-ca-csr) · [Auth certificate](#auth-oauth-certificate) · [SMTP connectors](#smtp-connectors-default-frontend) · [Hybrid](#hybrid-exchange-online) · [POP3/IMAP4](#pop3-and-imap4) · [Mail flow checks](#mail-flow-checks) · [Rollback](#rollback) · [Edge](#edge-transport-servers) · [HAProxy](#haproxy-tls-termination) · [Free certificates](#free-certificates-acme) · [Automatic renewal](#automatic-renewal--renew) · [Things to know](#things-to-know) · [Known limitations](#known-limitations) · [Admin tools (tab 6)](#admin-tools-tab-6) · [Cloud mailboxes (tab 7)](#cloud-mailboxes-without-an-on-premises-object-tab-7) · [Server maintenance (tab 8)](#server-maintenance-tab-8) · [Updates](#updates) · [Testing](#testing-without-exchange) · [Parameters](#parameters)

## Features

- **Free certificates (optional)**: requests a certificate from **Let's Encrypt, ZeroSSL, Google Trust Services, SSL.com or Actalis** using the [Posh-ACME](https://poshac.me) module, and passes the resulting PFX straight to validation. Proof of domain ownership, chosen per request:
  - **HTTP-01**: the tool writes the challenge file into IIS on **every** selected server, so it works behind a load balancer. It checks that each server serves the file before the CA is asked to validate.
  - **DNS-01 manual**: the tool shows the `_acme-challenge` TXT records to create, then checks public DNS before continuing. Supports wildcards.
  - **DNS-01 automatic via Cloudflare**: built-in option for domains hosted on Cloudflare DNS. You paste a scoped API token, and the tool tests it, creates and removes the TXT records itself, and can remember the token, encrypted for your Windows user. It also detects when your names are on Cloudflare DNS.
  - **DNS-01 automatic via other DNS hosts**: uses any of Posh-ACME's ~90 DNS provider plugins (Route 53, Azure DNS, GoDaddy and more).
- **Certificates from a commercial or internal CA**: creates a CSR on an Exchange server and completes it with the issued certificate. See [Commercial or internal CA (CSR)](#commercial-or-internal-ca-csr).
- **Inventory**: lists every Exchange certificate on all selected mailbox servers and marks the **Auth (OAuth)** and **internal transport** certificates. The log warns when the Auth certificate expires within 60 days or is missing on a server.
- **Auth (OAuth) certificate**:
  - copies it to servers that lack it;
  - rotates it the way Microsoft recommends: the new certificate is scheduled 49 hours ahead and Exchange switches by itself;
  - uploads it to Entra ID in hybrid;
  - offers the OWA/ECP app pool recycle once Exchange has switched.

  See [Auth (OAuth) certificate](#auth-oauth-certificate).
- **Validation before changes (read-only)**:
  - the PFX contains a private key, is in its validity period and has the Server Authentication EKU
  - the chain builds to a trusted root
  - every `InternalUrl`/`ExternalUrl` on the OWA, ECP, EWS, OAB, ActiveSync and MAPI virtual directories, plus the Autodiscover SCP, is covered by the certificate's SANs (wildcards are handled correctly)
  - lists Send and Receive connectors and the hybrid configuration whose `TlsCertificateName` still points to the old certificate
  - **mail flow**: the hybrid certificate name, your MX host names and their **DANE** TLSA records, and the Client Authentication EKU. See [Mail flow checks](#mail-flow-checks).
- **Import to multiple servers**: imports the **same PFX** on every selected server with `Import-ExchangeCertificate -FileData`, so the tool doesn't need to be run on each server.
- **SMTP connectors and hybrid**: updates Send and Receive connectors and the hybrid configuration (`Set-HybridConfiguration`) whose `TlsCertificateName` points to the old certificate, such as the hybrid *Outbound to Office 365* and *Default Frontend* connectors set by the HCW. It can also pin the new certificate on the **Default Frontend** connector (port 25), so internet senders get the public certificate on STARTTLS instead of the self-signed one. It also aligns a hybrid configuration that points to a different certificate than the *Outbound to Office 365* connector. The connector FQDN is never changed, and rollback commands are logged.
- **Hybrid without rerunning the wizard**: checks the Exchange Online hybrid connectors and fixes their certificate names only if the new certificate's names changed (Step D). It also uploads a renewed Auth certificate to the dedicated Exchange hybrid app in Entra ID. See [Hybrid (Exchange Online)](#hybrid-exchange-online).
- **Dedicated hybrid app check and setup**: shows whether hybrid uses the dedicated Exchange hybrid app or the legacy shared service principal, which no longer works for free/busy since 31 October 2025. A second button does the next step. See [Dedicated app or shared service principal?](#dedicated-app-or-shared-service-principal).
- **Enable for IIS and SMTP** (and optionally **POP3/IMAP4**, with the POP/IMAP host name suggested from your settings): if `Enable-ExchangeCertificate -Force` replaces the **internal transport certificate**, the tool restores the previous one unless you choose otherwise.
- **Rollback snapshots**: Steps B and C save the current configuration first, and one button restores it. See [Rollback](#rollback).
- **Edge Transport**: creates a folder with the PFX and an install script for Edge servers. See [Edge Transport servers](#edge-transport-servers).
- **HAProxy**: creates a folder with the PFX and a bash script that installs it on an HAProxy that terminates TLS, with a backup, `haproxy -c` and automatic restore. See [HAProxy](#haproxy-tls-termination).
- **Verification on the network**: opens a real TLS connection to each server on port 443 and compares the served thumbprint with the new certificate. It also checks SMTP port 25 with STARTTLS (for information only), POP3 (995) and IMAP4 (993) when the certificate is enabled for them, and any extra endpoints you list, such as a load balancer or public name. An extra endpoint that serves a different certificate is a **FAIL**: with Extended Protection, which is on by default since Exchange 2019 CU14, Windows authentication through it breaks.
- **Rolling restart**: `iisreset /noforce` and a Frontend Transport restart, one server at a time, waiting until each server answers on 443 again.
- **Automatic renewal**: `-Renew` renews a free certificate and installs it on all servers. A button creates the scheduled task, and another tests it once through Task Scheduler without changing anything. See [Automatic renewal](#automatic-renewal--renew).
- **Admin tools (tab 6)**: daily certificate expiry report by e-mail, **Fix Exchange URLs**, TLS settings and Extended Protection checks, Microsoft's Health Checker, Kerberos ASA check and roll, DANE (TLSA publishing via Cloudflare), MTA-STS and TLS-RPT, Graph API readiness for hybrid and a free/busy test. See [Admin tools](#admin-tools-tab-6).
- **Cloud mailboxes without an on-premises object (tab 7)**: finds Exchange Online mailboxes with no on-premises remote mailbox: created in the cloud instead of through hybrid, or licensed in the cloud for a synchronized user. For one user at a time, it gives the mailbox its on-premises object with the cloud mailbox's ExchangeGuid: a new AD user, an existing AD user that isn't synchronized yet, or the already synchronized user. Directory sync then links it to the cloud user by soft or hard match, and the tool checks the result. Works with Entra Connect Sync and Entra Cloud Sync. See [Cloud mailboxes](#cloud-mailboxes-without-an-on-premises-object-tab-7).
- **Server maintenance (tab 8)**: patches one member of a two-member DAG: pre-flight health check, maintenance mode in and out (drain, redirect, move the databases, ServerWideOffline, restore the saved activation policy), .NET 4.8.1 and VC++ 2012/2013 installs, power plan, KeepAliveTime and page file. Never reboots on its own. See [Server maintenance](#server-maintenance-tab-8).
- **Self-update**: checks GitHub releases at start and installs a new version only after checking its SHA-256, that it parses, its version and (if your copy is signed) its signer. See [Updates](#updates).
- **Safe removal of the old certificate**: a certificate is removed only if:
  - its server passed verification
  - it is not the current, previous or next Auth certificate, or the internal transport certificate
  - it is no longer bound to IIS
  - no connector and not the hybrid configuration points to it

  You confirm each removal.
- **Dry run by default**: every command is logged instead of being run. You turn Dry run off on purpose, and the header switches to red **LIVE MODE**.
- **Full log**: each run writes `logs\CertSwap_<timestamp>.log` next to the script (`CertRenew_<timestamp>.log` for `-Renew`). PFX passwords are never logged.
- **No private key goes into a key store on the machine that runs the tool**: the PFX is opened with `EphemeralKeySet`, so its key stays in memory. It never goes into a Windows key store or onto a smart card or hardware token. The key is installed only on the Exchange servers, through `Import-ExchangeCertificate`. Two features do keep the key **in files**:
  - **Free certificates**: Posh-ACME saves the issued certificate and its key in `%LOCALAPPDATA%\Posh-ACME`.
  - **The Edge and HAProxy packages**: they put a copy of the PFX in `logs\EdgePackage_*` and `logs\HaproxyPackage_*`.

  Protect or delete those folders.

## Requirements

| | |
|---|---|
| Exchange | 2016, 2019 or Subscription Edition, **Mailbox** role |
| Where to run | Any Exchange mailbox server, **or** a machine with the Exchange Management Tools installed |
| PowerShell | **Windows PowerShell 5.1** (`powershell.exe`, not PowerShell 7), run as administrator |
| .NET Framework | 4.7.2 or newer |
| Permissions | Organization Management (or a role that can manage Exchange certificates, connectors and transport services) |
| Network | From the machine running the tool to each server's FQDN on TCP 443 (and 25 for the SMTP check, 995/993 for POP/IMAP). **PowerShell remoting** (WinRM, 5985) to each server for the Auth certificate renewal, the rolling restart and the server builds in the hybrid app check. Remote service control (RPC/SMB, 135/445) to restart Frontend Transport and POP/IMAP. Outbound HTTPS to `dns.google` or `cloudflare-dns.com` for the DANE check (skipped if blocked). Tab 6: remoting also for the TLS, Extended Protection and build checks; `api.github.com`/`github.com` for updates, Health Checker and the hybrid script; `api.cloudflare.com` for TLSA publishing. |
| Certificate | A PFX (`.pfx`/`.p12`) **with private key**, ideally including the intermediate CA certificates, **or** a free ACME certificate (see below) |
| Hybrid (optional) | Step D: the [ExchangeOnlineManagement](https://www.powershellgallery.com/packages/ExchangeOnlineManagement) module (the tool offers to install it for the current user, and also finds a copy installed from PowerShell 7) and an Exchange administrator in Exchange Online. Auth certificate upload: a Global Administrator or Application Administrator in Entra ID, outbound HTTPS to `github.com` and Microsoft Graph, and a domain-joined machine. |
| Cloud mailboxes (tab 7) | Entra Connect Sync or Entra Cloud Sync. An Exchange administrator in Exchange Online. The [Microsoft.Graph.Authentication](https://www.powershellgallery.com/packages/Microsoft.Graph.Authentication) module (the tool offers to install it); an admin consents to `User.Read.All`, `RoleManagement.Read.Directory` and `OnPremDirectorySynchronization.Read.All`, plus `User.ReadWrite.All` for hard match. Cloud Sync also needs `Application.Read.All` and `Synchronization.Read.All`, plus `Synchronization.ReadWrite.All` and the Hybrid Identity Administrator role for *Sync now*. Optional: PowerShell remoting to the Entra Connect server for its scope check and the delta sync. Rights to create users in the target OU (Recipient Management on-premises), and AD rights to move users or change the scoping group if you use those steps. |
| Server maintenance (tab 8) | Run **elevated on the DAG member you patch**, in the Exchange Management Shell or with the Exchange snap-in. A two-member DAG (or give the partner). The FailoverClusters module (installed with the DAG). The installer files for .NET 4.8.1 and VC++ 2012/2013 if they are missing. |
| Free certificates only | The [Posh-ACME](https://www.powershellgallery.com/packages/Posh-ACME) module (the tool can install it), outbound HTTPS to the CA's ACME server, and public DNS names. HTTP-01 also needs inbound port 80 from the internet to the Exchange servers and admin share access (`\\server\C$`) to each server. |

**Not supported:** Exchange 2013 or older. Edge Transport servers aren't in Active Directory, so the tool can't reach them; it creates an [install package](#edge-transport-servers) for them instead.

## Quick start

1. Download `ExchangeCertTool.ps1` and copy it to an Exchange server.
2. Unblock the downloaded file: `Unblock-File .\ExchangeCertTool.ps1`. Files downloaded with a browser are marked as coming from the internet, and with the usual `RemoteSigned` policy PowerShell refuses to run them (*"…is not digitally signed. You cannot run this script on the current system."*). See [Things to know](#things-to-know) if that error stays.
3. Open **Windows PowerShell as administrator** and run:

   ```powershell
   powershell.exe -STA -ExecutionPolicy Bypass -File .\ExchangeCertTool.ps1
   ```

   Start it this way, not with `.\ExchangeCertTool.ps1`. `-ExecutionPolicy Bypass` applies to this run only and doesn't change the server's policy. The tool loads the Exchange Management Shell by itself, and it can also be started from an existing EMS window the same way.

## Step-by-step

> Keep **Dry run** ticked for your first pass and read the log. Then untick it and repeat the steps that change things:
> - tab 1: *Renew / copy Auth certificate*, *Upload Auth certificate to Entra ID*, *Set up dedicated hybrid app*;
> - tab 1b: *Request certificate*, *Create renewal task*;
> - tab 2: the CSR buttons;
> - tab 3: Steps A to D, *Roll back*;
> - tab 4: *Rolling restart*;
> - tab 5: removal;
> - tab 6: the buttons ending in `...` (*Fix URLs*, *Fix TLS settings*, *Roll ASA*, *Publish/Remove TLSA*, *Enable Graph API flow*, the report task);
> - tab 7: *Link selected...* and *Sync now...*;
> - tab 8: *Enter*, *Prerequisites*, *OS tuning* and *Exit* (Pre-flight and Status are read-only).

| Tab | What happens | Changes anything? |
|---|---|---|
| **1. Servers & inventory** | Select the mailbox servers to work on (all are selected by default). Review the current certificates. **Renew / copy Auth certificate** and **Upload Auth certificate to Entra ID** handle the OAuth certificate; see [Auth (OAuth) certificate](#auth-oauth-certificate). **Check hybrid app** shows whether hybrid uses the [dedicated app](#dedicated-app-or-shared-service-principal), and **Set up dedicated hybrid app** sets it up. | No (except the Auth and *Set up* buttons) |
| **1b. Free certificate (ACME)** *(optional)* | Request a free certificate instead of bringing a PFX. See [Free certificates](#free-certificates-acme) below. When it is issued, the PFX is loaded into tab 2 and validated automatically. At the bottom: **Create renewal task** and **Test the task**; see [Automatic renewal](#automatic-renewal--renew). | Yes (unless Dry run) |
| **2. New certificate** | Browse to the PFX, enter its password and click **Validate**. Read the report. Missing host names, connectors that point to the old certificate and [mail flow problems](#mail-flow-checks) appear as warnings. If you don't have the PFX, there are other ways to pick the certificate; see [Certificate already issued or installed](#certificate-already-issued-or-installed) and [Commercial or internal CA (CSR)](#commercial-or-internal-ca-csr). | No (except the CSR buttons) |
| **3. Import & enable** | **Step A**: import the PFX on all selected servers. **Step B**: enable it for IIS and SMTP, and for POP3/IMAP4 if you tick that option (see [POP3 and IMAP4](#pop3-and-imap4)). **Step C**: update the SMTP connectors and the hybrid configuration (see [SMTP connectors](#smtp-connectors-default-frontend)). **Step D** (hybrid, optional): the Exchange Online connectors (see [Hybrid](#hybrid-exchange-online)). The old certificate stays on the servers. Below the steps: [Roll back from snapshot](#rollback), [Create Edge Transport package](#edge-transport-servers) and [Create HAProxy package](#haproxy-tls-termination). | Yes |
| **4. Verify** | Checks that Exchange has the new certificate enabled for IIS and SMTP and that it is served on port 443 (and 995/993 for POP/IMAP). You can add extra endpoints, such as `mail.contoso.com` or a load balancer address, to check too; they must serve the new certificate. **Rolling restart** restarts IIS and Frontend Transport one server at a time if a server still serves the old certificate. | No (except Rolling restart) |
| **5. Remove old certificate** *(optional)* | Click **Load candidates**. The `Blockers` column shows why a certificate can't be removed yet. Select the rows to remove and confirm. | Yes |
| **6. Admin tools** | Report, URLs, security checks, DANE/MTA-STS, hybrid checks, updates. See [Admin tools](#admin-tools-tab-6). | Only the buttons ending in `...` |
| **7. Cloud mailboxes** | Find Exchange Online mailboxes without an on-premises remote mailbox and link them, one user at a time (new AD user, existing AD user, or already synced user; Entra Connect Sync or Cloud Sync). See [Cloud mailboxes](#cloud-mailboxes-without-an-on-premises-object-tab-7). | Only the buttons ending in `...` |
| **8. Maintenance** | Patch the DAG member the tool runs on: Pre-flight, Enter maintenance, Prerequisites, OS tuning, Status, Exit maintenance. See [Server maintenance](#server-maintenance-tab-8). | Enter, Prerequisites, OS tuning and Exit (asks first, follows Dry run). Never reboots without asking |

## Certificate already issued or installed

If you closed the tool after issuing or enabling a certificate, for example before you knew about Step C, you don't need to request it again. Tab 2 has two ways to pick it up:

- **Load last Let's Encrypt/ACME certificate** finds the certificates Posh-ACME saved for the current Windows user, in `%LOCALAPPDATA%\Posh-ACME\…\fullchain.pfx` (or `POSHACME_HOME` if set). It loads the newest one with its saved PFX password and validates it. The log lists all the certificates it found, newest first.
- **Or installed → Use installed certificate** uses a certificate that is **already in Exchange**. The list contains every CA-issued certificate on the selected servers, with the one bound to IIS and expiring last at the top. No PFX is needed. You can then run Step B or Step C on tab 3, **Verify** on tab 4 and **Remove old** on tab 5 as usual.
  - If the certificate is installed on only some of the servers, **Step A** copies it to the others. It does this with `Export-ExchangeCertificate` from a server where the private key is **exportable**. If the key isn't exportable, which is the default, Step A says so, and you need the original PFX: use **Load last Let's Encrypt/ACME certificate**, or tick *Mark private key as exportable* the next time you import.

## Commercial or internal CA (CSR)

For a certificate from DigiCert, Sectigo, GlobalSign and so on, or from your own AD CS, tab 2 has **Or CSR**:

1. Enter the names in the names list on **tab 1b** (the first one becomes the subject CN). Unlike ACME, internal names are allowed here, for internal CAs.
2. Click **Create CSR (names from tab 1b)...** and choose where to save the `.req` file. The key pair is created on the **first selected server**, with an exportable private key, so Step A can copy the issued certificate to the other servers later.
3. Submit the `.req` to your CA. For AD CS, the log shows the `certreq -submit -attrib "CertificateTemplate:WebServer" …` command.
4. Click **Complete pending request (.cer / .p7b)...** and pick the issued file (`.cer`, `.crt`, `.p7b` or `.pem`; not a PFX). The tool finds the pending request with the same **public key** as the issued certificate, imports the certificate on that server only, checks that it has its private key, and then uses it like **Use installed certificate**. If the request was made for the same name on several servers, the others are left alone. The tool refuses to import when:
   - the certificate was issued for a request whose public key matches none of the pending requests;
   - several servers have a request for that name and their keys can't be read. Select only the right server on tab 1.

   If only the name matches and the imported copy turns out to have no private key, the tool removes that copy again. Continue with tab 3.

If the CA sent an intermediate certificate, it must be in the *Intermediate Certification Authorities* store of every server. The chain check on tab 2 shows whether it's missing.

## Auth (OAuth) certificate

Exchange signs OAuth tokens with the self-signed *Microsoft Exchange Server Auth Certificate*. It is valid for 5 years, and when it expires or is missing on a server, OWA/ECP sign-in, hybrid free/busy and other OAuth features fail. The inventory on tab 1 logs a warning when it expires within 60 days or is missing on a selected server.

**Renew / copy Auth certificate...** on tab 1:

| Situation | What it does |
|---|---|
| Valid for 60 days or more, on every selected server | Nothing |
| Valid for 60 days or more, missing on some selected servers | Copies it there (`Export-ExchangeCertificate` / `Import-ExchangeCertificate`) |
| `Get-AuthConfig` doesn't answer | Stops and changes nothing, because the current Auth certificate is unknown. It never treats a failed lookup as "no Auth certificate". |
| Expires within 60 days, but still valid for 3 days or more and present on every selected server | **Schedules the rotation** ([Microsoft's procedure](https://learn.microsoft.com/en-us/exchange/plan-and-deploy/integration-with-sharepoint-and-skype/maintain-oauth-certificate)). It creates a new certificate with `New-ExchangeCertificate` on the first selected server and copies it to all selected servers. Then it runs `Set-AuthConfig -NewCertificateThumbprint … -NewCertificateEffectiveDate <now + 49 hours>`. Nothing changes for users at that point. Exchange's AuthAdmin servicelet, which runs every 12 hours, makes it current on that date (event 2014, *MSExchange AuthAdmin*). No publishing, no clearing and no restarts. |
| Exchange has switched to the scheduled certificate | Offers the last step Microsoft recommends: recycling the OWA and ECP app pools on each server, without restarting services. |
| A new certificate is already scheduled | Doesn't create another one. It copies the scheduled certificate to the selected servers that don't have it, and offers the Entra ID upload in hybrid. |
| Expired, missing on a server, or less than 3 days left | Replaces it **now**. It creates and copies the new certificate as above, then runs `Set-AuthConfig -NewCertificateThumbprint … -NewCertificateEffectiveDate (Get-Date)`, `-PublishCertificate` and `-ClearPreviousCertificate`. Finally it restarts *MSExchangeServiceHost* and recycles the OWA and ECP app pools on each server through PowerShell remoting. |

- **Select all Exchange servers** on tab 1 first; the confirmation warns about servers that aren't selected.
- **`Set-AuthConfig` changes last**: only after the new certificate is on every selected server. The log contains the rollback command.
- **Hybrid**: the tool offers to upload the current and the next certificate to Entra ID right afterwards (see [Hybrid](#hybrid-exchange-online)). With a scheduled rotation this happens **before** the switch, so free/busy and MailTips keep working throughout.
- **Following the rotation**: the tool remembers it in `%LOCALAPPDATA%\ExchangeCertTool\auth-rotation.json`. The inventory on tab 1 shows:
  - the scheduled certificate and its date;
  - that Exchange has switched, when it has;
  - a warning if Exchange hasn't switched more than 12 hours after the date;
  - a warning if the scheduled certificate is missing on a server.
- **Tab 5** never removes the current, previous or next Auth certificate.

## SMTP connectors (Default Frontend)

If a receive connector has no `TlsCertificateName`, Exchange offers the certificate that matches the **connector FQDN** on STARTTLS. On the **Default Frontend \<server\>** connector (port 25, where internet mail arrives), the FQDN is normally the server's own name, such as `ex01.contoso.local`, so senders get the server's **self-signed** certificate even after you install a public one. Opportunistic TLS still works, but partners that enforce TLS, MTA-STS, DANE and hybrid mail flow expect the public certificate.

**Step C** on tab 3 fixes this without changing the connector FQDN. Changing the FQDN on Default Frontend can break Kerberos authentication between Exchange servers, so the tool leaves it alone.

| Connector | What Step C does |
|---|---|
| Any Send or Receive connector with `TlsCertificateName` set to the **old** certificate (e.g. *Outbound to Office 365* and *Default Frontend* after running the HCW) | Switches it to the new certificate. This is needed at every Let's Encrypt renewal, because the issuing CA name changes between certificates (R10, R11, R12 …). |
| **Default Frontend** (port 25) with no `TlsCertificateName`, when its FQDN is not on the new certificate | Pins the new certificate (on by default, can be unticked) |
| **Client Frontend** (port 587, SMTP submission) | Same, but only if you tick the option |
| A frontend connector whose FQDN *is* on the new certificate | Nothing; Exchange already picks the new certificate |
| A connector pinned to some other certificate, and the backend **Default \<server\>** connector (port 2525) | Nothing |

Use **Preview connector changes** to see the plan, which is also shown after validation. Step C refuses to pin a certificate on a server where it isn't enabled for SMTP yet: run Step B first, otherwise STARTTLS stops working (event 12014). For every change, the log contains the rollback command with the previous value. After Step C, wait a few minutes for transport to pick up the change, then run **tab 4**. The *SMTP :25 STARTTLS* check passes when the new certificate is served, and fails if the connector is pinned but the old certificate is still offered.

Step C also updates the **hybrid configuration** (`Get-HybridConfiguration`) when its `TlsCertificateName` points to the old certificate, so the next HCW run doesn't put the old certificate back.

If the hybrid configuration points to a **different certificate than the hybrid send connector** (*Outbound to Office 365*), Step C shows the row as **align**. This often happens after connectors were updated by hand with `Set-SendConnector` / `Set-ReceiveConnector` only. The HCW starts from that value, so a rerun would pin the connectors to a certificate that may no longer be installed. **align** sets the hybrid configuration to whatever the send connector uses after Step C, provided that certificate is installed or is the new one. Otherwise the row stays **none** and the note asks you to check both. Mail flow doesn't change, since only the stored setting is changed. Like the other rows, it is confirmed, snapshotted and can be rolled back.

Tab 5 won't remove the old certificate while any connector still points to it.

## Hybrid (Exchange Online)

**For a normal renewal you don't need to rerun the Hybrid Configuration Wizard (HCW).** What each side checks:

| Where | Setting | Compares | Updated by |
|---|---|---|---|
| On-premises *Outbound to Office 365* send connector, *Default Frontend* receive connector, hybrid configuration | `TlsCertificateName` | **Issuer and subject**. This changes at most Let's Encrypt renewals (R10/R11/R12…) | Step C |
| Exchange Online *Inbound from …* connector | `TlsSenderCertificateName` | **Name only**, e.g. `mail.contoso.com` or `*.contoso.com` | Step D, only if the name changed |
| Exchange Online *Outbound to …* connector | `TlsDomain` (with `TlsSettings DomainValidation`) | **Name only** | Step D, only if the name changed |
| Dedicated Exchange hybrid app in Entra ID | Key credentials | The **Auth** certificate | *Upload Auth certificate to Entra ID* |

**Step D (tab 3)**: *Check Exchange Online connectors* signs in with the `ExchangeOnlineManagement` module (interactive, MFA works) and lists the on-premises connectors in Exchange Online. *Step D: Update* changes a connector only when:
- the new certificate no longer covers its name;
- and the connector was created by the HCW, or its name belongs to one of your Exchange certificates. Connectors for other systems, such as a mail gateway, are left alone.

The new value is the subject CN of the new certificate, which is what the HCW sets. Run it right after Step C: once the name is changed, Exchange Online no longer accepts the old certificate. The old values go into `logs\Snapshot_*_before-StepD.json`, and **Roll back from snapshot** restores them once you're signed in. Unattended `-Renew` keeps the same names, so it never needs Step D; it refuses to continue if the names don't match.

**Upload Auth certificate to Entra ID (tab 1)**: for hybrid deployments that use the [dedicated Exchange hybrid app](https://learn.microsoft.com/en-us/exchange/hybrid-deployment/deploy-dedicated-hybrid-app). The tool:
1. exports the current and next Auth certificates as public `.cer` files (no private key) to `logs\AuthCertUpload_*`;
2. downloads Microsoft's [ConfigureExchangeHybridApplication.ps1](https://microsoft.github.io/CSS-Exchange/Hybrid/ConfigureExchangeHybridApplication/) and **runs it only if its Microsoft Authenticode signature is valid**;
3. starts it in a new PowerShell window with `-UpdateCertificate -CertificateMethod File`. Sign in there and answer its questions.

The script also removes expired certificates from the app. If your hybrid still uses the older shared service principal (no dedicated app), the dialog says so: there is no app to upload to yet. Set it up first, as below.

### Dedicated app or shared service principal?

Since **31 October 2025**, Exchange Online blocks EWS through the old shared service principal, so free/busy, MailTips and profile photos between on-premises and Exchange Online only work with the [dedicated Exchange hybrid app](https://learn.microsoft.com/en-us/exchange/hybrid-deployment/deploy-dedicated-hybrid-app). **Check hybrid app (dedicated?)** on tab 1 checks what Microsoft requires, and changes nothing:

| Check | Where it looks | Dedicated app when |
|---|---|---|
| App ID | `Get-AuthServer`, the *evoSTS* entry | `ApplicationIdentifier` is set (one per tenant) |
| Feature enabled | `Get-SettingOverride`, section `ExchangeOnpremAsThirdPartyAppId` | `Enabled=true` is present. The HCW creates the app but **doesn't** add this. |
| Server builds | `ExSetup.exe` file version on each mailbox server, through PowerShell remoting | 2016 CU23 / 2019 CU14 / CU15 with the April 2025 HU or later (15.1.2507.55, 15.2.1544.25, 15.2.1748.24), or Exchange SE. `AdminDisplayVersion` shows only the CU, so it isn't used. |
| Live test | `Test-OAuthConnectivity -Service EWS -TargetUri https://outlook.office365.com` with an on-premises mailbox | `Success`, and the token's `FullId` contains the app ID |

| Result | Meaning | What to do (the tool shows it) |
|---|---|---|
| **Dedicated** | All good | After each Auth renewal, **Upload Auth certificate to Entra ID**. Once, remove the old certificates from the shared service principal (CVE-2025-53786). |
| **Incomplete** | App ID present, but no setting override (typical after the HCW), or not every tenant has an app | Enable the feature with the setting override |
| **Shared** | No app ID: the old shared service principal | Create the app with Microsoft's script |
| **No OAuth** / **Not hybrid** | No evoSTS auth server | Nothing to upload |

Servers with a build that's too old, and a live test that fails or returns a token without the app ID, are listed as problems. A build that can't be read (no remoting) is reported as unknown, not as too old. The inventory on tab 1 also logs a one-line result, without the builds and the live test. Whether the shared service principal still holds old certificates can't be seen from on-premises.

**Set up dedicated hybrid app...** (tab 1) runs the check again and does the next step. It asks before every change, and Dry run applies:

| Check result | What the button does |
|---|---|
| **Incomplete**: the app exists but the feature isn't enabled | The tool runs Microsoft's commands itself: `New-SettingOverride -Name EnableExchangeHybrid3PAppFeature -Component Global -Section ExchangeOnpremAsThirdPartyAppId -Parameters Enabled=true`, then `Get-ExchangeDiagnosticInfo … -Argument Refresh` on each server. The undo command is logged. |
| **Shared**: no app yet | Downloads Microsoft's [ConfigureExchangeHybridApplication.ps1](https://microsoft.github.io/CSS-Exchange/Hybrid/ConfigureExchangeHybridApplication/), checks its Microsoft signature, and runs `-FullyConfigureExchangeHybridApplication` in a new **Exchange Management Shell** window. Sign in there as a Global Administrator or Application Administrator and answer its questions. The script creates the app, grants the permission with admin consent, uploads the Auth certificate, sets the app ID and the setting override, and removes the certificates from the shared service principal. |
| **Dedicated** | Nothing to set up. If the live test passes, it offers the clean-up of the shared service principal (`-ResetFirstPartyServicePrincipalKeyCredentials`, Global Administrator, new window). It doesn't offer the clean-up while the live test fails. |
| **Not hybrid / no OAuth** | Nothing |

Before the all-in-one setup, the tool checks that it can work here. It refuses, with a list of what's wrong, if:
- this machine isn't an Exchange mailbox server;
- this server's build doesn't support the dedicated app;
- it's Server Core;
- `login.microsoftonline.com` or `graph.microsoft.com` can't be reached over HTTPS.

It then shows Microsoft's **split** setup instead (create the app on a machine with internet access, then configure Exchange), with your tenant ID and remote routing domain filled in.

- **Several tenants:** run the setup once per tenant, signing in with an account of that tenant.
- **A cloud other than the worldwide one** (GCC High, 21Vianet …): run the script yourself with `-AzureEnvironment`.
- **Timing:** it can take up to 60 minutes until Exchange uses the app. Then click **Check hybrid app** again.

**When to still run the HCW**: to set up hybrid, to change hybrid features, or if you prefer it. Its *Update Secure Mail Certificate for connectors* option does what Steps C and D do. A full HCW run can reset connector settings you have customised.

## POP3 and IMAP4

Tick *Also enable it for POP3 and IMAP4* on tab 3 only if clients use them. Step B then enables the certificate for POP and IMAP too. If `X509CertificateName` in `Get-PopSettings`/`Get-ImapSettings` is not a name on the new certificate, the tool changes it (the log contains the previous value). The name comes from the field **POP/IMAP host name** under the POP/IMAP option on tab 3. When you tick the option, the field is filled with a suggestion, which you can change. Suggestions are tried in this order:
1. a host from the POP/IMAP `ExternalConnectionSettings` / `InternalConnectionSettings` that is on the certificate;
2. the current name, if it is on the certificate;
3. the first name on the certificate that isn't a wildcard;
4. for wildcard-only certificates with none of the above, `mail.<domain>`, with a warning.

Step B refuses a name typed there that isn't on the certificate, before it changes anything. It restarts the running POP3 and IMAP4 services only when something changed: the name, or the certificate was just enabled for POP/IMAP. Tab 4 then checks ports 995 and 993.

## Mail flow checks

Validation on tab 2 also checks things that break mail flow even though the certificate is otherwise fine. In the GUI they are warnings in the report; [automatic renewal](#automatic-renewal--renew) stops before changing Exchange.

| Check | Problem when |
|---|---|
| **Hybrid** | The CN in the hybrid configuration's `TlsCertificateName` is not on the new certificate. Exchange Online checks this name, so run Step D right after Step C. Unattended renewals stop here. |
| **MX** | An MX host of an authoritative accepted domain (up to 20 domains) is on the current certificate but not on the new one. MX hosts that aren't on either certificate, such as Exchange Online Protection or a mail gateway, are ignored. |
| **DANE** | `_25._tcp.<mx>` has TLSA records, and none matches the new certificate. The report shows the `3 1 1` record to publish. Publish it next to the existing record and wait for its TTL before Step B and C, or DANE-validating senders, including Exchange Online, stop delivering. |
| **Client Authentication EKU** (warning only) | The current certificate has it and the new one doesn't. Exchange also presents this certificate as a client on outgoing SMTP, so partners that require mutual TLS may reject it. Public CAs are phasing this EKU out. |

`Resolve-DnsName` can't query TLSA records, so the DANE check uses DNS-over-HTTPS at `dns.google`, then `cloudflare-dns.com`. If neither is reachable, the check is skipped with an INFO line.

## Rollback

Before Step B and before Step C change anything, the tool saves the current configuration to `logs\Snapshot_<timestamp>_before-StepB.json` (or `before-StepC`). Step D saves the Exchange Online connector values to `before-StepD`, and rolling those back needs a sign-in first (**Check Exchange Online connectors**). The snapshot holds, per server, the IIS certificate (including a self-signed one, if the server had no CA certificate yet), the internal transport certificate and the POP/IMAP `X509CertificateName` (an empty value is restored as empty), plus the `TlsCertificateName` of all Send connectors, the Receive connectors of the selected servers and the hybrid configuration.

**Roll back from snapshot...** on tab 3 compares the current configuration with the snapshot you choose, shows the commands that restore it, and runs them after you confirm (Dry run applies). Only values that differ are changed. The new certificate stays installed. IIS can only go back to a certificate that is still installed, so keep the old certificate until you're sure: once tab 5 has removed it, the log says that IIS can't be rolled back on that server.

## Edge Transport servers

Edge servers aren't in Active Directory, so the tool can't import the certificate on them. After you validate a **PFX** on tab 2, **Create Edge Transport package...** on tab 3 creates `logs\EdgePackage_<timestamp>` with `certificate.pfx` and `Install-EdgeCertificate.ps1`. Copy the folder to each Edge server and run the script in an elevated Exchange Management Shell:

```powershell
.\Install-EdgeCertificate.ps1 -WhatIf                   # show what would happen
.\Install-EdgeCertificate.ps1                           # import (asks for the PFX password) and enable for SMTP
.\Install-EdgeCertificate.ps1 -UpdatePinnedConnectors   # also switch receive connectors pinned to another certificate
```

The script keeps the internal transport certificate, so the Edge Subscription stays valid and doesn't need to be recreated. The PFX password is not stored in the package. **Delete the folder afterwards**: it contains the private key. The package needs the PFX file, so it isn't available with *Use installed certificate*.

## HAProxy (TLS termination)

You need this only if HAProxy **decrypts** TLS (`bind ... ssl crt ...`). With TCP passthrough, HAProxy needs no certificate.

After you validate a **PFX** on tab 2, **Create HAProxy package...** on tab 3 creates `logs\HaproxyPackage_<timestamp>` with `certificate.pfx` and `install-haproxy-cert.sh`. To use a free certificate, load it with **Load last Let's Encrypt/ACME certificate** on tab 2. Copy the folder to the HAProxy host and run as root:

```bash
scp -r HaproxyPackage_<timestamp> root@haproxy:/root/
bash install-haproxy-cert.sh --check                         # convert and verify only
bash install-haproxy-cert.sh                                 # install to /etc/haproxy/certs/<name>.pem
bash install-haproxy-cert.sh /etc/haproxy/certs/exchange.pem # or to the file your 'crt' line uses
```

The script:
1. converts the PFX with `openssl` **on the HAProxy host**, so the key is never written unencrypted on Windows;
2. checks the thumbprint and that the key belongs to the certificate;
3. writes certificate + chain + key with mode `600`;
4. backs up the previous file to `/root/haproxy-cert-backups` (not into the certificate folder, because HAProxy loads every file in a `crt` folder). Each backup is named `<file>.<timestamp>`, with `-1`, `-2`... added if a backup from the same second exists, so a backup is never overwritten;
5. runs `haproxy -c` and reloads HAProxy. If the check fails, it puts the previous file back.

Settings: `HAPROXY_CFG`, `BACKUP_DIR` and `PFXPASS` (asked for if not set). Then add the HAProxy address on tab 4 to check it. **Delete the folder afterwards**, because it contains the private key.

## Free certificates (ACME)

![Free certificate tab](docs/free-certificate-tab.png)

### Certificate authorities

| Certificate authority | Account needed | EAB credentials (first request only) | Staging available |
|---|---|---|---|
| **Let's Encrypt** | No | No | Yes |
| **ZeroSSL** | No | Yes. Click **Get from e-mail** to generate them from the contact e-mail, or copy them from *app.zerossl.com → Developer → EAB Credentials* | No |
| **Google Trust Services** | Google Cloud project | Yes. In Cloud Shell, run `gcloud services enable publicca.googleapis.com` then `gcloud publicca external-account-keys create`. Use `keyId` as the KID and `b64MacKey` as the HMAC key. The credentials expire after 7 days if unused. For **staging**, run `gcloud config set api_endpoint_overrides/publicca https://preprod-publicca.googleapis.com/` before creating them. | Yes |
| **SSL.com** (RSA) | Free SSL.com account | Yes, from the SSL.com dashboard | No |
| **Actalis** | Free Actalis account | Yes, from the Actalis dashboard | No |

EAB (External Account Binding) credentials link your ACME account to your account at the CA. They're needed only the first time: Posh-ACME keeps the account for each CA, so later requests and renewals don't need them. The HMAC key is a password field and is never written to the log.

All of these issue publicly trusted 90-day domain-validated certificates, which Exchange accepts. SSL.com's ECC endpoint is left out because Exchange needs RSA certificates. Each CA's terms and rate limits can change, so check them before relying on a CA.

### Steps

1. Click **Install Posh-ACME** if the module is missing. It installs for the current user from the PowerShell Gallery. The tool looks for the module on `PSModulePath` and also in the PowerShell 7 module folders, your Documents folders (including OneDrive and redirected Documents), Program Files, and a `Modules` folder next to the script. It then loads the module by its full path. If it still shows **NOT found**, the log lists every folder it checked. Click **Re-check** after installing it in another window.
2. Choose the **certificate authority**. For the first run, keep **Let's Encrypt - Staging** (or Google Staging). Staging uses the full validation process but issues an untrusted certificate. The tool refuses to import staging certificates.
3. Tick the subscriber agreement. The e-mail address is optional, except for **Get from e-mail** with ZeroSSL. Fill in the EAB fields if the CA needs them.
4. Check the **names**. When the tool starts, it fills them in from the CA-issued certificate currently bound to IIS on the selected servers: the subject CN comes first, then the SANs. If the servers use different certificates, their names are combined. If a name is a wildcard, the tool switches to DNS-01. If IIS only has a self-signed certificate, it uses the Exchange URLs instead. The tool never overwrites names you typed. To refill the list, use **Fill from current certificate** or **Fill from Exchange URLs**. Internal names such as `.local`, plain server names and IP addresses are always skipped.
5. Choose a challenge type:

   | Challenge | Use when | Notes |
   |---|---|---|
   | **HTTP-01** | Port 80 for your mail names reaches the Exchange servers (directly or through a load balancer) | Click **Test HTTP-01 setup** first. It writes a test file to each server's webroot (default `\\{fqdn}\C$\inetpub\wwwroot`), requests it with the certificate name as Host header, and reports redirects, `Require SSL` and 404 errors. A `web.config` in `/.well-known/acme-challenge/` turns off HTTP redirects for that folder only. No wildcards. |
   | **DNS-01 manual** | Port 80 is closed, or you need a wildcard | Click **Request certificate**. Create the TXT records shown, click **Check DNS records** until all are visible, then click **Continue (records added)**. |
   | **DNS-01 automatic: Cloudflare** | Your public DNS is on Cloudflare | See [Cloudflare DNS](#cloudflare-dns) below. Works with wildcards and with port 80 closed. |
   | **DNS-01 automatic: other provider** | Your DNS host has an API | Pick a plugin, click **Show parameters**, and enter the arguments as `Name=Value` lines. Put `secure:` before secrets, for example `CFToken=secure:xxxx`. Secrets are never written to the log. |

6. Click **Request certificate**, with Dry run unticked. When the certificate is issued, the tool removes the challenge files or records and opens tab 2 with the PFX already validated. Then continue with tab 3 as usual.
7. When it works on Staging, switch to a production CA and request again.

### Cloudflare DNS

When your public DNS is hosted on Cloudflare, the tool creates and deletes the `_acme-challenge` TXT records through the Cloudflare API. You don't need to open port 80, and wildcards work. If the names on the certificate resolve to Cloudflare nameservers, the tab shows **"Detected: … uses Cloudflare DNS"**.

1. **Create an API token.** Go to *dash.cloudflare.com → My Profile → API Tokens → Create Token* and use the **Edit zone DNS** template. It needs these permissions:
   - **Zone → DNS → Edit**
   - **Zone → Zone → Read**

   Under *Zone Resources*, choose your zone, or *All zones* if the certificate covers several. Don't use the Global API Key.
2. Select **DNS-01 automatic: Cloudflare (API token)** and paste the token. Typing a token selects this option automatically.
3. Click **Test Cloudflare token**. It checks:
   - that the token is active (for account-owned tokens this check shows INFO instead, which is expected);
   - that each name maps to a Cloudflare zone, using the deepest matching zone, so delegated sub-zones work;
   - that it can read DNS records;
   - **with Dry run off**, that it can write, by creating and immediately deleting one `_certtool-test-….<zone>` TXT record.
4. Click **Request certificate**. The same check runs again before ordering, so a bad token stops the request before the CA is contacted.

The token is never written to the log. If you tick **Remember the token**, it is stored in `%LOCALAPPDATA%\ExchangeCertTool\cloudflare-token.dpapi`, encrypted with Windows DPAPI, as soon as you tick the box (and again when you change the token or close the tool), so it also survives the restart after a self-update. Only the same Windows user on the same server can decrypt it, and it is loaded again the next time the tool starts, which makes renewals quicker. Untick the box to delete the saved token.

Proxied (orange-cloud) records don't matter, because DNS-01 only uses TXT records.

Posh-ACME keeps the account, the orders and the issued files in `%LOCALAPPDATA%\Posh-ACME` for the user who ran the tool. The log shows the PFX path. The PFX password is stored with the order: `(Get-PAOrder <name>).PfxPass`.

**Renewal:** these certificates are valid for 90 days at most, and the industry maximum keeps shrinking (47 days by 2029). Either run the tool again about every 60 days (request, validate, import and enable on tabs 1b to 4, then remove the old certificate on tab 5), or set up [automatic renewal](#automatic-renewal--renew).

**Rate limits:** Let's Encrypt production allows 5 duplicate certificates per week and 50 certificates per registered domain per week. Other CAs have their own limits. Test on Staging first.

## Automatic renewal (-Renew)

`-Renew` runs the same steps as the GUI without showing it, for a scheduled task. It renews free ACME certificates only.

**One-time setup**

1. In the GUI, as the Windows user that will run the task, request a certificate from a **production** CA with **HTTP-01**, **Cloudflare** or a **DNS plugin** (DNS-01 manual can't run unattended), with **all** mailbox servers selected. For Cloudflare, tick **Remember the token**. When the certificate is issued, the tool saves the settings to `%LOCALAPPDATA%\ExchangeCertTool\renewal.json`: CA, names, challenge type, key length, e-mail and servers. Plugin arguments are encrypted with DPAPI.
2. On tab 1b, under **Automatic renewal (scheduled task)**, set the daily time, an optional e-mail address for the report and, if you want it, **Remove the old certificate**. Click **Create renewal task...**.
   - Windows asks for **your** password. The task must run as the same user as step 1, because the Posh-ACME account, the Cloudflare token and the settings are stored in that user's profile and encrypted for that user.
   - The password goes to Task Scheduler only. The tool never logs or saves it.
   - The task *ExchangeCertTool renewal* runs daily, whether you're logged on or not, with highest privileges: `powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File "<this script>" -Renew -Live [-RemoveOld] [-NotifyTo …] -LogDirectory "<logs>"`. Clicking the button again replaces it.
   - The account needs the *Log on as a batch job* right. Administrators have it by default, unless a GPO removes it.
   - A daily run is fine: it ends at once while the current certificate has more than `-RenewDays` (30) days left.
3. Click **Test the task...**. The tool registers a temporary copy of the task **without `-Live`** and with `-ForceRenew`, starts it through Task Scheduler and waits until it finishes. It then shows the run's log and exit code on screen and deletes the temporary task. Nothing is requested from the CA and nothing changes in Exchange.

   This proves the task can start the script, load the Exchange cmdlets and read the renewal settings and secrets in the task's own context. That context is where scheduled scripts usually fail.

**After you change the account's password**, click **Create renewal task...** again: Task Scheduler keeps the old password, and the task stops running until it gets the new one. Then click **Test the task...**.

To create the task by hand instead:

```powershell
$cred    = Get-Credential "$env:USERDOMAIN\$env:USERNAME"
$action  = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument '-NoProfile -STA -ExecutionPolicy Bypass -File "C:\Scripts\ExchangeCertTool.ps1" -Renew -Live -RemoveOld -NotifyTo admin@contoso.com'
$trigger = New-ScheduledTaskTrigger -Daily -At 3am
Register-ScheduledTask -TaskName 'ExchangeCertTool renewal' -Action $action -Trigger $trigger -RunLevel Highest -User $cred.UserName -Password $cred.GetNetworkCredential().Password
```

**What a run does**

1. Checks the days left on the certificate bound to IIS on the saved servers. With 30 days or more left, it stops (exit code 0, no e-mail).
2. Reuses a certificate that an earlier run already issued but didn't install, so repeated failures don't use up the CA's rate limits. Otherwise it requests a new one with the saved settings. A certificate that is already on IIS is never reused, so `-ForceRenew` always gets a new certificate.
3. Validates it. It **stops before changing Exchange** if the new certificate no longer covers a name that the current one covers, or if a [mail flow check](#mail-flow-checks) finds a problem.
4. Runs Step A, B and C. Step C only switches connectors that are pinned to the old certificate, and aligns the hybrid configuration with the *Outbound to Office 365* connector; it doesn't pin new ones. POP/IMAP is included only if the old certificate was enabled for it. If a step logs an error, the run stops; the snapshot from Step B or C can be restored on tab 3 with **Roll back**.
5. Verifies every server, retrying once after 2 minutes.
6. With `-RemoveOld`, removes the previous IIS certificate, with the same safety checks as tab 5.
7. With `-NotifyTo`, e-mails the log (subject `[ExchangeCertTool] Certificate renewal OK|FAILED|DRYRUN on <server>`).

Without `-Live`, the run is a dry run: it stops before the ACME request (or, if it can reuse a saved certificate, after logging Steps A to C). Exit code 0 means renewed, nothing to do, or dry run; 1 means it failed. Servers added to the organization after the setup aren't included: the log warns about them, and you repeat step 1 with all servers selected.

## Admin tools (tab 6)

Checks are read-only. Buttons ending in `...` change something: they ask first and follow **Dry run**. The results go to the log, and problems are also shown in a dialog.

### Certificate expiry report

**Run report now** lists every certificate in use, with its status: OK, WARN within the warning days (default 30; 60 for the Auth certificate), CRITICAL within 7 days, or EXPIRED. It covers:
- the Exchange certificates that have services, once per certificate, with the servers it's on;
- the Auth certificate (current and next), and a missing one;
- every Send/Receive connector and the hybrid configuration pinned to a certificate. A pin to a certificate that isn't installed is CRITICAL, because STARTTLS on that connector fails;
- what each server **really serves** on 443 and 25, and on each **extra endpoint**: a load balancer, HAProxy, or Edge on `:25`.

**Create daily report task...** registers *ExchangeCertTool certificate report*. It runs as you (the password goes to Task Scheduler only) and runs `-Report`, which e-mails the result. With *E-mail only when something expires soon or is wrong*, a day where everything is OK sends nothing. The report also mentions a newer tool version. Exit codes: 0 OK, 1 warning or critical, 2 the report failed.

```powershell
powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File .\ExchangeCertTool.ps1 -Report -WarnDays 30 -ReportEndpoints lb.contoso.com,edge01.contoso.com:25 -ReportOnlyProblems -NotifyTo admin@contoso.com
```

### Exchange URLs (namespace)

**Check URLs** compares, on the selected servers:
- `InternalUrl` and `ExternalUrl` of OWA, ECP, EWS, OAB, ActiveSync and MAPI;
- the Autodiscover SCP;
- the Outlook Anywhere host names.

They're compared with the names on the certificate: the validated new one, otherwise the one on IIS. **Fix URLs...** sets the ones that aren't on the certificate to the **namespace** and the **Autodiscover** name. When the boxes are empty, the tool suggests them:
1. the host the URLs already use, if it's on the certificate;
2. otherwise `mail.<domain>` (`autodiscover.<domain>` for Autodiscover) when the certificate covers it.

It never suggests the bare mail domain (usually your website) unless the certificate has nothing else, and it warns if you enter it. It handles each value as follows:

| Value | What happens |
|---|---|
| On the certificate already | Left alone |
| Internal (`.local`, single-label) or another name | Changed; the path is kept (`/owa`, `/EWS/Exchange.asmx` …) |
| Empty `ExternalUrl` / Outlook Anywhere external host | Left empty, unless you tick *Also fill empty external URLs* |
| PowerShell virtual directory | Never touched (it must keep the server name) |

Outlook Anywhere keeps its `*ClientsRequireSsl` and authentication settings.

- **Before changing anything**, the tool shows how the names resolve from the server. Internal clients need **split DNS** for the namespace.
- **Rollback:** every change is logged, and `logs\Rollback-URLs_<timestamp>.ps1` holds the commands that restore the old values.

### Server security

**Check TLS and Extended Protection** reads each selected server through PowerShell remoting:

| Check | Problem when |
|---|---|
| TLS 1.2 (Schannel, server and client) | Disabled: **FAIL** |
| TLS 1.0 / 1.1 | Not disabled. Shown as INFO, with Microsoft's advice to disable them once clients are ready. |
| .NET 4 `SystemDefaultTlsVersions` and `SchUseStrongCrypto` (64- and 32-bit) | Not `1`: **FAIL** |
| Any of these settings | Different between servers: **WARN**, because servers behind one load balancer should match. TLS protocols are compared by their effective state (on, off, Windows default; TLS 1.2 not set counts as on), so `Enabled` = 1 / `DisabledByDefault` = 0 equals a value that isn't set. The .NET values are compared as they are. PowerShell remoting fields such as `PSComputerName` are never compared. |
| Extended Protection (`applicationHost.config`, token checking per virtual directory) | On some servers and off on others: **WARN** |
| Outlook Anywhere `SSLOffloading` with Extended Protection on | **FAIL**, because Outlook can't connect |
| Load balancer endpoints (from the report and tab 4) with Extended Protection on | Serve a different certificate than Exchange: **FAIL** |
| Mitigation for the OWA zero-day **CVE-2026-145693** (exploited, no security update yet, December 2026) | No enabled outbound URL Rewrite rule adds `Content-Security-Policy` to OWA: **FAIL**, with what to do (see below) |

**CVE-2026-145693** is an XSS in Outlook on the web, triggered by a crafted e-mail. It affects Exchange SE, 2016 and 2019 (Exchange Online is not affected). Microsoft's mitigation is the same as for CVE-2026-42897: an outbound IIS URL Rewrite rule that adds a `Content-Security-Policy` header to OWA. The check looks for that rule by what it does, in `applicationHost.config` and the OWA `web.config` files, whatever its name (EEMS and EOMT name it differently). It doesn't trust the build number: EOMT (v26.11.10) skips every server on 15.2.2562.45 (July 2026 SU) or newer as "code fix applied", and EEMS was reported to skip it on the November 2026 SU, but that fix is for CVE-2026-42897 and does not cover this CVE. When the rule is missing, the result says:
- to install the IIS URL Rewrite module, if it's missing;
- how to unblock a blocked EEMS mitigation (`Set-ExchangeServer -MitigationsBlocked @{Remove='M2',...}`) or turn EEMS on;
- to use **Apply CVE-2026-145693 mitigation...** (below);
- or to apply it with [EOMT](https://aka.ms/UnifiedEOMT): `.\EOMT.ps1 -CVE "CVE-2026-42897"` (EOMT only knows the May ID, and skips every server on 15.2.2562.45 or newer).

**Apply CVE-2026-145693 mitigation...** adds exactly the rule EOMT creates, with EOMT's names, on the selected servers that don't have it, including servers EOMT skips: the outbound rule `EOMT OWA CSP - outbound` with the preCondition `EOMT OWA SPA HTML shell - precondition` on `Default Web Site/owa` (its `web.config`), which adds `script-src-attr 'none'` to the `Content-Security-Policy` of OWA's HTML pages. It asks first, follows Dry run, saves `logs\Rollback-OwaCsp_<time>.ps1` before writing, and reads each server again afterwards. Servers without the IIS URL Rewrite module are skipped. It works at once, without a restart. Try it on one server first and check that OWA opens. When a server has no mitigation, **Check TLS and Extended Protection** also offers to apply it right away.

**Remove CVE-2026-145693 mitigation...** removes that rule and its preCondition again, only the EOMT-named rule, so a rule the Emergency Mitigation Service added is left alone. OWA is then vulnerable again: use it after Microsoft's security update is installed, or when the mitigation breaks OWA. It asks first, follows Dry run and reads each server again afterwards. To undo it, apply the mitigation again.

The check changes nothing. The mitigation breaks OWA Print Calendar, may hide inline images, can make the OWACalendar.Proxy health set alert and published calendars return error 500, and doesn't protect Internet Explorer or Edge IE mode. Remove it once Microsoft's security update is installed.

**Fix TLS settings...** sets only the values the check reports as **FAIL**, on the selected servers, using the values in Microsoft's [Exchange Server TLS configuration best practices](https://learn.microsoft.com/en-us/exchange/plan-and-deploy/post-installation-tasks/security-best-practices/exchange-tls-configuration):
- TLS 1.2 disabled: `Enabled` = 1 and `DisabledByDefault` = 0 under `SCHANNEL\Protocols\TLS 1.2\Server` or `\Client`;
- .NET Framework 4.x (64- and 32-bit): `SystemDefaultTlsVersions` = 1 and `SchUseStrongCrypto` = 1.

It shows each change with the old value, asks first and follows Dry run (the Dry run box is locked while an action runs). The old values are saved as `logs\Rollback-TLS_<time>.ps1` before anything is written, so a write that fails half-way can still be rolled back. A value that was not set before is removed again. Each server is read again right after writing; a value that is still wrong, or a server that can't be read, is reported as an error, and the server is still in the restart list. A GPO that enforces a value is usually only applied again at the next policy refresh or at the restart, so this check doesn't catch it: **run the security check again after the restart**.

> [!IMPORTANT]
> - The values take effect only after a **restart**. Restart one server at a time, taken out of the load balancer first. The tool doesn't restart anything.
> - **TLS 1.0 and 1.1 are never changed.** Disabling them can break old clients, printers and partner systems; plan that with Microsoft's guide.

**Run Health Checker...** downloads Microsoft's [HealthChecker.ps1](https://microsoft.github.io/CSS-Exchange/Diagnostics/HealthChecker/) and runs it only if its Microsoft signature is valid. It runs in a new Exchange Management Shell window for the selected servers and opens its HTML report from `logs\HealthChecker_<timestamp>`.

### Kerberos for the load-balanced namespace (ASA)

**Check ASA** reads `Get-ClientAccessService -IncludeAlternateServiceAccountCredentialStatus` on the selected servers, and `setspn -Q http/<name>` for the namespace and Autodiscover names:

| Finding | Result |
|---|---|
| Some servers have the ASA credential, others don't | **FAIL**: Kerberos clients fail on those servers |
| Different ASA accounts | **FAIL** |
| SPN missing, on another account, or duplicated | **FAIL**, with the `setspn -S` command |
| No ASA at all | INFO: NTLM is used, and Kerberos is optional |

**Roll ASA credential...** runs Exchange's own `RollAlternateServiceAccountPassword.ps1 -ToEntireForest -GenerateNewPasswordFor <ASA>` in a new EMS window. That also gives the credential to servers that lack it. Setting up an ASA for the first time is described [by Microsoft](https://learn.microsoft.com/en-us/exchange/architecture/client-access/kerberos-auth-for-load-balanced-client-access).

### Mail security: DANE, MTA-STS, TLS-RPT

**Check DANE and MTA-STS** checks, for each public authoritative accepted domain:
- the MX hosts, and which of them are on these servers;
- **DANE**: whether a TLSA record of `_25._tcp.<mx>` matches the certificate served on port 25 now, and the validated new one;
- **MTA-STS**: the `_mta-sts` TXT record, the policy at `https://mta-sts.<domain>/.well-known/mta-sts.txt`, whether its `mx:` lines cover every MX, and whether port 25 serves a trusted certificate for the MX name. In `enforce` mode a mismatch is a FAIL;
- **TLS-RPT**: the `_smtp._tls` TXT record.

**DANE at a certificate change**, with the Cloudflare token from tab 1b:

1. **Publish TLSA for the new certificate (Cloudflare)...** adds `3 1 1 <SHA-256 of the public key>` for the new certificate next to the existing records. Wait for the TTL (an hour to be safe), then run Step B/C.
2. **Remove old TLSA records (Cloudflare)...** deletes, after the swap, only the `3 1 1` records that match neither the certificate served on port 25 nor the validated new certificate. `2 x x` (CA) records stay, and the log has the data to re-create what was deleted.

Publishing for an MX that has no TLSA yet needs the checkbox and active DNSSEC on the zone. Without Cloudflare, publish the record that the check shows at your DNS host.

**Create MTA-STS / TLS-RPT files** writes, under `logs\MtaSts_<timestamp>`:
- a policy per domain, in mode `testing` (or `enforce` if ticked), with the domain's MX hosts. Exchange Online Protection MX hosts are written as `*.mail.protection.outlook.com`;
- `README-DNS.txt` with the `_mta-sts` and `_smtp._tls` TXT records and the hosting steps.

Nothing is published.

### Hybrid: Graph API flow and free/busy

- **Check Graph API readiness**: since the May 2026 Hotfix Update, Exchange SE can use Microsoft Graph instead of EWS for hybrid free/busy, MailTips (automatic replies only) and photos. Archive in the cloud stays on EWS. The tool checks:
  - the dedicated hybrid app;
  - every server on **15.2.2562.41** or later;
  - Microsoft 365 **Global**, the only cloud where Microsoft supports it now;
  - the `RouteThroughMSGraph` setting override.
- **Enable Graph API flow...**: only when ready, runs Microsoft's `-FullyConfigureExchangeHybridApplication` again in an EMS window. Answer *Yes* to the Graph permissions there. The EWS permission stays.
- **Test free/busy setup**:
  - the hybrid app and the OAuth live test;
  - the IntraOrganizationConnector to `*.mail.onmicrosoft.com`: enabled, and its discovery endpoint reachable;
  - the organization relationship;
  - the EWS `ExternalUrl`: set, and in public DNS.

  When you're signed in to Exchange Online (tab 3, *Check Exchange Online connectors*), it also checks the cloud IntraOrganizationConnector and runs `Test-OAuthConnectivity` from Exchange Online to your EWS URL. It checks the configuration, but it doesn't look up a calendar.

## Cloud mailboxes without an on-premises object (tab 7)

In hybrid, new mailboxes should be created on-premises (`New-RemoteMailbox`, or *Office 365 mailbox* in the on-premises EAC). A mailbox created any other way has no on-premises remote mailbox. That causes three problems:
- on-premises senders and relay applications get `550 5.1.10 RESOLVER.ADR.RecipientNotFound`;
- the mailbox can't be managed on-premises;
- a cloud-only user stays cloud-only.

Tab 7 follows Microsoft's fix ([KB 3197393](https://learn.microsoft.com/en-us/troubleshoot/exchange/email-delivery/ndr/recipientnotfound-ndr)), with the matching rules from [Configure Microsoft Entra Connect for an existing tenant](https://learn.microsoft.com/en-us/entra/identity/hybrid/connect/how-to-connect-install-existing-tenant). It handles three cases, shown in the **OnPremises** column:

| Case | What the tool does |
|---|---|
| **New AD user**: the mailbox was created in the cloud and no AD user exists | `New-RemoteMailbox` with the same name, alias and UPN, then soft or hard match at the first sync |
| **Existing AD user**: an AD user with the same UPN, or with the mailbox's primary address as its `mail`, exists but isn't synchronized | `Enable-RemoteMailbox` on that user, then soft or hard match. Optionally moves it into a synchronized OU (or the Cloud Sync scoping group) |
| **Synced, no on-prem object**: the AD user is synchronized, but it was licensed in the cloud and never mail-enabled on-premises | `Enable-RemoteMailbox` on that user. No matching is needed |

It works with both sync engines. Pick one in **Sync engine**:
- **Entra Connect Sync**: optionally enter the sync server. The tool reads it through PowerShell remoting: sync scope (OU inclusions and exclusions), source anchor attribute and staging mode. **Sync now...** runs a delta cycle.
- **Entra Cloud Sync**: the tool reads the configuration with Microsoft Graph: the provisioning job (state, quarantine) and its scope (OUs, or direct members of the scoping groups). The source anchor is always `mS-DS-ConsistencyGuid`, else `objectGUID`. **Sync now...** provisions the selected user on demand.

### Find mailboxes (read-only)

You sign in to Exchange Online and, if the box is ticked (always with Cloud Sync), to Microsoft Graph with read scopes. The tool lists:
- every mailbox with `IsDirSynced = False` (user, shared, room, equipment);
- every synchronized mailbox that has no on-premises remote mailbox (compared by UPN and ExchangeGuid).

It plans each one. A mailbox is **Blocked** when:
- something else on-premises already uses one of its addresses, its UPN or its logon name. The most common case is a mail contact created for routing; remove it first;
- the matching on-premises user is a **mail user** (run `Disable-MailUser` first; it removes its addresses), already has an **on-premises mailbox** (the mailbox exists in both places; follow Microsoft's [recovery article](https://learn.microsoft.com/en-us/troubleshoot/exchange/user-and-shared-mailboxes/mailbox-exists-exo-onpremises)), or several AD users match;
- the existing AD user is **already synchronized as a second Entra ID user**. Decide which account keeps the mailbox first;
- its primary domain isn't an on-premises accepted domain, or (new users) its UPN suffix isn't a UPN suffix of the forest;
- no `*.mail.onmicrosoft.com` routing domain is accepted on-premises (the HCW hasn't run);
- (cloud-only) Entra ID already shows the user as synced from AD.

A user is **Blocked (matching)** when Entra ID would refuse the match:
- it has a directory role, assigned or eligible. Entra ID refuses to match admin accounts: remove the role, do the match, then add it back;
- the tenant blocks the method it needs: `BlockSoftMatchEnabled`, or `BlockCloudObjectTakeoverThroughHardMatchEnabled`.

A user that still has an `onPremisesImmutableId` from an earlier sync can't be soft-matched (`InvalidSoftMatch`), so the tool offers hard match. For an existing AD user, the notes also say whether the user is outside the sync scope, and whether its UPN differs: after the match, the user signs in with the AD UPN.

### Link selected... (one user)

Choose **Soft** or **Hard** match (ignored for synced users). The tool reads everything again, refuses if anything blocks, and shows the full plan before it changes anything.

**New AD user.** Enter the OU, which must be in the sync scope. For a user mailbox, also enter an initial password; it is never logged.
1. `New-RemoteMailbox` (`-Shared`, `-Room` or `-Equipment` for those types; they get no password), with the same name, alias, UPN and primary address as the cloud mailbox, and the remote routing address.
2. `Set-RemoteMailbox` (see below).
3. `Set-User` copies the profile (title, department, phone, address...) from the cloud. After the match, AD becomes the source, and cloud values that AD doesn't have can be cleared.
4. **Hard match only**: sets the cloud user's `onPremisesImmutableId` (Microsoft Graph, `User.ReadWrite.All`) to the Base64 `objectGUID` of the new user.
5. **Cloud Sync with group scoping**: adds the user to the scoping group.

**Existing AD user.** No password is needed. The OU box is optional: if the user is outside the sync scope and you enter a synchronized OU, the tool moves it there.
1. `Enable-RemoteMailbox` on the AD user, with the cloud alias, primary address and remote routing address.
2. `Set-RemoteMailbox` (see below).
3. `Set-User` fills only profile values that are **empty** in AD; AD values stay.
4. **Hard match only**: sets `onPremisesImmutableId` to the AD user's source anchor: `mS-DS-ConsistencyGuid` if it's set, else `objectGUID` (always `objectGUID` if Entra Connect anchors on it).
5. **Last**, moves the user into the OU you entered, or adds it to the Cloud Sync scoping group. That brings it into scope, so everything above is in place before the first sync. Without an OU, the tool warns you to move it yourself afterwards.

**Synced, no on-prem object.** `Enable-RemoteMailbox` and `Set-RemoteMailbox` only. No matching, no Graph change, no profile copy.

`Set-RemoteMailbox` always runs on the same domain controller as the step before:
- `-ExchangeGuid` set to the cloud mailbox's (and `-ArchiveGuid` if it has an archive), so Exchange Online keeps the existing mailbox;
- every cloud address (aliases, X500, SIP, plus the cloud `LegacyExchangeDN` as X500), with the email address policy off, so the sync doesn't remove aliases.

> [!WARNING]
> - **Password**: with password hash sync, the AD password replaces the user's cloud password at the next sync. Tell the user.
> - **Rollback works only before the next sync.** Until then, the logged command undoes it: `Remove-RemoteMailbox` for a new user, `Disable-RemoteMailbox` for an existing or synced user, plus moving it back or removing it from the group. After the sync, deleting a new AD user deletes the cloud user and soft-deletes the mailbox.
> - If setting the ExchangeGuid fails, fix it or undo **before the next sync**. The tool says so.

### Sync now... and Verify selected

**Sync now...**
- **Entra Connect Sync**: runs `Start-ADSyncSyncCycle -PolicyType Delta` on the sync server through remoting. The AD change must have replicated to the domain controller Entra Connect reads.
- **Entra Cloud Sync**: select one linked user. The tool calls Microsoft Graph [`provisionOnDemand`](https://learn.microsoft.com/en-us/graph/api/synchronization-synchronizationjob-provisionondemand) for its DN (`Synchronization.ReadWrite.All`; the Hybrid Identity Administrator role). On-demand provisioning **ignores the scoping filters**, and the next regular cycle would take an out-of-scope user out again, deleting the matched cloud user. So the tool refuses unless the user is in scope. Without it, Cloud Sync runs about every 10-20 minutes.

**Verify selected** checks that:
- the cloud mailbox is now synced from AD;
- the on-premises and cloud ExchangeGuid are equal, and the cloud ExchangeGuid hasn't changed;
- Entra ID didn't create a **second user** for the AD object (searched by `objectGUID` and `mS-DS-ConsistencyGuid` anchors), which means a failed match. In that case, check the sync export or provisioning errors.

## Server maintenance (tab 8)

Patches one member of a **two-member DAG** safely: moves its work to the other member, installs the prerequisites, tunes the OS and brings it back. Run the tool **elevated, on the server you patch**. Tab 8 always works on that server, not on the tab 1 selection. The other DAG member is only read and used as the `Redirect-Message` target. Nothing is ever changed on it.

The partner and the DAG are discovered (`Get-MailboxServer`, `Get-DatabaseAvailabilityGroup`). Enter them on tab 8 (or `-PartnerServer` / `-DagName`) only to override, for example in a DAG with more than two members. Every step follows **Dry run**, asks before it changes anything and ends with a summary (OK / WARN / FAIL). The same steps run without the GUI with `-Maintenance <step>` (dry run unless `-Live`; one `y/N` question per step).

| Step | What it does |
|---|---|
| **Pre-flight** (read-only) | Every copy from `Get-MailboxDatabaseCopyStatus *` must be Healthy or Mounted, with copy and replay queues at or below `-MaxQueueLength` (default 0). Every cluster node must be Up. It also reports the Exchange build, the .NET release, VC++ 2012/2013 x64, the page file (with `Win32_PageFileUsage` and *Resource-Exhaustion-Detector* event 2004 in the last 7 days), the power plan, `KeepAliveTime`, NIC power saving, a pending reboot and the OS edition (WARN on an **Evaluation** edition) |
| **Enter maintenance** | Refuses when the DAG isn't healthy. Then:<br>1. HubTransport **Draining** (requester Maintenance), restarts MSExchangeTransport and runs `Redirect-Message` to the partner's FQDN.<br>2. Saves `DatabaseCopyAutoActivationPolicy` to `logs\Maintenance_<server>.json`.<br>3. Runs `Suspend-ClusterNode`, then `Set-MailboxServer` with `-DatabaseCopyActivationDisabledAndMoveNow $true` and `-DatabaseCopyAutoActivationPolicy Blocked`.<br>4. Waits (up to `-TimeoutMinutes`, default 15) until no database is mounted here.<br>5. Sets **ServerWideOffline Inactive**.<br><br>It then checks the result. HubTransport shows Inactive, which is expected because ServerWideOffline overrides Draining. Monitoring and RecoveryActionsEnabled stay Active, the node is Paused, and only empty, Shadow or Poison queues are left |
| **Prerequisites** (maintenance mode only) | **.NET Framework 4.8.1** (Release ≥ 533320; `/q /norestart`), **VC++ 2012 x64** (11.0.61030) and **VC++ 2013 x64** (12.0.40664) (`/install /quiet /norestart`). Each is installed only when the installed version is older. Give the installer files on tab 8 or with `-DotNetInstaller`, `-Vc2012Installer` and `-Vc2013Installer`; nothing is downloaded. A file must be Microsoft-signed and the right product: a VC++ 2015-2022 (v14) `VC_redist.x64.exe` is refused, because it does not satisfy Exchange. Exit codes: 0 OK, 3010/1641 OK + reboot, 1638 already installed. Anything else stops the run |
| **OS tuning** (maintenance mode only) | **High performance** power plan, `KeepAliveTime` 1800000 (30 minutes), page file. Only what differs is changed, and the before and after values are logged |
| **Status / verify** (read-only) | Component states, queues, stopped automatic `MSExchange*` services, the DAG and the settings. What it expects depends on whether the server is in maintenance mode |
| **Exit maintenance** | Offers to start stopped automatic `MSExchange*` services. Then sets ServerWideOffline Active, runs `Resume-ClusterNode` and restores the **saved** activation policy (Unrestricted, with a warning, when there is no state file). Sets MoveNow back to `$false`, HubTransport Active and restarts transport. Waits until the copies are healthy and the queues drained. Then checks: every component is Active, except ForwardSyncDaemon and ProvisioningRps, which are normally Inactive on-premises. With **Rebalance** ticked (`-Rebalance`) it runs `RedistributeActiveDatabases.ps1 -BalanceDbsByActivationPreference` |

**Re-running is safe.** Every step checks the current state first. Enter keeps the policy saved by the first run, so a second run never saves *Blocked*. After a reboot, run **Status**, then continue. When Exit succeeds, the state file is renamed to `Maintenance_<server>_<time>.done.json`.

**The tool never reboots on its own.** After Prerequisites and Tuning it reports a pending reboot and asks. Answer No and restart yourself when you're ready.

**Page file.** With **32 GB RAM or more**, the page file is fixed at 25 % of RAM, as Exchange recommends. The tool first checks that the system drive keeps 2 GB free. **Below 32 GB** the server is under Exchange's requirements anyway: the tool sets the page file to **system-managed** and warns, or uses the fixed size you enter (`-PageFileMB`). A fixed 25 % page file (2 GB) on an 8 GB VM used up the commit limit and froze it. That is why the low-RAM case is not "fixed 25 %". Health Checker will keep flagging it. Event 2004 in the report shows when memory actually ran out. Page file changes take effect after a reboot.

**.NET 4.8.1 and VC++.**
- The .NET 4.8.1 cumulative update shows up in Windows Update only **after** the reboot, so run Windows Update again.
- The first boot after the .NET upgrade is slow (10–30 minutes) while .NET recompiles its assemblies.
- Windows Update never updates VC++ 2012/2013. Download them from Microsoft: [.NET 4.8.1](https://dotnet.microsoft.com/download/dotnet-framework/net481), [VC++ 2012 x64](https://download.microsoft.com/download/1/6/B/16B06F60-3B20-4FF2-B699-5E9B7962F9AE/VSU_4/vcredist_x64.exe) (Update 4), [VC++ 2013 x64](https://aka.ms/highdpimfc2013x64enu) (the links from Microsoft's Exchange prerequisites page).

**A full patch cycle**, on the server you patch, in an elevated Exchange Management Shell (or with the tab 8 buttons in the same order):

```powershell
.\ExchangeCertTool.ps1 -Maintenance PreFlight
.\ExchangeCertTool.ps1 -Maintenance Enter -Live
.\ExchangeCertTool.ps1 -Maintenance Prereqs -Live -DotNetInstaller D:\ndp481-x86-x64-allos-enu.exe -Vc2012Installer D:\vc2012\vcredist_x64.exe -Vc2013Installer D:\vc2013\vcredist_x64.exe
.\ExchangeCertTool.ps1 -Maintenance Tuning -Live
# reboot (the tool asks), Windows Update, reboot again
.\ExchangeCertTool.ps1 -Maintenance Status
.\ExchangeCertTool.ps1 -Maintenance Exit -Live -Rebalance
```

Then repeat on the other member. Exit codes: 0 no FAIL, 1 FAIL items, 2 the step stopped with an error. The log is `logs\Maintenance_<server>_<timestamp>.log`.

## Updates

At start (switch it off on tab 6) and with **Check for updates now**, the tool reads the latest release of this repository. When a newer version exists, it shows the release notes:
- **Yes** updates now;
- **No** asks again next time;
- **Cancel** skips this version. *Check for updates now* still offers it.

The update is installed only if all of these pass:
1. the downloaded `ExchangeCertTool.ps1` matches the release's `ExchangeCertTool.ps1.sha256`;
2. it parses;
3. it contains the release's version number;
4. **if your copy is Authenticode-signed**, the new one is validly signed by the same signer.

The previous version is kept as `ExchangeCertTool.ps1.v<old version>.bak` next to the script, and the log contains the command to put it back. The tool then restarts. Unattended runs (`-Renew`, `-Report`) never update themselves; `-Report` only mentions a newer version.

The SHA-256 file comes from the same release. It proves that the download is complete and unchanged, not who published it. If you need that, sign the script with your own code-signing certificate: from then on, only updates signed by the same signer are accepted.

## Things to know

- **"ExchangeCertTool.ps1 is not digitally signed. You cannot run this script on the current system."**
  1. Run `Unblock-File .\ExchangeCertTool.ps1`, then start the tool with `powershell.exe -STA -ExecutionPolicy Bypass -File .\ExchangeCertTool.ps1`.
  2. If the error stays, run `Get-ExecutionPolicy -List`. When **MachinePolicy** or **UserPolicy** is `AllSigned`, a Group Policy requires signed scripts, and neither `Unblock-File` nor `-ExecutionPolicy Bypass` can override it. Sign the script with a code-signing certificate your servers trust (`Set-AuthenticodeSignature`), or ask for a policy exception.

     With a signed copy, the [updater](#updates) accepts only updates signed by the same signer, so sign each new version before you roll it out.

  Don't set the machine policy to `Unrestricted`. Updates installed by the tool itself, and the scheduled tasks, aren't affected: they aren't marked as downloaded, and they run with `-ExecutionPolicy Bypass`.

- **Port 443 still serves the old certificate after enabling.** Check the HTTPS binding on *Default Web Site* in IIS Manager. If the binding is correct, click **Rolling restart...** on tab 4 during a quiet period (or run `iisreset /noforce` on each server).
- **Port 25 still shows the old or self-signed certificate.** Run tab 3, Step C, which pins the new certificate on *Default Frontend*. If tab 4 still shows the old certificate a few minutes after Step C, restart the *Microsoft Exchange Frontend Transport* service during a quiet period.
- **Internal names such as `.local`**: public CAs can't issue certificates for them. Change the `InternalUrl` values to a public name that is on the certificate, and use split DNS. The tool lists these names during validation.
- **Load balancers or reverse proxies that terminate TLS** (HAProxy, F5, KEMP, NGINX and so on) need the new certificate installed on them separately (for HAProxy, see [HAProxy](#haproxy-tls-termination)). Add their address on tab 4 to check it. With Extended Protection on (the default since Exchange 2019 CU14), they must serve the **same** certificate as Exchange, or Windows authentication through them fails, so tab 4 reports a different certificate as FAIL.
- **Hybrid deployments**: Step C updates the on-premises side. Exchange Online only needs Step D if the certificate names changed, and the Auth upload after an Auth renewal. See [Hybrid](#hybrid-exchange-online).
- **"The ExchangeOnlineManagement module is not installed"** (Step D): the module is per machine and per user. It isn't on the Exchange server just because it's on your PC. Answer **Yes** to the install prompt, or for servers without internet access, run `Save-Module ExchangeOnlineManagement -Path .\Modules` on another machine and copy the `Modules` folder next to the script.
- **Posh-ACME shows "NOT found" although you installed it**: check the folder list in the log. Common causes are installing it from PowerShell 7 (`pwsh`) as a *different* user than the one running the tool, or a server with no internet access. For offline servers, run `Save-Module Posh-ACME -Path .\Modules` on another machine and copy the `Modules` folder next to `ExchangeCertTool.ps1`. If loading fails because of the execution policy, the log shows the policy that applies.
- **HTTP-01 fails with 403**: *Require SSL* is set on the root of *Default Web Site*. Use DNS-01, or allow HTTP for `/.well-known/acme-challenge` only.
- The **Exchange Back End** site (port 444) is never changed. The **Auth certificate** changes only when you click **Renew / copy Auth certificate** on tab 1.

## Known limitations

- **Rollback** needs the old certificate to be still installed. Snapshots from older versions of the tool don't record self-signed IIS certificates or empty POP/IMAP names, so those aren't restored from them.
- **Tab 7 (cloud mailboxes)** is tested against mocked Exchange, Exchange Online, Microsoft Graph, Active Directory, the Entra Connect server and the Cloud Sync API only. Try it on a test user first, in Dry run, then live. Not covered: AD users whose UPN differs from the cloud UPN that are already synced (alternate login ID), Entra Connect with a custom source anchor (hard match only), Cloud Sync configurations not named after their AD domain when there are several, and nested scoping groups (Cloud Sync doesn't support them either).
- **Tab 8 (server maintenance)** is tested against mocked Exchange, cluster, service and installer cmdlets only, never on a real DAG. Run every step in Dry run first, and do the first live cycle on a test DAG or in a maintenance window, watching each step.
- **Tab 6 tools** are tested against mocked Exchange, Cloudflare, DNS, remoting, Task Scheduler and GitHub. The self-update test does the real install path on a copy of the script. Run each check once in your environment before relying on it.
- **`-Renew` and the renewal task** are tested here against mocked Exchange and Task Scheduler cmdlets. On your server, **Test the task...** does one real dry run through Task Scheduler. Use it before relying on the task.
- **Exchange Online and Entra ID** (Step D, the Auth upload, the hybrid app setup) need an interactive sign-in, so unattended `-Renew` can't change anything there. Step D and the hybrid app check and setup have been tested against mocked cmdlets only. The Auth upload, creating the app and the clean-up are done by Microsoft's script, which the tool only starts.
- **HAProxy** is handled through a package that you copy and run yourself; the tool doesn't connect to it. Other load balancers (F5, KEMP, NGINX) need the certificate installed by hand.
- **Edge Transport, Exchange 2013 and older**: not managed directly (see above).

## Testing without Exchange

`tests\Test-ExchangeCertTool.ps1` runs the tool against mock Exchange cmdlets (two servers, sample certificates and connectors). It needs no Exchange and no network, and it doesn't add anything to the Windows certificate stores. Throwaway test keys are kept in memory, or, for the HAProxy script test, in the test's temp folder, which is deleted afterwards. It covers:
- the inventory and validation of an installed certificate;
- module discovery and installation (Posh-ACME, ExchangeOnlineManagement);
- the mail flow checks;
- Steps B and C, with snapshots and rollback (including a self-signed IIS certificate and empty POP/IMAP names), and aligning the hybrid configuration;
- completing a CSR by public key when the same name was requested on two servers;
- the Auth certificate: scheduled and immediate rotation, a failed `Get-AuthConfig`, and the upload to Entra ID (public `.cer` export, the signature check, the new window; with mocks, not Microsoft's script);
- Step D: which Exchange Online connectors match by name, which are changed or left alone, and rollback;
- the hybrid app check: each result, the build table, a failed live test and an unreadable build, and that it changes nothing;
- the hybrid app setup: the setting override and refresh, the all-in-one window (loads the EMS first), the refusals (not an Exchange server, old build, Server Core, no HTTPS) with the split-mode commands, and the clean-up only after a passed live test;
- POP/IMAP restarts and the choice of the POP/IMAP host name;
- the renewal task: the registered command, user and password handling, and the test run (with Task Scheduler mocked);
- the follow-up after Exchange switches to the scheduled Auth certificate;
- the Edge package;
- the HAProxy package: the script runs for real with bash and `openssl` against a throwaway PFX (check only, install, backup, two runs in the same second, failed `haproxy -c`, wrong PFX, `haproxy` missing). It is skipped if Git for Windows isn't installed;
- unattended renewal, including `-ForceRenew`, which must not reuse the certificate already on IIS;
- tab 6:
  - the expiry report (levels, pins to missing certificates, served certificates, `-Report` e-mail, the task);
  - Fix URLs (plan, rollback script, Outlook Anywhere settings kept, empty external URLs);
  - TLS and Extended Protection findings, the ASA check and roll, Health Checker;
  - DANE publish and clean-up (the new certificate's record is never deleted), MTA-STS policies and files;
  - Graph readiness and enabling, the free/busy test;
- tab 7: OU sync scope (Entra Connect and Cloud Sync OU and group filters), the address list, the source anchor (`objectGUID` / `mS-DS-ConsistencyGuid`), each blocker (routing contact, admin role, matching blocks, old immutable ID, UPN suffix, mail user, mailbox in both places, AD user already synced as a second user), soft and hard match for new and existing AD users (dry run and live), the move into scope and the scoping group, synced users never mail-enabled, shared mailboxes, a failed ExchangeGuid step, the delta sync, Cloud Sync on-demand provisioning (refused out of scope, failure details), and verification (not synced, linked, duplicate user, changed ExchangeGuid);
- tab 8: partner discovery and override, pre-flight FAIL and OK, Enter (dry run, live order of the steps, state saved once, re-run), Prerequisites (refused outside maintenance mode, exit codes 0/3010/1638/other, wrong VC++ version, unsigned file), the page file plan and the free-space check, tuning, the reboot question (never without Yes), Status and Exit (saved or default policy, services, rebalance, state file closed);
- the self-update: SHA-256 mismatch, wrong version, skip a version, offline, and a real install with backup on a copy of the script.

It prints PASS/FAIL per check and exits with 1 if any check fails:

```powershell
powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File .\tests\Test-ExchangeCertTool.ps1
```

### Static analysis

`tests\Invoke-Lint.ps1` runs [PSScriptAnalyzer](https://github.com/PowerShell/PSScriptAnalyzer) on `ExchangeCertTool.ps1` with `PSScriptAnalyzerSettings.psd1`, and installs the module for the current user if it's missing. All rules run except a few that are listed in the settings file, each with the reason. Any remaining error or warning makes it exit with 1. A deliberate exception in the code is marked with a `SuppressMessageAttribute` that states its justification.

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\Invoke-Lint.ps1
```

### Continuous integration and releases

- **CI** (`.github/workflows/ci.yml`): every push and pull request runs the static analysis and the test suite on a GitHub Windows machine with Windows PowerShell 5.1. The badge at the top shows the result.
- **Releases** (`.github/workflows/release.yml`): set `$script:ToolVersion` in the script, commit, then push a tag with the same version:

  ```powershell
  git tag -a --cleanup=verbatim v1.1.1 -m "What changed (becomes the release notes)"
  git push origin v1.1.1
  ```

  `--cleanup=verbatim` keeps lines that start with `#`, so markdown headings stay in the release notes. The tag must be annotated (`-a`): a tag without a message is refused, so the commit message never ends up as release notes.

  The workflow:
  1. runs CI;
  2. refuses a tag that doesn't match `$script:ToolVersion`;
  3. checks that the script parses;
  4. publishes `ExchangeCertTool.ps1` and `ExchangeCertTool.ps1.sha256`, the two files the [self-update](#updates) reads;
  5. downloads them again to verify the hash.

### Changelog

The full notes are on the [releases page](https://github.com/LoneRiderOH/exchange-cert-swap/releases).

| Version | Changes |
|---|---|
| **1.4.0** | New tab **8. Maintenance** and `-Maintenance <step>`: patch one member of a two-member DAG. **Pre-flight** (read-only health and settings report), **Enter** and **Exit** maintenance mode (saves and restores the activation policy, idempotent, never touches the partner except as the redirect target), **Prerequisites** (.NET 4.8.1, VC++ 2012/2013 x64 from the files you give, Microsoft-signed only), **OS tuning** (power plan, KeepAliveTime, page file: 25 % only with 32 GB RAM or more), **Status**. Dry run, a confirmation per step, a summary; never reboots on its own. |
| **1.3.1** | New **Remove CVE-2026-145693 mitigation...** on tab 6: removes the EOMT-named rule again (asks first, Dry run, warns that OWA is vulnerable again). The security check offers to apply the mitigation right away when a server has none. Fixed: the Cloudflare token was saved only after a successful test or order, so ticking *Remember the token* alone did not keep it over the restart after a self-update; it is now saved when the box is ticked, when the token changes and when the tool closes. |
| **1.3.0** | Server security check: detects whether each server has Microsoft's mitigation for the exploited OWA zero-day **CVE-2026-145693** (outbound rule adding `Content-Security-Policy` to OWA, any name, including the OWA `web.config`), and says what to do: URL Rewrite module, blocked or disabled EEMS, EOMT. New **Apply CVE-2026-145693 mitigation...** on tab 6: adds EOMT's own rule, also on servers EOMT skips (15.2.2562.45 or newer); asks first, Dry run, rollback script, no restart. |
| **1.2.2** | **Fix TLS settings...** saves the old values before writing, so a server where the write or the check afterwards fails can still be rolled back (and is still in the restart list). The security check compares TLS protocols by their effective state, so a fixed server (`Enabled` = 1, `DisabledByDefault` = 0) no longer shows as *differs between servers*. The Dry run box is locked while an action runs. Servers that can't be read are named in a warning. |
| **1.2.1** | Server security check: no more false *differs between servers* warnings for `PSComputerName` and `RunspaceId` (PowerShell remoting fields). New **Fix TLS settings...** on tab 6: sets the failing TLS 1.2 and .NET values (asks first, Dry run, rollback script, needs a restart). |
| **1.2.0** | Tab 7 also links **existing AD users** (`Enable-RemoteMailbox`, optional move into scope) and **synced users never mail-enabled on-premises**, and supports **Entra Cloud Sync** (scope read with Graph, provision on demand). Verify now URL-encodes the anchor when it searches for a duplicate user. Buttons renamed: *Find mailboxes*, *Link selected...*, *Sync now...*. |
| **1.1.1** | HAProxy install script: a backup made in the same second no longer overwrites the earlier one. Release pipeline: reading the tag message no longer fails on git's progress output. |
| **1.1.0** | New [tab 7 "Cloud mailboxes"](#cloud-mailboxes-without-an-on-premises-object-tab-7): links Exchange Online mailboxes created in the cloud to a new on-premises remote mailbox (soft or hard match), with delta sync and verification. |
| **1.0.3** | First release built by the pipeline: static analysis (PSScriptAnalyzer), CI on every push, and tag-driven releases with a SHA-256 file. |
| **1.0.2** | Tab 6 *Fix URLs*: suggests the namespace the existing URLs use (or `mail.<domain>`) and `autodiscover.<domain>`, and warns when a box holds the bare domain. |
| **1.0.1** | Self-update no longer installs twice in one session, and keeps the `.bak` of the previous version. |

For your own experiments, dot-source the script with `-LoadOnly`. This defines the functions and builds the window without connecting to Exchange or showing it, so you can supply mock Exchange cmdlets:

```powershell
. .\ExchangeCertTool.ps1 -LoadOnly -LogDirectory $env:TEMP\certtool
```

> ⚠️ Don't create test certificates with `New-SelfSignedCertificate` or `Import-PfxCertificate` on a workstation that has a smart card or USB token middleware installed (e.g. SafeNet Authentication Client). The private key can end up on the token. Use a lab VM for tests.

## Parameters

| Parameter | Description |
|---|---|
| `-LogDirectory <path>` | Folder for log files. Default: `.\logs` next to the script |
| `-LoadOnly` | Load the functions and build the window without connecting to Exchange or showing it (for testing) |
| `-Renew` | [Automatic renewal](#automatic-renewal--renew) without the GUI, for a scheduled task. Dry run unless `-Live` is given |
| `-Live` | With `-Renew` or `-Maintenance`: make the changes |
| `-RemoveOld` | With `-Renew`: remove the previous IIS certificate after every server passed verification |
| `-RenewDays <n>` | With `-Renew`: renew when the current certificate has fewer days left. Default: 30 |
| `-ForceRenew` | With `-Renew`: request a new certificate now, whatever the days left (never reuses the one on IIS) |
| `-NotifyTo <address[]>` | With `-Renew` or `-Report`: e-mail the log to these addresses when a renewal ran, failed or was a dry run |
| `-NotifyFrom <address>` | With `-Renew` or `-Report`: sender address. Default: `ExchangeCertTool@<default accepted domain>` |
| `-SmtpServer <host>` | With `-Renew` or `-Report`: SMTP server for the e-mail. Default: `localhost` (the Exchange server itself) |
| `-Report` | [Certificate expiry report](#certificate-expiry-report) without the GUI, for a scheduled task. Read-only. Exit code 0 OK, 1 problems, 2 failed |
| `-WarnDays <n>` | With `-Report`: warn when fewer days are left. Default: 30 (60 for the Auth certificate) |
| `-ReportEndpoints <host[:port][]>` | With `-Report`: extra endpoints to check, such as a load balancer or Edge `:25`. Default port 443 |
| `-ReportOnlyProblems` | With `-Report`: send no e-mail when everything is OK |
| `-Maintenance <step>` | [Server maintenance](#server-maintenance-tab-8) without the GUI, on this server: `PreFlight`, `Enter`, `Prereqs`, `Tuning`, `Status` or `Exit`. Dry run unless `-Live`. Exit code 0 OK, 1 FAIL items, 2 stopped |
| `-PartnerServer <name>` | With `-Maintenance`: the DAG member that takes over (redirect target). Default: discovered, the other member of the DAG |
| `-DagName <name>` | With `-Maintenance`: the DAG. Default: from `Get-MailboxServer` |
| `-MaxQueueLength <n>` | With `-Maintenance`: highest copy/replay queue length that counts as healthy. Default: 0 |
| `-TimeoutMinutes <n>` | With `-Maintenance`: how long Enter waits for the databases to move and Exit for the copies to get healthy. Default: 15 |
| `-DotNetInstaller <file>` | With `-Maintenance Prereqs`: the .NET Framework 4.8.1 installer (`ndp481-x86-x64-allos-enu.exe` or `NDP481-Web.exe`) |
| `-Vc2012Installer <file>` / `-Vc2013Installer <file>` | With `-Maintenance Prereqs`: `vcredist_x64.exe` of VC++ 2012 (11.0.61030) / 2013 (12.0.40664) |
| `-PageFileMB <n>` | With `-Maintenance Tuning`, below 32 GB RAM: fixed page file size instead of system-managed |
| `-Rebalance` | With `-Maintenance Exit`: rebalance the DAG's databases by activation preference afterwards |

## Disclaimer

The tool changes production Exchange configuration. Test in a lab first, use Dry run, keep the old certificate and PFX until you have verified the change, and run it in a maintenance window. Provided as-is under the MIT License, without warranty.

## License

[MIT](LICENSE)
