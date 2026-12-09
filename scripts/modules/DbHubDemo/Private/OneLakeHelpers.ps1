# OneLake's ADLS Gen2 API (2026-11-20, ADR 0031), for the Incident RCA: the demo lakehouse's table folders, which the
# history model's step reads to leave out an RCA table the lakehouse doesn't have yet (Get-DemoRcaModelTablePlan), and the
# evidence that stop-demo.ps1 -SaveHistory and deploy.ps1's history snapshot stage in its Files/rca/inbox for
# NB_DatabaseHub_LiveActivity (RCA_EVIDENCE_FILE). The Storage-audience token comes from the signed-in Azure CLI, and the
# operator's workspace role from deploy (Admin, Member, or Contributor) already reads and writes OneLake: nothing here
# requests or assigns a role.
# - OneLake APIs and the Storage audience: https://learn.microsoft.com/fabric/onelake/onelake-access-api
# - Workspace roles write to OneLake: https://learn.microsoft.com/fabric/onelake/security/best-practices-secure-data-in-onelake
# - Path - Create, Update (append, flush), List, Delete: https://learn.microsoft.com/rest/api/storageservices/data-lake-storage-gen2
$script:OneLakeDfsUri = 'https://onelake.dfs.fabric.microsoft.com'
# The Blob endpoint, for Put Blob only: the incident log's create-only writes (ADR 0032), which its probe checks.
$script:OneLakeBlobUri = 'https://onelake.blob.fabric.microsoft.com'
$script:StorageTokenResource = 'https://storage.azure.com/'
# The version OneLake's own samples answer with (onelake-access-api).
$script:OneLakeApiVersion = '2021-06-08'
$script:OneLakeGuidPattern = '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'

function Get-DemoStorageToken {
    <#
    .SYNOPSIS
    A token in the Storage audience, which OneLake's APIs take, for the signed-in Azure CLI user, as a SecureString.
    Internal.

    .DESCRIPTION
    Get-DemoAccessToken ('az account get-access-token --resource https://storage.azure.com/ --subscription <id>' through
    Invoke-DemoAz) checks the token's tenant and caller against the context the subscription guard validated, and
    registers it for redaction. Call Assert-DemoAzContext first. It never signs in, and it requests no role: OneLake
    answers with the caller's workspace role.
    - OneLake only supports tokens in the Storage audience: https://learn.microsoft.com/fabric/onelake/onelake-access-api
    #>
    [CmdletBinding()]
    [OutputType([securestring])]
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')]
        [string] $SubscriptionId
    )

    $issued = Get-DemoAccessToken -SubscriptionId $SubscriptionId -Resource $script:StorageTokenResource
    if ($null -eq $issued.Token) {
        throw ('No verified OneLake (Storage) token is available: {0}' -f $issued.Error)
    }
    return $issued.Token
}

function Invoke-DemoOneLakeRequest {
    <#
    .SYNOPSIS
    One request to OneLake's ADLS Gen2 API for a path in a Fabric item, by the workspace's and the item's IDs. Returns
    StatusCode, Headers, and Content (text); an HTTP error doesn't throw. Internal.

    .DESCRIPTION
    Only https://onelake.dfs.fabric.microsoft.com/<workspaceId>/<itemId>/..., so the token can't go anywhere else; only
    the ADLS Gen2 path operations the RCA evidence needs (GET to list or read, PUT to create, PATCH to append or flush,
    DELETE). Transient failures are retried as the module's other REST calls are (Invoke-DemoTransientRetry); an append
    isn't sent twice once it reached the service (-NotIdempotent). -Endpoint Blob sends a PUT to the same path at
    https://onelake.blob.fabric.microsoft.com instead (Put Blob, for the incident log's create-only probe, ADR 0032), with
    only the If-None-Match and x-ms-blob-type headers that write needs.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('Get', 'Put', 'Patch', 'Delete')]
        [string] $Method,

        [Parameter(Mandatory)]
        [ValidatePattern('^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')]
        [string] $WorkspaceId,

        # The path after the workspace: '<itemId>/Files/...' for a path, or '' with -Query for the workspace's list.
        [AllowEmptyString()]
        [ValidatePattern('^$|^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}(/[A-Za-z0-9._-]+)*$')]
        [string] $Path = '',

        [AllowEmptyString()]
        [string] $Query = '',

        [Parameter(Mandatory)]
        [securestring] $Token,

        [byte[]] $Body,

        [switch] $NotIdempotent,

        [ValidateSet('Dfs', 'Blob')]
        [string] $Endpoint = 'Dfs',

        # Only the headers a create-only Put Blob needs.
        [ValidateScript({ @($_.Keys | Where-Object { $_ -notin 'If-None-Match', 'x-ms-blob-type' }).Count -eq 0 })]
        [hashtable] $Header = @{}
    )

    if ($Endpoint -eq 'Blob' -and ($Method -ne 'Put' -or -not $Path)) {
        throw 'The Blob endpoint takes only a PUT to a path (Put Blob).'
    }
    $uri = '{0}/{1}' -f $(if ($Endpoint -eq 'Blob') { $script:OneLakeBlobUri } else { $script:OneLakeDfsUri }), $WorkspaceId.ToLowerInvariant()
    if ($Path) {
        $uri += '/' + $Path
    }
    if ($Query) {
        $uri += '?' + $Query
    }
    $headers = @{ 'x-ms-version' = $script:OneLakeApiVersion }
    foreach ($name in $Header.Keys) {
        $headers[$name] = [string]$Header[$name]
    }
    $request = @{
        Uri                     = $uri
        Method                  = $Method
        Authentication          = 'Bearer'
        Token                   = $Token
        Headers                 = $headers
        SkipHttpErrorCheck      = $true
        TimeoutSec              = 120
        OperationTimeoutSeconds = 120
        ErrorAction             = 'Stop'
    }
    if ($null -ne $Body) {
        $request['Body'] = $Body
        $request['ContentType'] = 'application/octet-stream'
    }
    $response = Invoke-DemoTransientRetry -Send { param([hashtable] $Call) Invoke-WebRequest @Call } -State $request -Target ([uri]$uri).Host -NotIdempotent:$NotIdempotent
    # A file's content (Path - Read) comes back as bytes unless its content type is text: as UTF-8 text here (2026-11-23,
    # the RCA sidecar's acknowledgement), never as a list of byte values.
    $content = $response.Content
    if ($content -is [byte[]]) {
        $content = [System.Text.Encoding]::UTF8.GetString($content)
    }
    [pscustomobject]@{
        StatusCode = [int]$response.StatusCode
        Headers    = $response.Headers
        Content    = [string]$content
    }
}

function Get-DemoOneLakeError {
    # An ADLS Gen2 error answer, as one redacted line: the HTTP status and the error's code and message.
    param(
        [Parameter(Mandatory)]
        [pscustomobject] $Response
    )

    $text = 'HTTP {0}' -f $Response.StatusCode
    try {
        $body = $Response.Content | ConvertFrom-Json -Depth 8
        $detail = Get-DemoMemberValue -InputObject $body -Name 'error'
        foreach ($name in 'code', 'message') {
            $value = [string](Get-DemoMemberValue -InputObject $detail -Name $name)
            if ($value) {
                $text += ' ' + ($value -split "`n")[0].Trim()
            }
        }
    }
    catch {
        $null = $_
    }
    return (Protect-DemoText -Text $text)
}

function Get-DemoLakehouseTable {
    <#
    .SYNOPSIS
    The Delta tables in a lakehouse schema's folder (Tables/<schema>), by name: Path - List on OneLake, read-only. Returns
    Names and Error ('' when the list was read; a folder that doesn't exist yet lists no table). Internal.

    .DESCRIPTION
    The lakehouse has schemas (the history model reads schema dbo), whose tables Fabric's List Tables API doesn't list, so
    the folders under Tables/dbo are read instead, a page of up to 5,000 at a time.
    - Path - List: https://learn.microsoft.com/rest/api/storageservices/datalakestoragegen2/path/list
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')]
        [string] $WorkspaceId,

        [Parameter(Mandatory)]
        [ValidatePattern('^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')]
        [string] $LakehouseId,

        [ValidatePattern('^[A-Za-z0-9_]{1,128}$')]
        [string] $Schema = 'dbo',

        [Parameter(Mandatory)]
        [securestring] $Token
    )

    $directory = '{0}/Tables/{1}' -f $LakehouseId.ToLowerInvariant(), $Schema
    $names = [System.Collections.Generic.List[string]]::new()
    $continuation = ''
    for ($page = 0; $page -lt 20; $page++) {
        $query = 'resource=filesystem&recursive=false&directory={0}' -f [uri]::EscapeDataString($directory)
        if ($continuation) {
            $query += '&continuation=' + [uri]::EscapeDataString($continuation)
        }
        $response = Invoke-DemoOneLakeRequest -Method Get -WorkspaceId $WorkspaceId -Query $query -Token $Token
        if ($response.StatusCode -eq 404) {
            break
        }
        if ($response.StatusCode -ne 200) {
            return [pscustomobject]@{ Names = @(); Error = (Get-DemoOneLakeError -Response $response) }
        }
        try {
            $listed = $response.Content | ConvertFrom-Json -Depth 8
        }
        catch {
            return [pscustomobject]@{ Names = @(); Error = 'OneLake''s list of the lakehouse''s tables wasn''t JSON.' }
        }
        # Into a variable first: Get-DemoMemberValue returns the array whole, and @() around the call would nest it.
        $paths = Get-DemoMemberValue -InputObject $listed -Name 'paths'
        foreach ($path in @($paths)) {
            if ($null -ne $path -and [string](Get-DemoMemberValue -InputObject $path -Name 'isDirectory') -eq 'true') {
                $names.Add(([string](Get-DemoMemberValue -InputObject $path -Name 'name')).Split('/')[-1])
            }
        }
        $continuation = [string](@($response.Headers['x-ms-continuation']) | Select-Object -First 1)
        if (-not $continuation) {
            break
        }
    }
    return [pscustomobject]@{ Names = $names.ToArray(); Error = '' }
}

function Send-DemoOneLakeFile {
    <#
    .SYNOPSIS
    Writes a text file, UTF-8 without a byte order mark, to a path in a lakehouse's Files, replacing one that's there:
    Path - Create, then Path - Update's append and flush. Returns Status ('Pass' or 'Fail') and Error. Internal.
    - Path - Create: https://learn.microsoft.com/rest/api/storageservices/datalakestoragegen2/path/create
    - Path - Update: https://learn.microsoft.com/rest/api/storageservices/datalakestoragegen2/path/update
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Writes one staged file in the demo lakehouse; its callers gate it.')]
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')]
        [string] $WorkspaceId,

        [Parameter(Mandatory)]
        [ValidatePattern('^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')]
        [string] $LakehouseId,

        # Under Files only.
        [Parameter(Mandatory)]
        [ValidatePattern('^Files(/[A-Za-z0-9._-]+)+$')]
        [string] $Path,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Content,

        [Parameter(Mandatory)]
        [securestring] $Token
    )

    $target = '{0}/{1}' -f $LakehouseId.ToLowerInvariant(), $Path
    $bytes = [System.Text.UTF8Encoding]::new($false).GetBytes($Content)
    $created = Invoke-DemoOneLakeRequest -Method Put -WorkspaceId $WorkspaceId -Path $target -Query 'resource=file' -Token $Token
    if ($created.StatusCode -notin 200, 201) {
        return [pscustomobject]@{ Status = 'Fail'; Error = ('creating {0}: {1}' -f $Path, (Get-DemoOneLakeError -Response $created)) }
    }
    if ($bytes.Length -gt 0) {
        $appended = Invoke-DemoOneLakeRequest -Method Patch -WorkspaceId $WorkspaceId -Path $target -Query 'action=append&position=0' -Body $bytes -Token $Token -NotIdempotent
        if ($appended.StatusCode -ne 202) {
            return [pscustomobject]@{ Status = 'Fail'; Error = ('writing {0}: {1}' -f $Path, (Get-DemoOneLakeError -Response $appended)) }
        }
    }
    $flushed = Invoke-DemoOneLakeRequest -Method Patch -WorkspaceId $WorkspaceId -Path $target -Query ('action=flush&position={0}' -f $bytes.Length) -Token $Token
    if ($flushed.StatusCode -ne 200) {
        return [pscustomobject]@{ Status = 'Fail'; Error = ('saving {0}: {1}' -f $Path, (Get-DemoOneLakeError -Response $flushed)) }
    }
    return [pscustomobject]@{ Status = 'Pass'; Error = '' }
}

function Remove-DemoOneLakeFile {
    <#
    .SYNOPSIS
    Deletes a file in a lakehouse's Files: Path - Delete. One that's gone already counts as deleted. Returns Status
    ('Pass' or 'Fail'), Found ($true when the file was there and this deleted it, $false when it was gone already: HTTP
    404; review of 3b1348a), and Error. Internal.
    - Path - Delete: https://learn.microsoft.com/rest/api/storageservices/datalakestoragegen2/path/delete
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Deletes one staged file in the demo lakehouse; its callers gate it.')]
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')]
        [string] $WorkspaceId,

        [Parameter(Mandatory)]
        [ValidatePattern('^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')]
        [string] $LakehouseId,

        [Parameter(Mandatory)]
        [ValidatePattern('^Files(/[A-Za-z0-9._-]+)+$')]
        [string] $Path,

        [Parameter(Mandatory)]
        [securestring] $Token
    )

    $deleted = Invoke-DemoOneLakeRequest -Method Delete -WorkspaceId $WorkspaceId -Path ('{0}/{1}' -f $LakehouseId.ToLowerInvariant(), $Path) -Token $Token
    if ($deleted.StatusCode -in 200, 202, 204) {
        return [pscustomobject]@{ Status = 'Pass'; Found = $true; Error = '' }
    }
    if ($deleted.StatusCode -eq 404) {
        return [pscustomobject]@{ Status = 'Pass'; Found = $false; Error = '' }
    }
    return [pscustomobject]@{ Status = 'Fail'; Found = $false; Error = ('deleting {0}: {1}' -f $Path, (Get-DemoOneLakeError -Response $deleted)) }
}

function Test-DemoIncidentLogStorage {
    <#
    .SYNOPSIS
    Checks the incident log's storage path as its function uses it (ADR 0032), with the deployer's own OneLake token: a
    create-only Put Blob of a probe file beside the log's folder, a second one that OneLake must refuse, a read, and its
    deletion. Returns Status ('Pass' or 'Fail'), Error, and Steps. Internal.

    .DESCRIPTION
    The app's functions write the log as the app item's owner, the person whose deploy created the app; this probe runs as
    whoever runs the deploy, usually that person, so it proves OneLake's side of the path, the part a script can reach (a
    function's own call needs an app session, which only a person in a browser opens): that the lakehouse takes Put Blob
    in its Files, honors If-None-Match: * (it refuses a second create of the file, and names no header it ignored in
    x-ms-rejected-headers), and serves the file back. The probe file is outside the log's folder
    (Files/insights-app/incident-log/probe-<id>.json), which the log never lists, and is deleted at the end.
    - Put Blob: https://learn.microsoft.com/rest/api/storageservices/put-blob
    - Conditional headers: https://learn.microsoft.com/rest/api/storageservices/specifying-conditional-headers-for-blob-service-operations
    - The headers OneLake ignores: https://learn.microsoft.com/fabric/onelake/onelake-api-parity
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')]
        [string] $WorkspaceId,

        [Parameter(Mandatory)]
        [ValidatePattern('^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')]
        [string] $LakehouseId,

        [Parameter(Mandatory)]
        [securestring] $Token
    )

    $name = 'Files/insights-app/incident-log/probe-{0}.json' -f [guid]::NewGuid().ToString('n')
    $target = '{0}/{1}' -f $LakehouseId.ToLowerInvariant(), $name
    $text = '{"probe":"dbhub.incident-log","note":"The deploy''s create-only check; deleted at once."}'
    $body = [System.Text.UTF8Encoding]::new($false).GetBytes($text)
    $steps = [ordered]@{ created = $false; secondRefused = $false; read = $false; deleted = $false }
    $put = { Invoke-DemoOneLakeRequest -Method Put -Endpoint Blob -WorkspaceId $WorkspaceId -Path $target -Body $body -Header @{ 'If-None-Match' = '*'; 'x-ms-blob-type' = 'BlockBlob' } -Token $Token -NotIdempotent }
    $ignored = { param($Response) [string](@($Response.Headers['x-ms-rejected-headers']) | Where-Object { $_ } | Select-Object -First 1) }
    $problem = ''
    $made = $false
    try {
        $first = & $put
        $made = $first.StatusCode -in 200, 201
        $rejected = & $ignored $first
        if (-not $made) {
            $problem = 'creating the probe file: {0}' -f (Get-DemoOneLakeError -Response $first)
        }
        elseif ($rejected) {
            $problem = 'OneLake ignored {0} on a create, so the log''s changes wouldn''t be create-only' -f $rejected
        }
        else {
            $steps['created'] = $true
            $second = & $put
            if ($second.StatusCode -in 409, 412) {
                $steps['secondRefused'] = $true
                $read = Invoke-DemoOneLakeRequest -Method Get -WorkspaceId $WorkspaceId -Path $target -Token $Token
                if ($read.StatusCode -eq 200 -and $read.Content -eq $text) {
                    $steps['read'] = $true
                }
                else {
                    $problem = 'reading the probe file back: {0}' -f $(if ($read.StatusCode -eq 200) { 'its content differed' } else { Get-DemoOneLakeError -Response $read })
                }
            }
            else {
                $problem = 'OneLake took a second create of the same file (HTTP {0}), so the log''s changes wouldn''t be create-only' -f $second.StatusCode
            }
        }
    }
    catch {
        $problem = 'the probe didn''t finish: {0}' -f (Protect-DemoText -Text $_.Exception.Message)
    }
    finally {
        if ($made) {
            $removed = Remove-DemoOneLakeFile -WorkspaceId $WorkspaceId -LakehouseId $LakehouseId -Path $name -Token $Token
            $steps['deleted'] = $removed.Status -eq 'Pass'
            if (-not $steps['deleted'] -and -not $problem) {
                $problem = 'the probe file {0} wasn''t deleted: {1}' -f $name, $removed.Error
            }
        }
    }
    return [pscustomobject]@{ Status = $(if ($problem) { 'Fail' } else { 'Pass' }); Error = $problem; Steps = $steps }
}

function Get-DemoRcaHistoryTable {
    <#
    .SYNOPSIS
    The Incident RCA's history tables (rca/history-tables.json): Name (the lakehouse's), Model (the history model's), Role,
    and Document (the document that carries it), in the contract's order. All fourteen by default, the evidence document's
    eight and the sidecar's six, which the history model reads since the sidecar's notebook (2026-11-23, rca/README.md, The
    sidecar); -Document evidence or sidecar for one document's. Pure (reads the repository's file). Internal.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [string] $Path = (Join-Path -Path $script:RepoRoot -ChildPath 'rca/history-tables.json'),

        [ValidateSet('all', 'evidence', 'sidecar')]
        [string] $Document = 'all'
    )

    $contract = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -Depth 16
    foreach ($table in @($contract.tables)) {
        # A contract from before the sidecar names no document: every table is the evidence document's.
        $carrier = if ($table.PSObject.Properties['document']) { [string]$table.document } else { 'evidence' }
        if ($Document -eq 'all' -or $carrier -eq $Document) {
            [pscustomobject]@{ Name = [string]$table.name; Model = [string]$table.model; Role = [string]$table.role; Document = $carrier }
        }
    }
}
