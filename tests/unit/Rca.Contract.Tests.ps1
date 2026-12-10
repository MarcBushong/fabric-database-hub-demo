BeforeDiscovery {
    $repoRootForDiscovery = [System.IO.Path]::GetFullPath((Join-Path -Path $PSScriptRoot -ChildPath '../..'))
    $fixtureRoot = Join-Path -Path $repoRootForDiscovery -ChildPath 'rca/fixtures'
    # The evidence documents' fixtures (<name>.evidence.json, parts in <name>.parts.txt) and the sidecars' (<name>.sidecar.json,
    # parts in <name>.sidecar-parts.txt, which the RCA_EVIDENCE fixture never holds).
    $documentFixtures = @(
        @(Get-ChildItem -Path $fixtureRoot -Filter '*.evidence.json' -File -ErrorAction SilentlyContinue | Sort-Object -Property Name |
                ForEach-Object { @{ Name = $_.Name; Path = $_.FullName; Parts = $_.FullName -replace '\.evidence\.json$', '.parts.txt'; Kind = 'evidence' } })
        @(Get-ChildItem -Path $fixtureRoot -Filter '*.sidecar.json' -File -ErrorAction SilentlyContinue | Sort-Object -Property Name |
                ForEach-Object { @{ Name = $_.Name; Path = $_.FullName; Parts = $_.FullName -replace '\.sidecar\.json$', '.sidecar-parts.txt'; Kind = 'sidecar' } })
    )
    $transportFixtures = @('rca-evidence.parameter.json', 'metrics-bundle.json', 'metrics-rca-member.json', 'export-index.json', 'rca-sidecar.parameter.json', 'sidecar-index.json', 'rca-ack.json', 'sidecar-bundle.json', 'sidecar-bundle-index.json', 'metrics-rca-sidecars-member.json', 'rca-ack-request.json', 'rca-ack-result.json') |
        ForEach-Object { @{ Name = $_; Path = (Join-Path -Path $repoRootForDiscovery -ChildPath "rca/fixtures/$_") } }
}

BeforeAll {
    $repoRoot = [System.IO.Path]::GetFullPath((Join-Path -Path $PSScriptRoot -ChildPath '../..'))
    $rcaRoot = Join-Path -Path $repoRoot -ChildPath 'rca'
    $evidenceSchemaPath = Join-Path -Path $rcaRoot -ChildPath 'evidence.schema.json'
    $sidecarSchemaPath = Join-Path -Path $rcaRoot -ChildPath 'sidecar.schema.json'
    $transportSchemaPath = Join-Path -Path $rcaRoot -ChildPath 'transport.schema.json'
    $evidenceSchema = Get-Content -LiteralPath $evidenceSchemaPath -Raw | ConvertFrom-Json -AsHashtable
    $sidecarSchema = Get-Content -LiteralPath $sidecarSchemaPath -Raw | ConvertFrom-Json -AsHashtable
    # Each document kind with its schema, the tables it carries, its coverage table, and its part line.
    $documentKinds = @{
        evidence = @{ Kind = 'ContosoCare.RcaEvidence'; Path = $evidenceSchemaPath; Schema = $evidenceSchema; Coverage = 'rca_coverage'; PartLine = 'partLine' }
        sidecar  = @{ Kind = 'ContosoCare.RcaSidecar'; Path = $sidecarSchemaPath; Schema = $sidecarSchema; Coverage = 'rca_query_coverage'; PartLine = 'sidecarPartLine' }
    }
    $transportSchema = Get-Content -LiteralPath $transportSchemaPath -Raw | ConvertFrom-Json -AsHashtable
    $tables = Get-Content -LiteralPath (Join-Path -Path $rcaRoot -ChildPath 'history-tables.json') -Raw | ConvertFrom-Json -AsHashtable
    $blind = Get-Content -LiteralPath (Join-Path -Path $rcaRoot -ChildPath 'blind-detection.json') -Raw | ConvertFrom-Json -AsHashtable
    $detectionTables = @($tables.tables | Where-Object { $_.role -eq 'detection' })
    $answerKeyTables = @($tables.tables | Where-Object { $_.role -eq 'answerKey' })
    $scenarioIds = @(Get-ChildItem -Path (Join-Path -Path $repoRoot -ChildPath 'scenarios') -Directory | ForEach-Object {
            (Get-Content -LiteralPath (Join-Path -Path $_.FullName -ChildPath 'scenario.json') -Raw | ConvertFrom-Json).id
        })
    $documentTypes = @('string', 'timestamp', 'long', 'integer', 'double', 'boolean')

    function Get-WholeTokenPattern {
        param([Parameter(Mandatory = $true)][string] $Token)
        # A scenario ID counts only as a whole token: not inside a longer word, a path, or a URL.
        return '(?<![A-Za-z0-9_./-]){0}(?![A-Za-z0-9_./-])' -f [regex]::Escape($Token)
    }

    function Get-DetectionStringViolation {
        param([Parameter(Mandatory = $true)][string] $Text)
        $found = [System.Collections.Generic.List[string]]::new()
        foreach ($id in $scenarioIds) {
            if ($Text -cmatch (Get-WholeTokenPattern -Token $id)) { $found.Add("scenario ID $id") }
        }
        return $found
    }

    function ConvertFrom-RcaPartLine {
        param([Parameter(Mandatory = $true)][string[]] $Line)
        $parsed = foreach ($text in $Line) {
            $fields = $text.Split(' ')
            [pscustomobject]@{ DocumentId = $fields[2]; Index = [int]$fields[3].Split('/')[0]; Count = [int]$fields[3].Split('/')[1]; Sha256 = $fields[4]; Data = $fields[5] }
        }
        return @($parsed)
    }

    function Expand-RcaDocument {
        param([Parameter(Mandatory = $true)][object[]] $Part)
        $ordered = @($Part | Sort-Object -Property Index)
        $buffer = [System.IO.MemoryStream]::new()
        foreach ($piece in $ordered) {
            $bytes = [System.Convert]::FromBase64String($piece.Data)
            $buffer.Write($bytes, 0, $bytes.Length)
        }
        $gzip = $buffer.ToArray()
        $hash = [System.Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($gzip)).ToLowerInvariant()
        $compressed = [System.IO.MemoryStream]::new($gzip)
        $stream = [System.IO.Compression.GZipStream]::new($compressed, [System.IO.Compression.CompressionMode]::Decompress)
        $reader = [System.IO.StreamReader]::new($stream, [System.Text.Encoding]::UTF8)
        try {
            $json = $reader.ReadToEnd()
        }
        finally {
            $reader.Dispose()
        }
        return [pscustomobject]@{ Sha256 = $hash; Json = $json }
    }
}

Describe 'The Incident RCA contract: schemas and tables (ADR 0031)' {
    It 'writes the schemas as JSON Schema 2020-12 with the repository''s $id: the evidence document''s, the sidecar''s, and the transport''s' {
        foreach ($schema in $evidenceSchema, $sidecarSchema, $transportSchema) { $schema['$schema'] | Should -Be 'https://json-schema.org/draft/2020-12/schema' }
        $evidenceSchema['$id'] | Should -Be 'https://github.com/MarcBushong/fabric-database-hub-demo/rca/evidence.schema.json'
        $sidecarSchema['$id'] | Should -Be 'https://github.com/MarcBushong/fabric-database-hub-demo/rca/sidecar.schema.json'
        $transportSchema['$id'] | Should -Be 'https://github.com/MarcBushong/fabric-database-hub-demo/rca/transport.schema.json'
        $evidenceSchema.properties.kind.const | Should -Be 'ContosoCare.RcaEvidence'
        $evidenceSchema.properties.version.const | Should -Be 1
        $sidecarSchema.properties.kind.const | Should -Be 'ContosoCare.RcaSidecar'
        $sidecarSchema.properties.version.const | Should -Be 1
        # The file's own version: a consumer checks a document's kind and version, never this.
        $tables.version | Should -Be 2
    }

    It 'names the document that carries each table: the evidence document''s seven detection tables and answer key, as before, and the sidecar''s six' {
        foreach ($table in $tables.tables) { $table.document | Should -BeIn @('evidence', 'sidecar') -Because $table.name }
        $carried = { param($Document, $Role) @($tables.tables | Where-Object { $_.document -eq $Document -and $_.role -eq $Role } | ForEach-Object { $_.name } | Sort-Object) }
        & $carried 'evidence' 'detection' | Should -Be @('rca_coverage', 'rca_events', 'rca_queries', 'rca_replica', 'rca_resource', 'rca_sessions', 'rca_waits')
        & $carried 'evidence' 'answerKey' | Should -Be @('rca_answer_key')
        & $carried 'sidecar' 'detection' | Should -Be @('rca_connections', 'rca_query_coverage', 'rca_query_events', 'rca_query_plans', 'rca_query_stats', 'rca_query_waits')
        @(& $carried 'sidecar' 'answerKey') | Should -BeNullOrEmpty
    }

    It 'gives every table its own lakehouse and model name' {
        $detectionTables.Count | Should -Be 13
        $answerKeyTables.Count | Should -Be 1
        @($tables.tables.name | Sort-Object -Unique).Count | Should -Be 14
        @($tables.tables.model | Sort-Object -Unique).Count | Should -Be 14
        foreach ($table in $tables.tables) {
            $table.name | Should -Match '^rca_[a-z_]+$'
            $table.model | Should -Match '^RCA [A-Z][A-Za-z ]+$'
            $table.primaryTime | Should -BeIn @($table.columns.name)
        }
    }

    It 'gives every column a notebook type, a snake_case name, a model column unique in its table, and a description' {
        foreach ($table in $tables.tables) {
            @($table.columns.model.column + $tables.notebookColumns.model.column | Sort-Object -Unique).Count | Should -Be (@($table.columns).Count + @($tables.notebookColumns).Count) -Because $table.name
            foreach ($column in $table.columns) {
                $column.name | Should -Match '^[a-z][a-z0-9_]*$'
                $column.type | Should -BeIn $documentTypes -Because "$($table.name).$($column.name)"
                $column.description | Should -Not -BeNullOrEmpty
                $column.model.column | Should -Not -BeNullOrEmpty
            }
        }
    }

    It 'keeps the answer key out of every detection table' {
        foreach ($table in $detectionTables) {
            @($table.columns.name) | Should -Not -Contain 'scenario'
            @($table.columns.name) | Should -Not -Contain 'scenario_run_id'
            @($table.columns.name) | Should -Not -Contain 'incident_key'
            @($table.columns.name) | Should -Not -Contain 'request_id'
            if ($table.Contains('kinds')) { @($table.kinds) | Should -Not -Contain 'run-event' }
        }
    }

    It 'relates every table only to Target and Date, and purges every table, the staged evidence, and the acknowledgements' {
        @($tables.relationships.toTable | Sort-Object) | Should -Be @('Date', 'Target')
        @($tables.purge | Sort-Object) | Should -Be @($tables.tables.name | Sort-Object)
        @($tables.purgeFiles) | Should -Be @('Files/rca/inbox', 'Files/rca/acks')
    }

    It 'gives every measure a known table, a format, and a description' {
        foreach ($measure in $tables.measures) {
            $measure.table | Should -BeIn @($tables.tables.model)
            $measure.formatString | Should -Not -BeNullOrEmpty
            $measure.description | Should -Not -BeNullOrEmpty
        }
    }

    It 'generates each document''s schema from history-tables.json: exactly its tables, with their columns, types, and required columns' {
        foreach ($document in 'evidence', 'sidecar') {
            $schema = $documentKinds[$document].Schema
            $carried = @($tables.tables | Where-Object { $_.document -eq $document })
            @($schema.properties.tables.properties.Keys | Sort-Object) | Should -Be @($carried | Where-Object { $_.role -eq 'detection' } | ForEach-Object { $_.name } | Sort-Object) -Because $document
            if ($document -eq 'evidence') {
                @($schema.properties.answerKey.properties.tables.properties.Keys | Sort-Object) | Should -Be @($carried | Where-Object { $_.role -eq 'answerKey' } | ForEach-Object { $_.name } | Sort-Object)
            }
            else {
                # The sidecar never carries the answer key.
                $schema.properties.Contains('answerKey') | Should -BeFalse
                $schema.required | Should -Not -Contain 'answerKey'
            }
            foreach ($table in $carried) {
                $section = if ($table.role -eq 'detection') { $schema.properties.tables.properties } else { $schema.properties.answerKey.properties.tables.properties }
                $section.Contains($table.name) | Should -BeTrue -Because $table.name
                $columns = $section[$table.name].properties.columns
                @($columns.properties.Keys | Sort-Object) | Should -Be @($table.columns.name | Sort-Object) -Because $table.name
                # Under the static validation's Set-StrictMode -Version Latest, a column without 'required' has no such key or property.
                $isRequired = { param($c) if ($c -is [System.Collections.IDictionary]) { [bool]($c.Contains('required') -and $c['required']) } else { [bool]($c.PSObject.Properties['required'] -and $c.PSObject.Properties['required'].Value) } }
                @($columns.required | Sort-Object) | Should -Be @($table.columns | Where-Object { & $isRequired $_ } | ForEach-Object { $_.name } | Sort-Object) -Because $table.name
                foreach ($column in $table.columns) {
                    $expected = '#/$defs/{0}{1}Column' -f $column.type, $(if (& $isRequired $column) { 'Required' } else { '' })
                    $columns.properties[$column.name]['$ref'] | Should -Be $expected -Because "$($table.name).$($column.name)"
                }
            }
        }
    }
    It 'accepts a minimal sidecar, and refuses one with an evidence document''s ID, an evidence table, the answer key, no coverage, or a header time without milliseconds' {
        $evidence = Get-Content -LiteralPath (Join-Path -Path $rcaRoot -ChildPath 'fixtures/t1-blocking-chain.evidence.json') -Raw
        $headerTimes = 'exportedUtc', 'windowStartUtc', 'windowEndUtc', 'epochUtc'
        # A fresh copy of the evidence fixture's header each time, as a sidecar with one coverage row. ConvertFrom-Json
        # reads the header's times as dates, so they're written back as the runner writes them, with milliseconds.
        $sidecar = {
            $document = $evidence | ConvertFrom-Json -AsHashtable
            $document.Remove('answerKey')
            foreach ($field in $headerTimes) {
                $document[$field] = ([datetime]$document[$field]).ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", [Globalization.CultureInfo]::InvariantCulture)
            }
            $document['kind'] = 'ContosoCare.RcaSidecar'
            $document['documentId'] = $document['documentId'] + '-sidecar'
            $document['targets'] = @('T1')
            $document['strings'] = @('T1')
            $document['tables'] = [ordered]@{ rca_query_coverage = [ordered]@{ rows = 1; columns = [ordered]@{ target = @(0); window_start_utc = @(0); window_end_utc = @(900000); backfill = @($false) } } }
            return $document
        }
        $valid = { param($Document) Test-Json -Json ($Document | ConvertTo-Json -Depth 20 -Compress) -SchemaFile $sidecarSchemaPath -ErrorAction SilentlyContinue }
        & $valid (& $sidecar) | Should -BeTrue
        $evidenceId = & $sidecar
        $evidenceId['documentId'] = $evidenceId['documentId'] -replace '-sidecar$', ''
        & $valid $evidenceId | Should -BeFalse
        $evidenceTable = & $sidecar
        $evidenceTable['tables']['rca_coverage'] = $evidenceTable['tables']['rca_query_coverage']
        & $valid $evidenceTable | Should -BeFalse
        $withKey = & $sidecar
        $withKey['answerKey'] = [ordered]@{ strings = @(); tables = [ordered]@{} }
        & $valid $withKey | Should -BeFalse
        $noCoverage = & $sidecar
        $noCoverage['tables'] = [ordered]@{}
        & $valid $noCoverage | Should -BeFalse
        foreach ($field in $headerTimes) {
            $seconds = & $sidecar
            $seconds[$field] = $seconds[$field] -replace '\.[0-9]{3}Z$', 'Z'
            & $valid $seconds | Should -BeFalse -Because "$field without milliseconds: $($seconds[$field])"
            $ticks = & $sidecar
            $ticks[$field] = $ticks[$field] -replace 'Z$', '0000Z'
            & $valid $ticks | Should -BeFalse -Because "$field with seven digits: $($ticks[$field])"
        }
    }
}
Describe 'The Incident RCA contract: document fixtures (ADR 0031)' {
    It '<Name> validates against its kind''s schema' -ForEach $documentFixtures {
        $schemaErrors = $null
        $valid = Test-Json -Path $Path -SchemaFile $documentKinds[$Kind].Path -ErrorAction SilentlyContinue -ErrorVariable schemaErrors
        $valid | Should -BeTrue -Because ($schemaErrors | Out-String)
    }

    It '<Name> holds only its own kind''s tables' -ForEach $documentFixtures {
        $document = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable
        $document.kind | Should -Be $documentKinds[$Kind].Kind
        $carried = @($tables.tables | Where-Object { $_.document -eq $Kind } | ForEach-Object { $_.name })
        foreach ($name in $document.tables.Keys) { $name | Should -BeIn $carried }
    }

    It '<Name> has every column as long as its table, and every string an index into its own dictionary' -ForEach $documentFixtures {
        $document = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable
        $sections = @(@{ Strings = $document.strings; Tables = $document.tables })
        if ($document.Contains('answerKey')) { $sections += @{ Strings = $document.answerKey.strings; Tables = $document.answerKey.tables } }
        foreach ($section in $sections) {
            foreach ($name in $section.Tables.Keys) {
                $table = $section.Tables[$name]
                $definition = $tables.tables | Where-Object { $_.name -eq $name }
                foreach ($columnName in $table.columns.Keys) {
                    $values = @($table.columns[$columnName])
                    $values.Count | Should -Be $table.rows -Because "$name.$columnName"
                    $type = ($definition.columns | Where-Object { $_.name -eq $columnName }).type
                    if ($type -eq 'string') {
                        foreach ($value in $values) {
                            if ($null -ne $value) { $value | Should -BeLessThan @($section.Strings).Count -Because "$name.$columnName" }
                        }
                    }
                }
            }
        }
    }

    It '<Name> covers each of its targets in its coverage table' -ForEach $documentFixtures {
        $document = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable
        $covered = @($document.tables[$documentKinds[$Kind].Coverage].columns.target | ForEach-Object { $document.strings[$_] } | Sort-Object)
        $covered | Should -Be @($document.targets | Sort-Object)
    }

    It '<Name> has a plan row for every plan its statistics name, and writes a plan again only when it changed' -ForEach @($documentFixtures | Where-Object { $_.Kind -eq 'sidecar' }) {
        # rca/README.md, Query Store, Plans: RCA-SQL-14's @plans, and a plan's row again only when its forcing, compiles,
        # or compile time change. T4 stores no plans: its statistics name plan 0.
        $document = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable
        $stats = $document.tables['rca_query_stats']
        $plans = $document.tables['rca_query_plans']
        $value = { param($Table, $Column, $Row) $values = $Table.columns[$Column]; if ($null -eq $values) { $null } else { $values[$Row] } }
        $keys = [System.Collections.Generic.HashSet[string]]::new()
        $rows = [System.Collections.Generic.List[object]]::new()
        if ($null -ne $plans) {
            for ($i = 0; $i -lt $plans.columns.plan_id.Count; $i++) {
                $key = '{0}/{1}' -f $document.strings[$plans.columns.target[$i]], $plans.columns.plan_id[$i]
                $null = $keys.Add($key)
                $forcing = & $value $plans 'forcing_type' $i
                $change = '{0}|{1}|{2}|{3}|{4}' -f (& $value $plans 'is_forced_plan' $i), $(if ($null -ne $forcing) { $document.strings[$forcing] }), (& $value $plans 'compiles' $i), (& $value $plans 'last_compiled_utc' $i), (& $value $plans 'force_failures' $i)
                $rows.Add([pscustomobject]@{ Key = $key; At = [long]$plans.columns.captured_at_utc[$i]; Change = $change })
            }
        }
        if ($null -ne $stats) {
            for ($i = 0; $i -lt $stats.columns.plan_id.Count; $i++) {
                if ([long]$stats.columns.plan_id[$i] -eq 0) { continue }
                $key = '{0}/{1}' -f $document.strings[$stats.columns.target[$i]], $stats.columns.plan_id[$i]
                $keys.Contains($key) | Should -BeTrue -Because ('the statistics name plan {0}, which has no plan row' -f $key)
            }
        }
        foreach ($group in ($rows | Group-Object -Property Key)) {
            $ordered = @($group.Group | Sort-Object -Property At)
            for ($j = 1; $j -lt $ordered.Count; $j++) {
                $ordered[$j].Change | Should -Not -Be $ordered[$j - 1].Change -Because ('plan {0} is written again unchanged' -f $group.Name)
            }
        }
    }

    It '<Name> keeps the detection tables blind: no scenario ID, run ID, or answer-key string, and program names without their segments' -ForEach $documentFixtures {
        $document = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable
        $violations = foreach ($text in $document.strings) { Get-DetectionStringViolation -Text $text }
        @($violations) | Should -BeNullOrEmpty
        # A sidecar's run IDs are its session's evidence document's: the fixtures' answer keys.
        $keys = @(Get-ChildItem -Path (Join-Path -Path $rcaRoot -ChildPath 'fixtures') -Filter '*.evidence.json' -File | ForEach-Object { Get-Content -LiteralPath $_.FullName -Raw | ConvertFrom-Json -AsHashtable })
        $keyRunIds = @($keys | ForEach-Object { $key = $_; $key.answerKey.tables.rca_answer_key.columns.scenario_run_id | ForEach-Object { $key.answerKey.strings[$_] } })
        foreach ($runId in $keyRunIds) {
            @($document.strings | Where-Object { $_.Contains($runId) }) | Should -BeNullOrEmpty -Because "run ID $runId is the answer key's"
        }
        foreach ($name in $document.tables.Keys) {
            $columns = $document.tables[$name].columns
            foreach ($columnName in @('program_name', 'conflict_holder_program')) {
                if ($columns.Contains($columnName)) {
                    @($columns[$columnName] | Where-Object { $null -ne $_ } | ForEach-Object { $document.strings[$_] } | Sort-Object -Unique) | Should -Be @('ContosoCare.Demo')
                }
            }
        }
    }

    It '<Name> decodes from its parts: complete, in order, with the SHA-256 every part names' -ForEach $documentFixtures {
        $lines = @(Get-Content -LiteralPath $Parts | Where-Object { $_ })
        $pattern = $transportSchema['$defs'][$documentKinds[$Kind].PartLine].pattern
        foreach ($line in $lines) {
            $line.Length | Should -BeLessOrEqual 3400
            $line | Should -MatchExactly $pattern
        }
        $parsed = ConvertFrom-RcaPartLine -Line $lines
        @($parsed.Index | Sort-Object) | Should -Be @(1..$parsed[0].Count)
        @($parsed.Sha256 | Sort-Object -Unique).Count | Should -Be 1
        $decoded = Expand-RcaDocument -Part $parsed
        $decoded.Sha256 | Should -Be $parsed[0].Sha256
        $expected = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json | ConvertTo-Json -Depth 30 -Compress
        ($decoded.Json | ConvertFrom-Json | ConvertTo-Json -Depth 30 -Compress) | Should -BeExactly $expected
        ($decoded.Json | ConvertFrom-Json).documentId | Should -Be $parsed[0].DocumentId
    }
}

Describe 'The Incident RCA contract: transport fixtures (ADR 0031)' {
    It '<Name> validates against transport.schema.json' -ForEach $transportFixtures {
        $schemaErrors = $null
        $valid = Test-Json -Path $Path -SchemaFile $transportSchemaPath -ErrorAction SilentlyContinue -ErrorVariable schemaErrors
        $valid | Should -BeTrue -Because ($schemaErrors | Out-String)
    }

    It 'carries Run all''s sidecars whole: the bundle, its index, the metrics'' pointer, and the next start''s acknowledgements agree' {
        $read = { param($Name) Get-Content -LiteralPath (Join-Path -Path $rcaRoot -ChildPath "fixtures/$Name") -Raw | ConvertFrom-Json }
        $bytes = { param($Name) [System.Text.Encoding]::UTF8.GetByteCount((& $read $Name | ConvertTo-Json -Depth 10 -Compress)) }
        $bundle = & $read 'sidecar-bundle.json'
        $index = & $read 'sidecar-bundle-index.json'
        $pointer = & $read 'metrics-rca-sidecars-member.json'
        $request = & $read 'rca-ack-request.json'
        $result = & $read 'rca-ack-result.json'
        (& $bytes 'sidecar-bundle.json') | Should -BeLessOrEqual 24000
        (& $bytes 'sidecar-bundle-index.json') | Should -BeLessOrEqual 24000
        (& $bytes 'metrics-rca-sidecars-member.json') | Should -BeLessOrEqual 300 -Because 'the pointer comes out of T5''s share of the metrics document'
        # Whole sidecars: every part of every listed document is in the bundles, with the index's SHA-256, and nothing else.
        $lines = @($bundle.parts)
        @($index.documents | Measure-Object -Property parts -Sum).Sum | Should -BeLessOrEqual 64 -Because 'RCA_SIDECAR_FILE takes at most 64 parts'
        foreach ($document in $index.documents) {
            $mine = @($lines | Where-Object { ($_ -split ' ')[2] -eq $document.documentId })
            $mine.Count | Should -Be $document.parts -Because $document.documentId
            @($mine | ForEach-Object { ($_ -split ' ')[4] } | Select-Object -Unique) | Should -Be @($document.sha256)
            @($mine | ForEach-Object { [int](($_ -split ' ')[3] -split '/')[0] } | Sort-Object) | Should -Be @(1..$document.parts)
        }
        @($lines | ForEach-Object { ($_ -split ' ')[2] } | Select-Object -Unique | Sort-Object) | Should -Be @($index.documents.documentId | Sort-Object)
        # An evidence reader takes only lines that start with DBHUBDEMO-RCA and a space: none of these.
        @($lines | Where-Object { $_.StartsWith('DBHUBDEMO-RCA ', [System.StringComparison]::Ordinal) }) | Should -BeNullOrEmpty
        $pointer.documents | Should -Be @($index.documents).Count
        $pointer.index | Should -Match '^[0-9a-f]{32}$'
        @($index.bundles) | Should -Not -Contain $pointer.index -Because 'the index is a version of its own'
        # The next start acknowledges what the history holds: this session's sidecars, and an earlier session's that its
        # acknowledgement still carries (README, Run all's path for the sidecars). It accounts for every ID it was given.
        @($index.documents.documentId | Where-Object { $_ -notin @($request.documents) }) | Should -BeNullOrEmpty
        @(@($result.sent) + @($result.left) | Sort-Object) | Should -Be @($request.documents | Sort-Object)
    }

    It 'routes each acknowledgement to the VM that keeps its sidecar: T1''s VM by its name, T2''s guest through the T2 host, and any other host nowhere' {
        # A default deployment's control settings (ActivityControlHelpers.ps1): sqlVmName sqlvm01, hostVmName archost01 in the
        # nested mode, and t2GuestName from vm/dsc/guest.psd1.
        $settings = @{ sqlVmName = 'sqlvm01'; hostVmName = 'archost01'; t2GuestName = (Import-PowerShellDataFile -LiteralPath (Join-Path -Path $repoRoot -ChildPath 'vm/dsc/guest.psd1')).Name }
        # The host segment is the runner's machine name as the evidence's producer.host carries it (Hosts.Normalize).
        $normalize = { param([string] $Name) ($Name.ToLowerInvariant() -replace '[^a-z0-9]+', '-').Trim('-') }
        $vmFor = {
            param([string] $DocumentId)
            $segment = [regex]::Match($DocumentId, '^[0-9]{8}T[0-9]{6}Z-(?<segment>[a-z0-9]+(?:-[a-z0-9]+)*)-[0-9]{4}-sidecar$').Groups['segment'].Value
            if ($segment -eq (& $normalize $settings.sqlVmName)) { return $settings.sqlVmName }
            if ($segment -eq (& $normalize $settings.t2GuestName)) { return $settings.hostVmName }
            return $null
        }
        $read = { param($Name) Get-Content -LiteralPath (Join-Path -Path $rcaRoot -ChildPath "fixtures/$Name") -Raw | ConvertFrom-Json }
        $request = & $read 'rca-ack-request.json'
        $result = & $read 'rca-ack-result.json'
        $vms = @($request.documents | ForEach-Object { & $vmFor $_ })
        $vms | Should -Contain $settings.hostVmName -Because 'the fixtures carry a sidecar of T2''s guest, whose Run Commands go to the T2 host'
        $vms | Should -Contain $settings.sqlVmName
        foreach ($id in @($result.sent)) { & $vmFor $id | Should -Not -BeNullOrEmpty -Because "$id is sent only to the VM that keeps it" }
        & $vmFor '20261119T143000Z-oldsql02-0001-sidecar' | Should -BeNullOrEmpty -Because 'a host no VM has goes in left, never elsewhere'
        $readme = Get-Content -LiteralPath (Join-Path -Path $rcaRoot -ChildPath 'README.md') -Raw
        $readme | Should -Match ([regex]::Escape('The normalized `t2GuestName` is T2''s runner, whose Run Commands go to `hostVmName`'))
        $readme | Should -Match ([regex]::Escape('Only the mapped VM''s answer counts.'))
    }

    It 'acknowledges per VM in the start''s sidecar step, leaves the rest to the session''s next export, and only ever moves an ID from left to sent' {
        # T2c's option 2 (2026-11-23): a held T2 host keeps neither sqlvm01's acknowledgements nor the start from their time,
        # and what the start leaves isn't lost until the next session. The README and the schema say the same.
        $readme = Get-Content -LiteralPath (Join-Path -Path $rcaRoot -ChildPath 'README.md') -Raw
        $runAll = [regex]::Match($readme, '(?s)### Run all''s path for the sidecars.*?(?=\r?\n### )').Value
        $runAll | Should -Not -BeNullOrEmpty
        $runAll | Should -Not -Match 'Invoke-DbHubRcaEarlier' -Because 'the start acknowledges in its sidecar step, per VM, not in its step for the earlier sessions'' evidence'
        $runAll | Should -Match ([regex]::Escape('the T2 host last, with what''s left of the bound'))
        $runAll | Should -Match ([regex]::Escape('the session''s next export that reaches that VM sends'))
        $runAll | Should -Match ([regex]::Escape('only by moving IDs from `left` to `sent`'))
        $runAll | Should -Match ([regex]::Escape('the stopped status''s `rcaAcks` is final'))
        # The control notebook settles at every read of the status (_settle_rca_acks), so an acknowledgement goes after the
        # export that sent its last ID: the start's, a re-check's, or the stop's (Final tests' S13.1 question, 2026-11-24).
        $runAll | Should -Match ([regex]::Escape('at every read of the session''s status, the control notebook deletes each `-runall-` acknowledgement whose every `written` or `already` ID the status''s `rcaAcks` lists as sent'))
        $runAll | Should -Match ([regex]::Escape('the start''s result, a re-check''s that sent the rest, or the stopped status''s'))
        $runAll | Should -Not -Match ([regex]::Escape('once the start that carried it lists every'))
        $defs = $transportSchema['$defs']
        foreach ($name in 'ackRequest', 'ackResult') {
            $defs[$name]['description'] | Should -Not -Match 'step for the earlier sessions' -Because $name
        }
        $defs['ackRequest']['description'] | Should -Match ([regex]::Escape('the session''s next export that reaches the VM'))
        $defs['ackResult']['description'] | Should -Match ([regex]::Escape('only moving IDs from left to sent'))
        $defs['ackResult']['description'] | Should -Match ([regex]::Escape('the stopped status''s is final'))
    }

    It 'anchors every pattern of the sidecar''s kinds with (?![\s\S]), never $, which lets a trailing line feed through in .NET and Python' {
        $defs = $transportSchema['$defs']
        $sidecarDefs = 'sidecarSessionId', 'sidecarId', 'sidecarPartLine', 'sidecarRef', 'sidecarIndex', 'sidecarParameter', 'sidecarFile', 'ack', 'sidecarBundle', 'sidecarBundleIndex', 'sidecarPointer', 'ackRequest', 'ackResult'
        $patterns = [System.Collections.Generic.List[string]]::new()
        $refs = [System.Collections.Generic.List[string]]::new()
        $walk = {
            param($Node)
            if ($Node -is [System.Collections.IDictionary]) {
                foreach ($key in $Node.Keys) {
                    if ($key -eq 'pattern') { $patterns.Add([string]$Node[$key]) }
                    elseif ($key -eq '$ref') { $refs.Add([string]$Node[$key]) }
                    else { & $walk $Node[$key] }
                }
            }
            elseif ($Node -is [System.Collections.IList]) {
                foreach ($item in $Node) { & $walk $item }
            }
        }
        foreach ($name in $sidecarDefs) {
            $defs.ContainsKey($name) | Should -BeTrue -Because $name
            & $walk $defs[$name]
        }
        $patterns.Count | Should -BeGreaterOrEqual 8
        @($patterns | Where-Object { -not $_.EndsWith('(?![\s\S])', [System.StringComparison]::Ordinal) }) | Should -BeNullOrEmpty
        # The sidecar's kinds refer only to their own definitions and the statuses, never to the evidence's, which keep $.
        $own = @($sidecarDefs | ForEach-Object { '#/$defs/' + $_ }) + '#/$defs/status'
        @($refs | Where-Object { $_ -notin $own }) | Should -BeNullOrEmpty
    }

    It 'refuses a trailing line feed in <Kind>''s <Field>' -ForEach @(
        @{ Kind = 'ContosoCare.RcaSidecarBundle'; Field = 'bundle line'; Fixture = 'sidecar-bundle.json'; Mutate = { param($Document) $Document['parts'][0] += "`n" } }
        @{ Kind = 'ContosoCare.RcaSidecarBundleIndex'; Field = 'documentId'; Fixture = 'sidecar-bundle-index.json'; Mutate = { param($Document) $Document['documents'][0]['documentId'] += "`n" } }
        @{ Kind = 'ContosoCare.RcaSidecarPointer'; Field = 'index'; Fixture = 'metrics-rca-sidecars-member.json'; Mutate = { param($Document) $Document['index'] += "`n" } }
        @{ Kind = 'ContosoCare.RcaAckRequest'; Field = 'rcaAcks document'; Fixture = 'rca-ack-request.json'; Mutate = { param($Document) $Document['documents'][0] += "`n" } }
        @{ Kind = 'ContosoCare.RcaAckResult'; Field = 'sent ID'; Fixture = 'rca-ack-result.json'; Mutate = { param($Document) $Document['sent'][0] += "`n" } }
    ) {
        $document = Get-Content -LiteralPath (Join-Path -Path $rcaRoot -ChildPath "fixtures/$Fixture") -Raw | ConvertFrom-Json -AsHashtable
        $document['kind'] | Should -Be $Kind
        Test-Json -Json ($document | ConvertTo-Json -Depth 10 -Compress) -SchemaFile $transportSchemaPath | Should -BeTrue
        & $Mutate $document
        Test-Json -Json ($document | ConvertTo-Json -Depth 10 -Compress) -SchemaFile $transportSchemaPath -ErrorAction SilentlyContinue | Should -BeFalse
    }

    It 'counts the sidecar pointer''s 300 bytes as written, Windows PowerShell 5.1''s escapes included, and fits its worst case by shortening its message' {
        $pointer = $transportSchema['$defs'].sidecarPointer
        $pointer.description | Should -Match '300 bytes as written'
        $pointer.description | Should -Match ([regex]::Escape('\u0027'))
        # What Windows PowerShell 5.1's ConvertTo-Json (JavaScriptSerializer) writes for these characters.
        $asWritten = { param([string] $Json) $Json.Replace('''', '\u0027').Replace('<', '\u003c').Replace('>', '\u003e').Replace('&', '\u0026') }
        $bytes = { param($Member) [System.Text.Encoding]::UTF8.GetByteCount((& $asWritten ($Member | ConvertTo-Json -Depth 5 -Compress))) }
        $worst = [ordered]@{ kind = 'ContosoCare.RcaSidecarPointer'; version = 1; index = ('f' * 32); documents = 64; status = 'Manual action required'; message = '' }
        (& $bytes $worst) | Should -BeLessOrEqual 157 -Because 'the README and the schema say the rest takes at most 157 bytes'
        # A message the schema allows passes 300 bytes as written: 120 apostrophes.
        $worst.message = '''' * $pointer.properties.message.maxLength
        (& $bytes $worst) | Should -BeGreaterThan 300
        while ((& $bytes $worst) -gt 300) { $worst.message = $worst.message.Substring(0, [int][System.Math]::Floor($worst.message.Length / 2)) }
        Test-Json -Json ($worst | ConvertTo-Json -Compress) -SchemaFile $transportSchemaPath | Should -BeTrue
        (& $bytes (Get-Content -LiteralPath (Join-Path -Path $rcaRoot -ChildPath 'fixtures/metrics-rca-sidecars-member.json') -Raw | ConvertFrom-Json)) | Should -BeLessOrEqual 300
    }
    It 'keeps a bundle within 24,000 bytes and the bundle index within 4,000' {
        [System.Text.Encoding]::UTF8.GetByteCount((Get-Content -LiteralPath (Join-Path -Path $rcaRoot -ChildPath 'fixtures/metrics-bundle.json') -Raw | ConvertFrom-Json | ConvertTo-Json -Depth 10 -Compress)) | Should -BeLessOrEqual 24000
        [System.Text.Encoding]::UTF8.GetByteCount((Get-Content -LiteralPath (Join-Path -Path $rcaRoot -ChildPath 'fixtures/metrics-rca-member.json') -Raw | ConvertFrom-Json | ConvertTo-Json -Depth 10 -Compress)) | Should -BeLessOrEqual 4000
    }

    It 'passes RCA_EVIDENCE every part of both documents, as the index lists them' {
        $parameter = Get-Content -LiteralPath (Join-Path -Path $rcaRoot -ChildPath 'fixtures/rca-evidence.parameter.json') -Raw | ConvertFrom-Json
        $allParts = @(Get-ChildItem -Path (Join-Path -Path $rcaRoot -ChildPath 'fixtures') -Filter '*.parts.txt' -File | ForEach-Object { Get-Content -LiteralPath $_.FullName } | Where-Object { $_ })
        @($parameter.parts | Sort-Object) | Should -Be @($allParts | Sort-Object)
        $index = Get-Content -LiteralPath (Join-Path -Path $rcaRoot -ChildPath 'fixtures/export-index.json') -Raw | ConvertFrom-Json
        ($index.documents | Measure-Object -Property parts -Sum).Sum | Should -Be $allParts.Count
    }

    It 'names RCA_EVIDENCE_FILE only inside the lakehouse inbox, and fits a full session in what the notebook reads' {
        $pattern = $transportSchema['$defs'].evidenceFile.pattern
        foreach ($good in @('Files/rca/inbox/00000000-0000-0000-0000-000000000000-run20261120T172000Z.json', 'Files/rca/inbox/s1.json')) { $good | Should -Match $pattern }
        foreach ($bad in @('Files/rca/inbox/../secrets.json', '/Files/rca/inbox/s1.json', 'Tables/rca_sessions/s1.json', 'Files/rca/inbox/s1.txt', 'Files/rca/inbox/sub/s1.json', 'Files/rca/inbox/.json')) { $bad | Should -Not -Match $pattern }
        # 64 part lines of 3,400 characters with their JSON quoting: under the 262,144 bytes the notebook passes to notebookutils.fs.head.
        $full = [ordered]@{ kind = 'ContosoCare.RcaEvidenceParts'; version = 1; sessionId = 's1'; parts = @(1..64 | ForEach-Object { 'x' * 3400 }); status = 'Pass'; message = 'm' * 500 }
        [System.Text.Encoding]::UTF8.GetByteCount(($full | ConvertTo-Json -Compress)) | Should -BeLessThan 262144
        $transportSchema['$defs'].evidenceFile.description | Should -Match 'max_bytes 262144'
    }

    It 'keeps the sidecar''s transport apart from the evidence document''s: its part lines, IDs, and index never match the evidence''s' {
        $defs = $transportSchema['$defs']
        $slice = 'H4sIAAAAAAAA'
        $sha = 'a' * 64
        $evidenceLine = 'DBHUBDEMO-RCA 1 20261120T165000Z-sqlvm01-0001 1/1 {0} {1}' -f $sha, $slice
        $sidecarLine = 'DBHUBDEMO-RCAS 1 20261120T165000Z-sqlvm01-0001-sidecar 1/1 {0} {1}' -f $sha, $slice
        $evidenceLine | Should -MatchExactly $defs.partLine.pattern
        $sidecarLine | Should -MatchExactly $defs.sidecarPartLine.pattern
        $sidecarLine | Should -Not -Match $defs.partLine.pattern
        $evidenceLine | Should -Not -Match $defs.sidecarPartLine.pattern
        # Today's scripts and runbook take a runner's line only when it starts with the evidence document's markers and a space.
        foreach ($marker in 'DBHUBDEMO-RCA ', 'DBHUBDEMO-RCA-INDEX ') {
            foreach ($line in $sidecarLine, 'DBHUBDEMO-RCAS-INDEX {}') { $line.StartsWith($marker, [System.StringComparison]::Ordinal) | Should -BeFalse }
        }
        '20261120T165000Z-sqlvm01-0001-sidecar' | Should -Not -Match $defs.documentRef.properties.documentId.pattern
        '20261120T165000Z-sqlvm01-0001' | Should -Not -Match $defs.sidecarId.pattern
        # A sidecar's file stays in the same inbox, with its own name, kind, and parameter: sidecar-<UTC>, which the day-old
        # sweep of evidence files never matches (the notebook's staging rule, acde5510).
        foreach ($path in 'Files/rca/inbox/sidecar-20261121T102531Z.json', 'Files/rca/inbox/sidecar-20261121T102531Z-stop.json') {
            $path | Should -MatchExactly $defs.sidecarFile.pattern
            $path | Should -MatchExactly $defs.evidenceFile.pattern
        }
        foreach ($path in 'Files/rca/inbox/rca-20261121T102531Z.json', 'Files/rca/inbox/sidecar-latest.json', 'Files/rca/inbox/sidecar-20261121T102531Z.json.tmp', 'Files/rca/acks/sidecar-20261121T102531Z.json') {
            $path | Should -Not -MatchExactly $defs.sidecarFile.pattern
        }
        $defs.sidecarParameter.properties.kind.const | Should -Be 'ContosoCare.RcaSidecarParts'
    }

    It 'passes RCA_SIDECAR_FILE every part of the sidecars the index lists, and the acknowledgement names each by ID' {
        $fixtureRoot = Join-Path -Path $rcaRoot -ChildPath 'fixtures'
        $parameter = Get-Content -LiteralPath (Join-Path -Path $fixtureRoot -ChildPath 'rca-sidecar.parameter.json') -Raw | ConvertFrom-Json
        $allParts = @(Get-ChildItem -Path $fixtureRoot -Filter '*.sidecar-parts.txt' -File | ForEach-Object { Get-Content -LiteralPath $_.FullName } | Where-Object { $_ })
        @($parameter.parts | Sort-Object) | Should -Be @($allParts | Sort-Object)
        # The evidence document's RCA_EVIDENCE never holds a sidecar's part.
        @((Get-Content -LiteralPath (Join-Path -Path $fixtureRoot -ChildPath 'rca-evidence.parameter.json') -Raw | ConvertFrom-Json).parts | Where-Object { $_.StartsWith('DBHUBDEMO-RCAS ', [System.StringComparison]::Ordinal) }) | Should -BeNullOrEmpty
        $sidecars = @(Get-ChildItem -Path $fixtureRoot -Filter '*.sidecar.json' -File | ForEach-Object { (Get-Content -LiteralPath $_.FullName -Raw | ConvertFrom-Json).documentId } | Sort-Object)
        $index = Get-Content -LiteralPath (Join-Path -Path $fixtureRoot -ChildPath 'sidecar-index.json') -Raw | ConvertFrom-Json
        @($index.documents.documentId | Sort-Object) | Should -Be $sidecars
        ($index.documents | Measure-Object -Property parts -Sum).Sum | Should -Be $allParts.Count
        $index.page | Should -BeLessOrEqual $index.pages
        # Every line of the index fits what a Run Command keeps.
        ('DBHUBDEMO-RCAS-INDEX ' + ($index | ConvertTo-Json -Depth 10 -Compress)).Length | Should -BeLessOrEqual 3400
        $ack = Get-Content -LiteralPath (Join-Path -Path $fixtureRoot -ChildPath 'rca-ack.json') -Raw | ConvertFrom-Json
        @($ack.documents.documentId | Sort-Object) | Should -Be $sidecars
        foreach ($document in $ack.documents) {
            if ($document.status -eq 'skipped') { $document.reason | Should -Not -BeNullOrEmpty -Because $document.documentId }
        }
    }
}

Describe 'The Incident RCA contract: blind detection (ADR 0031)' {
    It 'lets detection read every detection table and none of the answer key' {
        foreach ($table in $detectionTables) { $table.model | Should -BeIn $blind.detectionMayRead.modelTables }
        foreach ($table in $answerKeyTables) {
            $table.model | Should -BeIn $blind.answerKey.modelTables
            $table.model | Should -Not -BeIn $blind.detectionMayRead.modelTables
        }
        foreach ($name in $blind.answerKey.modelTables) { $name | Should -Not -BeIn $blind.detectionMayRead.modelTables }
        foreach ($analysis in $blind.answerKey.telemetryAnalyses) { $analysis | Should -Not -BeIn $blind.detectionMayRead.telemetryAnalyses }
    }

    It 'finds no answer-key name or scenario ID in detection code, wherever it exists yet' {
        $files = [System.Collections.Generic.List[System.IO.FileInfo]]::new()
        $appRoot = Join-Path -Path $repoRoot -ChildPath 'fabric/app/src/rca'
        if (Test-Path -LiteralPath $appRoot) {
            Get-ChildItem -LiteralPath $appRoot -Recurse -File -Include '*.ts', '*.tsx' |
                Where-Object { $_.Name -notmatch '\.test\.tsx?$' -and $_.FullName -notmatch '[\\/]testdata[\\/]' } |
                ForEach-Object { $files.Add($_) }
        }
        # The observer's code and the sidecar's readers and store (blind-detection.json, detectionCode.runner); a folder a
        # builder hasn't created yet has nothing to scan.
        foreach ($pattern in @($blind.detectionCode.runner.include)) {
            $observerRoot = Join-Path -Path $repoRoot -ChildPath ($pattern -split '/\*\*/')[0]
            if (Test-Path -LiteralPath $observerRoot) {
                Get-ChildItem -LiteralPath $observerRoot -Recurse -File -Filter '*.cs' | ForEach-Object { $files.Add($_) }
            }
        }
        $violations = foreach ($file in $files) {
            $relative = $file.FullName.Substring($repoRoot.Length + 1).Replace('\', '/')
            $text = [System.IO.File]::ReadAllText($file.FullName)
            foreach ($identifier in $blind.forbiddenInDetectionCode.identifiers) {
                $allowed = @($blind.detectionCode.exceptions | Where-Object { $_.identifier -eq $identifier -and $relative -in $_.files })
                if ($text.Contains($identifier) -and $allowed.Count -eq 0) { '{0}: {1}' -f $relative, $identifier }
            }
            foreach ($hit in (Get-DetectionStringViolation -Text $text)) { '{0}: {1}' -f $relative, $hit }
        }
        @($violations) | Should -BeNullOrEmpty
    }

    It 'lets the list of the runner''s own statements name exactly the forbidden names those statements use, and only in that file (What the capture leaves out, 3)' {
        $list = 'workload-generator/src/ContosoCare.Workload/Rca/QueryStore/HarnessStatements.cs'
        $harnessCode = 'Sql/DemoDatabase.cs', 'Sql/SqlScripts.cs', 'Cli/CommandLine.cs'
        # The SQL the runner's harness code sends as text: Text("...") and CommandText = "...", raw string literals included.
        $literal = '(?:Text\(|CommandText\s*=)\s*(?:"""(?<raw>[\s\S]*?)"""|"(?<plain>(?:[^"\\]|\\.)*)")'
        $statements = foreach ($file in $harnessCode) {
            $source = [System.IO.File]::ReadAllText((Join-Path -Path $repoRoot -ChildPath ('workload-generator/src/ContosoCare.Workload/' + $file)))
            foreach ($match in [regex]::Matches($source, $literal)) { $match.Groups['raw'].Value + $match.Groups['plain'].Value }
        }
        @($statements).Count | Should -BeGreaterThan 8
        $named = @($blind.forbiddenInDetectionCode.identifiers | Where-Object { $identifier = $_; @($statements | Where-Object { $_.Contains($identifier) }).Count -gt 0 })
        $excepted = @($blind.detectionCode.exceptions | Where-Object { $list -in $_.files } | ForEach-Object { $_.identifier })
        @($excepted | Sort-Object) | Should -Be @($named | Sort-Object) -Because 'the list holds every such statement, and nothing else may name what blind-detection.json forbids'
        # Those names are excepted in that one file only, and the list's exceptions name no other file.
        foreach ($exception in @($blind.detectionCode.exceptions | Where-Object { $_.identifier -in $named -or $list -in $_.files })) {
            @($exception.files) | Should -Be @($list) -Because ('{0} may be named only in the list of the runner''s own statements' -f $exception.identifier)
        }
    }

    It 'scans every folder of the runner''s RCA code for answer-key names, or says why one is exempt' {
        # A new folder (the sidecar's store, 2026-11-23) must join blind-detection.json's runner include, or this list.
        $exempt = @{
            AnswerKey = 'it records the answer key, which only the evaluation reads'
            Export    = 'it packs the answer key apart from the evidence; its Reducer.cs is scanned by name (RcaBlindTests)'
            Store     = 'it keeps the answer key''s file beside the evidence, unread by detection'
        }
        $rcaCode = Join-Path -Path $repoRoot -ChildPath 'workload-generator/src/ContosoCare.Workload/Rca'
        $scanned = @($blind.detectionCode.runner.include | ForEach-Object { ($_ -split '/\*\*/')[0] })
        foreach ($folder in Get-ChildItem -LiteralPath $rcaCode -Directory) {
            $relative = 'workload-generator/src/ContosoCare.Workload/Rca/' + $folder.Name
            ($relative -in $scanned -or $exempt.ContainsKey($folder.Name)) | Should -BeTrue -Because ('{0} holds RCA code that the blind-detection guard neither scans nor exempts' -f $relative)
        }
        foreach ($pattern in $scanned) {
            $pattern | Should -Match '^workload-generator/src/ContosoCare\.Workload/Rca/[A-Za-z]+$'
        }
    }

    It 'keeps the capture catalog off the answer key: no scenario ID, and nothing the workload reports about itself' {
        foreach ($file in Get-ChildItem -Path (Join-Path -Path $rcaRoot -ChildPath 'capture') -Filter '*.sql' -File) {
            $text = [System.IO.File]::ReadAllText($file.FullName)
            @(Get-DetectionStringViolation -Text $text) | Should -BeNullOrEmpty -Because $file.Name
            foreach ($identifier in @('scenario_runs', 'scenario_run_events', 'fn_scenario_catalog', 'usp_run_event', 'usp_scenario_', 'SESSION_PLAN')) {
                $text.Contains($identifier) | Should -BeFalse -Because "$($file.Name) names $identifier"
            }
        }
    }

    It 'names no retired workload module in the fixtures, the app''s source, or the runner''s RCA tests (ADR 0031, decision 6)' {
        # The workload's modules have realistic names since 2026-11-23. A branch from before that adds a fixture or a test
        # with an earlier name: ./tests/Update-RcaFixtures.ps1 -RenameWorkloadModules -Path <its files> renames them and
        # writes the fixtures' part lines again. Names match in any case, as SQL Server's do.
        $retired = @('usp_scenario_', 'fn_locking_hot_rows', 'fn_chain_rows', 'fn_idle_rows', 'usp_io_scratch_grow', 'usp_visit_summary_lookup')
        $files = @(
            Get-ChildItem -LiteralPath (Join-Path -Path $rcaRoot -ChildPath 'fixtures') -File -Filter '*.json'
            $appSource = Join-Path -Path $repoRoot -ChildPath 'fabric/app/src'
            if (Test-Path -LiteralPath $appSource) { Get-ChildItem -LiteralPath $appSource -Recurse -File }
            $runnerTests = Join-Path -Path $repoRoot -ChildPath 'workload-generator/tests/ContosoCare.Workload.Tests'
            if (Test-Path -LiteralPath $runnerTests) { Get-ChildItem -LiteralPath $runnerTests -File -Filter 'Rca*.cs' }
        )
        $files.Count | Should -BeGreaterThan 0
        $found = foreach ($file in $files) {
            $text = [System.IO.File]::ReadAllText($file.FullName)
            foreach ($name in $retired) {
                if ($text.IndexOf($name, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) { '{0}: {1}' -f $file.FullName.Substring($repoRoot.Length + 1).Replace('\', '/'), $name }
            }
        }
        $found | Should -BeNullOrEmpty -Because 'the workload has realistic module names since 2026-11-23: run ./tests/Update-RcaFixtures.ps1 -RenameWorkloadModules -Path with the files it names'
    }
}

Describe 'The Incident RCA contract: the capture catalog (ADR 0031)' {
    BeforeAll {
        $blocks = foreach ($file in Get-ChildItem -Path (Join-Path -Path $rcaRoot -ChildPath 'capture') -Filter '*.sql' -File) {
            foreach ($match in [regex]::Matches([System.IO.File]::ReadAllText($file.FullName), '(?m)^-- name: (RCA-[A-Z]+-[0-9]{2})\r?$')) { $match.Groups[1].Value }
        }
        $captureReadme = [System.IO.File]::ReadAllText((Join-Path -Path $rcaRoot -ChildPath 'capture/README.md'))
    }

    It 'names 44 blocks, each once: RCA-SQL-01 to 16, RCA-AZ-01 to 05, RCA-XE-00 to 05, RCA-PG-01 to 17' {
        $expected = @(1..16 | ForEach-Object { 'RCA-SQL-{0:d2}' -f $_ }) + @(1..5 | ForEach-Object { 'RCA-AZ-{0:d2}' -f $_ }) + @(0..5 | ForEach-Object { 'RCA-XE-{0:d2}' -f $_ }) + @(1..17 | ForEach-Object { 'RCA-PG-{0:d2}' -f $_ })
        @($blocks | Sort-Object) | Should -Be @($expected | Sort-Object)
    }

    It 'lists every block in capture/README.md, each row with its documentation' {
        $blocks.Count | Should -Be 44
        $rows = @($captureReadme -split "`n" | Where-Object { $_ -match '^\| RCA-' })
        foreach ($block in $blocks) {
            $family, $number = $block -replace '^RCA-', '' -split '-'
            $row = $rows | Where-Object { $_ -match ('^\| RCA-{0}-([0-9, ]+)\|' -f $family) -and ($Matches[1] -split ',\s*' | ForEach-Object { '{0:d2}' -f [int]$_ }) -contains $number }
            $row | Should -Not -BeNullOrEmpty -Because "$block has a row"
            $row | Should -Match 'https://(learn\.microsoft\.com|www\.postgresql\.org/docs/18)/' -Because "$block cites its documentation"
        }
    }

    It 'names only capture IDs that exist in history-tables.json' {
        foreach ($table in $tables.tables) {
            foreach ($id in $table.captureIds) { $id | Should -BeIn $blocks -Because $table.name }
        }
    }

    It 'leaves out only the capture''s own statements and the harness''s, by fixed rules that never read the answer key' {
        $catalog = @{}
        foreach ($file in Get-ChildItem -Path (Join-Path -Path $rcaRoot -ChildPath 'capture') -Filter '*.sql' -File) {
            $text = [System.IO.File]::ReadAllText($file.FullName) -replace "`r`n", "`n"
            foreach ($match in [regex]::Matches($text, '(?ms)^-- name: (RCA-[A-Z]+-[0-9]{2})\n(.*?)(?=^-- name: |\z)')) { $catalog[$match.Groups[1].Value] = $match.Groups[2].Value }
        }
        foreach ($id in $catalog.Keys) {
            $catalog[$id] | Should -Not -Match '@leave_out|blind-detection' -Because "$id takes nothing from the answer key"
        }
        # SQL Server: the observer's marker, and the modules the demo marks as its harness.
        foreach ($id in 'RCA-SQL-10', 'RCA-SQL-14') {
            $catalog[$id] | Should -Match ([regex]::Escape("qt.query_sql_text NOT LIKE N'%dbhubdemo:rca-observer%'")) -Because $id
            $catalog[$id] | Should -Match ([regex]::Escape("ep.name = N'dbhubdemo.role'")) -Because $id
            $catalog[$id] | Should -Match ([regex]::Escape("= N'harness'")) -Because $id
        }
        # PostgreSQL: the observer's search_path and marker, and the harness's functions and tables from RCA-PG-16.
        $catalog['RCA-PG-14'] | Should -Match ([regex]::Escape("COALESCE(q.search_path, '') NOT LIKE '%dbhubdemo_rca_observer%'"))
        $catalog['RCA-PG-14'] | Should -Match ([regex]::Escape("q.query_sql_text NOT LIKE '%dbhubdemo:rca-observer%'"))
        $catalog['RCA-PG-14'] | Should -Match '(?s)\$3::text\[\].*\$4::text\[\].*\$5::text\[\]'
        $catalog['RCA-PG-16'] | Should -Match ([regex]::Escape("obj_description(p.oid, 'pg_proc') = 'dbhubdemo:harness'"))
        # Nothing else: no schema, no statement on a system view, no service account is left out.
        foreach ($id in 'RCA-SQL-10', 'RCA-SQL-14', 'RCA-PG-14', 'RCA-PG-15') {
            $catalog[$id] | Should -Not -Match "schema_id|nspname = |is_system_query|sys\.dm\[_\]|pg_stat_\|" -Because $id
        }
        foreach ($object in $blind.answerKey.databaseObjects) {
            foreach ($id in $catalog.Keys) { $catalog[$id].Contains($object.Split('.')[-1]) | Should -BeFalse -Because "$id names $object" }
        }
    }

    It 'marks every statement the observer runs, so Query Store''s readers leave the capture''s own out' {
        $unmarked = foreach ($file in Get-ChildItem -Path (Join-Path -Path $rcaRoot -ChildPath 'capture') -Filter '*.sql' -File) {
            $id = ''
            $atStart = $true
            foreach ($line in ([System.IO.File]::ReadAllText($file.FullName) -replace "`r`n", "`n") -split "`n") {
                if ($line -match '^-- name: (RCA-[A-Z]+-[0-9]{2})') {
                    $id = $Matches[1]
                    $atStart = $true
                    continue
                }
                if (-not $id -or $line.Trim() -eq '' -or $line.TrimStart().StartsWith('--')) { continue }
                # A statement that reads starts at the line's start with SELECT or WITH, or reads in an IF's condition.
                if ($atStart -and $line -match '^(SELECT|WITH|IF)\b' -and -not $line.Contains('/* dbhubdemo:rca-observer */')) { '{0}: {1}' -f $id, $line }
                $atStart = $line.TrimEnd().EndsWith(';')
            }
        }
        @($unmarked) | Should -BeNullOrEmpty
    }

    It 'leaves out on T1 to T3 the observer''s statements from before its marker by their text, as T4''s catalog rule does there' {
        # The first read after an update looks back 2 hours, into windows where the release's runner sent its catalog
        # unmarked; T1's Query Store kept RCA-XE-00's join form there, at about 30 s of CPU a run (fc, 2026-11-23).
        $readme = [System.IO.File]::ReadAllText((Join-Path -Path $rcaRoot -ChildPath 'README.md'))
        $rule = [regex]::Match($readme, '(?m)^   - \*\*The observer before 2026-11-23, on T1 to T3:\*\*.*$').Value
        $rule | Should -Not -BeNullOrEmpty -Because 'item 1 says how T1 to T3 leave out the observer''s unmarked statements'
        $sent = [regex]::Match($rule, 'SQL Server blocks that runner sends \(([^)]*)\)').Groups[1].Value
        $sent | Should -Be 'RCA-SQL-01, 02, 09, and 12, RCA-AZ-01, and RCA-XE-00 to 05'
        foreach ($id in 'RCA-SQL-01', 'RCA-SQL-02', 'RCA-SQL-09', 'RCA-SQL-12', 'RCA-AZ-01', 'RCA-XE-00', 'RCA-XE-01', 'RCA-XE-02', 'RCA-XE-03', 'RCA-XE-04', 'RCA-XE-05') {
            $id | Should -BeIn $blocks -Because 'the rule matches the earlier forms of blocks today''s catalog still has'
        }
        $rule | Should -Match ([regex]::Escape('edd01c86''s join to `sys.dm_xe_objects`'))
        $rule | Should -Match ([regex]::Escape('f16b9cb9''s form, which the release of 2026-11-24 sends: today''s block without its marker'))
        $rule | Should -Match 'Item 3 matches them too, by their normalized text, which drops comments'
        $readme | Should -Match ([regex]::Escape('the observer''s own SQL Server statements as it sent them before its marker'))
        $adr = [System.IO.File]::ReadAllText((Join-Path -Path $repoRoot -ChildPath 'docs/adr/0031-incident-rca.md'))
        $adr | Should -Match ([regex]::Escape('on SQL Server, a marker in each catalog statement''s text, and, for the first update''s look-back, the earlier runner''s statements without it'))
    }

    It 'says T4''s windows run from the server''s start, not the quarter hours, and that a window keeps its own search_path (L0c)' {
        # Live on fc (2026-11-23): T4 started at 02:40:15.8 UTC and its windows began at 02:55:16, 03:10:16, and 03:25:17; and
        # a query on the default path in one window and on the observer's in the next had a row in each.
        $readme = [System.IO.File]::ReadAllText((Join-Path -Path $rcaRoot -ChildPath 'README.md'))
        $readme | Should -Not -Match 'which the live check L0c measures' -Because 'L0c has measured it'
        $readme | Should -Match ([regex]::Escape('Query Store keeps each window''s own `search_path`'))
        $readme | Should -Match ([regex]::Escape('One query on both paths in one window, as in an update''s own window, wasn''t measured'))
        $readme | Should -Match ([regex]::Escape('T4''s windows don''t end on the quarter hours: they run from the server''s start (`pg_postmaster_start_time()`), and a stop and start moves them'))
        $readme | Should -Match ([regex]::Escape('That changes only when a read comes, never what it takes, which follows the intervals'' own times'))
    }

    It 'reports a restart while the observer runs as a stop, from its next read, and takes each interval once' {
        # Moved into this release after the review of A2's a9c3c5e1 (2026-11-24): maintenance or a scale restarts T4 between
        # two reads, and the window it held in memory is lost, as at a demo stop. As A2's b1187ff4 builds it: where the range
        # starts, how each interval is taken once, the start's 2-second tolerance, and the first restart's split.
        $readme = [System.IO.File]::ReadAllText((Join-Path -Path $rcaRoot -ChildPath 'README.md'))
        $pending = [regex]::Match($readme, '(?s)### Pending publication.*?(?=\r?\n### )').Value
        $pending | Should -Not -BeNullOrEmpty
        $pending | Should -Match ([regex]::Escape('- **A restart while the observer runs**'))
        $pending | Should -Match ([regex]::Escape('closes what the observation hadn''t settled of the old lifetime as a pending range of its span. Its session is the span''s'))
        $pending | Should -Match ([regex]::Escape('runs from what had settled when a read last found T4''s start to the new start, with the earlier start, and the new one as its split'))
        $pending | Should -Match ([regex]::Escape('unless a read since couldn''t read T4''s start'))
        $pending | Should -Match ([regex]::Escape('not the read that closed it, splits the range as at a stop, into the observation''s own sidecar with `backfill` true'))
        $pending | Should -Match ([regex]::Escape('the window T4 held in memory is "Lost when T4 stopped"'))
        $pending | Should -Match ([regex]::Escape('what the observation had written of the range''s intervals goes with the range, so its backfill writes a row again only when it changed'))
        $pending | Should -Match ([regex]::Escape('the observation''s own reads go on from the new start, and leave to the range an old-lifetime window that ends after the start'))
        # Taken once only while the observation runs; after it ends, the next observer's backfill writes them again.
        $pending | Should -Match ([regex]::Escape('**Each interval is taken once,** while the observation runs until the range is decided'))
        $pending | Should -Match ([regex]::Escape('If the observation ends first, the next observer''s backfill reads the range into the span''s sidecar'))
        $pending | Should -Match ([regex]::Escape('as for the range an observation keeps at its end: the latest read wins'))
        # Nothing to tell: no range and no gap.
        $pending | Should -Match ([regex]::Escape('when there''s nothing to tell, with no gap either: Query Store recorded nothing in the old lifetime'))
        $pending | Should -Match ([regex]::Escape('or no span is open'))
        $pending | Should -Match ([regex]::Escape('or at its next read for a range that a restart closed while it ran'))
        # Several restarts in one range: the first a backfill reading the range finds is where it splits, and stays so.
        $pending | Should -Match ([regex]::Escape('A range splits at the first start of T4''s after its own that a backfill reading the range finds, which the range keeps, so a later restart before the range is decided doesn''t move the split'))
        $pending | Should -Match ([regex]::Escape('A backfill whose read fails with nothing read keeps no start'))
        # The range every observation keeps starts where its reads had settled when one last found T4's start (A2's
        # 8a1b5ae4), so a read that couldn't read T4's start doesn't cut short what a restart no read had found yet lost.
        $pending | Should -Match ([regex]::Escape('- **The range an observation keeps,** open while it runs and closed at its end, starts where its reads had settled when one last found T4''s start'))
        $pending | Should -Match ([regex]::Escape('so its settling doesn''t cut the range short, and the backfill that finds a restart no read had found yet reports the lost part from the end of the old lifetime''s newest interval'))
        # Before any read found T4's start, the range starts where reads that couldn't read it settled, harmlessly: it records no
        # start, so no backfill splits it (A2's check of 56bc5f6e).
        $pending | Should -Not -Match ([regex]::Escape('(before any did, where they had settled)'))
        $pending | Should -Match ([regex]::Escape('Until a read finds T4''s start, the range starts where the reads had settled and records no start, so no backfill splits it: a stop before then isn''t told apart from time in which nothing ran'))
        $pending | Should -Match ([regex]::Escape('what a later stop inside the range loses, past its split, isn''t told apart from time in which nothing ran'))
        $pending | Should -Match ([regex]::Escape('a window that began up to 2 seconds before the start is still the new lifetime''s'))
        $adr = [System.IO.File]::ReadAllText((Join-Path -Path $repoRoot -ChildPath 'docs/adr/0031-incident-rca.md'))
        $adr | Should -Match ([regex]::Escape('A restart while the observer runs, such as maintenance or a scale, is reported the same way from the observer''s next read'))
    }

    It 'reads the events'' fields from sys.dm_xe_object_columns alone (RCA-XE-00), without the join to sys.dm_xe_objects that the observer''s 30-second timeout cut short at each start' {
        $catalog = [System.IO.File]::ReadAllText((Join-Path -Path $rcaRoot -ChildPath 'capture/sqlserver.sql'))
        $block = [regex]::Match($catalog, '(?ms)^-- name: RCA-XE-00\r?$(?<body>.*?)(?=^-- name: |\z)').Groups['body'].Value
        $sql = @($block -split "`n" | Where-Object { $_ -notmatch '^\s*--' }) -join "`n"
        $sql | Should -Match 'FROM sys\.dm_xe_object_columns AS c'
        $sql | Should -Not -Match '\bJOIN\b'
        $sql | Should -Not -Match 'sys\.dm_xe_objects\b'
        foreach ($name in 'error_reported', 'attention', 'lock_escalation', 'xml_deadlock_report', 'database_xml_deadlock_report') { $sql | Should -Match ("N'{0}'" -f $name) }
        $sql | Should -Match "c\.column_type = N'data'"
    }

    It 'states T4''s windows as L0a measured them, and calls no stretch of 2 seconds or less lost' {
        # L0a, live on fc (2026-11-24): T4 stopped and started inside a window lost that window and kept the one before it,
        # which Query Store had persisted about 30 s after its end; windows start on whole seconds, run exactly 15 minutes,
        # and the next can start a second after the previous one ends. A2's 2fb849dc: that second lies in no window, so a
        # range that ends inside it isn't reported "Lost when T4 stopped".
        $readme = [System.IO.File]::ReadAllText((Join-Path -Path $rcaRoot -ChildPath 'README.md'))
        $queryStore = [regex]::Match($readme, '(?s)### Query Store\r?\n.*?(?=\r?\n### )').Value
        $queryStore | Should -Match ([regex]::Escape('L0a, 2026-11-24: each window starts on a whole second and runs exactly its length, and the next starts at its end or a second later, so a second can lie in no window'))
        $pending = [regex]::Match($readme, '(?s)### Pending publication.*?(?=\r?\n### )').Value
        $pending | Should -Match ([regex]::Escape('live, a window was persisted about 30 seconds after its end (L0a, 2026-11-24)'))
        $pending | Should -Match ([regex]::Escape('A window can start a second after the one before it ends (L0a), and that second lies in no window, so a stretch of no more than 2 seconds after the old lifetime''s newest interval isn''t called lost'))
        $pending | Should -Match ([regex]::Escape('The live check L0a (2026-11-24) found that a stop loses the window still in memory, and keeps the one before it'))
        $pending | Should -Not -Match ([regex]::Escape('The live check L0a measures whether a stop keeps the window'))
    }

    It 'matches T4''s sampled waits to its statistics by interval start, which L0b found the two views share' {
        # L0b, live on fc (2026-11-24): pgms_wait_sampling_view's and qs_view's distinct window starts were identical, 12 of
        # 12, to the microsecond, the 1-second gap and 5-minute windows included. RCA-PG-14 joins the waits on start_time,
        # and the reader keeps RCA-PG-15's rows by interval start, role, and query.
        $readme = [System.IO.File]::ReadAllText((Join-Path -Path $rcaRoot -ChildPath 'README.md'))
        $queryStore = [regex]::Match($readme, '(?s)### Query Store\r?\n.*?(?=\r?\n### )').Value
        $queryStore | Should -Match ([regex]::Escape('on T4, a role''s query''s sampled waits (RCA-PG-15, from `pgms_wait_sampling_view`) go with its statistics by the interval''s start, which the two views share (L0b, 2026-11-24: 12 windows of 12, to the microsecond, the 1-second gap and 5-minute windows included)'))
        $catalog = [System.IO.File]::ReadAllText((Join-Path -Path $rcaRoot -ChildPath 'capture/postgresql.sql'))
        $catalog | Should -Match ([regex]::Escape('ON w.start_time = s.start_time AND w.query_id = s.query_id'))
    }

    It 'keeps T4''s rows an hour near the 15-minute ones'' at 5-minute windows, each window''s lists from its own length (2026-12-09)' {
        # FE2 item 6, the coordinator's decision A: T4's windows at 5 minutes, so a stop loses at most 5 minutes, and
        # RCA-PG-14's lists scaled to each window (4, 2, and 2 at 5 minutes), so the sidecar's room, and the stop's time,
        # stay near today's. A history holds both lengths, so the length is each window's own, never the setting's.
        $catalog = [System.IO.File]::ReadAllText((Join-Path -Path $rcaRoot -ChildPath 'capture/postgresql.sql'))
        $block = [regex]::Match($catalog, '(?s)-- name: RCA-PG-14\r?\n.*?(?=\r?\n-- name: RCA-PG-15)').Value
        $block | Should -Match ([regex]::Escape('extract(epoch FROM (s.end_time - s.start_time)) AS window_seconds'))
        $block | Should -Match ([regex]::Escape('WHERE r.time_rank <= least(10, ceil(10 * r.window_seconds / 900.0))'))
        $block | Should -Match ([regex]::Escape('OR r.blocks_rank <= least(5, ceil(5 * r.window_seconds / 900.0))'))
        $block | Should -Match ([regex]::Escape('OR (r.wait_rank <= least(5, ceil(5 * r.window_seconds / 900.0)) AND r.wait_samples > 0)'))
        $block | Should -Not -Match 'time_rank <= 10 OR'
        $readme = [System.IO.File]::ReadAllText((Join-Path -Path $rcaRoot -ChildPath 'README.md'))
        $queryStore = [regex]::Match($readme, '(?s)### Query Store\r?\n.*?(?=\r?\n### )').Value
        $queryStore | Should -Match ([regex]::Escape('each interval''s length is its own row''s (its start and end), never assumed, by the capture, the reducer, the notebook, the model, and the app'))
        $queryStore | Should -Match ([regex]::Escape('4, 2, and 2 for a 5-minute window'))
        $pending = [regex]::Match($readme, '(?s)### Pending publication.*?(?=\r?\n### )').Value
        $pending | Should -Match ([regex]::Escape('So T4''s last 0 to 5 minutes are unreadable at a session''s stop'))
    }

    It 'measures a plan change''s before from the earlier plans'' own rows, takes a plan that comes back, and reports a forcing alone (R1)' {
        # The coordinator's decision R1 (2026-11-24): in the showcase, the lookup runs only in its plan-regression runs, so
        # cycle 2's plan A runs about 3 minutes before the switch, at most 1 whole interval, and cycle 3's plan B ran in
        # cycle 2, inside the read. Query Store's rows are per plan, with their first and last executions, so the earlier
        # plan's row in the switch's interval is measured before it when its last execution ended by then.
        $readme = [System.IO.File]::ReadAllText((Join-Path -Path $rcaRoot -ChildPath 'README.md'))
        $claims = [regex]::Match($readme, '(?s)- \*\*What a reader may claim,\*\*.*?(?=\r?\n- \*\*Plans:\*\*)').Value
        $claims | Should -Not -BeNullOrEmpty
        $claims | Should -Match ([regex]::Escape('before and after a plan change come from intervals wholly before or after the new plan''s first execution, or from an earlier plan''s row in the interval that holds it whose last execution ended by then (below); an interval with both plans is mixed, and named so;'))
        $claims | Should -Match ([regex]::Escape('counts as before when its last execution ended no later than 5 seconds after that first one: the executions still in flight at the switch'))
        $claims | Should -Match ([regex]::Escape('A comparison needs 2 whole intervals of the earlier plans'' rows, or at least 100 of their executions: a row in the switch''s interval holds part of an interval, seconds of it maybe, so it counts only through its executions, never as an interval. Otherwise the new plan''s figures are stated, never compared'))
        $claims | Should -Not -Match ([regex]::Escape('A comparison needs 2 such intervals'))
        $claims | Should -Match ([regex]::Escape('**a plan that comes back** is a change, as a new plan is'))
        $claims | Should -Match ([regex]::Escape('Its before is the other plans'' executions between its last earlier execution and its return, by the same rows and the same 5 seconds at each end; it''s named as a plan that came back, never as new'))
        # The review of R1's ef670638 (17b36ed1): a return counts only with a before, never to the query's usual plan, a later
        # change replaces an earlier one only when it can be compared, and a regression is the cause only of its incidents.
        $claims | Should -Match ([regex]::Escape('It comes back only when that before isn''t empty: a plan that runs again with no other plan''s rows between, after a recompile to the same plan or a pause, or that runs beside another plan through each interval, didn''t come back'))
        $claims | Should -Match ([regex]::Escape('A return to the plan that ran more than half of its query''s executions in the 60 minutes before the minutes asked about is a return to its usual plan, never a regression'))
        $claims | Should -Match ([regex]::Escape('**of a plan''s changes,** in time order, each one that can be compared is judged on its own, and when none can be, the earliest: so a later return that can''t be compared never hides an earlier change, and a later change never hides an earlier one that can be compared'))
        $claims | Should -Match ([regex]::Escape('A change''s figures, its response (QS-PLAN-FORCED), and automatic tuning''s steps are its own, up to its plan''s next change;'))
        $claims | Should -Not -Match ([regex]::Escape('a later one replaces an earlier one only when it can be compared')) -Because 'FE2 item 7: a whole session''s window judged each plan''s latest change alone'
        $claims | Should -Match ([regex]::Escape('**which incident a regression is the cause of:** a CPU or connections incident''s; a wait-class incident''s when its query waited most in that class''s Query Store category (QS-WAITS''s): its top waiter, or more than half of the category''s wait time; and, with no incident on the target in the minutes asked about, those minutes'))
        # R1's live check of 63f4f9bb: plan 203's return at 22:27:14, after T3's CPU incident's last sample at 22:23:45, was named
        # as a cause of that incident; a regression raised only an incident its change came no later than the onset of.
        $claims | Should -Match ([regex]::Escape('Of an incident, only when its change, the new plan''s first execution or its return as Query Store recorded it (an execution''s end), came no later than the incident''s onset: its first sample at its level, or, for a sample stamped at the start of the interval it averages (Database Hub''s bins), that interval''s end; and no earlier than `explain_incident` reads the incident''s plan changes from, an interval before the sample before its first one, so a long window credits each incident with what `explain_incident` credits it with. A change after the onset, inside the incident or after its end, didn''t raise it, and one whose time Query Store didn''t record isn''t known to have.'))
        $claims | Should -Match ([regex]::Escape('Of any other incident, one its change came after, a wait class whose top waiter isn''t its query, a blocking chain, or a deadlock, it''s a finding, a warning'))
        # R1's final check of 51701f98: an incident's end sample counted as in the minutes, and a CPU incident outranked the
        # rest, so cycle 3's CPU incident, back under at 15:25, was the cause of its log-rate incident's minutes.
        $claims | Should -Match ([regex]::Escape('An incident is in the minutes from its start to its last sample at its level; its end, the first sample back under its level, isn''t.'))
        $claims | Should -Match ([regex]::Escape('With several incidents in them, a cause, a regression''s or another rule''s, is the minutes'' only when it''s the cause of each, and `explain_queries` answers to the one at its level for most of the minutes, which its answer names'))
        # The review of 8197da54: a null cause there says why, and where each incident's own cause is; the review of 4b35ee1c:
        # the reason the answer found, never "no rule's cause covers them" for evidence not held or a queryId's narrowing; FE2
        # item 7: which rules ran for which incident, and what the rules find without the queryId.
        $claims | Should -Match ([regex]::Escape('its first next step gives each one''s key for `explain_incident`, which gives that incident''s own cause, with the rules the answer ran for its signal (QS-PLAN-REGRESSION''s for each CPU, connections, or wait-class incident; QS-TOP-CPU''s and QS-WAITS'' for the first one''s signal) and, without a root cause, those that found its cause; and, without a root cause, the reason the answer found: a rule''s cause of one or more of them but not of each, Query Store''s evidence not in this history, signals no rule here names a cause of, a `queryId` that hid a cause the rules find without it, with what they find, or that the rules it ran found no cause of any of them.'))
        $claims | Should -Match ([regex]::Escape('QS-TOP-CPU''s advice comes with its cause, of the minutes or of one or more of their incidents, as without a regression.'))
        # The review of 4b35ee1c: with a queryId, the asked query read as the one that used the most CPU, whatever its share.
        $claims | Should -Match ([regex]::Escape('a query is named as the one that used the most CPU (time on T4) of the captured top queries, QS-TOP-CPU''s cause of a CPU or connections incident, only when it did, never because a `queryId` or a ranking by something else put it first in the answer''s list;'))
        $claims | Should -Not -Match ([regex]::Escape('among the 3 that waited most'))
        $claims | Should -Not -Match ([regex]::Escape('**a plan regression is named** (QS-PLAN-REGRESSION) only when')) -Because 'R1''s claims replace R3''s limit'
        $claims | Should -Match ([regex]::Escape('it''s a finding, a warning, with its forcing''s QS-PLAN-FORCED, and CPU-FORCE-PLAN is recommended only when it''s the cause'))
        $claims | Should -Match ([regex]::Escape('**a forcing** (QS-PLAN-FORCED), by hand or by automatic plan correction, is a finding of its own, with the forced plan''s figures after, whether or not a regression is found'))
        $claims | Should -Not -Match ([regex]::Escape('wholly before or after the new plan''s first execution; an interval with both plans is mixed'))
    }
}
