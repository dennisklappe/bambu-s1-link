@{
    Severity     = @('Error', 'Warning')
    ExcludeRules = @(
        # Console scripts for a person at a keyboard: coloured status lines are the point.
        'PSAvoidUsingWriteHost',
        # Script-level helper functions, not exported cmdlets.
        'PSUseShouldProcessForStateChangingFunctions',
        'PSUseSingularNouns',
        # Action scriptblocks share one signature; not every implementation needs every argument.
        'PSReviewUnusedParameter',
        # The shared token is read from a config file as plain text by design (see docs/protocol.md).
        'PSAvoidUsingPlainTextForPassword',
        'PSAvoidUsingConvertToSecureStringWithPlainText'
    )
    Rules        = @{
        # Everything must run on the Windows PowerShell 5.1 that ships with Windows, not only on PowerShell 7.
        PSUseCompatibleSyntax = @{
            Enable         = $true
            TargetVersions = @('5.1', '7.4')
        }
    }
}
