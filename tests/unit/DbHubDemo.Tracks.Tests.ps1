BeforeAll {
    $repoRoot = [System.IO.Path]::GetFullPath((Join-Path -Path $PSScriptRoot -ChildPath '../..'))
    Import-Module -Name (Join-Path -Path $repoRoot -ChildPath 'scripts/modules/DbHubDemo/DbHubDemo.psd1') -Force
    . (Join-Path -Path $PSScriptRoot -ChildPath 'DbHubDemo.Guard.Helpers.ps1')
    Initialize-GuardTestContext
    # The .NET SDK that deploy.ps1 installs when it's missing (2026-11-09) has its own tests (DbHubDemo.DotNetSdk.Tests.ps1);
    # here it's there, and adds no record, unless a test says otherwise.
    Mock -ModuleName DbHubDemo -CommandName Initialize-DemoDotNetSdk -MockWith { }

    function New-TestConfig([switch] $WithT4, [switch] $WithT5) {
        $config = Get-DemoConfig -Path (Join-Path -Path $repoRoot -ChildPath 'config/demo.config.example.json')
        $config['subscriptionId'] = '11111111-2222-3333-4444-555555555555'
        $config['tenantId'] = '66666666-7777-8888-9999-000000000000'
        $config['t3AdminGroupObjectId'] = '77777777-7777-7777-7777-777777777777'
        # T4 (Phase 24) has its own tests below; the others keep their focus with T4 off. T5 (2026-11-18, ADR 0027) too.
        $config['t4Enabled'] = [bool]$WithT4
        $config['t5Enabled'] = [bool]$WithT5
        return $config
    }

    function New-TestResult([string] $CheckId, [string] $Status = 'Pass') {
        New-DemoResult -CheckId $CheckId -Area 'infra' -Target 'subscription' -Status $Status -Message ('{0} {1}' -f $CheckId, $Status)
    }

    function New-TestSnapshot {
        param([int] $DaysLeft = 179, [bool] $BootVerified = $true, [string] $Location = 'westus3', [string] $InstallMode = 'PaygWizard', [bool] $Evaluation = $true)
        [pscustomobject]@{
            Name = 'snap-dbhub-t2golden-202610221306'; Id = '/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-dbhub-golden/providers/Microsoft.Compute/snapshots/snap-dbhub-t2golden-202610221306'
            Location = $Location; NetworkAccessPolicy = 'DenyAll'; ProvisioningState = 'Succeeded'; InstallMode = $InstallMode; SecurityType = 'Standard'
            CapturedUtc = [datetime]::new(2026, 10, 22, 13, 6, 0, [System.DateTimeKind]::Utc); BootVerifiedUtc = $(if ($BootVerified) { [datetime]::new(2026, 10, 22, 14, 30, 0, [System.DateTimeKind]::Utc) } else { $null })
            OnboardVerifiedUtc = $null; Evaluation = $Evaluation
            EvalExpiresUtc = $(if ($Evaluation) { [datetime]::new(2027, 4, 19, 13, 46, 0, [System.DateTimeKind]::Utc) } else { $null }); EvalDaysLeft = $(if ($Evaluation) { $DaysLeft } else { $null })
        }
    }

    # What deploy.ps1 hands the track processes (Write-DemoTrackHandoff's file format).
    function Write-TestHandoff([string] $Name, [object] $Value) {
        $file = Join-Path -Path $script:handoffDir -ChildPath ('{0}.xml' -f $Name)
        [System.IO.File]::WriteAllText($file, [System.Management.Automation.PSSerializer]::Serialize($Value, 20))
    }

    function New-TestState {
        # FabricSha256 is the content Get-DemoFabricContentSha256 returns below (2026-11-16): the Fabric items are current.
        [pscustomobject]@{
            Exists = $true; Stage = ''; StageUtc = ''; BundleSha256 = ('a' * 64); BundleChunkCount = 1; RunnerSha256 = ('b' * 64); RunnerChunkCount = 7
            BundleSentTo = @('sqlvm01', 'archost01'); RunnerSentTo = @('sqlvm01', 'archost01'); NetworkMode = 'private'; T3UseFreeLimit = $true; T3AdminGroupName = 'sg-t3'
            BastionExpiresUtc = ''; HostPasswordUtc = ''; TrackT1 = ''; TrackT2 = ''; TrackT4 = ''; TrackFabric = ''; FabricSha256 = ('f' * 64); AppControlNotebookId = ''; T2Source = ''; T4Replica = ''; Tags = @{}
        }
    }
    Mock -ModuleName DbHubDemo -CommandName Get-DemoFabricContentSha256 -MockWith { 'f' * 64 }
}

Describe 'Resolve-DemoTrackPlan' {
    It 'runs everything by default: Preflight and Infrastructure here, every track step, and the validation' {
        $plan = InModuleScope DbHubDemo { Resolve-DemoTrackPlan }
        $plan.Preflight | Should -BeTrue
        $plan.Infrastructure | Should -BeTrue
        $plan.Validation | Should -BeTrue
        $plan.Tracks['T1'] | Should -Be @('T3Setup', 'Artifacts', 'Bootstraps', 'T3', 'T4', 'T5', 'Activity', 'Monitoring', 'Telemetry')
        $plan.Tracks['T2'] | Should -Be @('Restore', 'Artifacts', 'Bootstraps', 'T2', 'Telemetry')
        # T4's read replica (ADR 0025) between T4's server and its telemetry.
        $plan.Tracks['T4'] | Should -Be @('Server', 'Replica', 'Telemetry')
        $plan.Tracks['Fabric'] | Should -Be @('Fabric')
    }

    It 'maps -FromStage T4 onto T1''s T4 and T5 steps and the T4 track, and leaves the T4 track empty with -SkipT4' {
        # T5's step (2026-11-18, ADR 0027) is in stage T4, so -FromStage T4 runs it too.
        $plan = InModuleScope DbHubDemo { Resolve-DemoTrackPlan -FromStage 'T4' -StopAfter 'T4' }
        $plan.Tracks['T1'] | Should -Be @('T4', 'T5')
        $plan.Tracks['T4'] | Should -Be @('Server', 'Replica')
        @((InModuleScope DbHubDemo { Resolve-DemoTrackPlan -SkipT4 }).Tracks['T4']).Count | Should -Be 0
    }

    It 'keeps T3Setup in stage T3: -StopAfter Bootstraps leaves it out, -FromStage T3 keeps it before the T3 step' {
        (InModuleScope DbHubDemo { Resolve-DemoTrackPlan -StopAfter 'Bootstraps' }).Tracks['T1'] | Should -Be @('Artifacts', 'Bootstraps')
        (InModuleScope DbHubDemo { Resolve-DemoTrackPlan -FromStage 'T3' -StopAfter 'T3' }).Tracks['T1'] | Should -Be @('T3Setup', 'T3')
    }

    It 'maps -FromStage T2 onto the T2 track, Fabric, and the telemetry checks, as the sequential stages did' {
        $plan = InModuleScope DbHubDemo { Resolve-DemoTrackPlan -FromStage 'T2' }
        $plan.Preflight | Should -BeFalse
        $plan.Infrastructure | Should -BeFalse
        $plan.Tracks['T1'] | Should -Be @('Telemetry')
        $plan.Tracks['T2'] | Should -Be @('T2', 'Telemetry')
        $plan.Tracks['Fabric'] | Should -Be @('Fabric')
    }

    It 'stops after the infrastructure with -StopAfter Infrastructure' {
        $plan = InModuleScope DbHubDemo { Resolve-DemoTrackPlan -StopAfter 'Infrastructure' }
        $plan.Infrastructure | Should -BeTrue
        @($plan.Tracks['T1']).Count + @($plan.Tracks['T2']).Count + @($plan.Tracks['Fabric']).Count | Should -Be 0
        $plan.Validation | Should -BeFalse
    }

    It 'leaves the Fabric track out with -SkipFabric' {
        $plan = InModuleScope DbHubDemo { Resolve-DemoTrackPlan -SkipFabric }
        @($plan.Tracks['Fabric']).Count | Should -Be 0
    }

    It 'resumes each track after the last step it recorded' {
        $state = New-TestState
        $state.Stage = 'Infrastructure'
        $state.TrackT1 = 'T3'
        $state.TrackT4 = 'Server'
        $state.TrackFabric = 'Fabric'
        $plan = InModuleScope DbHubDemo -Parameters @{ State = $state } { Resolve-DemoTrackPlan -Resume -State $State }
        $plan.Preflight | Should -BeFalse
        $plan.Infrastructure | Should -BeFalse
        $plan.Tracks['T1'] | Should -Be @('T4', 'T5', 'Activity', 'Monitoring', 'Telemetry')
        $plan.Tracks['T2'] | Should -Be @('Restore', 'Artifacts', 'Bootstraps', 'T2', 'Telemetry')
        $plan.Tracks['T4'] | Should -Be @('Replica', 'Telemetry')
        @($plan.Tracks['Fabric']).Count | Should -Be 0
    }

    It 'runs T4''s Replica step again on the resume of an environment an earlier version deployed, until the replica is set up (ADR 0025)' {
        # Live, 2026-11-13: main's run recorded T4's track at Telemetry, past where the Replica step sits now, and the status
        # page said the Replica step "Finished in an earlier run".
        $state = New-TestState
        $state.Stage = 'Infrastructure'
        $state.TrackT4 = 'Telemetry'
        $plan = InModuleScope DbHubDemo -Parameters @{ State = $state } { Resolve-DemoTrackPlan -Resume -State $State }
        $plan.Tracks['T4'] | Should -Be @('Replica', 'Telemetry')

        $state | Add-Member -NotePropertyName 'T4Replica' -NotePropertyValue 'Session' -Force
        $plan = InModuleScope DbHubDemo -Parameters @{ State = $state } { Resolve-DemoTrackPlan -Resume -State $State }
        @($plan.Tracks['T4']).Count | Should -Be 0 -Because 'a set-up environment resumes after its last step'
    }

    It 'names the VM tracks a resume continues past their Artifacts step, and sends a -Resend track back to it (live finding, 2026-11-06)' {
        # Live: T2 had recorded Bootstraps when a fix to the host's bootstrap was pulled; the plain rerun resumed at T2's T2
        # step, so archost01 kept the old bundle.
        $state = New-TestState
        $state.Stage = 'Infrastructure'
        $state.TrackT1 = 'Telemetry'
        $state.TrackT2 = 'Bootstraps'
        $state.TrackFabric = 'Fabric'
        $plan = InModuleScope DbHubDemo -Parameters @{ State = $state } { Resolve-DemoTrackPlan -Resume -State $State }
        $plan.PastArtifacts | Should -Be @('T1', 'T2')
        @($plan.Resend).Count | Should -Be 0
        $plan.Tracks['T2'] | Should -Be @('T2', 'Telemetry')

        $resent = InModuleScope DbHubDemo -Parameters @{ State = $state } { Resolve-DemoTrackPlan -Resume -State $State -Resend 'T2' }
        $resent.Resend | Should -Be @('T2')
        $resent.Tracks['T2'] | Should -Be @('Artifacts', 'Bootstraps', 'T2', 'Telemetry')
        @($resent.Tracks['T1']).Count | Should -Be 0 -Because 'only the tracks in -Resend go back'
        $resent.Preflight | Should -BeFalse
        $resent.Infrastructure | Should -BeFalse

        # T1's finished track goes back to its Artifacts step too, with every step after it; T3Setup stays done.
        $both = InModuleScope DbHubDemo -Parameters @{ State = $state } { Resolve-DemoTrackPlan -Resume -State $State -Resend 'T1', 'T2' }
        $both.Tracks['T1'] | Should -Be @('Artifacts', 'Bootstraps', 'T3', 'T4', 'T5', 'Activity', 'Monitoring', 'Telemetry')
        $both.Resend | Should -Be @('T1', 'T2')
        @($both.Tracks['Fabric']).Count | Should -Be 0
    }

    It 'changes nothing with -Resend for a track whose Artifacts step runs anyway, a range, or a stop before the artifacts' {
        $state = New-TestState
        $state.Stage = 'Infrastructure'
        $state.TrackT1 = 'T3Setup'
        $state.TrackT2 = 'Restore'
        $plan = InModuleScope DbHubDemo -Parameters @{ State = $state } { Resolve-DemoTrackPlan -Resume -State $State -Resend 'T1', 'T2' }
        @($plan.PastArtifacts).Count | Should -Be 0
        @($plan.Resend).Count | Should -Be 0
        $plan.Tracks['T1'][0] | Should -Be 'Artifacts'
        $plan.Tracks['T2'][0] | Should -Be 'Artifacts'

        $state.TrackT2 = 'Telemetry'
        foreach ($case in @(
                @{ FromStage = 'T2'; StopAfter = '' }
                @{ FromStage = ''; StopAfter = 'Infrastructure' }
            )) {
            $other = InModuleScope DbHubDemo -Parameters @{ State = $state; Case = $case } { Resolve-DemoTrackPlan -FromStage $Case.FromStage -StopAfter $Case.StopAfter -Resume -State $State -Resend 'T2' }
            @($other.PastArtifacts).Count | Should -Be 0 -Because ('-FromStage {0} -StopAfter {1}' -f $case.FromStage, $case.StopAfter)
            @($other.Tracks['T2']) | Should -Not -Contain 'Artifacts'
        }
        # Without -Resume nothing is past its Artifacts step: a run from the start sends what's missing anyway.
        @((InModuleScope DbHubDemo -Parameters @{ State = $state } { Resolve-DemoTrackPlan -State $State -Resend 'T2' }).PastArtifacts).Count | Should -Be 0
    }
}

Describe 'Get-DemoTrackRecordReset: a resume trusts only what was recorded since the last fresh start (Phase 28 live finding, 2026-10-30)' {
    BeforeAll {
        # Live: a full run ended DONE; a fresh run's Fabric step then failed, so DbHubTrackFabric kept the DONE run's
        # "Fabric", and the next plain deploy.ps1 resumed past the step and ended DONE without it.
        function New-DoneState {
            $state = New-TestState
            $state.Stage = 'Validation'
            $state.TrackT1 = 'Telemetry'
            $state.TrackT2 = 'Telemetry'
            $state.TrackT4 = 'Telemetry'
            $state.TrackFabric = 'Fabric'
            $state
        }
    }

    It 'clears every track''s record on a fresh start, including the tracks the run doesn''t run' {
        $state = New-DoneState
        $reset = InModuleScope DbHubDemo -Parameters @{ State = $state } { Get-DemoTrackRecordReset -Plan (Resolve-DemoTrackPlan -SkipFabric) -State $State -FreshStart }
        $reset.Keys | Sort-Object | Should -Be @('TrackFabric', 'TrackT1', 'TrackT2', 'TrackT4')
        @($reset.Values | Where-Object { $_ -ne '' }) | Should -BeNullOrEmpty

        # Without -FreshStart, a full plan clears the tracks it runs from their first step, and leaves the others.
        $reset = InModuleScope DbHubDemo -Parameters @{ State = $state } { Get-DemoTrackRecordReset -Plan (Resolve-DemoTrackPlan -SkipFabric) -State $State }
        $reset.Keys | Sort-Object | Should -Be @('TrackT1', 'TrackT2', 'TrackT4')
        $reset.Contains('TrackFabric') | Should -BeFalse
    }

    It 'changes nothing on a resume, and nothing that isn''t recorded' {
        $state = New-TestState
        $state.Stage = 'Monitoring'
        $state.TrackT1 = 'Monitoring'
        $state.TrackT2 = 'Bootstraps'
        $reset = InModuleScope DbHubDemo -Parameters @{ State = $state } { Get-DemoTrackRecordReset -Plan (Resolve-DemoTrackPlan -Resume -State $State) -State $State }
        $reset.Count | Should -Be 0
        $reset = InModuleScope DbHubDemo -Parameters @{ State = (New-TestState) } { Get-DemoTrackRecordReset -Plan (Resolve-DemoTrackPlan) -State $State -FreshStart }
        $reset.Count | Should -Be 0
    }

    It 'lowers the record of a resumed track that goes back to its Artifacts step, so a stop before it finishes sends them again (2026-11-06)' {
        $state = New-TestState
        $state.Stage = 'Monitoring'
        $state.TrackT1 = 'Monitoring'
        $state.TrackT2 = 'Bootstraps'
        $reset = InModuleScope DbHubDemo -Parameters @{ State = $state } { Get-DemoTrackRecordReset -Plan (Resolve-DemoTrackPlan -Resume -State $State -Resend 'T2') -State $State }
        $reset['TrackT2'] | Should -Be 'Restore'
        $reset.Contains('TrackT1') | Should -BeFalse
    }

    It 'lowers a record to the step before where -FromStage starts its track, and never raises one' {
        $state = New-DoneState
        $reset = InModuleScope DbHubDemo -Parameters @{ State = $state } { Get-DemoTrackRecordReset -Plan (Resolve-DemoTrackPlan -FromStage 'T4') -State $State }
        $reset['TrackT1'] | Should -Be 'T3'
        $reset['TrackT2'] | Should -Be 'Bootstraps'
        $reset['TrackT4'] | Should -Be ''
        $reset['TrackFabric'] | Should -Be ''

        # -FromStage Validation runs only the Telemetry steps, so Fabric keeps its record.
        $reset = InModuleScope DbHubDemo -Parameters @{ State = $state } { Get-DemoTrackRecordReset -Plan (Resolve-DemoTrackPlan -FromStage 'Validation') -State $State }
        $reset['TrackT1'] | Should -Be 'Monitoring'
        $reset['TrackT2'] | Should -Be 'T2'
        $reset.Contains('TrackFabric') | Should -BeFalse

        # An older record stays as it is.
        $state.TrackT1 = 'Bootstraps'
        $reset = InModuleScope DbHubDemo -Parameters @{ State = $state } { Get-DemoTrackRecordReset -Plan (Resolve-DemoTrackPlan -FromStage 'T4') -State $State }
        $reset.Contains('TrackT1') | Should -BeFalse
    }
}

Describe 'A resume sends a VM''s artifacts again when this checkout builds other ones (live finding, 2026-11-06)' {
    BeforeEach {
        Mock -ModuleName DbHubDemo -CommandName Write-DemoLog -MockWith { }
        $script:built = @{ Bundle = ('a' * 64); Runner = ('b' * 64) }
        Mock -ModuleName DbHubDemo -CommandName New-DemoBootstrapBundle -MockWith { [pscustomobject]@{ Path = 'bundle.zip'; Sha256 = $script:built.Bundle; SizeBytes = 10 } }
        Mock -ModuleName DbHubDemo -CommandName Publish-DemoWorkloadRunner -MockWith { [pscustomobject]@{ Path = 'runner.zip'; Sha256 = $script:built.Runner; SizeBytes = 20 } }
        $script:state = New-TestState
        $script:state.Stage = 'Infrastructure'
        $script:state.TrackT1 = 'Telemetry'
        $script:state.TrackT2 = 'Bootstraps'
    }

    It 'finds nothing when both VMs have what this checkout builds' {
        $changes = @(InModuleScope DbHubDemo -Parameters @{ State = $script:state } { Get-DemoArtifactChange -State $State -Bundle ([pscustomobject]@{ Sha256 = ('A' * 64) }) -Runner ([pscustomobject]@{ Sha256 = ('b' * 64) }) })
        $changes.Count | Should -Be 0
    }

    It 'says what changed, what the VM has, and what this checkout builds, for the console and for the status page' {
        $changes = @(InModuleScope DbHubDemo -Parameters @{ State = $script:state } { Get-DemoArtifactChange -State $State -Bundle ([pscustomobject]@{ Sha256 = ('c' * 64) }) -Runner ([pscustomobject]@{ Sha256 = ('b' * 64) }) -Track 'T2' })
        $changes.Count | Should -Be 1
        $changes[0].Track | Should -Be 'T2'
        $changes[0].VmName | Should -Be 'archost01'
        $changes[0].Kinds | Should -Be @('Bundle')
        $changes[0].Note | Should -Be ('The bootstrap bundle changed since the last run (archost01 has {0}; this checkout builds {1}), so it''s sent again, and the loader runs again.' -f ('a' * 12), ('c' * 12))
        $changes[0].Message | Should -Be ('T2: the bootstrap bundle changed since the last run (archost01 has {0}; this checkout builds {1}), so this run sends it to archost01 again and runs T2''s Artifacts and Bootstraps steps again, with the steps after them.' -f ('a' * 12), ('c' * 12))
        $changes[0].Evidence['bundle']['onVm'] | Should -BeTrue
        $changes[0].Evidence.Contains('runner') | Should -BeFalse
    }

    It 'counts a VM the record doesn''t list, the runner, and both together; a runner it doesn''t compare never counts' {
        # The earlier run sent the new bundle to sqlvm01 before it was stopped: archost01 isn't listed for it.
        $script:state.BundleSha256 = ('c' * 64)
        $script:state.BundleSentTo = @('sqlvm01')
        $changes = @(InModuleScope DbHubDemo -Parameters @{ State = $script:state } { Get-DemoArtifactChange -State $State -Bundle ([pscustomobject]@{ Sha256 = ('c' * 64) }) -Runner ([pscustomobject]@{ Sha256 = ('d' * 64) }) })
        @($changes | ForEach-Object { $_.Track }) | Should -Be @('T1', 'T2')
        $changes[0].Kinds | Should -Be @('Runner')
        $changes[0].Note | Should -Match '^The workload runner changed since the last run \(sqlvm01 has bbbbbbbbbbbb; this checkout builds dddddddddddd\), so it''s sent again'
        $changes[1].Kinds | Should -Be @('Bundle', 'Runner')
        $changes[1].Note | Should -Match '^The bootstrap bundle this checkout builds \(cccccccccccc\) isn''t recorded as sent to archost01, and the workload runner changed since the last run .*, so they''re sent again, and the loader runs again\.$'
        @(InModuleScope DbHubDemo -Parameters @{ State = $script:state } { Get-DemoArtifactChange -State $State -Bundle ([pscustomobject]@{ Sha256 = ('c' * 64) }) -Runner $null -Track 'T1' }).Count | Should -Be 0
    }

    It 'builds nothing when no VM track resumes past its Artifacts step' {
        $script:state.TrackT1 = 'T3Setup'
        $script:state.TrackT2 = 'Restore'
        $resend = InModuleScope DbHubDemo -Parameters @{ State = $script:state } { Resolve-DemoArtifactResend -State $State -Plan (Resolve-DemoTrackPlan -Resume -State $State) }
        @($resend.Tracks).Count | Should -Be 0
        @($resend.Results).Count | Should -Be 0
        Should -Invoke -ModuleName DbHubDemo -CommandName New-DemoBootstrapBundle -Times 0 -Exactly
        Should -Invoke -ModuleName DbHubDemo -CommandName Publish-DemoWorkloadRunner -Times 0 -Exactly
    }

    It 'resumes as recorded when nothing changed, and says it checked' {
        $resend = InModuleScope DbHubDemo -Parameters @{ State = $script:state } { Resolve-DemoArtifactResend -State $State -Plan (Resolve-DemoTrackPlan -Resume -State $State) }
        @($resend.Tracks).Count | Should -Be 0
        @($resend.Results).Count | Should -Be 0
        $resend.Notes.Count | Should -Be 0
        Should -Invoke -ModuleName DbHubDemo -CommandName New-DemoBootstrapBundle -Times 1 -Exactly
        Should -Invoke -ModuleName DbHubDemo -CommandName Publish-DemoWorkloadRunner -Times 1 -Exactly
        Should -Invoke -ModuleName DbHubDemo -CommandName Write-DemoLog -ParameterFilter { $Message -eq 'sqlvm01 and archost01 have the bootstrap bundle and the workload runner this checkout builds, so each track continues where it stopped.' }
    }

    It 'sends a changed bundle again to every VM that resumes past its Artifacts step, says why, and returns each track''s note' {
        $script:built.Bundle = ('c' * 64)
        $resend = InModuleScope DbHubDemo -Parameters @{ State = $script:state } { Resolve-DemoArtifactResend -State $State -Plan (Resolve-DemoTrackPlan -Resume -State $State) }
        $resend.Tracks | Should -Be @('T1', 'T2')
        $resend.Notes['T2'] | Should -Match '^The bootstrap bundle changed since the last run \(archost01 has aaaaaaaaaaaa; this checkout builds cccccccccccc\), so it''s sent again'
        $changed = @($resend.Results | Where-Object { $_.checkId -eq 'DEPLOY.ARTIFACTS.CHANGED_ARCHOST01' })
        $changed.Count | Should -Be 1
        $changed[0].status | Should -Be 'Pass'
        $changed[0].target | Should -Be 'T2'
        $changed[0].message | Should -Match 'so this run sends it to archost01 again and runs T2''s Artifacts and Bootstraps steps again'
        ($resend.Results | Where-Object { $_.checkId -eq 'DEPLOY.ARTIFACTS.CHANGED_SQLVM01' }).status | Should -Be 'Pass'
        Should -Invoke -ModuleName DbHubDemo -CommandName Write-DemoLog -ParameterFilter { $Message -like 'T2: the bootstrap bundle changed since the last run*' }
    }

    It 'compares no runner with -SkipRunner or when the record has none' {
        $script:built.Runner = ('d' * 64)
        $resend = InModuleScope DbHubDemo -Parameters @{ State = $script:state } { Resolve-DemoArtifactResend -State $State -Plan (Resolve-DemoTrackPlan -Resume -State $State) -SkipRunner }
        @($resend.Tracks).Count | Should -Be 0
        $script:state.RunnerSha256 = ''
        $script:state.RunnerSentTo = @()
        $resend = InModuleScope DbHubDemo -Parameters @{ State = $script:state } { Resolve-DemoArtifactResend -State $State -Plan (Resolve-DemoTrackPlan -Resume -State $State) }
        @($resend.Tracks).Count | Should -Be 0
        Should -Invoke -ModuleName DbHubDemo -CommandName Publish-DemoWorkloadRunner -Times 0 -Exactly
    }

    It 'resumes as recorded with a Warning when the bundle can''t be built, and still compares the bundle when only the runner can''t' {
        Mock -ModuleName DbHubDemo -CommandName New-DemoBootstrapBundle -MockWith { throw 'disk full' }
        $resend = InModuleScope DbHubDemo -Parameters @{ State = $script:state } { Resolve-DemoArtifactResend -State $State -Plan (Resolve-DemoTrackPlan -Resume -State $State) }
        @($resend.Tracks).Count | Should -Be 0
        $warning = @($resend.Results)
        $warning.Count | Should -Be 1
        $warning[0].checkId | Should -Be 'DEPLOY.ARTIFACTS.CHANGED'
        $warning[0].status | Should -Be 'Warning'
        $warning[0].message | Should -Match 'disk full'
        $warning[0].remediation | Should -Match 'deploy\.ps1 -FromStage Artifacts'

        Mock -ModuleName DbHubDemo -CommandName New-DemoBootstrapBundle -MockWith { [pscustomobject]@{ Path = 'bundle.zip'; Sha256 = ('c' * 64); SizeBytes = 10 } }
        Mock -ModuleName DbHubDemo -CommandName Publish-DemoWorkloadRunner -MockWith { throw 'The .NET SDK was not found.' }
        $resend = InModuleScope DbHubDemo -Parameters @{ State = $script:state } { Resolve-DemoArtifactResend -State $State -Plan (Resolve-DemoTrackPlan -Resume -State $State) }
        $resend.Tracks | Should -Be @('T1', 'T2')
        $runnerWarning = @($resend.Results | Where-Object { $_.checkId -eq 'DEPLOY.ARTIFACTS.CHANGED' })
        $runnerWarning.Count | Should -Be 1
        $runnerWarning[0].message | Should -Match 'The workload runner couldn''t be built'
        $runnerWarning[0].remediation | Should -Match '-SkipRunner'
    }
}

Describe 'Resolve-DemoT2Source' {
    BeforeEach {
        $config = New-TestConfig
        # The snapshots below keep a PaygWizard guest (a Windows evaluation); the run's mode matches it here.
        $config['t2SqlInstallMode'] = 'PaygWizard'
        $script:vm = $null
        $script:snapshots = @(New-TestSnapshot)
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoAzCli -MockWith { throw 'unexpected Azure CLI call' }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoAz -MockWith { $script:vm }
        Mock -ModuleName DbHubDemo -CommandName Get-DemoT2GoldenSnapshot -MockWith { $script:snapshots }
    }

    It 'keeps an existing host restored from a golden disk on that disk' {
        $script:vm = [pscustomobject]@{ name = 'archost01'; osProfile = $null }
        $source = InModuleScope DbHubDemo -Parameters @{ Config = $config } { Resolve-DemoT2Source -Config $Config }
        $source.Source | Should -Be 'existing-golden'
        $source.AttachExisting | Should -BeTrue
        $source.Result.status | Should -Be 'Pass'
    }

    It 'keeps an existing host built from the image' {
        $script:vm = [pscustomobject]@{ name = 'archost01'; osProfile = [pscustomobject]@{ computerName = 'archost01' } }
        (InModuleScope DbHubDemo -Parameters @{ Config = $config } { Resolve-DemoT2Source -Config $Config }).Source | Should -Be 'existing-build'
    }

    It 'restores a new host from the newest boot-verified snapshot' {
        $source = InModuleScope DbHubDemo -Parameters @{ Config = $config } { Resolve-DemoT2Source -Config $Config }
        $source.Source | Should -Be 'golden'
        $source.SnapshotName | Should -Be 'snap-dbhub-t2golden-202610221306'
        $source.SnapshotId | Should -Match '/snapshots/snap-dbhub-t2golden-202610221306$'
        $source.Result.status | Should -Be 'Pass'
    }

    It 'builds a new host when the snapshot isn''t boot-verified, and says why' {
        $script:snapshots = @(New-TestSnapshot -BootVerified $false)
        $source = InModuleScope DbHubDemo -Parameters @{ Config = $config } { Resolve-DemoT2Source -Config $Config }
        $source.Source | Should -Be 'build'
        $source.Result.message | Should -Match 'not boot-verified'
    }

    It 'fails with t2Source golden and no usable snapshot' {
        $config['t2Source'] = 'golden'
        $script:snapshots = @(New-TestSnapshot -Location 'eastus2')
        $source = InModuleScope DbHubDemo -Parameters @{ Config = $config } { Resolve-DemoT2Source -Config $Config }
        $source.Result.status | Should -Be 'Fail'
    }

    It 'always builds with t2Source build' {
        $config['t2Source'] = 'build'
        (InModuleScope DbHubDemo -Parameters @{ Config = $config } { Resolve-DemoT2Source -Config $Config }).Source | Should -Be 'build'
        Should -Invoke -ModuleName DbHubDemo -CommandName Get-DemoT2GoldenSnapshot -Times 0 -Exactly
    }

    It 'warns 30 days and 7 days before the guest''s evaluation ends' {
        $script:snapshots = @(New-TestSnapshot -DaysLeft 20)
        (InModuleScope DbHubDemo -Parameters @{ Config = $config } { Resolve-DemoT2Source -Config $Config }).Result.status | Should -Be 'Warning'
        $script:snapshots = @(New-TestSnapshot -DaysLeft 5)
        $source = InModuleScope DbHubDemo -Parameters @{ Config = $config } { Resolve-DemoT2Source -Config $Config }
        $source.Result.status | Should -Be 'Warning'
        $source.Result.message | Should -Match 're-capture now'
    }

    It 'restores a JumpstartImage host from its own snapshot, whose guest has no evaluation to end (2026-11-05)' {
        $config['t2SqlInstallMode'] = 'JumpstartImage'
        $script:snapshots = @(New-TestSnapshot -InstallMode 'JumpstartImage' -Evaluation $false)
        $source = InModuleScope DbHubDemo -Parameters @{ Config = $config } { Resolve-DemoT2Source -Config $Config }
        $source.Source | Should -Be 'golden'
        $source.Result.status | Should -Be 'Pass'
        $source.Result.message | Should -Match 'isn''t a Windows evaluation'
    }

    It 'restores a finished PaygWizard guest''s snapshot in JumpstartImage mode, as it keeps such a guest, with no setup wizard (2026-11-09)' {
        $config['t2SqlInstallMode'] = 'JumpstartImage'
        $source = InModuleScope DbHubDemo -Parameters @{ Config = $config } { Resolve-DemoT2Source -Config $Config }
        $source.Source | Should -Be 'golden'
        $source.SnapshotName | Should -Be 'snap-dbhub-t2golden-202610221306'
        $source.Result.status | Should -Be 'Pass'
    }

    It 'prefers a JumpstartImage snapshot to a PaygWizard one in JumpstartImage mode, whichever is newer' {
        $config['t2SqlInstallMode'] = 'JumpstartImage'
        $own = New-TestSnapshot -InstallMode 'JumpstartImage' -Evaluation $false
        $own.Name = 'snap-dbhub-t2golden-202610201000'
        $own.Id = $own.Id -replace 'snap-dbhub-t2golden-202610221306$', $own.Name
        $script:snapshots = @((New-TestSnapshot), $own)
        $source = InModuleScope DbHubDemo -Parameters @{ Config = $config } { Resolve-DemoT2Source -Config $Config }
        $source.Source | Should -Be 'golden'
        $source.SnapshotName | Should -Be 'snap-dbhub-t2golden-202610201000'
    }

    It 'never restores a snapshot of another install mode otherwise: <Mode> with a <SnapshotMode> snapshot builds' -ForEach @(
        @{ Mode = 'PaygWizard'; SnapshotMode = 'JumpstartImage'; Evaluation = $false }
        @{ Mode = 'Developer'; SnapshotMode = 'PaygWizard'; Evaluation = $true }
        @{ Mode = 'JumpstartImage'; SnapshotMode = 'Developer'; Evaluation = $true }
    ) {
        $config['t2SqlInstallMode'] = $Mode
        $script:snapshots = @(New-TestSnapshot -InstallMode $SnapshotMode -Evaluation $Evaluation)
        $source = InModuleScope DbHubDemo -Parameters @{ Config = $config } { Resolve-DemoT2Source -Config $Config }
        $source.Source | Should -Be 'build'
        $source.Result.message | Should -Match ('install mode {0}' -f $SnapshotMode)
    }
}

Describe 'Invoke-DemoBootstrapLoaderRun' {
    BeforeEach {
        $config = New-TestConfig
        $script:run = [pscustomobject]@{ Succeeded = $true; Output = 'DbHubDemo loader finished: role SqlVm'; Error = '' }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoVmRunCommand -MockWith { $script:runParameter = $Parameter; $script:run }
    }

    It 'runs the loader with the template''s settings and the runner filled in' {
        $settings = @{ role = 'SqlVm'; workload = @{ runnerSha256 = ''; runnerChunkCount = 0; activityProfile = 'baseline' }; t3 = @{ serverName = 'azuresql01-abc123' } }
        $result = InModuleScope DbHubDemo -Parameters @{ Config = $config; Settings = $settings } { Invoke-DemoBootstrapLoaderRun -Config $Config -VmName 'sqlvm01' -BundleSha256 ('A' * 64) -ChunkCount 1 -Settings $Settings -RunnerSha256 ('B' * 64) -RunnerChunkCount 7 }
        $result.checkId | Should -Be 'INFRA.BOOTSTRAP.LOADER_SQLVM01'
        $result.status | Should -Be 'Pass'
        $script:runParameter['Role'] | Should -Be 'SqlVm'
        $script:runParameter['BundleSha256'] | Should -Be ('a' * 64)
        $decoded = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($script:runParameter['SettingsJson'])) | ConvertFrom-Json
        $decoded.workload.runnerSha256 | Should -Be ('b' * 64)
        $decoded.workload.runnerChunkCount | Should -Be 7
        $decoded.t3.serverName | Should -Be 'azuresql01-abc123'
        Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoVmRunCommand -Times 1 -Exactly -ParameterFilter { $RunCommandName -eq 'DbHubDemo-Bootstrap' -and $VmName -eq 'sqlvm01' -and $Script -match 'Invoke-DemoBootstrapLoader' }
    }

    It 'refuses settings for another role' {
        $result = InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoBootstrapLoaderRun -Config $Config -VmName 'archost01' -BundleSha256 ('a' * 64) -ChunkCount 1 -Settings @{ role = 'SqlVm' } }
        $result.status | Should -Be 'Fail'
        Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoVmRunCommand -Times 0 -Exactly
    }

    It 'never sends the T2 host PaygWizard from a configuration, so no host builds a guest for the setup wizard (2026-11-09): <Case>' -ForEach @(
        @{ Case = 'PaygWizard'; Mode = 'PaygWizard'; Source = ''; Expected = 'JumpstartImage'; ExpectedSource = 'legacy' }
        @{ Case = 'an older configuration''s PaygWizard, as Get-DemoConfig reads it'; Mode = 'JumpstartImage'; Source = 'legacy'; Expected = 'JumpstartImage'; ExpectedSource = 'legacy' }
        @{ Case = 'no mode in the file'; Mode = 'JumpstartImage'; Source = 'default'; Expected = 'JumpstartImage'; ExpectedSource = 'default' }
        @{ Case = 'Developer, a deliberate choice'; Mode = 'Developer'; Source = ''; Expected = 'Developer'; ExpectedSource = 'configuration' }
    ) {
        $config['t2SqlInstallMode'] = $Mode
        if ($Source) {
            $config['t2SqlInstallModeSource'] = $Source
        }
        $script:run = [pscustomobject]@{ Succeeded = $true; Output = 'DbHubDemo loader finished: role ArcHost'; Error = '' }
        $settings = @{ role = 'ArcHost'; t2SqlInstallMode = 'PaygWizard'; workload = @{} }
        $result = InModuleScope DbHubDemo -Parameters @{ Config = $config; Settings = $settings } { Invoke-DemoBootstrapLoaderRun -Config $Config -VmName 'archost01' -BundleSha256 ('a' * 64) -ChunkCount 1 -Settings $Settings }
        $result.status | Should -Be 'Pass'
        $decoded = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($script:runParameter['SettingsJson'])) | ConvertFrom-Json
        $decoded.t2SqlInstallMode | Should -Be $Expected -Because 'the template''s last output may still hold PaygWizard'
        $decoded.t2SqlInstallModeSource | Should -Be $ExpectedSource
    }

    It 'reports a failed loader' {
        $script:run = [pscustomobject]@{ Succeeded = $false; Output = ''; Error = 'chunk 1 missing' }
        $result = InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoBootstrapLoaderRun -Config $Config -VmName 'archost01' -BundleSha256 ('a' * 64) -ChunkCount 1 -Settings @{ role = 'ArcHost' } }
        $result.status | Should -Be 'Fail'
        $result.message | Should -Match 'chunk 1 missing'
        # A plain rerun runs the loader again, and sends the bundle again first when its chunks were unusable (2026-11-06).
        $result.remediation | Should -Match 'run \./scripts/deploy\.ps1 again: it runs the loader again, and when the loader found the bundle''s chunks missing or damaged, it sends the bundle again first'
    }

    It 'says when the loader stopped an earlier bundle''s bootstrap run that was still going (live finding, 2026-11-06)' {
        $script:run = [pscustomobject]@{ Succeeded = $true; Output = ("2026-11-06T15:00:00Z [INFO] Loader started.`nDbHubDemo loader finished: role ArcHost, bundle {0}.`nDbHubDemo loader took over: stopped bundle {1}'s bootstrap run, which was still going (process 4242); bundle {0}'s run starts now." -f ('c' * 12), ('a' * 12)); Error = '' }
        $result = InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoBootstrapLoaderRun -Config $Config -VmName 'archost01' -BundleSha256 ('c' * 64) -ChunkCount 1 -Settings @{ role = 'ArcHost' } }
        $result.status | Should -Be 'Pass'
        $result.message | Should -Match ('a new bootstrap generation is running\. It stopped bundle {0}''s bootstrap run, which was still going \(process 4242\); bundle {1}''s run starts now\.$' -f ('a' * 12), ('c' * 12))
        $result.evidence['tookOver'] | Should -Match '^stopped bundle '

        # Nothing stopped: the message stays as it was.
        $script:run = [pscustomobject]@{ Succeeded = $true; Output = 'DbHubDemo loader finished: role ArcHost'; Error = '' }
        $quiet = InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoBootstrapLoaderRun -Config $Config -VmName 'archost01' -BundleSha256 ('c' * 64) -ChunkCount 1 -Settings @{ role = 'ArcHost' } }
        $quiet.message | Should -Match 'a new bootstrap generation is running\.$'
        $quiet.evidence.Contains('tookOver') | Should -BeFalse
    }
}

Describe 'Invoke-DemoDeploymentTrack' {
    BeforeEach {
        $config = New-TestConfig
        $script:calls = [System.Collections.Generic.List[string]]::new()
        $script:state = New-TestState
        $script:arcConnected = $true
        $script:context = @{
            NetworkMode = 'private'; T3UseFreeLimit = $true; T2Source = 'golden'; ConfigPath = ''; NoState = $false
            Bundle = [pscustomobject]@{ Path = 'bundle.zip'; Sha256 = ('c' * 64); SizeBytes = 10 }
            Runner = [pscustomobject]@{ Path = 'runner.zip'; Sha256 = ('d' * 64); SizeBytes = 20 }
            LoaderSettings = @{ sqlVm = @{ role = 'SqlVm' }; host = @{ role = 'ArcHost' } }
        }
        Mock -ModuleName DbHubDemo -CommandName Write-DemoLog -MockWith { }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoAzCli -MockWith { throw 'unexpected Azure CLI call' }
        # The T2 step's gate reads archost01's VM agent first (2026-11-17): Ready, unless a test says otherwise.
        $script:hostAgent = 'Ready'
        Mock -ModuleName DbHubDemo -CommandName Get-DemoVmRestartState -MockWith { [pscustomobject]@{ Read = $true; Provisioning = 'ProvisioningState/succeeded'; ProvisionedUtc = $null; Power = 'PowerState/running'; Agent = $script:hostAgent; Text = ('provisioning succeeded, power running, agent {0}' -f $script:hostAgent) } }
        Mock -ModuleName DbHubDemo -CommandName Get-DemoDeploymentState -MockWith { $script:state }
        Mock -ModuleName DbHubDemo -CommandName Set-DemoDeploymentStateLocked -MockWith {
            if ($AddKind) {
                $script:calls.Add(('state {0} {1}' -f $AddKind, $AddVm))
                if ($AddKind -eq 'Bundle') {
                    $script:state.BundleSha256 = $Sha256
                    $script:state.BundleSentTo = @($AddVm)
                } else {
                    $script:state.RunnerSha256 = $Sha256
                    $script:state.RunnerSentTo = @($AddVm)
                }
            }
        }
        Mock -ModuleName DbHubDemo -CommandName Send-DemoChunkSet -MockWith {
            $script:calls.Add(('chunks {0} {1} {2}' -f $VmName, (@($File | ForEach-Object { $_.Description }) -join '+'), $Parallelism))
            @($File | ForEach-Object { [pscustomobject]@{ Description = $_.Description; Sha256 = $_.Sha256; ChunkCount = $(if ($_.Description -eq 'bootstrap bundle') { 1 } else { 7 }); Seconds = 90 } })
        }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoBootstrapLoaderRun -MockWith { $script:calls.Add('loader ' + $VmName); New-TestResult ('INFRA.BOOTSTRAP.LOADER_{0}' -f $VmName.ToUpperInvariant()) }
        Mock -ModuleName DbHubDemo -CommandName Wait-DemoVmAgentReady -MockWith { $script:calls.Add('agent'); 20 }
        Mock -ModuleName DbHubDemo -CommandName Set-DemoVmLocalPassword -MockWith { $script:calls.Add('password'); New-TestResult 'STOP.HOSTPASSWORD' }
        $script:releaseData = [pscustomobject]@{ role = 'Copy'; captured = $true; reset = [pscustomobject]@{ steps = @('disconnect --force-local-only exited 0') }; sqlService = 'Running'; sqlEdition = 'Standard Edition (64-bit)'; guestPassword = 'Rotated'; guestState = 'Running' }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoGoldenGuestAction -MockWith {
            $script:calls.Add('release')
            $alongside = Get-Variable -Name 'WhileRunning' -ValueOnly -ErrorAction SilentlyContinue
            $script:releaseAlongside = $null -ne $alongside
            if ($null -ne $alongside) {
                & $alongside
            }
            [pscustomobject]@{ Succeeded = $true; Error = ''; Seconds = 600; Data = $script:releaseData; WhileRunningError = '' }
        }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoArcConfiguration -MockWith {
            $script:calls.Add(('arc force={0}' -f [bool](Get-Variable -Name 'Force' -ValueOnly -ErrorAction SilentlyContinue)))
            @((New-TestResult 'T2.ARC.ONBOARDING' $(if ($script:arcConnected) { 'Pass' } else { 'Warning' })), (New-TestResult 'T2.ARC.CONNECTED' $(if ($script:arcConnected) { 'Pass' } else { 'Warning' })))
        }
        Mock -ModuleName DbHubDemo -CommandName Set-DemoTargetProfile -MockWith { $script:calls.Add('profile ' + $Target); New-TestResult ('DEPLOY.PROFILE_{0}' -f $Target) }
        Mock -ModuleName DbHubDemo -CommandName Test-DemoHubTelemetry -MockWith { $script:calls.Add('telemetry ' + ($Target -join ',')); foreach ($t in $Target) { New-TestResult ('TELEMETRY.{0}' -f $t) } }
        Mock -ModuleName DbHubDemo -CommandName Wait-DemoVmHealthState -MockWith { $script:calls.Add('health ' + $VmName); [pscustomobject]@{ Health = [pscustomobject]@{ state = 'Ready'; message = 'Every step is in the desired state.' }; Polls = 3 } }
        Mock -ModuleName DbHubDemo -CommandName Get-DemoT1PrincipalId -MockWith { '99999999-9999-9999-9999-999999999999' }
        Mock -ModuleName DbHubDemo -CommandName Add-DemoT1ToT3AdminGroup -MockWith { $script:calls.Add('group'); New-TestResult 'T3.GROUP' }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoT3SqlFromT1 -MockWith { $script:calls.Add('t3setup'); [pscustomobject]@{ Status = 'Pass'; Result = (New-TestResult 'T3.SQL') } }
        Mock -ModuleName DbHubDemo -CommandName Enable-DemoT3Workload -MockWith { $script:calls.Add('t3workload'); New-TestResult 'WORKLOAD.T3' }
        Mock -ModuleName DbHubDemo -CommandName Test-DemoT3 -MockWith { $script:calls.Add('t3checks'); New-TestResult 'T3.DATABASE' }
        Mock -ModuleName DbHubDemo -CommandName Enable-DemoSqlVmMonitoring -MockWith { $script:calls.Add('monitoring'); New-TestResult 'T1.SQLVM.MONITORING' }
        # Phase 28: the VM's extensions settle before its artifacts and its loader (brief item 14); its own tests are in DbHubDemo.OneCommand.Tests.ps1.
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoVmSettle -MockWith { if ($VmName -eq 'sqlvm01' -and $ProgressId -eq 'T1.Bootstraps') { $script:calls.Add('settle ' + $VmName) }; [pscustomobject]@{ Settled = $true; Results = @() } }
        # F35 (2026-11-23): the Fabric step's kept values through Livy have their own tests (DbHubDemo.HistoryKeptValue.Tests.ps1);
        # here they note when they ran, and never reach Fabric.
        $script:keptForm = 'Kept'
        $script:keptStatus = 'Pass'
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoHistoryKeptValue -MockWith { $script:calls.Add('kept values'); New-DemoResult -CheckId $CheckId -Area 'fabric' -Target 'fabric' -Status $script:keptStatus -Message ('kept values {0}' -f $script:keptStatus) -Evidence @{ nonBlocking = 'keptValue'; form = $script:keptForm } }
        # Whether this checkout's configure-powerbi.ps1 has the kept form (F35, design A): not unless a test says so, so what
        # the Fabric step records doesn't depend on that script's version.
        $script:keptDeployable = $false
        Mock -ModuleName DbHubDemo -CommandName Test-DemoKeptFormDeployable -MockWith { $script:keptDeployable }
    }

    It 'says on the console and the status page why a resumed run sends a VM''s artifacts again (live finding, 2026-11-06)' {
        $script:state.BundleSentTo = @('sqlvm01')
        $script:state.RunnerSentTo = @('sqlvm01')
        $note = 'The bootstrap bundle changed since the last run (archost01 has aaaaaaaaaaaa; this checkout builds cccccccccccc), so it''s sent again, and the loader runs again.'
        $script:context['ResendNote'] = @{ T2 = $note }
        $script:context['ProgressPath'] = Join-Path -Path $TestDrive -ChildPath 'progress-resend.json'
        $script:context['T2Source'] = 'build'
        $script:progressSteps = [System.Collections.Generic.List[object]]::new()
        Mock -ModuleName DbHubDemo -CommandName Set-DemoProgressStep -MockWith { $script:progressSteps.Add([pscustomobject]@{ Id = @($Id) -join ','; State = $State; Message = $Message }) }
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('Artifacts', 'Bootstraps') }
        $outcome.Status | Should -Be 'Pass'
        $script:calls | Should -Contain 'chunks archost01 bootstrap bundle+workload runner 8'
        Should -Invoke -ModuleName DbHubDemo -CommandName Write-DemoLog -ParameterFilter { $Message -eq ('Track T2: Artifacts. {0}' -f $note) }
        $artifacts = @($script:progressSteps | Where-Object { $_.Id -eq 'T2.Artifacts' })
        $artifacts[0].State | Should -Be 'Running'
        $artifacts[0].Message | Should -Be $note
        $artifacts[-1].State | Should -Be 'Done'
        $artifacts[-1].Message | Should -Match ('^{0} Done in ' -f [regex]::Escape($note))
        # Only the Artifacts step says it; the loader's step reads as before.
        @($script:progressSteps | Where-Object { $_.Id -eq 'T2.Bootstraps' -and $_.State -eq 'Running' })[0].Message | Should -BeNullOrEmpty
    }

    It 'takes a VM off the bundle''s record when its loader found the chunks unusable, so the next run sends them again (2026-11-06)' {
        $script:removed = [System.Collections.Generic.List[string]]::new()
        Mock -ModuleName DbHubDemo -CommandName Set-DemoDeploymentStateLocked -MockWith {
            if ($PesterBoundParameters['RemoveBundleVm']) {
                $script:removed.Add([string]$PesterBoundParameters['RemoveBundleVm'])
            }
        }
        $script:context['T2Source'] = 'build'
        foreach ($case in @(
                @{ Error = 'DbHubDemo loader failed: The bundle in C:\ProgramData\DbHubDemo\downloads\aaaaaaaaaaaa is incomplete (2 expected): missing chunk(s) 2.'; Removed = @('archost01') }
                @{ Error = 'DbHubDemo loader failed: Bundle SHA-256 mismatch: expected aaaa, got bbbb. The joined file and the chunks were deleted and nothing was installed.'; Removed = @('archost01') }
                @{ Error = 'DbHubDemo loader failed: icacls failed with exit code 5.'; Removed = @() }
            )) {
            $script:removed.Clear()
            $script:loaderError = $case.Error
            Mock -ModuleName DbHubDemo -CommandName Invoke-DemoBootstrapLoaderRun -MockWith { New-DemoResult -CheckId 'INFRA.BOOTSTRAP.LOADER_ARCHOST01' -Area 'infra' -Target 'T2' -Status 'Fail' -Message ('The bootstrap loader on archost01 failed: {0}' -f $script:loaderError) -Evidence @{ notStarted = $false; error = $script:loaderError } }
            $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('Bootstraps') }
            $outcome.Status | Should -Be 'Fail'
            @($script:removed) | Should -Be $case.Removed -Because $case.Error
        }
    }

    It 'restores a golden T2 host: passwords and the reset first, then its artifacts, loader, onboarding with -Force, profile, and telemetry' {
        $script:state.BundleSentTo = @()
        $script:state.RunnerSentTo = @()
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('Restore', 'Artifacts', 'Bootstraps', 'T2', 'Telemetry') }
        $outcome.Status | Should -Be 'Pass'
        $outcome.Steps | Should -Be @('Restore', 'Artifacts', 'Bootstraps', 'T2', 'Telemetry')
        $outcome.ReadyUtc['T2'] | Should -Not -BeNullOrEmpty
        $order = @($script:calls | Where-Object { $_ -notmatch '^state' })
        # The artifacts travel while the Release runs (ADR 0018); the Artifacts step then has nothing left to send.
        $order | Should -Be @('agent', 'password', 'release', 'chunks archost01 bootstrap bundle+workload runner 8', 'loader archost01', 'arc force=True', 'health archost01', 'profile T2', 'telemetry T2')
        $script:releaseAlongside | Should -BeTrue
        ($outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.T2.RESTORE' }).status | Should -Be 'Pass'
        ($outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.T2.RESTORE' }).message | Should -Match 'reset locally, SQL Server runs Standard Edition'
        ($outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.T2.READY' }).status | Should -Be 'Pass'
    }

    It 'records when archost01''s loader starts a bootstrap generation, and clears it after a new golden copy''s Release and after the T2 step (review follow-up)' {
        # The watchdog never restarts the host while that generation may still build its guest (Get-DemoHostRestartBlocker).
        $script:state.BundleSentTo = @()
        $script:state.RunnerSentTo = @()
        $script:buildMarks = [System.Collections.Generic.List[string]]::new()
        Mock -ModuleName DbHubDemo -CommandName Set-DemoDeploymentStateLocked -MockWith {
            $value = $PesterBoundParameters['Value']
            if ($null -ne $value -and $value.Contains('T2BuildUtc')) {
                $script:buildMarks.Add($(if ($value['T2BuildUtc']) { 'set' } else { 'clear' }))
            }
            if ($PesterBoundParameters['AddKind'] -eq 'Bundle') {
                $script:state.BundleSha256 = $PesterBoundParameters['Sha256']
                $script:state.BundleSentTo = @($PesterBoundParameters['AddVm'])
            }
            elseif ($PesterBoundParameters['AddKind'] -eq 'Runner') {
                $script:state.RunnerSha256 = $PesterBoundParameters['Sha256']
                $script:state.RunnerSentTo = @($PesterBoundParameters['AddVm'])
            }
        }
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('Restore', 'Artifacts', 'Bootstraps', 'T2', 'Telemetry') }
        $outcome.Status | Should -Be 'Pass'
        $script:buildMarks | Should -Be @('clear', 'set', 'clear')

        # A copy that an earlier run released keeps the record: that run's loader may have started a generation since.
        $script:buildMarks.Clear()
        $script:releaseData = [pscustomobject]@{ role = 'Copy'; captured = $true; guestState = 'Running' }
        $null = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('Restore') }
        $script:buildMarks.Count | Should -Be 0

        # A loader that never started records nothing; T1's loader never does.
        $script:buildMarks.Clear()
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoBootstrapLoaderRun -MockWith { New-DemoResult -CheckId ('INFRA.BOOTSTRAP.LOADER_{0}' -f $VmName.ToUpperInvariant()) -Area 'infra' -Target 'T2' -Status 'Fail' -Message 'not started' -Evidence @{ notStarted = $true } }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoVmWatchdog -MockWith { [pscustomobject]@{ Restarted = $false; Saved = ''; Items = @(); Result = (New-TestResult ('DEPLOY.WATCHDOG_{0}' -f $VmName.ToUpperInvariant()) 'Warning') } }
        $script:context['T2Source'] = 'build'
        $null = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('Bootstraps') }
        $null = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T1' -Context $Context -Step @('Bootstraps') }
        $script:buildMarks.Count | Should -Be 0
    }

    It 'sends archost01''s artifacts during the Release without the extension wait or the watchdog, which wait for the Artifacts step (review finding 6)' {
        $script:state.BundleSentTo = @()
        $script:state.RunnerSentTo = @()
        $script:inRelease = $false
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoGoldenGuestAction -MockWith {
            $script:calls.Add('release')
            $alongside = Get-Variable -Name 'WhileRunning' -ValueOnly -ErrorAction SilentlyContinue
            $whileError = ''
            $script:inRelease = $true
            try {
                if ($null -ne $alongside) {
                    & $alongside
                }
            }
            catch {
                $whileError = $_.Exception.Message
            }
            finally {
                $script:inRelease = $false
            }
            [pscustomobject]@{ Succeeded = $true; Error = ''; Seconds = 600; Data = $script:releaseData; WhileRunningError = $whileError }
        }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoVmSettle -MockWith { $script:calls.Add(('settle {0} release={1}' -f $VmName, $script:inRelease)); [pscustomobject]@{ Settled = $true; Results = @() } }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoVmWatchdog -MockWith { $script:calls.Add(('watchdog {0} release={1}' -f $VmName, $script:inRelease)); [pscustomobject]@{ Restarted = $false; Saved = ''; Items = @(); Result = (New-TestResult ('DEPLOY.WATCHDOG_{0}' -f $VmName.ToUpperInvariant()) 'Warning') } }
        # The chunks get stuck while the Release runs, and go through afterward.
        Mock -ModuleName DbHubDemo -CommandName Send-DemoChunkSet -MockWith {
            $script:calls.Add(('chunks {0} release={1}' -f $VmName, $script:inRelease))
            if ($script:inRelease) {
                throw 'no chunk finished for 5 minutes'
            }
            @($File | ForEach-Object { [pscustomobject]@{ Description = $_.Description; Sha256 = $_.Sha256; ChunkCount = 1; Seconds = 90 } })
        }
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('Restore', 'Artifacts', 'Bootstraps') }
        $outcome.Status | Should -Be 'Pass'
        @($script:calls | Where-Object { $_ -match '^(settle|watchdog) .*release=True' }) | Should -BeNullOrEmpty
        $script:calls | Should -Contain 'chunks archost01 release=True'
        $script:calls | Should -Contain 'settle archost01 release=False'
        $script:calls | Should -Contain 'chunks archost01 release=False'
    }

    It 'gives a chunk Run Command Azure didn''t delete on archost01 to the watchdog, then sends one chunk at a time in the same run (R871, 2026-11-17)' {
        # The watchdog's host path deletes the chunks and deallocates and starts the host, which completes the deletes
        # (Restart-DemoVmOnce, in DbHubDemo.OneCommand.Tests.ps1); ending the run there would leave them on the host instead.
        $script:state.BundleSentTo = @()
        $script:state.RunnerSentTo = @()
        $script:sends = 0
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoVmWatchdog -MockWith { $script:calls.Add(('watchdog {0}: {1}' -f $VmName, $Cause)); [pscustomobject]@{ Restarted = $true; Failed = $false; Saved = ''; Items = @(); Result = (New-TestResult ('DEPLOY.WATCHDOG_{0}' -f $VmName.ToUpperInvariant()) 'Warning') } }
        Mock -ModuleName DbHubDemo -CommandName Send-DemoChunkSet -MockWith {
            $script:sends++
            $script:calls.Add(('chunks {0} {1}' -f $VmName, $Parallelism))
            if ($script:sends -eq 1) {
                throw 'archost01: Azure didn''t delete the Run Command of chunk 3 of 8, twice in 5m, so the transfer stops before more chunks stay on archost01: a VM that keeps them may not start again (R871).'
            }
            @($File | ForEach-Object { [pscustomobject]@{ Description = $_.Description; Sha256 = $_.Sha256; ChunkCount = 4; Seconds = 90 } })
        }
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('Artifacts') }
        $outcome.Status | Should -Be 'Pass'
        $sent = @($script:calls | Where-Object { $_ -match '^(chunks|watchdog) ' })
        $sent.Count | Should -Be 3
        $sent[0] | Should -Be 'chunks archost01 8'
        $sent[1] | Should -BeLike 'watchdog archost01: sending its artifacts got stuck (archost01: Azure didn''t delete the Run Command of chunk 3 of 8*R871*'
        $sent[2] | Should -Be 'chunks archost01 1'
        ($outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.WATCHDOG_ARCHOST01' }).status | Should -Be 'Warning'
    }

    Context 'the T2 host''s rebuild when its agent stays down (2026-11-17)' {
        BeforeEach {
            $script:state.BundleSentTo = @()
            $script:state.RunnerSentTo = @()
            $script:sends = 0
            $script:deadSends = 1
            $script:rebuilds = 0
            $script:rebuildWorks = $true
            $script:context['T2Source'] = 'existing-build'
            # The watchdog's in-place recovery: the deletes, one deallocate and start, and the agent still down.
            Mock -ModuleName DbHubDemo -CommandName Invoke-DemoVmWatchdog -MockWith {
                $script:calls.Add(('watchdog {0}' -f $VmName))
                $result = New-DemoResult -CheckId ('DEPLOY.WATCHDOG_{0}' -f $VmName.ToUpperInvariant()) -Area 'infra' -Target 'T2' -Status 'Fail' -Message ('{0} was deallocated and started automatically at 05:37 (local time), but its VM agent wasn''t Ready within 20 minutes.' -f $VmName) -Evidence ([ordered]@{ vmName = $VmName; agentDead = $true })
                [pscustomobject]@{ Restarted = $true; Recovered = $false; Failed = $true; AgentDead = $true; Saved = ''; Items = @(); Result = $result; Results = @() }
            }
            Mock -ModuleName DbHubDemo -CommandName Send-DemoChunkSet -MockWith {
                $script:sends++
                $script:calls.Add(('chunks {0}' -f $VmName))
                if ($script:sends -le $script:deadSends) {
                    throw 'archost01: no chunk finished for 5 minutes'
                }
                @($File | ForEach-Object { [pscustomobject]@{ Description = $_.Description; Sha256 = $_.Sha256; ChunkCount = 1; Seconds = 90 } })
            }
            Mock -ModuleName DbHubDemo -CommandName Invoke-DemoT2HostRebuild -MockWith {
                $script:rebuilds++
                $script:calls.Add(('rebuild: {0}' -f $Cause))
                $status = if ($script:rebuildWorks) { 'Warning' } else { 'Fail' }
                $result = New-DemoResult -CheckId 'DEPLOY.T2.HOSTREBUILD' -Area 'infra' -Target 'T2' -Status $status -Message ('rebuild {0}' -f $status)
                [pscustomobject]@{ Rebuilt = $script:rebuildWorks; Result = $result; Results = @($result) }
            }
        }

        It 'rebuilds archost01 once, then runs T2''s steps again on the new host, and the failed attempt''s Fails become Warnings' {
            $context = $script:context
            $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('Artifacts', 'Bootstraps', 'T2', 'Telemetry') }
            $outcome.Status | Should -Be 'Pass'
            $outcome.Steps | Should -Be @('Artifacts', 'Bootstraps', 'T2', 'Telemetry')
            $script:rebuilds | Should -Be 1
            @($script:calls | Where-Object { $_ -match '^(chunks|watchdog|rebuild|loader) ' -or $_ -match '^rebuild:' }) | Should -Be @('chunks archost01', 'watchdog archost01', 'rebuild: T2''s Artifacts step', 'chunks archost01', 'loader archost01')
            $context['T2Source'] | Should -Be 'build'
            @($outcome.Results | Where-Object { [string]$_.status -eq 'Fail' }) | Should -BeNullOrEmpty -Because 'the rebuild took over, so nothing keeps the run from DONE'
            $watchdog = $outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.WATCHDOG_ARCHOST01' }
            $watchdog.status | Should -Be 'Warning'
            $watchdog.message | Should -Match 'deploy\.ps1 then rebuilt archost01 \(DEPLOY\.T2\.HOSTREBUILD\)\.$'
            ($outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.T2.HOSTREBUILD' }).status | Should -Be 'Warning'
        }

        It 'counts the new host''s build from its rebuild, not from the track''s first step (live on rg-dbhubmn-demo, 2026-11-17)' {
            $script:context['WaitForT2'] = $true
            $script:buildFrom = $null
            Mock -ModuleName DbHubDemo -CommandName Invoke-DemoT2HostRebuild -MockWith {
                $script:rebuilds++
                # Strictly later than anything before the rebuild, the track's first step included.
                $before = [DateTime]::UtcNow
                while ([DateTime]::UtcNow -le $before) { }
                $script:rebuiltAt = [DateTime]::UtcNow
                $result = New-DemoResult -CheckId 'DEPLOY.T2.HOSTREBUILD' -Area 'infra' -Target 'T2' -Status 'Warning' -Message 'rebuild Warning'
                [pscustomobject]@{ Rebuilt = $true; Result = $result; Results = @($result) }
            }
            Mock -ModuleName DbHubDemo -CommandName Wait-DemoT2HostBuild -MockWith {
                $script:buildFrom = $StartedUtc
                [pscustomobject]@{ Failed = $false; TimedOut = $false; Rebuilt = $false; Results = [System.Collections.Generic.List[object]]::new().ToArray(); Health = [pscustomobject]@{ state = 'Ready'; currentStep = 'WorkloadRunner'; message = 'Every step is in the desired state.'; installMode = 'JumpstartImage' } }
            }
            $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('Artifacts', 'Bootstraps', 'T2', 'Telemetry') }
            $outcome.Status | Should -Be 'Pass'
            $script:rebuilds | Should -Be 1
            $script:buildFrom | Should -Not -BeNullOrEmpty
            ([datetime]$script:buildFrom) | Should -BeGreaterOrEqual $script:rebuiltAt
        }

        It 'ends the track with the rebuild''s Fail first when the rebuild fails' {
            $script:rebuildWorks = $false
            $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('Artifacts', 'Bootstraps', 'T2', 'Telemetry') }
            $outcome.Status | Should -Be 'Fail'
            $outcome.Steps | Should -BeNullOrEmpty
            $ids = @($outcome.Results | ForEach-Object { [string]$_.checkId })
            [array]::IndexOf($ids, 'DEPLOY.T2.HOSTREBUILD') | Should -BeLessThan ([array]::IndexOf($ids, 'DEPLOY.WATCHDOG_ARCHOST01'))
            ($outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.WATCHDOG_ARCHOST01' }).status | Should -Be 'Fail'
        }

        It 'rebuilds only once per run: a new host whose agent stays down too ends the track' {
            $script:deadSends = 2
            $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('Artifacts', 'Bootstraps', 'T2', 'Telemetry') }
            $outcome.Status | Should -Be 'Fail'
            $script:rebuilds | Should -Be 1
            $script:sends | Should -Be 2
        }

        It 'never rebuilds for T1''s VM' {
            $script:state.BundleSentTo = @()
            $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T1' -Context $Context -Step @('Artifacts') }
            $outcome.Status | Should -Be 'Fail'
            $script:rebuilds | Should -Be 0
        }

        It 'waits for, and recovers, a host whose agent is down before the T2 step''s Run Commands; a Ready host goes on at once' {
            $script:settles = [System.Collections.Generic.List[string]]::new()
            Mock -ModuleName DbHubDemo -CommandName Invoke-DemoVmSettle -MockWith { $script:settles.Add(('{0} {1}' -f $VmName, (@($ProgressId) -join ','))); [pscustomobject]@{ Settled = $true; Results = @() } }
            $script:hostAgent = 'Not Ready'
            $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('T2') }
            $outcome.Status | Should -Be 'Pass'
            @($script:settles) | Should -Be @('archost01 T2.HostBuild')

            $script:settles.Clear()
            $script:hostAgent = 'Ready'
            $null = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('T2') }
            @($script:settles) | Should -BeNullOrEmpty
        }

        It 'rebuilds the host when the T2 step finds its agent down and the deallocate and start don''t bring it back, then runs the steps the new host needs' {
            $script:hostAgent = 'Not Ready'
            $script:deadSends = 0
            Mock -ModuleName DbHubDemo -CommandName Invoke-DemoVmSettle -MockWith {
                $script:calls.Add(('settle {0}' -f $VmName))
                if ($script:rebuilds -eq 0) {
                    $dead = New-DemoResult -CheckId 'DEPLOY.WATCHDOG_ARCHOST01' -Area 'infra' -Target 'T2' -Status 'Fail' -Message 'archost01''s VM agent wasn''t Ready within 20 minutes.' -Evidence ([ordered]@{ vmName = $VmName; agentDead = $true })
                    return [pscustomobject]@{ Settled = $false; Results = @($dead) }
                }
                [pscustomobject]@{ Settled = $true; Results = @() }
            }
            $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('T2') }
            $outcome.Status | Should -Be 'Pass'
            $script:rebuilds | Should -Be 1
            # Each step waits for the new host's agent again: the rebuild clears what was settled on the old one.
            @($script:calls | Where-Object { $_ -match '^(settle|chunks) ' -or $_ -match '^rebuild:' }) | Should -Be @('settle archost01', 'rebuild: T2''s T2 step', 'settle archost01', 'chunks archost01', 'settle archost01', 'settle archost01')
            $outcome.Steps | Should -Be @('Artifacts', 'Bootstraps', 'T2')
            ($outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.WATCHDOG_ARCHOST01' }).status | Should -Be 'Warning'
        }
    }

    It 'clears chunk Run Commands Azure hadn''t deleted on archost01 through the watchdog once the artifacts are recorded, and only warns on sqlvm01 (R871, 2026-11-17)' {
        $script:recorded = [System.Collections.Generic.List[string]]::new()
        Mock -ModuleName DbHubDemo -CommandName Set-DemoDeploymentStateLocked -MockWith { if ($PesterBoundParameters['AddVm']) { $script:calls.Add(('recorded {0} {1}' -f $PesterBoundParameters['AddKind'], $PesterBoundParameters['AddVm'])) } }
        Mock -ModuleName DbHubDemo -CommandName Send-DemoChunkSet -MockWith {
            $script:calls.Add(('chunks {0}' -f $VmName))
            @($File | ForEach-Object { [pscustomobject]@{ Description = $_.Description; Sha256 = $_.Sha256; ChunkCount = 1; Seconds = 90; Stalled = $false; LeftoverRunCommands = @('DbHubDemo-Chunk-0123456789ab-001') } })
        }
        $script:watchdogRestarts = $true
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoVmWatchdog -MockWith { $script:calls.Add(('watchdog {0}: {1}' -f $VmName, $Cause)); [pscustomobject]@{ Restarted = $script:watchdogRestarts; Recovered = $script:watchdogRestarts; Failed = $false; Saved = ''; Items = @(); Result = (New-DemoResult -CheckId ('DEPLOY.WATCHDOG_{0}' -f $VmName.ToUpperInvariant()) -Area 'infra' -Target 'T2' -Status 'Warning' -Message 'archost01 wasn''t restarted (its guest build may be running)'); Results = @() } }
        $script:state.BundleSentTo = @()
        $script:state.RunnerSentTo = @()
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('Artifacts') }
        $outcome.Status | Should -Be 'Pass'
        $order = @($script:calls | Where-Object { $_ -match '^(chunks|recorded|watchdog) ' })
        $order[0] | Should -Be 'chunks archost01'
        $order[1..2] | Should -Be @('recorded Bundle archost01', 'recorded Runner archost01') -Because 'the artifacts arrived, so they''re recorded before the host is deallocated'
        $order[3] | Should -BeLike 'watchdog archost01: Azure hadn''t deleted 1 chunk Run Command(s) on it after its artifacts arrived (DbHubDemo-Chunk-0123456789ab-001), and a T2 host that keeps them may not start again'
        $outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.ARTIFACTS.CLEANUP_ARCHOST01' } | Should -BeNullOrEmpty

        # A host that mustn't be restarted now keeps them, and the Warning says what stops the demo safely.
        $script:calls.Clear()
        $script:watchdogRestarts = $false
        $script:state.BundleSentTo = @()
        $script:state.RunnerSentTo = @()
        $blocked = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('Artifacts') }
        $cleanup = $blocked.Results | Where-Object { $_.checkId -eq 'DEPLOY.ARTIFACTS.CLEANUP_ARCHOST01' }
        $cleanup.status | Should -Be 'Warning'
        $cleanup.message | Should -Match 'weren''t cleared now: archost01 wasn''t restarted \(its guest build may be running\)\. A T2 host that keeps them may not start again\.'
        $cleanup.remediation | Should -Match '^Stop the demo with \./scripts/stop-demo\.ps1, which deletes them before it deallocates the host'

        # sqlvm01's deletes finish on their own: a Warning, as before, and no watchdog.
        $script:calls.Clear()
        $script:state.BundleSentTo = @()
        $script:state.RunnerSentTo = @()
        $t1 = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T1' -Context $Context -Step @('Artifacts') }
        ($t1.Results | Where-Object { $_.checkId -eq 'DEPLOY.ARTIFACTS.CLEANUP_SQLVM01' }).status | Should -Be 'Warning'
        @($script:calls | Where-Object { $_ -match '^watchdog ' }) | Should -BeNullOrEmpty
    }

    It 'fails the T2 step when the host''s own last step failed, instead of passing on the Arc checks (live, 2026-10-27)' {
        # The host installs T2's runner after onboarding; live, setup --target T2 failed while every Arc check passed.
        Mock -ModuleName DbHubDemo -CommandName Wait-DemoVmHealthState -MockWith { $script:calls.Add('health ' + $VmName); [pscustomobject]@{ Health = [pscustomobject]@{ state = 'Failed'; message = 'Step WorkloadRunner failed: setup --target T2: Fail.' }; Polls = 4 } }
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('T2', 'Telemetry') }
        $outcome.Status | Should -Be 'Fail'
        $ready = $outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.T2.READY' }
        $ready.status | Should -Be 'Fail'
        $ready.message | Should -Match 'WorkloadRunner failed'
        $ready.remediation | Should -Match 'Get-DemoVmHealth -VmName archost01 -View Full'
        $script:calls | Should -Not -Contain 'profile T2'
        $script:calls | Should -Not -Contain 'telemetry T2'
    }

    It 'waits for the host only when T2 has a runner, and carries on with a Warning when it isn''t Ready in time' {
        Mock -ModuleName DbHubDemo -CommandName Wait-DemoVmHealthState -MockWith { $script:calls.Add('health ' + $VmName); [pscustomobject]@{ Health = [pscustomobject]@{ state = 'InProgress'; message = 'Step WorkloadRunner is running.' }; Polls = 30 } }
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('T2') }
        ($outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.T2.READY' }).status | Should -Be 'Warning'
        $script:calls | Should -Contain 'profile T2'
        $script:calls.Clear()
        $script:state.RunnerSha256 = ''
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('T2') }
        $script:calls | Should -Not -Contain 'health archost01'
        $outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.T2.READY' } | Should -BeNullOrEmpty
    }

    It 'tries T2''s first migration assessment again after the host is Ready, and its new row replaces the Warning (2026-11-18 live finding)' {
        $warning = New-DemoResult -CheckId 'T2.ARC.MIGRATIONASSESSMENT' -Area 't2' -Target 'T2' -Status 'Warning' -Message 'Migration assessment is on for arcsql01, but Azure didn''t take its first run: (InternalServerError)' -Evidence ([ordered]@{ enabled = $true; uploadedAt = ''; runStarted = '' })
        $script:arcRows = @((New-TestResult 'T2.ARC.ONBOARDING'), (New-TestResult 'T2.ARC.CONNECTED'), $warning)
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoArcConfiguration -MockWith { $script:calls.Add('arc'); $script:arcRows }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoArcMigrationAssessmentRetry -MockWith {
            $script:calls.Add('assessment retry')
            New-DemoResult -CheckId 'T2.ARC.MIGRATIONASSESSMENT' -Area 't2' -Target 'T2' -Status 'Pass' -Message 'Migration assessment is on for arcsql01, and its first run started (InProgress).'
        }
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('T2') }
        $outcome.Status | Should -Be 'Pass'
        $rows = @($outcome.Results | Where-Object { $_.checkId -eq 'T2.ARC.MIGRATIONASSESSMENT' })
        $rows.Count | Should -Be 1
        $rows[0].status | Should -Be 'Pass'
        $calls = @($script:calls)
        [array]::IndexOf($calls, 'assessment retry') | Should -BeGreaterThan ([array]::IndexOf($calls, 'health archost01'))
        [array]::IndexOf($calls, 'assessment retry') | Should -BeLessThan ([array]::IndexOf($calls, 'profile T2'))

        # A row that needs no retry, an uploaded one or none at all, tries nothing more.
        $script:calls.Clear()
        $script:arcRows = @((New-TestResult 'T2.ARC.ONBOARDING'), (New-TestResult 'T2.ARC.CONNECTED'), (New-TestResult 'T2.ARC.MIGRATIONASSESSMENT'))
        $null = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('T2') }
        $script:calls | Should -Not -Contain 'assessment retry'
    }

    It 'says why the host''s waits stopped when Azure keeps its Run Commands in Deleting: the Ready wait and the build wait (2026-11-13 live finding)' {
        Mock -ModuleName DbHubDemo -CommandName Wait-DemoVmHealthState -MockWith { $script:calls.Add('health ' + $VmName); [pscustomobject]@{ Health = [pscustomobject]@{ state = 'InProgress'; message = 'Step WorkloadRunner is running.' }; Polls = 3; Full = $true } }
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('T2') }
        $ready = $outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.T2.READY' }
        $ready.status | Should -Be 'Warning'
        $ready.message | Should -Match 'couldn''t be read for 15 minutes, because Azure keeps archost01''s Run Commands in Deleting'

        $script:context['T2Source'] = 'build'
        $script:context['WaitForT2'] = $true
        Mock -ModuleName DbHubDemo -CommandName Wait-DemoT2HostBuild -MockWith { [pscustomobject]@{ Health = [pscustomobject]@{ state = 'InProgress'; currentStep = 'GuestFirstBoot' }; TimedOut = $true; Failed = $false; Rebuilt = $false; Results = @(); Full = $true } }
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('T2') }
        $outcome.Status | Should -Be 'Open'
        $wait = $outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.T2.WAIT' }
        $wait.status | Should -Be 'Manual action required'
        $wait.message | Should -Match 'health couldn''t be read for 15 minutes, because Azure keeps its Run Commands in Deleting'
        $wait.message | Should -Match 'last reported step GuestFirstBoot'
        $wait.remediation | Should -Match 'Run \./scripts/deploy\.ps1 again in about 30 minutes'
    }

    It 'says so when an earlier run already released the copy, instead of claiming a reset (live, 2026-10-22)' {
        $script:context['T2Source'] = 'existing-golden'
        $script:releaseData = [pscustomobject]@{ role = 'Copy'; captured = $true; guestState = 'Running' }
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('Restore') }
        $restore = $outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.T2.RESTORE' }
        $restore.status | Should -Be 'Pass'
        $restore.message | Should -Match 'an earlier run released'
        $restore.message | Should -Not -Match 'reset locally'
        $script:calls | Should -Not -Contain 'password'
    }

    It 'takes the host build''s follow-up results as they are, none or one rebuild, under strict mode (live, 2026-11-09)' {
        # Live (849d4c2): a fresh deployment's T2 step stopped at WaitingForArcOnboarding with "The property 'checkId' cannot be
        # found on this object": Wait-DemoT2HostBuild returns Results as an array, always, and the step read it with
        # Get-DemoMemberValue, which returns an array whole, so an empty one became one item that's an empty array. The mock
        # returns the function's real shape (Results = $followUp.ToArray()); the module runs under Set-StrictMode -Version Latest.
        $script:context['T2Source'] = 'build'
        $script:context['WaitForT2'] = $true
        $script:followUp = @()
        Mock -ModuleName DbHubDemo -CommandName Wait-DemoT2HostBuild -MockWith {
            $followUp = [System.Collections.Generic.List[object]]::new()
            foreach ($item in $script:followUp) {
                $followUp.Add($item)
            }
            [pscustomobject]@{ Health = [pscustomobject]@{ state = 'WaitingForArcOnboarding'; currentStep = 'ArcOnboarding'; message = 'Waiting for the orchestrator to onboard arcsql01 to Azure Arc.' }; TimedOut = $false; Failed = $false; Rebuilt = ($followUp.Count -gt 0); Results = $followUp.ToArray() }
        }

        # None, as in every fresh deployment.
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('T2') }
        $outcome.Results | Where-Object { [string]$_.checkId -like 'DEPLOY.TRACK.*' } | Should -BeNullOrEmpty
        $outcome.Status | Should -Be 'Pass'
        $script:calls | Should -Contain 'arc force=False'

        # One: the rebuild's own result lands in the track's results, as that result, not as an array that holds it.
        $script:calls.Clear()
        $script:followUp = @(New-DemoResult -CheckId 'DEPLOY.T2.REBUILD' -Area 'infra' -Target 'T2' -Status 'Warning' -Message 'archost01 makes T2 again from Arc Jumpstart''s image.')
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('T2') }
        $outcome.Results | Where-Object { [string]$_.checkId -like 'DEPLOY.TRACK.*' } | Should -BeNullOrEmpty
        @($outcome.Results | Where-Object { $_ -is [System.Array] }).Count | Should -Be 0
        $rebuild = @($outcome.Results | Where-Object { $_ -isnot [System.Array] -and [string]$_.checkId -eq 'DEPLOY.T2.REBUILD' })
        $rebuild.Count | Should -Be 1
        $rebuild[0].status | Should -Be 'Warning'
    }

    It 'shows what failed in the sign-in data check after the Arc onboarding on its own row, and its guest recovery on T2''s restart row (2026-11-19, dbhubfn)' {
        $script:context['T2Source'] = 'build'
        $script:context['WaitForT2'] = $true
        Mock -ModuleName DbHubDemo -CommandName Wait-DemoT2HostBuild -MockWith { [pscustomobject]@{ Health = [pscustomobject]@{ state = 'WaitingForArcOnboarding'; currentStep = 'ArcOnboarding'; message = 'Waiting for the orchestrator.' }; TimedOut = $false; Failed = $false; Rebuilt = $false; Results = [System.Collections.Generic.List[object]]::new().ToArray() } }
        $script:atUtc = [DateTime]::UtcNow.AddMinutes(1).ToString('o', [System.Globalization.CultureInfo]::InvariantCulture)
        $script:sweepRecord = [ordered]@{
            status        = 'Fail'
            message       = 'After the cleanup, sign-in data is left (fail closed): arcsql01 (guest): arcsql01 (guest) couldn''t be reached (Running: The Hyper-V socket target process has ended. (PSSessionStateBroken)). It ran 3 more times, and each failed too, after archost01 restarted arcsql01 once for this run.'
            seconds       = 412
            guestRecovery = [ordered]@{ action = 'Restart'; restarted = $true; recovered = $false; ranAgain = $true; seconds = 140; atUtc = $script:atUtc; restartUtc = $script:atUtc; stoppedBy = 'Shutdown'; by = 'the sign-in data cleanup'; reason = 'The Hyper-V socket target process has ended. (PSSessionStateBroken)' }
        }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoArcConfiguration -MockWith {
            New-DemoResult -CheckId 'T2.ARC.ONBOARDING' -Area 't2' -Target 'T2' -Status 'Fail' -Message ('arcsql01 is onboarded, but the onboarding token''s traces couldn''t be removed and verified: {0}' -f $script:sweepRecord['message']) -Evidence ([ordered]@{ signInData = $script:sweepRecord }) -Remediation 'Run ./scripts/deploy.ps1 again: it runs the sign-in data cleanup after the Arc onboarding and its check again by itself, and T2 goes on once it passes.'
        }
        $progress = Join-Path -Path $TestDrive -ChildPath ('progress-' + [guid]::NewGuid().ToString('N') + '.json')
        InModuleScope DbHubDemo -Parameters @{ Path = $progress } { Initialize-DemoProgress -Path $Path -Model (New-DemoProgressModel -Catalog (Get-DemoProgressCatalog)) -Confirm:$false }
        $script:context['ProgressPath'] = $progress
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('T2') }
        $outcome.Status | Should -Be 'Fail'
        $restart = @($outcome.Results | Where-Object { [string]$_.checkId -eq 'DEPLOY.T2.GUESTRESTART' })
        $restart.Count | Should -Be 1
        $restart[0].status | Should -Be 'Fail'
        $restart[0].message | Should -Match 'the sign-in data cleanup restarted arcsql01 once for this run'
        $model = Get-Content -LiteralPath $progress -Raw | ConvertFrom-Json -AsHashtable -Depth 20
        $rows = @{}
        foreach ($track in @($model['tracks'])) { foreach ($item in @($track['steps'])) { $rows[[string]$item['id']] = $item } }
        $rows['T2.SignInCleanup']['state'] | Should -Be 'Failed'
        $rows['T2.SignInCleanup']['status'] | Should -Be 'Fail'
        $rows['T2.SignInCleanup']['message'] | Should -Match 'couldn''t be reached \(Running: The Hyper-V socket target process has ended'
        $rows['T2.SignInCleanup']['message'] | Should -Match '\./scripts/deploy\.ps1 runs it again'
        $rows['T2.GuestRestart']['state'] | Should -Be 'Failed'
        $rows['T2.GuestRestart']['message'] | Should -Match 'the sign-in data cleanup restarted arcsql01'

        # A sweep whose retry got through (the break was over): T2 goes on, and the restart row says so as a Warning.
        $script:sweepRecord = [ordered]@{ status = 'Pass'; message = 'Sign-in data was removed from archost01 and arcsql01 (guest), and none is left.'; seconds = 230; guestRecovery = [ordered]@{ action = 'Healed'; restarted = $false; recovered = $true; ranAgain = $true; seconds = 0; atUtc = $script:atUtc; restartUtc = ''; stoppedBy = ''; by = 'the sign-in data cleanup'; reason = 'The Hyper-V socket target process has ended. (PSSessionStateBroken)' } }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoArcConfiguration -MockWith {
            New-DemoResult -CheckId 'T2.ARC.ONBOARDING' -Area 't2' -Target 'T2' -Status 'Pass' -Message 'arcsql01 is onboarded and Connected; the host continues its bootstrap.' -Evidence ([ordered]@{ signInData = $script:sweepRecord })
            New-DemoResult -CheckId 'T2.ARC.CONNECTED' -Area 't2' -Target 'T2' -Status 'Pass' -Message 'Connected.'
        }
        $progress = Join-Path -Path $TestDrive -ChildPath ('progress-' + [guid]::NewGuid().ToString('N') + '.json')
        InModuleScope DbHubDemo -Parameters @{ Path = $progress } { Initialize-DemoProgress -Path $Path -Model (New-DemoProgressModel -Catalog (Get-DemoProgressCatalog)) -Confirm:$false }
        $script:context['ProgressPath'] = $progress
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('T2') }
        $outcome.Status | Should -Be 'Pass'
        $retry = @($outcome.Results | Where-Object { [string]$_.checkId -eq 'DEPLOY.T2.GUESTRETRY' })
        $retry.Count | Should -Be 1
        $retry[0].status | Should -Be 'Warning'
        $model = Get-Content -LiteralPath $progress -Raw | ConvertFrom-Json -AsHashtable -Depth 20
        $rows = @{}
        foreach ($track in @($model['tracks'])) { foreach ($item in @($track['steps'])) { $rows[[string]$item['id']] = $item } }
        $rows['T2.SignInCleanup']['state'] | Should -Be 'Done'
        $rows['T2.GuestRestart']['state'] | Should -Be 'Done'
        $rows['T2.GuestRestart']['status'] | Should -Be 'Warning'
        $rows['T2.GuestRestart']['message'] | Should -Match 'the sign-in data cleanup waited until arcsql01 answered again'
    }

    It 'clears what an earlier guided stop left open before the T2 host''s loader starts a new generation, and nothing without it (review of 849d4c2, 2026-11-09)' {
        # The T2 host runs a guest built in PaygWizard mode as JumpstartImage now, so an earlier guided stop's request there
        # would keep that guest waiting for a person: it goes before the loader, with Bastion and a handed-over host password.
        Mock -ModuleName DbHubDemo -CommandName Complete-DemoGuidedStop -MockWith { $script:calls.Add('cleanup'); $script:state.HostPasswordUtc = ''; @() }
        $script:context['T2Source'] = 'build'
        $script:state.HostPasswordUtc = '2026-10-29T15:00:00Z'
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('Bootstraps') }
        $outcome.Status | Should -Be 'Pass'
        @($script:calls | Where-Object { $_ -in 'cleanup', 'loader archost01' }) | Should -Be @('cleanup', 'loader archost01')
        ($outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.T2.GUIDEDLEFTOVER' }).status | Should -Be 'Pass'

        # Nothing recorded, as in a fresh deployment: the loader alone.
        $script:calls.Clear()
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('Bootstraps') }
        $script:calls | Should -Not -Contain 'cleanup'
        $script:calls | Should -Contain 'loader archost01'
        $outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.T2.GUIDEDLEFTOVER' } | Should -BeNullOrEmpty

        # A cleanup that fails doesn't stop the loader: a Warning names the command that finishes it.
        $script:calls.Clear()
        $script:state.HostPasswordUtc = '2026-10-29T15:00:00Z'
        Mock -ModuleName DbHubDemo -CommandName Clear-DemoGuidedStopLeftover -MockWith { throw 'The Run Command failed.' }
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('Bootstraps') }
        $script:calls | Should -Contain 'loader archost01'
        $leftover = $outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.T2.GUIDEDLEFTOVER' }
        $leftover.status | Should -Be 'Warning'
        $leftover.remediation | Should -Match 'stop-demo\.ps1 -RemoveBastionOnly'
    }

    It 'leaves the final word to the T2 step''s own cleanup: what stays open before the loader is a Warning there (review of 27396a4)' {
        # The review: a Manual action required from the cleanup before the loader (Bastion's removal failing once, say)
        # outvoted the T2 step's later Pass, so the run ended NOT DONE, naming stop-demo.ps1, with nothing open.
        Mock -ModuleName DbHubDemo -CommandName Complete-DemoGuidedStop -MockWith {
            $script:calls.Add('cleanup')
            # The first try leaves the handed-over host password; the second works.
            if (@($script:calls | Where-Object { $_ -eq 'cleanup' }).Count -gt 1) {
                $script:state.HostPasswordUtc = ''
            }
            @()
        }
        $script:state.HostPasswordUtc = '2026-10-29T15:00:00Z'
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('Bootstraps', 'T2') }
        $outcome.Status | Should -Be 'Pass'
        @($script:calls | Where-Object { $_ -in 'cleanup', 'loader archost01' }) | Should -Be @('cleanup', 'loader archost01', 'cleanup')
        $leftover = @($outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.T2.GUIDEDLEFTOVER' })
        @($leftover | ForEach-Object { [string]$_.status }) | Should -Be @('Warning', 'Pass')
        $leftover[0].message | Should -Match 'still open after this cleanup; the T2 step tries again at its end, and DONE waits until nothing is open'
    }

    It 'reports a T2 that builds its guest as running in the background, without waiting' {
        $script:context['T2Source'] = 'build'
        $script:arcConnected = $false
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('Restore', 'Artifacts', 'Bootstraps', 'T2', 'Telemetry') }
        $outcome.Status | Should -Be 'Background'
        ($outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.T2.BACKGROUND' }).status | Should -Be 'Manual action required'
        ($outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.T2.RESTORE' }).status | Should -Be 'Not selected'
        $script:calls | Should -Contain 'arc force=False'
        $script:calls | Should -Not -Contain 'password'
        $script:calls | Should -Not -Contain 'telemetry T2'
    }

    It 'cleans up what an earlier guided stop left open at the end of the T2 step: after -NoWaitForT2, on a golden redeploy, and after the wait, which starts no guided stop (Phase 28 review)' {
        # The review: a rerun after a Ctrl+C at the guided stop, with setup finished meanwhile, could end DONE with Bastion
        # up and the handed-over host password valid. The guided stop itself is retired (2026-11-09): no run starts one.
        Mock -ModuleName DbHubDemo -CommandName Complete-DemoGuidedStop -MockWith { $script:calls.Add('cleanup'); $script:state.HostPasswordUtc = ''; @() }
        $cleanups = { @($script:calls | Where-Object { $_ -eq 'cleanup' }).Count }

        # -NoWaitForT2 (this context doesn't wait): T2 goes on in the background, and the step still cleans up.
        $script:context['T2Source'] = 'build'
        $script:arcConnected = $false
        $script:state.HostPasswordUtc = '2026-10-29T15:00:00Z'
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('T2') }
        $outcome.Status | Should -Be 'Background'
        & $cleanups | Should -Be 1
        ($outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.T2.GUIDEDLEFTOVER' }).status | Should -Be 'Pass'

        # A golden redeploy.
        $script:calls.Clear()
        $script:context['T2Source'] = 'golden'
        $script:arcConnected = $true
        $script:state.HostPasswordUtc = '2026-10-29T15:00:00Z'
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('T2') }
        $outcome.Status | Should -Be 'Pass'
        & $cleanups | Should -Be 1

        # The default wait: the step cleans up once, at its end, and no guided stop starts, whatever the run's mode says.
        Mock -ModuleName DbHubDemo -CommandName Wait-DemoT2HostBuild -MockWith { [pscustomobject]@{ Failed = $false; TimedOut = $false; Rebuilt = $false; Results = [System.Collections.Generic.List[object]]::new().ToArray(); Health = [pscustomobject]@{ state = 'Ready'; currentStep = 'WorkloadRunner'; message = 'Every step is in the desired state.'; installMode = 'PaygWizard' } } }
        foreach ($mode in 'JumpstartImage', 'PaygWizard') {
            $config['t2SqlInstallMode'] = $mode
            $script:calls.Clear()
            $script:context['T2Source'] = 'build'
            $script:context['WaitForT2'] = $true
            $script:state.HostPasswordUtc = '2026-10-29T15:00:00Z'
            $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('T2') }
            $outcome.Status | Should -Be 'Pass' -Because $mode
            & $cleanups | Should -Be 1 -Because $mode
            @($outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.T2.GUIDEDLEFTOVER' }).Count | Should -Be 1 -Because $mode
            $outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.T2.GUIDEDSTOP' } | Should -BeNullOrEmpty -Because $mode
        }

        # Nothing open: nothing to clean up.
        $script:calls.Clear()
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('T2') }
        & $cleanups | Should -Be 0
        $outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.T2.GUIDEDLEFTOVER' } | Should -BeNullOrEmpty
    }

    It 'runs the Fabric track: notebooks and dashboard, the history report, then the Fabric app step' {
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoFabricStage -MockWith { $script:calls.Add('fabric stage'); New-TestResult 'FABRIC.IMPORT.NB_DATABASEHUB_DEPLOYMENT' }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoPowerBIStage -MockWith { $script:calls.Add('powerbi'); New-TestResult 'FABRIC.SEMANTICMODEL.DATA' $script:powerBIStatus }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoFabricAppStage -MockWith { $script:calls.Add('fabric app'); New-TestResult 'DEPLOY.FABRIC.APP' 'Not selected' }
        $script:powerBIStatus = 'Pass'
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'Fabric' -Context $Context -Step @('Fabric') }
        $outcome.Status | Should -Be 'Pass'
        @($script:calls | Where-Object { $_ -in 'fabric stage', 'powerbi', 'fabric app' }) | Should -Be @('fabric stage', 'powerbi', 'fabric app')
        ($outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.FABRIC.APP' }).status | Should -Be 'Not selected'
        $script:powerBIStatus = 'Fail'
        (InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'Fabric' -Context $Context -Step @('Fabric') }).Status | Should -Be 'Fail'
    }

    It 'works out the history''s kept values between the notebooks and the history model, whose step gets the form they allow, and never fails the track for them (F35, 2026-11-23)' {
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoFabricStage -MockWith { $script:calls.Add('fabric stage'); New-TestResult 'FABRIC.IMPORT.NB_DATABASEHUB_DEPLOYMENT' }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoPowerBIStage -MockWith { $script:calls.Add(('powerbi form={0}' -f $SnapshotValueForm)); New-TestResult 'FABRIC.SEMANTICMODEL.DATA' }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoFabricAppStage -MockWith { $script:calls.Add('fabric app'); New-TestResult 'DEPLOY.FABRIC.APP' 'Not selected' }
        foreach ($case in @(@{ Form = 'Kept'; Status = 'Pass' }, @{ Form = ''; Status = 'Warning' })) {
            $script:calls.Clear()
            $script:keptForm = $case.Form
            $script:keptStatus = $case.Status
            $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'Fabric' -Context $Context -Step @('Fabric') }
            $outcome.Status | Should -Be 'Pass'
            @($script:calls | Where-Object { $_ -in 'fabric stage', 'kept values', 'fabric app' -or $_ -like 'powerbi*' }) | Should -Be @('fabric stage', 'kept values', ('powerbi form={0}' -f $case.Form), 'fabric app')
            ($outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.FABRIC.KEPTVALUE' }).status | Should -Be $case.Status
        }
        Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoHistoryKeptValue -Times 2 -Exactly -ParameterFilter { $CheckId -eq 'DEPLOY.FABRIC.KEPTVALUE' -and $ProgressId -eq 'Fabric.KeptValues' -and $RunAgain -eq './scripts/deploy.ps1 -FromStage Fabric' -and $TimeoutMinutes -eq 30 -and $DecidesModelForm }
    }

    It 'ends a first deployment''s Fabric step without a Fail when a busy capacity kept the first history run queued past its wait: the model refreshes once it completes, before the Insights app (#68)' {
        # Live (2026-11-19, a shared F4): the run was still queued after 10 minutes, the model refreshed before scenario_runs
        # existed, FABRIC.SEMANTICMODEL.REFRESH failed, and the run ended NOT DONE.
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoFabricStage -MockWith {
            $script:calls.Add('fabric stage')
            New-DemoResult -CheckId 'FABRIC.NOTEBOOKRUN.NB_DATABASEHUB_LIVEACTIVITY' -Area 'fabric' -Target 'fabric' -Status 'Warning' -Message 'NB_DatabaseHub_LiveActivity is still NotStarted after 45 minutes; it keeps running. Check its run in the workspace (Monitor hub).' -Evidence ([ordered]@{ status = 'NotStarted'; jobLocation = 'https://api.fabric.microsoft.com/v1/workspaces/22222222-2222-2222-2222-222222222222/items/44444444-4444-4444-4444-444444444444/jobs/instances/55555555-5555-5555-5555-555555555555' })
        }
        $script:powerBIRuns = 0
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoPowerBIStage -MockWith {
            $script:calls.Add('powerbi')
            $script:powerBIRuns++
            if ($script:powerBIRuns -eq 1) {
                New-DemoResult -CheckId 'FABRIC.SEMANTICMODEL.REFRESH' -Area 'fabric' -Target 'fabric' -Status 'Fail' -Message 'The refresh ended with status Failed: | 0xC14700C7 We cannot access the source Delta table ''<oii>scenario_runs</oii>'' referenced by table ''<oii>Scenario Runs</oii>''.'
                New-DemoResult -CheckId 'FABRIC.SEMANTICMODEL.DATA' -Area 'fabric' -Target 'fabric' -Status 'Not selected' -Message 'The import or the refresh of the semantic model didn''t pass, so its measures weren''t evaluated.'
            }
            else {
                New-DemoResult -CheckId 'FABRIC.SEMANTICMODEL.REFRESH' -Area 'fabric' -Target 'fabric' -Status 'Pass' -Message 'Refreshed the semantic model (Direct Lake framing) in about 5 seconds.'
                New-DemoResult -CheckId 'FABRIC.SEMANTICMODEL.DATA' -Area 'fabric' -Target 'fabric' -Status 'Pass' -Message 'Every measure of the history model returned a value.'
            }
        }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoFabricAppStage -MockWith { $script:calls.Add('fabric app'); New-TestResult 'DEPLOY.FABRIC.APP' 'Not selected' }
        Mock -ModuleName DbHubDemo -CommandName Get-DemoFabricToken -MockWith { [securestring]::new() }
        Mock -ModuleName DbHubDemo -CommandName Start-Sleep -MockWith { }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoFabricRequest -MockWith { $script:calls.Add('job read'); [pscustomobject]@{ StatusCode = 200; Headers = @{}; Body = [pscustomobject]@{ status = 'Completed' } } }
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'Fabric' -Context $Context -Step @('Fabric') }
        $outcome.Status | Should -Be 'Pass'
        @($script:calls | Where-Object { $_ -in 'fabric stage', 'powerbi', 'job read', 'fabric app' }) | Should -Be @('fabric stage', 'powerbi', 'job read', 'powerbi', 'fabric app')
        @($outcome.Results | Where-Object { [string]$_.status -eq 'Fail' }).Count | Should -Be 0
        @($outcome.Results | Where-Object { $_.checkId -eq 'FABRIC.SEMANTICMODEL.REFRESH' } | ForEach-Object { [string]$_.status }) | Should -Be @('Warning', 'Pass')
        # The first model step's "Not selected" data check goes once the follow-up's step checked the data (the review of #68).
        @($outcome.Results | Where-Object { $_.checkId -eq 'FABRIC.SEMANTICMODEL.DATA' } | ForEach-Object { [string]$_.status }) | Should -Be @('Pass')
        ($outcome.Results | Where-Object { $_.checkId -eq 'FABRIC.NOTEBOOKRUN.NB_DATABASEHUB_LIVEACTIVITY' }).status | Should -Be 'Pass'
        Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoFabricStage -Times 1 -Exactly -ParameterFilter { $HistoryRunWaitMinutes -eq 45 }
        # The parallel track, too, brings a notebook that nobody edited up to date (follow-ups decision 2a, 2026-11-23).
        Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoFabricStage -Times 1 -Exactly -ParameterFilter { [bool]$PesterBoundParameters['KeepEditedNotebooks'] -and -not $PesterBoundParameters.ContainsKey('NewNotebooksOnly') }
        # The follow-up's model step deploys the form the kept-value step allowed, as the first one did (F35): the release's
        # form there would undo the kept one, unseen by deploy.ps1's end.
        Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoPowerBIStage -Times 2 -Exactly -ParameterFilter { $SnapshotValueForm -eq 'Kept' }
    }

    It 'records what the Fabric step published with the step once the notebooks, the model, and the Insights app are this version''s, and not while the app isn''t (2026-11-16)' {
        $script:recorded = [System.Collections.Generic.List[object]]::new()
        Mock -ModuleName DbHubDemo -CommandName Set-DemoDeploymentStateLocked -MockWith { if ($null -ne $Value) { $script:recorded.Add($Value) } }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoFabricStage -MockWith { New-TestResult 'FABRIC.IMPORT.NB_DATABASEHUB_LIVEACTIVITY' }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoPowerBIStage -MockWith { New-TestResult 'FABRIC.IMPORT.SM_DATABASEHUB_HISTORY' }
        $script:appDeploy = 'Pass'
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoFabricAppStage -MockWith { New-DemoResult -CheckId 'FABRIC.APP.DEPLOY' -Area 'fabric' -Target 'fabric' -Status $script:appDeploy -Message ('FABRIC.APP.DEPLOY {0}' -f $script:appDeploy) }
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'Fabric' -Context $Context -Step @('Fabric') }
        $outcome.Status | Should -Be 'Pass'
        $record = @($script:recorded | Where-Object { $_.Contains('TrackFabric') })
        $record.Count | Should -Be 1
        $record[0]['TrackFabric'] | Should -Be 'Fabric'
        $record[0]['FabricSha256'] | Should -Be ('f' * 64) -Because 'a later resume compares it with what its own copy publishes'

        # The app wasn't deployed: the step is still finished, as before, but the content isn't recorded, so a resume
        # publishes everything again until the app is this version's too.
        $script:recorded.Clear()
        $script:appDeploy = 'Fail'
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'Fabric' -Context $Context -Step @('Fabric') }
        $outcome.Status | Should -Be 'Pass' -Because 'the app never stops the track'
        $record = @($script:recorded | Where-Object { $_.Contains('TrackFabric') })
        $record.Count | Should -Be 1
        $record[0].Contains('FabricSha256') | Should -BeFalse
    }

    It 'clears the Fabric step''s record of its content while the history model went out in the release''s form although this checkout has the kept one, so the next deploy.ps1 runs it again (F35, design A; the re-check of 32e39e6a)' {
        $script:recorded = [System.Collections.Generic.List[object]]::new()
        Mock -ModuleName DbHubDemo -CommandName Set-DemoDeploymentStateLocked -MockWith { if ($null -ne $Value) { $script:recorded.Add($Value) } }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoFabricStage -MockWith { New-TestResult 'FABRIC.IMPORT.NB_DATABASEHUB_LIVEACTIVITY' }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoPowerBIStage -MockWith { New-TestResult 'FABRIC.IMPORT.SM_DATABASEHUB_HISTORY' }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoFabricAppStage -MockWith { New-DemoResult -CheckId 'FABRIC.APP.DEPLOY' -Area 'fabric' -Target 'fabric' -Status 'Pass' -Message 'FABRIC.APP.DEPLOY Pass' }
        # Cleared, not left out: tags merge, so an earlier run's record of the same content would keep a resume from running
        # the step again.
        foreach ($case in @(
                @{ Name = 'no history yet, the kept form in this checkout'; Form = ''; Deployable = $true; Expected = '' }
                @{ Name = 'the kept form deployed'; Form = 'Kept'; Deployable = $true; Expected = ('f' * 64) }
                @{ Name = 'no kept form in this checkout'; Form = ''; Deployable = $false; Expected = ('f' * 64) }
            )) {
            $script:recorded.Clear()
            $script:keptForm = $case.Form
            $script:keptStatus = $(if ($case.Form) { 'Pass' } else { 'Not selected' })
            $script:keptDeployable = $case.Deployable
            $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'Fabric' -Context $Context -Step @('Fabric') }
            $outcome.Status | Should -Be 'Pass' -Because $case.Name
            $record = @($script:recorded | Where-Object { $_.Contains('TrackFabric') })
            $record.Count | Should -Be 1 -Because 'the step is finished either way'
            $record[0].Contains('FabricSha256') | Should -BeTrue -Because $case.Name
            $record[0]['FabricSha256'] | Should -BeExactly $case.Expected -Because $case.Name
        }
    }

    It 'records with the Fabric step which control notebook the Insights app''s Manage was deployed with, none included, so a resume can deploy it once more (2026-11-19)' {
        $script:recorded = [System.Collections.Generic.List[object]]::new()
        Mock -ModuleName DbHubDemo -CommandName Set-DemoDeploymentStateLocked -MockWith { if ($null -ne $Value) { $script:recorded.Add($Value) } }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoFabricStage -MockWith { New-TestResult 'FABRIC.IMPORT.NB_DATABASEHUB_LIVEACTIVITY' }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoPowerBIStage -MockWith { New-TestResult 'FABRIC.IMPORT.SM_DATABASEHUB_HISTORY' }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoFabricAppStage -MockWith {
            New-DemoResult -CheckId 'FABRIC.APP.DEPLOY' -Area 'fabric' -Target 'fabric' -Status 'Pass' -Message 'rayfin up deployed the app.'
            New-DemoResult -CheckId 'FABRIC.APP.ACTIONS' -Area 'fabric' -Target 'fabric' -Status $(if ($script:appNotebook) { 'Pass' } else { 'Warning' }) -Message 'Manage' -Evidence ([ordered]@{ controlNotebookId = $script:appNotebook })
        }
        foreach ($case in '', 'ABABABAB-ABAB-ABAB-ABAB-ABABABABABAB') {
            $script:recorded.Clear()
            $script:appNotebook = $case
            $null = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'Fabric' -Context $Context -Step @('Fabric') }
            $record = @($script:recorded | Where-Object { $_.Contains('TrackFabric') })
            $record.Count | Should -Be 1
            $record[0].Contains('AppControlNotebookId') | Should -BeTrue -Because ('the notebook: "{0}"' -f $case)
            $record[0]['AppControlNotebookId'] | Should -Be $case.ToLowerInvariant()
        }
    }

    It 'doesn''t record the Fabric step as finished when it needs a person, such as a paused capacity, so the next run runs it again (live, 2026-11-13)' {
        # Live (rg-dbhubup-demo, main's behavior): the first run met a paused capacity, so the workspace couldn't be created;
        # its records were Manual action required, not Fail, so DbHubTrackFabric said Fabric and no later run created it.
        $script:recorded = [System.Collections.Generic.List[object]]::new()
        Mock -ModuleName DbHubDemo -CommandName Set-DemoDeploymentStateLocked -MockWith { if ($null -ne $Value) { $script:recorded.Add($Value) } }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoFabricStage -MockWith {
            New-DemoResult -CheckId 'FABRIC.RESOLVE.WORKSPACE' -Area 'fabric' -Target 'fabric' -Status 'Manual action required' -Message 'The Fabric workspace "DBHub Test" doesn''t exist, and it can''t be created: The capacity "fabrictest" (F4) is Inactive, so nothing can be created on it.' -Evidence ([ordered]@{ capacityState = 'Inactive' })
        }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoPowerBIStage -MockWith { New-TestResult 'FABRIC.SEMANTICMODEL' 'Not selected' }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoFabricAppStage -MockWith { New-TestResult 'DEPLOY.FABRIC.APP' 'Not selected' }
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'Fabric' -Context $Context -Step @('Fabric') }
        $outcome.Status | Should -Be 'Open' -Because 'DEPLOY.TRACK.FABRIC is then a Warning, and the run isn''t DONE'
        @($outcome.Steps).Count | Should -Be 0
        @($script:recorded | Where-Object { $_.Contains('TrackFabric') }).Count | Should -Be 0 -Because 'a resume would skip the step otherwise'

        # Once it works, it's recorded as before.
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoFabricStage -MockWith { New-TestResult 'FABRIC.RESOLVE.WORKSPACE' }
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'Fabric' -Context $Context -Step @('Fabric') }
        $outcome.Status | Should -Be 'Pass'
        @($script:recorded | Where-Object { $_.Contains('TrackFabric') }).Count | Should -Be 1
    }

    It 'says on the console, as soon as a step fails, what failed and why, and that a rerun resumes it, once (Phase 28 live finding, 2026-10-30)' {
        # Live: the history report step failed on a TLS error at about 19:24 UTC, and the console said nothing until the banner.
        $script:warned = [System.Collections.Generic.List[string]]::new()
        Mock -ModuleName DbHubDemo -CommandName Write-DemoLog -MockWith { if ($PesterBoundParameters['Level'] -eq 'Warning') { $script:warned.Add([string]$PesterBoundParameters['Message']) } }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoFabricStage -MockWith { New-TestResult 'FABRIC.IMPORT.NB_DATABASEHUB_DEPLOYMENT' }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoPowerBIStage -MockWith {
            New-DemoResult -CheckId 'DEPLOY.POWERBI' -Area 'fabric' -Target 'fabric' -Status 'Fail' -Message 'configure-powerbi.ps1 stopped: A network error reached api.powerbi.com on each of 4 attempts: The SSL connection could not be established.' -Evidence ([ordered]@{ networkError = $true }) -Remediation 'Run ./scripts/deploy.ps1 again: it resumes where it stopped. A network error stopped it (requests that are safe to repeat were retried).'
        }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoFabricAppStage -MockWith { New-TestResult 'DEPLOY.FABRIC.APP' 'Not selected' }
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'Fabric' -Context $Context -Step @('Fabric') }
        $outcome.Status | Should -Be 'Fail'
        @($script:warned) | Should -Be @('The history report step failed: configure-powerbi.ps1 stopped: A network error reached api.powerbi.com on each of 4 attempts: The SSL connection could not be established. The other tracks continue; the run ends NOT DONE, and ./scripts/deploy.ps1 resumes it.')

        # Any other step: its own label, once.
        $script:warned.Clear()
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoSqlVmMonitoringWait -MockWith { New-DemoResult -CheckId 'T1.SQLVM.MONITORING' -Area 't1' -Target 'T1' -Status 'Fail' -Message 'Monitoring runs on sqlvm01, but uploads fail: HTTP 403 Forbidden.' }
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T1' -Context $Context -Step @('Monitoring', 'Telemetry') }
        $outcome.Status | Should -Be 'Fail'
        @($script:warned) | Should -Be @('The monitoring step failed: Monitoring runs on sqlvm01, but uploads fail: HTTP 403 Forbidden. The other tracks continue; the run ends NOT DONE, and ./scripts/deploy.ps1 resumes it.')

        # A step that throws: the track's own result, with the innermost cause and, for a network error, a rerun as the fix.
        $script:warned.Clear()
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoSqlVmMonitoringWait -MockWith {
            $failure = [System.Net.Http.HttpRequestException]::new('A network error reached management.azure.com on each of 4 attempts: The SSL connection could not be established.')
            $failure.Data['DbHubDemo.NetworkError'] = $true
            throw $failure
        }
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T1' -Context $Context -Step @('Monitoring') }
        $track = $outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.TRACK.T1' }
        $track.message | Should -Be 'Track T1 stopped at Monitoring: A network error reached management.azure.com on each of 4 attempts: The SSL connection could not be established.'
        $track.evidence.networkError | Should -BeTrue
        $track.remediation | Should -Be 'Run ./scripts/deploy.ps1 again: the track continues at Monitoring. A network error stopped it (requests that are safe to repeat were retried).'
        @($script:warned).Count | Should -Be 1
        $script:warned[0] | Should -Match '^The monitoring step failed: Track T1 stopped at Monitoring: A network error reached'
    }

    It 'repairs a Failed SQL IaaS Agent extension in the Monitoring step a resumed run starts at, and records the step with the repair on its row (2026-11-16 live finding)' {
        # Live (rg-dbhubnu-demo, from 0f37192): T1's Monitoring step failed on "The SqlIaasExtension on sqlvm01 is Failed, not
        # Succeeded", the run ended NOT DONE with only the portal's Repair as the fix, and the next deploy.ps1 resumed T1 at
        # Monitoring with the extension still Failed. An environment deployed before this fix is in the same state.
        $script:monitoringReads = 0
        Mock -ModuleName DbHubDemo -CommandName Enable-DemoSqlVmMonitoring -MockWith {
            $script:monitoringReads++
            if ($script:monitoringReads -eq 1) {
                New-DemoResult -CheckId 'T1.SQLVM.MONITORING' -Area 't1' -Target 'T1' -Status 'Fail' -Message 'The SqlIaasExtension on sqlvm01 is Failed, not Succeeded.' -Remediation 'Wait for the extension, or repair it in the portal (SQL virtual machines), then run configure-monitoring.ps1 again.' -Evidence ([ordered]@{ provisioningState = 'Failed' })
            }
            else {
                New-DemoResult -CheckId 'T1.SQLVM.MONITORING' -Area 't1' -Target 'T1' -Status 'Pass' -Message 'sqlvm01 reports DatabaseMonitorArcPlugin Running with MetricsUploadStatus OK.' -Evidence ([ordered]@{ provisioningState = 'Succeeded'; featureFlagEnabled = $true; pluginState = 'Running'; pending = $false; actions = @('Merged DatabaseWatcheronAzureVM into the SqlIaasExtension public settings, keeping 4 other setting(s) and 0 other feature flag(s).') })
            }
        }
        $script:repairs = [System.Collections.Generic.List[string]]::new()
        Mock -ModuleName DbHubDemo -CommandName Repair-DemoSqlIaasExtension -MockWith {
            $script:repairs.Add([string]$CheckPrefix)
            New-DemoResult -CheckId ('{0}.T1.SQLIAAS.REPAIR' -f $CheckPrefix) -Area 't1' -Target 'T1' -Status 'Warning' -Message 'T1''s SQL IaaS Agent extension had failed (Server is in single user mode), so this run repaired it with Azure''s Redeploy (the portal''s Repair) in 6 minutes and re-applied what a repair drops: LOCAL connectivity on port 1433 and automatic upgrade, both verified (license PAYG kept).' -Remediation 'Nothing to do: the extension is Succeeded again.' -Evidence ([ordered]@{ repaired = $true; extensionStates = @('Failed', 'Deleting', 'Creating', 'Succeeded') })
        }
        $script:recorded = [System.Collections.Generic.List[object]]::new()
        Mock -ModuleName DbHubDemo -CommandName Set-DemoDeploymentStateLocked -MockWith { if ($null -ne $Value) { $script:recorded.Add($Value) } }
        $script:progressSteps = [System.Collections.Generic.List[object]]::new()
        Mock -ModuleName DbHubDemo -CommandName Set-DemoProgressStep -MockWith { $script:progressSteps.Add([pscustomobject]@{ Id = @($PesterBoundParameters['Id']) -join ','; State = [string]$PesterBoundParameters['State']; Status = [string]$PesterBoundParameters['Status']; Message = [string]$PesterBoundParameters['Message'] }) }
        $script:context['ProgressPath'] = Join-Path -Path $TestDrive -ChildPath 'progress-repair.json'
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T1' -Context $Context -Step @('Monitoring') }
        $outcome.Status | Should -Be 'Pass' -Because 'the repair brings the step through with no manual step'
        @($outcome.Steps) | Should -Be @('Monitoring')
        @($script:recorded | Where-Object { $_.Contains('TrackT1') }).Count | Should -Be 1 -Because 'a later resume goes on from there'
        @($script:repairs) | Should -Be @('DEPLOY')
        @($outcome.Results | Where-Object { [string]$_.checkId -in 'DEPLOY.T1.SQLIAAS.REPAIR', 'T1.SQLVM.MONITORING' } | ForEach-Object { '{0} {1}' -f $_.checkId, $_.status }) | Should -Be @('DEPLOY.T1.SQLIAAS.REPAIR Warning', 'T1.SQLVM.MONITORING Pass')
        $row = @($script:progressSteps | Where-Object { $_.Id -eq 'T1.Monitoring' -and $_.State -eq 'Done' })[-1]
        $row.Status | Should -Be 'Warning'
        $row.Message | Should -Match '^T1''s SQL IaaS Agent extension had failed \(Server is in single user mode\), so this run repaired it'
        $row.Message | Should -Match 'The monitoring flag DatabaseWatcheronAzureVM, which the repair dropped, was merged again\.$'
        $note = InModuleScope DbHubDemo -Parameters @{ Results = $outcome.Results } { Get-DemoSqlIaasRepairNote -Result $Results }
        $note | Should -Match '^T1''s SQL IaaS Agent extension had failed .* Nothing to do \(DEPLOY\.T1\.SQLIAAS\.REPAIR\)\.$'

        # A repair that fails stops the step, with the repair's own reason first.
        $script:monitoringReads = 0
        Mock -ModuleName DbHubDemo -CommandName Repair-DemoSqlIaasExtension -MockWith {
            New-DemoResult -CheckId 'DEPLOY.T1.SQLIAAS.REPAIR' -Area 't1' -Target 'T1' -Status 'Fail' -Message 'The SqlIaasExtension on sqlvm01 is Failed (Server is in single user mode), and Azure refused its repair: Forbidden.' -Remediation 'Repair it in the Azure portal (SQL virtual machines > sqlvm01 > SQL IaaS Agent Extension Settings > Repair), then run ./scripts/deploy.ps1 again.' -Evidence ([ordered]@{ repaired = $false; extensionStates = @('Failed') })
        }
        $script:progressSteps.Clear()
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T1' -Context $Context -Step @('Monitoring') }
        $outcome.Status | Should -Be 'Fail'
        $row = @($script:progressSteps | Where-Object { $_.Id -eq 'T1.Monitoring' -and $_.State -eq 'Failed' })[-1]
        $row.Message | Should -Match '^The SqlIaasExtension on sqlvm01 is Failed \(Server is in single user mode\), and Azure refused its repair'
    }

    It 'gives the Insights app the workspace the Fabric step resolved, and shows its actual reason as Failed, while the track passes (Phase 28 live finding; 2026-11-05)' {
        # Live: the app's own lookup by name of the workspace just created failed, and the page showed Skipped with a
        # status of Fail and a generic message about tenant settings that were on. Since 2026-11-05 the app is part of
        # every deployment: when it isn't created, its row is Failed with the actual reason, never Skipped or Optional.
        $workspaceId = '44444444-4444-4444-4444-444444444444'
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoFabricStage -MockWith {
            New-DemoResult -CheckId 'FABRIC.RESOLVE.WORKSPACE' -Area 'fabric' -Target 'fabric' -Status 'Pass' -Message 'Created the Fabric workspace.' -Evidence ([ordered]@{ workspaceId = '44444444-4444-4444-4444-444444444444'; source = 'created' })
        }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoPowerBIStage -MockWith { New-TestResult 'FABRIC.REPORT' }
        $script:appWorkspace = ''
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoFabricAppStage -MockWith {
            $script:appWorkspace = [string]$PesterBoundParameters['WorkspaceId']
            New-DemoResult -CheckId 'FABRIC.APP.SIGNIN' -Area 'fabric' -Target 'tenant' -Status 'Manual action required' -Message 'The Rayfin CLI isn''t signed in, so the app can''t be deployed unattended.' -Remediation 'Run ./scripts/configure-fabric-app.ps1 -SignIn.'
            New-DemoResult -CheckId 'FABRIC.APP.DEPLOY' -Area 'fabric' -Target 'fabric' -Status 'Not selected' -Message 'Not deployed: FABRIC.APP.SIGNIN needs attention first.'
        }
        $progress = Join-Path -Path $TestDrive -ChildPath ('progress-' + [guid]::NewGuid().ToString('N') + '.json')
        InModuleScope DbHubDemo -Parameters @{ Path = $progress } { Initialize-DemoProgress -Path $Path -Model (New-DemoProgressModel -Catalog (Get-DemoProgressCatalog)) -Confirm:$false }
        $script:context['ProgressPath'] = $progress
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'Fabric' -Context $Context -Step @('Fabric') }
        $outcome.Status | Should -Be 'Pass' -Because 'the app never stops the track'
        $script:appWorkspace | Should -Be $workspaceId
        $model = Get-Content -LiteralPath $progress -Raw | ConvertFrom-Json -AsHashtable -Depth 20
        $app = @(foreach ($track in @($model['tracks'])) { foreach ($item in @($track['steps'])) { if ([string]$item['id'] -eq 'Fabric.App') { $item } } })[0]
        $app['state'] | Should -Be 'Failed'
        $app['status'] | Should -Be 'Manual action required'
        $app['message'] | Should -Match ([regex]::Escape('It wasn''t created: FABRIC.APP.SIGNIN: The Rayfin CLI isn''t signed in'))
        $app['message'] | Should -Match ([regex]::Escape('./scripts/configure-fabric-app.ps1 -SignIn'))
        $app['message'] | Should -Not -Match 'tenant settings' -Because 'nothing says the tenant settings are the cause'
        $app['message'] | Should -Not -Match '(?i)optional'
    }

    It 'keeps the Fabric track''s outcome and the other steps'' rows whatever the Insights app''s step does: <Name> (2026-11-05)' -ForEach @(
        @{ Name = 'an exception'; Expected = 'The Insights app step stopped: The stage folder is locked by another process'; Network = $false }
        @{ Name = 'a network error'; Expected = 'A network error reached api\.fabric\.microsoft\.com'; Network = $true }
        @{ Name = 'a timeout'; Expected = 'node did not finish within 1200 seconds'; Network = $false }
        @{ Name = 'a sign-in that didn''t happen'; Expected = 'FABRIC\.APP\.SIGNIN: The Rayfin CLI isn''t signed in'; Network = $false }
        @{ Name = 'an error in the workspace''s lookup around it'; Expected = 'The workspace ID couldn''t be read'; Network = $false }
    ) {
        $script:warned = [System.Collections.Generic.List[string]]::new()
        Mock -ModuleName DbHubDemo -CommandName Write-DemoLog -MockWith { if ($PesterBoundParameters['Level'] -eq 'Warning') { $script:warned.Add([string]$PesterBoundParameters['Message']) } }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoFabricStage -MockWith { New-TestResult 'FABRIC.IMPORT.NB_DATABASEHUB_DEPLOYMENT' }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoPowerBIStage -MockWith { New-TestResult 'FABRIC.REPORT' }
        $script:appCase = $Name
        Mock -ModuleName DbHubDemo -CommandName Get-DemoResolvedWorkspaceId -MockWith {
            if ($script:appCase -eq 'an error in the workspace''s lookup around it') {
                throw [System.FormatException]::new('The workspace ID couldn''t be read.')
            }
            ''
        }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoFabricAppStage -MockWith {
            switch ($script:appCase) {
                'an exception' { throw [System.InvalidOperationException]::new('The stage folder is locked by another process.') }
                'a network error' {
                    $failure = [System.Net.Http.HttpRequestException]::new('A network error reached api.fabric.microsoft.com on each of 4 attempts: The SSL connection could not be established.')
                    throw $failure
                }
                'a timeout' {
                    & (Get-Module -Name DbHubDemo) { ConvertTo-DemoInsightsAppRecord -Record (New-DemoResult -CheckId 'FABRIC.APP.DEPLOY' -Area 'fabric' -Target 'fabric' -Status 'Fail' -Message 'rayfin up didn''t deploy APP_DatabaseHub_Insights (exit code -1, 1200 s): node did not finish within 1200 seconds and was stopped.') }
                }
                default {
                    & (Get-Module -Name DbHubDemo) {
                        ConvertTo-DemoInsightsAppRecord -Record (New-DemoResult -CheckId 'FABRIC.APP.SIGNIN' -Area 'fabric' -Target 'tenant' -Status 'Manual action required' -Message 'The Rayfin CLI isn''t signed in, so the app can''t be deployed unattended.')
                        ConvertTo-DemoInsightsAppRecord -Record (New-DemoResult -CheckId 'FABRIC.APP.DEPLOY' -Area 'fabric' -Target 'fabric' -Status 'Not selected' -Message 'Not deployed: FABRIC.APP.SIGNIN needs attention first.')
                    }
                }
            }
        }
        $progress = Join-Path -Path $TestDrive -ChildPath ('progress-' + [guid]::NewGuid().ToString('N') + '.json')
        InModuleScope DbHubDemo -Parameters @{ Path = $progress } { Initialize-DemoProgress -Path $Path -Model (New-DemoProgressModel -Catalog (Get-DemoProgressCatalog)) -Confirm:$false }
        $script:context['ProgressPath'] = $progress
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'Fabric' -Context $Context -Step @('Fabric') }
        $outcome.Status | Should -Be 'Pass' -Because ('{0} in the app''s step never stops the track' -f $Name)
        $outcome.Steps | Should -Be @('Fabric')
        $outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.TRACK.FABRIC' } | Should -BeNullOrEmpty
        @($outcome.Results | Where-Object { $_.status -eq 'Fail' }).Count | Should -Be 0
        $app = @($outcome.Results | Where-Object { InModuleScope DbHubDemo -Parameters @{ R = $_ } { Test-DemoInsightsAppRecord -Result $R } })
        $app.Count | Should -BeGreaterThan 0
        @($app | Where-Object { [string]$_.evidence.nonBlocking -ne 'insightsApp' -and $_.checkId -notlike 'FABRIC.APP.*' }).Count | Should -Be 0
        if ($Network) {
            @($app | Where-Object { [bool]$_.evidence.networkError }).Count | Should -Be 1
            @($app | ForEach-Object { [string]$_.remediation }) -join ' ' | Should -Not -Match 'deploy\.ps1'
        }
        $model = Get-Content -LiteralPath $progress -Raw | ConvertFrom-Json -AsHashtable -Depth 20
        $rows = @{}
        foreach ($track in @($model['tracks'])) { foreach ($item in @($track['steps'])) { $rows[[string]$item['id']] = $item } }
        $rows['Fabric.App']['state'] | Should -Be 'Failed'
        $rows['Fabric.App']['message'] | Should -Match $Expected
        $rows['Fabric.Items']['state'] | Should -Be 'Done'
        $rows['Fabric.Report']['state'] | Should -Be 'Done'
        # The console says so at once, and that the run goes on; no line says the Fabric step failed.
        @($script:warned | Where-Object { $_ -like 'The Insights app step failed; it doesn''t block DONE, and the deployment goes on.*' }).Count | Should -Be 1
        @($script:warned | Where-Object { $_ -like 'The Fabric step failed*' }).Count | Should -Be 0
    }

    It 'still fails the Fabric track when the history report fails, whatever the Insights app''s step does' {
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoFabricStage -MockWith { New-TestResult 'FABRIC.IMPORT.NB_DATABASEHUB_DEPLOYMENT' }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoPowerBIStage -MockWith { New-TestResult 'FABRIC.SEMANTICMODEL.REFRESH' 'Fail' }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoFabricAppStage -MockWith { New-DemoResult -CheckId 'FABRIC.APP.DEPLOY' -Area 'fabric' -Target 'fabric' -Status 'Pass' -Message 'Deployed.' }
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'Fabric' -Context $Context -Step @('Fabric') }
        $outcome.Status | Should -Be 'Fail'
    }
    It 'reconnects a golden snapshot''s source host on an existing image-built archost01' {
        $script:context['T2Source'] = 'existing-build'
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoGoldenSourceRelease -MockWith { $script:calls.Add('source release'); New-TestResult 'T2.GOLDEN.SOURCE' }
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('Restore') }
        $outcome.Status | Should -Be 'Pass'
        ($outcome.Results | Where-Object { $_.checkId -eq 'T2.GOLDEN.SOURCE' }).status | Should -Be 'Pass'
        $outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.T2.RESTORE' } | Should -BeNullOrEmpty
        $script:calls | Should -Contain 'source release'
    }

    It 'runs T1 from its artifacts to telemetry, with T3 set up from T1' {
        $script:state.BundleSentTo = @('archost01')
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T1' -Context $Context -Step @('Artifacts', 'Bootstraps', 'T3', 'Activity', 'Monitoring', 'Telemetry') }
        $outcome.Status | Should -Be 'Pass'
        $order = @($script:calls | Where-Object { $_ -notmatch '^state' })
        # One wave for both artifacts; T1's monitoring is merged before the loader, once sqlvm01's extensions have settled, so
        # the extension's update ends before the bootstrap's lockout recovery puts SQL Server in single-user mode (R852,
        # live 2026-11-16: merged right after the loader, it failed there). Then the health wait.
        $order[0..4] | Should -Be @('chunks sqlvm01 bootstrap bundle+workload runner 8', 'settle sqlvm01', 'monitoring', 'loader sqlvm01', 'health sqlvm01')
        @($order | Where-Object { $_ -eq 'settle sqlvm01' }).Count | Should -Be 1 -Because 'the loader''s own settle is the same, once per step'
        $script:calls | Should -Contain 'telemetry T1,T3'
        $outcome.ReadyUtc['T1'] | Should -Not -BeNullOrEmpty
        $outcome.ReadyUtc['T3'] | Should -Not -BeNullOrEmpty
    }

    It 'restarts T1''s monitoring agent when its plugin is still NotRunning after the Monitoring step''s short grace, and reports T1.SQLVM.MONITORING as it is then, on a later deploy too (live, 2026-10-27 and 2026-10-30)' {
        # Live, b18a028's rerun: the T1 track ran again on a later deploy, the step waited 25 minutes before the restart, and
        # the console then still printed the wait's "Run configure-monitoring.ps1 -WaitMinutes 15".
        Mock -ModuleName DbHubDemo -CommandName Enable-DemoSqlVmMonitoring -MockWith {
            $script:calls.Add(('monitoring wait {0} grace {1}' -f $PesterBoundParameters['WaitMinutes'], $PesterBoundParameters['NotRunningGraceMinutes']))
            [pscustomobject]@{ checkId = 'T1.SQLVM.MONITORING'; status = 'Warning'; message = 'NotRunning'; remediation = 'Run configure-monitoring.ps1 -WaitMinutes 15, or check again later.'; docUrl = ''; evidence = [ordered]@{ provisioningState = 'Succeeded'; featureFlagEnabled = $true; pluginState = 'NotRunning'; powerState = 'PowerState/running'; pending = $true } }
        }
        Mock -ModuleName DbHubDemo -CommandName Restore-DemoSqlVmMonitoringPlugin -MockWith {
            $script:calls.Add(('restore {0} {1} grace {2}' -f $CheckId, $Occasion, $PesterBoundParameters['NotRunningGraceMinutes']))
            New-DemoResult -CheckId 'DEPLOY.T1.MONITORING' -Area 't1' -Target 'T1' -Status 'Pass' -Message 'Restarted; Running with uploads OK after 17 seconds.' -Evidence ([ordered]@{ restarted = $true })
        }
        Mock -ModuleName DbHubDemo -CommandName Test-DemoSqlVmMonitoring -MockWith { $script:calls.Add('reread'); New-DemoResult -CheckId 'T1.SQLVM.MONITORING' -Area 't1' -Target 'T1' -Status 'Pass' -Message 'sqlvm01 reports DatabaseMonitorArcPlugin Running with MetricsUploadStatus OK.' }
        $script:context['MonitoringWaitMinutes'] = 20
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T1' -Context $Context -Step @('Monitoring') }
        $outcome.Status | Should -Be 'Pass'
        @($script:calls | Where-Object { $_ -notmatch '^state' }) | Should -Be @('monitoring wait 20 grace 3', 'restore DEPLOY.T1.MONITORING the deployment grace 0', 'reread')
        ($outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.T1.MONITORING' }).status | Should -Be 'Pass'
        $monitoring = @($outcome.Results | Where-Object { $_.checkId -eq 'T1.SQLVM.MONITORING' })
        @($monitoring.status) | Should -Be @('Pass') -Because 'the wait''s Warning is replaced by the read after the restart'
        $monitoring[0].evidence.restartCheckId | Should -Be 'DEPLOY.T1.MONITORING'
        @($outcome.Results | Where-Object { $_.status -in 'Warning', 'Fail' -and $_.remediation }) | Should -BeNullOrEmpty -Because 'nothing tells the person to act on a plugin that runs'

        $script:calls.Clear()
        Mock -ModuleName DbHubDemo -CommandName Enable-DemoSqlVmMonitoring -MockWith {
            $script:calls.Add('monitoring')
            [pscustomobject]@{ checkId = 'T1.SQLVM.MONITORING'; status = 'Warning'; message = 'Updating'; evidence = [ordered]@{ provisioningState = 'Updating'; featureFlagEnabled = $true; pluginState = ''; powerState = 'PowerState/running'; pending = $true } }
        }
        $null = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T1' -Context $Context -Step @('Monitoring') }
        @($script:calls | Where-Object { $_ -like 'restore*' }) | Should -BeNullOrEmpty
    }

    It 'stops T1''s track on a Fail read right after the restart, with its own cause and fix, and doesn''t record the step (Phase 28 review)' {
        # Reviewer, 2026-10-30, reproduced: a read right after the restart that came back Fail (uploads that fail with HTTP
        # 403) was replaced by the wait's Warning, superseded and without a remediation, and the track went on to a vaguer
        # NOT DONE on TELEMETRY.T1.
        $script:records = [System.Collections.Generic.List[string]]::new()
        Mock -ModuleName DbHubDemo -CommandName Set-DemoDeploymentStateLocked -MockWith {
            $value = $PesterBoundParameters['Value']
            if ($null -ne $value -and $value.Contains('TrackT1')) {
                $script:records.Add([string]$value['TrackT1'])
            }
        }
        Mock -ModuleName DbHubDemo -CommandName Enable-DemoSqlVmMonitoring -MockWith {
            [pscustomobject]@{ checkId = 'T1.SQLVM.MONITORING'; status = 'Warning'; message = 'NotRunning'; remediation = 'Run configure-monitoring.ps1 -WaitMinutes 15, or check again later.'; docUrl = ''; evidence = [ordered]@{ provisioningState = 'Succeeded'; featureFlagEnabled = $true; pluginState = 'NotRunning'; powerState = 'PowerState/running'; pending = $true } }
        }
        Mock -ModuleName DbHubDemo -CommandName Restore-DemoSqlVmMonitoringPlugin -MockWith {
            New-DemoResult -CheckId 'DEPLOY.T1.MONITORING' -Area 't1' -Target 'T1' -Status 'Pass' -Message 'Restarted; Running with uploads OK after 17 seconds.' -Evidence ([ordered]@{ restarted = $true })
        }
        Mock -ModuleName DbHubDemo -CommandName Test-DemoSqlVmMonitoring -MockWith {
            New-DemoResult -CheckId 'T1.SQLVM.MONITORING' -Area 't1' -Target 'T1' -Status 'Fail' -Message 'Monitoring runs on sqlvm01, but uploads fail: HTTP 403 Forbidden.' -Remediation 'Check the VM''s system-assigned identity and outbound HTTPS to telemetry.<location>.arcdataservices.com:443.' -Evidence ([ordered]@{ pluginState = 'Running'; metricsUploadStatus = 'HTTP 403 Forbidden'; pending = $false })
        }
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T1' -Context $Context -Step @('Monitoring', 'Telemetry') }
        $outcome.Status | Should -Be 'Fail'
        $outcome.Steps | Should -BeNullOrEmpty
        $monitoring = @($outcome.Results | Where-Object { $_.checkId -eq 'T1.SQLVM.MONITORING' })
        @($monitoring.status) | Should -Be @('Fail')
        $monitoring[0].remediation | Should -Match 'system-assigned identity'
        $monitoring[0].evidence.restarted | Should -BeTrue
        $script:calls | Should -Not -Contain 'telemetry T1' -Because 'the track stops at the step whose own cause is known'
        $script:records | Should -Not -Contain 'Monitoring'
    }

    It 'gives T1''s plugin the longer grace when its Bootstraps step merged the monitoring flag in this run (Phase 28 live finding)' {
        $script:state.BundleSentTo = @('sqlvm01')
        Mock -ModuleName DbHubDemo -CommandName Enable-DemoSqlVmMonitoring -MockWith {
            $script:calls.Add(('monitoring wait {0} grace {1}' -f $PesterBoundParameters['WaitMinutes'], $PesterBoundParameters['NotRunningGraceMinutes']))
            $actions = if ([int]$PesterBoundParameters['WaitMinutes'] -eq 0) { @('Merged DatabaseWatcheronAzureVM into the SqlIaasExtension public settings.') } else { @() }
            New-DemoResult -CheckId 'T1.SQLVM.MONITORING' -Area 't1' -Target 'T1' -Status 'Pass' -Message 'Running and OK.' -Evidence ([ordered]@{ actions = $actions })
        }
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T1' -Context $Context -Step @('Bootstraps', 'Monitoring') }
        $outcome.Status | Should -Be 'Pass'
        @($script:calls | Where-Object { $_ -like 'monitoring*' }) | Should -Be @('monitoring wait 0 grace ', 'monitoring wait 20 grace 5')
    }

    It 'adds the AutoLogonSecret step''s note to DEPLOY.T1.READY: Pass for the lone LSA secret, Warning when automatic sign-in was armed (ADR 0009)' {
        $script:state.BundleSentTo = @('sqlvm01')
        $script:t1Health = [pscustomobject]@{ state = 'Ready'; message = 'Every step is in the desired state.'; signInFound = 'LoneSecret'; signInNote = 'Deleted the LSA secret DefaultPassword that Azure''s provisioning leaves; automatic sign-in was off.' }
        Mock -ModuleName DbHubDemo -CommandName Wait-DemoVmHealthState -MockWith { [pscustomobject]@{ Health = $script:t1Health; Polls = 1 } }
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T1' -Context $Context -Step @('Bootstraps') }
        $ready = $outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.T1.READY' }
        $ready.status | Should -Be 'Pass'
        $ready.message | Should -Be 'T1''s bootstrap is Ready: Every step is in the desired state. Deleted the LSA secret DefaultPassword that Azure''s provisioning leaves; automatic sign-in was off.'

        $script:t1Health = [pscustomobject]@{ state = 'Ready'; message = 'Every step is in the desired state.'; signInFound = 'Armed'; signInNote = 'Windows automatic sign-in was armed on sqlvm01, which nothing in the demo does; the cleanup turned it off and deleted its LSA secret and Winlogon values.' }
        $armed = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T1' -Context $Context -Step @('Bootstraps') }
        $warned = $armed.Results | Where-Object { $_.checkId -eq 'DEPLOY.T1.READY' }
        $warned.status | Should -Be 'Warning'
        $warned.message | Should -Match 'was armed on sqlvm01'

        # A bundle from before the step (no signIn in health.json): as before.
        $script:t1Health = [pscustomobject]@{ state = 'Ready'; message = 'Every step is in the desired state.' }
        $plain = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T1' -Context $Context -Step @('Bootstraps') }
        ($plain.Results | Where-Object { $_.checkId -eq 'DEPLOY.T1.READY' }).message | Should -Be 'T1''s bootstrap is Ready: Every step is in the desired state.'
    }

    It 'checks T1''s missing telemetry again, after checking its plugin once, before the Telemetry step fails (Phase 28 live finding, 2026-10-30)' {
        $script:telemetryPolls = 0
        Mock -ModuleName DbHubDemo -CommandName Test-DemoHubTelemetry -MockWith {
            $script:telemetryPolls++
            $script:calls.Add(('telemetry {0}' -f ($Target -join ',')))
            foreach ($t in $Target) {
                if ($t -eq 'T1' -and $script:telemetryPolls -eq 1) {
                    New-DemoResult -CheckId 'TELEMETRY.T1' -Area 'hub' -Target 'T1' -Status 'Fail' -Message 'No performance telemetry from T1 (sqlvm01) in the last 60 minutes.' -Evidence ([ordered]@{ resourceId = '/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-dbhub-demo/providers/Microsoft.Compute/virtualMachines/sqlvm01'; rows = 0 })
                }
                else {
                    New-TestResult ('TELEMETRY.{0}' -f $t)
                }
            }
        }
        Mock -ModuleName DbHubDemo -CommandName Restore-DemoSqlVmMonitoringPlugin -MockWith { $script:calls.Add(('restore {0} {1}' -f $CheckId, $Occasion)); New-TestResult 'DEPLOY.T1.MONITORING' }
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T1' -Context $Context -Step @('Telemetry') }
        $outcome.Status | Should -Be 'Pass'
        $outcome.Steps | Should -Be @('Telemetry')
        @($script:calls | Where-Object { $_ -notmatch '^state' }) | Should -Be @('telemetry T1', 'restore DEPLOY.T1.MONITORING the deployment', 'telemetry T1')
        @($outcome.Results | Where-Object { $_.checkId -eq 'TELEMETRY.T1' }).status | Should -Be @('Pass')
        $outcome.ReadyUtc['T1'] | Should -Not -BeNullOrEmpty
    }

    It 'stops a track at a Fail and doesn''t run its later steps' {
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoBootstrapLoaderRun -MockWith { New-TestResult 'INFRA.BOOTSTRAP.LOADER_SQLVM01' 'Fail' }
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T1' -Context $Context -Step @('Artifacts', 'Bootstraps', 'T3') }
        $outcome.Status | Should -Be 'Fail'
        $outcome.Steps | Should -Be @('Artifacts')
        $script:calls | Should -Not -Contain 'group'
    }

    It 'turns an exception into a Fail for that step' {
        Mock -ModuleName DbHubDemo -CommandName Send-DemoChunkSet -MockWith { throw 'archost01 isn''t running' }
        $script:state.BundleSentTo = @()
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T1' -Context $Context -Step @('Artifacts') }
        $outcome.Status | Should -Be 'Fail'
        ($outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.TRACK.T1' }).message | Should -Match 'isn''t running'
    }

    It 'sets T3 up first, so its telemetry starts while T1 bootstraps, and reports that work once, at the T3 step (ADR 0018)' {
        $script:state.BundleSentTo = @()
        $script:state.RunnerSentTo = @()
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T1' -Context $Context -Step @('T3Setup', 'Artifacts', 'Bootstraps', 'T3', 'Activity', 'Monitoring', 'Telemetry') }
        $outcome.Status | Should -Be 'Pass'
        $outcome.Steps | Should -Be @('T3Setup', 'Artifacts', 'Bootstraps', 'T3', 'Activity', 'Monitoring', 'Telemetry')
        $order = @($script:calls | Where-Object { $_ -notmatch '^state' })
        $order | Should -Be @('group', 't3setup', 'chunks sqlvm01 bootstrap bundle+workload runner 8', 'settle sqlvm01', 'monitoring', 'loader sqlvm01', 'health sqlvm01', 't3workload', 't3checks', 'profile T1', 'profile T3', 'monitoring', 'telemetry T1,T3')
        $order | Should -Not -Contain 'profile T4' -Because 'T4 is off in this configuration'
        @($outcome.Results | Where-Object { $_.checkId -eq 'T3.GROUP' }).Count | Should -Be 1
        @($outcome.Results | Where-Object { $_.checkId -eq 'T3.SQL' }).Count | Should -Be 1
        @($outcome.Results | Where-Object { $_.checkId -eq 'T1.SQLVM.MONITORING' }).Count | Should -Be 1
        $outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.T3.EARLYSETUP' } | Should -BeNullOrEmpty
        $outcome.Timing.Keys | Should -Contain 'T3Setup'
    }

    It 'runs T3''s setup again at the T3 step when the early one didn''t pass, and says so' {
        $script:t3Runs = 0
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoT3SqlFromT1 -MockWith {
            $script:calls.Add('t3setup')
            $script:t3Runs++
            if ($script:t3Runs -eq 1) { [pscustomobject]@{ Status = 'Fail'; Result = (New-TestResult 'T3.SQL' 'Fail') } } else { [pscustomobject]@{ Status = 'Pass'; Result = (New-TestResult 'T3.SQL') } }
        }
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T1' -Context $Context -Step @('T3Setup', 'Artifacts', 'Bootstraps', 'T3') }
        $outcome.Status | Should -Be 'Pass'
        $outcome.Steps | Should -Be @('T3Setup', 'Artifacts', 'Bootstraps', 'T3')
        @($script:calls | Where-Object { $_ -eq 't3setup' }).Count | Should -Be 2
        ($outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.T3.EARLYSETUP' }).status | Should -Be 'Warning'
        @($outcome.Results | Where-Object { $_.checkId -eq 'T3.SQL' } | ForEach-Object { $_.status }) | Should -Be @('Pass')
    }

    It 'keeps T1 going when T3''s early setup throws: the T3 step does that work' {
        $script:groupRuns = 0
        Mock -ModuleName DbHubDemo -CommandName Add-DemoT1ToT3AdminGroup -MockWith {
            $script:calls.Add('group')
            $script:groupRuns++
            if ($script:groupRuns -eq 1) { throw 'Microsoft Graph is unavailable' }
            New-TestResult 'T3.GROUP'
        }
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T1' -Context $Context -Step @('T3Setup', 'Artifacts', 'Bootstraps', 'T3') }
        $outcome.Status | Should -Be 'Pass'
        @($script:calls | Where-Object { $_ -eq 'group' }).Count | Should -Be 2
        @($script:calls | Where-Object { $_ -eq 't3setup' }).Count | Should -Be 1
        ($outcome.Results | Where-Object { $_.checkId -eq 'T3.GROUP' }).status | Should -Be 'Pass'
    }

    It 'sends archost01''s artifacts beside the Release only when this run has the Artifacts step' {
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $script:context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('Restore') }
        $outcome.Status | Should -Be 'Pass'
        $script:releaseAlongside | Should -BeFalse
        @($script:calls | Where-Object { $_ -like 'chunks*' }).Count | Should -Be 0
        ($outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.T2.RESTORE' }).evidence.artifactsAlongside | Should -BeFalse
    }

    Context 'started before the template (ADR 0018)' {
        BeforeEach {
            $script:handoffDir = Join-Path -Path $TestDrive -ChildPath ('handoff-' + [guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $script:handoffDir | Out-Null
            Mock -ModuleName DbHubDemo -CommandName Start-Sleep -MockWith { }
            $script:templateDone = [pscustomobject]@{ Succeeded = $true; LoaderSettings = @{ sqlVm = @{ role = 'SqlVm'; marker = 'from-handoff' }; host = @{ role = 'ArcHost'; marker = 'host-from-handoff' } }; T3UseFreeLimit = $false; Message = '' }
            $script:templateFailed = [pscustomobject]@{ Succeeded = $false; Message = 'the template deployment failed (DEPLOY.TEMPLATE).' }
        }

        It 'waits for the template, then takes the loader settings, T3''s choice, and the artifacts from the handoff' {
            Write-TestHandoff 'artifacts' ([pscustomobject]@{ Bundle = [pscustomobject]@{ Path = 'bundle.zip'; Sha256 = ('e' * 64); SizeBytes = 10 }; Runner = $null; Error = '' })
            Write-TestHandoff 'infrastructure' $script:templateDone
            $context = @{ NetworkMode = 'private'; T3UseFreeLimit = $true; T2Source = 'golden'; HandoffPath = $script:handoffDir }
            $script:state.BundleSentTo = @()
            Mock -ModuleName DbHubDemo -CommandName Invoke-DemoBootstrapLoaderRun -MockWith { $script:loaderMarker = [string]$Settings['marker']; $script:calls.Add('loader ' + $VmName); New-TestResult ('INFRA.BOOTSTRAP.LOADER_{0}' -f $VmName.ToUpperInvariant()) }
            $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T1' -Context $Context -Step @('Artifacts', 'Bootstraps') }
            $outcome.Status | Should -Be 'Pass'
            $script:calls | Should -Contain 'chunks sqlvm01 bootstrap bundle 8'
            ($outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.ARTIFACTS.RUNNER_SQLVM01' }).status | Should -Be 'Not selected'
            $script:loaderMarker | Should -Be 'from-handoff'
            $context['T3UseFreeLimit'] | Should -BeFalse
            $outcome.FirstStepUtc | Should -Not -BeNullOrEmpty
        }

        It 'fails the Artifacts step with the build''s error' {
            Write-TestHandoff 'artifacts' ([pscustomobject]@{ Bundle = $null; Runner = $null; Error = 'dotnet publish failed' })
            Write-TestHandoff 'infrastructure' $script:templateDone
            $context = @{ NetworkMode = 'private'; T2Source = 'golden'; HandoffPath = $script:handoffDir }
            $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T1' -Context $Context -Step @('Artifacts', 'Bootstraps') }
            $outcome.Status | Should -Be 'Fail'
            ($outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.TRACK.T1' }).message | Should -Match 'dotnet publish failed'
            @($script:calls | Where-Object { $_ -like 'loader*' }).Count | Should -Be 0
        }

        It 'stops before its first step when the template failed' {
            Write-TestHandoff 'infrastructure' $script:templateFailed
            Mock -ModuleName DbHubDemo -CommandName Invoke-DemoFabricStage -MockWith { $script:calls.Add('fabric stage') }
            $context = @{ HandoffPath = $script:handoffDir }
            $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'Fabric' -Context $Context -Step @('Fabric') }
            $outcome.Status | Should -Be 'Stopped'
            @($outcome.Steps).Count | Should -Be 0
            $script:calls | Should -Not -Contain 'fabric stage'
        }

        It 'restores a golden T2 once the template has deployed archost01, and waits for the template only after the Restore' {
            Mock -ModuleName DbHubDemo -CommandName Test-DemoTrackDeploymentDone -MockWith { $script:calls.Add(('deployed? {0}' -f $Name)); $true }
            Mock -ModuleName DbHubDemo -CommandName Invoke-DemoBootstrapLoaderRun -MockWith { $script:loaderMarker = [string]$Settings['marker']; $script:calls.Add('loader ' + $VmName); New-TestResult ('INFRA.BOOTSTRAP.LOADER_{0}' -f $VmName.ToUpperInvariant()) }
            # The template finishes while the Release runs.
            $script:afterRelease = { Write-TestHandoff 'infrastructure' $script:templateDone }
            Mock -ModuleName DbHubDemo -CommandName Invoke-DemoGoldenGuestAction -MockWith {
                $script:calls.Add(('release handoff={0}' -f (Test-Path -LiteralPath (Join-Path -Path $script:handoffDir -ChildPath 'infrastructure.xml'))))
                $alongside = Get-Variable -Name 'WhileRunning' -ValueOnly -ErrorAction SilentlyContinue
                if ($null -ne $alongside) {
                    & $alongside
                }
                & $script:afterRelease
                [pscustomobject]@{ Succeeded = $true; Error = ''; Seconds = 600; Data = $script:releaseData; WhileRunningError = '' }
            }
            $script:state.BundleSentTo = @()
            $script:state.RunnerSentTo = @()
            $context = $script:context.Clone()
            $context.Remove('LoaderSettings')
            $context['HandoffPath'] = $script:handoffDir
            $context['EarlyT2'] = $true
            $context['EarlyStartUtc'] = [DateTime]::UtcNow.AddMinutes(-2).ToString('o')
            $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('Restore', 'Artifacts', 'Bootstraps') }
            $outcome.Status | Should -Be 'Pass'
            $outcome.Early | Should -Be @('Restore')
            $order = @($script:calls | Where-Object { $_ -notmatch '^state' })
            $order | Should -Be @('deployed? archost01', 'agent', 'password', 'release handoff=False', 'chunks archost01 bootstrap bundle+workload runner 8', 'loader archost01')
            $script:loaderMarker | Should -Be 'host-from-handoff'
            ($outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.T2.RESTORE' }).evidence.beforeTemplateFinish | Should -BeTrue
        }

        It 'stops after an early Restore when the template then failed, and records nothing after it' {
            Mock -ModuleName DbHubDemo -CommandName Test-DemoTrackDeploymentDone -MockWith { $true }
            $script:afterRelease = { Write-TestHandoff 'infrastructure' $script:templateFailed }
            Mock -ModuleName DbHubDemo -CommandName Invoke-DemoGoldenGuestAction -MockWith {
                $script:calls.Add('release')
                & $script:afterRelease
                [pscustomobject]@{ Succeeded = $true; Error = ''; Seconds = 600; Data = $script:releaseData; WhileRunningError = '' }
            }
            $context = @{ NetworkMode = 'private'; T2Source = 'golden'; HandoffPath = $script:handoffDir; EarlyT2 = $true; EarlyStartUtc = [DateTime]::UtcNow.AddMinutes(-2).ToString('o') }
            $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T2' -Context $Context -Step @('Restore', 'Artifacts', 'Bootstraps') }
            $outcome.Status | Should -Be 'Stopped'
            $outcome.Steps | Should -Be @('Restore')
            $script:calls | Should -Not -Contain 'loader archost01'
        }

        It 'joins T1''s identity to the T3 group while the template deploys, then uses that membership for T3Setup' {
            Mock -ModuleName DbHubDemo -CommandName Get-DemoT1PrincipalId -MockWith { $script:calls.Add('identity?'); '99999999-9999-9999-9999-999999999999' }
            Mock -ModuleName DbHubDemo -CommandName Add-DemoT1ToT3AdminGroup -MockWith {
                $script:calls.Add(('group handoff={0}' -f (Test-Path -LiteralPath (Join-Path -Path $script:handoffDir -ChildPath 'infrastructure.xml'))))
                Write-TestHandoff 'infrastructure' $script:templateDone
                New-TestResult 'T3.GROUP'
            }
            $context = $script:context.Clone()
            $context['HandoffPath'] = $script:handoffDir
            $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Context = $context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T1' -Context $Context -Step @('T3Setup') }
            $outcome.Status | Should -Be 'Pass'
            $outcome.Early | Should -Be @('T3 group')
            @($script:calls | Where-Object { $_ -notmatch '^state' }) | Should -Be @('identity?', 'group handoff=False', 't3setup')
        }
    }
}

Describe 'T4''s row on the status page says an automatic size change (2026-11-09)' {
    BeforeEach {
        Mock -ModuleName DbHubDemo -CommandName Write-DemoLog -MockWith { }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoAzCli -MockWith { throw 'unexpected Azure CLI call' }
        Mock -ModuleName DbHubDemo -CommandName Get-DemoDeploymentState -MockWith { [pscustomobject]@{ Stage = 'Infrastructure'; TrackT4 = '' } }
        Mock -ModuleName DbHubDemo -CommandName Set-DemoDeploymentStateLocked -MockWith { }
        Mock -ModuleName DbHubDemo -CommandName Test-DemoT4 -MockWith { New-TestResult 'T4.SERVER' }
    }

    It 'shows the notice on T4''s row as a Warning, whole, and never fails the track: <Name>' -ForEach @(
        @{ Name = 'with a size change'; Notice = 'T4 was created as Standard_B2s (Burstable, 2 vCores) instead of Standard_B1ms, the size t4SkuName sets, because Azure refused Standard_B1ms (no zone preference, then zone 1) with SkuNotAvailable. Estimated monthly cost of T4 alone (list prices in westus3, Azure Retail Prices API, read now; estimates): Standard_B1ms 10.00 USD at light use and 30.00 USD in the worst case; Standard_B2s 40.00 USD and 120.00 USD, so 30.00 USD more a month at light use and 90.00 USD more in the worst case, which counts Azure starting a stopped T4 again on its own after 7 days.' }
        @{ Name = 'without one'; Notice = '' }
    ) {
        $progress = Join-Path -Path $TestDrive -ChildPath ('progress-' + [guid]::NewGuid().ToString('N') + '.json')
        InModuleScope DbHubDemo -Parameters @{ Path = $progress } { Initialize-DemoProgress -Path $Path -Model (New-DemoProgressModel -Catalog (Get-DemoProgressCatalog -T4Enabled)) -Confirm:$false }
        $context = @{ NetworkMode = 'private'; T3UseFreeLimit = $true; T2Source = 'golden'; ConfigPath = ''; NoState = $false; ProgressPath = $progress }
        if ($Notice) {
            $context['T4Notice'] = $Notice
        }
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig -WithT4); Context = $context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T4' -Context $Context -Step @('Server') }
        $outcome.Status | Should -Be 'Pass' -Because 'a size change is a Warning, never a block'
        $size = @($outcome.Results | Where-Object { $_.checkId -eq 'T4.SIZE' })
        $model = Get-Content -LiteralPath $progress -Raw | ConvertFrom-Json -AsHashtable -Depth 20
        $row = @(foreach ($track in @($model['tracks'])) { foreach ($item in @($track['steps'])) { if ([string]$item['id'] -eq 'T4.Server') { $item } } })[0]
        if (-not $Notice) {
            $size | Should -BeNullOrEmpty
            $row['status'] | Should -Be 'Pass'
            return
        }
        $size.Count | Should -Be 1
        $size[0].status | Should -Be 'Warning'
        $size[0].message | Should -Be $Notice
        $row['state'] | Should -Be 'Done'
        $row['status'] | Should -Be 'Warning'
        $row['message'] | Should -Be $Notice -Because 'T4''s row keeps the whole notice, with both estimates'
    }

    It 'shows a step''s Run Commands that ran under a fresh name on its row as a Warning, once (2026-11-13 live finding)' {
        Mock -ModuleName DbHubDemo -CommandName Test-DemoT4 -MockWith {
            & (Get-Module -Name DbHubDemo) { $script:DemoRunCommandStuck.Add([pscustomobject]@{ VmName = 'sqlvm01'; Name = 'DbHubDemo-HealthRead'; FreshName = 'DbHubDemo-HealthRead-20261113213000'; AtUtc = [datetime]::UtcNow; WaitedSeconds = 300; Listed = 3; Deleting = 1 }) }
            New-TestResult 'T4.SERVER'
        }
        $progress = Join-Path -Path $TestDrive -ChildPath ('progress-' + [guid]::NewGuid().ToString('N') + '.json')
        InModuleScope DbHubDemo -Parameters @{ Path = $progress } { param($Path) $script:DemoRunCommandStuck.Clear(); Initialize-DemoProgress -Path $Path -Model (New-DemoProgressModel -Catalog (Get-DemoProgressCatalog -T4Enabled)) -Confirm:$false }
        $context = @{ NetworkMode = 'private'; T3UseFreeLimit = $true; T2Source = 'golden'; ConfigPath = ''; NoState = $false; ProgressPath = $progress }
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig -WithT4); Context = $context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T4' -Context $Context -Step @('Server') }
        $outcome.Status | Should -Be 'Pass' -Because 'a fresh name held nothing up'
        @($outcome.Results | Where-Object { $_.checkId -eq 'DEPLOY.RUNCOMMAND.STUCK_SQLVM01' }).Count | Should -Be 1
        $model = Get-Content -LiteralPath $progress -Raw | ConvertFrom-Json -AsHashtable -Depth 20
        $row = @(foreach ($track in @($model['tracks'])) { foreach ($item in @($track['steps'])) { if ([string]$item['id'] -eq 'T4.Server') { $item } } })[0]
        $row['status'] | Should -Be 'Warning'
        $row['message'] | Should -Match 'Azure kept DbHubDemo-HealthRead on sqlvm01 in Deleting'
        @(InModuleScope DbHubDemo { Get-DemoRunCommandStuckResult }).Count | Should -Be 0 -Because 'the step reported it, so nothing reports it again'
    }

    It 'records that the environment has the replica only once it''s created or isn''t supported, so a resume runs a failed one again: <Name> (live, 2026-11-13)' -ForEach @(
        @{ Name = 'created'; Status = 'Pass'; Recorded = 1 }
        @{ Name = 'not supported'; Status = 'Not supported'; Recorded = 1 }
        @{ Name = 'refused'; Status = 'Fail'; Recorded = 0 }
    ) {
        $script:replicaStatus = $Status
        $script:recorded = [System.Collections.Generic.List[object]]::new()
        Mock -ModuleName DbHubDemo -CommandName Set-DemoDeploymentStateLocked -MockWith { $script:recorded.Add($Value) }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoT4ReplicaCreate -MockWith { New-TestResult 'DEPLOY.T4.REPLICA' $script:replicaStatus }
        Mock -ModuleName DbHubDemo -CommandName Test-DemoT4ReplicaServer -MockWith { New-TestResult 'T4.REPLICA' }
        Mock -ModuleName DbHubDemo -CommandName Test-DemoT4ReplicaEstate -MockWith { New-TestResult 'HUB.ESTATE.T4.REPLICA' }
        Mock -ModuleName DbHubDemo -CommandName Test-DemoT4ReplicaMetricFlow -MockWith { New-TestResult 'METRICS.T4.REPLICA' }
        Mock -ModuleName DbHubDemo -CommandName Get-DemoT4State -MockWith { [pscustomobject]@{ State = 'Ready'; Exists = $true } }
        Mock -ModuleName DbHubDemo -CommandName Get-DemoT4ReplicaSupport -MockWith { [pscustomobject]@{ Supported = $false; Reason = 'Burstable'; SkuName = 'Standard_B2s' } }
        $context = @{ NetworkMode = 'private'; T3UseFreeLimit = $true; T2Source = 'golden'; ConfigPath = ''; NoState = $false }
        $outcome = InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig -WithT4); Context = $context } { Invoke-DemoDeploymentTrack -Config $Config -Track 'T4' -Context $Context -Step @('Replica') }
        $outcome.Status | Should -Be 'Pass' -Because 'the replica never fails T4''s track'
        @($script:recorded | Where-Object { $_.Contains('T4Replica') }).Count | Should -Be $Recorded
        @($script:recorded | Where-Object { $_.Contains('TrackT4') }).Count | Should -Be 1 -Because 'the step itself is recorded as before'
    }
}
Describe 'Invoke-DemoParallelDeployment' {
    BeforeEach {
        # T4 is part of every deployment (2026-11-09, user-directed), so the run's own configuration always has it.
        $config = New-TestConfig -WithT4
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoT4PowerAction -MockWith { New-TestResult 'DEPLOY.T4.START' 'Not selected' }
        Mock -ModuleName DbHubDemo -CommandName Get-DemoT4State -MockWith { [pscustomobject]@{ State = 'Ready'; Exists = $true; Names = [pscustomobject]@{ ServerName = 'pgflex01-abc123'; ServerId = '/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-dbhub-demo/providers/Microsoft.DBforPostgreSQL/flexibleServers/pgflex01-abc123' } } }
        Mock -ModuleName DbHubDemo -CommandName Test-DemoT4MetricFlow -MockWith { New-TestResult 'METRICS.T4' }
        # T4's read replica (ADR 0025): DONE's gate reads what a test's own tracks didn't record.
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoT4ReplicaDoneCheck -MockWith { foreach ($id in @($Missing | Where-Object { $_ -in 'HUB.ESTATE.T4.REPLICA', 'METRICS.T4.REPLICA' })) { New-TestResult $id } }
        $script:calls = [System.Collections.Generic.List[string]]::new()
        $script:source = 'golden'
        Mock -ModuleName DbHubDemo -CommandName Write-DemoLog -MockWith { }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoAzCli -MockWith { throw 'unexpected Azure CLI call' }
        Mock -ModuleName DbHubDemo -CommandName Assert-DemoAzContext -MockWith { New-DemoResult -CheckId 'PREFLIGHT.GUARD.CONTEXT' -Area 'preflight' -Target 'subscription' -Status 'Pass' -Message 'ok' }
        Mock -ModuleName DbHubDemo -CommandName Get-DemoDeploymentState -MockWith { New-TestState }
        Mock -ModuleName DbHubDemo -CommandName Set-DemoDeploymentState -MockWith { $script:calls.Add('state ' + (@($Value.Keys) -join ',')) }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoPreflight -MockWith { $script:calls.Add('preflight'); New-TestResult 'PREFLIGHT.P1.SUBSCRIPTION' }
        Mock -ModuleName DbHubDemo -CommandName Resolve-DemoT2Source -MockWith {
            [pscustomobject]@{ Source = $script:source; SnapshotId = $(if ($script:source -eq 'golden') { '/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-dbhub-golden/providers/Microsoft.Compute/snapshots/snap-x' } else { '' }); SnapshotName = 'snap-x'; AttachExisting = $false; Result = (New-TestResult 'PREFLIGHT.T2.SOURCE') }
        }
        Mock -ModuleName DbHubDemo -CommandName Get-DemoT3FreeOfferStatus -MockWith { [pscustomobject]@{ UseFreeLimit = $true } }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoTemplateDeployment -MockWith {
            $snapshotId = Get-Variable -Name 'T2OsDiskSourceId' -ValueOnly -ErrorAction SilentlyContinue
            $script:calls.Add(('template disk={0}' -f $(if ($snapshotId) { 'golden' } else { 'image' })))
            [pscustomobject]@{ Succeeded = $true; Results = @(New-TestResult 'DEPLOY.TEMPLATE'); Outputs = @{ loaderSettings = @{ sqlVm = @{ role = 'SqlVm' }; host = @{ role = 'ArcHost' } } }; Changes = @(); T3UseFreeLimit = $true }
        }
        Mock -ModuleName DbHubDemo -CommandName Get-DemoKeyVaultSetting -MockWith { [pscustomobject]@{ Enabled = $false } }
        # The nightly safety stop's setup (ADR 0024), on every run that isn't -WhatIf.
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoSafetyStopSetup -MockWith { $script:calls.Add('safety stop'); New-TestResult 'SAFETYSTOP.SCHEDULE' }
        # What this checkout builds is what New-TestState records for both VMs: a resume sends nothing again unless a test
        # changes it (2026-11-06).
        Mock -ModuleName DbHubDemo -CommandName New-DemoBootstrapBundle -MockWith { [pscustomobject]@{ Path = 'bundle.zip'; Sha256 = ('a' * 64); SizeBytes = 10 } }
        Mock -ModuleName DbHubDemo -CommandName Publish-DemoWorkloadRunner -MockWith { [pscustomobject]@{ Path = 'runner.zip'; Sha256 = ('b' * 64); SizeBytes = 20 } }
        # What the Fabric track's app step adds to its records; nothing unless a test says so.
        $script:fabricAppRecords = @()
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoDeploymentTrack -MockWith {
            $script:calls.Add(('track {0}: {1}' -f $Track, ($Step -join ',')))
            $ready = switch ($Track) { 'T1' { [ordered]@{ T1 = '2026-10-22T15:00:00Z'; T3 = '2026-10-22T15:01:00Z' } } 'T2' { [ordered]@{ T2 = '2026-10-22T15:10:00Z' } } default { [ordered]@{} } }
            $trackResults = switch ($Track) {
                'T1' { @((New-TestResult 'T3.PROPERTY'), (New-TestResult 'TELEMETRY.T1'), (New-TestResult 'TELEMETRY.T3')) }
                'T2' { @((New-TestResult 'T2.ARC.SQLINSTANCE'), (New-TestResult 'T2.ARC.MONITORING'), (New-TestResult 'TELEMETRY.T2')) }
                'T4' { @((New-TestResult 'T4.SERVER'), (New-TestResult 'HUB.ESTATE.T4.REPLICA'), (New-TestResult 'METRICS.T4.REPLICA'), (New-TestResult 'METRICS.T4')) }
                default { @(New-TestResult 'FABRIC.IMPORT.NB_DATABASEHUB_DEPLOYMENT') + @($script:fabricAppRecords) }
            }
            [pscustomobject]@{ Track = $Track; Status = 'Pass'; Steps = @($Step); Timing = [ordered]@{}; ReadyUtc = $ready; StartedUtc = ''; EndedUtc = ''; Results = $trackResults }
        }
        Mock -ModuleName DbHubDemo -CommandName Test-DemoHubEstate -MockWith { $script:calls.Add('estate ' + ($Target -join ',')); foreach ($t in $Target) { New-TestResult ('HUB.ESTATE.{0}' -f $t) } }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoWorkloadCommand -MockWith { [pscustomobject]@{ Result = (New-TestResult 'WORKLOAD.T1.STATUS') } }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoFabricStage -MockWith {
            $script:calls.Add(('fabric check={0}' -f [bool]$CheckDashboardData))
            $check = Get-Variable -Name 'T3PerformanceMonitoringCheck' -ValueOnly -ErrorAction SilentlyContinue
            $script:calls.Add(('fabric property={0}' -f $(if ($null -ne $check) { [string](& $check @{}).status } else { 'none' })))
            New-TestResult 'HUB.CHECKLIST'
        }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoT3SqlFromT1 -MockWith { $script:calls.Add('t3 status from T1'); [pscustomobject]@{ Status = 'Pass'; Message = 'ok'; Rows = @([pscustomobject]@{ performance_monitoring = 'true' }) } }
        $script:inventoryStatus = 'Pass'
        Mock -ModuleName DbHubDemo -CommandName Test-DemoSqlVmAssociatedService -MockWith { $script:calls.Add(('inventory wait={0} listed={1}' -f $WaitMinutes, $ListedStatus)); New-TestResult 'T1.SQLVM.ASSOCIATEDSERVICES' $script:inventoryStatus }
        # Phase 28's DONE gate checks the required Fabric items by name (brief item 16).
        Mock -ModuleName DbHubDemo -CommandName Test-DemoFabricRequiredItem -MockWith { $script:calls.Add('fabric items'); New-TestResult 'FABRIC.ITEMS.REQUIRED' }
        Mock -ModuleName DbHubDemo -CommandName Test-DemoHubTelemetry -MockWith { $script:calls.Add('gate telemetry ' + ($Target -join ',')); foreach ($t in $Target) { New-TestResult ('TELEMETRY.{0}' -f $t) } }
        Mock -ModuleName DbHubDemo -CommandName Get-DemoArcCheck -MockWith { $script:calls.Add('gate arc ' + ($Check -join ',')); foreach ($c in $Check) { New-TestResult ('T2.ARC.{0}' -f $c.ToUpperInvariant()) } }
        # Phase 28 live finding: what's stopped starts before anything needs it; here both VMs run unless a test says not.
        $script:power = @{ sqlvm01 = 'PowerState/running'; archost01 = 'PowerState/running' }
        Mock -ModuleName DbHubDemo -CommandName Get-DemoVmPowerState -MockWith { $script:power[$VmName] }
        # The activity profiles' Run Command (2026-11-03): the interim baseline on VMs that already run, and the switch.
        Mock -ModuleName DbHubDemo -CommandName Send-DemoProfileRunCommand -MockWith {
            $wait = [int]$PesterBoundParameters['WaitSeconds']
            $script:calls.Add(('switch {0}={1} wait={2}' -f (@($Target) -join ','), $ProfileName, $wait))
            foreach ($item in $Target) { [pscustomobject]@{ Target = $item; VmName = $(if ($item -eq 'T2') { 'archost01' } else { 'sqlvm01' }); Outcome = $(if ($wait -eq 0) { 'Sent' } else { 'Set' }); Detail = ''; Data = $null; Seconds = 9 } }
        }
        # The wait for the interim baseline on a VM this run started (re-review of PR 16, 2026-11-04).
        Mock -ModuleName DbHubDemo -CommandName Wait-DemoProfileRunCommand -MockWith {
            $script:calls.Add(('interim {0}' -f (@($Record | ForEach-Object { $_.Target }) -join ',')))
            foreach ($item in $Record) { [pscustomobject]@{ Target = $item.Target; VmName = $item.VmName; Outcome = 'Set'; Detail = ''; Data = $null; Seconds = 30 } }
        }
        # The Insights app's sign-in (2026-11-05) never starts for real here: already signed in.
        Mock -ModuleName DbHubDemo -CommandName Start-DemoFabricAppSignIn -MockWith {
            $script:calls.Add('app sign-in')
            [pscustomobject]@{ Process = $null; StartedUtc = [DateTime]::UtcNow; DeadlineUtc = [DateTime]::UtcNow.AddMinutes(15); TimeoutMinutes = 15; Done = $true; Reported = $false; Result = (New-TestResult 'DEPLOY.FABRIC.APPSIGNIN') }
        }
        # Nor does the read of its sign-in that starts before the guard (2026-11-06).
        $script:signInCheck = [pscustomobject]@{ TenantId = '66666666-7777-8888-9999-000000000000'; Via = 'npx'; Run = $null; Result = $null }
        Mock -ModuleName DbHubDemo -CommandName Start-DemoFabricAppSignInCheck -MockWith { $script:calls.Add('app sign-in check'); $script:signInCheck }
        Mock -ModuleName DbHubDemo -CommandName Stop-DemoRayfinSignInStatus -MockWith {
            if ($null -ne $Status) {
                $script:calls.Add('app sign-in check stop')
            }
        }
        # The history report's snapshot at the end of the run (2026-11-06) has its own tests (DbHubDemo.HistorySnapshot.Tests.ps1);
        # here it notes when it ran and what it was given, and never reaches Fabric.
        $script:historyStatus = 'Pass'
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoHistorySnapshotStep -MockWith {
            $script:calls.Add(('history done={0} skipFabric={1} whatIf={2}' -f [bool]$PesterBoundParameters['DoneChecked'], [bool]$PesterBoundParameters['SkipFabric'], [bool]$PesterBoundParameters['WhatIfRun']))
            New-DemoResult -CheckId 'DEPLOY.FABRIC.HISTORY' -Area 'fabric' -Target 'fabric' -Status $script:historyStatus -Message ('history {0}' -f $script:historyStatus) -Evidence @{ nonBlocking = 'historySnapshot' }
        }
        # T4's read replica at the run's end (2026-11-16) has its own tests (DbHubDemo.T4Replica.Tests.ps1); here it notes
        # when it ran, and never reaches Azure.
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoT4ReplicaDeployEnd -MockWith {
            $script:calls.Add('replica end')
            New-DemoResult -CheckId 'DEPLOY.T4.REPLICA.END' -Area 'infra' -Target 'T4' -Status 'Pass' -Message 'replica end' -Evidence @{ outcome = 'Deleted' }
        }
        # The snapshot's kept values (F35, 2026-11-23) have their own tests (DbHubDemo.HistoryKeptValue.Tests.ps1); here they
        # note when they ran, and never reach Fabric.
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoKeptValueEndStep -MockWith {
            $script:calls.Add(('kept end whatIf={0}' -f [bool]$PesterBoundParameters['WhatIfRun']))
            New-DemoResult -CheckId 'DEPLOY.FABRIC.KEPTVALUE.END' -Area 'fabric' -Target 'fabric' -Status 'Not selected' -Message 'kept end' -Evidence @{ nonBlocking = 'keptValue' }
        }
        # The T2 host's missing-host check (2026-11-17) has its own tests (DbHubDemo.T2HostRebuild.Tests.ps1): here the host
        # exists unless a test says not.
        $script:hostMissing = $null
        Mock -ModuleName DbHubDemo -CommandName Get-DemoT2HostMissingResult -MockWith { $script:calls.Add('host check'); $script:hostMissing }
        # A resume's check of T3's maximum vCores (2026-11-18) has its own tests (DbHubDemo.OneClick.Tests.ps1): here T3 has
        # the profile's unless a test says not.
        $script:t3Scale = $null
        Mock -ModuleName DbHubDemo -CommandName Get-DemoT3ScaleResult -MockWith { $script:calls.Add('t3 scale check'); $script:t3Scale }
        # A run without preflight's check of the Fabric workspace that another environment records (2026-11-19) has its own
        # tests (DbHubDemo.Preflight.Tests.ps1): here nobody else records it unless a test says so.
        $script:fabricShared = $null
        Mock -ModuleName DbHubDemo -CommandName Get-DemoFabricSharedResult -MockWith { $script:fabricShared }
    }

    It 'restores T2 from the golden snapshot, runs the three tracks, validates, and stops the clock' {
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess })
        $script:calls | Should -Contain 'template disk=golden'
        $script:calls | Should -Contain 'track T1: T3Setup,Artifacts,Bootstraps,T3,T4,T5,Activity,Monitoring,Telemetry'
        $script:calls | Should -Contain 'track T2: Restore,Artifacts,Bootstraps,T2,Telemetry'
        $script:calls | Should -Contain 'track Fabric: Fabric'
        $script:calls | Should -Contain 'estate T1,T3,T2,T4'
        $script:calls | Should -Contain 'fabric check=True'
        # T1's track read T3's extended property, so the gate reuses it instead of asking for a manual check.
        $script:calls | Should -Contain 'fabric property=Pass'
        $script:calls | Should -Not -Contain 't3 status from T1'
        $script:calls | Should -Contain 'inventory wait=10 listed=Fail'
        ($results | Where-Object { $_.checkId -eq 'DEPLOY.TIMING' }).status | Should -Be 'Pass'
        ($results | Where-Object { $_.checkId -eq 'DEPLOY.TIMING' }).evidence.clockStopped | Should -BeTrue
        ($results | Where-Object { $_.checkId -eq 'DEPLOY.SUMMARY' }).status | Should -Be 'Pass'
        @($script:calls | Where-Object { $_ -match '^state .*Stage' }).Count | Should -BeGreaterThan 0
    }

    It 'starts the Insights app''s sign-in before preflight, lets nothing wait for it, and settles it once the tracks are done (2026-11-05)' {
        # The user: "Make sure a failure doesn't stop the deployment of everything. It should move on and continue."
        Mock -ModuleName DbHubDemo -CommandName Start-DemoFabricAppSignIn -MockWith {
            $script:calls.Add('app sign-in')
            [pscustomobject]@{ Process = $null; StartedUtc = [DateTime]::UtcNow; DeadlineUtc = [DateTime]::UtcNow.AddMinutes(15); TimeoutMinutes = 15; Done = $false; Reported = $false; Result = $null }
        }
        Mock -ModuleName DbHubDemo -CommandName Complete-DemoFabricAppSignIn -MockWith {
            if ($Final) {
                $script:calls.Add('app sign-in final')
                return (New-DemoResult -CheckId 'DEPLOY.FABRIC.APPSIGNIN' -Area 'fabric' -Target 'tenant' -Status 'Warning' -Message 'Nobody finished the Rayfin CLI''s sign-in within 15 minutes, so it was stopped.')
            }
            $script:calls.Add('app sign-in tick')
        }
        Mock -ModuleName DbHubDemo -CommandName Stop-DemoFabricAppSignIn -MockWith { $script:calls.Add('app sign-in stop') }
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess })
        $calls = @($script:calls)
        [array]::IndexOf($calls, 'app sign-in') | Should -BeGreaterOrEqual 0
        [array]::IndexOf($calls, 'app sign-in') | Should -BeLessThan ([array]::IndexOf($calls, 'preflight'))
        # Preflight, the template, and every track ran while it was still open.
        $calls | Should -Contain 'template disk=golden'
        $calls | Should -Contain 'track T1: T3Setup,Artifacts,Bootstraps,T3,T4,T5,Activity,Monitoring,Telemetry'
        $calls | Should -Contain 'track Fabric: Fabric'
        [array]::IndexOf($calls, 'app sign-in final') | Should -BeGreaterThan ([array]::IndexOf($calls, 'track Fabric: Fabric'))
        $calls | Should -Contain 'app sign-in stop'
        $signIn = @($results | Where-Object { $_.checkId -eq 'DEPLOY.FABRIC.APPSIGNIN' })
        $signIn.Count | Should -Be 1
        $signIn[0].status | Should -Be 'Warning'
        ($results | Where-Object { $_.checkId -eq 'DEPLOY.TIMING' }).evidence.clockStopped | Should -BeTrue
        ($results | Where-Object { $_.checkId -eq 'DEPLOY.SUMMARY' }).status | Should -Be 'Pass' -Because 'a sign-in that didn''t finish never fails the run'
    }

    It 'settles the sign-in''s Warning from the Fabric track''s app records, so its row and the app''s agree (live, 2026-11-06)' {
        # The live run: nobody answered the window, the read at its deadline said "not signed in", and the app's step,
        # starting at the same moment, found the CLI signed in and deployed the app.
        $newState = { [pscustomobject]@{ Process = $null; TenantId = '66666666-7777-8888-9999-000000000000'; StartedUtc = [DateTime]::UtcNow; DeadlineUtc = [DateTime]::UtcNow.AddMinutes(15); TimeoutMinutes = 15; Done = $false; Reported = $false; Result = $null } }
        $script:appSignInState = & $newState
        Mock -ModuleName DbHubDemo -CommandName Start-DemoFabricAppSignIn -MockWith { $script:calls.Add('app sign-in'); $script:appSignInState }
        Mock -ModuleName DbHubDemo -CommandName Complete-DemoFabricAppSignIn -MockWith {
            if ($Final -and -not $SignIn.Done) {
                $SignIn.Result = New-DemoResult -CheckId 'DEPLOY.FABRIC.APPSIGNIN' -Area 'fabric' -Target 'tenant' -Status 'Warning' -Message 'Nobody finished the Rayfin CLI''s sign-in within 15 minutes, so it was stopped. The deployment went on; without the sign-in the Insights app isn''t created, and its step says why.'
                $SignIn.Done = $true
                $SignIn.Reported = $true
                return $SignIn.Result
            }
        }
        Mock -ModuleName DbHubDemo -CommandName Stop-DemoFabricAppSignIn -MockWith { }
        $script:fabricAppRecords = @((New-TestResult 'FABRIC.APP.SIGNIN'), (New-TestResult 'FABRIC.APP.DEPLOY'))
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess })
        $signIn = @($results | Where-Object { $_.checkId -eq 'DEPLOY.FABRIC.APPSIGNIN' })
        $signIn.Count | Should -Be 1
        $signIn[0].status | Should -Be 'Pass'
        $signIn[0].message | Should -Match 'the Insights app''s step found it signed in and used that sign-in'
        $signIn[0].evidence['earlierStatus'] | Should -Be 'Warning'
        [object]::ReferenceEquals($signIn[0], $script:appSignInState.Result) | Should -BeTrue

        # An app step that found no sign-in either leaves the Warning as it was.
        $script:appSignInState = & $newState
        $script:fabricAppRecords = @(New-TestResult 'FABRIC.APP.SIGNIN' 'Manual action required')
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess })
        @($results | Where-Object { $_.checkId -eq 'DEPLOY.FABRIC.APPSIGNIN' }).status | Should -Be 'Warning'
    }

    It 'deploys the Insights app once more after the control''s notebook is in Fabric when the Fabric track''s app had none, so Manage sends its actions (2026-11-19)' {
        # The final tests' net-new run (dbhubfn): the Fabric track's app step ran before the control's Fabric part put
        # NB_DatabaseHub_Control in Fabric, so Manage copied each request ("Manage's function is missing NB_DatabaseHub_Control").
        $script:notebookId = 'abababab-abab-abab-abab-abababababab'
        $script:manage = {
            param([string] $Status, [string] $Notebook)
            New-DemoResult -CheckId 'FABRIC.APP.ACTIONS' -Area 'fabric' -Target 'fabric' -Status $Status -Message ('FABRIC.APP.ACTIONS {0}' -f $Status) -Evidence ([ordered]@{ controlNotebookId = $Notebook; nonBlocking = 'insightsApp' })
        }
        $script:placed = 'Pass'
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoControlDeployStep -MockWith {
            $script:calls.Add(('control {0}' -f $Part))
            if ($Part -eq 'Fabric') {
                New-DemoResult -CheckId 'CONTROL.FABRIC.NOTEBOOK' -Area 'fabric' -Target 'fabric' -Status $script:placed -Message ('NB_DatabaseHub_Control {0}' -f $script:placed)
            }
        }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoInsightsAppStep -MockWith { $script:calls.Add('app step'); (New-TestResult 'FABRIC.APP.DEPLOY'); (& $script:manage 'Pass' $script:notebookId) }
        $script:recorded = [System.Collections.Generic.List[hashtable]]::new()
        Mock -ModuleName DbHubDemo -CommandName Set-DemoDeploymentState -MockWith { $script:calls.Add('state ' + (@($Value.Keys) -join ',')); $script:recorded.Add(@{} + $Value) }
        $script:fabricAppRecords = @((New-TestResult 'FABRIC.APP.DEPLOY'), (& $script:manage 'Warning' ''))
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess })
        $calls = @($script:calls)
        [array]::IndexOf($calls, 'app step') | Should -BeGreaterThan ([array]::IndexOf($calls, 'control Fabric')) -Because 'the app''s step reads the notebook''s IDs'
        [array]::IndexOf($calls, 'control Fabric') | Should -BeGreaterThan ([array]::IndexOf($calls, 'track Fabric: Fabric'))
        @($results | Where-Object { $_.checkId -eq 'FABRIC.APP.ACTIONS' } | ForEach-Object { [string]$_.status }) | Should -Be @('Pass') -Because 'its records replace the Fabric track''s'
        @($results | Where-Object { $_.checkId -eq 'FABRIC.APP.DEPLOY' }).Count | Should -Be 1
        @($script:recorded | Where-Object { $_.Contains('AppControlNotebookId') })[-1]['AppControlNotebookId'] | Should -Be $script:notebookId
        ($results | Where-Object { $_.checkId -eq 'DEPLOY.SUMMARY' }).status | Should -Be 'Pass'

        # Every later run's Fabric track finds the notebook, and a control notebook that isn't in Fabric says why itself:
        # the app's step doesn't run again.
        foreach ($case in @(@{ App = 'Pass'; Notebook = $script:notebookId; Placed = 'Pass' }, @{ App = 'Warning'; Notebook = ''; Placed = 'Warning' })) {
            $script:calls.Clear()
            $script:placed = $case.Placed
            $script:fabricAppRecords = @((New-TestResult 'FABRIC.APP.DEPLOY'), (& $script:manage $case.App $case.Notebook))
            $null = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess })
            $script:calls | Should -Contain 'control Fabric'
            $script:calls | Should -Not -Contain 'app step' -Because ('the app''s Manage: {0}; the notebook: {1}' -f $case.App, $case.Placed)
        }
        Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoInsightsAppStep -Times 1 -Exactly
    }

    It 'starts no sign-in for a run without the Fabric track, or a what-if' {
        Mock -ModuleName DbHubDemo -CommandName Start-DemoFabricAppSignIn -MockWith { $script:calls.Add('app sign-in') }
        $null = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -SkipFabric })
        $script:calls | Should -Not -Contain 'app sign-in'
        $script:calls | Should -Not -Contain 'app sign-in check' -Because 'nothing reads the sign-in either'
        $script:calls | Should -Contain 'preflight'
    }

    It 'reads the Rayfin CLI''s sign-in from before the subscription guard, so the read runs alongside it, and the sign-in''s start takes that read (2026-11-06)' {
        Mock -ModuleName DbHubDemo -CommandName Assert-DemoAzContext -MockWith { $script:calls.Add('guard'); New-DemoResult -CheckId 'PREFLIGHT.GUARD.CONTEXT' -Area 'preflight' -Target 'subscription' -Status 'Pass' -Message 'ok' }
        $null = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess })
        $calls = @($script:calls)
        [array]::IndexOf($calls, 'app sign-in check') | Should -Be 0 -Because 'it starts first'
        [array]::IndexOf($calls, 'guard') | Should -Be 1
        [array]::IndexOf($calls, 'app sign-in') | Should -BeGreaterThan 1
        [array]::IndexOf($calls, 'app sign-in') | Should -BeLessThan ([array]::IndexOf($calls, 'preflight'))
        Should -Invoke -ModuleName DbHubDemo -CommandName Start-DemoFabricAppSignInCheck -Times 1 -Exactly
        Should -Invoke -ModuleName DbHubDemo -CommandName Start-DemoFabricAppSignIn -Times 1 -Exactly -ParameterFilter { [object]::ReferenceEquals($Check, $script:signInCheck) }
        $calls | Should -Not -Contain 'app sign-in check stop'
    }

    It 'reads nothing when the Fabric track can''t run, and ends the read when the guard stops the run (2026-11-06)' {
        $null = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -StopAfter 'Infrastructure' })
        $script:calls | Should -Not -Contain 'app sign-in check'
        Mock -ModuleName DbHubDemo -CommandName Assert-DemoAzContext -MockWith { throw 'Subscription guard: check ''account'' failed: the Azure CLI has no sign-in for the subscription. Nothing was changed.' }
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess })
        ($results | Where-Object { $_.checkId -eq 'PREFLIGHT.GUARD.CONTEXT' }).status | Should -Be 'Fail'
        @($script:calls | Where-Object { $_ -eq 'app sign-in check' }).Count | Should -Be 1
        $script:calls | Should -Contain 'app sign-in check stop'
        $script:calls | Should -Not -Contain 'app sign-in'
    }

    It 'switches what the tracks left on the interim baseline to business-day only after DONE''s reads, and keeps an explicit baseline (2026-11-03)' {
        # The tracks set baseline first and note the VMs; this process switches them once its own Run Commands are done.
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoDeploymentTrack -MockWith {
            $script:calls.Add(('track {0}: {1}' -f $Track, ($Step -join ',')))
            $vm = switch ($Track) { 'T1' { 'sqlvm01' } 'T2' { 'archost01' } default { '' } }
            if ($vm) {
                & (Get-Module -Name 'DbHubDemo') { param($Name) Register-DemoActivitySwitch -VmName $Name } $vm
            }
            $ready = switch ($Track) { 'T1' { [ordered]@{ T1 = '2026-10-22T15:00:00Z'; T3 = '2026-10-22T15:01:00Z' } } 'T2' { [ordered]@{ T2 = '2026-10-22T15:10:00Z' } } default { [ordered]@{} } }
            $trackResults = switch ($Track) {
                'T1' { @((New-TestResult 'T3.PROPERTY'), (New-TestResult 'TELEMETRY.T1'), (New-TestResult 'TELEMETRY.T3'), (New-TestResult 'DEPLOY.PROFILE_T1'), (New-TestResult 'DEPLOY.PROFILE_T3')) }
                'T2' { @((New-TestResult 'T2.ARC.SQLINSTANCE'), (New-TestResult 'T2.ARC.MONITORING'), (New-TestResult 'TELEMETRY.T2'), (New-TestResult 'DEPLOY.PROFILE_T2')) }
                default { @(New-TestResult 'FABRIC.IMPORT.NB_DATABASEHUB_DEPLOYMENT') }
            }
            [pscustomobject]@{ Track = $Track; Status = 'Pass'; Steps = @($Step); Timing = [ordered]@{}; ReadyUtc = $ready; StartedUtc = ''; EndedUtc = ''; Results = $trackResults }
        }
        Mock -ModuleName DbHubDemo -CommandName Send-DemoProfileRunCommand -MockWith {
            $wait = [int]$PesterBoundParameters['WaitSeconds']
            $script:calls.Add(('switch {0}={1} wait={2}' -f (@($Target) -join ','), $ProfileName, $wait))
            foreach ($item in $Target) { [pscustomobject]@{ Target = $item; VmName = $(if ($item -eq 'T2') { 'archost01' } else { 'sqlvm01' }); Outcome = $(if ($wait -eq 0) { 'Sent' } else { 'Set' }); Detail = ''; Data = $null; Seconds = 9 } }
        }
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess })
        $calls = @($script:calls)
        # Both VMs already ran, so they got the interim baseline before the tracks' Run Commands, without waiting.
        $quiet = [array]::IndexOf($calls, 'switch T1,T3,T4,T2=baseline wait=0')
        $quiet | Should -BeGreaterOrEqual 0
        $quiet | Should -BeLessThan ([array]::IndexOf($calls, 'track T1: T3Setup,Artifacts,Bootstraps,T3,T4,T5,Activity,Monitoring,Telemetry'))
        $switch = [array]::IndexOf($calls, 'switch T1,T3,T4,T2=business-day wait=180')
        $switch | Should -BeGreaterThan ([array]::IndexOf($calls, 'fabric items')) -Because 'DONE''s reads come first'
        [array]::IndexOf($calls, 'fabric items') | Should -BeGreaterOrEqual 0
        @($calls | Where-Object { $_ -like 'switch *' }).Count | Should -Be 2
        $ids = @($results | ForEach-Object { [string]$_.checkId })
        foreach ($target in 'T1', 'T3', 'T2') {
            ($results | Where-Object { $_.checkId -eq ('DEPLOY.INCIDENTS_{0}' -f $target) }).status | Should -Be 'Pass'
        }
        [array]::IndexOf($ids, 'DEPLOY.INCIDENTS_T1') | Should -BeGreaterThan ([array]::IndexOf($ids, 'DEPLOY.TIMING'))
        [array]::IndexOf($ids, 'DEPLOY.INCIDENTS_T1') | Should -BeLessThan ([array]::IndexOf($ids, 'DEPLOY.SUMMARY'))
        ($results | Where-Object { $_.checkId -eq 'DEPLOY.SUMMARY' }).status | Should -Be 'Pass'

        # An explicit baseline is what the tracks set, so there's nothing to switch.
        $script:calls.Clear()
        $quiet = New-TestConfig
        $quiet['activityProfile'] = 'baseline'
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $quiet } { Invoke-DemoParallelDeployment -Config $Config -InProcess })
        @($script:calls | Where-Object { $_ -like 'switch *' }) | Should -BeNullOrEmpty
        @($results | Where-Object { $_.checkId -like 'DEPLOY.INCIDENTS_*' }) | Should -BeNullOrEmpty
    }

    It 'says once that a resumed run without preflight uses the default, business-day, for a configuration without activityProfile (2026-11-03)' {
        Mock -ModuleName DbHubDemo -CommandName Get-DemoDeploymentState -MockWith { $state = New-TestState; $state.Stage = 'Infrastructure'; $state.TrackT1 = 'Bootstraps'; $state }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoAz -MockWith { @{ sqlVm = @{ role = 'SqlVm' }; host = @{ role = 'ArcHost' } } }
        $unset = New-TestConfig
        $unset.Remove('activityProfile')
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $unset } { Invoke-DemoParallelDeployment -Config $Config -InProcess -AutoResume })
        $script:calls | Should -Not -Contain 'preflight'
        $notice = @($results | Where-Object { $_.checkId -eq 'DEPLOY.ACTIVITYPROFILE' })
        $notice.Count | Should -Be 1
        $notice[0].message | Should -Match '^activityProfile isn''t set, so this run uses the new default, business-day \(incidents every hour\); set it to baseline for the quieter demo\.'
    }

    It 'reads T3''s extended property from T1 for the gate when the run has no T3.PROPERTY (a resumed run)' {
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoDeploymentTrack -MockWith {
            [pscustomobject]@{ Track = $Track; Status = 'Pass'; Steps = @($Step); Timing = [ordered]@{}; ReadyUtc = [ordered]@{}; StartedUtc = ''; EndedUtc = ''; Results = @() }
        }
        InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess } | Out-Null
        $script:calls | Should -Contain 't3 status from T1'
        $script:calls | Should -Contain 'fabric property=Pass'
    }

    It 'fails, and leaves the clock running, when T1''s inventory still lists the associated services (live, 2026-10-22)' {
        $script:inventoryStatus = 'Fail'
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess })
        ($results | Where-Object { $_.checkId -eq 'T1.SQLVM.ASSOCIATEDSERVICES' }).status | Should -Be 'Fail'
        ($results | Where-Object { $_.checkId -eq 'DEPLOY.TIMING' }).evidence.clockStopped | Should -BeFalse
        ($results | Where-Object { $_.checkId -eq 'DEPLOY.SUMMARY' }).status | Should -Be 'Fail'
    }

    It 'deploys the image when the T2 source is build' {
        $script:source = 'build'
        InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess } | Out-Null
        $script:calls | Should -Contain 'template disk=image'
    }

    It 'stops before any change when preflight fails' {
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoPreflight -MockWith { New-TestResult 'PREFLIGHT.P3.QUOTA' 'Fail' }
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess })
        ($results | Where-Object { $_.checkId -eq 'DEPLOY.STAGE.PREFLIGHT' }).status | Should -Be 'Fail'
        Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoTemplateDeployment -Times 0 -Exactly
        Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoDeploymentTrack -Times 0 -Exactly
    }

    It 'goes on when the month''s ceiling only warns, and shows the Warning with its fix on the status page''s Preflight row (the re-review of 0590bbe)' {
        # A Contributor's update over monthlyCeilingUsd only because T5's container is priced all month, since nothing
        # automatic deletes it (Get-DemoCostEstimate -T5ManualDeleteOnly).
        $script:ceilingText = 'The month''s worst case is 398.23 USD, 23.23 USD over the hard ceiling of 375.00 USD. This is a Warning, not a Fail: T5''s container is priced all month.'
        $script:ceilingFix = 'deploy.ps1 and start-demo.ps1 go on. To clear it, any one of these: an Owner of the subscription runs, once: ./scripts/grant-safety-stop.ps1.'
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoPreflight -MockWith {
            New-TestResult 'PREFLIGHT.P1.SUBSCRIPTION'
            New-DemoResult -CheckId 'PREFLIGHT.COST.MONTHLY' -Area 'preflight' -Target 'subscription' -Status 'Warning' -Message ('lowest-cost: {0}' -f $script:ceilingText) -Remediation $script:ceilingFix -Evidence ([ordered]@{ ceilingWarning = $script:ceilingText })
        }
        $progress = Join-Path -Path $TestDrive -ChildPath ('progress-' + [guid]::NewGuid().ToString('N') + '.json')
        InModuleScope DbHubDemo -Parameters @{ Path = $progress } { Initialize-DemoProgress -Path $Path -Model (New-DemoProgressModel -Catalog (Get-DemoProgressCatalog)) -Confirm:$false }
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config; Path = $progress } { Invoke-DemoParallelDeployment -Config $Config -InProcess -ProgressPath $Path })
        ($results | Where-Object { $_.checkId -eq 'DEPLOY.STAGE.PREFLIGHT' }).status | Should -Be 'Pass'
        ($results | Where-Object { $_.checkId -eq 'PREFLIGHT.COST.MONTHLY' }).status | Should -Be 'Warning'
        Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoTemplateDeployment -Times 1 -Exactly
        $model = Get-Content -LiteralPath $progress -Raw | ConvertFrom-Json -AsHashtable -Depth 20
        $row = @(foreach ($track in @($model['tracks'])) { foreach ($item in @($track['steps'])) { if ([string]$item['id'] -eq 'Preflight') { $item } } })[0]
        $row['status'] | Should -Be 'Warning'
        $row['message'] | Should -BeLike ('* Cost (PREFLIGHT.COST.MONTHLY): {0} {1}' -f $script:ceilingText, $script:ceilingFix)

        # Within the ceiling, the row stays a Pass and says nothing of the cost.
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoPreflight -MockWith { New-TestResult 'PREFLIGHT.P1.SUBSCRIPTION'; New-TestResult 'PREFLIGHT.COST.MONTHLY' }
        InModuleScope DbHubDemo -Parameters @{ Path = $progress } { Initialize-DemoProgress -Path $Path -Model (New-DemoProgressModel -Catalog (Get-DemoProgressCatalog)) -Confirm:$false }
        $null = @(InModuleScope DbHubDemo -Parameters @{ Config = $config; Path = $progress } { Invoke-DemoParallelDeployment -Config $Config -InProcess -ProgressPath $Path })
        $model = Get-Content -LiteralPath $progress -Raw | ConvertFrom-Json -AsHashtable -Depth 20
        $row = @(foreach ($track in @($model['tracks'])) { foreach ($item in @($track['steps'])) { if ([string]$item['id'] -eq 'Preflight') { $item } } })[0]
        $row['status'] | Should -Be 'Pass'
        $row['message'] | Should -Not -BeLike '*PREFLIGHT.COST.MONTHLY*'
    }

    It 'checks T4''s size and autonomous tuning when -FromStage skips preflight, and stops before any change at a Fail (#24)' {
        # The issue's case: t4AutonomousTuning true with a t4SkuName that can't run it, from the Infrastructure stage.
        $config['t4SkuName'] = 'Standard_B1ms'
        $config['t4AutonomousTuning'] = $true
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -FromStage 'Infrastructure' })
        $tuning = @($results | Where-Object { $_.checkId -eq 'DEPLOY.T4.TUNING' })
        $tuning.Count | Should -Be 1
        $tuning[0].status | Should -Be 'Fail'
        $tuning[0].message | Should -Match '^t4AutonomousTuning is true, but T4''s size Standard_B1ms \(Burstable, 1 vCore\) can''t run autonomous tuning'
        $tuning[0].remediation | Should -Match '^Set t4SkuName to Standard_D4ds_v5'
        $script:calls | Should -Not -Contain 'preflight'
        Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoTemplateDeployment -Times 0 -Exactly
        Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoDeploymentTrack -Times 0 -Exactly

        # A size that runs it, from the same stage: a Pass, and the run goes on.
        $config['t4SkuName'] = 'Standard_D4ds_v5'
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -FromStage 'Infrastructure' })
        ($results | Where-Object { $_.checkId -eq 'DEPLOY.T4.TUNING' }).status | Should -Be 'Pass'
        Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoTemplateDeployment -Times 1 -Exactly
    }

    It 'checks the Fabric workspace that another environment records when -FromStage skips preflight, and stops before any track at a Fail (2026-11-19)' {
        Mock -ModuleName DbHubDemo -CommandName Set-DemoProgressStep -MockWith { }
        $script:fabricShared = New-DemoResult -CheckId 'DEPLOY.FABRIC.SHARED' -Area 'fabric' -Target 'fabric' -Status 'Fail' -Message 'The Fabric workspace "Database Hub Demo" (fabric.workspaceName) is the one rg-dbhub-demo records as its own.' -Remediation 'Give this environment its own workspace.'
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -FromStage 'Infrastructure' })
        @($results | Where-Object { $_.checkId -eq 'DEPLOY.FABRIC.SHARED' }).status | Should -Be 'Fail'
        $script:calls | Should -Not -Contain 'preflight'
        Should -Invoke -ModuleName DbHubDemo -CommandName Get-DemoFabricSharedResult -Times 1 -Exactly -ParameterFilter { [bool]$Resolve }
        Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoTemplateDeployment -Times 0 -Exactly
        Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoDeploymentTrack -Times 0 -Exactly
        Should -Invoke -ModuleName DbHubDemo -CommandName Set-DemoProgressStep -Times 1 -Exactly -ParameterFilter { @($Id) -contains 'Fabric.Items' -and $State -eq 'Failed' -and $Message -match 'records as its own\. Give this environment its own workspace\.$' } -Because 'the status page''s Fabric row says it, with the fix'

        # An environment that shares it already: a Warning, and the run goes on; with -SkipFabric nothing in Fabric changes,
        # so it isn't read.
        $script:fabricShared = New-DemoResult -CheckId 'DEPLOY.FABRIC.SHARED' -Area 'fabric' -Target 'fabric' -Status 'Warning' -Message 'The environments share it.'
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -FromStage 'Infrastructure' })
        ($results | Where-Object { $_.checkId -eq 'DEPLOY.FABRIC.SHARED' }).status | Should -Be 'Warning'
        Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoTemplateDeployment -Times 1 -Exactly
        $null = InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -FromStage 'Infrastructure' -SkipFabric }
        Should -Invoke -ModuleName DbHubDemo -CommandName Get-DemoFabricSharedResult -Times 2 -Exactly
    }

    It 'has the template price T4''s creation only when -FromStage skips preflight, and shows one over a ceiling as a Warning on the Infrastructure step (#26)' {
        $script:note = 'T4 doesn''t exist yet, so this deployment creates it as Standard_D4ds_v5 (General Purpose, 4 vCores). Raise monthlyCeilingUsd.'
        $script:created = New-DemoResult -CheckId 'DEPLOY.T4.SIZE' -Area 't4' -Target 'T4' -Status 'Warning' -Message 'T4 doesn''t exist yet.' -Evidence ([ordered]@{ outcome = 'Create'; skuName = 'Standard_D4ds_v5' })
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoTemplateDeployment -MockWith {
            $script:calls.Add(('template price={0}' -f [bool](Get-Variable -Name 'PriceT4Creation' -ValueOnly -ErrorAction SilentlyContinue)))
            [pscustomobject]@{ Succeeded = $true; Results = @((New-TestResult 'DEPLOY.TEMPLATE'), $script:created); Outputs = @{ loaderSettings = @{ sqlVm = @{ role = 'SqlVm' }; host = @{ role = 'ArcHost' } } }; Changes = @(); T3UseFreeLimit = $true; T4Enabled = $true; T4SkuName = 'Standard_D4ds_v5'; T4Note = $script:note }
        }
        $progress = Join-Path -Path $TestDrive -ChildPath ('progress-' + [guid]::NewGuid().ToString('N') + '.json')
        InModuleScope DbHubDemo -Parameters @{ Path = $progress } { Initialize-DemoProgress -Path $Path -Model (New-DemoProgressModel -Catalog (Get-DemoProgressCatalog)) -Confirm:$false }
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config; Path = $progress } { Invoke-DemoParallelDeployment -Config $Config -InProcess -FromStage 'Infrastructure' -ProgressPath $Path })
        $script:calls | Should -Contain 'template price=True'
        $stage = @($results | Where-Object { $_.checkId -eq 'DEPLOY.STAGE.INFRASTRUCTURE' })
        $stage[0].status | Should -Be 'Warning'
        $stage[0].message | Should -BeLike ('The infrastructure is deployed (*). {0}' -f $script:note)
        $model = Get-Content -LiteralPath $progress -Raw | ConvertFrom-Json -AsHashtable -Depth 20
        $infrastructure = @(foreach ($track in @($model['tracks'])) { foreach ($item in @($track['steps'])) { if ([string]$item['id'] -eq 'Infrastructure') { $item } } })[0]
        $infrastructure['status'] | Should -Be 'Warning'
        $infrastructure['message'] | Should -BeLike ('The infrastructure is deployed (*). {0}' -f $script:note)

        # With preflight, which prices T4 itself, the template doesn't, and the step is a Pass.
        $script:calls.Clear()
        $script:created = New-TestResult 'DEPLOY.T4.SKU'
        $script:note = ''
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess })
        $script:calls | Should -Contain 'preflight'
        $script:calls | Should -Contain 'template price=False'
        ($results | Where-Object { $_.checkId -eq 'DEPLOY.STAGE.INFRASTRUCTURE' }).status | Should -Be 'Pass'
    }

    It 'stops after the infrastructure with -StopAfter Infrastructure' {
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -StopAfter 'Infrastructure' -InProcess })
        Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoDeploymentTrack -Times 0 -Exactly
        ($results | Where-Object { $_.checkId -eq 'DEPLOY.SUMMARY' }).message | Should -Match 'Infrastructure'
        # The nightly safety stop comes with what the template deployed, as in a full run (ADR 0024).
        Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoSafetyStopSetup -Times 1 -Exactly
        ($results | Where-Object { $_.checkId -eq 'SAFETYSTOP.SCHEDULE' }).status | Should -Be 'Pass'
    }

    It 'checks T5''s container lifecycle again after -StopAfter Infrastructure''s wait for the policy inventory, before its summary (2026-11-19, F14, the review of f213a47)' {
        # The branch grants the control's roles and checks T5's lifecycle at once, as a full run does, then ends.
        $withT5 = New-TestConfig -WithT4 -WithT5
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoControlDeployStep -MockWith {
            $script:calls.Add(('control {0}' -f $Part))
            New-DemoResult -CheckId 'CONTROL.ROLE.DEFINITION' -Area 'workload' -Target 'subscription' -Status 'Pass' -Message 'The custom role "DbHub Demo Activity Operator" has exactly its approved actions.'
            New-DemoResult -CheckId 'CONTROL.ROLE.A1' -Area 'workload' -Target 'subscription' -Status 'Pass' -Message 'A1: DbHub Demo Activity Operator for id-dbhub-automation at rg-dbhub-demo is assigned.'
        }
        Mock -ModuleName DbHubDemo -CommandName Get-DemoT5State -MockWith { [pscustomobject]@{ Names = $null; Exists = $true; State = 'Succeeded'; FreeTier = $false; Account = $null; Error = '' } }
        $script:reads = [System.Collections.Generic.Queue[string]]::new()
        $script:reads.Enqueue('NoRole')
        Mock -ModuleName DbHubDemo -CommandName Resolve-DemoT5ContainerLifecycle -MockWith {
            $mode = if ($script:reads.Count -gt 0) { $script:reads.Dequeue() } else { 'Control' }
            $script:calls.Add(('lifecycle {0}' -f $mode))
            [pscustomobject]@{ Lifecycle = 'Session'; Recorded = 'Session'; Changed = $false; Known = $true; Why = 'id-dbhub-automation holds no role at rg-dbhub-demo yet'; RoleName = 'DbHub Demo Activity Operator'; Mode = $mode; AutoDelete = $true; Price = 'Session' }
        }
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $withT5 } { Invoke-DemoParallelDeployment -Config $Config -StopAfter 'Infrastructure' -InProcess })
        @($script:calls | Where-Object { $_ -like 'lifecycle *' }) | Should -Be @('lifecycle NoRole', 'lifecycle Control')
        $lifecycle = @($results | Where-Object { $_.checkId -eq 'DEPLOY.T5.LIFECYCLE' })
        $lifecycle.Count | Should -Be 1
        $lifecycle[0].evidence['mode'] | Should -Be 'Control'
        $lifecycle[0].evidence['checkedAgain'] | Should -BeTrue
        $results[$results.Count - 1].checkId | Should -Be 'DEPLOY.SUMMARY'
        Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoDeploymentTrack -Times 0 -Exactly
    }

    It 'sets up the nightly safety stop once, after the template''s handoff and before the tracks (ADR 0024)' {
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess })
        Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoSafetyStopSetup -Times 1 -Exactly
        $script:calls.IndexOf('safety stop') | Should -BeGreaterThan $script:calls.IndexOf('template disk=golden')
        $script:calls.IndexOf('safety stop') | Should -BeLessThan $script:calls.IndexOf(@($script:calls | Where-Object { $_ -like 'track *' })[0])
        ($results | Where-Object { $_.checkId -eq 'SAFETYSTOP.SCHEDULE' }).status | Should -Be 'Pass'
    }

    It 'leaves the clock running when T2 builds in the background' {
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoDeploymentTrack -MockWith {
            $status = if ($Track -eq 'T2') { 'Background' } else { 'Pass' }
            $trackResults = if ($Track -eq 'T2') { @(New-DemoResult -CheckId 'DEPLOY.T2.BACKGROUND' -Area 'infra' -Target 'T2' -Status 'Manual action required' -Message 'building' -Remediation 'deploy.ps1 -FromStage T2') } elseif ($Track -eq 'T1') { @((New-TestResult 'TELEMETRY.T1'), (New-TestResult 'TELEMETRY.T3')) } else { @() }
            [pscustomobject]@{ Track = $Track; Status = $status; Steps = @(); Timing = [ordered]@{}; ReadyUtc = [ordered]@{}; StartedUtc = ''; EndedUtc = ''; Results = $trackResults }
        }
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess })
        ($results | Where-Object { $_.checkId -eq 'DEPLOY.TRACK.T2' }).status | Should -Be 'Manual action required'
        ($results | Where-Object { $_.checkId -eq 'DEPLOY.TIMING' }).status | Should -Be 'Warning'
        ($results | Where-Object { $_.checkId -eq 'DEPLOY.SUMMARY' }).status | Should -Be 'Manual action required'
        $script:calls | Should -Contain 'estate T1,T3,T4'
        # DONE's read-only checks wait until every track finished (Phase 28).
        $script:calls | Should -Not -Contain 'fabric items'
    }

    It 'continues an unfinished deployment on its own with -AutoResume, and starts over once the last one finished (Phase 28)' {
        Mock -ModuleName DbHubDemo -CommandName Get-DemoDeploymentState -MockWith { $state = New-TestState; $state.Stage = 'Infrastructure'; $state.TrackT1 = 'Bootstraps'; $state }
        # A run that skips the template reads the loader settings from the last deployment's outputs.
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoAz -MockWith { @{ sqlVm = @{ role = 'SqlVm' }; host = @{ role = 'ArcHost' } } }
        InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -AutoResume } | Out-Null
        $script:calls | Should -Not -Contain 'preflight'
        $script:calls | Should -Contain 'track T1: T3,T4,T5,Activity,Monitoring,Telemetry'
        Should -Invoke -ModuleName DbHubDemo -CommandName Write-DemoLog -ParameterFilter { $Message -match 'continues it, as deploy\.ps1 -Resume does' }

        $script:calls.Clear()
        Mock -ModuleName DbHubDemo -CommandName Get-DemoDeploymentState -MockWith { $state = New-TestState; $state.Stage = 'Validation'; $state }
        InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -AutoResume } | Out-Null
        $script:calls | Should -Contain 'preflight'
    }

    It 'lists HUB.AGENT.T3 on a resume whose T1 track an earlier run finished, so DONE still has it (F10, 2026-11-19)' {
        # Live on dbhubfn, 2026-11-19: the rerun that resumed T2 after NOT DONE ended DONE without the Database Agent loop's one
        # manual step, which only the first run, the one that ran T1's track, had listed.
        Mock -ModuleName DbHubDemo -CommandName Get-DemoDeploymentState -MockWith { $state = New-TestState; $state.Stage = 'Monitoring'; $state.TrackT1 = 'Telemetry'; $state.TrackT2 = 'T2'; $state.TrackT4 = 'Telemetry'; $state.TrackFabric = 'Fabric'; $state.Tags = @{ deploymentId = 'abc123' }; $state }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoAz -MockWith { @{ sqlVm = @{ role = 'SqlVm' }; host = @{ role = 'ArcHost' } } }
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -AutoResume })
        @($script:calls | Where-Object { $_ -like 'track T1*' }) | Should -BeNullOrEmpty -Because 'an earlier run finished T1'
        $script:calls | Should -Contain 'track T2: Telemetry'
        $agent = @($results | Where-Object { $_.checkId -eq 'HUB.AGENT.T3' })
        $agent.Count | Should -Be 1
        $agent[0].status | Should -Be 'Manual action required'
        $agent[0].message | Should -Match 'check azuresql01-abc123/ContosoCare and Save'
    }

    It 'starts from preflight, so the template creates T2''s host again, when the host the state records doesn''t exist, and says so (2026-11-17)' {
        $script:stateReads = 0
        Mock -ModuleName DbHubDemo -CommandName Get-DemoDeploymentState -MockWith { $script:stateReads++; $state = New-TestState; $state.Stage = 'Infrastructure'; $state.TrackT1 = 'Bootstraps'; $state }
        $script:hostMissing = New-TestResult 'DEPLOY.T2.HOSTMISSING'
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -AutoResume })
        @($script:calls | Select-Object -First 2) | Should -Be @('app sign-in check', 'host check')
        $script:calls | Should -Contain 'preflight'
        $script:calls | Should -Contain 'template disk=golden'
        $script:calls | Should -Contain 'track T2: Restore,Artifacts,Bootstraps,T2,Telemetry'
        @($results | Where-Object { $_.checkId -eq 'DEPLOY.T2.HOSTMISSING' }).Count | Should -Be 1
        $script:stateReads | Should -BeGreaterThan 1 -Because 'the state is read again once the old host''s records are cleared'

        # A host that exists changes nothing: the run continues as recorded.
        $script:calls.Clear()
        $script:hostMissing = $null
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoAz -MockWith { @{ sqlVm = @{ role = 'SqlVm' }; host = @{ role = 'ArcHost' } } }
        InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -AutoResume } | Out-Null
        $script:calls | Should -Contain 'host check'
        $script:calls | Should -Not -Contain 'preflight'
    }

    It 'starts from preflight, so the template scales T3, when T3''s database doesn''t have the profile''s maximum vCores, and says so (2026-11-18)' {
        # lowest-cost's T3 went from 1 to 2 maximum vCores (the owner's decision: Database Agents doesn't support one-vCore
        # serverless databases); a resume past the template would skip the deployment that scales it.
        Mock -ModuleName DbHubDemo -CommandName Get-DemoDeploymentState -MockWith { $state = New-TestState; $state.Stage = 'Monitoring'; $state.TrackT1 = 'Telemetry'; $state }
        $script:t3Scale = New-TestResult 'DEPLOY.T3.SCALE'
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -AutoResume })
        $calls = @($script:calls)
        [array]::IndexOf($calls, 't3 scale check') | Should -BeGreaterOrEqual 0
        [array]::IndexOf($calls, 'preflight') | Should -BeGreaterThan ([array]::IndexOf($calls, 't3 scale check'))
        $calls | Should -Contain 'template disk=golden'
        $calls | Should -Contain 'track T1: T3Setup,Artifacts,Bootstraps,T3,T4,T5,Activity,Monitoring,Telemetry'
        @($results | Where-Object { $_.checkId -eq 'DEPLOY.T3.SCALE' }).Count | Should -Be 1

        # T3 at the profile's maximum changes nothing: the run continues as recorded.
        $script:calls.Clear()
        $script:t3Scale = $null
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoAz -MockWith { @{ sqlVm = @{ role = 'SqlVm' }; host = @{ role = 'ArcHost' } } }
        InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -AutoResume } | Out-Null
        $script:calls | Should -Contain 't3 scale check'
        $script:calls | Should -Not -Contain 'preflight'
    }

    It 'takes the history report''s snapshot last: after DONE''s checks and the switch, before DEPLOY.SUMMARY, and as the deploying run''s own step (2026-11-06)' {
        # The tracks set baseline and note the VMs, so the switch to business-day comes after DONE's reads (2026-11-03).
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoDeploymentTrack -MockWith {
            $script:calls.Add(('track {0}: {1}' -f $Track, ($Step -join ',')))
            $vm = switch ($Track) { 'T1' { 'sqlvm01' } 'T2' { 'archost01' } default { '' } }
            if ($vm) {
                & (Get-Module -Name 'DbHubDemo') { param($Name) Register-DemoActivitySwitch -VmName $Name } $vm
            }
            $trackResults = switch ($Track) {
                'T1' { @((New-TestResult 'T3.PROPERTY'), (New-TestResult 'TELEMETRY.T1'), (New-TestResult 'TELEMETRY.T3')) }
                'T2' { @((New-TestResult 'T2.ARC.SQLINSTANCE'), (New-TestResult 'T2.ARC.MONITORING'), (New-TestResult 'TELEMETRY.T2')) }
                default { @(New-TestResult 'FABRIC.IMPORT.NB_DATABASEHUB_DEPLOYMENT') }
            }
            [pscustomobject]@{ Track = $Track; Status = 'Pass'; Steps = @($Step); Timing = [ordered]@{}; ReadyUtc = [ordered]@{}; StartedUtc = ''; EndedUtc = ''; Results = $trackResults }
        }
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -ProgressPath 'progress.json' })
        $calls = @($script:calls)
        $history = [array]::IndexOf($calls, 'history done=True skipFabric=False whatIf=False')
        $history | Should -BeGreaterThan ([array]::IndexOf($calls, 'fabric items')) -Because 'DONE''s checks come first'
        # The snapshot's kept values right after it (F35, 2026-11-23), with the results that hold its record.
        [array]::IndexOf($calls, 'kept end whatIf=False') | Should -Be ($history + 1)
        Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoKeptValueEndStep -Times 1 -Exactly -ParameterFilter { @($Result | Where-Object { [string]$_.checkId -eq 'DEPLOY.FABRIC.HISTORY' }).Count -eq 1 -and $ProgressPath -eq 'progress.json' }
        $history | Should -BeGreaterThan ([array]::IndexOf($calls, 'switch T1,T3,T4,T2=business-day wait=180')) -Because 'the notebook never touches the VMs, so their incidents don''t wait for Spark'
        [array]::IndexOf($calls, 'switch T1,T3,T4,T2=business-day wait=180') | Should -BeGreaterOrEqual 0
        $ids = @($results | ForEach-Object { [string]$_.checkId })
        [array]::IndexOf($ids, 'DEPLOY.FABRIC.HISTORY') | Should -BeGreaterThan ([array]::IndexOf($ids, 'DEPLOY.TIMING'))
        [array]::IndexOf($ids, 'DEPLOY.FABRIC.HISTORY') | Should -BeGreaterThan ([array]::IndexOf($ids, 'DEPLOY.INCIDENTS_T1'))
        [array]::IndexOf($ids, 'DEPLOY.FABRIC.HISTORY') | Should -BeLessThan ([array]::IndexOf($ids, 'DEPLOY.SUMMARY'))
        # T4's read replica goes after them (2026-11-16): DONE's checks and the snapshot read it first.
        [array]::IndexOf($calls, 'replica end') | Should -BeGreaterThan $history
        [array]::IndexOf($ids, 'DEPLOY.T4.REPLICA.END') | Should -BeGreaterThan ([array]::IndexOf($ids, 'DEPLOY.FABRIC.HISTORY'))
        [array]::IndexOf($ids, 'DEPLOY.T4.REPLICA.END') | Should -BeLessThan ([array]::IndexOf($ids, 'DEPLOY.SUMMARY'))
        Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoT4ReplicaDeployEnd -Times 1 -Exactly -ParameterFilter { $ProgressPath -eq 'progress.json' -and $ChecksRan -eq $true }
        Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoHistorySnapshotStep -Times 1 -Exactly -ParameterFilter {
            [bool]$PesterBoundParameters['DoneChecked'] -and -not [bool]$PesterBoundParameters['SkipFabric'] -and -not [bool]$PesterBoundParameters['WhatIfRun'] -and $ProgressPath -eq 'progress.json' -and [string]$ActivityProfile.Name -eq 'business-day' -and
            @($Requirement) -contains 'TELEMETRY.T2' -and @($Requirement) -contains 'FABRIC.ITEMS.REQUIRED' -and
            @($Result | Where-Object { [string]$_.checkId -eq 'TELEMETRY.T1' -and [string]$_.status -eq 'Pass' }).Count -eq 1 -and
            @($Result | Where-Object { [string]$_.checkId -like 'DEPLOY.INCIDENTS_*' }).Count -gt 0
        }
    }

    It 'never lets the snapshot change the summary or the clock: a Warning stays a Warning (2026-11-06)' {
        $script:historyStatus = 'Warning'
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess })
        ($results | Where-Object { $_.checkId -eq 'DEPLOY.FABRIC.HISTORY' }).status | Should -Be 'Warning'
        ($results | Where-Object { $_.checkId -eq 'DEPLOY.TIMING' }).evidence.clockStopped | Should -BeTrue
        ($results | Where-Object { $_.checkId -eq 'DEPLOY.SUMMARY' }).status | Should -Be 'Pass'
    }

    It 'tells the snapshot when DONE''s checks didn''t run, passes -SkipFabric on, and takes none on a run that stops before its validation (2026-11-06)' {
        # T2 builds in the background: the tracks aren't all finished, so DONE's checks don't run.
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoDeploymentTrack -MockWith {
            $status = if ($Track -eq 'T2') { 'Background' } else { 'Pass' }
            $trackResults = if ($Track -eq 'T2') { @(New-DemoResult -CheckId 'DEPLOY.T2.BACKGROUND' -Area 'infra' -Target 'T2' -Status 'Manual action required' -Message 'building' -Remediation 'deploy.ps1 -FromStage T2') } elseif ($Track -eq 'T1') { @((New-TestResult 'TELEMETRY.T1'), (New-TestResult 'TELEMETRY.T3')) } else { @() }
            [pscustomobject]@{ Track = $Track; Status = $status; Steps = @(); Timing = [ordered]@{}; ReadyUtc = [ordered]@{}; StartedUtc = ''; EndedUtc = ''; Results = $trackResults }
        }
        $null = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess })
        $script:calls | Should -Contain 'history done=False skipFabric=False whatIf=False'

        $script:calls.Clear()
        $null = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -SkipFabric })
        $script:calls | Should -Contain 'history done=False skipFabric=True whatIf=False'

        $script:calls.Clear()
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -StopAfter 'Monitoring' })
        @($script:calls | Where-Object { $_ -like 'history *' }) | Should -BeNullOrEmpty
        ($results | Where-Object { $_.checkId -eq 'DEPLOY.TRACK.T1' }) | Should -Not -BeNullOrEmpty -Because 'the tracks ran; only the validation, and the snapshot after it, didn''t'
        Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoHistorySnapshotStep -Times 2 -Exactly -Because 'only the two runs above took it'
    }

    It 'reports the snapshot Not selected with -WhatIf, at the template''s what-if, and runs nothing after it (2026-11-06)' {
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -WhatIf })
        $script:calls | Should -Contain 'history done=False skipFabric=False whatIf=True'
        Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoDeploymentTrack -Times 0 -Exactly
        Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoT4ReplicaDeployEnd -Times 0 -Exactly -Because 'a what-if deletes nothing'
        $ids = @($results | ForEach-Object { [string]$_.checkId })
        $ids[-2] | Should -Be 'DEPLOY.FABRIC.HISTORY'
        # The snapshot's kept values (F35, 2026-11-23) are Not selected too, right after it.
        $ids[-1] | Should -Be 'DEPLOY.FABRIC.KEPTVALUE.END'
        $script:calls | Should -Contain 'kept end whatIf=True'
        [array]::IndexOf($ids, 'DEPLOY.STAGE.INFRASTRUCTURE') | Should -BeLessThan ([array]::IndexOf($ids, 'DEPLOY.FABRIC.HISTORY'))
    }

    It 'sends a VM''s changed artifacts again on a plain rerun, with its loader and the steps after them, and says why (live finding, 2026-11-06)' {
        # Live: a fix to the host's bootstrap was pulled while T2 built its guest, and the plain rerun that NOT DONE named
        # resumed T2 at its T2 step, so archost01 kept the old bundle.
        Mock -ModuleName DbHubDemo -CommandName Get-DemoDeploymentState -MockWith { $state = New-TestState; $state.Stage = 'Infrastructure'; $state.TrackT1 = 'Telemetry'; $state.TrackT2 = 'Bootstraps'; $state.TrackFabric = 'Fabric'; $state }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoAz -MockWith { @{ sqlVm = @{ role = 'SqlVm' }; host = @{ role = 'ArcHost' } } }
        Mock -ModuleName DbHubDemo -CommandName New-DemoBootstrapBundle -MockWith { [pscustomobject]@{ Path = 'bundle.zip'; Sha256 = ('c' * 64); SizeBytes = 10 } }
        $script:resendNotes = @{}
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoDeploymentTrack -MockWith {
            $script:calls.Add(('track {0}: {1}' -f $Track, ($Step -join ',')))
            $script:resendNotes[$Track] = [string](@($Context['ResendNote']) | ForEach-Object { $_[$Track] })
            [pscustomobject]@{ Track = $Track; Status = 'Pass'; Steps = @($Step); Timing = [ordered]@{}; ReadyUtc = [ordered]@{}; StartedUtc = ''; EndedUtc = ''; Results = @() }
        }
        $progress = Join-Path -Path $TestDrive -ChildPath ('progress-' + [guid]::NewGuid().ToString('N') + '.json')
        InModuleScope DbHubDemo -Parameters @{ Path = $progress } { Initialize-DemoProgress -Path $Path -Model (New-DemoProgressModel -Catalog (Get-DemoProgressCatalog)) -Confirm:$false }
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config; Path = $progress } { Invoke-DemoParallelDeployment -Config $Config -InProcess -AutoResume -ProgressPath $Path })
        $script:calls | Should -Not -Contain 'preflight'
        $script:calls | Should -Contain 'track T1: Artifacts,Bootstraps,T3,T4,T5,Activity,Monitoring,Telemetry'
        $script:calls | Should -Contain 'track T2: Artifacts,Bootstraps,T2,Telemetry'
        @($script:calls | Where-Object { $_ -like 'track Fabric*' }) | Should -BeNullOrEmpty -Because 'the Fabric track has nothing to do with the bundle'
        # The records go back before any track writes, so a stop before the Artifacts step sends them again next time.
        @($script:calls | Where-Object { $_ -match '^state .*TrackT2' }).Count | Should -BeGreaterThan 0
        foreach ($vm in 'SQLVM01', 'ARCHOST01') {
            ($results | Where-Object { $_.checkId -eq ('DEPLOY.ARTIFACTS.CHANGED_{0}' -f $vm) }).status | Should -Be 'Pass'
        }
        $script:resendNotes['T2'] | Should -Match '^The bootstrap bundle changed since the last run \(archost01 has aaaaaaaaaaaa; this checkout builds cccccccccccc\), so it''s sent again'
        Should -Invoke -ModuleName DbHubDemo -CommandName Write-DemoLog -ParameterFilter { $Message -like 'T2: the bootstrap bundle changed since the last run*' }
        # The status page says why on the Artifacts row, and what ran before it as finished.
        $model = Get-Content -LiteralPath $progress -Raw | ConvertFrom-Json -AsHashtable -Depth 20
        $rows = @{}
        foreach ($track in @($model['tracks'])) { foreach ($item in @($track['steps'])) { $rows[[string]$item['id']] = $item } }
        $rows['T2.Artifacts']['state'] | Should -Be 'Pending'
        $rows['T2.Artifacts']['message'] | Should -Be $script:resendNotes['T2']
        $rows['T2.HostBuild']['message'] | Should -Not -Match 'previous run'
    }

    It 'checks the artifacts only on a resume, never with -FromStage' {
        Mock -ModuleName DbHubDemo -CommandName Get-DemoDeploymentState -MockWith { $state = New-TestState; $state.Stage = 'Infrastructure'; $state.TrackT1 = 'Telemetry'; $state.TrackT2 = 'Bootstraps'; $state }
        Mock -ModuleName DbHubDemo -CommandName New-DemoBootstrapBundle -MockWith { [pscustomobject]@{ Path = 'bundle.zip'; Sha256 = ('c' * 64); SizeBytes = 10 } }
        InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -FromStage 'Validation' } | Out-Null
        Should -Invoke -ModuleName DbHubDemo -CommandName New-DemoBootstrapBundle -Times 0 -Exactly
        $script:calls | Should -Contain 'track T2: Telemetry'
    }

    Context 'the .NET SDK that deploy.ps1 installs when it''s missing (2026-11-09)' {
        BeforeEach {
            $script:sdkStatus = 'Pass'
            Mock -ModuleName DbHubDemo -CommandName Initialize-DemoDotNetSdk -MockWith {
                $script:calls.Add('sdk')
                New-DemoResult -CheckId 'DEPLOY.DOTNETSDK' -Area 'preflight' -Target 'repo' -Status $script:sdkStatus -Message ('sdk {0}' -f $script:sdkStatus)
            }
            Mock -ModuleName DbHubDemo -CommandName New-DemoBootstrapBundle -MockWith { $script:calls.Add('bundle'); [pscustomobject]@{ Path = 'bundle.zip'; Sha256 = ('a' * 64); SizeBytes = 10 } }
            $script:progress = Join-Path -Path $TestDrive -ChildPath ('progress-' + [guid]::NewGuid().ToString('N') + '.json')
            InModuleScope DbHubDemo -Parameters @{ Path = $script:progress } { Initialize-DemoProgress -Path $Path -Model (New-DemoProgressModel -Catalog (Get-DemoProgressCatalog)) -Confirm:$false }
            function Get-TestRow([string] $Id) {
                $model = Get-Content -LiteralPath $script:progress -Raw | ConvertFrom-Json -AsHashtable -Depth 20
                foreach ($track in @($model['tracks'])) { foreach ($item in @($track['steps'])) { if ([string]$item['id'] -eq $Id) { return $item } } }
            }
        }

        It 'makes sure of it once, before preflight and anything it creates, when the run builds the workload runner' {
            $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config; Path = $script:progress } { Invoke-DemoParallelDeployment -Config $Config -InProcess -ProgressPath $Path })
            @($script:calls | Where-Object { $_ -eq 'sdk' }).Count | Should -Be 1
            $script:calls.IndexOf('sdk') | Should -BeLessThan $script:calls.IndexOf('preflight')
            $script:calls.IndexOf('sdk') | Should -BeLessThan $script:calls.IndexOf('template disk=golden')
            ($results | Where-Object { $_.checkId -eq 'DEPLOY.DOTNETSDK' }).status | Should -Be 'Pass'
        }

        It 'stops at its Fail before preflight, saying nothing was created on the status page' {
            $script:sdkStatus = 'Fail'
            $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config; Path = $script:progress } { Invoke-DemoParallelDeployment -Config $Config -InProcess -ProgressPath $Path })
            ($results | Where-Object { $_.checkId -eq 'DEPLOY.DOTNETSDK' }).status | Should -Be 'Fail'
            @($script:calls | Where-Object { $_ -match '^(preflight|template|track|safety stop)' }) | Should -BeNullOrEmpty
            $script:calls | Should -Contain 'app sign-in check stop'
            Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoTemplateDeployment -Times 0 -Exactly
            $row = Get-TestRow -Id 'Preflight'
            $row['state'] | Should -Be 'Failed'
            $row['message'] | Should -Match 'Nothing was created: the \.NET SDK the workload runner needs couldn''t be installed'
        }

        It 'makes sure of it before a resume builds the runner to compare it, and only once' {
            Mock -ModuleName DbHubDemo -CommandName Get-DemoDeploymentState -MockWith { $state = New-TestState; $state.Stage = 'Infrastructure'; $state.TrackT1 = 'Telemetry'; $state.TrackT2 = 'Bootstraps'; $state.TrackFabric = 'Fabric'; $state }
            $null = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -Resume })
            @($script:calls | Where-Object { $_ -eq 'sdk' }).Count | Should -Be 1
            $script:calls.IndexOf('sdk') | Should -BeLessThan $script:calls.IndexOf('bundle')
            Should -Invoke -ModuleName DbHubDemo -CommandName Publish-DemoWorkloadRunner -Times 1 -Exactly
        }

        It 'isn''t needed with -SkipRunner, a what-if, or a run that builds no runner, and the status page says why: <Case>' -ForEach @(
            @{ Case = '-SkipRunner'; Run = @{ SkipRunner = $true }; Text = 'Not needed: -SkipRunner builds no workload runner.' }
            @{ Case = '-WhatIf'; Run = @{ WhatIf = $true }; Text = 'What if: nothing is installed.' }
            @{ Case = '-FromStage Validation'; Run = @{ FromStage = 'Validation' }; Text = 'Not needed: this run builds no workload runner.' }
        ) {
            $null = @(InModuleScope DbHubDemo -Parameters @{ Config = $config; Path = $script:progress; Run = $Run } { Invoke-DemoParallelDeployment -Config $Config -InProcess -ProgressPath $Path @Run })
            $script:calls | Should -Not -Contain 'sdk'
            $row = Get-TestRow -Id 'DotNetSdk'
            $row['state'] | Should -Be 'Skipped'
            $row['message'] | Should -Be $Text
        }
    }

    Context 'track records across runs (Phase 28 live finding, 2026-10-30)' {
        BeforeEach {
            # The resource group's tags, kept across the runs of one test: what Set-DemoDeploymentState writes,
            # Get-DemoDeploymentState reads.
            $script:tags = @{ Stage = 'Validation'; TrackT1 = 'Telemetry'; TrackT2 = 'Telemetry'; TrackT4 = ''; TrackFabric = 'Fabric' }
            Mock -ModuleName DbHubDemo -CommandName Get-DemoDeploymentState -MockWith {
                $state = New-TestState
                foreach ($key in $script:tags.Keys) {
                    $state.$key = $script:tags[$key]
                }
                $state
            }
            Mock -ModuleName DbHubDemo -CommandName Set-DemoDeploymentState -MockWith {
                $script:calls.Add('state ' + (@($Value.Keys | Sort-Object | ForEach-Object { if ($_ -like 'Track*') { '{0}={1}' -f $_, $Value[$_] } else { $_ } }) -join ','))
                foreach ($key in $Value.Keys) {
                    $script:tags[$key] = [string]$Value[$key]
                }
            }
            # A run that skips the template reads the loader settings from the last deployment's outputs.
            Mock -ModuleName DbHubDemo -CommandName Invoke-DemoAz -MockWith { @{ sqlVm = @{ role = 'SqlVm' }; host = @{ role = 'ArcHost' } } }
            # Each step that succeeds records itself, as the track does (Set-DemoDeploymentStateLocked); $script:failStep fails.
            $script:failStep = ''
            Mock -ModuleName DbHubDemo -CommandName Invoke-DemoDeploymentTrack -MockWith {
                $script:calls.Add(('track {0}: {1}' -f $Track, ($Step -join ',')))
                $done = [System.Collections.Generic.List[string]]::new()
                $status = 'Pass'
                $trackResults = [System.Collections.Generic.List[object]]::new()
                foreach ($name in $Step) {
                    if ($script:failStep -eq ('{0}/{1}' -f $Track, $name)) {
                        $status = 'Fail'
                        $trackResults.Add((New-TestResult ('DEPLOY.STEP.{0}' -f $name.ToUpperInvariant()) 'Fail'))
                        break
                    }
                    $done.Add($name)
                    $script:tags[('Track{0}' -f $Track)] = $name
                    if ($Track -eq 'T4' -and $name -eq 'Replica') {
                        # The real step records that the environment has the replica (ADR 0025).
                        $script:tags['T4Replica'] = 'Session'
                    }
                }
                if ($status -eq 'Pass' -and $Track -eq 'T1') {
                    foreach ($id in 'T3.PROPERTY', 'TELEMETRY.T1', 'TELEMETRY.T3') {
                        $trackResults.Add((New-TestResult $id))
                    }
                }
                if ($status -eq 'Pass' -and $Track -eq 'T2') {
                    foreach ($id in 'T2.ARC.SQLINSTANCE', 'T2.ARC.MONITORING', 'TELEMETRY.T2') {
                        $trackResults.Add((New-TestResult $id))
                    }
                }
                [pscustomobject]@{ Track = $Track; Status = $status; Steps = $done.ToArray(); Timing = [ordered]@{}; ReadyUtc = [ordered]@{}; StartedUtc = ''; EndedUtc = ''; Results = $trackResults.ToArray() }
            }
        }

        It 'runs the Fabric step again on the next plain deploy.ps1 when it failed in a fresh run after a DONE run' {
            # Live: 13:14 a full run ended DONE; 15:14 a fresh run's Fabric step failed (a transient TLS error), and
            # DbHubTrackFabric still said Fabric; 15:40 a plain deploy.ps1 resumed, showed Fabric as finished in an earlier
            # run, and ended DONE without running it.
            $script:failStep = 'Fabric/Fabric'
            $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -AutoResume })
            $calls = @($script:calls)
            $calls | Should -Contain 'track Fabric: Fabric'
            # T4's record was empty already, so only the others are cleared.
            $reset = [array]::IndexOf($calls, 'state TrackFabric=,TrackT1=,TrackT2=')
            $reset | Should -BeGreaterThan ([array]::IndexOf($calls, 'preflight')) -Because 'a run that starts over clears every record once preflight passed'
            $reset | Should -BeLessThan ([array]::IndexOf($calls, 'template disk=golden')) -Because 'the template carries the group''s tags it reads at its start'
            $reset | Should -BeLessThan ([array]::IndexOf($calls, 'track T1: T3Setup,Artifacts,Bootstraps,T3,T4,T5,Activity,Monitoring,Telemetry'))
            $script:tags['TrackFabric'] | Should -Be ''
            $script:tags['Stage'] | Should -Be 'Monitoring'
            ($results | Where-Object { $_.checkId -eq 'DEPLOY.SUMMARY' }).status | Should -Not -Be 'Pass'
            $outcome = InModuleScope DbHubDemo -Parameters @{ Config = $config; Results = $results } { Get-DemoDeploymentOutcome -Result $Results -State (Get-DemoDeploymentState -Config $Config) -Config $Config -Command './scripts/deploy.ps1' }
            $outcome.Done | Should -BeFalse
            $outcome.Unfinished | Should -Contain 'Fabric'

            # The next plain deploy.ps1 continues the unfinished deployment, and the Fabric step runs again.
            $script:calls.Clear()
            $script:failStep = ''
            $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -AutoResume })
            $script:calls | Should -Not -Contain 'preflight'
            $script:calls | Should -Contain 'track Fabric: Fabric'
            @($script:calls | Where-Object { $_ -match '^track T[12]' }) | Should -BeNullOrEmpty -Because 'T1 and T2 finished in the fresh run'
            @($script:calls | Where-Object { $_ -match '^state .*Track' }) | Should -BeNullOrEmpty -Because 'a resume keeps the records it continues'
            $script:tags['TrackFabric'] | Should -Be 'Fabric'
            $script:tags['Stage'] | Should -Be 'Validation'
            ($results | Where-Object { $_.checkId -eq 'DEPLOY.SUMMARY' }).status | Should -Be 'Pass'
        }

        It 'runs a T1 step again on the next plain deploy.ps1 when the fresh run''s T1 track failed at its first step' {
            # Without the reset, DbHubTrackT1 kept the DONE run's Telemetry, and the resume skipped the whole T1 track.
            $script:failStep = 'T1/T3Setup'
            $null = InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -AutoResume }
            $script:tags['TrackT1'] | Should -Be ''
            $script:tags['Stage'] | Should -Be 'Infrastructure'

            $script:calls.Clear()
            $script:failStep = ''
            $null = InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -AutoResume }
            $script:calls | Should -Contain 'track T1: T3Setup,Artifacts,Bootstraps,T3,T4,T5,Activity,Monitoring,Telemetry'
            $script:tags['TrackT1'] | Should -Be 'Telemetry'
            $script:tags['Stage'] | Should -Be 'Validation'

            # A T1 step after the first one fails: the resume continues at it.
            $script:tags['Stage'] = 'Validation'
            $script:calls.Clear()
            $script:failStep = 'T1/Monitoring'
            $null = InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -AutoResume }
            $script:tags['TrackT1'] | Should -Be 'Activity'
            $script:calls.Clear()
            $script:failStep = ''
            $null = InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -AutoResume }
            $script:calls | Should -Contain 'track T1: Monitoring,Telemetry'
        }

        It 'runs the Fabric step again on a resume when an earlier run recorded it but its workspace isn''t there (live, 2026-11-13)' {
            # Live (rg-dbhubup-demo, main's behavior): the first run met a paused capacity and recorded the Fabric step as
            # finished without its workspace, so every later resume skipped it, and DONE's check said "run deploy.ps1 again".
            $script:tags = @{ Stage = 'Monitoring'; TrackT1 = 'Telemetry'; TrackT2 = 'Telemetry'; TrackT4 = ''; TrackFabric = 'Fabric' }
            $script:itemsStatus = 'Fail'
            Mock -ModuleName DbHubDemo -CommandName Test-DemoFabricRequiredItem -MockWith {
                $script:calls.Add('fabric items ' + $script:itemsStatus)
                New-DemoResult -CheckId 'FABRIC.ITEMS.REQUIRED' -Area 'fabric' -Target 'fabric' -Status $script:itemsStatus -Message 'The Fabric workspace "DBHub Test" isn''t there.'
            }
            $null = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -AutoResume })
            $calls = @($script:calls)
            $calls | Should -Contain 'track Fabric: Fabric'
            [array]::IndexOf($calls, 'fabric items Fail') | Should -BeLessThan ([array]::IndexOf($calls, 'track Fabric: Fabric')) -Because 'the resume checks before it plans'
            $calls | Should -Contain 'state TrackFabric=' -Because 'a run that runs the step again lowers its record first'
            @($calls | Where-Object { $_ -match '^track T[12]' }) | Should -BeNullOrEmpty -Because 'T1 and T2 resume as recorded'

            # A paused capacity, or anything else the check can't tell: the run goes on as recorded.
            foreach ($status in 'Manual action required', 'Warning', 'Pass') {
                $script:calls.Clear()
                $script:tags = @{ Stage = 'Monitoring'; TrackT1 = 'Telemetry'; TrackT2 = 'Telemetry'; TrackT4 = ''; TrackFabric = 'Fabric' }
                $script:itemsStatus = $status
                $null = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -AutoResume })
                $script:calls | Should -Not -Contain 'track Fabric: Fabric' -Because $status
            }

            # A record that doesn't say the step finished needs no check: the step runs anyway.
            $script:calls.Clear()
            $script:tags = @{ Stage = 'Monitoring'; TrackT1 = 'Telemetry'; TrackT2 = 'Telemetry'; TrackT4 = ''; TrackFabric = '' }
            $script:itemsStatus = 'Fail'
            $null = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -AutoResume })
            $calls = @($script:calls)
            $calls | Should -Contain 'track Fabric: Fabric'
            @($calls[0..([array]::IndexOf($calls, 'track Fabric: Fabric'))] | Where-Object { $_ -like 'fabric items*' }) | Should -BeNullOrEmpty -Because 'only DONE''s check reads the items then'
        }

        It 'publishes the Fabric items again on a resume when this copy has other content than the step last published, before any Fabric read (2026-11-16)' {
            # Live (the merge's upgrade test, rg-dbhubmn-demo): main's run had finished the Fabric step, so the resumed upgrade
            # skipped it, and the workspace kept main's notebook, history model, and Insights app: Run all's history would
            # have lost T4's metrics. An environment from before 2026-11-16 has no record of what the step published.
            $script:logged = [System.Collections.Generic.List[string]]::new()
            Mock -ModuleName DbHubDemo -CommandName Write-DemoLog -MockWith { $script:logged.Add([string]$PesterBoundParameters['Message']) }
            foreach ($case in @(@{ Name = 'no record'; Sha = ''; Says = 'no record says it published this version''s notebooks, history model and report, dashboard, and Insights app' }, @{ Name = 'other content'; Sha = ('e' * 64); Says = '(ffffffffffff, not eeeeeeeeeeee)' })) {
                $script:calls.Clear()
                $script:logged.Clear()
                $script:tags = @{ Stage = 'Monitoring'; TrackT1 = 'Telemetry'; TrackT2 = 'Telemetry'; TrackT4 = ''; TrackFabric = 'Fabric'; FabricSha256 = $case.Sha }
                $null = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -AutoResume })
                $calls = @($script:calls)
                $calls | Should -Contain 'track Fabric: Fabric' -Because $case.Name
                @($calls[0..([array]::IndexOf($calls, 'track Fabric: Fabric'))] | Where-Object { $_ -like 'fabric items*' }) | Should -BeNullOrEmpty -Because ('{0}: the record decides, with no Fabric call; only DONE''s check reads the items' -f $case.Name)
                @($calls | Where-Object { $_ -match '^track T[12]' }) | Should -BeNullOrEmpty -Because 'T1 and T2 resume as recorded'
                @($script:logged | Where-Object { $_ -like 'An earlier run recorded the Fabric step as finished, but *' -and $_ -like ('*{0}*' -f $case.Says) -and $_ -like '*So this run publishes them again: the notebooks, the history model and report, the dashboard, and the Insights app.' }).Count | Should -Be 1 -Because $case.Name
            }

            # The same content: as recorded, and the items are read before the plan, as before.
            $script:calls.Clear()
            $script:tags = @{ Stage = 'Monitoring'; TrackT1 = 'Telemetry'; TrackT2 = 'Telemetry'; TrackT4 = ''; TrackFabric = 'Fabric'; FabricSha256 = ('f' * 64) }
            $null = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -AutoResume })
            $script:calls | Should -Not -Contain 'track Fabric: Fabric'
            $calls = @($script:calls)
            [array]::IndexOf($calls, 'fabric items') | Should -BeLessThan ([array]::FindIndex([string[]]$calls, [System.Predicate[string]] { param($c) $c -like 'track *' })) -Because 'the resume reads the items before it plans'
            [array]::IndexOf($calls, 'fabric items') | Should -BeGreaterOrEqual 0
        }

        It 'deploys the Insights app once more on a resume when the state records no notebook for its Manage, and not once it does (2026-11-19)' {
            # A first run that ended before the app was deployed once more (or ran before 2026-11-19, as dbhubfn's did): its
            # Fabric step is recorded as finished, so the resume doesn't run it, and its Manage still copies each request.
            $script:notebookId = 'abababab-abab-abab-abab-abababababab'
            Mock -ModuleName DbHubDemo -CommandName Invoke-DemoControlDeployStep -MockWith {
                if ($Part -eq 'Fabric') {
                    $script:calls.Add('control Fabric')
                    New-DemoResult -CheckId 'CONTROL.FABRIC.NOTEBOOK' -Area 'fabric' -Target 'fabric' -Status 'Pass' -Message 'NB_DatabaseHub_Control was updated.'
                }
            }
            Mock -ModuleName DbHubDemo -CommandName Invoke-DemoInsightsAppStep -MockWith {
                $script:calls.Add('app step')
                New-TestResult 'FABRIC.APP.DEPLOY'
                New-DemoResult -CheckId 'FABRIC.APP.ACTIONS' -Area 'fabric' -Target 'fabric' -Status 'Pass' -Message 'Manage sends its actions from the app.' -Evidence ([ordered]@{ controlNotebookId = $script:notebookId; nonBlocking = 'insightsApp' })
            }
            $script:tags = @{ Stage = 'Monitoring'; TrackT1 = 'Telemetry'; TrackT2 = 'Telemetry'; TrackT4 = ''; TrackFabric = 'Fabric'; FabricSha256 = ('f' * 64) }
            $null = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -AutoResume })
            $calls = @($script:calls)
            $calls | Should -Not -Contain 'track Fabric: Fabric' -Because 'the earlier run finished the Fabric step'
            [array]::IndexOf($calls, 'app step') | Should -BeGreaterThan ([array]::IndexOf($calls, 'control Fabric'))
            $script:tags['AppControlNotebookId'] | Should -Be $script:notebookId

            # The next resume reads that its Manage has the notebook.
            $script:calls.Clear()
            $script:tags['Stage'] = 'Monitoring'
            $null = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -AutoResume })
            $script:calls | Should -Contain 'control Fabric'
            $script:calls | Should -Not -Contain 'app step'
        }

        It 'keeps the records on -Resume, and lowers on -FromStage only those of the tracks it runs again, as before' {
            $script:tags = @{ Stage = 'Monitoring'; TrackT1 = 'Telemetry'; TrackT2 = 'Bootstraps'; TrackT4 = ''; TrackFabric = 'Fabric' }
            $null = InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -Resume }
            $script:calls | Should -Contain 'track T2: T2,Telemetry'
            @($script:calls | Where-Object { $_ -match '^state .*Track' }) | Should -BeNullOrEmpty

            $script:calls.Clear()
            $script:tags = @{ Stage = 'Validation'; TrackT1 = 'Telemetry'; TrackT2 = 'Telemetry'; TrackT4 = ''; TrackFabric = 'Fabric' }
            $null = InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -FromStage 'Validation' }
            $script:calls | Should -Contain 'state TrackT1=Monitoring,TrackT2=T2'
            $script:calls | Should -Contain 'track T1: Telemetry'
            $script:tags['TrackFabric'] | Should -Be 'Fabric' -Because '-FromStage Validation doesn''t run the Fabric step'
            $script:tags['TrackT1'] | Should -Be 'Telemetry'

            # -FromStage Preflight starts over, as a plain deploy.ps1 does after a DONE run.
            $script:calls.Clear()
            $null = InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -FromStage 'Preflight' -SkipFabric }
            $script:calls | Should -Contain 'state TrackFabric=,TrackT1=,TrackT2=,TrackT4='
            $script:tags['TrackFabric'] | Should -Be '' -Because 'a run that starts over trusts nothing an earlier run recorded, even for a track it skips'
        }
    }

    It 'starts T4''s Burstable fallback where preflight says, and DONE and the clock follow what T4 got (Phase 28)' {
        $withT4 = New-TestConfig -WithT4
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoT4PowerAction -MockWith { New-TestResult 'DEPLOY.T4.START' 'Not selected' }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoPreflight -MockWith {
            $script:calls.Add('preflight')
            New-TestResult 'PREFLIGHT.P1.SUBSCRIPTION'
            New-DemoResult -CheckId 'PREFLIGHT.T4.CAPABILITY' -Area 'preflight' -Target 'T4' -Status 'Warning' -Message 'westus3 lists neither 4-vCore size.' -Evidence @{ startSku = $script:startSku }
        }
        $script:startSku = 'Standard_D2ds_v5'
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoTemplateDeployment -MockWith {
            $script:calls.Add(('template start={0}' -f (Get-Variable -Name 'T4StartSku' -ValueOnly -ErrorAction SilentlyContinue)))
            [pscustomobject]@{ Succeeded = $true; Results = @(New-TestResult 'DEPLOY.TEMPLATE'); Outputs = @{ loaderSettings = @{ sqlVm = @{ role = 'SqlVm' }; host = @{ role = 'ArcHost' } } }; Changes = @(); T3UseFreeLimit = $true; T4Enabled = $false; T4SkuName = '' }
        }
        $script:t4InTracks = [System.Collections.Generic.List[string]]::new()
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoDeploymentTrack -MockWith {
            $script:t4InTracks.Add(('{0}:{1}' -f $Track, [bool]$Config['t4Enabled']))
            $trackResults = switch ($Track) {
                'T1' { @((New-TestResult 'T3.PROPERTY'), (New-TestResult 'TELEMETRY.T1'), (New-TestResult 'TELEMETRY.T3')) }
                'T2' { @((New-TestResult 'T2.ARC.SQLINSTANCE'), (New-TestResult 'T2.ARC.MONITORING'), (New-TestResult 'TELEMETRY.T2')) }
                default { @() }
            }
            [pscustomobject]@{ Track = $Track; Status = 'Pass'; Steps = @($Step); Timing = [ordered]@{}; ReadyUtc = [ordered]@{}; StartedUtc = ''; EndedUtc = ''; Results = $trackResults }
        }
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $withT4 } { Invoke-DemoParallelDeployment -Config $Config -InProcess })
        $script:calls | Should -Contain 'template start=Standard_D2ds_v5'
        $script:t4InTracks | Should -Contain 'T1:False'
        $script:calls | Should -Contain 'estate T1,T3,T2'
        # 2026-11-09: T4 is part of every deployment, so a run whose template deployed without it isn't DONE, and says why.
        ($results | Where-Object { $_.checkId -eq 'DEPLOY.TIMING' }).evidence.clockStopped | Should -BeFalse -Because 'DONE needs T4''s estate and metrics'
        ($results | Where-Object { $_.checkId -eq 'DEPLOY.T4.OFF' }).status | Should -Be 'Fail'

        # An older run's None start counts as Standard_D2ds_v5 (2026-11-09: no step leaves T4 out).
        $script:calls.Clear()
        $script:startSku = 'None'
        $null = @(InModuleScope DbHubDemo -Parameters @{ Config = $withT4 } { Invoke-DemoParallelDeployment -Config $Config -InProcess })
        $script:calls | Should -Contain 'template start=Standard_D2ds_v5'
    }

    It 'starts T4''s General Purpose fallback where preflight says, says what it did on the Infrastructure step, and gives the tracks that size (Phase 28 follow-up)' {
        $withT4 = New-TestConfig -WithT4
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoT4PowerAction -MockWith { New-TestResult 'DEPLOY.T4.START' 'Not selected' }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoPreflight -MockWith {
            $script:calls.Add('preflight')
            New-TestResult 'PREFLIGHT.P1.SUBSCRIPTION'
            New-DemoResult -CheckId 'PREFLIGHT.T4.CAPABILITY' -Area 'preflight' -Target 'T4' -Status 'Warning' -Message 'westus3 lists neither Burstable size.' -Evidence @{ startSku = 'Standard_D2ds_v5' }
            New-DemoResult -CheckId 'PREFLIGHT.T4.FALLBACK' -Area 'preflight' -Target 'T4' -Status 'Warning' -Message 'The fallback fits both ceilings.' -Evidence @{ startSku = 'Standard_D2ds_v5' }
        }
        $script:note = 'T4 created as General Purpose Standard_D2ds_v5 (2 vCores) because Azure refused the 4-vCore sizes here, so autonomous tuning is off (it needs 4 vCores); about 0.500 USD an hour while running (list price in westus3, Azure Retail Prices API).'
        # 2026-11-09: the template's notice of an automatic size change (DEPLOY.T4.FALLBACK) is the Infrastructure row's note,
        # and the T4 track gets it for T4's row.
        $script:change = New-DemoResult -CheckId 'DEPLOY.T4.FALLBACK' -Area 't4' -Target 'T4' -Status 'Warning' -Message $script:note
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoTemplateDeployment -MockWith {
            $script:calls.Add(('template start={0}' -f (Get-Variable -Name 'T4StartSku' -ValueOnly -ErrorAction SilentlyContinue)))
            [pscustomobject]@{ Succeeded = $true; Results = @((New-TestResult 'DEPLOY.TEMPLATE'), $script:change); Outputs = @{ loaderSettings = @{ sqlVm = @{ role = 'SqlVm' }; host = @{ role = 'ArcHost' } } }; Changes = @(); T3UseFreeLimit = $true; T4Enabled = $true; T4SkuName = 'Standard_D2ds_v5'; T4Note = $script:note }
        }
        $script:t4InTracks = [System.Collections.Generic.List[string]]::new()
        $script:noticeInTracks = @{}
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoDeploymentTrack -MockWith {
            $script:t4InTracks.Add(('{0}:{1}:{2}' -f $Track, [string]$Config['t4SkuName'], [string]$Config['t4SkuSource']))
            $script:noticeInTracks[$Track] = [string]$Context['T4Notice']
            [pscustomobject]@{ Track = $Track; Status = 'Pass'; Steps = @($Step); Timing = [ordered]@{}; ReadyUtc = [ordered]@{}; StartedUtc = ''; EndedUtc = ''; Results = @() }
        }
        Mock -ModuleName DbHubDemo -CommandName Get-DemoT4State -MockWith { [pscustomobject]@{ State = 'Ready'; Names = [pscustomobject]@{ ServerId = '/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-dbhub-demo/providers/Microsoft.DBforPostgreSQL/flexibleServers/pgflex01-abc123' } } }
        Mock -ModuleName DbHubDemo -CommandName Test-DemoT4MetricFlow -MockWith { New-TestResult 'METRICS.T4' }
        $progress = Join-Path -Path $TestDrive -ChildPath ('progress-' + [guid]::NewGuid().ToString('N') + '.json')
        InModuleScope DbHubDemo -Parameters @{ Path = $progress } { Initialize-DemoProgress -Path $Path -Model (New-DemoProgressModel -Catalog (Get-DemoProgressCatalog)) -Confirm:$false }
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $withT4; Path = $progress } { Invoke-DemoParallelDeployment -Config $Config -InProcess -ProgressPath $Path })
        $script:calls | Should -Contain 'template start=Standard_D2ds_v5'
        $script:t4InTracks | Should -Contain 'T1:Standard_D2ds_v5:deployed'
        $script:t4InTracks | Should -Contain 'T4:Standard_D2ds_v5:deployed'
        ($results | Where-Object { $_.checkId -eq 'DEPLOY.STAGE.INFRASTRUCTURE' }).message | Should -BeLike ('The infrastructure is deployed (*). {0}' -f $script:note)
        $script:noticeInTracks['T4'] | Should -Be $script:note
        # The status page's Infrastructure row keeps the whole note.
        $model = Get-Content -LiteralPath $progress -Raw | ConvertFrom-Json -AsHashtable -Depth 20
        $infrastructure = @(foreach ($track in @($model['tracks'])) { foreach ($item in @($track['steps'])) { if ([string]$item['id'] -eq 'Infrastructure') { $item } } })[0]
        $infrastructure['message'] | Should -BeLike ('The infrastructure is deployed (*). {0}' -f $script:note)
        @($results | Where-Object { $_.checkId -eq 'DEPLOY.T4.FALLBACK' }).Count | Should -Be 1
    }

    It 'goes on without T5 when the template left it out, says why on the Infrastructure step and T5''s rows, and gives the tracks the same (review, 2026-11-19)' {
        $withT5 = New-TestConfig -WithT5
        $script:cause = 'Microsoft.DocumentDB/databaseAccounts cosmos01-abc123: ServiceUnavailable: Sorry, we are currently experiencing high demand in West US 3 region'
        $script:leftOut = New-DemoResult -CheckId 'DEPLOY.T5' -Area 't5' -Target 'T5' -Status 'Warning' -Message ('Azure didn''t create T5''s Azure Cosmos DB account ({0}), and nothing else failed, so the template was deployed again without T5.' -f $script:cause) -Evidence @{ leftOut = $true; cause = $script:cause }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoTemplateDeployment -MockWith {
            [pscustomobject]@{ Succeeded = $true; Results = @((New-TestResult 'DEPLOY.TEMPLATE'), $script:leftOut); Outputs = @{ loaderSettings = @{ sqlVm = @{ role = 'SqlVm' }; host = @{ role = 'ArcHost' } } }; Changes = @(); T3UseFreeLimit = $true; T4Enabled = $false; T4SkuName = ''; T4Note = ''; T5Enabled = $false; T5LeftOut = $script:cause }
        }
        $script:t5InTracks = [System.Collections.Generic.List[string]]::new()
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoDeploymentTrack -MockWith {
            $script:t5InTracks.Add(('{0}:{1}:{2}' -f $Track, [bool]$Config['t5Enabled'], [string]$Config['t5LeftOut']))
            $trackResults = switch ($Track) {
                'T1' { @((New-TestResult 'T3.PROPERTY'), (New-TestResult 'TELEMETRY.T1'), (New-TestResult 'TELEMETRY.T3')) }
                'T2' { @((New-TestResult 'T2.ARC.SQLINSTANCE'), (New-TestResult 'T2.ARC.MONITORING'), (New-TestResult 'TELEMETRY.T2')) }
                default { @() }
            }
            [pscustomobject]@{ Track = $Track; Status = 'Pass'; Steps = @($Step); Timing = [ordered]@{}; ReadyUtc = [ordered]@{}; StartedUtc = ''; EndedUtc = ''; Results = $trackResults }
        }
        $progress = Join-Path -Path $TestDrive -ChildPath ('progress-' + [guid]::NewGuid().ToString('N') + '.json')
        InModuleScope DbHubDemo -Parameters @{ Path = $progress } { Initialize-DemoProgress -Path $Path -Model (New-DemoProgressModel -Catalog (Get-DemoProgressCatalog -T5Enabled)) -Confirm:$false }
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $withT5; Path = $progress } { Invoke-DemoParallelDeployment -Config $Config -InProcess -ProgressPath $Path })
        $script:t5InTracks | Should -Contain ('T1:False:{0}' -f $script:cause)
        $script:calls | Should -Contain 'estate T1,T3,T2' -Because 'DONE''s checks leave T5 out'
        $infrastructure = $results | Where-Object { $_.checkId -eq 'DEPLOY.STAGE.INFRASTRUCTURE' }
        $infrastructure.status | Should -Be 'Warning'
        $infrastructure.message | Should -Match 'T5 is left out of this run: Azure didn''t create its account \(DEPLOY\.T5 says why, with the fix\)\.'
        @($results | Where-Object { $_.checkId -eq 'DEPLOY.T5.OFF' }) | Should -BeNullOrEmpty -Because 'the configuration has T5 on'
        $model = Get-Content -LiteralPath $progress -Raw | ConvertFrom-Json -AsHashtable -Depth 20
        $rows = @(foreach ($track in @($model['tracks'])) { foreach ($item in @($track['steps'])) { if ([string]$item['id'] -in 'T5.Checks', 'T5.Telemetry') { $item } } })
        $rows.Count | Should -Be 2
        foreach ($row in $rows) {
            $row['status'] | Should -Be 'Warning'
            $row['message'] | Should -Match 'high demand in West US 3'
        }
    }

    It 'checks T5''s container lifecycle again once the session control is done, when its first check missed the role this run granted, so T5''s row agrees with Control''s (2026-11-19, F14)' {
        # Live (2026-11-19, two new environments): the T5 row said the session control had no role yet, so Run all couldn't
        # start a session, while the Control row said Run all was ready. T5's check had read the role assignments right after
        # the control's Azure part assigned A1, and didn't see it yet.
        $withT5 = New-TestConfig -WithT4 -WithT5
        $script:a1 = 'Pass'
        $script:reads = [System.Collections.Generic.Queue[string]]::new()
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoControlDeployStep -MockWith {
            $script:calls.Add(('control {0}' -f $Part))
            if ($Part -eq 'Azure') {
                New-DemoResult -CheckId 'CONTROL.ROLE.DEFINITION' -Area 'workload' -Target 'subscription' -Status 'Pass' -Message 'The custom role "DbHub Demo Activity Operator" has exactly its approved actions.'
                New-DemoResult -CheckId 'CONTROL.ROLE.A1' -Area 'workload' -Target 'subscription' -Status $script:a1 -Message ('A1: DbHub Demo Activity Operator for id-dbhub-automation at rg-dbhub-demo: {0}.' -f $script:a1)
            }
            else {
                New-DemoResult -CheckId 'CONTROL.FABRIC.NOTEBOOK' -Area 'fabric' -Target 'fabric' -Status 'Pass' -Message 'NB_DatabaseHub_Control is in Fabric.'
            }
        }
        Mock -ModuleName DbHubDemo -CommandName Get-DemoT5Name -MockWith { [pscustomobject]@{ Enabled = $true; AccountId = '/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-dbhub-demo/providers/Microsoft.DocumentDB/databaseAccounts/cosmos01-abc123'; AccountName = 'cosmos01-abc123'; DeploymentId = 'abc123' } }
        Mock -ModuleName DbHubDemo -CommandName Get-DemoT5State -MockWith { [pscustomobject]@{ Names = $null; Exists = $true; State = 'Succeeded'; FreeTier = $false; Account = $null; Error = '' } }
        Mock -ModuleName DbHubDemo -CommandName Test-DemoT5MetricFlow -MockWith { New-TestResult 'METRICS.T5' }
        Mock -ModuleName DbHubDemo -CommandName Complete-DemoInsightsAppManage -MockWith { }
        # What the reads of the session control's role show, one check at a time: right after the grant, then at the end.
        Mock -ModuleName DbHubDemo -CommandName Resolve-DemoT5ContainerLifecycle -MockWith {
            $mode = if ($script:reads.Count -gt 0) { $script:reads.Dequeue() } else { 'Control' }
            $script:calls.Add(('lifecycle {0}' -f $mode))
            [pscustomobject]@{ Lifecycle = 'Session'; Recorded = 'Session'; Changed = $false; Known = $true; Why = $(if ($mode -eq 'NoRole') { 'id-dbhub-automation holds no role at rg-dbhub-demo yet' } else { '' }); RoleName = 'DbHub Demo Activity Operator'; Mode = $mode; AutoDelete = $true; Price = 'Session' }
        }
        $run = {
            $script:calls.Clear()
            $progress = Join-Path -Path $TestDrive -ChildPath ('progress-' + [guid]::NewGuid().ToString('N') + '.json')
            InModuleScope DbHubDemo -Parameters @{ Path = $progress } { Initialize-DemoProgress -Path $Path -Model (New-DemoProgressModel -Catalog (Get-DemoProgressCatalog -T5Enabled)) -Confirm:$false }
            $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $withT5; Path = $progress } { Invoke-DemoParallelDeployment -Config $Config -InProcess -ProgressPath $Path })
            $model = Get-Content -LiteralPath $progress -Raw | ConvertFrom-Json -AsHashtable -Depth 20
            $row = @(foreach ($track in @($model['tracks'])) { foreach ($item in @($track['steps'])) { if ([string]$item['id'] -eq 'T5.Lifecycle') { $item } } })[0]
            [pscustomobject]@{ Lifecycle = @($results | Where-Object { $_.checkId -eq 'DEPLOY.T5.LIFECYCLE' }); Row = $row; Reads = @($script:calls | Where-Object { $_ -like 'lifecycle *' }); Calls = @($script:calls) }
        }

        # This run assigned A1, and the first read didn't see it yet: checked again once the control is done.
        $script:reads.Enqueue('NoRole')
        $granted = & $run
        $granted.Reads | Should -Be @('lifecycle NoRole', 'lifecycle Control')
        [array]::IndexOf($granted.Calls, 'lifecycle Control') | Should -BeGreaterThan ([array]::IndexOf($granted.Calls, 'control Fabric')) -Because 'it checks again once the control is done'
        $granted.Lifecycle.Count | Should -Be 1 -Because 'the end''s result replaces the first'
        $granted.Lifecycle[0].status | Should -Be 'Pass'
        $granted.Lifecycle[0].evidence['mode'] | Should -Be 'Control'
        $granted.Lifecycle[0].evidence['checkedAgain'] | Should -BeTrue
        $granted.Lifecycle[0].evidence['firstMode'] | Should -Be 'NoRole'
        $granted.Row['status'] | Should -Be 'Pass'
        $granted.Row['message'] | Should -Match '^T5''s container exists only during a session: start-demo\.ps1 and Run all create it, .*The session control''s role \("DbHub Demo Activity Operator"\) can create it again'
        $granted.Row['message'] | Should -Not -Match 'no role yet'

        # A Contributor's run, which couldn't assign A1: no role is what holds, so it isn't checked again.
        $script:a1 = 'Warning'
        $script:reads.Enqueue('NoRole')
        $contributor = & $run
        $contributor.Reads | Should -Be @('lifecycle NoRole')
        $contributor.Lifecycle[0].evidence['mode'] | Should -Be 'NoRole'
        $contributor.Row['message'] | Should -Match 'The session control has no role yet \(id-dbhub-automation holds no role at rg-dbhub-demo yet\), so Run all can''t start a session'

        # A first check that found the role: nothing to check again.
        $script:a1 = 'Pass'
        $script:reads.Enqueue('Control')
        $found = & $run
        $found.Reads | Should -Be @('lifecycle Control')
        $found.Lifecycle[0].evidence.Contains('checkedAgain') | Should -BeFalse
    }

    It 'stops the clock only when T4''s estate and metrics passed too, when T4 is on (ADR 0018 as amended)' {
        $withT4 = New-TestConfig -WithT4
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoT4PowerAction -MockWith { New-TestResult 'DEPLOY.T4.START' 'Not selected' }
        $script:t4Metrics = 'Warning'
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoDeploymentTrack -MockWith {
            $trackResults = switch ($Track) {
                'T1' { @((New-TestResult 'T3.PROPERTY'), (New-TestResult 'TELEMETRY.T1'), (New-TestResult 'TELEMETRY.T3')) }
                'T2' { @((New-TestResult 'T2.ARC.SQLINSTANCE'), (New-TestResult 'T2.ARC.MONITORING'), (New-TestResult 'TELEMETRY.T2')) }
                'T4' { @(New-TestResult 'METRICS.T4' $script:t4Metrics) }
                default { @() }
            }
            [pscustomobject]@{ Track = $Track; Status = 'Pass'; Steps = @($Step); Timing = [ordered]@{}; ReadyUtc = [ordered]@{}; StartedUtc = ''; EndedUtc = ''; Results = $trackResults }
        }
        Mock -ModuleName DbHubDemo -CommandName Get-DemoT4State -MockWith { [pscustomobject]@{ State = 'Ready'; Names = [pscustomobject]@{ ServerId = '/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-dbhub-demo/providers/Microsoft.DBforPostgreSQL/flexibleServers/pgflex01-abc123' } } }
        Mock -ModuleName DbHubDemo -CommandName Test-DemoT4MetricFlow -MockWith { $script:calls.Add('gate metrics'); New-TestResult 'METRICS.T4' $script:t4Metrics }
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $withT4 } { Invoke-DemoParallelDeployment -Config $Config -InProcess })
        $script:calls | Should -Contain 'estate T1,T3,T2,T4'
        $script:calls | Should -Contain 'gate metrics'
        ($results | Where-Object { $_.checkId -eq 'DEPLOY.TIMING' }).evidence.clockStopped | Should -BeFalse
        $script:t4Metrics = 'Pass'
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $withT4 } { Invoke-DemoParallelDeployment -Config $Config -InProcess })
        ($results | Where-Object { $_.checkId -eq 'DEPLOY.TIMING' }).evidence.clockStopped | Should -BeTrue
        ($results | Where-Object { $_.checkId -eq 'DEPLOY.TIMING' }).message | Should -Match 'T4''s metrics'
    }

    It 'checks T1''s monitoring plugin on a resumed run whose T1 track finished earlier, before the tracks, and checks it again before DONE''s missing T1 telemetry fails the run (Phase 28 live finding, 2026-10-30)' {
        # Live: the resumed run ended NOT DONE on TELEMETRY.T1, because T1's plugin had stopped after a restart and the T1
        # track, finished in an earlier run, never checked it.
        Mock -ModuleName DbHubDemo -CommandName Get-DemoDeploymentState -MockWith { $state = New-TestState; $state.Stage = 'Monitoring'; $state.TrackT1 = 'Telemetry'; $state.TrackT2 = 'Bootstraps'; $state.TrackFabric = 'Fabric'; $state }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoAz -MockWith { @{ sqlVm = @{ role = 'SqlVm' }; host = @{ role = 'ArcHost' } } }
        Mock -ModuleName DbHubDemo -CommandName Restore-DemoSqlVmMonitoringPlugin -MockWith { $script:calls.Add(('restore {0} {1}' -f $CheckId, $Occasion)); New-TestResult 'DEPLOY.T1.MONITORING' }
        $script:gatePolls = 0
        Mock -ModuleName DbHubDemo -CommandName Test-DemoHubTelemetry -MockWith {
            $script:gatePolls++
            $script:calls.Add('gate telemetry ' + ($Target -join ','))
            foreach ($t in $Target) {
                if ($t -eq 'T1' -and $script:gatePolls -eq 1) {
                    New-DemoResult -CheckId 'TELEMETRY.T1' -Area 'hub' -Target 'T1' -Status 'Fail' -Message 'No performance telemetry from T1 (sqlvm01) in the last 60 minutes.' -Evidence ([ordered]@{ resourceId = '/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-dbhub-demo/providers/Microsoft.Compute/virtualMachines/sqlvm01'; rows = 0 })
                }
                else {
                    New-TestResult ('TELEMETRY.{0}' -f $t)
                }
            }
        }
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -AutoResume })
        $calls = @($script:calls)
        $firstTrack = [array]::FindIndex([string[]]$calls, [System.Predicate[string]] { param($c) $c -like 'track *' })
        $calls[$firstTrack] | Should -Be 'track T2: T2,Telemetry'
        @($calls | Where-Object { $_ -like 'track T1*' }) | Should -BeNullOrEmpty -Because 'T1''s track finished in an earlier run'
        $calls.IndexOf('restore DEPLOY.T1.MONITORING the deployment') | Should -BeLessThan $firstTrack -Because 'the plugin is checked once the VMs run, before the tracks'
        $gate = $calls.IndexOf('gate telemetry T1,T3')
        $gate | Should -BeGreaterThan $firstTrack
        $calls[($gate + 1)..($gate + 2)] | Should -Be @('restore DEPLOY.T1.MONITORING the deployment', 'gate telemetry T1')
        @($results | Where-Object { $_.checkId -eq 'TELEMETRY.T1' -and $_.status -eq 'Fail' }) | Should -BeNullOrEmpty
        ($results | Where-Object { $_.checkId -eq 'DEPLOY.TIMING' }).evidence.clockStopped | Should -BeTrue
        ($results | Where-Object { $_.checkId -eq 'DEPLOY.SUMMARY' }).status | Should -Be 'Pass'
    }

    Context 'with VMs that were stopped (Phase 28 live finding, 2026-10-30)' {
        BeforeEach {
            # A rerun after the nightly auto-shutdown found the VMs deallocated, and its first Run Command failed.
            Mock -ModuleName DbHubDemo -CommandName Request-DemoVmStart -MockWith { $script:calls.Add('request ' + $VmName); $true }
            Mock -ModuleName DbHubDemo -CommandName Invoke-DemoVmPowerAction -MockWith {
                $script:calls.Add(('running {0} requested={1}' -f $VmName, [bool]$PesterBoundParameters['StartRequested']))
                New-DemoResult -CheckId ('START.VM_{0}' -f $VmName.ToUpperInvariant()) -Area 'infra' -Target 'T1' -Status $(if ($VmName -in $script:noStart) { 'Warning' } else { 'Pass' }) -Message ('{0} is running.' -f $VmName)
            }
            $script:noStart = @()
            Mock -ModuleName DbHubDemo -CommandName Invoke-DemoGoldenSourceRelease -MockWith { $script:calls.Add('source release') }
            Mock -ModuleName DbHubDemo -CommandName Restore-DemoSqlVmMonitoringPlugin -MockWith { $script:calls.Add('t1 monitoring'); New-TestResult 'DEPLOY.T1.MONITORING' }
            Mock -ModuleName DbHubDemo -CommandName Invoke-DemoAz -MockWith { @{ sqlVm = @{ role = 'SqlVm' }; host = @{ role = 'ArcHost' } } }
        }

        It 'starts a deallocated VM while preflight runs, has it running before the template and the tracks, and only reads a running one' {
            $script:power = @{ sqlvm01 = 'PowerState/deallocated'; archost01 = 'PowerState/running' }
            $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess })
            $calls = @($script:calls)
            $calls.IndexOf('request sqlvm01') | Should -BeLessThan $calls.IndexOf('preflight') -Because 'it boots while preflight runs'
            $calls.IndexOf('running sqlvm01 requested=True') | Should -BeGreaterThan $calls.IndexOf('preflight')
            $calls.IndexOf('running sqlvm01 requested=True') | Should -BeLessThan $calls.IndexOf('template disk=golden')
            $calls.IndexOf('running sqlvm01 requested=True') | Should -BeLessThan ([array]::FindIndex([string[]]$calls, [System.Predicate[string]] { param($c) $c -like 'track *' }))
            $calls | Should -Not -Contain 'request archost01'
            @($calls | Where-Object { $_ -like 'running archost01*' }) | Should -BeNullOrEmpty -Because 'a running VM is only read'
            $calls | Should -Not -Contain 'source release' -Because 'archost01 wasn''t started'
            $calls | Should -Not -Contain 't1 monitoring' -Because 'T1''s own Monitoring step runs in this run'
            # sqlvm01, which this run started, gets the interim baseline as soon as it runs, and the run waits for it; then
            # archost01, which already ran: all before the template and the tracks (review of PR 16, and its re-review).
            $calls.IndexOf('switch T1,T3,T4=baseline wait=0') | Should -Be ($calls.IndexOf('running sqlvm01 requested=True') + 1)
            $calls.IndexOf('interim T1,T3,T4') | Should -Be ($calls.IndexOf('switch T1,T3,T4=baseline wait=0') + 1)
            $calls.IndexOf('switch T2=baseline wait=0') | Should -Be ($calls.IndexOf('interim T1,T3,T4') + 1)
            $calls.IndexOf('switch T2=baseline wait=0') | Should -BeLessThan $calls.IndexOf('template disk=golden')
            ($results | Where-Object { $_.checkId -eq 'DEPLOY.INTERIM_T1' }).status | Should -Be 'Pass'
            ($results | Where-Object { $_.checkId -eq 'DEPLOY.VMSTART' }).status | Should -Be 'Pass'
            ($results | Where-Object { $_.checkId -eq 'DEPLOY.SUMMARY' }).status | Should -Be 'Pass'
        }

        It 'starts them before any Run Command when it resumes, with the golden source''s guest and T1''s monitoring plugin' {
            Mock -ModuleName DbHubDemo -CommandName Get-DemoDeploymentState -MockWith { $state = New-TestState; $state.Stage = 'Infrastructure'; $state.TrackT1 = 'Monitoring'; $state.TrackT2 = 'T2'; $state }
            $script:power = @{ sqlvm01 = 'PowerState/deallocated'; archost01 = 'PowerState/deallocated' }
            $null = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -AutoResume })
            $calls = @($script:calls)
            $calls | Should -Not -Contain 'preflight'
            $firstTrack = [array]::FindIndex([string[]]$calls, [System.Predicate[string]] { param($c) $c -like 'track *' })
            $firstTrack | Should -BeGreaterThan 0
            foreach ($expected in 'request sqlvm01', 'request archost01', 'running sqlvm01 requested=True', 'running archost01 requested=True', 'source release', 't1 monitoring') {
                $calls.IndexOf($expected) | Should -BeGreaterOrEqual 0 -Because $expected
                $calls.IndexOf($expected) | Should -BeLessThan $firstTrack -Because ('{0} comes before any track runs a Run Command' -f $expected)
            }
            $calls | Should -Contain 'track T1: Telemetry'
        }

        It 'stops with DEPLOY.VMSTART and the next action when a VM doesn''t start, before the template and the tracks' {
            $script:power = @{ sqlvm01 = 'PowerState/deallocated'; archost01 = 'PowerState/deallocated' }
            $script:noStart = @('archost01')
            $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess })
            $vmStart = $results | Where-Object { $_.checkId -eq 'DEPLOY.VMSTART' }
            $vmStart.status | Should -Be 'Fail'
            $vmStart.message | Should -Match 'archost01 isn''t running'
            $vmStart.remediation | Should -Match ([regex]::Escape('./scripts/deploy.ps1 again'))
            Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoTemplateDeployment -Times 0 -Exactly
            Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoDeploymentTrack -Times 0 -Exactly
        }

        It 'starts a stopped T4 with the VMs, waits for it before the template, and doesn''t start it a second time' {
            $withT4 = New-TestConfig -WithT4
            Mock -ModuleName DbHubDemo -CommandName Invoke-DemoT4PowerAction -MockWith {
                $script:calls.Add(('t4 start wait={0} requested={1}' -f $PesterBoundParameters['WaitMinutes'], [bool]$PesterBoundParameters['Requested']))
                $after = if ([int]$PesterBoundParameters['WaitMinutes'] -gt 0) { 'Ready' } else { 'Starting' }
                New-DemoResult -CheckId 'DEPLOY.T4.START' -Area 'infra' -Target 'T4' -Status 'Pass' -Message ('T4 is {0}.' -f $after) -Evidence ([ordered]@{ stateBefore = 'Stopped'; stateAfter = $after })
            }
            $null = @(InModuleScope DbHubDemo -Parameters @{ Config = $withT4 } { Invoke-DemoParallelDeployment -Config $Config -InProcess })
            $calls = @($script:calls)
            $calls.IndexOf('t4 start wait=0 requested=False') | Should -BeLessThan $calls.IndexOf('preflight')
            $calls.IndexOf('t4 start wait=15 requested=True') | Should -BeLessThan $calls.IndexOf('template disk=golden')
            @($calls | Where-Object { $_ -like 't4 start*' }).Count | Should -Be 2 -Because 'the template''s own start finds it started'
        }

        It 'starts nothing, and reads nothing, on a first deployment, and records the VMs it creates once the template succeeded, which bill from then on (Phase 28)' {
            Mock -ModuleName DbHubDemo -CommandName Get-DemoDeploymentState -MockWith { $state = New-TestState; $state.Exists = $false; $state }
            Mock -ModuleName DbHubDemo -CommandName Add-DemoProgressStartedVm -MockWith { $script:calls.Add('billing ' + (@($PesterBoundParameters['Name']) -join ',')) }
            $null = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess })
            Should -Invoke -ModuleName DbHubDemo -CommandName Get-DemoVmPowerState -Times 0 -Exactly
            $script:calls | Should -Not -Contain 'request sqlvm01'
            $calls = @($script:calls)
            @($calls | Where-Object { $_ -like 'billing*' }) | Should -Be @('billing sqlvm01,archost01,T4')
            $calls.IndexOf('billing sqlvm01,archost01,T4') | Should -BeGreaterThan ([array]::FindIndex([string[]]$calls, [System.Predicate[string]] { param($c) $c -like 'template*' })) -Because 'only a template that succeeded created them'
            $calls.IndexOf('billing sqlvm01,archost01,T4') | Should -BeLessThan ([array]::FindIndex([string[]]$calls, [System.Predicate[string]] { param($c) $c -like 'track *' })) -Because 'a stop during the tracks still leaves the VMs it created'
        }

        It 'records T4 for a first deployment only when the template deployed it: the Burstable fallback can leave it out (Phase 28 review)' {
            # Reviewer, 2026-10-30: a NOT DONE first run said both "T4 isn't deployed" and "Running and billing: ... and T4".
            $withT4 = New-TestConfig -WithT4
            $script:t4Deployed = $false
            Mock -ModuleName DbHubDemo -CommandName Get-DemoDeploymentState -MockWith { $state = New-TestState; $state.Exists = $false; $state }
            Mock -ModuleName DbHubDemo -CommandName Add-DemoProgressStartedVm -MockWith { $script:calls.Add('billing ' + (@($PesterBoundParameters['Name']) -join ',')) }
            Mock -ModuleName DbHubDemo -CommandName Invoke-DemoT4PowerAction -MockWith { New-DemoResult -CheckId 'DEPLOY.T4.START' -Area 'infra' -Target 'T4' -Status 'Not selected' -Message 'T4 doesn''t exist yet.' }
            Mock -ModuleName DbHubDemo -CommandName Invoke-DemoTemplateDeployment -MockWith {
                $script:calls.Add('template')
                [pscustomobject]@{ Succeeded = $true; Results = @(New-TestResult 'DEPLOY.TEMPLATE'); Outputs = @{ loaderSettings = @{ sqlVm = @{ role = 'SqlVm' }; host = @{ role = 'ArcHost' } } }; Changes = @(); T3UseFreeLimit = $true; T4Enabled = $script:t4Deployed; T4SkuName = '' }
            }
            $null = @(InModuleScope DbHubDemo -Parameters @{ Config = $withT4 } { Invoke-DemoParallelDeployment -Config $Config -InProcess })
            @($script:calls | Where-Object { $_ -like 'billing*' }) | Should -Be @('billing sqlvm01,archost01') -Because 'the fallback ended without T4'

            $script:calls.Clear()
            $script:t4Deployed = $true
            $null = @(InModuleScope DbHubDemo -Parameters @{ Config = $withT4 } { Invoke-DemoParallelDeployment -Config $Config -InProcess })
            @($script:calls | Where-Object { $_ -like 'billing*' }) | Should -Be @('billing sqlvm01,archost01,T4')
        }

        It 'records nothing as billing when a first deployment''s template fails, because it created nothing (Phase 28 review)' {
            # Reviewer, 2026-10-30: a template that failed validation said sqlvm01, archost01, and T4 were billing.
            Mock -ModuleName DbHubDemo -CommandName Get-DemoDeploymentState -MockWith { $state = New-TestState; $state.Exists = $false; $state }
            Mock -ModuleName DbHubDemo -CommandName Add-DemoProgressStartedVm -MockWith { $script:calls.Add('billing ' + (@($PesterBoundParameters['Name']) -join ',')) }
            Mock -ModuleName DbHubDemo -CommandName Invoke-DemoTemplateDeployment -MockWith {
                $script:calls.Add('template')
                [pscustomobject]@{ Succeeded = $false; Results = @(New-TestResult 'DEPLOY.TEMPLATE' 'Fail'); Outputs = @{}; Changes = @(); T3UseFreeLimit = $true }
            }
            $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess })
            ($results | Where-Object { $_.checkId -eq 'DEPLOY.TEMPLATE' }).status | Should -Be 'Fail'
            @($script:calls | Where-Object { $_ -like 'billing*' }) | Should -BeNullOrEmpty
            @(InModuleScope DbHubDemo -Parameters @{ Results = $results } { Get-DemoStartedVm -Result $Results }) | Should -BeNullOrEmpty
        }

        It 'says what it started keeps running when preflight then fails' {
            $script:power = @{ sqlvm01 = 'PowerState/deallocated'; archost01 = 'PowerState/running' }
            Mock -ModuleName DbHubDemo -CommandName Invoke-DemoPreflight -MockWith { New-TestResult 'PREFLIGHT.P3.QUOTA' 'Fail' }
            $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess })
            $warning = $results | Where-Object { $_.checkId -eq 'DEPLOY.VMSTART' }
            $warning.status | Should -Be 'Warning'
            $warning.message | Should -Match 'This run started sqlvm01 while preflight ran; it keeps running until \./scripts/stop-demo\.ps1'
            @($warning.evidence.vms) | Should -Be @('sqlvm01')
            @($warning.evidence.started) | Should -Be @('sqlvm01') -Because 'the ending names what bills (Phase 28)'
            Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoTemplateDeployment -Times 0 -Exactly
        }
    }

    Context 'with track processes (ADR 0018)' {
        BeforeEach {
            $script:received = @{}
            $script:handoffSeen = $null
            $script:handoffDir = ''
            $script:trackStatus = 'Pass'
            Mock -ModuleName DbHubDemo -CommandName Start-Sleep -MockWith { }
            Mock -ModuleName DbHubDemo -CommandName Start-DemoArtifactBuildJob -MockWith {
                $script:calls.Add('build')
                $value = [pscustomobject]@{ Bundle = [pscustomobject]@{ Path = 'bundle.zip'; Sha256 = ('c' * 64); SizeBytes = 10 }; Runner = $null; Error = '' }
                [System.IO.File]::WriteAllText((Join-Path -Path $HandoffPath -ChildPath 'artifacts.xml'), [System.Management.Automation.PSSerializer]::Serialize($value, 5))
                Start-ThreadJob -Name 'dbhub-build-artifacts' -ScriptBlock { }
            }
            Mock -ModuleName DbHubDemo -CommandName Start-DemoDeploymentTrackJob -MockWith {
                $script:calls.Add(('job {0} delay={1} earlyT2={2} bundle={3}' -f $Track, $DelaySeconds, [bool]$Context['EarlyT2'], $Context.Contains('Bundle')))
                $script:handoffDir = [string]$Context['HandoffPath']
                Start-ThreadJob -Name ('dbhub-track-{0}' -f $Track) -ScriptBlock { }
            }
            Mock -ModuleName DbHubDemo -CommandName Invoke-DemoTemplateDeployment -MockWith {
                $script:calls.Add(('template handoff={0}' -f (Test-Path -LiteralPath (Join-Path -Path $script:handoffDir -ChildPath 'infrastructure.xml'))))
                [pscustomobject]@{ Succeeded = $script:templateSucceeds; Results = @(New-TestResult 'DEPLOY.TEMPLATE' $(if ($script:templateSucceeds) { 'Pass' } else { 'Fail' })); Outputs = @{ loaderSettings = @{ sqlVm = @{ role = 'SqlVm' }; host = @{ role = 'ArcHost' } } }; Changes = @(); T3UseFreeLimit = $true }
            }
            $script:templateSucceeds = $true
            Mock -ModuleName DbHubDemo -CommandName Receive-DemoDeploymentTrackOutput -MockWith {
                $track = $Job.Name -replace '^dbhub-track-', ''
                if ($script:received.ContainsKey($track)) {
                    return [pscustomobject]@{ Results = @(); Summary = $null }
                }
                $script:received[$track] = $true
                $file = Join-Path -Path $script:handoffDir -ChildPath 'infrastructure.xml'
                if ($null -eq $script:handoffSeen -and (Test-Path -LiteralPath $file)) {
                    $script:handoffSeen = [System.Management.Automation.PSSerializer]::Deserialize([System.IO.File]::ReadAllText($file))
                }
                $trackResults = switch ($track) {
                    'T1' { @((New-TestResult 'T3.PROPERTY'), (New-TestResult 'TELEMETRY.T1'), (New-TestResult 'TELEMETRY.T3')) }
                    'T2' { @((New-TestResult 'DEPLOY.T2.RESTORE'), (New-TestResult 'T2.ARC.SQLINSTANCE'), (New-TestResult 'T2.ARC.MONITORING'), (New-TestResult 'TELEMETRY.T2')) }
                    default { @(New-TestResult 'FABRIC.IMPORT.NB_DATABASEHUB_DEPLOYMENT') }
                }
                $status = if ($track -eq 'T2' -or $script:trackStatus -eq 'Pass') { $script:trackStatus } else { 'Stopped' }
                [pscustomobject]@{ Results = $trackResults; Summary = [pscustomobject]@{ Track = $track; Status = $status; Steps = @(); Timing = [ordered]@{ Restore = 600 }; ReadyUtc = [ordered]@{}; StartedUtc = ''; FirstStepUtc = ''; EndedUtc = ''; Early = @() } }
            }
        }

        It 'builds the artifacts and starts the track processes before the template, then hands them its result' {
            $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config })
            $order = @($script:calls | Where-Object { $_ -match '^(build|preflight|job|template)' })
            $order | Should -Be @('build', 'preflight', 'job T1 delay=0 earlyT2=True bundle=False', 'job T2 delay=5 earlyT2=True bundle=False', 'job T4 delay=10 earlyT2=True bundle=False', 'job Fabric delay=15 earlyT2=True bundle=False', 'template handoff=False')
            $script:handoffSeen.Succeeded | Should -BeTrue
            $script:handoffSeen.LoaderSettings['host']['role'] | Should -Be 'ArcHost'
            $script:handoffSeen.T3UseFreeLimit | Should -BeTrue
            ($results | Where-Object { $_.checkId -eq 'DEPLOY.TRACK.T2' }).status | Should -Be 'Pass'
            ($results | Where-Object { $_.checkId -eq 'DEPLOY.ARTIFACTS.BUILD' }) | Should -BeNullOrEmpty
            ($results | Where-Object { $_.checkId -eq 'DEPLOY.TIMING' }).evidence.tracks['T2'].Contains('firstStepUtc') | Should -BeTrue
            # The run's private handoff directory is gone afterwards.
            Test-Path -LiteralPath $script:handoffDir | Should -BeFalse
            Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoDeploymentTrack -Times 0 -Exactly
        }

        It 'hands a failed template to the track processes and reports what they finished before it' {
            $script:templateSucceeds = $false
            $script:trackStatus = 'Stopped'
            $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config })
            ($results | Where-Object { $_.checkId -eq 'DEPLOY.STAGE.INFRASTRUCTURE' }).status | Should -Be 'Fail'
            $script:handoffSeen.Succeeded | Should -BeFalse
            ($results | Where-Object { $_.checkId -eq 'DEPLOY.T2.RESTORE' }).status | Should -Be 'Pass'
            $results | Where-Object { $_.checkId -eq 'DEPLOY.SUMMARY' } | Should -BeNullOrEmpty
            Test-Path -LiteralPath $script:handoffDir | Should -BeFalse
        }

        It 'starts no track process and builds nothing when preflight fails' {
            Mock -ModuleName DbHubDemo -CommandName Invoke-DemoPreflight -MockWith { New-TestResult 'PREFLIGHT.P3.QUOTA' 'Fail' }
            $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config })
            ($results | Where-Object { $_.checkId -eq 'DEPLOY.STAGE.PREFLIGHT' }).status | Should -Be 'Fail'
            Should -Invoke -ModuleName DbHubDemo -CommandName Start-DemoDeploymentTrackJob -Times 0 -Exactly
            Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoTemplateDeployment -Times 0 -Exactly
        }

        It 'gives DEPLOY.ARTIFACTS.BUILD the .NET SDK check''s diagnosis and fix when the build failed on the SDK, and preflight -SkipRunner (2026-11-09 live finding)' {
            Mock -ModuleName DbHubDemo -CommandName Start-DemoArtifactBuildJob -MockWith {
                $script:calls.Add('build')
                $value = [pscustomobject]@{ Bundle = $null; Runner = $null; Error = 'dotnet publish failed with exit code -2147450725: The command could not be loaded, possibly because: * You intended to execute a .NET SDK command: A compatible .NET SDK was ...' }
                [System.IO.File]::WriteAllText((Join-Path -Path $HandoffPath -ChildPath 'artifacts.xml'), [System.Management.Automation.PSSerializer]::Serialize($value, 5))
                Start-ThreadJob -Name 'dbhub-build-artifacts' -ScriptBlock { }
            }
            Mock -ModuleName DbHubDemo -CommandName Get-DemoDotNetSdkStatus -MockWith {
                [pscustomobject]@{ Ok = $false; Message = 'The dotnet first on PATH, C:\Program Files\dotnet\dotnet.exe, has no .NET SDK, only runtimes.'; Fix = 'Install the .NET SDK 10.0.403 or later: winget install Microsoft.DotNet.SDK.10.' }
            }
            $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config })
            $build = $results | Where-Object { $_.checkId -eq 'DEPLOY.ARTIFACTS.BUILD' }
            $build.status | Should -Be 'Fail'
            $build.remediation | Should -BeExactly 'The dotnet first on PATH, C:\Program Files\dotnet\dotnet.exe, has no .NET SDK, only runtimes. Install the .NET SDK 10.0.403 or later: winget install Microsoft.DotNet.SDK.10.'
            Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoPreflight -Times 1 -Exactly -ParameterFilter { -not $SkipRunner }

            $script:received = @{}
            $null = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -SkipRunner })
            Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoPreflight -Times 1 -Exactly -ParameterFilter { [bool]$SkipRunner }
        }

        It 'doesn''t start an early T2 restore when the T2 source isn''t a new golden host' {
            $script:source = 'build'
            InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config } | Out-Null
            $script:calls | Should -Contain 'job T2 delay=5 earlyT2=False bundle=False'
        }

        It 'stops the track processes within seconds when deploy.ps1 is stopped, after telling them to skip their slow cleanups (Phase 28 live finding)' {
            # Live, Ctrl+C at the guided stop seemed to do nothing: this finally block waited for the T2 track's cleanup.
            $script:t2Job = $null
            Mock -ModuleName DbHubDemo -CommandName Start-DemoDeploymentTrackJob -MockWith {
                $script:handoffDir = [string]$Context['HandoffPath']
                if ($Track -ne 'T2') {
                    return (Start-ThreadJob -Name ('dbhub-track-{0}' -f $Track) -ScriptBlock { })
                }
                # The T2 track at the guided stop: its cleanup takes minutes unless deploy.ps1 left the cancel marker.
                $guidedStopTrack = {
                    param([string] $Marker, [System.Threading.ManualResetEventSlim] $Running)
                    try {
                        $Running.Set()
                        Start-Sleep -Seconds 120
                    }
                    finally {
                        if (-not (Test-Path -LiteralPath $Marker)) {
                            [System.Threading.Thread]::Sleep(30000)
                        }
                    }
                }
                $running = [System.Threading.ManualResetEventSlim]::new($false)
                $script:t2Job = Start-ThreadJob -Name 'dbhub-track-T2' -ArgumentList (Join-Path -Path $script:handoffDir -ChildPath 'cancel.xml'), $running -ScriptBlock $guidedStopTrack
                # A thread job stopped before its script starts ends Failed, not Stopped (CI on ubuntu-latest, 2026-10-30, a
                # 260 ms run): the T2 track is well inside its work at the guided stop, so this waits until the job is too.
                $null = $running.Wait(15000)
                return $script:t2Job
            }
            # Ctrl+C, as the wait for the tracks notices it.
            Mock -ModuleName DbHubDemo -CommandName Test-DemoRunCancelled -MockWith { $true }
            $watch = [System.Diagnostics.Stopwatch]::StartNew()
            try {
                { InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config } } | Should -Throw -ExceptionType ([System.OperationCanceledException])
                $watch.Elapsed.TotalSeconds | Should -BeLessThan 10
                $script:t2Job.State | Should -Be 'Stopped' -Because 'the cancel marker came first, so it skipped its cleanup and ended by itself'
                Test-Path -LiteralPath $script:handoffDir | Should -BeFalse
            }
            finally {
                if ($null -ne $script:t2Job) {
                    $null = Wait-Job -Job $script:t2Job -Timeout 40
                    Remove-Job -Job $script:t2Job -Force -ErrorAction SilentlyContinue
                }
            }
        }

        It 'checks T1''s monitoring plugin in its own process beside the tracks when T1''s track finished earlier, and collects its result (Phase 28 live finding, 2026-10-30)' {
            Mock -ModuleName DbHubDemo -CommandName Get-DemoDeploymentState -MockWith { $state = New-TestState; $state.Stage = 'Monitoring'; $state.TrackT1 = 'Telemetry'; $state.TrackT2 = 'Bootstraps'; $state.TrackFabric = 'Fabric'; $state }
            Mock -ModuleName DbHubDemo -CommandName Start-DemoT1MonitoringJob -MockWith {
                $script:calls.Add(('monitoring job occasion={0} handoff={1}' -f $Occasion, [bool]$HandoffPath))
                Start-ThreadJob -Name 'dbhub-t1-monitoring' -ScriptBlock { }
            }
            Mock -ModuleName DbHubDemo -CommandName Receive-DemoDeploymentTrackOutput -ParameterFilter { $Job.Name -eq 'dbhub-t1-monitoring' } -MockWith {
                [pscustomobject]@{ Results = @(New-TestResult 'DEPLOY.T1.MONITORING'); Summary = $null }
            }
            Mock -ModuleName DbHubDemo -CommandName Invoke-DemoT1MonitoringCheck -MockWith { throw 'the check runs in its own process, so the guided stop''s prompt never waits for it' }
            $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -AutoResume })
            $calls = @($script:calls)
            $calls | Should -Contain 'monitoring job occasion=the deployment handoff=True'
            $calls.IndexOf('monitoring job occasion=the deployment handoff=True') | Should -BeGreaterThan $calls.IndexOf('job T2 delay=0 earlyT2=False bundle=False') -Because 'the tracks start first'
            @($results | Where-Object { $_.checkId -eq 'DEPLOY.T1.MONITORING' }).status | Should -Be @('Pass')
            Should -Invoke -ModuleName DbHubDemo -CommandName Start-DemoT1MonitoringJob -Times 1 -Exactly
            Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoT1MonitoringCheck -Times 0 -Exactly
        }

        It 'runs the policy inventory alongside the deployment only with networkMode private, and its results replace preflight''s placeholders (Phase 28; review finding 7)' {
            $private = New-TestConfig
            $private['networkMode'] = 'private'
            Mock -ModuleName DbHubDemo -CommandName Invoke-DemoPreflight -MockWith {
                $script:calls.Add(('preflight defer={0}' -f [bool]$DeferPolicyInventory))
                New-TestResult 'PREFLIGHT.P1.SUBSCRIPTION'
                New-DemoResult -CheckId 'PREFLIGHT.POLICY.INVENTORY' -Area 'preflight' -Target 'subscription' -Status 'Not selected' -Message 'Deferred.' -Evidence @{ deferred = $true }
                New-DemoResult -CheckId 'PREFLIGHT.POLICY.SQLPUBLIC' -Area 'preflight' -Target 'subscription' -Status 'Not selected' -Message 'Deferred.' -Evidence @{ effectiveNetworkMode = 'private'; deferred = $true }
            }
            Mock -ModuleName DbHubDemo -CommandName Start-DemoPolicyInventoryJob -MockWith { $script:calls.Add('policy job'); Start-ThreadJob -Name 'dbhub-policy-inventory' -ScriptBlock { } }
            Mock -ModuleName DbHubDemo -CommandName Receive-DemoDeploymentTrackOutput -ParameterFilter { $Job.Name -eq 'dbhub-policy-inventory' } -MockWith {
                [pscustomobject]@{ Results = @((New-TestResult 'PREFLIGHT.POLICY.INVENTORY'), (New-TestResult 'PREFLIGHT.POLICY.SQLPUBLIC')); Summary = $null }
            }
            $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $private } { Invoke-DemoParallelDeployment -Config $Config })
            $script:calls | Should -Contain 'preflight defer=True'
            $script:calls | Should -Contain 'policy job'
            @($results | Where-Object { $_.checkId -eq 'PREFLIGHT.POLICY.INVENTORY' }).status | Should -Be @('Pass')
            @($results | Where-Object { $_.checkId -eq 'PREFLIGHT.POLICY.SQLPUBLIC' }).status | Should -Be @('Pass')

            # networkMode public keeps the inventory in preflight: a Modify policy that turns SQL public access off, which
            # the what-if doesn't catch, must stop the run before anything is created. auto needs it too.
            foreach ($mode in 'public', 'auto') {
                $script:calls.Clear()
                $script:received = @{}
                $other = New-TestConfig
                $other['networkMode'] = $mode
                InModuleScope DbHubDemo -Parameters @{ Config = $other } { Invoke-DemoParallelDeployment -Config $Config } | Out-Null
                $script:calls | Should -Contain 'preflight defer=False' -Because $mode
                $script:calls | Should -Not -Contain 'policy job'
            }
        }

        It 'prompts nobody, even when an older run''s progress model says a guided stop is ready (the guided stop is retired, 2026-11-09)' {
            $script:contexts = @{}
            Mock -ModuleName DbHubDemo -CommandName Start-DemoDeploymentTrackJob -MockWith {
                $script:contexts[$Track] = $Context
                $script:handoffDir = [string]$Context['HandoffPath']
                Start-ThreadJob -Name ('dbhub-track-{0}' -f $Track) -ScriptBlock { }
            }
            $progress = Join-Path -Path $TestDrive -ChildPath ('progress-' + [guid]::NewGuid().ToString('N') + '.json')
            InModuleScope DbHubDemo -Parameters @{ Path = $progress } {
                $model = New-DemoProgressModel -Catalog (Get-DemoProgressCatalog)
                $model.Contains('guidedStop') | Should -BeFalse
                $model['guidedStop'] = [ordered]@{ state = 'Ready'; url = 'https://portal.azure.com/#resource/x'; deadlineAt = (Get-DemoUnixTime -Value ([DateTime]::UtcNow.AddMinutes(45))) }
                Initialize-DemoProgress -Path $Path -Model $model -Confirm:$false
            }
            $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config; Path = $progress } { Invoke-DemoParallelDeployment -Config $Config -WaitForT2 -ProgressPath $Path })
            $script:contexts['T2'].Contains('PromptInParent') | Should -BeFalse
            $results | Where-Object { $_.checkId -in 'DEPLOY.T2.HOSTPASSWORD', 'DEPLOY.T2.GUIDEDSTOP' } | Should -BeNullOrEmpty
        }
    }
}

Describe 'deploy.ps1 -WhatIf: the subscription guard keeps its context for preflight (2026-11-30)' {
    # Live, on a stopped demo: under deploy.ps1 -WhatIf, the guard's Set-DemoValidatedAzContext honored the run's inherited
    # -WhatIf and kept no context, so P6's Microsoft Graph read got no token and preflight's what-if, which is no read, was
    # refused. The real guard runs here, as a service principal (no Graph read), with the Azure CLI's answers mocked.
    BeforeEach {
        $config = New-TestConfig
        $script:guardAppId = 'cccccccc-1111-2222-3333-444444444444'
        $config['azureAccount'] = $script:guardAppId
        $script:contextAtPreflight = [System.Collections.Generic.List[bool]]::new()
        $script:recordedState = [System.Collections.Generic.List[string]]::new()
        Mock -ModuleName DbHubDemo -CommandName Write-DemoLog -MockWith { }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoAzCli -MockWith {
            $joined = $ArgumentList -join ' '
            $answer = { param([string] $Text) [pscustomobject]@{ ExitCode = 0; StdOut = $Text; StdErr = '' } }
            if ($joined -like 'account show*') {
                return (& $answer (@{ id = '11111111-2222-3333-4444-555555555555'; tenantId = '66666666-7777-8888-9999-000000000000'; user = @{ name = $script:guardAppId; type = 'servicePrincipal' } } | ConvertTo-Json))
            }
            if ($joined -like 'group list*') {
                return (& $answer '[]')
            }
            if ($joined -like 'rest --method get --url https://management.azure.com/subscriptions/*') {
                return (& $answer (@{ subscriptionId = '11111111-2222-3333-4444-555555555555'; tenantId = '66666666-7777-8888-9999-000000000000' } | ConvertTo-Json))
            }
            if ($joined -like 'account get-access-token*') {
                $claims = [ordered]@{ tid = '66666666-7777-8888-9999-000000000000'; oid = '88888888-8888-8888-8888-888888888888'; appid = $script:guardAppId; idtyp = 'app'; exp = 4102444800 }
                return (ConvertTo-GuardTestTokenResult -Token ('tok{0}.{1}.sig' -f [guid]::NewGuid().ToString('N'), (ConvertTo-GuardTestBase64Url ($claims | ConvertTo-Json -Compress))))
            }
            throw "Unexpected az call: $joined"
        }
        Mock -ModuleName DbHubDemo -CommandName Get-DemoDeploymentState -MockWith { New-TestState }
        Mock -ModuleName DbHubDemo -CommandName Set-DemoDeploymentState -MockWith { $script:recordedState.Add((@($Value.Keys) -join ',')) }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoPreflight -MockWith {
            $script:contextAtPreflight.Add($null -ne (& (Get-Module -Name DbHubDemo) { Get-DemoValidatedAzContext -SubscriptionId '11111111-2222-3333-4444-555555555555' }))
            New-TestResult 'PREFLIGHT.P1.SUBSCRIPTION'
        }
        Mock -ModuleName DbHubDemo -CommandName Resolve-DemoT2Source -MockWith { [pscustomobject]@{ Source = 'image'; SnapshotId = ''; SnapshotName = ''; AttachExisting = $false; Result = (New-TestResult 'PREFLIGHT.T2.SOURCE') } }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoTemplateDeployment -MockWith { [pscustomobject]@{ Succeeded = $true; Results = @(New-TestResult 'DEPLOY.TEMPLATE.WHATIF'); Outputs = @{}; Changes = @(); T3UseFreeLimit = $true } }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoHistorySnapshotStep -MockWith { New-TestResult 'DEPLOY.FABRIC.HISTORY' 'Not selected' }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoKeptValueEndStep -MockWith { New-TestResult 'DEPLOY.FABRIC.KEPTVALUE.END' 'Not selected' }
        # From a clean slate: a context kept before would hide a guard that keeps none (under -WhatIf, its own clearing
        # is skipped too).
        InModuleScope DbHubDemo { Clear-DemoValidatedAzContext }
    }

    AfterEach {
        # The file's own context again, for the tests after these.
        Initialize-GuardTestContext
    }

    It 'gives preflight the context, and records nothing, in the <Path> path' -ForEach @(@{ Path = 'parallel' }, @{ Path = 'sequential' }) {
        $results = if ($Path -eq 'parallel') {
            @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoParallelDeployment -Config $Config -InProcess -WhatIf })
        }
        else {
            @(Invoke-DemoDeployment -Config $config -WhatIf)
        }
        ($results | Where-Object { $_.checkId -eq 'PREFLIGHT.GUARD.CONTEXT' }).status | Should -Be 'Pass'
        @($script:contextAtPreflight) | Should -Be @($true) -Because 'P6 reads Microsoft Graph with a token, and the what-if is no read, so both need the context'
        Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoTemplateDeployment -Times 1 -Exactly -ParameterFilter { $Action -eq 'WhatIf' }
        $script:recordedState | Should -BeNullOrEmpty -Because 'a what-if records nothing'
    }
}

Describe 'Track handoff helpers' {
    BeforeEach {
        $config = New-TestConfig
        $script:handoffDir = Join-Path -Path $TestDrive -ChildPath ('handoff-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $script:handoffDir | Out-Null
        Mock -ModuleName DbHubDemo -CommandName Start-Sleep -MockWith { }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoAzCli -MockWith { throw 'unexpected Azure CLI call' }
    }

    It 'round-trips a value through the handoff directory, nested settings included, and leaves no temporary file' {
        $value = [pscustomobject]@{ Succeeded = $true; LoaderSettings = @{ sqlVm = @{ role = 'SqlVm'; t3 = @{ serverName = 'azuresql01-abc123' } } }; T3UseFreeLimit = $false; Message = '' }
        InModuleScope DbHubDemo -Parameters @{ Path = $script:handoffDir; Value = $value } { Write-DemoTrackHandoff -Path $Path -Name 'infrastructure' -Value $Value -Confirm:$false }
        $read = InModuleScope DbHubDemo -Parameters @{ Path = $script:handoffDir } { Read-DemoTrackHandoff -Path $Path -Name 'infrastructure' }
        $read.Succeeded | Should -BeTrue
        $read.T3UseFreeLimit | Should -BeFalse
        $read.LoaderSettings['sqlVm']['t3']['serverName'] | Should -Be 'azuresql01-abc123'
        @(Get-ChildItem -LiteralPath $script:handoffDir -Name) | Should -Be @('infrastructure.xml')
    }

    It 'returns nothing for a value that isn''t there yet, after its timeout' {
        InModuleScope DbHubDemo -Parameters @{ Path = $script:handoffDir } { Read-DemoTrackHandoff -Path $Path -Name 'artifacts' -TimeoutSeconds 0 } | Should -BeNullOrEmpty
    }

    It 'waits for the probe or the handoff, whichever comes first' {
        $script:probes = 0
        $probe = { $script:probes++; $script:probes -ge 2 }
        $ready = InModuleScope DbHubDemo -Parameters @{ Path = $script:handoffDir; Probe = $probe } { Wait-DemoTrackEarlyStart -HandoffPath $Path -Probe $Probe -ProbeSeconds 1 -TimeoutMinutes 1 }
        $ready | Should -Be 'Ready'
        $script:probes | Should -Be 2
        [System.IO.File]::WriteAllText((Join-Path -Path $script:handoffDir -ChildPath 'infrastructure.xml'), [System.Management.Automation.PSSerializer]::Serialize([pscustomobject]@{ Succeeded = $true }, 2))
        InModuleScope DbHubDemo -Parameters @{ Path = $script:handoffDir } { Wait-DemoTrackEarlyStart -HandoffPath $Path -Probe { throw 'the handoff comes first' } } | Should -Be 'Handoff'
    }

    It 'takes a VM''s nested deployment as done only when it succeeded in this run' {
        $script:deployment = $null
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoAz -MockWith { $script:deployArguments = $ArgumentList; $script:deployment }
        $notBefore = [DateTime]::UtcNow.AddMinutes(-2)
        $check = { InModuleScope DbHubDemo -Parameters @{ Config = $config; NotBefore = $notBefore } { Test-DemoTrackDeploymentDone -Config $Config -Name 'archost01' -NotBeforeUtc $NotBefore } }
        & $check | Should -BeFalse
        $script:deployment = [pscustomobject]@{ state = 'Running'; timestamp = [DateTime]::UtcNow.ToString('o') }
        & $check | Should -BeFalse
        $script:deployment = [pscustomobject]@{ state = 'Succeeded'; timestamp = [DateTime]::UtcNow.AddHours(-20).ToString('o') }
        & $check | Should -BeFalse
        $script:deployment = [pscustomobject]@{ state = 'Succeeded'; timestamp = [DateTime]::UtcNow.ToString('o') }
        & $check | Should -BeTrue
        $script:deployArguments[0..3] | Should -Be @('deployment', 'group', 'show', '--resource-group')
        $script:deployArguments | Should -Contain 'archost01'
    }
}
