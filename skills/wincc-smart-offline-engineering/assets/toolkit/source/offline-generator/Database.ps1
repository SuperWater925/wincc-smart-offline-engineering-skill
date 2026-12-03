# SPDX-License-Identifier: MIT
function Write-SmartJson {
    param([Parameter(Mandatory)][string]$Path, $Value)
    ConvertTo-Json -InputObject $Value -Depth 40 | Set-Content -LiteralPath $Path -Encoding UTF8
}

function Assert-SmartInteger {
    param([AllowNull()]$Value,[string]$Name,[long]$Minimum,[long]$Maximum)
    $integerTypes=@([byte],[sbyte],[int16],[uint16],[int32],[uint32],[int64],[uint64])
    if($null -eq $Value -or $Value.GetType() -notin $integerTypes){throw "$Name must be a JSON integer, not a Boolean, fraction or string"}
    if([decimal]$Value -lt [decimal]$Minimum -or [decimal]$Value -gt [decimal]$Maximum){throw "$Name must be within $Minimum..$Maximum"}
    return [long]$Value
}

function Assert-SmartScreenSpecification {
    param($ScreenSpec,[switch]$RequireTargetTemplates)
    if($null -eq $ScreenSpec -or $ScreenSpec.name -isnot [string] -or [string]::IsNullOrWhiteSpace($ScreenSpec.name) -or $ScreenSpec.name.Length -gt 150){throw 'Screen name must be a string containing 1..150 characters'}
    if($null -ne $ScreenSpec.deviceNumber){[void](Assert-SmartInteger $ScreenSpec.deviceNumber 'deviceNumber' 1 255)}
    if($null -ne $ScreenSpec.number){[void](Assert-SmartInteger $ScreenSpec.number 'number' 1 32767)}
    if($ScreenSpec.controls -isnot [array] -or @($ScreenSpec.controls).Count -eq 0){throw 'Provide a nonempty controls array'}
    $names=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach($control in $ScreenSpec.controls){
        if($null -eq $control -or $control.kind -isnot [string] -or $control.kind -notin @('text','rectangle','button','io')){throw 'Unsupported control kind; supported kinds are text, rectangle, button, io'}
        if($control.name -isnot [string] -or [string]::IsNullOrWhiteSpace($control.name) -or $control.name.Length -gt 150 -or -not $names.Add($control.name)){throw 'Control names must be strings containing 1..150 characters and unique within the new screen'}
        foreach($field in @('x','y')){[void](Assert-SmartInteger $control.$field ($control.name+'.'+$field) 0 ([int]::MaxValue))}
        foreach($field in @('width','height')){[void](Assert-SmartInteger $control.$field ($control.name+'.'+$field) 1 ([int]::MaxValue))}
        if($null -ne $control.layer){[void](Assert-SmartInteger $control.layer ($control.name+'.layer') 0 31)}
        if($control.kind -eq 'text' -and $control.text -isnot [string]){throw 'Text controls require a string text value'}
    }
    $interactive=@($ScreenSpec.controls | Where-Object {$_.kind -in @('button','io')})
    if($interactive.Count){
        $buttons=@($interactive | Where-Object {$_.kind -eq 'button'});$ios=@($interactive | Where-Object {$_.kind -eq 'io'})
        if($buttons.Count -ne 1 -or $ios.Count -ne 1 -or $ScreenSpec.tags -isnot [array] -or @($ScreenSpec.tags).Count -ne 1){throw 'Current representative scope requires one button, one IO and one internal tag'}
        $tag=$ScreenSpec.tags[0]
        if($tag.name -isnot [string] -or [string]::IsNullOrWhiteSpace($tag.name) -or $tag.name.Length -gt 150 -or $tag.type -isnot [string] -or $tag.type -ne 'Int32'){throw 'Provide one named internal Int32 tag'}
        [void](Assert-SmartInteger $tag.initialValue ($tag.name+'.initialValue') 0 0)
        $button=$buttons[0];$io=$ios[0]
        if($button.text -isnot [string] -or $null -eq $button.onPress -or $button.onPress.action -isnot [string] -or $button.onPress.action -ne 'SetValue' -or $button.onPress.tag -isnot [string] -or $button.onPress.tag -cne $tag.name -or $io.tag -isnot [string] -or $io.tag -cne $tag.name){throw 'Button text, Press SetValue and IO must explicitly reference the same new internal tag'}
        [void](Assert-SmartInteger $button.onPress.value ($button.name+'.onPress.value') 1 1)
        foreach($item in @($button,$io)){
            if($RequireTargetTemplates -or $null -ne $item.templateId){
                $id=[Guid]::Empty
                if(-not [Guid]::TryParse([string]$item.templateId,[ref]$id) -or $id -eq [Guid]::Empty){throw 'Representative Generate requires a nonempty templateId from the target project for both button and IO'}
            }
        }
        if($RequireTargetTemplates -or $null -ne $ScreenSpec.setValueEntryTemplateId){
            $id=[Guid]::Empty
            if(-not [Guid]::TryParse([string]$ScreenSpec.setValueEntryTemplateId,[ref]$id) -or $id -eq [Guid]::Empty){throw 'Representative Generate requires setValueEntryTemplateId from an audited target SetValue function entry'}
        }
    } elseif($null -ne $ScreenSpec.tags -and @($ScreenSpec.tags).Count){throw 'Tags require the supported representative button/IO chain; unused tag specifications are rejected'}
}

# Product-defined SetValue identity verified only for the documented V5 build;
# this is not a customer object GUID. The entry object itself is target-selected.
function Assert-SmartSetValueEntryTemplate {
    param([object[]]$Rows)
    $setValueFunctionId=[Guid]'b21d3eaf-4e31-425c-ad1a-ba4e4002cacc'
    if(@($Rows).Count -ne 1 -or $null -eq $Rows[0] -or $null -eq $Rows[0].FunctionId -or [Guid]$Rows[0].FunctionId -ne $setValueFunctionId){throw 'Target entry must be the audited V5 SetValue function; arbitrary two-parameter entries are not supported'}
    return $Rows[0]
}

function New-SmartCommand {
    param($Context,[string]$Sql,[Collections.IDictionary]$Parameters=@{})
    $command=$Context.Connection.CreateCommand()
    $command.CommandTimeout=60
    $command.CommandText=$Sql
    if($Context.Transaction){$command.Transaction=$Context.Transaction}
    foreach($key in $Parameters.Keys){
        $name='@'+([string]$key).TrimStart('@')
        $value=$Parameters[$key]
        if($null -eq $value){$value=[DBNull]::Value}
        [void]$command.Parameters.AddWithValue($name,$value)
    }
    return $command
}

function Invoke-SmartQuery {
    param($Context,[Parameter(Mandatory)][string]$Sql,[Collections.IDictionary]$Parameters=@{})
    $command=New-SmartCommand $Context $Sql $Parameters
    $reader=$null
    $rows=New-Object 'Collections.Generic.List[object]'
    try {
        $reader=$command.ExecuteReader()
        do {
            while($reader.Read()){
                $row=[ordered]@{}
                for($index=0;$index -lt $reader.FieldCount;$index++){
                    $value=$reader.GetValue($index)
                    if($value -is [DBNull]){$value=$null}
                    if($value -is [byte[]]){$value=[Convert]::ToBase64String($value)}
                    $row[$reader.GetName($index)]=$value
                }
                $rows.Add([pscustomobject]$row)
            }
        } while($reader.NextResult())
        return $rows.ToArray()
    } finally {if($reader){$reader.Dispose()};$command.Dispose()}
}

function Invoke-SmartNonQuery {
    param($Context,[Parameter(Mandatory)][string]$Sql,[Collections.IDictionary]$Parameters=@{})
    $command=New-SmartCommand $Context $Sql $Parameters
    try {return $command.ExecuteNonQuery()} finally {$command.Dispose()}
}

function Invoke-SmartProcedure {
    param($Context,[Parameter(Mandatory)][string]$Name,[Parameter(Mandatory)][Collections.IDictionary]$Parameters)
    if($Name -notmatch '^dbo\.spInsert[A-Za-z0-9_]+$'){throw 'Only audited native insert procedures are supported'}
    $command=$Context.Connection.CreateCommand()
    $command.CommandTimeout=60
    if($Context.Transaction){$command.Transaction=$Context.Transaction}
    $command.CommandType=[Data.CommandType]::StoredProcedure
    $command.CommandText=$Name
    $evidence=New-Object 'Collections.Generic.List[object]'
    try {
        [Data.SqlClient.SqlCommandBuilder]::DeriveParameters($command)
        $used=@{}
        foreach($parameter in $command.Parameters){
            if($parameter.Direction -eq [Data.ParameterDirection]::ReturnValue){continue}
            if($parameter.Direction -ne [Data.ParameterDirection]::Input){throw "Unexpected native parameter direction: $($parameter.ParameterName)"}
            $key=$parameter.ParameterName.TrimStart('@')
            if(-not $Parameters.Contains($key)){throw "Unmapped native parameter $Name.$key"}
            $used[$key]=$true
            $value=$Parameters[$key]
            if($null -eq $value){$value=[DBNull]::Value}
            elseif($parameter.SqlDbType -eq [Data.SqlDbType]::UniqueIdentifier){$value=[Guid]$value}
            elseif($parameter.SqlDbType -eq [Data.SqlDbType]::DateTime){$value=[DateTime]$value}
            elseif($parameter.SqlDbType -in @([Data.SqlDbType]::Image,[Data.SqlDbType]::VarBinary,[Data.SqlDbType]::Binary) -and $value -is [string]){$value=[Convert]::FromBase64String($value)}
            $parameter.Value=$value
            $evidence.Add([pscustomobject]@{name=$parameter.ParameterName;type=[string]$parameter.SqlDbType;is_null=($value -is [DBNull]);value=$(if($value -is [byte[]]){'bytes:'+$value.Length}else{[string]$value})})
        }
        foreach($key in $Parameters.Keys){if(-not $used.ContainsKey($key)){throw "Unused native parameter $Name.$key"}}
        [void]$command.ExecuteNonQuery()
        $Context.ProcedureCalls.Add([pscustomobject]@{procedure=$Name;parameters=$evidence.ToArray()})
    } finally {$command.Dispose()}
}

function Assert-SmartProcedurePlans {
    param($Context,[Parameter(Mandatory)]$Calls)
    $evidence=New-Object 'Collections.Generic.List[object]'
    foreach($call in $Calls){
        if($call.Procedure -notmatch '^dbo\.spInsert[A-Za-z0-9_]+$' -or $call.Parameters -isnot [Collections.IDictionary]){throw 'Invalid native procedure plan'}
        $command=$Context.Connection.CreateCommand()
        $command.CommandTimeout=60
        $command.CommandType=[Data.CommandType]::StoredProcedure
        $command.CommandText=$call.Procedure
        if($Context.Transaction){$command.Transaction=$Context.Transaction}
        try {
            [Data.SqlClient.SqlCommandBuilder]::DeriveParameters($command)
            $actual=@($command.Parameters | Where-Object {$_.Direction -ne [Data.ParameterDirection]::ReturnValue})
            $used=@{}
            foreach($parameter in $actual){
                $key=$parameter.ParameterName.TrimStart('@')
                if($parameter.Direction -ne [Data.ParameterDirection]::Input -or -not $call.Parameters.Contains($key)){throw "Native procedure preflight mismatch: $($call.Procedure).$key"}
                $used[$key]=$true
            }
            foreach($key in $call.Parameters.Keys){if(-not $used.ContainsKey($key)){throw "Native procedure preflight unused field: $($call.Procedure).$key"}}
            $evidence.Add([pscustomobject]@{procedure=$call.Procedure;parameter_count=$actual.Count;fields=@($actual | ForEach-Object {[pscustomobject]@{name=$_.ParameterName;type=[string]$_.SqlDbType;size=$_.Size}});all_fields_match=$true})
        } finally {$command.Dispose()}
    }
    Write-SmartJson (Join-Path $Context.OutputDirectory ('native_procedure_preflight_'+[Guid]::NewGuid().ToString('N')+'.json')) $evidence.ToArray()
}

function Assert-SmartOrdinaryScreenType {
    param($Context, $TypeCode)
    $rows = @(Invoke-SmartQuery $Context 'SELECT TypeCode FROM dbo.HmiTypeTable WHERE TypeName=@name;' @{ name = 'Siemens.Simatic.Hmi.Utah.GraphX.HmiScreen' })
    if ($rows.Count -ne 1 -or $null -eq $TypeCode -or $rows[0].TypeCode -ne $TypeCode) {
        throw 'Target must have the unique native ordinary Screen type'
    }
}

function Assert-SmartUniqueLayerMember {
    param($Read, [Guid]$Id, [int]$Layer)
    if (-not $Read.decoded -or @($Read.layers).Count -ne 33 -or $Layer -lt 0 -or $Layer -gt 31) {
        throw 'Native layer structure must contain 33 slots and a regular declared layer'
    }
    $positions = @(foreach ($slot in 0..32) {
        foreach ($member in @($Read.layers[$slot])) {
            if ([string]$member -eq [string]$Id) { $slot }
        }
    })
    if ($positions.Count -ne 1 -or $positions[0] -ne ($Layer + 1)) {
        throw 'Control must occur exactly once across all native layer slots, in its declared slot'
    }
}

function Get-SmartTableSnapshot {
    param($Context)
    $tables=@(Invoke-SmartQuery $Context 'SELECT s.name schema_name,t.name table_name FROM sys.tables t JOIN sys.schemas s ON s.schema_id=t.schema_id ORDER BY s.name,t.name;')
    $snapshots=New-Object 'Collections.Generic.List[object]'
    $sha=[Security.Cryptography.SHA256]::Create()
    try {
        foreach($table in $tables){
            $schema=$table.schema_name.Replace(']',']]');$name=$table.table_name.Replace(']',']]')
            $command=New-SmartCommand $Context "SELECT * FROM [$schema].[$name];"
            $reader=$null
            $hashes=New-Object 'Collections.Generic.List[string]'
            $columns=@()
            try {
                $reader=$command.ExecuteReader()
                for($index=0;$index -lt $reader.FieldCount;$index++){$columns+=($reader.GetName($index)+':'+$reader.GetDataTypeName($index))}
                while($reader.Read()){
                    $values=[object[]]::new($reader.FieldCount)
                    [void]$reader.GetValues($values)
                    $hashes.Add((Get-SmartRowHash $values $sha))
                }
            } finally {if($reader){$reader.Dispose()};$command.Dispose()}
            $sorted=@($hashes.ToArray() | Sort-Object)
            $digest=Get-SmartTableDigest $sorted
            $snapshots.Add([pscustomobject]@{schema=$table.schema_name;table=$table.table_name;columns=$columns;row_count=$hashes.Count;rows_sha256=$sorted;table_sha256=$digest})
        }
        return $snapshots.ToArray()
    } finally {$sha.Dispose()}
}

function Get-SmartValueToken {
    param($Value,[Security.Cryptography.SHA256]$Sha)
    $culture=[Globalization.CultureInfo]::InvariantCulture
    if ($null -eq $Value -or $Value -is [DBNull]) { return 'NULL' }
    if ($Value -is [byte[]]) { return ('bytes:'+$Value.Length+':'+[Convert]::ToHexString($Sha.ComputeHash($Value))) }
    if ($Value -is [DateTime]) { return ('datetime:'+$Value.ToString('o',$culture)) }
    if ($Value -is [double]) { return ('double:'+$Value.ToString('R',$culture)) }
    if ($Value -is [single]) { return ('single:'+$Value.ToString('R',$culture)) }
    return ($Value.GetType().FullName+':'+[Convert]::ToString($Value,$culture))
}

function Get-SmartRowHash {
    param([object[]]$Values,[Security.Cryptography.SHA256]$Sha)
    $canonical=[Text.StringBuilder]::new()
    foreach ($value in $Values) {
        $token=Get-SmartValueToken $value $Sha
        [void]$canonical.Append($token.Length).Append(':').Append($token).Append(';')
    }
    return [Convert]::ToHexString($Sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($canonical.ToString())))
}

function Get-SmartTableDigest {
    param([string[]]$SortedHashes)
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::ASCII.GetBytes(($SortedHashes -join "`n"))))
}

function Compare-SmartSnapshots {
    param($Before,$After)
    if(@($Before).Count -ne @($After).Count){throw 'Table inventory changed'}
    $changes=New-Object 'Collections.Generic.List[object]'
    foreach($old in $Before){
        $matches=@($After | Where-Object {$_.schema -eq $old.schema -and $_.table -eq $old.table})
        if($matches.Count -ne 1){throw 'Table inventory changed'}
        $new=$matches[0]
        if(($old.columns -join '|') -ne ($new.columns -join '|')){throw 'Column schema changed'}
        if($old.table_sha256 -eq $new.table_sha256 -and $old.row_count -eq $new.row_count){continue}
        $counts=@{}
        foreach($hash in $old.rows_sha256){if(-not $counts.ContainsKey($hash)){$counts[$hash]=0};$counts[$hash]--}
        foreach($hash in $new.rows_sha256){if(-not $counts.ContainsKey($hash)){$counts[$hash]=0};$counts[$hash]++}
        $added=New-Object 'Collections.Generic.List[string]'
        $removed=New-Object 'Collections.Generic.List[string]'
        foreach($hash in $counts.Keys | Sort-Object){
            for($n=0;$n -lt $counts[$hash];$n++){$added.Add($hash)}
            for($n=0;$n -lt -$counts[$hash];$n++){$removed.Add($hash)}
        }
        $changes.Add([pscustomobject]@{schema=$old.schema;table=$old.table;before_count=$old.row_count;after_count=$new.row_count;added=$added.Count;removed=$removed.Count;added_hashes=$added.ToArray();removed_hashes=$removed.ToArray()})
    }
    return $changes.ToArray()
}

function Assert-SmartExpectedChanges {
    param($Changes,[Collections.IDictionary]$Expected)
    foreach($change in $Changes){
        if($change.schema -ne 'dbo' -or -not $Expected.Contains($change.table)){throw "Unexpected changed table: $($change.schema).$($change.table)"}
        $expectedChange=$Expected[$change.table]
        if($change.added -ne $expectedChange.added -or $change.removed -ne $expectedChange.removed){throw "Unexpected row changes in $($change.table): +$($change.added)/-$($change.removed)"}
    }
    foreach($name in $Expected.Keys){
        $matches=@($Changes | Where-Object {$_.table -eq $name -and $_.schema -eq 'dbo'})
        if(($Expected[$name].added -ne 0 -or $Expected[$name].removed -ne 0) -and $matches.Count -ne 1){throw "Expected change not found in $name"}
    }
}

function Assert-SmartReadbackResult {
    param($Result)
    if($null -eq $Result -or $Result.all_passed -isnot [bool] -or $Result.all_passed -ne $true){throw 'Native readback did not report explicit all_passed=true'}
}
