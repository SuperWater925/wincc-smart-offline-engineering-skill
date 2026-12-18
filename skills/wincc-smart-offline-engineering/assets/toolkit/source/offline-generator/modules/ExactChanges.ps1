# SPDX-License-Identifier: MIT
# Audited insert fields for the supported procedure calls. The live schema must
# match each complete planned row. New/unmapped columns stop the operation.
function Get-SmartProcedureRowChanges {
    param($Calls,$BackReferences,$FinalLayerBlob,$ScreenId)
    $basic = 'ObjId ObjName ParentId ObjParentTypeCode ObjTypeCode CreateTime LastModified Deleted Destroyed Undeletable Constant Internal TmpSessionId ObjMajorVersion ObjMinorVersion Created Modified Locked SessionId ForwardRefs DeviceNumber ContainerId ContainerType Prototype' -split ' '
    $tables = @{
        spInsertScreen = @('HmiScreenTable','ScreenDeviceType ByteBlob LayerBlob Number')
        spInsertScreenItem = @('HmiScreenItemTable','HmiSubType Layer LocationX LocationY SizeX SizeY ByteBlob')
        spInsertText = @('HmiTextTable',('MaxLength HmiFontListId TextType IsHiddenText IsFormattedText IsSystemMessageText IsMultiline Hashcode0 Hashcode1 Hashcode2 Hashcode3 ' + ((0..31 | ForEach-Object { "Language$_" }) -join ' ') + ' TextHashtable MiscellaneousHashtable'))
        spInsertDynamic = @('HmiDynamicTable','DynamicType HmiSubType ScriptHmiObjectId InputHmiObjectType InputHmiObjectId OutputHmiObjectType OutputHmiObjectId ByteBlob')
        spInsertMetaForFunctionList = @('HmiFunctionListTable','HmiFunctionNumber')
        spInsertFunctionListEntry = @('HmiFunctionListEntryTable','FunctionType FunctionId Position')
        spInsertParameterInstance = @('HmiParameterInstanceTable','HmiObjectValueType HmiObjectValueId NativeValueByteBlob Position IsFromSelection')
        spInsertTag = @('HmiTagTable','Comment SymbolType SymbolId ConnectableSymbolId AddressId ConnectionId DisplayNameId StartValue LimitLowType LimitLowId LimitLowHighType LimitLowHighId LimitHighLowType LimitHighLowId LimitHighType LimitHighId LimitLowMessageHandleId LimitLowHighMessageHandleId LimitHighLowMessageHandleId LimitHighMessageHandleId LimitLowMessage LimitLowHighMessage LimitHighLowMessage LimitHighMessage DataTypeType DataTypeId LinearScaling ScalingOSHigh ScalingOSLow ScalingASHigh ScalingASLow AcquisitionTriggerMode AcquisitionCycleId ArrayCount UseMultiplexing MultiplexIndexId MultiplexArrayId MultiplexTagsId StructureEntryId SortIndex DataLogId ChildCount UpdateHierarchy Length AreaPointerValid TrendBufferValid IsArray IsArrayElement IsStructure IsStructureElement JobNumber ModifiedProperties IsPowerTag AccessMode')
        spInsertASAddress = @('HmiAddressTable','Address PlcId CpuId DataType ByteBlob AddressBinaryString MultiplexListBinaryString Crc Rid Lids')
    }
    foreach ($call in $Calls) {
        $procedure = $call.Procedure -replace '^dbo\.', ''
        if (-not $tables.ContainsKey($procedure)) { throw "Procedure lacks an audited full-row contract: $($call.Procedure)" }
        $p = $call.Parameters
        if ($p.created -ne $true -or $p.sessionId -ne -1 -or [Guid]$p.objId -eq [Guid]::Empty) { throw 'Procedure row contract permits only new saved-session records' }
        $basicFields = [ordered]@{}
        foreach ($name in $basic) {
            if (-not $p.Contains($name)) { throw "Absent planned Basic field: $name" }
            $basicFields[$name] = $p[$name]
        }
        [pscustomobject]@{Table='dbo.HmiBasicTable';Key=[ordered]@{ObjId=$p.objId;SessionId=$p.sessionId};Kind='Insert';After=$basicFields}
        $table,$names = $tables[$procedure]
        $idName = if ($table -eq 'HmiTagTable') { 'TagId' } else { 'Id' }
        $fields = [ordered]@{}
        foreach ($name in $names -split ' ') {
            if (-not $p.Contains($name)) { throw "Absent planned $table field: $name" }
            $fields[$name] = $p[$name]
        }
        $fields[$idName] = $p.objId
        $fields.FkColSessionId = $p.sessionId
        if ($table -eq 'HmiScreenTable' -and [Guid]$p.objId -eq $ScreenId) { $fields.LayerBlob = $FinalLayerBlob }
        $key = [ordered]@{}
        $key[$idName] = $p.objId
        $key.FkColSessionId = $p.sessionId
        [pscustomobject]@{Table="dbo.$table";Key=$key;Kind='Insert';After=$fields}
    }
    foreach ($ref in $BackReferences) {
        $fields = [ordered]@{BackRefId=$ref.BackRefId;ObjSource=$ref.ObjSource;ObjDest=$ref.ObjDest;ObjDestTypeCode=$ref.ObjDestTypeCode;Deleted=$ref.Deleted}
        [pscustomobject]@{Table='dbo.HmiBackReferenceTable';Key=[ordered]@{BackRefId=$ref.BackRefId};Kind='Insert';After=$fields}
    }
}

function ConvertTo-SmartPlannedValue {
    param($Value,[string]$SqlType)
    if ($null -eq $Value -or $Value -is [DBNull]) { return $null }
    switch -Exact ($SqlType) {
        'uniqueidentifier' { return [Guid]$Value }
        'tinyint' { return [byte]$Value }
        'smallint' { return [int16]$Value }
        'int' { return [int]$Value }
        'bigint' { return [long]$Value }
        'bit' { return [bool]$Value }
        'datetime' { return [Data.SqlTypes.SqlDateTime]::new([datetime]$Value).Value }
        'float' { return [double]$Value }
        'real' { return [single]$Value }
        { $_ -in @('nvarchar','varchar','nchar','char','ntext','text') } { return [string]$Value }
        { $_ -in @('image','binary','varbinary') } {
            if ($Value -is [byte[]]) { return ,$Value }
            return ,([Convert]::FromBase64String([string]$Value))
        }
        default { throw "Unsupported SQL type in the exact row contract: $SqlType" }
    }
}

function Get-SmartExactBeforeRow {
    param($Context,$Change)
    if ($Change.Table -notmatch '^dbo\.[A-Za-z][A-Za-z0-9_]*$' -or -not $Change.Key.Count) { throw 'Invalid exact row table or key' }
    $parameters = @{}
    $conditions = @(foreach ($column in $Change.Key.Keys) {
        if ($column -notmatch '^[A-Za-z][A-Za-z0-9_]*$' -or $null -eq $Change.Key[$column]) { throw 'Invalid exact row key column' }
        $parameters[$column] = $Change.Key[$column]
        "[$column]=@$column"
    })
    Invoke-SmartQuery $Context ("SELECT TOP (2) * FROM " + $Change.Table + " WHERE " + ($conditions -join ' AND ') + ";") $parameters
}

function New-SmartExpectedSnapshot {
    param($Context,$Before,$Changes)
    if (-not @($Changes).Count) { throw 'Exact diff requires a nonempty change plan' }
    $tables = @{}
    foreach ($table in $Before) { $tables["$($table.schema).$($table.table)"] = $table }
    $work = @{}
    $evidence = [Collections.Generic.List[object]]::new()
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        foreach ($change in $Changes) {
            if (-not $tables.ContainsKey($change.Table) -or $change.Kind -cnotin @('Insert','Update')) { throw 'Unexpected planned table or operation' }
            $table = $tables[$change.Table]
            if (-not $work.ContainsKey($change.Table)) {
                $columns = [ordered]@{}
                foreach ($declaration in $table.columns) {
                    $name,$type = $declaration -split ':',2
                    $columns[$name] = $type
                }
                $rows = [Collections.Generic.List[string]]::new()
                $rows.AddRange([string[]]$table.rows_sha256)
                $work[$change.Table] = @{Columns=$columns;Rows=$rows}
            }
            $entry = $work[$change.Table]
            $columns = $entry.Columns
            foreach ($field in @($change.Key.Keys) + @($change.After.Keys) + @($change.Before.Keys)) {
                if ($field -and -not $columns.Contains($field)) { throw "Unknown planned column $($change.Table).$field" }
            }
            $keyValues = @(foreach ($name in $columns.Keys) {
                if ($change.Key.Contains($name)) { ConvertTo-SmartPlannedValue $change.Key[$name] $columns[$name] }
            })
            $identity = $change.Table + ':' + (Get-SmartRowHash $keyValues $sha)
            if (-not $seen.Add($identity)) { throw 'Exact row planned twice' }
            $matches = @(Get-SmartExactBeforeRow $Context $change)
            $oldHash = $null
            $row = [ordered]@{}
            $oldFields = [ordered]@{}
            if ($change.Kind -ceq 'Insert') {
                if ($matches.Count -ne 0) { throw 'New planned row identity is already present' }
                if ($change.After.Count -ne $columns.Count) { throw "Insert plan omits SQL columns in $($change.Table)" }
                foreach ($name in $columns.Keys) {
                    if (-not $change.After.Contains($name)) { throw "Insert plan omits $($change.Table).$name" }
                    $row[$name] = ConvertTo-SmartPlannedValue $change.After[$name] $columns[$name]
                }
            } else {
                if ($matches.Count -ne 1) { throw 'Update row key must select exactly one original row' }
                foreach ($name in $columns.Keys) { $row[$name] = ConvertTo-SmartPlannedValue $matches[0].$name $columns[$name] }
                $oldHash = Get-SmartRowHash @($row.Values) $sha
                if (-not $entry.Rows.Remove($oldHash)) { throw 'Pre-write keyed row was absent from the full baseline snapshot' }
                if (-not $change.After.Count -or $change.After.Count -ne $change.Before.Count) { throw 'Update plan must specify the same nonempty before/after field set' }
                foreach ($name in $change.After.Keys) {
                    if ($change.Key.Contains($name) -or -not $change.Before.Contains($name)) { throw 'Update cannot alter its key or omit a before-field' }
                    $oldFields[$name] = Get-SmartValueToken $row[$name] $sha
                    $plannedBefore = ConvertTo-SmartPlannedValue $change.Before[$name] $columns[$name]
                    if ($oldFields[$name] -cne (Get-SmartValueToken $plannedBefore $sha)) { throw "Unexpected before value for $($change.Table).$name" }
                    $row[$name] = ConvertTo-SmartPlannedValue $change.After[$name] $columns[$name]
                }
            }
            foreach ($name in $change.Key.Keys) {
                $value = ConvertTo-SmartPlannedValue $change.Key[$name] $columns[$name]
                if ((Get-SmartValueToken $value $sha) -cne (Get-SmartValueToken $row[$name] $sha)) { throw 'Planned key does not match row values' }
            }
            $newHash = Get-SmartRowHash @($row.Values) $sha
            if ($newHash -ceq $oldHash) { throw 'Exact update would not change the row' }
            $entry.Rows.Add($newHash)
            $newFields = [ordered]@{}
            foreach ($name in $change.After.Keys) { $newFields[$name] = Get-SmartValueToken $row[$name] $sha }
            $evidence.Add([pscustomobject]@{table=$change.Table;kind=$change.Kind;key=$change.Key;before_row_sha256=$oldHash;after_row_sha256=$newHash;before_fields=$oldFields;after_fields=$newFields})
        }
        $snapshots = @(foreach ($table in $Before) {
            $entry = $work["$($table.schema).$($table.table)"]
            if (-not $entry) { $table; continue }
            $sorted = @($entry.Rows | Sort-Object)
            [pscustomobject]@{schema=$table.schema;table=$table.table;columns=$table.columns;row_count=$sorted.Count;rows_sha256=$sorted;table_sha256=(Get-SmartTableDigest $sorted)}
        })
        [pscustomobject]@{Snapshot=$snapshots;Rows=$evidence.ToArray()}
    } finally { $sha.Dispose() }
}

function Assert-SmartExactChanges {
    param($Expected,$Actual)
    $unexpected = @(Compare-SmartSnapshots $Expected.Snapshot $Actual)
    if ($unexpected.Count) { throw ('Actual full rows do not match the pre-write keyed plan: ' + (($unexpected | ForEach-Object { "$($_.schema).$($_.table)" }) -join ', ')) }
}
