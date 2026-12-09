function Set-DemoFabricAppIncidentLogSetting {
    <#
    .SYNOPSIS
    Writes the Insights app's incident log settings into the deploy stage (rayfin/functions/src/incident-log.generated.ts)
    and says whether the log works in this deployment (FABRIC.APP.INCIDENTLOG, ADR 0032).

    .DESCRIPTION
    The app's incident log functions keep the log as files in the demo's lakehouse (Files/insights-app/incident-log/v1),
    through OneLake as the app item's owner, and check each caller as Manage does: everyone who can open the app reads
    it, and the operators write in it. This writes what they need, IDs only, never a secret, over the empty placeholder
    that Git holds and Sync-DemoFabricAppStage copies: the demo's Fabric workspace and its lakehouse. The caller's binding
    to the app and the operators come from Manage's settings (manage.generated.ts, Set-DemoFabricAppManageSetting).

    Returns one FABRIC.APP.INCIDENTLOG result, never a Fail, and never one that keeps deploy.ps1 from DONE:
    - Pass: the settings are complete: operators write, and everyone who can open the app reads. With -CheckStorage,
      OneLake's side of the path passed too.
    - Warning: the lakehouse wasn't found, the app's API and IDs aren't recorded yet (its first deploy records them), no
      one is an operator, or the probe failed; the app's log page says why it can't be read or written, with the fix.
    - Not supported: the app has no functions (rayfin.yml's services.functions isn't enabled).

    Sources (checked 2026-12-09): https://learn.microsoft.com/fabric/apps/functions-connect-external-resources and
    https://learn.microsoft.com/fabric/onelake/onelake-access-api

    .PARAMETER StagePath
    The deploy stage (out/fabric-app), after Sync-DemoFabricAppStage.

    .PARAMETER WorkspaceId
    The demo's Fabric workspace, the lakehouse's and the app's.

    .PARAMETER LakehouseId
    The demo's lakehouse (Resolve-DemoFabricAppItem's lakehouseId), or '' when it wasn't found.

    .PARAMETER LakehouseName
    Its name, for the messages.

    .PARAMETER OperatorCount
    How many operators Manage's settings have; -1 when they weren't resolved in this run.

    .PARAMETER CheckStorage
    After the app's deploy: checks OneLake's side of the log's path with your own token (Test-DemoIncidentLogStorage: a
    create-only write of a probe file, a second one refused, a read, and the probe deleted). Needs -SubscriptionId, for
    the token, after the subscription guard passed.

    .PARAMETER SubscriptionId
    The demo's subscription, for the OneLake token (Get-DemoStorageToken).

    .EXAMPLE
    Set-DemoFabricAppIncidentLogSetting -StagePath out/fabric-app -WorkspaceId $workspaceId -LakehouseId $lakehouseId -OperatorCount 2
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string] $StagePath,

        [AllowEmptyString()]
        [string] $WorkspaceId = '',

        [AllowEmptyString()]
        [string] $LakehouseId = '',

        [AllowEmptyString()]
        [string] $LakehouseName = 'LH_DatabaseHub',

        [int] $OperatorCount = -1,

        [switch] $CheckStorage,

        [AllowEmptyString()]
        [string] $SubscriptionId = ''
    )

    $docUrl = 'https://learn.microsoft.com/fabric/apps/functions-connect-external-resources'
    $guid = '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    $stage = [System.IO.Path]::GetFullPath($StagePath)
    $yml = Join-Path -Path $stage -ChildPath 'rayfin/rayfin.yml'
    # services.functions with enabled: true at its own level (four spaces), not a nested key's.
    $functionsOn = (Test-Path -LiteralPath $yml -PathType Leaf) -and ((Get-Content -LiteralPath $yml -Raw) -match '(?m)^  functions:[ \t]*\r?\n(?:    .*\r?\n)*?    enabled:[ \t]*true\b')
    $workspace = if ($WorkspaceId -match $guid) { $WorkspaceId.ToLowerInvariant() } else { '' }
    $lakehouse = if ($workspace -and $LakehouseId -match $guid) { $LakehouseId.ToLowerInvariant() } else { '' }
    $name = if ($LakehouseName) { $LakehouseName } else { 'LH_DatabaseHub' }
    $record = Get-DemoFabricAppDeploymentRecord -StagePath $stage
    $bound = $null -ne $record -and [string]$record.ApiUrl -match '^https://[^\s"''\\]+$' -and @(@($record.TenantId, $record.WorkspaceId, $record.ItemId) | Where-Object { [string]$_ -notmatch $guid }).Count -eq 0

    $written = $false
    $source = Join-Path -Path $stage -ChildPath 'rayfin/functions/src'
    if ((Test-Path -LiteralPath $source -PathType Container) -and $PSCmdlet.ShouldProcess($source, 'Write incident-log.generated.ts')) {
        $settings = [ordered]@{ workspaceId = $workspace; lakehouseId = $lakehouse }
        $text = @(
            '// Written by scripts/configure-fabric-app.ps1 in the deploy stage: the incident log''s settings (ADR 0032), the demo''s',
            '// Fabric workspace and its lakehouse, IDs only, never a secret. Git holds an empty placeholder.',
            'import type { IncidentLogSettings } from "./incident-log-core.js";',
            '',
            ('export const INCIDENT_LOG_SETTINGS: IncidentLogSettings = {0};' -f (ConvertTo-Json -InputObject $settings -Compress)),
            ''
        ) -join "`n"
        [System.IO.File]::WriteAllText((Join-Path -Path $source -ChildPath 'incident-log.generated.ts'), $text, [System.Text.UTF8Encoding]::new($false))
        $written = $true
    }

    $Probe = $null
    if ($CheckStorage -and $lakehouse -and $PSCmdlet.ShouldProcess($lakehouse, 'Check the incident log''s storage path with a probe file')) {
        try {
            $Probe = Test-DemoIncidentLogStorage -WorkspaceId $workspace -LakehouseId $lakehouse -Token (Get-DemoStorageToken -SubscriptionId $SubscriptionId)
        }
        catch {
            $Probe = [pscustomobject]@{ Status = 'Fail'; Error = ('there''s no OneLake token: {0}' -f (Protect-DemoText -Text $_.Exception.Message)); Steps = $null }
        }
    }
    $probeEvidence = if ($null -ne $Probe) { [ordered]@{ status = [string]$Probe.Status; error = [string]$Probe.Error; steps = $Probe.Steps } } else { $null }
    $evidence = [ordered]@{ functionsEnabled = [bool]$functionsOn; written = $written; workspaceId = $workspace; lakehouseId = $lakehouse; lakehouseName = $name; folder = 'Files/insights-app/incident-log/v1'; appBound = [bool]$bound; operators = $OperatorCount; probe = $probeEvidence }
    if (-not $functionsOn) {
        return New-DemoResult -CheckId 'FABRIC.APP.INCIDENTLOG' -Area 'fabric' -Target 'fabric' -Status 'Not supported' -Message 'This app has no functions (rayfin.yml''s services.functions), so it has no incident log.' -Evidence $evidence -DocUrl $docUrl
    }
    $missing = [System.Collections.Generic.List[string]]::new()
    $fixes = [System.Collections.Generic.List[string]]::new()
    if (-not $lakehouse) {
        $missing.Add(('the lakehouse "{0}" wasn''t found in the app''s workspace' -f $name))
        $fixes.Add('Run ./scripts/deploy.ps1: its Fabric track creates the lakehouse, then deploys the app with it.')
    }
    if (-not $bound) {
        $missing.Add('the app''s API and IDs aren''t recorded yet, so its functions can''t check who''s calling (its first deploy records them)')
        $fixes.Add('Run ./scripts/configure-fabric-app.ps1 again once the app is deployed.')
    }
    if ($OperatorCount -eq 0) {
        $missing.Add('no one is an operator, so no one can write in it')
        $fixes.Add('FABRIC.APP.OPERATORS says why there are none.')
    }
    if ($null -ne $Probe -and [string]$Probe.Status -ne 'Pass') {
        $missing.Add(('OneLake''s side of its path didn''t pass the deploy''s check: {0}' -f [string]$Probe.Error))
        $fixes.Add('Check that your account can write in the lakehouse''s Files (a workspace Admin, Member, or Contributor), then run ./scripts/deploy.ps1 again.')
    }
    if ($missing.Count -gt 0) {
        $list = if ($missing.Count -eq 1) { $missing[0] } elseif ($missing.Count -eq 2) { '{0}, and {1}' -f $missing[0], $missing[1] } else { '{0}, and {1}' -f ($missing[0..($missing.Count - 2)] -join '; '), $missing[-1] }
        return New-DemoResult -CheckId 'FABRIC.APP.INCIDENTLOG' -Area 'fabric' -Target 'fabric' -Status 'Warning' -Message ('The incident log in the app can''t be used yet: {0}. Its page says the same.' -f $list) -Evidence $evidence -Remediation ($fixes -join ' ') -DocUrl $docUrl
    }
    $who = if ($OperatorCount -gt 0) { '{0} {1} write in it' -f $OperatorCount, $(if ($OperatorCount -eq 1) { 'operator can' } else { 'operators can' }) } else { 'the demo''s operators write in it' }
    $checked = if ($null -ne $Probe) { ', and OneLake passed the deploy''s check of its path (a create-only write, a second one refused, a read, and the probe deleted)' } else { '' }
    return New-DemoResult -CheckId 'FABRIC.APP.INCIDENTLOG' -Area 'fabric' -Target 'fabric' -Status 'Pass' -Message ('The incident log keeps its entries in {0}''s Files/insights-app/incident-log/v1, as create-only files: {1}, and everyone who can open the app reads it{2}.' -f $name, $who, $checked) -Evidence $evidence -DocUrl $docUrl
}
