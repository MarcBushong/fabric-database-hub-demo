function Resolve-DemoFabricAppOperator {
    <#
    .SYNOPSIS
    Resolves who may send the Insights app's Manage actions: the deployer and the users in the demo's admin group
    (t3AdminGroupObjectId), for the app's Manage function (FABRIC.APP.OPERATORS, ADR 0029).

    .DESCRIPTION
    The coordinator's decision for the user (2026-11-18): operators are the deployer plus the members of the demo's
    admin group, which deploy.ps1 already uses for T1 to T3. Every deploy resolves them again, so a redeploy refreshes
    the list. Read through Microsoft Graph with the deployer's delegated rights, through Invoke-DemoRestRequest (a token
    verified for the configured tenant):
    - the deployer: GET /me (id, userPrincipalName, mail);
    - the group's users: GET /groups/{id}/members/microsoft.graph.user (id, userPrincipalName, mail), every page. Its
      other members, such as T1's managed identity, aren't people, so they're left out.

    A sign-in problem doesn't take Manage away (2026-12-03, found live: Microsoft Graph refused the Azure CLI's token for
    /me with a Continuous Access Evaluation claims challenge, the app was deployed with no operators, and Manage went
    read-only for everyone). When the operators can't be read, with -StagePath, the app keeps the ones it has: exactly
    the list it was last deployed with, when Get-DemoFabricAppKeptOperator confirms it (this deploy stage's record and
    the demo resource group's DbHubAppOperators tag, which Update-DemoFabricAppOperatorRecord writes), and never anyone
    else, the deployer included, so access never widens. Only when nothing confirms a list, as before an app's first
    deploy, or when its last deploy had none, it's the deployer alone when the group's members can't be read, or nobody
    when the deployer can't be, as before. The Continuous Access Evaluation claims challenge "InteractionRequired" with
    TokenCreatedWithOutdatedPolicies (Test-DemoCaeOutdatedPolicy) is named once Invoke-DemoRestRequest has tried each
    token the Azure CLI gives without interaction (its two cached spellings, then one for Microsoft Graph's application
    ID scope), with its fix: the Azure CLI's cached Microsoft Graph tokens stay refused until they expire, and a new
    az login clears them at once.

    Returns one FABRIC.APP.OPERATORS result whose evidence has the operators (objectId, names: their UPNs and mail
    addresses, lowercased, and source: deployer, adminGroup, or kept), kept (whether they're the list the app had),
    resolvedUtc (when Microsoft Graph listed them), keptReason (why no list was kept, when none was), and claimsChallenge
    (TokenCreatedWithOutdatedPolicies when it recognized that challenge), never a token:
    - Pass: the deployer and the group's users.
    - Warning: the group's members couldn't be read, so the list the app has, or the deployer only; or the deployer
      couldn't be read, and the app keeps the list it has.
    - Fail: the deployer couldn't be read, and no list was kept; Manage then stays read-only for everyone in the app.

    Sources (checked 2026-11-18; claims challenges 2026-12-03):
    - Get the signed-in user: https://learn.microsoft.com/graph/api/user-get
    - List group members, cast to users: https://learn.microsoft.com/graph/api/group-list-members
    - Claims challenges: https://learn.microsoft.com/entra/identity-platform/claims-challenge

    .PARAMETER Config
    The demo's configuration: subscriptionId (the guard) and t3AdminGroupObjectId.

    .PARAMETER StagePath
    The app's deploy stage (configure-fabric-app.ps1's), whose records say which operators the app has, for a run that
    can't read them. Without it, no list is kept.

    .EXAMPLE
    Resolve-DemoFabricAppOperator -Config $config -StagePath ./out/fabric-app
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Config,

        [AllowEmptyString()]
        [string] $StagePath = ''
    )

    $graph = 'https://graph.microsoft.com/v1.0'
    $docUrl = 'https://learn.microsoft.com/graph/api/group-list-members'
    $subscriptionId = [string]$Config['subscriptionId']
    $groupId = [string]$Config['t3AdminGroupObjectId']
    $keptStage = $StagePath
    $guid = '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    $now = [System.DateTime]::UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [System.Globalization.CultureInfo]::InvariantCulture)
    $operators = [System.Collections.Generic.List[object]]::new()
    $read = {
        param([string] $Uri)
        $answer = Invoke-DemoRestRequest -SubscriptionId $subscriptionId -Method 'GET' -Uri $Uri
        if ($answer.ExitCode -ne 0 -or [string]::IsNullOrWhiteSpace([string]$answer.StdOut)) {
            # The refusal's body, what came of a claims challenge, and its WWW-Authenticate header (claims redacted).
            $outcome = [string](Get-DemoMemberValue -InputObject $answer -Name 'Challenge')
            $said = '{0} {1} {2}' -f [string]$answer.StdErr, $outcome, [string](Get-DemoMemberValue -InputObject $answer -Name 'Authenticate')
            return [pscustomobject]@{ Ok = $false; Body = $null; Error = [string]$answer.StdErr; Cae = (Test-DemoCaeOutdatedPolicy -Text $said); Scope = ($outcome -match 'application ID scope') }
        }
        return [pscustomobject]@{ Ok = $true; Body = ([string]$answer.StdOut | ConvertFrom-Json -Depth 8); Error = ''; Cae = $false; Scope = $false }
    }
    $add = {
        param($User, [string] $Source)
        $id = ([string](Get-DemoMemberValue -InputObject $User -Name 'id')).ToLowerInvariant()
        if ($id -notmatch $guid -or @($operators | Where-Object { $_['objectId'] -eq $id }).Count -gt 0) {
            return
        }
        $names = @(@((Get-DemoMemberValue -InputObject $User -Name 'userPrincipalName'), (Get-DemoMemberValue -InputObject $User -Name 'mail')) | Where-Object { $_ } | ForEach-Object { ([string]$_).ToLowerInvariant() } | Select-Object -Unique)
        $operators.Add([ordered]@{ objectId = $id; names = $names; source = $Source })
    }
    # The challenge, after Invoke-DemoRestRequest tried each token the Azure CLI gave without interaction: both cached
    # spellings, then one for Microsoft Graph's application ID scope (live, 2026-12-03).
    $caeText = {
        param([string] $What, [bool] $ScopeTried)
        'Microsoft Graph refused the Azure CLI''s tokens {0} with a Continuous Access Evaluation claims challenge (InteractionRequired, TokenCreatedWithOutdatedPolicies){1}: its cached Microsoft Graph tokens were issued before your tenant''s current sign-in policies, so they stay refused until they expire, and a new az login clears them at once.' -f $What, $(if ($ScopeTried) { ', a new one for Microsoft Graph''s application ID scope too' } else { '' })
    }
    $caeFix = 'Run az login yourself, as the configured azureAccount (az login --use-device-code in a codespace), then ./scripts/configure-fabric-app.ps1 again: it reads the operators again and deploys them, as ./scripts/deploy.ps1 does. Without a new az login, runs are refused the same way until those cached tokens expire.'
    # The list the app has, when it's confirmed (Get-DemoFabricAppKeptOperator); without -StagePath, none is kept. A list
    # that's confirmed but empty keeps no one: Empty says so.
    $keptOf = {
        if (-not $keptStage) {
            return [pscustomobject]@{ Known = $false; Empty = $false; Operators = @(); ResolvedUtc = ''; Reason = '' }
        }
        $found = Get-DemoFabricAppKeptOperator -Config $Config -StagePath $keptStage
        if ($found.Known -and @($found.Operators).Count -eq 0) {
            return [pscustomobject]@{ Known = $false; Empty = $true; Operators = @(); ResolvedUtc = ''; Reason = 'its last deploy had none' }
        }
        return [pscustomobject]@{ Known = [bool]$found.Known; Empty = $false; Operators = @($found.Operators); ResolvedUtc = [string]$found.ResolvedUtc; Reason = [string]$found.Reason }
    }
    # What a kept list is: its count, and when Microsoft Graph listed it.
    $keptText = {
        param($Kept)
        $count = @($Kept.Operators).Count
        $when = 'at an earlier deploy'
        $parsed = [System.DateTime]::MinValue
        if ([System.DateTime]::TryParse([string]$Kept.ResolvedUtc, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::AdjustToUniversal -bor [System.Globalization.DateTimeStyles]::AssumeUniversal, [ref]$parsed)) {
            $when = 'on {0} at {1} UTC' -f $parsed.ToString('yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture), $parsed.ToString('HH:mm', [System.Globalization.CultureInfo]::InvariantCulture)
        }
        'The app keeps the {0} {1} it has, as Microsoft Graph listed them {2}, so Manage works as before; they weren''t read again.' -f $count, $(if ($count -eq 1) { 'operator' } else { 'operators' }), $when
    }
    $keptList = {
        param($Kept)
        @(foreach ($item in @($Kept.Operators)) { [ordered]@{ objectId = [string]$item['objectId']; names = @($item['names']); source = 'kept' } })
    }

    $me = & $read ('{0}/me?$select=id,userPrincipalName,mail' -f $graph)
    if (-not $me.Ok) {
        $userDoc = 'https://learn.microsoft.com/graph/api/user-get'
        $lead = if ($me.Cae) { & $caeText 'for who you are' $me.Scope } else { 'Microsoft Graph didn''t say who you are ({0}).' -f (Protect-DemoText -Text $me.Error) }
        $fix = if ($me.Cae) { $caeFix } else { 'Sign in with az login as the configured azureAccount, then run ./scripts/deploy.ps1 again.' }
        $evidence = [ordered]@{ operators = @(); kept = $false; resolvedUtc = ''; claimsChallenge = $(if ($me.Cae) { 'TokenCreatedWithOutdatedPolicies' } else { '' }) }
        $kept = & $keptOf
        if ($kept.Known) {
            $evidence['operators'] = @(& $keptList $kept)
            $evidence['kept'] = $true
            $evidence['resolvedUtc'] = $kept.ResolvedUtc
            return New-DemoResult -CheckId 'FABRIC.APP.OPERATORS' -Area 'fabric' -Target 'fabric' -Status 'Warning' -Message ('{0} {1}' -f $lead, (& $keptText $kept)) -Evidence $evidence -Remediation $fix -DocUrl $userDoc
        }
        $evidence['keptReason'] = $kept.Reason
        $message = if ($kept.Empty) {
            '{0} Its last deploy had no operators either, so it''s deployed with none, and Manage stays read-only for everyone.' -f $lead
        }
        elseif ($kept.Reason) {
            '{0} Nothing confirms which operators the app has ({1}), so it''s deployed with none, and Manage is read-only for everyone.' -f $lead, $kept.Reason
        }
        elseif ($me.Cae) {
            '{0} The app has no operators, so Manage is read-only for everyone.' -f $lead
        }
        else {
            'Microsoft Graph didn''t say who you are ({0}), so the app has no operators, and Manage is read-only for everyone.' -f (Protect-DemoText -Text $me.Error)
        }
        return New-DemoResult -CheckId 'FABRIC.APP.OPERATORS' -Area 'fabric' -Target 'fabric' -Status 'Fail' -Message $message -Evidence $evidence -Remediation $fix -DocUrl $userDoc
    }
    & $add $me.Body 'deployer'
    $deployer = if ($operators.Count -gt 0) { [string]$operators[0]['objectId'] } else { '' }

    $problem = ''
    $groupCae = $false
    $groupScope = $false
    if ($groupId -notmatch $guid) {
        $problem = 't3AdminGroupObjectId isn''t a group''s object ID'
    }
    else {
        $uri = '{0}/groups/{1}/members/microsoft.graph.user?$select=id,userPrincipalName,mail&$top=100' -f $graph, $groupId.ToLowerInvariant()
        for ($page = 0; $uri -and $page -lt 20; $page++) {
            $members = & $read $uri
            if (-not $members.Ok) {
                $problem = Protect-DemoText -Text $members.Error
                $groupCae = $members.Cae
                $groupScope = $members.Scope
                break
            }
            # Assigned first: Get-DemoMemberValue returns the array as one object, which @(...) would nest.
            $users = Get-DemoMemberValue -InputObject $members.Body -Name 'value'
            foreach ($user in @($users)) {
                & $add $user 'adminGroup'
            }
            $uri = [string](Get-DemoMemberValue -InputObject $members.Body -Name '@odata.nextLink')
        }
    }

    $evidence = [ordered]@{ operators = @($operators); adminGroupObjectId = $groupId.ToLowerInvariant(); kept = $false; resolvedUtc = $now }
    if ($problem) {
        $fix = if ($groupCae) { $caeFix } else { 'Reading a group''s members needs the right to read the group, for example as one of its owners (P6). Then run ./scripts/deploy.ps1 again; every deploy refreshes the list.' }
        $evidence['claimsChallenge'] = $(if ($groupCae) { 'TokenCreatedWithOutdatedPolicies' } else { '' })
        $lead = if ($groupCae) { & $caeText 'for the admin group''s members' $groupScope } else { 'The admin group''s members couldn''t be read ({0}).' -f $problem }
        $kept = & $keptOf
        if ($kept.Known) {
            # Exactly the list the app has: the deployer read now isn't added, so access never widens.
            $evidence['operators'] = @(& $keptList $kept)
            $evidence['kept'] = $true
            $evidence['resolvedUtc'] = $kept.ResolvedUtc
            $you = if (@($kept.Operators | Where-Object { [string]$_['objectId'] -eq $deployer }).Count -eq 0) { ' You aren''t one of them, so Manage stays read-only for you until the group''s members can be read.' } else { '' }
            return New-DemoResult -CheckId 'FABRIC.APP.OPERATORS' -Area 'fabric' -Target 'fabric' -Status 'Warning' -Message ('{0} {1}{2}' -f $lead, (& $keptText $kept), $you) -Evidence $evidence -Remediation $fix -DocUrl $docUrl
        }
        $evidence['keptReason'] = $kept.Reason
        $message = if ($kept.Empty) {
            '{0} Its last deploy had no operators, so its Manage actions are yours only.' -f $lead
        }
        elseif ($kept.Reason) {
            '{0} Nothing confirms which operators the app has ({1}), so its Manage actions are yours only.' -f $lead, $kept.Reason
        }
        elseif ($groupCae) {
            '{0} The app''s Manage actions are yours only.' -f $lead
        }
        else {
            'The admin group''s members couldn''t be read ({0}), so the app''s Manage actions are yours only.' -f $problem
        }
        return New-DemoResult -CheckId 'FABRIC.APP.OPERATORS' -Area 'fabric' -Target 'fabric' -Status 'Warning' -Message $message -Evidence $evidence -Remediation $fix -DocUrl $docUrl
    }
    $others = $operators.Count - 1
    return New-DemoResult -CheckId 'FABRIC.APP.OPERATORS' -Area 'fabric' -Target 'fabric' -Status 'Pass' -Message ('The app''s Manage actions are for you and {0} other {1} of the demo''s admin group; every deploy refreshes the list.' -f $others, $(if ($others -eq 1) { 'member' } else { 'members' })) -Evidence $evidence -DocUrl $docUrl
}
