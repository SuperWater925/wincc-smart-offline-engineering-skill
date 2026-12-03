# SPDX-License-Identifier: MIT
function ConvertFrom-SmartTypedReferences {
    param($Encoded)
    if ($null -eq $Encoded -or $Encoded -ceq '') { return }
    $bytes = [Convert]::FromBase64String($Encoded)
    if (-not [BitConverter]::IsLittleEndian -or $bytes.Length % 20 -ne 0) {
        throw 'ForwardRefs is not a sequence of 20-byte little-endian typed references'
    }
    for ($offset = 0; $offset -lt $bytes.Length; $offset += 20) {
        [pscustomobject]@{
            typeCode = [BitConverter]::ToInt32($bytes, $offset)
            id = [Guid]::new([byte[]]($bytes[($offset + 4)..($offset + 19)]))
        }
    }
}

function Get-SmartInventoryIndex {
    param([object[]]$Rows, [string]$Key)
    $index = @{}
    foreach ($row in $Rows) {
        $value = [string]$row.$Key
        if ($index.ContainsKey($value)) { throw "Duplicate persisted identity in inventory: $Key=$value" }
        $index[$value] = $row
    }
    return $index
}

function Get-SmartInventoryBuckets {
    param([object[]]$Rows, [string]$Key)
    $index = @{}
    foreach ($row in $Rows) {
        $value = [string]$row.$Key
        if (-not $index.ContainsKey($value)) { $index[$value] = [Collections.Generic.List[object]]::new() }
        $index[$value].Add($row)
    }
    return $index
}

function Get-SmartInventoryBucket {
    param($Index, $Key)
    $bucket = $Index[[string]$Key]
    if ($null -ne $bucket) { return $bucket.ToArray() }
}

function New-SmartInventoryNativeJob {
    param([string]$Kind, $Id, [string]$Blob)
    $job = @{ key = "$Kind/$Id"; kind = $Kind }
    if ($Kind -eq 'layerRead') { $job.layerBlob = $Blob }
    else { $job.byteBlob = $Blob }
    return $job
}

function Invoke-SmartInventoryNativeJobs {
    param($Context, $Jobs)
    $results = @{}
    for ($start = 0; $start -lt $Jobs.Count; $start += 32) {
        $count = [Math]::Min(32, $Jobs.Count - $start)
        $batch = $Jobs.GetRange($start, $count).ToArray()
        $report = Invoke-SmartNative -Context $Context -Operation inventoryBatchRead -Payload @{ items = $batch }
        $byKey = Get-SmartInventoryIndex @($report.results) key
        if ($byKey.Count -ne $batch.Count) { throw 'Native inventory response count differs' }
        foreach ($job in $batch) {
            if (-not $byKey.ContainsKey($job.key)) { throw 'Native inventory omitted a requested item' }
            $results[$job.key] = $byKey[$job.key]
        }
    }
    return $results
}

function Get-SmartScreenInventoryMembership {
    param($Screen, $Native, $Items, $ItemsByParent, $Basic)
    $issues = [Collections.Generic.List[object]]::new()
    $members = [Collections.Generic.List[object]]::new()
    $seen = [Collections.Generic.HashSet[Guid]]::new()
    $direct = @(Get-SmartInventoryBucket $ItemsByParent $Screen.Id | ForEach-Object { [string]$_.Id })
    $layerResult = $Native["layerRead/$($Screen.Id)"]
    $layers = @($layerResult.decoded.layers)
    if ($layerResult.error -or $layers.Count -ne 33) {
        $issues.Add([pscustomobject]@{ reason = 'layer_decode_unavailable'; detail = $layerResult.error })
        return [pscustomobject]@{ layerSlots = @(); sqlParentItems = $direct; memberIds = @(); issues = $issues.ToArray() }
    }

    # Walk persisted layer and group lists in their stored order, checking each
    # member against the independent SQL parent selection.
    $stack = [Collections.Generic.Stack[object]]::new()
    $layerSlots = [Collections.Generic.List[object]]::new()
    for ($slot = 0; $slot -lt $layers.Count; $slot++) {
        $layerSlots.Add([pscustomobject]@{ slot = $slot; ids = @($layers[$slot]) })
    }
    for ($slot = $layers.Count - 1; $slot -ge 0; $slot--) {
        for ($n = $layers[$slot].Count - 1; $n -ge 0; $n--) {
            $stack.Push(@{ id = [Guid]$layers[$slot][$n]; parentId = $Screen.Id; slot = $slot })
        }
    }
    while ($stack.Count) {
        $node = $stack.Pop()
        $id = [Guid]$node.id
        if (-not $seen.Add($id)) {
            $issues.Add([pscustomobject]@{ reason = 'repeated_or_cyclic_member'; id = $id; parentId = $node.parentId })
            continue
        }
        $item = $Items[[string]$id]
        $identity = $Basic[[string]$id]
        if ($null -eq $item) {
            $issues.Add([pscustomobject]@{ reason = 'member_does_not_resolve_to_live_screen_item'; id = $id })
            continue
        }
        $members.Add($id)
        if ($identity.ParentId -ne $node.parentId -or $identity.ContainerId -ne $Screen.Id -or
            $identity.DeviceNumber -ne $Basic[[string]$Screen.Id].DeviceNumber) {
            $issues.Add([pscustomobject]@{ reason = 'member_parent_container_or_device_mismatch'; id = $id; expectedParentId = $node.parentId })
        }
        if ($node.slot -ge 0 -and ($null -eq $item.Layer -or [int]$item.Layer + 1 -ne $node.slot)) {
            $issues.Add([pscustomobject]@{ reason = 'layer_column_and_slot_differ'; id = $id; column = $item.Layer; slot = $node.slot })
        }
        if ($item.HmiSubType -cne 'Group') { continue }
        $group = $Native["groupRead/$id"]
        if ($group.error -or -not $group.decoded.decoded) {
            $issues.Add([pscustomobject]@{ reason = 'group_decode_unavailable'; id = $id; detail = $group.error })
            continue
        }
        $groupIds = @($group.decoded.members)
        foreach ($child in @(Get-SmartInventoryBucket $ItemsByParent $id)) {
            if ([string]$child.Id -notin $groupIds) {
                $issues.Add([pscustomobject]@{ reason = 'group_child_missing_from_native_list'; id = $child.Id; groupId = $id })
            }
        }
        for ($n = $groupIds.Count - 1; $n -ge 0; $n--) {
            $stack.Push(@{ id = [Guid]$groupIds[$n]; parentId = $id; slot = -1 })
        }
    }
    $layerIds = @($layers | ForEach-Object { $_ })
    foreach ($id in $direct) {
        if ([string]$id -notin $layerIds) {
            $issues.Add([pscustomobject]@{ reason = 'direct_child_missing_from_layer_slots'; id = $id })
        }
    }
    return [pscustomobject]@{
        layerSlots = $layerSlots.ToArray(); sqlParentItems = $direct; memberIds = $members.ToArray(); issues = $issues.ToArray()
    }
}

function Get-SmartInventoryOwnedClosure {
    param([Guid]$RootId, $Children, $Basic, $BackRefs)
    $owned = [Collections.Generic.List[Guid]]::new()
    $seen = [Collections.Generic.HashSet[Guid]]::new()
    $queue = [Collections.Generic.Queue[Guid]]::new()
    $issues = [Collections.Generic.List[object]]::new()
    $queue.Enqueue($RootId)
    while ($queue.Count) {
        $id = $queue.Dequeue()
        if (-not $seen.Add($id)) {
            $issues.Add([pscustomobject]@{ reason = 'cyclic_sql_ownership'; id = $id })
            continue
        }
        $owned.Add($id)
        foreach ($child in @(Get-SmartInventoryBucket $Children $id)) {
            if ($child.ContainerId -ne $RootId -or
                $child.ContainerType -ne $Basic[[string]$RootId].ObjTypeCode -or
                $child.ObjParentTypeCode -ne $Basic[[string]$id].ObjTypeCode) {
                $issues.Add([pscustomobject]@{ reason = 'owned_parent_type_or_container_mismatch'; id = $child.ObjId })
            }
            $queue.Enqueue($child.ObjId)
        }
    }
    $external = [Collections.Generic.List[object]]::new()
    foreach ($id in $owned) {
        foreach ($reference in @(Get-SmartInventoryBucket $BackRefs $id)) {
            if (-not $seen.Contains($reference.ObjDest)) { $external.Add($reference) }
        }
    }
    return [pscustomobject]@{ ids = $owned.ToArray(); externalDependents = $external.ToArray(); issues = $issues.ToArray() }
}

function Get-SmartProjectInventory {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Context)

    $typeMap = Get-SmartInventoryIndex @(Invoke-SmartQuery $Context 'SELECT TypeCode,TypeName FROM dbo.HmiTypeTable ORDER BY TypeCode;') TypeCode
    $basicRows = @(Invoke-SmartQuery $Context 'SELECT ObjId,ObjName,ObjTypeCode,ParentId,ObjParentTypeCode,DeviceNumber,ContainerId,ContainerType,Prototype,ForwardRefs FROM dbo.HmiBasicTable WHERE SessionId=-1 AND Deleted=0 AND Destroyed=0 ORDER BY ObjId;')
    $basic = Get-SmartInventoryIndex $basicRows ObjId
    $live = @($basicRows | Where-Object { -not $_.Prototype })
    $children = Get-SmartInventoryBuckets $live ParentId
    $screens = @(Invoke-SmartQuery $Context 'SELECT Id,Number,ScreenDeviceType,ByteBlob,LayerBlob FROM dbo.HmiScreenTable WHERE FkColSessionId=-1 ORDER BY Number,Id;' | Where-Object { $basic.ContainsKey([string]$_.Id) -and -not $basic[[string]$_.Id].Prototype })
    $items = @(Invoke-SmartQuery $Context 'SELECT Id,HmiSubType,Layer,LocationX,LocationY,SizeX,SizeY,ByteBlob FROM dbo.HmiScreenItemTable WHERE FkColSessionId=-1 ORDER BY Id;' | Where-Object { $basic.ContainsKey([string]$_.Id) -and -not $basic[[string]$_.Id].Prototype })
    $itemIndex = Get-SmartInventoryIndex $items Id
    $itemsWithParent = @($items | ForEach-Object { [pscustomobject]@{ Id = $_.Id; ParentId = $basic[[string]$_.Id].ParentId } })
    $itemsByParent = Get-SmartInventoryBuckets $itemsWithParent ParentId
    $dynamics = @(Invoke-SmartQuery $Context 'SELECT Id,HmiSubType,DynamicType,ByteBlob,ScriptHmiObjectId,InputHmiObjectId,OutputHmiObjectId FROM dbo.HmiDynamicTable WHERE FkColSessionId=-1 ORDER BY Id;' | Where-Object { $basic.ContainsKey([string]$_.Id) -and -not $basic[[string]$_.Id].Prototype })
    $tagRows = @(Invoke-SmartQuery $Context 'SELECT t.TagId,t.ConnectionId,t.AddressId,t.DataTypeId,t.ArrayCount,t.IsArray,t.IsStructure,d.AsId,d.AsTypeId,d.ByteCount,d.BitCount,d.IsSigned FROM dbo.HmiTagTable t LEFT JOIN dbo.HmiDataTypeTable d ON d.Id=t.DataTypeId AND d.FkColSessionId=t.FkColSessionId WHERE t.FkColSessionId=-1 ORDER BY t.TagId;' | Where-Object { $basic.ContainsKey([string]$_.TagId) -and -not $basic[[string]$_.TagId].Prototype })
    $tagIndex = Get-SmartInventoryIndex $tagRows TagId
    $fonts = @(Invoke-SmartQuery $Context 'SELECT * FROM dbo.HmiFontListTable WHERE FkColSessionId=-1 ORDER BY Id;' | Where-Object { $basic.ContainsKey([string]$_.Id) -and -not $basic[[string]$_.Id].Prototype })
    $fontIndex = Get-SmartInventoryIndex $fonts Id
    $texts = @(Invoke-SmartQuery $Context 'SELECT Id,TextType,IsFormattedText,IsSystemMessageText FROM dbo.HmiTextTable WHERE FkColSessionId=-1 ORDER BY Id;')
    $textIndex = Get-SmartInventoryIndex $texts Id
    $languages = @(Invoke-SmartQuery $Context 'SELECT b.ObjName AS name,l.LanguageNumber AS number FROM dbo.HmiBasicTable b JOIN dbo.HmiProjectLanguageTable l ON l.Id=b.ObjId AND l.FkColSessionId=b.SessionId WHERE b.SessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0 AND l.LanguageNumber>=0 ORDER BY l.LanguageNumber;')
    $backRefs = @(Invoke-SmartQuery $Context 'SELECT BackRefId,ObjSource,ObjDest,ObjDestTypeCode FROM dbo.HmiBackReferenceTable WHERE Deleted=0 ORDER BY BackRefId;')
    $backRefsBySource = Get-SmartInventoryBuckets $backRefs ObjSource
    $backRefsByDest = Get-SmartInventoryBuckets $backRefs ObjDest

    $nativeJobs = [Collections.Generic.List[object]]::new()
    $auditedDevices = [Collections.Generic.HashSet[int]]::new()
    foreach ($screen in $screens) {
        $nativeJobs.Add((New-SmartInventoryNativeJob screenRead $screen.Id $screen.ByteBlob))
        $nativeJobs.Add((New-SmartInventoryNativeJob layerRead $screen.Id $screen.LayerBlob))
        try {
            Assert-SmartAuditedDevice $screen.ScreenDeviceType
            $null = $auditedDevices.Add([int]$basic[[string]$screen.Id].DeviceNumber)
        } catch {
            # Other device contracts remain visible in the SQL inventory.
        }
    }
    $itemJobKinds = @{ Group = 'groupRead'; Rectangle = 'controlRead'; TextField = 'controlRead'; Button = 'buttonRead'; IOField = 'ioRead'; SymbolicIOField = 'controlRead' }
    $styleKinds = @{ Button = 'buttonStyleRead'; IOField = 'ioStyleRead'; SymbolicIOField = 'symbolicIoStyleRead' }
    $screenIndex = Get-SmartInventoryIndex $screens Id
    foreach ($item in $items) {
        $kind = $itemJobKinds[[string]$item.HmiSubType]
        if ($kind) { $nativeJobs.Add((New-SmartInventoryNativeJob $kind $item.Id $item.ByteBlob)) }
        $styleKind = $styleKinds[[string]$item.HmiSubType]
        $containerScreen = $screenIndex[[string]$basic[[string]$item.Id].ContainerId]
        if ($styleKind -and $containerScreen -and $auditedDevices.Contains([int]$basic[[string]$containerScreen.Id].DeviceNumber)) {
            try {
                Assert-SmartAuditedDevice $containerScreen.ScreenDeviceType
                $nativeJobs.Add((New-SmartInventoryNativeJob $styleKind $item.Id $item.ByteBlob))
            } catch {
                # A device number alone does not justify applying this proxy.
            }
        }
    }
    foreach ($dynamic in $dynamics) {
        $nativeJobs.Add((New-SmartInventoryNativeJob dynamicInventoryRead $dynamic.Id $dynamic.ByteBlob))
    }
    $fontKeys = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    foreach ($font in $fonts) {
        foreach ($slot in 0..31) {
            $fontId = $font.("Language$slot")
            if ([string]::IsNullOrWhiteSpace($fontId) -or $fontKeys.ContainsKey($fontId)) { continue }
            $key = 'fontRead/' + $fontKeys.Count
            $fontKeys[$fontId] = $key
            $nativeJobs.Add(@{ key = $key; kind = 'fontRead'; fontDescription = $fontId })
        }
    }
    $native = Invoke-SmartInventoryNativeJobs $Context $nativeJobs
    $forward = @{}
    $referenceIssues = [Collections.Generic.List[object]]::new()
    foreach ($row in $live) {
        try {
            $refs = @(ConvertFrom-SmartTypedReferences $row.ForwardRefs)
            $forward[[string]$row.ObjId] = $refs
            foreach ($ref in $refs) {
                $target = $basic[[string]$ref.id]
                if ($null -eq $target -or $target.ObjTypeCode -ne $ref.typeCode -or -not $typeMap.ContainsKey([string]$ref.typeCode)) {
                    $referenceIssues.Add([pscustomobject]@{ reason = 'typed_forward_target_unresolved'; ownerId = $row.ObjId; target = $ref })
                }
            }
        } catch {
            $referenceIssues.Add([pscustomobject]@{ reason = 'forward_refs_decode_failed'; ownerId = $row.ObjId; detail = $_.Exception.Message })
        }
    }

    $screenReports = [Collections.Generic.List[object]]::new()
    foreach ($screen in $screens) {
        $id = $screen.Id
        $identity = $basic[[string]$id]
        $read = $native["screenRead/$id"]
        $membership = Get-SmartScreenInventoryMembership $screen $native $itemIndex $itemsByParent $basic
        $templates = @($screens | Where-Object { $_.Id -ne $id -and $basic[[string]$_.Id].DeviceNumber -eq $identity.DeviceNumber -and $basic[[string]$_.Id].ObjName -ceq 'Template' } | ForEach-Object { [string]$_.Id })
        $auditedDevice = $false
        try { Assert-SmartAuditedDevice $screen.ScreenDeviceType; $auditedDevice = $true } catch {}
        $templatePolicy = if ($identity.ObjName -ceq 'Template') { 'template_object' }
            elseif ($read.error -or -not $read.decoded.decoded) { 'screen_decode_unavailable' }
            elseif ($read.decoded.usingTemplate -is [bool]) { if ($read.decoded.usingTemplate) { 'explicitly_enabled' } else { 'explicitly_disabled' } }
            elseif ($null -eq $read.decoded.usingTemplate -and $auditedDevice) { 'enabled_by_audited_v5021_default' }
            else { 'device_default_unresolved' }
        $usesTemplate = $templatePolicy -in @('explicitly_enabled', 'enabled_by_audited_v5021_default')
        $templateStatus = if ($usesTemplate -and $templates.Count -ne 1) { 'template_missing_or_ambiguous' } else { $templatePolicy }
        $generationReasons = [Collections.Generic.List[string]]::new()
        if ($screen.Number -le 0 -or $identity.ObjName -ceq 'Template') { $generationReasons.Add('ordinary_numbered_screen_required') }
        if (-not $auditedDevice) { $generationReasons.Add('outside_audited_device_contract') }
        if ($identity.ContainerId -or $identity.ContainerType) { $generationReasons.Add('nonempty_screen_container') }
        if ($read.error -or -not $read.decoded.decoded) { $generationReasons.Add('native_screen_decode_failed') }
        if (@($read.decoded.objectReferences | Where-Object { $null -ne $_ -and [Guid]$_.id -ne [Guid]::Empty }).Count) { $generationReasons.Add('native_screen_has_object_handles') }
        $screenReports.Add([pscustomobject]@{
            id = $id; name = $identity.ObjName; number = $screen.Number; deviceNumber = $identity.DeviceNumber
            parentId = $identity.ParentId; screenDeviceType = $screen.ScreenDeviceType
            width = $read.decoded.screenWidth; height = $read.decoded.screenHeight
            native = $read.decoded; nativeError = $read.error; membership = $membership
            templateStatus = $templateStatus; templatePolicy = $templatePolicy; templateCandidateIds = $templates
            inheritedTemplateId = $(if ($usesTemplate -and $templates.Count -eq 1) { $templates[0] })
            owned = Get-SmartInventoryOwnedClosure $id $children $basic $backRefsBySource
            generationRejectionReasons = $generationReasons.ToArray()
        })
    }
    $screenReportIndex = Get-SmartInventoryIndex $screenReports.ToArray() id
    foreach ($screenReport in $screenReports) {
        $inheritedMembers = @()
        $inheritedComplete = $screenReport.templateStatus -in @('template_object', 'explicitly_disabled')
        if ($screenReport.inheritedTemplateId) {
            $inherited = $screenReportIndex[[string]$screenReport.inheritedTemplateId].membership
            $inheritedMembers = @($inherited.memberIds)
            $inheritedComplete = $inherited.issues.Count -eq 0
        }
        $screenReport | Add-Member -NotePropertyName inheritedMemberIds -NotePropertyValue $inheritedMembers
        $screenReport | Add-Member -NotePropertyName membershipAuditComplete -NotePropertyValue ($inheritedComplete -and $screenReport.membership.issues.Count -eq 0)
    }

    $bindingReports = [Collections.Generic.List[object]]::new()
    foreach ($dynamic in $dynamics) {
        $id = $dynamic.Id
        $identity = $basic[[string]$id]
        $owner = $basic[[string]$identity.ParentId]
        $ownerRefs = @($forward[[string]$identity.ParentId] | Where-Object { $_.id -eq $id })
        $read = $native["dynamicInventoryRead/$id"]
        $issues = [Collections.Generic.List[object]]::new()
        if ($null -eq $owner -or $owner.ObjTypeCode -ne $identity.ObjParentTypeCode -or
            $owner.DeviceNumber -ne $identity.DeviceNumber -or
            ($identity.ContainerId -ne $owner.ContainerId -and $identity.ContainerId -ne $owner.ObjId)) {
            $issues.Add([pscustomobject]@{ reason = 'dynamic_owner_parent_type_container_or_device_mismatch' })
        }
        if ($ownerRefs.Count -ne 1 -or $ownerRefs[0].typeCode -ne $identity.ObjTypeCode) {
            $issues.Add([pscustomobject]@{ reason = 'dynamic_owner_typed_forward_ref_missing_or_inexact'; observed = $ownerRefs })
        }
        if ($read.error) { $issues.Add([pscustomobject]@{ reason = 'native_dynamic_decode_failed'; detail = $read.error }) }
        elseif ($read.decoded.hmiSubType -cne $dynamic.HmiSubType) { $issues.Add([pscustomobject]@{ reason = 'native_dynamic_subtype_differs_from_sql' }) }
        foreach ($trigger in @($read.decoded.triggers | Where-Object { $null -ne $_ })) {
            foreach ($handle in @($trigger.tag, $trigger.cycle)) {
                if ($null -eq $handle -or [Guid]$handle.id -eq [Guid]::Empty) { continue }
                $target = $basic[[string]$handle.id]
                $targetType = if ($target) { $typeMap[[string]$target.ObjTypeCode] }
                if ($null -eq $target -or $targetType.TypeName -cne $handle.type) {
                    $issues.Add([pscustomobject]@{ reason = 'native_trigger_reference_unresolved'; handle = $handle })
                }
                $matched = @(Get-SmartInventoryBucket $backRefsByDest $id | Where-Object { $_.ObjSource -eq [Guid]$handle.id -and $_.ObjDestTypeCode -eq $identity.ObjTypeCode })
                if ($matched.Count -ne 1) {
                    $issues.Add([pscustomobject]@{ reason = 'trigger_back_reference_missing_or_inexact'; handle = $handle; count = $matched.Count })
                }
            }
        }
        $bindingReports.Add([pscustomobject]@{
            id = $id; ownerId = $identity.ParentId; containerId = $identity.ContainerId
            deviceNumber = $identity.DeviceNumber; subtype = $dynamic.HmiSubType; dynamicType = $dynamic.DynamicType
            scriptId = $dynamic.ScriptHmiObjectId; inputId = $dynamic.InputHmiObjectId; outputId = $dynamic.OutputHmiObjectId
            ownerTypedReferences = $ownerRefs; native = $read.decoded; issues = $issues.ToArray()
        })
    }

    $bindingIndex = Get-SmartInventoryIndex $bindingReports.ToArray() id
    $bindingsByOwner = Get-SmartInventoryBuckets $bindingReports.ToArray() ownerId
    $itemReports = [Collections.Generic.List[object]]::new()
    foreach ($item in $items) {
        $id = $item.Id
        $identity = $basic[[string]$id]
        $kind = $itemJobKinds[[string]$item.HmiSubType]
        $read = $null
        if ($kind) { $read = $native["$kind/$id"] }
        $styleKind = $styleKinds[[string]$item.HmiSubType]
        $style = $null
        if ($styleKind) { $style = $native["$styleKind/$id"] }
        $owned = @(Get-SmartInventoryBucket $children $id)
        $bindings = @(Get-SmartInventoryBucket $bindingsByOwner $id)
        $fontIds = @($read.decoded.objectReferences | Where-Object { $_.type -ceq 'Siemens.Simatic.Hmi.Utah.Text.HmiFontList' -and [Guid]$_.id -ne [Guid]::Empty } | ForEach-Object id)
        $reasons = [Collections.Generic.List[string]]::new()
        if ($item.HmiSubType -cnotin @('Rectangle', 'TextField', 'Button', 'IOField')) { $reasons.Add('creation_subtype_outside_generator_scope') }
        if ($read.error -or -not $read.decoded.decoded) { $reasons.Add('native_control_read_unavailable') }
        if ($styleKind -and -not $style.decoded.supported) { $reasons.Add('audited_device_style_unsupported_or_unresolved') }
        if ($item.HmiSubType -cin @('Rectangle', 'Button', 'TextField') -and $identity.ForwardRefs) { $reasons.Add('generator_requires_empty_control_forward_refs') }
        if ($item.HmiSubType -cin @('Rectangle', 'TextField') -and $bindings.Count) { $reasons.Add('static_template_has_owned_events_or_dynamics') }
        if ($item.HmiSubType -ceq 'Rectangle' -and @($read.decoded.objectReferences | Where-Object { $null -ne $_ -and [Guid]$_.id -ne [Guid]::Empty }).Count) {
            $reasons.Add('rectangle_has_unhandled_native_object_references')
        }
        if ($item.HmiSubType -ceq 'Button' -and $read.decoded.mode -ceq 'Invisible') { $reasons.Add('button_is_invisible') }
        if ($item.HmiSubType -ceq 'TextField') {
            $textChildren = @($owned | Where-Object {
                $text = $textIndex[[string]$_.ObjId]
                $text.TextType -ceq 'Screens' -and $text.IsFormattedText -and -not $text.IsSystemMessageText
            })
            if ($textChildren.Count -ne 1) { $reasons.Add('single_formatted_screen_text_child_required') }
        }
        if ($item.HmiSubType -cin @('TextField', 'Button', 'IOField') -and
            ($fontIds.Count -ne 1 -or -not $fontIndex.ContainsKey([string]$fontIds[0]))) { $reasons.Add('live_native_font_reference_required') }
        if ($item.HmiSubType -ceq 'IOField') {
            $simple = @($bindings | Where-Object {
                $parents = @($_.native.parentProperties)
                $triggers = @($_.native.triggers)
                $_.subtype -ceq 'Siemens.Simatic.Hmi.Utah.Dynamics.PropertyTag' -and $_.dynamicType -eq 4 -and
                $_.native.dynamicState -ceq 'Enabled' -and $parents.Count -eq 1 -and $parents[0] -ceq 'ProcessValue' -and
                $triggers.Count -eq 1 -and $triggers[0].tag -and ($null -eq $triggers[0].cycle -or [Guid]$triggers[0].cycle.id -eq [Guid]::Empty) -and
                $tagIndex.ContainsKey([string]$triggers[0].tag.id) -and $_.issues.Count -eq 0
            })
            if ($simple.Count -ne 1 -or $bindings.Count -ne 1) { $reasons.Add('single_audited_process_value_chain_required') }
        }
        $itemReports.Add([pscustomobject]@{
            id = $id; name = $identity.ObjName; subtype = $item.HmiSubType; parentId = $identity.ParentId
            containerId = $identity.ContainerId; deviceNumber = $identity.DeviceNumber; layer = $item.Layer
            layout = @{ x = $item.LocationX; y = $item.LocationY; width = $item.SizeX; height = $item.SizeY }
            ownedChildIds = @($owned | ForEach-Object { [string]$_.ObjId }); dynamicIds = @($bindings | ForEach-Object { [string]$_.id })
            native = $read.decoded; nativeError = $read.error; deviceStyle = $style.decoded; deviceStyleError = $style.error; fontIds = $fontIds
            ownerForwardRefs = $identity.ForwardRefs
            typedForwardReferences = @($forward[[string]$id] | Where-Object { $null -ne $_ })
            generationRejectionReasons = $reasons.ToArray()
        })
    }

    $entries = @(Invoke-SmartQuery $Context 'SELECT Id,FunctionId,Position FROM dbo.HmiFunctionListEntryTable WHERE FkColSessionId=-1 ORDER BY Position,Id;' | Where-Object { $basic.ContainsKey([string]$_.Id) -and -not $basic[[string]$_.Id].Prototype })
    $lists = Get-SmartInventoryIndex @(Invoke-SmartQuery $Context 'SELECT Id FROM dbo.HmiFunctionListTable WHERE FkColSessionId=-1 ORDER BY Id;') Id
    $parameterRows = @(Invoke-SmartQuery $Context 'SELECT Id,HmiObjectValueId,HmiObjectValueType,Position FROM dbo.HmiParameterInstanceTable WHERE FkColSessionId=-1 ORDER BY Position,Id;' | Where-Object { $basic.ContainsKey([string]$_.Id) -and -not $basic[[string]$_.Id].Prototype })
    $paramsByEntry = Get-SmartInventoryBuckets @($parameterRows | ForEach-Object {
        [pscustomobject]@{ id = $_.Id; entryId = $basic[[string]$_.Id].ParentId; position = $_.Position; objectId = $_.HmiObjectValueId; objectTypeCode = $_.HmiObjectValueType }
    }) entryId
    $entryReports = @($entries | ForEach-Object {
        $entry = $_
        $listId = $basic[[string]$entry.Id].ParentId
        $scriptId = $basic[[string]$listId].ParentId
        $event = $bindingIndex[[string]$scriptId]
        $params = @(Get-SmartInventoryBucket $paramsByEntry $entry.Id)
        $setValue = $false
        $reasons = [Collections.Generic.List[string]]::new()
        if ($entry.FunctionId) {
            try { $null = Assert-SmartSetValueEntryTemplate @($entry); $setValue = $true }
            catch { $reasons.Add('function_identity_outside_set_value_scope') }
        } else { $reasons.Add('empty_editor_slot') }
        if (-not $lists.ContainsKey([string]$listId) -or
            -not $event -or $event.scriptId -ne $listId -or $event.subtype -cne 'Siemens.Simatic.Hmi.Utah.Dynamics.EventScript') { $reasons.Add('event_script_list_chain_missing') }
        $parents = @($event.native.parentProperties)
        if ($parents.Count -ne 1 -or $parents[0] -cne 'OnButtonDown') { $reasons.Add('event_is_not_button_down') }
        if ($params.Count -ne 2 -or $params[0].position -ne 0 -or $params[1].position -ne 1) { $reasons.Add('two_ordered_parameter_slots_required') }
        [pscustomobject]@{
            id = $entry.Id; functionId = $entry.FunctionId; position = $entry.Position; listId = $listId
            eventId = $scriptId; ownerId = $event.ownerId; deviceNumber = $basic[[string]$entry.Id].DeviceNumber
            isSetValueIdentity = $setValue; parameters = $params; generationRejectionReasons = $reasons.ToArray()
        }
    })

    return [pscustomobject]@{
        version = 1; scope = 'persisted session -1 live objects and selected native data contracts'; projectWrites = $false
        nativeDecodeFailures = @($native.Values | Where-Object { $_.error } | Sort-Object key)
        languages = $languages; screens = $screenReports.ToArray(); controls = $itemReports.ToArray(); bindings = $bindingReports.ToArray()
        functionEntries = $entryReports; typedReferenceIssues = $referenceIssues.ToArray()
        tags = @($tagRows | ForEach-Object {
            [pscustomobject]@{
                id = $_.TagId; name = $basic[[string]$_.TagId].ObjName; deviceNumber = $basic[[string]$_.TagId].DeviceNumber
                connectionId = $_.ConnectionId; addressId = $_.AddressId; dataTypeId = $_.DataTypeId
                asId = $_.AsId; asTypeId = $_.AsTypeId; byteCount = $_.ByteCount; bitCount = $_.BitCount
                isSigned = $_.IsSigned; arrayCount = $_.ArrayCount; isArray = $_.IsArray; isStructure = $_.IsStructure
            }
        })
        fonts = @($fonts | ForEach-Object {
            $font = $_
            [pscustomobject]@{
                id = $font.Id; name = $basic[[string]$font.Id].ObjName
                languageFontIds = @(foreach ($slot in 0..31) {
                    $value = $font.("Language$slot")
                    if ([string]::IsNullOrWhiteSpace($value)) { continue }
                    $readFont = $native[$fontKeys[$value]]
                    [pscustomobject]@{ slot = $slot; fontId = $value; native = $readFont.decoded; nativeError = $readFont.error }
                })
            }
        })
        engineering_host_loaded = $false; compiled = $false
    }
}
