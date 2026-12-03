function Set-DemoValidatedAzContext {
    <#
    .SYNOPSIS
    Records the Azure CLI context that the subscription guard validated, for this process only. Internal.

    .DESCRIPTION
    Assert-DemoAzContext calls it once every check has passed. From then on, Invoke-DemoAz allows writes and
    token requests for that subscription, and Get-DemoAccessToken checks every token against the tenant and
    object ID recorded here.

    It's also the documented unit-test hook: a test that exercises a write or a token request against a
    mocked Invoke-DemoAzCli calls it inside the module, for example
    InModuleScope DbHubDemo { Set-DemoValidatedAzContext -SubscriptionId $sub -TenantId $tenant }
    and Clear-DemoValidatedAzContext afterwards. A Pester test checks that no script and no other module
    function calls it, so a real run always goes through the guard.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')]
        [string] $SubscriptionId,

        [Parameter(Mandatory)]
        [ValidatePattern('^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')]
        [string] $TenantId,

        [AllowEmptyString()]
        [string] $Account = '',

        [AllowEmptyString()]
        [string] $ExpectedAccount = '',

        [ValidateSet('User', 'ServicePrincipal', 'ManagedIdentity', 'CloudShell')]
        [string] $AccountKind = 'User',

        [ValidatePattern('^$|^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')]
        [string] $ObjectId = '',

        [ValidateSet('User', 'ServicePrincipal')]
        [string] $PrincipalType = 'User',

        [AllowEmptyString()]
        [string] $ClientId = '',

        [ValidateSet('Pass', 'Warning')]
        [string] $Status = 'Pass',

        [AllowEmptyString()]
        [string] $Message = '',

        [System.Collections.IDictionary] $Evidence = @{},

        [AllowEmptyString()]
        [string] $Remediation = ''
    )

    if (-not $PSCmdlet.ShouldProcess($SubscriptionId, 'Record the validated Azure CLI context for this process')) {
        return
    }
    $script:DemoAzContext = [pscustomobject]@{
        SubscriptionId  = $SubscriptionId.ToLowerInvariant()
        TenantId        = $TenantId.ToLowerInvariant()
        Account         = $Account
        ExpectedAccount = $ExpectedAccount
        AccountKind     = $AccountKind
        ObjectId        = $ObjectId.ToLowerInvariant()
        PrincipalType   = $PrincipalType
        ClientId        = $ClientId
        Status          = $Status
        Message         = $Message
        Evidence        = $Evidence
        Remediation     = $Remediation
        ValidatedAtUtc  = [System.DateTime]::UtcNow.ToString('o', [System.Globalization.CultureInfo]::InvariantCulture)
    }
    return $script:DemoAzContext
}

function Clear-DemoValidatedAzContext {
    # Forgets the validated Azure CLI context, so writes and token requests are refused again. Internal.
    [CmdletBinding(SupportsShouldProcess)]
    param()

    if ($PSCmdlet.ShouldProcess('the validated Azure CLI context', 'Clear')) {
        $script:DemoAzContext = $null
    }
}

function Get-DemoValidatedAzContext {
    # The validated Azure CLI context for -SubscriptionId, or $null. Internal.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowEmptyString()]
        [string] $SubscriptionId = ''
    )

    $context = $script:DemoAzContext
    if ($null -eq $context) {
        return $null
    }
    if ($SubscriptionId -and $context.SubscriptionId -ne $SubscriptionId.ToLowerInvariant()) {
        return $null
    }
    return $context
}

function Get-DemoAzArgumentValue {
    <#
    .SYNOPSIS
    The value of the first of -Name found in an Azure CLI argument list ('--flag value' or '--flag=value'),
    and whether it was found. Internal; Invoke-DemoAz uses it.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [AllowEmptyString()]
        [string[]] $ArgumentList,

        [Parameter(Mandatory)]
        [string[]] $Name
    )

    for ($index = 0; $index -lt $ArgumentList.Count; $index++) {
        $argument = [string]$ArgumentList[$index]
        foreach ($flag in $Name) {
            if ($argument -ceq $flag) {
                $value = if ($index + 1 -lt $ArgumentList.Count) { [string]$ArgumentList[$index + 1] } else { '' }
                return [pscustomobject]@{ Found = $true; Value = $value }
            }
            if ($flag.StartsWith('--') -and $argument.StartsWith($flag + '=', [System.StringComparison]::Ordinal)) {
                return [pscustomobject]@{ Found = $true; Value = $argument.Substring($flag.Length + 1) }
            }
        }
    }
    return [pscustomobject]@{ Found = $false; Value = '' }
}

function ConvertFrom-DemoJwtPayload {
    <#
    .SYNOPSIS
    Decodes the payload (the claims) of a JSON Web Token locally. Internal.

    .DESCRIPTION
    Base64url-decodes the second segment and parses it as JSON. No signature check: the token came straight
    from the Azure CLI, and the claims are read only to confirm which tenant and identity it was issued for.
    Errors never include the token.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string] $Token
    )

    $segments = $Token.Split('.')
    if ($segments.Count -lt 3) {
        throw 'The access token is not a JSON Web Token.'
    }
    $payload = $segments[1].Replace('-', '+').Replace('_', '/')
    switch ($payload.Length % 4) {
        1 { throw 'The access token payload is not valid base64url.' }
        2 { $payload += '==' }
        3 { $payload += '=' }
    }
    try {
        $json = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($payload))
        return ($json | ConvertFrom-Json -Depth 16)
    }
    catch {
        throw 'The access token payload could not be decoded.'
    }
}

function Get-DemoAccessToken {
    <#
    .SYNOPSIS
    Gets an access token for -Resource from the Azure CLI account of the configured subscription, checks its
    tenant and caller locally, registers it as a secret, and returns it only as a SecureString. Internal.

    .DESCRIPTION
    Runs 'az account get-access-token --resource <resource> --output json' through Invoke-DemoAz, which adds
    '--subscription <id>' and a time limit. The CLI takes the account (user, service principal, or managed
    identity) and the tenant from that subscription's entry, so the token doesn't depend on the default
    subscription. '--tenant' isn't used: the CLI then takes the identity from the default account, which can
    be a different user, and it rejects --tenant together with --subscription (azure-cli 2.91.0, _profile.py
    get_raw_token; live finding, 2026-10-21: a --tenant request for this demo's tenant hung under the Web
    Account Manager while the default account was in another tenant).

    The token is registered with Register-DemoSecret at once, so every log line and result redacts it. Its
    payload is decoded here (ConvertFrom-DemoJwtPayload) and never logged: the tid claim must be the
    expected tenant (the validated context's, or -ExpectedTenantId while the guard runs), and the oid claim
    the validated caller when that's known. A mismatch returns no token.

    -Resource is an https host, plus one audience with a path: the Power BI REST API's
    https://analysis.windows.net/powerbi/api (Phase 19: refresh and Execute Queries in configure-powerbi.ps1).

    Returns Token (SecureString, or $null), Claims (TenantId, ObjectId, ClientId, PrincipalType, Names,
    ExpiresOnUtc: no token material), and Error.

    -Refresh is for a claims challenge (Invoke-DemoRestRequest): the token the Azure CLI cached for -Resource
    was revoked by Continuous Access Evaluation and stays in its cache until it expires, and the CLI can't be
    told to skip it. -Refresh asks for the other spelling of the audience instead ($script:TokenResourceAlternates),
    which the CLI caches separately, so it returns a token issued under the current policies. Every check above
    still applies. Once that token passes, the rest of the process uses that spelling for -Resource. Resources
    without another spelling return no token and an Error.

    -ApplicationScope is for a claims challenge that the other spelling's token didn't clear either: the CLI had
    cached that one too, under the same outdated policies (live, 2026-12-03). It asks for the audience's application
    ID scope instead (--scope <application ID>/.default, $script:TokenResourceScopes), a third key in the CLI's
    cache, so the CLI issues a token from its sign-in under the current policies. Every check above still applies,
    and once that token passes, the rest of the process uses that scope for -Resource. Resources without one (only
    Microsoft Graph has one) return no token and an Error.
    https://learn.microsoft.com/cli/azure/account#az-account-get-access-token
    https://learn.microsoft.com/rest/api/power-bi/datasets/execute-queries-in-group
    https://learn.microsoft.com/entra/identity-platform/app-resilience-continuous-access-evaluation
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')]
        [string] $SubscriptionId,

        [Parameter(Mandatory)]
        [ValidatePattern('^https://[A-Za-z0-9.-]+/?$|^https://analysis\.windows\.net/powerbi/api$')]
        [string] $Resource,

        [ValidatePattern('^$|^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')]
        [string] $ExpectedTenantId = '',

        [ValidatePattern('^$|^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')]
        [string] $ExpectedObjectId = '',

        [ValidateRange(1, 600)]
        [int] $TimeoutSeconds = 120,

        [switch] $Refresh,

        [switch] $ApplicationScope
    )

    $context = Get-DemoValidatedAzContext -SubscriptionId $SubscriptionId
    if (-not $ExpectedTenantId -and $null -ne $context) {
        $ExpectedTenantId = $context.TenantId
    }
    if (-not $ExpectedObjectId -and $null -ne $context) {
        $ExpectedObjectId = $context.ObjectId
    }
    $failure = {
        param([string] $Reason)
        [pscustomobject]@{ Token = $null; Claims = $null; Error = $Reason }
    }
    if (-not $ExpectedTenantId) {
        return (& $failure 'No validated Azure CLI context for this subscription: run Assert-DemoAzContext first.')
    }
    $requested = $Resource
    if ($script:DemoTokenResourceInUse.ContainsKey($Resource)) {
        $requested = [string]$script:DemoTokenResourceInUse[$Resource]
    }
    if ($ApplicationScope) {
        if (-not $script:TokenResourceScopes.ContainsKey($Resource)) {
            return (& $failure ('No token for {0} under another key: the Azure CLI has no application ID scope for this resource here.' -f $Resource))
        }
        $requested = [string]$script:TokenResourceScopes[$Resource]
    }
    elseif ($Refresh) {
        if (-not $script:TokenResourceAlternates.ContainsKey($requested)) {
            return (& $failure ('No fresh token for {0}: the Azure CLI cannot skip a cached token for this resource, and replaces it when it expires.' -f $Resource))
        }
        $requested = [string]$script:TokenResourceAlternates[$requested]
    }

    # A scope (<application ID>/.default) goes to --scope, an audience to --resource.
    $option = if ($requested -like '*/.default') { '--scope' } else { '--resource' }
    $result = Invoke-DemoAz -SubscriptionId $SubscriptionId -ArgumentList @('account', 'get-access-token', $option, $requested, '--output', 'json') -AllowFailure -TimeoutSeconds $TimeoutSeconds
    if ($result.ExitCode -ne 0) {
        $reason = (Protect-DemoText -Text ([string]$result.StdErr)).Trim()
        if ($reason.Length -gt 400) {
            $reason = $reason.Substring(0, 400) + '...'
        }
        return (& $failure ('No token for {0} is available without interaction: {1}' -f $Resource, $reason))
    }

    $plain = ''
    try {
        $plain = [string](([string]$result.StdOut | ConvertFrom-Json -Depth 8).accessToken)
    }
    catch {
        $plain = ''
    }
    $result = $null
    if (-not $plain) {
        return (& $failure ('The Azure CLI returned no token for {0}.' -f $Resource))
    }
    Register-DemoSecret -Value $plain

    try {
        $claims = ConvertFrom-DemoJwtPayload -Token $plain
    }
    catch {
        $plain = $null
        return (& $failure ('The token for {0} could not be read: {1}' -f $Resource, $_.Exception.Message))
    }

    $tenant = ([string](Get-DemoMemberValue -InputObject $claims -Name 'tid')).ToLowerInvariant()
    $objectId = ([string](Get-DemoMemberValue -InputObject $claims -Name 'oid')).ToLowerInvariant()
    $clientId = [string](Get-DemoMemberValue -InputObject $claims -Name 'appid')
    if (-not $clientId) {
        $clientId = [string](Get-DemoMemberValue -InputObject $claims -Name 'azp')
    }
    $identityType = [string](Get-DemoMemberValue -InputObject $claims -Name 'idtyp')
    $principalType = if ($identityType -eq 'app') { 'ServicePrincipal' } elseif ($identityType -eq 'user' -or (Get-DemoMemberValue -InputObject $claims -Name 'scp')) { 'User' } else { 'ServicePrincipal' }
    $names = @(foreach ($claim in 'upn', 'unique_name', 'preferred_username', 'email') {
            $value = [string](Get-DemoMemberValue -InputObject $claims -Name $claim)
            if ($value) {
                $value -replace '^live\.com#', ''
            }
        }) | Select-Object -Unique
    $expires = Get-DemoMemberValue -InputObject $claims -Name 'exp'
    $expiresOn = if ($expires -as [long]) { [System.DateTimeOffset]::FromUnixTimeSeconds([long]$expires).UtcDateTime.ToString('o', [System.Globalization.CultureInfo]::InvariantCulture) } else { '' }
    $claims = $null
    $summary = [pscustomobject]@{
        TenantId      = $tenant
        ObjectId      = $objectId
        ClientId      = $clientId
        PrincipalType = $principalType
        Names         = @($names)
        ExpiresOnUtc  = $expiresOn
    }

    if ($tenant -ne $ExpectedTenantId.ToLowerInvariant()) {
        $plain = $null
        return [pscustomobject]@{ Token = $null; Claims = $summary; Error = ('The token for {0} was issued for tenant {1}, not the configured tenant {2}.' -f $Resource, $(if ($tenant) { $tenant } else { '(none)' }), $ExpectedTenantId) }
    }
    if (-not $objectId) {
        $plain = $null
        return [pscustomobject]@{ Token = $null; Claims = $summary; Error = ('The token for {0} has no object ID (oid claim), so its caller cannot be confirmed.' -f $Resource) }
    }
    if ($ExpectedObjectId -and $objectId -ne $ExpectedObjectId.ToLowerInvariant()) {
        $plain = $null
        return [pscustomobject]@{ Token = $null; Claims = $summary; Error = ('The token for {0} belongs to object ID {1}, not the validated caller {2}.' -f $Resource, $objectId, $ExpectedObjectId) }
    }

    $secure = [System.Security.SecureString]::new()
    foreach ($character in $plain.ToCharArray()) {
        $secure.AppendChar($character)
    }
    $secure.MakeReadOnly()
    $plain = $null
    if ($Refresh -or $ApplicationScope) {
        $script:DemoTokenResourceInUse[$Resource] = $requested
    }
    return [pscustomobject]@{ Token = $secure; Claims = $summary; Error = '' }
}

function Get-DemoSecureStringSha256 {
    # SHA-256 (hex) of a SecureString's value, so two tokens can be compared without keeping or logging either. Internal.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [securestring] $Value
    )

    $bytes = [System.Text.Encoding]::UTF8.GetBytes([System.Net.NetworkCredential]::new('', $Value).Password)
    try {
        return [System.Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($bytes))
    }
    finally {
        [System.Array]::Clear($bytes, 0, $bytes.Length)
    }
}

function Register-DemoIssuedToken {
    # Records where a Fabric or Power BI token came from (Get-DemoFabricToken, Get-DemoPowerBIToken), keyed by the
    # SecureString itself and never its value, so Get-DemoCurrentToken can renew it for a caller that still holds it
    # (2026-11-16 live finding). -Line puts a renewed token in the line of the one it replaces. Internal.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [securestring] $Token,

        [Parameter(Mandatory)]
        [ValidatePattern('^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')]
        [string] $SubscriptionId,

        [Parameter(Mandatory)]
        [string] $Resource,

        [AllowEmptyString()]
        [string] $ExpiresOnUtc = '',

        [object] $Line = $null
    )

    $expires = $null
    $parsed = [datetime]::MinValue
    if ($ExpiresOnUtc -and [datetime]::TryParse($ExpiresOnUtc, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind, [ref]$parsed)) {
        $expires = $parsed.ToUniversalTime()
    }
    if ($null -eq $Line) {
        $Line = [pscustomobject]@{ SubscriptionId = $SubscriptionId; Resource = $Resource; Current = $Token; ExpiresOnUtc = $expires; QuietUntilUtc = [datetime]::MinValue }
    }
    else {
        $Line.Current = $Token
        $Line.ExpiresOnUtc = $expires
        $Line.QuietUntilUtc = [datetime]::MinValue
    }
    $script:DemoIssuedToken.AddOrUpdate($Token, $Line)
}

function Test-DemoTokenRefused {
    # True when Fabric or Power BI refused the token itself, which a renewed token can fix: HTTP 401 (Fabric: errorCode
    # TokenExpired), or HTTP 403 with Power BI's X-PowerBI-Error-Info header TokenExpired or InvalidToken (live, 2026-11-16:
    # Power BI answers a bad token with 403, that header, and no body), or a 403 body whose error code says so. A 403 for a
    # missing permission isn't one. Pure. Internal.
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [AllowNull()]
        [object] $Response
    )

    $status = [int](Get-DemoMemberValue -InputObject $Response -Name 'StatusCode')
    if ($status -eq 401) {
        return $true
    }
    if ($status -ne 403) {
        return $false
    }
    $info = ''
    $headers = Get-DemoMemberValue -InputObject $Response -Name 'Headers'
    if ($headers -is [System.Collections.IDictionary]) {
        foreach ($key in @($headers.Keys)) {
            if ([string]$key -ieq 'X-PowerBI-Error-Info') {
                $info = (@($headers[$key]) | ForEach-Object { [string]$_ }) -join ','
            }
        }
    }
    $content = [string](Get-DemoMemberValue -InputObject $Response -Name 'Content')
    return ($info -match '(?i)\b(TokenExpired|InvalidToken)\b' -or $content -match '(?i)"(errorCode|code)"\s*:\s*"(TokenExpired|InvalidToken)"')
}

function Get-DemoCurrentToken {
    <#
    .SYNOPSIS
    The token to send in -Token's place: the newest one issued in its line, renewed from the Azure CLI first when it
    expires within -RenewSeconds, or when -Rejected (the token just sent) was refused. A token this process didn't issue
    (one a caller brought) comes back as it is. Internal; Invoke-DemoFabricRequest and Invoke-DemoPowerBIRequest use it.

    .DESCRIPTION
    The Azure CLI hands back its cached token until about 5 minutes before it expires, so a token can come with only
    that left, and a step that holds it across a long wait sends it expired: live on 2026-11-16, configure-powerbi.ps1
    imported the history report with the Fabric token it got before an 8-minute Direct Lake refresh and got HTTP 401
    TokenExpired, so a first deployment ended NOT DONE. -RenewSeconds (240) stays under the Azure CLI's own point, so a
    renewal brings a new token, not the cached one again. Each renewal is recorded for every token of its line, so callers
    that still hold an older one send the newest without asking the Azure CLI again; a renewal that brings back the same
    token, or none, isn't asked again for a minute. The Telemetry calls follow the same rule on their own
    (Invoke-DemoHubRestCall: one fresh token after a 401). Nothing here logs or keeps a token's value.
    https://learn.microsoft.com/cli/azure/account#az-account-get-access-token
    #>
    [CmdletBinding()]
    [OutputType([securestring])]
    param(
        [Parameter(Mandatory)]
        [securestring] $Token,

        [securestring] $Rejected,

        [int] $RejectedStatus = 401,

        [ValidateRange(0, 290)]
        [int] $RenewSeconds = 240
    )

    $line = $null
    if (-not $script:DemoIssuedToken.TryGetValue($Token, [ref]$line)) {
        return $Token
    }
    $current = $line.Current
    $now = [System.DateTime]::UtcNow
    if ($null -ne $Rejected) {
        if (-not [object]::ReferenceEquals($Rejected, $current)) {
            # Another request renewed it already.
            return $current
        }
        $why = 'refused the token in use (HTTP {0})' -f $RejectedStatus
    }
    elseif ($null -ne $line.ExpiresOnUtc -and ($line.ExpiresOnUtc - $now).TotalSeconds -le $RenewSeconds) {
        $why = 'the token in use expires at {0:HH:mm:ss} UTC' -f $line.ExpiresOnUtc
    }
    else {
        return $current
    }
    if ($now -lt $line.QuietUntilUtc) {
        return $current
    }
    $service = if ($line.Resource -match 'powerbi') { 'Power BI' } else { 'Fabric' }
    $issued = Get-DemoAccessToken -SubscriptionId $line.SubscriptionId -Resource $line.Resource
    if ($null -eq $issued.Token -or (Get-DemoSecureStringSha256 -Value $issued.Token) -eq (Get-DemoSecureStringSha256 -Value $current)) {
        $line.QuietUntilUtc = $now.AddSeconds(60)
        $issued = $null
        return $current
    }
    Register-DemoIssuedToken -Token $issued.Token -SubscriptionId $line.SubscriptionId -Resource $line.Resource -ExpiresOnUtc ([string]$issued.Claims.ExpiresOnUtc) -Line $line
    $subject = if ($null -ne $Rejected) { '{0} {1}' -f $service, $why } else { '{0}: {1}' -f $service, $why }
    Write-DemoLog -Message ('{0}, so a new one came from the Azure CLI (az account get-access-token); nothing to do.' -f $subject)
    return $issued.Token
}

function Get-DemoClaimsChallenge {
    <#
    .SYNOPSIS
    Whether an HTTP answer is a claims challenge, and its WWW-Authenticate header with the claims value
    redacted. Internal; Invoke-DemoRestRequest uses it.

    .DESCRIPTION
    A claims challenge is a 401 whose WWW-Authenticate header carries error="insufficient_claims" or a claims
    parameter: Continuous Access Evaluation revoked the token, or a policy needs other claims. Microsoft Graph
    can also answer 401 InvalidAuthenticationToken with a Continuous Access Evaluation code in the body
    (TokenCreatedWithOutdatedPolicies or TokenIssuedBeforeRevocationTimestamp; live finding, 2026-10-22). Any
    other 401 (an expired or malformed token) and every other status are not challenges.
    - https://learn.microsoft.com/entra/identity-platform/claims-challenge
    - https://learn.microsoft.com/entra/identity-platform/app-resilience-continuous-access-evaluation
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [int] $StatusCode,

        [AllowEmptyString()]
        [string] $Authenticate = '',

        [AllowEmptyString()]
        [string] $Content = ''
    )

    $isChallenge = $StatusCode -eq 401 -and (
        $Authenticate -match '(?i)\bclaims\s*=|insufficient_claims' -or
        $Content -match '(?i)TokenCreatedWithOutdatedPolicies|TokenIssuedBeforeRevocationTimestamp|insufficient_claims|Continuous access evaluation')
    $redacted = [regex]::Replace($Authenticate, '(?i)\bclaims\s*=\s*("[^"]*"|[^,\s]*)', 'claims="<redacted>"')
    return [pscustomobject]@{ IsChallenge = [bool]$isChallenge; Authenticate = (Protect-DemoText -Text $redacted).Trim() }
}

function Invoke-DemoRestRequest {
    <#
    .SYNOPSIS
    Sends one HTTPS request to Azure Resource Manager or Microsoft Graph with a token that Get-DemoAccessToken
    verified for the configured tenant and caller. Internal; tests mock it.

    .DESCRIPTION
    'az rest' takes its token's account from the subscription in an Azure Resource Manager URL, and from the
    Azure CLI's default account for every other URL; 'az ad' always uses the default account. In a shared
    profile that account can be in another tenant (live finding, 2026-10-21: 'az rest --subscription <id>'
    on Microsoft Graph's /organization answered for the default account's tenant, and a Resource Graph query
    was refused with AccessDenied). Invoke-DemoAz therefore refuses those, and they come here instead: Resource
    Graph and tenant-level Resource Manager reads (built-in and management group policy definitions), and
    Microsoft Graph (the P6 group checks and T1's membership).

    Only https://management.azure.com/ and https://graph.microsoft.com/v1.0/ are allowed. The token travels
    only in the Authorization header (Invoke-WebRequest -Authentication Bearer), is never logged, and comes
    from -Token when the caller already holds a verified one. -ExpectedTenantId and -ExpectedObjectId go to
    Get-DemoAccessToken, for the guard, which calls this before the context is validated.

    A claims challenge (Get-DemoClaimsChallenge: Continuous Access Evaluation revoked the token) is retried
    once: the refused token is dropped, Get-DemoAccessToken -Refresh gets one fresh token, and the same request
    is sent again with it. When the Azure CLI hands back the same token (equal SHA-256 hashes; the values are
    never compared or kept), or gives none, nothing is retried. For Microsoft Graph, when the fresh token is
    refused with a claims challenge too, or the Azure CLI handed back the same token, the request is sent once
    more with a token for Microsoft Graph's application ID scope (Get-DemoAccessToken -ApplicationScope), which
    the Azure CLI keeps under a third key (live, 2026-12-03: it had cached both spellings' tokens under outdated
    policies, and Microsoft Graph accepted a token for that scope); one it already sent isn't sent again. A
    failure after a challenge names the request, the status, and the WWW-Authenticate header with its claims
    value redacted.

    A transient failure (a network error, HTTP 408, 429, 502, 503, or 504) is sent again by Invoke-DemoTransientRetry,
    up to 4 attempts: reads, PUTs, and the POSTs that only read; a request that creates or adds something only when it
    never reached the service, or on HTTP 429 (Phase 28 live finding, 2026-10-30). A network error that lasts is StdErr,
    with its innermost cause.

    Returns the shape of an Azure CLI call: ExitCode (0 for a 2xx answer, 1 otherwise), StdOut (the response
    body), StdErr (the redacted error), and StatusCode, plus Retried (the request was sent again with a fresh
    token), Challenge (what happened after a claims challenge, or ''), Authenticate (the redacted
    WWW-Authenticate header of a challenge, or ''), and NetworkError (no answer came back, after the attempts
    Invoke-DemoTransientRetry made, so a caller that loops can stop instead of paying them again for every item).
    - az rest: https://learn.microsoft.com/cli/azure/reference-index#az-rest
    - Microsoft Graph REST API: https://learn.microsoft.com/graph/use-the-api
    - Claims challenges: https://learn.microsoft.com/entra/identity-platform/claims-challenge
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')]
        [string] $SubscriptionId,

        [Parameter(Mandatory)]
        [ValidateSet('GET', 'POST', 'PATCH', 'PUT', 'DELETE')]
        [string] $Method,

        [Parameter(Mandatory)]
        [string] $Uri,

        [AllowEmptyString()]
        [string] $Body = '',

        [securestring] $Token,

        [ValidatePattern('^$|^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')]
        [string] $ExpectedTenantId = '',

        [ValidatePattern('^$|^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')]
        [string] $ExpectedObjectId = '',

        [ValidateRange(5, 600)]
        [int] $TimeoutSeconds = 120
    )

    $resource = if ($Uri -cmatch '^https://management\.azure\.com/') {
        $script:ArmTokenResource
    }
    elseif ($Uri -cmatch '^https://graph\.microsoft\.com/v1\.0/') {
        $script:GraphTokenResource
    }
    else {
        throw 'Invoke-DemoRestRequest calls only https://management.azure.com/ and https://graph.microsoft.com/v1.0/.'
    }
    if ($Uri -match '(?i)\{subscriptionId\}') {
        throw 'Invoke-DemoRestRequest refuses the {subscriptionId} placeholder: put the configured subscription in the URL.'
    }
    foreach ($match in [regex]::Matches($Uri, '(?i)/subscriptions/([0-9a-f-]{36})')) {
        if ($match.Groups[1].Value -ne $SubscriptionId) {
            throw ("Invoke-DemoRestRequest refuses subscription '{0}'. Only the configured subscription is allowed." -f $match.Groups[1].Value)
        }
    }

    $answer = {
        param([int] $ExitCode, [string] $StdOut, [string] $StdErr, [int] $StatusCode, [bool] $Retried = $false, [string] $Challenge = '', [string] $Authenticate = '', [bool] $NetworkError = $false)
        [pscustomobject]@{ ExitCode = $ExitCode; StdOut = $StdOut; StdErr = $StdErr; StatusCode = $StatusCode; Retried = $Retried; Challenge = $Challenge; Authenticate = $Authenticate; NetworkError = $NetworkError }
    }
    $tokenRequest = @{ SubscriptionId = $SubscriptionId; Resource = $resource }
    if ($ExpectedTenantId) {
        $tokenRequest['ExpectedTenantId'] = $ExpectedTenantId
    }
    if ($ExpectedObjectId) {
        $tokenRequest['ExpectedObjectId'] = $ExpectedObjectId
    }

    $secure = $Token
    if ($null -eq $secure) {
        $issued = Get-DemoAccessToken @tokenRequest
        if ($null -eq $issued.Token) {
            return (& $answer 1 '' $issued.Error 0)
        }
        $secure = $issued.Token
    }

    $request = @{
        Method             = $Method
        Uri                = $Uri
        Authentication     = 'Bearer'
        Token              = $secure
        SkipHttpErrorCheck = $true
        TimeoutSec         = $TimeoutSeconds
        # PowerShell 7.4's TimeoutSec ends at the response's headers; this bounds each read of its body (R862).
        OperationTimeoutSeconds = $TimeoutSeconds
        ErrorAction        = 'Stop'
    }
    if ($Body) {
        $request['Body'] = $Body
        $request['ContentType'] = 'application/json'
    }
    # A transient failure is sent again (Invoke-DemoTransientRetry; Phase 28 live finding, 2026-10-30): any read, a PUT, and
    # the POSTs that only read (Microsoft Graph's getByIds and checkMemberGroups, Resource Graph queries); a request that
    # creates or adds something only when it never reached the service, or on HTTP 429.
    $repeatable = $Method -in 'GET', 'PUT' -or ($Method -eq 'POST' -and $Uri -match '(?i)/directoryObjects/getByIds$|/checkMemberGroups$|/providers/Microsoft\.ResourceGraph/resources\?')
    $send = {
        try {
            $response = Invoke-DemoTransientRetry -Send { param([hashtable] $Call) Invoke-WebRequest @Call } -State $request -Target ([uri]$Uri).Host -NotIdempotent:(-not $repeatable)
        }
        catch {
            return [pscustomobject]@{ Status = 0; Content = ''; Authenticate = ''; Error = (Get-DemoExceptionText -Exception $_.Exception); NetworkError = (Test-DemoNetworkFailure -Exception $_.Exception) }
        }
        $content = if ($response.Content -is [byte[]]) { [System.Text.Encoding]::UTF8.GetString($response.Content) } else { [string]$response.Content }
        $headers = Get-DemoMemberValue -InputObject $response -Name 'Headers'
        $authenticate = Get-DemoMemberValue -InputObject $headers -Name 'WWW-Authenticate'
        [pscustomobject]@{ Status = [int]$response.StatusCode; Content = $content; Authenticate = ((@($authenticate) | Where-Object { $null -ne $_ } | ForEach-Object { [string]$_ }) -join ', '); Error = ''; NetworkError = $false }
    }

    $sent = & $send
    $retried = $false
    $challenge = ''
    $authenticateHeader = ''
    $claims = Get-DemoClaimsChallenge -StatusCode $sent.Status -Authenticate $sent.Authenticate -Content $sent.Content
    if ($claims.IsChallenge) {
        $authenticateHeader = $claims.Authenticate
        $refusedHashes = [System.Collections.Generic.List[string]]::new()
        $refusedHashes.Add((Get-DemoSecureStringSha256 -Value $secure))
        $secure = $null
        $request['Token'] = $null
        # After the other spelling: whether Microsoft Graph's application ID scope is worth one more request.
        $tryScope = $false
        $fresh = Get-DemoAccessToken @tokenRequest -Refresh
        if ($null -eq $fresh.Token) {
            $challenge = 'Claims challenge (Continuous Access Evaluation) on the cached token, and the Azure CLI gave no fresh token without interaction: {0}' -f $fresh.Error
        }
        elseif ($refusedHashes.Contains((Get-DemoSecureStringSha256 -Value $fresh.Token))) {
            $challenge = 'Claims challenge (Continuous Access Evaluation) on the cached token, and the Azure CLI returned the same token (equal SHA-256 hashes), so the request was not sent again.'
            $tryScope = $true
        }
        else {
            $refusedHashes.Add((Get-DemoSecureStringSha256 -Value $fresh.Token))
            $request['Token'] = $fresh.Token
            $sent = & $send
            $retried = $true
            $challenge = if ($sent.Status -ge 200 -and $sent.Status -lt 300) {
                'Claims challenge (Continuous Access Evaluation) on the cached token; the request succeeded with one fresh token.'
            }
            else {
                'Claims challenge (Continuous Access Evaluation) on the cached token, and the request failed again with one fresh token.'
            }
            $again = Get-DemoClaimsChallenge -StatusCode $sent.Status -Authenticate $sent.Authenticate -Content $sent.Content
            if ($again.Authenticate) {
                $authenticateHeader = $again.Authenticate
            }
            $tryScope = $again.IsChallenge
        }
        $fresh = $null
        if ($tryScope -and $script:TokenResourceScopes.ContainsKey($resource)) {
            $request['Token'] = $null
            $scoped = Get-DemoAccessToken @tokenRequest -ApplicationScope
            if ($null -eq $scoped.Token) {
                $challenge = '{0} The Azure CLI gave no token for Microsoft Graph''s application ID scope without interaction: {1}' -f $challenge, $scoped.Error
            }
            elseif ($refusedHashes.Contains((Get-DemoSecureStringSha256 -Value $scoped.Token))) {
                $challenge = '{0} The Azure CLI returned a token it had already sent for Microsoft Graph''s application ID scope, so the request was not sent again.' -f $challenge
            }
            else {
                $request['Token'] = $scoped.Token
                $sent = & $send
                $retried = $true
                $challenge = if ($sent.Status -ge 200 -and $sent.Status -lt 300) {
                    '{0} Then the request succeeded with a token for Microsoft Graph''s application ID scope.' -f $challenge
                }
                else {
                    '{0} Then it failed again with a token for Microsoft Graph''s application ID scope.' -f $challenge
                }
                $last = Get-DemoClaimsChallenge -StatusCode $sent.Status -Authenticate $sent.Authenticate -Content $sent.Content
                if ($last.Authenticate) {
                    $authenticateHeader = $last.Authenticate
                }
            }
            $scoped = $null
        }
    }
    $request = $null

    if ($sent.Status -eq 0) {
        return (& $answer 1 '' $sent.Error 0 $retried $challenge $authenticateHeader ([bool]$sent.NetworkError))
    }
    if ($sent.Status -ge 200 -and $sent.Status -lt 300) {
        return (& $answer 0 $sent.Content '' $sent.Status $retried $challenge $authenticateHeader)
    }
    $failureText = 'HTTP {0}: {1}' -f $sent.Status, $sent.Content
    if ($challenge) {
        $failureText = 'HTTP {0} on {1} {2}: {3} {4} WWW-Authenticate: {5}' -f $sent.Status, $Method, $Uri, $sent.Content, $challenge, $(if ($authenticateHeader) { $authenticateHeader } else { '(none)' })
    }
    return (& $answer 1 '' (Protect-DemoText -Text $failureText) $sent.Status $retried $challenge $authenticateHeader)
}

function Resolve-DemoPrincipalType {
    <#
    .SYNOPSIS
    The principal type (User, Group, or ServicePrincipal) of each object ID, from Microsoft Graph with a
    verified token, so role assignments can pass --assignee-principal-type and the Azure CLI never looks the
    principal up in its default account's tenant. Internal.

    .DESCRIPTION
    POST https://graph.microsoft.com/v1.0/directoryObjects/getByIds through Invoke-DemoRestRequest. Returns a
    hashtable keyed by lowercase object ID; IDs Graph didn't return (or couldn't be read) are absent.
    https://learn.microsoft.com/graph/api/directoryobject-getbyids
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [string] $SubscriptionId,

        [AllowEmptyCollection()]
        [string[]] $ObjectId = @()
    )

    $types = @{}
    $ids = @($ObjectId | Where-Object { $_ } | ForEach-Object { $_.ToLowerInvariant() } | Select-Object -Unique)
    if ($ids.Count -eq 0) {
        return $types
    }
    $body = [ordered]@{ ids = $ids; types = @('user', 'group', 'servicePrincipal') } | ConvertTo-Json -Compress
    $call = Invoke-DemoRestRequest -SubscriptionId $SubscriptionId -Method 'POST' -Uri 'https://graph.microsoft.com/v1.0/directoryObjects/getByIds' -Body $body
    if ($call.ExitCode -ne 0 -or [string]::IsNullOrWhiteSpace([string]$call.StdOut)) {
        return $types
    }
    $map = @{ '#microsoft.graph.user' = 'User'; '#microsoft.graph.group' = 'Group'; '#microsoft.graph.servicePrincipal' = 'ServicePrincipal' }
    foreach ($item in @(([string]$call.StdOut | ConvertFrom-Json -Depth 16).value)) {
        $id = ([string](Get-DemoMemberValue -InputObject $item -Name 'id')).ToLowerInvariant()
        $type = [string](Get-DemoMemberValue -InputObject $item -Name '@odata.type')
        if ($id -and $map.ContainsKey($type)) {
            $types[$id] = $map[$type]
        }
    }
    return $types
}
