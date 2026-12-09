<#
.SYNOPSIS
Workload control on a demo VM, run through action Run Command by the DbHubDemo module (ADR 0010, ADR 0011).

.DESCRIPTION
The module's inline Run Command script finds this file through settings.json (bundlePath) and calls it with
an action and a Base64-encoded JSON request. It prints exactly one result line, 'DBHUBDEMO-WORKLOAD <json>',
with the action, an ADR 0012 status, a message, and evidence. The action Run Command returns only the last
4,096 bytes of output, so the line is kept under about 3,500 characters. Nothing here is secret: T1 and T2
use Windows authentication, T3 the VM's managed identity, and the guest password stays DPAPI-protected on
the host. Windows PowerShell 5.1.

Actions:
- EnableT3 (sqlvm01) { serverFqdn }: runs the runner's setup on T3 with T1's managed identity (after
  Add-DemoT1ToT3AdminGroup and Invoke-DemoT3SqlFromT1 -Name Setup), records t3-workload.json, sets T3's
  activity profile until the next auto-shutdown, and restarts DbHubDemo-Workload so its host adds T3.
- EnableT4 (sqlvm01) { serverFqdn, adminRole, runnerRole, runnerObjectId, seedScale }: T4 (Phase 24, ADR
  0019). T1's managed identity signs in to the PostgreSQL flexible server as adminRole, the P6 group's
  display name (it's a member, Add-DemoT1ToT3AdminGroup), creates runnerRole for runnerObjectId (its own
  object ID), applies and seeds the schema, records t4-workload.json, sets T4's activity profile, and
  restarts DbHubDemo-Workload so its host adds T4.
- Runner (sqlvm01 for T1, T3, T4, and T5; archost01 relays T2 into the guest over PowerShell Direct)
  { target, arguments[], timeoutSeconds, readySeconds, replicaServerFqdn, recoveryKey, lockSeconds, bounds }: runs one runner command. The token
  {{NEXT_SHUTDOWN}} in an argument becomes the next auto-shutdown time, T3 commands get the server's FQDN, T4
  commands the flexible server's FQDN, the runner's role, and T4's read replica when it's known (--replica-server, from
  the request's optional replicaServerFqdn or else workload-install.json; ADR 0025), and T5 commands the Cosmos DB
  account's documents host (ADR 0027). The evidence keeps the end of the
  runner's output, and the active profile's name and expiry, read from the whole output first (re-review of PR 16,
  2026-11-04). With the request's optional bounds (validate.ps1, F20, 2026-11-20), it keeps a status's running runs'
  bounds too, read from the whole output the same way (Get-DemoControlRunnerBound), while the line still fits
  (boundsCut says when it didn't). Before a command that starts activity ('profile set' with a profile other than off, or 'run'), the
  target must accept connections within readySeconds (10 minutes by default, 20 for T2; 0 skips the wait): the
  runner's warmup is retried while it fails with a documented transient error (Wait-DemoControlTargetReady), so a
  cold start doesn't fail the command.
  On archost01 the guest is made ready first (Invoke-DemoControlGuestReady): a golden snapshot's source that the
  capture left air-gapped is released, a restored copy whose Arc identity wasn't reset is never started, and a
  guest that's off starts. A broken PowerShell Direct channel into a guest that runs with a healthy heartbeat (issue #65,
  2026-11-18) is cleared by restarting the guest once for the caller's run (the request's optional recoveryKey; one an
  hour without it; Invoke-DemoGuestRecovery): before a command that starts activity when a probe finds it broken, or
  after any command failed with it, which then runs again once. A command that ran after such a restart is a Warning
  that says what broke and that the restart cleared it; one that still fails says that the run's restart didn't help,
  or why there was none. Since 2026-11-19 (dbhubfx: the Arc probe's PowerShell Direct sessions ran inside the host's own
  bootstrap pass and failed), T2's command waits for that pass and holds its lock (bootstrap.lock) while it runs in the
  guest, at most the request's optional lockSeconds (120 by default; 0 doesn't take it). When the lock isn't free by
  then, the command runs as before, and the evidence says so (lockTimedOut), so a long pass never fails a command that
  the readiness wait and the recovery above already cover.
- StopGuest (archost01) { timeoutMinutes }: shuts the guest down cleanly (Stop-VM) and waits until it's
  off, so the host can be deallocated.
- Rca (sqlvm01, and archost01 for T2's guest) { command, sessionId, final, endCapture, notBeforeUtc, documentId, part,
  timeoutSeconds, lockSeconds, guestWaitSeconds }: the Incident RCA's evidence export (ADR 0031): 'rca export' or 'rca part' with the runner on sqlvm01,
  or in T2's guest over PowerShell Direct, which it never starts or restarts. With guestWaitSeconds (a session's start,
  2026-12-09), archost01 first waits at most that long for a guest that's starting to answer (Wait-DemoControlGuestAnswer). It prints the result line, then the
  runner's own line (rca/README.md, Transport), last, so the instance view's 4 KB keeps it whole. endCapture (a
  session's stop, 2026-11-23) adds --end-capture, and notBeforeUtc (a control session's export, 2026-12-09) adds
  --not-before; a runner from before either gets the export without it. A Query Store
  sidecar's parts come through 'part' too (2026-11-23): a documentId that's a sidecar's takes only the runner's
  'DBHUBDEMO-RCAS 1 ...' line, and an evidence document's only 'DBHUBDEMO-RCA 1 ...'.
- RcaSidecarExport (sqlvm01, and archost01 for T2's guest) { sessionId, final, page, timeoutSeconds, lockSeconds }: the
  Query Store sidecar's index (rca/README.md, The sidecar; 2026-11-23): 'rca sidecar-export --session <id or none>
  [--final] [--page <n>]', run where and as the Rca action runs. It prints the result line, then the runner's
  'DBHUBDEMO-RCAS-INDEX <json>' line, whole, last. The runner's exit code 2 (nothing to fetch) is Not selected, or a
  Warning when the index it still prints is one (sidecars that expired unread).
- RcaAck (sqlvm01, and archost01 for T2's guest) { documentIds[], timeoutSeconds, lockSeconds }: 'rca ack --document
  <id>[,<id>...]' for 1 to 64 sidecar IDs, so the runner stops offering them; then the runner's own line, last. For
  both, a runner that predates the sidecar is Not supported, with oldRunner in the evidence.

.PARAMETER Action
EnableT3, EnableT4, Runner, StopGuest, Rca, RcaSidecarExport, or RcaAck.

.PARAMETER RequestBase64
The request as Base64-encoded UTF-8 JSON.

.PARAMETER Root
State folder. Defaults to C:\ProgramData\DbHubDemo.
#>
[CmdletBinding()]
param(
    [string] $Action = '',
    [string] $RequestBase64 = '',
    [string] $Root = 'C:\ProgramData\DbHubDemo'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:ControlBundleRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
$script:ControlMarker = 'DBHUBDEMO-WORKLOAD'
# The longest result line with optional evidence (the runner's bounds, F20): a Run Command keeps the last 4,096 bytes.
$script:ControlLineBudget = 3900
# Connection errors that pass by themselves (Test-DemoControlTransientFailure; sources in its help). SqlClient's built-in
# transient list, and -2, its client timeout.
$script:ControlSqlTransient = @(233, 997, 10060, 4060, 4221, 1204, 1205, 1222, 10928, 10929, 40501, 49918, 49919, 49920, 40143, 40197, 40540, 40613, 42108, 42109, -2)
# A local instance that isn't running yet: the network-related or instance-specific errors.
$script:ControlSqlStarting = @(2, 26, 40, 53, -1, 10061)
# Azure SQL Database's transient fault list.
$script:ControlAzureSqlTransient = @(615, 926, 4060, 4221, 40197, 40501, 40613, 49918, 49919, 49920)
# T4's read replica (ADR 0025): a flexible server's FQDN, lowercase, as Get-DemoVmWorkloadSetting accepts it.
$script:ControlReplicaFqdnPattern = '^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]\.postgres\.database\.azure\.com$'
# The Incident RCA's export (ADR 0031): rca/transport.schema.json's part line and document ID, and a control session's ID.
$script:ControlRcaPartPattern = '^DBHUBDEMO-RCA 1 [0-9]{8}T[0-9]{6}Z-[a-z0-9]+(-[a-z0-9]+)*-[0-9]{4} [1-9][0-9]?/[1-9][0-9]? [0-9a-f]{64} [A-Za-z0-9+/]+={0,2}$'
$script:ControlRcaDocumentPattern = '^[0-9]{8}T[0-9]{6}Z-[a-z0-9]+(-[a-z0-9]+)*-[0-9]{4}$'
$script:ControlRcaSessionPattern = '^[0-9a-f]{32}$'
# The Query Store sidecar (rca/README.md, The sidecar; 2026-11-23): rca/transport.schema.json's sidecarPartLine and
# sidecarId, at most 88 characters (sidecar.schema.json). Its own marker, so the part pattern above never takes a
# sidecar's line, and this one never takes an evidence document's.
$script:ControlRcaSidecarPartPattern = '^DBHUBDEMO-RCAS 1 [0-9]{8}T[0-9]{6}Z-[a-z0-9]+(-[a-z0-9]+)*-[0-9]{4}-sidecar [1-9][0-9]?/[1-9][0-9]? [0-9a-f]{64} [A-Za-z0-9+/]+={0,2}(?![\s\S])'
$script:ControlRcaSidecarIdPattern = '^[0-9]{8}T[0-9]{6}Z-[a-z0-9]+(-[a-z0-9]+)*-[0-9]{4}-sidecar(?![\s\S])'
Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath 'DbHubDemo.Vm.psd1') -Force

function Write-DemoControlLine {
    # The one line the module parses; a separate function so tests can capture it.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string] $Line
    )

    [Console]::Out.WriteLine($Line)
}

function Get-DemoControlResultLine {
    # The one result line, as Write-DemoControlResult prints it. Long text is cut from the front, so the end of an error
    # survives.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]
        [string] $ActionName,

        [Parameter(Mandatory = $true)]
        [ValidateSet('Pass', 'Fail', 'Warning', 'Manual action required', 'Not supported', 'Not selected')]
        [string] $Status,

        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string] $Message,

        [System.Collections.IDictionary] $Evidence = @{}
    )

    $safeMessage = Protect-DemoVmText -Text $Message
    if ($safeMessage.Length -gt 800) {
        $safeMessage = '...' + $safeMessage.Substring($safeMessage.Length - 800)
    }
    $result = [ordered]@{
        marker   = $script:ControlMarker
        action   = $ActionName
        status   = $Status
        message  = $safeMessage
        evidence = $Evidence
    }
    $json = Protect-DemoVmText -Text (ConvertTo-Json -InputObject $result -Depth 6 -Compress)
    return ($script:ControlMarker + ' ' + $json)
}

function Write-DemoControlResult {
    # Prints the one result line (Get-DemoControlResultLine).
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string] $ActionName,

        [Parameter(Mandatory = $true)]
        [ValidateSet('Pass', 'Fail', 'Warning', 'Manual action required', 'Not supported', 'Not selected')]
        [string] $Status,

        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string] $Message,

        [System.Collections.IDictionary] $Evidence = @{}
    )

    Write-DemoControlLine -Line (Get-DemoControlResultLine -ActionName $ActionName -Status $Status -Message $Message -Evidence $Evidence)
}

function Get-DemoControlRequest {
    [CmdletBinding()]
    param(
        [AllowEmptyString()]
        [string] $Value
    )

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return @{}
    }
    $text = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($Value.Trim()))
    $request = ConvertTo-DemoVmHashtable -InputObject ($text | ConvertFrom-Json)
    if ($null -eq $request) {
        return @{}
    }
    return $request
}

function Get-DemoControlTail {
    # The last Length characters of a text, for output that must fit in the Run Command's 4 KB.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowEmptyString()]
        [AllowNull()]
        [string] $Text,

        [int] $Length = 1500
    )

    $value = ([string]$Text).Trim()
    if ($value.Length -gt $Length) {
        return ('...' + $value.Substring($value.Length - $Length))
    }
    return $value
}

function Get-DemoControlRunnerProfile {
    <#
    .SYNOPSIS
    The active profile's name and expiry from a runner command's whole output, read before Get-DemoControlTail cuts it:
    'status --json' and 'profile get --json' write the profile near the top and the host node last, so once a status
    lists two or more runs, the tail the result keeps has the host node but not the profile, which validate.ps1's
    WORKLOAD.<target>.HOST needs (re-review of PR 16, 2026-11-04). $null for output without a profile node.
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyString()]
        [AllowNull()]
        [string] $Text
    )

    $value = [string]$Text
    $start = $value.IndexOf('{')
    $end = $value.LastIndexOf('}')
    if ($start -lt 0 -or $end -le $start) {
        return $null
    }
    try {
        $document = $value.Substring($start, $end - $start + 1) | ConvertFrom-Json
    }
    catch {
        return $null
    }
    if ($null -eq $document -or $null -eq $document.PSObject.Properties['profile']) {
        return $null
    }
    $node = $document.profile
    if ($null -eq $node -or $node -is [string] -or $null -eq $node.PSObject.Properties['name']) {
        return $null
    }
    $expires = $null
    if ($null -ne $node.PSObject.Properties['expiresAt'] -and $null -ne $node.expiresAt) {
        $expires = $node.expiresAt
        if ($expires -is [datetime]) {
            $expires = $expires.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [System.Globalization.CultureInfo]::InvariantCulture)
        }
        $expires = [string]$expires
    }
    return [ordered]@{ name = [string]$node.name; expiresAt = $expires }
}

function Get-DemoControlRunnerBound {
    <#
    .SYNOPSIS
    What validate.ps1's WORKLOAD.<target>.BOUNDS reads, from a 'status --json' output whole, before Get-DemoControlTail cuts
    it (F20, 2026-11-20): each Running run's ID, scenario, start, deadline, and maximum duration, how many runs the status
    listed, and how many live demo sessions it saw. The status writes its runs near its top, so once it lists two or more
    runs (always, during a session), the tail the result keeps leaves them out, and the bounds weren't checked. $null for
    output without a profile and a runs list.
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyString()]
        [AllowNull()]
        [string] $Text
    )

    $value = [string]$Text
    $start = $value.IndexOf('{')
    $end = $value.LastIndexOf('}')
    if ($start -lt 0 -or $end -le $start) {
        return $null
    }
    try {
        $document = $value.Substring($start, $end - $start + 1) | ConvertFrom-Json
    }
    catch {
        return $null
    }
    if ($null -eq $document -or $null -eq $document.PSObject.Properties['profile'] -or $null -eq $document.PSObject.Properties['runs']) {
        return $null
    }
    $member = {
        param($Item, [string] $Name)
        $property = $Item.PSObject.Properties[$Name]
        if ($null -eq $property) {
            return $null
        }
        $found = $property.Value
        if ($found -is [datetime]) {
            return $found.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [System.Globalization.CultureInfo]::InvariantCulture)
        }
        return $found
    }
    $listed = @($document.runs | Where-Object { $null -ne $_ -and $_ -isnot [string] })
    $running = @(foreach ($run in $listed) {
            if ([string](& $member $run 'status') -ne 'Running') {
                continue
            }
            $maximum = & $member $run 'maxDurationSeconds'
            [ordered]@{
                runId              = [string](& $member $run 'runId')
                scenario           = [string](& $member $run 'scenario')
                startedAt          = [string](& $member $run 'startedAt')
                deadlineAt         = [string](& $member $run 'deadlineAt')
                maxDurationSeconds = $(if ($null -ne $maximum) { [int]$maximum } else { 0 })
            }
        })
    $sessions = $null
    if ($null -ne $document.PSObject.Properties['demoSessions'] -and $null -ne $document.demoSessions) {
        $sessions = @($document.demoSessions).Count
    }
    return [ordered]@{ listed = $listed.Count; running = $running; demoSessions = $sessions }
}

function Get-DemoControlRunnerQueryStore {
    <#
    .SYNOPSIS
    Query Store's state from 'status --json''s whole output on T1 to T3, read before Get-DemoControlTail cuts it
    (2026-11-23): the result keeps 1,800 characters of stdout, and a status with runs and sessions runs past that, so
    validate.ps1's T1.QUERYSTORE and T2.QUERYSTORE read it from here. Only its known members, each string cut to 64
    characters escaped and the error to 200, so the node stays under 400 characters and the result inside a Run Command's
    4 KB. $null for output without a queryStore node (another command, or a runner from before it).
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyString()]
        [AllowNull()]
        [string] $Text
    )

    $value = [string]$Text
    $start = $value.IndexOf('{')
    $end = $value.LastIndexOf('}')
    if ($start -lt 0 -or $end -le $start) {
        return $null
    }
    try {
        $document = $value.Substring($start, $end - $start + 1) | ConvertFrom-Json
    }
    catch {
        return $null
    }
    if ($null -eq $document -or $null -eq $document.PSObject.Properties['queryStore']) {
        return $null
    }
    $node = $document.queryStore
    if ($null -eq $node -or $node -is [string]) {
        return $null
    }
    # Each string as the result writes it, escaped (ConvertTo-Json: a quote takes two characters, and Windows PowerShell's
    # serializer writes an apostrophe, <, >, or & as six), so the node's size holds whatever the runner wrote.
    $cut = {
        param([object] $Item, [int] $Length)
        if ($null -eq $Item) {
            return $null
        }
        $itemText = [string]$Item
        if ($itemText.Length -gt $Length) {
            $itemText = $itemText.Substring(0, $Length)
        }
        while ($itemText.Length -gt 0 -and ((ConvertTo-Json -InputObject $itemText -Compress).Length - 2) -gt $Length) {
            $itemText = $itemText.Substring(0, $itemText.Length - 1)
        }
        return $itemText
    }
    $result = [ordered]@{}
    foreach ($name in 'actualState', 'desiredState', 'captureMode') {
        $result[$name] = if ($null -ne $node.PSObject.Properties[$name]) { & $cut $node.$name 64 } else { $null }
    }
    foreach ($name in 'readonlyReason', 'intervalMinutes', 'storageMb', 'maxStorageMb') {
        $number = $null
        if ($null -ne $node.PSObject.Properties[$name] -and $null -ne $node.$name) {
            try {
                $number = [long]$node.$name
            }
            catch {
                $number = $null
            }
        }
        $result[$name] = $number
    }
    if ($null -ne $node.PSObject.Properties['error'] -and $null -ne $node.error) {
        $result['error'] = & $cut $node.error 200
    }
    return $result
}

function Get-DemoControlArgument {
    <#
    .SYNOPSIS
    Validates the runner arguments from a request and replaces {{NEXT_SHUTDOWN}} with the next auto-shutdown.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [AllowNull()]
        [object] $Value,

        [Parameter(Mandatory = $true)]
        [string] $NextShutdown
    )

    $arguments = @()
    foreach ($item in @($Value)) {
        if ($null -eq $item) {
            continue
        }
        $text = [string]$item
        if ($text.Length -gt 512 -or $text -match '[\r\n\x00]') {
            throw 'A runner argument is too long or holds a line break.'
        }
        $arguments += $text.Replace('{{NEXT_SHUTDOWN}}', $NextShutdown)
    }
    if ($arguments.Count -eq 0) {
        throw 'The request has no runner arguments.'
    }
    if ($arguments -contains '--target' -or $arguments -contains '-t') {
        throw 'The request must not set --target; the target is a separate field.'
    }
    return , $arguments
}

function Invoke-DemoControlEnableT3 {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string] $StateRoot,

        [Parameter(Mandatory = $true)]
        [System.Collections.IDictionary] $Request
    )

    $fqdn = ([string]$Request['serverFqdn']).ToLowerInvariant()
    if ($fqdn -notmatch '^[a-z0-9][a-z0-9.-]{1,252}$') {
        Write-DemoControlResult -ActionName 'EnableT3' -Status 'Fail' -Message 'The request has no valid serverFqdn.'
        return
    }
    $paths = Get-DemoVmWorkloadPath -Root $StateRoot
    $install = Read-DemoVmJsonFile -Path $paths.InstallRecord
    if ($null -eq $install -or -not (Test-Path -LiteralPath ([string]$install['dotnetExe']) -PathType Leaf) -or -not (Test-Path -LiteralPath ([string]$install['runnerDll']) -PathType Leaf)) {
        Write-DemoControlResult -ActionName 'EnableT3' -Status 'Fail' -Message 'The workload runner is not installed on T1 yet. Wait for the WorkloadRunner step in health.json (Wait-DemoBootstrapLoader, then the bootstrap task), then run this again.'
        return
    }
    $dotnet = [string]$install['dotnetExe']
    $runner = [string]$install['runnerDll']
    $setup = Invoke-DemoVmRunnerSetup -DotNetExe $dotnet -RunnerDll $runner -Target 'T3' -Server $fqdn
    $evidence = [ordered]@{ serverFqdn = $fqdn; setup = $setup.Status; setupExitCode = $setup.ExitCode }
    if ($setup.Status -notin @('Pass', 'Warning')) {
        Write-DemoControlResult -ActionName 'EnableT3' -Status $setup.Status -Message $setup.Message -Evidence $evidence
        return
    }

    $now = Get-DemoVmUtcNow
    Write-DemoVmJsonFile -Path $paths.T3Marker -InputObject ([ordered]@{ schemaVersion = 1; serverFqdn = $fqdn; enabledUtc = $now; setup = $setup.Status }) -Redact
    $setupRecord = $install['setup']
    if ($null -eq $setupRecord) {
        $setupRecord = [ordered]@{}
    }
    $setupRecord['T3'] = [ordered]@{ status = $setup.Status; utc = $now; message = $setup.Message }
    $install['setup'] = $setupRecord
    Write-DemoVmWorkloadInstall -Root $StateRoot -Record $install

    $status = $setup.Status
    $messages = @($setup.Message)
    $shutdown = Get-DemoVmNextShutdown -Time ([string]$install['autoShutdownTime']) -TimeZoneId ([string]$install['autoShutdownTimeZone'])
    $evidence['notAfter'] = $shutdown.Iso
    if ($shutdown.MinutesLeft -ge 10) {
        $activityProfile = [string]$install['activityProfile']
        $set = Set-DemoVmActivityProfile -DotNetExe $dotnet -RunnerDll $runner -Target 'T3' -Server $fqdn -Name $activityProfile -NotAfter $shutdown.Iso -RequestedBy 'Enable-DemoT3Workload' -Confirm:$false
        $evidence['profile'] = $activityProfile
        $evidence['profileSet'] = $set.Status
        $messages += $set.Message
        if ($set.Status -ne 'Pass' -and $status -eq 'Pass') {
            $status = 'Warning'
        }
    }
    else {
        $evidence['profileSet'] = 'Not selected'
        $messages += ('The next auto-shutdown is {0:N0} minutes away, so no T3 activity was started.' -f $shutdown.MinutesLeft)
    }
    Stop-DemoVmWorkload -Root $StateRoot -Confirm:$false
    Start-DemoVmWorkload -Confirm:$false
    $messages += 'DbHubDemo-Workload was restarted and now hosts T1 and T3.'
    Write-DemoControlResult -ActionName 'EnableT3' -Status $status -Message ($messages -join ' ') -Evidence $evidence
}

function Invoke-DemoControlEnableT4 {
    # T4 (Phase 24, ADR 0019): T1's identity signs in as the P6 group's role (adminRole), creates the runner's
    # role for its own object ID, applies and seeds the schema, records t4-workload.json, sets T4's profile,
    # and restarts DbHubDemo-Workload so its host adds T4. No token or password is in the request.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string] $StateRoot,

        [Parameter(Mandatory = $true)]
        [System.Collections.IDictionary] $Request
    )

    $fqdn = ([string]$Request['serverFqdn']).ToLowerInvariant()
    $adminRole = [string]$Request['adminRole']
    $runnerRole = [string]$Request['runnerRole']
    $objectId = [string]$Request['runnerObjectId']
    $seedScale = 1
    if ($Request.Contains('seedScale') -and [int]$Request['seedScale'] -ge 1) {
        $seedScale = [System.Math]::Min(50, [int]$Request['seedScale'])
    }
    $problem = ''
    if ($fqdn -notmatch '^[a-z0-9][a-z0-9.-]{1,252}$') {
        $problem = 'The request has no valid serverFqdn.'
    }
    elseif ($adminRole -notmatch '^[A-Za-z0-9_().-][A-Za-z0-9 _().-]{0,61}[A-Za-z0-9_().-]$') {
        $problem = 'The request has no valid adminRole (the P6 group''s display name).'
    }
    elseif ($runnerRole -notmatch '^[a-z_][a-z0-9_]{0,62}$') {
        $problem = 'The request has no valid runnerRole.'
    }
    elseif ($objectId -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') {
        $problem = 'The request has no valid runnerObjectId (T1''s managed identity object ID).'
    }
    if ($problem) {
        Write-DemoControlResult -ActionName 'EnableT4' -Status 'Fail' -Message $problem
        return
    }
    $paths = Get-DemoVmWorkloadPath -Root $StateRoot
    $install = Read-DemoVmJsonFile -Path $paths.InstallRecord
    if ($null -eq $install -or -not (Test-Path -LiteralPath ([string]$install['dotnetExe']) -PathType Leaf) -or -not (Test-Path -LiteralPath ([string]$install['runnerDll']) -PathType Leaf)) {
        Write-DemoControlResult -ActionName 'EnableT4' -Status 'Fail' -Message 'The workload runner is not installed on T1 yet. Wait for the WorkloadRunner step in health.json (Wait-DemoBootstrapLoader, then the bootstrap task), then run this again.'
        return
    }
    if (-not (Test-DemoVmNameResolve -HostName $fqdn)) {
        Write-DemoControlResult -ActionName 'EnableT4' -Status 'Fail' -Message ('{0} does not resolve on T1: the private DNS zone that T4''s virtual network integration links to the network has no record for it yet.' -f $fqdn) -Evidence @{ serverFqdn = $fqdn }
        return
    }
    $dotnet = [string]$install['dotnetExe']
    $runner = [string]$install['runnerDll']
    $setup = Invoke-DemoVmRunnerSetup -DotNetExe $dotnet -RunnerDll $runner -Target 'T4' -Server $fqdn -User $adminRole -IncludeBaseSchema -SeedScale $seedScale -GrantEntraObjectId $objectId -RunnerRole $runnerRole
    $evidence = [ordered]@{ serverFqdn = $fqdn; runnerRole = $runnerRole; seedScale = $seedScale; setup = $setup.Status; setupExitCode = $setup.ExitCode }
    if ($setup.Status -notin @('Pass', 'Warning')) {
        Write-DemoControlResult -ActionName 'EnableT4' -Status $setup.Status -Message $setup.Message -Evidence $evidence
        return
    }

    $now = Get-DemoVmUtcNow
    Write-DemoVmJsonFile -Path $paths.T4Marker -InputObject ([ordered]@{ schemaVersion = 1; serverFqdn = $fqdn; adminRole = $adminRole; runnerRole = $runnerRole; enabledUtc = $now; setup = $setup.Status }) -Redact
    $setupRecord = $install['setup']
    if ($null -eq $setupRecord) {
        $setupRecord = [ordered]@{}
    }
    $setupRecord['T4'] = [ordered]@{ status = $setup.Status; utc = $now; message = $setup.Message }
    $install['setup'] = $setupRecord
    Write-DemoVmWorkloadInstall -Root $StateRoot -Record $install

    $status = $setup.Status
    $messages = @($setup.Message)
    $shutdown = Get-DemoVmNextShutdown -Time ([string]$install['autoShutdownTime']) -TimeZoneId ([string]$install['autoShutdownTimeZone'])
    $evidence['notAfter'] = $shutdown.Iso
    if ($shutdown.MinutesLeft -ge 10) {
        $activityProfile = [string]$install['activityProfile']
        $set = Set-DemoVmActivityProfile -DotNetExe $dotnet -RunnerDll $runner -Target 'T4' -Server $fqdn -Name $activityProfile -NotAfter $shutdown.Iso -RequestedBy 'Enable-DemoT4Workload' -Confirm:$false
        $evidence['profile'] = $activityProfile
        $evidence['profileSet'] = $set.Status
        $messages += $set.Message
        if ($set.Status -ne 'Pass' -and $status -eq 'Pass') {
            $status = 'Warning'
        }
    }
    else {
        $evidence['profileSet'] = 'Not selected'
        $messages += ('The next auto-shutdown is {0:N0} minutes away, so no T4 activity was started.' -f $shutdown.MinutesLeft)
    }
    Stop-DemoVmWorkload -Root $StateRoot -Confirm:$false
    Start-DemoVmWorkload -Confirm:$false
    $messages += 'DbHubDemo-Workload was restarted and now also hosts T4.'
    Write-DemoControlResult -ActionName 'EnableT4' -Status $status -Message ($messages -join ' ') -Evidence $evidence
}

function Get-DemoControlUtcNow {
    # The readiness waits' clock, in a function of its own so tests can move it.
    [CmdletBinding()]
    [OutputType([datetime])]
    param()

    return [DateTime]::UtcNow
}

function Test-DemoControlActivityCommand {
    <#
    .SYNOPSIS
    True for runner arguments that start activity: 'profile set' with any profile but off, or 'run'. Only those wait
    for their target, and on T2 make the guest ready first; a read, a stop, or a reset changes nothing beforehand.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [AllowEmptyCollection()]
        [string[]] $Arguments = @()
    )

    $list = @($Arguments)
    if ($list.Count -ge 1 -and $list[0] -eq 'run') {
        return $true
    }
    if ($list.Count -lt 2 -or $list[0] -ne 'profile' -or $list[1] -ne 'set') {
        return $false
    }
    for ($index = 2; $index -lt $list.Count - 1; $index++) {
        if ($list[$index] -eq '--name') {
            return ($list[$index + 1] -ne 'off')
        }
    }
    return $true
}

function Get-DemoControlReadyTimeout {
    # How long a target may take to accept connections before its activity starts: the request's readySeconds (0 to
    # 1800; 0 skips the wait), or 20 minutes for T2, whose guest may have to start first, and 10 for the others.
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory = $true)]
        [string] $Target,

        [Parameter(Mandatory = $true)]
        [System.Collections.IDictionary] $Request
    )

    if ($Request.Contains('readySeconds') -and $null -ne $Request['readySeconds']) {
        return [int][System.Math]::Max(0, [System.Math]::Min(1800, [int]$Request['readySeconds']))
    }
    if ($Target -eq 'T2') {
        return 1200
    }
    return 600
}

function Test-DemoControlTransientFailure {
    <#
    .SYNOPSIS
    True when a runner's failure (its standard error and output, or an exception's text) is a connection error that
    passes by itself on that target, so the readiness wait tries again. Pure.

    .DESCRIPTION
    - T1 and T2, SQL Server on the VM or in the guest: SqlClient's built-in transient errors (233, 997, 10060, 4060,
      4221, 1204, 1205, 1222, 10928, 10929, 40501, 49918, 49919, 49920, 40143, 40197, 40540, 40613, 42108, 42109), its
      client timeout (-2), and the network-related or instance-specific errors of an instance that isn't running yet
      (2, 26, 40, 53, -1, 10061). Live, 2026-11-03: T1's 'profile set' ran 2 minutes before SQL Server accepted
      connections and failed with SQL error 2. On T2 also a PowerShell Direct session that a guest's start ended.
    - T3, Azure SQL Database serverless: SqlClient's list and Azure SQL Database's transient faults (615, 926, 4060,
      4221, 40197, 40501, 40613, 49918, 49919, 49920), 40613 above all while a paused database resumes.
    - T4, the PostgreSQL flexible server: a connection that can't be opened while the server starts: the connection
      exceptions 08000, 08001, 08003, 08004, 08006, and 08007 (not 08P01, a protocol violation, which doesn't pass by
      itself), 57P03 (cannot connect now) and 53300 (too many connections), or Npgsql's failure to connect (a refused
      or timed-out socket).
    - T5, the Azure Cosmos DB account (ADR 0027): a data-plane role assignment that isn't in effect yet (401 or 403
      right after the template assigned it), a documents host the private DNS zone doesn't resolve yet, a refused or
      timed-out connection, and the status codes Learn lists as retryable: 408, 429 (request rate too large), 449, and
      503.
    - Any target: the managed identity endpoint not answering yet right after a boot, and a warmup that ran out of time.
    Anything else means the target answered.
    Sources (checked 2026-11-03; T5's 2026-11-18):
    - https://learn.microsoft.com/sql/connect/ado-net/internal-retry-logic-providers-sqlclient (built-in transient list)
    - https://learn.microsoft.com/troubleshoot/sql/database-engine/connect/network-related-or-instance-specific-error-occurred-while-establishing-connection
    - https://learn.microsoft.com/azure/azure-sql/database/troubleshoot-common-errors-issues (transient fault list)
    - https://learn.microsoft.com/azure/postgresql/troubleshoot/concepts-connectivity, and PostgreSQL's error codes:
      https://www.postgresql.org/docs/current/errcodes-appendix.html
    - https://learn.microsoft.com/entra/identity/managed-identities-azure-resources/how-to-use-vm-token (retry guidance)
    - https://learn.microsoft.com/rest/api/cosmos-db/http-status-codes-for-cosmosdb and
      https://learn.microsoft.com/azure/cosmos-db/nosql/troubleshoot-unauthorized
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('T1', 'T2', 'T3', 'T4', 'T5')]
        [string] $Target,

        [AllowEmptyString()]
        [AllowNull()]
        [string] $Text
    )

    $value = [string]$Text
    if (-not $value.Trim()) {
        return $false
    }
    if ($value -match '(?i)did not finish within \d+ seconds') {
        return $true
    }
    if ($value -match '(?i)ManagedIdentityCredential' -and $value -match '(?i)unavailable|timed out|no response|not respond|refused|\b(404|410|429|5\d\d)\b') {
        return $true
    }
    if ($Target -eq 'T4') {
        if ($value -match '(?i)PostgreSQL error (08000|08001|08003|08004|08006|08007|57P03|53300)\b') {
            return $true
        }
        return [bool]($value -match '(?i)failed to connect|exception while connecting|actively refused|connection refused|no connection could be made|timeout during|timed out|database system is starting up')
    }
    if ($Target -eq 'T5') {
        if ($value -match '(?i)\b(401|403|408|429|449|503)\b|Forbidden|Unauthorized|data-plane role|role assignment') {
            return $true
        }
        return [bool]($value -match '(?i)no such host is known|name or service not known|could not be resolved|actively refused|connection refused|no connection could be made|timed out|timeout|An error occurred while sending the request')
    }
    if ($Target -eq 'T2' -and $value -match '(?i)not in running state|session might have ended') {
        return $true
    }
    $known = $script:ControlSqlTransient + $script:ControlSqlStarting
    if ($Target -eq 'T3') {
        $known = $script:ControlSqlTransient + $script:ControlAzureSqlTransient
    }
    $numbers = @([regex]::Matches($value, '(?i)\bSQL error (-?\d+)') | ForEach-Object { [int]$_.Groups[1].Value })
    foreach ($number in $numbers) {
        if ($known -contains $number) {
            return $true
        }
    }
    return [bool]($numbers.Count -eq 0 -and $value -match '(?i)TimeoutException|timeout expired')
}

function Wait-DemoControlTargetReady {
    <#
    .SYNOPSIS
    Waits, bounded, until a target accepts connections: Probe runs the runner's 'warmup' (a connection and a light
    query) once per attempt, with the attempt's time limit as its argument, and returns the run (ExitCode, StdOut,
    StdErr). A transient failure (Test-DemoControlTransientFailure) is tried again after 5 seconds, then twice as long
    each time up to 60 seconds, as Learn recommends for Azure SQL and PostgreSQL connections. Any other failure means
    the target answered: the caller's command goes on and reports anything that's still wrong. Returns Status (Ready,
    Answered, or TimedOut), Attempts, Seconds, and LastError.
    Sources: https://learn.microsoft.com/azure/azure-sql/database/troubleshoot-common-errors-issues#implement-retry-logic,
    https://learn.microsoft.com/azure/postgresql/troubleshoot/concepts-connectivity (checked 2026-11-03).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('T1', 'T2', 'T3', 'T4', 'T5')]
        [string] $Target,

        [Parameter(Mandatory = $true)]
        [scriptblock] $Probe,

        [ValidateRange(1, 3600)]
        [int] $TimeoutSeconds = 600,

        [ValidateRange(1, 300)]
        [int] $FirstDelaySeconds = 5,

        [ValidateRange(1, 300)]
        [int] $MaxDelaySeconds = 60
    )

    $start = Get-DemoControlUtcNow
    $deadline = $start.AddSeconds($TimeoutSeconds)
    $delay = $FirstDelaySeconds
    $attempts = 0
    $lastError = ''
    while ($true) {
        $attempts++
        $left = [int][System.Math]::Ceiling(($deadline - (Get-DemoControlUtcNow)).TotalSeconds)
        $passed = $false
        $text = ''
        try {
            $run = & $Probe ([System.Math]::Max(30, [System.Math]::Min(300, $left)))
            if ($null -ne $run -and [int]$run.ExitCode -eq 0) {
                $passed = $true
            }
            elseif ($null -ne $run) {
                $text = Get-DemoControlTail -Text (([string]$run.StdErr) + ' ' + ([string]$run.StdOut)) -Length 600
            }
        }
        catch {
            $text = Get-DemoControlTail -Text ([string]$_.Exception.Message) -Length 600
        }
        $seconds = [int][System.Math]::Max(0, ((Get-DemoControlUtcNow) - $start).TotalSeconds)
        if ($passed) {
            return [pscustomobject]@{ Status = 'Ready'; Attempts = $attempts; Seconds = $seconds; LastError = $lastError }
        }
        $lastError = $text
        if (-not (Test-DemoControlTransientFailure -Target $Target -Text $text)) {
            return [pscustomobject]@{ Status = 'Answered'; Attempts = $attempts; Seconds = $seconds; LastError = $lastError }
        }
        if ((Get-DemoControlUtcNow).AddSeconds($delay) -ge $deadline) {
            return [pscustomobject]@{ Status = 'TimedOut'; Attempts = $attempts; Seconds = $seconds; LastError = $lastError }
        }
        Start-Sleep -Seconds $delay
        $delay = [System.Math]::Min($MaxDelaySeconds, $delay * 2)
    }
}

function Get-DemoControlTargetArgument {
    <#
    .SYNOPSIS
    The target options a runner command gets on sqlvm01: --target, and the server (T3's FQDN; T4's FQDN and the runner's
    role; T5's documents host, ADR 0027) from the install record unless the arguments name one. T4 commands also get T4's
    read replica (ADR 0025),
    --replica-server: ReplicaServerFqdn (the request's, already checked) or else the install record's. An install record
    from before the replica has none, and then no flag goes. Returns Arguments, or Error when the target isn't set up on
    this VM.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [string] $Target,

        [AllowEmptyCollection()]
        [string[]] $Arguments = @(),

        [Parameter(Mandatory = $true)]
        [System.Collections.IDictionary] $Install,

        [AllowEmptyString()]
        [string] $ReplicaServerFqdn = ''
    )

    $full = @($Arguments) + @('--target', $Target)
    if ($Target -eq 'T3' -and $full -notcontains '--server') {
        $t3 = $null
        if ($Install.Contains('t3')) {
            $t3 = $Install['t3']
        }
        if ($null -eq $t3 -or -not $t3['serverFqdn']) {
            return [pscustomobject]@{ Arguments = @(); Error = 'T1 has no T3 server in its workload settings.' }
        }
        $full += @('--server', [string]$t3['serverFqdn'])
    }
    if ($Target -eq 'T4') {
        $t4 = $null
        if ($Install.Contains('t4')) {
            $t4 = $Install['t4']
        }
        if ($null -eq $t4 -or -not $t4['serverFqdn']) {
            return [pscustomobject]@{ Arguments = @(); Error = 'T1 has no T4 server in its workload settings: T4 is off (t4Enabled), or T1 was bootstrapped before T4 existed (deploy.ps1 -Resume updates it).' }
        }
        if ($full -notcontains '--server') {
            $full += @('--server', [string]$t4['serverFqdn'])
        }
        if ($full -notcontains '--user' -and $t4['runnerRole']) {
            $full += @('--user', [string]$t4['runnerRole'])
        }
        if ($full -notcontains '--replica-server') {
            $replica = $ReplicaServerFqdn
            if (-not $replica -and $t4.Contains('replicaServerFqdn') -and $t4['replicaServerFqdn']) {
                $replica = ([string]$t4['replicaServerFqdn']).ToLowerInvariant()
            }
            if ($replica -match $script:ControlReplicaFqdnPattern) {
                $full += @('--replica-server', $replica)
            }
        }
    }
    if ($Target -eq 'T5') {
        $t5 = $null
        if ($Install.Contains('t5')) {
            $t5 = $Install['t5']
        }
        if ($null -eq $t5 -or -not $t5['accountHost']) {
            return [pscustomobject]@{ Arguments = @(); Error = 'T1 has no T5 account in its workload settings: T5 is off (t5Enabled), or T1 was bootstrapped before T5 existed (./scripts/deploy.ps1 updates it).' }
        }
        if ($full -notcontains '--server') {
            $full += @('--server', [string]$t5['accountHost'])
        }
    }
    return [pscustomobject]@{ Arguments = $full; Error = '' }
}

function Test-DemoControlReplicaLagProfile {
    # True for 'profile set ... --name incident:replica-lag': a profile that T1's profile host runs later with T4's read
    # replica from workload-install.json (ADR 0025). Pure.
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [AllowEmptyCollection()]
        [string[]] $Arguments = @()
    )

    $list = @($Arguments)
    if ($list.Count -lt 4 -or $list[0] -ne 'profile' -or $list[1] -ne 'set') {
        return $false
    }
    for ($i = 2; $i -lt $list.Count - 1; $i++) {
        if ($list[$i] -eq '--name') {
            return ($list[$i + 1] -eq 'incident:replica-lag')
        }
    }
    return $false
}

function Get-DemoControlInstallReplica {
    # T4's read replica's FQDN in workload-install.json (ADR 0025), lowercase, or '' when it names none: what T1's profile
    # host runs replica-lag against. Pure.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()]
        [System.Collections.IDictionary] $Install
    )

    if ($null -eq $Install -or -not $Install.Contains('t4') -or $null -eq $Install['t4']) {
        return ''
    }
    $t4 = $Install['t4']
    if (-not $t4.Contains('replicaServerFqdn') -or -not $t4['replicaServerFqdn']) {
        return ''
    }
    $replica = ([string]$t4['replicaServerFqdn']).ToLowerInvariant()
    if ($replica -notmatch $script:ControlReplicaFqdnPattern) {
        return ''
    }
    return $replica
}

function Get-DemoControlGoldenDecision {
    <#
    .SYNOPSIS
    What T2's relay does with a golden snapshot's capture record before activity starts (ADR 0018, sections 4 and 5).
    Returns Action (None, Release, Refuse, or Wait) and Reason (NoCapture, Released, Source, ResetCopy, CopyNotReset,
    VmIdUnknown, CaptureInProgress, or CaptureMarkerUnreadable). Pure.

    .DESCRIPTION
    - A capture in progress on this host (CaptureProgress Active, from the marker Prepare writes): nothing is touched
      until the capture's own Release ends it (review, 2026-11-04: a start between Prepare and the snapshot undid the
      air gap the snapshot keeps). A recent marker on a host whose VM ID couldn't be read: refused the same way as an
      unknown VM ID. A marker that can't be read (Unreadable): left alone as well, because only Prepare writes it.
    - No record: nothing to do.
    - A released record: nothing to do only on the capture's source (the host's Azure VM ID is the record's
      sourceAzureVmId) or on a copy whose reset is recorded (resetUtc). A copy whose record says released without a
      reset (for example a snapshot taken after its source was released by mistake) may hold the captured identity,
      so it's refused like a copy that wasn't reset; so is a host whose VM ID couldn't be read.
    - The capture's source, unreleased: the golden script's own Release releases it: on the source it only reconnects
      the guest's adapter and restores its automatic start, because the Arc identity is still its own.
    - A copy whose Arc identity was reset (resetUtc): the same Release, which skips the reset it already did.
    - A copy that wasn't reset may still hold the captured identity, so it's never started here: deploy.ps1 resets it
      while it's air-gapped. Nor is a host whose VM ID couldn't be read, because it can't be told from such a copy.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()]
        [object] $Capture,

        [AllowEmptyString()]
        [string] $AzureVmId = '',

        [ValidateSet('None', 'Active', 'Unknown', 'Unreadable')]
        [string] $CaptureProgress = 'None'
    )

    if ($CaptureProgress -eq 'Active') {
        return [pscustomobject]@{ Action = 'Wait'; Reason = 'CaptureInProgress' }
    }
    if ($CaptureProgress -eq 'Unreadable') {
        # Only Prepare writes the marker, so one that can't be read fails closed (review, 2026-11-04).
        return [pscustomobject]@{ Action = 'Wait'; Reason = 'CaptureMarkerUnreadable' }
    }
    if ($CaptureProgress -eq 'Unknown') {
        return [pscustomobject]@{ Action = 'Refuse'; Reason = 'VmIdUnknown' }
    }
    if ($null -eq $Capture) {
        return [pscustomobject]@{ Action = 'None'; Reason = 'NoCapture' }
    }
    $read = {
        param([string] $Name)
        $property = $Capture.PSObject.Properties[$Name]
        if ($null -eq $property -or $null -eq $property.Value) {
            return ''
        }
        return [string]$property.Value
    }
    $source = & $read 'sourceAzureVmId'
    $isSource = [bool]($AzureVmId -and $source -and [string]::Equals($source, $AzureVmId, [System.StringComparison]::OrdinalIgnoreCase))
    $reset = [bool](& $read 'resetUtc')
    if ((& $read 'released') -eq 'True') {
        if ($reset -or $isSource) {
            return [pscustomobject]@{ Action = 'None'; Reason = 'Released' }
        }
        if (-not $AzureVmId) {
            return [pscustomobject]@{ Action = 'Refuse'; Reason = 'VmIdUnknown' }
        }
        return [pscustomobject]@{ Action = 'Refuse'; Reason = 'CopyNotReset' }
    }
    if (-not $AzureVmId) {
        return [pscustomobject]@{ Action = 'Refuse'; Reason = 'VmIdUnknown' }
    }
    if ($isSource) {
        return [pscustomobject]@{ Action = 'Release'; Reason = 'Source' }
    }
    if ($reset) {
        return [pscustomobject]@{ Action = 'Release'; Reason = 'ResetCopy' }
    }
    return [pscustomobject]@{ Action = 'Refuse'; Reason = 'CopyNotReset' }
}

function Get-DemoControlGoldenState {
    <#
    .SYNOPSIS
    T2's golden state, read fresh from the host: the capture record, the capture marker (Get-GoldenCaptureProgress),
    this host's Azure VM ID when either needs it (IMDS; a released copy's record with its reset recorded doesn't), and
    the relay's decision. Uses the golden script's functions, so the caller dot-sources it first. Returns Capture,
    Progress, and Decision.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [string] $StateRoot
    )

    $capture = Read-GoldenJson -Path ([System.IO.Path]::Combine($StateRoot, 'golden', 'capture.json'))
    $markerPath = Get-GoldenCaptureMarkerPath -Root $StateRoot
    $marker = $null
    if (Test-Path -LiteralPath $markerPath -PathType Leaf) {
        try {
            $marker = Read-GoldenJson -Path $markerPath
        }
        catch {
            $marker = $null
        }
        if ($null -eq $marker) {
            # A marker that exists but can't be read names nothing: Unreadable, which fails closed.
            $marker = New-Object -TypeName 'psobject'
        }
    }
    $vmId = ''
    $settled = $null -ne $capture -and (Get-DemoControlGoldenDecision -Capture $capture).Reason -eq 'Released'
    if ($null -ne $marker -or ($null -ne $capture -and -not $settled)) {
        try {
            $vmId = Get-GoldenImdsVmId
        }
        catch {
            $vmId = ''
        }
    }
    $progress = Get-GoldenCaptureProgress -Marker $marker -AzureVmId $vmId -NowUtc (Get-DemoControlUtcNow)
    return [pscustomobject]@{
        Capture  = $capture
        Progress = $progress
        Decision = (Get-DemoControlGoldenDecision -Capture $capture -AzureVmId $vmId -CaptureProgress $progress.State)
    }
}

function Get-DemoControlGoldenRefusal {
    # The relay's message when its golden decision leaves the guest alone (Refuse or Wait); empty otherwise. Pure.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]
        [object] $State,

        [Parameter(Mandatory = $true)]
        [string] $GuestName
    )

    $snapshot = ''
    $released = $false
    if ($null -ne $State.Capture) {
        if ($State.Capture.PSObject.Properties['snapshotName']) {
            $snapshot = [string]$State.Capture.snapshotName
        }
        $released = $State.Capture.PSObject.Properties['released'] -and [string]$State.Capture.released -eq 'True'
    }
    switch ($State.Decision.Reason) {
        'CaptureInProgress' {
            return ('A golden capture is in progress on {0} (snapshot {1}, since {2}), so {3} stays as the capture left it: off and air-gapped. The capture returns its source to service when it ends (GOLDEN.CAPTURE.SOURCE); start T2 again after that. If no capture runs (one was interrupted), run ./scripts/capture-t2-golden.ps1 again, which ends the marker and releases the source first, or ./scripts/start-demo.ps1 once that capture''s snapshot exists; from {4} this marker no longer holds a start back.' -f $env:COMPUTERNAME, $State.Progress.SnapshotName, $State.Progress.SinceUtc, $GuestName, $State.Progress.UntilUtc)
        }
        'CaptureMarkerUnreadable' {
            return ('A golden capture marker on {0} can''t be read, and only a capture writes it, so {1} is left as it is. Run ./scripts/capture-t2-golden.ps1 again, which ends the marker and releases the source first, or ./scripts/start-demo.ps1 once that capture''s snapshot exists.' -f $env:COMPUTERNAME, $GuestName)
        }
        'CopyNotReset' {
            if ($released) {
                return ('{0} runs a copy restored from the golden snapshot {1} whose record says released, but its Arc identity was never reset, so it may hold the captured identity; its guest isn''t started or used here. Run ./scripts/deploy.ps1: its T2 track resets the copy. Never reconnect it by hand.' -f $env:COMPUTERNAME, $snapshot)
            }
            return ('{0} runs a copy restored from the golden snapshot {1}, and its Arc identity hasn''t been reset yet, so its guest stays off and air-gapped. Run ./scripts/deploy.ps1: its T2 track resets the copy while the guest is still air-gapped, then releases it. Never reconnect it by hand.' -f $env:COMPUTERNAME, $snapshot)
        }
        'VmIdUnknown' {
            return ('This host''s Azure VM ID couldn''t be read (Instance Metadata Service), so it can''t be told from a copy restored from a golden snapshot{0} that may hold the captured Arc identity, and {1} is left as it is. Start T2 again in a few minutes; if it keeps failing, run ./scripts/deploy.ps1, which resets a restored copy.' -f $(if ($snapshot) { ' ({0})' -f $snapshot } else { '' }), $GuestName)
        }
    }
    return ''
}

function Get-DemoControlGuestVmPath {
    <#
    .SYNOPSIS
    This bundle's vm/hyperv-guest/GuestVm.ps1: the guest's credential, PowerShell Direct's recovery (issue #65), and the
    guest's state. Dot-sourcing it only defines functions, and they exist only in the scope that dot-sourced it, so a
    function that calls one of them loads it first, in its own scope, unless every path to it has (live, 2026-11-21: the
    Rca action didn't, so T2's export always failed; Vm.WorkloadSteps.Tests.ps1 checks every path).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    return [System.IO.Path]::Combine($script:ControlBundleRoot, 'vm', 'hyperv-guest', 'GuestVm.ps1')
}

function Invoke-DemoControlGuestCommand {
    # One script block in the guest over PowerShell Direct (VMBus, no network); a function of its own so tests can mock it.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string] $GuestName,

        [Parameter(Mandatory = $true)]
        [pscredential] $Credential,

        [Parameter(Mandatory = $true)]
        [scriptblock] $ScriptBlock,

        [AllowEmptyCollection()]
        [object[]] $ArgumentList = @()
    )

    return (Invoke-Command -VMName $GuestName -Credential $Credential -ScriptBlock $ScriptBlock -ArgumentList $ArgumentList -ErrorAction Stop)
}

$script:ControlGuestWarmupBlock = {
    # In the guest: one 'warmup --target T2', with the guest's own runner. Only functions every guest module has.
    param($Folder, $TimeoutSeconds)
    $modulePath = Join-Path -Path $Folder -ChildPath 'module\DbHubDemo.Vm.psd1'
    if (-not (Test-Path -LiteralPath $modulePath)) {
        throw 'T2 isn''t set up yet: the guest gets its demo module after SQL Server setup, so the workload runner is not installed in the guest yet.'
    }
    Import-Module -Name $modulePath -Force
    $install = Read-DemoVmJsonFile -Path (Get-DemoVmWorkloadPath -Root $Folder).InstallRecord
    if ($null -eq $install) {
        throw 'The workload runner is not installed in the guest yet.'
    }
    Invoke-DemoVmRunnerProcess -DotNetExe ([string]$install['dotnetExe']) -RunnerDll ([string]$install['runnerDll']) -ArgumentList @('warmup', '--target', 'T2', '--json') -TimeoutSeconds $TimeoutSeconds
}

function Invoke-DemoControlGuestReady {
    <#
    .SYNOPSIS
    T2's guest, made ready before activity starts on it: a golden snapshot's source that the capture left air-gapped
    is released, a restored copy whose Arc identity wasn't reset is refused, a guest that's off starts, and then,
    within TimeoutSeconds, the guest runs with a heartbeat, answers over PowerShell Direct, runs SQL Server, and accepts
    connections. Returns Status (Pass or Fail), Message, Evidence, and Credential (the one that signed in).

    .DESCRIPTION
    Live, 2026-11-03: a capture on 10-28 left its source's guest off, with no automatic start and its adapter
    disconnected, and only start-demo.ps1 or deploy.ps1 released it, so every start from the Fabric notebook found
    the guest off ("The virtual machine arcsql01 is not in running state") and T2 was missing for six days.
    The golden script from this bundle (Invoke-DemoGoldenGuest.ps1) is dot-sourced and its functions are reused: the
    capture record, the host's Azure VM ID, the bootstrap lock, the Release (on the source it only reconnects the
    adapter, sets the automatic start back to Start, starts the guest, and records released and releasedUtc; on a reset
    copy it skips the reset), the guest wait that also tries a pending password, and the SQL Server wait (SQL Server is
    started at once if its delayed automatic start hasn't started it). The snapshot's tag dbhubSourceReleasedUtc isn't
    written here (the host has no rights on rg-<prefix>-golden): start-demo.ps1 or deploy.ps1 writes it later, and
    their Release finds the source released and only confirms it. A guest that's off without a capture record gets
    the automatic start action Start, its designed state (GuestVm.ps1), and starts.
    Review, 2026-11-04: a start between a capture's Prepare and its snapshot released the source, so the snapshot kept a
    guest that wasn't air-gapped. Now nothing changes the guest while a capture is in progress on this host (the marker
    Prepare writes; Get-GoldenCaptureProgress), a released record counts only on the source or a reset copy, and the
    release and the start run under the host bootstrap's lock (which Prepare holds too), on what's read again under it.
    Sources: https://learn.microsoft.com/powershell/module/hyper-v/get-vm, https://learn.microsoft.com/powershell/module/hyper-v/set-vm,
    https://learn.microsoft.com/powershell/module/hyper-v/start-vm,
    https://learn.microsoft.com/virtualization/hyper-v-on-windows/user-guide/powershell-direct (checked 2026-11-03).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [string] $StateRoot,

        [Parameter(Mandatory = $true)]
        [string] $GuestName,

        [Parameter(Mandatory = $true)]
        [string] $AdministratorName,

        [Parameter(Mandatory = $true)]
        [string] $ToolsFolder,

        [ValidateRange(1, 3600)]
        [int] $TimeoutSeconds = 1200
    )

    $start = Get-DemoControlUtcNow
    $deadline = $start.AddSeconds($TimeoutSeconds)
    $left = { [int][System.Math]::Max(1, [System.Math]::Ceiling(($deadline - (Get-DemoControlUtcNow)).TotalSeconds)) }
    $evidence = [ordered]@{ guest = $GuestName }
    $fail = {
        param([string] $Message)
        $evidence['seconds'] = [int][System.Math]::Max(0, ((Get-DemoControlUtcNow) - $start).TotalSeconds)
        return [pscustomobject]@{ Status = 'Fail'; Message = $Message; Evidence = $evidence; Credential = $null }
    }

    # The golden script's functions, from this bundle; dot-sourcing runs nothing.
    . ([System.IO.Path]::Combine($script:ControlBundleRoot, 'vm', 'bootstrap', 'Invoke-DemoGoldenGuest.ps1')) -GuestName $GuestName -Root $StateRoot
    $script:Options = @{ Root = $StateRoot; SnapshotName = ''; ProveIsolation = $false; KeepIsolated = $false; SkipRotation = $true; EndCapture = $false }
    $golden = Get-DemoControlGoldenState -StateRoot $StateRoot
    $evidence['golden'] = $golden.Decision.Reason
    $refusal = Get-DemoControlGoldenRefusal -State $golden -GuestName $GuestName
    if ($refusal) {
        return (& $fail $refusal)
    }

    $vm = Get-VM -Name $GuestName -ErrorAction SilentlyContinue
    if ($golden.Decision.Action -eq 'Release' -or ($vm -and [string]$vm.State -in 'Off', 'Saved')) {
        # Anything that changes the guest runs under the host bootstrap's lock, which a capture's Prepare holds too, and
        # on what's read again under it: a capture may have prepared the guest while this waited (review, 2026-11-04).
        $lock = $null
        try {
            try {
                $lock = Enter-GoldenLock -TimeoutSeconds ([System.Math]::Min(300, (& $left)))
            }
            catch {
                return (& $fail ('{0} wasn''t changed: {1} Start T2 again in a few minutes.' -f $GuestName, [string]$_.Exception.Message))
            }
            $golden = Get-DemoControlGoldenState -StateRoot $StateRoot
            $evidence['golden'] = $golden.Decision.Reason
            $refusal = Get-DemoControlGoldenRefusal -State $golden -GuestName $GuestName
            if ($refusal) {
                return (& $fail $refusal)
            }
            if ($golden.Decision.Action -eq 'Release') {
                try {
                    $release = Invoke-GoldenRelease -Setting (Get-GoldenHostSetting)
                    $evidence['released'] = [string]$release['role']
                }
                catch {
                    return (& $fail ('The air gap that a golden capture left on {0} couldn''t be released: {1} Run ./scripts/start-demo.ps1, which releases it too.' -f $GuestName, [string]$_.Exception.Message))
                }
            }
            $vm = Get-VM -Name $GuestName -ErrorAction SilentlyContinue
            if ($vm -and [string]$vm.State -in 'Off', 'Saved') {
                $evidence['stateBefore'] = [string]$vm.State
                if ([string]$vm.AutomaticStartAction -ne 'Start') {
                    $evidence['startActionBefore'] = [string]$vm.AutomaticStartAction
                    Set-VM -Name $GuestName -AutomaticStartAction Start -AutomaticStartDelay 0
                }
                try {
                    Start-VM -Name $GuestName -ErrorAction Stop
                }
                catch {
                    # Hyper-V's own automatic start may have started it a moment earlier.
                    $now = Get-VM -Name $GuestName -ErrorAction SilentlyContinue
                    if (-not $now -or [string]$now.State -notin 'Running', 'Starting') {
                        return (& $fail ('{0} is {1} and couldn''t be started: {2}' -f $GuestName, [string]$vm.State, [string]$_.Exception.Message))
                    }
                }
                $evidence['started'] = $true
            }
        }
        finally {
            if ($null -ne $lock) {
                $lock.Dispose()
            }
        }
    }

    $vm = Get-VM -Name $GuestName -ErrorAction SilentlyContinue
    if (-not $vm) {
        return (& $fail ('T2 isn''t set up yet: the host hasn''t created its guest {0}.' -f $GuestName))
    }
    if (-not $evidence.Contains('stateBefore')) {
        $evidence['stateBefore'] = [string]$vm.State
    }

    # Running, with a heartbeat from its integration services.
    $vm = Get-VM -Name $GuestName -ErrorAction SilentlyContinue
    while (-not ($vm -and [string]$vm.State -eq 'Running' -and [string]$vm.Heartbeat -like 'Ok*')) {
        if ((Get-DemoControlUtcNow).AddSeconds(10) -ge $deadline) {
            $state = if ($vm) { '{0}, heartbeat {1}' -f [string]$vm.State, [string]$vm.Heartbeat } else { 'missing' }
            return (& $fail ('{0} didn''t run with a heartbeat within {1} seconds ({2}).' -f $GuestName, $TimeoutSeconds, $state))
        }
        Start-Sleep -Seconds 10
        $vm = Get-VM -Name $GuestName -ErrorAction SilentlyContinue
    }

    # PowerShell Direct, with the stored credential or a pending one that a rotation left. A channel that stays broken for
    # 30 seconds while the guest runs ends the wait with its error, which the relay clears with a restart (issue #65).
    try {
        $wait = Wait-GoldenGuest -UserName $AdministratorName -TimeoutSeconds (& $left) -BrokenChannelSeconds 30
    }
    catch {
        return (& $fail ([string]$_.Exception.Message))
    }
    $credential = $wait.Credential

    # SQL Server's service: started at once if its delayed automatic start hasn't started it yet.
    try {
        $sql = Invoke-DemoControlGuestCommand -GuestName $GuestName -Credential $credential -ScriptBlock $script:GuestSqlWaitBlock -ArgumentList @((& $left), 0)
    }
    catch {
        return (& $fail ('SQL Server''s service in {0} couldn''t be checked: {1}' -f $GuestName, [string]$_.Exception.Message))
    }
    $evidence['sqlService'] = [string]$sql.status
    $evidence['sqlStartedHere'] = [bool]$sql.startedByScript
    if ([string]$sql.status -eq 'Missing') {
        # Before the setup wizard's step (PaygWizard) the guest has no SQL Server, so no demo module or runner either:
        # the caller reports that as Not selected, never a Warning (Phase 28; Test-DemoT2NotSetUpText).
        return (& $fail ('T2 isn''t set up yet: SQL Server isn''t installed in {0} yet (the setup wizard''s step installs it), so the workload runner is not installed in the guest yet.' -f $GuestName))
    }
    if ([string]$sql.status -ne 'Running') {
        return (& $fail ('SQL Server''s service in {0} is {1} after {2} seconds.' -f $GuestName, [string]$sql.status, [int]$sql.seconds))
    }

    # Connections: the guest's runner warmup, tried again while it fails with a transient error.
    $guestFolder = $ToolsFolder
    $probe = {
        param($AttemptSeconds)
        Invoke-DemoControlGuestCommand -GuestName $GuestName -Credential $credential -ScriptBlock $script:ControlGuestWarmupBlock -ArgumentList @($guestFolder, $AttemptSeconds)
    }
    $ready = Wait-DemoControlTargetReady -Target 'T2' -Probe $probe -TimeoutSeconds (& $left)
    $evidence['ready'] = $ready.Status
    $evidence['readyAttempts'] = $ready.Attempts
    $evidence['seconds'] = [int][System.Math]::Max(0, ((Get-DemoControlUtcNow) - $start).TotalSeconds)
    if ($ready.Status -eq 'TimedOut') {
        return (& $fail ('SQL Server in {0} didn''t accept connections within {1} seconds: {2}' -f $GuestName, $TimeoutSeconds, (Get-DemoControlTail -Text $ready.LastError -Length 300)))
    }
    return [pscustomobject]@{ Status = 'Pass'; Message = ''; Evidence = $evidence; Credential = $credential }
}

function Invoke-DemoControlRunner {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string] $StateRoot,

        [Parameter(Mandatory = $true)]
        [System.Collections.IDictionary] $Request,

        [Parameter(Mandatory = $true)]
        [System.Collections.IDictionary] $Settings
    )

    $target = [string]$Request['target']
    $timeout = 1800
    if ($Request.Contains('timeoutSeconds') -and [int]$Request['timeoutSeconds'] -ge 30) {
        $timeout = [System.Math]::Min(5400, [int]$Request['timeoutSeconds'])
    }
    # The request may name T4's read replica itself (ADR 0025), checked like the settings' replicaServerFqdn.
    $replicaFqdn = ''
    if ($Request.Contains('replicaServerFqdn') -and $null -ne $Request['replicaServerFqdn'] -and [string]$Request['replicaServerFqdn']) {
        $replicaFqdn = ([string]$Request['replicaServerFqdn']).ToLowerInvariant()
        if ($target -ne 'T4' -or $replicaFqdn -notmatch $script:ControlReplicaFqdnPattern) {
            Write-DemoControlResult -ActionName 'Runner' -Status 'Fail' -Message 'The request''s replicaServerFqdn must be T4''s read replica, <name>.postgres.database.azure.com, and goes with target T4 only.'
            return
        }
    }
    $workload = Get-DemoVmWorkloadSetting -Settings $Settings
    $shutdown = Get-DemoVmNextShutdown -Time $workload.AutoShutdownTime -TimeZoneId $workload.AutoShutdownTimeZone
    $arguments = Get-DemoControlArgument -Value $Request['arguments'] -NextShutdown $shutdown.Iso
    $role = [string]$Settings['role']
    $label = 'runner ' + (@($arguments | Select-Object -First 2) -join ' ') + ' --target ' + $target
    # Activity waits for its target, bounded; reads, stops, and resets don't (Test-DemoControlActivityCommand).
    $activity = Test-DemoControlActivityCommand -Arguments $arguments
    $readySeconds = Get-DemoControlReadyTimeout -Target $target -Request $Request
    $readyNote = [ordered]@{}

    if ($role -eq 'SqlVm' -and $target -in @('T1', 'T3', 'T4', 'T5')) {
        $install = Read-DemoVmJsonFile -Path (Get-DemoVmWorkloadPath -Root $StateRoot).InstallRecord
        if ($null -eq $install) {
            Write-DemoControlResult -ActionName 'Runner' -Status 'Fail' -Message 'The workload runner is not installed on T1 yet.'
            return
        }
        $targetArguments = Get-DemoControlTargetArgument -Target $target -Arguments $arguments -Install $install -ReplicaServerFqdn $replicaFqdn
        if ($targetArguments.Error) {
            Write-DemoControlResult -ActionName 'Runner' -Status 'Fail' -Message $targetArguments.Error
            return
        }
        # replica-lag through T1's profile host (ADR 0025): the host runs it later with T4's read replica from these settings,
        # and without one it refuses the run where only its log says so (live, 2026-11-13), so that profile isn't stored.
        if ($target -eq 'T4' -and (Test-DemoControlReplicaLagProfile -Arguments $arguments) -and -not (Get-DemoControlInstallReplica -Install $install)) {
            Write-DemoControlResult -ActionName 'Runner' -Status 'Fail' -Message 'T1''s runner settings don''t name T4''s read replica, so T1''s profile host would refuse replica-lag; nothing was set. deploy.ps1 sends T1 its name.' -Evidence ([ordered]@{ target = $target; replicaKnown = $false })
            return
        }
        $full = $targetArguments.Arguments
        $dotnet = [string]$install['dotnetExe']
        $runnerDll = [string]$install['runnerDll']
        if ($activity -and $readySeconds -gt 0) {
            # The same target options as the command, so the warmup connects exactly as the command will.
            $warmup = (Get-DemoControlTargetArgument -Target $target -Arguments @('warmup', '--json') -Install $install -ReplicaServerFqdn $replicaFqdn).Arguments
            $probe = {
                param($AttemptSeconds)
                Invoke-DemoVmRunnerProcess -DotNetExe $dotnet -RunnerDll $runnerDll -ArgumentList $warmup -TimeoutSeconds $AttemptSeconds
            }
            $ready = Wait-DemoControlTargetReady -Target $target -Probe $probe -TimeoutSeconds $readySeconds
            $readyNote['ready'] = $ready.Status
            $readyNote['readySeconds'] = $ready.Seconds
            $readyNote['readyAttempts'] = $ready.Attempts
            if ($ready.Status -eq 'TimedOut') {
                $evidence = [ordered]@{ target = $target; ready = $ready.Status; readySeconds = $ready.Seconds; readyAttempts = $ready.Attempts; lastError = (Get-DemoControlTail -Text $ready.LastError -Length 400) }
                Write-DemoControlResult -ActionName 'Runner' -Status 'Fail' -Message ('{0}: {1} didn''t accept connections within {2} seconds ({3} attempts), so nothing was set. The last error: {4}' -f $label, $target, $readySeconds, $ready.Attempts, (Get-DemoControlTail -Text $ready.LastError -Length 300)) -Evidence $evidence
                return
            }
        }
        $run = Invoke-DemoVmRunnerProcess -DotNetExe $dotnet -RunnerDll $runnerDll -ArgumentList $full -TimeoutSeconds $timeout
    }
    elseif ($role -eq 'ArcHost' -and $target -eq 'T2') {
        $guest = Import-PowerShellDataFile -Path ([System.IO.Path]::Combine($script:ControlBundleRoot, 'vm', 'dsc', 'guest.psd1'))
        $guestName = [string]$guest.Name
        if ($Settings.Contains('guest') -and $null -ne $Settings['guest'] -and $Settings['guest']['name']) {
            $guestName = [string]$Settings['guest']['name']
        }
        # The guest restart that clears a broken PowerShell Direct channel, once for the caller's run (issue #65).
        . (Get-DemoControlGuestVmPath)
        $requestKey = if ($Request.Contains('recoveryKey')) { [string]$Request['recoveryKey'] } else { '' }
        $recoveryKey = Get-DemoGuestRecoveryKey -Key $requestKey -Prefix 'control'
        $lockSeconds = 120
        if ($Request.Contains('lockSeconds') -and $null -ne $Request['lockSeconds']) {
            $lockSeconds = [int][System.Math]::Max(0, [System.Math]::Min(600, [int]$Request['lockSeconds']))
        }
        $full = @($arguments) + @('--target', 'T2')
        $t2 = @{ StateRoot = $StateRoot; GuestName = $guestName; Guest = $guest; Arguments = $full; TimeoutSeconds = $timeout; Activity = $activity; ReadySeconds = $readySeconds; LockSeconds = $lockSeconds }
        # Only activity probes first; a read, a stop, or a reset just runs, and a broken channel it meets is cleared after it.
        $recovery = $null
        if ($activity) {
            $recovery = Invoke-DemoControlT2Recovery -StateRoot $StateRoot -GuestName $guestName -AdministratorName ([string]$guest.AdministratorName) -Key $recoveryKey -BeforeCommand
        }
        if ($null -ne $recovery -and -not $recovery.Recovered) {
            Write-DemoControlResult -ActionName 'Runner' -Status 'Fail' -Message ('{0}: PowerShell Direct into {1} is broken ({2}). {3}' -f $label, $guestName, (Get-DemoControlTail -Text ([string]$recovery.Reason) -Length 300), (ConvertTo-DemoControlRecoveryText -Recovery $recovery -GuestName $guestName)) -Evidence ([ordered]@{ target = $target; guestRecovery = (ConvertTo-DemoControlRecoveryEvidence -Recovery $recovery) })
            return
        }
        $attempt = $null
        $failure = $null
        try {
            $attempt = Invoke-DemoControlT2Attempt @t2
        }
        catch {
            $failure = $_
        }
        $failureText = if ($null -ne $failure) { [string]$failure.Exception.Message } elseif ($null -ne $attempt.Failure) { [string]$attempt.Failure.Message } else { '' }
        if ($null -eq $recovery -and (Test-DemoGuestChannelBroken -Text $failureText)) {
            $recovery = Invoke-DemoControlT2Recovery -StateRoot $StateRoot -GuestName $guestName -AdministratorName ([string]$guest.AdministratorName) -Key $recoveryKey -Reason $failureText
            if ($null -ne $recovery -and $recovery.Recovered) {
                $attempt = $null
                $failure = $null
                try {
                    $attempt = Invoke-DemoControlT2Attempt @t2
                }
                catch {
                    $failure = $_
                }
            }
        }
        $recoveryText = if ($null -ne $recovery) { ' ' + (ConvertTo-DemoControlRecoveryText -Recovery $recovery -GuestName $guestName) } else { '' }
        if ($null -ne $failure) {
            throw ('{0}{1}' -f [string]$failure.Exception.Message, $recoveryText)
        }
        foreach ($key in $attempt.ReadyNote.Keys) {
            $readyNote[$key] = $attempt.ReadyNote[$key]
        }
        if ($null -ne $recovery) {
            $readyNote['guestRecovery'] = ConvertTo-DemoControlRecoveryEvidence -Recovery $recovery
            $readyNote['guestRecovery']['guest'] = $guestName
        }
        if ($null -ne $attempt.Failure) {
            $evidence = [ordered]@{ target = $target }
            foreach ($key in $readyNote.Keys) {
                $evidence[$key] = $readyNote[$key]
            }
            Write-DemoControlResult -ActionName 'Runner' -Status $attempt.Failure.Status -Message ('{0}: {1}{2}' -f $label, $attempt.Failure.Message, $recoveryText) -Evidence $evidence
            return
        }
        $run = $attempt.Run
    }
    else {
        Write-DemoControlResult -ActionName 'Runner' -Status 'Fail' -Message ('Target {0} is not driven from this VM (role {1}): T1, T3, T4, and T5 run on sqlvm01, T2 through archost01.' -f $target, $role)
        return
    }

    $outcome = Get-DemoVmRunnerOutcome -Run $run -Label $label
    $evidence = [ordered]@{
        target   = $target
        exitCode = [int]$run.ExitCode
        stdout   = Get-DemoControlTail -Text $run.StdOut -Length 1800
        stderr   = Get-DemoControlTail -Text $run.StdErr -Length 500
    }
    foreach ($key in $readyNote.Keys) {
        $evidence[$key] = $readyNote[$key]
    }
    # The profile from the whole output, which the cut stdout can no longer show (re-review of PR 16, 2026-11-04).
    $runnerProfile = Get-DemoControlRunnerProfile -Text $run.StdOut
    if ($null -ne $runnerProfile) {
        $evidence['profile'] = $runnerProfile
    }
    # The running runs' bounds from the whole status, when the request asks for them (validate.ps1, F20, 2026-11-20).
    $wantBounds = $Request.Contains('bounds') -and [bool]$Request['bounds']
    if ($wantBounds) {
        $bounds = Get-DemoControlRunnerBound -Text $run.StdOut
        if ($null -ne $bounds) {
            $evidence['bounds'] = $bounds
        }
    }
    # Query Store's state from the whole output too (T1.QUERYSTORE and T2.QUERYSTORE, 2026-11-23).
    $runnerQueryStore = Get-DemoControlRunnerQueryStore -Text $run.StdOut
    if ($null -ne $runnerQueryStore) {
        $evidence['queryStore'] = $runnerQueryStore
    }
    $message = $outcome.Message
    if ($readyNote.Contains('readySeconds') -and [int]$readyNote['readySeconds'] -gt 0) {
        $message = '{0} ({1} accepted connections after {2} seconds.)' -f $message, $target, [int]$readyNote['readySeconds']
    }
    $status = $outcome.Status
    # A break this relay recovered from (a wait until the guest answered, or its restart) is a Warning, with what broke and
    # how it was cleared.
    if ($readyNote.Contains('guestRecovery') -and ([bool]$readyNote['guestRecovery']['restarted'] -or [string]$readyNote['guestRecovery']['action'] -eq 'Healed')) {
        $message = '{0} {1}' -f (ConvertTo-DemoControlRecoveryText -Recovery $readyNote['guestRecovery'] -GuestName ([string]$readyNote['guestRecovery']['guest']) -Done), $message
        if ($status -eq 'Pass') {
            $status = 'Warning'
        }
    }
    # The bounds only while the line still fits what a Run Command returns (4,096 bytes): otherwise they're left out, and the
    # check says the status was too long to carry them (boundsCut). Query Store's node, under 400 characters, stays: without
    # it T1.QUERYSTORE and T2.QUERYSTORE would blame a runner from before it (the RCA release, 2026-11-23).
    if ($evidence.Contains('bounds') -and (Get-DemoControlResultLine -ActionName 'Runner' -Status $status -Message $message -Evidence $evidence).Length -gt $script:ControlLineBudget) {
        $evidence.Remove('bounds')
        $evidence['boundsCut'] = $true
    }
    Write-DemoControlResult -ActionName 'Runner' -Status $status -Message $message -Evidence $evidence
}

function Invoke-DemoControlT2Attempt {
    <#
    .SYNOPSIS
    One attempt of T2's relay: for an activity, the guest is made ready first (Invoke-DemoControlGuestReady); then the
    runner command runs in the guest over PowerShell Direct. Returns Run (the runner's ExitCode, StdOut, and StdErr),
    ReadyNote (the readiness evidence), and Failure (Status, Message: the readiness result to write instead of running
    the command). Throws what PowerShell Direct throws.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [string] $StateRoot,

        [Parameter(Mandatory = $true)]
        [string] $GuestName,

        [Parameter(Mandatory = $true)]
        [System.Collections.IDictionary] $Guest,

        [Parameter(Mandatory = $true)]
        [string[]] $Arguments,

        [int] $TimeoutSeconds = 1800,

        [bool] $Activity,

        [int] $ReadySeconds = 0,

        [ValidateRange(0, 600)]
        [int] $LockSeconds = 120
    )

    $readyNote = [ordered]@{}
    # The guest's credential comes from GuestVm.ps1, which only the Runner action had loaded: the Rca action's export
    # failed with "Get-DemoGuestCredential is not recognized" (live, 2026-11-21). Loaded here, in this function's scope,
    # whichever action calls it; Test-Path sees what a caller loaded, and searches no module.
    if (-not (Test-Path -LiteralPath 'function:\Get-DemoGuestCredential')) {
        . (Get-DemoControlGuestVmPath)
    }
    if ($Activity) {
        # Live, 2026-11-03: the control's start found the guest off and air-gapped since a golden capture.
        $prepared = Invoke-DemoControlGuestReady -StateRoot $StateRoot -GuestName $GuestName -AdministratorName ([string]$Guest.AdministratorName) -ToolsFolder ([string]$Guest.ToolsFolder) -TimeoutSeconds ([System.Math]::Max(60, $ReadySeconds))
        foreach ($key in $prepared.Evidence.Keys) {
            $readyNote[$key] = $prepared.Evidence[$key]
        }
        if ($prepared.Evidence.Contains('seconds')) {
            $readyNote['readySeconds'] = [int]$prepared.Evidence['seconds']
        }
        if ($prepared.Status -ne 'Pass') {
            return [pscustomobject]@{ Run = $null; ReadyNote = $readyNote; Failure = [pscustomobject]@{ Status = $prepared.Status; Message = [string]$prepared.Message } }
        }
        $credential = $prepared.Credential
    }
    else {
        $credential = Get-DemoGuestCredential -SecretPath ([System.IO.Path]::Combine($StateRoot, 'protected', 'guest-administrator.bin')) -UserName $Guest.AdministratorName
    }
    # dbhubfx (2026-11-19): PowerShell Direct sessions that ran beside the host's own bootstrap pass failed. The command
    # waits for that pass and holds its lock while it runs in the guest, at most LockSeconds; when the lock isn't free by
    # then, it runs as before, and the evidence says so. Taken after the readiness wait, which takes the same lock itself
    # to release or start the guest.
    $lock = $null
    if ($LockSeconds -gt 0) {
        $lock = Enter-DemoControlBootstrapLock -StateRoot $StateRoot -Seconds $LockSeconds
    }
    if ($null -ne $lock) {
        $readyNote['lockSeconds'] = [int]$lock.Seconds
        if ([bool]$lock.TimedOut) {
            $readyNote['lockTimedOut'] = $true
        }
    }
    try {
        $run = Invoke-DemoControlGuestCommand -GuestName $GuestName -Credential $credential -ArgumentList @($Guest.ToolsFolder, $Arguments, $TimeoutSeconds) -ScriptBlock {
            param($Folder, $Arguments, $TimeoutSeconds)
            $modulePath = Join-Path -Path $Folder -ChildPath 'module\DbHubDemo.Vm.psd1'
            if (-not (Test-Path -LiteralPath $modulePath)) {
                # Before SQL Server setup, the guest has no demo module yet (Phase 28 live finding): the caller reports
                # Not selected, not a Warning.
                throw 'T2 isn''t set up yet: the guest gets its demo module after SQL Server setup, so the workload runner is not installed in the guest yet.'
            }
            Import-Module -Name $modulePath -Force
            $install = Read-DemoVmJsonFile -Path (Get-DemoVmWorkloadPath -Root $Folder).InstallRecord
            if ($null -eq $install) {
                throw 'The workload runner is not installed in the guest yet.'
            }
            Invoke-DemoVmRunnerProcess -DotNetExe ([string]$install['dotnetExe']) -RunnerDll ([string]$install['runnerDll']) -ArgumentList $Arguments -TimeoutSeconds $TimeoutSeconds
        }
    }
    finally {
        if ($null -ne $lock -and $null -ne $lock.Stream) {
            $lock.Stream.Dispose()
        }
    }
    return [pscustomobject]@{ Run = $run; ReadyNote = $readyNote; Failure = $null }
}

function Enter-DemoControlBootstrapLock {
    <#
    .SYNOPSIS
    Takes the host bootstrap's own lock (bootstrap.lock in StateRoot) with the sign-in data check's helper,
    Enter-DemoSignInBootstrapLock from this bundle's Invoke-DemoSignInResidue.ps1, as the Arc onboarding does: it waits up
    to Seconds while a bootstrap run holds it, and a run that starts meanwhile exits and runs again 5 minutes later.
    Returns that helper's Stream, Seconds, and TimedOut, or $null when this bundle has no such helper.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [string] $StateRoot,

        [ValidateRange(1, 7200)]
        [int] $Seconds = 120
    )

    $path = [System.IO.Path]::Combine($script:ControlBundleRoot, 'vm', 'bootstrap', 'Invoke-DemoSignInResidue.ps1')
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        return $null
    }
    # Dot-sourced in this function's scope, so the script's own parameters stay here; it only defines its functions.
    . $path
    if (-not (Get-Command -Name 'Enter-DemoSignInBootstrapLock' -CommandType Function -ErrorAction SilentlyContinue)) {
        return $null
    }
    return (Enter-DemoSignInBootstrapLock -Root $StateRoot -Seconds $Seconds)
}

function Invoke-DemoControlT2Recovery {
    <#
    .SYNOPSIS
    T2's relay clears a broken PowerShell Direct channel (issue #65): with -BeforeCommand, only when the guest has run
    with a healthy heartbeat for at least 5 minutes and a probe finds the channel broken, so a command doesn't wait out
    its readiness bound against it (live, 2026-11-18: a Run all dispatch waited 1,200 seconds); otherwise after a command
    failed with a broken channel. Invoke-DemoGuestRecovery restarts the guest at most once for the caller's run (Key).
    Returns its result, or $null when nothing needed it.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string] $StateRoot,

        [Parameter(Mandatory = $true)]
        [string] $GuestName,

        [Parameter(Mandatory = $true)]
        [string] $AdministratorName,

        [Parameter(Mandatory = $true)]
        [string] $Key,

        [AllowEmptyString()]
        [string] $Reason = '',

        [switch] $BeforeCommand
    )

    $secretPath = [System.IO.Path]::Combine($StateRoot, 'protected', 'guest-administrator.bin')
    if (-not (Test-Path -LiteralPath $secretPath -PathType Leaf)) {
        return $null
    }
    # GuestVm.ps1's functions, in this function's scope when its caller hasn't loaded them (live, 2026-11-21).
    if (-not (Test-Path -LiteralPath 'function:\Invoke-DemoGuestRecovery')) {
        . (Get-DemoControlGuestVmPath)
    }
    $credential = Get-DemoGuestCredential -SecretPath $secretPath -UserName $AdministratorName
    if ($BeforeCommand) {
        $vm = Get-VM -Name $GuestName -ErrorAction SilentlyContinue
        if (-not $vm -or [string]$vm.State -ne 'Running' -or [string]$vm.Heartbeat -notlike 'Ok*' -or (Get-DemoGuestUptime -Vm $vm) -lt 5) {
            return $null
        }
        $probe = Test-DemoGuestChannel -Name $GuestName -Credential $credential
        if (-not $probe.Broken) {
            return $null
        }
        $Reason = [string]$probe.Error
    }
    return (Invoke-DemoGuestRecovery -Name $GuestName -Credential $credential -Key $Key -By 'the T2 relay' -Reason $Reason -StateRoot $StateRoot -Confirm:$false)
}

function ConvertTo-DemoControlRecoveryEvidence {
    # The result line's guestRecovery, compact, so it fits the 4 KB the instance view keeps: Invoke-DemoGuestRecovery's
    # result, or a map this made already. Pure.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [object] $Recovery
    )

    if ($Recovery -is [System.Collections.IDictionary]) {
        return $Recovery
    }
    $at = $Recovery.PSObject.Properties['AtUtc']
    return [ordered]@{
        action     = [string]$Recovery.Action
        restarted  = [bool]$Recovery.Restarted
        recovered  = [bool]$Recovery.Recovered
        seconds    = [int]$Recovery.Seconds
        atUtc      = $(if ($null -ne $at) { [string]$at.Value } else { '' })
        restartUtc = [string]$Recovery.RestartUtc
        stoppedBy  = [string]$Recovery.StoppedBy
        by         = [string]$Recovery.By
        key        = [string]$Recovery.Key
        reason     = Get-DemoControlTail -Text ([string]$Recovery.Reason) -Length 200
        message    = Get-DemoControlTail -Text ([string]$Recovery.Message) -Length 300
    }
}

function ConvertTo-DemoControlRecoveryText {
    <#
    .SYNOPSIS
    One sentence on a recovery for the result line. Pure.

    .DESCRIPTION
    -Done: the command ran after the restart; what broke, and that the restart cleared it. Otherwise the command still
    failed: that the run's one restart didn't keep the channel working, or why the guest wasn't restarted.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]
        [object] $Recovery,

        [string] $GuestName = 'the guest',

        [switch] $Done
    )

    $evidence = ConvertTo-DemoControlRecoveryEvidence -Recovery $Recovery
    if ($Done) {
        if (-not [bool]$evidence['restarted']) {
            return ('PowerShell Direct into {0} broke for a moment ({1}), so the command ran once {0} answered again.' -f $GuestName, $evidence['reason'])
        }
        return ('PowerShell Direct into {0} was broken ({1}), so archost01 restarted {0} once ({2} s), and the command then ran.' -f $GuestName, $evidence['reason'], [int]$evidence['seconds'])
    }
    if ([bool]$evidence['restarted']) {
        return ('archost01 restarted {0} once for this run ({1} s), {2}.' -f $GuestName, [int]$evidence['seconds'], $(if ([bool]$evidence['recovered']) { 'and its channel broke again' } else { 'and it still didn''t answer over PowerShell Direct' }))
    }
    if ([string]$evidence['action'] -eq 'Healed') {
        return ('It ran again once {0} answered, and broke again.' -f $GuestName)
    }
    return [string]$evidence['message']
}

function Invoke-DemoControlStopGuest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [System.Collections.IDictionary] $Request,

        [Parameter(Mandatory = $true)]
        [System.Collections.IDictionary] $Settings,

        [string] $StateRoot = 'C:\ProgramData\DbHubDemo'
    )

    $guest = Import-PowerShellDataFile -Path ([System.IO.Path]::Combine($script:ControlBundleRoot, 'vm', 'dsc', 'guest.psd1'))
    $guestName = [string]$guest.Name
    if ($Settings.Contains('guest') -and $null -ne $Settings['guest'] -and $Settings['guest']['name']) {
        $guestName = [string]$Settings['guest']['name']
    }
    # A restart that its process didn't finish (#65) ends here, so nothing starts the guest that this stop turns off.
    . (Get-DemoControlGuestVmPath)
    Close-DemoGuestRecoveryUnfinished -StateRoot $StateRoot -Confirm:$false
    $minutes = 10
    if ($Request.Contains('timeoutMinutes') -and [int]$Request['timeoutMinutes'] -ge 1) {
        $minutes = [System.Math]::Min(30, [int]$Request['timeoutMinutes'])
    }
    $vm = Get-VM -Name $guestName -ErrorAction SilentlyContinue
    if (-not $vm) {
        Write-DemoControlResult -ActionName 'StopGuest' -Status 'Pass' -Message ('There is no guest {0} on this host.' -f $guestName) -Evidence @{ guest = $guestName; state = 'NotCreated' }
        return
    }
    if ([string]$vm.State -eq 'Off') {
        Write-DemoControlResult -ActionName 'StopGuest' -Status 'Pass' -Message ('{0} is already off.' -f $guestName) -Evidence @{ guest = $guestName; state = 'Off' }
        return
    }
    $clock = [System.Diagnostics.Stopwatch]::StartNew()
    # A guest operating system shutdown through the Hyper-V shutdown integration service; -Force only skips
    # the prompt that a signed-in session would otherwise raise.
    Stop-VM -Name $guestName -Force -AsJob | Out-Null
    $deadline = [DateTime]::UtcNow.AddMinutes($minutes)
    while ([DateTime]::UtcNow -lt $deadline) {
        if ([string](Get-VM -Name $guestName).State -eq 'Off') {
            Write-DemoControlResult -ActionName 'StopGuest' -Status 'Pass' -Message ('{0} shut down cleanly in {1:N0} seconds.' -f $guestName, $clock.Elapsed.TotalSeconds) -Evidence @{ guest = $guestName; state = 'Off'; seconds = [int]$clock.Elapsed.TotalSeconds }
            return
        }
        Start-Sleep -Seconds 5
    }
    $state = [string](Get-VM -Name $guestName).State
    Write-DemoControlResult -ActionName 'StopGuest' -Status 'Warning' -Message ('{0} was still {1} after {2} minutes. Deallocating the host shuts it down through its automatic stop action (ShutDown).' -f $guestName, $state, $minutes) -Evidence @{ guest = $guestName; state = $state; seconds = [int]$clock.Elapsed.TotalSeconds }
}

function Test-DemoControlRcaSidecarId {
    # Whether a value is a Query Store sidecar's documentId (rca/transport.schema.json, sidecarId; at most 88 characters,
    # sidecar.schema.json). An evidence document's ID never is one: it doesn't end in -sidecar. The pattern ends where the
    # value does, as the schema's does ((?![\s\S]), not .NET's $, which matches before a final line feed), and a value with
    # a line feed anywhere is refused.
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [AllowNull()]
        [object] $Value
    )

    return ($Value -is [string] -and $Value.Length -le 88 -and -not $Value.Contains("`n") -and $Value -cmatch $script:ControlRcaSidecarIdPattern)
}

function Get-DemoControlRcaArgument {
    <#
    .SYNOPSIS
    The runner arguments of an Rca request (ADR 0031, rca/README.md, The runner's commands), from validated values only:
    'rca export --session <id or none> [--final] [--end-capture] [--not-before <UTC>]', or 'rca part --document
    <documentId> --part <index>', an evidence document's part or a Query Store sidecar's (2026-11-23).
    Throws on a request that isn't one of them. Returns Arguments, Command, DocumentId, Part, TimeoutSeconds, EndCapture
    (an export with endCapture, a session's stop, 2026-11-23), and NotBefore (a control session's export with
    notBeforeUtc, 2026-12-09: the session's start less the runbook's slack, yyyy-MM-ddTHH:mm:ssZ, or empty). A runner that
    predates an option refuses it, and Invoke-DemoControlRca runs the export again without it.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [System.Collections.IDictionary] $Request
    )

    $command = if ($Request.Contains('command')) { [string]$Request['command'] } else { '' }
    $timeout = 600
    $endCapture = $false
    $notBefore = ''
    if ($command -ceq 'export') {
        $session = if ($Request.Contains('sessionId') -and $null -ne $Request['sessionId']) { [string]$Request['sessionId'] } else { '' }
        if ($session -and $session -cnotmatch $script:ControlRcaSessionPattern) {
            throw 'The request''s sessionId must be a control session''s ID (32 lowercase hex characters) or empty.'
        }
        if (-not $session) {
            $session = 'none'
        }
        $arguments = @('rca', 'export', '--session', $session)
        if ($Request.Contains('final') -and [bool]$Request['final']) {
            $arguments += '--final'
        }
        if ($Request.Contains('endCapture') -and $Request['endCapture'] -is [bool] -and $Request['endCapture']) {
            $endCapture = $true
            $arguments += '--end-capture'
        }
        if ($Request.Contains('notBeforeUtc') -and $null -ne $Request['notBeforeUtc'] -and $session -cne 'none') {
            # A JSON parser may have made the time a DateTime already (PowerShell 7's ConvertFrom-Json does).
            $value = $Request['notBeforeUtc']
            if ($value -is [datetime]) {
                $value = $(if ($value.Kind -eq [System.DateTimeKind]::Unspecified) { [datetime]::SpecifyKind($value, [System.DateTimeKind]::Utc) } else { $value.ToUniversalTime() }).ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [System.Globalization.CultureInfo]::InvariantCulture)
            }
            elseif ($value -is [System.DateTimeOffset]) {
                $value = $value.UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [System.Globalization.CultureInfo]::InvariantCulture)
            }
            if ([string]$value -cnotmatch '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$') {
                throw 'The request''s notBeforeUtc must be a UTC time, yyyy-MM-ddTHH:mm:ssZ.'
            }
            $notBefore = [string]$value
            $arguments += @('--not-before', $notBefore)
        }
        $documentId = ''
        $part = 0
    }
    elseif ($command -ceq 'part') {
        $documentId = if ($Request.Contains('documentId')) { [string]$Request['documentId'] } else { '' }
        # A sidecar's parts come through here too (2026-11-23): its own ID, whose line has its own marker
        # (Get-DemoControlRcaLine).
        if ($documentId -cnotmatch $script:ControlRcaDocumentPattern -and -not (Test-DemoControlRcaSidecarId -Value $documentId)) {
            throw 'The request''s documentId isn''t an evidence document''s ID or a sidecar''s (rca/README.md, The evidence document, and The sidecar).'
        }
        $part = 0
        if ($Request.Contains('part') -and $null -ne $Request['part'] -and [string]$Request['part'] -match '^[0-9]{1,2}$') {
            $part = [int]$Request['part']
        }
        if ($part -lt 1 -or $part -gt 99) {
            throw 'The request''s part must be a whole number from 1 to 99.'
        }
        $arguments = @('rca', 'part', '--document', $documentId, '--part', [string]$part)
        $timeout = 120
    }
    else {
        throw 'The request''s command must be export or part.'
    }
    if ($Request.Contains('timeoutSeconds') -and $null -ne $Request['timeoutSeconds'] -and [int]$Request['timeoutSeconds'] -ge 30) {
        $timeout = [System.Math]::Min(900, [int]$Request['timeoutSeconds'])
    }
    return [pscustomobject]@{ Arguments = $arguments; Command = $command; DocumentId = $documentId; Part = $part; TimeoutSeconds = $timeout; EndCapture = $endCapture; NotBefore = $notBefore }
}

function Get-DemoControlRcaRetry {
    <#
    .SYNOPSIS
    An Rca export's arguments without the options its runner refused (System.CommandLine's "Unrecognized command or
    argument", before it runs anything): --end-capture (2026-11-23) and --not-before with its value (2026-12-09), each
    noted in -Evidence (endCaptureUnsupported, notBeforeUnsupported). $null when the runner refused none of them, so
    nothing is run again.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [object] $Run,

        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [string[]] $Arguments,

        [Parameter(Mandatory = $true)]
        [System.Collections.IDictionary] $Evidence
    )

    if ([int]$Run.ExitCode -eq 0) {
        return $null
    }
    $text = [string]$Run.StdErr + [string]$Run.StdOut
    $kept = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $dropped = $false
    for ($i = 0; $i -lt $Arguments.Count; $i++) {
        $argument = $Arguments[$i]
        if ($argument -ceq '--end-capture' -and $text -match 'Unrecognized command or argument ''--end-capture''') {
            $Evidence['endCaptureUnsupported'] = $true
            $dropped = $true
            continue
        }
        if ($argument -ceq '--not-before' -and $text -match 'Unrecognized command or argument ''--not-before''') {
            $Evidence['notBeforeUnsupported'] = $true
            $dropped = $true
            $i++
            continue
        }
        $kept.Add($argument)
    }
    if (-not $dropped) {
        return $null
    }
    return , $kept.ToArray()
}

function Get-DemoControlRcaLine {
    <#
    .SYNOPSIS
    The one line the runner printed for an Rca request, checked against the contract (rca/transport.schema.json): the
    export's 'DBHUBDEMO-RCA-INDEX <json>', or the part's 'DBHUBDEMO-RCA 1 <documentId> <index>/<count> <sha256> <base64>'
    for the document and part asked for; a sidecar's part, 'DBHUBDEMO-RCAS 1 ...' (sidecarPartLine), when the document is
    a sidecar, so a request takes only its own kind's line. At most 3,400 ASCII characters. '' when the output has no
    such line.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowEmptyString()]
        [AllowNull()]
        [string] $Text,

        [Parameter(Mandatory = $true)]
        [ValidateSet('export', 'part')]
        [string] $Command,

        [AllowEmptyString()]
        [string] $DocumentId = '',

        [int] $Part = 0
    )

    $found = ''
    $partPattern = $script:ControlRcaPartPattern
    if (Test-DemoControlRcaSidecarId -Value $DocumentId) {
        $partPattern = $script:ControlRcaSidecarPartPattern
    }
    foreach ($raw in ([string]$Text -split '\r?\n')) {
        $line = $raw.Trim()
        if ($line.Length -gt 3400 -or $line -match '[^\x20-\x7E]') {
            continue
        }
        if ($Command -eq 'export') {
            if ($line.StartsWith('DBHUBDEMO-RCA-INDEX {', [System.StringComparison]::Ordinal) -and $line.EndsWith('}', [System.StringComparison]::Ordinal)) {
                $found = $line
            }
            continue
        }
        if ($line -cmatch $partPattern) {
            $fields = $line.Split(' ')
            if ($fields[2] -ceq $DocumentId -and [int]($fields[3].Split('/')[0]) -eq $Part) {
                $found = $line
            }
        }
    }
    return $found
}

function Wait-DemoControlGuestAnswer {
    <#
    .SYNOPSIS
    Waits at most -Seconds for T2's guest to answer PowerShell Direct, and never starts it (2026-12-09): a session's start
    sends its export of an earlier session's capture to archost01 right after the host first runs, while the guest, which
    starts with the host, is still starting, and an export sent then failed at once. It waits while the guest runs or is
    starting, or is off with its automatic start on (Set-VM -AutomaticStartAction Start, which the host's GuestVm step sets);
    a guest that's off otherwise, or in any other state, isn't waited for. Returns Answered, Seconds, and State.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [string] $StateRoot,

        [Parameter(Mandatory = $true)]
        [string] $GuestName,

        [Parameter(Mandatory = $true)]
        [System.Collections.IDictionary] $Guest,

        [ValidateRange(1, 1200)]
        [int] $Seconds,

        [ValidateRange(1, 60)]
        [int] $PollSeconds = 10
    )

    if (-not (Test-Path -LiteralPath 'function:\Get-DemoGuestCredential')) {
        . (Get-DemoControlGuestVmPath)
    }
    $started = Get-DemoControlUtcNow
    $deadline = $started.AddSeconds($Seconds)
    $credential = $null
    while ($true) {
        $vm = Get-VM -Name $GuestName -ErrorAction SilentlyContinue
        $state = 'Missing'
        if ($vm) {
            $state = [string]$vm.State
        }
        $waiting = $state -in 'Running', 'Starting' -or ($state -eq 'Off' -and [string]$vm.AutomaticStartAction -eq 'Start')
        if ($state -eq 'Running') {
            if ($null -eq $credential) {
                $credential = Get-DemoGuestCredential -SecretPath ([System.IO.Path]::Combine($StateRoot, 'protected', 'guest-administrator.bin')) -UserName $Guest.AdministratorName
            }
            if (Test-DemoGuestOnline -Name $GuestName -Credential $credential) {
                return [pscustomobject]@{ Answered = $true; Seconds = [int]((Get-DemoControlUtcNow) - $started).TotalSeconds; State = $state }
            }
        }
        if (-not $waiting -or (Get-DemoControlUtcNow) -ge $deadline) {
            return [pscustomobject]@{ Answered = $false; Seconds = [int]((Get-DemoControlUtcNow) - $started).TotalSeconds; State = $state }
        }
        Start-Sleep -Seconds $PollSeconds
    }
}

function Invoke-DemoControlRca {
    <#
    .SYNOPSIS
    The Rca action (ADR 0031): the runner's evidence export on this VM, which the control's runbook and the operator's
    scripts run through managed Run Commands. On sqlvm01 the runner exports what its observer captured on T1, T3, T4, and
    T4's read replica; on archost01 it runs in T2's guest over PowerShell Direct, as the Runner action does, without
    making the guest ready or restarting it: an export never starts anything.

    .DESCRIPTION
    It prints two lines: the one result line (DBHUBDEMO-WORKLOAD, with an ADR 0012 status: Pass, Not selected when
    there was nothing to export, Not supported for a runner older than the export, Fail otherwise), then the runner's own
    line, checked against the contract (Get-DemoControlRcaLine), last, so the 4 KB of output that the instance view keeps
    always holds it whole (https://learn.microsoft.com/azure/virtual-machines/windows/run-command-managed).
    A session's stop asks for the capture's end (endCapture, 2026-11-23: --end-capture), and a control session's export
    for its start less the runbook's slack (notBeforeUtc, 2026-12-09: --not-before), so no window of the session's starts
    before it, even on a VM whose start's export with no session didn't run. A runner from before an option refuses it
    before it exports anything, so the export runs again without it, as before (Get-DemoControlRcaRetry), and the evidence
    says so (endCaptureUnsupported, notBeforeUnsupported): without the first, its observer goes on capturing until the VM
    stops, and the runner's index says what's left; without the second, the session's first document there can start
    before the session, which the runbook leaves out. When the runner got an option, the evidence has endCapture or
    notBefore, so the runbook can tell a control script that predates it.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string] $StateRoot,

        [Parameter(Mandatory = $true)]
        [System.Collections.IDictionary] $Request,

        [Parameter(Mandatory = $true)]
        [System.Collections.IDictionary] $Settings
    )

    $role = [string]$Settings['role']
    try {
        $rca = Get-DemoControlRcaArgument -Request $Request
    }
    catch {
        Write-DemoControlResult -ActionName 'Rca' -Status 'Fail' -Message $_.Exception.Message -Evidence ([ordered]@{ host = $role })
        return
    }
    $label = 'runner rca {0}' -f $rca.Command
    $evidence = [ordered]@{ host = $role; command = $rca.Command }
    if ($role -eq 'SqlVm') {
        $install = Read-DemoVmJsonFile -Path (Get-DemoVmWorkloadPath -Root $StateRoot).InstallRecord
        if ($null -eq $install) {
            Write-DemoControlResult -ActionName 'Rca' -Status 'Not selected' -Message 'The workload runner is not installed on T1 yet, so it has captured nothing to export.' -Evidence $evidence
            return
        }
        $arguments = $rca.Arguments
        $run = Invoke-DemoVmRunnerProcess -DotNetExe ([string]$install['dotnetExe']) -RunnerDll ([string]$install['runnerDll']) -ArgumentList $arguments -TimeoutSeconds $rca.TimeoutSeconds
        # The same export again without each option a runner from before it refused (each retry drops at least one of two).
        for ($retry = 0; $retry -lt 2; $retry++) {
            $next = Get-DemoControlRcaRetry -Run $run -Arguments $arguments -Evidence $evidence
            if ($null -eq $next) {
                break
            }
            $arguments = $next
            $run = Invoke-DemoVmRunnerProcess -DotNetExe ([string]$install['dotnetExe']) -RunnerDll ([string]$install['runnerDll']) -ArgumentList $arguments -TimeoutSeconds $rca.TimeoutSeconds
        }
    }
    elseif ($role -eq 'ArcHost') {
        $guest = Import-PowerShellDataFile -Path ([System.IO.Path]::Combine($script:ControlBundleRoot, 'vm', 'dsc', 'guest.psd1'))
        $guestName = [string]$guest.Name
        if ($Settings.Contains('guest') -and $null -ne $Settings['guest'] -and $Settings['guest']['name']) {
            $guestName = [string]$Settings['guest']['name']
        }
        $evidence['guest'] = $guestName
        $lockSeconds = 30
        if ($Request.Contains('lockSeconds') -and $null -ne $Request['lockSeconds']) {
            $lockSeconds = [int][System.Math]::Max(0, [System.Math]::Min(600, [int]$Request['lockSeconds']))
        }
        if ($Request.Contains('guestWaitSeconds') -and $null -ne $Request['guestWaitSeconds'] -and [string]$Request['guestWaitSeconds'] -match '^[0-9]{1,4}$' -and [int]$Request['guestWaitSeconds'] -gt 0) {
            # A session's start sends this right after archost01 first runs, while T2's guest may still be starting
            # (2026-12-09): the export waits for it to answer, at most the request's bound, and never starts it.
            $waited = Wait-DemoControlGuestAnswer -StateRoot $StateRoot -GuestName $guestName -Guest $guest -Seconds ([System.Math]::Min(1200, [int]$Request['guestWaitSeconds']))
            $evidence['guestWaitSeconds'] = [int]$waited.Seconds
            $evidence['guestState'] = [string]$waited.State
            if (-not $waited.Answered) {
                $evidence['guestUnanswered'] = $true
            }
        }
        try {
            $arguments = $rca.Arguments
            $attempt = Invoke-DemoControlT2Attempt -StateRoot $StateRoot -GuestName $guestName -Guest $guest -Arguments $arguments -TimeoutSeconds $rca.TimeoutSeconds -Activity $false -LockSeconds $lockSeconds
            for ($retry = 0; $retry -lt 2; $retry++) {
                $next = Get-DemoControlRcaRetry -Run $attempt.Run -Arguments $arguments -Evidence $evidence
                if ($null -eq $next) {
                    break
                }
                $arguments = $next
                $attempt = Invoke-DemoControlT2Attempt -StateRoot $StateRoot -GuestName $guestName -Guest $guest -Arguments $arguments -TimeoutSeconds $rca.TimeoutSeconds -Activity $false -LockSeconds $lockSeconds
            }
        }
        catch {
            $text = [string]$_.Exception.Message
            $status = 'Fail'
            if ($text -match 'isn''t set up yet|not installed in the guest yet') {
                $status = 'Not selected'
            }
            Write-DemoControlResult -ActionName 'Rca' -Status $status -Message ('{0} in {1}: {2}' -f $label, $guestName, (Get-DemoControlTail -Text $text -Length 400)) -Evidence $evidence
            return
        }
        $run = $attempt.Run
    }
    else {
        Write-DemoControlResult -ActionName 'Rca' -Status 'Fail' -Message ('The RCA export runs on sqlvm01 (T1, T3, T4, and its read replica) and on archost01 (T2''s guest), not with role {0}.' -f $role) -Evidence $evidence
        return
    }

    if ($rca.EndCapture -and -not $evidence.Contains('endCaptureUnsupported')) {
        # The runner got --end-capture, so the runbook can tell this from a control script that predates it, which sends none.
        $evidence['endCapture'] = $true
    }
    if ($rca.NotBefore -and -not $evidence.Contains('notBeforeUnsupported')) {
        # The runner got --not-before (2026-12-09), likewise.
        $evidence['notBefore'] = $true
    }
    $evidence['exitCode'] = [int]$run.ExitCode
    $line = Get-DemoControlRcaLine -Text $run.StdOut -Command $rca.Command -DocumentId $rca.DocumentId -Part $rca.Part
    $errorText = Get-DemoControlTail -Text $run.StdErr -Length 300
    if ($run.ExitCode -ne 0 -and ([string]$run.StdErr + [string]$run.StdOut) -match 'Unrecognized command or argument|Required command was not provided') {
        $evidence['oldRunner'] = $true
        Write-DemoControlResult -ActionName 'Rca' -Status 'Not supported' -Message ('{0}: this VM''s runner predates the RCA export (ADR 0031), so nothing was exported; ./scripts/deploy.ps1 updates it.' -f $label) -Evidence $evidence
        return
    }
    if ($rca.Command -eq 'export' -and $run.ExitCode -eq 2) {
        Write-DemoControlResult -ActionName 'Rca' -Status 'Not selected' -Message ('{0}: nothing was captured since the last export.' -f $label) -Evidence $evidence
        if ($line) {
            Write-DemoControlLine -Line $line
        }
        return
    }
    if ($run.ExitCode -ne 0 -or -not $line) {
        $why = if ($run.ExitCode -ne 0) { 'exit code {0}' -f $run.ExitCode } else { 'no line the contract allows' }
        Write-DemoControlResult -ActionName 'Rca' -Status 'Fail' -Message ('{0}: {1}. {2}' -f $label, $why, $errorText).Trim() -Evidence $evidence
        return
    }
    Write-DemoControlResult -ActionName 'Rca' -Status 'Pass' -Message ('{0}: its line follows.' -f $label) -Evidence $evidence
    Write-DemoControlLine -Line $line
}

function Get-DemoControlRcaSidecarArgument {
    <#
    .SYNOPSIS
    The runner arguments of a Query Store sidecar action (rca/README.md, The runner's commands; 2026-11-23), from
    validated values only: RcaSidecarExport's 'rca sidecar-export --session <id or none> [--final] [--page <n>]', or
    RcaAck's 'rca ack --document <id>[,<id>...]' for the request's documentIds: 1 to 64 sidecar IDs
    (Test-DemoControlRcaSidecarId), each sent once. Throws on a request that isn't one of them. Returns Arguments,
    Command, Documents (how many IDs the ack sends), and TimeoutSeconds.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('RcaSidecarExport', 'RcaAck')]
        [string] $ActionName,

        [Parameter(Mandatory = $true)]
        [System.Collections.IDictionary] $Request
    )

    $documents = 0
    if ($ActionName -eq 'RcaSidecarExport') {
        $command = 'sidecar-export'
        $timeout = 600
        $session = if ($Request.Contains('sessionId') -and $null -ne $Request['sessionId']) { [string]$Request['sessionId'] } else { '' }
        # The pattern's $ also matches before a final line feed, as in Test-DemoControlRcaSidecarId.
        if ($session -and ($session -cnotmatch $script:ControlRcaSessionPattern -or $session.Contains("`n"))) {
            throw 'The request''s sessionId must be a control session''s ID (32 lowercase hex characters) or empty.'
        }
        if (-not $session) {
            $session = 'none'
        }
        $arguments = @('rca', 'sidecar-export', '--session', $session)
        if ($Request.Contains('final') -and $Request['final'] -is [bool] -and $Request['final']) {
            $arguments += '--final'
        }
        if ($Request.Contains('page') -and $null -ne $Request['page']) {
            $page = 0
            if ([string]$Request['page'] -match '^[0-9]{1,3}$') {
                $page = [int]$Request['page']
            }
            if ($page -lt 1) {
                throw 'The request''s page must be a whole number from 1 to 999.'
            }
            $arguments += @('--page', [string]$page)
        }
    }
    else {
        $command = 'ack'
        $timeout = 120
        $given = if ($Request.Contains('documentIds')) { $Request['documentIds'] } else { $null }
        # One ID may arrive as a string: a list of one, unrolled on its way into the request.
        $list = @()
        if ($given -is [string] -or $given -is [System.Collections.IList]) {
            $list = @($given)
        }
        if ($list.Count -lt 1 -or $list.Count -gt 64) {
            throw 'The request''s documentIds must list 1 to 64 sidecar IDs.'
        }
        $ids = New-Object -TypeName 'System.Collections.Generic.List[string]'
        foreach ($item in $list) {
            if (-not (Test-DemoControlRcaSidecarId -Value $item)) {
                throw 'The request''s documentIds must all be sidecars'' IDs (rca/transport.schema.json, sidecarId).'
            }
            if (-not $ids.Contains([string]$item)) {
                $ids.Add([string]$item)
            }
        }
        $documents = $ids.Count
        $arguments = @('rca', 'ack', '--document', ($ids -join ','))
    }
    if ($Request.Contains('timeoutSeconds') -and $null -ne $Request['timeoutSeconds'] -and [int]$Request['timeoutSeconds'] -ge 30) {
        $timeout = [System.Math]::Min(900, [int]$Request['timeoutSeconds'])
    }
    return [pscustomobject]@{ Arguments = $arguments; Command = $command; Documents = $documents; TimeoutSeconds = $timeout }
}

function Get-DemoControlRcaSidecarLine {
    <#
    .SYNOPSIS
    The one line the runner printed for a Query Store sidecar action: rca sidecar-export's 'DBHUBDEMO-RCAS-INDEX <json>'
    (rca/transport.schema.json, sidecarIndex), the last one; or rca ack's result line, whose form the contract leaves to
    the runner, so its last line, unless it looks like this script's own result line. At most 3,400 printable ASCII
    characters. '' when the output has no such line.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowEmptyString()]
        [AllowNull()]
        [string] $Text,

        [Parameter(Mandatory = $true)]
        [ValidateSet('sidecar-export', 'ack')]
        [string] $Command
    )

    $found = ''
    $last = ''
    foreach ($raw in ([string]$Text -split '\r?\n')) {
        $line = $raw.Trim()
        if (-not $line) {
            continue
        }
        $last = $line
        if ($line.Length -le 3400 -and $line -notmatch '[^\x20-\x7E]' -and $line.StartsWith('DBHUBDEMO-RCAS-INDEX {', [System.StringComparison]::Ordinal) -and $line.EndsWith('}', [System.StringComparison]::Ordinal)) {
            $found = $line
        }
    }
    if ($Command -eq 'ack') {
        if ($last.Length -le 3400 -and $last -notmatch '[^\x20-\x7E]' -and -not $last.StartsWith($script:ControlMarker, [System.StringComparison]::Ordinal)) {
            return $last
        }
        return ''
    }
    return $found
}

function Invoke-DemoControlRcaSidecar {
    <#
    .SYNOPSIS
    The Query Store sidecar's two actions (rca/README.md, The sidecar, and Acknowledgement; 2026-11-23), which the
    operator's scripts run through managed Run Commands as they run the Rca action: RcaSidecarExport runs 'rca
    sidecar-export', and RcaAck 'rca ack'. On sqlvm01 with its runner; on archost01 in T2's guest over PowerShell Direct,
    as the Rca action does, without making the guest ready or restarting it.

    .DESCRIPTION
    It prints the result line (DBHUBDEMO-WORKLOAD, with an ADR 0012 status), then the runner's own line, last, so the
    4 KB of output that the instance view keeps always holds it whole: the index line of up to 3,400 characters, which
    the Runner action's 1,800-character stdout tail would cut
    (https://learn.microsoft.com/azure/virtual-machines/windows/run-command-managed). The runner's exit code goes into the
    evidence as it gave it: 0, or 2 from rca sidecar-export when nothing is offerable (Not selected, or a Warning with the
    index's message when its status is one: sidecars that expired unread). A runner from before the sidecar refuses the
    command before it runs anything (System.CommandLine's parse error): Not supported,
    with oldRunner, which the scripts report as OldRunner, a Warning naming ./scripts/deploy.ps1, while the evidence
    document's export goes on. A request outside the contract is a Fail, and nothing runs.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('RcaSidecarExport', 'RcaAck')]
        [string] $ActionName,

        [Parameter(Mandatory = $true)]
        [string] $StateRoot,

        [Parameter(Mandatory = $true)]
        [System.Collections.IDictionary] $Request,

        [Parameter(Mandatory = $true)]
        [System.Collections.IDictionary] $Settings
    )

    $role = [string]$Settings['role']
    try {
        $sidecar = Get-DemoControlRcaSidecarArgument -ActionName $ActionName -Request $Request
    }
    catch {
        Write-DemoControlResult -ActionName $ActionName -Status 'Fail' -Message $_.Exception.Message -Evidence ([ordered]@{ host = $role })
        return
    }
    $label = 'runner rca {0}' -f $sidecar.Command
    $evidence = [ordered]@{ host = $role; command = $sidecar.Command }
    if ($sidecar.Command -eq 'ack') {
        $evidence['documents'] = $sidecar.Documents
    }
    if ($role -eq 'SqlVm') {
        $install = Read-DemoVmJsonFile -Path (Get-DemoVmWorkloadPath -Root $StateRoot).InstallRecord
        if ($null -eq $install) {
            Write-DemoControlResult -ActionName $ActionName -Status 'Not selected' -Message 'The workload runner is not installed on T1 yet, so it holds no sidecar.' -Evidence $evidence
            return
        }
        $run = Invoke-DemoVmRunnerProcess -DotNetExe ([string]$install['dotnetExe']) -RunnerDll ([string]$install['runnerDll']) -ArgumentList $sidecar.Arguments -TimeoutSeconds $sidecar.TimeoutSeconds
    }
    elseif ($role -eq 'ArcHost') {
        $guest = Import-PowerShellDataFile -Path ([System.IO.Path]::Combine($script:ControlBundleRoot, 'vm', 'dsc', 'guest.psd1'))
        $guestName = [string]$guest.Name
        if ($Settings.Contains('guest') -and $null -ne $Settings['guest'] -and $Settings['guest']['name']) {
            $guestName = [string]$Settings['guest']['name']
        }
        $evidence['guest'] = $guestName
        $lockSeconds = 30
        if ($Request.Contains('lockSeconds') -and $null -ne $Request['lockSeconds']) {
            $lockSeconds = [int][System.Math]::Max(0, [System.Math]::Min(600, [int]$Request['lockSeconds']))
        }
        try {
            $run = (Invoke-DemoControlT2Attempt -StateRoot $StateRoot -GuestName $guestName -Guest $guest -Arguments $sidecar.Arguments -TimeoutSeconds $sidecar.TimeoutSeconds -Activity $false -LockSeconds $lockSeconds).Run
        }
        catch {
            $text = [string]$_.Exception.Message
            $status = 'Fail'
            if ($text -match 'isn''t set up yet|not installed in the guest yet') {
                $status = 'Not selected'
            }
            Write-DemoControlResult -ActionName $ActionName -Status $status -Message ('{0} in {1}: {2}' -f $label, $guestName, (Get-DemoControlTail -Text $text -Length 400)) -Evidence $evidence
            return
        }
    }
    else {
        Write-DemoControlResult -ActionName $ActionName -Status 'Fail' -Message ('The Query Store sidecar runs on sqlvm01 (T1, T3, T4, and its read replica) and on archost01 (T2''s guest), not with role {0}.' -f $role) -Evidence $evidence
        return
    }

    $evidence['exitCode'] = [int]$run.ExitCode
    $line = Get-DemoControlRcaSidecarLine -Text $run.StdOut -Command $sidecar.Command
    $errorText = Get-DemoControlTail -Text $run.StdErr -Length 300
    if ($run.ExitCode -ne 0 -and ([string]$run.StdErr + [string]$run.StdOut) -match 'Unrecognized command or argument|Required command was not provided') {
        $evidence['oldRunner'] = $true
        $what = if ($sidecar.Command -eq 'ack') { 'nothing was acknowledged' } else { 'nothing was fetched' }
        Write-DemoControlResult -ActionName $ActionName -Status 'Not supported' -Message ('{0}: this VM''s runner predates the Query Store sidecar, so {1}; ./scripts/deploy.ps1 updates it.' -f $label, $what) -Evidence $evidence
        return
    }
    if ($sidecar.Command -eq 'sidecar-export' -and $run.ExitCode -eq 2) {
        # Nothing is offerable, new or pending, but the index's own status stands (rca/README.md, The runner's commands):
        # a Warning that counts sidecars expired unread is reported with exit code 2 too, so it's this result's.
        $status = 'Not selected'
        $message = '{0}: there is no sidecar to fetch.' -f $label
        if ($line) {
            try {
                $index = $line.Substring('DBHUBDEMO-RCAS-INDEX '.Length) | ConvertFrom-Json
                if ($null -ne $index.PSObject.Properties['status'] -and [string]$index.status -ceq 'Warning') {
                    $status = 'Warning'
                    if ($null -ne $index.PSObject.Properties['message']) {
                        $message = '{0} {1}' -f $message, [string]$index.message
                    }
                }
            }
            catch {
                $status = 'Not selected'
            }
        }
        Write-DemoControlResult -ActionName $ActionName -Status $status -Message $message -Evidence $evidence
        if ($line) {
            Write-DemoControlLine -Line $line
        }
        return
    }
    if ($run.ExitCode -ne 0 -or ($sidecar.Command -eq 'sidecar-export' -and -not $line)) {
        $why = if ($run.ExitCode -ne 0) { 'exit code {0}' -f $run.ExitCode } else { 'no line the contract allows' }
        Write-DemoControlResult -ActionName $ActionName -Status 'Fail' -Message ('{0}: {1}. {2}' -f $label, $why, $errorText).Trim() -Evidence $evidence
        return
    }
    $message = '{0}: its line follows.' -f $label
    if ($sidecar.Command -eq 'ack') {
        $message = '{0}: {1} sidecar(s) acknowledged.' -f $label, $sidecar.Documents
        if ($line) {
            $message = '{0}: {1} sidecar(s) acknowledged; its line follows.' -f $label, $sidecar.Documents
        }
    }
    Write-DemoControlResult -ActionName $ActionName -Status 'Pass' -Message $message -Evidence $evidence
    if ($line) {
        Write-DemoControlLine -Line $line
    }
}

function Invoke-DemoWorkloadControl {
    [CmdletBinding()]
    param(
        [AllowEmptyString()]
        [string] $ActionName,

        [AllowEmptyString()]
        [string] $Request,

        [Parameter(Mandatory = $true)]
        [string] $StateRoot
    )

    $settings = Read-DemoVmJsonFile -Path (Join-Path -Path $StateRoot -ChildPath 'settings.json')
    if ($null -eq $settings) {
        Write-DemoControlResult -ActionName $ActionName -Status 'Fail' -Message 'settings.json is missing; the bootstrap loader has not run on this VM.'
        return
    }
    $role = [string]$settings['role']
    Initialize-DemoVmContext -Root $StateRoot -Role $role -BundleRoot $script:ControlBundleRoot | Out-Null
    $body = Get-DemoControlRequest -Value $Request
    switch ($ActionName) {
        'EnableT3' {
            if ($role -ne 'SqlVm') {
                Write-DemoControlResult -ActionName $ActionName -Status 'Fail' -Message 'EnableT3 runs on T1 (sqlvm01).'
                return
            }
            Invoke-DemoControlEnableT3 -StateRoot $StateRoot -Request $body
        }
        'EnableT4' {
            if ($role -ne 'SqlVm') {
                Write-DemoControlResult -ActionName $ActionName -Status 'Fail' -Message 'EnableT4 runs on T1 (sqlvm01).'
                return
            }
            Invoke-DemoControlEnableT4 -StateRoot $StateRoot -Request $body
        }
        'Runner' {
            Invoke-DemoControlRunner -StateRoot $StateRoot -Request $body -Settings $settings
        }
        'StopGuest' {
            if ($role -ne 'ArcHost') {
                Write-DemoControlResult -ActionName $ActionName -Status 'Fail' -Message 'StopGuest runs on the T2 host (archost01).'
                return
            }
            Invoke-DemoControlStopGuest -Request $body -Settings $settings -StateRoot $StateRoot
        }
        'Rca' {
            Invoke-DemoControlRca -StateRoot $StateRoot -Request $body -Settings $settings
        }
        'RcaSidecarExport' {
            Invoke-DemoControlRcaSidecar -ActionName 'RcaSidecarExport' -StateRoot $StateRoot -Request $body -Settings $settings
        }
        'RcaAck' {
            Invoke-DemoControlRcaSidecar -ActionName 'RcaAck' -StateRoot $StateRoot -Request $body -Settings $settings
        }
        default {
            Write-DemoControlResult -ActionName ([string]$ActionName) -Status 'Fail' -Message 'Unknown action; use EnableT3, EnableT4, Runner, StopGuest, Rca, RcaSidecarExport, or RcaAck.'
        }
    }
}

# Dot-sourcing (tests) only defines the functions.
if ($MyInvocation.InvocationName -ne '.') {
    try {
        Invoke-DemoWorkloadControl -ActionName $Action -Request $RequestBase64 -StateRoot $Root
    }
    catch {
        Write-DemoControlResult -ActionName ([string]$Action) -Status 'Fail' -Message ('The control action failed: {0}' -f $_.Exception.Message)
    }
    exit 0
}
