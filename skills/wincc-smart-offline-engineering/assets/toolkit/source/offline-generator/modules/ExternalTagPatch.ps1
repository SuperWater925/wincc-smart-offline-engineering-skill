# SPDX-License-Identifier: MIT
# Bounded offline operations for standalone SIMATIC S7 Classic DB external tags:
#   - createExternalTag: insert new standalone Bool/Int/DInt/Real DB tag + HmiAddress + 3 BackReferences
#   - updateExternalTag: update existing standalone DB tag's address and/or DataType (rejects struct elements)

function Assert-SmartOptionalGuid {
    param($Value, [string]$Label)
    if ($null -eq $Value) { return }
    $id = [Guid]::Empty
    if (($Value -isnot [string] -and $Value -isnot [Guid]) -or -not [Guid]::TryParseExact([string]$Value, 'D', [ref]$id) -or $id -eq [Guid]::Empty) {
        throw "$Label must be a nonempty hyphenated GUID"
    }
}

function Assert-SmartRequiredGuid {
    param($Value, [string]$Label)
    $id = [Guid]::Empty
    if (($Value -isnot [string] -and $Value -isnot [Guid]) -or -not [Guid]::TryParseExact([string]$Value, 'D', [ref]$id) -or $id -eq [Guid]::Empty) {
        throw "$Label must be a nonempty hyphenated GUID"
    }
}

function Assert-SmartAllowedKeys {
    param($Value, [string[]]$Required, [string[]]$Optional, [string]$Label)
    $keys = if ($Value -is [Collections.IDictionary]) { @($Value.Keys) }
        elseif ($Value -is [pscustomobject]) { @($Value.PSObject.Properties.Name) }
        else { throw "$Label must be an object" }
    $allowed = @($Required) + @($Optional)
    foreach ($req in $Required) {
        if ($req -cnotin $keys) { throw "$Label is missing required field: $req" }
    }
    foreach ($k in $keys) {
        if ($k -cnotin $allowed) { throw "$Label contains unsupported field: $k" }
    }
}

function Assert-SmartExternalTagPatchSpec {
    param($Spec)
    if (($Spec.version -isnot [int] -and $Spec.version -isnot [long]) -or $Spec.version -ne 1) {
        throw 'External tag patch requires version 1'
    }
    $supportedTypes = @('Bool', 'Int', 'DInt', 'Real')
    if ($Spec.operation -ceq 'createExternalTag') {
        Assert-SmartAllowedKeys $Spec @('version','operation','folderId','name','dataType','dbNumber','byteOffset') @('bitOffset','connectionId','acquisitionCycleId','comment') 'createExternalTag specification'
        Assert-SmartRequiredGuid $Spec.folderId 'folderId'
        Assert-SmartOptionalGuid $Spec.connectionId 'connectionId'
        Assert-SmartOptionalGuid $Spec.acquisitionCycleId 'acquisitionCycleId'
        if ($Spec.name -isnot [string] -or [string]::IsNullOrWhiteSpace($Spec.name) -or $Spec.name.Length -gt 150) {
            throw 'createExternalTag name must be a string of 1..150 characters'
        }
        if ($Spec.dataType -isnot [string] -or $Spec.dataType -cnotin $supportedTypes) {
            throw 'createExternalTag dataType must be Bool, Int, DInt or Real'
        }
        [void](Assert-SmartInteger $Spec.dbNumber 'dbNumber' 1 65535)
        [void](Assert-SmartInteger $Spec.byteOffset 'byteOffset' 0 65535)
        if ($Spec.dataType -ceq 'Bool') {
            [void](Assert-SmartInteger $Spec.bitOffset 'bitOffset' 0 7)
        } elseif ($null -ne $Spec.bitOffset) {
            throw 'Non-Bool createExternalTag must not specify bitOffset'
        }
        if ($null -ne $Spec.comment -and ($Spec.comment -isnot [string] -or $Spec.comment.Length -gt 500)) {
            throw 'createExternalTag comment must be a string of at most 500 characters'
        }
        return
    }
    if ($Spec.operation -ceq 'updateExternalTag') {
        Assert-SmartAllowedKeys $Spec @('version','operation','tagId','beforeAddress','beforeDataType','dataType','dbNumber','byteOffset') @('bitOffset') 'updateExternalTag specification'
        Assert-SmartRequiredGuid $Spec.tagId 'tagId'
        if ($Spec.beforeAddress -isnot [string] -or [string]::IsNullOrWhiteSpace($Spec.beforeAddress)) {
            throw 'updateExternalTag beforeAddress must be a nonempty string'
        }
        if ($Spec.beforeDataType -isnot [string] -or $Spec.beforeDataType -cnotin (@('Time') + $supportedTypes)) {
            throw 'updateExternalTag beforeDataType must be Bool, Int, DInt, Real or Time'
        }
        if ($Spec.dataType -isnot [string] -or $Spec.dataType -cnotin $supportedTypes) {
            throw 'updateExternalTag dataType must be Bool, Int, DInt or Real'
        }
        [void](Assert-SmartInteger $Spec.dbNumber 'dbNumber' 1 65535)
        [void](Assert-SmartInteger $Spec.byteOffset 'byteOffset' 0 65535)
        if ($Spec.dataType -ceq 'Bool') {
            [void](Assert-SmartInteger $Spec.bitOffset 'bitOffset' 0 7)
        } elseif ($null -ne $Spec.bitOffset) {
            throw 'Non-Bool updateExternalTag must not specify bitOffset'
        }
        return
    }
    throw "Unsupported external tag operation: $($Spec.operation)"
}

function Get-SmartS7ClassicDataType {
    param($Context, [string]$DataType)
    $rows = @(Invoke-SmartQuery $Context "SELECT b.ObjTypeCode, d.* FROM dbo.HmiBasicTable b JOIN dbo.HmiDataTypeTable d ON d.Id=b.ObjId AND d.FkColSessionId=b.SessionId WHERE b.SessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0 AND d.AsId='SIMATIC S7 Classic' AND d.AsTypeId=@dt;" @{ dt = $DataType })
    if ($rows.Count -ne 1) { throw "Expected one SIMATIC S7 Classic DataType row for $DataType" }
    return $rows[0]
}

function Get-SmartS7ClassicAddressTemplate {
    param($Context, [byte]$DeviceNumber, [string]$DataType)
    $rows = @(Invoke-SmartQuery $Context "SELECT TOP (1) b.*, a.* FROM dbo.HmiBasicTable b JOIN dbo.HmiAddressTable a ON a.Id=b.ObjId AND a.FkColSessionId=b.SessionId WHERE b.SessionId=-1 AND b.DeviceNumber=@device AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0 AND a.PlcId='SIMATIC S7 Classic' AND a.DataType=@dt AND a.Address LIKE 'DB %' ORDER BY b.ObjId;" @{ device = $DeviceNumber; dt = $DataType })
    if ($rows.Count -ne 1) { throw "No real SIMATIC S7 Classic DB $DataType HmiAddress template exists in this project" }
    return $rows[0]
}

function New-SmartExternalTagPatchPlan {
    param($Context, $Spec, $BatchState = $null)
    Assert-SmartExternalTagPatchSpec $Spec

    if ($Spec.operation -ceq 'createExternalTag') {
        $folderId = [Guid]$Spec.folderId
        $folders = @(Invoke-SmartQuery $Context 'SELECT b.* FROM dbo.HmiBasicTable b WHERE b.ObjId=@id AND b.SessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0 AND b.ObjTypeCode=-2139304638;' @{ id = $folderId })
        if ($folders.Count -ne 1 -or $folders[0].DeviceNumber -lt 1) { throw 'createExternalTag requires one live device tag folder' }
        $folder = $folders[0]
        $device = [byte]$folder.DeviceNumber

        if ($Spec.connectionId) {
            $conns = @(Invoke-SmartQuery $Context 'SELECT b.* FROM dbo.HmiBasicTable b JOIN dbo.HmiConnectionTable c ON c.Id=b.ObjId AND c.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND b.DeviceNumber=@device AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0;' @{ id = [Guid]$Spec.connectionId; device = $device })
        } else {
            $conns = @(Invoke-SmartQuery $Context 'SELECT b.* FROM dbo.HmiBasicTable b JOIN dbo.HmiConnectionTable c ON c.Id=b.ObjId AND c.FkColSessionId=b.SessionId WHERE b.SessionId=-1 AND b.DeviceNumber=@device AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0;' @{ device = $device })
        }
        if ($conns.Count -ne 1) { throw 'createExternalTag requires one live PLC connection on the device' }
        $connId = [Guid]$conns[0].ObjId

        $tagTemplates = @(Invoke-SmartQuery $Context 'SELECT TOP (1) b.*, t.* FROM dbo.HmiBasicTable b JOIN dbo.HmiTagTable t ON t.TagId=b.ObjId AND t.FkColSessionId=b.SessionId WHERE b.SessionId=-1 AND b.DeviceNumber=@device AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0 AND t.ConnectionId=@conn AND t.AddressId IS NOT NULL AND t.IsStructureElement=0 AND t.StructureEntryId IS NULL ORDER BY b.ObjId;' @{ device = $device; conn = $connId })
        if ($tagTemplates.Count -ne 1) { throw 'A real standalone external tag template on the target connection is required' }
        $tagTemplate = $tagTemplates[0]

        $tagName = [string]$Spec.name
        $existingTag = @(Invoke-SmartQuery $Context 'SELECT ObjId FROM dbo.HmiBasicTable WHERE ObjName=@name AND ObjTypeCode=@type AND DeviceNumber=@device AND SessionId=-1 AND Deleted=0;' @{ name = $tagName; type = [int]$tagTemplate.ObjTypeCode; device = $device })
        if ($existingTag.Count -gt 0) { throw "External tag name already exists in project: $tagName" }
        if ($BatchState -and $BatchState.TagIdByName.ContainsKey($tagName)) { throw "Duplicate tag name in batch: $tagName" }

        $dtRow = Get-SmartS7ClassicDataType $Context ([string]$Spec.dataType)
        $addrTemplate = Get-SmartS7ClassicAddressTemplate $Context $device ([string]$Spec.dataType)

        $cycleId = if ($Spec.acquisitionCycleId) { [Guid]$Spec.acquisitionCycleId } else { [Guid]$tagTemplate.AcquisitionCycleId }
        $cycles = @(Invoke-SmartQuery $Context 'SELECT ObjId FROM dbo.HmiBasicTable WHERE ObjId=@id AND SessionId=-1 AND Deleted=0 AND Destroyed=0;' @{ id = $cycleId })
        if ($cycles.Count -ne 1) { throw 'Acquisition cycle GUID does not resolve to a live object' }

        $addrPayload = @{
            templateBlob = $addrTemplate.ByteBlob
            dataType = [string]$Spec.dataType
            dbNumber = [int]$Spec.dbNumber
            byteOffset = [int]$Spec.byteOffset
        }
        if ($Spec.dataType -ceq 'Bool') { $addrPayload.bitOffset = [int]$Spec.bitOffset }
        $builtAddr = Invoke-SmartNative -Context $Context -Operation addressBuild -Payload $addrPayload
        if (-not $builtAddr.semanticRoundtripEqual) { throw 'Native HmiAddress ByteBlob roundtrip failed' }

        $tagId = [Guid]::NewGuid()
        $addrId = [Guid]::NewGuid()
        $tagParams = New-SmartInteractiveRecordParameters $tagTemplate $tagId $tagName $folderId ([int]$folder.ObjTypeCode) $device $null $null
        $tagParams.addressId = $addrId
        $tagParams.connectionId = $connId
        $tagParams.connectableSymbolId = [Guid]::Empty
        $tagParams.dataTypeType = [int]$dtRow.ObjTypeCode
        $tagParams.dataTypeId = [Guid]$dtRow.Id
        $tagParams.length = [int]$dtRow.ByteCount
        $tagParams.areaPointerValid = [bool]$dtRow.AreaPointerValid
        $tagParams.trendBufferValid = ([string]$Spec.dataType -cne 'Bool')
        $tagParams.acquisitionTriggerMode = 4
        $tagParams.acquisitionCycleId = $cycleId
        $tagParams.arrayCount = 1
        $tagParams.isStructure = $false
        $tagParams.isStructureElement = $false
        $tagParams.structureEntryId = $null
        $tagParams.sortIndex = -1
        $tagParams.modifiedProperties = $null
        $tagParams.isPowerTag = $true
        $tagParams.accessMode = 1
        $tagParams.startValue = $null
        $tagParams.comment = if ($Spec.comment) { [string]$Spec.comment } else { $null }
        foreach ($key in @('symbolType','symbolId','displayNameId','limitLowType','limitLowId','limitLowHighType','limitLowHighId','limitHighLowType','limitHighLowId','limitHighType','limitHighId','limitLowMessageHandleId','limitLowHighMessageHandleId','limitHighLowMessageHandleId','limitHighMessageHandleId','multiplexIndexId','multiplexArrayId','multiplexTagsId','dataLogId')) {
            $tagParams[$key] = $null
        }
        foreach ($key in @('limitLowMessage','limitLowHighMessage','limitHighLowMessage','limitHighMessage','useMultiplexing','isArray','isArrayElement','linearScaling','updateHierarchy')) {
            $tagParams[$key] = $false
        }

        $addrParams = New-SmartStaticBasicParameters $addrTemplate $addrId 'HmiAddress' $tagId ([int]$tagTemplate.ObjTypeCode) $device $tagId ([int]$tagTemplate.ObjTypeCode)
        $addrParams.address = [string]$builtAddr.addressText
        $addrParams.plcId = 'SIMATIC S7 Classic'
        $addrParams.cpuId = 'Default'
        $addrParams.dataType = [string]$Spec.dataType
        $addrParams.byteBlob = ConvertTo-SmartStaticBytes $builtAddr.byteBlob
        $addrParams.addressBinaryString = ''
        $addrParams.multiplexListBinaryString = ''
        $addrParams.crc = [long]0
        $addrParams.rid = [long]0
        $addrParams.lids = $null

        $calls = @(
            [pscustomobject]@{ Procedure = 'dbo.spInsertTag'; Parameters = $tagParams; Kind = 'external_tag'; Id = $tagId },
            [pscustomobject]@{ Procedure = 'dbo.spInsertASAddress'; Parameters = $addrParams; Kind = 'external_address'; Id = $addrId }
        )
        Assert-SmartProcedurePlans -Context $Context -Calls $calls | Out-Null

        $backRefs = @(
            [pscustomobject]@{ BackRefId = [Guid]::NewGuid(); ObjSource = $connId; ObjDest = $tagId; ObjDestTypeCode = [int]$tagTemplate.ObjTypeCode; Deleted = $false },
            [pscustomobject]@{ BackRefId = [Guid]::NewGuid(); ObjSource = $cycleId; ObjDest = $tagId; ObjDestTypeCode = [int]$tagTemplate.ObjTypeCode; Deleted = $false },
            [pscustomobject]@{ BackRefId = [Guid]::NewGuid(); ObjSource = [Guid]$dtRow.Id; ObjDest = $tagId; ObjDestTypeCode = [int]$tagTemplate.ObjTypeCode; Deleted = $false }
        )

        $changes = @(Get-SmartProcedureRowChanges $calls $backRefs $null ([Guid]::Empty))
        if ($BatchState) {
            $BatchState.TagIdByName[$tagName] = $tagId
            $BatchState.TagTypeById[[string]$tagId] = [int]$tagTemplate.ObjTypeCode
            $BatchState.TagInfoById[[string]$tagId] = [pscustomobject]@{ Id = $tagId; Name = $tagName; DataType = [string]$Spec.dataType; Address = [string]$builtAddr.addressText; DeviceNumber = $device; ObjTypeCode = [int]$tagTemplate.ObjTypeCode }
        }

        return [pscustomobject]@{
            Spec = $Spec
            Target = [pscustomobject]@{
                scope = 'new standalone SIMATIC S7 Classic DB external tag'
                tagId = $tagId; addressId = $addrId; folderId = $folderId; connectionId = $connId; acquisitionCycleId = $cycleId
                dataTypeId = [Guid]$dtRow.Id; dataType = [string]$Spec.dataType; address = [string]$builtAddr.addressText
                deviceNumber = $device; tagTypeCode = [int]$tagTemplate.ObjTypeCode
            }
            Calls = $calls
            BackReferences = $backRefs
            Changes = $changes
        }
    }

    # updateExternalTag
    $tagId = [Guid]$Spec.tagId
    $rows = @(Invoke-SmartQuery $Context 'SELECT b.*, t.*, a.Id AS AddrRowId, a.Address AS AddrText, a.PlcId, a.CpuId, a.DataType AS AddrDataType, a.ByteBlob AS AddrByteBlob FROM dbo.HmiBasicTable b JOIN dbo.HmiTagTable t ON t.TagId=b.ObjId AND t.FkColSessionId=b.SessionId JOIN dbo.HmiAddressTable a ON a.Id=t.AddressId AND a.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0;' @{ id = $tagId })
    if ($rows.Count -ne 1) { throw "updateExternalTag target not found or lacks an HmiAddress: $tagId" }
    $row = $rows[0]
    if (-not $row.ConnectionId -or -not $row.AddressId) { throw 'updateExternalTag requires an external PLC tag' }
    if ($row.IsStructureElement -or $null -ne $row.StructureEntryId) { throw 'updateExternalTag refuses structure-element tags to prevent HMI structure desync; create a standalone tag and rebind instead' }
    if ($row.PlcId -cne 'SIMATIC S7 Classic') { throw "updateExternalTag supports only SIMATIC S7 Classic (found $($row.PlcId))" }
    if ($row.AddrText -cne [string]$Spec.beforeAddress) { throw "updateExternalTag beforeAddress mismatch: stored '$($row.AddrText)' vs expected '$($Spec.beforeAddress)'" }
    if ($row.AddrDataType -cne [string]$Spec.beforeDataType) { throw "updateExternalTag beforeDataType mismatch: stored '$($row.AddrDataType)' vs expected '$($Spec.beforeDataType)'" }

    $device = [byte]$row.DeviceNumber
    $addrTemplate = Get-SmartS7ClassicAddressTemplate $Context $device ([string]$Spec.dataType)
    $addrPayload = @{
        templateBlob = $addrTemplate.ByteBlob
        dataType = [string]$Spec.dataType
        dbNumber = [int]$Spec.dbNumber
        byteOffset = [int]$Spec.byteOffset
    }
    if ($Spec.dataType -ceq 'Bool') { $addrPayload.bitOffset = [int]$Spec.bitOffset }
    $builtAddr = Invoke-SmartNative -Context $Context -Operation addressBuild -Payload $addrPayload
    if (-not $builtAddr.semanticRoundtripEqual) { throw 'Native HmiAddress ByteBlob roundtrip failed' }

    $changes = [Collections.Generic.List[object]]::new()
    $addrBefore = [ordered]@{}; $addrAfter = [ordered]@{}
    if ($row.AddrText -cne [string]$builtAddr.addressText) { $addrBefore.Address = [string]$row.AddrText; $addrAfter.Address = [string]$builtAddr.addressText }
    if ($row.AddrDataType -cne [string]$Spec.dataType) { $addrBefore.DataType = [string]$row.AddrDataType; $addrAfter.DataType = [string]$Spec.dataType }
    if ($row.AddrByteBlob -cne [string]$builtAddr.byteBlob) { $addrBefore.ByteBlob = [string]$row.AddrByteBlob; $addrAfter.ByteBlob = [string]$builtAddr.byteBlob }
    if ($addrAfter.Count -eq 0) { throw 'updateExternalTag would not change address or dataType' }

    $changes.Add([pscustomobject]@{
        Table = 'dbo.HmiAddressTable'
        Key = [ordered]@{ Id = [Guid]$row.AddressId; FkColSessionId = [int16]-1 }
        Before = $addrBefore; After = $addrAfter; Kind = 'Update'
    })

    $newDtId = [Guid]$row.DataTypeId
    $dtBackRefId = $null
    if ([string]$Spec.dataType -cne [string]$Spec.beforeDataType) {
        $dtRow = Get-SmartS7ClassicDataType $Context ([string]$Spec.dataType)
        $newDtId = [Guid]$dtRow.Id
        $tagBefore = [ordered]@{}; $tagAfter = [ordered]@{}
        if ([Guid]$row.DataTypeId -ne $newDtId) { $tagBefore.DataTypeId = [Guid]$row.DataTypeId; $tagAfter.DataTypeId = $newDtId }
        if ([int]$row.Length -ne [int]$dtRow.ByteCount) { $tagBefore.Length = [int]$row.Length; $tagAfter.Length = [int]$dtRow.ByteCount }
        if ([bool]$row.AreaPointerValid -ne [bool]$dtRow.AreaPointerValid) { $tagBefore.AreaPointerValid = [bool]$row.AreaPointerValid; $tagAfter.AreaPointerValid = [bool]$dtRow.AreaPointerValid }
        $newTrend = ([string]$Spec.dataType -cne 'Bool')
        if ([bool]$row.TrendBufferValid -ne $newTrend) { $tagBefore.TrendBufferValid = [bool]$row.TrendBufferValid; $tagAfter.TrendBufferValid = $newTrend }
        if ($tagAfter.Count -gt 0) {
            $changes.Add([pscustomobject]@{
                Table = 'dbo.HmiTagTable'
                Key = [ordered]@{ TagId = $tagId; FkColSessionId = [int16]-1 }
                Before = $tagBefore; After = $tagAfter; Kind = 'Update'
            })
        }
        $dtBrs = @(Invoke-SmartQuery $Context 'SELECT BackRefId, ObjSource FROM dbo.HmiBackReferenceTable WHERE ObjSource=@oldDt AND ObjDest=@tagId AND ObjDestTypeCode=@tc AND Deleted=0;' @{ oldDt = [Guid]$row.DataTypeId; tagId = $tagId; tc = [int]$row.ObjTypeCode })
        if ($dtBrs.Count -ne 1) { throw "Expected exactly one live DataType BackReference for tag $tagId" }
        $dtBackRefId = [Guid]$dtBrs[0].BackRefId
        $changes.Add([pscustomobject]@{
            Table = 'dbo.HmiBackReferenceTable'
            Key = [ordered]@{ BackRefId = $dtBackRefId }
            Before = [ordered]@{ ObjSource = [Guid]$row.DataTypeId }
            After = [ordered]@{ ObjSource = $newDtId }
            Kind = 'Update'
        })
    }

    return [pscustomobject]@{
        Spec = $Spec
        Target = [pscustomobject]@{
            scope = 'existing standalone SIMATIC S7 Classic DB external tag'
            tagId = $tagId; addressId = [Guid]$row.AddressId; tagName = [string]$row.ObjName
            beforeAddress = [string]$row.AddrText; afterAddress = [string]$builtAddr.addressText
            beforeDataType = [string]$row.AddrDataType; afterDataType = [string]$Spec.dataType
            beforeDataTypeId = [Guid]$row.DataTypeId; afterDataTypeId = $newDtId
            dataTypeBackRefId = $dtBackRefId
        }
        Changes = $changes.ToArray()
    }
}

function Invoke-SmartExternalTagPatchPlan {
    param($Context, $Plan)
    if (-not $Context.Transaction) { throw 'External tag patch requires the runner-owned transaction' }

    if ($Plan.Spec.operation -ceq 'createExternalTag') {
        Assert-SmartProcedurePlans -Context $Context -Calls @($Plan.Calls) | Out-Null
        foreach ($call in $Plan.Calls) {
            Invoke-SmartProcedure -Context $Context -Name $call.Procedure -Parameters $call.Parameters
        }
        foreach ($ref in $Plan.BackReferences) {
            Invoke-SmartNonQuery -Context $Context -Sql 'INSERT INTO dbo.HmiBackReferenceTable(BackRefId,ObjSource,ObjDest,ObjDestTypeCode,Deleted) VALUES(@id,@source,@dest,@tc,@del);' -Parameters @{
                id = $ref.BackRefId; source = $ref.ObjSource; dest = $ref.ObjDest; tc = $ref.ObjDestTypeCode; del = $false
            } | Out-Null
        }
        return
    }

    # updateExternalTag
    foreach ($change in $Plan.Changes) {
        if ($change.Table -ceq 'dbo.HmiAddressTable') {
            $sets = [Collections.Generic.List[string]]::new()
            $conds = [Collections.Generic.List[string]]::new()
            $p = @{ id = [Guid]$change.Key.Id }
            foreach ($col in $change.After.Keys) {
                if ($col -ceq 'ByteBlob') {
                    $oldBytes = [Convert]::FromBase64String([string]$change.Before[$col])
                    $newBytes = [Convert]::FromBase64String([string]$change.After[$col])
                    $p.old_blob = $oldBytes; $p.new_blob = $newBytes; $p.old_blob_len = $oldBytes.Length
                    $sets.Add('[ByteBlob]=@new_blob')
                    $conds.Add('DATALENGTH([ByteBlob])=@old_blob_len AND CONVERT(varbinary(max),[ByteBlob])=@old_blob')
                } else {
                    $p["old_$col"] = $change.Before[$col]; $p["new_$col"] = $change.After[$col]
                    $sets.Add("[$col]=@new_$col")
                    $conds.Add("[$col]=@old_$col")
                }
            }
            $sql = "UPDATE dbo.HmiAddressTable SET $($sets -join ', ') WHERE Id=@id AND FkColSessionId=-1 AND $($conds -join ' AND ');"
            if ((Invoke-SmartNonQuery $Context $sql $p) -ne 1) { throw 'HmiAddressTable preimage check failed during updateExternalTag' }
        }
        elseif ($change.Table -ceq 'dbo.HmiTagTable') {
            $sets = [Collections.Generic.List[string]]::new()
            $conds = [Collections.Generic.List[string]]::new()
            $p = @{ id = [Guid]$change.Key.TagId }
            foreach ($col in $change.After.Keys) {
                $p["old_$col"] = $change.Before[$col]; $p["new_$col"] = $change.After[$col]
                $sets.Add("[$col]=@new_$col")
                $conds.Add("[$col]=@old_$col")
            }
            $sql = "UPDATE dbo.HmiTagTable SET $($sets -join ', ') WHERE TagId=@id AND FkColSessionId=-1 AND $($conds -join ' AND ');"
            if ((Invoke-SmartNonQuery $Context $sql $p) -ne 1) { throw 'HmiTagTable preimage check failed during updateExternalTag' }
        }
        elseif ($change.Table -ceq 'dbo.HmiBackReferenceTable') {
            $p = @{ id = [Guid]$change.Key.BackRefId; oldSrc = [Guid]$change.Before.ObjSource; newSrc = [Guid]$change.After.ObjSource }
            $sql = 'UPDATE dbo.HmiBackReferenceTable SET ObjSource=@newSrc WHERE BackRefId=@id AND ObjSource=@oldSrc AND Deleted=0;'
            if ((Invoke-SmartNonQuery $Context $sql $p) -ne 1) { throw 'HmiBackReferenceTable preimage check failed during updateExternalTag' }
        }
        else { throw "Unexpected table in updateExternalTag: $($change.Table)" }
    }
}

function Test-SmartExternalTagPatchReadback {
    param($Context, $Plan)
    $tagId = [Guid]$Plan.Target.tagId
    $rows = @(Invoke-SmartQuery $Context 'SELECT b.*, t.*, a.Id AS AddrRowId, a.Address AS AddrText, a.PlcId, a.CpuId, a.DataType AS AddrDataType, a.ByteBlob AS AddrByteBlob FROM dbo.HmiBasicTable b JOIN dbo.HmiTagTable t ON t.TagId=b.ObjId AND t.FkColSessionId=b.SessionId JOIN dbo.HmiAddressTable a ON a.Id=t.AddressId AND a.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND b.Deleted=0;' @{ id = $tagId })
    if ($rows.Count -ne 1) { throw "External tag readback failed for $tagId" }
    $row = $rows[0]
    $expectedAddr = if ($Plan.Spec.operation -ceq 'createExternalTag') { $Plan.Target.address } else { $Plan.Target.afterAddress }
    $expectedDt = [string]$Plan.Spec.dataType
    $expectedDtId = if ($Plan.Spec.operation -ceq 'createExternalTag') { [Guid]$Plan.Target.dataTypeId } else { [Guid]$Plan.Target.afterDataTypeId }
    if ($row.AddrText -cne $expectedAddr -or $row.AddrDataType -cne $expectedDt -or [Guid]$row.DataTypeId -ne $expectedDtId) {
        throw "Reloaded external tag $tagId SQL columns differ from plan"
    }
    $decoded = Invoke-SmartNative -Context $Context -Operation addressRead -Payload @{ byteBlob = $row.AddrByteBlob }
    if (-not $decoded.decoded -or $decoded.area -cne 'DB' -or $decoded.dataType -cne $expectedDt -or
        [int]$decoded.dbNumber -ne [int]$Plan.Spec.dbNumber -or [int]$decoded.byteOffset -ne [int]$Plan.Spec.byteOffset) {
        throw "Reloaded external tag $tagId native HmiAddress ByteBlob differs from plan"
    }
    if ($expectedDt -ceq 'Bool' -and [int]$decoded.bitOffset -ne [int]$Plan.Spec.bitOffset) {
        throw "Reloaded Bool external tag $tagId native bitOffset differs from plan"
    }
    if ($expectedDt -cne 'Bool' -and $null -ne $decoded.bitOffset) {
        throw "Reloaded non-Bool external tag $tagId unexpectedly has bitOffset"
    }
    $brs = @(Invoke-SmartQuery $Context 'SELECT BackRefId, ObjSource, ObjDest, ObjDestTypeCode FROM dbo.HmiBackReferenceTable WHERE ObjDest=@id AND Deleted=0;' @{ id = $tagId })
    $sources = @($brs | ForEach-Object { [Guid]$_.ObjSource })
    if ($expectedDtId -notin $sources -or [Guid]$row.ConnectionId -notin $sources -or [Guid]$row.AcquisitionCycleId -notin $sources) {
        throw "Reloaded external tag $tagId is missing required BackReferences"
    }
    return [pscustomobject]@{
        all_passed = $true; operation = $Plan.Spec.operation; tag_id = $tagId; name = $row.ObjName
        address = $row.AddrText; data_type = $row.AddrDataType; native_address = $decoded
        backref_count = $brs.Count; engineering_host_loaded = $false; compiled = $false
    }
}
