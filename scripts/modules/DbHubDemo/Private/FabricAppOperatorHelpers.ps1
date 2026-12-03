# The Insights app's Manage operators as the app was last deployed with them (2026-12-03, found live: Microsoft Graph
# refused the Azure CLI's token for /me with a Continuous Access Evaluation claims challenge, so configure-fabric-app.ps1
# deployed the app with no operators, and Manage went read-only for everyone). A run that can't read the operators keeps
# the ones the app has (Resolve-DemoFabricAppOperator), and never widens access: it keeps exactly the list the app was
# last deployed with, which two records confirm:
# - this deploy stage's own record, <stage>-operators.json beside it (out/fabric-app-operators.json by default, Git-ignored),
#   keyed by the app item's ID, written after each 'rayfin up' that went out with Manage's settings;
# - the demo resource group's DbHubAppOperators tag (Get-DemoDeploymentState's AppOperators), the same list's SHA-256,
#   which every deploy from any machine writes, so a list that another machine replaced since isn't kept.
# Update-DemoFabricAppOperatorRecord writes both after each deploy, and forgets them when a deploy leaves the app's list
# uncertain. Internal.

function Test-DemoCaeOutdatedPolicy {
    <#
    .SYNOPSIS
    Whether a Microsoft Graph refusal is the Continuous Access Evaluation claims challenge "InteractionRequired" with the
    code TokenCreatedWithOutdatedPolicies: the token was issued before the tenant's current sign-in policies. Found
    live 2026-12-03: Microsoft Graph refused both of the Azure CLI's cached Microsoft Graph tokens, which stay refused
    until they expire, and accepted a token for its application ID scope, which the CLI hadn't cached
    (Invoke-DemoRestRequest now tries that one too); a new az login clears the cached ones at once. Pure. Internal.
    - https://learn.microsoft.com/entra/identity-platform/claims-challenge
    - https://learn.microsoft.com/entra/identity/conditional-access/concept-continuous-access-evaluation
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [AllowEmptyString()]
        [AllowNull()]
        [string] $Text
    )

    $value = [string]$Text
    return [bool]($value -match '(?i)\bInteractionRequired\b' -and $value -match '(?i)\bTokenCreatedWithOutdatedPolicies\b')
}

function ConvertTo-DemoFabricAppOperatorList {
    <#
    .SYNOPSIS
    The operators as Manage's settings hold them (Set-DemoFabricAppManageSetting's rules): each with a lowercase object
    ID (a GUID; others are left out, as are repeats) and its names, trimmed, lowercased, at most 256 characters, once
    each. Returns ordered dictionaries with objectId and names. Pure. Internal.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [AllowEmptyCollection()]
        [AllowNull()]
        [object[]] $Operator = @()
    )

    $guid = '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    $list = [System.Collections.Generic.List[object]]::new()
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($item in @($Operator)) {
        if ($null -eq $item) {
            continue
        }
        $id = ([string](Get-DemoMemberValue -InputObject $item -Name 'objectId')).Trim().ToLowerInvariant()
        if ($id -notmatch $guid -or -not $seen.Add($id)) {
            continue
        }
        # Assigned first: Get-DemoMemberValue returns the array as one object, which @(...) would nest.
        $rawNames = Get-DemoMemberValue -InputObject $item -Name 'names'
        $names = [System.Collections.Generic.List[string]]::new()
        foreach ($name in @($rawNames)) {
            $text = ([string]$name).Trim().ToLowerInvariant()
            if ($text -and $text.Length -le 256 -and -not $names.Contains($text)) {
                $names.Add($text)
            }
        }
        $list.Add([ordered]@{ objectId = $id; names = $names.ToArray() })
    }
    # Emitted one by one: callers collect them with @(...).
    return $list.ToArray()
}

function Get-DemoFabricAppOperatorFingerprint {
    <#
    .SYNOPSIS
    The SHA-256, as lowercase hex, of an app item's operators (ConvertTo-DemoFabricAppOperatorList), whatever their order
    and their names' order: what the stage's record and the demo resource group's DbHubAppOperators tag hold, so a kept
    list is exactly the one the app was last deployed with. Ordinal sorting, so every machine computes the same value.
    Pure. Internal.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $ItemId,

        [AllowEmptyCollection()]
        [AllowNull()]
        [object[]] $Operator = @()
    )

    $entries = [System.Collections.Generic.List[string]]::new()
    foreach ($item in @(ConvertTo-DemoFabricAppOperatorList -Operator $Operator)) {
        $names = [string[]]@($item['names'])
        [System.Array]::Sort($names, [System.StringComparer]::Ordinal)
        $entries.Add(('{0}:{1}' -f $item['objectId'], ($names -join ',')))
    }
    $sorted = $entries.ToArray()
    [System.Array]::Sort($sorted, [System.StringComparer]::Ordinal)
    $text = (@($ItemId.Trim().ToLowerInvariant()) + $sorted) -join "`n"
    return ([System.Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData([System.Text.Encoding]::UTF8.GetBytes($text)))).ToLowerInvariant()
}

function Get-DemoFabricAppOperatorRecordPath {
    # Where a deploy stage's record of its app's operators is: beside the stage, <stage>-operators.json
    # (out/fabric-app-operators.json for the default stage), so the stage's mirror of fabric/app never removes it. Pure.
    # Internal.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string] $StagePath
    )

    $stage = [System.IO.Path]::GetFullPath($StagePath).TrimEnd([char[]]@('\', '/'))
    return ('{0}-operators.json' -f $stage)
}

function Read-DemoFabricAppOperatorRecord {
    <#
    .SYNOPSIS
    The stage's record of the operators its app item was last deployed with (Get-DemoFabricAppOperatorRecordPath):
    ItemId, WorkspaceId, Operators (ConvertTo-DemoFabricAppOperatorList), Fingerprint, ResolvedUtc (when Microsoft
    Graph listed them), DeployedUtc, and Intact (its fingerprint is its operators'), or $null when it has none for the
    item. Never throws. Internal.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string] $StagePath,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $ItemId
    )

    $key = $ItemId.Trim().ToLowerInvariant()
    if ($key -notmatch '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$') {
        return $null
    }
    $path = Get-DemoFabricAppOperatorRecordPath -StagePath $StagePath
    try {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            return $null
        }
        $data = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -AsHashtable -Depth 16
        $apps = if ($data -is [System.Collections.IDictionary]) { $data['apps'] } else { $null }
        if (-not ($apps -is [System.Collections.IDictionary]) -or -not $apps.Contains($key) -or -not ($apps[$key] -is [System.Collections.IDictionary])) {
            return $null
        }
        $entry = $apps[$key]
        # Assigned first: an array value read from the entry stays one array.
        $rawOperators = $entry['operators']
        $operators = @(ConvertTo-DemoFabricAppOperatorList -Operator @($rawOperators))
        $fingerprint = ([string]$entry['fingerprint']).Trim().ToLowerInvariant()
        # ConvertFrom-Json reads an ISO 8601 time as a DateTime: back to the text it was written as.
        $utc = { param([object] $Value) if ($Value -is [datetime]) { $Value.ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [System.Globalization.CultureInfo]::InvariantCulture) } else { [string]$Value } }
        return [pscustomobject]@{
            ItemId      = $key
            WorkspaceId = ([string]$entry['workspaceId']).ToLowerInvariant()
            Operators   = $operators
            Fingerprint = $fingerprint
            ResolvedUtc = & $utc $entry['resolvedUtc']
            DeployedUtc = & $utc $entry['deployedUtc']
            Intact      = ($fingerprint -match '^[0-9a-f]{64}$' -and $fingerprint -eq (Get-DemoFabricAppOperatorFingerprint -ItemId $key -Operator $operators))
        }
    }
    catch {
        Write-DemoLog -Level Debug -Message ('The record of the Insights app''s operators couldn''t be read: {0}' -f (Protect-DemoText -Text $_.Exception.Message))
        return $null
    }
}

function Write-DemoFabricAppOperatorRecord {
    <#
    .SYNOPSIS
    Writes, or with -Remove deletes, the stage's record of the operators its app item was deployed with
    (Read-DemoFabricAppOperatorRecord reads it), in the Git-ignored file beside the stage, keeping other items' records.
    Object IDs and names only, as the stage's Manage settings and the run's results hold them, never a token. Returns the
    fingerprint it wrote, or '' (removed, or not written). Never throws. Internal.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string] $StagePath,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $ItemId,

        [AllowEmptyString()]
        [string] $WorkspaceId = '',

        [AllowEmptyCollection()]
        [AllowNull()]
        [object[]] $Operator = @(),

        [AllowEmptyString()]
        [string] $ResolvedUtc = '',

        [switch] $Remove
    )

    $key = $ItemId.Trim().ToLowerInvariant()
    if ($key -notmatch '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$') {
        return ''
    }
    $path = Get-DemoFabricAppOperatorRecordPath -StagePath $StagePath
    try {
        $apps = [ordered]@{}
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            try {
                $data = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -AsHashtable -Depth 16
                if ($data -is [System.Collections.IDictionary] -and $data['apps'] -is [System.Collections.IDictionary]) {
                    foreach ($name in @($data['apps'].Keys)) {
                        $apps[[string]$name] = $data['apps'][$name]
                    }
                }
            }
            catch {
                # An unreadable record is replaced: it can't confirm anything.
                $apps = [ordered]@{}
            }
        }
        if ($Remove) {
            if (-not $apps.Contains($key)) {
                return ''
            }
            $apps.Remove($key)
            $fingerprint = ''
        }
        else {
            $operators = @(ConvertTo-DemoFabricAppOperatorList -Operator $Operator)
            $fingerprint = Get-DemoFabricAppOperatorFingerprint -ItemId $key -Operator $operators
            $apps[$key] = [ordered]@{
                workspaceId = $(if ($WorkspaceId -match '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') { $WorkspaceId.ToLowerInvariant() } else { '' })
                operators   = $operators
                fingerprint = $fingerprint
                resolvedUtc = $ResolvedUtc
                deployedUtc = [System.DateTime]::UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [System.Globalization.CultureInfo]::InvariantCulture)
            }
        }
        $note = [ordered]@{
            note = 'Written by scripts/configure-fabric-app.ps1: the operators each Insights app item was last deployed with, so a run that can''t read them from Microsoft Graph keeps them. Object IDs and names only, never a token.'
            apps = $apps
        }
        $null = New-Item -ItemType Directory -Path (Split-Path -Path $path -Parent) -Force
        [System.IO.File]::WriteAllText($path, ((ConvertTo-Json -InputObject $note -Depth 16) + "`n"), [System.Text.UTF8Encoding]::new($false))
        return $fingerprint
    }
    catch {
        Write-DemoLog -Level Debug -Message ('The record of the Insights app''s operators couldn''t be written: {0}' -f (Protect-DemoText -Text $_.Exception.Message))
        return ''
    }
}

function Get-DemoFabricAppKeptOperator {
    <#
    .SYNOPSIS
    The operators the deployed Insights app has, when they can be known without Microsoft Graph: Known, Operators,
    ResolvedUtc (when Graph listed them), ItemId, and Reason (why they aren't known, or ''). Internal; Resolve-DemoFabricAppOperator
    keeps them when it can't read the operators (2026-12-03).

    .DESCRIPTION
    Known only when this deploy stage has a deployment record for the app (rayfin/.deployments.json: the app item's ID),
    its own record of the operators that item was last deployed with is intact (Read-DemoFabricAppOperatorRecord), and
    the demo resource group's DbHubAppOperators tag, which every deploy writes, from any machine, is the same list's
    fingerprint: then that list is exactly the one the app has, so keeping it never widens access. Otherwise Reason says
    which record is missing or differs. Reads the group's tags through Get-DemoDeploymentState (Azure Resource Manager).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [Parameter(Mandatory)]
        [string] $StagePath
    )

    $outcome = { param([string] $Reason, [string] $ItemId = '') [pscustomobject]@{ Known = $false; Operators = @(); ResolvedUtc = ''; ItemId = $ItemId; Reason = $Reason } }
    $deployment = Get-DemoFabricAppDeploymentRecord -StagePath $StagePath
    $itemId = if ($null -ne $deployment) { ([string]$deployment.ItemId).ToLowerInvariant() } else { '' }
    if ($itemId -notmatch '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$') {
        return (& $outcome 'this copy''s deploy stage has no record of the app''s deployment, as before its first deploy')
    }
    $record = Read-DemoFabricAppOperatorRecord -StagePath $StagePath -ItemId $itemId
    if ($null -eq $record -or -not $record.Intact) {
        return (& $outcome 'no deploy from this copy recorded which operators the app has: it was last deployed by scripts from before 2026-12-03 or from another copy, or a deploy that didn''t pass left its list uncertain' $itemId)
    }
    try {
        $state = Get-DemoDeploymentState -Config $Config
    }
    catch {
        return (& $outcome ('the demo resource group''s tags couldn''t be read: {0}' -f (Protect-DemoText -Text $_.Exception.Message)) $itemId)
    }
    if (-not $state.Exists) {
        return (& $outcome ('the demo resource group {0} doesn''t exist' -f (Get-DemoResourceGroupName -Config $Config)) $itemId)
    }
    $shared = ([string](Get-DemoMemberValue -InputObject $state -Name 'AppOperators')).Trim().ToLowerInvariant()
    if (-not $shared) {
        return (& $outcome 'the demo resource group''s DbHubAppOperators tag, which confirms the list, is empty: no deploy since 2026-12-03 recorded it, or a deploy that didn''t pass left the app''s list uncertain' $itemId)
    }
    if ($shared -ne $record.Fingerprint) {
        return (& $outcome 'the demo resource group''s DbHubAppOperators tag names another list: the app was deployed with it since this copy recorded its own' $itemId)
    }
    return [pscustomobject]@{ Known = $true; Operators = @($record.Operators); ResolvedUtc = $record.ResolvedUtc; ItemId = $itemId; Reason = '' }
}
