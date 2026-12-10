function Start-DemoEnvironment {
    <#
    .SYNOPSIS
    Starts the demo for a session: the cost guardrail, the VMs, T3 (resumed, or recreated with stable names
    when it was removed), the activity profile, an optional warm-up, and on-demand Bastion (plan sections 9.4
    and 9.6). start-demo.ps1 and the scheduled start and warm-up workflows call it.

    .DESCRIPTION
    1. The subscription guard; nothing runs if it fails.
    2. The cost guardrail (Test-DemoStartCost): the live estimate against sessionCeilingUsd and
       monthlyCeilingUsd, and the month-to-date actual cost plus one session against monthlyCeilingUsd. A Fail
       stops here, before anything starts; -SkipCostCheck skips it.
    3. Requests both VM starts at once, then waits until sqlvm01 and the T2 VM run (START.VM_*; ADR 0018). With a
       profile with incidents, a VM that was already running gets the interim baseline before the starts are waited for,
       and a VM this start booted gets it as soon as it runs (review of PR 16, 2026-11-04): its profile host resumes the
       profile stored there about 2 minutes after the boot. The first is sent without waiting (Invoke-DemoActivityQuiet).
       The second is retried on the VM every 15 seconds while its SQL Server, or T2's guest, starts, and this start's own
       Run Commands there wait for it, at most until its 10-minute bound; one not set by then is a START.INTERIM_<target>
       Warning with the commands (Wait-DemoActivityInterim, re-review of PR 16). A send Azure didn't confirm (its Azure
       CLI call didn't finish within 60 seconds, as on sqlvm01 while Azure still updated its Run Commands after the boot,
       or a conflict) is read before it's sent again, only when Azure doesn't have it, within the same bound; the Pass then
       says what its request needed (the rehearsal at d715e90f, 2026-12-10). The
       bootstraps resume on their own. A golden snapshot's source host gets its air-gapped guest back
       (T2.GOLDEN.SOURCE, Invoke-DemoGoldenSourceRelease) as soon as it runs, before its interim baseline; when the
       release leaves the guest off (a capture in progress there, or a release that failed), START.INTERIM_T2 is Not
       selected and nothing waits for it, and a T2 guest the relay holds for a golden capture, or one that isn't running,
       ends the VM's retries at once (review of PR 17, 2026-11-04). T1's monitoring plugin, which can stay NotRunning
       after a deallocation (live, 2026-10-22), gets the SQL IaaS Agent service restarted
       (START.T1.MONITORING, Restore-DemoSqlVmMonitoringPlugin): first it waits up to 8 minutes for the agent to
       report a fresh status, one reported after the VM's latest start (live, 2026-11-04: right after a cold start the
       instance view still said Running and OK from before the stop), because a restart right after boot, before the agent
       reports, left it NotRunning (live, 2026-10-26); then it restarts the service once when the fresh status isn't
       Running, or when no fresh status comes, and checks for Running and OK.
       A one-time host password left from an earlier session that couldn't be rotated is rotated now, unless
       -Interactive; with the Key Vault opt-in, the vault's copy is disabled too (START.KEYVAULT.CLEANUP).
       Before the VMs start, the session's auto-stop is scheduled (2026-11-19, Register-DemoActivityControlAutoStop,
       START.CONTROL.AUTOSTOP): the same one-time schedule a Run all session uses (dbhub-autostop, linked to DbHub-Stop),
       -AutoStopHours (4) after this start, or after the warm-up it waits for, so a forgotten session stops by itself; it
       replaces a pending one from an earlier session (the newer session's plan wins), and a later Run all or the Insights
       app's Start replaces it in turn. The result says when the demo stops, the nightly stop included. Without the session
       control's role (A1, before an Owner's grant) it isn't scheduled: a Warning says the nightly stop is the limit, with
       the grant. A DbHub-Stop job that's queued or running is waited for first, up to 10 minutes, and never stopped
       (START.CONTROL.STOPJOB): a Pass when it finishes; a Warning when it's still running after the wait or its state
       can't be read.
       With fabric.manageCapacity true (Phase 26b, ADR 0023), the Fabric capacity in fabric.capacityName is resumed
       when it's Paused and recorded in the group's DbHubFabricCapacityResumed tag, so stop-demo.ps1 pauses only what
       the demo resumed (START.FABRIC.CAPACITY; Resume-DemoFabricCapacity). With false, the default, it's Not selected
       and the capacity isn't called.
    4. T3 (the user-directed lifecycle, ADR 0016): when it exists, Invoke-DemoT3WarmUp resumes it. When
       stop-demo.ps1 -RemoveT3 removed it, the template recreates it under the same names (keeping the
       loaders' settings), then Add-DemoT1ToT3AdminGroup, Invoke-DemoT3SqlFromT1 -Name Setup,
       Enable-DemoT3Workload, the readiness gate (Test-DemoT3Readiness: Resource Graph, the extended property,
       and fresh telemetry, otherwise a Warning with the measured lag), and T1's monitoring: a template
       deployment keeps the SQL IaaS extension Updating for about 10 minutes, which is a wait, not a failure
       (Invoke-DemoSqlVmMonitoringWait -RestartAtOnce: Enable-DemoSqlVmMonitoring -WaitMinutes, as configure-monitoring.ps1
       -Target T1 does, then the agent's restart at once for a NotRunning plugin).
    4a. T4, the PostgreSQL flexible server (Phase 24, ADR 0019): its start is requested with the VMs
       (Servers - Start) and confirmed before its profile is set (START.T4.START). -SkipT4 leaves it stopped. An
       earlier run's record that left T4 out (DbHubT4Size None or Refused) is cleared, since no record leaves T4 out
       any more (2026-11-09): the next deploy.ps1 creates T4 when it doesn't exist (START.T4.RECORD).
    4b. T4's read replica (2026-11-13, ADR 0025), created for each session: once T4 is Ready, its creation goes out
       (Start-DemoT4ReplicaCreate, about 9 minutes) and runs while the profiles are set and the warm-up runs; the start
       waits for it at its end (START.T4.REPLICA, with START.T4.REPLICA.FALLBACK when Azure refused T4's size). A replica
       a session left stopped starts before T4, because Azure starts T4 only after its replicas (Invoke-DemoT4PowerAction).
       An environment deploy.ps1 hasn't set the replica up in is Not selected, with the upgrade's command; -SkipT4Replica
       leaves it out of a session. The session marks the replica as its own until the VMs' next auto-shutdown
       (Set-DemoT4ReplicaHold, 2026-11-16) before the warm-up: a new one through its template's tags, one that's running
       already at once, and one that was stopped once it's Ready. So a deploy.ps1 run that ends during the session leaves
       it (a Warning, START.T4.REPLICA.HOLD, when the mark couldn't be written).
    4c. T5, the Azure Cosmos DB account (2026-11-18, ADR 0027), has no stop, so nothing starts it: START.T5 says whether
       it's ready (a Warning with deploy.ps1's command for a demo deployed before T5). Its container exists only during a
       session (2026-11-19): when a stop deleted it, it's created again here, while the VMs boot (START.T5.CONTAINER,
       New-DemoT5Container, about a minute), and T5's profile is set with T1's once it's there.
    5. Sets the activity profile (-ActivityProfile, or the configured activityProfile, business-day by default since
       2026-11-03) on T1, T3, T4, T5, and T2 until the next auto-shutdown (START.PROFILE_*). A profile with incidents is set
       as its interim, baseline, first. The VMs don't set it at boot unless
       activityProfileOnBoot is true, so this is what starts the demo's activity. T2's guest needs a few
       minutes after the host starts, so its profile is retried. Then the on-demand activity control's finished
       Run Commands (DbHubControl-*) on the VMs that run are deleted without waiting (START.CONTROL.RUNCOMMANDS,
       Phase 28 follow-up; Remove-DemoControlRunCommand): the control's stop path never touches Run Command (ADR
       0020), so a VM keeps the last run's until then. A delete that fails is a Warning the next start retries.
    5a. The switch (2026-11-03, ADR 0010): this start's own Run Commands are done, so the targets on the interim baseline
       get the profile with incidents, one managed Run Command per VM, both VMs within 3 minutes (START.INCIDENTS_*;
       Send-DemoPendingActivitySwitch), and the console says what runs and how to choose the quieter baseline. A VM in
       -HoldActivitySwitchVm keeps the interim for the caller, which still sends it Run Commands: start-demo.ps1 switches
       it after the host password of -Interactive -ResetAdminPassword. A configuration that doesn't set activityProfile
       gets one notice (START.ACTIVITYPROFILE), with or without the cost guardrail.
    6. -WarmUpMinutes: the activity keeps running in the background, and START.WARMUP says when to check the
       telemetry (ADR 0018). With -WaitForWarmUp it waits that long, then checks that telemetry arrives for
       each started target (Test-DemoHubTelemetry), so Hub charts have history when the presenter joins.
    7. -Interactive deploys Bastion (New-DemoBastion), capped at bastionMaxHours. The one-time host password
       is start-demo.ps1's job, because it goes to the operator's clipboard or, with the Key Vault opt-in, to
       the vault.

    .PARAMETER Config
    Configuration from Get-DemoConfig.

    .PARAMETER ActivityProfile
    off, baseline, business-day, or incident:<scenario>; empty uses the configured activityProfile.

    .PARAMETER WarmUpMinutes
    Minutes of activity before the telemetry check (the scheduled start uses 30 with -WaitForWarmUp).

    .PARAMETER WaitForWarmUp
    Wait -WarmUpMinutes, then check the telemetry. Without it, the activity runs in the background and the
    function returns once the profiles are set.

    .PARAMETER SkipT3
    Leave T3 alone.

    .PARAMETER Interactive
    Deploy on-demand Bastion for the T2 setup-wizard step.

    .PARAMETER SkipCostCheck
    Start without the cost guardrail (for example right after a preflight that ran it).

    .PARAMETER T3ReadinessMinutes
    How long the readiness gate waits after T3 is recreated.

    .PARAMETER MonitoringWaitMinutes
    How long T1's monitoring may stay Updating after T3 is recreated.

    .PARAMETER T2ProfileRetrySeconds
    Seconds between profile attempts while T2's guest boots, and while T1's SQL Server starts (both VMs boot
    at once). T1's and T2's three attempts share one readiness budget of twice this (4 minutes by default): the VM
    side waits for its target within it, so a target that stays down costs about that once, plus the Run Commands'
    own time, and never a wait per attempt (Set-DemoTargetProfile). A target whose interim baseline this start waited
    for and that stayed down through it gets one attempt without a wait, so that wait and this budget don't add up
    (review of PR 17, 2026-11-04).

    .PARAMETER SkipT4
    Leave T4, the PostgreSQL flexible server, stopped.

    .PARAMETER SkipT4Replica
    Leave T4's read replica out of this session (ADR 0025): no wait for its creation, no cost for it, and no Read replica
    lag or replica-lag scenario.

    .PARAMETER T4StartMinutes
    How long to wait for T4 to be Ready before its activity profile is set.

    .PARAMETER HoldActivitySwitchVm
    VMs whose switch from the interim baseline the caller makes itself, after Run Commands it still sends them
    (start-demo.ps1 with -Interactive -ResetAdminPassword holds archost01 for the host password).

    .PARAMETER AutoStopHours
    Hours after this start (after the warm-up with -WaitForWarmUp) when the session's auto-stop stops the demo (default 4,
    2026-11-19); start-demo.ps1 -Hours.

    .EXAMPLE
    Start-DemoEnvironment -Config $config -WarmUpMinutes 30
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [ValidatePattern('^((off|baseline|business-day|incident:[a-z0-9][a-z0-9-]{0,47}))?$')]
        [string] $ActivityProfile = '',

        [ValidateRange(0, 240)]
        [int] $WarmUpMinutes = 0,

        [switch] $WaitForWarmUp,

        [switch] $SkipT3,

        [switch] $Interactive,

        [switch] $SkipCostCheck,

        [ValidateRange(0, 120)]
        [int] $T3ReadinessMinutes = 30,

        [ValidateRange(0, 60)]
        [int] $MonitoringWaitMinutes = 20,

        [ValidateRange(0, 600)]
        [int] $T2ProfileRetrySeconds = 120,

        [switch] $SkipT4,

        [switch] $SkipT4Replica,

        [ValidateRange(1, 30)]
        [int] $T4StartMinutes = 15,

        [AllowEmptyCollection()]
        [ValidateSet('sqlvm01', 'archost01')]
        [string[]] $HoldActivitySwitchVm = @(),

        [ValidateRange(0.5, 24)]
        [double] $AutoStopHours = 4
    )

    $results = [System.Collections.Generic.List[object]]::new()
    # The run's activity profile (business-day by default since 2026-11-03): set as its interim first, then switched once
    # this start's own Run Commands are done (ADR 0010). A start that ends before the switch is caught by start-demo.ps1.
    $activity = Get-DemoActivityProfile -Config $Config -Requested $ActivityProfile
    $switchTo = if ($activity.HasIncidents) { $activity.Name } else { '' }
    Clear-DemoActivitySwitch
    try {
        $results.Add((Assert-DemoAzContext -SubscriptionId ([string]$Config['subscriptionId']) -TenantId ([string]$Config['tenantId']) -Account ([string]$Config['azureAccount'])))
    }
    catch {
        $results.Add((New-DemoResult -CheckId 'PREFLIGHT.GUARD.CONTEXT' -Area 'preflight' -Target 'subscription' -Status 'Fail' -Message $_.Exception.Message -Remediation 'Nothing was started. Sign in yourself and run start-demo.ps1 again.'))
        return $results.ToArray()
    }
    $resourceGroupName = Get-DemoResourceGroupName -Config $Config
    $state = Get-DemoDeploymentState -Config $Config
    if (-not $state.Exists) {
        $results.Add((New-DemoResult -CheckId 'START.DEMO' -Area 'infra' -Target 'subscription' -Status 'Fail' -Message ('{0} doesn''t exist: there''s nothing to start.' -f $resourceGroupName) -Remediation 'Run deploy.ps1 first.'))
        return $results.ToArray()
    }
    $networkMode = if ($state.NetworkMode -in 'public', 'private') { $state.NetworkMode } else { (Resolve-DemoNetworkMode -ConfiguredMode ([string]$Config['networkMode']) -PolicyUnknown).EffectiveMode }

    # Once, with or without the cost guardrail: a configuration that doesn't set activityProfile gets the default.
    $notice = New-DemoActivityProfileNotice -ActivityProfile $activity -CheckPrefix 'START'
    if ($null -ne $notice) {
        $results.Add($notice)
    }
    if ($SkipCostCheck) {
        $results.Add((New-DemoResult -CheckId 'START.COST' -Area 'preflight' -Target 'subscription' -Status 'Not selected' -Message 'The cost guardrail was skipped (-SkipCostCheck).'))
    }
    else {
        # T4 at the size the fallback recorded (Phase 28 follow-up), so a General Purpose T4 is priced as such. Bastion only
        # with -Interactive, which deploys it, for at most bastionMaxHours (2026-11-19): a default session has none.
        $bastionHours = if ($Interactive) { [System.Math]::Min([double]$Config['bastionMaxHours'], [double](Get-DemoProfile).assumptions.demoHoursPerSession) } else { -1 }
        $cost = @(Test-DemoStartCost -Config (Resolve-DemoEffectiveConfig -Config $Config -State $state) -NetworkMode $networkMode -T3UseFreeLimit $state.T3UseFreeLimit -ActivityProfile $activity.Name -BastionHours $bastionHours)
        foreach ($item in $cost) {
            $results.Add($item)
        }
        if (@($cost | Where-Object { $_.status -eq 'Fail' }).Count -gt 0) {
            $results.Add((New-DemoResult -CheckId 'START.DEMO' -Area 'infra' -Target 'subscription' -Status 'Fail' -Message 'The cost guardrail failed, so nothing was started.' -Remediation 'Read the cost results above: pick a cheaper profile or options, or raise the ceiling in the configuration (ADR 0016). -SkipCostCheck starts anyway.'))
            return $results.ToArray()
        }
    }

    if (-not $PSCmdlet.ShouldProcess($resourceGroupName, 'Start the demo VMs, resume or recreate T3, and set the activity profile')) {
        $results.Add((New-DemoResult -CheckId 'START.DEMO' -Area 'infra' -Target 'subscription' -Status 'Not selected' -Message 'What if: nothing was started.'))
        return $results.ToArray()
    }
    # This start's time, before it starts anything (2026-11-19, DbHubStartDemoUtc): deploy.ps1's stop at the end of an update
    # leaves a session that began during that run alone, also one that gets no auto-stop (Get-DemoUpdateStopSession). Never
    # in the start's way. Recorded again once the VMs' starts are asked for (below).
    $recordStart = {
        try {
            Set-DemoDeploymentState -Config $Config -Value @{ StartDemoUtc = (ConvertTo-DemoBusyTimeText -Utc ([DateTime]::UtcNow)) } -Confirm:$false
        }
        catch {
            Write-DemoLog -Level Debug -Message ('This start''s time wasn''t recorded on the resource group: {0}' -f (Protect-DemoText -Text $_.Exception.Message))
        }
    }
    & $recordStart
    # start-demo.ps1's auto-stop (2026-11-19): the session stops by itself -AutoStopHours after this start, or after the
    # warm-up it waits for, through the same one-time schedule a Run all session uses (dbhub-autostop), which replaces an
    # earlier session's: the newer session's plan wins. A stop job already in flight is waited for first. Without the
    # session control's role it isn't scheduled, with a Warning: the nightly stop is the limit. Nothing here stops the start.
    if ((Get-DemoActivityControlSetting -Config $Config).Enabled) {
        try {
            foreach ($item in @(Register-DemoActivityControlAutoStop -Config $Config -Hours $AutoStopHours -WarmUpMinutes $(if ($WaitForWarmUp) { $WarmUpMinutes } else { 0 }) -Confirm:$false)) {
                $results.Add($item)
            }
        }
        catch {
            $results.Add((New-DemoResult -CheckId 'START.CONTROL.AUTOSTOP' -Area 'workload' -Target 'subscription' -Status 'Warning' -Message ('The demo''s auto-stop couldn''t be scheduled: {0}. The demo runs until ./scripts/stop-demo.ps1 or the nightly stop, and a pending one from an earlier session stops it at its time; the start carried on.' -f (Protect-DemoText -Text $_.Exception.Message)) -Remediation 'status.ps1 shows whether one is pending (STATUS.CONTROL). Run start-demo.ps1 again to schedule it; run stop-demo.ps1 when the session ends.' -DocUrl 'https://learn.microsoft.com/rest/api/automation/schedule/create-or-update'))
        }
    }
    # The busy marker (2026-11-14): this session takes over from a run the nightly stop waited for, so the deferred pass
    # goes and the VMs' auto-shutdown comes back to autoShutdownTime; a deploy.ps1 or a session that's still running keeps
    # its marker (START.NIGHTLYSTOP, when something changed; Resolve-DemoBusyNightlyStop).
    foreach ($item in @(Resolve-DemoBusyNightlyStop -Config $Config -State $state -Purpose Start -Confirm:$false)) {
        $results.Add($item)
    }
    # 2026-11-09 (user-directed: T4 is part of every deployment): an earlier run's "no T4" record doesn't hold any more, so
    # it goes here too, not only at the next deploy.ps1 that deploys the template.
    $recordedOff = [string](Get-DemoMemberValue -InputObject $state -Name 'T4Sku')
    if ($recordedOff -cin 'None', 'Refused') {
        try {
            Set-DemoDeploymentState -Config $Config -Value @{ T4Sku = ''; T4Refused = '' } -Confirm:$false
            $results.Add((New-DemoResult -CheckId 'START.T4.RECORD' -Area 't4' -Target 'T4' -Status 'Pass' -Message ('Cleared an earlier run''s record that left T4 out (DbHubT4Size {0}): T4 is part of every deployment since 2026-11-09, and ./scripts/deploy.ps1 creates it when it doesn''t exist.' -f $recordedOff) -Evidence ([ordered]@{ recorded = $recordedOff })))
        }
        catch {
            $results.Add((New-DemoResult -CheckId 'START.T4.RECORD' -Area 't4' -Target 'T4' -Status 'Warning' -Message ('An earlier run''s record that left T4 out (DbHubT4Size {0}) couldn''t be cleared: {1}' -f $recordedOff, (Protect-DemoText -Text $_.Exception.Message)) -Evidence ([ordered]@{ recorded = $recordedOff }) -Remediation 'Nothing to do: no record leaves T4 out any more, and the next ./scripts/deploy.ps1 that deploys the template clears it.'))
        }
    }
    $hostVm = Get-DemoHostVmName -Config $Config
    # fabric.manageCapacity (Phase 26b, ADR 0023): only a Paused capacity that's yours alone is resumed, and recorded in
    # the group's tags for stop-demo.ps1; with the default (false) the capacity isn't called.
    $results.Add((Resume-DemoFabricCapacity -Config $Config -State $state -Confirm:$false))
    # Both VMs boot at once (ADR 0018): both starts are requested, then each is waited for. T4's start is
    # requested with them and confirmed before its profile is set (Phase 24, ADR 0019). The results say which
    # starts this run requested, so a VM it started isn't reported as already running (Phase 25d).
    $startRequested = @{}
    foreach ($vm in 'sqlvm01', $hostVm) {
        $startRequested[$vm] = [bool](Request-DemoVmStart -Config $Config -VmName $vm)
    }
    # Again now that the VMs' starts are asked for (the re-review of 2026-11-19): a deploy.ps1 that began after the first
    # record, while this start was still on its control calls (a minute, or 10 when it waits for a stop job), found the VMs
    # stopped, so this later time is what tells its stop at the end that this session began during that run.
    & $recordStart
    # With activityProfileOnBoot, a VM this start starts sets the interim baseline itself at boot (2026-11-03), so its
    # targets are switched with the others.
    if ($activity.HasIncidents -and $Config.Contains('activityProfileOnBoot') -and [bool]$Config['activityProfileOnBoot']) {
        foreach ($vm in @('sqlvm01', $hostVm)) {
            if ($vm -in 'sqlvm01', 'archost01' -and $startRequested[$vm]) {
                Register-DemoActivitySwitch -VmName $vm
            }
        }
    }
    $t4On = -not $SkipT4 -and (Test-DemoT4Enabled -Config $Config)
    $t4Request = if ($t4On) { Invoke-DemoT4PowerAction -Config $Config -Action Start -WaitMinutes 0 -CheckPrefix START } else { $null }
    # T5 (2026-11-18, ADR 0027) has no stop, so its account was running already: START.T5 says whether it's there. Its
    # container exists only during a session (2026-11-19): it's created here when a stop deleted it, while the VMs boot
    # (START.T5.CONTAINER), and T5's activity profile is set with T1's below only once it's there.
    $t5Ready = $false
    if (Test-DemoT5Enabled -Config $Config) {
        $t5 = Get-DemoT5State -Config $Config -DeploymentId ([string]$state.Tags['deploymentId'])
        $t5Ready = [bool]$t5.Exists -and [string]$t5.State -eq 'Succeeded'
        if ($t5Ready) {
            $results.Add((New-DemoResult -CheckId 'START.T5' -Area 't5' -Target 'T5' -Status 'Pass' -Message ('T5 ({0}) is ready: an Azure Cosmos DB account has no stop, so it was running already{1}.' -f $t5.Names.AccountName, $(if ($t5.FreeTier) { ', on the free tier' } else { '' }))))
            $container = New-DemoT5Container -Config $Config -State $t5 -CheckId 'START.T5.CONTAINER' -Confirm:$false
            $results.Add($container)
            $t5Ready = [string]$container.status -eq 'Pass'
        }
        elseif ($t5.State -eq 'NotFound') {
            $results.Add((New-DemoResult -CheckId 'START.T5' -Area 't5' -Target 'T5' -Status 'Warning' -Message ('T5 ({0}) doesn''t exist yet: a demo deployed before 2026-11-18 doesn''t have it, so this session has no Azure Cosmos DB.' -f $t5.Names.AccountName) -Remediation 'Run ./scripts/deploy.ps1: it adds T5, with nothing else to do.' -DocUrl ([string](Get-DemoCosmosSetting)['docUrls']['hubMonitor'])))
        }
        else {
            $results.Add((New-DemoResult -CheckId 'START.T5' -Area 't5' -Target 'T5' -Status 'Warning' -Message ('T5 ({0}) is {1}{2}, so its activity isn''t started.' -f $t5.Names.AccountName, $t5.State, $(if ($t5.Error) { ': ' + $t5.Error } else { '' })) -Remediation 'Run ./scripts/status.ps1 in a few minutes; if it stays, run ./scripts/deploy.ps1.'))
        }
    }
    # A VM that was already running may still serve an earlier run's incidents: the targets this start sets get the
    # interim baseline before its own Run Commands reach that VM, and its switch brings the profile back (2026-11-03).
    $quietTargets = @('T1') + @(if (-not $SkipT3) { 'T3' }) + @(if ($t4On) { 'T4' }) + @(if ($t5Ready) { 'T5' }) + @('T2')
    $quieted = @(Invoke-DemoActivityQuiet -Config $Config -ActivityProfile $activity -VmName @(@('sqlvm01', $hostVm) | Where-Object { -not $startRequested[$_] }) -Target $quietTargets -RequestedBy 'start-demo' -PassThru | Where-Object { $_.Outcome -eq 'Sent' } | ForEach-Object { [string]$_.VmName } | Select-Object -Unique)
    $interimSent = [System.Collections.Generic.List[object]]::new()
    foreach ($vm in 'sqlvm01', $hostVm) {
        $startResult = Invoke-DemoVmPowerAction -Config $Config -VmName $vm -Action Start -StartRequested:$startRequested[$vm]
        $results.Add($startResult)
        if ([string]$startResult.status -ne 'Pass') {
            continue
        }
        # A golden snapshot's source host has an air-gapped guest until the first start after the capture: it's released as
        # soon as the host runs, before its interim baseline, which would otherwise wait up to 10 minutes for a guest that
        # stays off. When the release leaves it off (a capture in progress there, or a release that failed), the interim
        # is Not selected and nothing waits for it (review of PR 16 and PR 17, 2026-11-04).
        $held = $null
        if ($vm -eq $hostVm) {
            $sourceRelease = Invoke-DemoGoldenSourceRelease -Config $Config
            if ($null -ne $sourceRelease) {
                $results.Add($sourceRelease)
                $held = Get-DemoGoldenHeldInterimResult -ActivityProfile $activity -Release $sourceRelease -CheckPrefix 'START'
            }
        }
        if ($vm -in $quieted) {
            continue
        }
        # A VM this start booted resumes the profile stored there about 2 minutes after the boot (business-day lasts 8 hours
        # from its switch, or until 2 minutes before the next auto-shutdown, so it can outlive a stop), so it gets the
        # interim baseline as soon as it runs, before this start's own Run Commands there (review of PR 16, 2026-11-04).
        if ($null -ne $held) {
            $results.Add($held)
            continue
        }
        foreach ($sentItem in @(Invoke-DemoActivityQuiet -Config $Config -ActivityProfile $activity -VmName $vm -Target $quietTargets -RequestedBy 'start-demo' -Started -PassThru)) {
            $interimSent.Add($sentItem)
        }
    }
    # Its SQL Server, or T2's guest, can still be starting, so the VM retries the interim baseline, and this start's own
    # Run Commands there wait for it, at most until its 10-minute bound (re-review of PR 16, 2026-11-04).
    foreach ($item in @(Wait-DemoActivityInterim -Config $Config -ActivityProfile $activity -Record $interimSent.ToArray() -CheckPrefix 'START')) {
        $results.Add($item)
    }
    $running = @{}
    foreach ($vm in 'sqlvm01', $hostVm) {
        $running[$vm] = @($results | Where-Object { $_.checkId -eq ('START.VM_{0}' -f $vm.ToUpperInvariant()) -and $_.status -eq 'Pass' }).Count -gt 0
    }

    # After a deallocation, T1's monitoring plugin can stay NotRunning, so T1 sends no performance telemetry
    # (live, 2026-10-22); the SQL IaaS Agent service is restarted when it does, once the agent has reported the
    # plugin's status (live, 2026-10-26: a restart before that left it NotRunning).
    if ($running['sqlvm01']) {
        $results.Add((Restore-DemoSqlVmMonitoringPlugin -Config $Config))
    }

    if ($state.HostPasswordUtc -and -not $Interactive -and $running[$hostVm]) {
        Write-DemoLog -Message ('A one-time password set on {0} at {1} was never rotated; rotating it now.' -f $hostVm, $state.HostPasswordUtc)
        $results.Add((Set-DemoVmLocalPassword -Config $Config -VmName $hostVm -Rotate -Confirm:$false))
        if ((Get-DemoKeyVaultSetting -Config $Config).Enabled) {
            $results.Add((Disable-DemoHostPasswordSecret -Config $Config -VmName $hostVm -CheckId 'START.KEYVAULT.CLEANUP' -Confirm:$false))
        }
    }

    $t3Ready = $false
    if (-not $SkipT3) {
        $t3 = Get-DemoT3State -Config $Config -DeploymentId ([string]$state.Tags['deploymentId'])
        if ($t3.Exists) {
            foreach ($item in @(Invoke-DemoT3WarmUp -Config $Config)) {
                $results.Add($item)
            }
            $t3Ready = $true
        }
        elseif (-not $running['sqlvm01']) {
            $results.Add((New-DemoResult -CheckId 'START.T3' -Area 'infra' -Target 'T3' -Status 'Fail' -Message 'T3 doesn''t exist, and it can''t be recreated without T1 running.' -Remediation 'Fix the T1 start first, then run start-demo.ps1 again.'))
        }
        else {
            Write-DemoLog -Message ('T3 ({0}) doesn''t exist; recreating it under the same names.' -f $t3.ServerName)
            $useFreeLimit = if ([string]$Config['t3FreeOffer'] -eq 'off') { $false } elseif ($null -ne $state.T3UseFreeLimit) { [bool]$state.T3UseFreeLimit } else { [bool](Get-DemoT3FreeOfferStatus -Config $Config).UseFreeLimit }
            $deployArguments = @{
                Config                  = $Config
                NetworkMode             = $networkMode
                T3UseFreeLimit          = $useFreeLimit
                T3AdminGroupDisplayName = $state.T3AdminGroupName
            }
            if ($state.BundleSha256 -and $state.BundleChunkCount -gt 0) {
                $deployArguments['BootstrapBundleSha256'] = $state.BundleSha256
                $deployArguments['BootstrapChunkCount'] = $state.BundleChunkCount
                if ($state.RunnerSha256 -and $state.RunnerChunkCount -gt 0) {
                    $deployArguments['WorkloadRunnerSha256'] = $state.RunnerSha256
                    $deployArguments['WorkloadRunnerChunkCount'] = $state.RunnerChunkCount
                }
            }
            $deployment = Invoke-DemoTemplateDeployment @deployArguments
            foreach ($item in $deployment.Results) {
                $results.Add($item)
            }
            if ($deployment.Succeeded) {
                $group = Add-DemoT1ToT3AdminGroup -Config $Config -PrincipalId (Get-DemoT1PrincipalId -Config $Config)
                $results.Add($group)
                if ($group.status -in 'Pass', 'Warning') {
                    $setup = Invoke-DemoT3SqlFromT1 -Config $Config -Name Setup
                    $results.Add($setup.Result)
                    if ($setup.Status -in 'Pass', 'Warning' -and $state.RunnerSha256) {
                        $results.Add((Enable-DemoT3Workload -Config $Config -Confirm:$false))
                    }
                    $t3Ready = $setup.Status -in 'Pass', 'Warning'
                }
                $gate = Test-DemoT3Readiness -Config $Config -WaitMinutes $T3ReadinessMinutes
                foreach ($item in @($gate.Results)) {
                    $results.Add($item)
                }
                # The redeployment keeps the SQL IaaS extension Updating for about 10 minutes: a wait. A plugin it leaves
                # NotRunning gets the agent's restart at once, as after a start (Invoke-DemoSqlVmMonitoringWait; live, 2026-10-30).
                foreach ($item in @(Invoke-DemoSqlVmMonitoringWait -Config $Config -WaitMinutes $MonitoringWaitMinutes -RestartAtOnce -CheckId 'START.T1.MONITORING')) {
                    $results.Add($item)
                }
            }
        }
    }

    $t4Ready = $false
    $replicaContext = $null
    $replicaMarkPending = $false
    if ($t4On) {
        $t4Requested = $null -ne $t4Request -and [string](Get-DemoMemberValue -InputObject $t4Request.evidence -Name 'stateBefore') -notin @('', 'Ready')
        $t4Start = if ($t4Request.status -in 'Pass', 'Warning') { Invoke-DemoT4PowerAction -Config $Config -Action Start -WaitMinutes $T4StartMinutes -CheckPrefix START -Requested:$t4Requested } else { $t4Request }
        $results.Add($t4Start)
        $t4Ready = $t4Start.status -eq 'Pass' -and [string](Get-DemoMemberValue -InputObject $t4Start.evidence -Name 'stateAfter') -eq 'Ready'
        # T4's read replica (2026-11-13, ADR 0025), created for each session once T4 is Ready (about 9 minutes), while the
        # profiles are set and the warm-up runs; the start waits for it at its end (Complete-DemoT4ReplicaCreate).
        if ($SkipT4Replica) {
            $results.Add((New-DemoResult -CheckId 'START.T4.REPLICA' -Area 'infra' -Target 'T4' -Status 'Not selected' -Message 'T4''s read replica was left out of this session (-SkipT4Replica): Database Hub''s Read replica lag stays empty, and the replica-lag scenario isn''t available.' -Remediation 'Run ./scripts/start-demo.ps1 without -SkipT4Replica to have it (about 9 minutes).'))
        }
        elseif ($t4Ready) {
            $replicaContext = Start-DemoT4ReplicaCreate -Config $Config -CheckPrefix START -DeploymentId ([string]$state.Tags['deploymentId']) -Confirm:$false
            # The session marks its replica before the warm-up (2026-11-16), so a deploy.ps1 that ends meanwhile leaves it.
            $mark = Invoke-DemoT4ReplicaStartMark -Config $Config -Context $replicaContext -DeploymentId ([string]$state.Tags['deploymentId'])
            $replicaMarkPending = $mark.Pending
            if ($null -ne $mark.Result) {
                $results.Add($mark.Result)
            }
        }
        elseif (Test-DemoT4ReplicaSetUp -State $state) {
            $results.Add((New-DemoResult -CheckId 'START.T4.REPLICA' -Area 'infra' -Target 'T4' -Status 'Warning' -Message 'T4 isn''t running (START.T4.START says why), so its read replica wasn''t created: Database Hub''s Read replica lag stays empty this session.' -Remediation 'Run ./scripts/start-demo.ps1 again once T4 starts; it creates the replica.'))
        }
        else {
            $results.Add((New-DemoT4ReplicaNotSetUpResult -CheckId 'START.T4.REPLICA'))
        }
    }

    $t3Enabled = $t3Ready -and ((Test-DemoDeploymentStageReached -Recorded $state.Stage -Stage 'T3') -or @($results | Where-Object { $_.checkId -like 'WORKLOAD.T3*' -and $_.status -in 'Pass', 'Warning' }).Count -gt 0)
    $profileTargets = @('T1', 'T3') + @(if (Test-DemoT4Enabled -Config $Config) { 'T4' }) + @(if (Test-DemoT5Enabled -Config $Config) { 'T5' }) + @('T2')
    # A target whose interim baseline this start waited for has had that wait's readiness bound already: its VM tried it
    # every 15 seconds for up to 10 minutes. One that never answered then (TimedOut, or Failed after several attempts) gets
    # one more attempt below without another wait, so the two waits don't add up (review of PR 17, 2026-11-04).
    $stayedDown = @($results | Where-Object { [string]$_.checkId -match '^START\.INTERIM_T[12]$' -and [string]$_.status -eq 'Warning' } | Where-Object {
            $interimEvidence = Get-DemoMemberValue -InputObject $_ -Name 'evidence'
            $interimOutcome = [string](Get-DemoMemberValue -InputObject $interimEvidence -Name 'outcome')
            $interimOutcome -eq 'TimedOut' -or ($interimOutcome -eq 'Failed' -and [int](Get-DemoMemberValue -InputObject $interimEvidence -Name 'attempts') -gt 1)
        } | ForEach-Object { ([string]$_.checkId).Substring(([string]$_.checkId).Length - 2) })
    foreach ($target in $profileTargets) {
        $skip = ''
        if (-not $state.RunnerSha256) {
            $skip = 'No workload runner was deployed (deploy.ps1 -SkipRunner).'
        }
        elseif ($target -in 'T1', 'T3', 'T4', 'T5' -and -not $running['sqlvm01']) {
            $skip = 'sqlvm01 isn''t running.'
        }
        elseif ($target -eq 'T5' -and -not $t5Ready) {
            $skip = 'T5 isn''t ready (START.T5 or START.T5.CONTAINER says why), so its activity wasn''t started.'
        }
        elseif ($target -eq 'T4' -and $SkipT4) {
            $skip = 'T4 was left alone (-SkipT4).'
        }
        elseif ($target -eq 'T4' -and -not $t4Ready) {
            $skip = 'T4 isn''t running (START.T4.START says why), so its activity wasn''t started.'
        }
        elseif ($target -eq 'T4' -and -not (Test-DemoDeploymentStageReached -Recorded $state.Stage -Stage 'T4')) {
            $skip = 'T4 isn''t set up for the runner yet (deploy.ps1 runs Enable-DemoT4Workload in T1''s T4 step).'
        }
        elseif ($target -eq 'T3' -and $SkipT3) {
            $skip = 'T3 was left alone (-SkipT3).'
        }
        elseif ($target -eq 'T3' -and -not $t3Enabled) {
            $skip = 'T3 isn''t ready for the runner yet (deploy.ps1 runs Enable-DemoT3Workload in its T3 stage).'
        }
        elseif ($target -eq 'T2' -and ($hostVm -ne 'archost01' -or 'archost01' -notin $state.RunnerSentTo)) {
            $skip = 'T2 has no workload runner (the evaluation-only mode, or the runner wasn''t sent to archost01).'
        }
        elseif ($target -eq 'T2' -and -not $running[$hostVm]) {
            $skip = ('{0} isn''t running.' -f $hostVm)
        }
        # T2's guest boots after its host, and T1's SQL Server can still be starting because both VMs boot at once
        # (live, 2026-10-22: T1's first attempt found no server), so both retry, within one readiness budget that the
        # VM side waits in (2 x T2ProfileRetrySeconds; review, 2026-11-04: a wait per attempt took 34 to 64 minutes),
        # except one that already stayed down through its interim's wait (above).
        # A profile with incidents is set as its interim, baseline, and switched below once this start's own Run
        # Commands are done (2026-11-03).
        $attempts = if ($target -in 'T1', 'T2' -and $target -notin $stayedDown) { 3 } else { 1 }
        $set = Set-DemoTargetProfile -Config $Config -Target $target -ProfileName $activity.Interim -CheckPrefix 'START' -SkipReason $skip -RequestedBy 'start-demo' -Attempts $attempts -RetrySeconds $T2ProfileRetrySeconds -SwitchTo $switchTo
        $results.Add($set)
        if ($switchTo -and [string]$set.status -in 'Pass', 'Warning') {
            Register-DemoActivitySwitch -VmName $(if ($target -eq 'T2') { 'archost01' } else { 'sqlvm01' })
        }
    }

    # The on-demand control's finished Run Commands on the VMs that run (ADR 0020: its stop path leaves the last run's),
    # once this start's own Run Commands are done; a delete that fails is a Warning the next start retries.
    $runningVms = @(@('sqlvm01', $hostVm) | Where-Object { $running[$_] })
    if ($runningVms.Count -gt 0) {
        $cleanup = Remove-DemoControlRunCommand -Config $Config -VmName $runningVms -Confirm:$false
        if ($null -ne $cleanup) {
            $results.Add($cleanup)
        }
    }

    # The switch (2026-11-03, ADR 0010): this start's own Run Commands are done, so what runs the interim baseline gets the
    # profile with incidents now, at the warm-up's start, except a VM the caller still sends Run Commands to.
    if ($switchTo) {
        $switchVms = @(Get-DemoActivitySwitchVm | Where-Object { $_ -notin $HoldActivitySwitchVm })
        if ($switchVms.Count -gt 0) {
            foreach ($item in @(Send-DemoPendingActivitySwitch -Config $Config -ActivityProfile $activity -Result $results.ToArray() -CheckPrefix 'START' -RequestedBy 'start-demo' -VmName $switchVms)) {
                $results.Add($item)
            }
        }
    }
    Write-DemoLog -Message (Get-DemoActivitySummaryLine -ActivityProfile $activity)

    if ($WarmUpMinutes -gt 0 -and -not $WaitForWarmUp) {
        # The warm-up runs in the background (ADR 0018): the profiles keep the activity going until the next
        # auto-shutdown, so nothing here waits for it.
        $results.Add((New-DemoResult -CheckId 'START.WARMUP' -Area 'workload' -Target 'subscription' -Status 'Not selected' -Message ('The activity runs on the VMs until the next auto-shutdown, so Hub charts fill in from now; start-demo.ps1 didn''t wait {0} minutes for it. After that, check the telemetry: ./scripts/validate.ps1 -Area Telemetry.' -f $WarmUpMinutes) -Remediation '-WaitForWarmUp waits here and checks the telemetry instead (the scheduled warm-up workflows use it).'))
    }
    elseif ($WarmUpMinutes -gt 0) {
        Write-DemoLog -Message ('Warming up for {0} minutes so Hub charts have history.' -f $WarmUpMinutes)
        Start-Sleep -Seconds ($WarmUpMinutes * 60)
        $telemetryTargets = @('T1')
        if (-not $SkipT3 -and $t3Ready) {
            $telemetryTargets += 'T3'
        }
        if (Test-DemoDeploymentStageReached -Recorded $state.Stage -Stage 'T2') {
            $telemetryTargets += 'T2'
        }
        foreach ($item in @(Test-DemoHubTelemetry -Config $Config -Target $telemetryTargets -WaitMinutes 15)) {
            $results.Add($item)
        }
    }

    if ($Interactive) {
        $results.Add((New-DemoBastion -Config $Config -Confirm:$false))
    }
    if ($null -ne $replicaContext) {
        # The replica was being created during the profiles and the warm-up: its result, with the size fallback when Azure
        # refused T4's size (START.T4.REPLICA.FALLBACK), comes now.
        if (-not $replicaContext.Done) {
            Write-DemoLog -Message ('Waiting for T4''s read replica ({0}), which was being created meanwhile.' -f $replicaContext.Names.ServerName)
        }
        foreach ($item in @(Complete-DemoT4ReplicaCreate -Config $Config -Context $replicaContext)) {
            $results.Add($item)
        }
        # A replica that was stopped, or that another run was creating, is marked now that it's Ready (2026-11-16):
        # a deploy.ps1 run during this session leaves the replica at its end, until the VMs' next auto-shutdown
        # (Set-DemoT4ReplicaHold). stop-demo.ps1 deletes the replica, mark and all.
        if ($replicaMarkPending -and @($results | Where-Object { [string]$_.checkId -eq 'START.T4.REPLICA' -and [string]$_.status -eq 'Pass' }).Count -gt 0) {
            $hold = Set-DemoT4ReplicaHold -Config $Config -DeploymentId ([string]$state.Tags['deploymentId']) -Confirm:$false
            if ($null -ne $hold) {
                $results.Add($hold)
            }
        }
    }
    return $results.ToArray()
}
