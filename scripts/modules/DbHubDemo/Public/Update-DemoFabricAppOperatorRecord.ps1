function Update-DemoFabricAppOperatorRecord {
    <#
    .SYNOPSIS
    Records which operators the Insights app has after a 'rayfin up', or forgets them when that's no longer certain, so
    a later run that can't read them from Microsoft Graph keeps exactly the list the app has (2026-12-03). Returns
    Recorded, Kept, Cleared, or NotRecorded.

    .DESCRIPTION
    configure-fabric-app.ps1 calls it after each real 'rayfin up', never with -DryRun. The records are this deploy
    stage's own (<stage>-operators.json beside it, keyed by the app item's ID) and the demo resource group's
    DbHubAppOperators tag, which has the same list's SHA-256 (Set-DemoDeploymentState); Get-DemoFabricAppKeptOperator
    keeps a list only when both agree.
    - Deployed: rayfin up passed, with these operators in Manage's settings (none when the settings weren't written).
      Both records get the list: Recorded. When the tag can't be written, the stage's record goes too, and a Warning
      says that a later run that can't read the operators deploys the app without them: NotRecorded.
    - Uncertain: rayfin up ran and didn't pass, so the app has its earlier list or this one. When the tag already has
      this list, the app has it either way, and both records stay: Kept. Otherwise both are forgotten, so no machine
      keeps a list the app may no longer have: Cleared.
    Without -Guarded (a -FabricToken run, which has no subscription guard of its own), the tag can't be written, so only
    the stage's record is forgotten: NotRecorded. Never throws.

    .PARAMETER Config
    The demo's configuration: the resource group whose tag it writes.

    .PARAMETER StagePath
    The app's deploy stage, whose deployment record (rayfin/.deployments.json) names the app item.

    .PARAMETER Outcome
    Deployed (rayfin up passed) or Uncertain (it ran and didn't pass).

    .PARAMETER Operator
    The operators that rayfin up went out with: objectId and names, as Manage's settings have them.

    .PARAMETER ResolvedUtc
    When Microsoft Graph listed them, as FABRIC.APP.OPERATORS's evidence has it.

    .PARAMETER Guarded
    The run passed the subscription guard, so the resource group's tag can be read and written.

    .EXAMPLE
    Update-DemoFabricAppOperatorRecord -Config $config -StagePath ./out/fabric-app -Outcome Deployed -Operator $operators -Guarded
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([string])]
    param(
        [AllowNull()]
        [System.Collections.IDictionary] $Config = $null,

        [Parameter(Mandatory)]
        [string] $StagePath,

        [Parameter(Mandatory)]
        [ValidateSet('Deployed', 'Uncertain')]
        [string] $Outcome,

        [AllowEmptyCollection()]
        [AllowNull()]
        [object[]] $Operator = @(),

        [AllowEmptyString()]
        [string] $ResolvedUtc = '',

        [switch] $Guarded
    )

    $deployment = Get-DemoFabricAppDeploymentRecord -StagePath $StagePath
    $itemId = if ($null -ne $deployment) { ([string]$deployment.ItemId).Trim().ToLowerInvariant() } else { '' }
    $tagged = $Guarded -and $null -ne $Config
    if (-not $PSCmdlet.ShouldProcess($(if ($tagged) { Get-DemoResourceGroupName -Config $Config } else { $StagePath }), 'Record the operators the Insights app was deployed with')) {
        return 'NotRecorded'
    }
    $forgetLocal = {
        if ($itemId) {
            $null = Write-DemoFabricAppOperatorRecord -StagePath $StagePath -ItemId $itemId -Remove
        }
    }
    $clearTag = {
        try {
            Set-DemoDeploymentState -Config $Config -Value @{ AppOperators = '' } -Confirm:$false
            return $true
        }
        catch {
            Write-DemoLog -Level Warning -Message ('The demo resource group''s DbHubAppOperators tag couldn''t be cleared ({0}), so a run elsewhere that can''t read the Insights app''s operators may keep a list the app no longer has. Run ./scripts/configure-fabric-app.ps1 again.' -f (Protect-DemoText -Text $_.Exception.Message))
            return $false
        }
    }
    if (-not $tagged) {
        & $forgetLocal
        return 'NotRecorded'
    }

    if ($Outcome -eq 'Deployed') {
        $fingerprint = Write-DemoFabricAppOperatorRecord -StagePath $StagePath -ItemId $itemId -WorkspaceId $(if ($null -ne $deployment) { [string]$deployment.WorkspaceId } else { '' }) -Operator $Operator -ResolvedUtc $ResolvedUtc
        if (-not $fingerprint) {
            # No record of the app's item, or it couldn't be written: nothing here can confirm a list.
            $null = & $clearTag
            return 'NotRecorded'
        }
        try {
            Set-DemoDeploymentState -Config $Config -Value @{ AppOperators = $fingerprint } -Confirm:$false
            return 'Recorded'
        }
        catch {
            Write-DemoLog -Level Warning -Message ('The operators the Insights app was deployed with weren''t recorded in the demo resource group''s DbHubAppOperators tag ({0}), so a later run that can''t read them from Microsoft Graph deploys the app without them. Run ./scripts/configure-fabric-app.ps1 again.' -f (Protect-DemoText -Text $_.Exception.Message))
            & $forgetLocal
            $null = & $clearTag
            return 'NotRecorded'
        }
    }

    # Uncertain: the app has its earlier list or this one.
    $fingerprint = if ($itemId) { Get-DemoFabricAppOperatorFingerprint -ItemId $itemId -Operator $Operator } else { '' }
    $shared = $null
    try {
        $state = Get-DemoDeploymentState -Config $Config
        $shared = ([string](Get-DemoMemberValue -InputObject $state -Name 'AppOperators')).Trim().ToLowerInvariant()
    }
    catch {
        Write-DemoLog -Level Debug -Message ('The demo resource group''s DbHubAppOperators tag couldn''t be read: {0}' -f (Protect-DemoText -Text $_.Exception.Message))
    }
    if ($fingerprint -and $shared -eq $fingerprint) {
        return 'Kept'
    }
    & $forgetLocal
    if ($shared -eq '') {
        return 'Cleared'
    }
    if (& $clearTag) {
        return 'Cleared'
    }
    return 'NotRecorded'
}
