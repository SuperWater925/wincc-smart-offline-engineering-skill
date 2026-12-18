# SPDX-License-Identifier: MIT
# Bounded offline operations for ordinary numbered screens and controls:
#   - createScreen: create a new ordinary numbered screen (optionally UsingTemplate=true)
#   - rebindPropertyTag: rebind IOField / SymbolicIOField / Switch ProcessValue (+ optional IOField format/mode update)
#   - insertScreenControl: insert a cloned IOField / Switch / TextField / Rectangle / ActivateScreen navButton onto an ordinary screen (+ optional static TextField placeholder replacement)

function New-SmartMixedPackedReferences {
    param([object[]]$Entries)
    if (-not $Entries -or $Entries.Count -eq 0) { return $null }
    $result = New-Object byte[] (20 * $Entries.Count)
    for ($i = 0; $i -lt $Entries.Count; $i++) {
        [BitConverter]::GetBytes([int]$Entries[$i].TypeCode).CopyTo($result, 20 * $i)
        ([Guid]$Entries[$i].Id).ToByteArray().CopyTo($result, 20 * $i + 4)
    }
    return ,$result
}

function Get-SmartProjectTypeMap {
    param($Context)
    $map = @{}
    foreach ($row in @(Invoke-SmartQuery $Context 'SELECT TypeCode, TypeName FROM dbo.HmiTypeTable ORDER BY TypeCode;')) {
        $map[[string]$row.TypeName] = [int]$row.TypeCode
    }
    return $map
}

function Get-SmartSingleLanguageSlots {
    param($Context)
    $languages = @(Invoke-SmartQuery $Context 'SELECT b.ObjName AS name, l.LanguageNumber AS number FROM dbo.HmiBasicTable b JOIN dbo.HmiProjectLanguageTable l ON l.Id=b.ObjId AND l.FkColSessionId=b.SessionId WHERE b.SessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0 AND l.LanguageNumber>=0 ORDER BY l.LanguageNumber;')
    if ($languages.Count -ne 1 -or $languages[0].number -notin (0..31) -or [string]::IsNullOrWhiteSpace($languages[0].name)) {
        throw 'Text operations require exactly one active project language'
    }
    $slots = @([pscustomobject]@{ name = [string]$languages[0].name; number = [int]$languages[0].number })
    return ,$slots
}

function Get-SmartScreenLayerState {
    param($Context, $ScreenRow, $BatchState)
    $sidKey = [string]([Guid]$ScreenRow.ObjId)
    if ($BatchState -and $BatchState.ScreenLayers.ContainsKey($sidKey)) {
        return $BatchState.ScreenLayers[$sidKey]
    }
    $nativeLayers = Invoke-SmartNative -Context $Context -Operation layerRead -Payload @{ layerBlob = $ScreenRow.LayerBlob }
    if (-not $nativeLayers.decoded -or @($nativeLayers.layers).Count -ne 33) {
        throw "Screen $sidKey LayerBlob could not be decoded into 33 layer slots"
    }
    $lists = New-Object 'Collections.Generic.List[object]'
    foreach ($slot in 0..32) {
        $list = New-Object 'Collections.Generic.List[Guid]'
        foreach ($id in @($nativeLayers.layers[$slot])) { $list.Add([Guid]$id) }
        $lists.Add($list)
    }
    $state = [pscustomobject]@{
        ScreenId = [Guid]$ScreenRow.ObjId
        OriginalLayerBlob = [string]$ScreenRow.LayerBlob
        LayerLists = $lists
        Dirty = $false
        IsNewScreen = $false
        CreateScreenPlan = $null
    }
    if ($BatchState) { $BatchState.ScreenLayers[$sidKey] = $state }
    return $state
}

function Resolve-SmartTargetTagInfo {
    param($Context, $TagId, $TagRefName, [byte]$DeviceNumber, $BatchState)
    if ($TagId -and $TagRefName) { throw 'Specify either tagId or tagRefName, not both' }
    if ($TagRefName) {
        if (-not $BatchState -or -not $BatchState.TagIdByName.ContainsKey([string]$TagRefName)) {
            throw "tagRefName '$TagRefName' was not created earlier in this batch"
        }
        $resolvedId = [Guid]$BatchState.TagIdByName[[string]$TagRefName]
        $info = $BatchState.TagInfoById[[string]$resolvedId]
        if ($info.DeviceNumber -ne $DeviceNumber) { throw "Batch tag '$TagRefName' belongs to a different device" }
        return $info
    }
    if (-not $TagId) { throw 'A target tagId or tagRefName is required' }
    $tid = [Guid]$TagId
    if ($BatchState -and $BatchState.TagInfoById.ContainsKey([string]$tid)) {
        $info = $BatchState.TagInfoById[[string]$tid]
        if ($info.DeviceNumber -ne $DeviceNumber) { throw "Tag $tid belongs to a different device" }
        return $info
    }
    $rows = @(Invoke-SmartQuery $Context 'SELECT b.ObjId, b.ObjName, b.ObjTypeCode, b.DeviceNumber, a.Address, a.DataType AS AddrDataType FROM dbo.HmiBasicTable b JOIN dbo.HmiTagTable t ON t.TagId=b.ObjId AND t.FkColSessionId=b.SessionId LEFT JOIN dbo.HmiAddressTable a ON a.Id=t.AddressId AND a.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND b.DeviceNumber=@device AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0;' @{ id = $tid; device = $DeviceNumber })
    if ($rows.Count -ne 1) { throw "Target tag $tid was not found as a live tag on device $DeviceNumber" }
    return [pscustomobject]@{ Id = [Guid]$rows[0].ObjId; Name = [string]$rows[0].ObjName; DataType = [string]$rows[0].AddrDataType; Address = [string]$rows[0].Address; DeviceNumber = [byte]$rows[0].DeviceNumber; ObjTypeCode = [int]$rows[0].ObjTypeCode }
}

function Resolve-SmartScreenRow {
    param($Context, $ScreenId, $ScreenRefName, $BatchState)
    if ($ScreenId -and $ScreenRefName) { throw 'Specify either screenId or screenRefName, not both' }
    if ($ScreenRefName) {
        if (-not $BatchState -or -not $BatchState.ScreenIdByName.ContainsKey([string]$ScreenRefName)) {
            throw "screenRefName '$ScreenRefName' was not created earlier in this batch"
        }
        $sid = [Guid]$BatchState.ScreenIdByName[[string]$ScreenRefName]
        return $BatchState.ScreenRowsById[[string]$sid]
    }
    if (-not $ScreenId) { throw 'A screenId or screenRefName is required' }
    $sid = [Guid]$ScreenId
    if ($BatchState -and $BatchState.ScreenRowsById.ContainsKey([string]$sid)) {
        return $BatchState.ScreenRowsById[[string]$sid]
    }
    $screens = @(Invoke-SmartQuery $Context 'SELECT b.*, s.* FROM dbo.HmiBasicTable b JOIN dbo.HmiScreenTable s ON s.Id=b.ObjId AND s.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0 AND s.Number>0;' @{ id = $sid })
    if ($screens.Count -ne 1 -or $screens[0].ObjName -ceq 'Template') { throw "Target screen $sid must be a live ordinary numbered screen" }
    Assert-SmartOrdinaryScreenType $Context $screens[0].ObjTypeCode
    Assert-SmartAuditedDevice $screens[0].ScreenDeviceType
    return $screens[0]
}

# ==============================================================================
# createScreen
# ==============================================================================
function Assert-SmartCreateScreenPatchSpec {
    param($Spec)
    Assert-SmartAllowedKeys $Spec @('version','operation','name','templateScreenId') @('number','usingTemplate') 'createScreen specification'
    if (($Spec.version -isnot [int] -and $Spec.version -isnot [long]) -or $Spec.version -ne 1 -or $Spec.operation -cne 'createScreen') {
        throw 'createScreen requires version 1 and operation createScreen'
    }
    if ($Spec.name -isnot [string] -or [string]::IsNullOrWhiteSpace($Spec.name) -or $Spec.name.Length -gt 150 -or $Spec.name -ceq 'Template') {
        throw 'createScreen name must be a nonempty string of 1..150 characters and not Template'
    }
    Assert-SmartRequiredGuid $Spec.templateScreenId 'templateScreenId'
    if ($null -ne $Spec.number) { [void](Assert-SmartInteger $Spec.number 'number' 1 32767) }
    if ($null -ne $Spec.usingTemplate -and $Spec.usingTemplate -isnot [bool]) {
        throw 'createScreen usingTemplate must be a Boolean'
    }
}

function New-SmartCreateScreenPatchPlan {
    param($Context, $Spec, $BatchState = $null)
    Assert-SmartCreateScreenPatchSpec $Spec

    $tplId = [Guid]$Spec.templateScreenId
    $tplRows = @(Invoke-SmartQuery $Context 'SELECT b.*, s.* FROM dbo.HmiBasicTable b JOIN dbo.HmiScreenTable s ON s.Id=b.ObjId AND s.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0 AND s.Number>0;' @{ id = $tplId })
    if ($tplRows.Count -ne 1 -or $tplRows[0].ObjName -ceq 'Template') { throw "createScreen templateScreenId $tplId must be a live ordinary numbered screen" }
    $tpl = $tplRows[0]
    Assert-SmartOrdinaryScreenType $Context $tpl.ObjTypeCode
    Assert-SmartAuditedDevice $tpl.ScreenDeviceType
    $device = [byte]$tpl.DeviceNumber

    $existing = @(Invoke-SmartQuery $Context 'SELECT b.ObjId, b.ObjName, s.Number FROM dbo.HmiBasicTable b JOIN dbo.HmiScreenTable s ON s.Id=b.ObjId AND s.FkColSessionId=b.SessionId WHERE b.SessionId=-1 AND b.DeviceNumber=@device AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0 AND s.Number>0;' @{ device = $device })
    $screenName = [string]$Spec.name
    if (@($existing | Where-Object { $_.ObjName -eq $screenName }).Count -gt 0) { throw "Screen name already exists: $screenName" }
    if ($BatchState -and $BatchState.ScreenIdByName.ContainsKey($screenName)) { throw "Duplicate screen name in batch: $screenName" }

    $usedNumbers = [Collections.Generic.HashSet[int]]::new()
    foreach ($e in $existing) { [void]$usedNumbers.Add([int]$e.Number) }
    if ($BatchState) {
        foreach ($sr in $BatchState.ScreenRowsById.Values) { [void]$usedNumbers.Add([int]$sr.Number) }
    }
    $number = if ($null -ne $Spec.number) { [int]$Spec.number } else {
        $maxNum = 0
        foreach ($n in $usedNumbers) { if ($n -gt $maxNum) { $maxNum = $n } }
        $maxNum + 1
    }
    if ($number -lt 1 -or $number -gt 32767 -or $usedNumbers.Contains($number)) {
        throw "Screen number $number is invalid or already in use"
    }

    $usingTemplate = if ($null -ne $Spec.usingTemplate) { [bool]$Spec.usingTemplate } else { $true }
    $builtScreen = Invoke-SmartNative -Context $Context -Operation screenPatchBuild -Payload @{
        templateBlob = $tpl.ByteBlob; number = $number; usingTemplate = $usingTemplate
    }
    if (-not $builtScreen.semanticRoundtripEqual -or $builtScreen.screenWidth -lt 1 -or $builtScreen.screenHeight -lt 1) {
        throw 'Native screenV4Build verification failed'
    }

    $emptyLists = New-Object 'Collections.Generic.List[object]'
    foreach ($slot in 0..32) { $emptyLists.Add((New-Object 'Collections.Generic.List[Guid]')) }
    $emptyArrays = @($emptyLists | ForEach-Object { ,@($_.ToArray()) })
    $emptyLayerBuilt = Invoke-SmartNative -Context $Context -Operation layerBuild -Payload @{ layers = $emptyArrays }
    if (-not $emptyLayerBuilt.semanticRoundtripEqual) { throw 'Native empty LayerBlob build failed' }

    $screenId = [Guid]::NewGuid()
    $sp = New-SmartStaticBasicParameters $tpl $screenId $screenName ([Guid]$tpl.ParentId) ([int]$tpl.ObjParentTypeCode) $device $null $null
    $sp.screenDeviceType = [string]$tpl.ScreenDeviceType
    $sp.byteBlob = ConvertTo-SmartStaticBytes $builtScreen.byteBlob
    $sp.layerBlob = ConvertTo-SmartStaticBytes $emptyLayerBuilt.layerBlob
    $sp.number = $number

    $calls = @([pscustomobject]@{ Procedure = 'dbo.spInsertScreen'; Parameters = $sp; Kind = 'ordinary_screen'; Id = $screenId })
    Assert-SmartProcedurePlans -Context $Context -Calls $calls | Out-Null
    $changes = @(Get-SmartProcedureRowChanges $calls @() $sp.layerBlob $screenId)

    $plan = [pscustomobject]@{
        Spec = $Spec
        Target = [pscustomobject]@{
            scope = 'new ordinary numbered screen'
            screenId = $screenId; name = $screenName; number = $number; usingTemplate = $usingTemplate
            screenWidth = [int]$builtScreen.screenWidth; screenHeight = [int]$builtScreen.screenHeight
            deviceNumber = $device; objTypeCode = [int]$tpl.ObjTypeCode; screenDeviceType = [string]$tpl.ScreenDeviceType
            finalLayerBlob = [string]$emptyLayerBuilt.layerBlob
        }
        Calls = $calls
        Changes = $changes
    }

    if ($BatchState) {
        $virtualRow = [pscustomobject]@{
            ObjId = $screenId; ObjName = $screenName; ObjTypeCode = [int]$tpl.ObjTypeCode
            DeviceNumber = $device; ScreenDeviceType = [string]$tpl.ScreenDeviceType
            Number = $number; ByteBlob = [string]$builtScreen.byteBlob
            LayerBlob = [string]$emptyLayerBuilt.layerBlob; IsNewScreen = $true
        }
        $BatchState.ScreenIdByName[$screenName] = $screenId
        $BatchState.ScreenRowsById[[string]$screenId] = $virtualRow
        $BatchState.ScreenLayers[[string]$screenId] = [pscustomobject]@{
            ScreenId = $screenId
            OriginalLayerBlob = [string]$emptyLayerBuilt.layerBlob
            LayerLists = $emptyLists
            Dirty = $false
            IsNewScreen = $true
            CreateScreenPlan = $plan
        }
    }

    return $plan
}

function Invoke-SmartCreateScreenPatchPlan {
    param($Context, $Plan)
    if (-not $Context.Transaction) { throw 'createScreen requires the runner-owned transaction' }
    Assert-SmartProcedurePlans -Context $Context -Calls @($Plan.Calls) | Out-Null
    Invoke-SmartProcedure -Context $Context -Name 'dbo.spInsertScreen' -Parameters $Plan.Calls[0].Parameters
}

function Test-SmartCreateScreenPatchReadback {
    param($Context, $Plan)
    $t = $Plan.Target
    $sid = [Guid]$t.screenId
    $rows = @(Invoke-SmartQuery $Context 'SELECT b.*, s.* FROM dbo.HmiBasicTable b JOIN dbo.HmiScreenTable s ON s.Id=b.ObjId AND s.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND b.Deleted=0;' @{ id = $sid })
    if ($rows.Count -ne 1 -or $rows[0].ObjName -cne $t.name -or [int]$rows[0].Number -ne [int]$t.number) {
        throw "Reloaded screen $sid metadata differs"
    }
    $sRead = Invoke-SmartNative -Context $Context -Operation screenRead -Payload @{ byteBlob = $rows[0].ByteBlob }
    if (-not $sRead.decoded -or [int]$sRead.number -ne [int]$t.number -or [bool]$sRead.usingTemplate -ne [bool]$t.usingTemplate) {
        throw "Reloaded screen $sid native ByteBlob differs"
    }
    $lRead = Invoke-SmartNative -Context $Context -Operation layerRead -Payload @{ layerBlob = $rows[0].LayerBlob }
    if (-not $lRead.decoded -or $rows[0].LayerBlob -cne $t.finalLayerBlob) {
        throw "Reloaded screen $sid LayerBlob differs"
    }
    return [pscustomobject]@{
        all_passed = $true; operation = 'createScreen'; screen_id = $sid; name = $t.name; number = $t.number
        using_template = $t.usingTemplate; membership_count = $lRead.membershipCount
        engineering_host_loaded = $false; compiled = $false
    }
}

# ==============================================================================
# rebindPropertyTag & insertScreenControl
# ==============================================================================
function Assert-SmartControlBindingPatchSpec {
    param($Spec)
    if (($Spec.version -isnot [int] -and $Spec.version -isnot [long]) -or $Spec.version -ne 1) {
        throw 'Control binding patch requires version 1'
    }
    if ($Spec.operation -ceq 'rebindPropertyTag') {
        Assert-SmartAllowedKeys $Spec @('version','operation','screenId','controlId','beforeTagId') @('afterTagId','afterTagRefName','formatPattern','fieldLength','mode') 'rebindPropertyTag specification'
        Assert-SmartRequiredGuid $Spec.screenId 'screenId'
        Assert-SmartRequiredGuid $Spec.controlId 'controlId'
        Assert-SmartRequiredGuid $Spec.beforeTagId 'beforeTagId'
        Assert-SmartOptionalGuid $Spec.afterTagId 'afterTagId'
        if (-not $Spec.afterTagId -and -not $Spec.afterTagRefName) { throw 'rebindPropertyTag requires afterTagId or afterTagRefName' }
        if ($Spec.afterTagId -and $Spec.afterTagRefName) { throw 'rebindPropertyTag accepts either afterTagId or afterTagRefName, not both' }
        if ($null -ne $Spec.afterTagRefName -and ($Spec.afterTagRefName -isnot [string] -or [string]::IsNullOrWhiteSpace($Spec.afterTagRefName))) {
            throw 'afterTagRefName must be a nonempty string'
        }
        if ($null -ne $Spec.formatPattern -and ($Spec.formatPattern -isnot [string] -or $Spec.formatPattern -cnotmatch '^[sS]?[90]+(\.[90]+)?$')) {
            throw "Unsupported formatPattern: $($Spec.formatPattern)"
        }
        if ($null -ne $Spec.fieldLength) { [void](Assert-SmartInteger $Spec.fieldLength 'fieldLength' 1 32) }
        if ($null -ne $Spec.mode -and ($Spec.mode -isnot [string] -or $Spec.mode -cnotin @('Input','Output','InOutput'))) {
            throw "Unsupported IOField mode: $($Spec.mode)"
        }
        return
    }
    if ($Spec.operation -ceq 'insertScreenControl') {
        Assert-SmartAllowedKeys $Spec @('version','operation','kind','name','templateId','layer','x','y','width','height') @('screenId','screenRefName','tagId','tagRefName','formatPattern','fieldLength','mode','textOff','textOn','onValue','text','replacePlaceholderId','activateScreenEntryTemplateId','targetScreenId','targetScreenRefName','eventName') 'insertScreenControl specification'
        Assert-SmartOptionalGuid $Spec.screenId 'screenId'
        if (-not $Spec.screenId -and -not $Spec.screenRefName) { throw 'insertScreenControl requires screenId or screenRefName' }
        if ($Spec.screenId -and $Spec.screenRefName) { throw 'Specify either screenId or screenRefName, not both' }
        Assert-SmartRequiredGuid $Spec.templateId 'templateId'
        Assert-SmartOptionalGuid $Spec.tagId 'tagId'
        Assert-SmartOptionalGuid $Spec.replacePlaceholderId 'replacePlaceholderId'
        Assert-SmartOptionalGuid $Spec.activateScreenEntryTemplateId 'activateScreenEntryTemplateId'
        Assert-SmartOptionalGuid $Spec.targetScreenId 'targetScreenId'
        if ($Spec.kind -isnot [string] -or $Spec.kind -cnotin @('io','switch','text','rectangle','navButton')) {
            throw 'insertScreenControl kind must be io, switch, text, rectangle or navButton'
        }
        if ($Spec.name -isnot [string] -or [string]::IsNullOrWhiteSpace($Spec.name) -or $Spec.name.Length -gt 150) {
            throw 'insertScreenControl name must be a string of 1..150 characters'
        }
        [void](Assert-SmartInteger $Spec.layer 'layer' 0 31)
        [void](Assert-SmartInteger $Spec.x 'x' 0 ([int]::MaxValue))
        [void](Assert-SmartInteger $Spec.y 'y' 0 ([int]::MaxValue))
        [void](Assert-SmartInteger $Spec.width 'width' 1 ([int]::MaxValue))
        [void](Assert-SmartInteger $Spec.height 'height' 1 ([int]::MaxValue))
        if ($Spec.kind -in @('io','switch')) {
            if (-not $Spec.tagId -and -not $Spec.tagRefName) { throw "insertScreenControl ($($Spec.kind)) requires tagId or tagRefName" }
            if ($Spec.tagId -and $Spec.tagRefName) { throw 'Specify either tagId or tagRefName, not both' }
        }
        if ($Spec.kind -ceq 'io') {
            if ($null -ne $Spec.formatPattern -and ($Spec.formatPattern -isnot [string] -or $Spec.formatPattern -cnotmatch '^[sS]?[90]+(\.[90]+)?$')) {
                throw "Unsupported formatPattern: $($Spec.formatPattern)"
            }
            if ($null -ne $Spec.fieldLength) { [void](Assert-SmartInteger $Spec.fieldLength 'fieldLength' 1 32) }
            if ($null -ne $Spec.mode -and ($Spec.mode -isnot [string] -or $Spec.mode -cnotin @('Input','Output','InOutput'))) {
                throw "Unsupported IOField mode: $($Spec.mode)"
            }
        }
        if ($Spec.kind -ceq 'switch') {
            if ($null -ne $Spec.textOff -and $Spec.textOff -isnot [string]) { throw 'Switch textOff must be a string' }
            if ($null -ne $Spec.textOn -and $Spec.textOn -isnot [string]) { throw 'Switch textOn must be a string' }
            if ($null -ne $Spec.onValue) { [void](Assert-SmartInteger $Spec.onValue 'onValue' 0 65535) }
        }
        if ($Spec.kind -ceq 'text') {
            if ($Spec.text -isnot [string]) { throw 'insertScreenControl (text) requires a string text value' }
        }
        if ($Spec.kind -ceq 'navButton') {
            if ($Spec.text -isnot [string]) { throw 'insertScreenControl (navButton) requires a string text label' }
            if (-not $Spec.activateScreenEntryTemplateId) { throw 'insertScreenControl (navButton) requires activateScreenEntryTemplateId' }
            if (-not $Spec.targetScreenId -and -not $Spec.targetScreenRefName) { throw 'insertScreenControl (navButton) requires targetScreenId or targetScreenRefName' }
            if ($Spec.targetScreenId -and $Spec.targetScreenRefName) { throw 'Specify either targetScreenId or targetScreenRefName, not both' }
            if ($null -ne $Spec.eventName -and $Spec.eventName -cnotin @('OnButtonUp','OnButtonDown')) { throw 'navButton eventName must be OnButtonUp or OnButtonDown' }
        }
        return
    }
    throw "Unsupported control binding operation: $($Spec.operation)"
}

function New-SmartControlBindingPatchPlan {
    param($Context, $Spec, $BatchState = $null)
    Assert-SmartControlBindingPatchSpec $Spec
    $types = Get-SmartProjectTypeMap $Context
    $screen = Resolve-SmartScreenRow $Context $Spec.screenId $Spec.screenRefName $BatchState
    $screenId = [Guid]$screen.ObjId
    $device = [byte]$screen.DeviceNumber
    $screenType = [int]$screen.ObjTypeCode

    if ($Spec.operation -ceq 'rebindPropertyTag') {
        $controlId = [Guid]$Spec.controlId
        $items = @(Invoke-SmartQuery $Context 'SELECT b.*, i.* FROM dbo.HmiBasicTable b JOIN dbo.HmiScreenItemTable i ON i.Id=b.ObjId AND i.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0;' @{ id = $controlId })
        if ($items.Count -ne 1 -or $items[0].HmiSubType -cnotin @('IOField','SymbolicIOField','Switch')) {
            throw "rebindPropertyTag requires one live IOField, SymbolicIOField or Switch control: $controlId"
        }
        $item = $items[0]
        if ($item.ParentId -ne $screenId -or $item.ContainerId -ne $screenId -or $item.DeviceNumber -ne $device) {
            throw "Control $controlId is not a direct member of screen $screenId"
        }
        $dyns = @(Invoke-SmartQuery $Context "SELECT b.*, d.* FROM dbo.HmiBasicTable b JOIN dbo.HmiDynamicTable d ON d.Id=b.ObjId AND d.FkColSessionId=b.SessionId WHERE b.ParentId=@ctrl AND b.SessionId=-1 AND b.Deleted=0 AND b.Destroyed=0 AND d.HmiSubType='Siemens.Simatic.Hmi.Utah.Dynamics.PropertyTag' AND d.DynamicType=4;" @{ ctrl = $controlId })
        if ($dyns.Count -ne 1) { throw "Control $controlId must have exactly one live PropertyTag dynamic" }
        $dyn = $dyns[0]
        $dynId = [Guid]$dyn.ObjId
        $beforeTagId = [Guid]$Spec.beforeTagId

        $dynRead = Invoke-SmartNative -Context $Context -Operation propertyTagRead -Payload @{ byteBlob = $dyn.ByteBlob }
        if (-not $dynRead.decoded -or [Guid]$dynRead.tagId -ne $beforeTagId -or @($dynRead.parentProperties).Count -ne 1 -or $dynRead.parentProperties[0] -cne 'ProcessValue') {
            throw "Control $controlId PropertyTag preimage differs (stored tagId=$($dynRead.tagId), expected $beforeTagId)"
        }
        $brs = @(Invoke-SmartQuery $Context 'SELECT BackRefId, ObjSource, ObjDest, ObjDestTypeCode FROM dbo.HmiBackReferenceTable WHERE ObjSource=@src AND ObjDest=@dest AND ObjDestTypeCode=@tc AND Deleted=0;' @{ src = $beforeTagId; dest = $dynId; tc = [int]$dyn.ObjTypeCode })
        if ($brs.Count -ne 1) { throw "Expected exactly one live BackReference from $beforeTagId to dynamic $dynId" }
        $brId = [Guid]$brs[0].BackRefId

        $targetTag = Resolve-SmartTargetTagInfo $Context $Spec.afterTagId $Spec.afterTagRefName $device $BatchState
        $afterTagId = [Guid]$targetTag.Id

        $changes = [Collections.Generic.List[object]]::new()
        $reboundDynBlob = $null
        if ($afterTagId -ne $beforeTagId) {
            $builtDyn = Invoke-SmartNative -Context $Context -Operation propertyTagBuild -Payload @{ templateBlob = $dyn.ByteBlob; tagId = $afterTagId; dynamicId = $dynId }
            if (-not $builtDyn.NativeRoundtripEqual) { throw 'Native PropertyTag rebind roundtrip failed' }
            $reboundDynBlob = [string]$builtDyn.ByteBlob
            $changes.Add([pscustomobject]@{
                Table = 'dbo.HmiDynamicTable'
                Key = [ordered]@{ Id = $dynId; FkColSessionId = [int16]-1 }
                Before = [ordered]@{ ByteBlob = [string]$dyn.ByteBlob }
                After = [ordered]@{ ByteBlob = $reboundDynBlob }
                Kind = 'Update'
            })
            $changes.Add([pscustomobject]@{
                Table = 'dbo.HmiBackReferenceTable'
                Key = [ordered]@{ BackRefId = $brId }
                Before = [ordered]@{ ObjSource = $beforeTagId }
                After = [ordered]@{ ObjSource = $afterTagId }
                Kind = 'Update'
            })
        }

        $afterIoBlob = $null; $afterFormat = $null; $afterFieldLength = $null; $afterMode = $null
        if ($null -ne $Spec.formatPattern -or $null -ne $Spec.fieldLength -or $null -ne $Spec.mode) {
            if ($item.HmiSubType -cne 'IOField') { throw 'formatPattern/fieldLength/mode updates are supported only on IOField controls' }
            $ioPayload = @{ templateBlob = $item.ByteBlob }
            if ($null -ne $Spec.formatPattern) { $ioPayload.formatPattern = [string]$Spec.formatPattern }
            if ($null -ne $Spec.fieldLength) { $ioPayload.fieldLength = [int]$Spec.fieldLength }
            if ($null -ne $Spec.mode) { $ioPayload.mode = [string]$Spec.mode }
            $builtIo = Invoke-SmartNative -Context $Context -Operation ioPatchBuild -Payload $ioPayload
            if (-not $builtIo.semanticRoundtripEqual) { throw 'Native IOField format/mode update roundtrip failed' }
            if ([string]$builtIo.byteBlob -cne [string]$item.ByteBlob) {
                $afterIoBlob = [string]$builtIo.byteBlob
                $afterFormat = $builtIo.formatPattern; $afterFieldLength = $builtIo.fieldLength; $afterMode = $builtIo.mode
                $changes.Add([pscustomobject]@{
                    Table = 'dbo.HmiScreenItemTable'
                    Key = [ordered]@{ Id = $controlId; FkColSessionId = [int16]-1 }
                    Before = [ordered]@{ ByteBlob = [string]$item.ByteBlob }
                    After = [ordered]@{ ByteBlob = $afterIoBlob }
                    Kind = 'Update'
                })
            }
        }
        if ($changes.Count -eq 0) { throw "rebindPropertyTag on $controlId would not change tag binding or IOField properties" }

        return [pscustomobject]@{
            Spec = $Spec
            Target = [pscustomobject]@{
                scope = 'existing control PropertyTag ProcessValue rebind'
                screenId = $screenId; controlId = $controlId; controlName = [string]$item.ObjName; subtype = [string]$item.HmiSubType
                dynamicId = $dynId; backRefId = $brId; beforeTagId = $beforeTagId; afterTagId = $afterTagId
                afterTagName = $targetTag.Name; formatPattern = $afterFormat; fieldLength = $afterFieldLength; mode = $afterMode
            }
            Changes = $changes.ToArray()
        }
    }

    # insertScreenControl
    $nativeScreen = Invoke-SmartNative -Context $Context -Operation screenRead -Payload @{ byteBlob = $screen.ByteBlob }
    if (-not $nativeScreen.decoded -or $nativeScreen.screenWidth -lt 1 -or $nativeScreen.screenHeight -lt 1) {
        throw "Screen $screenId native dimensions could not be decoded"
    }
    $x = [int]$Spec.x; $y = [int]$Spec.y; $w = [int]$Spec.width; $h = [int]$Spec.height; $layer = [int]$Spec.layer
    if ([long]$x + [long]$w -gt $nativeScreen.screenWidth -or [long]$y + [long]$h -gt $nativeScreen.screenHeight) {
        throw "Control '$($Spec.name)' ($x,$y ${w}x${h}) exceeds screen dimensions ($($nativeScreen.screenWidth)x$($nativeScreen.screenHeight))"
    }

    $controlName = [string]$Spec.name
    $isNewScreen = [bool]($screen.PSObject.Properties['IsNewScreen'] -and $screen.IsNewScreen)
    if (-not $isNewScreen) {
        $dup = @(Invoke-SmartQuery $Context 'SELECT ObjId FROM dbo.HmiBasicTable WHERE ParentId=@scr AND ObjName=@name AND SessionId=-1 AND Deleted=0;' @{ scr = $screenId; name = $controlName })
        if ($dup.Count -gt 0) { throw "Control name '$controlName' already exists on screen $screenId" }
    }
    $sidKey = [string]$screenId
    if ($BatchState) {
        if (-not $BatchState.CreatedControlNamesByScreen.ContainsKey($sidKey)) {
            $BatchState.CreatedControlNamesByScreen[$sidKey] = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        }
        if (-not $BatchState.CreatedControlNamesByScreen[$sidKey].Add($controlName)) {
            throw "Duplicate control name '$controlName' on screen $screenId inside batch"
        }
    }

    $expectedSubType = switch -Exact ($Spec.kind) {
        'io' { 'IOField' }
        'switch' { 'Switch' }
        'text' { 'TextField' }
        'rectangle' { 'Rectangle' }
        'navButton' { 'Button' }
    }
    $tplRows = @(Invoke-SmartQuery $Context 'SELECT b.*, i.* FROM dbo.HmiBasicTable b JOIN dbo.HmiScreenItemTable i ON i.Id=b.ObjId AND i.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND b.DeviceNumber=@device AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0 AND i.HmiSubType=@sub;' @{ id = [Guid]$Spec.templateId; device = $device; sub = $expectedSubType })
    if ($tplRows.Count -ne 1) { throw "Audited $expectedSubType template $($Spec.templateId) not found on device $device" }
    $tpl = $tplRows[0]
    $itemTypeCode = [int]$tpl.ObjTypeCode

    $newControlId = [Guid]::NewGuid()
    $calls = [Collections.Generic.List[object]]::new()
    $backRefs = [Collections.Generic.List[object]]::new()
    $extraChanges = [Collections.Generic.List[object]]::new()
    $textPlans = [Collections.Generic.List[object]]::new()
    $dynamicId = $null; $targetTag = $null; $languageSlots = $null; $builtBlob = $null; $forwardRefs = $null; $fontId = $null
    $navChain = $null

    if ($Spec.kind -ceq 'io') {
        $targetTag = Resolve-SmartTargetTagInfo $Context $Spec.tagId $Spec.tagRefName $device $BatchState
        $origIo = Invoke-SmartNative -Context $Context -Operation ioRead -Payload @{ byteBlob = $tpl.ByteBlob }
        if (-not $origIo.decoded) { throw 'IOField template could not be decoded' }
        $errIds = [Collections.Generic.List[Guid]]::new()
        foreach ($role in @('LowerLimitViolationErrorMessage', 'UpperLimitViolationErrorMessage')) {
            $roleRef = @($origIo.objectReferences | Where-Object { $_.property -ceq $role })
            if ($roleRef.Count -ne 1) { throw "IOField template missing $role handle" }
            $srcTxt = @(Invoke-SmartQuery $Context 'SELECT b.*, t.* FROM dbo.HmiBasicTable b JOIN dbo.HmiTextTable t ON t.Id=b.ObjId AND t.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.ParentId=@owner AND b.SessionId=-1 AND b.Deleted=0;' @{ id = [Guid]$roleRef[0].id; owner = [Guid]$tpl.ObjId })
            if ($srcTxt.Count -ne 1 -or $srcTxt[0].IsFormattedText -or $srcTxt[0].Language0) { throw 'IOField template must own two empty plain error texts' }
            $tid = [Guid]::NewGuid(); $errIds.Add($tid)
            $tp = New-SmartInteractiveRecordParameters $srcTxt[0] $tid $null $newControlId $itemTypeCode $device $screenId $screenType
            $tp.objName = $null
            $tp.textHashtable = ConvertTo-SmartStaticBytes $srcTxt[0].TextHashtable
            $tp.miscellaneousHashtable = ConvertTo-SmartStaticBytes $srcTxt[0].MiscellaneousHashtable
            $calls.Add([pscustomobject]@{ Procedure = 'dbo.spInsertText'; Parameters = $tp; Kind = 'io_error_text'; Id = $tid })
            $textPlans.Add([pscustomobject]@{ Id = $tid; Role = $role; PlainText = $null })
        }
        $ioPayload = @{ templateBlob = $tpl.ByteBlob; lowerErrorTextId = $errIds[0]; upperErrorTextId = $errIds[1] }
        if ($null -ne $Spec.formatPattern) { $ioPayload.formatPattern = [string]$Spec.formatPattern }
        if ($null -ne $Spec.fieldLength) { $ioPayload.fieldLength = [int]$Spec.fieldLength }
        if ($null -ne $Spec.mode) { $ioPayload.mode = [string]$Spec.mode }
        $builtIo = Invoke-SmartNative -Context $Context -Operation ioPatchBuild -Payload $ioPayload
        if (-not $builtIo.semanticRoundtripEqual) { throw 'Native IOField clone roundtrip failed' }
        $builtBlob = ConvertTo-SmartStaticBytes $builtIo.byteBlob
        $fontRef = @($builtIo.objectReferences | Where-Object { $_.property -ceq 'Font' })
        if ($fontRef.Count -ne 1) { throw 'IOField template missing Font handle' }
        $fontId = [Guid]$fontRef[0].id
        $backRefs.Add([pscustomobject]@{ BackRefId = [Guid]::NewGuid(); ObjSource = $fontId; ObjDest = $newControlId; ObjDestTypeCode = $itemTypeCode; Deleted = $false })

        $tplDyns = @(Invoke-SmartQuery $Context "SELECT b.*, d.* FROM dbo.HmiBasicTable b JOIN dbo.HmiDynamicTable d ON d.Id=b.ObjId AND d.FkColSessionId=b.SessionId WHERE b.ParentId=@owner AND b.SessionId=-1 AND b.Deleted=0 AND b.Destroyed=0 AND d.HmiSubType='Siemens.Simatic.Hmi.Utah.Dynamics.PropertyTag';" @{ owner = [Guid]$tpl.ObjId })
        if ($tplDyns.Count -ne 1) { throw 'IOField template must have one PropertyTag dynamic' }
        $tplDyn = $tplDyns[0]
        $dynamicId = [Guid]::NewGuid()
        $binding = Invoke-SmartNative -Context $Context -Operation propertyTagBuild -Payload @{ templateBlob = $tplDyn.ByteBlob; tagId = [Guid]$targetTag.Id; dynamicId = $dynamicId }
        if (-not $binding.NativeRoundtripEqual) { throw 'Native PropertyTag build failed for new IOField' }
        $dp = New-SmartInteractiveRecordParameters $tplDyn $dynamicId 'PropertyTag' $newControlId $itemTypeCode $device $screenId $screenType
        $dp.byteBlob = ConvertTo-SmartStaticBytes $binding.ByteBlob
        $dp.scriptHmiObjectId = $null; $dp.inputHmiObjectType = $null; $dp.inputHmiObjectId = $null; $dp.outputHmiObjectType = $null; $dp.outputHmiObjectId = $null
        $forwardRefs = ConvertTo-SmartStaticBytes $binding.OwnerForwardRefs
        $calls.Add([pscustomobject]@{ Procedure = 'dbo.spInsertDynamic'; Parameters = $dp; Kind = 'io_property_tag'; Id = $dynamicId })
        $backRefs.Add([pscustomobject]@{ BackRefId = [Guid]::NewGuid(); ObjSource = [Guid]$targetTag.Id; ObjDest = $dynamicId; ObjDestTypeCode = [int]$tplDyn.ObjTypeCode; Deleted = $false })
    }
    elseif ($Spec.kind -ceq 'switch') {
        $targetTag = Resolve-SmartTargetTagInfo $Context $Spec.tagId $Spec.tagRefName $device $BatchState
        $languageSlots = Get-SmartSingleLanguageSlots $Context
        $origSw = Invoke-SmartNative -Context $Context -Operation switchRead -Payload @{ byteBlob = $tpl.ByteBlob }
        if (-not $origSw.decoded) { throw 'Switch template could not be decoded' }
        $textOffStr = if ($null -ne $Spec.textOff) { [string]$Spec.textOff } else { '关' }
        $textOnStr = if ($null -ne $Spec.textOn) { [string]$Spec.textOn } else { '开' }
        $stateIds = [ordered]@{}
        $textTypeCode = $types['Siemens.Simatic.Hmi.Utah.Text.HmiText']
        $fontTypeCode = $types['Siemens.Simatic.Hmi.Utah.Text.HmiFontList']
        foreach ($pair in @(@{ Role = 'TextOff'; Value = $textOffStr }, @{ Role = 'TextOn'; Value = $textOnStr })) {
            $roleRef = @($origSw.objectReferences | Where-Object { $_.property -ceq $pair.Role })
            if ($roleRef.Count -ne 1) { throw "Switch template missing $($pair.Role) handle" }
            $srcTxt = @(Invoke-SmartQuery $Context 'SELECT b.*, t.* FROM dbo.HmiBasicTable b JOIN dbo.HmiTextTable t ON t.Id=b.ObjId AND t.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.ParentId=@owner AND b.SessionId=-1 AND b.Deleted=0;' @{ id = [Guid]$roleRef[0].id; owner = [Guid]$tpl.ObjId })
            if ($srcTxt.Count -ne 1 -or -not $srcTxt[0].IsFormattedText) { throw "Switch template $($pair.Role) must be a formatted Screens HmiText" }
            $tid = [Guid]::NewGuid(); $stateIds[$pair.Role] = $tid
            $plainMap = @{}; $plainMap[$languageSlots[0].name] = $pair.Value
            $builtTxt = Invoke-SmartNative -Context $Context -Operation textBuild -Payload @{ languageSlots = @($languageSlots); texts = $plainMap }
            if (-not $builtTxt.NativeRoundtripEqual) { throw "Native Switch $($pair.Role) text build failed" }
            $tp = New-SmartInteractiveRecordParameters $srcTxt[0] $tid $null $newControlId $itemTypeCode $device $screenId $screenType
            $tp.objName = $null
            foreach ($n in 0..3) { $tp["hashcode$n"] = [int]$builtTxt.Hashcodes[$n] }
            foreach ($n in 0..31) { $tp["language$n"] = $builtTxt.LanguageColumns.("Language$n") }
            $tp.textHashtable = ConvertTo-SmartStaticBytes $builtTxt.TextHashtable
            $tp.miscellaneousHashtable = ConvertTo-SmartStaticBytes $builtTxt.MiscellaneousHashtable
            $calls.Add([pscustomobject]@{ Procedure = 'dbo.spInsertText'; Parameters = $tp; Kind = 'switch_text'; Id = $tid })
            $textPlans.Add([pscustomobject]@{ Id = $tid; Role = $pair.Role; PlainText = $pair.Value })
        }
        $swPayload = @{ templateBlob = $tpl.ByteBlob; textOffId = $stateIds['TextOff']; textOnId = $stateIds['TextOn'] }
        if ($null -ne $Spec.onValue) { $swPayload.onValue = [int]$Spec.onValue }
        $builtSw = Invoke-SmartNative -Context $Context -Operation switchBuild -Payload $swPayload
        if (-not $builtSw.semanticRoundtripEqual) { throw 'Native Switch clone roundtrip failed' }
        $builtBlob = ConvertTo-SmartStaticBytes $builtSw.byteBlob
        $fontRef = @($builtSw.objectReferences | Where-Object { $_.property -ceq 'Font' })
        if ($fontRef.Count -ne 1) { throw 'Switch template missing Font handle' }
        $fontId = [Guid]$fontRef[0].id

        $tplDyns = @(Invoke-SmartQuery $Context "SELECT b.*, d.* FROM dbo.HmiBasicTable b JOIN dbo.HmiDynamicTable d ON d.Id=b.ObjId AND d.FkColSessionId=b.SessionId WHERE b.ParentId=@owner AND b.SessionId=-1 AND b.Deleted=0 AND b.Destroyed=0 AND d.HmiSubType='Siemens.Simatic.Hmi.Utah.Dynamics.PropertyTag';" @{ owner = [Guid]$tpl.ObjId })
        if ($tplDyns.Count -ne 1) { throw 'Switch template must have one PropertyTag dynamic' }
        $tplDyn = $tplDyns[0]
        $dynamicId = [Guid]::NewGuid()
        $binding = Invoke-SmartNative -Context $Context -Operation propertyTagBuild -Payload @{ templateBlob = $tplDyn.ByteBlob; tagId = [Guid]$targetTag.Id; dynamicId = $dynamicId }
        if (-not $binding.NativeRoundtripEqual) { throw 'Native PropertyTag build failed for new Switch' }
        $dp = New-SmartInteractiveRecordParameters $tplDyn $dynamicId 'PropertyTag' $newControlId $itemTypeCode $device $screenId $screenType
        $dp.byteBlob = ConvertTo-SmartStaticBytes $binding.ByteBlob
        $dp.scriptHmiObjectId = $null; $dp.inputHmiObjectType = $null; $dp.inputHmiObjectId = $null; $dp.outputHmiObjectType = $null; $dp.outputHmiObjectId = $null
        $calls.Add([pscustomobject]@{ Procedure = 'dbo.spInsertDynamic'; Parameters = $dp; Kind = 'switch_property_tag'; Id = $dynamicId })

        $forwardRefs = New-SmartMixedPackedReferences @(
            @{ TypeCode = $textTypeCode; Id = $stateIds['TextOff'] },
            @{ TypeCode = $textTypeCode; Id = $stateIds['TextOn'] },
            @{ TypeCode = $fontTypeCode; Id = $fontId },
            @{ TypeCode = [int]$tplDyn.ObjTypeCode; Id = $dynamicId }
        )
        $backRefs.Add([pscustomobject]@{ BackRefId = [Guid]::NewGuid(); ObjSource = $fontId; ObjDest = $newControlId; ObjDestTypeCode = $itemTypeCode; Deleted = $false })
        $backRefs.Add([pscustomobject]@{ BackRefId = [Guid]::NewGuid(); ObjSource = $stateIds['TextOff']; ObjDest = $newControlId; ObjDestTypeCode = $itemTypeCode; Deleted = $false })
        $backRefs.Add([pscustomobject]@{ BackRefId = [Guid]::NewGuid(); ObjSource = $stateIds['TextOn']; ObjDest = $newControlId; ObjDestTypeCode = $itemTypeCode; Deleted = $false })
        $backRefs.Add([pscustomobject]@{ BackRefId = [Guid]::NewGuid(); ObjSource = [Guid]$targetTag.Id; ObjDest = $dynamicId; ObjDestTypeCode = [int]$tplDyn.ObjTypeCode; Deleted = $false })
    }
    elseif ($Spec.kind -ceq 'rectangle') {
        if ($tpl.ForwardRefs) { throw 'Rectangle template must not have ForwardRefs/dynamics' }
        $tplDyns = @(Invoke-SmartQuery $Context 'SELECT b.ObjId FROM dbo.HmiBasicTable b JOIN dbo.HmiDynamicTable d ON d.Id=b.ObjId AND d.FkColSessionId=b.SessionId WHERE b.ParentId=@owner AND b.SessionId=-1 AND b.Deleted=0;' @{ owner = [Guid]$tpl.ObjId })
        if ($tplDyns.Count -gt 0) { throw 'Rectangle template must not have owned dynamics' }
        $builtRect = Invoke-SmartNative -Context $Context -Operation controlBuild -Payload @{ templateBlob = $tpl.ByteBlob }
        if (-not $builtRect.semanticRoundtripEqual) { throw 'Native Rectangle clone roundtrip failed' }
        $builtBlob = ConvertTo-SmartStaticBytes $builtRect.byteBlob
        $forwardRefs = $null
    }
    elseif ($Spec.kind -ceq 'navButton') {
        $activateScreenFuncId = [Guid]'bec8f1e5-2ab1-45f6-ad91-1d37c469eb91'
        $targetScreenRow = Resolve-SmartScreenRow $Context $Spec.targetScreenId $Spec.targetScreenRefName $BatchState
        $targetScreenId = [Guid]$targetScreenRow.ObjId
        $eventName = if ($Spec.eventName) { [string]$Spec.eventName } else { 'OnButtonUp' }

        $languageSlots = Get-SmartSingleLanguageSlots $Context
        $origBtn = Invoke-SmartNative -Context $Context -Operation buttonRead -Payload @{ byteBlob = $tpl.ByteBlob }
        if (-not $origBtn.decoded -or $origBtn.mode -ceq 'Invisible') { throw 'navButton template must be a decodable visible Button' }
        $stateIds = [ordered]@{}
        foreach ($role in @('TextOff','TextOn')) {
            $roleRef = @($origBtn.objectReferences | Where-Object { $_.property -ceq $role })
            if ($roleRef.Count -ne 1) { throw "Button template missing $role handle" }
            $srcTxt = @(Invoke-SmartQuery $Context 'SELECT b.*, t.* FROM dbo.HmiBasicTable b JOIN dbo.HmiTextTable t ON t.Id=b.ObjId AND t.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.ParentId=@owner AND b.SessionId=-1 AND b.Deleted=0;' @{ id = [Guid]$roleRef[0].id; owner = [Guid]$tpl.ObjId })
            if ($srcTxt.Count -ne 1 -or -not $srcTxt[0].IsFormattedText) { throw "Button template $role must be a formatted Screens HmiText" }
            $tid = [Guid]::NewGuid(); $stateIds[$role] = $tid
            $plainMap = @{}; $plainMap[$languageSlots[0].name] = [string]$Spec.text
            $builtTxt = Invoke-SmartNative -Context $Context -Operation textBuild -Payload @{ languageSlots = @($languageSlots); texts = $plainMap }
            if (-not $builtTxt.NativeRoundtripEqual) { throw "Native navButton $role text build failed" }
            $tp = New-SmartInteractiveRecordParameters $srcTxt[0] $tid $null $newControlId $itemTypeCode $device $screenId $screenType
            $tp.objName = $null
            foreach ($n in 0..3) { $tp["hashcode$n"] = [int]$builtTxt.Hashcodes[$n] }
            foreach ($n in 0..31) { $tp["language$n"] = $builtTxt.LanguageColumns.("Language$n") }
            $tp.textHashtable = ConvertTo-SmartStaticBytes $builtTxt.TextHashtable
            $tp.miscellaneousHashtable = ConvertTo-SmartStaticBytes $builtTxt.MiscellaneousHashtable
            $calls.Add([pscustomobject]@{ Procedure = 'dbo.spInsertText'; Parameters = $tp; Kind = 'button_text'; Id = $tid })
            $textPlans.Add([pscustomobject]@{ Id = $tid; Role = $role; PlainText = [string]$Spec.text })
        }
        $builtBtn = Invoke-SmartNative -Context $Context -Operation buttonBuild -Payload @{ templateBlob = $tpl.ByteBlob; textOffId = $stateIds['TextOff']; textOnId = $stateIds['TextOn'] }
        if (-not $builtBtn.semanticRoundtripEqual) { throw 'Native navButton clone roundtrip failed' }
        $builtBlob = ConvertTo-SmartStaticBytes $builtBtn.byteBlob
        $fontRef = @($builtBtn.objectReferences | Where-Object { $_.property -ceq 'Font' })
        if ($fontRef.Count -ne 1) { throw 'Button template missing Font handle' }
        $fontId = [Guid]$fontRef[0].id
        $backRefs.Add([pscustomobject]@{ BackRefId = [Guid]::NewGuid(); ObjSource = $fontId; ObjDest = $newControlId; ObjDestTypeCode = $itemTypeCode; Deleted = $false })

        # Audited ActivateScreen FunctionListEntry -> FunctionList -> EventScript + 2 ParameterInstances + blank slot
        $entryTplRows = @(Invoke-SmartQuery $Context 'SELECT b.*, e.* FROM dbo.HmiBasicTable b JOIN dbo.HmiFunctionListEntryTable e ON e.Id=b.ObjId AND e.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND b.Deleted=0;' @{ id = [Guid]$Spec.activateScreenEntryTemplateId })
        if ($entryTplRows.Count -ne 1 -or [Guid]$entryTplRows[0].FunctionId -ne $activateScreenFuncId) {
            throw "activateScreenEntryTemplateId $($Spec.activateScreenEntryTemplateId) must be an audited ActivateScreen function entry"
        }
        $entryTpl = $entryTplRows[0]
        $listTplRows = @(Invoke-SmartQuery $Context 'SELECT b.*, f.* FROM dbo.HmiBasicTable b JOIN dbo.HmiFunctionListTable f ON f.Id=b.ObjId AND f.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND b.Deleted=0;' @{ id = [Guid]$entryTpl.ParentId })
        if ($listTplRows.Count -ne 1) { throw 'Audited ActivateScreen parent HmiFunctionList is missing' }
        $listTpl = $listTplRows[0]
        $eventTplRows = @(Invoke-SmartQuery $Context "SELECT b.*, d.* FROM dbo.HmiBasicTable b JOIN dbo.HmiDynamicTable d ON d.Id=b.ObjId AND d.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND b.Deleted=0 AND d.HmiSubType='Siemens.Simatic.Hmi.Utah.Dynamics.EventScript';" @{ id = [Guid]$listTpl.ParentId })
        if ($eventTplRows.Count -ne 1) { throw 'Audited ActivateScreen parent EventScript is missing' }
        $eventTpl = $eventTplRows[0]
        $blankTplRows = @(Invoke-SmartQuery $Context 'SELECT TOP (1) b.*, e.* FROM dbo.HmiBasicTable b JOIN dbo.HmiFunctionListEntryTable e ON e.Id=b.ObjId AND e.FkColSessionId=b.SessionId WHERE b.ParentId=@list AND b.SessionId=-1 AND b.Deleted=0 AND e.FunctionId IS NULL ORDER BY e.Position;' @{ list = [Guid]$listTpl.ObjId })
        if ($blankTplRows.Count -ne 1) { throw 'Audited ActivateScreen empty function editor slot is missing' }
        $blankTpl = $blankTplRows[0]
        $paramTplRows = @(Invoke-SmartQuery $Context 'SELECT b.*, p.* FROM dbo.HmiBasicTable b JOIN dbo.HmiParameterInstanceTable p ON p.Id=b.ObjId AND p.FkColSessionId=b.SessionId WHERE b.ParentId=@entry AND b.SessionId=-1 AND b.Deleted=0 ORDER BY p.Position;' @{ entry = [Guid]$entryTpl.ObjId })
        if ($paramTplRows.Count -ne 2 -or $paramTplRows[0].Position -ne 0 -or $paramTplRows[1].Position -ne 1 -or -not $paramTplRows[1].NativeValueByteBlob) {
            throw 'Audited ActivateScreen entry must have two parameters (screen handle + object number 0)'
        }
        $p1Read = Invoke-SmartNative -Context $Context -Operation parameterRead -Payload @{ byteBlob = $paramTplRows[1].NativeValueByteBlob }
        if (-not $p1Read.decoded -or [int]$p1Read.nativeValue -ne 0) {
            throw 'Audited ActivateScreen parameter[1] must decode to Int32 0'
        }

        $dynamicId = [Guid]::NewGuid()
        $listId = [Guid]::NewGuid()
        $entryId = [Guid]::NewGuid()
        $blankId = [Guid]::NewGuid()
        $p0Id = [Guid]::NewGuid()
        $p1Id = [Guid]::NewGuid()

        $builtEv = Invoke-SmartNative -Context $Context -Operation eventPatchBuild -Payload @{ templateBlob = $eventTpl.ByteBlob; eventName = $eventName }
        if (-not $builtEv.semanticRoundtripEqual) { throw 'Native EventScript build failed for navButton' }
        $ep = New-SmartInteractiveRecordParameters $eventTpl $dynamicId 'EventScript' $newControlId $itemTypeCode $device $screenId $screenType
        $ep.byteBlob = ConvertTo-SmartStaticBytes $builtEv.byteBlob
        $ep.scriptHmiObjectId = $listId; $ep.inputHmiObjectType = $null; $ep.inputHmiObjectId = $null; $ep.outputHmiObjectType = $null; $ep.outputHmiObjectId = $null
        $forwardRefs = New-SmartPackedReferences ([int]$eventTpl.ObjTypeCode) @($dynamicId)
        $calls.Add([pscustomobject]@{ Procedure = 'dbo.spInsertDynamic'; Parameters = $ep; Kind = 'nav_event'; Id = $dynamicId })

        $lp = New-SmartInteractiveRecordParameters $listTpl $listId 'HmiFunctionList' $dynamicId ([int]$eventTpl.ObjTypeCode) $device $screenId $screenType
        $lp.forwardRefs = New-SmartPackedReferences ([int]$entryTpl.ObjTypeCode) @($entryId, $blankId)
        $lp.hmiFunctionNumber = $null
        $calls.Add([pscustomobject]@{ Procedure = 'dbo.spInsertMetaForFunctionList'; Parameters = $lp; Kind = 'nav_function_list'; Id = $listId })

        $fp = New-SmartInteractiveRecordParameters $entryTpl $entryId 'HmiFunctionListEntry' $listId ([int]$listTpl.ObjTypeCode) $device $screenId $screenType
        $fp.position = 0
        $fp.forwardRefs = New-SmartPackedReferences ([int]$paramTplRows[0].ObjTypeCode) @($p0Id, $p1Id)
        $calls.Add([pscustomobject]@{ Procedure = 'dbo.spInsertFunctionListEntry'; Parameters = $fp; Kind = 'activate_screen_entry'; Id = $entryId })
        $backRefs.Add([pscustomobject]@{ BackRefId = [Guid]::NewGuid(); ObjSource = $activateScreenFuncId; ObjDest = $entryId; ObjDestTypeCode = [int]$entryTpl.ObjTypeCode; Deleted = $false })

        $bp = New-SmartInteractiveRecordParameters $blankTpl $blankId 'HmiFunctionListEntry' $listId ([int]$listTpl.ObjTypeCode) $device $screenId $screenType
        $bp.position = 1; $bp.functionId = $null; $bp.functionType = $null; $bp.forwardRefs = $null
        $calls.Add([pscustomobject]@{ Procedure = 'dbo.spInsertFunctionListEntry'; Parameters = $bp; Kind = 'empty_editor_slot'; Id = $blankId })

        $p0 = New-SmartInteractiveRecordParameters $paramTplRows[0] $p0Id 'HmiParameterInstance' $entryId ([int]$entryTpl.ObjTypeCode) $device $screenId $screenType
        $p0.hmiObjectValueType = [int]$targetScreenRow.ObjTypeCode
        $p0.hmiObjectValueId = $targetScreenId
        $p0.nativeValueByteBlob = $null; $p0.position = 0; $p0.isFromSelection = $false
        $calls.Add([pscustomobject]@{ Procedure = 'dbo.spInsertParameterInstance'; Parameters = $p0; Kind = 'activate_screen_target'; Id = $p0Id })
        $backRefs.Add([pscustomobject]@{ BackRefId = [Guid]::NewGuid(); ObjSource = $targetScreenId; ObjDest = $p0Id; ObjDestTypeCode = [int]$paramTplRows[0].ObjTypeCode; Deleted = $false })

        $p1 = New-SmartInteractiveRecordParameters $paramTplRows[1] $p1Id 'HmiParameterInstance' $entryId ([int]$entryTpl.ObjTypeCode) $device $screenId $screenType
        $p1.hmiObjectValueType = $null; $p1.hmiObjectValueId = $null
        $p1.nativeValueByteBlob = ConvertTo-SmartStaticBytes $paramTplRows[1].NativeValueByteBlob
        $p1.position = 1; $p1.isFromSelection = $false
        $calls.Add([pscustomobject]@{ Procedure = 'dbo.spInsertParameterInstance'; Parameters = $p1; Kind = 'activate_screen_objnum'; Id = $p1Id })

        $navChain = [pscustomobject]@{
            EventName = $eventName; DynamicId = $dynamicId; ListId = $listId; EntryId = $entryId; BlankId = $blankId
            TargetParamId = $p0Id; ObjNumParamId = $p1Id; TargetScreenId = $targetScreenId; FunctionId = $activateScreenFuncId
        }
    }
    else {
        # Static TextField (allows empty ForwardRefs OR exact [Font, Text] static ForwardRefs)
        $tplDyns = @(Invoke-SmartQuery $Context 'SELECT b.ObjId FROM dbo.HmiBasicTable b JOIN dbo.HmiDynamicTable d ON d.Id=b.ObjId AND d.FkColSessionId=b.SessionId WHERE b.ParentId=@owner AND b.SessionId=-1 AND b.Deleted=0;' @{ owner = [Guid]$tpl.ObjId })
        if ($tplDyns.Count -gt 0) { throw 'TextField template must not have owned dynamics' }
        $languageSlots = Get-SmartSingleLanguageSlots $Context
        $srcTxt = @(Invoke-SmartQuery $Context "SELECT b.*, t.* FROM dbo.HmiBasicTable b JOIN dbo.HmiTextTable t ON t.Id=b.ObjId AND t.FkColSessionId=b.SessionId WHERE b.ParentId=@owner AND b.SessionId=-1 AND b.Deleted=0 AND t.TextType='Screens' AND t.IsFormattedText=1 AND t.IsSystemMessageText=0;" @{ owner = [Guid]$tpl.ObjId })
        if ($srcTxt.Count -ne 1) { throw 'TextField template must own one formatted Screens HmiText' }
        $textTypeCode = $types['Siemens.Simatic.Hmi.Utah.Text.HmiText']
        $fontTypeCode = $types['Siemens.Simatic.Hmi.Utah.Text.HmiFontList']
        $tplFwd = @(ConvertFrom-SmartTypedReferences $tpl.ForwardRefs)
        if ($tplFwd.Count -gt 0) {
            $nonStatic = @($tplFwd | Where-Object { $_.typeCode -notin @($textTypeCode, $fontTypeCode) })
            if ($nonStatic.Count -gt 0 -or $tplFwd.Count -ne 2) { throw 'TextField template has non-static ForwardRefs' }
        }

        $tid = [Guid]::NewGuid()
        $plainMap = @{}; $plainMap[$languageSlots[0].name] = [string]$Spec.text
        $builtTxt = Invoke-SmartNative -Context $Context -Operation textBuild -Payload @{ languageSlots = @($languageSlots); texts = $plainMap }
        if (-not $builtTxt.NativeRoundtripEqual) { throw 'Native TextField text build failed' }
        $tp = New-SmartInteractiveRecordParameters $srcTxt[0] $tid $null $newControlId $itemTypeCode $device $screenId $screenType
        $tp.objName = $null
        foreach ($n in 0..3) { $tp["hashcode$n"] = [int]$builtTxt.Hashcodes[$n] }
        foreach ($n in 0..31) { $tp["language$n"] = $builtTxt.LanguageColumns.("Language$n") }
        $tp.textHashtable = ConvertTo-SmartStaticBytes $builtTxt.TextHashtable
        $tp.miscellaneousHashtable = ConvertTo-SmartStaticBytes $builtTxt.MiscellaneousHashtable
        $calls.Add([pscustomobject]@{ Procedure = 'dbo.spInsertText'; Parameters = $tp; Kind = 'static_text'; Id = $tid })
        $textPlans.Add([pscustomobject]@{ Id = $tid; Role = 'Text'; PlainText = [string]$Spec.text })

        $builtCtrl = Invoke-SmartNative -Context $Context -Operation controlBuild -Payload @{ templateBlob = $tpl.ByteBlob; textId = $tid }
        if (-not $builtCtrl.semanticRoundtripEqual) { throw 'Native TextField clone roundtrip failed' }
        $builtBlob = ConvertTo-SmartStaticBytes $builtCtrl.byteBlob
        $fontId = [Guid]$builtCtrl.fontId
        if ($fontId -eq [Guid]::Empty) { throw 'TextField template missing Font handle' }
        if ($tplFwd.Count -eq 2) {
            $forwardRefs = New-SmartMixedPackedReferences @(
                @{ TypeCode = $fontTypeCode; Id = $fontId },
                @{ TypeCode = $textTypeCode; Id = $tid }
            )
        }
        $backRefs.Add([pscustomobject]@{ BackRefId = [Guid]::NewGuid(); ObjSource = $fontId; ObjDest = $newControlId; ObjDestTypeCode = $itemTypeCode; Deleted = $false })
    }

    $itemParams = New-SmartStaticBasicParameters $tpl $newControlId $controlName $screenId $screenType $device $screenId $screenType
    $itemParams.hmiSubType = $tpl.HmiSubType
    $itemParams.layer = $layer
    $itemParams.locationX = $x; $itemParams.locationY = $y; $itemParams.sizeX = $w; $itemParams.sizeY = $h
    $itemParams.byteBlob = $builtBlob
    $itemParams.forwardRefs = $forwardRefs
    $calls.Insert(0, [pscustomobject]@{ Procedure = 'dbo.spInsertScreenItem'; Parameters = $itemParams; Kind = 'screen_control'; Id = $newControlId })

    Assert-SmartProcedurePlans -Context $Context -Calls @($calls) | Out-Null

    $layerState = Get-SmartScreenLayerState $Context $screen $BatchState
    $replacedInfo = $null
    if ($Spec.replacePlaceholderId) {
        if ($isNewScreen) { throw 'Cannot replacePlaceholderId on a newly created screen' }
        $phId = [Guid]$Spec.replacePlaceholderId
        $phRows = @(Invoke-SmartQuery $Context 'SELECT b.*, i.* FROM dbo.HmiBasicTable b JOIN dbo.HmiScreenItemTable i ON i.Id=b.ObjId AND i.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0;' @{ id = $phId })
        if ($phRows.Count -ne 1 -or $phRows[0].HmiSubType -cne 'TextField') { throw "replacePlaceholderId $phId must be a live static TextField" }
        $ph = $phRows[0]
        if ($ph.ParentId -ne $screenId -or $ph.ContainerId -ne $screenId -or $ph.DeviceNumber -ne $device) {
            throw "Placeholder $phId does not belong to screen $screenId"
        }
        $phDyns = @(Invoke-SmartQuery $Context 'SELECT b.ObjId FROM dbo.HmiBasicTable b JOIN dbo.HmiDynamicTable d ON d.Id=b.ObjId AND d.FkColSessionId=b.SessionId WHERE b.ParentId=@id AND b.SessionId=-1 AND b.Deleted=0;' @{ id = $phId })
        if ($phDyns.Count -gt 0) { throw "Placeholder $phId has dynamics and cannot be auto-replaced" }
        $phIncoming = @(Invoke-SmartQuery $Context 'SELECT BackRefId FROM dbo.HmiBackReferenceTable WHERE ObjSource=@id AND Deleted=0;' @{ id = $phId })
        if ($phIncoming.Count -gt 0) { throw "Placeholder $phId is referenced by other objects and cannot be replaced" }
        $phChildren = @(Invoke-SmartQuery $Context 'SELECT b.ObjId, b.ObjTypeCode FROM dbo.HmiBasicTable b WHERE b.ParentId=@id AND b.SessionId=-1 AND b.Deleted=0 AND b.Destroyed=0;' @{ id = $phId })
        if ($phChildren.Count -ne 1 -or $phChildren[0].ObjTypeCode -ne $types['Siemens.Simatic.Hmi.Utah.Text.HmiText']) {
            throw "Placeholder $phId must own exactly one live HmiText child"
        }
        $phTextId = [Guid]$phChildren[0].ObjId
        $phSlot = [int]$ph.Layer + 1
        if (-not $layerState.LayerLists[$phSlot].Remove($phId)) {
            throw "Placeholder $phId was absent from screen $screenId layer slot $phSlot"
        }
        $extraChanges.Add([pscustomobject]@{ Table = 'dbo.HmiBasicTable'; Key = [ordered]@{ ObjId = $phId; SessionId = [int16]-1 }; Before = [ordered]@{ Deleted = $false }; After = [ordered]@{ Deleted = $true }; Kind = 'Update' })
        $extraChanges.Add([pscustomobject]@{ Table = 'dbo.HmiBasicTable'; Key = [ordered]@{ ObjId = $phTextId; SessionId = [int16]-1 }; Before = [ordered]@{ Deleted = $false }; After = [ordered]@{ Deleted = $true }; Kind = 'Update' })
        $phBrs = @(Invoke-SmartQuery $Context 'SELECT BackRefId FROM dbo.HmiBackReferenceTable WHERE (ObjDest=@ph OR ObjDest=@txt OR ObjSource=@txt) AND Deleted=0 ORDER BY BackRefId;' @{ ph = $phId; txt = $phTextId })
        foreach ($br in $phBrs) {
            $extraChanges.Add([pscustomobject]@{ Table = 'dbo.HmiBackReferenceTable'; Key = [ordered]@{ BackRefId = [Guid]$br.BackRefId }; Before = [ordered]@{ Deleted = $false }; After = [ordered]@{ Deleted = $true }; Kind = 'Update' })
        }
        $replacedInfo = [pscustomobject]@{ PlaceholderId = $phId; TextId = $phTextId; BackRefIds = @($phBrs | ForEach-Object { [Guid]$_.BackRefId }); Layer = [int]$ph.Layer }
    }

    $layerState.LayerLists[$layer + 1].Add($newControlId)
    $layerState.Dirty = $true

    $changes = [Collections.Generic.List[object]]::new()
    foreach ($c in @(Get-SmartProcedureRowChanges @($calls) @($backRefs) $null ([Guid]::Empty))) { $changes.Add($c) }
    foreach ($ec in $extraChanges) { $changes.Add($ec) }

    $finalLayerBlob = $null
    if (-not $BatchState) {
        $finalLayers = @($layerState.LayerLists | ForEach-Object { ,@($_.ToArray()) })
        $builtLayer = Invoke-SmartNative -Context $Context -Operation layerBuild -Payload @{ layers = $finalLayers }
        if (-not $builtLayer.semanticRoundtripEqual) { throw 'Native screen LayerBlob update roundtrip failed' }
        $finalLayerBlob = [string]$builtLayer.layerBlob
        $changes.Add([pscustomobject]@{
            Table = 'dbo.HmiScreenTable'
            Key = [ordered]@{ Id = $screenId; FkColSessionId = [int16]-1 }
            Before = [ordered]@{ LayerBlob = $layerState.OriginalLayerBlob }
            After = [ordered]@{ LayerBlob = $finalLayerBlob }
            Kind = 'Update'
        })
    }

    return [pscustomobject]@{
        Spec = $Spec
        Target = [pscustomobject]@{
            scope = "new screen control ($($Spec.kind)) on ordinary screen"
            screenId = $screenId; controlId = $newControlId; name = $controlName; kind = [string]$Spec.kind; subtype = $expectedSubType
            layer = $layer; x = $x; y = $y; width = $w; height = $h; fontId = $fontId
            dynamicId = $dynamicId; tagId = $(if ($targetTag) { [Guid]$targetTag.Id } else { $null })
            navChain = $navChain
            textPlans = $textPlans.ToArray(); languageSlots = $languageSlots; replacedPlaceholder = $replacedInfo
            finalLayerBlob = $finalLayerBlob; originalLayerBlob = $layerState.OriginalLayerBlob
        }
        Calls = $calls.ToArray()
        BackReferences = $backRefs.ToArray()
        ExtraChanges = $extraChanges.ToArray()
        Changes = $changes.ToArray()
    }
}

function Invoke-SmartScreenLayerBlobUpdate {
    param($Context, [Guid]$ScreenId, [string]$BeforeBlobBase64, [string]$AfterBlobBase64)
    $oldBytes = [Convert]::FromBase64String($BeforeBlobBase64)
    $newBytes = [Convert]::FromBase64String($AfterBlobBase64)
    $sql = 'UPDATE dbo.HmiScreenTable SET LayerBlob=@newBlob WHERE Id=@id AND FkColSessionId=-1 AND DATALENGTH(LayerBlob)=@oldLen AND CONVERT(varbinary(max),LayerBlob)=@oldBlob;'
    $rows = Invoke-SmartNonQuery $Context $sql @{ id = $ScreenId; oldLen = $oldBytes.Length; oldBlob = $oldBytes; newBlob = $newBytes }
    if ($rows -ne 1) { throw "Screen $ScreenId LayerBlob preimage check failed" }
}

function Invoke-SmartControlBindingPatchPlan {
    param($Context, $Plan, [switch]$SkipLayerUpdate)
    if (-not $Context.Transaction) { throw 'Control binding patch requires the runner-owned transaction' }

    if ($Plan.Spec.operation -ceq 'rebindPropertyTag') {
        foreach ($change in $Plan.Changes) {
            if ($change.Table -ceq 'dbo.HmiDynamicTable') {
                $oldBytes = [Convert]::FromBase64String([string]$change.Before.ByteBlob)
                $newBytes = [Convert]::FromBase64String([string]$change.After.ByteBlob)
                $sql = 'UPDATE dbo.HmiDynamicTable SET ByteBlob=@newBlob WHERE Id=@id AND FkColSessionId=-1 AND DATALENGTH(ByteBlob)=@oldLen AND CONVERT(varbinary(max),ByteBlob)=@oldBlob;'
                if ((Invoke-SmartNonQuery $Context $sql @{ id = [Guid]$change.Key.Id; oldLen = $oldBytes.Length; oldBlob = $oldBytes; newBlob = $newBytes }) -ne 1) {
                    throw 'HmiDynamicTable preimage check failed during rebindPropertyTag'
                }
            }
            elseif ($change.Table -ceq 'dbo.HmiBackReferenceTable') {
                $sql = 'UPDATE dbo.HmiBackReferenceTable SET ObjSource=@newSrc WHERE BackRefId=@id AND ObjSource=@oldSrc AND Deleted=0;'
                if ((Invoke-SmartNonQuery $Context $sql @{ id = [Guid]$change.Key.BackRefId; oldSrc = [Guid]$change.Before.ObjSource; newSrc = [Guid]$change.After.ObjSource }) -ne 1) {
                    throw 'HmiBackReferenceTable preimage check failed during rebindPropertyTag'
                }
            }
            elseif ($change.Table -ceq 'dbo.HmiScreenItemTable') {
                $oldBytes = [Convert]::FromBase64String([string]$change.Before.ByteBlob)
                $newBytes = [Convert]::FromBase64String([string]$change.After.ByteBlob)
                $sql = 'UPDATE dbo.HmiScreenItemTable SET ByteBlob=@newBlob WHERE Id=@id AND FkColSessionId=-1 AND DATALENGTH(ByteBlob)=@oldLen AND CONVERT(varbinary(max),ByteBlob)=@oldBlob;'
                if ((Invoke-SmartNonQuery $Context $sql @{ id = [Guid]$change.Key.Id; oldLen = $oldBytes.Length; oldBlob = $oldBytes; newBlob = $newBytes }) -ne 1) {
                    throw 'HmiScreenItemTable preimage check failed during rebindPropertyTag'
                }
            }
            else { throw "Unexpected table in rebindPropertyTag: $($change.Table)" }
        }
        return
    }

    # insertScreenControl (strict parent-before-child procedure order)
    Assert-SmartProcedurePlans -Context $Context -Calls @($Plan.Calls) | Out-Null
    $order = @{
        'dbo.spInsertScreenItem' = 0
        'dbo.spInsertDynamic' = 1
        'dbo.spInsertText' = 2
        'dbo.spInsertMetaForFunctionList' = 2
        'dbo.spInsertFunctionListEntry' = 3
        'dbo.spInsertParameterInstance' = 4
    }
    foreach ($call in @($Plan.Calls | Sort-Object { $order[$_.Procedure] })) {
        Invoke-SmartProcedure -Context $Context -Name $call.Procedure -Parameters $call.Parameters
    }
    foreach ($ref in $Plan.BackReferences) {
        Invoke-SmartNonQuery -Context $Context -Sql 'INSERT INTO dbo.HmiBackReferenceTable(BackRefId,ObjSource,ObjDest,ObjDestTypeCode,Deleted) VALUES(@id,@src,@dest,@tc,@del);' -Parameters @{
            id = $ref.BackRefId; src = $ref.ObjSource; dest = $ref.ObjDest; tc = $ref.ObjDestTypeCode; del = $false
        } | Out-Null
    }
    foreach ($ec in @($Plan.ExtraChanges)) {
        if ($ec.Table -ceq 'dbo.HmiBasicTable') {
            $sql = 'UPDATE dbo.HmiBasicTable SET Deleted=1 WHERE ObjId=@id AND SessionId=-1 AND Deleted=0;'
            if ((Invoke-SmartNonQuery $Context $sql @{ id = [Guid]$ec.Key.ObjId }) -ne 1) {
                throw "Soft-delete preimage check failed on HmiBasicTable.$($ec.Key.ObjId)"
            }
        }
        elseif ($ec.Table -ceq 'dbo.HmiBackReferenceTable') {
            $sql = 'UPDATE dbo.HmiBackReferenceTable SET Deleted=1 WHERE BackRefId=@id AND Deleted=0;'
            if ((Invoke-SmartNonQuery $Context $sql @{ id = [Guid]$ec.Key.BackRefId }) -ne 1) {
                throw "Soft-delete preimage check failed on HmiBackReferenceTable.$($ec.Key.BackRefId)"
            }
        }
        else { throw "Unexpected extra change table in insertScreenControl: $($ec.Table)" }
    }
    if (-not $SkipLayerUpdate -and $Plan.Target.finalLayerBlob) {
        Invoke-SmartScreenLayerBlobUpdate $Context ([Guid]$Plan.Target.screenId) ([string]$Plan.Target.originalLayerBlob) ([string]$Plan.Target.finalLayerBlob)
    }
}

function Test-SmartControlBindingPatchReadback {
    param($Context, $Plan)
    if ($Plan.Spec.operation -ceq 'rebindPropertyTag') {
        $t = $Plan.Target
        $dynRows = @(Invoke-SmartQuery $Context 'SELECT b.*, d.* FROM dbo.HmiBasicTable b JOIN dbo.HmiDynamicTable d ON d.Id=b.ObjId AND d.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND b.Deleted=0;' @{ id = [Guid]$t.dynamicId })
        if ($dynRows.Count -ne 1) { throw "Rebound dynamic $($t.dynamicId) did not reload" }
        $dynRead = Invoke-SmartNative -Context $Context -Operation propertyTagRead -Payload @{ byteBlob = $dynRows[0].ByteBlob }
        if (-not $dynRead.decoded -or [Guid]$dynRead.tagId -ne [Guid]$t.afterTagId -or $dynRead.parentProperties[0] -cne 'ProcessValue') {
            throw "Reloaded PropertyTag $($t.dynamicId) does not bind to $($t.afterTagId)"
        }
        $brs = @(Invoke-SmartQuery $Context 'SELECT * FROM dbo.HmiBackReferenceTable WHERE BackRefId=@id AND Deleted=0;' @{ id = [Guid]$t.backRefId })
        if ($brs.Count -ne 1 -or [Guid]$brs[0].ObjSource -ne [Guid]$t.afterTagId) {
            throw "Reloaded BackReference $($t.backRefId) does not point to $($t.afterTagId)"
        }
        if ($null -ne $t.formatPattern -or $null -ne $t.fieldLength -or $null -ne $t.mode) {
            $itemRows = @(Invoke-SmartQuery $Context 'SELECT ByteBlob FROM dbo.HmiScreenItemTable WHERE Id=@id AND FkColSessionId=-1;' @{ id = [Guid]$t.controlId })
            $itemRead = Invoke-SmartNative -Context $Context -Operation ioRead -Payload @{ byteBlob = $itemRows[0].ByteBlob }
            if (-not $itemRead.decoded) { throw "Reloaded IOField $($t.controlId) native decode failed" }
            if ($null -ne $t.formatPattern -and $itemRead.formatPattern -cne $t.formatPattern) { throw 'Reloaded IOField formatPattern mismatch' }
            if ($null -ne $t.fieldLength -and [int]$itemRead.fieldLength -ne [int]$t.fieldLength) { throw 'Reloaded IOField fieldLength mismatch' }
        }
        return [pscustomobject]@{
            all_passed = $true; operation = 'rebindPropertyTag'; screen_id = $t.screenId; control_id = $t.controlId
            dynamic_id = $t.dynamicId; after_tag_id = $t.afterTagId; format_pattern = $t.formatPattern
            engineering_host_loaded = $false; compiled = $false
        }
    }

    # insertScreenControl readback
    $t = $Plan.Target
    $cid = [Guid]$t.controlId; $sid = [Guid]$t.screenId
    $rows = @(Invoke-SmartQuery $Context 'SELECT b.*, i.* FROM dbo.HmiBasicTable b JOIN dbo.HmiScreenItemTable i ON i.Id=b.ObjId AND i.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND b.Deleted=0;' @{ id = $cid })
    if ($rows.Count -ne 1) { throw "Inserted control $cid did not reload" }
    $row = $rows[0]
    if ([Guid]$row.ParentId -ne $sid -or [Guid]$row.ContainerId -ne $sid -or $row.ObjName -cne $t.name -or
        $row.Layer -ne $t.layer -or $row.LocationX -ne $t.x -or $row.LocationY -ne $t.y -or $row.SizeX -ne $t.width -or $row.SizeY -ne $t.height) {
        throw "Reloaded control $cid metadata/layout differs"
    }
    $readOp = switch -Exact ($t.kind) {
        'io' { 'ioRead' }
        'switch' { 'switchRead' }
        'navButton' { 'buttonRead' }
        default { 'controlRead' }
    }
    $ctrlRead = Invoke-SmartNative -Context $Context -Operation $readOp -Payload @{ byteBlob = $row.ByteBlob }
    if (-not $ctrlRead.decoded -or @($ctrlRead.propertyKeys | Where-Object { $_ -in @('Location','Size') }).Count) {
        throw "Reloaded control $cid native read failed or contains forbidden geometry"
    }
    if ($t.kind -in @('io','switch')) {
        $dynRows = @(Invoke-SmartQuery $Context 'SELECT b.*, d.* FROM dbo.HmiBasicTable b JOIN dbo.HmiDynamicTable d ON d.Id=b.ObjId AND d.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND b.Deleted=0;' @{ id = [Guid]$t.dynamicId })
        if ($dynRows.Count -ne 1 -or [Guid]$dynRows[0].ParentId -ne $cid) { throw "Inserted dynamic $($t.dynamicId) did not reload" }
        $dynRead = Invoke-SmartNative -Context $Context -Operation propertyTagRead -Payload @{ byteBlob = $dynRows[0].ByteBlob }
        if (-not $dynRead.decoded -or [Guid]$dynRead.tagId -ne [Guid]$t.tagId -or $dynRead.parentProperties[0] -cne 'ProcessValue') {
            throw "Reloaded control $cid PropertyTag binding differs"
        }
    }
    elseif ($t.kind -ceq 'navButton') {
        $nc = $t.navChain
        $dynRows = @(Invoke-SmartQuery $Context 'SELECT b.*, d.* FROM dbo.HmiBasicTable b JOIN dbo.HmiDynamicTable d ON d.Id=b.ObjId AND d.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND b.Deleted=0;' @{ id = [Guid]$nc.DynamicId })
        if ($dynRows.Count -ne 1 -or [Guid]$dynRows[0].ParentId -ne $cid -or [Guid]$dynRows[0].ScriptHmiObjectId -ne [Guid]$nc.ListId) {
            throw "Inserted navButton EventScript $($nc.DynamicId) did not reload"
        }
        $evRead = Invoke-SmartNative -Context $Context -Operation eventRead -Payload @{ byteBlob = $dynRows[0].ByteBlob }
        if (-not $evRead.decoded -or $evRead.parentProperties[0] -cne $nc.EventName) {
            throw "Reloaded navButton EventScript parentProperties mismatch"
        }
        $entries = @(Invoke-SmartQuery $Context 'SELECT b.*, e.* FROM dbo.HmiBasicTable b JOIN dbo.HmiFunctionListEntryTable e ON e.Id=b.ObjId AND e.FkColSessionId=b.SessionId WHERE b.ParentId=@list AND b.SessionId=-1 AND b.Deleted=0 ORDER BY e.Position;' @{ list = [Guid]$nc.ListId })
        if ($entries.Count -ne 2 -or [Guid]$entries[0].FunctionId -ne [Guid]$nc.FunctionId -or $entries[1].FunctionId) {
            throw "Reloaded navButton FunctionList entries mismatch"
        }
        $params = @(Invoke-SmartQuery $Context 'SELECT b.*, p.* FROM dbo.HmiBasicTable b JOIN dbo.HmiParameterInstanceTable p ON p.Id=b.ObjId AND p.FkColSessionId=b.SessionId WHERE b.ParentId=@entry AND b.SessionId=-1 AND b.Deleted=0 ORDER BY p.Position;' @{ entry = [Guid]$nc.EntryId })
        if ($params.Count -ne 2 -or [Guid]$params[0].HmiObjectValueId -ne [Guid]$nc.TargetScreenId) {
            throw "Reloaded navButton ActivateScreen target parameter mismatch"
        }
        $p1Read = Invoke-SmartNative -Context $Context -Operation parameterRead -Payload @{ byteBlob = $params[1].NativeValueByteBlob }
        if (-not $p1Read.decoded -or [int]$p1Read.nativeValue -ne 0) {
            throw "Reloaded navButton ActivateScreen param[1] mismatch"
        }
    }
    foreach ($tp in @($t.textPlans)) {
        $tRows = @(Invoke-SmartQuery $Context 'SELECT b.*, t.* FROM dbo.HmiBasicTable b JOIN dbo.HmiTextTable t ON t.Id=b.ObjId AND t.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND b.Deleted=0;' @{ id = [Guid]$tp.Id })
        if ($tRows.Count -ne 1 -or [Guid]$tRows[0].ParentId -ne $cid) { throw "Inserted child HmiText $($tp.Id) did not reload" }
        if ($null -ne $tp.PlainText) {
            $txRead = Invoke-SmartNative -Context $Context -Operation textRead -Payload @{ textHashtable = $tRows[0].TextHashtable; languageSlots = @($t.languageSlots) }
            if (-not $txRead.decoded -or $txRead.plainTexts.($t.languageSlots[0].name) -cne $tp.PlainText) {
                throw "Reloaded child HmiText $($tp.Id) content differs"
            }
        }
    }
    $scrRows = @(Invoke-SmartQuery $Context 'SELECT LayerBlob FROM dbo.HmiScreenTable WHERE Id=@id AND FkColSessionId=-1;' @{ id = $sid })
    $layers = Invoke-SmartNative -Context $Context -Operation layerRead -Payload @{ layerBlob = $scrRows[0].LayerBlob }
    $slotIds = @($layers.layers[$t.layer + 1] | ForEach-Object { [Guid]$_ })
    if ($cid -notin $slotIds) { throw "Reloaded screen $sid LayerBlob is missing control $cid in slot $($t.layer + 1)" }
    if ($t.replacedPlaceholder) {
        $phId = [Guid]$t.replacedPlaceholder.PlaceholderId
        $allLayerIds = @($layers.layers | ForEach-Object { $_ } | ForEach-Object { [Guid]$_ })
        if ($phId -in $allLayerIds) { throw "Replaced placeholder $phId still present in LayerBlob" }
        $phChk = @(Invoke-SmartQuery $Context 'SELECT Deleted FROM dbo.HmiBasicTable WHERE ObjId=@id AND SessionId=-1;' @{ id = $phId })
        if ($phChk.Count -ne 1 -or -not $phChk[0].Deleted) { throw "Replaced placeholder $phId is not marked Deleted=1" }
    }
    return [pscustomobject]@{
        all_passed = $true; operation = 'insertScreenControl'; kind = $t.kind; screen_id = $sid; control_id = $cid
        name = $t.name; tag_id = $t.tagId; target_screen_id = $(if ($t.navChain) { $t.navChain.TargetScreenId } else { $null })
        replaced_placeholder_id = $(if ($t.replacedPlaceholder) { $t.replacedPlaceholder.PlaceholderId } else { $null })
        engineering_host_loaded = $false; compiled = $false
    }
}
