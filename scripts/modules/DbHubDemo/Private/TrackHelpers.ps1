function ConvertTo-DemoPlainTree {
    <#
    .SYNOPSIS
    Copies JSON-shaped data (objects, dictionaries, and arrays) into ordered hashtables and arrays, so values
    that came back from a template output or another process can be changed and serialized again. Internal.
    #>
    [CmdletBinding()]
    [OutputType([object])]
    param(
        [AllowNull()]
        [object] $InputObject
    )

    if ($null -eq $InputObject) {
        return $null
    }
    if ($InputObject -is [string] -or $InputObject -is [ValueType]) {
        return $InputObject
    }
    if ($InputObject -is [System.Collections.IDictionary]) {
        $copy = [ordered]@{}
        foreach ($key in $InputObject.Keys) {
            $copy[[string]$key] = ConvertTo-DemoPlainTree -InputObject $InputObject[$key]
        }
        return $copy
    }
    if ($InputObject -is [System.Collections.IEnumerable]) {
        return , @(foreach ($item in $InputObject) { ConvertTo-DemoPlainTree -InputObject $item })
    }
    $copy = [ordered]@{}
    foreach ($property in $InputObject.PSObject.Properties) {
        $copy[$property.Name] = ConvertTo-DemoPlainTree -InputObject $property.Value
    }
    return $copy
}

function Invoke-DemoBootstrapLoaderRun {
    <#
    .SYNOPSIS
    Runs the bootstrap loader on one VM in a managed Run Command with the parameters
    infra/modules/bootstrap.bicep gives it, and reports INFRA.BOOTSTRAP.LOADER_<VM> (ADR 0018). Internal.

    .DESCRIPTION
    deploy.ps1's parallel tracks run each VM's loader themselves instead of deploying the template a second
    time: two tracks never deploy the template at once, T1's SQL IaaS extension isn't updated again (about 10
    minutes of Updating, Phase 13), and each VM's loader runs as soon as its own chunks have arrived. The
    settings are the template's loaderSettings output (nothing secret) with the workload runner's SHA-256 and
    chunk count filled in, and for the T2 host the run's install mode and whether the configuration names it
    (t2SqlInstallModeSource, 2026-11-09); the loader receives them Base64-encoded, as from the template. A new value starts a
    new bootstrap generation, which re-checks every step.

    Source: managed Run Command, https://learn.microsoft.com/azure/virtual-machines/windows/run-command-managed
    (checked 2026-10-22).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [Parameter(Mandatory)]
        [ValidateSet('sqlvm01', 'archost01')]
        [string] $VmName,

        [Parameter(Mandatory)]
        [ValidatePattern('^[0-9a-fA-F]{64}$')]
        [string] $BundleSha256,

        [Parameter(Mandatory)]
        [ValidateRange(1, 999)]
        [int] $ChunkCount,

        [Parameter(Mandatory)]
        [object] $Settings,

        [ValidatePattern('^$|^[0-9a-fA-F]{64}$')]
        [string] $RunnerSha256 = '',

        [ValidateRange(0, 999)]
        [int] $RunnerChunkCount = 0,

        [ValidateRange(60, 7200)]
        [int] $TimeoutSeconds = 1800,

        [ValidateRange(0, 7200)]
        [int] $StartTimeoutSeconds = 0
    )

    $role = if ($VmName -eq 'sqlvm01') { 'SqlVm' } else { 'ArcHost' }
    $target = Get-DemoVmTarget -VmName $VmName
    $checkId = 'INFRA.BOOTSTRAP.LOADER_{0}' -f $VmName.ToUpperInvariant()
    $docUrl = 'https://learn.microsoft.com/azure/virtual-machines/windows/run-command-managed'
    $tree = ConvertTo-DemoPlainTree -InputObject $Settings
    if ($tree -isnot [System.Collections.IDictionary] -or [string]$tree['role'] -ne $role) {
        return (New-DemoResult -CheckId $checkId -Area 'infra' -Target $target -Status 'Fail' -Message ('The loader settings for {0} are missing or name another role; nothing ran.' -f $VmName) -Remediation 'Run deploy.ps1 -FromStage Infrastructure: the template returns the settings as its loaderSettings output.' -DocUrl $docUrl)
    }
    if ($null -eq $tree['workload'] -or $tree['workload'] -isnot [System.Collections.IDictionary]) {
        $tree['workload'] = [ordered]@{}
    }
    $tree['workload']['runnerSha256'] = $RunnerSha256.ToLowerInvariant()
    $tree['workload']['runnerChunkCount'] = $RunnerChunkCount
    if ($role -eq 'ArcHost') {
        # The run's own install mode and where it comes from (2026-11-09); the template's last output may hold an earlier
        # run's mode. PaygWizard never reaches the host: it builds a guest that waits for a person at the setup wizard, which
        # is retired.
        $mode = (Get-DemoArcTarget -Config $Config).InstallMode
        $source = Get-DemoT2InstallModeSource -Config $Config
        if ($mode -eq 'PaygWizard') {
            $mode = 'JumpstartImage'
            $source = 'legacy'
        }
        $tree['t2SqlInstallMode'] = $mode
        $tree['t2SqlInstallModeSource'] = $source
    }
    $encoded = [System.Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes(($tree | ConvertTo-Json -Depth 20 -Compress)))
    $script = Get-Content -LiteralPath (Join-Path -Path $script:RepoRoot -ChildPath 'vm/bootstrap/Invoke-DemoBootstrapLoader.ps1') -Raw
    $parameters = [ordered]@{
        BundleSha256 = $BundleSha256.ToLowerInvariant()
        ChunkCount   = [string]$ChunkCount
        Role         = $role
        SettingsJson = $encoded
    }
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        $run = Invoke-DemoVmRunCommand -Config $Config -VmName $VmName -RunCommandName 'DbHubDemo-Bootstrap' -Script $script -Parameter $parameters -TimeoutSeconds $TimeoutSeconds -PollIntervalSeconds 10 -StartTimeoutSeconds $StartTimeoutSeconds -FreshAction -Confirm:$false
    }
    catch {
        return (New-DemoResult -CheckId $checkId -Area 'infra' -Target $target -Status 'Fail' -Message ('The bootstrap loader on {0} could not run: {1}' -f $VmName, (Protect-DemoText -Text $_.Exception.Message)) -Remediation 'Run deploy.ps1 -Resume; a conflict with an extension that a policy installs clears within minutes.' -DocUrl $docUrl)
    }
    $evidence = [ordered]@{ vmName = $VmName; bundle = $BundleSha256.Substring(0, 12).ToLowerInvariant(); runner = $(if ($RunnerSha256) { $RunnerSha256.Substring(0, 12).ToLowerInvariant() } else { '' }); seconds = [int]$watch.Elapsed.TotalSeconds; notStarted = [bool](Get-DemoMemberValue -InputObject $run -Name 'NotStarted') }
    if ($null -ne $run -and $run.Succeeded) {
        # The loader stopped an earlier bundle's bootstrap run that was still going, so this bundle's started at once (its
        # line in the output; 2026-11-06).
        $tookOver = @(([string]$run.Output) -split '\r?\n' | Where-Object { $_ -match '^DbHubDemo loader took over: (.+)$' } | ForEach-Object { $Matches[1].Trim() } | Select-Object -Last 1)
        $takeoverText = ''
        if ($tookOver.Count -gt 0) {
            $evidence['tookOver'] = $tookOver[0]
            $takeoverText = ' It {0}' -f $tookOver[0]
        }
        return (New-DemoResult -CheckId $checkId -Area 'infra' -Target $target -Status 'Pass' -Message ('The bootstrap loader on {0} finished in {1} seconds: the bundle is verified and installed, and a new bootstrap generation is running.{2}' -f $VmName, $evidence['seconds'], $takeoverText) -Evidence $evidence -DocUrl $docUrl)
    }
    if ($evidence['notStarted']) {
        return (New-DemoResult -CheckId $checkId -Area 'infra' -Target $target -Status 'Fail' -Message ('The bootstrap loader on {0} didn''t start within {1} minutes: the VM agent is still busy with Azure-side extension work.' -f $VmName, [int]($StartTimeoutSeconds / 60)) -Evidence $evidence -Remediation 'deploy.ps1''s watchdog restarts the VM once and runs the loader again; if it stays stuck, run ./scripts/deploy.ps1 again later.' -DocUrl $docUrl)
    }
    $detail = if ($null -eq $run) { 'no result' } elseif ($run.Error) { [string]$run.Error } else { [string]$run.Output }
    if ($detail.Length -gt 1000) {
        $detail = $detail.Substring($detail.Length - 1000)
    }
    $evidence['error'] = $detail
    return (New-DemoResult -CheckId $checkId -Area 'infra' -Target $target -Status 'Fail' -Message ('The bootstrap loader on {0} failed: {1}' -f $VmName, $detail) -Evidence $evidence -Remediation 'Read C:\ProgramData\DbHubDemo\logs\loader.log on the VM, fix the cause, then run ./scripts/deploy.ps1 again: it runs the loader again, and when the loader found the bundle''s chunks missing or damaged, it sends the bundle again first (ADR 0003).' -DocUrl $docUrl)
}

function Get-DemoStateLockName {
    # A named mutex per subscription and resource group, so the track processes on this machine record the
    # deployment state one at a time. Internal.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config
    )

    $text = '{0}/{1}' -f ([string]$Config['subscriptionId']).ToLowerInvariant(), (Get-DemoResourceGroupName -Config $Config).ToLowerInvariant()
    $hash = [System.Security.Cryptography.SHA256]::HashData([System.Text.Encoding]::UTF8.GetBytes($text))
    return ('Local\DbHubDemoState-{0}' -f ([System.Convert]::ToHexString($hash).Substring(0, 16)))
}

function Set-DemoDeploymentStateLocked {
    <#
    .SYNOPSIS
    Set-DemoDeploymentState under a lock that the parallel tracks on this machine share. With -AddVm, it
    adds the VM to BundleSentTo or RunnerSentTo for that SHA-256 inside the lock (a list another track may be
    extending at the same moment); with -RemoveBundleVm, it takes the VM out of BundleSentTo, which a loader that found
    the VM's chunks unusable needs (2026-11-06), and with -RemoveRunnerVm out of RunnerSentTo, which a rebuilt T2 host needs
    (Reset-DemoT2HostRecord, 2026-11-17). Internal.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [System.Collections.IDictionary] $Value = @{},

        [ValidateSet('', 'Bundle', 'Runner')]
        [string] $AddKind = '',

        [string] $AddVm = '',

        [string] $Sha256 = '',

        [int] $ChunkCount = 0,

        [string] $RemoveBundleVm = '',

        [string] $RemoveRunnerVm = ''
    )

    if (-not $PSCmdlet.ShouldProcess((Get-DemoResourceGroupName -Config $Config), 'Record the deployment state under the tracks'' lock')) {
        return
    }
    $mutex = [System.Threading.Mutex]::new($false, (Get-DemoStateLockName -Config $Config))
    $owned = $false
    try {
        try {
            $owned = $mutex.WaitOne([TimeSpan]::FromMinutes(5))
        }
        catch [System.Threading.AbandonedMutexException] {
            $owned = $true
        }
        if (-not $owned) {
            throw 'Another deploy.ps1 track held the deployment state lock for 5 minutes.'
        }
        $values = @{}
        foreach ($key in $Value.Keys) {
            $values[$key] = $Value[$key]
        }
        if ($AddKind) {
            $state = Get-DemoDeploymentState -Config $Config
            $currentSha = if ($AddKind -eq 'Bundle') { $state.BundleSha256 } else { $state.RunnerSha256 }
            $list = if ($AddKind -eq 'Bundle') { @($state.BundleSentTo) } else { @($state.RunnerSentTo) }
            if ($currentSha -ne $Sha256.ToLowerInvariant()) {
                $list = @()
            }
            $list = @(@($list) + $AddVm | Where-Object { $_ } | Select-Object -Unique)
            $values[('{0}Sha256' -f $AddKind)] = $Sha256.ToLowerInvariant()
            $values[('{0}ChunkCount' -f $AddKind)] = $ChunkCount
            $values[('{0}SentTo' -f $AddKind)] = $list
        }
        if ($RemoveBundleVm) {
            $state = Get-DemoDeploymentState -Config $Config
            $values['BundleSentTo'] = @(@($state.BundleSentTo) | Where-Object { $_ -and $_ -ne $RemoveBundleVm })
        }
        if ($RemoveRunnerVm) {
            $state = Get-DemoDeploymentState -Config $Config
            $values['RunnerSentTo'] = @(@($state.RunnerSentTo) | Where-Object { $_ -and $_ -ne $RemoveRunnerVm })
        }
        if ($values.Count -gt 0) {
            Set-DemoDeploymentState -Config $Config -Value $values -Confirm:$false
        }
    }
    finally {
        if ($owned) {
            $mutex.ReleaseMutex()
        }
        $mutex.Dispose()
    }
}

function Sync-DemoTrackRecord {
    <#
    .SYNOPSIS
    The end of a run (2026-11-17): a track this run finished whose Track* record in the resource group's state is behind
    gets it written again, so DONE judges by what the run did. Returns the state, with the records it wrote. Internal.

    .DESCRIPTION
    A track's own record of a step can be lost (two tag merges at once, the race Set-DemoDeploymentState's lock closes)
    or fail (the track then logs that its state wasn't recorded). The ending reads the Track* records, so it said NOT DONE
    for a track that had finished, and the next run started over, because the stage it recorded says Validation (live,
    2026-11-17). A track counts as finished in this run only when its DEPLOY.TRACK result is Pass and its finished steps
    include its last step (Get-DemoTrackStep): only then, and only when its record reads another step, is the record
    written, all of them in one write through Set-DemoDeploymentState, which holds the tracks' lock. A track that didn't
    finish is never recorded as finished, and nothing is written when every record is right. A write that fails is
    logged, and the state comes back as it was read.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([object])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [AllowNull()]
        [object] $State,

        [AllowEmptyCollection()]
        [object[]] $Result = @()
    )

    if ($null -eq $State) {
        return $State
    }
    $behind = [ordered]@{}
    $described = [System.Collections.Generic.List[string]]::new()
    foreach ($track in 'T1', 'T2', 'T4', 'Fabric') {
        $summary = @($Result | Where-Object { $null -ne $_ -and [string]$_.checkId -eq ('DEPLOY.TRACK.{0}' -f $track.ToUpperInvariant()) }) | Select-Object -Last 1
        if ($null -eq $summary -or [string]$summary.status -ne 'Pass') {
            continue
        }
        $last = @((Get-DemoTrackStep -Track $track).Keys)[-1]
        # Get-DemoMemberValue returns an array whole: assigned first, then each step is its own item.
        $stepValue = Get-DemoMemberValue -InputObject (Get-DemoMemberValue -InputObject $summary -Name 'evidence') -Name 'steps'
        $steps = @($stepValue | ForEach-Object { [string]$_ })
        $key = 'Track{0}' -f $track
        $recorded = [string](Get-DemoMemberValue -InputObject $State -Name $key)
        if ($steps -contains $last -and $recorded -ne $last) {
            $behind[$key] = $last
            $described.Add(('track {0} at {1} (the state had {2})' -f $track, $last, $(if ($recorded) { $recorded } else { 'no step' })))
        }
    }
    if ($behind.Count -eq 0) {
        return $State
    }
    $text = $described -join ', '
    if (-not $PSCmdlet.ShouldProcess((Get-DemoResourceGroupName -Config $Config), ('Record again what this run finished: {0}' -f $text))) {
        return $State
    }
    try {
        Set-DemoDeploymentState -Config $Config -Value $behind -Confirm:$false
    }
    catch {
        Write-DemoLog -Level Warning -Message ('This run finished {0}, but recording it again failed: {1}' -f $text, (Protect-DemoText -Text $_.Exception.Message))
        return $State
    }
    Write-DemoLog -Message ('Recorded again what this run finished, which the resource group''s state had behind: {0}.' -f $text)
    foreach ($key in $behind.Keys) {
        if ($State -is [System.Collections.IDictionary]) {
            $State[$key] = $behind[$key]
        }
        else {
            $State | Add-Member -NotePropertyName $key -NotePropertyValue $behind[$key] -Force
        }
    }
    return $State
}

function Get-DemoTrackStep {
    # The steps of deploy.ps1's parallel tracks, in order, and the sequential stage each belongs to, which maps
    # -FromStage and -StopAfter onto the tracks (ADR 0018). T1's T3Setup belongs to stage T3 but runs first:
    # T3's telemetry starts about 10 minutes after its setup (live, 2026-10-22). T4 (Phase 24, ADR 0019) has a
    # track for the server's checks and its Azure Monitor metrics; its setup is T1's T4 step, because T1's
    # runner does it through action Run Command, one at a time on sqlvm01. T5 (2026-11-18, ADR 0027) is one of T1's steps:
    # T5 (the account's checks and the runner's warmup through T1, in stage T4, which -FromStage T4 runs); its Azure
    # Monitor metrics (METRICS.T5) are read in the run's validation, once T1's activity has given it requests. Internal.
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('T1', 'T2', 'T4', 'Fabric')]
        [string] $Track
    )

    switch ($Track) {
        'T1' { return [ordered]@{ T3Setup = 'T3'; Artifacts = 'Artifacts'; Bootstraps = 'Bootstraps'; T3 = 'T3'; T4 = 'T4'; T5 = 'T4'; Activity = 'Activity'; Monitoring = 'Monitoring'; Telemetry = 'Validation' } }
        'T2' { return [ordered]@{ Restore = 'Artifacts'; Artifacts = 'Artifacts'; Bootstraps = 'Bootstraps'; T2 = 'T2'; Telemetry = 'Validation' } }
        'T4' { return [ordered]@{ Server = 'T4'; Replica = 'T4'; Telemetry = 'Validation' } }
        default { return [ordered]@{ Fabric = 'Fabric' } }
    }
}

function Write-DemoTrackHandoff {
    <#
    .SYNOPSIS
    Writes one value for deploy.ps1's track processes into the run's private handoff directory
    (Initialize-DemoPrivateDirectory) as PSSerializer XML, under a temporary name first and then renamed, so
    a reader never sees half a file (ADR 0018). Internal.

    .DESCRIPTION
    'artifacts' comes from the build process: Bundle, Runner, and Error. 'infrastructure' comes from
    deploy.ps1 once the template finished: Succeeded, LoaderSettings, T3UseFreeLimit, and Message. 'cancel' comes from
    deploy.ps1 when it stops the tracks (Ctrl+C, or their time limit): Reason and Utc; the track processes' finally
    blocks then skip their slow Azure cleanups (Test-DemoRunCancelled; Phase 28 live finding). 'activity-sqlvm01' and
    'activity-archost01' come from a track that may have left that VM on the interim baseline: VmName and Utc; deploy.ps1
    switches the VM's targets to the run's activity profile at its end, or when it's stopped (Register-DemoActivitySwitch,
    2026-11-03). Nothing in any of them is secret.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [string] $Path,

        [Parameter(Mandatory)]
        [ValidateSet('artifacts', 'infrastructure', 'cancel', 'activity-sqlvm01', 'activity-archost01')]
        [string] $Name,

        [Parameter(Mandatory)]
        [object] $Value
    )

    if (-not $PSCmdlet.ShouldProcess($Path, ('Hand {0} to the track processes' -f $Name))) {
        return
    }
    $xml = [System.Management.Automation.PSSerializer]::Serialize($Value, 20)
    $temporary = Write-DemoPrivateFile -Directory $Path -Name ('{0}.tmp' -f $Name) -Content $xml
    Move-Item -LiteralPath $temporary -Destination (Join-Path -Path $Path -ChildPath ('{0}.xml' -f $Name)) -Force
}

function Read-DemoTrackHandoff {
    <#
    .SYNOPSIS
    Reads a value that Write-DemoTrackHandoff wrote, waiting up to -TimeoutSeconds for it; $null when it isn't
    there in time. Internal.
    #>
    [CmdletBinding()]
    [OutputType([object])]
    param(
        [Parameter(Mandatory)]
        [string] $Path,

        [Parameter(Mandatory)]
        [ValidateSet('artifacts', 'infrastructure')]
        [string] $Name,

        [ValidateRange(0, 86400)]
        [int] $TimeoutSeconds = 0,

        [ValidateRange(1, 60)]
        [int] $PollSeconds = 2
    )

    $file = Join-Path -Path $Path -ChildPath ('{0}.xml' -f $Name)
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    while ($true) {
        if (Test-Path -LiteralPath $file -PathType Leaf) {
            return [System.Management.Automation.PSSerializer]::Deserialize([System.IO.File]::ReadAllText($file))
        }
        if ([DateTime]::UtcNow -ge $deadline) {
            return $null
        }
        Start-Sleep -Seconds $PollSeconds
    }
}

function Wait-DemoTrackEarlyStart {
    <#
    .SYNOPSIS
    In a track process that deploy.ps1 started before the template, waits until -Probe returns true or the
    parent's infrastructure handoff appears, whichever comes first. Returns Ready, Handoff, or TimedOut
    (ADR 0018). Internal.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string] $HandoffPath,

        [Parameter(Mandatory)]
        [scriptblock] $Probe,

        [ValidateRange(1, 600)]
        [int] $TimeoutMinutes = 120,

        [ValidateRange(1, 300)]
        [int] $ProbeSeconds = 15
    )

    $file = Join-Path -Path $HandoffPath -ChildPath 'infrastructure.xml'
    $deadline = [DateTime]::UtcNow.AddMinutes($TimeoutMinutes)
    $nextProbe = [DateTime]::MinValue
    while ([DateTime]::UtcNow -lt $deadline) {
        if (Test-Path -LiteralPath $file -PathType Leaf) {
            return 'Handoff'
        }
        if ([DateTime]::UtcNow -ge $nextProbe) {
            $nextProbe = [DateTime]::UtcNow.AddSeconds($ProbeSeconds)
            if ([bool](& $Probe)) {
                return 'Ready'
            }
        }
        Start-Sleep -Seconds 2
    }
    return 'TimedOut'
}

function Test-DemoTrackDeploymentDone {
    <#
    .SYNOPSIS
    True when the resource group's nested deployment -Name (a VM's module, for example archost01) succeeded at
    or after -NotBeforeUtc, so the template has deployed that VM in this run, even while its other modules
    still deploy. A read ('az deployment group show'). Internal.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [Parameter(Mandatory)]
        [ValidatePattern('^[A-Za-z0-9-]{1,64}$')]
        [string] $Name,

        [System.Nullable[datetime]] $NotBeforeUtc = $null
    )

    $read = Invoke-DemoAz -SubscriptionId ([string]$Config['subscriptionId']) -ArgumentList @('deployment', 'group', 'show', '--resource-group', (Get-DemoResourceGroupName -Config $Config), '--name', $Name, '--query', '{state: properties.provisioningState, timestamp: properties.timestamp}') -AsJson -AllowFailure
    if ([string](Get-DemoMemberValue -InputObject $read -Name 'state') -ne 'Succeeded') {
        return $false
    }
    if ($null -eq $NotBeforeUtc) {
        return $true
    }
    $stamp = ConvertTo-DemoRunCommandUtc -Value (Get-DemoMemberValue -InputObject $read -Name 'timestamp')
    return ($null -ne $stamp -and $stamp -ge $NotBeforeUtc)
}

function Resolve-DemoTrackPlan {
    <#
    .SYNOPSIS
    What a parallel deploy.ps1 run does: the parent's Preflight and Infrastructure stages, each track's steps,
    and the validation, from -FromStage, -StopAfter, and -Resume (ADR 0018). Internal.

    .DESCRIPTION
    A step runs when its sequential stage lies between -FromStage and -StopAfter, so those switches mean what
    they meant before. -Resume continues each track after the last step it recorded (DbHubTrackT1,
    DbHubTrackT2, DbHubTrackT4, DbHubTrackFabric); a group that only has the sequential DbHubDeployStage
    resumes after it. -SkipT4 (T4 off in the configuration) leaves the T4 track empty. A run that starts over clears every
    track's record, and any other run lowers the records of the tracks it runs, before any of them writes
    (Get-DemoTrackRecordReset), so a resume never trusts a record older than a step that has failed since (Phase 28 live
    finding, 2026-10-30).

    PastArtifacts names the VM tracks (T1, T2) that a resume continues after their Artifacts step, so their VM's bootstrap
    bundle and workload runner aren't sent again. A track in -Resend goes back to its Artifacts step instead, and runs its
    Bootstraps step and the steps after it again, because what the resource group's state records for its VM isn't what
    this checkout builds (Resolve-DemoArtifactResend; live finding, 2026-11-06); Resend names the tracks it moved back.
    -ReopenFabric runs a resumed Fabric track's step again although DbHubTrackFabric records it as finished, because the
    workspace, the lakehouse, or an item isn't there (Get-DemoFabricTrackRecheck; live finding, 2026-11-13).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [string] $FromStage = '',

        [string] $StopAfter = '',

        [switch] $Resume,

        [AllowNull()]
        [object] $State,

        [switch] $SkipFabric,

        [switch] $SkipT4,

        [AllowEmptyCollection()]
        [string[]] $Resend = @(),

        [switch] $ReopenFabric
    )

    $stages = @(Get-DemoDeploymentStageName)
    $from = if ($FromStage) { [array]::IndexOf($stages, $FromStage) } else { 0 }
    $resumeTracks = $false
    if (-not $FromStage -and $Resume -and $null -ne $State) {
        $recorded = [string](Get-DemoMemberValue -InputObject $State -Name 'Stage')
        if ($recorded -and $recorded -in $stages) {
            $from = [System.Math]::Min([array]::IndexOf($stages, $recorded) + 1, [array]::IndexOf($stages, 'Validation'))
        }
        # Past the infrastructure, each track picks up after its own last step.
        if ($from -ge [array]::IndexOf($stages, 'Artifacts')) {
            $resumeTracks = $true
        }
    }
    $stop = if ($StopAfter) { [array]::IndexOf($stages, $StopAfter) } else { $stages.Count - 1 }
    $inRange = { param([string] $Stage) $i = [array]::IndexOf($stages, $Stage); $i -ge $from -and $i -le $stop }
    $tracks = [ordered]@{}
    $pastArtifacts = [System.Collections.Generic.List[string]]::new()
    $resent = [System.Collections.Generic.List[string]]::new()
    foreach ($track in 'T1', 'T2', 'T4', 'Fabric') {
        if (($track -eq 'Fabric' -and $SkipFabric) -or ($track -eq 'T4' -and $SkipT4)) {
            $tracks[$track] = @()
            continue
        }
        $map = Get-DemoTrackStep -Track $track
        $names = @($map.Keys)
        $first = 0
        if ($resumeTracks) {
            $last = [string](Get-DemoMemberValue -InputObject $State -Name ('Track{0}' -f $track))
            if ($last -and $last -in $names) {
                $first = [array]::IndexOf($names, $last) + 1
            }
            # T4's read replica (2026-11-13, ADR 0025): an environment that an earlier version deployed recorded T4's track
            # past where the Replica step sits now, so that step runs on its resume until the replica is set up, and the
            # status page shows it instead of "Finished in an earlier run".
            $replicaAt = [array]::IndexOf($names, 'Replica')
            if ($track -eq 'T4' -and $replicaAt -ge 0 -and $first -gt $replicaAt -and -not (Test-DemoT4ReplicaSetUp -State $State)) {
                $first = $replicaAt
            }
            if ($track -eq 'Fabric' -and $ReopenFabric) {
                $first = 0
            }
            $artifactsAt = [array]::IndexOf($names, 'Artifacts')
            if ($artifactsAt -ge 0 -and $first -gt $artifactsAt -and $stop -ge [array]::IndexOf($stages, 'Artifacts')) {
                $pastArtifacts.Add($track)
                if ($track -in $Resend) {
                    $first = $artifactsAt
                    $resent.Add($track)
                }
            }
        }
        $tracks[$track] = @(for ($i = $first; $i -lt $names.Count; $i++) {
                $stage = $map[$names[$i]]
                # A resumed track's own record wins over the group's stage, except for the range -StopAfter ends.
                if (($resumeTracks -or (& $inRange $stage)) -and [array]::IndexOf($stages, $stage) -le $stop) {
                    $names[$i]
                }
            })
    }
    return [pscustomobject]@{
        Preflight      = (& $inRange 'Preflight')
        Infrastructure = (& $inRange 'Infrastructure')
        Tracks         = $tracks
        Validation     = (& $inRange 'Validation')
        PastArtifacts  = $pastArtifacts.ToArray()
        Resend         = $resent.ToArray()
    }
}

function Get-DemoTrackRecordReset {
    <#
    .SYNOPSIS
    The track records (DbHubTrackT1, DbHubTrackT2, DbHubTrackT4, DbHubTrackFabric) a run sets before any track writes, so a
    later -Resume trusts only what this run, or the run it continues, recorded (Phase 28 live finding, 2026-10-30). Pure.
    Internal.

    .DESCRIPTION
    A track's record is its last finished step, written only when a step succeeds, so a run that runs a track again from
    the start, whose step then fails, left the record of an earlier run: live, a fresh run's Fabric step failed while
    DbHubTrackFabric still said Fabric from the run before, and the next plain deploy.ps1 resumed past it and ended DONE
    without running it again. For each track -Plan runs, its record is lowered to the step before the track's first
    step in this run: cleared when the track runs from its first step, and never raised, so a resumed track (whose first
    step follows its record) keeps it, and -FromStage keeps an older record. A resumed track that goes back to its
    Artifacts step because its VM's artifacts changed (Resolve-DemoArtifactResend) is lowered too, so a run stopped before
    that step finishes sends them again. With -FreshStart (a run from preflight that
    doesn't resume), every track's record is cleared, run or not (-StopAfter, -SkipFabric): a later resume then trusts
    only what was recorded since. Otherwise a track the plan doesn't run keeps its record. Returns the
    Set-DemoDeploymentState values to write; empty when nothing changes.
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Hashtable])]
    param(
        [Parameter(Mandatory)]
        [object] $Plan,

        [AllowNull()]
        [object] $State,

        [switch] $FreshStart
    )

    $reset = @{}
    foreach ($track in 'T1', 'T2', 'T4', 'Fabric') {
        $key = 'Track{0}' -f $track
        $recorded = [string](Get-DemoMemberValue -InputObject $State -Name $key)
        if (-not $recorded) {
            continue
        }
        if ($FreshStart) {
            $reset[$key] = ''
            continue
        }
        $planned = @($Plan.Tracks[$track])
        if ($planned.Count -eq 0) {
            continue
        }
        $names = @((Get-DemoTrackStep -Track $track).Keys)
        $firstIndex = [array]::IndexOf($names, [string]$planned[0])
        if ($firstIndex -ge 0 -and [array]::IndexOf($names, $recorded) -ge $firstIndex) {
            $reset[$key] = if ($firstIndex -gt 0) { $names[$firstIndex - 1] } else { '' }
        }
    }
    return $reset
}

function Get-DemoArtifactChange {
    <#
    .SYNOPSIS
    The VM tracks whose VM doesn't have the bootstrap bundle or the workload runner that this checkout builds, by the
    resource group's state: sqlvm01 (T1) or archost01 (T2) has an artifact only when BundleSha256 or RunnerSha256 is its
    SHA-256 and BundleSentTo or RunnerSentTo lists the VM. Returns, per such track, Track, VmName, Kinds (Bundle, Runner),
    Note (the status page's line for its Artifacts step), Message (the console's), and Evidence. Pure. Internal.

    .DESCRIPTION
    -Runner is $null when the runner isn't compared: -SkipRunner, or a deployment whose state records no runner. Each
    artifact's text says what the VM has: another SHA-256 (it changed since the last run), or nothing on record.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()]
        [object] $State,

        [Parameter(Mandatory)]
        [object] $Bundle,

        [AllowNull()]
        [object] $Runner,

        [ValidateSet('T1', 'T2')]
        [string[]] $Track = @('T1', 'T2')
    )

    $short = { param([string] $Sha) if ($Sha.Length -gt 12) { $Sha.Substring(0, 12) } else { $Sha } }
    foreach ($name in $Track) {
        $vm = if ($name -eq 'T1') { 'sqlvm01' } else { 'archost01' }
        $kinds = [System.Collections.Generic.List[string]]::new()
        $parts = [System.Collections.Generic.List[string]]::new()
        $evidence = [ordered]@{ track = $name; vmName = $vm }
        foreach ($kind in 'Bundle', 'Runner') {
            $artifact = if ($kind -eq 'Bundle') { $Bundle } else { $Runner }
            if ($null -eq $artifact) {
                continue
            }
            $built = ([string](Get-DemoMemberValue -InputObject $artifact -Name 'Sha256')).ToLowerInvariant()
            $recorded = ([string](Get-DemoMemberValue -InputObject $State -Name ('{0}Sha256' -f $kind))).ToLowerInvariant()
            $sentTo = Get-DemoMemberValue -InputObject $State -Name ('{0}SentTo' -f $kind)
            $onVm = [bool]$recorded -and $vm -in @($sentTo)
            if ($onVm -and $recorded -eq $built) {
                continue
            }
            $label = if ($kind -eq 'Bundle') { 'bootstrap bundle' } else { 'workload runner' }
            $parts.Add($(if ($onVm) { 'the {0} changed since the last run ({1} has {2}; this checkout builds {3})' -f $label, $vm, (& $short $recorded), (& $short $built) } else { 'the {0} this checkout builds ({1}) isn''t recorded as sent to {2}' -f $label, (& $short $built), $vm }))
            $kinds.Add($kind)
            $evidence[$kind.ToLowerInvariant()] = [ordered]@{ built = (& $short $built); recorded = (& $short $recorded); onVm = $onVm }
        }
        if ($kinds.Count -eq 0) {
            continue
        }
        $what = $parts -join ', and '
        $sent = if ($kinds.Count -gt 1) { 'they''re' } else { 'it''s' }
        $them = if ($kinds.Count -gt 1) { 'them' } else { 'it' }
        [pscustomobject]@{
            Track    = $name
            VmName   = $vm
            Kinds    = $kinds.ToArray()
            Note     = '{0}{1}, so {2} sent again, and the loader runs again.' -f $what.Substring(0, 1).ToUpperInvariant(), $what.Substring(1), $sent
            Message  = '{0}: {1}, so this run sends {2} to {3} again and runs {0}''s Artifacts and Bootstraps steps again, with the steps after them.' -f $name, $what, $them, $vm
            Evidence = $evidence
        }
    }
}

function Resolve-DemoArtifactResend {
    <#
    .SYNOPSIS
    The VM tracks a resumed deploy.ps1 run sends their artifacts again (Resolve-DemoTrackPlan -Resend): those the run would
    continue past their Artifacts step (the plan's PastArtifacts) whose VM, by the resource group's state, doesn't have the
    bootstrap bundle or the workload runner that this checkout builds (Get-DemoArtifactChange). Returns Tracks, Notes (the
    status page's line for each track's Artifacts step), and Results. Internal.

    .DESCRIPTION
    Live finding (2026-11-06): a fix to the T2 host's bootstrap was pulled while archost01 built its guest, and the plain
    ./scripts/deploy.ps1 that NOT DONE named resumed T2 after its Bootstraps step, so the host kept running the bundle it
    had; only -FromStage Artifacts sent the new one. Now the bundle is built as the Artifacts step builds it
    (New-DemoBootstrapBundle: the same content gives the same SHA-256), and the runner too, unless -SkipRunner or the state
    records no runner (Publish-DemoWorkloadRunner, which reuses a zip built from the same inputs). A track whose VM lacks
    either gets DEPLOY.ARTIFACTS.CHANGED_<VM> (Pass) and a console line that says why it's sent again. Nothing changed, or
    no track past its Artifacts step: no track, and the resume runs as recorded. A build that fails is a Warning
    (DEPLOY.ARTIFACTS.CHANGED), and what it couldn't build isn't compared.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()]
        [object] $State,

        [Parameter(Mandatory)]
        [object] $Plan,

        [switch] $SkipRunner
    )

    $results = [System.Collections.Generic.List[object]]::new()
    $notes = @{}
    $past = Get-DemoMemberValue -InputObject $Plan -Name 'PastArtifacts'
    $tracks = @(@($past) | Where-Object { [string]$_ -in 'T1', 'T2' } | ForEach-Object { [string]$_ })
    $none = { [pscustomobject]@{ Tracks = @(); Notes = $notes; Results = $results.ToArray() } }
    if ($tracks.Count -eq 0) {
        return (& $none)
    }
    $vms = @($tracks | ForEach-Object { if ($_ -eq 'T1') { 'sqlvm01' } else { 'archost01' } }) -join ' and '
    $compareRunner = -not $SkipRunner -and [bool][string](Get-DemoMemberValue -InputObject $State -Name 'RunnerSha256')
    $warn = {
        param([string] $Message, [string] $Remediation)
        $results.Add((New-DemoResult -CheckId 'DEPLOY.ARTIFACTS.CHANGED' -Area 'infra' -Target 'subscription' -Status 'Warning' -Message $Message -Remediation $Remediation))
        Write-DemoLog -Level Warning -Message $Message
    }
    Write-DemoLog -Message ('Resuming: checking that {0} {1} the bootstrap bundle{2} this checkout builds, so a fix pulled since the last run reaches {3}.' -f $vms, $(if ($tracks.Count -gt 1) { 'have' } else { 'has' }), $(if ($compareRunner) { ' and the workload runner' } else { '' }), $(if ($tracks.Count -gt 1) { 'them' } else { 'it' }))
    try {
        $bundle = New-DemoBootstrapBundle -Confirm:$false
    }
    catch {
        & $warn ('The bootstrap bundle couldn''t be built, so this run can''t tell whether {0} has the one this checkout builds, and resumes as recorded: {1}' -f $vms, (Protect-DemoText -Text $_.Exception.Message)) 'Run New-DemoBootstrapBundle yourself to see the error, fix it, then run ./scripts/deploy.ps1 again, which sends a changed bundle; or run ./scripts/deploy.ps1 -FromStage Artifacts.'
        return (& $none)
    }
    $runner = $null
    if ($compareRunner) {
        try {
            $runner = Publish-DemoWorkloadRunner -Confirm:$false
        }
        catch {
            & $warn ('The workload runner couldn''t be built, so this run can''t tell whether {0} has the one this checkout builds: {1}' -f $vms, (Protect-DemoText -Text $_.Exception.Message)) 'Install the .NET SDK that config/versions.json pins (docs/prerequisites.md), or run with -SkipRunner to keep the runner the VMs have; then run ./scripts/deploy.ps1 again.'
        }
    }
    $changes = @(Get-DemoArtifactChange -State $State -Bundle $bundle -Runner $runner -Track $tracks)
    foreach ($change in $changes) {
        $notes[$change.Track] = $change.Note
        Write-DemoLog -Message $change.Message
        $results.Add((New-DemoResult -CheckId ('DEPLOY.ARTIFACTS.CHANGED_{0}' -f $change.VmName.ToUpperInvariant()) -Area 'infra' -Target $change.Track -Status 'Pass' -Message $change.Message -Evidence $change.Evidence))
    }
    if ($changes.Count -eq 0) {
        Write-DemoLog -Message ('{0} {1} the bootstrap bundle{2} this checkout builds, so each track continues where it stopped.' -f $vms, $(if ($tracks.Count -gt 1) { 'have' } else { 'has' }), $(if ($null -ne $runner) { ' and the workload runner' } else { '' }))
    }
    return [pscustomobject]@{ Tracks = @($changes | ForEach-Object { $_.Track }); Notes = $notes; Results = $results.ToArray() }
}

function Invoke-DemoDeploymentTrack {
    <#
    .SYNOPSIS
    Runs one of deploy.ps1's parallel tracks in this process (ADR 0018). Returns Track, Status (Pass, Fail,
    Open, Background, or Stopped), Steps (finished), Timing (seconds per step), ReadyUtc (when each target's
    telemetry passed), StartedUtc, FirstStepUtc, EndedUtc, Early (what it did before the template finished),
    and Results. Internal.

    .DESCRIPTION
    - T1: T3Setup (T1 joins the P6 group and sets T3 up first, because T3's telemetry starts about ten
      minutes after its setup), Artifacts (the bundle and the runner to sqlvm01 together, chunks in
      parallel), Bootstraps (the loader; then T1's monitoring merge while the bootstrap runs; then T1 Ready),
      T3 (the T3Setup results, or the same work again when they didn't pass, then T3's workload and checks),
      T4 (Enable-DemoT4Workload: T1 sets T4 up through the P6 group; a T4 failure is reported but doesn't stop
      T1's track), T5 (2026-11-18, ADR 0027: Test-DemoT5, then the runner's warmup through T1, which proves T1's
      data-plane access to the Cosmos DB account; a T5 failure doesn't stop T1's track either), Activity (T1, T3, T4,
      and T5: the activity profile's interim, baseline in place of a profile with incidents, which deploy.ps1 switches at
      its end; 2026-11-03), Monitoring (the plugin confirmed), Telemetry (T1 and T3 in Database Hub). T5's metrics
      (METRICS.T5) are read in the run's validation, after the tracks.
    - T4 (Phase 24, ADR 0019): Server (Test-DemoT4: the server, its version and size, Entra-only, the network,
      the P6 administrator, the database, the enhanced metrics), Replica (2026-11-13, ADR 0025: T4's read replica, created
      once T1's T4 step has restarted T4, with its checks, its place in Database Hub's Estate, and its Read replica lag in
      Azure Monitor), Telemetry (METRICS.T4: Azure Monitor has its metrics, which Database Hub's PostgreSQL dashboard charts).
    - T2: Restore (a host restored from a golden snapshot: the VM agent, the host password, then the golden
      Release, which resets a copy's Arc identity locally and rotates the guest password before the guest
      reaches the network; archost01's bundle and runner travel in their own Run Commands while the Release
      runs), Artifacts (whatever didn't arrive) and Bootstraps (archost01), T2 (configure-arc's sequence:
      onboarding, the Azure extension for SQL Server, PAYG, and monitoring; -Force for a golden host),
      Telemetry (T2). A host that builds its guest instead reports DEPLOY.T2.BACKGROUND as Manual action
      required unless the context's WaitForT2 is set.
    - Fabric: the notebooks and the Real-Time Dashboard (configure-fabric.ps1 -SkipHubChecks), the history
      report, and the Fabric app; the Hub checklist and the tile check run in the validation.
    A track that deploy.ps1 started before the template (the context's HandoffPath) waits for the parent's
    word that the template succeeded, and takes the loader settings from it; the bundle and the runner come
    from the build process the same way. Meanwhile, T1 joins the T3 group as soon as sqlvm01 has its
    identity (Microsoft Graph only), and a T2 restored from a golden snapshot (the context's EarlyT2) starts
    its Restore as soon as archost01's own nested deployment succeeded, which comes after the template's
    resource group update, so no tag it writes can be overwritten. Each step's end is recorded in the
    track's tag under the tracks' shared lock; a Fail stops the track, and an exception is a Fail for that
    step. A resumed run that sends a VM's artifacts again because they changed since the last run hands the reason over
    in the context's ResendNote (by track; Resolve-DemoArtifactResend), and that track's Artifacts step says it on the
    console and on the status page.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [Parameter(Mandatory)]
        [ValidateSet('T1', 'T2', 'T4', 'Fabric')]
        [string] $Track,

        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Context,

        [string[]] $Step = @()
    )

    $results = [System.Collections.Generic.List[object]]::new()
    $timing = [ordered]@{}
    $ready = [ordered]@{}
    $done = [System.Collections.Generic.List[string]]::new()
    $status = 'Pass'
    $startedUtc = [DateTime]::UtcNow
    $firstStepUtc = $null
    # The host build's "minutes so far" count from the track's first step, or from the T2 host's rebuild in this run, after
    # which its steps run again on a new host (2026-11-17, live on mn: "71 minutes so far" on a 20-minute-old host).
    $hostBuildFromUtc = $null
    # True when T1's Bootstraps step merged the monitoring flag in this run: the Monitoring step then gives a NotRunning
    # plugin the longer grace before the agent's restart (Get-DemoSqlVmPluginGrace; Phase 28 live finding, 2026-10-30).
    $monitoringMerged = $false
    $early = [System.Collections.Generic.List[string]]::new()
    $option = { param([string] $Name, $Default) if ($Context.Contains($Name) -and $null -ne $Context[$Name]) { $Context[$Name] } else { $Default } }
    $addAll = { param([object[]] $Items) foreach ($item in @($Items)) { if ($null -ne $item -and [string]$item.checkId -ne 'PREFLIGHT.GUARD.CONTEXT') { $results.Add($item) } } }
    $hasStatus = { param([object[]] $Items, [string[]] $Wanted) @($Items | Where-Object { $null -ne $_ -and [string]$_.status -in $Wanted }).Count -gt 0 }
    $note = {
        param([string] $CheckId, [string] $Target, [string] $Status, [string] $Message, [string] $Remediation = '', [System.Collections.IDictionary] $Evidence = @{})
        $results.Add((New-DemoResult -CheckId $CheckId -Area 'infra' -Target $Target -Status $Status -Message $Message -Remediation $Remediation -Evidence $Evidence))
    }
    $chunkSize = [int](& $option 'ChunkSizeKiB' 512)
    $parallelism = [int](& $option 'ChunkParallelism' 8)
    # The run's activity profile (business-day by default since 2026-11-03): the steps set its interim, baseline in place
    # of a profile with incidents, and deploy.ps1 switches once its own Run Commands on the VM are done (ADR 0010).
    $activityProfile = Get-DemoActivityProfile -Config $Config
    $switchTo = if ($activityProfile.HasIncidents) { $activityProfile.Name } else { '' }
    $tagKey = 'Track{0}' -f $Track
    $recordState = -not [bool](& $option 'NoState' $false)
    # The Fabric content the Fabric step published in full, recorded with the step (2026-11-16); '' otherwise.
    $fabricPublished = ''
    # Cleared with the step instead, while its history model waits for the kept form (F35, design A): tags merge, so a key
    # left out keeps an earlier run's record of the same content, and a resume would skip the step (the re-check of 32e39e6a).
    $fabricUnpublished = $false
    # What the Insights app's Manage has, recorded with the Fabric step when it deployed the app (2026-11-19); @{} otherwise.
    $appManageRecord = @{}
    $handoff = [string](& $option 'HandoffPath' '')
    $handoffMinutes = [int](& $option 'HandoffTimeoutMinutes' 120)
    # The status page's model (Phase 28); empty when there's none, and every update is then a no-op.
    $progress = [string](& $option 'ProgressPath' '')
    # Issue #65: the run's key for the T2 host's guest restart (once per run), from deploy.ps1's own process.
    $runRecoveryKey = [string](& $option 'RecoveryKey' '')
    if ($runRecoveryKey) {
        Set-DemoRunRecoveryKey -Key $runRecoveryKey
    }
    $runStartUtc = $startedUtc
    $runStartText = [string](& $option 'RunStartUtc' '')
    if ($runStartText) {
        $parsedStart = [datetime]::MinValue
        if ([datetime]::TryParse($runStartText, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::AdjustToUniversal -bor [System.Globalization.DateTimeStyles]::AssumeUniversal, [ref]$parsedStart)) {
            $runStartUtc = $parsedStart
        }
    }
    # A recovery from a broken PowerShell Direct channel this run made shows once, as DEPLOY.T2.GUESTRESTART or
    # DEPLOY.T2.GUESTRETRY, and on the status page's T2.GuestRestart row.
    $reportGuestRestart = {
        param([object] $Health)
        $restarts = @(Get-DemoGuestRecoveryRunResult -Result $results.ToArray() -Health $Health -SinceUtc $runStartUtc -CheckPrefix 'DEPLOY')
        foreach ($item in $restarts) {
            $results.Add($item)
            Write-DemoLog -Level Warning -Message ('{0}: {1}' -f [string]$item.checkId, [string]$item.message)
        }
        if ($restarts.Count -gt 0) {
            Set-DemoGuestRecoveryProgress -ProgressPath $progress -Result $results.ToArray()
        }
    }
    # Phase 28's settle waits and watchdog (brief item 14); tests shorten them through the context.
    $settleMinutes = [int](& $option 'SettleMinutes' 20)
    $settleAfterMinutes = [int](& $option 'SettleAfterRestartMinutes' 10)
    $settlePoll = [int](& $option 'SettlePollSeconds' 30)
    $loaderStartSeconds = [int](& $option 'LoaderStartSeconds' 900)
    # What the closures below share and change (a closure's assignments stay in its own scope).
    $shared = @{ Infrastructure = $null; Artifacts = $null; Sent = [System.Collections.Generic.HashSet[string]]::new(); Group = $null; Setup = $null; PrincipalId = ''; Settled = [System.Collections.Generic.HashSet[string]]::new() }

    # True when the template succeeded. A track started before it waits for deploy.ps1's word, then takes the
    # loader settings and T3's free-offer choice from it; a track started after it has nothing to wait for.
    $awaitInfrastructure = {
        if (-not $handoff) {
            return $true
        }
        if ($null -eq $shared['Infrastructure']) {
            Write-DemoLog -Message ('Track {0}: waiting for the template deployment.' -f $Track)
            $value = Read-DemoTrackHandoff -Path $handoff -Name 'infrastructure' -TimeoutSeconds ($handoffMinutes * 60)
            if ($null -eq $value) {
                $value = [pscustomobject]@{ Succeeded = $false; Message = ('deploy.ps1 didn''t report the template''s result within {0} minutes.' -f $handoffMinutes) }
            }
            $shared['Infrastructure'] = $value
            if ([bool](Get-DemoMemberValue -InputObject $value -Name 'Succeeded')) {
                $loaderValue = Get-DemoMemberValue -InputObject $value -Name 'LoaderSettings'
                if ($null -ne $loaderValue) {
                    $Context['LoaderSettings'] = $loaderValue
                }
                $freeValue = Get-DemoMemberValue -InputObject $value -Name 'T3UseFreeLimit'
                if ($null -ne $freeValue) {
                    $Context['T3UseFreeLimit'] = [bool]$freeValue
                }
                # T4's size as the template settled it (Phase 28's Burstable fallback), for T4's track and T1's T4 step.
                $t4Value = Get-DemoMemberValue -InputObject $value -Name 'T4Enabled'
                if ($null -ne $t4Value) {
                    $Config['t4Enabled'] = [bool]$t4Value
                }
                $t4Sku = [string](Get-DemoMemberValue -InputObject $value -Name 'T4SkuName')
                if ($t4Sku) {
                    $Config['t4SkuName'] = $t4Sku
                }
                # T4's automatic size change, for its row on the status page (2026-11-09).
                $t4Notice = [string](Get-DemoMemberValue -InputObject $value -Name 'T4Notice')
                if ($t4Notice) {
                    $Context['T4Notice'] = $t4Notice
                }
                # T5 left out of this run because Azure didn't create its account (review, 2026-11-19), for T1's T5 step and
                # the activity.
                $t5Value = Get-DemoMemberValue -InputObject $value -Name 'T5Enabled'
                if ($null -ne $t5Value -and -not [bool]$t5Value -and (Test-DemoT5Enabled -Config $Config)) {
                    $Config['t5Enabled'] = $false
                    $Config['t5LeftOut'] = [string](Get-DemoMemberValue -InputObject $value -Name 'T5LeftOut')
                }
            }
        }
        return [bool](Get-DemoMemberValue -InputObject $shared['Infrastructure'] -Name 'Succeeded')
    }
    # The bundle and the runner: from the context in this process, or from the build process's handoff.
    $resolveArtifacts = {
        if ($null -eq $shared['Artifacts']) {
            if (-not $handoff -or $Context.Contains('Bundle')) {
                $shared['Artifacts'] = [pscustomobject]@{ Bundle = (& $option 'Bundle' $null); Runner = (& $option 'Runner' $null); Error = '' }
            }
            else {
                $value = Read-DemoTrackHandoff -Path $handoff -Name 'artifacts' -TimeoutSeconds 1800
                if ($null -eq $value) {
                    $value = [pscustomobject]@{ Bundle = $null; Runner = $null; Error = 'the build process reported nothing within 30 minutes' }
                }
                $shared['Artifacts'] = $value
            }
        }
        $problem = [string](Get-DemoMemberValue -InputObject $shared['Artifacts'] -Name 'Error')
        if ($problem) {
            throw ('The bootstrap bundle or the workload runner couldn''t be built: {0}' -f $problem)
        }
        return $shared['Artifacts']
    }

    # Sends the bundle and the runner to one VM, together, unless it already has exactly those chunks. What
    # this process already sent or confirmed isn't sent or reported again. -DuringRelease (archost01's artifacts while the
    # golden Release runs on it): no extension wait and no watchdog, which could restart the host mid-Release; a send that
    # gets stuck then throws, and the Artifacts step sends what's left afterward (review finding 6).
    $send = {
        param([string] $VmName, [bool] $DuringRelease = $false)
        $target = Get-DemoVmTarget -VmName $VmName
        $artifacts = & $resolveArtifacts
        $missing = [System.Collections.Generic.List[object]]::new()
        $state = $null
        foreach ($kind in 'Bundle', 'Runner') {
            $artifact = Get-DemoMemberValue -InputObject $artifacts -Name $kind
            $checkId = 'DEPLOY.ARTIFACTS.{0}_{1}' -f $kind.ToUpperInvariant(), $VmName.ToUpperInvariant()
            if ($null -eq $artifact) {
                if ($kind -eq 'Runner' -and $shared['Sent'].Add(('Runner/{0}/skipped' -f $VmName))) {
                    & $note $checkId $target 'Not selected' 'The workload runner was skipped (-SkipRunner); the WorkloadRunner steps report Not selected.'
                }
                continue
            }
            $sha = ([string]$artifact.Sha256).ToLowerInvariant()
            $key = '{0}/{1}/{2}' -f $kind, $VmName, $sha
            if ($shared['Sent'].Contains($key)) {
                continue
            }
            if ($null -eq $state) {
                $state = Get-DemoDeploymentState -Config $Config
            }
            $has = if ($kind -eq 'Bundle') { $state.BundleSha256 -eq $sha -and $VmName -in $state.BundleSentTo } else { $state.RunnerSha256 -eq $sha -and $VmName -in $state.RunnerSentTo }
            if ($has) {
                & $note $checkId $target 'Pass' ('{0} already has {1} {2}.' -f $VmName, $kind.ToLowerInvariant(), $sha.Substring(0, 12))
                $null = $shared['Sent'].Add($key)
                continue
            }
            $missing.Add([pscustomobject]@{ Kind = $kind; Artifact = $artifact; Sha = $sha; CheckId = $checkId; Key = $key })
        }
        if ($missing.Count -eq 0) {
            return
        }
        $files = @(foreach ($item in $missing) {
                [pscustomobject]@{ Path = [string]$item.Artifact.Path; Sha256 = $item.Sha; SizeBytes = [long](Get-DemoMemberValue -InputObject $item.Artifact -Name 'SizeBytes'); Description = $(if ($item.Kind -eq 'Bundle') { 'bootstrap bundle' } else { 'workload runner' }) }
            })
        # Phase 28 (brief item 14): the VM's extensions settle first, and a stuck chunk set gets the watchdog (the VM's
        # instance view saved, one restart) and one more try, one chunk at a time.
        $progressId = '{0}.Artifacts' -f $(if ($VmName -eq 'sqlvm01') { 'T1' } else { 'T2' })
        if (-not $DuringRelease -and -not (& $settle $VmName $progressId)) {
            throw ('Azure''s extension work on {0} didn''t finish, so its artifacts weren''t sent (DEPLOY.EXTENSIONS_{1}).' -f $VmName, $VmName.ToUpperInvariant())
        }
        try {
            $sent = @(Send-DemoChunkSet -Config $Config -File $files -VmName $VmName -ChunkSizeKiB $chunkSize -Parallelism $parallelism)
        }
        catch {
            $problem = Protect-DemoText -Text $_.Exception.Message
            if ($DuringRelease -or $problem -match 'isn''t running|deallocated|changed after it was built|doesn''t exist|failed on the VM') {
                throw
            }
            Write-DemoLog -Level Warning -Message ('{0}: sending the artifacts got stuck ({1}); the watchdog steps in, then they go one chunk at a time.' -f $VmName, $problem)
            $watchdog = Invoke-DemoVmWatchdog -Config $Config -VmName $VmName -Cause ('sending its artifacts got stuck ({0})' -f $problem) -ProgressPath $progress -ProgressId $progressId
            foreach ($extra in @((Get-DemoMemberValue -InputObject $watchdog -Name 'Results') | Where-Object { $null -ne $_ })) {
                $results.Add($extra)
            }
            $results.Add($watchdog.Result)
            if ([bool](Get-DemoMemberValue -InputObject $watchdog -Name 'Failed')) {
                throw ('{0} isn''t back after its restart and one deallocate and start, so its artifacts weren''t sent (DEPLOY.WATCHDOG_{1}).' -f $VmName, $VmName.ToUpperInvariant())
            }
            try {
                $sent = @(Send-DemoChunkSet -Config $Config -File $files -VmName $VmName -ChunkSizeKiB $chunkSize -Parallelism 1)
            }
            catch {
                $activity = Get-DemoVmExtensionActivity -Config $Config -VmName $VmName
                $results.Add((New-DemoVmStuckResult -VmName $VmName -What 'Sending the artifacts' -Item $activity.Labels -Minutes 30 -Restarted $watchdog.Restarted))
                throw ('Sending the artifacts to {0} is still stuck after the watchdog (DEPLOY.EXTENSIONS_{1}).' -f $VmName, $VmName.ToUpperInvariant())
            }
        }
        $first = @($sent | Select-Object -First 1)
        if ($first.Count -gt 0 -and [bool](Get-DemoMemberValue -InputObject $first[0] -Name 'Stalled')) {
            & $note ('DEPLOY.ARTIFACTS.STALL_{0}' -f $VmName.ToUpperInvariant()) $target 'Warning' ('{0}: no chunk finished for 5 minutes while several ran, so the rest went one at a time. Azure was busy with the VM''s extensions (Azure-side; nothing to do).' -f $VmName)
        }
        $leftover = if ($first.Count -gt 0) { @(Get-DemoMemberValue -InputObject $first[0] -Name 'LeftoverRunCommands') | Where-Object { $_ } } else { @() }
        # R871 (live, 2026-11-17): a T2 host that keeps chunk Run Commands may not start again, and a deallocate completes
        # their deletes while they're pending, so the host's are cleared below, once the artifacts are recorded.
        $hostLeftover = @($leftover).Count -gt 0 -and -not $DuringRelease -and $VmName -eq (Get-DemoHostVmName -Config $Config)
        if (@($leftover).Count -gt 0 -and -not $hostLeftover) {
            & $note ('DEPLOY.ARTIFACTS.CLEANUP_{0}' -f $VmName.ToUpperInvariant()) $target 'Warning' ('Azure was still deleting {0} chunk Run Command(s) on {1} when its artifacts arrived ({2}). That''s Azure-side and doesn''t block the loader (a VM allows 25 managed Run Commands); the next run''s cleanup checks again.' -f @($leftover).Count, $VmName, (@($leftover) -join ', ')) 'Nothing to do; if they stay for hours, see docs/troubleshooting.md (Run Commands stuck in Deleting).'
        }
        foreach ($item in $missing) {
            $one = @($sent | Where-Object { [string]$_.Sha256 -eq $item.Sha }) | Select-Object -First 1
            if ($recordState) {
                Set-DemoDeploymentStateLocked -Config $Config -AddKind $item.Kind -AddVm $VmName -Sha256 $item.Sha -ChunkCount ([int]$one.ChunkCount) -Confirm:$false
            }
            $together = if ($missing.Count -gt 1) { ', in one wave with the other artifact' } else { '' }
            & $note $item.CheckId $target 'Pass' ('{0} {1} sent to {2} in {3} chunk(s), {4:N0} seconds{5}.' -f $item.Kind, $item.Sha.Substring(0, 12), $VmName, $one.ChunkCount, $one.Seconds, $together) '' ([ordered]@{ chunks = [int]$one.ChunkCount; seconds = $one.Seconds; parallelism = $parallelism; together = ($missing.Count -gt 1) })
            $null = $shared['Sent'].Add($item.Key)
        }
        if ($hostLeftover) {
            # The watchdog's host path sends their deletes, then deallocates and starts the host, which completes them
            # (Restart-DemoVmOnce), unless the host mustn't be restarted now (its guest build may be running, for example).
            $watchdog = Invoke-DemoVmWatchdog -Config $Config -VmName $VmName -Cause ('Azure hadn''t deleted {0} chunk Run Command(s) on it after its artifacts arrived ({1}), and a T2 host that keeps them may not start again' -f @($leftover).Count, (@($leftover) -join ', ')) -ProgressPath $progress -ProgressId $progressId
            foreach ($extra in @((Get-DemoMemberValue -InputObject $watchdog -Name 'Results') | Where-Object { $null -ne $_ })) {
                $results.Add($extra)
            }
            $results.Add($watchdog.Result)
            if (-not [bool]$watchdog.Restarted) {
                & $note ('DEPLOY.ARTIFACTS.CLEANUP_{0}' -f $VmName.ToUpperInvariant()) $target 'Warning' ('Azure hadn''t deleted {0} chunk Run Command(s) on {1} after its artifacts arrived ({2}), and they weren''t cleared now: {3}. A T2 host that keeps them may not start again.' -f @($leftover).Count, $VmName, (@($leftover) -join ', '), [string](Get-DemoMemberValue -InputObject $watchdog.Result -Name 'message')) 'Stop the demo with ./scripts/stop-demo.ps1, which deletes them before it deallocates the host; if the host doesn''t start later, ./scripts/deploy.ps1 brings it back (docs/troubleshooting.md, "A host''s VM agent that isn''t Ready").'
            }
            if ([bool](Get-DemoMemberValue -InputObject $watchdog -Name 'Failed')) {
                throw ('{0} isn''t back after its deallocate and start, which cleared its chunk Run Commands (DEPLOY.WATCHDOG_{1}).' -f $VmName, $VmName.ToUpperInvariant())
            }
        }
    }
    # Runs a VM's loader with the chunks that reached it, then reports the result. Its extensions settle first; a loader
    # that doesn't start within LoaderStartSeconds gets the watchdog and one more try (brief item 14).
    $load = {
        param([string] $VmName, [string] $SettingsKey)
        $state = Get-DemoDeploymentState -Config $Config
        if (-not $state.BundleSha256 -or $VmName -notin $state.BundleSentTo) {
            & $note ('INFRA.BOOTSTRAP.LOADER_{0}' -f $VmName.ToUpperInvariant()) (Get-DemoVmTarget -VmName $VmName) 'Fail' ('The bootstrap bundle hasn''t reached {0}, so its loader can''t run.' -f $VmName) 'Run deploy.ps1 -FromStage Artifacts.'
            return $false
        }
        $progressId = '{0}.Bootstraps' -f $(if ($VmName -eq 'sqlvm01') { 'T1' } else { 'T2' })
        if (-not (& $settle $VmName $progressId)) {
            return $false
        }
        if ($VmName -eq 'archost01' -and (Get-DemoGuidedStopLeftover -State $state)) {
            # 2026-11-09: an earlier guided stop's request on the host would keep its guest waiting for a person, though the
            # host now runs that guest as JumpstartImage, which keeps or rebuilds it. So the request goes before the loader
            # starts a new bootstrap generation, with Bastion and a handed-over host password (Clear-DemoGuidedStopLeftover).
            # Provisional: the T2 step's own cleanup, at its end, and DONE, from the state, give the final word (review of
            # 27396a4: a Manual action required here outvoted a later cleanup that worked).
            try {
                & $addAll @(Clear-DemoGuidedStopLeftover -Config $Config -Provisional)
            }
            catch {
                & $note 'DEPLOY.T2.GUIDEDLEFTOVER' 'T2' 'Warning' ('What an earlier guided stop left open couldn''t be cleaned up before the loader: {0}' -f (Protect-DemoText -Text $_.Exception.Message)) 'Run ./scripts/stop-demo.ps1 -RemoveBastionOnly: it removes Bastion and rotates the host password, and leaves the VMs running.'
            }
        }
        $settings = Get-DemoMemberValue -InputObject (& $option 'LoaderSettings' $null) -Name $SettingsKey
        $runnerSha = if ($state.RunnerSha256 -and $VmName -in $state.RunnerSentTo) { $state.RunnerSha256 } else { '' }
        $runLoader = { Invoke-DemoBootstrapLoaderRun -Config $Config -VmName $VmName -BundleSha256 $state.BundleSha256 -ChunkCount $state.BundleChunkCount -Settings $settings -RunnerSha256 $runnerSha -RunnerChunkCount $(if ($runnerSha) { $state.RunnerChunkCount } else { 0 }) -StartTimeoutSeconds $loaderStartSeconds }
        $loader = & $runLoader
        if ($loader.status -ne 'Pass' -and [bool](Get-DemoMemberValue -InputObject $loader.evidence -Name 'notStarted')) {
            $watchdog = Invoke-DemoVmWatchdog -Config $Config -VmName $VmName -Cause ('its bootstrap loader didn''t start within {0} minutes' -f [int]($loaderStartSeconds / 60)) -ProgressPath $progress -ProgressId $progressId
            foreach ($extra in @((Get-DemoMemberValue -InputObject $watchdog -Name 'Results') | Where-Object { $null -ne $_ })) {
                $results.Add($extra)
            }
            $results.Add($watchdog.Result)
            # A VM that isn't back gets no second loader run: the watchdog's Fail says when to run deploy.ps1 again.
            if (-not [bool](Get-DemoMemberValue -InputObject $watchdog -Name 'Failed')) {
                $loader = & $runLoader
            }
            if (-not [bool](Get-DemoMemberValue -InputObject $watchdog -Name 'Failed') -and $loader.status -ne 'Pass' -and [bool](Get-DemoMemberValue -InputObject $loader.evidence -Name 'notStarted')) {
                $activity = Get-DemoVmExtensionActivity -Config $Config -VmName $VmName
                $results.Add((New-DemoVmStuckResult -VmName $VmName -What 'The bootstrap loader' -Item $activity.Labels -Minutes ([int](2 * $loaderStartSeconds / 60)) -Restarted $watchdog.Restarted))
            }
        }
        $results.Add($loader)
        if ($loader.status -ne 'Pass' -and $recordState -and [string](Get-DemoMemberValue -InputObject $loader.evidence -Name 'error') -match 'is incomplete|SHA-256 mismatch') {
            # The loader couldn't use the chunks on the VM (a mismatch deletes them, fail closed), so the record no longer
            # says the VM has the bundle, and the next run sends it again before the loader (Resolve-DemoArtifactResend).
            try {
                Set-DemoDeploymentStateLocked -Config $Config -RemoveBundleVm $VmName -Confirm:$false
            }
            catch {
                Write-DemoLog -Level Warning -Message ('Track {0}: the record still says {1} has the bundle, so the next run doesn''t send it again by itself: {2}' -f $Track, $VmName, (Protect-DemoText -Text $_.Exception.Message))
            }
        }
        if ($VmName -eq 'archost01' -and -not [bool](Get-DemoMemberValue -InputObject $loader.evidence -Name 'notStarted')) {
            # The loader ran, so a bootstrap generation that may build the guest has started (review follow-up).
            & $recordT2Build ([DateTime]::UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [System.Globalization.CultureInfo]::InvariantCulture))
        }
        return ($loader.status -eq 'Pass')
    }
    # Records when the T2 host's loader started a bootstrap generation, or clears it once nothing is building: after the
    # Release of a new golden copy and after the T2 step. While it's set, the watchdog never restarts the host; the record
    # survives a rerun that repeats earlier steps, which the track's own step tag doesn't (Get-DemoHostRestartBlocker).
    $recordT2Build = {
        param([string] $Value)
        if (-not $recordState) {
            return
        }
        try {
            Set-DemoDeploymentStateLocked -Config $Config -Value @{ T2BuildUtc = $Value } -Confirm:$false
        }
        catch {
            Write-DemoLog -Level Warning -Message ('Track T2: archost01''s bootstrap generation wasn''t recorded: {0}' -f $_.Exception.Message)
        }
    }
    # Waits for a VM's extensions to settle before its next Run Command, once per step (Invoke-DemoVmSettle).
    $settle = {
        param([string] $VmName, [string] $ProgressId)
        $key = '{0}/{1}' -f $VmName, $ProgressId
        if ($shared['Settled'].Contains($key)) {
            return $true
        }
        $wait = Invoke-DemoVmSettle -Config $Config -VmName $VmName -ProgressPath $progress -ProgressId $ProgressId -FirstMinutes $settleMinutes -AfterRestartMinutes $settleAfterMinutes -PollSeconds $settlePoll
        & $addAll @($wait.Results)
        if ($wait.Settled) {
            $null = $shared['Settled'].Add($key)
        }
        return [bool]$wait.Settled
    }
    $telemetry = {
        param([string[]] $Targets, [string] $StepId = '')
        # A target whose data didn't come gets its monitoring checked, and its telemetry once more, before the step fails
        # (Invoke-DemoTelemetryCheck; Phase 28 live finding, 2026-10-30).
        $checks = @(Invoke-DemoTelemetryCheck -Config $Config -Target $Targets -WaitMinutes ([int](& $option 'TelemetryWaitMinutes' 15)) -ProgressPath $progress -ProgressStepId $StepId)
        & $addAll $checks
        foreach ($target in $Targets) {
            if (@($checks | Where-Object { [string]$_.checkId -eq ('TELEMETRY.{0}' -f $target) -and [string]$_.status -eq 'Pass' }).Count -gt 0) {
                $ready[$target] = [DateTime]::UtcNow.ToString('o', [System.Globalization.CultureInfo]::InvariantCulture)
            }
        }
        return (-not (& $hasStatus $checks 'Fail'))
    }
    # T1 joins the P6 group: early (before the template finished) when that passed, or now.
    $joinGroup = {
        $group = $shared['Group']
        if ($null -eq $group -or [string]$group.status -ne 'Pass') {
            $group = Add-DemoT1ToT3AdminGroup -Config $Config -PrincipalId (Get-DemoT1PrincipalId -Config $Config)
            $shared['Group'] = $group
        }
        return $group
    }

    # One part of a step the status page shows on its own (Phase 28): Done with its worst ADR 0012 status, and the first
    # result that isn't a Pass as its message. A part that fails says so on the console at once (Phase 28 live finding,
    # 2026-10-30), once per step.
    $partDone = {
        param([string[]] $Ids, [object[]] $Items)
        $worst = Get-DemoWorstStatus -Status @($Items | Where-Object { $null -ne $_ } | ForEach-Object { [string]$_.status })
        $partState = if ($worst) { ConvertTo-DemoProgressState -Status $worst } else { 'Done' }
        $firstOpen = @($Items | Where-Object { $null -ne $_ -and [string]$_.status -notin 'Pass', 'Not selected' } | Select-Object -First 1)
        Set-DemoProgressStep -Path $progress -Id $Ids -State $partState -Status $worst -Message $(if ($firstOpen.Count -gt 0) { [string]$firstOpen[0].message } else { '' })
        if ($worst -eq 'Fail' -and -not $shared['FailureLogged']) {
            $failed = @($Items | Where-Object { $null -ne $_ -and [string]$_.status -eq 'Fail' } | Select-Object -First 1)
            Write-DemoLog -Level Warning -Message (Get-DemoStepFailureLine -Label (Get-DemoProgressStepLabel -Id $Ids[0]) -Message ([string]$failed[0].message))
            $shared['FailureLogged'] = $true
        }
    }

    # Before the template finished: only what can't collide with it (ADR 0018).
    $earlyRestore = $false
    if ($handoff -and @($Step).Count -gt 0) {
        if ($Track -eq 'T2' -and [bool](& $option 'EarlyT2' $false) -and @($Step)[0] -eq 'Restore') {
            $notBefore = ConvertTo-DemoRunCommandUtc -Value (& $option 'EarlyStartUtc' '')
            $probe = { Test-DemoTrackDeploymentDone -Config $Config -Name 'archost01' -NotBeforeUtc $notBefore }
            if ((Wait-DemoTrackEarlyStart -HandoffPath $handoff -Probe $probe -TimeoutMinutes $handoffMinutes) -eq 'Ready') {
                $earlyRestore = $true
                $early.Add('Restore')
                Write-DemoLog -Message 'Track T2: the template has deployed archost01, so its restore starts while the rest of the template deploys.'
            }
        }
        elseif ($Track -eq 'T1' -and 'T3Setup' -in $Step) {
            # Microsoft Graph only: T1's identity joins the T3 group while the template still deploys, so the
            # membership has settled when T3Setup asks for an Azure SQL token.
            $probe = {
                $id = Get-DemoT1PrincipalId -Config $Config
                if ($id -match '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') {
                    $shared['PrincipalId'] = $id
                    return $true
                }
                return $false
            }
            if ((Wait-DemoTrackEarlyStart -HandoffPath $handoff -Probe $probe -TimeoutMinutes $handoffMinutes) -eq 'Ready') {
                try {
                    $shared['Group'] = Add-DemoT1ToT3AdminGroup -Config $Config -PrincipalId $shared['PrincipalId']
                    $early.Add('T3 group')
                    Write-DemoLog -Message ('Track T1: T1''s identity and the T3 group, before the template finished: {0}' -f $shared['Group'].message)
                }
                catch {
                    Write-DemoLog -Level Warning -Message ('Track T1: T1 couldn''t join the T3 group before the template finished; T3Setup tries again: {0}' -f (Protect-DemoText -Text $_.Exception.Message))
                }
            }
        }
    }

    # The steps run in order from a queue: the T2 host's rebuild (2026-11-17) puts T2's steps back in it.
    $queue = [System.Collections.Generic.Queue[string]]::new([string[]]@($Step | Where-Object { $_ }))
    while ($queue.Count -gt 0) {
        $name = $queue.Dequeue()
        # Every step waits for the template, except the restore of a T2 host the template has already deployed.
        if (-not ($earlyRestore -and $name -eq 'Restore') -and -not (& $awaitInfrastructure)) {
            Write-DemoLog -Level Warning -Message ('Track {0} stops before {1}: {2}' -f $Track, $name, $(if ([string](Get-DemoMemberValue -InputObject $shared['Infrastructure'] -Name 'Message')) { [string]$shared['Infrastructure'].Message } else { 'the template deployment didn''t succeed.' }))
            $status = 'Stopped'
            break
        }
        if ($null -eq $firstStepUtc) {
            $firstStepUtc = [DateTime]::UtcNow
        }
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        # A resumed run that sends this VM's artifacts again says why, on the console and on the status page, while the step
        # runs and once it's done: they changed since the last run (Resolve-DemoArtifactResend; live finding, 2026-11-06).
        $stepNote = if ($name -eq 'Artifacts') { [string](Get-DemoMemberValue -InputObject (& $option 'ResendNote' $null) -Name $Track) } else { '' }
        Write-DemoLog -Message ('Track {0}: {1}.{2}' -f $Track, $name, $(if ($stepNote) { ' ' + $stepNote } else { '' }))
        # The status page (Phase 28): the step runs; T2's T2 step and the Fabric step report their own parts.
        $stepIds = @(Get-DemoProgressStepId -Track $Track -Step $name)
        $ownProgress = ('{0}/{1}' -f $Track, $name) -in 'T2/T2', 'Fabric/Fabric'
        $resultsBefore = $results.Count
        $shared['FailureLogged'] = $false
        if (-not $ownProgress -and $stepIds.Count -gt 0) {
            Set-DemoProgressStep -Path $progress -Id $stepIds -State 'Running' -Message $stepNote
        }
        $outcome = 'Pass'
        # A step that can leave its VM on the interim baseline: the loader can install the runner, which then sets it, and
        # T3, T4, and Activity (T1) or T2 (T2) set it. deploy.ps1 switches that VM at its end, or when it's stopped or fails.
        if ($switchTo -and ('{0}/{1}' -f $Track, $name) -in 'T1/Bootstraps', 'T1/T3', 'T1/T4', 'T1/Activity', 'T2/Bootstraps', 'T2/T2') {
            Register-DemoActivitySwitch -VmName $(if ($Track -eq 'T1') { 'sqlvm01' } else { 'archost01' }) -HandoffPath $handoff
        }
        try {
            switch ('{0}/{1}' -f $Track, $name) {
                'T1/T3Setup' {
                    # T3's telemetry starts about ten minutes after its setup (live, 2026-10-22), so T3 is set up
                    # before T1's artifacts. This step never stops the track: the T3 step reports its results, or
                    # does the same work again when they didn't pass.
                    try {
                        $group = & $joinGroup
                        if ([string]$group.status -eq 'Pass') {
                            $shared['Setup'] = Invoke-DemoT3SqlFromT1 -Config $Config -Name Setup
                        }
                    }
                    catch {
                        Write-DemoLog -Level Warning -Message ('Track T1: T3''s early setup failed; the T3 step runs it again: {0}' -f (Protect-DemoText -Text $_.Exception.Message))
                    }
                }
                'T1/Artifacts' {
                    & $send 'sqlvm01'
                }
                'T1/Bootstraps' {
                    if ('Monitoring' -in $Step) {
                        # The documented feature-flag merge before the loader starts T1's bootstrap, once sqlvm01's extensions
                        # have settled (ADR 0018; R852, live 2026-11-16): merged right after the loader, the extension's update
                        # met the bootstrap's lockout recovery, which has SQL Server in single-user mode, and failed. VM
                        # extension operations run one at a time, so the update ends before the bootstrap starts; the plugin
                        # still starts during the bootstrap, and the Monitoring step confirms it. With the flag set, as in
                        # every environment that's been deployed, nothing is written.
                        if (& $settle 'sqlvm01' 'T1.Bootstraps') {
                            try {
                                $merge = Enable-DemoSqlVmMonitoring -Config $Config -WaitMinutes 0 -Confirm:$false
                                $mergeActions = Get-DemoMemberValue -InputObject (Get-DemoMemberValue -InputObject $merge -Name 'evidence') -Name 'actions'
                                $monitoringMerged = @($mergeActions | Where-Object { $_ }).Count -gt 0
                                Write-DemoLog -Message ('Track T1: T1''s monitoring, set before T1 bootstraps: {0}' -f $merge.message)
                            }
                            catch {
                                Write-DemoLog -Level Warning -Message ('Track T1: T1''s monitoring couldn''t be set before T1 bootstraps; the Monitoring step sets it: {0}' -f (Protect-DemoText -Text $_.Exception.Message))
                            }
                        }
                    }
                    if (-not (& $load 'sqlvm01' 'sqlVm')) {
                        $outcome = 'Fail'
                        break
                    }
                    $minutes = [int](& $option 'T1WaitMinutes' 45)
                    $wait = Wait-DemoVmHealthState -Config $Config -VmName 'sqlvm01' -State @('Ready', 'Failed', 'ManualActionRequired') -MaxPolls ([System.Math]::Max(1, $minutes)) -PollSeconds 60
                    $state = [string](Get-DemoMemberValue -InputObject $wait.Health -Name 'state')
                    $message = [string](Get-DemoMemberValue -InputObject $wait.Health -Name 'message')
                    if ($state -eq 'Ready') {
                        # The AutoLogonSecret step's note (ADR 0009): the lone LSA secret it deleted keeps the Pass; armed is a Warning.
                        $signInNote = [string](Get-DemoMemberValue -InputObject $wait.Health -Name 'signInNote')
                        $signInArmed = [string](Get-DemoMemberValue -InputObject $wait.Health -Name 'signInFound') -eq 'Armed'
                        & $note 'DEPLOY.T1.READY' 'T1' $(if ($signInArmed) { 'Warning' } else { 'Pass' }) ('T1''s bootstrap is Ready: {0}{1}' -f $message, $(if ($signInNote) { ' ' + $signInNote } else { '' })) $(if ($signInArmed) { 'Nothing more to do: the cleanup turned automatic sign-in off. If it happens again, read docs/troubleshooting.md (T2: sign-in data and the Arc SQL extension).' } else { '' })
                    }
                    elseif ($state -eq 'Failed') {
                        & $note 'DEPLOY.T1.READY' 'T1' 'Fail' ('T1''s bootstrap failed: {0}' -f $message) 'Read C:\ProgramData\DbHubDemo\logs on sqlvm01 (Get-DemoVmHealth -View Full), fix the cause, then run deploy.ps1 -FromStage Artifacts.'
                        $outcome = 'Fail'
                    }
                    else {
                        & $note 'DEPLOY.T1.READY' 'T1' 'Warning' ('T1 isn''t Ready after {0} minutes (state {1}: {2}).' -f $minutes, $state, $message) 'Run deploy.ps1 -Resume later; the bootstrap keeps converging on its own.'
                        $outcome = 'Open'
                    }
                }
                'T1/T3' {
                    $group = & $joinGroup
                    $results.Add($group)
                    if ($group.status -eq 'Fail') {
                        $outcome = 'Fail'
                        break
                    }
                    if ($group.status -eq 'Manual action required') {
                        $outcome = 'Open'
                        break
                    }
                    $setup = $shared['Setup']
                    if ($null -ne $setup -and [string]$setup.Status -ne 'Pass') {
                        & $note 'DEPLOY.T3.EARLYSETUP' 'T3' 'Warning' ('T3''s setup at the start of T1''s track didn''t pass ({0}), so the T3 step ran it again.' -f [string](Get-DemoMemberValue -InputObject $setup.Result -Name 'message'))
                        $setup = $null
                    }
                    if ($null -eq $setup) {
                        $setup = Invoke-DemoT3SqlFromT1 -Config $Config -Name Setup
                    }
                    $results.Add($setup.Result)
                    if ($setup.Status -eq 'Fail') {
                        $outcome = 'Fail'
                        break
                    }
                    $current = Get-DemoDeploymentState -Config $Config
                    if ($current.RunnerSha256 -and 'sqlvm01' -in $current.RunnerSentTo) {
                        $results.Add((Enable-DemoT3Workload -Config $Config -Confirm:$false))
                    }
                    $checks = @(Test-DemoT3 -Config $Config -NetworkMode ([string]$Context['NetworkMode']) -T3UseFreeLimit ([bool]$Context['T3UseFreeLimit']))
                    & $addAll $checks
                    if (& $hasStatus $checks 'Fail') {
                        $outcome = 'Fail'
                    }
                }
                'T1/T4' {
                    # T4 (Phase 24): T1's runner sets T4 up through the P6 group. A failure is reported (and in
                    # DEPLOY.SUMMARY) but doesn't stop T1's track, so T1 to T3 still get their activity and checks.
                    if (-not (Test-DemoT4Enabled -Config $Config)) {
                        & $note 'WORKLOAD.T4.ENABLE' 'T4' 'Not selected' 'T4 is off in this configuration (t4Enabled is false).'
                        break
                    }
                    $current = Get-DemoDeploymentState -Config $Config
                    if (-not ($current.RunnerSha256 -and 'sqlvm01' -in $current.RunnerSentTo)) {
                        & $note 'WORKLOAD.T4.ENABLE' 'T4' 'Not selected' 'No workload runner was deployed to T1 (-SkipRunner), so T4 wasn''t set up.'
                        break
                    }
                    $group = & $joinGroup
                    if ([string]$group.status -notin 'Pass', 'Warning') {
                        & $note 'WORKLOAD.T4.ENABLE' 'T4' 'Manual action required' 'T1 isn''t in the P6 group yet, so it can''t sign in to T4 as the group''s role.' 'Add T1 to the group (Add-DemoT1ToT3AdminGroup describes how), then run deploy.ps1 -FromStage T4.'
                        break
                    }
                    # 2026-11-17 (live, rg-dbhubfd-demo): T4's read replica, which T4's track creates alongside this one, keeps
                    # T4 Updating for about 9 minutes, and a rerun's T1 gets here during it. T1 waits for such a state to end
                    # (Wait-DemoT4Transition, at most 20 minutes) before T4's restart and its setup; a stopped T4 is reported
                    # as before.
                    $null = Wait-DemoT4Transition -Config $Config -ProgressPath $progress -ProgressId 'T4.Setup'
                    # A max_connections value the template set waits for a restart (a static parameter). T4 restarts here,
                    # right before T1 connects, and nowhere else in the run, so no setup runs into it (ADR 0019, 2026-11-03).
                    $restart = Invoke-DemoT4PendingRestart -Config $Config
                    if ($null -ne $restart) {
                        $results.Add($restart)
                    }
                    $enable = Enable-DemoT4Workload -Config $Config -PrincipalId ([string](Get-DemoMemberValue -InputObject $group -Name 'evidence').principalId) -Confirm:$false
                    if ($enable.status -in 'Fail', 'Manual action required' -and -not $enable.remediation) {
                        $enable.remediation = 'Fix the cause, then run deploy.ps1 -FromStage T4.'
                    }
                    $results.Add($enable)
                }
                'T1/T5' {
                    # T5 (2026-11-18, ADR 0027): the Cosmos DB account's checks, then the runner's warmup through T1, which
                    # proves T1's identity reads and writes it with the data-plane role the template assigned. A T5 failure
                    # is reported, and keeps the run from DONE (HUB.ESTATE.T5, METRICS.T5), but doesn't stop T1's track, so
                    # T1 to T4 still get their activity and checks.
                    if (-not (Test-DemoT5Enabled -Config $Config)) {
                        if ([string]$Config['t5LeftOut']) {
                            # Left out of this run because Azure didn't create its account (review, 2026-11-19): T5's row says
                            # why; DEPLOY.T5 has the fix.
                            & $note 'T5.ACCOUNT' 'T5' 'Warning' ('T5 is left out of this run: Azure didn''t create its account ({0}). DEPLOY.T5 says what to do.' -f ([string]$Config['t5LeftOut']).TrimEnd('.'))
                        }
                        else {
                            & $note 'T5.ACCOUNT' 'T5' 'Not selected' 'T5 is off in this configuration (t5Enabled is false).'
                        }
                        break
                    }
                    # The container exists only during a session (2026-11-19): the template creates it, but a resumed run skips
                    # the template, and a stop since may have deleted it, so it's made sure of before the checks and the warmup.
                    $results.Add((New-DemoT5Container -Config $Config -CheckId 'DEPLOY.T5.CONTAINER' -Confirm:$false))
                    $checks = @(Test-DemoT5 -Config $Config)
                    & $addAll $checks
                    if (& $hasStatus $checks 'Fail') {
                        & $note 'WORKLOAD.T5.WARMUP' 'T5' 'Not selected' 'T5''s account checks failed (above), so T1''s access to it wasn''t tried.'
                        break
                    }
                    $current = Get-DemoDeploymentState -Config $Config
                    if (-not ($current.RunnerSha256 -and 'sqlvm01' -in $current.RunnerSentTo)) {
                        & $note 'WORKLOAD.T5.WARMUP' 'T5' 'Not selected' 'No workload runner was deployed to T1 (-SkipRunner), so T1''s access to T5 wasn''t tried.'
                        break
                    }
                    # Through T1's subnet's service endpoint (2026-11-21), the warmup waits for its virtual network rule too.
                    $viaRule = [string](Get-DemoMemberValue -InputObject (@($checks | Where-Object { $null -ne $_ -and [string]$_.checkId -eq 'T5.NETWORK' }) | Select-Object -First 1 | ForEach-Object { $_.evidence }) -Name 'path') -eq 'ServiceEndpoint'
                    $results.Add((Invoke-DemoT5WarmUp -Config $Config -WaitMinutes ([int](& $option 'T5AccessWaitMinutes' 10)) -ServiceEndpoint:$viaRule))
                }
                'T1/Activity' {
                    $current = Get-DemoDeploymentState -Config $Config
                    $skip = if ($current.RunnerSha256) { '' } else { 'No workload runner was deployed (-SkipRunner).' }
                    foreach ($target in @('T1', 'T3') + @(if (Test-DemoT4Enabled -Config $Config) { 'T4' }) + @(if (Test-DemoT5Enabled -Config $Config) { 'T5' })) {
                        $results.Add((Set-DemoTargetProfile -Config $Config -Target $target -ProfileName $activityProfile.Interim -CheckPrefix 'DEPLOY' -SkipReason $skip -RequestedBy 'deploy' -SwitchTo $switchTo))
                    }
                }
                'T1/Monitoring' {
                    # Live (2026-10-30): a plugin that reports NotRunning rarely starts by itself, and the agent's restart
                    # brings it back, so the wait gives it only a short grace (3 minutes when the flag was set before this
                    # run, 5 when this run merged it), counted in elapsed time, with a console line and the status page
                    # saying so; once the restart has run, T1.SQLVM.MONITORING is read again, and a Fail there (uploads that
                    # fail, for example) stops the step with its own cause (Invoke-DemoSqlVmMonitoringWait).
                    $monitoring = @(Invoke-DemoSqlVmMonitoringWait -Config $Config -WaitMinutes ([int](& $option 'MonitoringWaitMinutes' 20)) -JustMerged:$monitoringMerged -ProgressPath $progress)
                    & $addAll $monitoring
                    # A repair of the SqlIaasExtension, when there was one, comes first (2026-11-16).
                    if (@($monitoring | Where-Object { [string]$_.status -eq 'Fail' }).Count -gt 0) {
                        $outcome = 'Fail'
                    }
                }
                'T1/Telemetry' {
                    $targets = if ('T3' -in $done) { @('T1', 'T3') } else { @('T1') }
                    if (-not (& $telemetry $targets 'T1.Telemetry')) {
                        $outcome = 'Fail'
                    }
                }
                'T2/Restore' {
                    $source = [string](& $option 'T2Source' '')
                    if ($source -notin 'golden', 'existing-golden') {
                        # A host built from the image may be a golden snapshot's source, air-gapped by the capture.
                        $sourceRelease = if ($source -eq 'existing-build') { Invoke-DemoGoldenSourceRelease -Config $Config } else { $null }
                        if ($null -ne $sourceRelease) {
                            $results.Add($sourceRelease)
                            if ($sourceRelease.status -eq 'Fail') {
                                $outcome = 'Fail'
                            }
                            break
                        }
                        & $note 'DEPLOY.T2.RESTORE' 'T2' 'Not selected' 'archost01 is built from the image (PREFLIGHT.T2.SOURCE), so there''s nothing to restore.'
                        break
                    }
                    $agentSeconds = Wait-DemoVmAgentReady -SubscriptionId ([string]$Config['subscriptionId']) -ResourceGroupName (Get-DemoResourceGroupName -Config $Config) -VmName 'archost01' -TimeoutMinutes 20
                    if ($source -eq 'golden') {
                        # A new host restored from a snapshot: passwords first (guardrail 5).
                        $password = Set-DemoVmLocalPassword -Config $Config -VmName 'archost01' -Rotate -Confirm:$false
                        $results.Add($password)
                        # A Warning: the password is set, and the Windows PowerShell log that recorded it was cleared (Phase 26f).
                        if ($password.status -notin 'Pass', 'Warning') {
                            $outcome = 'Fail'
                            break
                        }
                    }
                    # archost01's bundle and runner travel in their own Run Commands while the Release runs; they
                    # put nothing on the network, and the Artifacts step sends whatever didn't arrive (ADR 0018). No
                    # extension wait or watchdog meanwhile: a restart would interrupt the Release (review finding 6).
                    $alongside = if ('Artifacts' -in $Step) { { & $send 'archost01' $true } } else { $null }
                    $release = Invoke-DemoGoldenGuestAction -Config $Config -Action 'Release' -TimeoutSeconds 3600 -WhileRunning $alongside
                    if ([string](Get-DemoMemberValue -InputObject $release -Name 'WhileRunningError')) {
                        Write-DemoLog -Level Warning -Message ('Track T2: archost01''s artifacts didn''t all arrive during the Release; the Artifacts step sends them: {0}' -f $release.WhileRunningError)
                    }
                    $data = $release.Data
                    $evidence = [ordered]@{
                        agentReadySeconds    = $agentSeconds
                        seconds              = $release.Seconds
                        role                 = [string](Get-DemoMemberValue -InputObject $data -Name 'role')
                        captured             = Get-DemoMemberValue -InputObject $data -Name 'captured'
                        agentBefore          = Get-DemoMemberValue -InputObject $data -Name 'agentBefore'
                        reset                = Get-DemoMemberValue -InputObject $data -Name 'reset'
                        resetDecision        = [string](Get-DemoMemberValue -InputObject $data -Name 'resetDecision')
                        sqlService           = [string](Get-DemoMemberValue -InputObject $data -Name 'sqlService')
                        sqlEdition           = [string](Get-DemoMemberValue -InputObject $data -Name 'sqlEdition')
                        sqlWait              = Get-DemoMemberValue -InputObject $data -Name 'sqlWait'
                        guestBootSeconds     = Get-DemoMemberValue -InputObject $data -Name 'guestBootSeconds'
                        guestPassword        = [string](Get-DemoMemberValue -InputObject $data -Name 'guestPassword')
                        guestState           = [string](Get-DemoMemberValue -InputObject $data -Name 'guestState')
                        adapter              = Get-DemoMemberValue -InputObject $data -Name 'adapter'
                        artifactsAlongside   = ($null -ne $alongside)
                        beforeTemplateFinish = $earlyRestore
                    }
                    if (-not $release.Succeeded) {
                        & $note 'DEPLOY.T2.RESTORE' 'T2' 'Fail' ('archost01''s guest wasn''t released: {0}' -f $release.Error) 'Read the error, fix the cause, and run deploy.ps1 -FromStage Artifacts; the release is safe to run again.' $evidence
                        $outcome = 'Fail'
                        break
                    }
                    $resetText = switch ($(if ($evidence['resetDecision'] -eq 'IdentityUnknown') { 'IdentityUnknown' } else { [string]$evidence['reset'] })) {
                        'IdentityUnknown' { 'the guest''s Arc agent named no resource while air-gapped, so its identity was reset locally anyway' }
                        'SkippedNoIdentity' { 'the guest''s Arc agent held no identity, so there was nothing to reset' }
                        'SkippedOtherIdentity' { 'the guest''s Arc agent named another identity, not the captured one, so it wasn''t reset' }
                        default { 'the guest''s Arc identity was reset locally' }
                    }
                    # A copy that an earlier run released returns no reset, edition, or rotation: the Release only reconnected it.
                    $releasedEarlier = $evidence['role'] -eq 'Copy' -and [string]::IsNullOrEmpty([string]$evidence['reset'])
                    $message = if ($releasedEarlier) { 'archost01 is a copy of the golden snapshot that an earlier run released; its guest is on its network and starts with the host.' } elseif ($evidence['role'] -eq 'Copy') { 'archost01 is a copy of the golden snapshot: {0}, SQL Server runs {1}, the guest''s password was rotated, and the guest is back on its network.' -f $resetText, $evidence['sqlEdition'] } elseif ($evidence['captured']) { 'archost01 is the host the snapshot was taken from: its guest is reconnected and starts with the host again.' } else { 'archost01 has no capture record: nothing to release.' }
                    & $note 'DEPLOY.T2.RESTORE' 'T2' 'Pass' $message '' $evidence
                    # A copy that this Release just released runs no bootstrap generation until its loader starts one, so
                    # the record goes (review follow-up). One that an earlier run released keeps it: that run's loader may
                    # have started a generation since.
                    if ($evidence['role'] -eq 'Copy' -and -not $releasedEarlier) {
                        & $recordT2Build ''
                    }
                }
                'T2/Artifacts' {
                    & $send 'archost01'
                }
                'T2/Bootstraps' {
                    if (-not (& $load 'archost01' 'host')) {
                        $outcome = 'Fail'
                    }
                }
                'T2/T2' {
                    # 2026-11-17: this step's Run Commands (the host's health, Arc onboarding) need archost01's VM agent. A host
                    # that runs with its agent down gets the same wait and watchdog as the steps before it (Invoke-DemoVmSettle),
                    # which recover it or lead to its rebuild; a host whose agent is Ready goes on at once, as before.
                    if ((Get-DemoHostVmName -Config $Config) -eq 'archost01') {
                        $gate = Get-DemoVmRestartState -SubscriptionId ([string]$Config['subscriptionId']) -ResourceGroupName (Get-DemoResourceGroupName -Config $Config) -VmName 'archost01'
                        if ($gate.Read -and $gate.Power -eq 'PowerState/running' -and $gate.Agent -ne 'Ready' -and -not (& $settle 'archost01' 'T2.HostBuild')) {
                            $outcome = 'Fail'
                            break
                        }
                    }
                    $source = [string](& $option 'T2Source' '')
                    $golden = $source -in 'golden', 'existing-golden'
                    $waiting = -not $golden -and [bool](& $option 'WaitForT2' $false)
                    $arcArguments = @{ Config = $Config; WaitMinutes = [int](& $option 'ArcWaitMinutes' 45); Confirm = $false }
                    if ($golden) {
                        $arcArguments['Force'] = $true
                    }
                    elseif ($waiting) {
                        # Phase 28: wait for the build (bounded by T2WaitMinutes) with progress; then configure-arc's sequence
                        # waits for the host to finish.
                        $t2Deadline = [DateTime]::UtcNow.AddMinutes([int](& $option 'T2WaitMinutes' 180))
                        # 2026-11-09: a report from the bundle before this run's doesn't end the wait, and a rebuilt guest is
                        # followed up while it waits (Wait-DemoT2HostBuild).
                        $sent = Get-DemoDeploymentState -Config $Config
                        $bundlePrefix = if ([string]$sent.BundleSha256 -and 'archost01' -in @($sent.BundleSentTo)) { ([string]$sent.BundleSha256).Substring(0, [System.Math]::Min(12, ([string]$sent.BundleSha256).Length)) } else { '' }
                        $build = Wait-DemoT2HostBuild -Config $Config -DeadlineUtc $t2Deadline -ProgressPath $progress -PollSeconds ([int](& $option 'HostPollSeconds' 300)) -StartedUtc $(if ($null -ne $hostBuildFromUtc) { $hostBuildFromUtc } else { $firstStepUtc }) -BundlePrefix $bundlePrefix
                        # Results is always an array (Wait-DemoT2HostBuild); Get-DemoMemberValue would return it whole, so an
                        # empty one became one item, an empty array, whose checkId threw under strict mode (live, 2026-11-09).
                        & $addAll @($build.Results)
                        if ($build.Failed) {
                            Set-DemoProgressStep -Path $progress -Id 'T2.HostBuild' -State 'Failed' -Status 'Fail' -Message ([string](Get-DemoMemberValue -InputObject $build.Health -Name 'message'))
                            & $note 'DEPLOY.T2.HOST' 'T2' 'Fail' ('archost01 failed at step {0}: {1}' -f [string](Get-DemoMemberValue -InputObject $build.Health -Name 'currentStep'), [string](Get-DemoMemberValue -InputObject $build.Health -Name 'message')) 'Read archost01''s health (Get-DemoVmHealth -VmName archost01 -View Full) and C:\ProgramData\DbHubDemo\logs on it, fix the cause, then run ./scripts/deploy.ps1 -FromStage Artifacts: a failed step is tried again only in a new bootstrap generation, which that starts (a plain rerun resumes and finds the same step failed, unless your fix changed the bootstrap bundle, which a plain rerun then sends again, starting one too).'
                            $outcome = 'Fail'
                            break
                        }
                        if ($build.TimedOut) {
                            if ([bool](Get-DemoMemberValue -InputObject $build -Name 'Full')) {
                                # 2026-11-13 live finding: no room for a fresh Run Command name for 15 minutes.
                                Set-DemoProgressStep -Path $progress -Id 'T2.HostBuild' -State 'Action needed' -Status 'Manual action required' -Message 'archost01''s health couldn''t be read for 15 minutes: Azure keeps its Run Commands in Deleting, close to its limit of 25 (DEPLOY.RUNCOMMAND.STUCK_ARCHOST01).'
                                & $note 'DEPLOY.T2.WAIT' 'T2' 'Manual action required' ('archost01''s health couldn''t be read for 15 minutes, because Azure keeps its Run Commands in Deleting, close to its limit of 25 managed Run Commands (DEPLOY.RUNCOMMAND.STUCK_ARCHOST01). The guest build goes on in the background; it last reported step {0}.' -f [string](Get-DemoMemberValue -InputObject $build.Health -Name 'currentStep')) 'Run ./scripts/deploy.ps1 again in about 30 minutes: Azure deletes them on its own, and ./scripts/status.ps1 lists the ones that stay (STATUS.RUNCOMMANDS), with the command that deletes each.'
                                $outcome = 'Open'
                                break
                            }
                            Set-DemoProgressStep -Path $progress -Id 'T2.HostBuild' -State 'Action needed' -Status 'Manual action required' -Message 'The build didn''t finish within the wait.'
                            & $note 'DEPLOY.T2.WAIT' 'T2' 'Manual action required' ('archost01''s guest build didn''t finish within {0} minutes (it reports step {1}); it goes on in the background.' -f [int](& $option 'T2WaitMinutes' 180), [string](Get-DemoMemberValue -InputObject $build.Health -Name 'currentStep')) 'Run ./scripts/deploy.ps1 again (or ./scripts/deploy.ps1 -FromStage T2): it waits for T2 again and continues. A slow first build is in docs/troubleshooting.md (A first run that''s slow or doesn''t finish).'
                            $outcome = 'Open'
                            break
                        }
                        # 2026-11-13 live finding: health reads that ran under a fresh name, because Azure kept their own in
                        # Deleting, make this row a Warning that says so.
                        $hostStuck = @(Get-DemoRunCommandStuckResult -Clear)
                        & $addAll $hostStuck
                        $builtText = if ([bool](Get-DemoMemberValue -InputObject $build -Name 'Rebuilt')) { 'The host made T2 again from Arc Jumpstart''s image (DEPLOY.T2.REBUILD says why).' } else { 'The host and its guest are built.' }
                        Set-DemoProgressStep -Path $progress -Id 'T2.HostBuild' -State 'Done' -Status $(if ($hostStuck.Count -gt 0) { 'Warning' } else { 'Pass' }) -Message $(if ($hostStuck.Count -gt 0) { '{0} {1}' -f $builtText, [string]$hostStuck[0].message } else { $builtText })
                        # 2026-11-09: a host that kept its existing finished guest in its own mode says so, and its setup is
                        # done; no guest waits for a person (the guided stop is retired).
                        if ([bool](Get-DemoMemberValue -InputObject $build.Health -Name 'modeAdopted')) {
                            $modeResult = Get-DemoT2ModeResult -Health $build.Health
                            if ($null -ne $modeResult) {
                                $results.Add($modeResult)
                                Write-DemoLog -Message ('T2: {0}' -f $modeResult.message)
                            }
                        }
                        Update-DemoT2InstallModeRecord -Config $Config -Health $build.Health -State $sent -Confirm:$false
                        $left = [int][System.Math]::Max(30, ($t2Deadline - [DateTime]::UtcNow).TotalMinutes)
                        $arcArguments['WaitForHostMinutes'] = [System.Math]::Min(360, $left)
                        Set-DemoProgressStep -Path $progress -Id 'T2.SignInCleanup' -State 'Running' -Message 'archost01 removes the sign-in data setup and Arc onboarding leave, then configures and seeds the database; deploy.ps1''s own check after the onboarding waits for that pass, so the two never sweep arcsql01 at the same time.'
                    }
                    else {
                        $arcArguments['WaitForHostMinutes'] = 0
                    }
                    Set-DemoProgressStep -Path $progress -Id 'T2.Monitoring' -State 'Running' -Message 'Arc onboarding, the Azure extension for SQL Server, PAYG, monitoring, and migration assessment.'
                    $plainKey = [string]$env:DBHUB_SQL_PRODUCT_KEY
                    $secureKey = $null
                    if ($plainKey) {
                        Remove-Item -LiteralPath 'Env:DBHUB_SQL_PRODUCT_KEY' -ErrorAction SilentlyContinue
                        Register-DemoSecret -Value $plainKey.Trim()
                        $secureKey = [System.Security.SecureString]::new()
                        foreach ($character in $plainKey.Trim().ToCharArray()) {
                            $secureKey.AppendChar($character)
                        }
                        $secureKey.MakeReadOnly()
                        $plainKey = $null
                        $arcArguments['ProductKey'] = $secureKey
                    }
                    try {
                        $arc = @(Invoke-DemoArcConfiguration @arcArguments)
                    }
                    finally {
                        if ($null -ne $secureKey) {
                            $secureKey.Dispose()
                        }
                    }
                    & $addAll $arc
                    # Its Run Commands that ran under a fresh name (2026-11-13 live finding) show on the onboarding's row.
                    $arcStuck = @(Get-DemoRunCommandStuckResult -Clear)
                    & $addAll $arcStuck
                    # A guest restart that cleared a broken PowerShell Direct channel during onboarding (issue #65), its sign-in
                    # data sweep's included (2026-11-19).
                    & $reportGuestRestart $null
                    $onboarding = @($arc | Where-Object { [string]$_.checkId -in 'T2.ARC.ONBOARDING', 'T2.ARC.CONNECTED' })
                    if ($onboarding.Count -gt 0) {
                        & $partDone 'T2.ArcOnboarding' @($onboarding + $arcStuck)
                    }
                    # The sign-in data check after the onboarding says on its own row what failed (2026-11-19, dbhubfn: the row
                    # kept its Running text, and the guest's error was dropped), in the build path and the golden one.
                    $sweepRecord = Get-DemoMemberValue -InputObject (Get-DemoMemberValue -InputObject ($arc | Where-Object { [string]$_.checkId -eq 'T2.ARC.ONBOARDING' } | Select-Object -First 1) -Name 'evidence') -Name 'signInData'
                    $sweepStatus = [string](Get-DemoMemberValue -InputObject $sweepRecord -Name 'status')
                    if ($sweepStatus -eq 'Fail') {
                        Set-DemoProgressStep -Path $progress -Id 'T2.SignInCleanup' -State 'Failed' -Status 'Fail' -Message ('The sign-in data check after the Arc onboarding: {0} ./scripts/deploy.ps1 runs it again.' -f [string](Get-DemoMemberValue -InputObject $sweepRecord -Name 'message'))
                    }
                    elseif ($sweepStatus -eq 'Manual action required') {
                        Set-DemoProgressStep -Path $progress -Id 'T2.SignInCleanup' -State 'Action needed' -Status 'Manual action required' -Message ('The sign-in data check after the Arc onboarding: {0}' -f [string](Get-DemoMemberValue -InputObject $sweepRecord -Name 'message'))
                    }
                    # The migration assessment is optional (2026-11-18 review): its result never ends T2's track.
                    if (& $hasStatus @($arc | Where-Object { [string]$_.checkId -ne 'T2.ARC.MIGRATIONASSESSMENT' }) 'Fail') {
                        $outcome = 'Fail'
                        break
                    }
                    $connected = @($arc | Where-Object { [string]$_.checkId -eq 'T2.ARC.CONNECTED' -and $_.status -eq 'Pass' }).Count -gt 0
                    if ((& $hasStatus $arc 'Manual action required') -or -not $connected) {
                        if (-not $golden -and -not [bool](& $option 'WaitForT2' $false)) {
                            & $note 'DEPLOY.T2.BACKGROUND' 'T2' 'Manual action required' 'archost01 builds its guest in the background (-NoWaitForT2, or a run in CI); T1, T3, T4, and Fabric didn''t wait for it.' 'Run ./scripts/deploy.ps1 again in about an hour, without -NoWaitForT2: it waits for T2, guides you through its one step in PaygWizard mode, and finishes it. ./scripts/status.ps1 shows where the host is.'
                            Set-DemoProgressStep -Path $progress -Id 'T2.Monitoring' -State 'Skipped' -Message 'T2 builds in the background; a later ./scripts/deploy.ps1 finishes it.'
                            $outcome = 'Background'
                        }
                        else {
                            Set-DemoProgressStep -Path $progress -Id 'T2.Monitoring' -State 'Action needed' -Status 'Manual action required' -Message ((@($arc | Where-Object { [string]$_.status -eq 'Manual action required' } | Select-Object -First 1 | ForEach-Object { [string]$_.message })) -join '')
                            $outcome = 'Open'
                        }
                        break
                    }
                    & $partDone 'T2.Monitoring' @($arc | Where-Object { [string]$_.checkId -in 'T2.ARC.CONFIGURATION', 'T2.ARC.SQLINSTANCE', 'T2.ARC.MONITORING', 'T2.ARC.SQLEXTENSION', 'T2.ARC.MIGRATIONASSESSMENT' })
                    # The guest is built, set up, onboarded, and monitored: its bootstrap generation's record goes (review follow-up).
                    & $recordT2Build ''
                    if (-not $golden) {
                        Set-DemoProgressStep -Path $progress -Id 'T2.SignInCleanup' -State 'Done' -Message 'Done: no sign-in data is left in the guest or on the host.'
                    }
                    $current = Get-DemoDeploymentState -Config $Config
                    $skip = if (-not $current.RunnerSha256 -or 'archost01' -notin $current.RunnerSentTo) { 'T2 has no workload runner (-SkipRunner, or it wasn''t sent to archost01).' } else { '' }
                    if (-not $skip) {
                        # The host installs T2's runner in its last step, after onboarding, so the Arc checks above can
                        # pass while that step fails (live, 2026-10-27: setup --target T2 failed, and the track said
                        # Pass). Like T1, the track waits for the host's own verdict before it sets T2's profile.
                        $minutes = [int](& $option 'T2ReadyMinutes' 30)
                        $wait = Wait-DemoVmHealthState -Config $Config -VmName 'archost01' -State @('Ready', 'Failed', 'ManualActionRequired') -MaxPolls ([System.Math]::Max(1, $minutes)) -PollSeconds 60
                        $state = [string](Get-DemoMemberValue -InputObject $wait.Health -Name 'state')
                        $message = [string](Get-DemoMemberValue -InputObject $wait.Health -Name 'message')
                        # A restart the host's own bootstrap made, or one from earlier in this run (issue #65).
                        & $reportGuestRestart $wait.Health
                        if ($state -eq 'Ready') {
                            & $note 'DEPLOY.T2.READY' 'T2' 'Pass' ('T2''s host is Ready: {0}' -f $message)
                        }
                        elseif ($state -eq 'Failed') {
                            & $note 'DEPLOY.T2.READY' 'T2' 'Fail' ('T2''s host failed: {0}' -f $message) 'Read C:\ProgramData\DbHubDemo\logs on archost01 (Get-DemoVmHealth -VmName archost01 -View Full), fix the cause, then run deploy.ps1 -FromStage Artifacts.'
                            $outcome = 'Fail'
                            break
                        }
                        else {
                            $why = if ([bool](Get-DemoMemberValue -InputObject $wait -Name 'Full')) { 'its health couldn''t be read for 15 minutes, because Azure keeps archost01''s Run Commands in Deleting (DEPLOY.RUNCOMMAND.STUCK_ARCHOST01)' } else { 'state {0}: {1}' -f $state, $message }
                            & $note 'DEPLOY.T2.READY' 'T2' 'Warning' ('T2''s host isn''t Ready after {0} minutes ({1}); its profile is set anyway.' -f $minutes, $why) 'Follow it with ./scripts/status.ps1, and run deploy.ps1 -Resume if a step stays failed.'
                        }
                    }
                    # T2's first migration assessment (2026-11-18 live finding): right after it's turned on, Azure refuses a
                    # run until the Azure extension for SQL Server has the setting, and a try minutes later is taken. When
                    # this run's row says none started, the track tries again now, every 2 minutes for at most
                    # T2AssessmentRetryMinutes (10), and the new row replaces the old one, on the status page too.
                    $assessmentRows = @($arc | Where-Object { Test-DemoArcMigrationAssessmentRetry -Result $_ })
                    if ($assessmentRows.Count -gt 0) {
                        $later = Invoke-DemoArcMigrationAssessmentRetry -Config $Config -WaitMinutes ([int](& $option 'T2AssessmentRetryMinutes' 10))
                        $at = $results.IndexOf($assessmentRows[0])
                        if ($null -ne $later -and $at -ge 0) {
                            $results[$at] = $later
                            $arc = @($arc | ForEach-Object { if ([object]::ReferenceEquals($_, $assessmentRows[0])) { $later } else { $_ } })
                            & $partDone 'T2.Monitoring' @($arc | Where-Object { [string]$_.checkId -in 'T2.ARC.CONFIGURATION', 'T2.ARC.SQLINSTANCE', 'T2.ARC.MONITORING', 'T2.ARC.SQLEXTENSION', 'T2.ARC.MIGRATIONASSESSMENT' })
                        }
                    }
                    $results.Add((Set-DemoTargetProfile -Config $Config -Target 'T2' -ProfileName $activityProfile.Interim -CheckPrefix 'DEPLOY' -SkipReason $skip -RequestedBy 'deploy' -SwitchTo $switchTo))
                    # A restart T2's relay made to set the profile (issue #65).
                    & $reportGuestRestart $null
                }
                'T2/Telemetry' {
                    if (-not (& $telemetry @('T2') 'T2.Telemetry')) {
                        $outcome = 'Fail'
                    }
                }
                'T4/Server' {
                    $checks = @(Test-DemoT4 -Config $Config)
                    & $addAll $checks
                    # 2026-11-09 (user-directed): T4's row says an automatic size change too, with what was tried and refused,
                    # what was deployed, and both monthly estimates (DEPLOY.T4.FALLBACK's notice); a Warning, never a block.
                    $sizeNotice = [string](& $option 'T4Notice' '')
                    if ($sizeNotice) {
                        & $note 'T4.SIZE' 'T4' 'Warning' $sizeNotice 'Nothing to do: later runs keep this size. DEPLOY.T4.FALLBACK says how to change it.'
                    }
                    if (& $hasStatus $checks 'Fail') {
                        $outcome = 'Fail'
                    }
                }
                'T4/Replica' {
                    # T4's read replica (2026-11-13, ADR 0025): created for each session, here for the deployment's own,
                    # after T1's T4 step restarted T4 for max_connections (the replica inherits it, and a hot standby needs at
                    # least the primary's value in effect), so it waits for that restart. It never fails the track: a replica
                    # Azure refuses every size of is DEPLOY.T4.REPLICA's Fail, with the fix, and the run ends NOT DONE.
                    if (-not (Test-DemoT4Enabled -Config $Config)) {
                        & $note 'DEPLOY.T4.REPLICA' 'T4' 'Not selected' 'T4 isn''t deployed in this run (DEPLOY.T4.SKU says why), so it has no read replica.'
                        break
                    }
                    $recordReplica = { param([System.Collections.IDictionary] $Values) if ($recordState) { Set-DemoDeploymentStateLocked -Config $Config -Value $Values -Confirm:$false } }
                    $replicaResults = @(Invoke-DemoT4ReplicaCreate -Config $Config -CheckPrefix DEPLOY -WaitForRestartMinutes ([int](& $option 'T4ReplicaRestartWaitMinutes' 90)) -RecordState $recordReplica)
                    & $addAll $replicaResults
                    $created = @($replicaResults | Where-Object { [string]$_.checkId -eq 'DEPLOY.T4.REPLICA' -and [string]$_.status -eq 'Pass' }).Count -gt 0
                    $notSupported = @($replicaResults | Where-Object { [string]$_.status -eq 'Not supported' }).Count -gt 0
                    if ($recordState -and ($created -or $notSupported)) {
                        # The environment has the replica's lifecycle from now on (DbHubT4Replica Session): start-demo.ps1
                        # creates it, stop-demo.ps1 deletes it, and status.ps1 reports it. Not after a creation that failed
                        # (live, 2026-11-13): then a resume runs this step again (Resolve-DemoTrackPlan), on T4's row.
                        try {
                            Set-DemoDeploymentStateLocked -Config $Config -Value @{ T4Replica = [string](Get-DemoT4ReplicaSetting)['recordValue'] } -Confirm:$false
                        }
                        catch {
                            & $note 'DEPLOY.T4.REPLICA.RECORD' 'T4' 'Warning' ('The replica''s record (DbHubT4Replica) wasn''t set on the resource group: {0}' -f (Protect-DemoText -Text $_.Exception.Message)) 'Run ./scripts/deploy.ps1 again.'
                        }
                    }
                    # A size change's notice (DEPLOY.T4.REPLICA.FALLBACK, a Warning) is the row's message on the status page, as
                    # T4's own is (2026-11-09): the step's first result that isn't a Pass.
                    if ($created) {
                        $results.Add((Test-DemoT4ReplicaServer -Config $Config))
                        $results.Add((Test-DemoT4ReplicaEstate -Config $Config -WaitMinutes 5))
                        $results.Add((Test-DemoT4ReplicaMetricFlow -Config $Config -WaitMinutes ([int](& $option 'TelemetryWaitMinutes' 15))))
                    }
                    elseif ($notSupported) {
                        foreach ($requirement in 'HUB.ESTATE.T4.REPLICA', 'METRICS.T4.REPLICA') {
                            $results.Add((New-DemoT4ReplicaNotSupportedResult -CheckId $requirement -T4SkuName ([string](Get-DemoT4ReplicaSupport -T4State (Get-DemoT4State -Config $Config)).SkuName)))
                        }
                    }
                }
                'T4/Telemetry' {
                    if (-not (Test-DemoT4Enabled -Config $Config)) {
                        # T4 isn't deployed in this run: Azure refused every size its fallback tries (DEPLOY.T4.SKU says why).
                        & $note 'METRICS.T4' 'T4' 'Not selected' 'T4 isn''t deployed in this run (DEPLOY.T4.SKU says why), so it has no metrics.'
                        break
                    }
                    $current = Get-DemoT4State -Config $Config
                    $metrics = Test-DemoT4MetricFlow -Config $Config -ServerId $current.Names.ServerId -State $current.State -WaitMinutes ([int](& $option 'TelemetryWaitMinutes' 15))
                    $results.Add($metrics)
                    if ($metrics.status -eq 'Pass') {
                        $ready['T4'] = [DateTime]::UtcNow.ToString('o', [System.Globalization.CultureInfo]::InvariantCulture)
                    }
                    elseif ($metrics.status -eq 'Fail') {
                        $outcome = 'Fail'
                    }
                }
                'Fabric/Fabric' {
                    $import = [bool](& $option 'ImportNotebooks' $false) -or [bool](Get-DemoMemberValue -InputObject $Config['fabric'] -Name 'importNotebooks')
                    $fabricConfigPath = [string](& $option 'ConfigPath' '')
                    # What this step publishes, recorded once all of it is in the workspace (2026-11-16), so a later resume
                    # publishes it again when the scripts have other content (Get-DemoFabricContentReopen).
                    $fabricContent = Get-DemoFabricContentSha256
                    Set-DemoProgressStep -Path $progress -Id 'Fabric.Items' -State 'Running' -Message ''
                    # #68: a first deployment's first history run waits up to HistoryRunWaitMinutes while a busy capacity
                    # keeps it queued, on the status page; one still queued then is followed after the history model's step.
                    $historyWait = [int](& $option 'HistoryRunWaitMinutes' 45)
                    $historyFollow = [int](& $option 'HistoryFollowMinutes' 45)
                    $fabric = @(Invoke-DemoFabricStage -Config $Config -ConfigPath $fabricConfigPath -ImportNotebooks:$import -KeepEditedNotebooks -ImportDashboard:([bool](& $option 'ImportDashboard' $true)) -SkipHubChecks -HistoryRunWaitMinutes $historyWait -ProgressPath $progress)
                    # A first history run that didn't complete is never a Fail: the history snapshot at the run's end runs it again.
                    $firstRun = Get-DemoHistoryFirstRun -Result $fabric
                    Set-DemoHistoryFirstRunWarning -FirstRun $firstRun
                    & $addAll $fabric
                    & $partDone 'Fabric.Items' $fabric
                    # F35 (i): the history's kept values, worked out through Livy with this checkout's code before the model's
                    # step, which deploys the form of Snapshot Value that the step's own answer allows (Get-DemoKeptValueForm).
                    # Never a Fail, and never in DONE's way: a step that can't run leaves the model on the release's form.
                    $keptValue = Invoke-DemoHistoryKeptValue -Config $Config -CheckId 'DEPLOY.FABRIC.KEPTVALUE' -TimeoutMinutes ([int](& $option 'KeptValueMinutes' 30)) -ProgressPath $progress -ProgressId 'Fabric.KeptValues' -RunAgain $script:KeptValueTrackRunAgain -DecidesModelForm
                    & $addAll @($keptValue)
                    # F35, design A: while the model goes out in the release's form although this checkout has the kept one,
                    # this step's content isn't recorded as published, so the next deploy.ps1, a resume included, runs it
                    # again; this run's end deploys the kept form once it has worked out every row (Test-DemoKeptFormPending).
                    $keptFormPending = Test-DemoKeptFormPending -Result $keptValue
                    # The history semantic model and report (Phase 19), then the Insights app.
                    Set-DemoProgressStep -Path $progress -Id 'Fabric.Report' -State 'Running' -Message ''
                    $powerBI = @(Invoke-DemoPowerBIStage -Config $Config -ConfigPath $fabricConfigPath -SnapshotValueForm (Get-DemoKeptValueForm -Result $keptValue))
                    # Its refresh found no tables while the first history run hadn't completed: a Warning that says what fills
                    # the model (#68). With the run still queued or running, it's followed now, and the model's step runs again
                    # once it completes, before the Insights app, whose checks read the model.
                    $refreshWaiting = Set-DemoHistoryRefreshWaiting -Result $powerBI -FirstRun $firstRun -WaitMinutes $historyWait -FollowMinutes $historyFollow
                    & $addAll $powerBI
                    # Or the model left the Incident RCA's tables out while the run that creates them (an update's first run of
                    # this release's notebook; ADR 0031) was still queued or running: the model's step runs again once it completes.
                    # The history's tables added since 2026-12-09 (FABRIC.SEMANTICMODEL.HISTORY) the same way.
                    $rcaWaiting = @($powerBI | Where-Object { $null -ne $_ -and [string]$_.checkId -in 'FABRIC.SEMANTICMODEL.RCA', 'FABRIC.SEMANTICMODEL.HISTORY' -and [string]$_.status -eq 'Warning' }).Count -gt 0
                    if (($null -ne $refreshWaiting -or $rcaWaiting) -and $null -ne $firstRun -and $firstRun.Pending) {
                        $waitingNote = if ($null -ne $refreshWaiting) { [string]$refreshWaiting.message } else { 'The history model reads the Incident RCA''s tables once NB_DatabaseHub_LiveActivity, still queued or running, creates them.' }
                        Set-DemoProgressStep -Path $progress -Id 'Fabric.Report' -State 'Running' -Message $waitingNote
                        $again = @(Invoke-DemoHistoryFirstRunFollowUp -Config $Config -ConfigPath $fabricConfigPath -FirstRun $firstRun -RefreshWarning $refreshWaiting -FollowMinutes $historyFollow -ProgressPath $progress -SnapshotValueForm (Get-DemoKeptValueForm -Result $keptValue))
                        # The follow-up's model step checked the model's data again, so the first step's "Not selected" data
                        # check, from before the model had tables, goes (the review of #68).
                        if (@($again | Where-Object { $null -ne $_ -and [string]$_.checkId -eq 'FABRIC.SEMANTICMODEL.DATA' }).Count -gt 0) {
                            $staleData = @($powerBI | Where-Object { $null -ne $_ -and [string]$_.checkId -eq 'FABRIC.SEMANTICMODEL.DATA' -and [string]$_.status -eq 'Not selected' })
                            foreach ($item in $staleData) {
                                $null = $results.Remove($item)
                            }
                            $powerBI = @($powerBI | Where-Object { $_ -notin $staleData })
                        }
                        & $addAll $again
                        $powerBI = @($powerBI + $again)
                        & $partDone 'Fabric.Items' $fabric
                    }
                    & $partDone 'Fabric.Report' $powerBI
                    # The Insights app is part of every deployment, and nothing about it stops the track or keeps the run
                    # from DONE (2026-11-05): its records are non-blocking (ConvertTo-DemoInsightsAppRecord), an exception
                    # here becomes one of them, and the track's outcome comes only from the steps above. It gets the
                    # workspace the step above just resolved or created, so it doesn't look it up by name again (live, a
                    # second lookup right after the creation failed). The status page shows its actual reason, as Failed
                    # when it wasn't created, and the console says so at once.
                    $appRecords = @(Invoke-DemoInsightsAppStep -Config $Config -ConfigPath $fabricConfigPath -FabricResult $fabric -ProgressPath $progress)
                    & $addAll $appRecords
                    # Whether its Manage has NB_DatabaseHub_Control, which deploy.ps1 puts in Fabric after the tracks: a resume
                    # deploys the app once more when it hasn't (Get-DemoInsightsAppManageGap, 2026-11-19).
                    $appManageRecord = Get-DemoInsightsAppManageRecord -Result $appRecords
                    if (& $hasStatus @($fabric + $powerBI) 'Fail') {
                        $outcome = 'Fail'
                    }
                    elseif (& $hasStatus @($fabric + $powerBI) 'Manual action required') {
                        # Not finished, so not recorded: the next deploy.ps1 runs this step again once a person has acted (live,
                        # 2026-11-13: a first run that met a paused capacity recorded the step, so no later run created the
                        # workspace). The Insights app's records never count, as above.
                        $outcome = 'Open'
                    }
                    else {
                        # The notebooks, the dashboard, the history model and report, and the app are all this version's.
                        $appSummary = Get-DemoInsightsAppSummary -Result $appRecords
                        if ($null -ne $appSummary -and [string]$appSummary.State -eq 'Done') {
                            $fabricPublished = $fabricContent
                        }
                        if ($keptFormPending) {
                            $fabricPublished = ''
                            $fabricUnpublished = $true
                        }
                    }
                }
                default {
                    throw ('Unknown step {0} of track {1}.' -f $name, $Track)
                }
            }
        }
        catch {
            if (Test-DemoNetworkFailure -Exception $_.Exception) {
                # A network error stopped the step (Invoke-DemoTransientRetry): a rerun resumes here.
                & $note ('DEPLOY.TRACK.{0}' -f $Track.ToUpperInvariant()) $(if ($Track -eq 'Fabric') { 'fabric' } else { $Track }) 'Fail' ('Track {0} stopped at {1}: {2}' -f $Track, $name, (Get-DemoExceptionText -Exception $_.Exception)) ('Run ./scripts/deploy.ps1 again: the track continues at {0}. {1}' -f $name, (Get-DemoNetworkErrorNote)) ([ordered]@{ networkError = $true })
            }
            else {
                & $note ('DEPLOY.TRACK.{0}' -f $Track.ToUpperInvariant()) $(if ($Track -eq 'Fabric') { 'fabric' } else { $Track }) 'Fail' ('Track {0} stopped at {1}: {2}' -f $Track, $name, (Get-DemoExceptionText -Exception $_.Exception)) ('Fix the cause, then run deploy.ps1 -Resume: the track continues at {0}.' -f $name)
            }
            $outcome = 'Fail'
        }
        if ($Track -eq 'T2' -and $name -eq 'T2' -and @($results | Select-Object -Skip $resultsBefore | Where-Object { [string]$_.checkId -eq 'DEPLOY.T2.GUIDEDLEFTOVER' }).Count -eq 0) {
            # Whatever the step reached (-NoWaitForT2, a golden redeploy, a failure), and unless a rebuild's follow-up
            # (Complete-DemoT2GuestRebuild) already did: what an earlier guided stop or session left open goes, so DONE
            # never comes with it (Phase 28 review). Nothing while deploy.ps1 is being stopped.
            try {
                & $addAll @(Clear-DemoGuidedStopLeftover -Config $Config)
            }
            catch {
                & $note 'DEPLOY.T2.GUIDEDLEFTOVER' 'T2' 'Warning' ('What an earlier guided stop left open couldn''t be checked: {0}' -f (Protect-DemoText -Text $_.Exception.Message)) 'Run ./scripts/stop-demo.ps1 -RemoveBastionOnly: it removes Bastion and rotates the host password, and leaves the VMs running.'
            }
        }
        # 2026-11-13 live finding: Run Commands that ran under a fresh name during this step, because Azure kept their own name
        # in Deleting, are a Warning on the step's row and in DONE or NOT DONE (DEPLOY.RUNCOMMAND.STUCK_<VM>).
        & $addAll @(Get-DemoRunCommandStuckResult -Clear)
        $timing[$name] = [int]$watch.Elapsed.TotalSeconds
        # 2026-11-17 (the owner's decision): when archost01's VM agent stayed down through its deallocate and start (the
        # watchdog's agentDead), the host is rebuilt, once per run, and T2's steps run again on the new host.
        if ($outcome -eq 'Fail' -and $Track -eq 'T2' -and -not $shared['HostRebuilt'] -and (Test-DemoT2HostDeadResult -Result @($results | Select-Object -Skip $resultsBefore))) {
            $shared['HostRebuilt'] = $true
            $rebuild = Invoke-DemoT2HostRebuild -Config $Config -Cause ('T2''s {0} step' -f $name) -ProgressPath $progress -Confirm:$false
            if ([bool]$rebuild.Rebuilt) {
                Set-DemoT2HostRebuildSuperseded -Result @($results | Select-Object -Skip $resultsBefore)
                & $addAll @($rebuild.Results)
                foreach ($key in @($shared['Sent'] | Where-Object { $_ -like '*/archost01/*' })) {
                    $null = $shared['Sent'].Remove($key)
                }
                foreach ($key in @($shared['Settled'] | Where-Object { $_ -like 'archost01/*' })) {
                    $null = $shared['Settled'].Remove($key)
                }
                $Context['T2Source'] = 'build'
                $hostBuildFromUtc = [DateTime]::UtcNow
                # From Artifacts to the plan's last step: the new host needs its artifacts, its loader, its build and
                # onboarding, and its telemetry.
                $t2Names = @((Get-DemoTrackStep -Track 'T2').Keys)
                $fromIndex = [array]::IndexOf($t2Names, 'Artifacts')
                $lastIndex = [System.Math]::Max($fromIndex, [array]::IndexOf($t2Names, [string]@($Step)[-1]))
                $again = @(for ($i = $fromIndex; $i -le $lastIndex; $i++) { [string]$t2Names[$i] })
                $queue.Clear()
                $done.Clear()
                foreach ($item in $again) {
                    $queue.Enqueue($item)
                    Set-DemoProgressStep -Path $progress -Id @(Get-DemoProgressStepId -Track 'T2' -Step $item) -State 'Pending' -Message 'Runs again on the rebuilt archost01.'
                }
                Write-DemoLog -Message ('Track T2: {0} run again on the rebuilt archost01.' -f ($again -join ', '))
                continue
            }
            # The rebuild's Fail comes first among the step's results, so the status page's row and the console say it.
            foreach ($item in @(@($rebuild.Results) | Where-Object { $null -ne $_ })) {
                $results.Insert($resultsBefore, $item)
            }
        }
        if (-not $ownProgress -and $stepIds.Count -gt 0) {
            $stepResults = @($results | Select-Object -Skip $resultsBefore)
            $worst = Get-DemoWorstStatus -Status @($stepResults | ForEach-Object { [string]$_.status })
            $stepState = switch ($outcome) { 'Pass' { 'Done' } 'Background' { 'Skipped' } 'Open' { 'Action needed' } default { 'Failed' } }
            $first = @($stepResults | Where-Object { [string]$_.status -notin 'Pass', 'Not selected' } | Select-Object -First 1)
            $stepMessage = if ($first.Count -gt 0) { [string]$first[0].message } else { '{0}Done in {1}.' -f $(if ($stepNote) { $stepNote + ' ' } else { '' }), (Format-DemoProgressDuration -Seconds ([long]$timing[$name])) }
            # T4's rows keep a size change's whole notice (2026-11-09).
            Set-DemoProgressStep -Path $progress -Id $stepIds -State $stepState -Status $worst -Message $stepMessage -MaxLength $(if ($Track -eq 'T4') { 1200 } else { 400 })
        }
        elseif ($ownProgress -and $outcome -eq 'Fail') {
            # A step that reports its own parts ended in an exception: the part still running shows it.
            Update-DemoProgress -Path $progress -Data @{ Ids = $stepIds } -Action {
                param($Model, $Change)
                foreach ($id in $Change['Ids']) {
                    $item = Find-DemoProgressStep -Model $Model -Id $id
                    if ($null -ne $item -and [string]$item['state'] -eq 'Running') {
                        $item['state'] = 'Failed'
                        $item['status'] = 'Fail'
                        $item['endedAt'] = Get-DemoUnixTime
                    }
                }
            }
        }
        if ($outcome -ne 'Pass') {
            if ($outcome -eq 'Fail' -and -not $shared['FailureLogged']) {
                # The console says so at once, not only the status page and the final banner (Phase 28 live finding).
                $stepFailures = @($results | Select-Object -Skip $resultsBefore | Where-Object { [string]$_.status -eq 'Fail' } | Select-Object -First 1)
                $failureLabel = switch ('{0}/{1}' -f $Track, $name) {
                    'T2/T2' { 'T2 build and Arc onboarding' }
                    'Fabric/Fabric' { 'Fabric' }
                    default { if ($stepIds.Count -gt 0) { Get-DemoProgressStepLabel -Id $stepIds[0] } else { $name } }
                }
                Write-DemoLog -Level Warning -Message (Get-DemoStepFailureLine -Label $failureLabel -Message $(if ($stepFailures.Count -gt 0) { [string]$stepFailures[0].message } else { '' }))
            }
            $status = $outcome
            break
        }
        $done.Add($name)
        if ($recordState) {
            try {
                $record = @{ $tagKey = $name }
                if ($fabricPublished) {
                    $record['FabricSha256'] = $fabricPublished
                    $fabricPublished = ''
                }
                elseif ($fabricUnpublished) {
                    # An empty value clears the tag (Set-DemoDeploymentState).
                    $record['FabricSha256'] = ''
                    $fabricUnpublished = $false
                }
                foreach ($key in @($appManageRecord.Keys)) {
                    $record[$key] = $appManageRecord[$key]
                }
                $appManageRecord = @{}
                Set-DemoDeploymentStateLocked -Config $Config -Value $record -Confirm:$false
            }
            catch {
                Write-DemoLog -Level Warning -Message ('Track {0} finished {1}, but its state wasn''t recorded: {2}' -f $Track, $name, $_.Exception.Message)
            }
        }
    }
    $invariant = [System.Globalization.CultureInfo]::InvariantCulture
    return [pscustomobject]@{
        Track        = $Track
        Status       = $status
        Steps        = $done.ToArray()
        Timing       = $timing
        ReadyUtc     = $ready
        StartedUtc   = $startedUtc.ToString('o', $invariant)
        FirstStepUtc = $(if ($null -ne $firstStepUtc) { $firstStepUtc.ToString('o', $invariant) } else { '' })
        EndedUtc     = [DateTime]::UtcNow.ToString('o', $invariant)
        Early        = $early.ToArray()
        Results      = $results.ToArray()
    }
}
