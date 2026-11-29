# PSScriptAnalyzer settings for ExchangeCertTool.ps1 (used by tests/Invoke-Lint.ps1 and the GitHub workflow).
# Every rule runs except the ones below; each exclusion says why. Any remaining Error or Warning fails the check.
@{
    Severity     = @('Error', 'Warning')
    ExcludeRules = @(
        # Function names such as Get-ExchangeHostNames / Get-ConnectorPorts describe lists on purpose.
        'PSUseSingularNouns'
        # Changes go through the tool's own Dry run (Invoke-Step) and confirmation dialogs (Confirm-Action), not -WhatIf/-Confirm.
        'PSUseShouldProcessForStateChangingFunctions'
        # Empty catch blocks are best-effort probes (optional cmdlets, DNS, remote reads) whose failure is reported elsewhere.
        'PSAvoidUsingEmptyCatchBlock'
        # False positives: parameters used inside nested script blocks, script parameters read through script scope,
        # and delegate signatures (RemoteCertificateValidationCallback) that must declare unused parameters.
        'PSReviewUnusedParameter'
        # False positives: Invoke-Command script blocks pass values with param()/-ArgumentList, and $env: there is the
        # remote server's environment on purpose.
        'PSUseUsingScopeModifierInNewRunspaces'
        # Write-Log writes coloured console output in unattended runs (-Renew, -Report) where the log box does not exist.
        'PSAvoidUsingWriteHost'
    )
}
