# SPDX-License-Identifier: MIT
# Persisted read-only resource contracts. Never constructs or writes a resource.
function Get-SmartResourceBytes {
    param($Value)
    if ($null -eq $Value) { return [pscustomobject]@{ state = 'null'; base64 = $null; byteLength = $null; sha256 = $null } }
    $bytes = [Convert]::FromBase64String([string]$Value)
    if ([Convert]::ToBase64String($bytes) -cne $Value) { throw 'Noncanonical persisted Base64' }
    return [pscustomobject]@{ state = $(if ($bytes.Length) { 'bytes' } else { 'empty' }); base64 = $Value; byteLength = $bytes.Length; sha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)) }
}

function Invoke-SmartResourceNativeJobs {
    param($Context, $Jobs)
    $results = @{}
    for ($start = 0; $start -lt $Jobs.Count; $start += 32) {
        $count = [Math]::Min(32, $Jobs.Count - $start)
        $batch = $Jobs.GetRange($start, $count).ToArray()
        $response = Invoke-SmartNative -Context $Context -Operation resourceBatchRead -Payload @{ items = $batch }
        $index = Get-SmartInventoryIndex @($response.results) key
        if ($index.Count -ne $batch.Count) { throw 'Resource native response count differs' }
        foreach ($job in $batch) {
            if (-not $index.ContainsKey($job.key)) { throw 'Resource native response omitted a requested key' }
            $results[$job.key] = $index[$job.key]
        }
    }
    return $results
}

function Get-SmartResourceAudit {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)]$Inventory)

    $issues = [Collections.Generic.List[object]]::new()
    $types = Get-SmartInventoryIndex @(Invoke-SmartQuery $Context 'SELECT TypeCode,TypeName FROM dbo.HmiTypeTable ORDER BY TypeCode;') TypeCode
    $basic = Get-SmartInventoryIndex @(Invoke-SmartQuery $Context 'SELECT ObjId,ObjName,ObjTypeCode,ParentId,ObjParentTypeCode,ContainerId,ContainerType,DeviceNumber,ForwardRefs FROM dbo.HmiBasicTable WHERE SessionId=-1 AND Prototype=0 AND Deleted=0 AND Destroyed=0 ORDER BY ObjId;') ObjId
    $rows = @{}
    $readBounds = [Collections.Generic.List[object]]::new()
    $readFailures = [Collections.Generic.List[object]]::new()
    foreach ($definition in @(
        @{ name = 'texts'; table = 'HmiTextTable'; key = 'Id' },
        @{ name = 'images'; table = 'HmiImageDataTable'; key = 'basicId' },
        @{ name = 'internalImages'; table = 'HmiInternalImageTable'; key = 'basicId' },
        @{ name = 'textLists'; table = 'HmiTextListTable'; key = 'Id' },
        @{ name = 'textRanges'; table = 'HmiTextImageRangeTable'; key = 'Id' },
        @{ name = 'parameters'; table = 'HmiParameterInstanceTable'; key = 'Id' },
        @{ name = 'functionRegistrations'; table = 'HmiSystemFunctionTable'; key = 'Id' },
        @{ name = 'controls'; table = 'HmiScreenItemTable'; key = 'Id' },
        @{ name = 'screens'; table = 'HmiScreenTable'; key = 'Id' },
        @{ name = 'dynamics'; table = 'HmiDynamicTable'; key = 'Id' }
    )) {
        # Identifiers above are fixed in source, never supplied by the caller.
        $fields = switch ($definition.name) {
            'texts' { @('TextHashtable', 'MiscellaneousHashtable') }
            'internalImages' { @('OleStream', 'Image') }
            'parameters' { @('NativeValueByteBlob') }
            { $_ -in @('controls', 'screens', 'dynamics') } { @('ByteBlob') }
            default { @() }
        }
        $join = "FROM dbo.$($definition.table) r JOIN dbo.HmiBasicTable b ON b.ObjId=r.[$($definition.key)] AND b.SessionId=r.FkColSessionId WHERE r.FkColSessionId=-1 AND b.Deleted=0 AND b.Destroyed=0 AND b.Prototype=0"
        $sizes = @('COUNT_BIG(*) AS [rowCount]')
        foreach ($field in $fields) { $sizes += "COALESCE(SUM(CAST(DATALENGTH(r.[$field]) AS bigint)),0) AS [$($field)Total],COALESCE(MAX(DATALENGTH(r.[$field])),0) AS [$($field)Max]" }
        $bound = @(Invoke-SmartQuery $Context ('SELECT ' + ($sizes -join ',') + ' ' + $join + ';'))
        if ($bound.Count -ne 1) { throw 'Resource bound query must return exactly one row' }
        $over = [long]$bound[0].rowCount -gt 20000
        $total = 0L
        foreach ($field in $fields) {
            $limit = if ($definition.name -ceq 'texts') { 2MB } elseif ($field -ceq 'OleStream') { 16MB } elseif ($field -ceq 'Image') { 64MB } else { 8MB }
            if ([long]$bound[0].("$($field)Max") -gt $limit) { $over = $true }
            $total += [long]$bound[0].("$($field)Total")
        }
        if ($total -gt 256MB) { $over = $true }
        $readBounds.Add([pscustomobject]@{ family = $definition.name; measurement = $bound[0]; selectedBinaryBytes = $total; accepted = -not $over })
        if ($over) {
            $failure = [pscustomobject]@{ reason = 'resource_read_bound_exceeded'; family = $definition.name; measurement = $bound[0] }
            $readFailures.Add($failure); $issues.Add($failure); $rows[$definition.name] = @(); continue
        }
        $found = @(Invoke-SmartQuery $Context "SELECT r.* $join ORDER BY r.[$($definition.key)];")
        $rows[$definition.name] = $found
    }
    $backRefs = @(Invoke-SmartQuery $Context 'SELECT BackRefId,ObjSource,ObjDest,ObjDestTypeCode FROM dbo.HmiBackReferenceTable WHERE Deleted=0 ORDER BY BackRefId;')
    $danglingBackRefs = @($backRefs | Where-Object { -not $basic.ContainsKey([string]$_.ObjSource) -or -not $basic.ContainsKey([string]$_.ObjDest) })
    foreach ($reference in $danglingBackRefs) { $issues.Add([pscustomobject]@{ reason = 'back_reference_has_nonlive_endpoint'; reference = $reference }) }
    $jobs = [Collections.Generic.List[object]]::new()
    foreach ($row in $rows.texts) {
        if ($null -ne $row.TextHashtable -and $row.TextHashtable -cne '') { $jobs.Add(@{ key = "text/$($row.Id)"; kind = 'text'; textHashtable = $row.TextHashtable; languageSlots = @($Inventory.languages); isFormattedText = $row.IsFormattedText }) }
    }
    foreach ($row in $rows.internalImages) {
        if ($null -ne $row.OleStream -and $row.OleStream -cne '') { $jobs.Add(@{ key = "image/$($row.basicId)"; kind = 'image'; oleStream = $row.OleStream; imageType = $row.ImageType; fileExtension = $row.FileExtension }) }
    }
    foreach ($pair in @(@{ name = 'controls'; field = 'ByteBlob'; key = 'Id' }, @{ name = 'screens'; field = 'ByteBlob'; key = 'Id' }, @{ name = 'dynamics'; field = 'ByteBlob'; key = 'Id' }, @{ name = 'parameters'; field = 'NativeValueByteBlob'; key = 'Id' })) {
        foreach ($row in $rows[$pair.name]) {
            $value = $row.($pair.field)
            if ($null -ne $value -and $value -cne '') { $jobs.Add(@{ key = "$($pair.name)/$($row.($pair.key))"; kind = 'blob'; byteBlob = $value }) }
        }
    }
    $native = Invoke-SmartResourceNativeJobs $Context $jobs
    $edges = [Collections.Generic.List[object]]::new()
    $forwardFailures = [Collections.Generic.List[object]]::new()
    foreach ($identity in $basic.Values) {
        try {
            foreach ($ref in @(ConvertFrom-SmartTypedReferences $identity.ForwardRefs)) {
                $target = $basic[[string]$ref.id]
                $resolved = $null -ne $target -and $target.ObjTypeCode -eq $ref.typeCode
                $edges.Add([pscustomobject]@{ sourceId = $identity.ObjId; targetId = $ref.id; targetTypeCode = $ref.typeCode; provenance = 'typedForwardRefs'; path = 'ForwardRefs'; resolved = $resolved })
                if (-not $resolved) { $issues.Add([pscustomobject]@{ reason = 'typed_resource_target_unresolved'; sourceId = $identity.ObjId; targetId = $ref.id; targetTypeCode = $ref.typeCode }) }
            }
        } catch { $forwardFailures.Add([pscustomobject]@{ id = $identity.ObjId; reason = 'typed_forward_decode_failed'; detail = $_.Exception.Message }) }
    }
    foreach ($ref in $backRefs) {
        # The SQL table records referenced object in ObjSource and its dependent in ObjDest.
        $edges.Add([pscustomobject]@{ sourceId = $ref.ObjDest; targetId = $ref.ObjSource; targetTypeCode = $basic[[string]$ref.ObjSource].ObjTypeCode; provenance = 'sqlBackReference'; path = [string]$ref.BackRefId; resolved = ($basic.ContainsKey([string]$ref.ObjSource) -and $basic.ContainsKey([string]$ref.ObjDest) -and $basic[[string]$ref.ObjDest].ObjTypeCode -eq $ref.ObjDestTypeCode) })
    }
    $blobFailures = [Collections.Generic.List[object]]::new()
    foreach ($family in @('controls', 'screens', 'dynamics', 'parameters')) {
        foreach ($row in $rows[$family]) {
            $read = $native["$family/$($row.Id)"]
            if ($read.error -or ($read -and -not $read.decoded.complete) -or (-not $read -and $family -cne 'parameters')) { $blobFailures.Add([pscustomobject]@{ family = $family; id = $row.Id; error = $(if (-not $read) { 'native_blob_unavailable' } else { $read.error }); issues = $read.decoded.issues }) }
            foreach ($ref in @($read.decoded.objectReferences | Where-Object { $null -ne $_ -and [Guid]$_.id -ne [Guid]::Empty })) {
                $target = $basic[[string]$ref.id]
                $typeName = if ($target) { $types[[string]$target.ObjTypeCode].TypeName }
                $edges.Add([pscustomobject]@{ sourceId = $row.Id; targetId = $ref.id; targetTypeCode = $(if ($target) { $target.ObjTypeCode }); provenance = "native/$family"; path = $ref.path; nativeType = $ref.type; resolved = ($null -ne $target -and $typeName -ceq $ref.type) })
            }
        }
    }
    foreach ($image in $rows.images) {
        if ($image.DefaultInternalImageHandle -and [Guid]$image.DefaultInternalImageHandle -ne [Guid]::Empty) {
            $edges.Add([pscustomobject]@{ sourceId = $image.basicId; targetId = $image.DefaultInternalImageHandle; targetTypeCode = $image.HmiInternalImageType; provenance = 'imageDefault'; path = 'DefaultInternalImageHandle'; resolved = ($basic.ContainsKey([string]$image.DefaultInternalImageHandle) -and $basic[[string]$image.DefaultInternalImageHandle].ObjTypeCode -eq $image.HmiInternalImageType) })
        }
        foreach ($slot in 0..31) {
            $value = $image.("Language$slot")
            if ($null -ne $value -and [string]$value -ne '' -and [string]$value -ne [string][Guid]::Empty) {
                $edges.Add([pscustomobject]@{ sourceId = $image.basicId; targetId = [string]$value; targetTypeCode = $image.HmiInternalImageType; provenance = 'imageLanguage'; path = "Language$slot"; resolved = ($basic.ContainsKey([string]$value) -and $basic[[string]$value].ObjTypeCode -eq $image.HmiInternalImageType) })
            }
        }
    }
    foreach ($range in $rows.textRanges) {
        $edges.Add([pscustomobject]@{ sourceId = $range.Id; targetId = $range.EntryHandleId; targetTypeCode = $range.EntryHandleType; provenance = 'textListRange'; path = 'EntryHandleId'; resolved = ($basic.ContainsKey([string]$range.EntryHandleId) -and $basic[[string]$range.EntryHandleId].ObjTypeCode -eq $range.EntryHandleType) })
    }
    foreach ($parameter in $rows.parameters) {
        if ($parameter.HmiObjectValueId -and [Guid]$parameter.HmiObjectValueId -ne [Guid]::Empty) {
            $edges.Add([pscustomobject]@{ sourceId = $parameter.Id; targetId = $parameter.HmiObjectValueId; targetTypeCode = $parameter.HmiObjectValueType; provenance = 'parameterObject'; path = 'HmiObjectValueId'; resolved = ($basic.ContainsKey([string]$parameter.HmiObjectValueId) -and $basic[[string]$parameter.HmiObjectValueId].ObjTypeCode -eq $parameter.HmiObjectValueType) })
        }
    }
    $sqlTextReferences = Get-SmartSqlTextReferenceAudit $Context $basic
    foreach ($edge in $sqlTextReferences.edges) { $edges.Add($edge) }
    $orderedEdges = @($edges.ToArray() | Sort-Object targetId, provenance, sourceId, path)
    $byTarget = Get-SmartInventoryBuckets $orderedEdges targetId
    $internalIndex = Get-SmartInventoryIndex $rows.internalImages basicId
    # Identity and source provenance stay available to consumers of the audit.
    $resourceIdentity = {
        param($Id)
        $b = $basic[[string]$Id]
        [pscustomobject]@{ id = $Id; name = $b.ObjName; typeCode = $b.ObjTypeCode; typeName = $types[[string]$b.ObjTypeCode].TypeName; parentId = $b.ParentId; parentTypeCode = $b.ObjParentTypeCode; containerId = $b.ContainerId; containerType = $b.ContainerType; deviceNumber = $b.DeviceNumber; ownerForwardRefs = $b.ForwardRefs }
    }
    $textReports = @($rows.texts | ForEach-Object {
        $row = $_; $read = $native["text/$($row.Id)"]; $consumers = @(Get-SmartInventoryBucket $byTarget $row.Id)
        $consumerIds = @($consumers.sourceId | Sort-Object -Unique)
        [pscustomobject]@{ identity = & $resourceIdentity $row.Id; textType = $row.TextType; isFormattedText = $row.IsFormattedText; isSystemMessageText = $row.IsSystemMessageText; isMultiline = $row.IsMultiline; fontListId = $row.HmiFontListId; hashtable = Get-SmartResourceBytes $row.TextHashtable; miscellaneousHashtable = Get-SmartResourceBytes $row.MiscellaneousHashtable; native = $read.decoded; nativeError = $read.error; languageCaches = @(foreach ($slot in 0..31) { [pscustomobject]@{ slot = $slot; value = $row.("Language$slot") } }); hashcodes = @(foreach ($slot in 0..3) { $row.("Hashcode$slot") }); consumers = $consumers; consumerIds = $consumerIds; shared = $consumerIds.Count -gt 1; writeContract = 'Read-only discovery; language and consumer closure require a separate write plan' }
    })
    $internalReports = @($rows.internalImages | ForEach-Object {
        $row = $_; $read = $native["image/$($row.basicId)"]
        [pscustomobject]@{ identity = & $resourceIdentity $row.basicId; imageType = $row.ImageType; fileExtension = $row.FileExtension; cache = Get-SmartResourceBytes $row.Image; oleStream = Get-SmartResourceBytes $row.OleStream; native = $read.decoded; nativeError = $read.error; consumers = @(Get-SmartInventoryBucket $byTarget $row.basicId) }
    })
    $imageReports = @($rows.images | ForEach-Object {
        $row = $_; $internal = $internalIndex[[string]$row.DefaultInternalImageHandle]; $read = $native["image/$($row.DefaultInternalImageHandle)"]
        $consumers = @(Get-SmartInventoryBucket $byTarget $row.basicId)
        $consumerIds = @($consumers.sourceId | Sort-Object -Unique)
        $reasons = [Collections.Generic.List[string]]::new()
        if (-not $internal -or $read.error -or -not $read.decoded.decoded) { $reasons.Add('supported_png_decode_unavailable') }
        if ($row.ImagePath -cne '') { $reasons.Add('external_or_nonempty_image_path') }
        if ($null -ne $internal.Image) { $reasons.Add('nonnull_decoded_image_cache') }
        if ($consumerIds.Count -ne 1) { $reasons.Add('image_consumer_not_unique') }
        if ($blobFailures.Count -or $forwardFailures.Count) { $reasons.Add('reference_observation_incomplete') }
        [pscustomobject]@{ identity = & $resourceIdentity $row.basicId; internalImageId = $row.DefaultInternalImageHandle; internalImageType = $row.HmiInternalImageType; imagePath = $row.ImagePath; languageHandles = @(foreach ($slot in 0..31) { [pscustomobject]@{ slot = $slot; value = $row.("Language$slot") } }); consumers = $consumers; consumerIds = $consumerIds; native = $read.decoded; nativeError = $read.error; replacementDiscovery = @{ imageId = $row.basicId; internalImageId = $row.DefaultInternalImageHandle; beforePngSha256 = $read.decoded.pngSha256; rejectionReasons = $reasons.ToArray(); scope = 'Discovery fields only; Patch must independently validate complete ownership, references, device, layers and asset' } }
    })
    $listReports = @($rows.textLists | ForEach-Object {
        $row = $_; $listRanges = @($rows.textRanges | Where-Object { $basic[[string]$_.Id].ParentId -eq $row.Id })
        [pscustomobject]@{ identity = & $resourceIdentity $row.Id; listType = $row.ListType; listRange = $row.ListRange; entriesCount = $row.EntriesCount; countMatches = $row.EntriesCount -eq $listRanges.Count; ranges = @($listRanges | ForEach-Object { [pscustomobject]@{ identity = & $resourceIdentity $_.Id; from = $_.RangeFrom; to = $_.RangeTo; rangeType = $_.RangeType; entryId = $_.EntryHandleId; entryTypeCode = $_.EntryHandleType; consumers = @(Get-SmartInventoryBucket $byTarget $_.Id) } }); consumers = @(Get-SmartInventoryBucket $byTarget $row.Id); bindingScope = 'List configuration and SymbolicIO ProcessValue/tag binding are separate contracts' }
    })
    $parameterIndex = Get-SmartInventoryIndex $rows.parameters Id
    $registrations = Get-SmartInventoryIndex $rows.functionRegistrations Id
    $actions = @($Inventory.functionEntries | ForEach-Object {
        $entry = $_; $registration = $registrations[[string]$entry.functionId]
        $parameters = @($entry.parameters | Sort-Object position | ForEach-Object {
            $row = $parameterIndex[[string]$_.id]; $read = $native["parameters/$($_.id)"]; $target = $basic[[string]$_.objectId]
            [pscustomobject]@{ id = $_.id; position = $_.position; objectId = $_.objectId; objectTypeCode = $_.objectTypeCode; objectTypeName = $(if ($target) { $types[[string]$target.ObjTypeCode].TypeName }); rawNativeValue = Get-SmartResourceBytes $row.NativeValueByteBlob; native = $read.decoded; nativeError = $read.error }
        })
        $registeredName = if ($registration) { $basic[[string]$registration.Id].ObjName }
        $popup = @($parameters | Where-Object { $_.objectTypeName -match 'Popup' }).Count -gt 0 -or $registeredName -match 'Popup'
        [pscustomobject]@{ id = $entry.id; functionId = $entry.functionId; listId = $entry.listId; eventId = $entry.eventId; ownerId = $entry.ownerId; position = $entry.position; registrationName = $registeredName; registration = $registration; parameters = $parameters; duplicateParameterPositions = @($parameters | Group-Object position | Where-Object Count -gt 1 | ForEach-Object Name); popupCandidate = $popup; popupWriteSupported = $false; popupLimitation = 'Observation only; no independently validated Popup parameter or write contract, never infer missing tail constants' }
    })
    foreach ($failure in $forwardFailures) { $issues.Add($failure) }
    foreach ($failure in $blobFailures) { $issues.Add([pscustomobject]@{ reason = 'native_reference_observation_incomplete'; observation = $failure }) }
    foreach ($failed in @($native.Values | Where-Object error)) { $issues.Add([pscustomobject]@{ reason = 'resource_native_decode_failed'; key = $failed.key; error = $failed.error }) }
    $popupTypes = @($types.Values | Where-Object TypeName -match 'Popup' | Sort-Object TypeCode)
    $popupObjects = @($basic.Values | Where-Object { $types[[string]$_.ObjTypeCode].TypeName -match 'Popup' } | Sort-Object ObjId | ForEach-Object { & $resourceIdentity $_.ObjId })
    $popupRegistrations = @($rows.functionRegistrations | Where-Object { $basic[[string]$_.Id].ObjName -match 'Popup' } | ForEach-Object { [pscustomobject]@{ identity = & $resourceIdentity $_.Id; registration = $_ } })
    $symbolic = @($rows.controls | Where-Object HmiSubType -ceq 'SymbolicIOField' | ForEach-Object {
        $row = $_; $read = $native["controls/$($row.Id)"]
        [pscustomobject]@{ identity = & $resourceIdentity $row.Id; listHandles = @($read.decoded.objectReferences | Where-Object { $_.type -ceq 'Siemens.Simatic.Hmi.Utah.Text.HmiTextList' }); nativeConfiguration = $read.decoded; nativeError = $read.error; propertyBindings = @($Inventory.bindings | Where-Object { $_.ownerId -eq $row.Id }); scope = 'List selection/display configuration and ProcessValue/tag binding are separate stored chains; observation is not a write approval' }
    })
    $appearances = @($Inventory.bindings | Where-Object subtype -match 'Appearance' | ForEach-Object { [pscustomobject]@{ binding = $_; nativeData = $native["dynamics/$($_.id)"].decoded; nativeError = $native["dynamics/$($_.id)"].error } })
    $groups = @($rows.controls | Where-Object HmiSubType -ceq 'Group' | ForEach-Object { [pscustomobject]@{ identity = & $resourceIdentity $_.Id; nativeData = $native["controls/$($_.Id)"].decoded; nativeError = $native["controls/$($_.Id)"].error } })
    return [pscustomobject]@{
        version = 1; resources = @{ texts = $textReports; images = $imageReports; internalImages = $internalReports; textLists = $listReports }
        contracts = @{ referenceEdges = $orderedEdges; sqlTextReferences = $sqlTextReferences.coverage; readBounds = $readBounds.ToArray(); actions = $actions; appearance = $appearances; groups = $groups; symbolicIO = $symbolic; popupDiscovery = @{ typeMappings = $popupTypes; livePopupObjects = $popupObjects; popupFunctionRegistrations = $popupRegistrations; candidateActionIds = @($actions | Where-Object popupCandidate | ForEach-Object id); writeSupported = $false; limitation = 'A type mapping is not a saved Popup sample or a validated invocation. Parameters and missing registrations are never inferred; Popup writes remain refused.' }; screenMembership = @($Inventory.screens | Select-Object id, templateStatus, inheritedTemplateId, membershipAuditComplete, membership); sidecars = @{ scope = 'File snapshot and sidecar completeness are reported by Inspect/prepared manifests; SQL/native audit cannot discover uncopied original sidecars'; additionalSidecarDiscovery = $false } }
        issues = $issues.ToArray()
        coverage = @{ scope = 'session -1, live, nonprototype objects; resource tables and explicit/native references'; objectCount = $basic.Count; resourceReadFailures = $readFailures.Count; nativeJobs = $jobs.Count; nativeSucceeded = @($native.Values | Where-Object { -not $_.error }).Count; nativeFailed = @($native.Values | Where-Object error).Count; typedForwardFailures = $forwardFailures.Count; referenceBlobIncomplete = $blobFailures.Count; sqlTextGuidScanComplete = $sqlTextReferences.coverage.complete; danglingBackReferenceCount = $danglingBackRefs.Count; unknownOpaqueSurfaces = @('Address/device/connection/recipe/tag/library binary data', 'Text/UIText miscellaneous hash tables', 'non-GUID string identifiers and uncopied sidecars'); referenceSources = @('all live typed ForwardRefs', 'live endpoint SQL BackReferences', 'all screen/screen-item/dynamic/parameter native blobs', 'all dbo uniqueidentifier columns matching live Text IDs except owner identity', 'image default/language handles', 'TextList range handles', 'parameter object handles'); referenceClosureClaim = 'Only listed sources; opaque fields outside these contracts and omitted sidecars are not proven'; textCount = $textReports.Count; imageCount = $imageReports.Count; internalImageCount = $internalReports.Count; textListCount = $listReports.Count; actionCount = $actions.Count; popupCandidates = @($actions | Where-Object popupCandidate).Count; multiLanguageRead = $true; multiLanguageWrite = $false; projectWrites = $false; engineeringHostStarted = $false; compiled = $false }
    }
}

function Get-SmartSqlTextReferenceAudit {
    param($Context, $Basic)
    $metadata = @(Invoke-SmartQuery $Context "SELECT t.name AS tableName,c.name AS columnName,ty.name AS dataType FROM sys.tables t JOIN sys.schemas s ON s.schema_id=t.schema_id JOIN sys.columns c ON c.object_id=t.object_id JOIN sys.types ty ON ty.user_type_id=c.user_type_id WHERE s.name='dbo' ORDER BY t.name,c.column_id;")
    if (-not $metadata.Count) { throw 'Resource SQL metadata is empty' }
    $edges = [Collections.Generic.List[object]]::new()
    $columns = [Collections.Generic.List[object]]::new()
    foreach ($table in @($metadata | Group-Object tableName)) {
        $tableName = [string]$table.Name
        if ($tableName -notmatch '^[A-Za-z][A-Za-z0-9_]*$') { throw 'Unsafe metadata table name' }
        # This table reverses the usual dependent/target direction. It is already
        # read in full as ObjDest -> ObjSource, including dangling endpoints.
        if ($tableName -ceq 'HmiBackReferenceTable') { continue }
        $ownerKey = $null
        foreach ($candidate in @('ObjId', 'basicId', 'Id', 'TagId')) {
            if (@($table.Group | Where-Object { $_.columnName -ceq $candidate -and $_.dataType -ceq 'uniqueidentifier' }).Count -eq 1) { $ownerKey = $candidate; break }
        }
        $sessionColumn = if ('SessionId' -cin $table.Group.columnName) { 'SessionId' } elseif ('FkColSessionId' -cin $table.Group.columnName) { 'FkColSessionId' }
        $filters = [Collections.Generic.List[string]]::new()
        if ($sessionColumn) { $filters.Add("s.[$sessionColumn]=-1") }
        foreach ($flag in @('Deleted', 'Destroyed', 'Prototype')) { if ($flag -cin $table.Group.columnName) { $filters.Add("s.[$flag]=0") } }
        $scope = if ($filters.Count) { ' AND ' + ($filters -join ' AND ') } else { '' }
        foreach ($column in @($table.Group | Where-Object { $_.dataType -ceq 'uniqueidentifier' -and $_.columnName -cne $ownerKey })) {
            $name = [string]$column.columnName
            if ($name -notmatch '^[A-Za-z][A-Za-z0-9_]*$') { throw 'Unsafe metadata column name' }
            $source = if ($ownerKey) { "s.[$ownerKey]" } else { 'CAST(NULL AS uniqueidentifier)' }
            # Join to live Text identities avoids guesses based on the GUID column name.
            $sql = "SELECT $source AS sourceId,s.[$name] AS targetId FROM dbo.[$tableName] s JOIN dbo.HmiTextTable t ON t.Id=s.[$name] AND t.FkColSessionId=-1 JOIN dbo.HmiBasicTable b ON b.ObjId=t.Id AND b.SessionId=-1 AND b.Deleted=0 AND b.Destroyed=0 AND b.Prototype=0 WHERE 1=1$scope;"
            $references = @(Invoke-SmartQuery $Context $sql)
            $columns.Add([pscustomobject]@{ table = $tableName; column = $name; ownerKey = $ownerKey; sessionColumn = $sessionColumn; matches = $references.Count })
            foreach ($reference in $references) {
                # Rows without a live Basic owner remain observable unknown consumers.
                $edges.Add([pscustomobject]@{ sourceId = $reference.sourceId; targetId = $reference.targetId; targetTypeCode = $Basic[[string]$reference.targetId].ObjTypeCode; provenance = 'sqlGuidColumn'; path = "$tableName.$name"; resolved = $Basic.ContainsKey([string]$reference.sourceId) })
            }
        }
    }
    return [pscustomobject]@{ edges = $edges.ToArray(); coverage = @{ complete = $true; tableCount = @($metadata.tableName | Sort-Object -Unique).Count; columns = $columns.ToArray(); normalizedTables = @('HmiBackReferenceTable: all undeleted rows read separately as ObjDest dependent -> ObjSource target, including dangling endpoints'); scope = 'All other dbo uniqueidentifier columns except selected owner identity, stored session -1 and deletion/prototype flags where present; unknown owners retained'; opaqueBinaryAndStringReferencesProven = $false } }
}

function Get-SmartResourceConsumerAudit {
    param($Context, [Parameter(Mandatory)][Guid]$TargetId, $ResourceAudit)
    if (-not $ResourceAudit) {
        $inventory = Get-SmartProjectInventory $Context
        $ResourceAudit = if ($inventory.resourceAudit) { $inventory.resourceAudit } else { Get-SmartResourceAudit $Context $inventory }
    }
    $consumers = @($ResourceAudit.contracts.referenceEdges | Where-Object { [string]$_.targetId -eq [string]$TargetId })
    $complete = $ResourceAudit.coverage.typedForwardFailures -eq 0 -and $ResourceAudit.coverage.referenceBlobIncomplete -eq 0 -and $ResourceAudit.coverage.resourceReadFailures -eq 0 -and $ResourceAudit.coverage.sqlTextGuidScanComplete
    $targetIssues = @($consumers | Where-Object { -not $_.resolved } | ForEach-Object { [pscustomobject]@{ reason = 'unresolved_target_consumer'; reference = $_ } })
    if ($targetIssues.Count) { $complete = $false }
    [pscustomobject]@{ targetId = $TargetId; complete = $complete; consumers = $consumers; referenceEdges = $ResourceAudit.contracts.referenceEdges; issues = $targetIssues; coverage = $ResourceAudit.coverage; limitation = 'Complete only for the listed stored reference protocols; opaque binary/string fields outside them are not proven' }
}
