# SPDX-License-Identifier: MIT
# Isolated synthetic contract tests for v0.4 engineering patch operations:
# createScreen, createExternalTag, updateExternalTag, rebindPropertyTag,
# insertScreenControl (io/switch/text/rectangle/navButton), and batch.
# No SQL connection or Siemens vendor component is loaded.
$ErrorActionPreference = 'Stop'
$generator = Join-Path (Split-Path $PSScriptRoot -Parent) 'skills/wincc-smart-offline-engineering/assets/toolkit/source/offline-generator'
. (Join-Path $generator 'Database.ps1')
. (Join-Path $generator 'Install.ps1')
. (Join-Path $generator 'modules/ExactChanges.ps1')
. (Join-Path $generator 'modules/StaticScreen.ps1')
. (Join-Path $generator 'modules/Inventory.ps1')
. (Join-Path $generator 'modules/ExactPatch.ps1')

$script:checks = 0
$assertions = [Collections.Generic.List[string]]::new()

function Assert-Check([string]$Name, [bool]$Condition) {
    if (-not $Condition) { throw "Assertion failed: $Name" }
    $script:checks++
    $assertions.Add($Name)
}

function Assert-Reject([string]$Name, [scriptblock]$Action, [string]$Expected) {
    $msg = $null
    try { & $Action | Out-Null } catch { $msg = $_.Exception.Message }
    if (-not $msg -or $msg -notlike "*$Expected*") {
        throw "$Name expected rejection containing '$Expected'; got '$msg'"
    }
    $script:checks++
    $assertions.Add($Name)
}

$g1 = [string][Guid]::NewGuid()
$g2 = [string][Guid]::NewGuid()
$g3 = [string][Guid]::NewGuid()
$g4 = [string][Guid]::NewGuid()
$g5 = [string][Guid]::NewGuid()

# ------------------------------------------------------------------------------
# 1. Specification validation for all six v0.4 operations
# ------------------------------------------------------------------------------
$validCreateBool = [ordered]@{ version = 1; operation = 'createExternalTag'; folderId = $g1; name = 'Flag_Bypass'; dataType = 'Bool'; dbNumber = 4; byteOffset = 2; bitOffset = 3 }
Assert-SmartPatchSpecification $validCreateBool
Assert-Check 'createExternalTag Bool valid' $true

$validCreateReal = [ordered]@{ version = 1; operation = 'createExternalTag'; folderId = $g1; name = 'Sensor_Pressure'; dataType = 'Real'; dbNumber = 9; byteOffset = 4 }
Assert-SmartPatchSpecification $validCreateReal
Assert-Check 'createExternalTag Real valid' $true

Assert-Reject 'createExternalTag Bool missing bitOffset' {
    Assert-SmartPatchSpecification ([ordered]@{ version = 1; operation = 'createExternalTag'; folderId = $g1; name = 'BadBool'; dataType = 'Bool'; dbNumber = 4; byteOffset = 2 })
} 'bitOffset'

Assert-Reject 'createExternalTag Real forbids bitOffset' {
    Assert-SmartPatchSpecification ([ordered]@{ version = 1; operation = 'createExternalTag'; folderId = $g1; name = 'BadReal'; dataType = 'Real'; dbNumber = 4; byteOffset = 2; bitOffset = 0 })
} 'must not specify bitOffset'

Assert-Reject 'createExternalTag rejects unsupported dataType' {
    Assert-SmartPatchSpecification ([ordered]@{ version = 1; operation = 'createExternalTag'; folderId = $g1; name = 'BadType'; dataType = 'String'; dbNumber = 4; byteOffset = 2 })
} 'Bool, Int, DInt or Real'

Assert-Reject 'createExternalTag rejects out-of-range bitOffset' {
    Assert-SmartPatchSpecification ([ordered]@{ version = 1; operation = 'createExternalTag'; folderId = $g1; name = 'BadBit'; dataType = 'Bool'; dbNumber = 4; byteOffset = 2; bitOffset = 8 })
} 'bitOffset'

$validUpdateTag = [ordered]@{ version = 1; operation = 'updateExternalTag'; tagId = $g1; beforeAddress = 'DB 9 DBW 4'; beforeDataType = 'Int'; dataType = 'Real'; dbNumber = 9; byteOffset = 4 }
Assert-SmartPatchSpecification $validUpdateTag
Assert-Check 'updateExternalTag Int->Real valid' $true

Assert-Reject 'updateExternalTag rejects non-Bool bitOffset' {
    Assert-SmartPatchSpecification ([ordered]@{ version = 1; operation = 'updateExternalTag'; tagId = $g1; beforeAddress = 'DB 9 DBW 4'; beforeDataType = 'Int'; dataType = 'DInt'; dbNumber = 9; byteOffset = 4; bitOffset = 1 })
} 'must not specify bitOffset'

$validRebind = [ordered]@{ version = 1; operation = 'rebindPropertyTag'; screenId = $g1; controlId = $g2; beforeTagId = $g3; afterTagRefName = 'Step1_Pressure'; formatPattern = '999.9'; fieldLength = 5; mode = 'InOutput' }
Assert-SmartPatchSpecification $validRebind
Assert-Check 'rebindPropertyTag with afterTagRefName and IO format valid' $true

Assert-Reject 'rebindPropertyTag rejects both afterTagId and afterTagRefName' {
    Assert-SmartPatchSpecification ([ordered]@{ version = 1; operation = 'rebindPropertyTag'; screenId = $g1; controlId = $g2; beforeTagId = $g3; afterTagId = $g4; afterTagRefName = 'Dup' })
} 'not both'

Assert-Reject 'rebindPropertyTag rejects invalid formatPattern' {
    Assert-SmartPatchSpecification ([ordered]@{ version = 1; operation = 'rebindPropertyTag'; screenId = $g1; controlId = $g2; beforeTagId = $g3; afterTagId = $g4; formatPattern = 'ABC' })
} 'Unsupported formatPattern'

Assert-Reject 'rebindPropertyTag rejects invalid IOField mode' {
    Assert-SmartPatchSpecification ([ordered]@{ version = 1; operation = 'rebindPropertyTag'; screenId = $g1; controlId = $g2; beforeTagId = $g3; afterTagId = $g4; mode = 'ReadOnly' })
} 'Unsupported IOField mode'

$validCreateScreen = [ordered]@{ version = 1; operation = 'createScreen'; name = 'Parameters'; templateScreenId = $g1; number = 36; usingTemplate = $true }
Assert-SmartPatchSpecification $validCreateScreen
Assert-Check 'createScreen valid' $true

Assert-Reject 'createScreen rejects reserved name Template' {
    Assert-SmartPatchSpecification ([ordered]@{ version = 1; operation = 'createScreen'; name = 'Template'; templateScreenId = $g1 })
} 'not Template'

Assert-Reject 'createScreen rejects non-boolean usingTemplate' {
    Assert-SmartPatchSpecification ([ordered]@{ version = 1; operation = 'createScreen'; name = 'Page2'; templateScreenId = $g1; usingTemplate = 'yes' })
} 'Boolean'

$validInsertIo = [ordered]@{ version = 1; operation = 'insertScreenControl'; screenRefName = 'Parameters'; kind = 'io'; name = 'IO_P1'; templateId = $g1; tagRefName = 'Step1_Pressure'; formatPattern = '9999'; fieldLength = 4; mode = 'InOutput'; layer = 10; x = 10; y = 20; width = 80; height = 28 }
Assert-SmartPatchSpecification $validInsertIo
Assert-Check 'insertScreenControl io valid' $true

$validInsertSwitch = [ordered]@{ version = 1; operation = 'insertScreenControl'; screenId = $g1; kind = 'switch'; name = 'SW_Bypass'; templateId = $g2; tagId = $g3; textOff = 'OFF'; textOn = 'ON'; onValue = 1; layer = 10; x = 10; y = 60; width = 80; height = 28; replacePlaceholderId = $g4 }
Assert-SmartPatchSpecification $validInsertSwitch
Assert-Check 'insertScreenControl switch with placeholder valid' $true

$validInsertNav = [ordered]@{ version = 1; operation = 'insertScreenControl'; screenId = $g1; kind = 'navButton'; name = 'Btn_OpenParams'; templateId = $g2; activateScreenEntryTemplateId = $g3; targetScreenRefName = 'Parameters'; text = 'Open Parameters'; eventName = 'OnButtonUp'; layer = 10; x = 20; y = 360; width = 200; height = 40 }
Assert-SmartPatchSpecification $validInsertNav
Assert-Check 'insertScreenControl navButton valid' $true

Assert-Reject 'insertScreenControl rejects both screenId and screenRefName' {
    Assert-SmartPatchSpecification ([ordered]@{ version = 1; operation = 'insertScreenControl'; screenId = $g1; screenRefName = 'Parameters'; kind = 'rectangle'; name = 'Rect1'; templateId = $g2; layer = 1; x = 0; y = 0; width = 50; height = 20 })
} 'not both'

Assert-Reject 'insertScreenControl navButton requires activateScreenEntryTemplateId' {
    Assert-SmartPatchSpecification ([ordered]@{ version = 1; operation = 'insertScreenControl'; screenId = $g1; kind = 'navButton'; name = 'Btn_Bad'; templateId = $g2; targetScreenId = $g3; text = 'Go'; layer = 1; x = 0; y = 0; width = 50; height = 20 })
} 'activateScreenEntryTemplateId'

Assert-Reject 'insertScreenControl navButton rejects invalid eventName' {
    Assert-SmartPatchSpecification ([ordered]@{ version = 1; operation = 'insertScreenControl'; screenId = $g1; kind = 'navButton'; name = 'Btn_BadEv'; templateId = $g2; activateScreenEntryTemplateId = $g3; targetScreenId = $g4; text = 'Go'; eventName = 'OnClick'; layer = 1; x = 0; y = 0; width = 50; height = 20 })
} 'OnButtonUp or OnButtonDown'

$validBatch = [ordered]@{ version = 1; operation = 'batch'; description = 'Create screen, tag and controls'; operations = @($validCreateScreen, $validCreateReal, $validInsertIo, $validInsertNav) }
Assert-SmartPatchSpecification $validBatch
Assert-Check 'batch with mixed v0.4 sub-operations valid' $true

Assert-Reject 'batch rejects empty operations' {
    Assert-SmartPatchSpecification ([ordered]@{ version = 1; operation = 'batch'; operations = @() })
} '1..400'

Assert-Reject 'batch rejects nested batch' {
    Assert-SmartPatchSpecification ([ordered]@{ version = 1; operation = 'batch'; operations = @($validBatch) })
} 'Unsupported batch sub-operation'

# ------------------------------------------------------------------------------
# 2. Synthetic SQL/native planning guards (structure-element rejection & coalescing)
# ------------------------------------------------------------------------------
$structTagId = [Guid]::NewGuid()
$standaloneTagId = [Guid]::NewGuid()
$addrId = [Guid]::NewGuid()
$intDtId = [Guid]::NewGuid()
$realDtId = [Guid]::NewGuid()
$brDtId = [Guid]::NewGuid()
$tplAddrId = [Guid]::NewGuid()
$screenTplId = [Guid]::NewGuid()
$rectTplId = [Guid]::NewGuid()
$deviceType = 'Siemens.Simatic.Hmi.Utah.Device.DeviceProxy_SLPV1ColorI06_V5021'
$script:isStructRow = $true
$script:layerBuildCalls = 0

function Assert-SmartProcedurePlans($Context, $Calls) { return @() }
function Invoke-SmartQuery($Context, [string]$Sql, $Parameters) {
    if ($Sql -match 'FROM dbo\.HmiTypeTable') {
        if ($Parameters -and $Parameters.name) {
            return @([pscustomobject]@{ TypeCode = 1 })
        }
        return @(
            [pscustomobject]@{ TypeCode = 1; TypeName = 'Siemens.Simatic.Hmi.Utah.GraphX.HmiScreen' }
            [pscustomobject]@{ TypeCode = 2; TypeName = 'Siemens.Simatic.Hmi.Utah.GraphX.HmiScreenItem' }
            [pscustomobject]@{ TypeCode = 4; TypeName = 'Siemens.Simatic.Hmi.Utah.Tag.HmiTag' }
            [pscustomobject]@{ TypeCode = 5; TypeName = 'Siemens.Simatic.Hmi.Utah.Tag.HmiAddress' }
            [pscustomobject]@{ TypeCode = 6; TypeName = 'Siemens.Simatic.Hmi.Utah.Tag.HmiDataType' }
        )
    }
    if ($Sql -match 'FROM dbo\.HmiBasicTable b JOIN dbo\.HmiTagTable t') {
        return @([pscustomobject]@{
            ObjId = $Parameters.id; ObjName = 'TestTag'; ObjTypeCode = 4; DeviceNumber = [byte]1
            TagId = $Parameters.id; AddressId = $addrId; DataTypeId = $intDtId; AsId = 'SIMATIC S7 Classic'; AsTypeId = 'Int'
            Length = 2; AreaPointerValid = $true; TrendBufferValid = $true
            IsStructureElement = $script:isStructRow; StructureEntryId = $null
            ConnectionId = [Guid]::NewGuid(); AcquisitionCycleId = [Guid]::NewGuid()
            AddrRowId = $addrId; AddrText = 'DB 9 DBW 4'; AddrDataType = 'Int'; PlcId = 'SIMATIC S7 Classic'; CpuId = 'Default'; AddrByteBlob = 'AQID'
        })
    }
    if ($Sql -match 'FROM dbo\.HmiBasicTable b JOIN dbo\.HmiDataTypeTable d') {
        if ($Parameters.dt -ceq 'Real') {
            return @([pscustomobject]@{ ObjTypeCode = 6; Id = $realDtId; AsId = 'SIMATIC S7 Classic'; AsTypeId = 'Real'; ByteCount = 4; AreaPointerValid = $false })
        }
        return @([pscustomobject]@{ ObjTypeCode = 6; Id = $intDtId; AsId = 'SIMATIC S7 Classic'; AsTypeId = 'Int'; ByteCount = 2; AreaPointerValid = $true })
    }
    if ($Sql -match 'FROM dbo\.HmiBasicTable b JOIN dbo\.HmiAddressTable a') {
        return @([pscustomobject]@{ ObjId = $tplAddrId; Id = $tplAddrId; DataType = $Parameters.dt; Address = 'DB 9 DBD 0'; ByteBlob = 'BAUG'; PlcId = 'SIMATIC S7 Classic' })
    }
    if ($Sql -match 'FROM dbo\.HmiBackReferenceTable WHERE ObjSource=@oldDt') {
        return @([pscustomobject]@{ BackRefId = $brDtId; ObjSource = $intDtId; ObjDest = $standaloneTagId; ObjDestTypeCode = 4 })
    }
    if ($Sql -match 'FROM dbo\.HmiBasicTable b JOIN dbo\.HmiScreenTable s ON s\.Id=b\.ObjId') {
        if ($Parameters -and $Parameters.id -eq $screenTplId) {
            return @([pscustomobject]@{
                ObjId = $screenTplId; ObjName = 'Home'; ObjTypeCode = 1; ParentId = [Guid]::NewGuid(); ObjParentTypeCode = 10
                DeviceNumber = [byte]1; Id = $screenTplId; Number = 1; ScreenDeviceType = $deviceType; ByteBlob = 'AQID'; LayerBlob = 'BAUG'
                ActiveLayer = 0; UsingTemplate = $true; Grid = 0; ShowGrid = $false; SnapToGrid = $false; LayerVisibility = 0; LockObject = $false
                BackColor = 0; BackgroundColor = 0; DisplayName = $null; ToolTip = $null; Author = 'Tester'; Comment = ''
            })
        }
        return @([pscustomobject]@{ ObjId = $screenTplId; ObjName = 'Home'; Number = 1 })
    }
    if ($Sql -match 'FROM dbo\.HmiBasicTable b JOIN dbo\.HmiScreenItemTable i ON i\.Id=b\.ObjId') {
        return @([pscustomobject]@{
            ObjId = $rectTplId; ObjName = 'TplRect'; ObjTypeCode = 2; ParentId = $screenTplId; ContainerId = $screenTplId
            ObjParentTypeCode = 1; ContainerType = 1; DeviceNumber = [byte]1; ForwardRefs = $null
            Id = $rectTplId; HmiSubType = 'Rectangle'; Layer = 0; LocationX = 0; LocationY = 0; SizeX = 40; SizeY = 20; ByteBlob = 'CgsM'
            Author = 'Tester'; Comment = ''
        })
    }
    if ($Sql -match 'FROM dbo\.HmiBasicTable b JOIN dbo\.HmiDynamicTable d') { return @() }
    if ($Sql -match 'FROM dbo\.HmiBasicTable WHERE SessionId=-1 AND ParentId=@id') { return @() }
    if ($Sql -match 'FROM dbo\.HmiBackReferenceTable WHERE FkColSessionId=-1 AND ObjDest=@id') { return @() }
    if ($Sql -match 'FROM dbo\.HmiBasicTable WHERE SessionId=-1 AND ContainerId=@sid') { return @() }
    if ($Sql -match 'FROM dbo\.HmiBasicTable WHERE SessionId=-1 AND ParentId=@sid AND Deleted=0 AND ObjName=@name') { return @() }
    throw "Unexpected fixture SQL: $Sql"
}

function Invoke-SmartNative($Context, [string]$Operation, $Payload) {
    switch ($Operation) {
        'addressRead' { return [pscustomobject]@{ decoded = $true; dataType = 'DB'; format = 'Int'; dbNr = 9; address = 4; bitNr = 0 } }
        'addressBuild' { return [pscustomobject]@{ semanticRoundtripEqual = $true; byteBlob = 'BwgJ'; addressText = "DB $($Payload.dbNumber) DBD $($Payload.byteOffset)"; dataType = 'DB'; format = $Payload.dataType; dbNr = $Payload.dbNumber; address = $Payload.byteOffset; bitNr = 0 } }
        'screenPatchBuild' { return [pscustomobject]@{ semanticRoundtripEqual = $true; byteBlob = 'AQIE'; screenWidth = 800; screenHeight = 480; number = $Payload.number; usingTemplate = $Payload.usingTemplate } }
        'screenRead' { return [pscustomobject]@{ decoded = $true; screenWidth = 800; screenHeight = 480; number = 36; usingTemplate = $true } }
        'controlRead' { return [pscustomobject]@{ decoded = $true; objectReferences = @(); propertyKeys = @() } }
        'controlBuild' { return [pscustomobject]@{ semanticRoundtripEqual = $true; byteBlob = 'CgsN' } }
        'layerBuild' {
            $script:layerBuildCalls++
            $count = 0
            foreach ($slot in @($Payload.layers)) { $count += @($slot).Count }
            $bytes = [Text.Encoding]::UTF8.GetBytes("LAYER_$count")
            return [pscustomobject]@{ semanticRoundtripEqual = $true; layerBlob = [Convert]::ToBase64String($bytes); membershipCount = $count }
        }
        default { throw "Unexpected native fixture: $Operation" }
    }
}

$ctx = [pscustomobject]@{ Transaction = $null }

# Guard 1: IsStructureElement=1 MUST be rejected pre-write
Assert-Reject 'updateExternalTag rejects IsStructureElement=1 pre-write' {
    New-SmartExternalTagPatchPlan $ctx ([ordered]@{
        version = 1; operation = 'updateExternalTag'; tagId = [string]$structTagId
        beforeAddress = 'DB 9 DBW 4'; beforeDataType = 'Int'; dataType = 'Real'; dbNumber = 9; byteOffset = 4
    })
} 'structure-element'

# Guard 2: Standalone tag Int->Real plans HmiAddressTable + HmiTagTable + DataType BackReference (3 rows)
$script:isStructRow = $false
$updPlan = New-SmartExternalTagPatchPlan $ctx ([ordered]@{
    version = 1; operation = 'updateExternalTag'; tagId = [string]$standaloneTagId
    beforeAddress = 'DB 9 DBW 4'; beforeDataType = 'Int'; dataType = 'Real'; dbNumber = 9; byteOffset = 4
})
Assert-Check 'updateExternalTag Int->Real plans 3 exact row updates (Address, Tag, BackRef)' (
    $updPlan.Changes.Count -eq 3 -and
    ($updPlan.Changes | Where-Object Table -ceq 'dbo.HmiAddressTable').After.Address -ceq 'DB 9 DBD 4' -and
    ($updPlan.Changes | Where-Object Table -ceq 'dbo.HmiTagTable').After.DataTypeId -eq $realDtId -and
    ($updPlan.Changes | Where-Object Table -ceq 'dbo.HmiTagTable').After.Length -eq 4 -and
    ($updPlan.Changes | Where-Object Table -ceq 'dbo.HmiBackReferenceTable').After.ObjSource -eq $realDtId
)

# Guard 3: Batch creating a screen + inserting two rectangles embeds coalesced LayerBlob directly into spInsertScreen Insert row (0 duplicate Screen rows)
$batchSpec = [ordered]@{
    version = 1
    operation = 'batch'
    operations = @(
        [ordered]@{ version = 1; operation = 'createScreen'; name = 'NewParams'; templateScreenId = [string]$screenTplId; number = 36; usingTemplate = $true }
        [ordered]@{ version = 1; operation = 'insertScreenControl'; screenRefName = 'NewParams'; kind = 'rectangle'; name = 'Card1'; templateId = [string]$rectTplId; layer = 5; x = 10; y = 20; width = 100; height = 40 }
        [ordered]@{ version = 1; operation = 'insertScreenControl'; screenRefName = 'NewParams'; kind = 'rectangle'; name = 'Card2'; templateId = [string]$rectTplId; layer = 5; x = 120; y = 20; width = 100; height = 40 }
    )
}
$batchPlan = New-SmartBatchPatchPlan $ctx $batchSpec
$screenChanges = @($batchPlan.Changes | Where-Object Table -ceq 'dbo.HmiScreenTable')
$expectedLayer2 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('LAYER_2'))
Assert-Check 'batch embeds coalesced LayerBlob into new screen Insert row without duplicate screen Update' (
    $screenChanges.Count -eq 1 -and
    $screenChanges[0].Kind -ceq 'Insert' -and
    $batchPlan.LayerUpdates.Count -eq 0 -and
    $batchPlan.SubPlans[0].Target.finalLayerBlob -ceq $expectedLayer2
)

# Guard 4: Duplicate control name on same screen within batch rejected
$dupCtrlBatch = [ordered]@{
    version = 1
    operation = 'batch'
    operations = @(
        [ordered]@{ version = 1; operation = 'createScreen'; name = 'NewParams2'; templateScreenId = [string]$screenTplId; number = 37; usingTemplate = $true }
        [ordered]@{ version = 1; operation = 'insertScreenControl'; screenRefName = 'NewParams2'; kind = 'rectangle'; name = 'SameName'; templateId = [string]$rectTplId; layer = 5; x = 10; y = 20; width = 100; height = 40 }
        [ordered]@{ version = 1; operation = 'insertScreenControl'; screenRefName = 'NewParams2'; kind = 'rectangle'; name = 'SameName'; templateId = [string]$rectTplId; layer = 5; x = 120; y = 20; width = 100; height = 40 }
    )
}
Assert-Reject 'batch rejects duplicate control name on same screen' {
    New-SmartBatchPatchPlan $ctx $dupCtrlBatch
} 'Duplicate control name'

# Guard 5: New-SmartMixedPackedReferences packs 20-byte typed entries accurately
$packed = New-SmartMixedPackedReferences @(
    [pscustomobject]@{ TypeCode = 2; Id = [Guid]$g1 }
    [pscustomobject]@{ TypeCode = 4; Id = [Guid]$g2 }
)
$decodedRefs = @(ConvertFrom-SmartTypedReferences ([Convert]::ToBase64String($packed)))
Assert-Check 'New-SmartMixedPackedReferences roundtrips via ConvertFrom-SmartTypedReferences' (
    $packed.Length -eq 40 -and $decodedRefs.Count -eq 2 -and
    $decodedRefs[0].typeCode -eq 2 -and $decodedRefs[0].id -eq [Guid]$g1 -and
    $decodedRefs[1].typeCode -eq 4 -and $decodedRefs[1].id -eq [Guid]$g2
)

[pscustomobject]@{
    passed = $true
    assertion_count = $script:checks
    assertions = $assertions.ToArray()
    scope = 'Isolated v0.4 specification, negative guards and batch LayerBlob coalescing fixtures'
    sql_connected = $false
    vendor_loaded = $false
} | ConvertTo-Json -Depth 5
