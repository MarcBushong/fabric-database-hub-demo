function Start-DemoDeploymentTrackJob {
    <#
    .SYNOPSIS
    Starts one of deploy.ps1's parallel tracks in its own PowerShell process (a background job), which imports
    DbHubDemo, runs the subscription guard itself, and runs Invoke-DemoDeploymentTrack (ADR 0018). Internal.

    .DESCRIPTION
    deploy.ps1 starts the tracks right after Preflight, so each guard runs while the template deploys; the
    track then waits for the parent's word through the context's HandoffPath (Invoke-DemoDeploymentTrack).
    -DelaySeconds staggers the processes inside the jobs, so their first Azure CLI calls don't share the
    token cache at the same moment and the parent doesn't wait. The configuration and the context cross the
    process boundary as PSSerializer XML (depth 20), so nested values and their types survive; the job writes
    each result, then its summary, the same way, one line each, prefixed DBHUB-RESULT or DBHUB-SUMMARY. Its
    log lines carry the track's name (DBHUB_LOG_TRACK).
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([System.Management.Automation.Job])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [Parameter(Mandatory)]
        [ValidateSet('T1', 'T2', 'T4', 'Fabric')]
        [string] $Track,

        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Context,

        [string[]] $Step = @(),

        [ValidateRange(0, 120)]
        [int] $DelaySeconds = 0
    )

    if (-not $PSCmdlet.ShouldProcess($Track, 'Start the deployment track in its own process')) {
        return
    }
    $modulePath = Join-Path -Path $script:RepoRoot -ChildPath 'scripts/modules/DbHubDemo/DbHubDemo.psd1'
    $configXml = [System.Management.Automation.PSSerializer]::Serialize($Config, 20)
    $contextXml = [System.Management.Automation.PSSerializer]::Serialize($Context, 20)
    $job = {
        param([string] $ModulePath, [string] $ConfigXml, [string] $TrackName, [string] $ContextXml, [string[]] $Steps, [int] $Delay)
        # This process's ID and start time first, so deploy.ps1 can end it at once when it's stopped, and never a process
        # that gets the same ID later (Stop-DemoRunJob).
        'DBHUB-PID {0} {1}' -f $PID, $(try { [System.Diagnostics.Process]::GetCurrentProcess().StartTime.ToUniversalTime().Ticks } catch { 0 })
        $ErrorActionPreference = 'Stop'
        $env:DBHUB_LOG_TRACK = $TrackName
        if ($Delay -gt 0) {
            Start-Sleep -Seconds $Delay
        }
        Import-Module -Name $ModulePath -Force
        $emit = {
            param([string] $Kind, [object] $Item)
            'DBHUB-{0} {1}' -f $Kind, ([System.Management.Automation.PSSerializer]::Serialize($Item, 20) -replace '\r?\n', '')
        }
        $configValue = [System.Management.Automation.PSSerializer]::Deserialize($ConfigXml)
        $contextValue = [System.Management.Automation.PSSerializer]::Deserialize($ContextXml)
        # The run's cancel marker, which tells this process's finally blocks to skip slow Azure cleanups when deploy.ps1
        # stops it (Test-DemoRunCancelled), and its private files under the handoff directory, which deploy.ps1 deletes
        # even when it has to end this process (Initialize-DemoPrivateDirectory). Phase 28 live finding.
        $handoffPath = [string]$contextValue['HandoffPath']
        if ($handoffPath) {
            $env:DBHUB_CANCEL_FILE = Join-Path -Path $handoffPath -ChildPath 'cancel.xml'
            $env:DBHUB_PRIVATE_ROOT = Join-Path -Path $handoffPath -ChildPath 'private'
        }
        try {
            $guard = Assert-DemoAzContext -SubscriptionId ([string]$configValue['subscriptionId']) -TenantId ([string]$configValue['tenantId']) -Account ([string]$configValue['azureAccount'])
            Write-DemoLog -Message ('Subscription guard in this process: {0}.' -f $guard.status)
        }
        catch {
            & $emit 'RESULT' (New-DemoResult -CheckId ('DEPLOY.TRACK.{0}' -f $TrackName.ToUpperInvariant()) -Area 'infra' -Target 'subscription' -Status 'Fail' -Message ('Track {0}: the subscription guard failed in its process, so nothing ran: {1}' -f $TrackName, $_.Exception.Message) -Remediation 'Fix the Azure CLI sign-in yourself, then run deploy.ps1 -Resume.')
            & $emit 'SUMMARY' ([pscustomobject]@{ Track = $TrackName; Status = 'Fail'; Steps = @(); Timing = @{}; ReadyUtc = @{} })
            return
        }
        $module = Get-Module -Name 'DbHubDemo'
        $outcome = & $module { param($TrackConfig, $Name, $TrackContext, $Names) Invoke-DemoDeploymentTrack -Config $TrackConfig -Track $Name -Context $TrackContext -Step $Names } $configValue $TrackName $contextValue $Steps
        foreach ($item in @($outcome.Results)) {
            & $emit 'RESULT' $item
        }
        & $emit 'SUMMARY' ($outcome | Select-Object -Property * -ExcludeProperty Results)
    }
    return (Start-Job -Name ('dbhub-track-{0}' -f $Track) -ScriptBlock $job -ArgumentList $modulePath, $configXml, $Track, $contextXml, @($Step), $DelaySeconds)
}

function Start-DemoArtifactBuildJob {
    <#
    .SYNOPSIS
    Builds the bootstrap bundle and the workload runner in their own PowerShell process while Preflight runs,
    and hands them to the track processes as 'artifacts' in the run's handoff directory (ADR 0018). Internal.

    .DESCRIPTION
    The handoff holds Bundle and Runner (New-DemoBootstrapBundle and Publish-DemoWorkloadRunner: paths, sizes,
    and SHA-256 values, nothing secret) and Error, which is set instead when the build failed. It's written
    whatever happens, so no track waits for a build that died.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([System.Management.Automation.Job])]
    param(
        [Parameter(Mandatory)]
        [string] $HandoffPath,

        [switch] $SkipRunner
    )

    if (-not $PSCmdlet.ShouldProcess($HandoffPath, 'Build the bootstrap bundle and the workload runner in their own process')) {
        return
    }
    $modulePath = Join-Path -Path $script:RepoRoot -ChildPath 'scripts/modules/DbHubDemo/DbHubDemo.psd1'
    $build = {
        param([string] $BuildModulePath, [bool] $NoRunner, [string] $Directory)
        # This process's ID and start time first, so deploy.ps1 can end it at once when it's stopped, and never a process
        # that gets the same ID later (Stop-DemoRunJob).
        'DBHUB-PID {0} {1}' -f $PID, $(try { [System.Diagnostics.Process]::GetCurrentProcess().StartTime.ToUniversalTime().Ticks } catch { 0 })
        $ErrorActionPreference = 'Stop'
        $env:DBHUB_LOG_TRACK = 'Build'
        $value = [pscustomobject]@{ Bundle = $null; Runner = $null; Error = '' }
        try {
            Import-Module -Name $BuildModulePath -Force
            $value.Bundle = New-DemoBootstrapBundle -Confirm:$false
            if (-not $NoRunner) {
                $value.Runner = Publish-DemoWorkloadRunner -Confirm:$false
            }
        }
        catch {
            $value.Error = [string]$_.Exception.Message
        }
        finally {
            $module = Get-Module -Name 'DbHubDemo'
            if ($null -ne $module) {
                if ($value.Error) {
                    $value.Error = & $module { param($Text) Protect-DemoText -Text $Text } $value.Error
                }
                & $module { param($Path, $Item) Write-DemoTrackHandoff -Path $Path -Name 'artifacts' -Value $Item -Confirm:$false } $Directory $value
            }
            else {
                $temporary = Join-Path -Path $Directory -ChildPath 'artifacts.tmp'
                [System.IO.File]::WriteAllText($temporary, [System.Management.Automation.PSSerializer]::Serialize($value, 5))
                Move-Item -LiteralPath $temporary -Destination (Join-Path -Path $Directory -ChildPath 'artifacts.xml') -Force
            }
        }
    }
    return (Start-Job -Name 'dbhub-build-artifacts' -ScriptBlock $build -ArgumentList $modulePath, ([bool]$SkipRunner), $HandoffPath)
}

function Start-DemoPolicyInventoryJob {
    <#
    .SYNOPSIS
    Runs preflight's policy inventory (Get-DemoPolicyConstraint) in its own PowerShell process, with its own subscription
    guard, while the template and the tracks run (Phase 28, brief goal 5). Internal.

    .DESCRIPTION
    Only with networkMode private, where the inventory resolves nothing the template needs; the what-if check in
    preflight still catches a policy that denies part of the deployment. Not with public (review finding 7): a Modify
    policy that turns SQL public access off isn't a denial, so preflight's own check must stop that run first. The job
    writes each PREFLIGHT.POLICY.* result as one DBHUB-RESULT line, as a track does (Receive-DemoDeploymentTrackOutput
    reads them), and a failed read as the PREFLIGHT.POLICY.INVENTORY Warning, as preflight does.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([System.Management.Automation.Job])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [ValidateRange(0, 720)]
        [int] $CacheHours = 0
    )

    if (-not $PSCmdlet.ShouldProcess('policy inventory', 'Read the policy inventory in its own process')) {
        return
    }
    $modulePath = Join-Path -Path $script:RepoRoot -ChildPath 'scripts/modules/DbHubDemo/DbHubDemo.psd1'
    $configXml = [System.Management.Automation.PSSerializer]::Serialize($Config, 20)
    $inventory = {
        param([string] $InventoryModulePath, [string] $InventoryConfigXml, [int] $Hours)
        # This process's ID and start time first, so deploy.ps1 can end it at once when it's stopped, and never a process
        # that gets the same ID later (Stop-DemoRunJob).
        'DBHUB-PID {0} {1}' -f $PID, $(try { [System.Diagnostics.Process]::GetCurrentProcess().StartTime.ToUniversalTime().Ticks } catch { 0 })
        $ErrorActionPreference = 'Stop'
        $env:DBHUB_LOG_TRACK = 'Policy'
        Import-Module -Name $InventoryModulePath -Force
        $configValue = [System.Management.Automation.PSSerializer]::Deserialize($InventoryConfigXml)
        $module = Get-Module -Name 'DbHubDemo'
        $items = & $module {
            param($PolicyConfig, $PolicyHours)
            try {
                $null = Assert-DemoAzContext -SubscriptionId ([string]$PolicyConfig['subscriptionId']) -TenantId ([string]$PolicyConfig['tenantId']) -Account ([string]$PolicyConfig['azureAccount'])
                @((Get-DemoPolicyConstraint -Config $PolicyConfig -CacheHours $PolicyHours).Results)
            }
            catch {
                New-DemoResult -CheckId 'PREFLIGHT.POLICY.INVENTORY' -Area 'preflight' -Target 'subscription' -Status 'Warning' -Message ('The policy inventory, which ran alongside the deployment, failed ({0}). The what-if check found no policy denials before anything was created.' -f (Protect-DemoText -Text $_.Exception.Message).TrimEnd('.'))
            }
        } $configValue $Hours
        foreach ($item in @($items)) {
            'DBHUB-RESULT {0}' -f ([System.Management.Automation.PSSerializer]::Serialize($item, 20) -replace '\r?\n', '')
        }
    }
    return (Start-Job -Name 'dbhub-policy-inventory' -ScriptBlock $inventory -ArgumentList $modulePath, $configXml, $CacheHours)
}

function Start-DemoT1MonitoringJob {
    <#
    .SYNOPSIS
    Checks T1's monitoring plugin in its own PowerShell process, with its own subscription guard, while the tracks run, on
    a deploy.ps1 run that has no T1 Monitoring step of its own (Invoke-DemoT1MonitoringCheck; Phase 28 live finding,
    2026-10-30). Internal.

    .DESCRIPTION
    Live: the plugin was NotRunning again less than 90 minutes after start-demo.ps1 found it Running, and the resumed run,
    whose T1 track had finished in an earlier run, ended NOT DONE on TELEMETRY.T1. A plugin that isn't running gets the
    SQL IaaS Agent service restarted, which takes minutes, so it runs beside the tracks and this process stays free to
    read them. The job writes DEPLOY.T1.MONITORING as one DBHUB-RESULT line, as a track does
    (Receive-DemoDeploymentTrackOutput reads it), and updates the status page's T1 Monitoring step itself. -HandoffPath
    gives it the run's cancel marker and private directory, as the tracks have.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([System.Management.Automation.Job])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [ValidateSet('the start', 'the deployment')]
        [string] $Occasion = 'the deployment',

        [AllowEmptyString()]
        [string] $ProgressPath = '',

        [AllowEmptyString()]
        [string] $HandoffPath = ''
    )

    if (-not $PSCmdlet.ShouldProcess('sqlvm01', 'Check T1''s monitoring plugin in its own process')) {
        return
    }
    $modulePath = Join-Path -Path $script:RepoRoot -ChildPath 'scripts/modules/DbHubDemo/DbHubDemo.psd1'
    $configXml = [System.Management.Automation.PSSerializer]::Serialize($Config, 20)
    $check = {
        param([string] $CheckModulePath, [string] $CheckConfigXml, [string] $CheckOccasion, [string] $Progress, [string] $Handoff)
        # This process's ID and start time first, so deploy.ps1 can end it at once when it's stopped, and never a process
        # that gets the same ID later (Stop-DemoRunJob).
        'DBHUB-PID {0} {1}' -f $PID, $(try { [System.Diagnostics.Process]::GetCurrentProcess().StartTime.ToUniversalTime().Ticks } catch { 0 })
        $ErrorActionPreference = 'Stop'
        $env:DBHUB_LOG_TRACK = 'T1'
        if ($Handoff) {
            $env:DBHUB_CANCEL_FILE = Join-Path -Path $Handoff -ChildPath 'cancel.xml'
            $env:DBHUB_PRIVATE_ROOT = Join-Path -Path $Handoff -ChildPath 'private'
        }
        Import-Module -Name $CheckModulePath -Force
        $configValue = [System.Management.Automation.PSSerializer]::Deserialize($CheckConfigXml)
        $module = Get-Module -Name 'DbHubDemo'
        $item = & $module {
            param($MonitoringConfig, $MonitoringOccasion, $MonitoringProgress)
            try {
                $null = Assert-DemoAzContext -SubscriptionId ([string]$MonitoringConfig['subscriptionId']) -TenantId ([string]$MonitoringConfig['tenantId']) -Account ([string]$MonitoringConfig['azureAccount'])
                Invoke-DemoT1MonitoringCheck -Config $MonitoringConfig -Occasion $MonitoringOccasion -ProgressPath $MonitoringProgress
            }
            catch {
                New-DemoResult -CheckId 'DEPLOY.T1.MONITORING' -Area 't1' -Target 'T1' -Status 'Warning' -Message ('T1''s monitoring plugin wasn''t checked: the subscription guard failed in its process ({0}).' -f (Protect-DemoText -Text $_.Exception.Message).TrimEnd('.')) -Remediation './scripts/start-demo.ps1 checks it, and restarts the SQL IaaS Agent service when the plugin isn''t running.'
            }
        } $configValue $CheckOccasion $Progress
        foreach ($one in @($item)) {
            'DBHUB-RESULT {0}' -f ([System.Management.Automation.PSSerializer]::Serialize($one, 20) -replace '\r?\n', '')
        }
    }
    return (Start-Job -Name 'dbhub-t1-monitoring' -ScriptBlock $check -ArgumentList $modulePath, $configXml, $Occasion, $ProgressPath, $HandoffPath)
}

function Receive-DemoDeploymentTrackOutput {
    <#
    .SYNOPSIS
    Reads what a track job wrote since the last read: its results and its summary (deserialized), its process ID and
    start time (DBHUB-PID, kept for Stop-DemoRunJob), and its log lines, which go to the console as they arrive. Returns
    Results and Summary. Internal.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Job] $Job
    )

    $items = [System.Collections.Generic.List[object]]::new()
    $summary = $null
    foreach ($line in @(Receive-Job -Job $Job -ErrorAction SilentlyContinue -ErrorVariable jobErrors)) {
        if ($line -isnot [string]) {
            continue
        }
        if ($line.StartsWith('DBHUB-RESULT ', [System.StringComparison]::Ordinal)) {
            $items.Add([System.Management.Automation.PSSerializer]::Deserialize($line.Substring(13)))
        }
        elseif ($line.StartsWith('DBHUB-SUMMARY ', [System.StringComparison]::Ordinal)) {
            $summary = [System.Management.Automation.PSSerializer]::Deserialize($line.Substring(14))
        }
        elseif ($line -match '^DBHUB-PID (\d{1,10})(?: (\d{1,19}))?$') {
            # The job's process and its start time, for Stop-DemoRunJob (Phase 28 live finding and its review).
            $key = $Job.InstanceId.ToString()
            $script:DemoJobProcessId[$key] = [int]$Matches[1]
            $script:DemoJobProcessStart[$key] = if ($Matches[2]) { [long]$Matches[2] } else { [long]0 }
        }
    }
    foreach ($problem in @($jobErrors)) {
        Write-DemoLog -Level Warning -Message ('{0}: {1}' -f $Job.Name, (Protect-DemoText -Text ([string]$problem)))
    }
    return [pscustomobject]@{ Results = $items.ToArray(); Summary = $summary }
}

function Invoke-DemoParallelDeployment {
    <#
    .SYNOPSIS
    deploy.ps1's default: Preflight and Infrastructure in this process, the T1, T2, T4, and Fabric tracks each
    in its own process, started right after Preflight, then the validation and the timing (ADR 0018). T4, the
    PostgreSQL flexible server (Phase 24, ADR 0019), is started first when it's stopped, because a stopped
    server rejects the template's update; its track checks the server and its metrics, and T1's track sets
    it up.
    Invoke-DemoDeployment -Parallel calls it. Internal.

    .DESCRIPTION
    0. On an existing environment, what's stopped (the nightly auto-shutdown, stop-demo.ps1, a stop) starts while
       preflight runs (Request-DemoStoppedStart: the VMs, and T4 when it's deployed), and runs before the tracks start or
       the template deploys (Wait-DemoStoppedStart, DEPLOY.VMSTART; Phase 28 live finding). Running VMs are only read.
       Then, on a run that ends with the validation and has no T1 Monitoring step of its own, T1's monitoring plugin is
       checked, and restarted when it isn't running, beside the tracks (Start-DemoT1MonitoringJob, DEPLOY.T1.MONITORING;
       Phase 28 live finding, 2026-10-30). When the Fabric track runs, the Insights app's sign-in starts too
       (Start-DemoFabricAppSignIn, DEPLOY.FABRIC.APPSIGNIN; 2026-11-05): alongside everything else, which never waits for
       it; it's settled while the tracks run (Complete-DemoFabricAppSignIn) and stopped when they're done, and only the
       app's own step waits for it, until its deadline. Whether it's needed is read from the run's start, before the
       subscription guard, so the read runs alongside the guard (Start-DemoFabricAppSignInCheck; 2026-11-06).
    1. The subscription guard; then the bootstrap bundle and the workload runner start building in their own
       process (Start-DemoArtifactBuildJob), which hands them over through a private handoff directory.
       Preflight (Invoke-DemoPreflight) and the T2 source (Resolve-DemoT2Source, PREFLIGHT.T2.SOURCE). Any
       Fail stops here. -WhatIf adds the template's what-if, then stops. A run without preflight (a resume) checks the
       Fabric workspace as preflight does before any track starts (Get-DemoFabricSharedResult -Resolve; 2026-11-19): one
       that another demo environment records, and this one doesn't, stops it (DEPLOY.FABRIC.SHARED Fail).
    2. The tracks (Invoke-DemoDeploymentTrack) start, each in a background job a few seconds apart, so their
       subscription guards run while the template deploys; each waits for this process's word that the
       template succeeded. Meanwhile T1 joins the T3 group (Microsoft Graph only), and a T2 restored from the
       golden snapshot starts its Restore as soon as the template has deployed archost01.
    3. Infrastructure: the template, with a new archost01's OS disk copied from the golden snapshot when the
       T2 source is golden, and no loaders (the tracks run them); then the handoff: the loader settings and
       T3's free-offer choice. A failed template is handed over too, and the tracks stop; what they did
       before is reported. A track's Fail stops only that track. -InProcess runs the tracks one after another
       in this process after the template, with no handoff (for tests).
    4. Validation: Database Hub's estate for the targets that finished, the runner's status on T1, and, after
       the Fabric track, the Hub checklist with the T3 gate and the Real-Time Dashboard's tile check.
    5. DEPLOY.TIMING (per track and per step, each target's ready time, and the total) and DEPLOY.SUMMARY.
       The clock stops when every track finished and DONE's requirements passed (Get-DemoDoneRequirement; ADR 0018,
       section 1, as amended by Phase 28): Database Hub's estate for T1 to T4, T1, T2, and T3 telemetry, T4's
       metrics, T2 at Standard with PAYG and monitoring, T1's inventory, and the required Fabric items. T4's are left
       out when T4 is off; Developer mode leaves out T2's telemetry, PAYG, and monitoring. A target whose telemetry
       didn't come gets its monitoring checked, and its telemetry once more, before the run is judged
       (Invoke-DemoTelemetryCheck, in the tracks' telemetry steps and in DONE's checks; Phase 28 live finding).
    6. The switch (2026-11-03, ADR 0010): the tracks set a profile with incidents (business-day, the default) as its
       interim, baseline, and note the VMs they set it on, in the handoff directory; once DONE's checks have read what they
       need, this run's own Run Commands are done, so those VMs' targets get the profile, both VMs within 3 minutes,
       whether the run is DONE or not (DEPLOY.INCIDENTS_*, Send-DemoPendingActivitySwitch), never a Fail. A run that's
       stopped or fails before it sends it without waiting (Complete-DemoDeploymentRun). A run without preflight says
       once when the configuration doesn't set activityProfile (DEPLOY.ACTIVITYPROFILE).
    7. The history report's snapshot (2026-11-06, ADR 0014's amendment; Invoke-DemoHistorySnapshotStep,
       DEPLOY.FABRIC.HISTORY): on a run that reaches its validation, once DONE's telemetry checks have passed,
       NB_DatabaseHub_LiveActivity runs once, analyze-only (CONFIRM false), and the history model is refreshed, at most
       about 15 minutes; a resumed run with nothing left to do runs it again. Never a Fail: a paused capacity or a job that
       outlives its wait is a Warning, and -WhatIf, -SkipFabric, GitHub Actions, or checks that didn't pass are Not
       selected. The status page's Fabric.History row shows it. Right after it, the kept values of the rows it saved are
       worked out through Livy with this checkout's code (F35, 2026-11-23; Invoke-DemoKeptValueEndStep,
       DEPLOY.FABRIC.KEPTVALUE.END, the Fabric.HistoryKept row): never a Fail, and Not selected when the snapshot saved
       nothing. The Fabric track works them out before the history model's step too (DEPLOY.FABRIC.KEPTVALUE); when that
       step didn't allow the kept form, the end deploys the model in it once every row is worked out (design A).
    8. T4's read replica at the run's end (2026-11-16; Invoke-DemoT4ReplicaDeployEnd, DEPLOY.T4.REPLICA.END): after the
       history snapshot and the session control's notebook, it's deleted, so the run leaves nothing new billing between
       sessions, unless a session uses it now (the control's pending auto-stop, or a start-demo.ps1 session's mark on the
       replica); on every run, a NOT DONE one included, never a Fail. The status page's T4ReplicaEnd row shows it.
    9. After this function, deploy.ps1's ending (2026-11-19; Complete-DemoDeploymentRun, Invoke-DemoUpdateEndStop): a run
       that ends DONE and found its demo stopped stops again what it started (DEPLOY.ENDSTOP, the EndStop row), from
       DEPLOY.VMSTART's evidence of what ran when it began (Wait-DemoStoppedStart).

    Phase 28: -AutoResume continues an unfinished deployment (the state's Stage is set and isn't Validation) as -Resume
    does; a resume first checks that sqlvm01 and archost01 have the bootstrap bundle and the workload runner this checkout
    builds, and a VM track whose VM doesn't goes back to its Artifacts step, with the steps after it, and says why
    (Resolve-DemoArtifactResend, DEPLOY.ARTIFACTS.CHANGED_<VM>; live finding, 2026-11-06); a resume starts from preflight
    instead when T4's server doesn't exist (DEPLOY.T4.MISSING) or T3's database doesn't have the profile's maximum vCores
    (DEPLOY.T3.SCALE, 2026-11-18), so the template creates or scales it; -ProgressPath is the status
    page's model, which each stage and track updates; with networkMode private the
    policy inventory runs in its own process alongside the deployment (Start-DemoPolicyInventoryJob), and
    its results replace preflight's placeholders at the end; preflight's T4 startSku says where T4's fallback starts
    (Standard_D4ads_v5, or Standard_D2ds_v5, whose cost check only reports; ADR 0019), and an older "no T4" record
    has every size tried again when this run deploys the template.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [string] $ConfigPath = '',

        [switch] $Resume,

        [string] $FromStage = '',

        [string] $StopAfter = '',

        [switch] $SkipRunner,

        [switch] $SkipFabric,

        [switch] $ImportNotebooks,

        [switch] $SkipPolicyInventory,

        [ValidateRange(0, 720)]
        [int] $PolicyCacheHours = 0,

        [int] $T1WaitMinutes = 45,

        [int] $T2WaitMinutes = 180,

        [int] $MonitoringWaitMinutes = 20,

        [int] $TelemetryWaitMinutes = 15,

        [int] $ChunkSizeKiB = 512,

        [ValidateRange(1, 16)]
        [int] $ChunkParallelism = 8,

        [switch] $WaitForT2,

        [ValidateRange(5, 120)]
        [int] $ArcWaitMinutes = 45,

        [ValidateRange(10, 600)]
        [int] $TrackTimeoutMinutes = 240,

        [switch] $InProcess,

        [switch] $AutoResume,

        [string] $ProgressPath = '',

        [string] $PagePath = ''
    )

    $clock = [System.Diagnostics.Stopwatch]::StartNew()
    $startUtc = [DateTime]::UtcNow
    $results = [System.Collections.Generic.List[object]]::new()
    $whatIf = [bool]$WhatIfPreference
    $addAll = { param([object[]] $Items) foreach ($item in @($Items)) { if ($null -ne $item) { $results.Add($item) } } }
    $hasStatus = { param([object[]] $Items, [string[]] $Wanted) @($Items | Where-Object { $null -ne $_ -and [string]$_.status -in $Wanted }).Count -gt 0 }
    $stageResult = {
        param([string] $Name, [string] $Status, [string] $Message, [string] $Remediation = '')
        $results.Add((New-DemoResult -CheckId ('DEPLOY.STAGE.{0}' -f $Name.ToUpperInvariant()) -Area 'infra' -Target 'subscription' -Status $Status -Message $Message -Remediation $Remediation))
        # The status page's Preflight and Infrastructure steps (Phase 28), with room for T4's size change notice (2026-11-09).
        if ($Name -in 'Preflight', 'Infrastructure') {
            Set-DemoProgressStep -Path $ProgressPath -Id $Name -Status $Status -Message $Message -MaxLength 1200
        }
    }
    $phase = [ordered]@{}
    $mark = { param([string] $Name, [System.Diagnostics.Stopwatch] $Watch) $phase[$Name] = [int]$Watch.Elapsed.TotalSeconds }

    # The Insights app's sign-in (2026-11-06 live finding): reading whether the Rayfin CLI is already signed in took about
    # 9 seconds warm and 44 cold, so the read starts now, alongside the subscription guard and the run's first steps, and
    # the sign-in's start below takes its answer (Start-DemoFabricAppSignInCheck). Not in a what-if, when the Fabric track
    # can't run, or where nobody could sign in.
    $signInCheck = $null
    if (-not $whatIf -and @((Resolve-DemoTrackPlan -FromStage $FromStage -StopAfter $StopAfter -SkipFabric:$SkipFabric).Tracks['Fabric']) -contains 'Fabric') {
        $signInCheck = Start-DemoFabricAppSignInCheck -Config $Config
    }

    try {
        # The guard keeps its validated context in memory under -WhatIf too (2026-11-30, as Initialize-DemoConfig does since
        # 2026-10-27): preflight's P6 read and the what-ifs need it, and keeping it changes nothing. Under the inherited
        # -WhatIf it wasn't kept, so deploy.ps1 -WhatIf failed P6 and preflight's what-if.
        $results.Add((& {
                    $WhatIfPreference = $false
                    Assert-DemoAzContext -SubscriptionId ([string]$Config['subscriptionId']) -TenantId ([string]$Config['tenantId']) -Account ([string]$Config['azureAccount'])
                }))
    }
    catch {
        Stop-DemoRayfinSignInStatus -Status $signInCheck
        $results.Add((New-DemoResult -CheckId 'PREFLIGHT.GUARD.CONTEXT' -Area 'preflight' -Target 'subscription' -Status 'Fail' -Message $_.Exception.Message -Remediation 'Nothing ran. Sign in yourself and select nothing else: the scripts pass --subscription on every call.'))
        Set-DemoProgressStep -Path $ProgressPath -Id 'Preflight' -State 'Failed' -Status 'Fail' -Message $_.Exception.Message
        return $results.ToArray()
    }
    $mark.Invoke('Guard', $clock)

    $state = Get-DemoDeploymentState -Config $Config
    # Phase 28 (brief item 2): a plain deploy.ps1 continues an unfinished deployment from the resource group's tags.
    if ($AutoResume -and -not $Resume -and -not $FromStage -and -not $whatIf -and [string]$state.Stage -and [string]$state.Stage -ne 'Validation') {
        $Resume = [switch]::new($true)
        Write-DemoLog -Message ('An unfinished deployment is on record (its last finished stage is {0}), so this run continues it, as deploy.ps1 -Resume does. To start over from preflight instead: ./scripts/deploy.ps1 -FromStage Preflight.' -f $state.Stage)
    }
    # The .NET SDK the workload runner's build needs (2026-11-09, the owner's decision: "Install it automatically"): before
    # anything is created, the dotnet on PATH, the SDK installed for the user earlier, or the pinned SDK, installed now,
    # per user, with no prompt (Initialize-DemoDotNetSdk). Once per run, when the run builds the runner: here for a resume's
    # comparison of the runner, below for the Artifacts step and its build. A failure ends the run here.
    $sdk = @{ Done = $false; Record = $null }
    $ensureSdk = {
        if (-not $sdk.Done) {
            $sdk.Done = $true
            $sdk.Record = Initialize-DemoDotNetSdk -ProgressPath $ProgressPath -Confirm:$false
            if ($null -ne $sdk.Record) {
                $results.Add($sdk.Record)
            }
        }
        return ($null -ne $sdk.Record -and [string]$sdk.Record.status -eq 'Fail')
    }
    $sdkFailed = {
        Stop-DemoRayfinSignInStatus -Status $signInCheck
        Set-DemoProgressStep -Path $ProgressPath -Id 'Preflight' -State 'Failed' -Status 'Fail' -Message 'Nothing was created: the .NET SDK the workload runner needs couldn''t be installed (DEPLOY.DOTNETSDK says why).'
    }
    # 2026-11-09: T4 that's on, with no fallback record, but whose server doesn't exist (a demo from before T4): a resume
    # would skip preflight, the template that creates it, and T1's step that sets it up, so this run starts from preflight.
    if ($Resume -and -not $FromStage -and -not $whatIf) {
        $missingT4 = Get-DemoT4MissingResult -Config (Resolve-DemoEffectiveConfig -Config $Config -State $state) -State $state
        if ($null -ne $missingT4) {
            $results.Add($missingT4)
            Write-DemoLog -Message $missingT4.message
            $Resume = [switch]::new($false)
        }
    }
    # 2026-11-18 (ADR 0027): the same for T5, a demo deployed before T5: a resume would skip the template that creates it.
    if ($Resume -and -not $FromStage -and -not $whatIf) {
        $missingT5 = Get-DemoT5MissingResult -Config $Config -State $state
        if ($null -ne $missingT5) {
            $results.Add($missingT5)
            Write-DemoLog -Message $missingT5.message
            $Resume = [switch]::new($false)
        }
    }
    # 2026-11-17: a T2 host that a rebuild deleted and didn't create again, or one deleted by hand, would make the T2 track fail
    # on a VM that doesn't exist. Its records are cleared (its artifacts go again), and a resume starts from preflight instead,
    # so the template creates it.
    if (-not $whatIf) {
        $missingHost = Get-DemoT2HostMissingResult -Config $Config -State $state
        if ($null -ne $missingHost) {
            $results.Add($missingHost)
            Write-DemoLog -Message $missingHost.message
            if ($Resume -and -not $FromStage) {
                $Resume = [switch]::new($false)
            }
            $state = Get-DemoDeploymentState -Config $Config
        }
    }
    # 2026-11-18 (the owner's decision): T3's database at other maximum vCores than the profile sets, as an existing
    # lowest-cost T3 at 1 vCore: a resume would skip the template that scales it, so this run starts from preflight too.
    if ($Resume -and -not $FromStage -and -not $whatIf) {
        $scaleT3 = Get-DemoT3ScaleResult -Config $Config -State $state
        if ($null -ne $scaleT3) {
            $results.Add($scaleT3)
            Write-DemoLog -Message $scaleT3.message
            $Resume = [switch]::new($false)
        }
    }
    # A resume sends a VM's artifacts again, with its loader and the steps after them, when the bootstrap bundle or the
    # workload runner this checkout builds isn't what the resource group's state records for that VM, so a fix pulled since
    # the last run reaches it (live finding, 2026-11-06). With nothing changed, each track resumes as recorded.
    $resend = [pscustomobject]@{ Tracks = @(); Notes = @{}; Results = @() }
    if ($Resume -and -not $FromStage -and -not $whatIf) {
        $resumePlan = Resolve-DemoTrackPlan -StopAfter $StopAfter -Resume -State $state -SkipFabric:$SkipFabric
        $past = Get-DemoMemberValue -InputObject $resumePlan -Name 'PastArtifacts'
        $comparesRunner = -not $SkipRunner -and [string](Get-DemoMemberValue -InputObject $state -Name 'RunnerSha256') -and @(@($past) | Where-Object { [string]$_ -in 'T1', 'T2' }).Count -gt 0
        if ($comparesRunner -and (& $ensureSdk)) {
            & $sdkFailed
            return $results.ToArray()
        }
        $resend = Resolve-DemoArtifactResend -State $state -Plan $resumePlan -SkipRunner:$SkipRunner
        & $addAll @($resend.Results)
    }
    # 2026-11-13 live finding (on main too): a first run that met a paused Fabric capacity recorded the Fabric step as
    # finished without its workspace, so no later run created it. A resume whose record says the step finished checks that
    # the workspace, the lakehouse, and the items are there (read-only), and runs the step again when one is missing.
    $progressNotes = @{}
    foreach ($key in @($resend.Notes.Keys)) {
        $progressNotes[$key] = $resend.Notes[$key]
    }
    $reopenFabric = $false
    if ($Resume -and -not $FromStage -and -not $whatIf -and -not $SkipFabric -and [string](Get-DemoMemberValue -InputObject $state -Name 'TrackFabric') -eq 'Fabric') {
        # 2026-11-16 (the merge's upgrade test): a resume skipped a Fabric step that an earlier version had finished, so the
        # workspace kept the older notebooks, history model, and Insights app, and a session's history lost T4's metrics. The
        # step runs again when this copy publishes other content than the step last published in full; no Fabric call.
        $contentReason = Get-DemoFabricContentReopen -State $state -Current (Get-DemoFabricContentSha256)
        if ($contentReason) {
            $reopenFabric = $true
            $progressNotes['Fabric'] = 'An earlier run recorded this step as finished, but {0} Publishing them again.' -f $contentReason
            Write-DemoLog -Message ('An earlier run recorded the Fabric step as finished, but {0} So this run publishes them again: the notebooks, the history model and report, the dashboard, and the Insights app.' -f $contentReason)
        }
        else {
            $fabricMissing = Get-DemoFabricTrackRecheck -Config $Config
            if ($null -ne $fabricMissing) {
                $reopenFabric = $true
                $progressNotes['Fabric'] = 'An earlier run recorded this step as finished, but {0} Running it again.' -f ([string]$fabricMissing.message).TrimEnd()
                Write-DemoLog -Message ('An earlier run recorded the Fabric step as finished, but {0} So this run runs it again.' -f ([string]$fabricMissing.message).TrimEnd())
            }
        }
    }
    # T4's size as an earlier run's fallback settled it, unless the configuration sets one (Phase 28). T4 is part of every
    # deployment (2026-11-09): a "no T4" record (None or Refused) has the fallback try every size again when this run
    # deploys the template.
    $templateRuns = -not $whatIf -and [bool](Resolve-DemoTrackPlan -FromStage $FromStage -StopAfter $StopAfter -Resume:$Resume -State $state -SkipFabric:$SkipFabric -Resend @($resend.Tracks)).Infrastructure
    $Config = Resolve-DemoEffectiveConfig -Config $Config -State $state -TemplateRuns:$templateRuns
    # A resume after an earlier run left T5 out because Azure didn't create its account (DbHubT5Refused; review, 2026-11-19):
    # this run leaves it out too, said once and on its rows; a run that deploys the template tries T5 again.
    $t5Resume = if ($whatIf) { $null } else { Resolve-DemoT5LeftOut -Config $Config -State $state -TemplateRuns:$templateRuns }
    if ($null -ne $t5Resume) {
        $Config = $t5Resume.Config
        $results.Add($t5Resume.Result)
        Write-DemoLog -Level Warning -Message ([string]$t5Resume.Result.message)
    }
    $skipT4 = -not (Test-DemoT4Enabled -Config $Config)
    $plan = Resolve-DemoTrackPlan -FromStage $FromStage -StopAfter $StopAfter -Resume:$Resume -State $state -SkipFabric:$SkipFabric -SkipT4:$skipT4 -Resend @($resend.Tracks) -ReopenFabric:$reopenFabric
    if ($whatIf) {
        $plan = Resolve-DemoTrackPlan -StopAfter 'Infrastructure'
    }
    Set-DemoProgressPlan -Path $ProgressPath -Plan $plan -Resume:$Resume -ResendNote $progressNotes
    # T4 out of this run is said on its own rows, with why and the fix (2026-11-09); DEPLOY.T4.OFF, a Fail, says it at the end.
    $showT4Off = {
        $offResult = New-DemoT4OffResult -Config $Config -State $state -Result $results.ToArray()
        if ($null -ne $offResult) {
            Set-DemoProgressStep -Path $ProgressPath -Id 'T4.Server', 'T4.Setup', 'T4.Replica', 'T4.Telemetry' -State 'Skipped' -Status ([string]$offResult.status) -Message ([string]$offResult.message)
        }
        $offResult
    }
    if ($skipT4 -and -not $whatIf) {
        $null = & $showT4Off
    }
    # T5 turned off in the configuration (t5Enabled false; ADR 0027): said once, on its rows too.
    $t5Off = New-DemoT5OffResult -Config $Config
    if ($null -ne $t5Off -and -not $whatIf) {
        $results.Add($t5Off)
        Set-DemoProgressStep -Path $ProgressPath -Id 'T5.Checks', 'T5.Telemetry' -State 'Skipped' -Status 'Not selected' -Message ([string]$t5Off.message)
    }
    # T5 left out by an earlier run (review, 2026-11-19): its rows say why.
    if ($null -ne $t5Resume) {
        Set-DemoProgressStep -Path $ProgressPath -Id 'T5.Checks', 'T5.Telemetry' -State 'Skipped' -Status 'Warning' -Message ([string]$t5Resume.Result.message)
    }
    # The run's activity profile (2026-11-03, ADR 0010): the tracks set its interim, and this process switches the VMs they
    # noted once its own Run Commands are done; Complete-DemoDeploymentRun sends the switch when the run ends before that.
    # A run without preflight says the default here.
    $activity = Get-DemoActivityProfile -Config $Config
    Clear-DemoActivitySwitch
    if (-not $plan.Preflight -and -not $whatIf) {
        $notice = New-DemoActivityProfileNotice -ActivityProfile $activity -CheckPrefix 'DEPLOY'
        if ($null -ne $notice) {
            $results.Add($notice)
        }
        # T4's size and autonomous tuning (#24, 2026-11-17): a run that deploys the template without preflight checks them
        # as PREFLIGHT.T4.TUNING does, so t4AutonomousTuning true with a t4SkuName that can't run it is a Fail before
        # anything changes, on the console and the status page, rather than tuning silently off.
        if ($plan.Infrastructure -and -not $skipT4) {
            $tuning = New-DemoT4TuningResult -Config $Config -CheckPrefix DEPLOY
            $results.Add($tuning)
            if ([string]$tuning.status -eq 'Fail') {
                Stop-DemoRayfinSignInStatus -Status $signInCheck
                Write-DemoLog -Level Warning -Message ([string]$tuning.message)
                Set-DemoProgressStep -Path $ProgressPath -Id 'Infrastructure' -State 'Failed' -Status 'Fail' -Message ('{0} {1}' -f $tuning.message, $tuning.remediation)
                return $results.ToArray()
            }
        }
        # The Fabric workspace that another demo environment records (2026-11-19), as preflight checks it, before any track
        # writes to Fabric: a configuration edited by hand since the earlier run stops here (DEPLOY.FABRIC.SHARED).
        if (-not $SkipFabric) {
            $sharedCheck = Get-DemoFabricSharedResult -Config $Config -Resolve
            if ($null -ne $sharedCheck) {
                $results.Add($sharedCheck)
                if ([string]$sharedCheck.status -eq 'Fail') {
                    Stop-DemoRayfinSignInStatus -Status $signInCheck
                    Write-DemoLog -Level Warning -Message ([string]$sharedCheck.message)
                    Set-DemoProgressStep -Path $ProgressPath -Id 'Fabric.Items' -State 'Failed' -Status 'Fail' -Message ('{0} {1}' -f $sharedCheck.message, $sharedCheck.remediation) -MaxLength 1200
                    return $results.ToArray()
                }
            }
        }
    }
    # The tracks run for as long as the T2 wait and what follows it can take (Phase 28), with the 65 minutes the guided
    # stop had (retired 2026-11-09) kept as a margin: this is only an upper bound for a process that hangs.
    if ($WaitForT2) {
        $TrackTimeoutMinutes = [System.Math]::Min(600, [System.Math]::Max($TrackTimeoutMinutes, $T2WaitMinutes + 65 + 30 + $ArcWaitMinutes + 30 + $TelemetryWaitMinutes + 15))
    }
    # Issue #65: this run's key for the T2 host's guest restart that clears a broken PowerShell Direct channel, so the host
    # restarts the guest at most once for this run, and a rerun gets its own. The track processes get it in their context.
    $recoveryModel = Read-DemoProgress -Path $ProgressPath
    $recoveryKey = New-DemoRunRecoveryKey -RunId $(if ($null -ne $recoveryModel) { [string]$recoveryModel['runId'] } else { '' })
    Set-DemoRunRecoveryKey -Key $recoveryKey
    $context = @{
        NetworkMode           = $state.NetworkMode
        T3UseFreeLimit        = $state.T3UseFreeLimit
        T3AdminGroupName      = $state.T3AdminGroupName
        # PREFLIGHT.POLICY.COSMOSPUBLIC's evidence (2026-11-21): $null without preflight, so a new T5 keeps its endpoint.
        T5Policy              = $null
        T2Source              = ''
        T2SnapshotId          = ''
        ConfigPath            = $ConfigPath
        ChunkSizeKiB          = $ChunkSizeKiB
        ChunkParallelism      = $ChunkParallelism
        T1WaitMinutes         = $T1WaitMinutes
        T2WaitMinutes         = $T2WaitMinutes
        MonitoringWaitMinutes = $MonitoringWaitMinutes
        TelemetryWaitMinutes  = $TelemetryWaitMinutes
        ArcWaitMinutes        = $ArcWaitMinutes
        WaitForT2             = [bool]$WaitForT2
        ImportNotebooks       = [bool]$ImportNotebooks
        ImportDashboard       = $true
        # Phase 28: the status page's model.
        ProgressPath          = $ProgressPath
        PagePath              = $PagePath
        # Why a resumed track sends its VM's artifacts again, by track; its Artifacts step says it (2026-11-06).
        ResendNote            = $resend.Notes
        RecoveryKey           = $recoveryKey
        # Since when a guest restart counts as this run's (DEPLOY.T2.GUESTRESTART), the interim baseline's included.
        RunStartUtc           = $startUtc.ToString('o', [System.Globalization.CultureInfo]::InvariantCulture)
    }
    $ensureContext = {
        if (-not $context.NetworkMode) {
            $configured = if ($Config['networkMode']) { [string]$Config['networkMode'] } else { 'auto' }
            $context.NetworkMode = if ($configured -in 'public', 'private') { $configured } else { (Resolve-DemoNetworkMode -ConfiguredMode $configured -PolicyUnknown).EffectiveMode }
        }
        if ($null -eq $context.T3UseFreeLimit) {
            $context.T3UseFreeLimit = if ([string]$Config['t3FreeOffer'] -eq 'off') { $false } else { [bool](Get-DemoT3FreeOfferStatus -Config $Config).UseFreeLimit }
        }
        if (-not $context.T2Source) {
            $source = Resolve-DemoT2Source -Config $Config
            $context.T2Source = $source.Source
            $context.T2SnapshotId = $source.SnapshotId
            # A host the template created from a snapshot in an earlier run is still a golden restore.
            if ($source.Source -eq 'existing-golden' -and [string](Get-DemoMemberValue -InputObject $state -Name 'T2Source') -eq 'golden' -and -not (Test-DemoDeploymentStageReached -Recorded $state.Stage -Stage 'T2')) {
                $context.T2Source = 'golden'
            }
            $results.Add($source.Result)
        }
    }

    $order = @('T1', 'T2', 'T4', 'Fabric') | Where-Object { @($plan.Tracks[$_]).Count -gt 0 }
    $needsArtifacts = @(@($plan.Tracks['T1']) + @($plan.Tracks['T2']) | Where-Object { $_ -in 'Artifacts', 'Bootstraps' }).Count -gt 0
    # The .NET SDK, before the build process starts and before preflight (2026-11-09); the status page's row says so when
    # this run needs none.
    if ($needsArtifacts -and -not $SkipRunner -and -not $whatIf) {
        if (& $ensureSdk) {
            & $sdkFailed
            return $results.ToArray()
        }
    }
    elseif (-not $sdk.Done) {
        Set-DemoProgressStep -Path $ProgressPath -Id 'DotNetSdk' -State 'Skipped' -Message $(if ($whatIf) { 'What if: nothing is installed.' } elseif ($SkipRunner) { 'Not needed: -SkipRunner builds no workload runner.' } else { 'Not needed: this run builds no workload runner.' })
    }
    # Track processes start before the template and take what it returns from a private handoff directory.
    $useJobs = -not $InProcess -and -not $whatIf -and @($order).Count -gt 0
    $handoff = ''
    $buildJob = $null
    $jobs = [ordered]@{}
    $summaries = [ordered]@{}
    $trackResults = [ordered]@{}
    # Phase 28 (brief goal 5): with networkMode private, the policy inventory resolves nothing the template needs, so it
    # runs in its own process alongside the template and the tracks, and its results replace preflight's placeholders at
    # the end. With auto it stays in preflight, as before, and with public too (review finding 7): a Modify policy that
    # turns SQL public access off isn't a denial the what-if sees, so PREFLIGHT.POLICY.SQLPUBLIC must stop the run first.
    $deferPolicy = $useJobs -and [bool]$plan.Preflight -and -not $SkipPolicyInventory -and [string]$Config['networkMode'] -eq 'private'
    $policyJob = $null
    $policy = @{ Collected = $false; Applied = $false; Items = @() }
    $t4StartSku = ''
    # The Insights app's sign-in (2026-11-05): started before preflight, alongside everything else (Start-DemoFabricAppSignIn).
    $appSignIn = $null
    # Settles it once it ended or its deadline passed, and adds its record once; never throws. Once the Fabric track's
    # records are in, its app step's records, which prove whether the CLI was signed in, settle a Warning that they
    # contradict (2026-11-06 live finding: Update-DemoFabricAppSignInFromApp).
    $signInTick = {
        param([switch] $Final)
        & $addAll @(Complete-DemoFabricAppSignIn -SignIn $appSignIn -ProgressPath $ProgressPath -Final:$Final)
        if ($trackResults.Contains('Fabric')) {
            $null = Update-DemoFabricAppSignInFromApp -SignIn $appSignIn -AppResult @($trackResults['Fabric']) -Results $results -ProgressPath $ProgressPath
        }
    }
    # T1's monitoring plugin, checked on a run that ends with the validation and has no T1 Monitoring step of its own
    # (Phase 28 live finding, 2026-10-30), in its own process while the tracks run (Start-DemoT1MonitoringJob).
    $checkT1Monitoring = -not $whatIf -and [bool](Get-DemoMemberValue -InputObject $state -Name 'Exists') -and [bool]$plan.Validation -and 'Monitoring' -notin @($plan.Tracks['T1'])
    $monitorCheck = @{ Job = $null; Collected = $false }
    # Reads that check once its process has finished; with -WaitMinutes, waits for it, then gives up with a Warning.
    $collectMonitoring = {
        param([int] $WaitMinutes = 0)
        $job = $monitorCheck.Job
        if ($null -eq $job -or $monitorCheck.Collected) {
            return
        }
        if ($WaitMinutes -gt 0) {
            # In one-second steps, as the wait for the tracks: a Ctrl+C that PowerShell didn't act on ends it within a second.
            $until = [DateTime]::UtcNow.AddMinutes($WaitMinutes)
            while ($job.State -in 'NotStarted', 'Running' -and [DateTime]::UtcNow -lt $until) {
                if (Test-DemoRunCancelled) {
                    throw [System.OperationCanceledException]::new('deploy.ps1 was stopped (Ctrl+C) before T1''s monitoring check finished.')
                }
                $null = Wait-Job -Job $job -Timeout 1
            }
        }
        if ($job.State -in 'NotStarted', 'Running') {
            if ($WaitMinutes -gt 0) {
                $monitorCheck.Collected = $true
                $null = Stop-DemoRunJob -Job @($job)
                $results.Add((New-DemoResult -CheckId 'DEPLOY.T1.MONITORING' -Area 't1' -Target 'T1' -Status 'Warning' -Message ('The check of T1''s monitoring plugin didn''t finish within {0} minutes, so it was stopped.' -f $WaitMinutes) -Remediation './scripts/start-demo.ps1 checks it, and restarts the SQL IaaS Agent service when the plugin isn''t running.'))
            }
            return
        }
        $monitorCheck.Collected = $true
        $read = Receive-DemoDeploymentTrackOutput -Job $job
        if (@($read.Results).Count -eq 0) {
            $results.Add((New-DemoResult -CheckId 'DEPLOY.T1.MONITORING' -Area 't1' -Target 'T1' -Status 'Warning' -Message ('The check of T1''s monitoring plugin ended without a result (job state {0}).' -f $job.State) -Remediation './scripts/start-demo.ps1 checks it, and restarts the SQL IaaS Agent service when the plugin isn''t running.'))
            return
        }
        & $addAll @($read.Results)
    }
    # Reads the deferred policy inventory once it has finished; with -WaitMinutes, waits for it, then gives up with a Warning.
    $collectPolicy = {
        param([int] $WaitMinutes = 0)
        if ($null -eq $policyJob -or $policy.Collected) {
            return
        }
        if ($WaitMinutes -gt 0 -and $policyJob.State -in 'NotStarted', 'Running') {
            $null = Wait-Job -Job $policyJob -Timeout ($WaitMinutes * 60)
        }
        if ($policyJob.State -in 'NotStarted', 'Running') {
            if ($WaitMinutes -gt 0) {
                Stop-Job -Job $policyJob -ErrorAction SilentlyContinue
                $policy.Items = @(New-DemoResult -CheckId 'PREFLIGHT.POLICY.INVENTORY' -Area 'preflight' -Target 'subscription' -Status 'Warning' -Message 'The policy inventory, which ran alongside the deployment, didn''t finish in time. The what-if check found no policy denials before anything was created.' -Remediation 'Run ./scripts/preflight.ps1 to read it (its cache makes the next deploy.ps1 faster).')
                $policy.Collected = $true
            }
            return
        }
        $read = Receive-DemoDeploymentTrackOutput -Job $policyJob
        $policy.Items = @($read.Results)
        $policy.Collected = $true
        foreach ($item in @($policy.Items | Where-Object { [string]$_.status -in 'Fail', 'Warning', 'Manual action required' })) {
            Write-DemoLog -Level Warning -Message ('Policy inventory: {0} {1}: {2}' -f $item.checkId, $item.status, $item.message)
        }
    }
    # The deferred inventory's results replace preflight's placeholders (PREFLIGHT.POLICY.INVENTORY, SQLPUBLIC, and T5's
    # COSMOSPUBLIC, 2026-11-21).
    $applyPolicy = {
        param([int] $WaitMinutes = 5)
        & $collectPolicy $WaitMinutes
        if (-not $policy.Collected -or $policy.Applied) {
            return
        }
        $policy.Applied = $true
        $kept = @($results | Where-Object { -not ([string]$_.checkId -in 'PREFLIGHT.POLICY.INVENTORY', 'PREFLIGHT.POLICY.SQLPUBLIC', 'PREFLIGHT.POLICY.COSMOSPUBLIC' -and [bool](Get-DemoMemberValue -InputObject $_.evidence -Name 'deferred')) })
        $results.Clear()
        & $addAll $kept
        & $addAll @($policy.Items)
    }
    # Reads what each track process wrote since the last read.
    $collect = {
        foreach ($track in $jobs.Keys) {
            $read = Receive-DemoDeploymentTrackOutput -Job $jobs[$track]
            foreach ($item in $read.Results) {
                $trackResults[$track].Add($item)
            }
            if ($null -ne $read.Summary) {
                $summaries[$track] = $read.Summary
            }
        }
    }
    # Waits until every track process ended (or the deadline passed), then reads and removes them.
    $finishJobs = {
        param([datetime] $Deadline)
        while ($true) {
            & $collect
            try {
                & $collectPolicy 0
                & $collectMonitoring 0
                & $signInTick
                # The busy marker's refresher (2026-11-14) runs beside the tracks; its lines reach the console here.
                Receive-DemoBusyMarkerOutput
            }
            catch {
                Write-DemoLog -Level Warning -Message ('The policy inventory, T1''s monitoring check, or the Insights app''s sign-in couldn''t be read this time: {0}' -f $_.Exception.Message)
            }
            if ($null -ne $buildJob -and $buildJob.State -notin 'NotStarted', 'Running' -and -not (Test-Path -LiteralPath (Join-Path -Path $handoff -ChildPath 'artifacts.xml'))) {
                # A build process that died without a word: the tracks get its error instead of waiting.
                Write-DemoTrackHandoff -Path $handoff -Name 'artifacts' -Value ([pscustomobject]@{ Bundle = $null; Runner = $null; Error = ('the build process ended ({0}) without a result' -f $buildJob.State) }) -Confirm:$false
            }
            $running = @($jobs.Values | Where-Object { $_.State -in 'NotStarted', 'Running' })
            if ($running.Count -eq 0) {
                break
            }
            if ([DateTime]::UtcNow -ge $Deadline) {
                # Their slow Azure cleanups are skipped, so they stop within seconds (Phase 28 live finding).
                try {
                    Write-DemoTrackHandoff -Path $handoff -Name 'cancel' -Value ([pscustomobject]@{ Reason = 'deadline'; Utc = [DateTime]::UtcNow.ToString('o', [System.Globalization.CultureInfo]::InvariantCulture) }) -Confirm:$false
                }
                catch {
                    Write-DemoLog -Level Debug -Message ('The cancel marker wasn''t written: {0}' -f $_.Exception.Message)
                }
                $null = Stop-DemoRunJob -Job $running
                $runningNames = @($running | ForEach-Object { $_.Name }) -join ', '
                $results.Add((New-DemoResult -CheckId 'DEPLOY.TRACKS' -Area 'infra' -Target 'subscription' -Status 'Fail' -Message ('{0} track(s) were still running after {1} minutes and were stopped: {2}.' -f $running.Count, $TrackTimeoutMinutes, $runningNames) -Remediation 'Run deploy.ps1 -Resume: each track continues after its last finished step.'))
                break
            }
            # Ten seconds, in one-second steps: a Ctrl+C that PowerShell didn't act on ends the wait within a second
            # (Enable-DemoRunCancelWatch; Phase 28 live finding).
            for ($second = 0; $second -lt 10; $second++) {
                if (Test-DemoRunCancelled) {
                    throw [System.OperationCanceledException]::new('deploy.ps1 was stopped (Ctrl+C) before the tracks finished.')
                }
                Start-Sleep -Seconds 1
            }
        }
        & $collect
        foreach ($track in @($jobs.Keys)) {
            if (-not $summaries.Contains($track)) {
                $trackResults[$track].Add((New-DemoResult -CheckId ('DEPLOY.TRACK.{0}' -f $track.ToUpperInvariant()) -Area 'infra' -Target 'subscription' -Status 'Fail' -Message ('Track {0}''s process ended without a summary (job state {1}).' -f $track, $jobs[$track].State) -Remediation 'Run deploy.ps1 -Resume: the track continues after its last finished step.'))
                $summaries[$track] = [pscustomobject]@{ Track = $track; Status = 'Fail'; Steps = @(); Timing = @{}; ReadyUtc = @{} }
            }
            # A job whose process had to be ended still reads Running for about a minute; Remove-Job would wait for it.
            if ($jobs[$track].State -notin 'NotStarted', 'Running', 'Stopping') {
                Remove-Job -Job $jobs[$track] -Force -ErrorAction SilentlyContinue
            }
        }
    }

    try {
        if ($useJobs) {
            $handoff = Initialize-DemoPrivateDirectory -Prefix 'dbhub-tracks'
            # The track processes' private files go here (DBHUB_PRIVATE_ROOT), so they go with the handoff directory even
            # when a stop has to end a process (Phase 28 live finding). It inherits the handoff directory's protection.
            $null = [System.IO.Directory]::CreateDirectory((Join-Path -Path $handoff -ChildPath 'private'))
            if ($needsArtifacts) {
                $buildJob = Start-DemoArtifactBuildJob -HandoffPath $handoff -SkipRunner:$SkipRunner -Confirm:$false
            }
        }

        # 0. Phase 28 live finding (2026-10-30): a rerun after the nightly auto-shutdown, stop-demo.ps1, or a stop found
        # the VMs deallocated, and its first Run Command failed. What's stopped is asked to start now, so it boots while
        # preflight runs; running VMs are only read. Nothing on a first deployment, a what-if, or a run that needs no VM.
        $stoppedStart = $null
        $needsVms = -not $whatIf -and [bool](Get-DemoMemberValue -InputObject $state -Name 'Exists') -and ([bool]$plan.Infrastructure -or @($order).Count -gt 0 -or [bool]$plan.Validation)
        if ($needsVms) {
            $stoppedStart = Request-DemoStoppedStart -Config $Config -SkipT4:$skipT4 -ProgressPath $ProgressPath -Confirm:$false
        }
        else {
            Set-DemoProgressStep -Path $ProgressPath -Id 'StartVms' -State 'Skipped' -Message $(if ([bool](Get-DemoMemberValue -InputObject $state -Name 'Exists')) { 'Not part of this run.' } else { 'Not needed: nothing is deployed yet.' })
        }

        # The Insights app's sign-in (2026-11-05): when the Fabric track runs, it starts now, while the person is still at
        # the keyboard, and runs alongside preflight, the template, and the tracks, none of which waits for it. Only the
        # app's own step waits for it, until its deadline; one that's cancelled, times out, or fails leaves that step to
        # say why, and the run goes on. Whether it's needed comes from the read that started before the guard
        # ($signInCheck; 2026-11-06), which a run without the Fabric track ends here.
        if (-not $whatIf -and @($plan.Tracks['Fabric']) -contains 'Fabric') {
            $appSignIn = Start-DemoFabricAppSignIn -Config $Config -ProgressPath $ProgressPath -Check $signInCheck -Confirm:$false
            & $signInTick
        }
        else {
            Stop-DemoRayfinSignInStatus -Status $signInCheck
            Set-DemoProgressStep -Path $ProgressPath -Id 'Fabric.AppSignIn' -State 'Skipped' -Message $(if ($whatIf) { 'What if: nothing signs in.' } else { 'Not needed: the Fabric track isn''t part of this run.' })
        }

        # 1. Preflight and the T2 source.
        if ($plan.Preflight) {
            $watch = [System.Diagnostics.Stopwatch]::StartNew()
            Set-DemoProgressStep -Path $ProgressPath -Id 'Preflight' -State 'Running' -Message 'Checking access, quotas, sizes, Fabric, and policies before anything is created.'
            $preflight = @(Invoke-DemoPreflight -Config $Config -SkipPolicyInventory:$SkipPolicyInventory -PolicyCacheHours $PolicyCacheHours -SkipProviderRegistration:$whatIf -DeferPolicyInventory:$deferPolicy -SkipRunner:$SkipRunner)
            & $addAll $preflight
            $source = Resolve-DemoT2Source -Config $Config
            $results.Add($source.Result)
            $context.T2Source = $source.Source
            $context.T2SnapshotId = $source.SnapshotId
            if ((& $hasStatus $preflight 'Fail') -or $source.Result.status -eq 'Fail') {
                & $stageResult 'Preflight' 'Fail' 'Preflight has at least one Fail, so nothing was deployed.' 'Fix each Fail above (its remediation says how), then run deploy.ps1 again.'
                if ($null -ne $stoppedStart -and @($stoppedStart.Requested).Count -gt 0) {
                    # What this run asked to start keeps running, and billing (ADR 0016), until a stop.
                    $message = 'This run started {0} while preflight ran; it keeps running until ./scripts/stop-demo.ps1 or the nightly auto-shutdown.' -f (@($stoppedStart.Requested) -join ' and ')
                    $results.Add((New-DemoResult -CheckId 'DEPLOY.VMSTART' -Area 'infra' -Target 'subscription' -Status 'Warning' -Message $message -Evidence ([ordered]@{ vms = @($stoppedStart.Requested); started = @($stoppedStart.Requested); notRunning = @(); afterPreflightFail = $true }) -Remediation 'Fix the preflight Fail, then run ./scripts/deploy.ps1 again; or run ./scripts/stop-demo.ps1 to stop the VMs now.'))
                    Set-DemoProgressStep -Path $ProgressPath -Id 'StartVms' -Status 'Warning' -Message $message
                }
                return $results.ToArray()
            }
            $pick = { param([string] $CheckId, [string] $Key) $item = $preflight | Where-Object { $_.checkId -eq $CheckId } | Select-Object -First 1; Get-DemoMemberValue -InputObject (Get-DemoMemberValue -InputObject $item -Name 'evidence') -Name $Key }
            $mode = [string](& $pick 'PREFLIGHT.POLICY.SQLPUBLIC' 'effectiveNetworkMode')
            if ($mode -in 'public', 'private') {
                $context.NetworkMode = $mode
            }
            $free = & $pick 'PREFLIGHT.T3.FREEOFFER' 'useFreeLimit'
            if ($null -ne $free) {
                $context.T3UseFreeLimit = [bool]$free
            }
            $group = [string](& $pick 'PREFLIGHT.P6.GROUP' 'groupDisplayName')
            if ($group) {
                $context.T3AdminGroupName = $group
            }
            # Whether a policy needs a new T5's private endpoint (2026-11-21, ADR 0027), for the template step.
            $context.T5Policy = ($preflight | Where-Object { $null -ne $_ -and [string]$_.checkId -eq 'PREFLIGHT.POLICY.COSMOSPUBLIC' } | Select-Object -First 1 | ForEach-Object { $_.evidence })
            # Where T4's fallback starts when preflight already ruled sizes out (Phase 28 and its follow-up; for a size
            # t4SkuName sets, since 2026-11-09): the furthest step any of its checks found.
            $t4StartSku = Select-DemoT4StartSku -Sku @(foreach ($checkId in 'PREFLIGHT.T4.SKU', 'PREFLIGHT.T4.CAPABILITY', 'PREFLIGHT.T4.FALLBACK') { [string](& $pick $checkId 'startSku') }) -Order ([string[]]@(@('') + @(Get-DemoT4FallbackOrder -Config $Config)))
            if ($deferPolicy) {
                Write-DemoLog -Message ('networkMode is {0}, so the policy inventory runs alongside the deployment instead of before it; its results come at the end.' -f [string]$Config['networkMode'])
                $policyJob = Start-DemoPolicyInventoryJob -Config $Config -CacheHours $PolicyCacheHours -Confirm:$false
            }
            & $ensureContext
            $mark.Invoke('Preflight', $watch)
            & $stageResult 'Preflight' 'Pass' (Get-DemoPreflightPassText -NetworkMode ([string]$context.NetworkMode) -T3UseFreeLimit ([bool]$context.T3UseFreeLimit) -T2Source ([string]$context.T2Source))
            # A monthly ceiling that only warns (2026-11-19, the re-review of 0590bbe): T5's container priced all month only
            # because nothing automatic deletes it, or a T4 size the person didn't choose; the status page says so, with the fix.
            $ceilingWarning = @($preflight | Where-Object { $null -ne $_ -and [string]$_.checkId -eq 'PREFLIGHT.COST.MONTHLY' -and [string]$_.status -eq 'Warning' }) | Select-Object -First 1
            if ($null -ne $ceilingWarning) {
                $ceilingText = [string](Get-DemoMemberValue -InputObject $ceilingWarning.evidence -Name 'ceilingWarning')
                if (-not $ceilingText) {
                    $ceilingText = [string]$ceilingWarning.message
                }
                Add-DemoProgressStepNote -Path $ProgressPath -Id 'Preflight' -Status 'Warning' -Note ('Cost (PREFLIGHT.COST.MONTHLY): {0} {1}' -f $ceilingText, [string]$ceilingWarning.remediation) -MaxLength 2000
            }
            & $signInTick
        }
        if (-not $whatIf) {
            & $ensureContext
            Set-DemoProgressPlan -Path $ProgressPath -Plan $plan -Resume:$Resume -T2Source ([string]$context.T2Source) -ResendNote $resend.Notes
            # The tracks' records describe this run before any track writes, and before the template reads the group's tags
            # (Phase 28 live finding, 2026-10-30: a fresh run's failed Fabric step kept an earlier run's record, and the next
            # plain deploy.ps1 resumed past it). A run that starts over clears them all; any other run lowers those of the
            # tracks it runs from an earlier step. T2's early Restore writes only after the template's resource group update.
            $reset = Get-DemoTrackRecordReset -Plan $plan -State $state -FreshStart:(-not $Resume -and (-not $FromStage -or $FromStage -eq 'Preflight'))
            if ($reset.Count -gt 0) {
                try {
                    Set-DemoDeploymentState -Config $Config -Value $reset -Confirm:$false
                    # The validation's $trackFinished reads a track this run doesn't start from $state.
                    foreach ($key in $reset.Keys) {
                        if ($null -ne $state.PSObject.Properties[$key]) {
                            $state.$key = $reset[$key]
                        }
                    }
                    Write-DemoLog -Message ('The track records an earlier run left were reset ({0}), so a later resume can''t skip a step this run doesn''t finish.' -f ((@($reset.Keys | Sort-Object) | ForEach-Object { $_ -replace '^Track', '' }) -join ', '))
                }
                catch {
                    Write-DemoLog -Level Warning -Message ('The track records an earlier run left couldn''t be reset, so a later resume could skip a step this run doesn''t finish: {0}' -f (Protect-DemoText -Text $_.Exception.Message))
                }
            }
        }

        # The VMs that were stopped run before anything needs them: the tracks' Run Commands, and the template's
        # extensions. A VM that doesn't start stops the run here, with the next action (DEPLOY.VMSTART).
        if ($null -ne $stoppedStart) {
            $started = @(Wait-DemoStoppedStart -Config $Config -Request $stoppedStart -ProgressPath $ProgressPath -ActivityProfile $activity)
            & $addAll $started
            if (@($started | Where-Object { [string]$_.checkId -eq 'DEPLOY.VMSTART' -and [string]$_.status -eq 'Fail' }).Count -gt 0) {
                return $results.ToArray()
            }
            # A VM that was already running may still serve an earlier run's incidents: its targets get the interim
            # baseline before the tracks' Run Commands reach it, and the switch below brings the profile back (2026-11-03).
            # One this run started got it as soon as it ran (Wait-DemoStoppedStart; review of PR 16, 2026-11-04).
            $alreadyRunning = Get-DemoMemberValue -InputObject $stoppedStart -Name 'Running'
            Invoke-DemoActivityQuiet -Config $Config -ActivityProfile $activity -VmName @($alreadyRunning) -RequestedBy 'deploy'
        }

        # 2. The track processes, a few seconds apart, so their guards run while the template deploys.
        if ($useJobs) {
            & $ensureContext
            $context['HandoffPath'] = $handoff
            $context['HandoffTimeoutMinutes'] = $TrackTimeoutMinutes

            # A golden T2 starts its Restore once the template has deployed archost01 in this run; a deployment
            # record older than two minutes before now belongs to an earlier run.
            $context['EarlyT2'] = [bool]$plan.Infrastructure -and [string]$context.T2Source -eq 'golden'
            $context['EarlyStartUtc'] = [DateTime]::UtcNow.AddMinutes(-2).ToString('o', [System.Globalization.CultureInfo]::InvariantCulture)
            $delay = 0
            foreach ($track in $order) {
                Write-DemoLog -Message ('Starting track {0}: {1}.' -f $track, (@($plan.Tracks[$track]) -join ', '))
                $jobs[$track] = Start-DemoDeploymentTrackJob -Config $Config -Track $track -Context $context -Step @($plan.Tracks[$track]) -DelaySeconds $delay -Confirm:$false
                $trackResults[$track] = [System.Collections.Generic.List[object]]::new()
                $delay += 5
            }
        }

        # Phase 28 live finding (2026-10-30): T1's monitoring plugin can stop after a restart, hours after start-demo.ps1
        # found it running, and a run whose T1 track has no Monitoring step (it finished in an earlier run) didn't notice
        # until DONE's telemetry check failed. Once the VMs run, it's checked on every run that ends with the validation:
        # beside the tracks in its own process, so reading them never waits for it, or here without one.
        if ($checkT1Monitoring) {
            $occasion = if ($null -ne $stoppedStart -and $stoppedStart.Vms.Contains('sqlvm01')) { 'the start' } else { 'the deployment' }
            if ($useJobs) {
                $monitorCheck.Job = Start-DemoT1MonitoringJob -Config $Config -Occasion $occasion -ProgressPath $ProgressPath -HandoffPath $handoff -Confirm:$false
            }
            else {
                $results.Add((Invoke-DemoT1MonitoringCheck -Config $Config -Occasion $occasion -ProgressPath $ProgressPath))
            }
        }

        # 3. Infrastructure.
        $loaderSettings = $null
        if ($plan.Infrastructure) {
            $watch = [System.Diagnostics.Stopwatch]::StartNew()
            & $ensureContext
            Set-DemoProgressStep -Path $ProgressPath -Id 'Infrastructure' -State 'Running' -Message 'Deploying the template (about 7 to 9 minutes).'
            $firstDeployment = -not $whatIf -and -not [bool](Get-DemoMemberValue -InputObject $state -Name 'Exists')
            $deployArguments = @{
                Config                  = $Config
                Action                  = $(if ($whatIf) { 'WhatIf' } else { 'Create' })
                NetworkMode             = $context.NetworkMode
                T3UseFreeLimit          = [bool]$context.T3UseFreeLimit
                T3AdminGroupDisplayName = [string]$context.T3AdminGroupName
                # An existing T4 whose size the configuration doesn't set moves to the default (2026-11-04, ADR 0019).
                ScaleT4                 = $true
                # The wait for a T4 server Azure refused shows on the Infrastructure and T4 rows (2026-11-09).
                ProgressPath            = $ProgressPath
                # A new T5's private endpoint, only when a policy needs it (2026-11-21, ADR 0027).
                T5Policy                = $context.T5Policy
            }
            if ($context.T2Source -eq 'golden' -and $context.T2SnapshotId) {
                $deployArguments['T2OsDiskSourceId'] = $context.T2SnapshotId
            }
            if ($t4StartSku) {
                $deployArguments['T4StartSku'] = $t4StartSku
            }
            if (-not $plan.Preflight) {
                # Without preflight's cost checks, T4 that doesn't exist yet is priced before it's created (#26, 2026-11-17).
                $deployArguments['PriceT4Creation'] = $true
            }
            if (-not $whatIf -and -not $skipT4 -and @($results | Where-Object { [string]$_.checkId -eq 'DEPLOY.T4.START' -and [string]$_.status -eq 'Pass' }).Count -eq 0) {
                # A stopped flexible server rejects every other management operation, including the template's
                # update, so a stopped T4 starts first (Phase 24, ADR 0019), unless this run already started it. Not
                # selected when T4 doesn't exist yet.
                $t4Start = Invoke-DemoT4PowerAction -Config $Config -Action Start -WaitMinutes 20 -CheckPrefix DEPLOY
                if ($t4Start.status -ne 'Not selected') {
                    $results.Add($t4Start)
                }
            }
            $deployment = Invoke-DemoTemplateDeployment @deployArguments
            & $addAll $deployment.Results
            if ($whatIf) {
                & $stageResult 'Infrastructure' 'Not selected' 'What if: the template''s what-if ran; nothing was deployed, and the tracks were skipped.'
                # Nor is the history report's snapshot taken, which a deployment takes at its end (2026-11-06).
                $results.Add((Invoke-DemoHistorySnapshotStep -Config $Config -WhatIfRun -SkipFabric:$SkipFabric -ProgressPath $ProgressPath))
                $results.Add((Invoke-DemoKeptValueEndStep -Config $Config -WhatIfRun -SkipFabric:$SkipFabric -ProgressPath $ProgressPath))
                return $results.ToArray()
            }
            if (-not $deployment.Succeeded) {
                & $stageResult 'Infrastructure' 'Fail' 'The template deployment failed, so the tracks stopped; what they finished before it is reported.' 'Fix the cause in DEPLOY.TEMPLATE, then run deploy.ps1 -Resume.'
                if ($useJobs) {
                    # The tracks stop; what they did before (T2's restore, T1's group membership) is reported.
                    Write-DemoTrackHandoff -Path $handoff -Name 'infrastructure' -Value ([pscustomobject]@{ Succeeded = $false; Message = 'the template deployment failed (DEPLOY.TEMPLATE).' }) -Confirm:$false
                    & $finishJobs ([DateTime]::UtcNow.AddMinutes($TrackTimeoutMinutes))
                    foreach ($track in $trackResults.Keys) {
                        & $addAll @($trackResults[$track])
                    }
                }
                return $results.ToArray()
            }
            $context.T3UseFreeLimit = [bool]$deployment.T3UseFreeLimit
            $loaderSettings = $deployment.Outputs['loaderSettings']
            # What T4 got (the fallback can change its size or leave it out): the tracks use it.
            $deployedT4 = Get-DemoMemberValue -InputObject $deployment -Name 'T4Enabled'
            if ($null -ne $deployedT4) {
                $deployedSku = [string](Get-DemoMemberValue -InputObject $deployment -Name 'T4SkuName')
                if ([bool]$deployedT4 -ne (Test-DemoT4Enabled -Config $Config) -or ([bool]$deployedT4 -and $deployedSku -and $deployedSku -ne (Get-DemoT4SkuName -Config $Config))) {
                    $Config = if ([bool]$deployedT4 -and $deployedSku) { Copy-DemoT4Config -Config $Config -Source deployed -SkuName $deployedSku } else { Copy-DemoT4Config -Config $Config -Source deployed -Off }
                    $skipT4 = -not [bool]$deployedT4
                }
            }
            # T5 left out because Azure didn't create its account (review, 2026-11-19): the rest of the run, the tracks
            # included, goes on without it, and its rows say why.
            $t5LeftOutText = ''
            $deployedT5 = Get-DemoMemberValue -InputObject $deployment -Name 'T5Enabled'
            if ($null -ne $deployedT5 -and -not [bool]$deployedT5 -and (Test-DemoT5Enabled -Config $Config)) {
                $t5LeftOutText = [string](Get-DemoMemberValue -InputObject $deployment -Name 'T5LeftOut')
                $Config = Copy-DemoT5OffConfig -Config $Config -Reason $t5LeftOutText
                $t5Warning = @($results | Where-Object { [string]$_.checkId -eq 'DEPLOY.T5' }) | Select-Object -Last 1
                Set-DemoProgressStep -Path $ProgressPath -Id 'T5.Checks', 'T5.Telemetry' -State 'Skipped' -Status 'Warning' -Message $(if ($null -ne $t5Warning) { [string]$t5Warning.message } else { 'T5 is left out of this run: Azure didn''t create its account.' })
            }
            if ($firstDeployment) {
                # What the template created runs and bills from now on, even when the run stops: the ending names it when
                # the run isn't DONE. Only after the template succeeded, and T4 only when it was deployed (Phase 28 review:
                # a failed template, or the Burstable fallback ending without T4, named what didn't exist).
                Add-DemoProgressStartedVm -Path $ProgressPath -Name (@('sqlvm01', (Get-DemoHostVmName -Config $Config)) + @(if (-not $skipT4) { 'T4' }))
            }
            try {
                Set-DemoDeploymentState -Config $Config -Value @{ Stage = 'Infrastructure'; NetworkMode = $context.NetworkMode; T3UseFreeLimit = [bool]$context.T3UseFreeLimit; T3AdminGroupName = [string]$context.T3AdminGroupName; T2Source = $(if ($context.T2Source -eq 'golden') { 'golden' } elseif ($context.T2Source -like 'existing-*') { $context.T2Source -replace '^existing-', '' } else { 'build' }) } -Confirm:$false
            }
            catch {
                Write-DemoLog -Level Warning -Message ('The infrastructure is deployed, but its state wasn''t recorded: {0}' -f $_.Exception.Message)
            }
            $mark.Invoke('Infrastructure', $watch)
            # The status page and the run's results say what T4's fallback did (Phase 28 follow-up).
            $infrastructureText = 'The infrastructure is deployed (archost01''s disk: {0}).' -f $(if ($deployArguments.Contains('T2OsDiskSourceId')) { 'restored from ' + ($context.T2SnapshotId -replace '^.*/', '') } else { 'as before' })
            $t4NoteValue = [string](Get-DemoMemberValue -InputObject $deployment -Name 'T4Note')
            if ($t4NoteValue) {
                $infrastructureText += ' ' + $t4NoteValue
            }
            if ($t5LeftOutText) {
                $infrastructureText += ' T5 is left out of this run: Azure didn''t create its account (DEPLOY.T5 says why, with the fix).'
            }
            # T4's row on the status page says an automatic size change too (2026-11-09): its track gets the notice.
            # Get-DemoMemberValue keeps an array whole, so the results are unrolled from a variable.
            $deploymentResults = Get-DemoMemberValue -InputObject $deployment -Name 'Results'
            $sizeChange = @(@($deploymentResults) | Where-Object { $null -ne $_ -and [string]$_.checkId -eq 'DEPLOY.T4.FALLBACK' }) | Select-Object -Last 1
            $context['T4Notice'] = if ($null -ne $sizeChange) { [string]$sizeChange.message } else { '' }
            # T4 created over a cost ceiling, or without a price, by a run without preflight (#26): the step is a Warning.
            $overCeiling = @(@($deploymentResults) | Where-Object { $null -ne $_ -and [string]$_.checkId -eq 'DEPLOY.T4.SIZE' -and [string](Get-DemoMemberValue -InputObject $_.evidence -Name 'outcome') -eq 'Create' }).Count -gt 0
            & $stageResult 'Infrastructure' $(if ($overCeiling -or $t5LeftOutText) { 'Warning' } else { 'Pass' }) $infrastructureText
            if ((Get-DemoKeyVaultSetting -Config $Config).Enabled) {
                & $addAll @(Initialize-DemoKeyVault -Config $Config -Confirm:$false)
            }
        }
        if ($StopAfter -in 'Preflight', 'Infrastructure') {
            # The nightly safety stop (ADR 0024) and the session control's Azure part (ADR 0026) come with what the template
            # deployed, as in a full run.
            if ($StopAfter -eq 'Infrastructure' -and $plan.Infrastructure -and -not $whatIf) {
                Write-DemoLog -Message 'Setting up the nightly safety stop (ADR 0024).'
                $safetyResults = @(Invoke-DemoSafetyStopSetup -Config $Config -ConfigPath $ConfigPath -Confirm:$false)
                & $addAll $safetyResults
                # Preflight counted this safety stop (2026-11-19, option 2): when its setup didn't put it in place, the worst case
                # without it, on the console and the Infrastructure row (DEPLOY.COST.T4RESTART).
                $planResult = New-DemoSafetyStopPlanResult -Result $results.ToArray() -SetupResult $safetyResults -Config $Config -ConfigPath $ConfigPath
                if ($null -ne $planResult) {
                    $results.Add($planResult)
                    Write-DemoLog -Level Warning -Message ('{0} {1}' -f $planResult.message, $planResult.remediation)
                    Add-DemoProgressStepNote -Path $ProgressPath -Id 'Infrastructure' -Status 'Warning' -Note ('{0} {1}' -f $planResult.message, $planResult.remediation)
                }
                Write-DemoLog -Message 'Setting up the session control (ADR 0026).'
                & $addAll @(Invoke-DemoControlDeployStep -Config $Config -ConfigPath $ConfigPath -Part Azure -ProgressPath $ProgressPath -SkipFabric)
                & $addAll @(Update-DemoT5ContainerLifecycle -Config $Config -ConfigPath $ConfigPath -ProgressPath $ProgressPath -PriorResult $results.ToArray() -Confirm:$false)
            }
            & $applyPolicy 15
            # T5's container lifecycle once more (2026-11-19, F14), as at a full run's end: its first check ran right after the
            # control's roles were granted. Only when this run granted the role and that check didn't see it.
            if (-not $whatIf) {
                $null = Invoke-DemoT5LifecycleRecheck -Config $Config -ConfigPath $ConfigPath -ProgressPath $ProgressPath -Results $results
            }
            $results.Add((New-DemoResult -CheckId 'DEPLOY.SUMMARY' -Area 'infra' -Target 'subscription' -Status $(if (& $hasStatus $results.ToArray() 'Fail') { 'Fail' } else { 'Pass' }) -Message ('Stopped after {0} (-StopAfter).' -f $StopAfter)))
            return $results.ToArray()
        }
        & $ensureContext

        # The loader settings come from the template; a run that skipped it reads the last deployment's outputs, which
        # an older template wrote without T4's read replica (2026-11-13 live finding: Add-DemoT4ReplicaLoaderSetting).
        if ($null -eq $loaderSettings -and $needsArtifacts) {
            $outputs = Invoke-DemoAz -SubscriptionId ([string]$Config['subscriptionId']) -ArgumentList @('deployment', 'sub', 'show', '--name', (Get-DemoMainDeploymentName -Config $Config), '--query', 'properties.outputs.loaderSettings.value', '--output', 'json') -AsJson -AllowFailure
            $loaderSettings = Add-DemoT4ReplicaLoaderSetting -Config $Config -LoaderSettings $outputs
        }
        $context['LoaderSettings'] = $loaderSettings
        if ($useJobs) {
            Write-DemoTrackHandoff -Path $handoff -Name 'infrastructure' -Value ([pscustomobject]@{ Succeeded = $true; LoaderSettings = $loaderSettings; T3UseFreeLimit = [bool]$context.T3UseFreeLimit; T4Enabled = (Test-DemoT4Enabled -Config $Config); T4SkuName = $(if (Test-DemoT4Enabled -Config $Config) { Get-DemoT4SkuName -Config $Config } else { '' }); T4Notice = [string]$context['T4Notice']; T5Enabled = (Test-DemoT5Enabled -Config $Config); T5LeftOut = [string]$Config['t5LeftOut']; Message = '' }) -Confirm:$false
        }
        elseif ($needsArtifacts) {
            try {
                $context['Bundle'] = New-DemoBootstrapBundle -Confirm:$false
                $context['Runner'] = if ($SkipRunner) { $null } else { Publish-DemoWorkloadRunner -Confirm:$false }
            }
            catch {
                $results.Add((New-DemoResult -CheckId 'DEPLOY.ARTIFACTS.BUILD' -Area 'infra' -Target 'subscription' -Status 'Fail' -Message ('The bootstrap bundle or the workload runner couldn''t be built: {0}' -f (Protect-DemoText -Text $_.Exception.Message)) -Remediation (Get-DemoArtifactBuildRemediation -Message $_.Exception.Message)))
                return $results.ToArray()
            }
        }
        # The nightly safety stop (ADR 0024), on every run, a resumed one too: here, after the tracks got the template's
        # handoff, so none of them waits for it. Its problems are Warnings, never a Fail.
        if (-not $whatIf) {
            Write-DemoLog -Message 'Setting up the nightly safety stop (ADR 0024).'
            $safetyResults = @(Invoke-DemoSafetyStopSetup -Config $Config -ConfigPath $ConfigPath -Confirm:$false)
            & $addAll $safetyResults
            # Preflight counted this safety stop (2026-11-19, option 2): when its setup didn't put it in place, the worst case
            # without it, on the console and the Infrastructure row (DEPLOY.COST.T4RESTART).
            $planResult = New-DemoSafetyStopPlanResult -Result $results.ToArray() -SetupResult $safetyResults -Config $Config -ConfigPath $ConfigPath
            if ($null -ne $planResult) {
                $results.Add($planResult)
                Write-DemoLog -Level Warning -Message ('{0} {1}' -f $planResult.message, $planResult.remediation)
                Add-DemoProgressStepNote -Path $ProgressPath -Id 'Infrastructure' -Status 'Warning' -Note ('{0} {1}' -f $planResult.message, $planResult.remediation)
            }
            # The session control's Azure part (ADR 0026), the same way: while the tracks run, never a Fail. A control set up
            # before 2026-11-14 is adopted; its runbooks get this code, and its roles what this code needs.
            Write-DemoLog -Message 'Setting up the session control (ADR 0026).'
            & $addAll @(Invoke-DemoControlDeployStep -Config $Config -ConfigPath $ConfigPath -Part Azure -ProgressPath $ProgressPath -SkipFabric:$SkipFabric)
            # T5's container lifecycle (2026-11-19, ADR 0027), once the control's role and runbooks are up to date: Session
            # when Run all can create the container again, so the stops delete it; a Warning otherwise. Never a Fail.
            & $addAll @(Update-DemoT5ContainerLifecycle -Config $Config -ConfigPath $ConfigPath -ProgressPath $ProgressPath -PriorResult $results.ToArray() -Confirm:$false)
        }

        # 4. The tracks.
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        if ($InProcess) {
            foreach ($track in $order) {
                $outcome = Invoke-DemoDeploymentTrack -Config $Config -Track $track -Context $context -Step @($plan.Tracks[$track])
                $trackResults[$track] = @($outcome.Results)
                $summaries[$track] = $outcome
            }
        }
        else {
            & $finishJobs ([DateTime]::UtcNow.AddMinutes($TrackTimeoutMinutes))
            $built = if ($needsArtifacts -and $handoff) { Read-DemoTrackHandoff -Path $handoff -Name 'artifacts' } else { $null }
            $buildError = [string](Get-DemoMemberValue -InputObject $built -Name 'Error')
            if ($buildError) {
                $results.Add((New-DemoResult -CheckId 'DEPLOY.ARTIFACTS.BUILD' -Area 'infra' -Target 'subscription' -Status 'Fail' -Message ('The bootstrap bundle or the workload runner couldn''t be built: {0}' -f $buildError) -Remediation (Get-DemoArtifactBuildRemediation -Message $buildError)))
            }
        }
        # The tracks are done, the Insights app's step with them: a sign-in still open is stopped now, and its record (never
        # a Fail) is added.
        & $signInTick -Final
        # The deferred policy inventory has had the whole run; it gets up to 5 more minutes.
        & $applyPolicy 5
        # T1's monitoring check matters to DONE's telemetry checks, which run once every track finished: it gets up to 20
        # more minutes then (a restart that doesn't take is about 16 at most), and none when a track didn't pass.
        & $collectMonitoring $(if (@($summaries.Values | Where-Object { [string]$_.Status -ne 'Pass' }).Count -eq 0) { 20 } else { 0 })
    }
    finally {
        # Finished, failed, or stopped (Ctrl+C): no job process outlives deploy.ps1, within seconds, and the handoff
        # directory goes, with the tracks' private files in it. A job still running gets the cancel marker first, so its
        # slow Azure cleanups (Run Command deletes, a leftover Bastion's removal, the host password's rotation) are left
        # to the next deploy.ps1 or stop-demo.ps1 instead of holding the stop for minutes (Phase 28 live finding).
        $runJobs = @(@($jobs.Values) + @($buildJob) + @($policyJob) + @($monitorCheck.Job) | Where-Object { $null -ne $_ })
        if ($handoff -and @($runJobs | Where-Object { $_.State -in 'NotStarted', 'Running', 'Stopping' }).Count -gt 0) {
            try {
                Write-DemoTrackHandoff -Path $handoff -Name 'cancel' -Value ([pscustomobject]@{ Reason = 'stopped'; Utc = [DateTime]::UtcNow.ToString('o', [System.Globalization.CultureInfo]::InvariantCulture) }) -Confirm:$false
            }
            catch {
                Write-DemoLog -Level Debug -Message ('The cancel marker wasn''t written: {0}' -f $_.Exception.Message)
            }
        }
        $ended = @(Stop-DemoRunJob -Job $runJobs)
        if ($ended.Count -gt 0) {
            Write-DemoLog -Level Warning -Message ('Stopped: {0} ended at once; the next ./scripts/deploy.ps1 continues their work.' -f ($ended -join ', '))
        }
        # The Insights app's sign-in, when the run ended or was stopped before it settled.
        Stop-DemoFabricAppSignIn -SignIn $appSignIn
        # The VMs the track processes may have left on the interim baseline, noted in this process before their handoff
        # directory goes: the switch below, or Complete-DemoDeploymentRun's when the run stops before it (2026-11-03).
        foreach ($vm in @(Get-DemoActivitySwitchVm -HandoffPath $handoff)) {
            Register-DemoActivitySwitch -VmName $vm
        }
        if ($handoff) {
            Remove-DemoPrivateDirectory -Path $handoff -Confirm:$false | Out-Null
        }
    }
    foreach ($track in $trackResults.Keys) {
        & $addAll @($trackResults[$track])
    }
    $mark.Invoke('Tracks', $watch)
    foreach ($track in $summaries.Keys) {
        $summary = $summaries[$track]
        $status = [string]$summary.Status
        $message = 'Track {0}: {1}; finished steps: {2}.' -f $track, $status, $(if (@($summary.Steps).Count) { @($summary.Steps) -join ', ' } else { 'none' })
        $resultStatus = switch ($status) { 'Pass' { 'Pass' } 'Background' { 'Manual action required' } 'Open' { 'Warning' } default { 'Fail' } }
        $results.Add((New-DemoResult -CheckId ('DEPLOY.TRACK.{0}' -f $track.ToUpperInvariant()) -Area 'infra' -Target $(if ($track -eq 'Fabric') { 'fabric' } else { $track }) -Status $resultStatus -Message $message -Evidence ([ordered]@{ steps = @($summary.Steps); timing = $summary.Timing; readyUtc = $summary.ReadyUtc; early = @(Get-DemoMemberValue -InputObject $summary -Name 'Early') })))
    }

    # 5. Validation.
    $validationWatch = [System.Diagnostics.Stopwatch]::StartNew()
    $t1Done = $summaries.Contains('T1') -and [string]$summaries['T1'].Status -eq 'Pass'
    $t2Done = $summaries.Contains('T2') -and [string]$summaries['T2'].Status -eq 'Pass'
    $fabricDone = $summaries.Contains('Fabric') -and [string]$summaries['Fabric'].Status -eq 'Pass'
    $t4Done = $summaries.Contains('T4') -and [string]$summaries['T4'].Status -eq 'Pass'
    # A track this run didn't start counts as finished when an earlier run finished it (the state's Track* tags).
    $trackFinished = {
        param([string] $Track, [string] $LastStep)
        if ($summaries.Contains($Track)) {
            return ([string]$summaries[$Track].Status -eq 'Pass')
        }
        return ([string](Get-DemoMemberValue -InputObject $state -Name ('Track{0}' -f $Track)) -eq $LastStep)
    }
    $allTracksDone = (& $trackFinished 'T1' ([string]@((Get-DemoTrackStep -Track 'T1').Keys)[-1])) -and (& $trackFinished 'T2' 'Telemetry') -and ($skipT4 -or (& $trackFinished 'T4' 'Telemetry')) -and ($SkipFabric -or (& $trackFinished 'Fabric' 'Fabric'))
    $installMode = if ([string]$Config['t2SqlInstallMode']) { [string]$Config['t2SqlInstallMode'] } else { 'JumpstartImage' }
    $skipT5 = -not (Test-DemoT5Enabled -Config $Config)
    $requirement = Get-DemoDoneRequirement -InstallMode $installMode -SkipFabric:$SkipFabric -SkipT5:$skipT5
    $validationStart = $results.Count
    # When T5's metrics passed in this run's validation, for the timing's targetReadyUtc (ADR 0027).
    $t5ReadyUtc = ''
    # Whether DONE's checks ran, which the history report's snapshot at the end needs (2026-11-06).
    $doneChecked = $false
    if ($plan.Validation) {
        Set-DemoProgressStep -Path $ProgressPath -Id 'Validation' -State 'Running' -Message 'Checking Database Hub''s estate, telemetry, and metrics, and the Fabric items.'
        # T4's estate only when it's deployed: the Burstable fallback can leave it out of this run (Phase 28). T5's with T1's
        # track, which checks it (ADR 0027).
        $estateTargets = @(@(if ($t1Done) { 'T1', 'T3' }) + @(if ($t2Done) { 'T2' }) + @(if ($t4Done -and -not $skipT4) { 'T4' }) + @(if ($t1Done -and -not $skipT5) { 'T5' }))
        if ($estateTargets.Count -gt 0) {
            & $addAll @(Test-DemoHubEstate -Config $Config -Target $estateTargets)
        }
        if ($t1Done -and -not $skipT5) {
            # T5's Azure Monitor metrics (ADR 0027), which Database Hub's Cosmos DB views chart: T1's activity has sent it
            # requests since T1's Activity step, so they've had the whole run to arrive. A resumed run whose T1 track
            # finished earlier reads them in DONE's checks below.
            Set-DemoProgressStep -Path $ProgressPath -Id 'T5.Telemetry' -State 'Running' -Message 'Reading T5''s normalized RU, requests, and 429s in Azure Monitor.'
            $t5Metrics = Test-DemoT5MetricFlow -Config $Config -AccountId ([string](Get-DemoT5Name -Config $Config).AccountId) -WaitMinutes $TelemetryWaitMinutes
            $results.Add($t5Metrics)
            Set-DemoProgressStep -Path $ProgressPath -Id 'T5.Telemetry' -Status ([string]$t5Metrics.status) -Message ([string]$t5Metrics.message)
            if ([string]$t5Metrics.status -eq 'Pass') {
                $t5ReadyUtc = [DateTime]::UtcNow.ToString('o', [System.Globalization.CultureInfo]::InvariantCulture)
            }
        }
        if ($t1Done) {
            # T1's AssociatedServices step must have converged: unified inventory lists only the engine. A Fail, not a
            # Warning (live, 2026-10-22), after up to 10 minutes for inventory to catch up with the step.
            $results.Add((Test-DemoSqlVmAssociatedService -Config $Config -WaitMinutes 10 -ListedStatus 'Fail'))
        }
        $current = Get-DemoDeploymentState -Config $Config
        if ($t1Done -and $current.RunnerSha256) {
            $status = Invoke-DemoWorkloadCommand -Config $Config -Target 'T1' -ArgumentList 'status', '--json' -TimeoutSeconds 300 -Confirm:$false
            $results.Add($status.Result)
        }
        if (& $trackFinished 'T1' ([string]@((Get-DemoTrackStep -Track 'T1').Keys)[-1])) {
            # The Database Agent loop's one manual step, once per deployment (2026-11-18): under "Please confirm" on the
            # status page and in the run's summary, with Database Hub's link and T3's exact database (HUB.AGENT.T3). Also when
            # an earlier run finished T1, so a resumed run's DONE still lists it (F10, 2026-11-19); it's pure, so nothing
            # more runs for it.
            $agentItem = Get-DemoT3AgentSetupItem -Config $Config -ServerName ('azuresql01-{0}' -f [string](Get-DemoMemberValue -InputObject (Get-DemoMemberValue -InputObject $current -Name 'Tags') -Name 'deploymentId'))
            if ($null -ne $agentItem) {
                $results.Add($agentItem)
            }
        }
        if ($fabricDone) {
            # The T3 gate's extended property: T1's track read it (T3.PROPERTY); a resumed run reads it from T1 now.
            $property = @($results) | Where-Object { [string]$_.checkId -eq 'T3.PROPERTY' -and [string]$_.status -in 'Pass', 'Fail' } | Select-Object -Last 1
            if ($null -eq $property) {
                $run = Invoke-DemoT3SqlFromT1 -Config $Config -Name Status -CheckId 'T3.PROPERTY' -MaxLoginWaitSeconds 120 -Confirm:$false
                if ($run.Status -eq 'Pass') {
                    $value = [string](Get-DemoMemberValue -InputObject (@($run.Rows) | Select-Object -First 1) -Name 'performance_monitoring')
                    $property = [pscustomobject]@{ status = $(if ($value -eq 'true') { 'Pass' } else { 'Fail' }); message = [string]$run.Message }
                }
            }
            $propertyCheck = $null
            if ($null -ne $property) {
                $answer = $property
                $propertyCheck = { param($Settings) $null = $Settings; $answer }.GetNewClosure()
            }
            & $addAll @(Invoke-DemoFabricStage -Config $Config -ConfigPath $ConfigPath -CheckDashboardData -T3PerformanceMonitoringCheck $propertyCheck)
        }
        # DONE (Phase 28, brief item 16): once every track this configuration has is finished, with no Fail, each DONE
        # requirement this run's results don't show passing is checked now, read-only, so a resumed run judges every
        # target and not only the ones it worked on. A target whose telemetry didn't come gets its monitoring checked,
        # and its telemetry once more, before the run is judged (Invoke-DemoTelemetryCheck; Phase 28 live finding).
        if ($allTracksDone -and -not (& $hasStatus $results.ToArray() 'Fail')) {
            # A T4 this run's template didn't create (Azure refused every size) isn't checked: its requirements stay unmet,
            # so the run isn't DONE and the clock doesn't stop (2026-11-09: T4 is part of every deployment).
            $gateRequirement = if ($skipT4) { @($requirement | Where-Object { $_ -notin 'HUB.ESTATE.T4', 'METRICS.T4' }) } else { $requirement }
            & $addAll @(Invoke-DemoDoneGate -Config $Config -Result $results.ToArray() -Requirement $gateRequirement -TelemetryWaitMinutes $TelemetryWaitMinutes -ProgressPath $ProgressPath)
            $doneChecked = $true
        }
        try {
            Set-DemoDeploymentState -Config $Config -Value @{ Stage = $(if ($allTracksDone) { 'Validation' } elseif ($t1Done) { 'Monitoring' } else { 'Infrastructure' }) } -Confirm:$false
        }
        catch {
            Write-DemoLog -Level Warning -Message ('The validation ran, but the stage wasn''t recorded: {0}' -f $_.Exception.Message)
        }
        # What only a person can confirm, and the non-blocking parts (the Insights app), don't make this step look blocked
        # (Phase 28 live finding); the Hub tenant setting by its latest read (Phase 28 review).
        $runSoFar = $results.ToArray()
        $validationStatus = Get-DemoWorstStatus -Status @($results | Select-Object -Skip $validationStart | Where-Object { -not (Test-DemoConfirmOnlyResult -Result $_ -Context $runSoFar) -and -not (Test-DemoNonBlockingResult -Result $_) } | ForEach-Object { [string]$_.status })
        Set-DemoProgressStep -Path $ProgressPath -Id 'Validation' -Status $(if ($validationStatus) { $validationStatus } else { 'Pass' }) -Message $(if ($allTracksDone) { 'Database Hub''s estate, telemetry, and metrics checked for every target.' } else { 'Checked what finished; the rest waits for the unfinished tracks.' })
    }
    $mark.Invoke('Validation', $validationWatch)

    # 6. Timing and the summary.
    $all = $results.ToArray()
    $ready = [ordered]@{}
    foreach ($summary in $summaries.Values) {
        $readyValue = Get-DemoMemberValue -InputObject $summary -Name 'ReadyUtc'
        if ($readyValue -is [System.Collections.IDictionary]) {
            foreach ($key in $readyValue.Keys) {
                $ready[[string]$key] = [string]$readyValue[$key]
            }
        }
    }
    if ($t5ReadyUtc) {
        $ready['T5'] = $t5ReadyUtc
    }
    # The clock stops when DONE's requirements pass (ADR 0018, section 1, as amended by Phase 28: T4 included).
    $clockStopped = $allTracksDone -and (Test-DemoDoneEvidence -Result $all -Requirement $requirement).Complete
    $trackTiming = [ordered]@{}
    foreach ($track in $summaries.Keys) {
        $trackTiming[$track] = [ordered]@{ status = [string]$summaries[$track].Status; steps = $summaries[$track].Timing; startedUtc = [string](Get-DemoMemberValue -InputObject $summaries[$track] -Name 'StartedUtc'); firstStepUtc = [string](Get-DemoMemberValue -InputObject $summaries[$track] -Name 'FirstStepUtc'); endedUtc = [string](Get-DemoMemberValue -InputObject $summaries[$track] -Name 'EndedUtc'); early = @(Get-DemoMemberValue -InputObject $summaries[$track] -Name 'Early') }
    }
    $minutes = [math]::Round($clock.Elapsed.TotalMinutes, 1)
    $timing = [ordered]@{ startUtc = $startUtc.ToString('o', [System.Globalization.CultureInfo]::InvariantCulture); endUtc = [DateTime]::UtcNow.ToString('o', [System.Globalization.CultureInfo]::InvariantCulture); minutes = $minutes; phases = $phase; tracks = $trackTiming; targetReadyUtc = $ready; t2Source = $context.T2Source; clockStopped = $clockStopped; withinThirtyMinutes = ($clockStopped -and $minutes -le 30) }
    $timingMessage = if ($clockStopped) { 'Everything is deployed and populated in {0} minutes: Database Hub''s estate for every target, {1}{2}, T1''s inventory with only the engine{3}.' -f $minutes, $(if ($skipT4) { 'T1, T2, and T3 telemetry' } else { 'T1, T2, and T3 telemetry, T4''s metrics' }), $(if ($installMode -eq 'Developer') { '' } else { ', T2''s PAYG and monitoring' }), $(if ($SkipFabric) { '' } else { ', and the required Fabric items' }) } else { 'The run took {0} minutes; not every DONE requirement passed yet, so the clock didn''t stop (see DEPLOY.SUMMARY).' -f $minutes }
    $results.Add((New-DemoResult -CheckId 'DEPLOY.TIMING' -Area 'infra' -Target 'subscription' -Status $(if ($clockStopped) { 'Pass' } else { 'Warning' }) -Message $timingMessage -Evidence $timing))

    # 7. The switch (2026-11-03, ADR 0010): once DONE's checks have read what they need, this run's own Run Commands are
    # done, so the VMs the tracks left on the interim baseline get the run's activity profile, whether the run is DONE or
    # not, at most 3 minutes for both VMs together. Never a Fail.
    if (-not $whatIf -and $activity.HasIncidents) {
        & $addAll @(Send-DemoPendingActivitySwitch -Config $Config -ActivityProfile $activity -Result $results.ToArray() -CheckPrefix 'DEPLOY' -RequestedBy 'deploy')
    }

    # 8. The history report's snapshot (2026-11-06, ADR 0014's amendment): once DONE's telemetry checks have passed,
    # NB_DatabaseHub_LiveActivity runs once, analyze-only, and the history model is refreshed, so the report has this run's
    # data. After the switch, which the VMs' incidents wait for: the notebook never touches the VMs. On every run that
    # reaches its validation, a resumed one with nothing left to do included; never a Fail, and never in DONE's way.
    if ($plan.Validation) {
        $results.Add((Invoke-DemoHistorySnapshotStep -Config $Config -Result $results.ToArray() -Requirement $requirement -DoneChecked:$doneChecked -SkipFabric:$SkipFabric -ActivityProfile $activity -ProgressPath $ProgressPath))
        # 8a. F35 (i): the kept values of the rows the snapshot saved, worked out through Livy with this checkout's code, and
        # the history model in their form when the Fabric track couldn't deploy it so (Invoke-DemoKeptValueEndStep, design A):
        # never a Fail, and never in DONE's way.
        $results.Add((Invoke-DemoKeptValueEndStep -Config $Config -Result $results.ToArray() -SkipFabric:$SkipFabric -ProgressPath $ProgressPath -ConfigPath $ConfigPath))
    }
    # 9. The session control's notebook (ADR 0026), once the Fabric track has the demo's workspace: never a Fail, and never
    # in DONE's way. Without the Fabric track finished (a paused capacity, for example), the next deploy.ps1 does it.
    if (-not $whatIf -and -not $SkipFabric) {
        if (& $trackFinished 'Fabric' 'Fabric') {
            $controlFabric = @(Invoke-DemoControlDeployStep -Config $Config -ConfigPath $ConfigPath -Part Fabric -ProgressPath $ProgressPath -PriorResult $results.ToArray())
            & $addAll $controlFabric
            # The Insights app's Manage runs that notebook (ADR 0029), and the Fabric track deployed the app before the
            # notebook was in Fabric on a first deployment, or an earlier run did: the app's step once more, with its IDs
            # (2026-11-19, the final tests' net-new run). Non-blocking, as the app's step always is.
            $null = Complete-DemoInsightsAppManage -Config $Config -ConfigPath $ConfigPath -Results $results -ControlResult $controlFabric -State $state -ProgressPath $ProgressPath
        }
        else {
            Set-DemoProgressStep -Path $ProgressPath -Id 'Control' -State 'Skipped' -Message 'The notebook waits for the Fabric track; the next ./scripts/deploy.ps1 puts it in Fabric.'
        }
    }
    # Then T5's container lifecycle once more (2026-11-19, F14): its first check ran right after the control's roles were
    # granted, which a read can miss for a while, so the status page's T5 row said Run all couldn't start a session while
    # the Control row said it was ready. Only when this run granted the role and that check didn't see it. Never a Fail.
    if (-not $whatIf) {
        $null = Invoke-DemoT5LifecycleRecheck -Config $Config -ConfigPath $ConfigPath -ProgressPath $ProgressPath -Results $results
    }
    # 10. T4's read replica (2026-11-16): DONE's checks and the history snapshot have read it, so it's deleted, and the run
    # leaves nothing new billing between sessions, unless a session uses it now; start-demo.ps1 and Run all create it for
    # each session. On every run, a NOT DONE one included; never a Fail, and never in DONE's way.
    if (-not $whatIf) {
        $results.Add((Invoke-DemoT4ReplicaDeployEnd -Config $Config -ProgressPath $ProgressPath -ChecksRan $doneChecked -Confirm:$false))
    }
    # 2026-11-13 live finding: this process's own Run Commands that ran under a fresh name (the tracks report theirs).
    & $addAll @(Get-DemoRunCommandStuckResult -Clear)
    # Issue #65: each recovery from a broken PowerShell Direct channel into T2's guest during this run, once
    # (DEPLOY.T2.GUESTRESTART or DEPLOY.T2.GUESTRETRY), the interim baseline's and the switch's included, which the T2
    # track doesn't see.
    $guestRestarts = @(Get-DemoGuestRecoveryRunResult -Result $results.ToArray() -SinceUtc $startUtc -CheckPrefix 'DEPLOY')
    if ($guestRestarts.Count -gt 0) {
        & $addAll $guestRestarts
        foreach ($item in $guestRestarts) {
            Write-DemoLog -Level Warning -Message ('{0}: {1}' -f [string]$item.checkId, [string]$item.message)
        }
    }
    Set-DemoGuestRecoveryProgress -ProgressPath $ProgressPath -Result $results.ToArray()

    $all = $results.ToArray()
    # 2026-11-09: T4 out of this deployment is never silent (DEPLOY.T4.OFF): a Fail, because DONE needs T4, with the reason
    # and the fix, when Azure refused every size its fallback tries. The state is read again, because this run's template
    # may have recorded what its fallback found.
    if ($skipT4 -and -not $whatIf) {
        try {
            $state = Get-DemoDeploymentState -Config $Config
        }
        catch {
            Write-DemoLog -Level Warning -Message ('The deployment state couldn''t be read again for T4''s line: {0}' -f $_.Exception.Message)
        }
        $offResult = & $showT4Off
        if ($null -ne $offResult) {
            $results.Add($offResult)
            Write-DemoLog -Level Warning -Message ([string]$offResult.message)
            $all = $results.ToArray()
        }
    }
    # Phase 28 live finding (2026-10-30): what only a person can confirm is listed once each, apart from what needs you.
    $summary = Get-DemoDeploySummary -Result $all -FinishedText 'Every track and the validation finished.'
    $summaryEvidence = $summary.Evidence
    $summaryEvidence['minutes'] = $minutes
    $results.Add((New-DemoResult -CheckId 'DEPLOY.SUMMARY' -Area 'infra' -Target 'subscription' -Status $summary.Status -Message $summary.Message -Evidence $summaryEvidence))
    return $results.ToArray()
}
