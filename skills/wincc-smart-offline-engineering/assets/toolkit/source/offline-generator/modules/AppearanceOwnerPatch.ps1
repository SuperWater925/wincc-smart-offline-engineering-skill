# SPDX-License-Identifier: MIT
function Assert-SmartAppearanceOwnerRefPreimage {
    param($Encoded)
    if ($null -eq $Encoded) { return }
    if ($Encoded -isnot [string]) { throw 'beforeForwardRefs must be null or a Base64 string' }
    try { $raw = [Convert]::FromBase64String($Encoded) }
    catch { throw 'beforeForwardRefs is not valid Base64' }
    if ($Encoded -cne [Convert]::ToBase64String($raw) -or $raw.Length % 20 -ne 0) {
        throw 'beforeForwardRefs must use canonical Base64 for complete typed references'
    }
}

function Get-SmartAppearanceOwnerTarget {
    param($Context, $Spec, $ExpectedForwardRefs, [switch]$After)
    $screenId = [Guid]$Spec.screenId
    $controlId = [Guid]$Spec.controlId
    $dynamicId = [Guid]$Spec.dynamicId
    $screens = @(Invoke-SmartQuery $Context 'SELECT b.ObjTypeCode,b.ObjName,b.DeviceNumber,s.Number,s.ScreenDeviceType,s.ByteBlob,s.LayerBlob FROM dbo.HmiBasicTable b JOIN dbo.HmiScreenTable s ON s.Id=b.ObjId AND s.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0 AND s.Number>0;' @{ id = $screenId })
    if ($screens.Count -ne 1 -or $screens[0].ObjName -eq 'Template') { throw 'Repair requires one live ordinary numbered screen' }
    $screen = $screens[0]
    Assert-SmartOrdinaryScreenType $Context $screen.ObjTypeCode
    Assert-SmartAuditedDevice $screen.ScreenDeviceType
    $items = @(Invoke-SmartQuery $Context 'SELECT b.ObjTypeCode,b.ParentId,b.ObjParentTypeCode,b.ContainerId,b.ContainerType,b.DeviceNumber,b.ForwardRefs,i.HmiSubType,i.Layer,i.ByteBlob FROM dbo.HmiBasicTable b JOIN dbo.HmiScreenItemTable i ON i.Id=b.ObjId AND i.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0;' @{ id = $controlId })
    if ($items.Count -ne 1) { throw 'Repair requires one live control owner' }
    $item = $items[0]
    if ($item.HmiSubType -cne 'Rectangle' -or $item.ParentId -ne $screenId -or $item.ContainerId -ne $screenId -or
        $item.ObjParentTypeCode -ne $screen.ObjTypeCode -or $item.ContainerType -ne $screen.ObjTypeCode -or
        $item.DeviceNumber -ne $screen.DeviceNumber -or $null -eq $item.Layer -or $item.Layer -lt 0 -or $item.Layer -gt 31) {
        throw 'Repair permits only a direct same-device Rectangle member of its named screen'
    }
    $layers = Invoke-SmartNative $Context layerRead @{ layerBlob = $screen.LayerBlob }
    Assert-SmartUniqueLayerMember $layers $controlId ([int]$item.Layer)
    $control = Invoke-SmartNative $Context controlRead @{ byteBlob = $item.ByteBlob }
    if (-not $control.decoded -or @($control.objectReferences | Where-Object { $null -ne $_ -and [Guid]$_.id -ne [Guid]::Empty }).Count) {
        throw 'Repair requires a Rectangle with no other stored object handles'
    }
    if (($null -eq $item.ForwardRefs) -ne ($null -eq $ExpectedForwardRefs) -or $item.ForwardRefs -cne $ExpectedForwardRefs) {
        throw 'Stored owner ForwardRefs differs from the complete expected preimage'
    }
    $typedRefs = @(ConvertFrom-SmartTypedReferences $item.ForwardRefs)
    if (-not $After -and @($typedRefs | Where-Object { $_.id -eq $dynamicId }).Count) { throw 'Target dynamic owner reference is already present or conflicts by type' }
    if (-not $After -and $typedRefs.Count) { throw 'Rectangle owner has existing references outside this repair contract' }
    if (@(Invoke-SmartQuery $Context 'SELECT BackRefId FROM dbo.HmiBackReferenceTable WHERE (ObjSource=@id OR ObjDest=@id) AND Deleted=0;' @{ id = $controlId }).Count) {
        throw 'Rectangle owner has other back-references outside this repair contract'
    }
    $children = @(Invoke-SmartQuery $Context 'SELECT b.ObjId,b.ObjTypeCode,b.ObjParentTypeCode,b.ContainerId,b.ContainerType,b.DeviceNumber,b.ForwardRefs,d.DynamicType,d.HmiSubType,d.ScriptHmiObjectId,d.InputHmiObjectType,d.InputHmiObjectId,d.OutputHmiObjectType,d.OutputHmiObjectId,d.ByteBlob FROM dbo.HmiBasicTable b LEFT JOIN dbo.HmiDynamicTable d ON d.Id=b.ObjId AND d.FkColSessionId=b.SessionId WHERE b.ParentId=@id AND b.SessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0 ORDER BY b.ObjId;' @{ id = $controlId })
    if ($children.Count -ne 1 -or $children[0].ObjId -ne $dynamicId) { throw 'Rectangle must own only the explicitly named dynamic' }
    $dynamic = $children[0]
    $expectedType = 'Siemens.Simatic.Hmi.Utah.Dynamics.HmiDynamic'
    $typeRows = @(Invoke-SmartQuery $Context 'SELECT TypeCode,TypeName FROM dbo.HmiTypeTable WHERE TypeName IN (@dynamic,@owner,@tag,@datatype,@entry,@connection,@address);' @{
        dynamic = $expectedType; owner = 'Siemens.Simatic.Hmi.Utah.GraphX.HmiScreenItem'
        tag = 'Siemens.Simatic.Hmi.Utah.Tag.HmiTag'; datatype = 'Siemens.Simatic.Hmi.Utah.Tag.HmiDataType'
        entry = 'Siemens.Simatic.Hmi.Utah.Tag.HmiStructureEntry'
        connection = 'Siemens.Simatic.Hmi.Utah.Communication.HmiConnection'
        address = 'Siemens.Simatic.Hmi.Utah.Communication.HmiAddress'
    })
    $types = Get-SmartInventoryIndex $typeRows TypeName
    $dynamicType = $types[$expectedType]
    $ownerType = $types['Siemens.Simatic.Hmi.Utah.GraphX.HmiScreenItem']
    $appearance = 'Siemens.Simatic.Hmi.Utah.Dynamics.Appearance'
    if (-not $dynamicType -or -not $ownerType -or $dynamic.ObjTypeCode -ne $dynamicType.TypeCode -or
        $item.ObjTypeCode -ne $ownerType.TypeCode -or $dynamic.ObjParentTypeCode -ne $item.ObjTypeCode -or
        $dynamic.ContainerId -ne $screenId -or $dynamic.ContainerType -ne $screen.ObjTypeCode -or $dynamic.DeviceNumber -ne $screen.DeviceNumber -or
        $dynamic.DynamicType -ne 1 -or $dynamic.HmiSubType -cne $appearance -or $dynamic.ForwardRefs -or
        $dynamic.ScriptHmiObjectId -or $dynamic.InputHmiObjectType -or $dynamic.InputHmiObjectId -or $dynamic.OutputHmiObjectType -or $dynamic.OutputHmiObjectId) {
        throw 'SQL parent, container, type, or dynamic reference layout is incompatible with Appearance'
    }
    if ($After -and ($typedRefs.Count -ne 1 -or $typedRefs[0].id -ne $dynamicId -or $typedRefs[0].typeCode -ne $dynamic.ObjTypeCode)) {
        throw 'Owner ForwardRefs does not contain exactly the intended stored type and GUID'
    }

    $nativeResult = Invoke-SmartNative $Context inventoryBatchRead @{ items = @(@{ key = 'ownerRepairAppearance'; kind = 'dynamicInventoryRead'; byteBlob = $dynamic.ByteBlob }) }
    $nativeItem = @($nativeResult.results)
    if ($nativeItem.Count -ne 1 -or $nativeItem[0].key -cne 'ownerRepairAppearance') { throw 'Native repair evidence did not resolve to the requested record' }
    $read = $nativeItem[0].decoded
    $triggers = @($read.triggers | Where-Object { $null -ne $_ })
    $trigger = $triggers[0]
    $tagType = 'Siemens.Simatic.Hmi.Utah.Tag.HmiTag'
    $expectedProperties = 'Flashing|AnimationBackColorAttribute|AnimationForeColorAttribute'
    if (-not $read.decoded -or $read.hmiSubType -cne $appearance -or $read.dynamicState -cne 'Enabled' -or -not $read.appearance.auditedBitShape -or
        ($read.parentProperties -join '|') -cne $expectedProperties -or $triggers.Count -ne 1 -or
        $null -eq $trigger.tag -or $trigger.tag.type -cne $tagType -or [Guid]$trigger.tag.id -eq [Guid]::Empty -or
        $null -eq $trigger.cycle -or [Guid]$trigger.cycle.id -ne [Guid]::Empty -or [Guid]$trigger.id -eq [Guid]::Empty) {
        throw "Native Appearance must match the enabled, two-row, no-cycle Bool property contract. $($nativeItem[0].error)"
    }
    $tagId = [Guid]$trigger.tag.id
    $rows = @(Invoke-SmartQuery $Context @'
SELECT b.ObjTypeCode,b.DeviceNumber,t.ConnectionId,t.AddressId,t.StructureEntryId,t.DataTypeId,t.DataTypeType,t.ArrayCount,t.IsArray,t.IsArrayElement,
       t.IsStructure,t.IsStructureElement,t.UseMultiplexing,t.LinearScaling,db.ObjTypeCode AS DataTypeCode,
       d.AsId,d.AsTypeId,d.IsSigned,d.ByteCount,d.BitCount,d.InternalDataType,d.ArrayCount AS DataTypeArrayCount
FROM dbo.HmiBasicTable b
JOIN dbo.HmiTagTable t ON t.TagId=b.ObjId AND t.FkColSessionId=b.SessionId
JOIN dbo.HmiDataTypeTable d ON d.Id=t.DataTypeId AND d.FkColSessionId=t.FkColSessionId
JOIN dbo.HmiBasicTable db ON db.ObjId=d.Id AND db.SessionId=d.FkColSessionId AND db.Deleted=0 AND db.Destroyed=0
WHERE b.ObjId=@id AND b.SessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0;
'@ @{ id = $tagId })
    $tag = $rows[0]
    $tagCode = $types[$tagType].TypeCode
    $dataTypeCode = $types['Siemens.Simatic.Hmi.Utah.Tag.HmiDataType'].TypeCode
    if ($rows.Count -ne 1 -or $null -eq $tagCode -or $null -eq $dataTypeCode -or
        $tag.ObjTypeCode -ne $tagCode -or $tag.DeviceNumber -ne $screen.DeviceNumber -or
        $tag.DataTypeType -ne $dataTypeCode -or $tag.DataTypeCode -ne $dataTypeCode -or $tag.AsTypeId -cne 'Bool' -or $tag.IsSigned -ne $false -or
        $tag.ByteCount -ne 0 -or $tag.BitCount -ne 1 -or $tag.InternalDataType -ne 1 -or $tag.DataTypeArrayCount -ne 1 -or
        $tag.ArrayCount -ne 1 -or $tag.IsArray -ne $false -or $tag.IsArrayElement -ne $false -or
        $tag.IsStructure -ne $false -or $tag.IsStructureElement -isnot [bool] -or $tag.UseMultiplexing -ne $false -or $tag.LinearScaling -ne $false) {
        throw 'Trigger must resolve to a live same-device scalar native Bool without multiplexing or scaling'
    }
    $external = $null
    if ($tag.AsId -ceq 'Internal') {
        if ($tag.ConnectionId -or $tag.AddressId -or $tag.IsStructureElement -or $tag.StructureEntryId) {
            throw 'Internal Bool has an unexpected connection, address, or structure reference'
        }
    } elseif ($tag.AsId -ceq 'SIMATIC S7 Classic') {
        $connectionType = $types['Siemens.Simatic.Hmi.Utah.Communication.HmiConnection']
        $addressType = $types['Siemens.Simatic.Hmi.Utah.Communication.HmiAddress']
        if ($null -eq $connectionType -or $null -eq $addressType -or -not $tag.ConnectionId -or -not $tag.AddressId) {
            throw 'External Bool lacks its typed connection/address identities'
        }
        $connection = @(Invoke-SmartQuery $Context 'SELECT c.Id FROM dbo.HmiConnectionTable c JOIN dbo.HmiBasicTable b ON b.ObjId=c.Id AND b.SessionId=c.FkColSessionId WHERE c.Id=@id AND c.FkColSessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0 AND b.DeviceNumber=@device AND b.ObjTypeCode=@type;' @{ id = $tag.ConnectionId; device = $screen.DeviceNumber; type = $connectionType.TypeCode })
        $address = @(Invoke-SmartQuery $Context 'SELECT a.Id,a.Address,a.DataType FROM dbo.HmiAddressTable a JOIN dbo.HmiBasicTable b ON b.ObjId=a.Id AND b.SessionId=a.FkColSessionId WHERE a.Id=@id AND a.FkColSessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0 AND b.DeviceNumber=@device AND b.ObjTypeCode=@type;' @{ id = $tag.AddressId; device = $screen.DeviceNumber; type = $addressType.TypeCode })
        if ($connection.Count -ne 1 -or $address.Count -ne 1 -or $address[0].DataType -cne 'Bool' -or [string]::IsNullOrWhiteSpace($address[0].Address)) {
            throw 'External Bool lacks a unique live same-device connection and address stored as Bool'
        }
        $external = [pscustomobject]@{
            connectionId = $connection[0].Id; addressId = $address[0].Id; addressType = $address[0].DataType
            addressSha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($address[0].Address)))
        }
        if ($tag.IsStructureElement) {
            $entryType = $types['Siemens.Simatic.Hmi.Utah.Tag.HmiStructureEntry']
            if ($null -eq $entryType -or -not $tag.StructureEntryId) { throw 'Scalar Bool leaf lacks a typed structure-entry identity' }
            $entry = @(Invoke-SmartQuery $Context 'SELECT ObjId FROM dbo.HmiBasicTable WHERE ObjId=@id AND SessionId=-1 AND ObjTypeCode=@type AND Prototype=0 AND Deleted=0 AND Destroyed=0;' @{ id = $tag.StructureEntryId; type = $entryType.TypeCode })
            if ($entry.Count -ne 1) { throw 'Scalar Bool leaf stored structure entry cannot be resolved' }
        } elseif ($tag.StructureEntryId) { throw 'Non-leaf Bool has an unexpected structure entry' }
    } else {
        throw 'The stored Bool driver is outside the audited Internal and SIMATIC S7 Classic shapes'
    }
    $backRefs = @(Invoke-SmartQuery $Context 'SELECT BackRefId,ObjSource,ObjDest,ObjDestTypeCode FROM dbo.HmiBackReferenceTable WHERE (ObjSource=@id OR ObjDest=@id) AND Deleted=0 ORDER BY BackRefId;' @{ id = $dynamicId })
    if ($backRefs.Count -ne 1 -or $backRefs[0].ObjSource -ne $tagId -or $backRefs[0].ObjDest -ne $dynamicId -or
        $backRefs[0].ObjDestTypeCode -ne $dynamic.ObjTypeCode) {
        throw 'Appearance must have the sole exact existing typed tag-to-dynamic BackReference'
    }
    return [pscustomobject]@{
        scope = 'existing Rectangle Appearance owner reference'; typeCode = $dynamic.ObjTypeCode; dynamicId = $dynamicId
        triggerId = $trigger.id; tagId = $tagId; tagBefore = $tag; external = $external; backReferenceId = $backRefs[0].BackRefId
        screenPropertiesSha256 = Get-SmartPatchBlobDigest $screen.ByteBlob; screenLayersSha256 = Get-SmartPatchBlobDigest $screen.LayerBlob
        controlPropertiesSha256 = Get-SmartPatchBlobDigest $item.ByteBlob; appearancePropertiesSha256 = Get-SmartPatchBlobDigest $dynamic.ByteBlob
    }
}

function New-SmartAppearanceOwnerPatchPlan {
    param($Context, $Spec)
    $target = Get-SmartAppearanceOwnerTarget $Context $Spec $Spec.beforeForwardRefs
    $newBytes = [byte[]]([Convert]::FromBase64String([string]$Spec.beforeForwardRefs) + [BitConverter]::GetBytes([int]$target.typeCode) + $target.dynamicId.ToByteArray())
    return [pscustomobject]@{
        Spec = $Spec; Target = $target
        Changes = @([pscustomobject]@{
            Table = 'dbo.HmiBasicTable'; Key = [ordered]@{ ObjId = [Guid]$Spec.controlId; SessionId = [int16]-1 }
            Before = [ordered]@{ ForwardRefs = $Spec.beforeForwardRefs }
            After = [ordered]@{ ForwardRefs = [Convert]::ToBase64String($newBytes) }; Kind = 'Update'
        })
    }
}

function Invoke-SmartAppearanceOwnerReferenceUpdate {
    param($Context, $Plan)
    $old = $Plan.Changes[0].Before.ForwardRefs
    $oldBytes = [Convert]::FromBase64String([string]$old)
    $parameters = @{
        id = [Guid]$Plan.Spec.controlId; oldBytes = $oldBytes; oldLength = $oldBytes.Length; oldIsNull = $null -eq $old
        newBytes = [Convert]::FromBase64String($Plan.Changes[0].After.ForwardRefs)
    }
    $rows = Invoke-SmartNonQuery $Context @'
UPDATE dbo.HmiBasicTable SET ForwardRefs=@newBytes
WHERE ObjId=@id AND SessionId=-1 AND Prototype=0 AND Deleted=0 AND Destroyed=0
AND ((@oldIsNull=1 AND ForwardRefs IS NULL) OR
     (@oldIsNull=0 AND DATALENGTH(ForwardRefs)=@oldLength AND CONVERT(varbinary(max),ForwardRefs)=@oldBytes));
'@ $parameters
    if ($rows -ne 1) { throw 'Owner ForwardRefs preimage changed or update did not affect exactly one row' }
}
