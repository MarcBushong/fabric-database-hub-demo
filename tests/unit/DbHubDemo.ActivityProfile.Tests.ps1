BeforeAll {
    $repoRoot = [System.IO.Path]::GetFullPath((Join-Path -Path $PSScriptRoot -ChildPath '../..'))
    Import-Module -Name (Join-Path -Path $repoRoot -ChildPath 'scripts/modules/DbHubDemo/DbHubDemo.psd1') -Force
    . (Join-Path -Path $PSScriptRoot -ChildPath 'DbHubDemo.Guard.Helpers.ps1')
    # Writes through Invoke-DemoAz need the context the subscription guard validates; this is the unit-test hook.
    Initialize-GuardTestContext

    function New-TestConfig([switch] $WithT4, [switch] $Unset, [string] $ActivityProfile = '', [switch] $WithT5) {
        $config = Get-DemoConfig -Path (Join-Path -Path $repoRoot -ChildPath 'config/demo.config.example.json')
        $config['subscriptionId'] = '11111111-2222-3333-4444-555555555555'
        $config['tenantId'] = '66666666-7777-8888-9999-000000000000'
        $config['t4Enabled'] = [bool]$WithT4
        # T5 (2026-11-18, ADR 0027) only where a test says so.
        $config['t5Enabled'] = [bool]$WithT5
        if ($Unset) {
            $config.Remove('activityProfile')
        }
        elseif ($ActivityProfile) {
            $config['activityProfile'] = $ActivityProfile
        }
        return $config
    }

    function New-TestResult([string] $CheckId, [string] $Status = 'Pass', [string] $Target = 'T1') {
        New-DemoResult -CheckId $CheckId -Area 'workload' -Target $Target -Status $Status -Message ('{0}: {1}' -f $CheckId, $Status)
    }

    function New-ProfileRecord([string] $Target, [string] $Outcome, [string] $Detail = 'detail') {
        [pscustomobject]@{ Target = $Target; VmName = $(if ($Target -eq 'T2') { 'archost01' } else { 'sqlvm01' }); Outcome = $Outcome; Detail = $Detail; Data = $null; Seconds = 7 }
    }

    function ConvertTo-ProfileLine([string] $Target, [string] $Status, [string] $Message) {
        'DBHUBDEMO-WORKLOAD ' + ([ordered]@{ marker = 'DBHUBDEMO-WORKLOAD'; action = 'Runner'; status = $Status; message = $Message; evidence = [ordered]@{ target = $Target; exitCode = 0 } } | ConvertTo-Json -Depth 4 -Compress)
    }

    function New-RetryBundle([int] $Fails) {
        # A stand-in for the bundle on a VM, which settings.json names: its control script fails for T1 -Fails times, as
        # while SQL Server starts, then sets the profile; T3 and T4, files on T1, are set at once; T2 isn't set up yet.
        # order.txt lists the targets in the order they were tried.
        $bundle = Join-Path -Path $TestDrive -ChildPath ('bundle-' + [guid]::NewGuid().ToString('N'))
        $folder = Join-Path -Path $bundle -ChildPath 'vm/bootstrap'
        $null = New-Item -ItemType Directory -Path $folder -Force
        Set-Content -LiteralPath (Join-Path -Path $folder -ChildPath 'fails.txt') -Value $Fails
        Set-Content -LiteralPath (Join-Path -Path $folder -ChildPath 'Invoke-DemoWorkloadControl.ps1') -Value @'
param($Action, $RequestBase64)
$request = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($RequestBase64)) | ConvertFrom-Json
$file = Join-Path -Path $PSScriptRoot -ChildPath ('attempts-{0}.txt' -f $request.target)
$attempt = 1
if (Test-Path -LiteralPath $file) { $attempt = [int](Get-Content -LiteralPath $file) + 1 }
Set-Content -LiteralPath $file -Value $attempt
Add-Content -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath 'order.txt') -Value $request.target
$fails = [int](Get-Content -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath 'fails.txt'))
if ($request.target -eq 'T2') {
    $line = @{ marker = 'DBHUBDEMO-WORKLOAD'; action = 'Runner'; status = 'Fail'; message = 'T2 isn''t set up yet: the guest gets its demo module after SQL Server setup, so the workload runner is not installed in the guest yet.'; evidence = @{ exitCode = 1 } }
}
elseif ($request.target -eq 'T1' -and $attempt -le $fails) {
    $line = @{ marker = 'DBHUBDEMO-WORKLOAD'; action = 'Runner'; status = 'Fail'; message = 'runner profile set --target T1 failed with exit code 1: A network-related or instance-specific error occurred while establishing a connection to SQL Server.'; evidence = @{ exitCode = 1 } }
}
else {
    $line = @{ marker = 'DBHUBDEMO-WORKLOAD'; action = 'Runner'; status = 'Pass'; message = ('runner profile set --target {0}: Pass (1 check(s) passed).' -f $request.target); evidence = @{ exitCode = 0 } }
}
[Console]::Out.WriteLine('DBHUBDEMO-WORKLOAD ' + ($line | ConvertTo-Json -Depth 4 -Compress))
'@
        Set-Content -LiteralPath (Join-Path -Path $bundle -ChildPath 'settings.json') -Value (@{ bundlePath = $bundle } | ConvertTo-Json)
        return $bundle
    }

    function New-GuestBundle([object[]] $Line) {
        # A stand-in for archost01's bundle whose control script answers T2's attempt n with -Line[n - 1], and the last one
        # after that, as T2's relay would; attempts.txt counts the attempts.
        $bundle = Join-Path -Path $TestDrive -ChildPath ('guest-' + [guid]::NewGuid().ToString('N'))
        $folder = Join-Path -Path $bundle -ChildPath 'vm/bootstrap'
        $null = New-Item -ItemType Directory -Path $folder -Force
        Set-Content -LiteralPath (Join-Path -Path $folder -ChildPath 'lines.json') -Value (ConvertTo-Json -InputObject @($Line) -Depth 6)
        Set-Content -LiteralPath (Join-Path -Path $folder -ChildPath 'Invoke-DemoWorkloadControl.ps1') -Value @'
param($Action, $RequestBase64)
$file = Join-Path -Path $PSScriptRoot -ChildPath 'attempts.txt'
$attempt = 1
if (Test-Path -LiteralPath $file) { $attempt = [int](Get-Content -LiteralPath $file) + 1 }
Set-Content -LiteralPath $file -Value $attempt
$lines = @(Get-Content -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath 'lines.json') -Raw | ConvertFrom-Json)
$line = $lines[[System.Math]::Min($attempt, $lines.Count) - 1]
[Console]::Out.WriteLine('DBHUBDEMO-WORKLOAD ' + ($line | ConvertTo-Json -Depth 6 -Compress))
'@
        Set-Content -LiteralPath (Join-Path -Path $bundle -ChildPath 'settings.json') -Value (@{ bundlePath = $bundle } | ConvertTo-Json)
        return $bundle
    }

    function New-RelayLine([string] $Status, [string] $Message, [string] $Golden = '') {
        # T2's relay result line (Write-DemoControlResult); the golden reason is what Invoke-DemoControlGuestReady records.
        $evidence = [ordered]@{ target = 'T2'; guest = 'arcsql01'; seconds = 1 }
        if ($Golden) {
            $evidence['golden'] = $Golden
        }
        [ordered]@{ marker = 'DBHUBDEMO-WORKLOAD'; action = 'Runner'; status = $Status; message = $Message; evidence = $evidence }
    }

    function Invoke-RetryScript([string] $Script, [string] $Bundle, [string[]] $Target) {
        # Runs a generated profile script against the stand-in bundle instead of C:\ProgramData\DbHubDemo, and returns each
        # target's result line.
        $text = $Script.Replace('C:\ProgramData\DbHubDemo\settings.json', (Join-Path -Path $Bundle -ChildPath 'settings.json'))
        $writer = [System.IO.StringWriter]::new()
        $console = [Console]::Out
        [Console]::SetOut($writer)
        try {
            $null = & ([scriptblock]::Create($text))
        }
        finally {
            [Console]::SetOut($console)
        }
        InModuleScope DbHubDemo -Parameters @{ Output = $writer.ToString(); Target = $Target } { ConvertFrom-DemoProfileRunCommandOutput -Output $Output -Target $Target }
    }

    $script:module = Get-Module -Name 'DbHubDemo'
}

Describe 'The default activity profile (the owner''s decision of 2026-11-03)' {
    It 'is business-day for a configuration that doesn''t set activityProfile, which Get-DemoConfig leaves unset so a run can say so' {
        $example = Get-Content -LiteralPath (Join-Path -Path $repoRoot -ChildPath 'config/demo.config.example.json') -Raw | ConvertFrom-Json -AsHashtable
        $example.Remove('activityProfile')
        $path = Join-Path -Path $TestDrive -ChildPath 'unset.config.json'
        Set-Content -LiteralPath $path -Value ($example | ConvertTo-Json -Depth 10)
        $config = Get-DemoConfig -Path $path
        $config.Contains('activityProfile') | Should -BeFalse
        $resolved = InModuleScope DbHubDemo -Parameters @{ Config = $config } { Get-DemoActivityProfile -Config $Config }
        $resolved.Name | Should -Be 'business-day'
        $resolved.Source | Should -Be 'default'
        $resolved.Defaulted | Should -BeTrue
        $resolved.HasIncidents | Should -BeTrue
        $resolved.Interim | Should -Be 'baseline'
    }

    It 'keeps an explicit value, and -ActivityProfile wins over the configuration: <Configured> + <Requested> -> <Name>' -ForEach @(
        @{ Configured = 'baseline'; Requested = ''; Name = 'baseline'; Source = 'configuration'; Incidents = $false; Interim = 'baseline' }
        @{ Configured = 'business-day'; Requested = ''; Name = 'business-day'; Source = 'configuration'; Incidents = $true; Interim = 'baseline' }
        @{ Configured = 'business-day'; Requested = 'baseline'; Name = 'baseline'; Source = 'parameter'; Incidents = $false; Interim = 'baseline' }
        @{ Configured = 'baseline'; Requested = 'business-day'; Name = 'business-day'; Source = 'parameter'; Incidents = $true; Interim = 'baseline' }
        @{ Configured = 'incident:cpu-pressure'; Requested = ''; Name = 'incident:cpu-pressure'; Source = 'configuration'; Incidents = $true; Interim = 'baseline' }
        @{ Configured = 'off'; Requested = ''; Name = 'off'; Source = 'configuration'; Incidents = $false; Interim = 'off' }
    ) {
        $config = New-TestConfig -ActivityProfile $Configured
        $resolved = InModuleScope DbHubDemo -Parameters @{ Config = $config; Requested = $Requested } { Get-DemoActivityProfile -Config $Config -Requested $Requested }
        $resolved.Name | Should -Be $Name
        $resolved.Source | Should -Be $Source
        $resolved.Defaulted | Should -BeFalse
        $resolved.HasIncidents | Should -Be $Incidents
        $resolved.Interim | Should -Be $Interim
    }
}

Describe 'business-day''s schedule and what the scripts say about it' {
    It 'reads the hourly incidents from the runner''s profiles, for every target and for one' {
        InModuleScope DbHubDemo { Format-DemoBusinessDaySchedule } | Should -Be 'T1 at :10 and :40, T2 at :05, :20, :35, and :50, T3 at :15 and :45, T4 at :08, :22, and :42, and T5 at :25 past each UTC hour'
        InModuleScope DbHubDemo { Format-DemoBusinessDaySchedule -Target 'T3' } | Should -Be 'at :15 (resource-governance, 5 minutes) and :45 (log-rate-pressure, 5 minutes) past each UTC hour'
        # T5's RU storm (2026-11-18, ADR 0027).
        InModuleScope DbHubDemo { Format-DemoBusinessDaySchedule -Target 'T5' } | Should -Be 'at :25 (ru-storm, 8 minutes) past each UTC hour'
        InModuleScope DbHubDemo { Get-DemoT3IncidentShare } | Should -Be (10.0 / 60.0)
    }

    It 'gives DONE, start-demo.ps1, and the status page an Activity line that says what runs and how to choose the other profile' {
        $line = InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig -Unset) } { Get-DemoActivitySummaryLine -ActivityProfile (Get-DemoActivityProfile -Config $Config) }
        $line | Should -BeLike 'Activity: business-day (the default): bounded incidents at fixed minutes every hour (T1 at :10 and :40, *) show on Database Hub''s Performance page a few minutes after each starts; set activityProfile to baseline for a quiet demo. For one right now: ./scripts/demo-control.ps1 -Target T2 -Scenario incident:cpu-pressure -Duration 25.'
        $explicit = InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig) } { Get-DemoActivitySummaryLine -ActivityProfile (Get-DemoActivityProfile -Config $Config) }
        $explicit | Should -BeLike 'Activity: business-day: bounded incidents*'
        $quiet = InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig -ActivityProfile 'baseline') } { Get-DemoActivitySummaryLine -ActivityProfile (Get-DemoActivityProfile -Config $Config) }
        $quiet | Should -Be 'Activity: baseline: the steady mix with no incidents, so the Performance page''s problem panels stay empty. business-day, the default, adds bounded incidents every hour (set activityProfile to business-day); for one right now: ./scripts/demo-control.ps1 -Target T2 -Scenario incident:cpu-pressure -Duration 25.'
    }

    It 'says once, as <Prefix>.ACTIVITYPROFILE and on the console, that a configuration without activityProfile uses business-day' -ForEach @(
        @{ Prefix = 'PREFLIGHT' }
        @{ Prefix = 'DEPLOY' }
        @{ Prefix = 'START' }
    ) {
        Mock -ModuleName DbHubDemo -CommandName Write-DemoLog -MockWith { }
        $notice = InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig -Unset); Prefix = $Prefix } { New-DemoActivityProfileNotice -ActivityProfile (Get-DemoActivityProfile -Config $Config) -CheckPrefix $Prefix }
        $notice.checkId | Should -Be ('{0}.ACTIVITYPROFILE' -f $Prefix)
        $notice.status | Should -Be 'Pass'
        $notice.message | Should -BeLike 'activityProfile isn''t set, so this run uses the new default, business-day (incidents every hour); set it to baseline for the quieter demo. Its incidents run T1 at :10 and :40, *; the cost checks count them (ADR 0016).'
        $notice.remediation | Should -Match '"activityProfile": "baseline"'
        Should -Invoke -ModuleName DbHubDemo -CommandName Write-DemoLog -Times 1 -Exactly -ParameterFilter { $Level -eq 'Warning' -and $Message -eq 'activityProfile isn''t set, so this run uses the new default, business-day (incidents every hour); set it to baseline for the quieter demo.' }

        # A configuration that names a profile, any profile, gets no notice.
        InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig -ActivityProfile 'business-day'); Prefix = $Prefix } { New-DemoActivityProfileNotice -ActivityProfile (Get-DemoActivityProfile -Config $Config) -CheckPrefix $Prefix } | Should -BeNullOrEmpty
        Should -Invoke -ModuleName DbHubDemo -CommandName Write-DemoLog -Times 1 -Exactly
    }
}

Describe 'The activity profiles'' Run Command (DbHubDemo-Profile)' {
    It 'runs the workload-control template once per target, with the profile until the next auto-shutdown, and is ASCII PowerShell' {
        $script = InModuleScope DbHubDemo { Get-DemoProfileRunCommandScript -Target 'T1', 'T3' -ProfileName 'business-day' -RequestedBy 'deploy' -NotAfterUtc ([datetime]::UtcNow.AddMinutes(30)) }
        $script | Should -Not -Match '[^\x00-\x7F]'
        $errors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseInput($script, [ref]$null, [ref]$errors)
        @($errors).Count | Should -Be 0
        $requests = @([regex]::Matches($script, "-RequestBase64 '([A-Za-z0-9+/=]+)'") | ForEach-Object { [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($_.Groups[1].Value)) | ConvertFrom-Json -AsHashtable })
        @($requests | ForEach-Object { $_['target'] }) | Should -Be @('T1', 'T3')
        foreach ($request in $requests) {
            @($request['arguments']) | Should -Be @('profile', 'set', '--name', 'business-day', '--requested-by', 'deploy', '--not-after', '{{NEXT_SHUTDOWN}}')
        }
        # Each target's line is cut short, with its target, so up to four fit in the 4 KB the instance view keeps.
        @([regex]::Matches($script, "target = 'T[13]'; exitCode = \`$dbhubExit")).Count | Should -Be 2

        $off = InModuleScope DbHubDemo { Get-DemoProfileRunCommandScript -Target 'T2' -ProfileName 'off' -RequestedBy 'stop-demo' -NotAfterUtc ([datetime]::UtcNow.AddMinutes(10)) }
        $request = [regex]::Match($off, "-RequestBase64 '([A-Za-z0-9+/=]+)'").Groups[1].Value
        @(([System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($request)) | ConvertFrom-Json -AsHashtable)['arguments']) | Should -Be @('profile', 'set', '--name', 'off', '--requested-by', 'stop-demo')
    }

    It 'changes nothing once it has expired, for example after a deallocation held it back, and says so per target' {
        $script = InModuleScope DbHubDemo { Get-DemoProfileRunCommandScript -Target 'T1', 'T3' -ProfileName 'business-day' -RequestedBy 'deploy' -NotAfterUtc ([datetime]::UtcNow.AddMinutes(-1)) }
        $writer = [System.IO.StringWriter]::new()
        $console = [Console]::Out
        [Console]::SetOut($writer)
        try {
            & ([scriptblock]::Create($script))
        }
        finally {
            [Console]::SetOut($console)
        }
        $lines = InModuleScope DbHubDemo -Parameters @{ Output = $writer.ToString() } { ConvertFrom-DemoProfileRunCommandOutput -Output $Output -Target 'T1', 'T3' }
        foreach ($target in 'T1', 'T3') {
            $lines[$target]['status'] | Should -Be 'Not selected'
            $lines[$target]['message'] | Should -BeLike ('{0}: not run: the request to set business-day expired at *' -f $target)
            $lines[$target]['evidence']['expired'] | Should -BeTrue
        }
    }

    It 'tries a target again every -RetrySeconds until the runner sets it, and not a target that isn''t set up (re-review of PR 16)' {
        # On a VM that has just booted, T1's profile lives in a SQL Server that's still starting, and the runner retries
        # only transient errors. A stand-in for the bundle's control script fails twice for T1, then sets it.
        $bundle = New-RetryBundle -Fails 2
        $script = InModuleScope DbHubDemo { Get-DemoProfileRunCommandScript -Target 'T1', 'T3', 'T4', 'T2' -ProfileName 'baseline' -RequestedBy 'start-demo' -NotAfterUtc ([datetime]::UtcNow.AddMinutes(10)) -RetrySeconds 15 -RunnerTimeoutSeconds 120 }
        $script | Should -Not -Match '[^\x00-\x7F]'
        $request = [regex]::Match($script, "-RequestBase64 '([A-Za-z0-9+/=]+)'").Groups[1].Value
        ([System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($request)) | ConvertFrom-Json -AsHashtable)['timeoutSeconds'] | Should -Be 120
        Mock -CommandName Start-Sleep -MockWith { }
        $lines = Invoke-RetryScript -Script $script -Bundle $bundle -Target 'T1', 'T3', 'T4', 'T2'
        $lines['T1']['status'] | Should -Be 'Pass'
        $lines['T1']['evidence']['attempts'] | Should -Be 3
        $lines['T3']['status'] | Should -Be 'Pass'
        $lines['T3']['evidence']['attempts'] | Should -Be 1
        $lines['T4']['evidence']['attempts'] | Should -Be 1
        $lines['T2']['status'] | Should -Be 'Fail'
        $lines['T2']['message'] | Should -Match 'isn''t set up yet'
        $lines['T2']['evidence']['attempts'] | Should -Be 1 -Because 'a target that isn''t set up isn''t tried again'
        Should -Invoke -CommandName Start-Sleep -Times 2 -Exactly -ParameterFilter { $Seconds -eq 15 }
        # T3's and T4's profiles are files on T1, so they're set at once, before T1's SQL Server answers.
        @(Get-Content -LiteralPath (Join-Path -Path $bundle -ChildPath 'vm/bootstrap/order.txt')) | Should -Be @('T3', 'T4', 'T1', 'T1', 'T1', 'T2')
    }

    It 'stops trying once the next attempt would come after its expiry, and keeps one attempt and the order without -RetrySeconds (re-review of PR 16)' {
        $bundle = New-RetryBundle -Fails 99
        Mock -CommandName Start-Sleep -MockWith { }
        $near = InModuleScope DbHubDemo { Get-DemoProfileRunCommandScript -Target 'T1' -ProfileName 'baseline' -RequestedBy 'start-demo' -NotAfterUtc ([datetime]::UtcNow.AddSeconds(10)) -RetrySeconds 15 }
        $lines = Invoke-RetryScript -Script $near -Bundle $bundle -Target 'T1'
        $lines['T1']['status'] | Should -Be 'Fail'
        $lines['T1']['message'] | Should -Match 'network-related or instance-specific error'
        $lines['T1']['evidence']['attempts'] | Should -Be 1
        $once = InModuleScope DbHubDemo { Get-DemoProfileRunCommandScript -Target 'T1', 'T3' -ProfileName 'business-day' -RequestedBy 'deploy' -NotAfterUtc ([datetime]::UtcNow.AddMinutes(30)) }
        $once | Should -Not -Match 'Start-Sleep'
        $lines = Invoke-RetryScript -Script $once -Bundle $bundle -Target 'T1', 'T3'
        $lines['T1']['evidence']['attempts'] | Should -Be 1
        $lines['T3']['status'] | Should -Be 'Pass'
        Should -Invoke -CommandName Start-Sleep -Times 0 -Exactly
        @(Get-Content -LiteralPath (Join-Path -Path $bundle -ChildPath 'vm/bootstrap/order.txt')) | Should -Be @('T1', 'T1', 'T3')
    }

    It 'sends readySeconds 0 with every target, so the VM side never waits on top of the script''s own retries (review of PR 17)' {
        # PR 17's relay waits up to 10 minutes (20 for T2) for a target unless the request says otherwise, which would
        # have multiplied the interim baseline's 10-minute bound.
        $scripts = InModuleScope DbHubDemo {
            Get-DemoProfileRunCommandScript -Target 'T1', 'T3', 'T4', 'T2' -ProfileName 'baseline' -RequestedBy 'start-demo' -NotAfterUtc ([datetime]::UtcNow.AddMinutes(10)) -RetrySeconds 15 -RunnerTimeoutSeconds 120
            Get-DemoProfileRunCommandScript -Target 'T1', 'T2' -ProfileName 'business-day' -RequestedBy 'start-demo' -NotAfterUtc ([datetime]::UtcNow.AddMinutes(30))
            Get-DemoProfileRunCommandScript -Target 'T2' -ProfileName 'off' -RequestedBy 'stop-demo' -NotAfterUtc ([datetime]::UtcNow.AddMinutes(10))
        }
        $requests = @(foreach ($script in $scripts) { [regex]::Matches($script, "-RequestBase64 '([A-Za-z0-9+/=]+)'") | ForEach-Object { [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($_.Groups[1].Value)) | ConvertFrom-Json -AsHashtable } })
        $requests.Count | Should -Be 7
        foreach ($request in $requests) {
            $request.ContainsKey('readySeconds') | Should -BeTrue
            $request['readySeconds'] | Should -Be 0
        }
    }

    It 'stops trying T2 at once when its relay holds the guest for a golden capture, or finds it not running, and keeps the reason (review of PR 17)' {
        # Reviewer: on the first start after a capture, the interim tried an air-gapped guest every 15 seconds for 10
        # minutes, held sqlvm01's steps with it, and ended in a Warning.
        Mock -CommandName Start-Sleep -MockWith { }
        $script = InModuleScope DbHubDemo { Get-DemoProfileRunCommandScript -Target 'T2' -ProfileName 'baseline' -RequestedBy 'start-demo' -NotAfterUtc ([datetime]::UtcNow.AddMinutes(10)) -RetrySeconds 15 -RunnerTimeoutSeconds 120 }

        # A guest that's still booting is tried again, as before.
        $booting = New-RelayLine 'Fail' 'runner profile set --target T2: arcsql01 didn''t run with a heartbeat within 60 seconds (Running, heartbeat NoContact).' 'Source'
        $passed = New-RelayLine 'Pass' 'runner profile set --target T2: Pass (1 check(s) passed).' 'Released'
        $lines = Invoke-RetryScript -Script $script -Bundle (New-GuestBundle -Line @($booting, $passed)) -Target 'T2'
        $lines['T2']['status'] | Should -Be 'Pass'
        $lines['T2']['evidence']['attempts'] | Should -Be 2
        $lines['T2']['evidence']['golden'] | Should -Be 'Released'
        Should -Invoke -CommandName Start-Sleep -Times 1 -Exactly -ParameterFilter { $Seconds -eq 15 }

        # The relay's refusal while a capture runs is long; the line keeps its end, and the reason in its evidence.
        $refusal = 'runner profile set --target T2: A golden capture is in progress on ARCHOST01 (snapshot snap-dbhub-t2-golden-1, since 2026-11-04T15:00:00Z), so arcsql01 stays as the capture left it: off and air-gapped. The capture returns its source to service when it ends (GOLDEN.CAPTURE.SOURCE); start T2 again after that. If no capture runs (one was interrupted), run ./scripts/capture-t2-golden.ps1 again, which ends the marker and releases the source first, or ./scripts/start-demo.ps1 once that capture''s snapshot exists; from 2026-11-04T21:00:00Z this marker no longer holds a start back.'
        foreach ($golden in 'CaptureInProgress', 'CaptureMarkerUnreadable', 'CopyNotReset') {
            $lines = Invoke-RetryScript -Script $script -Bundle (New-GuestBundle -Line @((New-RelayLine 'Fail' $refusal $golden), $passed)) -Target 'T2'
            $lines['T2']['status'] | Should -Be 'Fail'
            $lines['T2']['evidence']['attempts'] | Should -Be 1 -Because ('{0} lasts until the capture ends or deploy.ps1 resets the copy' -f $golden)
            $lines['T2']['evidence']['golden'] | Should -Be $golden
        }
        $lines['T2']['message'] | Should -BeLike '...*this marker no longer holds a start back.'
        $lines['T2']['message'] | Should -Not -Match 'golden capture is in progress' -Because 'the line keeps only the end of the message, so the reason travels in the evidence'

        # A guest PowerShell Direct finds not running (a host whose relay predates PR 17's start of the guest).
        $off = New-RelayLine 'Fail' 'The control action failed: The virtual machine arcsql01 is not in running state.'
        $lines = Invoke-RetryScript -Script $script -Bundle (New-GuestBundle -Line @($off, $passed)) -Target 'T2'
        $lines['T2']['evidence']['attempts'] | Should -Be 1
        Should -Invoke -CommandName Start-Sleep -Times 1 -Exactly -Because 'only the booting guest was tried again'
    }

    It 'keeps a recovery from a broken PowerShell Direct channel in T2''s short line, with its action and time, so deploy.ps1 reports it once (second review of #65)' {
        Mock -CommandName Start-Sleep -MockWith { }
        $script = InModuleScope DbHubDemo { Get-DemoProfileRunCommandScript -Target 'T2' -ProfileName 'baseline' -RequestedBy 'deploy' -NotAfterUtc ([datetime]::UtcNow.AddMinutes(10)) -RetrySeconds 15 -RunnerTimeoutSeconds 120 }
        $healed = New-RelayLine 'Warning' 'PowerShell Direct into arcsql01 broke for a moment (The Hyper-V socket target process has ended.), so the command ran once arcsql01 answered again. runner profile set --target T2: Pass.' 'Released'
        $healed['evidence']['guestRecovery'] = [ordered]@{ action = 'Healed'; restarted = $false; recovered = $true; seconds = 0; atUtc = '2026-11-18T18:49:26.0000000Z'; restartUtc = ''; stoppedBy = ''; by = 'the T2 relay'; key = 'deploy-aaaaaaaaaaaa'; reason = ('The Hyper-V socket target process has ended. ' * 5); message = 'arcsql01 answers over PowerShell Direct again.'; guest = 'arcsql01' }
        $lines = Invoke-RetryScript -Script $script -Bundle (New-GuestBundle -Line @($healed)) -Target 'T2'
        $lines['T2']['status'] | Should -Be 'Warning'
        $lines['T2']['evidence']['guestRecovery']['action'] | Should -Be 'Healed'
        $lines['T2']['evidence']['guestRecovery']['atUtc'] | Should -Not -BeNullOrEmpty
        ([string]$lines['T2']['evidence']['guestRecovery']['reason']).Length | Should -BeLessOrEqual 120
        # A relay from before this fix has no action or time, and nothing breaks.
        $older = New-RelayLine 'Warning' 'restarted' 'Released'
        $older['evidence']['guestRecovery'] = [ordered]@{ restarted = $true; recovered = $true; seconds = 95; restartUtc = '2026-11-18T18:52:10.0000000Z'; stoppedBy = 'Shutdown'; by = 'the T2 relay'; reason = 'x' }
        $lines = Invoke-RetryScript -Script $script -Bundle (New-GuestBundle -Line @($older)) -Target 'T2'
        $lines['T2']['evidence']['guestRecovery']['restarted'] | Should -BeTrue
        $lines['T2']['evidence']['guestRecovery']['restartUtc'] | Should -Not -BeNullOrEmpty
    }

    It 'matches the result lines to their targets by the target they name, else in order from the end' {
        $named = @((ConvertTo-ProfileLine 'T3' 'Pass' 'T3 set'), 'noise', (ConvertTo-ProfileLine 'T1' 'Fail' 'T1 failed')) -join "`n"
        $lines = InModuleScope DbHubDemo -Parameters @{ Output = $named } { ConvertFrom-DemoProfileRunCommandOutput -Output $Output -Target 'T1', 'T3', 'T4' }
        $lines['T1']['status'] | Should -Be 'Fail'
        $lines['T3']['message'] | Should -Be 'T3 set'
        $lines.ContainsKey('T4') | Should -BeFalse
        # Lines without a target: the output's start may be cut, so they line up from the end.
        $unnamed = 'DBHUBDEMO-WORKLOAD {"marker":"DBHUBDEMO-WORKLOAD","action":"Runner","status":"Pass","message":"last","evidence":{}}'
        $lines = InModuleScope DbHubDemo -Parameters @{ Output = ('...cut' + "`n" + $unnamed) } { ConvertFrom-DemoProfileRunCommandOutput -Output $Output -Target 'T1', 'T3' }
        $lines.ContainsKey('T1') | Should -BeFalse
        $lines['T3']['message'] | Should -Be 'last'
    }
}

Describe 'Send-DemoProfileRunCommand: one managed Run Command per VM, both VMs at once, a bounded wait' {
    BeforeEach {
        $script:puts = [System.Collections.Generic.List[hashtable]]::new()
        $script:putAnswers = [System.Collections.Generic.Queue[object]]::new()
        $script:reads = 0
        $script:stale = $false
        $script:outputs = @{}
        Mock -ModuleName DbHubDemo -CommandName Write-DemoLog -MockWith { }
        Mock -ModuleName DbHubDemo -CommandName Start-Sleep -MockWith { [System.Threading.Thread]::Sleep(20) }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoAz -MockWith {
            $url = [string]$ArgumentList[[array]::IndexOf($ArgumentList, '--url') + 1]
            $bodyPath = ([string]$ArgumentList[[array]::IndexOf($ArgumentList, '--body') + 1]).TrimStart('@')
            $script:puts.Add(@{ Url = $url; Body = (Get-Content -LiteralPath $bodyPath -Raw | ConvertFrom-Json -AsHashtable); Timeout = $PesterBoundParameters['TimeoutSeconds'] })
            if ($script:putAnswers.Count -gt 0) {
                return $script:putAnswers.Dequeue()
            }
            [pscustomobject]@{ ExitCode = 0; StdOut = '{}'; StdErr = '' }
        }
        Mock -ModuleName DbHubDemo -CommandName Get-DemoRunCommandState -MockWith {
            $script:reads++
            $vm = if ($Url -match '/virtualMachines/(\w+)/runCommands/') { $Matches[1] } else { '' }
            $start = if ($script:stale) { [DateTime]::UtcNow.AddHours(-2) } else { [DateTime]::UtcNow }
            [pscustomobject]@{ Found = $true; NotFound = $false; ProvisioningState = 'Succeeded'; ExecutionState = 'Succeeded'; ExitCode = 0; StartTime = $start; Output = [string]$script:outputs[$vm]; Error = '' }
        }
    }

    It 'sets the profile of each VM''s targets in one asynchronous Run Command, and returns a record per target in order' {
        $script:outputs['sqlvm01'] = @((ConvertTo-ProfileLine 'T1' 'Pass' 'T1 set'), (ConvertTo-ProfileLine 'T3' 'Pass' 'T3 set')) -join "`n"
        $script:outputs['archost01'] = ConvertTo-ProfileLine 'T2' 'Pass' 'T2 set'
        $records = @(InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig) } { Send-DemoProfileRunCommand -Config $Config -Target 'T1', 'T2', 'T3' -ProfileName 'business-day' -RequestedBy 'deploy' -WaitSeconds 60 -PollSeconds 1 })
        @($records | ForEach-Object { $_.Target }) | Should -Be @('T1', 'T2', 'T3')
        @($records | ForEach-Object { $_.Outcome }) | Should -Be @('Set', 'Set', 'Set')
        @($records | ForEach-Object { $_.VmName }) | Should -Be @('sqlvm01', 'archost01', 'sqlvm01')
        $script:puts.Count | Should -Be 2
        $script:puts[0].Url | Should -Match '^https://management\.azure\.com/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-dbhub-demo/providers/Microsoft\.Compute/virtualMachines/sqlvm01/runCommands/DbHubDemo-Profile\?api-version=[\d-]+$'
        $script:puts[1].Url | Should -Match '/virtualMachines/archost01/runCommands/DbHubDemo-Profile\?'
        $script:puts[0].Body['properties']['asyncExecution'] | Should -BeTrue
        $script:puts[0].Body['properties']['treatFailureAsDeploymentFailure'] | Should -BeFalse
        $script:puts[0].Timeout | Should -Be 60
        $sent = [string]$script:puts[0].Body['properties']['source']['script']
        @([regex]::Matches($sent, '-RequestBase64') ).Count | Should -Be 2 -Because 'T1 and T3 both run on sqlvm01'
    }

    It 'ignores an earlier request''s state under the same name, and stops waiting at -WaitSeconds: TimedOut' {
        $script:stale = $true
        $script:outputs['sqlvm01'] = ConvertTo-ProfileLine 'T1' 'Pass' 'an old line'
        $clock = [System.Diagnostics.Stopwatch]::StartNew()
        $records = @(InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig) } { Send-DemoProfileRunCommand -Config $Config -Target 'T1' -ProfileName 'off' -RequestedBy 'stop-demo' -WaitSeconds 1 -PollSeconds 1 })
        $clock.Elapsed.TotalSeconds | Should -BeLessThan 30
        $records[0].Outcome | Should -Be 'TimedOut'
        $records[0].Detail | Should -Be 'sqlvm01 didn''t finish it within 1 seconds'
        $script:reads | Should -BeGreaterThan 0
    }

    It 'tells a target without its runner (NotSetUp) from a failure, and a VM that isn''t running (NotSent)' {
        $script:outputs['sqlvm01'] = @((ConvertTo-ProfileLine 'T1' 'Fail' 'The runner said no.'), (ConvertTo-ProfileLine 'T3' 'Fail' 'T1 has no T3 server in its workload settings.')) -join "`n"
        $script:putAnswers.Enqueue([pscustomobject]@{ ExitCode = 0; StdOut = '{}'; StdErr = '' })
        $script:putAnswers.Enqueue([pscustomobject]@{ ExitCode = 1; StdOut = ''; StdErr = "ERROR: (OperationNotAllowed) Operation 'Run Command' is not allowed on VM 'archost01' since the VM is deallocated." })
        $records = @(InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig) } { Send-DemoProfileRunCommand -Config $Config -Target 'T1', 'T3', 'T2' -ProfileName 'business-day' -RequestedBy 'deploy' -WaitSeconds 60 -PollSeconds 1 })
        ($records | Where-Object Target -EQ 'T1').Outcome | Should -Be 'Failed'
        ($records | Where-Object Target -EQ 'T1').Detail | Should -Be 'The runner said no.'
        ($records | Where-Object Target -EQ 'T3').Outcome | Should -Be 'NotSetUp'
        ($records | Where-Object Target -EQ 'T2').Outcome | Should -Be 'NotSent'
        ($records | Where-Object Target -EQ 'T2').Detail | Should -Match 'archost01 isn''t running'
    }

    It 'tells T2''s guest held by a golden capture, or not running, from a failure by the relay''s reason: GuestOff <Golden> (review of PR 17)' -ForEach @(
        @{ Golden = 'CaptureInProgress'; Message = '...ARCHOST01; from 2026-11-04T21:00:00Z this marker no longer holds a start back.'; Outcome = 'GuestOff'; Detail = 'a golden capture is in progress on archost01: it turned T2''s activity off first, and the guest stays off and air-gapped until the capture returns it to service (GOLDEN.CAPTURE.SOURCE)' }
        @{ Golden = 'CaptureMarkerUnreadable'; Message = '...or ./scripts/start-demo.ps1 once that capture''s snapshot exists.'; Outcome = 'GuestOff'; Detail = 'archost01 has a golden capture marker that can''t be read, so its guest is left as the capture left it (T2.GUEST.STATE says what to do)' }
        @{ Golden = 'CopyNotReset'; Message = '...its T2 track resets the copy while the guest is still air-gapped, then releases it. Never reconnect it by hand.'; Outcome = 'GuestOff'; Detail = 'archost01 runs a copy restored from a golden snapshot whose Arc identity wasn''t reset, so its guest isn''t started or used until ./scripts/deploy.ps1 resets it (T2.GUEST.STATE)' }
        @{ Golden = ''; Message = 'The control action failed: The virtual machine arcsql01 is not in running state.'; Outcome = 'GuestOff'; Detail = 'T2''s guest on archost01 isn''t running, so no activity runs there' }
        @{ Golden = 'Source'; Message = 'runner profile set --target T2: arcsql01 didn''t run with a heartbeat within 60 seconds (Running, heartbeat NoContact).'; Outcome = 'Failed'; Detail = 'runner profile set --target T2: arcsql01 didn''t run with a heartbeat within 60 seconds (Running, heartbeat NoContact).' }
        @{ Golden = 'VmIdUnknown'; Message = '...Start T2 again in a few minutes; if it keeps failing, run ./scripts/deploy.ps1, which resets a restored copy.'; Outcome = 'Failed'; Detail = '...Start T2 again in a few minutes; if it keeps failing, run ./scripts/deploy.ps1, which resets a restored copy.' }
    ) {
        $evidence = [ordered]@{ target = 'T2'; exitCode = $null; attempts = 1 }
        if ($Golden) {
            $evidence['golden'] = $Golden
        }
        $script:outputs['archost01'] = 'DBHUBDEMO-WORKLOAD ' + ([ordered]@{ marker = 'DBHUBDEMO-WORKLOAD'; action = 'Runner'; status = 'Fail'; message = $Message; evidence = $evidence } | ConvertTo-Json -Depth 4 -Compress)
        $records = @(InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig) } { Send-DemoProfileRunCommand -Config $Config -Target 'T2' -ProfileName 'baseline' -RequestedBy 'start-demo' -WaitSeconds 60 -PollSeconds 1 })
        $records[0].Outcome | Should -Be $Outcome
        $records[0].Detail | Should -Be $Detail
    }

    It 'never reads a golden reason on any target but T2' {
        $script:outputs['sqlvm01'] = 'DBHUBDEMO-WORKLOAD ' + ([ordered]@{ marker = 'DBHUBDEMO-WORKLOAD'; action = 'Runner'; status = 'Fail'; message = 'The runner said no.'; evidence = [ordered]@{ target = 'T1'; golden = 'CaptureInProgress' } } | ConvertTo-Json -Depth 4 -Compress)
        $records = @(InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig) } { Send-DemoProfileRunCommand -Config $Config -Target 'T1' -ProfileName 'baseline' -RequestedBy 'start-demo' -WaitSeconds 60 -PollSeconds 1 })
        $records[0].Outcome | Should -Be 'Failed'
    }

    It 'retries a busy VM (409) within the wait, and only sends with -WaitSeconds 0' {
        $script:putAnswers.Enqueue([pscustomobject]@{ ExitCode = 1; StdOut = ''; StdErr = 'ERROR: (Conflict) Another operation is in progress.' })
        $script:outputs['sqlvm01'] = ConvertTo-ProfileLine 'T1' 'Pass' 'set'
        $records = @(InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig) } { Send-DemoProfileRunCommand -Config $Config -Target 'T1' -ProfileName 'business-day' -RequestedBy 'deploy' -WaitSeconds 60 -PollSeconds 1 })
        $script:puts.Count | Should -Be 2
        $records[0].Outcome | Should -Be 'Set'

        $script:puts.Clear()
        $script:reads = 0
        $sent = @(InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig) } { Send-DemoProfileRunCommand -Config $Config -Target 'T1', 'T2' -ProfileName 'business-day' -RequestedBy 'deploy' -WaitSeconds 0 })
        @($sent | ForEach-Object { $_.Outcome }) | Should -Be @('Sent', 'Sent')
        $script:puts.Count | Should -Be 2
        $script:reads | Should -Be 0
    }
}

Describe 'The switch from the interim baseline (Invoke-DemoActivitySwitch, Send-DemoPendingActivitySwitch)' {
    BeforeEach {
        Mock -ModuleName DbHubDemo -CommandName Write-DemoLog -MockWith { }
        $script:outcomes = @{}
        $script:sendThrows = $false
        Mock -ModuleName DbHubDemo -CommandName Send-DemoProfileRunCommand -MockWith {
            if ($script:sendThrows) {
                throw 'Azure CLI not reachable'
            }
            foreach ($item in $Target) {
                $outcome = if ($script:outcomes.ContainsKey($item)) { $script:outcomes[$item] } elseif ([int]$PesterBoundParameters['WaitSeconds'] -eq 0) { 'Sent' } else { 'Set' }
                New-ProfileRecord $item $outcome 'the runner said no'
            }
        }
        InModuleScope DbHubDemo { Clear-DemoActivitySwitch }
    }

    AfterEach {
        InModuleScope DbHubDemo { Clear-DemoActivitySwitch }
    }

    It 'reports <Outcome> as <Status>, never a Fail' -ForEach @(
        @{ Outcome = 'Set'; Status = 'Pass'; Text = 'T3: business-day from now on, until two minutes before the next auto-shutdown: the baseline plus bounded incidents at :15 (resource-governance, 5 minutes) and :45 (log-rate-pressure, 5 minutes) past each UTC hour. They started only once this run''s own Run Commands on sqlvm01 were done, so none slowed them; Database Hub shows each a few minutes after it starts. While it runs, T3''s serverless database stays awake and bills compute (ADR 0016).' }
        @{ Outcome = 'NotSetUp'; Status = 'Not selected'; Text = 'T3: not switched to business-day: the runner said no' }
        @{ Outcome = 'TimedOut'; Status = 'Warning'; Text = 'T3: the switch to business-day was sent to sqlvm01, but it didn''t finish within 180 seconds; the VM runs it when its Run Commands allow, within 30 minutes. ./scripts/status.ps1 shows the profile.' }
        @{ Outcome = 'Failed'; Status = 'Warning'; Text = 'T3: the switch to business-day failed: the runner said no.' }
        @{ Outcome = 'NotSent'; Status = 'Warning'; Text = 'T3: the switch to business-day failed: the runner said no.' }
    ) {
        $script:outcomes['T3'] = $Outcome
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig) } { Invoke-DemoActivitySwitch -Config $Config -ActivityProfile (Get-DemoActivityProfile -Config $Config) -Target 'T3' -CheckPrefix 'START' -RequestedBy 'start-demo' })
        $results.Count | Should -Be 1
        $results[0].checkId | Should -Be 'START.INCIDENTS_T3'
        $results[0].status | Should -Be $Status
        $results[0].message | Should -Be $Text
        if ($Status -eq 'Warning') {
            $results[0].remediation | Should -Match ([regex]::Escape('./scripts/demo-control.ps1 -Target T3 -Scenario business-day -Duration 240'))
        }
    }

    It 'reports T2''s guest held by a golden capture, or not running, as Not selected with the reason (GuestOff, review of PR 17)' {
        $script:outcomes['T2'] = 'GuestOff'
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig) } { Invoke-DemoActivitySwitch -Config $Config -ActivityProfile (Get-DemoActivityProfile -Config $Config) -Target 'T2' -CheckPrefix 'START' -RequestedBy 'start-demo' })
        $results[0].checkId | Should -Be 'START.INCIDENTS_T2'
        $results[0].status | Should -Be 'Not selected'
        $results[0].message | Should -Be 'T2: not switched to business-day: the runner said no'
    }

    It 'sends nothing for a profile without incidents, or without targets' {
        @(InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig -ActivityProfile 'baseline') } { Invoke-DemoActivitySwitch -Config $Config -ActivityProfile (Get-DemoActivityProfile -Config $Config) -Target 'T1' -CheckPrefix 'DEPLOY' -RequestedBy 'deploy' }) | Should -BeNullOrEmpty
        @(InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig) } { Invoke-DemoActivitySwitch -Config $Config -ActivityProfile (Get-DemoActivityProfile -Config $Config) -Target @() -CheckPrefix 'DEPLOY' -RequestedBy 'deploy' }) | Should -BeNullOrEmpty
        Should -Invoke -ModuleName DbHubDemo -CommandName Send-DemoProfileRunCommand -Times 0 -Exactly
    }

    It 'only sends with -NoWait, for a run that stopped (Ctrl+C) or failed, says so on the console, and never throws' {
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig) } { Invoke-DemoActivitySwitch -Config $Config -ActivityProfile (Get-DemoActivityProfile -Config $Config) -Target 'T1', 'T3', 'T2' -CheckPrefix 'DEPLOY' -RequestedBy 'deploy' -NoWait })
        $results | Should -BeNullOrEmpty
        Should -Invoke -ModuleName DbHubDemo -CommandName Send-DemoProfileRunCommand -Times 1 -Exactly -ParameterFilter { $WaitSeconds -eq 0 -and $ProfileName -eq 'business-day' }
        Should -Invoke -ModuleName DbHubDemo -CommandName Write-DemoLog -Times 1 -Exactly -ParameterFilter { $Level -eq 'Warning' -and $Message -eq 'The run stopped before its end, so business-day was sent to sqlvm01 and archost01 without waiting: T1, T3, and T2 switch from the interim baseline when the VM runs it.' }

        $script:sendThrows = $true
        { InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig) } { Invoke-DemoActivitySwitch -Config $Config -ActivityProfile (Get-DemoActivityProfile -Config $Config) -Target 'T1' -CheckPrefix 'DEPLOY' -RequestedBy 'deploy' -NoWait } } | Should -Not -Throw
        Should -Invoke -ModuleName DbHubDemo -CommandName Write-DemoLog -Times 1 -Exactly -ParameterFilter { $Level -eq 'Warning' -and $Message -like 'The run stopped before its end, and business-day couldn''t be sent: Azure CLI not reachable.*demo-control.ps1 -Target all -Scenario business-day -Duration 240.' }
    }

    It 'switches the targets of the VMs the run noted, except what the run skipped on purpose, and only once' {
        InModuleScope DbHubDemo { Register-DemoActivitySwitch -VmName 'sqlvm01'; Register-DemoActivitySwitch -VmName 'archost01' }
        $skipped = @((New-TestResult 'START.PROFILE_T1'), (New-TestResult 'START.PROFILE_T3' 'Not selected' 'T3'), (New-TestResult 'START.PROFILE_T2' 'Warning' 'T2'))
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig -WithT4); Result = $skipped } { Send-DemoPendingActivitySwitch -Config $Config -ActivityProfile (Get-DemoActivityProfile -Config $Config) -Result $Result -CheckPrefix 'START' -RequestedBy 'start-demo' })
        @($results | ForEach-Object { $_.checkId }) | Should -Be @('START.INCIDENTS_T1', 'START.INCIDENTS_T4', 'START.INCIDENTS_T2')
        Should -Invoke -ModuleName DbHubDemo -CommandName Send-DemoProfileRunCommand -Times 1 -Exactly -ParameterFilter { (@($Target) -join ',') -eq 'T1,T4,T2' -and $WaitSeconds -eq 180 }
        InModuleScope DbHubDemo { @(Get-DemoActivitySwitchVm) } | Should -BeNullOrEmpty
        @(InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig) } { Send-DemoPendingActivitySwitch -Config $Config -ActivityProfile (Get-DemoActivityProfile -Config $Config) -CheckPrefix 'START' -RequestedBy 'start-demo' }) | Should -BeNullOrEmpty
        Should -Invoke -ModuleName DbHubDemo -CommandName Send-DemoProfileRunCommand -Times 1 -Exactly
    }

    It 'sets the interim baseline without waiting on VMs that already run, notes the ones it reached, and does nothing for a profile without incidents' {
        $script:outcomes['T2'] = 'NotSent'
        InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig) } { Invoke-DemoActivityQuiet -Config $Config -ActivityProfile (Get-DemoActivityProfile -Config $Config) -VmName 'sqlvm01', 'archost01' -RequestedBy 'deploy' }
        Should -Invoke -ModuleName DbHubDemo -CommandName Send-DemoProfileRunCommand -Times 1 -Exactly -ParameterFilter { $ProfileName -eq 'baseline' -and $WaitSeconds -eq 0 -and $ExpiresMinutes -eq 10 -and (@($Target) -join ',') -eq 'T1,T3,T2' }
        InModuleScope DbHubDemo { @(Get-DemoActivitySwitchVm) } | Should -Be @('sqlvm01') -Because 'archost01 wasn''t reached, so there''s nothing to switch back there'
        Should -Invoke -ModuleName DbHubDemo -CommandName Write-DemoLog -Times 1 -Exactly -ParameterFilter { $Message -eq 'sqlvm01 was already running, so T1 and T3 get the interim baseline first, without waiting: no incident slows this run''s own Run Commands there, and business-day comes back at the end.' }

        # -Target keeps only the targets the run sets (start-demo.ps1 -SkipT3); a profile without incidents sends nothing.
        InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig) } { Invoke-DemoActivityQuiet -Config $Config -ActivityProfile (Get-DemoActivityProfile -Config $Config) -VmName 'sqlvm01' -Target 'T1', 'T2' -RequestedBy 'start-demo' }
        Should -Invoke -ModuleName DbHubDemo -CommandName Send-DemoProfileRunCommand -Times 1 -Exactly -ParameterFilter { (@($Target) -join ',') -eq 'T1' }
        InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig -ActivityProfile 'baseline') } { Invoke-DemoActivityQuiet -Config $Config -ActivityProfile (Get-DemoActivityProfile -Config $Config) -VmName 'sqlvm01', 'archost01' -RequestedBy 'deploy' }
        InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig) } { Invoke-DemoActivityQuiet -Config $Config -ActivityProfile (Get-DemoActivityProfile -Config $Config) -VmName @() -RequestedBy 'deploy' }
        Should -Invoke -ModuleName DbHubDemo -CommandName Send-DemoProfileRunCommand -Times 2 -Exactly
    }

    It 'leaves a VM outside -VmName for later, and reads what a track process noted in its handoff directory after a stop' {
        InModuleScope DbHubDemo { Register-DemoActivitySwitch -VmName 'sqlvm01'; Register-DemoActivitySwitch -VmName 'archost01' }
        $null = @(InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig) } { Send-DemoPendingActivitySwitch -Config $Config -ActivityProfile (Get-DemoActivityProfile -Config $Config) -CheckPrefix 'START' -RequestedBy 'start-demo' -VmName 'sqlvm01' })
        InModuleScope DbHubDemo { @(Get-DemoActivitySwitchVm) } | Should -Be @('archost01')

        InModuleScope DbHubDemo { Clear-DemoActivitySwitch }
        $handoff = Join-Path -Path $TestDrive -ChildPath ('handoff-' + [guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $handoff
        InModuleScope DbHubDemo -Parameters @{ Path = $handoff } { Register-DemoActivitySwitch -VmName 'archost01' -HandoffPath $Path; Clear-DemoActivitySwitch }
        Test-Path -LiteralPath (Join-Path -Path $handoff -ChildPath 'activity-archost01.xml') | Should -BeTrue
        InModuleScope DbHubDemo -Parameters @{ Path = $handoff } { @(Get-DemoActivitySwitchVm -HandoffPath $Path) } | Should -Be @('archost01')
        InModuleScope DbHubDemo { @(Get-DemoActivitySwitchVm) } | Should -BeNullOrEmpty
    }
}

Describe 'A stop (Ctrl+C) in the middle of a send (review of PR 16, 2026-11-04)' {
    BeforeEach {
        $script:puts = [System.Collections.Generic.List[string]]::new()
        $script:stopAt = ''
        Mock -ModuleName DbHubDemo -CommandName Write-DemoLog -MockWith { }
        Mock -ModuleName DbHubDemo -CommandName Start-Sleep -MockWith { }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoAz -MockWith {
            $url = [string]$ArgumentList[[array]::IndexOf($ArgumentList, '--url') + 1]
            if ($script:stopAt -and $url -match ('/virtualMachines/{0}/' -f $script:stopAt)) {
                # What Ctrl+C does to the command that runs: every catch block is skipped, and finally blocks still run.
                throw [System.Management.Automation.PipelineStoppedException]::new()
            }
            $script:puts.Add($url)
            [pscustomobject]@{ ExitCode = 0; StdOut = '{}'; StdErr = '' }
        }
        Mock -ModuleName DbHubDemo -CommandName Get-DemoRunCommandState -MockWith { [pscustomobject]@{ Found = $true; NotFound = $false; ProvisioningState = 'Succeeded'; ExecutionState = 'Succeeded'; ExitCode = 0; StartTime = [DateTime]::UtcNow; Output = ''; Error = '' } }
        InModuleScope DbHubDemo { Clear-DemoActivitySwitch }

        function Invoke-StoppablePipeline([string] $Script, [System.Collections.IDictionary] $Config) {
            # Runs -Script in a pipeline of this runspace, which a stop ends alone, as Ctrl+C ends a script's.
            $shell = [powershell]::Create([System.Management.Automation.RunspaceMode]::CurrentRunspace)
            try {
                $null = $shell.AddScript($Script).AddArgument($Config)
                $null = $shell.Invoke()
                return [string]$shell.InvocationStateInfo.State
            }
            finally {
                $shell.Dispose()
            }
        }
    }

    AfterEach {
        InModuleScope DbHubDemo { Clear-DemoActivitySwitch }
    }

    It 'forgets a VM only once Azure accepted its switch, so the fallback sends the rest and says so' {
        # Reviewer: the switch forgot both VMs before any request was in, so after a stop the fallback found nothing.
        $config = New-TestConfig
        InModuleScope DbHubDemo { Register-DemoActivitySwitch -VmName 'sqlvm01'; Register-DemoActivitySwitch -VmName 'archost01' }
        $script:stopAt = 'archost01'
        $state = Invoke-StoppablePipeline -Config $config -Script 'param($Config) & (Get-Module -Name DbHubDemo) { param($C) Send-DemoPendingActivitySwitch -Config $C -ActivityProfile (Get-DemoActivityProfile -Config $C) -CheckPrefix START -RequestedBy start-demo -WaitSeconds 60 } $Config'
        $state | Should -Be 'Stopped'
        @($script:puts | Where-Object { $_ -match '/virtualMachines/sqlvm01/' }) | Should -HaveCount 1
        InModuleScope DbHubDemo { @(Get-DemoActivitySwitchVm) } | Should -Be @('archost01') -Because 'sqlvm01''s request was in, and archost01''s wasn''t'

        # start-demo.ps1's finally, or Complete-DemoDeploymentRun, sends what's left without waiting, and says so.
        $script:stopAt = ''
        $script:puts.Clear()
        $null = InModuleScope DbHubDemo -Parameters @{ Config = $config } { Send-DemoPendingActivitySwitch -Config $Config -ActivityProfile (Get-DemoActivityProfile -Config $Config) -CheckPrefix START -RequestedBy start-demo -NoWait }
        @($script:puts) | Should -HaveCount 1
        $script:puts[0] | Should -Match '/virtualMachines/archost01/runCommands/DbHubDemo-Profile\?'
        Should -Invoke -ModuleName DbHubDemo -CommandName Write-DemoLog -Times 1 -Exactly -ParameterFilter { $Level -eq 'Warning' -and $Message -eq 'The run stopped before its end, so business-day was sent to archost01 without waiting: T2 switches from the interim baseline when the VM runs it.' }
        InModuleScope DbHubDemo { @(Get-DemoActivitySwitchVm) } | Should -BeNullOrEmpty
    }

    It 'forgets every VM once a switch returns, whatever each outcome, so a run that ended sends nothing again' {
        $config = New-TestConfig
        InModuleScope DbHubDemo { Register-DemoActivitySwitch -VmName 'sqlvm01'; Register-DemoActivitySwitch -VmName 'archost01' }
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Send-DemoPendingActivitySwitch -Config $Config -ActivityProfile (Get-DemoActivityProfile -Config $Config) -CheckPrefix START -RequestedBy start-demo -WaitSeconds 60 })
        @($results | ForEach-Object { $_.checkId }) | Should -Be @('START.INCIDENTS_T1', 'START.INCIDENTS_T3', 'START.INCIDENTS_T2')
        InModuleScope DbHubDemo { @(Get-DemoActivitySwitchVm) } | Should -BeNullOrEmpty
    }

    It 'notes each VM before its interim request goes out, so a stop during the send leaves both to the fallback' {
        # Reviewer: the interim send noted the VMs only once the whole send had returned.
        $config = New-TestConfig
        $script:stopAt = 'sqlvm01'
        $state = Invoke-StoppablePipeline -Config $config -Script 'param($Config) & (Get-Module -Name DbHubDemo) { param($C) Invoke-DemoActivityQuiet -Config $C -ActivityProfile (Get-DemoActivityProfile -Config $C) -VmName sqlvm01, archost01 -RequestedBy deploy } $Config'
        $state | Should -Be 'Stopped'
        $script:puts | Should -BeNullOrEmpty
        InModuleScope DbHubDemo { @(Get-DemoActivitySwitchVm) } | Should -Be @('archost01', 'sqlvm01')
    }

    It 'keeps a VM noted when Azure refused its interim request but something else had noted it already' {
        # activityProfileOnBoot, or a stage of the run, can have noted the VM first: its switch must still come.
        $config = New-TestConfig
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoAz -MockWith { [pscustomobject]@{ ExitCode = 1; StdOut = ''; StdErr = "ERROR: (OperationNotAllowed) Operation 'Run Command' is not allowed on VM since the VM is deallocated." } }
        InModuleScope DbHubDemo { Register-DemoActivitySwitch -VmName 'archost01' }
        $reached = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoActivityQuiet -Config $Config -ActivityProfile (Get-DemoActivityProfile -Config $Config) -VmName 'sqlvm01', 'archost01' -RequestedBy 'deploy' -PassThru } | Where-Object { $_.Outcome -eq 'Sent' })
        $reached | Should -BeNullOrEmpty
        InModuleScope DbHubDemo { @(Get-DemoActivitySwitchVm) } | Should -Be @('archost01') -Because 'sqlvm01 was noted only for this send, which Azure refused'
    }
}

Describe 'The interim baseline on a VM the run started (re-review of PR 16, 2026-11-04)' {
    BeforeEach {
        $script:bodies = [System.Collections.Generic.List[hashtable]]::new()
        $script:states = [System.Collections.Generic.Queue[object]]::new()
        $script:reads = 0
        Mock -ModuleName DbHubDemo -CommandName Write-DemoLog -MockWith { }
        Mock -ModuleName DbHubDemo -CommandName Start-Sleep -MockWith { }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoAz -MockWith {
            $bodyPath = ([string]$ArgumentList[[array]::IndexOf($ArgumentList, '--body') + 1]).TrimStart('@')
            $script:bodies.Add((Get-Content -LiteralPath $bodyPath -Raw | ConvertFrom-Json -AsHashtable))
            [pscustomobject]@{ ExitCode = 0; StdOut = '{}'; StdErr = '' }
        }
        Mock -ModuleName DbHubDemo -CommandName Get-DemoRunCommandState -MockWith {
            $script:reads++
            if ($script:states.Count -gt 1) {
                return $script:states.Dequeue()
            }
            $script:states.Peek()
        }
        InModuleScope DbHubDemo { Clear-DemoActivitySwitch }

        function New-StateLine([string] $Target, [string] $Status, [string] $Message, [int] $Attempts) {
            'DBHUBDEMO-WORKLOAD ' + ([ordered]@{ marker = 'DBHUBDEMO-WORKLOAD'; action = 'Runner'; status = $Status; message = $Message; evidence = [ordered]@{ target = $Target; exitCode = 0; attempts = $Attempts } } | ConvertTo-Json -Depth 4 -Compress)
        }
    }

    AfterEach {
        InModuleScope DbHubDemo { Clear-DemoActivitySwitch }
    }

    It 'sends a retrying interim to a VM the run started, waits until the VM has set it, and reports each target' {
        # Reviewer: one attempt usually lost the race with the VM's SQL Server, and nothing waited for it.
        $config = New-TestConfig
        $records = @(InModuleScope DbHubDemo -Parameters @{ Config = $config } { Invoke-DemoActivityQuiet -Config $Config -ActivityProfile (Get-DemoActivityProfile -Config $Config) -VmName 'sqlvm01' -RequestedBy 'start-demo' -Started -PassThru })
        @($records | ForEach-Object { $_.Outcome }) | Should -Be @('Sent', 'Sent')
        $records[0].Data.Url | Should -Match '/virtualMachines/sqlvm01/runCommands/DbHubDemo-Profile\?'
        ($records[0].Data.ExpiresUtc - $records[0].Data.SentUtc).TotalMinutes | Should -Be 10
        $sent = [string]$script:bodies[0]['properties']['source']['script']
        $sent | Should -Match 'Start-Sleep -Seconds 15'
        $request = [regex]::Match($sent, "-RequestBase64 '([A-Za-z0-9+/=]+)'").Groups[1].Value
        ([System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($request)) | ConvertFrom-Json -AsHashtable)['timeoutSeconds'] | Should -Be 120
        Should -Invoke -ModuleName DbHubDemo -CommandName Write-DemoLog -Times 1 -Exactly -ParameterFilter { $Message -eq 'sqlvm01 started, so T1 and T3 get the interim baseline before this run''s own Run Commands there: its profile host resumes the profile stored there about 2 minutes after the boot. The VM tries every 15 seconds until it''s set, for at most 10 minutes, while its SQL Server starts; business-day comes back at the end.' }

        $now = [DateTime]::UtcNow
        $script:states.Enqueue([pscustomobject]@{ Found = $true; ProvisioningState = 'Succeeded'; ExecutionState = 'Running'; StartTime = $now; Output = ''; Error = '' })
        $script:states.Enqueue([pscustomobject]@{ Found = $true; ProvisioningState = 'Succeeded'; ExecutionState = 'Succeeded'; StartTime = $now; Output = (@((New-StateLine 'T1' 'Pass' 'profile set: Pass' 4), (New-StateLine 'T3' 'Pass' 'profile set: Pass' 1)) -join "`n"); Error = '' })
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config; Records = $records } { Wait-DemoActivityInterim -Config $Config -ActivityProfile (Get-DemoActivityProfile -Config $Config) -Record $Records -CheckPrefix 'START' -PollSeconds 1 })
        @($results | ForEach-Object { $_.checkId }) | Should -Be @('START.INTERIM_T1', 'START.INTERIM_T3')
        @($results | ForEach-Object { $_.status }) | Should -Be @('Pass', 'Pass')
        $results[0].message | Should -BeLike 'T1: the interim baseline is set on sqlvm01, which this run started, in * seconds and 4 attempt(s), before this run''s own Run Commands there; business-day comes back at the end.'
        $results[0].evidence['attempts'] | Should -Be 4
        $script:reads | Should -Be 2 -Because 'it waited while the Run Command ran'
        Should -Invoke -ModuleName DbHubDemo -CommandName Write-DemoLog -Times 1 -Exactly -ParameterFilter { $Message -eq 'Waiting for the interim baseline on sqlvm01, which this run started, before its own Run Commands there: at most 13 minutes.' }
    }

    It 'reports a bound that passed, a failure, and a refused request as a Warning with the commands, and a target without a runner as Not selected' {
        $config = New-TestConfig
        $expires = [DateTime]::UtcNow.AddMinutes(10)
        $data = [pscustomobject]@{ Url = 'https://management.azure.com/x/DbHubDemo-Profile?api-version=1'; NotBefore = [DateTime]::UtcNow.AddMinutes(-1); SentUtc = [DateTime]::UtcNow; ExpiresUtc = $expires }
        $records = @(
            [pscustomobject]@{ Target = 'T1'; VmName = 'sqlvm01'; Outcome = 'Sent'; Detail = 'sent'; Data = $data; Seconds = 0 }
            [pscustomobject]@{ Target = 'T3'; VmName = 'sqlvm01'; Outcome = 'Sent'; Detail = 'sent'; Data = $data; Seconds = 0 }
            [pscustomobject]@{ Target = 'T2'; VmName = 'archost01'; Outcome = 'Sent'; Detail = 'sent'; Data = $data; Seconds = 0 }
            [pscustomobject]@{ Target = 'T4'; VmName = 'sqlvm01'; Outcome = 'NotSent'; Detail = 'Azure didn''t accept the Run Command on sqlvm01: (Conflict) busy'; Data = $null; Seconds = 0 }
        )
        $script:waited = 0
        Mock -ModuleName DbHubDemo -CommandName Wait-DemoProfileRunCommand -MockWith {
            $script:waited = $WaitSeconds
            foreach ($item in $Record) {
                $outcome = switch ($item.Target) { 'T1' { 'TimedOut' } 'T3' { 'Failed' } 'T2' { 'NotSetUp' } default { $item.Outcome } }
                [pscustomobject]@{ Target = $item.Target; VmName = $item.VmName; Outcome = $outcome; Detail = $(if ($outcome -eq 'Failed') { 'runner profile set --target T3 failed with exit code 1: Login failed.' } elseif ($outcome -eq 'NotSetUp') { 'T2 isn''t set up yet' } else { $item.Detail }); Data = $null; Seconds = 760 }
            }
        }
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config; Records = $records } { Wait-DemoActivityInterim -Config $Config -ActivityProfile (Get-DemoActivityProfile -Config $Config) -Record $Records -CheckPrefix 'DEPLOY' })
        # At most until the 10-minute expiry, plus one attempt's 2 minutes and 30 seconds.
        $script:waited | Should -BeGreaterThan 740
        $script:waited | Should -BeLessOrEqual 751
        @($results | ForEach-Object { '{0}={1}' -f $_.checkId, $_.status }) | Should -Be @('DEPLOY.INTERIM_T1=Warning', 'DEPLOY.INTERIM_T3=Warning', 'DEPLOY.INTERIM_T2=Not selected', 'DEPLOY.INTERIM_T4=Warning')
        $results[0].message | Should -Be ('T1: the interim baseline on sqlvm01, which this run started, wasn''t set within {0} seconds. This run''s own Run Commands there went on, so the profile stored there could run its incidents beside them.' -f $script:waited)
        $results[0].remediation | Should -Be './scripts/validate.ps1 -Area Workload -Target T1 says whether T1''s runner answers now. If this run''s switch to business-day (DEPLOY.INCIDENTS_T1) didn''t pass, set it once it does: ./scripts/demo-control.ps1 -Target T1 -Scenario business-day -Duration 240.'
        $results[1].message | Should -Be 'T3: the interim baseline couldn''t be set on sqlvm01, which this run started: runner profile set --target T3 failed with exit code 1: Login failed. This run''s own Run Commands there went on, so the profile stored there could run its incidents beside them.'
        $results[3].message | Should -Match 'Azure didn''t accept the Run Command on sqlvm01'
        $results[3].remediation | Should -Match ([regex]::Escape('./scripts/demo-control.ps1 -Target T4 -Scenario business-day -Duration 240'))
    }

    It 'waits for nothing with a profile without incidents, or without records' {
        Mock -ModuleName DbHubDemo -CommandName Wait-DemoProfileRunCommand -MockWith { throw 'nothing to wait for' }
        @(InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig -ActivityProfile 'baseline') } { Wait-DemoActivityInterim -Config $Config -ActivityProfile (Get-DemoActivityProfile -Config $Config) -Record @([pscustomobject]@{ Target = 'T1'; VmName = 'sqlvm01'; Outcome = 'Sent'; Detail = ''; Data = $null; Seconds = 0 }) -CheckPrefix 'START' }) | Should -BeNullOrEmpty
        @(InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig) } { Wait-DemoActivityInterim -Config $Config -ActivityProfile (Get-DemoActivityProfile -Config $Config) -Record @() -CheckPrefix 'START' }) | Should -BeNullOrEmpty
    }

    It 'reports T2''s guest held by a golden capture, or not running, as Not selected with the reason, never a Warning (review of PR 17)' {
        $data = [pscustomobject]@{ Url = 'https://management.azure.com/x/DbHubDemo-Profile?api-version=1'; NotBefore = [DateTime]::UtcNow.AddMinutes(-1); SentUtc = [DateTime]::UtcNow; ExpiresUtc = [DateTime]::UtcNow.AddMinutes(10) }
        Mock -ModuleName DbHubDemo -CommandName Wait-DemoProfileRunCommand -MockWith {
            foreach ($item in $Record) {
                [pscustomobject]@{ Target = $item.Target; VmName = $item.VmName; Outcome = 'GuestOff'; Detail = 'a golden capture is in progress on archost01: it turned T2''s activity off first, and the guest stays off and air-gapped until the capture returns it to service (GOLDEN.CAPTURE.SOURCE)'; Data = $null; Seconds = 9 }
            }
        }
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig); Data = $data } { Wait-DemoActivityInterim -Config $Config -ActivityProfile (Get-DemoActivityProfile -Config $Config) -Record @([pscustomobject]@{ Target = 'T2'; VmName = 'archost01'; Outcome = 'Sent'; Detail = 'sent'; Data = $Data; Seconds = 0 }) -CheckPrefix 'START' })
        $results.Count | Should -Be 1
        $results[0].checkId | Should -Be 'START.INTERIM_T2'
        $results[0].status | Should -Be 'Not selected'
        $results[0].message | Should -Be 'T2: no interim baseline to set on archost01: a golden capture is in progress on archost01: it turned T2''s activity off first, and the guest stays off and air-gapped until the capture returns it to service (GOLDEN.CAPTURE.SOURCE)'
        $results[0].evidence['outcome'] | Should -Be 'GuestOff'
    }

    It 'skips T2''s interim, Not selected, when the golden source''s release left the guest off, and only then (review of PR 17)' {
        $activity = InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig) } { Get-DemoActivityProfile -Config $Config }
        $skip = {
            param($Release, [string] $Prefix = 'START', $UsedProfile = $activity)
            InModuleScope DbHubDemo -Parameters @{ Activity = $UsedProfile; Release = $Release; Prefix = $Prefix } { Get-DemoGoldenHeldInterimResult -ActivityProfile $Activity -Release $Release -CheckPrefix $Prefix }
        }
        $held = New-DemoResult -CheckId 'T2.GOLDEN.SOURCE' -Area 't2' -Target 'T2' -Status 'Warning' -Message 'archost01 is the source of snap-1, and its guest stays air-gapped: a golden capture is in progress on this host.' -Evidence ([ordered]@{ snapshots = @('snap-1'); captureInProgress = $true })
        $result = & $skip $held
        $result.checkId | Should -Be 'START.INTERIM_T2'
        $result.status | Should -Be 'Not selected'
        $result.message | Should -Be 'T2: no interim baseline to set on archost01, and none to wait for: a golden capture is in progress on archost01: it turned T2''s activity off first, and the guest stays off and air-gapped until the capture returns it to service (GOLDEN.CAPTURE.SOURCE).'
        $result.evidence['release'] | Should -Be 'Warning'

        $failed = New-DemoResult -CheckId 'T2.GOLDEN.SOURCE' -Area 't2' -Target 'T2' -Status 'Fail' -Message 'archost01 is a golden snapshot''s source, and its guest couldn''t be reconnected: the Run Command failed.' -Evidence ([ordered]@{ snapshots = @('snap-1') })
        $result = & $skip $failed 'DEPLOY'
        $result.checkId | Should -Be 'DEPLOY.INTERIM_T2'
        $result.message | Should -Be 'T2: no interim baseline to set on archost01, and none to wait for: the golden source''s release failed (T2.GOLDEN.SOURCE says why), so its guest is still off and air-gapped.'

        # A released guest gets its interim: a Pass, or a Warning that only couldn't tag the snapshot.
        & $skip (New-DemoResult -CheckId 'T2.GOLDEN.SOURCE' -Area 't2' -Target 'T2' -Status 'Pass' -Message 'reconnected' -Evidence ([ordered]@{ snapshots = @('snap-1') })) | Should -BeNullOrEmpty
        & $skip (New-DemoResult -CheckId 'T2.GOLDEN.SOURCE' -Area 't2' -Target 'T2' -Status 'Warning' -Message 'reconnected; the release wasn''t recorded on snap-1' -Evidence ([ordered]@{ snapshots = @('snap-1') })) | Should -BeNullOrEmpty
        & $skip $null | Should -BeNullOrEmpty
        & $skip $held 'START' (InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig -ActivityProfile 'baseline') } { Get-DemoActivityProfile -Config $Config }) | Should -BeNullOrEmpty -Because 'a profile without incidents has no interim'
    }
}

Describe 'The interim baseline''s request when Azure doesn''t confirm it (the rehearsal at d715e90f, 2026-12-10)' {
    BeforeEach {
        # The rehearsal: sqlvm01's interim went out as sqlvm01 reported running, while Azure updated every Run Command there
        # after the boot; the Azure CLI didn't finish within 60 seconds, nothing sent the request again, and START.INTERIM_T1,
        # T3, T4, and T5 were Warnings.
        $script:calls = [System.Collections.Generic.List[string]]::new()
        $script:bodies = [System.Collections.Generic.List[string]]::new()
        $script:puts = [System.Collections.Generic.Queue[object]]::new()
        $script:states = [System.Collections.Generic.Queue[object]]::new()
        $script:stamps = [System.Collections.Generic.List[string]]::new()
        $script:timeout = [pscustomobject]@{ ExitCode = -1; StdOut = ''; StdErr = 'The Azure CLI did not finish within 60 seconds and was stopped.' }
        Mock -ModuleName DbHubDemo -CommandName Write-DemoLog -MockWith { }
        Mock -ModuleName DbHubDemo -CommandName Start-Sleep -MockWith { }
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoAz -MockWith {
            $bodyPath = ([string]$ArgumentList[[array]::IndexOf($ArgumentList, '--body') + 1]).TrimStart('@')
            $script:bodies.Add((Get-Content -LiteralPath $bodyPath -Raw))
            $script:calls.Add('put')
            if ($script:puts.Count -gt 0) {
                return $script:puts.Dequeue()
            }
            [pscustomobject]@{ ExitCode = 0; StdOut = '{}'; StdErr = '' }
        }
        Mock -ModuleName DbHubDemo -CommandName Get-DemoRunCommandState -MockWith {
            $script:stamps.Add([string]$PesterBoundParameters['Stamp'])
            $state = if ($script:states.Count -gt 1) { $script:states.Dequeue() } else { $script:states.Peek() }
            $script:calls.Add(('read {0}{1}' -f $state.ProvisioningState, $(if ($state.Holds) { ' holds' } else { '' })))
            $state
        }
        InModuleScope DbHubDemo { Clear-DemoActivitySwitch }

        function New-RequestState([string] $Provisioning, [bool] $Holds, [string] $Execution, [datetime] $Start, [string] $Output = '') {
            [pscustomobject]@{ Found = $true; NotFound = $false; ProvisioningState = $Provisioning; ExecutionState = $Execution; ExitCode = 0; StartTime = $Start; Output = $Output; Error = ''; Holds = $Holds }
        }

        function New-SetLine {
            @(foreach ($target in 'T1', 'T3') {
                    'DBHUBDEMO-WORKLOAD ' + ([ordered]@{ marker = 'DBHUBDEMO-WORKLOAD'; action = 'Runner'; status = 'Pass'; message = 'profile set: Pass'; evidence = [ordered]@{ target = $target; exitCode = 0; attempts = 2 } } | ConvertTo-Json -Depth 4 -Compress)
                }) -join "`n"
        }

        function Send-Interim([System.Collections.IDictionary] $Config) {
            @(InModuleScope DbHubDemo -Parameters @{ Config = $Config } { Invoke-DemoActivityQuiet -Config $Config -ActivityProfile (Get-DemoActivityProfile -Config $Config) -VmName 'sqlvm01' -RequestedBy 'start-demo' -Started -PassThru })
        }

        function Wait-Interim([System.Collections.IDictionary] $Config, [object[]] $Records) {
            @(InModuleScope DbHubDemo -Parameters @{ Config = $Config; Records = $Records } { Wait-DemoActivityInterim -Config $Config -ActivityProfile (Get-DemoActivityProfile -Config $Config) -Record $Records -CheckPrefix 'START' -PollSeconds 1 })
        }
    }

    AfterEach {
        InModuleScope DbHubDemo { Clear-DemoActivitySwitch }
    }

    It 'reads the Run Command before it sends the request again, never while Azure still updates it, and the Pass says so' {
        $config = New-TestConfig
        $script:puts.Enqueue($script:timeout)
        $records = Send-Interim $config
        @($records | ForEach-Object { $_.Outcome }) | Should -Be @('Unconfirmed', 'Unconfirmed')
        $stamp = [string]$records[0].Data.Stamp
        $stamp | Should -Match '^\[long\]\d+$'
        $script:bodies[0].Contains($stamp) | Should -BeTrue -Because 'the stamp is the request''s expiry, as its script writes it'
        Should -Invoke -ModuleName DbHubDemo -CommandName Write-DemoLog -Times 1 -Exactly -ParameterFilter { $Message -like 'sqlvm01 started, so T1 and T3 get the interim baseline * Azure didn''t confirm the request on sqlvm01 (The Azure CLI did not finish within 60 seconds and was stopped): the wait reads its Run Command, and sends the same request again only when Azure doesn''t have it, within the same bound.' }
        InModuleScope DbHubDemo { @(Get-DemoActivitySwitchVm) } | Should -Be @('sqlvm01') -Because 'Azure may have the request, so the run''s switch still brings the profile back there'

        $now = [DateTime]::UtcNow
        $before = $now.AddHours(-20)
        # sqlvm01's boot: Azure updates every Run Command there, and the one there still holds the earlier request.
        $script:states.Enqueue((New-RequestState 'Updating' $false 'Succeeded' $before))
        $script:states.Enqueue((New-RequestState 'Succeeded' $false 'Succeeded' $before))
        # The request sent again: Azure holds it, but the instance view is still the earlier execution's until it starts.
        $script:states.Enqueue((New-RequestState 'Updating' $true 'Succeeded' $before))
        $script:states.Enqueue((New-RequestState 'Succeeded' $true 'Succeeded' $now (New-SetLine)))
        $results = Wait-Interim $config $records

        $script:calls | Should -Be @('put', 'read Updating', 'read Succeeded', 'put', 'read Updating holds', 'read Succeeded holds') -Because 'nothing goes again while Azure updates the Run Commands, and a send again follows a read that shows Azure doesn''t have the request'
        $script:bodies[1] | Should -BeExactly $script:bodies[0] -Because 'the same request goes again: its expiry, and so the caller''s bound, stay the first send''s'
        @($script:stamps | Select-Object -Unique) | Should -Be @($stamp)
        @($results | ForEach-Object { '{0}={1}' -f $_.checkId, $_.status }) | Should -Be @('START.INTERIM_T1=Pass', 'START.INTERIM_T3=Pass')
        $results[0].message | Should -BeLike 'T1: the interim baseline is set on sqlvm01, which this run started, in * seconds and 2 attempt(s), before this run''s own Run Commands there; business-day comes back at the end. Its request needed a retry: Azure didn''t confirm the first send (The Azure CLI did not finish within 60 seconds and was stopped), so this run read the Run Command before each new send, and Azure had the request after 2 sends.'
        $results[0].evidence['requests'] | Should -Be 2
        $results[0].evidence['requestConfirmedBy'] | Should -Be 'resend'
        $results[0].evidence['requestError'] | Should -Be 'The Azure CLI did not finish within 60 seconds and was stopped'
        Should -Invoke -ModuleName DbHubDemo -CommandName Write-DemoLog -Times 1 -Exactly -ParameterFilter { $Message -eq 'Waiting for the interim baseline on sqlvm01, which this run started, before its own Run Commands there: at most 13 minutes.' }
        Should -Invoke -ModuleName DbHubDemo -CommandName Write-DemoLog -Times 1 -Exactly -ParameterFilter { $Message -eq 'sqlvm01: a read shows Azure doesn''t have the request to set baseline (the last send: The Azure CLI did not finish within 60 seconds and was stopped), so the same request goes again, send 2 of at most 4, within the same bound.' }
    }

    It 'doesn''t send the request again when a read shows Azure took it although the Azure CLI didn''t say so' {
        $config = New-TestConfig
        $script:puts.Enqueue($script:timeout)
        $records = Send-Interim $config
        $now = [DateTime]::UtcNow
        $script:states.Enqueue((New-RequestState 'Succeeded' $true 'Running' $now))
        $script:states.Enqueue((New-RequestState 'Succeeded' $true 'Succeeded' $now (New-SetLine)))
        $results = Wait-Interim $config $records

        $script:calls | Should -Be @('put', 'read Succeeded holds', 'read Succeeded holds') -Because 'a request Azure took is never sent twice'
        @($results | ForEach-Object { $_.status }) | Should -Be @('Pass', 'Pass')
        $results[0].message | Should -BeLike '*; business-day comes back at the end. Its request needed no second send: the first ended without Azure''s answer (The Azure CLI did not finish within 60 seconds and was stopped), and a read of the Run Command then showed Azure had it.'
        $results[0].evidence['requests'] | Should -Be 1
        $results[0].evidence['requestConfirmedBy'] | Should -Be 'read'
        Should -Invoke -ModuleName DbHubDemo -CommandName Write-DemoLog -Times 1 -Exactly -ParameterFilter { $Message -eq 'sqlvm01: a read of its Run Command shows Azure has the request to set baseline after all, so it isn''t sent again; this run waits for it.' }
    }

    It 'keeps today''s Warning, with its number of tries, when Azure never takes the request: a read before each send, 4 sends at most' {
        $config = New-TestConfig
        $conflict = [pscustomobject]@{ ExitCode = 1; StdOut = ''; StdErr = '(Conflict) The request failed due to conflict with a concurrent request.' }
        $script:puts.Enqueue($script:timeout)
        foreach ($i in 1..4) {
            $script:puts.Enqueue($conflict)
        }
        $records = Send-Interim $config
        $script:clock = [DateTime]::UtcNow
        Mock -ModuleName DbHubDemo -CommandName Get-DemoUtcNow -MockWith { $script:clock = $script:clock.AddSeconds(30); $script:clock }
        $script:states.Enqueue((New-RequestState 'Succeeded' $false 'Succeeded' ([DateTime]::UtcNow.AddHours(-20))))
        $results = Wait-Interim $config $records

        @($script:calls | Select-Object -First 8) | Should -Be @('put', 'read Succeeded', 'put', 'read Succeeded', 'put', 'read Succeeded', 'put', 'read Succeeded')
        @($script:calls | Where-Object { $_ -eq 'put' }).Count | Should -Be 4 -Because 'a request goes 4 times at most'
        @($results | ForEach-Object { '{0}={1}' -f $_.checkId, $_.status }) | Should -Be @('START.INTERIM_T1=Warning', 'START.INTERIM_T3=Warning')
        $results[0].message | Should -Be 'T1: the interim baseline couldn''t be set on sqlvm01, which this run started: Azure didn''t accept the Run Command on sqlvm01 in 4 tries: (Conflict) The request failed due to conflict with a concurrent request. This run''s own Run Commands there went on, so the profile stored there could run its incidents beside them.'
        $results[0].evidence['requests'] | Should -Be 4
        $results[0].evidence['requestConfirmedBy'] | Should -BeExactly ''
    }

    It 'sends nothing again once the request couldn''t start 90 seconds before its expiry, so the bound holds, and its Warning is today''s' {
        $config = New-TestConfig
        $script:puts.Enqueue($script:timeout)
        $records = Send-Interim $config
        $script:clock = ([datetime]$records[0].Data.ExpiresUtc).AddSeconds(-89)
        Mock -ModuleName DbHubDemo -CommandName Get-DemoUtcNow -MockWith { $script:clock = $script:clock.AddSeconds(20); $script:clock }
        $script:states.Enqueue((New-RequestState 'Succeeded' $false 'Succeeded' ([DateTime]::UtcNow.AddHours(-20))))
        $results = Wait-Interim $config $records

        @($script:calls | Where-Object { $_ -eq 'put' }).Count | Should -Be 1
        $results[0].status | Should -Be 'Warning'
        $results[0].message | Should -Be 'T1: the interim baseline couldn''t be set on sqlvm01, which this run started: Azure didn''t accept the Run Command on sqlvm01: The Azure CLI did not finish within 60 seconds and was stopped. This run''s own Run Commands there went on, so the profile stored there could run its incidents beside them.' -Because 'that''s the rehearsal''s Warning, word for word'
        $results[0].evidence['requests'] | Should -Be 1
    }

    It 'reports a VM that isn''t running as before, conflict or not, and ends the wait at once for a refusal no read can change' {
        $config = New-TestConfig
        $script:puts.Enqueue([pscustomobject]@{ ExitCode = 1; StdOut = ''; StdErr = 'Conflict({"error":{"code":"OperationNotAllowed","message":"Operation ''runCommands/write'' is not allowed on VM ''sqlvm01'' since the VM is deallocated."}})' })
        $records = Send-Interim $config
        @($records | ForEach-Object { $_.Outcome }) | Should -Be @('NotSent', 'NotSent')
        $records[0].Detail | Should -Be 'Azure didn''t accept the Run Command on sqlvm01: sqlvm01 isn''t running'
        InModuleScope DbHubDemo { @(Get-DemoActivitySwitchVm) } | Should -BeNullOrEmpty -Because 'nothing reached a VM that isn''t running'

        $script:calls.Clear()
        $script:puts.Enqueue($script:timeout)
        $script:puts.Enqueue([pscustomobject]@{ ExitCode = 1; StdOut = ''; StdErr = 'Bad Request({"error":{"code":"InvalidParameter","message":"The value of parameter timeoutInSeconds is invalid."}})' })
        $records = Send-Interim $config
        $script:states.Enqueue((New-RequestState 'Succeeded' $false 'Succeeded' ([DateTime]::UtcNow.AddHours(-20))))
        $results = Wait-Interim $config $records

        $script:calls | Should -Be @('put', 'read Succeeded', 'put') -Because 'a refusal that no later read can change ends the wait for the request'
        $results[0].status | Should -Be 'Warning'
        $results[0].message | Should -Be 'T1: the interim baseline couldn''t be set on sqlvm01, which this run started: Azure didn''t accept the Run Command on sqlvm01 in 2 tries: Bad Request({"error":{"code":"InvalidParameter","message":"The value of parameter timeoutInSeconds is invalid."}}). This run''s own Run Commands there went on, so the profile stored there could run its incidents beside them.'
    }

    It 'counts a request it sent again as its own when a read can''t show the Run Command''s script' {
        # Learn's read returns the script; should one not, Holds can't tell, and only a script with another request blocks.
        $config = New-TestConfig
        $script:puts.Enqueue($script:timeout)
        $records = Send-Interim $config
        $now = [DateTime]::UtcNow
        $unknown = { param([string] $Execution, [datetime] $Start, [string] $Output = '') [pscustomobject]@{ Found = $true; NotFound = $false; ProvisioningState = 'Succeeded'; ExecutionState = $Execution; ExitCode = 0; StartTime = $Start; Output = $Output; Error = ''; Holds = $null } }
        $script:states.Enqueue((& $unknown 'Succeeded' $now.AddHours(-20)))
        $script:states.Enqueue((& $unknown 'Succeeded' $now (New-SetLine)))
        $results = @(InModuleScope DbHubDemo -Parameters @{ Config = $config; Records = $records } { Wait-DemoProfileRunCommand -Config $Config -Record $Records -WaitSeconds 70 -PollSeconds 1 })

        $script:calls | Should -Be @('put', 'read Succeeded', 'put', 'read Succeeded')
        @($results | ForEach-Object { $_.Outcome }) | Should -Be @('Set', 'Set')
        $results[0].Request.ConfirmedBy | Should -Be 'resend'
        $results[0].Request.Sends | Should -Be 2
    }
}

Describe 'Get-DemoRunCommandState -Stamp: whether Azure holds a request (2026-12-10)' {
    It 'says whether the Run Command''s script holds the request''s stamp, and never returns the script' {
        $script:held = '$dbhubNotAfter = New-Object -TypeName System.DateTime -ArgumentList ([long]639012345678901234), ([System.DateTimeKind]::Utc)'
        $script:readFails = $false
        $script:noScript = $false
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoAz -MockWith {
            if ($script:readFails) {
                return [pscustomobject]@{ ExitCode = 1; StdOut = ''; StdErr = '(TooManyRequests) The request is being throttled.' }
            }
            $properties = [ordered]@{ provisioningState = 'Updating'; instanceView = [ordered]@{ executionState = 'Pending' } }
            if (-not $script:noScript) {
                $properties['source'] = [ordered]@{ script = $script:held }
            }
            [pscustomobject]@{ ExitCode = 0; StdErr = ''; StdOut = ([ordered]@{ properties = $properties } | ConvertTo-Json -Depth 5 -Compress) }
        }
        $read = {
            param([string] $Stamp)
            InModuleScope DbHubDemo -Parameters @{ Stamp = $Stamp } { Get-DemoRunCommandState -SubscriptionId '11111111-2222-3333-4444-555555555555' -Url 'https://management.azure.com/x/runCommands/DbHubDemo-Profile?api-version=2024-07-01' -Stamp $Stamp }
        }

        $state = & $read '[long]639012345678901234'
        $state.Holds | Should -BeTrue
        $state.ProvisioningState | Should -Be 'Updating'
        $state.PSObject.Properties.Name | Should -Not -Contain 'Script'
        (& $read '[long]639012345678901235').Holds | Should -BeFalse -Because 'another request''s stamp'
        (& $read '').Holds | Should -BeNullOrEmpty -Because 'without a stamp nothing is checked'
        $script:noScript = $true
        (& $read '[long]639012345678901234').Holds | Should -BeNullOrEmpty -Because 'a read without the script can''t tell'
        $script:noScript = $false
        $script:readFails = $true
        (& $read '[long]639012345678901234').Holds | Should -BeFalse -Because 'a read that failed shows no request'
        $stamp = InModuleScope DbHubDemo { Get-DemoProfileRunCommandStamp -NotAfterUtc ([datetime]::new(639012345678901234, [System.DateTimeKind]::Utc)) }
        $stamp | Should -BeExactly '[long]639012345678901234'
        $script:held.Contains($stamp) | Should -BeTrue
    }
}

Describe 'Complete-DemoDeploymentRun sends a switch the run didn''t get to (Ctrl+C, an error)' {
    BeforeEach {
        $script:out = Join-Path -Path $TestDrive -ChildPath ('out-' + [guid]::NewGuid().ToString('N'))
        Mock -ModuleName DbHubDemo -CommandName Write-Host -MockWith { }
        Mock -ModuleName DbHubDemo -CommandName Write-DemoLog -MockWith { }
        Mock -ModuleName DbHubDemo -CommandName Enter-DemoKeepAwake -MockWith { $true }
        Mock -ModuleName DbHubDemo -CommandName Start-DemoProgressPageWriter -MockWith { $null }
        Mock -ModuleName DbHubDemo -CommandName Open-DemoProgressPage -MockWith { 'The status page is open in your browser.' }
        Mock -ModuleName DbHubDemo -CommandName Get-DemoRunEnvironment -MockWith { [pscustomobject]@{ GitHubActions = $false; Ci = $false; Interactive = $true; Codespaces = $false; Windows = $true } }
        Mock -ModuleName DbHubDemo -CommandName Get-DemoDeploymentState -MockWith { throw 'a stopped run makes no Azure call' }
        Mock -ModuleName DbHubDemo -CommandName Send-DemoProfileRunCommand -MockWith { foreach ($item in $Target) { New-ProfileRecord $item 'Sent' } }
        InModuleScope DbHubDemo { Clear-DemoActivitySwitch }
    }

    It 'sends business-day to what the stopped run left on the interim baseline, without waiting, and nothing after a run that switched' {
        $config = New-TestConfig
        $run = Start-DemoDeploymentRun -Config $config -WaitForT2 -OutputDirectory $script:out -Confirm:$false
        InModuleScope DbHubDemo { Register-DemoActivitySwitch -VmName 'sqlvm01'; Register-DemoActivitySwitch -VmName 'archost01' }
        $outcome = Complete-DemoDeploymentRun -Run $run -Config $config -Result @() -Stopped
        $outcome.Kind | Should -Be 'NotDone'
        Should -Invoke -ModuleName DbHubDemo -CommandName Send-DemoProfileRunCommand -Times 1 -Exactly -ParameterFilter { $WaitSeconds -eq 0 -and $ProfileName -eq 'business-day' -and (@($Target) -join ',') -eq 'T1,T3,T2' -and $RequestedBy -eq 'deploy' }
        Should -Invoke -ModuleName DbHubDemo -CommandName Write-DemoLog -Times 1 -Exactly -ParameterFilter { $Level -eq 'Warning' -and $Message -like 'The run stopped before its end, so business-day was sent to sqlvm01 and archost01 without waiting*' }
        $outcome.Activity | Should -BeLike 'Activity: business-day: bounded incidents at fixed minutes every hour*'
        $model = Get-Content -LiteralPath $run.ProgressPath -Raw | ConvertFrom-Json -AsHashtable -Depth 20
        $model['run']['activity'] | Should -Be $outcome.Activity

        $second = Start-DemoDeploymentRun -Config $config -WaitForT2 -OutputDirectory ($script:out + '-second') -Confirm:$false
        Complete-DemoDeploymentRun -Run $second -Config $config -Result @() -Stopped | Out-Null
        Should -Invoke -ModuleName DbHubDemo -CommandName Send-DemoProfileRunCommand -Times 1 -Exactly -Because 'nothing is pending after the first'
    }

    It 'puts the Activity line in DONE''s "Where to look"' {
        $outcome = [pscustomobject]@{ Kind = 'Done'; ExitCode = 0; Minutes = 64; Reason = ''; Next = ''; NextCommand = ''; Optional = @(); Notes = @(); Resume = ''; Missing = @(); Confirm = @(); Activity = 'Activity: business-day: bounded incidents at fixed minutes every hour.' }
        $lines = @(InModuleScope DbHubDemo -Parameters @{ Outcome = $outcome } { Get-DemoDeploymentOutcomeLine -Outcome $Outcome })
        $where = [array]::IndexOf($lines, @($lines | Where-Object { $_ -like 'Where to look:*' })[0])
        $where | Should -BeGreaterOrEqual 0
        $lines[$where + 1] | Should -Be 'Activity: business-day: bounded incidents at fixed minutes every hour.'
    }
}

Describe 'stop-demo.ps1''s bounded steps (2026-11-03)' {
    BeforeEach {
        Mock -ModuleName DbHubDemo -CommandName Write-DemoLog -MockWith { }
        Mock -ModuleName DbHubDemo -CommandName Start-Sleep -MockWith { }
    }

    It 'reports a profile that isn''t off: <Outcome>, deallocated <Deallocated>' -ForEach @(
        @{ Outcome = 'Set'; Deallocated = $true; Status = 'Pass'; Pattern = '^T1: the activity profile is off\.' }
        @{ Outcome = 'NotSetUp'; Deallocated = $true; Status = 'Not selected'; Pattern = '^T1: T1 doesn''t drive T1 yet|^T1: ' }
        @{ Outcome = 'TimedOut'; Deallocated = $true; Status = 'Warning'; Pattern = '^T1: turning the activity profile off didn''t finish within 180 seconds \(sqlvm01 is busy, for example with an incident in progress\), so sqlvm01 was deallocated anyway \(STOP\.VM_SQLVM01\), which stops the incident with it\.' }
        @{ Outcome = 'TimedOut'; Deallocated = $false; Status = 'Warning'; Pattern = '^T1: turning the activity profile off didn''t finish within 180 seconds \(sqlvm01 is busy, for example with an incident in progress\), and sqlvm01 wasn''t deallocated either \(STOP\.VM_SQLVM01\)' }
        @{ Outcome = 'Failed'; Deallocated = $true; Status = 'Warning'; Pattern = '^T1: the activity profile couldn''t be set to off: the runner said no, so sqlvm01 was deallocated anyway' }
    ) {
        $record = New-ProfileRecord 'T1' $Outcome 'the runner said no'
        $result = InModuleScope DbHubDemo -Parameters @{ Record = $record; Failed = (-not $Deallocated) } { ConvertTo-DemoStopProfileResult -Record $Record -WaitSeconds 180 -DeallocationFailed:$Failed }
        $result.checkId | Should -Be 'STOP.PROFILE_T1'
        $result.status | Should -Be $Status
        $result.message | Should -Match $Pattern
    }

    It 'reports T2''s guest that isn''t running as Not selected: nothing to turn off there (GuestOff, review of PR 17)' {
        $record = New-ProfileRecord 'T2' 'GuestOff' 'T2''s guest on archost01 isn''t running, so no activity runs there'
        $result = InModuleScope DbHubDemo -Parameters @{ Record = $record } { ConvertTo-DemoStopProfileResult -Record $Record -WaitSeconds 180 }
        $result.checkId | Should -Be 'STOP.PROFILE_T2'
        $result.status | Should -Be 'Not selected'
        $result.message | Should -Be 'T2: nothing to turn off: T2''s guest on archost01 isn''t running, so no activity runs there. The profile stored in the guest ends at the auto-shutdown it was set for, and start-demo.ps1 sets its own when the guest runs again.'
    }

    It 'bounds the guest''s clean shutdown, and a time-out is a Warning: the host''s deallocation shuts the guest down' {
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoActionRunCommand -MockWith { [pscustomobject]@{ ExitCode = -1; StdOut = ''; StdErr = 'The Azure CLI did not finish within 180 seconds and was stopped.' } }
        $result = InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig) } { Stop-DemoGuestVm -Config $Config -TimeoutSeconds 180 -Confirm:$false }
        $result.checkId | Should -Be 'STOP.GUEST'
        $result.status | Should -Be 'Warning'
        $result.message | Should -Be 'The guest''s clean shutdown didn''t finish within 180 seconds (archost01 is busy, for example with an incident in the guest), so the stop went on: archost01 is deallocated anyway, and its automatic stop action (ShutDown) shuts the guest down.'
        Should -Invoke -ModuleName DbHubDemo -CommandName Invoke-DemoActionRunCommand -Times 1 -Exactly -ParameterFilter { $TimeoutSeconds -eq 180 -and $VmName -eq 'archost01' }
    }

    It 'stops retrying a busy VM at the bound with a time-out, not the last 409, and keeps today''s retries without one' {
        $script:azCalls = [System.Collections.Generic.List[object]]::new()
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoAz -MockWith { $script:azCalls.Add($PesterBoundParameters['TimeoutSeconds']); [pscustomobject]@{ ExitCode = 1; StdOut = ''; StdErr = 'ERROR: (Conflict) Another operation is in progress.' } }
        Mock -ModuleName DbHubDemo -CommandName Get-DemoConflictDelay -MockWith { 40 }
        $run = InModuleScope DbHubDemo { Invoke-DemoActionRunCommand -SubscriptionId '11111111-2222-3333-4444-555555555555' -ResourceGroupName 'rg-dbhub-demo' -VmName 'archost01' -Script 'Write-Output 1' -TimeoutSeconds 30 }
        $run.ExitCode | Should -Be -1 -Because 'the bound ran out, as when the CLI itself is stopped at it (review of PR 16)'
        $run.StdErr | Should -Be 'The Run Command on archost01 did not finish within 30 seconds: the VM stayed busy (409 Conflict, another operation in progress) until the bound. ERROR: (Conflict) Another operation is in progress.'
        $script:azCalls.Count | Should -Be 1 -Because 'the next try would start after the bound'
        [int]$script:azCalls[0] | Should -BeGreaterThan 0
        [int]$script:azCalls[0] | Should -BeLessOrEqual 30

        $script:azCalls.Clear()
        $unbounded = InModuleScope DbHubDemo { Invoke-DemoActionRunCommand -SubscriptionId '11111111-2222-3333-4444-555555555555' -ResourceGroupName 'rg-dbhub-demo' -VmName 'archost01' -Script 'Write-Output 1' }
        $script:azCalls.Count | Should -Be 10
        @($script:azCalls | Where-Object { $null -ne $_ }) | Should -BeNullOrEmpty -Because 'no bound means no -TimeoutSeconds, as before'
        $unbounded.ExitCode | Should -Be 1 -Because 'without a bound, the last 409 stays what it is'
    }

    It 'reports a guest stop that a busy archost01 held past its bound as a Warning, so stop-demo.ps1 exits 0 (review of PR 16)' {
        # Reviewer: on 409s until the bound, STOP.GUEST was a Fail and stop-demo.ps1 exited 1, though the deallocation went on.
        Mock -ModuleName DbHubDemo -CommandName Invoke-DemoAz -MockWith { [pscustomobject]@{ ExitCode = 1; StdOut = ''; StdErr = 'ERROR: (Conflict) Run command extension execution is in progress. Please wait for completion before invoking a run command.' } }
        Mock -ModuleName DbHubDemo -CommandName Get-DemoConflictDelay -MockWith { 40 }
        $result = InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig) } { Stop-DemoGuestVm -Config $Config -TimeoutSeconds 30 -Confirm:$false }
        $result.checkId | Should -Be 'STOP.GUEST'
        $result.status | Should -Be 'Warning'
        $result.message | Should -Match '^The guest''s clean shutdown didn''t finish within 30 seconds \(archost01 is busy'
        $result.evidence['timedOut'] | Should -BeTrue
        Get-DemoExitCode -Result @($result) | Should -Be 0
    }
}

Describe 'Checks during business-day''s incidents (validate.ps1, 2026-11-03)' {
    It 'finds the incident due on a target at <At> UTC: <Expected>' -ForEach @(
        @{ At = '2026-11-03T14:07:00Z'; Target = @('T2'); Slack = 3; Expected = 'cpu-pressure 14:05-14:13' }
        @{ At = '2026-11-03T14:15:59Z'; Target = @('T2'); Slack = 3; Expected = 'cpu-pressure 14:05-14:13' }
        @{ At = '2026-11-03T14:16:00Z'; Target = @('T2'); Slack = 3; Expected = '' }
        @{ At = '2026-11-03T14:04:59Z'; Target = @('T2'); Slack = 3; Expected = '' }
        @{ At = '2026-11-03T14:16:30Z'; Target = @('T3', 'T1'); Slack = 3; Expected = 'resource-governance 14:15-14:20' }
        @{ At = '2026-11-03T14:08:30Z'; Target = @('T4'); Slack = 3; Expected = 'connection-surge 14:08-14:12' }
        @{ At = '2026-11-04T00:03:00Z'; Target = @('T2'); Slack = 10; Expected = 'inefficient-query 23:50-23:56' }
    ) {
        $now = [datetime]::Parse($At, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::AdjustToUniversal -bor [System.Globalization.DateTimeStyles]::AssumeUniversal)
        $incident = InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig -Unset); Target = $Target; Now = $now; Slack = $Slack } { Get-DemoScheduledIncident -Config $Config -Target $Target -NowUtc $Now -SlackMinutes $Slack }
        if (-not $Expected) {
            $incident | Should -BeNullOrEmpty
            return
        }
        ('{0} {1:HH:mm}-{2:HH:mm}' -f $incident.Scenario, $incident.StartUtc, $incident.EndUtc) | Should -Be $Expected
        $incident.ClearUtc | Should -Be $incident.EndUtc.AddMinutes($Slack)
        $incident.StartUtc.Kind | Should -Be ([System.DateTimeKind]::Utc)
    }

    It 'finds none for a profile that runs no incident on a schedule' {
        $now = [datetime]::new(2026, 11, 3, 14, 7, 0, [System.DateTimeKind]::Utc)
        foreach ($name in 'baseline', 'off', 'incident:cpu-pressure') {
            InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig -ActivityProfile $name); Now = $now } { Get-DemoScheduledIncident -Config $Config -Target 'T2' -NowUtc $Now } | Should -BeNullOrEmpty -Because $name
        }
    }

    It 'turns a Fail that a read got during an incident into a Warning that names it and when to check again' {
        $now = [datetime]::new(2026, 11, 3, 14, 7, 0, [System.DateTimeKind]::Utc)
        $fail = New-DemoResult -CheckId 'WORKLOAD.T2.COMMAND' -Area 'workload' -Target 'T2' -Status 'Fail' -Message 'The Run Command on archost01 failed: the runner timed out' -Evidence @{ operatorSeconds = 181 } -Remediation 'Run the command again.' -DocUrl 'https://learn.microsoft.com/azure/virtual-machines/windows/run-command'
        $result = InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig); Result = $fail; Now = $now } { ConvertTo-DemoIncidentAwareResult -Result $Result -Config $Config -IncidentTarget 'T2' -ValidationArea 'Workload' -NowUtc $Now }
        $result.checkId | Should -Be 'WORKLOAD.T2.COMMAND'
        $result.area | Should -Be 'workload'
        $result.target | Should -Be 'T2'
        $result.status | Should -Be 'Warning'
        $result.message | Should -Be 'The Run Command on archost01 failed: the runner timed out. It failed the way load makes a read fail (a time-out or a busy VM) during business-day''s cpu-pressure incident on T2 (14:05 to 14:13 UTC), so it''s a Warning, not a Fail.'
        $result.remediation | Should -Be 'Run ./scripts/validate.ps1 -Area Workload -Target T2 again after 14:16 UTC, once the incident has ended; a Fail then is a fault. Run the command again.'
        $result.evidence['operatorSeconds'] | Should -Be 181
        $result.evidence['failedDuringIncident'] | Should -BeTrue
        $result.evidence['downgrade'] | Should -Be 'loadFailure'
        $result.evidence['incident']['scenario'] | Should -Be 'cpu-pressure'
        $result.docUrl | Should -Be $fail.docUrl
    }

    It 'tells a failure load causes from one it can''t (review of PR 16): <Expected> for <Text>' -ForEach @(
        @{ Text = 'The runner (status --json --runs 5 --target T1) did not finish within 180 seconds and was stopped.'; Expected = $true }
        @{ Text = 'The Run Command on sqlvm01 failed: ERROR: (Conflict) Another operation is in progress.'; Expected = $true }
        @{ Text = 'Microsoft.Data.SqlClient.SqlException (0x80131904): Execution Timeout Expired. The timeout period elapsed prior to completion of the operation or the server is not responding.'; Expected = $true }
        @{ Text = 'Lock request time out period exceeded.'; Expected = $true }
        @{ Text = 'Transaction (Process ID 61) was deadlocked on lock resources with another process and has been chosen as the deadlock victim.'; Expected = $true }
        @{ Text = 'Resource ID : 1. The request limit for the database is 30 and has been reached.'; Expected = $true }
        @{ Text = 'Npgsql.PostgresException (0x80004005): 53300: sorry, too many clients already'; Expected = $true }
        @{ Text = '57014: canceling statement due to statement timeout'; Expected = $true }
        @{ Text = 'settings.json is missing; the bootstrap loader has not run on this VM.'; Expected = $false }
        @{ Text = 'The workload runner is not installed on T1 yet.'; Expected = $false }
        @{ Text = 'T1 has no T3 server in its workload settings.'; Expected = $false }
        @{ Text = 'Login failed for user ''NT AUTHORITY\SYSTEM''. The request timed out.'; Expected = $false }
        @{ Text = '28P01: password authentication failed for user "contosocare_runner"'; Expected = $false }
        @{ Text = 'sqlvm01 isn''t running (deallocated), so Run Command can''t reach it; start it first (start-demo.ps1).'; Expected = $false }
        @{ Text = 'sqlvm01 returned no workload result: no result line'; Expected = $false }
        @{ Text = ''; Expected = $false }
    ) {
        InModuleScope DbHubDemo -Parameters @{ Text = $Text } { Test-DemoLoadFailureText -Text $Text } | Should -Be $Expected
    }

    It 'reads the profile the target runs from its status, and nothing it can''t be sure of (review of PR 16)' {
        $now = [datetime]::new(2026, 11, 3, 14, 7, 0, [System.DateTimeKind]::Utc)
        $cases = [ordered]@{
            '{"target":"T2","profile":{"name":"business-day","expiresAt":"2026-11-03T18:58:00Z"},"runs":[]}' = 'business-day'
            '{"target":"T2","profile":{"name":"business-day"},"runs":[]}'                                     = 'business-day'
            '{"target":"T2","profile":{"name":"business-day","expiresAt":"2026-11-03T14:00:00Z"},"runs":[]}' = ''
            '{"target":"T2","profile":{"name":"off"},"runs":[]}'                                              = ''
            '{"target":"T2","profile":{"name":"baseline","expiresAt":"2026-11-03T18:58:00Z"},"runs":[]}'     = 'baseline'
            '..."runs":[]},"host":{"status":"Fail"}}'                                                          = ''
            ''                                                                                                 = ''
        }
        foreach ($stdout in $cases.Keys) {
            InModuleScope DbHubDemo -Parameters @{ StdOut = $stdout; Now = $now } { Get-DemoRunnerActiveProfile -StdOut $StdOut -NowUtc $Now } | Should -Be $cases[$stdout] -Because $stdout
        }
    }

    It 'takes the profile the VM''s relay read from the whole output first, which the kept tail of a status with runs no longer shows (re-review of PR 16)' {
        $now = [datetime]::new(2026, 11, 3, 14, 7, 0, [System.DateTimeKind]::Utc)
        # A run node has its own "profile" string; only the document's profile object counts.
        $tail = '...","profile": "business-day","requestedBy": "host","outcome": null}],"stopRequests": [],"host": {"status": "Fail","processAlive": true}}'
        $cases = @(
            @{ Node = $null; Expected = '' }
            @{ Node = [ordered]@{ name = 'business-day'; expiresAt = '2026-11-03T18:58:00.000Z' }; Expected = 'business-day' }
            @{ Node = [ordered]@{ name = 'business-day'; expiresAt = [datetime]::new(2026, 11, 3, 18, 58, 0, [System.DateTimeKind]::Utc) }; Expected = 'business-day' }
            @{ Node = [ordered]@{ name = 'business-day'; expiresAt = '2026-11-03T14:00:00.000Z' }; Expected = '' }
            @{ Node = [ordered]@{ name = 'off'; expiresAt = $null }; Expected = '' }
            @{ Node = [ordered]@{ name = 'baseline'; expiresAt = '2026-11-03T18:58:00.000Z' }; Expected = 'baseline' }
        )
        foreach ($case in $cases) {
            InModuleScope DbHubDemo -Parameters @{ StdOut = $tail; Node = $case.Node; Now = $now } { Get-DemoRunnerActiveProfile -StdOut $StdOut -ProfileNode $Node -NowUtc $Now } | Should -Be $case.Expected -Because ($case.Node | ConvertTo-Json -Compress)
        }
        # A relay without one (a VM whose bundle predates it) leaves the output's own profile node, as before.
        $whole = '{"target":"T2","profile":{"name":"business-day","expiresAt":"2026-11-03T18:58:00Z"},"runs":[]}'
        InModuleScope DbHubDemo -Parameters @{ StdOut = $whole; Now = $now } { Get-DemoRunnerActiveProfile -StdOut $StdOut -ProfileNode ([ordered]@{ name = '' }) -NowUtc $Now } | Should -Be 'business-day'
    }

    It 'keeps the reviewer''s faults a Fail during an incident, with business-day by default (review of PR 16)' {
        # Reviewer: "settings.json is missing" came back as a Warning, and so did a host whose profile.name was off.
        $busy = [datetime]::new(2026, 11, 3, 14, 7, 0, [System.DateTimeKind]::Utc)
        $missing = New-DemoResult -CheckId 'WORKLOAD.T2.COMMAND' -Area 'workload' -Target 'T2' -Status 'Fail' -Message 'settings.json is missing; the bootstrap loader has not run on this VM.'
        InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig -Unset); Result = $missing; Now = $busy } { ConvertTo-DemoIncidentAwareResult -Result $Result -Config $Config -IncidentTarget 'T2' -ValidationArea 'Workload' -NowUtc $Now } | Should -Be $missing
        $hostFail = New-DemoResult -CheckId 'WORKLOAD.T2.HOST' -Area 'workload' -Target 'T2' -Status 'Fail' -Message 'T2: the lane keeps failing.' -Evidence ([ordered]@{ processAlive = $true })
        $off = '{"target":"T2","profile":{"name":"off"},"runs":[],"host":{"status":"Fail"}}'
        InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig -Unset); Result = $hostFail; Now = $busy; StdOut = $off } { ConvertTo-DemoIncidentAwareResult -Result $Result -Config $Config -IncidentTarget 'T2' -ValidationArea 'Workload' -Kind Host -RunnerStdOut $StdOut -NowUtc $Now } | Should -Be $hostFail

        # The same lane on a VM that runs business-day is a Warning during the incident, and a Fail once it has cleared.
        $running = '{"target":"T2","profile":{"name":"business-day","expiresAt":"2026-11-03T18:58:00Z"},"runs":[],"host":{"status":"Fail"}}'
        $warning = InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig -ActivityProfile 'baseline'); Result = $hostFail; Now = $busy; StdOut = $running } { ConvertTo-DemoIncidentAwareResult -Result $Result -Config $Config -IncidentTarget 'T2' -ValidationArea 'Workload' -Kind Host -RunnerStdOut $StdOut -NowUtc $Now }
        $warning.status | Should -Be 'Warning'
        $warning.message | Should -Be 'T2: the lane keeps failing. T2 runs business-day, as its status says, and its cpu-pressure incident on T2 (14:05 to 14:13 UTC) can slow this lane, so it''s a Warning, not a Fail.'
        $warning.evidence['processAlive'] | Should -BeTrue
        $cleared = [datetime]::new(2026, 11, 3, 14, 17, 0, [System.DateTimeKind]::Utc)
        InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig); Result = $hostFail; Now = $cleared; StdOut = $running } { ConvertTo-DemoIncidentAwareResult -Result $Result -Config $Config -IncidentTarget 'T2' -ValidationArea 'Workload' -Kind Host -RunnerStdOut $StdOut -NowUtc $Now } | Should -Be $hostFail
    }

    It 'covers a third to most of each hour, which is why only load''s failures and the VM''s own profile count (review of PR 16)' {
        # The incidents' windows plus 3 minutes: 33% of the hour on T1, 70% on T2, and, with T1's for the reads sqlvm01
        # makes, 43% on T3 and 58% on T4 (docs/implementation-report.md, R609).
        $day = [datetime]::new(2026, 11, 4, 0, 0, 0, [System.DateTimeKind]::Utc)
        $share = InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig); Day = $day } {
            foreach ($set in @(@('T1'), @('T2'), @('T3', 'T1'), @('T4', 'T1'))) {
                $hits = @(0..59 | Where-Object { $null -ne (Get-DemoScheduledIncident -Config $Config -Target $set -NowUtc $Day.AddMinutes($_)) }).Count
                [int][System.Math]::Round(100.0 * $hits / 60)
            }
        }
        $share | Should -Be @(33, 70, 43, 58)
    }

    It 'returns any other result as it is: a Fail outside an incident, and a Pass or Warning during one' {
        $quiet = [datetime]::new(2026, 11, 3, 14, 17, 0, [System.DateTimeKind]::Utc)
        $busy = [datetime]::new(2026, 11, 3, 14, 7, 0, [System.DateTimeKind]::Utc)
        $fail = New-DemoResult -CheckId 'WORKLOAD.T2.HOST' -Area 'workload' -Target 'T2' -Status 'Fail' -Message 'T2: the lane keeps failing.'
        InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig); Result = $fail; Now = $quiet } { ConvertTo-DemoIncidentAwareResult -Result $Result -Config $Config -IncidentTarget 'T2' -ValidationArea 'Workload' -NowUtc $Now } | Should -Be $fail
        foreach ($status in 'Pass', 'Warning') {
            $other = New-DemoResult -CheckId 'WORKLOAD.T2.HOST' -Area 'workload' -Target 'T2' -Status $status -Message 'T2: serving.'
            InModuleScope DbHubDemo -Parameters @{ Config = (New-TestConfig); Result = $other; Now = $busy } { ConvertTo-DemoIncidentAwareResult -Result $Result -Config $Config -IncidentTarget 'T2' -ValidationArea 'Workload' -NowUtc $Now } | Should -Be $other
        }
        $explicit = New-TestConfig -ActivityProfile 'baseline'
        InModuleScope DbHubDemo -Parameters @{ Config = $explicit; Result = $fail; Now = $busy } { ConvertTo-DemoIncidentAwareResult -Result $Result -Config $Config -IncidentTarget 'T2' -ValidationArea 'Workload' -NowUtc $Now } | Should -Be $fail -Because 'baseline runs no incident'
    }
}
