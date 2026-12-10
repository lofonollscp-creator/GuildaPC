@{
    Severity     = @('Error', 'Warning')
    ExcludeRules = @(
        # Tooling writes progress via Write-Information/Write-Host on purpose.
        'PSAvoidUsingWriteHost'
    )
    Rules        = @{
        PSUseCompatibleSyntax = @{
            Enable         = $true
            TargetVersions = @('7.4')
        }
    }
}
