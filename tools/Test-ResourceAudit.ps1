# SPDX-License-Identifier: MIT
$ErrorActionPreference = 'Stop'
$generator = Join-Path (Split-Path $PSScriptRoot -Parent) 'skills/wincc-smart-offline-engineering/assets/toolkit/source/offline-generator'
. (Join-Path $generator 'modules/Inventory.ps1')
. (Join-Path $generator 'modules/ResourceAudit.ps1')
$script:checks = 0
function Assert-Result([bool]$Condition, [string]$Reason) { if (-not $Condition) { throw $Reason }; $script:checks++ }
function Assert-Rejected([scriptblock]$Action, [string]$Message) {
    $record = $null; try { & $Action | Out-Null } catch { $record = $_ }
    Assert-Result ($null -ne $record -and $record.Exception.Message -like "*$Message*") "Expected '$Message', actual '$record'"
}
function New-Identity($Id, $Type, $Parent = $null) { [pscustomobject]@{ ObjId = $Id; ObjName = 'Synthetic'; ObjTypeCode = $Type; ParentId = $Parent; ObjParentTypeCode = 1; ContainerId = $null; ContainerType = $null; DeviceNumber = 0; ForwardRefs = $null } }
function New-Ref($Source, $Target, $Type) { [pscustomobject]@{ BackRefId = [Guid]::NewGuid(); ObjSource = $Target; ObjDest = $Source; ObjDestTypeCode = $Type } }
$screenId = [Guid]::NewGuid(); $controlId = [Guid]::NewGuid(); $secondId = [Guid]::NewGuid()
$textId = [Guid]::NewGuid(); $imageId = [Guid]::NewGuid(); $internalId = [Guid]::NewGuid()
$listId = [Guid]::NewGuid(); $rangeId = [Guid]::NewGuid(); $entryId = [Guid]::NewGuid(); $parameterId = [Guid]::NewGuid(); $functionId = [Guid]::NewGuid()
$script:basic = @((New-Identity $screenId 1),(New-Identity $controlId 2 $screenId),(New-Identity $textId 3 $controlId),(New-Identity $imageId 4),(New-Identity $internalId 5 $imageId),(New-Identity $listId 6),(New-Identity $rangeId 7 $listId),(New-Identity $parameterId 8 $entryId),(New-Identity $functionId 9))
$script:basic[-1].ObjName = 'PopupSynthetic'
$script:tables = @{
    HmiTextTable = @([pscustomobject]@{ Id = $textId; TextHashtable = 'AQID'; MiscellaneousHashtable = $null; TextType = 'Screens'; IsFormattedText = $true; IsSystemMessageText = $false; Language0 = 'cache'; Language1 = ''; Hashcode0 = 42 })
    HmiImageDataTable = @([pscustomobject]@{ basicId = $imageId; DefaultInternalImageHandle = $internalId; HmiInternalImageType = 5; ImagePath = ''; Language0 = $null })
    HmiInternalImageTable = @([pscustomobject]@{ basicId = $internalId; OleStream = 'AQID'; Image = $null; ImageType = 1; FileExtension = '.png' })
    HmiTextListTable = @([pscustomobject]@{ Id = $listId; ListType = 'TextList'; ListRange = 'Decimal'; EntriesCount = 1 })
    HmiTextImageRangeTable = @([pscustomobject]@{ Id = $rangeId; RangeFrom = 0; RangeTo = 0; RangeType = 16; EntryHandleId = $textId; EntryHandleType = 3 })
    HmiParameterInstanceTable = @([pscustomobject]@{ Id = $parameterId; NativeValueByteBlob = ''; HmiObjectValueId = [Guid]::Empty; HmiObjectValueType = 0 })
    HmiSystemFunctionTable = @([pscustomobject]@{ Id = $functionId; HmiSystemFunctionNumber = 10 })
    HmiScreenItemTable = @([pscustomobject]@{ Id = $controlId; ByteBlob = 'AQID' })
    HmiScreenTable = @([pscustomobject]@{ Id = $screenId; ByteBlob = 'AQID' })
    HmiDynamicTable = @()
}
$script:backRefs = @((New-Ref $controlId $textId 2),(New-Ref $controlId $imageId 2),(New-Ref $imageId $internalId 4))
$script:metadata = @(
    [pscustomobject]@{ tableName = 'HmiTextTable'; columnName = 'Id'; dataType = 'uniqueidentifier' },
    [pscustomobject]@{ tableName = 'HmiTextTable'; columnName = 'FkColSessionId'; dataType = 'smallint' },
    [pscustomobject]@{ tableName = 'OtherTable'; columnName = 'Id'; dataType = 'uniqueidentifier' },
    [pscustomobject]@{ tableName = 'OtherTable'; columnName = 'UnrelatedColumnName'; dataType = 'uniqueidentifier' },
    [pscustomobject]@{ tableName = 'OtherTable'; columnName = 'FkColSessionId'; dataType = 'smallint' },
    [pscustomobject]@{ tableName = 'HmiBackReferenceTable'; columnName = 'BackRefId'; dataType = 'uniqueidentifier' },
    [pscustomobject]@{ tableName = 'HmiBackReferenceTable'; columnName = 'ObjSource'; dataType = 'uniqueidentifier' },
    [pscustomobject]@{ tableName = 'HmiBackReferenceTable'; columnName = 'ObjDest'; dataType = 'uniqueidentifier' }
)
$script:sqlConsumers = @(); $script:nativeFault = $false; $script:omitNative = $false; $script:oversized = $false; $script:batchSizes = [Collections.Generic.List[int]]::new()
function Invoke-SmartQuery($Context, [string]$Sql) {
    if ($Sql -match 'sys.tables') { return $script:metadata }
    if ($Sql -match '^SELECT .* AS sourceId,') {
        Assert-Result ($Sql -match 's.\[FkColSessionId\]=-1') 'GUID reference scan must constrain persisted session'
        return $script:sqlConsumers
    }
    if ($Sql -match 'FROM dbo.HmiTypeTable') { 1..9 | ForEach-Object { [pscustomobject]@{ TypeCode = $_; TypeName = "Synthetic.Type$_" } }; return [pscustomobject]@{ TypeCode = 10; TypeName = 'Synthetic.HmiPopupScreen' } }
    if ($Sql -match 'FROM dbo.HmiBasicTable') { Assert-Result ($Sql -match 'SessionId=-1 AND Prototype=0 AND Deleted=0 AND Destroyed=0') 'Basic scope'; return $script:basic }
    if ($Sql -match 'FROM dbo.HmiBackReferenceTable') { return $script:backRefs }
    if ($Sql -match '^SELECT COUNT_BIG') { return [pscustomobject]@{ rowCount = $(if ($script:oversized) { 20001 } else { 1 }) } }
    if ($Sql -match 'SELECT r\.\* FROM dbo\.([A-Za-z]+Table) r') { if ($script:oversized) { throw 'Oversized family must not be materialized' }; return $script:tables[$Matches[1]] }
    throw "Unexpected fixture query: $Sql"
}
function Invoke-SmartNative($Context, $Operation, $Payload) {
    Assert-Result ($Operation -ceq 'resourceBatchRead') 'Only read-only native route'
    $script:batchSizes.Add($Payload.items.Count)
    $results = @($Payload.items | ForEach-Object {
        $job = $_
        if ($script:omitNative) { return }
        if ($job.kind -ceq 'text') {
            $script:lastFormatFlag = $job.isFormattedText
            if ($null -eq $job.isFormattedText) { return [pscustomobject]@{ key = $job.key; error = 'Unknown persisted format flag' } }
        }
        if ($script:nativeFault -and $job.key -like 'screens/*') { return [pscustomobject]@{ key = $job.key; error = 'fixture decode failure' } }
        $references = @()
        if ($job.key -eq "controls/$controlId") { $references = @([pscustomobject]@{ id = $textId; type = 'Synthetic.Type3'; path = 'Text' },[pscustomobject]@{ id = $imageId; type = 'Synthetic.Type4'; path = 'Picture' }) }
        [pscustomobject]@{ key = $job.key; decoded = [pscustomobject]@{ decoded = $true; complete = $true; objectReferences = $references; pngSha256 = ('A' * 64); width = 16; height = 16; languageKeys = @('zh-CN'); plainTexts = @{ 'zh-CN' = 'Example' } } }
    })
    [pscustomobject]@{ results = $results }
}
$inventory = [pscustomobject]@{ languages = @([pscustomobject]@{ name = 'zh-CN'; number = 0 }); screens = @(); bindings = @(); functionEntries = @([pscustomobject]@{ id = $entryId; functionId = $functionId; parameters = @([pscustomobject]@{ id = $parameterId; position = 0; objectId = [Guid]::Empty; objectTypeCode = 0 }) }) }

$nullBytes = Get-SmartResourceBytes $null; $emptyBytes = Get-SmartResourceBytes ''; $bytes = Get-SmartResourceBytes 'AQID'
Assert-Result ($nullBytes.state -ceq 'null' -and $null -eq $nullBytes.base64) 'NULL preimage preserved'
Assert-Result ($emptyBytes.state -ceq 'empty' -and $emptyBytes.base64 -ceq '' -and $emptyBytes.byteLength -eq 0) 'Empty preimage preserved'
Assert-Result ($bytes.state -ceq 'bytes' -and $bytes.byteLength -eq 3 -and $bytes.sha256.Length -eq 64) 'Binary preimage retained and hashed'
Assert-Rejected { Get-SmartResourceBytes 'AQID ' } 'Noncanonical'
$audit = Get-SmartResourceAudit @{} $inventory
Assert-Result ($audit.coverage.projectWrites -eq $false -and $audit.coverage.compiled -eq $false) 'Read-only evidence does not claim engineering validation'
Assert-Result ($audit.resources.texts[0].shared -and $audit.resources.texts[0].consumerIds.Count -eq 2) 'Range and control consumers both retained'
Assert-Result ($audit.resources.texts[0].languageCaches.Count -eq 32 -and $audit.resources.texts[0].languageCaches[1].value -ceq '') 'All language cache slots preserve empty values'
Assert-Result ($audit.resources.internalImages[0].cache.state -ceq 'null') 'Image cache NULL preserved'
Assert-Result ($audit.resources.images[0].replacementDiscovery.imageId -eq $imageId -and $audit.resources.images[0].replacementDiscovery.beforePngSha256 -ceq ('A' * 64)) 'Discovery includes direct Patch identity and preimage'
Assert-Result ($audit.resources.textLists[0].countMatches -and $audit.resources.textLists[0].ranges[0].entryId -eq $textId) 'TextList resolves range and count'
Assert-Result ($audit.contracts.actions[0].popupCandidate -and -not $audit.contracts.actions[0].popupWriteSupported) 'Popup registration discovery remains read-only'
Assert-Result ($audit.contracts.popupDiscovery.typeMappings.Count -eq 1 -and $audit.contracts.popupDiscovery.livePopupObjects.Count -eq 0 -and -not $audit.contracts.popupDiscovery.writeSupported) 'Popup type presence is distinct from saved Popup objects or writable invocation'
Assert-Result ($audit.contracts.actions[0].parameters[0].rawNativeValue.state -ceq 'empty') 'Empty parameter value distinct from NULL'
$script:tables.HmiTextTable[0].IsFormattedText = $false
$plainFlagAudit = Get-SmartResourceAudit @{} $inventory
Assert-Result ($script:lastFormatFlag -is [bool] -and $script:lastFormatFlag -eq $false -and $plainFlagAudit.resources.texts[0].isFormattedText -eq $false) 'Persisted false flag reaches native without string or truthiness conversion'
$script:tables.HmiTextTable[0].IsFormattedText = $null
$unknownFlagAudit = Get-SmartResourceAudit @{} $inventory
Assert-Result ($null -eq $script:lastFormatFlag -and $null -eq $unknownFlagAudit.resources.texts[0].isFormattedText -and $unknownFlagAudit.resources.texts[0].nativeError -ceq 'Unknown persisted format flag') 'Unknown format flag is retained as unknown rather than inferred false'
$script:tables.HmiTextTable[0].IsFormattedText = $true
$projection = Get-SmartResourceConsumerAudit @{} $textId $audit
Assert-Result ($projection.complete -and $projection.consumers.Count -ge 3 -and -not $projection.issues.Count) 'Known protocol consumer projection'
Assert-Result ($projection.coverage.unknownOpaqueSurfaces.Count -gt 0) 'Opaque surfaces explicitly retained'
Assert-Result (@($audit.contracts.sqlTextReferences.columns | Where-Object table -ceq 'HmiBackReferenceTable').Count -eq 0 -and $audit.contracts.sqlTextReferences.normalizedTables.Count -eq 1) 'BackReference direction normalized once rather than unknown GUID consumer'
function Get-SmartProjectInventory($Context) { $audit }
$audit | Add-Member -NotePropertyName resourceAudit -NotePropertyValue ([pscustomobject]@{ contracts = $audit.contracts; coverage = $audit.coverage })
Assert-Result ((Get-SmartResourceConsumerAudit @{} $textId).consumers.Count -eq $projection.consumers.Count) 'Consumer helper reuses resourceAudit from existing inventory'

$script:sqlConsumers = @([pscustomobject]@{ sourceId = $secondId; targetId = $textId })
$audit2 = Get-SmartResourceAudit @{} $inventory
$edge = @($audit2.contracts.referenceEdges | Where-Object provenance -ceq 'sqlGuidColumn')
Assert-Result ($edge.Count -eq 1 -and $edge[0].path -ceq 'OtherTable.UnrelatedColumnName' -and -not $edge[0].resolved) 'GUID scan finds unknown-owner consumer regardless of column name'
Assert-Result (-not (Get-SmartResourceConsumerAudit @{} $textId $audit2).complete) 'Unknown SQL consumer prevents complete target projection'
$script:sqlConsumers = @()
$script:backRefs += New-Ref $secondId $textId 2
$audit3 = Get-SmartResourceAudit @{} $inventory
Assert-Result ($audit3.coverage.danglingBackReferenceCount -eq 1) 'Dangling BackRef reported'
Assert-Result (@($audit3.resources.texts[0].consumers | Where-Object { $_.sourceId -eq $secondId }).Count -eq 1) 'Dangling consumer is not silently discarded'
$script:backRefs = $script:backRefs[0..2]
$script:nativeFault = $true
$audit4 = Get-SmartResourceAudit @{} $inventory
Assert-Result ($audit4.coverage.referenceBlobIncomplete -eq 1 -and -not (Get-SmartResourceConsumerAudit @{} $textId $audit4).complete) 'Screen native failure prevents full protocol claim'
$script:nativeFault = $false
$script:tables.HmiImageDataTable[0].Language0 = $textId
$audit5 = Get-SmartResourceAudit @{} $inventory
Assert-Result (-not @($audit5.contracts.referenceEdges | Where-Object provenance -ceq 'imageLanguage')[0].resolved) 'Image language target type must agree'
$script:tables.HmiImageDataTable[0].Language0 = $null
$script:tables.HmiTextListTable[0].EntriesCount = 2
Assert-Result (-not (Get-SmartResourceAudit @{} $inventory).resources.textLists[0].countMatches) 'List count mismatch visible'
$script:tables.HmiScreenItemTable[0] | Add-Member -NotePropertyName HmiSubType -NotePropertyValue 'SymbolicIOField'
$symbolicAudit = Get-SmartResourceAudit @{} $inventory
Assert-Result ($symbolicAudit.contracts.symbolicIO.Count -eq 1 -and $symbolicAudit.contracts.symbolicIO[0].propertyBindings.Count -eq 0) 'SymbolicIO configuration is visible separately from absent property bindings'
$script:basic += New-Identity ([Guid]::NewGuid()) 10
Assert-Result ((Get-SmartResourceAudit @{} $inventory).contracts.popupDiscovery.livePopupObjects.Count -eq 1) 'Saved Popup object discovery is independent of action support'
$jobs = [Collections.Generic.List[object]]::new(); 0..64 | ForEach-Object { $jobs.Add(@{ key = "job/$_"; kind = 'blob'; byteBlob = 'AQID' }) }
$script:batchSizes.Clear(); $result = Invoke-SmartResourceNativeJobs @{} $jobs
Assert-Result ($result.Count -eq 65 -and ($script:batchSizes -join ',') -ceq '32,32,1') 'Native batches shard with exact response coverage'
$script:omitNative = $true
Assert-Rejected { Invoke-SmartResourceNativeJobs @{} $jobs } 'response count differs'
$script:omitNative = $false
$script:oversized = $true
$bounded = Get-SmartResourceAudit @{} $inventory
Assert-Result ($bounded.coverage.resourceReadFailures -eq 10 -and $bounded.coverage.nativeJobs -eq 0) 'SQL size bounds run before resource materialization'
Assert-Result (-not (Get-SmartResourceConsumerAudit @{} $textId $bounded).complete) 'Skipped families cannot claim complete consumer protocol'
$script:oversized = $false
$script:metadata += [pscustomobject]@{ tableName = 'Bad]Name'; columnName = 'Id'; dataType = 'uniqueidentifier' }
Assert-Rejected { Get-SmartSqlTextReferenceAudit @{} (Get-SmartInventoryIndex $script:basic ObjId) } 'Unsafe metadata table name'
[pscustomobject]@{ passed = $true; assertions = $script:checks; sqlConnected = $false; nativeComponentsLoaded = $false; engineeringHostStarted = $false } | ConvertTo-Json
