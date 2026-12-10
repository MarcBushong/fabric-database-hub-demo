#Requires -Version 7.4
<#
.SYNOPSIS
Starts the demo for a session: the cost guardrail, the session's auto-stop, the VMs, T3 (resumed, or recreated when it
was removed), T4 and its read replica, T5's container, the activity profile, an optional warm-up, and on-demand Bastion
with a one-time host password (plan sections 9.4, 9.6).

.DESCRIPTION
- The cost guardrail runs first: the live estimate against sessionCeilingUsd and monthlyCeilingUsd, and this
  month's actual cost plus one session against monthlyCeilingUsd. A Fail stops the start before anything
  runs; -SkipCostCheck starts anyway.
- Starts sqlvm01 and the T2 VM at once and waits until they run, and T4 (START.T4.START; -SkipT4 leaves it stopped).
  The bootstraps continue on their own. A golden snapshot's source host gets its air-gapped guest back (T2.GOLDEN.SOURCE).
- T5's container (ADR 0027) is created again with your own rights, about a minute (START.T5.CONTAINER); stop-demo.ps1 and
  the session's auto-stop delete it, so its throughput bills only during sessions.
- T3 persists between demos by default and is resumed (Invoke-DemoT3WarmUp). After stop-demo.ps1 -RemoveT3
  it's recreated under the same names and configured from T1, then the readiness gate checks Resource
  Graph, the extended property, and fresh telemetry, and reports a Warning with the measured lag otherwise;
  T1's monitoring is checked again after that template deployment, waiting while the SQL IaaS extension
  updates.
- T4's read replica (ADR 0025) is created for each session once T4 is Ready, about 9 minutes, while the profiles are
  set and the warm-up runs; the script waits for it at its end (START.T4.REPLICA). stop-demo.ps1 deletes it, so it
  bills only during sessions. -SkipT4Replica leaves it out.
- The session stops by itself (2026-11-19): -Hours (4 by default) after this start, or after the warm-up with
  -WaitForWarmUp, its auto-stop deallocates the VMs, stops T4, and deletes T4's read replica and T5's container, as a Run
  all session's does (START.CONTROL.AUTOSTOP says when; so does status.ps1). Run start-demo.ps1 again to start the hours
  over; stop-demo.ps1 stops the demo sooner and removes the auto-stop. A Run all or the Insights app's Start that begins
  later replaces it with its own plan, and this start replaces an earlier session's. The nightly stop still comes at
  autoShutdownTime. Without the session control's role (before an Owner runs ./scripts/grant-safety-stop.ps1), there's
  no auto-stop: a Warning says so, and the nightly stop is the limit.
- Sets the activity profile (-ActivityProfile, or the configured activityProfile, business-day by default since
  2026-11-03) on T1, T3, T4, T5, and T2 until the next auto-shutdown. business-day is the steady mix plus bounded incidents
  at fixed minutes past each UTC hour, which fill Database Hub's Performance page; set activityProfile to baseline for
  the quieter demo. A profile with incidents is set as baseline first and switched once this start's own Run Commands
  are done, at the warm-up's start (START.INCIDENTS_*), so no incident slows them; with -Interactive
  -ResetAdminPassword, archost01's switch comes after the host password. A VM this start boots gets baseline as soon as
  its SQL Server, or T2's guest, answers, and this start's own Run Commands there wait for it, at most about 12.5
  minutes (START.INTERIM_*). When Azure doesn't confirm that request in time, the wait reads its Run Command and sends
  it again only if Azure doesn't have it, within the same 12.5 minutes, and the Pass says so (since 2026-12-10). A start
  that ends before its switch (Ctrl+C, an error) sends it without waiting. A
  configuration that doesn't set activityProfile gets one notice. The VMs don't set a profile at boot unless
  activityProfileOnBoot is true, so a VM that starts some other way doesn't keep T3 awake (ADR 0016).
- -WarmUpMinutes: the activity keeps running in the background and the script returns once the profiles are
  set (ADR 0018); START.WARMUP says when to check the telemetry. -WaitForWarmUp waits that long and checks
  that telemetry arrives (the scheduled warm-up workflows use 30).
- -Interactive deploys Azure Bastion Basic for interactive access, such as T2's missing-index fix (about 8 minutes); stop-demo.ps1
  removes it, and the bastion-cleanup workflow does after bastionMaxHours.
- -ResetAdminPassword (with -Interactive) sets a one-time password for the T2 host's administrator through a
  Run Command and copies it to your clipboard. It's never displayed, logged, or stored, and stop-demo.ps1
  rotates it to a value nobody keeps. Without a working clipboard (for example in Cloud Shell or GitHub
  Actions) nothing is set, and the result says how to reset it in the portal instead.
- With the Key Vault opt-in (keyVault.enabled, which requires assignRoles), the password goes to the vault
  instead of the clipboard, before it's set on the VM: Initialize-DemoKeyVault -EnsureOnly makes sure of the
  vault and your access, Set-DemoHostPasswordSecret stores it, and START.KEYVAULT says where to copy it in
  the portal for the Bastion form. stop-demo.ps1 rotates the password and disables the secret. No clipboard
  is needed, so this also works in Cloud Shell.

It never signs in: sign in first with 'az login --tenant <tenantId>'. You don't need to change the Azure CLI's default subscription.

.PARAMETER ConfigPath
Demo configuration (default: config/demo.config.json).

.PARAMETER ActivityProfile
off, baseline, business-day, or incident:<scenario>; empty uses the configured activityProfile.

.PARAMETER WarmUpMinutes
Minutes of activity before the telemetry check (0: none). Without -WaitForWarmUp, nothing waits for it.

.PARAMETER WaitForWarmUp
Wait -WarmUpMinutes, then check that telemetry arrives (the scheduled start and warm-up workflows).

.PARAMETER SkipT3
Leave T3 alone.

.PARAMETER SkipT4
Leave T4, the PostgreSQL flexible server, stopped.

.PARAMETER SkipT4Replica
Leave T4's read replica out of this session: no wait for its creation (about 9 minutes) and no cost for it, but no Read
replica lag in Database Hub and no replica-lag scenario (ADR 0025).

.PARAMETER SkipCostCheck
Start without the cost guardrail.

.PARAMETER Interactive
Deploy on-demand Bastion.

.PARAMETER ResetAdminPassword
With -Interactive: a one-time password for the T2 host's administrator, on your clipboard or, with the Key
Vault opt-in, in the vault.

.PARAMETER OutputPath
Where to write the results as JSON lines.

.PARAMETER TreatManualAsError
Exit with code 2 when a result is Manual action required.

.PARAMETER Hours
Hours until the session's auto-stop stops the demo (default 4, at most 24), counted from this start, or from the end of
the warm-up with -WaitForWarmUp. Running start-demo.ps1 again starts them over.

.EXAMPLE
./scripts/start-demo.ps1 -WarmUpMinutes 30

.EXAMPLE
./scripts/start-demo.ps1 -Hours 6

.EXAMPLE
./scripts/start-demo.ps1 -ActivityProfile baseline

.EXAMPLE
./scripts/start-demo.ps1 -Interactive -ResetAdminPassword
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string] $ConfigPath = (Join-Path -Path $PSScriptRoot -ChildPath '../config/demo.config.json'),

    [ValidatePattern('^((off|baseline|business-day|incident:[a-z0-9][a-z0-9-]{0,47}))?$')]
    [string] $ActivityProfile = '',

    [ValidateRange(0, 240)]
    [int] $WarmUpMinutes = 0,

    [switch] $WaitForWarmUp,

    [switch] $SkipT3,

    [switch] $SkipT4,

    [switch] $SkipT4Replica,

    [switch] $SkipCostCheck,

    [switch] $Interactive,

    [switch] $ResetAdminPassword,

    [string] $OutputPath = (Join-Path -Path $PSScriptRoot -ChildPath '../out/start-demo.jsonl'),

    [switch] $TreatManualAsError,

    [ValidateRange(0.5, 24)]
    [double] $Hours = 4
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
# This checkout's DbHubDemo, loaded again on every run, so a session that ran an earlier checkout's script doesn't keep
# that code (live finding, 2026-11-06). Not when the repository's own code runs this script (a DbHubDemo function,
# another script, or a test): it loaded the module already, and the module's state stays, such as the subscription
# guard's validated context, the redaction's registered values, or a test's mocks. $module is the module object this
# script imported, for the code that runs in its scope (& $module { ... }): a session that ran other checkouts' scripts
# has their DbHubDemo loaded too, so Get-Module -Name 'DbHubDemo' returns every copy (live finding, 2026-11-10: "The term
# 'DbHubDemo DbHubDemo DbHubDemo' is not recognized").
$entryRepoRoot = [System.IO.Path]::GetFullPath((Join-Path -Path $PSScriptRoot -ChildPath '..')).TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar
$entryNested = $false
foreach ($entryFrame in @(Get-PSCallStack | Select-Object -Skip 1)) {
    $entryNested = $entryNested -or [bool]($entryFrame.ScriptName -and $entryFrame.ScriptName.StartsWith($entryRepoRoot, [System.StringComparison]::OrdinalIgnoreCase))
}
$module = Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath 'modules/DbHubDemo/DbHubDemo.psd1') -Force:(-not $entryNested) -PassThru
# Paths relative to PowerShell's current location, which .NET file calls don't follow (Resolve-DemoUserPath).
$ConfigPath = Resolve-DemoUserPath -Path $ConfigPath
$OutputPath = Resolve-DemoUserPath -Path $OutputPath

$config = Get-DemoConfig -Path $ConfigPath
# Preference variables don't reach module functions, so -WhatIf is passed on explicitly.
$whatIf = [bool]$WhatIfPreference
$results = [System.Collections.Generic.List[object]]::new()
# With -Interactive -ResetAdminPassword this script still sets the host password on archost01 afterward, so its switch
# from the interim baseline waits for that (2026-11-03, ADR 0010).
$holdSwitch = @(if ($Interactive -and $ResetAdminPassword -and -not $whatIf -and [string]$config['t2Mode'] -ne 'EvaluationOnlyAzureVm') { 'archost01' })
$activityDone = $false
try {
    $results.AddRange([object[]]@(Start-DemoEnvironment -Config $config -ActivityProfile $ActivityProfile -WarmUpMinutes $WarmUpMinutes -WaitForWarmUp:$WaitForWarmUp -SkipT3:$SkipT3 -SkipT4:$SkipT4 -SkipT4Replica:$SkipT4Replica -SkipCostCheck:$SkipCostCheck -Interactive:$Interactive -HoldActivitySwitchVm $holdSwitch -AutoStopHours $Hours -WhatIf:$whatIf -Confirm:$false))

    # Ask (ADR 0028): wakes the Copilot chat's relay, which scales to zero, so the session's first question in the
    # Insights app is fast. A relay that doesn't answer is a Warning; nothing here stops the session.
    if (-not $whatIf) {
        try {
            $askRelay = Get-DemoAskRelayEndpoint -SubscriptionId ([string]$config['subscriptionId']) -ResourceGroupName ('rg-{0}-{1}' -f $config['prefix'], $config['environment'])
            if ($askRelay) {
                $results.AddRange([object[]]@(Test-DemoAskRelay -Endpoint $askRelay -TimeoutSeconds 90 | Where-Object { $_.checkId -eq 'ASK.RELAY.HEALTH' }))
            }
        }
        catch {
            $results.Add((New-DemoResult -CheckId 'ASK.RELAY.HEALTH' -Area 'fabric' -Target 'subscription' -Status 'Warning' -Message ('Ask''s chat relay wasn''t woken: {0}' -f (Protect-DemoText -Text $_.Exception.Message)) -Remediation 'Nothing to do: the first question in the Insights app wakes it, in about 15 seconds.'))
        }
    }

    $keyVaultSection = $config['keyVault']
    $useVault = ($keyVaultSection -is [System.Collections.IDictionary]) -and [bool]$keyVaultSection['enabled']
    $noFail = @($results | Where-Object { $_.status -eq 'Fail' }).Count -eq 0
    if ($ResetAdminPassword -and -not $Interactive) {
        $results.Add((New-DemoResult -CheckId 'START.HOSTPASSWORD' -Area 'infra' -Target 'T2' -Status 'Not selected' -Message '-ResetAdminPassword works with -Interactive only, so no password was set.'))
    }
    elseif ($Interactive -and $ResetAdminPassword -and -not $whatIf -and $noFail -and $useVault) {
        # The opt-in vault replaces the clipboard (ADR 0009). The password is stored before it's set on the VM, so
        # a password nobody can read is never set.
        $hostVm = if ([string]$config['t2Mode'] -eq 'EvaluationOnlyAzureVm') { 'arcsql01' } else { 'archost01' }
        $vaultResults = @(Initialize-DemoKeyVault -Config $config -EnsureOnly -Confirm:$false)
        $results.AddRange([object[]]$vaultResults)
        if (@($vaultResults | Where-Object { $_.status -eq 'Fail' }).Count -eq 0) {
            $expires = ''
            $bastion = @($results | Where-Object { $_.checkId -eq 'START.BASTION' -and $_.status -eq 'Pass' }) | Select-Object -First 1
            if ($bastion -and $bastion.evidence -is [System.Collections.IDictionary]) {
                # Result evidence goes through JSON, which turns an ISO 8601 string into a DateTime.
                $value = $bastion.evidence['expiresUtc']
                $expires = if ($value -is [datetime]) { $value.ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [System.Globalization.CultureInfo]::InvariantCulture) } else { [string]$value }
                if ($expires -notmatch '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$') {
                    $expires = ''
                }
            }
            $oneTime = New-DemoAdminPassword
            try {
                $stored = Set-DemoHostPasswordSecret -Config $config -VmName $hostVm -Password $oneTime -ExpiresUtc $expires -Confirm:$false
                $results.Add($stored)
                if ($stored.status -eq 'Pass') {
                    $applied = Set-DemoVmLocalPassword -Config $config -VmName $hostVm -Password $oneTime -Confirm:$false
                    $results.Add($applied)
                    if ($applied.status -notin 'Pass', 'Warning') {
                        # The stored password never reached the VM, so nobody should read it.
                        $results.Add((Disable-DemoHostPasswordSecret -Config $config -VmName $hostVm -CheckId 'START.KEYVAULT.CLEANUP' -Confirm:$false))
                    }
                }
            }
            finally {
                $oneTime.Dispose()
            }
        }
    }
    elseif ($Interactive -and $ResetAdminPassword -and -not $whatIf -and $noFail) {
        $hostVm = if ([string]$config['t2Mode'] -eq 'EvaluationOnlyAzureVm') { 'arcsql01' } else { 'archost01' }
        $portalSteps = 'In the Azure portal, open {0}, then Help, then Reset password, and set a password you''ll use once; stop-demo.ps1 rotates it afterward.' -f $hostVm
        # The clipboard is checked before anything changes: the password is never displayed, so without a
        # clipboard there'd be no way to hand it over. Set-Clipboard doesn't fail where there's none (Linux without xclip
        # or a display, GitHub Codespaces, an SSH session, Cloud Shell), so the module's check decides (Phase 28).
        $clipboard = [bool](& $module { Test-DemoClipboard })
        if (-not $clipboard) {
            $results.Add((New-DemoResult -CheckId 'START.HOSTPASSWORD' -Area 'infra' -Target 'T2' -Status 'Manual action required' -Message 'This session has no working clipboard, so no one-time password was set: it''s never displayed.' -Remediation $portalSteps -DocUrl 'https://learn.microsoft.com/troubleshoot/azure/virtual-machines/windows/reset-rdp'))
            # The person may now set a password in the portal: the state records the handover, so stop-demo.ps1 rotates it
            # (Phase 28, ADR 0009).
            try {
                Set-DemoDeploymentState -Config $config -Value @{ HostPasswordSet = [DateTime]::UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [System.Globalization.CultureInfo]::InvariantCulture) } -Confirm:$false
            }
            catch {
                Write-DemoLog -Level Warning -Message ('The handover wasn''t recorded, so after you reset the password in the portal, reset it again to a random value you don''t keep: {0}' -f $_.Exception.Message)
            }
        }
        else {
            $password = New-DemoAdminPassword
            try {
                $set = Set-DemoVmLocalPassword -Config $config -VmName $hostVm -Password $password -Confirm:$false
                $results.Add($set)
                if ($set.status -in 'Pass', 'Warning') {
                    try {
                        Set-Clipboard -Value ([System.Net.NetworkCredential]::new('', $password).Password)
                        Write-DemoLog -Message ('The one-time password for {0} on {1} is on your clipboard. It isn''t shown or stored; stop-demo.ps1 rotates it.' -f $set.evidence['userName'], $hostVm)
                    }
                    catch {
                        $results.Add((New-DemoResult -CheckId 'START.CLIPBOARD' -Area 'infra' -Target 'T2' -Status 'Manual action required' -Message 'The one-time password was set but couldn''t be copied to the clipboard, and it''s never displayed.' -Remediation $portalSteps))
                    }
                }
            }
            finally {
                $password.Dispose()
            }
        }
    }

    # The switch for a VM this script sent Run Commands to after Start-DemoEnvironment (the host password), now that they're
    # done; nothing when Start-DemoEnvironment switched everything.
    $results.AddRange([object[]]@(& $module { param($Settings, $Known, $Requested) Send-DemoPendingActivitySwitch -Config $Settings -ActivityProfile (Get-DemoActivityProfile -Config $Settings -Requested $Requested) -Result $Known -CheckPrefix 'START' -RequestedBy 'start-demo' } $config $results.ToArray() $ActivityProfile))
    $activityDone = $true
}
finally {
    # A start that ends before its switch (Ctrl+C, an error) sends it now, without waiting, so no VM stays on the interim
    # baseline (2026-11-03).
    if (-not $activityDone) {
        & $module { param($Settings, $Requested) $null = Send-DemoPendingActivitySwitch -Config $Settings -ActivityProfile (Get-DemoActivityProfile -Config $Settings -Requested $Requested) -CheckPrefix 'START' -RequestedBy 'start-demo' -NoWait } $config $ActivityProfile
    }
}

Write-DemoResultReport -Result $results.ToArray() -Title 'start-demo.ps1'
Export-DemoResult -Result $results.ToArray() -Path $OutputPath
exit (Get-DemoExitCode -Result $results.ToArray() -TreatManualAsError:$TreatManualAsError)
