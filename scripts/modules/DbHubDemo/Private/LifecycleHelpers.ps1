function Invoke-DemoVmPowerAction {
    <#
    .SYNOPSIS
    Starts or deallocates a demo VM and waits until Azure reports the power state, within -TimeoutSeconds.
    Returns a result: START.VM_<NAME> or STOP.VM_<NAME>. Internal.

    .DESCRIPTION
    'az vm start' and 'az vm deallocate' with --no-wait, then polls the instance view (Get-DemoVmPowerState),
    so one slow VM doesn't hold the other's command. A VM already in the wanted state isn't touched. A VM
    that's starting, stopping, or shows no power state yet is waited for; only a VM that Azure says doesn't
    exist is reported missing. A 409 Conflict (a policy-installed extension) is retried
    (Invoke-DemoAzWithConflictRetry). -StartRequested says that the caller already asked Azure to start the VM
    (Request-DemoVmStart), so a VM that's running by now isn't reported as "already running" (Phase 25d: both VMs
    were deallocated, start-demo.ps1 started them, and the results said they were already running). -DeallocateRequested
    does the same for a deallocate the caller already asked for (Invoke-DemoVmRestartRecovery): a VM that still reads
    running while Azure works on it gets no second deallocate (2026-11-17).
    Sources: https://learn.microsoft.com/cli/azure/vm#az-vm-start,
    https://learn.microsoft.com/cli/azure/vm#az-vm-deallocate (checked 2026-10-20).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [Parameter(Mandatory)]
        [string] $VmName,

        [Parameter(Mandatory)]
        [ValidateSet('Start', 'Deallocate')]
        [string] $Action,

        [ValidateRange(30, 3600)]
        [int] $TimeoutSeconds = 900,

        [ValidateRange(1, 120)]
        [int] $PollSeconds = 15,

        [switch] $StartRequested,

        # The caller already asked Azure to deallocate the VM (Invoke-DemoVmRestartRecovery), so a VM that still reads running
        # or stopped while Azure works on it gets no second deallocate (live, 2026-11-17: the recovery's deallocate went out
        # twice, 8 seconds apart, while the T2 host still read running).
        [switch] $DeallocateRequested
    )

    $subscriptionId = [string]$Config['subscriptionId']
    $resourceGroupName = Get-DemoResourceGroupName -Config $Config
    $checkId = '{0}.VM_{1}' -f $(if ($Action -eq 'Start') { 'START' } else { 'STOP' }), $VmName.ToUpperInvariant()
    $target = if ($VmName -eq 'sqlvm01') { 'T1' } else { 'T2' }
    $wanted = if ($Action -eq 'Start') { 'PowerState/running' } else { 'PowerState/deallocated' }
    $requested = $StartRequested -and $Action -eq 'Start'
    $before = Get-DemoVmPowerState -SubscriptionId $subscriptionId -ResourceGroupName $resourceGroupName -VmName $VmName
    if ($before -eq $wanted) {
        $message = if ($requested) { '{0} is running; this start requested it.' -f $VmName } else { '{0} is already {1}.' -f $VmName, $wanted.Split('/')[1] }
        return (New-DemoResult -CheckId $checkId -Area 'infra' -Target $target -Status 'Pass' -Message $message -Evidence ([ordered]@{ startRequested = [bool]$requested }))
    }
    # A VM that's still stopping or starting (for example the nightly auto-shutdown) rejects another power
    # operation with OperationNotAllowed, so wait until it settles. Right after a start request, the instance view
    # can also carry no power state at all (live, 2026-10-22: sqlvm01 just after both VMs' 'az vm start --no-wait'
    # was reported missing), so only a VM that Azure says doesn't exist is reported missing.
    $settle = [System.Diagnostics.Stopwatch]::StartNew()
    # A VM whose last operation failed shows no power state until another operation changes it (live, 2026-11-16: archost01's
    # start ended VMStartTimedOut, and stop-demo.ps1 waited 900 seconds for a power state, then sent no deallocate, so the
    # VM kept billing). Azure accepts a deallocate then, so it goes out at once; a start is left to its caller.
    $failedCode = ''
    while ($before -in '', 'PowerState/deallocating', 'PowerState/stopping', 'PowerState/starting' -and $settle.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        if (-not $before) {
            $show = Invoke-DemoAz -SubscriptionId $subscriptionId -ArgumentList @('vm', 'show', '--resource-group', $resourceGroupName, '--name', $VmName, '--query', 'id', '--output', 'tsv') -AllowFailure
            if ($show.ExitCode -ne 0 -and (Test-DemoAzNotFound -Text ([string]$show.StdErr))) {
                return (New-DemoResult -CheckId $checkId -Area 'infra' -Target $target -Status 'Fail' -Message ('{0} wasn''t found in {1}.' -f $VmName, $resourceGroupName) -Remediation 'Run deploy.ps1 first.')
            }
            if ($Action -eq 'Deallocate') {
                $failedCode = [string](@(Get-DemoVmStatusCode -SubscriptionId $subscriptionId -ResourceGroupName $resourceGroupName -VmName $VmName | Where-Object { $_ -like 'ProvisioningState/failed*' }) | Select-Object -First 1)
                if ($failedCode) {
                    Write-DemoLog -Message ('{0} reports no power state because its last operation failed ({1}), so it''s deallocated now.' -f $VmName, $failedCode)
                    break
                }
            }
            Write-DemoLog -Message ('{0} reports no power state yet; waiting.' -f $VmName)
        }
        else {
            Write-DemoLog -Message ('{0} is {1}; waiting until it settles.' -f $VmName, $before.Split('/')[1])
        }
        Start-Sleep -Seconds $PollSeconds
        $before = Get-DemoVmPowerState -SubscriptionId $subscriptionId -ResourceGroupName $resourceGroupName -VmName $VmName
    }
    if (-not $before -and -not $failedCode) {
        return (New-DemoResult -CheckId $checkId -Area 'infra' -Target $target -Status 'Warning' -Message ('{0} reported no power state for {1} seconds.' -f $VmName, $TimeoutSeconds) -Remediation 'Check the VM in the portal; run the script again.')
    }
    if ($before -eq $wanted) {
        return (New-DemoResult -CheckId $checkId -Area 'infra' -Target $target -Status 'Pass' -Message ('{0} is {1}.' -f $VmName, $wanted.Split('/')[1]))
    }
    $stillStarting = 'Wait until Azure has finished starting it (./scripts/status.ps1 shows its state), then run the script again; starting it again doesn''t help.'
    # A start that something else asked for and that Azure is still working on after the whole wait gets no second start:
    # Azure refuses another operation on the VM until it's done (2026-11-17, the coordinator's question on a dead start).
    if ($Action -eq 'Start' -and $before -eq 'PowerState/starting') {
        return (New-DemoResult -CheckId $checkId -Area 'infra' -Target $target -Status 'Warning' -Message ('{0} is still starting after {1} seconds: Azure is still working on its start, so no second start was sent.' -f $VmName, $TimeoutSeconds) -Remediation $stillStarting -Evidence ([ordered]@{ before = $before; after = $before; issued = ''; inProgress = $true }))
    }
    $verb = if ($Action -eq 'Start') { 'start' } else { 'deallocate' }
    # A start this run asked for (-StartRequested) that Azure is still working on reads stopped or deallocated, with its
    # provisioning state Updating, for minutes (live, 2026-11-16: archost01 read stopped and Updating for 12 minutes, and a
    # second start went out 19 seconds after the first, so every start showed twice in the activity log). It's waited for
    # with no second start; one is sent only if that start ends without the VM running.
    $pending = $requested -and $before -in 'PowerState/stopped', 'PowerState/deallocated' -and (Test-DemoVmOperationInProgress -SubscriptionId $subscriptionId -ResourceGroupName $resourceGroupName -VmName $VmName)
    $pendingDeallocate = $DeallocateRequested -and $Action -eq 'Deallocate' -and $before -in 'PowerState/running', 'PowerState/stopped' -and (Test-DemoVmOperationInProgress -SubscriptionId $subscriptionId -ResourceGroupName $resourceGroupName -VmName $VmName)
    $issued = ''
    if ($pendingDeallocate) {
        Write-DemoLog -Message ('{0}: Azure is still working on the deallocate that was asked for; waiting for it, with no second deallocate.' -f $VmName)
    }
    elseif (-not $pending) {
        $run = Invoke-DemoAzWithConflictRetry -SubscriptionId $subscriptionId -ArgumentList @('vm', $verb, '--resource-group', $resourceGroupName, '--name', $VmName, '--no-wait') -Label ('{0}: {1}' -f $VmName, $verb)
        if ($run.ExitCode -ne 0 -and -not ($Action -eq 'Deallocate' -and (Test-DemoAzVmNotRunning -Text ([string]$run.StdErr)))) {
            return (New-DemoResult -CheckId $checkId -Area 'infra' -Target $target -Status 'Fail' -Message ('az vm {0} {1} failed: {2}' -f $verb, $VmName, (Get-DemoDeploymentErrorText -Text $run.StdErr -MaxLength 400)))
        }
        $issued = $verb
    }
    else {
        Write-DemoLog -Message ('{0}: Azure is still working on the start this run asked for; waiting for it, with no second start.' -f $VmName)
    }
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $current = $before
    while ($watch.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        Start-Sleep -Seconds $PollSeconds
        $current = Get-DemoVmPowerState -SubscriptionId $subscriptionId -ResourceGroupName $resourceGroupName -VmName $VmName
        if ($current -eq $wanted) {
            $note = if ($failedCode) { ' Its last operation had failed ({0}), so it showed no power state before.' -f $failedCode } else { '' }
            return (New-DemoResult -CheckId $checkId -Area 'infra' -Target $target -Status 'Pass' -Message ('{0} is {1} after {2:N0} seconds.{3}' -f $VmName, $wanted.Split('/')[1], $watch.Elapsed.TotalSeconds, $note) -Evidence ([ordered]@{ before = $before; after = $current; issued = $issued; failedState = $failedCode }))
        }
        if ($pending -and $current -in 'PowerState/stopped', 'PowerState/deallocated' -and -not (Test-DemoVmOperationInProgress -SubscriptionId $subscriptionId -ResourceGroupName $resourceGroupName -VmName $VmName)) {
            # The start Azure was working on ended without the VM running, so this one starts it, once.
            $pending = $false
            $run = Invoke-DemoAzWithConflictRetry -SubscriptionId $subscriptionId -ArgumentList @('vm', 'start', '--resource-group', $resourceGroupName, '--name', $VmName, '--no-wait') -Label ('{0}: start' -f $VmName)
            if ($run.ExitCode -ne 0) {
                return (New-DemoResult -CheckId $checkId -Area 'infra' -Target $target -Status 'Fail' -Message ('az vm start {0} failed: {1}' -f $VmName, (Get-DemoDeploymentErrorText -Text $run.StdErr -MaxLength 400)))
            }
            $issued = 'start'
        }
        if ($pendingDeallocate -and $current -in 'PowerState/running', 'PowerState/stopped' -and -not (Test-DemoVmOperationInProgress -SubscriptionId $subscriptionId -ResourceGroupName $resourceGroupName -VmName $VmName)) {
            # The deallocate that was asked for ended without the VM deallocated, so this one deallocates it, once.
            $pendingDeallocate = $false
            $run = Invoke-DemoAzWithConflictRetry -SubscriptionId $subscriptionId -ArgumentList @('vm', 'deallocate', '--resource-group', $resourceGroupName, '--name', $VmName, '--no-wait') -Label ('{0}: deallocate' -f $VmName)
            if ($run.ExitCode -ne 0 -and -not (Test-DemoAzVmNotRunning -Text ([string]$run.StdErr))) {
                return (New-DemoResult -CheckId $checkId -Area 'infra' -Target $target -Status 'Fail' -Message ('az vm deallocate {0} failed: {1}' -f $VmName, (Get-DemoDeploymentErrorText -Text $run.StdErr -MaxLength 400)))
            }
            $issued = 'deallocate'
        }
    }
    # A start Azure is still working on when the wait ends (it reads starting, or stopped or deallocated with an operation in
    # progress, as a host whose VM agent never gets ready did for up to an hour, R871) is said so, for the caller's fix.
    $inProgress = $Action -eq 'Start' -and ($current -eq 'PowerState/starting' -or $pending -or ($current -in 'PowerState/stopped', 'PowerState/deallocated' -and (Test-DemoVmOperationInProgress -SubscriptionId $subscriptionId -ResourceGroupName $resourceGroupName -VmName $VmName)))
    if ($inProgress) {
        return (New-DemoResult -CheckId $checkId -Area 'infra' -Target $target -Status 'Warning' -Message ('{0} is still {1} after {2} seconds: Azure is still working on its start.' -f $VmName, $current, $TimeoutSeconds) -Remediation $stillStarting -Evidence ([ordered]@{ before = $before; after = $current; issued = $issued; inProgress = $true }))
    }
    return (New-DemoResult -CheckId $checkId -Area 'infra' -Target $target -Status 'Warning' -Message ('{0} is still {1} after {2} seconds.' -f $VmName, $current, $TimeoutSeconds) -Remediation 'Check the VM in the portal; run the script again.' -Evidence ([ordered]@{ before = $before; after = $current; issued = $issued }))
}

function Test-DemoVmOperationInProgress {
    <#
    .SYNOPSIS
    $true when the VM's instance view says Azure is still working on it (ProvisioningState/updating), such as a start it
    accepted and hasn't finished. $false otherwise, and when the instance view can't be read. Internal.
    Source: https://learn.microsoft.com/azure/virtual-machines/states-billing (provisioning states, checked 2026-11-16).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string] $SubscriptionId,

        [Parameter(Mandatory)]
        [string] $ResourceGroupName,

        [Parameter(Mandatory)]
        [string] $VmName
    )

    return (@(Get-DemoVmStatusCode -SubscriptionId $SubscriptionId -ResourceGroupName $ResourceGroupName -VmName $VmName) -contains 'ProvisioningState/updating')
}

function Get-DemoVmStatusCode {
    <#
    .SYNOPSIS
    The status codes of a VM's instance view (ProvisioningState/..., PowerState/...), in one bounded read; none when it
    can't be read. Internal.
    Source: https://learn.microsoft.com/cli/azure/vm#az-vm-get-instance-view
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)]
        [string] $SubscriptionId,

        [Parameter(Mandatory)]
        [string] $ResourceGroupName,

        [Parameter(Mandatory)]
        [string] $VmName
    )

    $codes = Invoke-DemoAz -SubscriptionId $SubscriptionId -ArgumentList @('vm', 'get-instance-view', '--resource-group', $ResourceGroupName, '--name', $VmName, '--query', 'instanceView.statuses[].code', '--output', 'json') -AsJson -AllowFailure -TimeoutSeconds 120
    return [string[]]@($codes | Where-Object { $null -ne $_ } | ForEach-Object { [string]$_ })
}

function Request-DemoVmStart {
    <#
    .SYNOPSIS
    Asks Azure to start a deallocated or stopped demo VM without waiting ('az vm start --no-wait'), so several
    VMs boot at once; Invoke-DemoVmPowerAction then waits for each. Returns $true when a start was requested.
    Internal.

    .DESCRIPTION
    A VM in any other state is left alone (Invoke-DemoVmPowerAction handles it). A 409 Conflict (a
    policy-installed extension) is retried (Invoke-DemoAzWithConflictRetry). A failed request isn't an error
    here: Invoke-DemoVmPowerAction requests the start again and reports it.
    Source: https://learn.microsoft.com/cli/azure/vm#az-vm-start (checked 2026-10-22).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [Parameter(Mandatory)]
        [string] $VmName
    )

    $subscriptionId = [string]$Config['subscriptionId']
    $resourceGroupName = Get-DemoResourceGroupName -Config $Config
    $power = Get-DemoVmPowerState -SubscriptionId $subscriptionId -ResourceGroupName $resourceGroupName -VmName $VmName
    if ($power -notin 'PowerState/deallocated', 'PowerState/stopped') {
        return $false
    }
    $run = Invoke-DemoAzWithConflictRetry -SubscriptionId $subscriptionId -ArgumentList @('vm', 'start', '--resource-group', $resourceGroupName, '--name', $VmName, '--no-wait') -Label ('{0}: start' -f $VmName)
    return ($run.ExitCode -eq 0)
}

function Request-DemoStoppedStart {
    <#
    .SYNOPSIS
    deploy.ps1 on an existing environment (Phase 28 live finding, 2026-10-30): asks Azure to start the demo VMs that are
    deallocated or stopped, and T4 when it's deployed and stopped, without waiting, so they boot while preflight runs.
    Returns what Wait-DemoStoppedStart waits for: Needed, Vms (each VM that wasn't running, with its power state and
    whether a start was requested), T4 (the start request's result, or $null), Names (for the status page), Requested
    (what this run asked to start), and Running (the VMs that were already running, which can serve an earlier run's
    activity profile; Invoke-DemoActivityQuiet, 2026-11-03). Internal.

    .DESCRIPTION
    The nightly auto-shutdown, stop-demo.ps1, or a Ctrl+C followed by a stop leaves the VMs deallocated, and every Run
    Command then fails ("the VM isn't running"), so "run ./scripts/deploy.ps1 again; it continues where it stopped"
    didn't. Each VM's power state is read (Get-DemoVmPowerState): a running VM, and one that doesn't exist yet (a first
    deployment, or a golden restore the template creates), is left alone, read-only; a deallocated or stopped one gets
    'az vm start --no-wait' (Request-DemoVmStart); one that's still deallocating, stopping, or starting is only waited
    for later (Invoke-DemoVmPowerAction). T4 gets Servers - Start when it's deployed and stopped
    (Invoke-DemoT4PowerAction -WaitMinutes 0, which only reads a T4 that's Ready). T3, serverless, resumes on its own at
    the first connection. The status page's StartVms step says what starts, with no action needed.
    Source: https://learn.microsoft.com/cli/azure/vm#az-vm-start (checked 2026-10-30).
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [switch] $SkipT4,

        [AllowEmptyString()]
        [string] $ProgressPath = ''
    )

    $request = [pscustomobject]@{ Needed = $false; Vms = [ordered]@{}; T4 = $null; Names = @(); Requested = @(); Running = @() }
    $subscriptionId = [string]$Config['subscriptionId']
    $resourceGroupName = Get-DemoResourceGroupName -Config $Config
    $power = [ordered]@{}
    foreach ($vm in 'sqlvm01', (Get-DemoHostVmName -Config $Config)) {
        $power[$vm] = Get-DemoVmPowerState -SubscriptionId $subscriptionId -ResourceGroupName $resourceGroupName -VmName $vm
    }
    $request.Running = @($power.Keys | Where-Object { $power[$_] -eq 'PowerState/running' })
    $stopped = @($power.Keys | Where-Object { $power[$_] -and $power[$_] -ne 'PowerState/running' })
    $t4On = -not $SkipT4 -and (Test-DemoT4Enabled -Config $Config)
    if (($stopped.Count -gt 0 -or $t4On) -and -not $PSCmdlet.ShouldProcess($resourceGroupName, 'Start the demo VMs, and T4, that are stopped')) {
        return $request
    }
    foreach ($vm in $stopped) {
        $requested = $false
        if ($power[$vm] -in 'PowerState/deallocated', 'PowerState/stopped') {
            $requested = [bool](Request-DemoVmStart -Config $Config -VmName $vm)
        }
        $request.Vms[$vm] = [pscustomobject]@{ Before = [string]$power[$vm]; Requested = $requested }
    }
    if ($t4On) {
        # A T4 that's Ready is only read; one whose start failed is reported by Wait-DemoStoppedStart.
        $t4 = Invoke-DemoT4PowerAction -Config $Config -Action Start -WaitMinutes 0 -CheckPrefix DEPLOY
        $before = [string](Get-DemoMemberValue -InputObject (Get-DemoMemberValue -InputObject $t4 -Name 'evidence') -Name 'stateBefore')
        if ([string]$t4.status -eq 'Fail' -or ([string]$t4.status -eq 'Pass' -and $before -and $before -ne 'Ready')) {
            $request.T4 = $t4
        }
    }
    $names = @(foreach ($vm in $request.Vms.Keys) { '{0} ({1})' -f $vm, $request.Vms[$vm].Before.Split('/')[-1] }) + @(if ($null -ne $request.T4 -and [string]$request.T4.status -eq 'Pass') { 'T4 (stopped)' })
    $request.Names = @($names)
    # What this run itself asked to start, which bills until a stop (a VM that was still deallocating is only waited for).
    $request.Requested = @(@($request.Vms.Keys | Where-Object { $request.Vms[$_].Requested }) + @(if ($null -ne $request.T4 -and [string]$request.T4.status -eq 'Pass') { 'T4' }))
    $request.Needed = $request.Vms.Count -gt 0 -or $null -ne $request.T4
    # Remembered for deploy.ps1's ending, which names what runs and bills when the run isn't DONE, even after Ctrl+C.
    Add-DemoProgressStartedVm -Path $ProgressPath -Name $request.Requested
    if ($names.Count -gt 0) {
        Write-DemoLog -Message ('Starting what was stopped (the nightly auto-shutdown, stop-demo.ps1, or a stop): {0}. It boots while the run goes on.' -f ($names -join ', '))
        # Plain words for the person (Phase 28 live run, 2026-10-30): which VMs start, why, and that nothing is needed
        # from them; a state is named once when they share it.
        $stoppedItems = @(@(foreach ($vm in $request.Vms.Keys) { [pscustomobject]@{ Name = $vm; State = $request.Vms[$vm].Before.Split('/')[-1] } }) + @(if ($null -ne $request.T4 -and [string]$request.T4.status -eq 'Pass') { [pscustomobject]@{ Name = 'T4'; State = 'stopped' } }))
        $states = @($stoppedItems | ForEach-Object { $_.State } | Select-Object -Unique)
        $labels = @(foreach ($entry in $stoppedItems) { if ($states.Count -gt 1 -and $entry.State -ne 'stopped') { '{0} ({1})' -f $entry.Name, $entry.State } else { $entry.Name } })
        $list = if ($labels.Count -le 2) { $labels -join ' and ' } else { '{0}, and {1}' -f ($labels[0..($labels.Count - 2)] -join ', '), $labels[-1] }
        $why = if ($states.Count -eq 1 -and $states[0] -ne 'stopped') { ' ({0})' -f $states[0] } else { '' }
        Set-DemoProgressStep -Path $ProgressPath -Id 'StartVms' -State 'Running' -Message ('Starting {0}, which {1} stopped{2}; no action needed from you.' -f $list, $(if ($stoppedItems.Count -eq 1) { 'was' } else { 'were' }), $why)
    }
    elseif (-not $request.Needed) {
        Set-DemoProgressStep -Path $ProgressPath -Id 'StartVms' -State 'Skipped' -Message 'Not needed: nothing was stopped.'
    }
    return $request
}

function Wait-DemoStoppedStart {
    <#
    .SYNOPSIS
    Waits for what Request-DemoStoppedStart started (Phase 28 live finding): each VM until it runs
    (Invoke-DemoVmPowerAction, START.VM_*), the guest of a golden snapshot's source host (Invoke-DemoGoldenSourceRelease,
    as start-demo.ps1 does; any other T2 guest starts with its host), and T4 until it's Ready (DEPLOY.T4.START). Returns
    the results with DEPLOY.VMSTART: Pass when every VM runs, Fail when one doesn't, because every Run Command on it would
    fail, so the caller stops there. Updates the status page's StartVms step, which also says when a VM's interim baseline
    needed a retry of its request, or wasn't set, and then takes its Warning (Get-DemoInterimProgressNote, 2026-12-10).
    Nothing when nothing was stopped. T1's
    monitoring plugin, which can stop after a restart, is the caller's next check (Invoke-DemoT1MonitoringCheck), on
    every run without a T1 Monitoring step, whether or not this run started sqlvm01. With -ActivityProfile (one with
    incidents), each VM that now runs gets its targets' interim baseline as soon as it does (Invoke-DemoActivityQuiet
    -Started): its profile host resumes the profile stored there about 2 minutes after the boot (review of PR 16,
    2026-11-04). The VM retries it while its SQL Server, or T2's guest, starts, and this waits for it before the run's
    first Run Command there, at most until its 10-minute bound, with DEPLOY.INTERIM_<target> (Wait-DemoActivityInterim,
    re-review of PR 16). On the T2 host the golden source's release comes first, so the interim never waits for a guest a
    capture left off; when the release leaves it off (a capture in progress there, or a release that failed),
    DEPLOY.INTERIM_T2 is Not selected and nothing is sent or waited for there (Get-DemoGoldenHeldInterimResult, review of
    PR 17, 2026-11-04). DEPLOY.VMSTART's evidence also says what the run found (2026-11-19): running, the VMs that ran when
    it began, and before, each stopped VM's power state then and T4's, so the run's end stops again what it started when the
    demo was stopped (Invoke-DemoUpdateEndStop). Internal.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [AllowNull()]
        [object] $Request,

        [AllowEmptyString()]
        [string] $ProgressPath = '',

        [ValidateRange(1, 60)]
        [int] $T4WaitMinutes = 15,

        [AllowNull()]
        [pscustomobject] $ActivityProfile = $null
    )

    $results = [System.Collections.Generic.List[object]]::new()
    if ($null -eq $Request -or -not [bool]$Request.Needed) {
        return $results.ToArray()
    }
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $notRunning = [System.Collections.Generic.List[string]]::new()
    # What this run itself started: its own request (Request-DemoVmStart), or the start Invoke-DemoVmPowerAction issued
    # once a VM that was still stopping had settled; never one that was already starting (Phase 28 review).
    $issued = [System.Collections.Generic.List[string]]::new()
    $interimSent = [System.Collections.Generic.List[object]]::new()
    # The VMs whose start Azure is still working on when the wait ends (Invoke-DemoVmPowerAction's inProgress): starting
    # one again doesn't help, so the fix is to wait and run deploy.ps1 again (2026-11-17).
    $stillStarting = [System.Collections.Generic.List[string]]::new()
    $hostVm = Get-DemoHostVmName -Config $Config
    foreach ($vm in @($Request.Vms.Keys)) {
        $item = Invoke-DemoVmPowerAction -Config $Config -VmName $vm -Action Start -StartRequested:([bool]$Request.Vms[$vm].Requested)
        $results.Add($item)
        if ([string]$item.status -ne 'Pass') {
            $notRunning.Add($vm)
            if ([bool](Get-DemoMemberValue -InputObject (Get-DemoMemberValue -InputObject $item -Name 'evidence') -Name 'inProgress')) {
                $stillStarting.Add($vm)
            }
        }
        else {
            # The T2 guest starts with its host (its automatic start action), except on a golden snapshot's source host,
            # whose air-gapped guest is reconnected first, as start-demo.ps1 does: before the host's interim baseline,
            # which would otherwise wait for a guest that stays off (review of PR 16 and PR 17, 2026-11-04).
            $held = $null
            if ($vm -eq $hostVm) {
                $release = Invoke-DemoGoldenSourceRelease -Config $Config
                if ($null -ne $release) {
                    $results.Add($release)
                    if ($null -ne $ActivityProfile) {
                        $held = Get-DemoGoldenHeldInterimResult -ActivityProfile $ActivityProfile -Release $release -CheckPrefix 'DEPLOY'
                    }
                }
            }
            if ($null -ne $held) {
                $results.Add($held)
            }
            elseif ($null -ne $ActivityProfile) {
                foreach ($sentItem in @(Invoke-DemoActivityQuiet -Config $Config -ActivityProfile $ActivityProfile -VmName $vm -RequestedBy 'deploy' -Started -PassThru)) {
                    $interimSent.Add($sentItem)
                }
            }
        }
        $itemEvidence = Get-DemoMemberValue -InputObject $item -Name 'evidence'
        if ([bool]$Request.Vms[$vm].Requested -or [string](Get-DemoMemberValue -InputObject $itemEvidence -Name 'issued') -eq 'start') {
            $issued.Add($vm)
        }
    }
    # The interim baseline on each VM this run started is retried there while its SQL Server, or T2's guest, starts, and
    # the run's first Run Command there (the tracks') waits for it, at most until its 10-minute bound (re-review of PR 16,
    # 2026-11-04).
    $interimResults = [System.Collections.Generic.List[object]]::new()
    if ($null -ne $ActivityProfile -and $interimSent.Count -gt 0) {
        foreach ($interim in @(Wait-DemoActivityInterim -Config $Config -ActivityProfile $ActivityProfile -Record $interimSent.ToArray() -CheckPrefix 'DEPLOY')) {
            $results.Add($interim)
            $interimResults.Add($interim)
        }
    }
    $t4 = $null
    if ($null -ne $Request.T4) {
        $t4 = if ([string]$Request.T4.status -eq 'Pass') { Invoke-DemoT4PowerAction -Config $Config -Action Start -WaitMinutes $T4WaitMinutes -CheckPrefix DEPLOY -Requested } else { $Request.T4 }
        $results.Add($t4)
    }
    $minutes = [int][System.Math]::Ceiling($watch.Elapsed.TotalMinutes)
    $vms = @($Request.Vms.Keys)
    $t4Started = $null -ne $t4 -and [string]$t4.status -eq 'Pass'
    $evidence = [ordered]@{ vms = $vms; started = $issued.ToArray(); notRunning = $notRunning.ToArray(); t4 = $(if ($null -ne $t4) { [string]$t4.status } else { '' }); minutes = $minutes }
    # What the run found (2026-11-19), for its end: a demo that was stopped is stopped again (Invoke-DemoUpdateEndStop).
    $before = [ordered]@{}
    foreach ($vm in $vms) {
        $before[$vm] = ([string](Get-DemoMemberValue -InputObject $Request.Vms[$vm] -Name 'Before')).Split('/')[-1]
    }
    if ($null -ne $Request.T4) {
        $before['T4'] = [string](Get-DemoMemberValue -InputObject (Get-DemoMemberValue -InputObject $Request.T4 -Name 'evidence') -Name 'stateBefore')
    }
    $foundRunning = Get-DemoMemberValue -InputObject $Request -Name 'Running'
    $evidence['running'] = @(@($foundRunning) | Where-Object { $_ } | ForEach-Object { [string]$_ })
    $evidence['before'] = $before
    # Remembered for the ending's line about what bills: what this run started and now runs, and T4 when it started it.
    Add-DemoProgressStartedVm -Path $ProgressPath -Name (@($issued | Where-Object { $_ -notin $notRunning }) + @(if ($t4Started) { 'T4' }))
    $t4Text = if ($null -eq $t4) { '' } elseif ([string]$t4.status -eq 'Pass') { ' T4 is Ready.' } else { ' T4: {0}' -f [string]$t4.message }
    if ($notRunning.Count -gt 0) {
        $message = '{0} isn''t running, so the steps that need it can''t run (Run Command needs a running VM).{1}' -f ($notRunning -join ' and '), $t4Text
        # A VM Azure is still starting gets no "start it" fix: a second start doesn't help, and the next deploy.ps1, once the
        # start has ended, goes on; when the T2 host's VM agent stays down then, its T2 track brings the host back, and
        # builds it again once if it must (R871, R872). A rebuild here would guess: the agent can't be read before the VM
        # runs, and a slow start can be a healthy one (2026-11-17, the coordinator's question).
        $fixes = [System.Collections.Generic.List[string]]::new()
        if ($stillStarting.Count -gt 0) {
            $one = $stillStarting.Count -eq 1
            $fixes.Add(('Azure is still starting {0}: don''t start {1} yourself. Run ./scripts/deploy.ps1 again once it has finished, at most about an hour after the start (./scripts/status.ps1 shows {2} state): it continues where it stopped.{3}' -f ($stillStarting -join ' and '), $(if ($one) { 'it' } else { 'them' }), $(if ($one) { 'its' } else { 'their' }), $(if ($hostVm -in $stillStarting) { (' When {0}''s VM agent stays down then, that run brings it back, and builds it again once if it must.' -f $hostVm) } else { '' })))
        }
        $other = @($notRunning | Where-Object { $_ -notin $stillStarting })
        if ($other.Count -gt 0) {
            $fixes.Add(('Start {0} in the Azure portal, or run ./scripts/start-demo.ps1, then run ./scripts/deploy.ps1 again: it continues where it stopped.' -f ($other -join ' and ')))
        }
        $evidence['stillStarting'] = $stillStarting.ToArray()
        $results.Add((New-DemoResult -CheckId 'DEPLOY.VMSTART' -Area 'infra' -Target 'subscription' -Status 'Fail' -Message $message -Evidence $evidence -Remediation ($fixes -join ' ') -DocUrl 'https://learn.microsoft.com/cli/azure/vm#az-vm-start'))
        Set-DemoProgressStep -Path $ProgressPath -Id 'StartVms' -Status 'Fail' -Message $message
        return $results.ToArray()
    }
    $message = if ($vms.Count -gt 0) { 'Started {0}, which had been stopped, in about {1} minute(s).{2}' -f ($vms -join ' and '), $minutes, $t4Text } elseif ([string]$t4.status -eq 'Pass') { 'Started T4, which had been stopped; it''s Ready.' } else { 'T4 was stopped, and it isn''t Ready: {0}' -f [string]$t4.message }
    $status = if ($null -ne $t4 -and [string]$t4.status -ne 'Pass') { 'Warning' } else { 'Pass' }
    $results.Add((New-DemoResult -CheckId 'DEPLOY.VMSTART' -Area 'infra' -Target 'subscription' -Status $status -Message $message -Evidence $evidence -DocUrl 'https://learn.microsoft.com/cli/azure/vm#az-vm-start'))
    # The row also says what the interim baseline needed on the VMs this run started (2026-12-10): a request that needed a
    # retry, or one not set, whose Warning the row takes.
    $rowMessage = $message
    $rowStatus = $status
    $note = Get-DemoInterimProgressNote -Result $interimResults.ToArray()
    if ($note) {
        $rowMessage = '{0} {1}' -f $message, $note
        if (@($interimResults | Where-Object { [string]$_.status -eq 'Warning' }).Count -gt 0) {
            $rowStatus = Get-DemoWorstStatus -Status @($status, 'Warning')
        }
    }
    Set-DemoProgressStep -Path $ProgressPath -Id 'StartVms' -Status $rowStatus -Message $rowMessage -MaxLength 800
    return $results.ToArray()
}

function Get-DemoBastionInfo {
    <#
    .SYNOPSIS
    The on-demand Bastion: whether its host and its public IP exist, with the host's expiry tag. Returns
    $null when the resource group can't be listed. Internal.

    .DESCRIPTION
    One 'az resource list' of the demo resource group, filtered here: the Microsoft.Network/bastionHosts
    resource, and the public IP pip-<prefix>-<environment>-bastion. The IP is reported on its own, because an
    interrupted Bastion delete can leave it behind, still billing (Phase 13 live finding, 2026-10-20).
    Returns Name, Id, HostExists, ExpiresUtc, PublicIpName, PublicIpExists, and Leftover (the IP without
    its host).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config
    )

    $result = Invoke-DemoAz -SubscriptionId ([string]$Config['subscriptionId']) -ArgumentList @('resource', 'list', '--resource-group', (Get-DemoResourceGroupName -Config $Config), '--output', 'json') -AllowFailure
    if ($result.ExitCode -ne 0) {
        return $null
    }
    $resources = @()
    if (-not [string]::IsNullOrWhiteSpace([string]$result.StdOut)) {
        $resources = @([string]$result.StdOut | ConvertFrom-Json -Depth 20)
    }
    $publicIpName = 'pip-{0}-{1}-bastion' -f $Config['prefix'], $Config['environment']
    $bastion = $resources | Where-Object { [string](Get-DemoMemberValue -InputObject $_ -Name 'type') -eq 'Microsoft.Network/bastionHosts' } | Select-Object -First 1
    $publicIp = $resources | Where-Object { [string](Get-DemoMemberValue -InputObject $_ -Name 'type') -eq 'Microsoft.Network/publicIPAddresses' -and [string](Get-DemoMemberValue -InputObject $_ -Name 'name') -eq $publicIpName } | Select-Object -First 1
    $name = 'bas-{0}-{1}' -f $Config['prefix'], $Config['environment']
    $id = ''
    $expires = ''
    if ($null -ne $bastion) {
        $name = [string](Get-DemoMemberValue -InputObject $bastion -Name 'name')
        $id = [string](Get-DemoMemberValue -InputObject $bastion -Name 'id')
        $expires = [string](Get-DemoMemberValue -InputObject (Get-DemoMemberValue -InputObject $bastion -Name 'tags') -Name 'DbHubBastionExpiresUtc')
    }
    return [pscustomobject]@{
        Name           = $name
        Id             = $id
        HostExists     = ($null -ne $bastion)
        ExpiresUtc     = $expires
        PublicIpName   = $publicIpName
        PublicIpExists = ($null -ne $publicIp)
        Leftover       = ($null -eq $bastion -and $null -ne $publicIp)
    }
}

function Get-DemoBastionHourlyPrice {
    <#
    .SYNOPSIS
    The list prices per hour of Bastion Basic and of a Standard static public IP in the configured region,
    from the Azure Retail Prices API at run time (ADR 0016: no hard-coded prices). Internal.

    .DESCRIPTION
    The same meters as Get-DemoCostEstimate: 'Basic Gateway' (Azure Bastion, Basic) and 'Standard IPv4 Static
    Public IP' (Virtual Network, IP Addresses). Returns Bastion and PublicIp (USD per hour, $null when a
    price can't be read) and Currency. Never throws.
    https://learn.microsoft.com/rest/api/cost-management/retail-prices/azure-retail-prices
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config
    )

    $location = [string]$Config['location']
    $price = { param([string] $Filter, [string] $Meter)
        try {
            $item = @(Get-DemoRetailPrice -Filter $Filter -CurrencyCode 'USD') | Where-Object { $_.meterName -eq $Meter } | Select-Object -First 1
            if ($null -ne $item) { [double]$item.retailPrice } else { $null }
        }
        catch {
            Write-DemoLog -Level Warning -Message ('The Retail Prices API couldn''t be read: {0}' -f $_.Exception.Message)
            $null
        }
    }
    return [pscustomobject]@{
        Bastion  = & $price ("serviceName eq 'Azure Bastion' and armRegionName eq '{0}' and skuName eq 'Basic' and priceType eq 'Consumption'" -f $location) 'Basic Gateway'
        PublicIp = & $price ("serviceName eq 'Virtual Network' and armRegionName eq '{0}' and productName eq 'IP Addresses' and skuName eq 'Standard' and priceType eq 'Consumption'" -f $location) 'Standard IPv4 Static Public IP'
        Currency = 'USD'
    }
}

function Get-DemoMonthToDateCost {
    <#
    .SYNOPSIS
    The resource group's actual cost this month from the Cost Management Query API (Contributor can read
    it), or $null when it can't be read. Internal.

    .DESCRIPTION
    POST {scope}/providers/Microsoft.CostManagement/query with timeframe MonthToDate (the API version pinned in
    config/versions.json), through 'az rest --body @<file>'. -ResourceGroupName reads another group of the
    subscription (status.ps1 adds rg-<prefix>-golden). Source:
    https://learn.microsoft.com/rest/api/cost-management/query/usage (checked 2026-10-20).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [string] $ResourceGroupName = ''
    )
    $subscriptionId = [string]$Config['subscriptionId']
    $group = if ($ResourceGroupName) { $ResourceGroupName } else { Get-DemoResourceGroupName -Config $Config }
    $url = 'https://management.azure.com/subscriptions/{0}/resourceGroups/{1}/providers/Microsoft.CostManagement/query?api-version={2}' -f $subscriptionId, $group, (Get-DemoPinnedApiVersion -ResourceType 'Microsoft.CostManagement/query')
    $body = [ordered]@{
        type      = 'ActualCost'
        timeframe = 'MonthToDate'
        dataset   = [ordered]@{
            granularity = 'None'
            aggregation = [ordered]@{ totalCost = [ordered]@{ name = 'Cost'; function = 'Sum' } }
        }
    }
    $directory = Initialize-DemoPrivateDirectory -Prefix 'dbhub-cost'
    try {
        $path = Write-DemoPrivateFile -Directory $directory -Name 'query.json' -Content ($body | ConvertTo-Json -Depth 10)
        $response = Invoke-DemoAz -SubscriptionId $subscriptionId -ArgumentList @('rest', '--method', 'post', '--url', $url, '--body', "@$path") -AsJson -AllowFailure
    }
    finally {
        Remove-DemoPrivateDirectory -Path $directory -Confirm:$false | Out-Null
    }
    $properties = Get-DemoMemberValue -InputObject $response -Name 'properties'
    $columnValue = Get-DemoMemberValue -InputObject $properties -Name 'columns'
    $rowValue = Get-DemoMemberValue -InputObject $properties -Name 'rows'
    $columns = @($columnValue)
    $rows = @($rowValue)
    if ($null -eq $properties) {
        return $null
    }
    if ($rows.Count -eq 0) {
        return [pscustomobject]@{ Amount = 0.0; Currency = '' }
    }
    $names = @($columns | ForEach-Object { [string](Get-DemoMemberValue -InputObject $_ -Name 'name') })
    $row = @($rows[0])
    $costIndex = [array]::IndexOf($names, 'Cost')
    $currencyIndex = [array]::IndexOf($names, 'Currency')
    return [pscustomobject]@{
        Amount   = if ($costIndex -ge 0) { [double]$row[$costIndex] } else { [double]$row[0] }
        Currency = if ($currencyIndex -ge 0) { [string]$row[$currencyIndex] } else { '' }
    }
}

function Stop-DemoGuestVm {
    <#
    .SYNOPSIS
    Shuts the T2 guest down cleanly before the host deallocates (Invoke-DemoWorkloadControl.ps1 -Action
    StopGuest on archost01), as STOP.GUEST. -TimeoutSeconds bounds the wait (stop-demo.ps1, 2026-11-03): an incident in
    the guest can keep archost01's Run Commands waiting, and the host's deallocation shuts the guest down anyway, through
    its automatic stop action (ShutDown), so a time-out is a Warning. Internal.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [ValidateRange(0, 3600)]
        [int] $TimeoutSeconds = 0
    )

    if (-not $PSCmdlet.ShouldProcess('arcsql01', 'Shut the T2 guest down')) {
        return (New-DemoResult -CheckId 'STOP.GUEST' -Area 'infra' -Target 'T2' -Status 'Not selected' -Message 'What if: the guest wasn''t stopped.')
    }
    $data = Invoke-DemoWorkloadAction -Config $Config -VmName 'archost01' -Action 'StopGuest' -TimeoutSeconds $TimeoutSeconds
    $evidence = if ($data['evidence'] -is [System.Collections.IDictionary]) { $data['evidence'] } else { @{} }
    if ($evidence.Contains('timedOut') -and [bool]$evidence['timedOut']) {
        return (New-DemoResult -CheckId 'STOP.GUEST' -Area 'infra' -Target 'T2' -Status 'Warning' -Message ('The guest''s clean shutdown didn''t finish within {0} seconds (archost01 is busy, for example with an incident in the guest), so the stop went on: archost01 is deallocated anyway, and its automatic stop action (ShutDown) shuts the guest down.' -f $TimeoutSeconds) -Evidence $evidence -Remediation 'Nothing to do: the guest starts with the host next time.')
    }
    $status = [string]$data['status']
    if ($status -notin 'Pass', 'Fail', 'Warning', 'Manual action required', 'Not supported', 'Not selected') {
        $status = 'Warning'
    }
    $message = [string]$data['message']
    if (-not $message) {
        $message = 'The guest stop returned no message.'
    }
    $remediation = if ($status -in 'Fail', 'Warning') { 'The host''s automatic stop action (ShutDown) still stops the guest when the host deallocates.' } else { '' }
    return (New-DemoResult -CheckId 'STOP.GUEST' -Area 'infra' -Target 'T2' -Status $status -Message $message -Evidence $evidence -Remediation $remediation)
}

function Test-DemoT2NotSetUpText {
    <#
    .SYNOPSIS
    True when a T2 workload command failed only because the guest isn't set up yet: it gets its demo module
    (C:\ProgramData\DbHubDemo\module\DbHubDemo.Vm.psd1) and the workload runner after SQL Server setup, so before that the
    guest's Import-Module fails ("was not loaded because no valid module file was found"), or the runner isn't installed.
    A Not selected, never a Warning (Phase 28 live finding: stop-demo.ps1 before T2's setup). Pure. Internal.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [AllowEmptyString()]
        [AllowNull()]
        [string] $Text
    )

    return [bool]([string]$Text -match '(?i)not installed|no workload runner|isn''t set up yet|was not loaded because no valid module file was found')
}

function Get-DemoT2GuestHoldReason {
    <#
    .SYNOPSIS
    The golden reasons for which T2's relay leaves its guest alone (Get-DemoControlGoldenDecision in
    vm/bootstrap/Invoke-DemoWorkloadControl.ps1): a capture in progress on the host, a capture marker that can't be read,
    and a restored copy whose Arc identity wasn't reset. Each lasts until the capture ends or deploy.ps1 resets the copy,
    so nothing tries it again (review of PR 17, 2026-11-04). Pure. Internal.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param()

    return @('CaptureInProgress', 'CaptureMarkerUnreadable', 'CopyNotReset')
}

function Get-DemoT2GuestOffReason {
    <#
    .SYNOPSIS
    Why T2's guest runs no activity, from a relay result: the golden reason in its evidence when the relay holds the guest
    (Get-DemoT2GuestHoldReason), or PowerShell Direct's "is not in running state" when the guest isn't running. Empty
    otherwise. A profile Run Command's line keeps only the end of the relay's message, so the reason, not the text, tells
    a hold (review of PR 17, 2026-11-04). Pure. Internal.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowEmptyString()]
        [AllowNull()]
        [string] $Golden = '',

        [AllowEmptyString()]
        [AllowNull()]
        [string] $Message = '',

        [ValidatePattern('^[A-Za-z0-9-]{1,64}$')]
        [string] $VmName = 'archost01'
    )

    switch ([string]$Golden) {
        'CaptureInProgress' {
            return ('a golden capture is in progress on {0}: it turned T2''s activity off first, and the guest stays off and air-gapped until the capture returns it to service (GOLDEN.CAPTURE.SOURCE)' -f $VmName)
        }
        'CaptureMarkerUnreadable' {
            return ('{0} has a golden capture marker that can''t be read, so its guest is left as the capture left it (T2.GUEST.STATE says what to do)' -f $VmName)
        }
        'CopyNotReset' {
            return ('{0} runs a copy restored from a golden snapshot whose Arc identity wasn''t reset, so its guest isn''t started or used until ./scripts/deploy.ps1 resets it (T2.GUEST.STATE)' -f $VmName)
        }
    }
    if ([string]$Message -match '(?i)is not in running state') {
        return ('T2''s guest on {0} isn''t running, so no activity runs there' -f $VmName)
    }
    return ''
}

function Set-DemoTargetProfile {
    <#
    .SYNOPSIS
    Sets one target's activity profile ('profile set' through Invoke-DemoWorkloadCommand) and returns
    <CheckPrefix>.PROFILE_<target>. Internal.

    .DESCRIPTION
    deploy.ps1's Activity stage, start-demo.ps1, and stop-demo.ps1 use it. A profile other than off ends
    before the next auto-shutdown (--not-after). The T3, T4, and T5 profiles are files on T1, so setting them never
    wakes T3 or connects to T4 or T5. A target the caller can't reach (-SkipReason) is Not selected. A profile that can't be set is a
    Warning, not a Fail: the demo's resources are fine, the profile ends at the auto-shutdown anyway, and
    demo-control.yml or start-demo.ps1 -ActivityProfile sets it again; a T2 guest that isn't set up yet (no demo module or
    workload runner before SQL Server setup; Test-DemoT2NotSetUpText) is Not selected. -Attempts retries a target that
    isn't reachable yet, such as a T2 guest that's still
    booting. -SwitchTo names the profile with incidents that the run sets once its own Run Commands on the VM are done
    (2026-11-03, Invoke-DemoActivitySwitch): the message says so, and the evidence records it. Since 2026-11-04 the
    attempts share one readiness budget, the time the retries allowed before: (Attempts - 1) x RetrySeconds, 4 minutes
    for start-demo.ps1's T1 and T2 and none for one attempt. Each attempt asks the VM side to wait for its target
    (readySeconds) for what's left of it, and what the VM side waited counts against it, so a target that stays down
    costs the budget once, not once per attempt, and a target that answers stops the wait. A host whose bundle predates
    readySeconds fails at once, as before, and its retries wait RetrySeconds.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Callers confirm once for the whole start or stop; Invoke-DemoWorkloadCommand is called with -Confirm:$false.')]
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [Parameter(Mandatory)]
        [ValidateSet('T1', 'T2', 'T3', 'T4', 'T5')]
        [string] $Target,

        [Parameter(Mandatory)]
        [ValidatePattern('^(off|baseline|business-day|incident:[a-z0-9][a-z0-9-]{0,47})$')]
        [string] $ProfileName,

        [Parameter(Mandatory)]
        [ValidateSet('DEPLOY', 'START', 'STOP')]
        [string] $CheckPrefix,

        [AllowEmptyString()]
        [string] $SkipReason = '',

        [ValidatePattern('^[A-Za-z0-9._@/-]{1,64}$')]
        [string] $RequestedBy = 'DbHubDemo',

        [ValidateRange(1, 5)]
        [int] $Attempts = 1,

        [ValidateRange(0, 600)]
        [int] $RetrySeconds = 120,

        [AllowEmptyString()]
        [ValidatePattern('^((business-day|incident:[a-z0-9][a-z0-9-]{0,47}))?$')]
        [string] $SwitchTo = ''
    )

    $checkId = '{0}.PROFILE_{1}' -f $CheckPrefix, $Target
    $docUrl = 'https://learn.microsoft.com/azure/azure-sql/database/serverless-tier-overview#auto-pause'
    $switchNote = ''
    if ($SwitchTo) {
        $vmName = if ($Target -eq 'T2') { Get-DemoHostVmName -Config $Config } else { 'sqlvm01' }
        $switchNote = ' This run switches it to {0} once its own Run Commands on {1} are done, so no incident slows them.' -f $SwitchTo, $vmName
    }
    if ($SkipReason) {
        return (New-DemoResult -CheckId $checkId -Area 'workload' -Target $Target -Status 'Not selected' -Message ('{0}: the activity profile wasn''t set to {1}. {2}' -f $Target, $ProfileName, $SkipReason))
    }
    $arguments = @('profile', 'set', '--name', $ProfileName, '--requested-by', $RequestedBy)
    if ($ProfileName -ne 'off') {
        $arguments += @('--not-after', '{{NEXT_SHUTDOWN}}')
    }
    $run = $null
    $detail = ''
    $left = [System.Math]::Max(0, ($Attempts - 1) * $RetrySeconds)
    for ($attempt = 1; $attempt -le $Attempts; $attempt++) {
        try {
            $run = Invoke-DemoWorkloadCommand -Config $Config -Target $Target -ArgumentList $arguments -TimeoutSeconds 300 -ReadySeconds ([System.Math]::Min(1800, $left)) -Confirm:$false
            $detail = [string]$run.Result.message
        }
        catch {
            $run = $null
            $detail = $_.Exception.Message
        }
        if (($null -ne $run -and $run.Status -in 'Pass', 'Warning') -or $attempt -eq $Attempts) {
            break
        }
        $runEvidence = if ($null -ne $run) { Get-DemoMemberValue -InputObject $run.Result -Name 'evidence' } else { $null }
        # A T2 guest the golden capture holds stays off until the capture ends or deploy.ps1 resets the copy, so another
        # attempt would only be refused again (review of PR 17, 2026-11-04).
        if ($Target -eq 'T2' -and [string](Get-DemoMemberValue -InputObject $runEvidence -Name 'golden') -in @(Get-DemoT2GuestHoldReason)) {
            break
        }
        # What the VM side waited for the target counts against the budget; once it has waited all of it, the target
        # stayed down, and another attempt would only wait again.
        $waited = [int](Get-DemoMemberValue -InputObject $runEvidence -Name 'readySeconds')
        $left = [System.Math]::Max(0, $left - $waited)
        if ($waited -gt 0 -and $left -le 0) {
            break
        }
        $pause = [System.Math]::Min($RetrySeconds, $left)
        Write-DemoLog -Level Warning -Message ('{0}: the activity profile couldn''t be set yet ({1}); retrying in {2} seconds ({3} of {4}).' -f $Target, $detail, $pause, $attempt, $Attempts)
        Start-Sleep -Seconds $pause
        $left -= $pause
    }
    $evidence = [ordered]@{ profile = $ProfileName; requestedBy = $RequestedBy }
    if ($SwitchTo) {
        $evidence['switchTo'] = $SwitchTo
    }
    # A restart of T2's guest that cleared a broken PowerShell Direct channel (issue #65); DEPLOY.T2.GUESTRESTART reports it.
    $recovery = if ($null -ne $run) { Get-DemoMemberValue -InputObject (Get-DemoMemberValue -InputObject $run.Result -Name 'evidence') -Name 'guestRecovery' } else { $null }
    if ($null -ne $recovery) {
        $evidence['guestRecovery'] = $recovery
    }
    if ($null -ne $run -and $run.Status -in 'Pass', 'Warning') {
        $message = if ($ProfileName -eq 'off') {
            '{0}: the activity profile is off. Nothing sets it again at boot unless activityProfileOnBoot is true.' -f $Target
        }
        else {
            '{0}: the activity profile is {1} until two minutes before the next auto-shutdown.{2}' -f $Target, $ProfileName, $switchNote
        }
        if ($Target -eq 'T3' -and $ProfileName -ne 'off') {
            $message += ' While it runs, T3''s serverless database stays awake and bills compute (ADR 0016).'
        }
        if ($run.Status -eq 'Warning' -and $detail) {
            $message += ' Runner: ' + $detail
        }
        return (New-DemoResult -CheckId $checkId -Area 'workload' -Target $Target -Status $run.Status -Message $message -Evidence $evidence -DocUrl $docUrl)
    }
    if ($Target -eq 'T2' -and (Test-DemoT2NotSetUpText -Text $detail)) {
        return (New-DemoResult -CheckId $checkId -Area 'workload' -Target 'T2' -Status 'Not selected' -Message ('T2 isn''t set up yet: the guest gets its demo module and workload runner after SQL Server setup, so its activity profile wasn''t set to {0}{1}.' -f $ProfileName, $(if ($ProfileName -eq 'off') { ', and no activity runs there to turn off' } else { '' })) -Evidence $evidence)
    }
    $remediation = if ($ProfileName -eq 'off') {
        'The profile still ends at the auto-shutdown it was set for, and nothing sets it again at boot unless activityProfileOnBoot is true. To turn it off now, run stop-demo.ps1 again while the VM runs, or demo-control.yml with scenario off.'
    }
    else {
        'Set it again with demo-control.yml, or ./scripts/start-demo.ps1 -ActivityProfile {0}.' -f $ProfileName
    }
    return (New-DemoResult -CheckId $checkId -Area 'workload' -Target $Target -Status 'Warning' -Message ('{0}: the activity profile couldn''t be set to {1}: {2}' -f $Target, $ProfileName, $detail) -Remediation $remediation -Evidence $evidence)
}

function ConvertTo-DemoStopProfileResult {
    <#
    .SYNOPSIS
    stop-demo.ps1's STOP.PROFILE_<target> from one Send-DemoProfileRunCommand record (2026-11-03): Pass when the profile
    is off; Not selected when the target has no runner yet, or T2's guest isn't running (GuestOff); a Warning when it
    didn't finish within -WaitSeconds or failed, which says that the VM was deallocated anyway, which stops the activity,
    an incident in progress included. stop-demo.ps1 makes that Warning after the deallocation; -DeallocationFailed says
    that it failed too (STOP.VM_<vm>), so the activity goes on until the auto-shutdown. Pure. Internal.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [pscustomobject] $Record,

        [ValidateRange(1, 3600)]
        [int] $WaitSeconds = 180,

        [switch] $DeallocationFailed
    )

    $target = [string]$Record.Target
    $vm = [string]$Record.VmName
    $checkId = 'STOP.PROFILE_{0}' -f $target
    $docUrl = 'https://learn.microsoft.com/azure/virtual-machines/windows/run-command-managed'
    $evidence = [ordered]@{ profile = 'off'; requestedBy = 'stop-demo'; vm = $vm; outcome = [string]$Record.Outcome; seconds = $Record.Seconds; runCommand = 'DbHubDemo-Profile'; deallocated = (-not $DeallocationFailed) }
    $stored = 'The stored profile ends at the auto-shutdown it was set for; start-demo.ps1 sets its own, but a VM started before then without it resumes the stored one, unless the off still runs first.'
    $why = if ([string]$Record.Outcome -eq 'TimedOut') { 'turning the activity profile off didn''t finish within {0} seconds ({1} is busy, for example with an incident in progress)' -f $WaitSeconds, $vm } else { 'the activity profile couldn''t be set to off: {0}' -f [string]$Record.Detail }
    switch ([string]$Record.Outcome) {
        'Set' {
            return (New-DemoResult -CheckId $checkId -Area 'workload' -Target $target -Status 'Pass' -Message ('{0}: the activity profile is off. Nothing sets it again at boot unless activityProfileOnBoot is true.' -f $target) -Evidence $evidence -DocUrl $docUrl)
        }
        'NotSetUp' {
            $message = if ($target -eq 'T2') { 'T2 isn''t set up yet: the guest gets its demo module and workload runner after SQL Server setup, so no activity runs there to turn off.' } else { '{0}: T1 doesn''t drive {0} yet, so no activity runs there to turn off: {1}' -f $target, [string]$Record.Detail }
            return (New-DemoResult -CheckId $checkId -Area 'workload' -Target $target -Status 'Not selected' -Message $message -Evidence $evidence -DocUrl $docUrl)
        }
        'GuestOff' {
            # The guest's stored profile can't change while it's off; it ends at the auto-shutdown it was set for.
            return (New-DemoResult -CheckId $checkId -Area 'workload' -Target $target -Status 'Not selected' -Message ('{0}: nothing to turn off: {1}. The profile stored in the guest ends at the auto-shutdown it was set for, and start-demo.ps1 sets its own when the guest runs again.' -f $target, [string]$Record.Detail) -Evidence $evidence -DocUrl $docUrl)
        }
        default {
            if ($DeallocationFailed) {
                return (New-DemoResult -CheckId $checkId -Area 'workload' -Target $target -Status 'Warning' -Message ('{0}: {1}, and {2} wasn''t deallocated either (STOP.VM_{3}), so its activity goes on until the auto-shutdown it was set for.' -f $target, $why, $vm, $vm.ToUpperInvariant()) -Evidence $evidence -Remediation 'Run ./scripts/stop-demo.ps1 again; the VM''s nightly auto-shutdown stops it otherwise.' -DocUrl $docUrl)
            }
            return (New-DemoResult -CheckId $checkId -Area 'workload' -Target $target -Status 'Warning' -Message ('{0}: {1}, so {2} was deallocated anyway (STOP.VM_{3}), which stops the incident with it. {4}' -f $target, $why, $vm, $vm.ToUpperInvariant(), $stored) -Evidence $evidence -Remediation 'Nothing to do now. If the VM is started outside start-demo.ps1 before the auto-shutdown, turn the activity off with ./scripts/demo-control.ps1 -Target all -Scenario off.' -DocUrl $docUrl)
        }
    }
}

function Test-DemoStartCost {
    <#
    .SYNOPSIS
    The cost guardrail before start-demo.ps1 (plan section 9.4, ADR 0016): the live estimate against both
    ceilings, and this month's actual cost plus one session against monthlyCeilingUsd. Internal.

    .DESCRIPTION
    - PREFLIGHT.COST.SESSION and PREFLIGHT.COST.MONTHLY from Get-DemoCostEstimate (Azure Retail Prices API at
      run time, with the subscription's Defender for Cloud plans when they can be read): the same checks
      preflight runs before deploy.ps1, with the run's activity profile (-ActivityProfile, else the configuration's, else
      business-day, whose T3 incidents count; 2026-11-03). The monthly one is a hard ceiling (Fail). -BastionHours counts
      Bastion's hours in them: start-demo.ps1 -Interactive deploys it, and a default session has none (2026-11-19).
    - START.COST.T4RESTART: which worst case the monthly check counts for T4's 7-day automatic restart, about a day per
      restart where a safety stop (the nightly one, ADR 0024) is fully in place, otherwise the rest of the month, with a Warning that names
      what's missing (Get-DemoT4RestartCoverage; 2026-11-04, ADR 0016).
    - START.COST.ACTUAL: the resource group's month-to-date actual cost (Cost Management, which lags by up to
      a day) plus one estimated session. Fail when the month already reached monthlyCeilingUsd, Warning when
      this session would cross it, Warning when the cost can't be read or isn't in USD.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [Parameter(Mandatory)]
        [ValidateSet('public', 'private')]
        [string] $NetworkMode,

        [AllowNull()]
        [object] $T3UseFreeLimit,

        [AllowEmptyString()]
        [string] $ActivityProfile = '',

        [ValidateRange(-1, 24)]
        [double] $BastionHours = -1
    )

    $results = [System.Collections.Generic.List[object]]::new()
    $docUrl = 'https://learn.microsoft.com/rest/api/cost-management/query/usage'
    # The run's activity profile, so business-day's T3 incidents are counted (2026-11-03).
    $costParameters = @{ Config = $Config; NetworkMode = $NetworkMode; ActivityProfile = $ActivityProfile }
    if ($BastionHours -ge 0) {
        $costParameters['BastionHours'] = $BastionHours
    }
    if ($null -ne $T3UseFreeLimit) {
        $costParameters['T3UseFreeLimit'] = [bool]$T3UseFreeLimit
    }
    try {
        $costParameters['DefenderPlans'] = @(Get-DemoDefenderPlan -SubscriptionId ([string]$Config['subscriptionId']))
    }
    catch {
        Write-DemoLog -Level Warning -Message ('The Defender for Cloud plans couldn''t be read, so the estimate excludes them: {0}' -f $_.Exception.Message)
    }
    try {
        $costParameters['GoldenSnapshots'] = @(Get-DemoT2GoldenSnapshot -Config $Config)
    }
    catch {
        Write-DemoLog -Level Warning -Message ('The T2 golden snapshots couldn''t be listed, so the estimate leaves them out: {0}' -f $_.Exception.Message)
    }
    # T4's 7-day automatic restart: about a day per restart only where a safety stop is fully in place (2026-11-04, ADR 0024).
    $t4On = Test-DemoT4Enabled -Config $Config
    if ($t4On) {
        $costParameters['T4RestartCoverage'] = Get-DemoT4RestartCoverage -Config $Config
    }
    # T5's free tier (2026-11-18, ADR 0027), so a free-tier account isn't priced at list price.
    $costParameters['T5FreeTier'] = Get-DemoT5FreeTierStatus -Config $Config
    # T5's private endpoint and DNS zone (2026-11-21): priced only when the account has them, or when that can't be told.
    $costParameters['T5PrivateEndpoint'] = Get-DemoT5PrivateEndpointStatus -Config $Config -NetworkMode ([string]$NetworkMode)
    # T5's container lifecycle (2026-11-19): its throughput bills only while the demo runs, unless it stays between sessions.
    # Priced all month only because nothing automatic deletes it (the re-review of 0590bbe), it never makes the hard ceiling
    # a Fail by itself, so start-demo.ps1 starts with a Warning.
    $t5Cost = Get-DemoT5CostLifecycle -Config $Config -Detail
    $costParameters['T5ContainerLifecycle'] = $t5Cost.Lifecycle
    if ($t5Cost.ManualDeleteOnly) {
        $costParameters['T5ManualDeleteOnly'] = $true
    }
    $sessionCost = 0.0
    try {
        $estimate = Get-DemoCostEstimate @costParameters
        $sessionCost = [double]$estimate.SessionCost
        foreach ($item in @($estimate.Results | Where-Object { $_.checkId -in 'PREFLIGHT.COST.SESSION', 'PREFLIGHT.COST.MONTHLY' })) {
            $results.Add($item)
        }
    }
    catch {
        $results.Add((New-DemoResult -CheckId 'PREFLIGHT.COST.SESSION' -Area 'preflight' -Target 'subscription' -Status 'Warning' -Message ('The cost estimate couldn''t be computed: {0}' -f $_.Exception.Message) -Remediation 'Run ./scripts/estimate-cost.ps1 to see why; the ceilings weren''t checked.'))
    }
    $results.Add((New-DemoT4RestartCoverageResult -Config $Config -Coverage $(if ($t4On) { $costParameters['T4RestartCoverage'] } else { $null }) -CheckPrefix 'START'))

    $ceiling = [double]$Config['monthlyCeilingUsd']
    $actual = $null
    try {
        $actual = Get-DemoMonthToDateCost -Config $Config
    }
    catch {
        Write-DemoLog -Level Warning -Message ('Cost Management couldn''t be read: {0}' -f $_.Exception.Message)
    }
    if ($null -eq $actual) {
        $results.Add((New-DemoResult -CheckId 'START.COST.ACTUAL' -Area 'preflight' -Target 'subscription' -Status 'Warning' -Message 'This month''s actual cost couldn''t be read from Cost Management, so only the estimate was checked.' -DocUrl $docUrl))
        return $results.ToArray()
    }
    $evidence = [ordered]@{ monthToDate = $actual.Amount; currency = $actual.Currency; sessionEstimateUsd = $sessionCost; monthlyCeilingUsd = $ceiling }
    if ($actual.Currency -and $actual.Currency -ne 'USD') {
        $results.Add((New-DemoResult -CheckId 'START.COST.ACTUAL' -Area 'preflight' -Target 'subscription' -Status 'Warning' -Message ('This month''s actual cost is {0:N2} {1}; the ceiling is in USD, so they weren''t compared.' -f $actual.Amount, $actual.Currency) -Evidence $evidence -DocUrl $docUrl))
        return $results.ToArray()
    }
    if ($ceiling -gt 0 -and $actual.Amount -ge $ceiling) {
        $results.Add((New-DemoResult -CheckId 'START.COST.ACTUAL' -Area 'preflight' -Target 'subscription' -Status 'Fail' -Message ('This month''s actual cost, {0:N2} USD, already reached the monthly ceiling of {1:N2} USD.' -f $actual.Amount, $ceiling) -Evidence $evidence -Remediation 'Keep the demo stopped until next month, or raise monthlyCeilingUsd in the configuration (and the budget with it: deploy.ps1 -FromStage Infrastructure). start-demo.ps1 -SkipCostCheck starts anyway.' -DocUrl $docUrl))
    }
    elseif ($ceiling -gt 0 -and $actual.Amount + $sessionCost -gt $ceiling) {
        $results.Add((New-DemoResult -CheckId 'START.COST.ACTUAL' -Area 'preflight' -Target 'subscription' -Status 'Warning' -Message ('This month''s actual cost, {0:N2} USD, plus a session ({1:N2} USD) crosses the monthly ceiling of {2:N2} USD.' -f $actual.Amount, $sessionCost, $ceiling) -Evidence $evidence -Remediation 'Keep the session short, and stop the demo afterward (stop-demo.ps1).' -DocUrl $docUrl))
    }
    else {
        $results.Add((New-DemoResult -CheckId 'START.COST.ACTUAL' -Area 'preflight' -Target 'subscription' -Status 'Pass' -Message ('This month''s actual cost, {0:N2} USD, plus a session ({1:N2} USD) stays under the monthly ceiling of {2:N2} USD (Cost Management lags by up to a day).' -f $actual.Amount, $sessionCost, $ceiling) -Evidence $evidence -DocUrl $docUrl))
    }
    return $results.ToArray()
}
