# SPDX-License-Identifier: MIT
$ErrorActionPreference = 'Stop'
$generator = Join-Path (Split-Path $PSScriptRoot -Parent) 'skills/wincc-smart-offline-engineering/assets/toolkit/source/offline-generator'
. (Join-Path $generator 'Database.ps1')
. (Join-Path $generator 'Install.ps1')
. (Join-Path $generator 'modules/Inventory.ps1')
. (Join-Path $generator 'modules/ExactPatch.ps1')

$script:checks = 0
function Assert-Result([bool]$Condition, [string]$Reason) {
    if (-not $Condition) { throw $Reason }
    $script:checks++
}
function Assert-Rejected([scriptblock]$Operation, [string]$Message) {
    $errorRecord = $null
    try { & $Operation | Out-Null } catch { $errorRecord = $_ }
    Assert-Result ($errorRecord.Exception.Message -like "*$Message*") "Expected rejection '$Message', actual '$errorRecord'"
}
function New-Basic($id, $name, $code, $owner, $container, $forward) {
    [pscustomobject]@{
        ObjId = $id; ObjName = $name; ObjTypeCode = $code; ParentId = $owner; ObjParentTypeCode = 1
        ContainerId = $container; ContainerType = 1; DeviceNumber = 1; Prototype = $false; ForwardRefs = $forward
    }
}
function New-PackedRef([int]$Code, [Guid]$Id) {
    [Convert]::ToBase64String([BitConverter]::GetBytes($Code) + $Id.ToByteArray())
}
function New-Layers {
    $result = [Collections.Generic.List[object]]::new()
    foreach ($slot in 0..32) { $result.Add([string[]]@()) }
    return ,$result
}

$screenId = [Guid]::NewGuid()
$templateId = [Guid]::NewGuid()
$itemId = [Guid]::NewGuid()
$groupId = [Guid]::NewGuid()
$groupChildId = [Guid]::NewGuid()
$dynamicId = [Guid]::NewGuid()
$tagId = [Guid]::NewGuid()
$fontId = [Guid]::NewGuid()
$deviceType = 'Siemens.Simatic.Hmi.Utah.Device.DeviceProxy_SLPV1ColorI06_V5021'
$tagType = 'Siemens.Simatic.Hmi.Utah.Tag.HmiTag'
$dynamicType = 'Siemens.Simatic.Hmi.Utah.Dynamics.PropertyTag'
$basic = @(
    New-Basic $screenId 'Example' 1 $null $null $null
    New-Basic $templateId 'Template' 1 $null $null $null
    New-Basic $itemId 'Shape' 2 $screenId $screenId $null
    New-Basic $groupId 'Group' 2 $templateId $templateId (New-PackedRef 3 $dynamicId)
    New-Basic $groupChildId 'GroupShape' 2 $groupId $templateId $null
    New-Basic $dynamicId 'Binding' 3 $groupId $templateId (New-PackedRef 4 $tagId)
    New-Basic $tagId 'Value' 4 $null $null $null
    New-Basic $fontId 'Caption' 5 $null $null $null
)
$basic[4].ObjParentTypeCode = 2
$basic[5].ObjParentTypeCode = 2
$blob = 'AQID'
$screenRows = @(
    [pscustomobject]@{ Id = $screenId; Number = 1; ScreenDeviceType = $deviceType; ByteBlob = $blob; LayerBlob = $blob }
    [pscustomobject]@{ Id = $templateId; Number = 0; ScreenDeviceType = $deviceType; ByteBlob = $blob; LayerBlob = $blob }
)
$staticItems = @(
    [pscustomobject]@{ Id = $itemId; HmiSubType = 'Rectangle'; Layer = 0; LocationX = 2; LocationY = 2; SizeX = 30; SizeY = 10; ByteBlob = $blob }
    [pscustomobject]@{ Id = $groupId; HmiSubType = 'Group'; Layer = 31; LocationX = 3; LocationY = 3; SizeX = 30; SizeY = 10; ByteBlob = $blob }
    [pscustomobject]@{ Id = $groupChildId; HmiSubType = 'Rectangle'; Layer = 31; LocationX = 4; LocationY = 4; SizeX = 10; SizeY = 5; ByteBlob = $blob }
)
$projectLayers = New-Layers
$projectLayers[1] = [string[]]@($itemId)
$templateLayers = New-Layers
$templateLayers[32] = [string[]]@($groupId)
$tagBackRef = [pscustomobject]@{ BackRefId = [Guid]::NewGuid(); ObjSource = $tagId; ObjDest = $dynamicId; ObjDestTypeCode = 3 }
$fontDescription = 'Arial:9:0:3:1:0'
$fontRow = [pscustomobject]@{ Id = $fontId; Language0 = $fontDescription }
$script:updates = 0
$script:failTemplateLayer = $false
$script:addBlobGeometry = $false
$script:staleAtUpdate = $false
$script:requireDeviceMismatch = $false

function Invoke-SmartQuery($Context, [string]$Sql, $Parameters) {
    if ($Sql -match 'b\.\*,s\.\*') {
        $type = if ($script:requireDeviceMismatch) { 'unverified-device' } else { $deviceType }
        return [pscustomobject]@{ ObjName = 'Example'; ObjTypeCode = 1; Id = $screenId; Number = 1; DeviceNumber = 1; ScreenDeviceType = $type; ByteBlob = $blob; LayerBlob = $blob }
    }
    if ($Sql -match 'b\.\*,i\.\*') {
        if ($Parameters.id -eq $itemId) {
            $row = $staticItems[0]
            return [pscustomobject]@{ ParentId = $screenId; ContainerId = $screenId; ObjParentTypeCode = 1; ContainerType = 1; DeviceNumber = 1
                Id = $itemId; ObjTypeCode = 2; HmiSubType = $row.HmiSubType; Layer = 0; LocationX = $row.LocationX; LocationY = $row.LocationY
                SizeX = $row.SizeX; SizeY = $row.SizeY; ForwardRefs = $null; ByteBlob = $blob }
        }
        return
    }
    if ($Sql -match 'WHERE b\.ParentId=@id') { return }
    if ($Sql -match 'WHERE \(ObjSource=@id') { return }
    if ($Sql -match 'FROM dbo\.HmiTypeTable') {
        if ($Parameters.name) { return [pscustomobject]@{ TypeCode = 1 } }
        [pscustomobject]@{ TypeCode = 3; TypeName = 'Siemens.Simatic.Hmi.Utah.Dynamics.HmiDynamic' }
        [pscustomobject]@{ TypeCode = 4; TypeName = $tagType }
        return
    }
    if ($Sql -match 'FROM dbo\.HmiBasicTable\s+WHERE') { return $basic }
    if ($Sql -match 'FROM dbo\.HmiScreenTable') { return $screenRows }
    if ($Sql -match 'FROM dbo\.HmiScreenItemTable') { return $staticItems }
    if ($Sql -match 'FROM dbo\.HmiDynamicTable') { return [pscustomobject]@{ Id = $dynamicId; HmiSubType = $dynamicType; DynamicType = 4; ByteBlob = $blob } }
    if ($Sql -match 'FROM dbo\.HmiTagTable') { return [pscustomobject]@{ TagId = $tagId; AsId = 'Internal'; AsTypeId = 'Long' } }
    if ($Sql -match 'FROM dbo\.HmiFontListTable') { return $fontRow }
    if ($Sql -match 'FROM dbo\.HmiBackReferenceTable') { return $tagBackRef }
    if ($Sql -match 'HmiTextTable|HmiProjectLanguageTable|HmiFunctionListEntryTable|HmiFunctionListTable|HmiParameterInstanceTable') { return }
    throw "Unexpected fixture query: $Sql"
}
function Invoke-SmartNative($Context, [string]$Operation, $Payload) {
    $nativeScreen = [pscustomobject]@{ decoded = $true; screenWidth = 800; screenHeight = 480; number = 1; usingTemplate = $null; objectReferences = @() }
    if ($Operation -eq 'screenRead') { return $nativeScreen }
    if ($Operation -eq 'layerRead') { return [pscustomobject]@{ decoded = $true; layers = $projectLayers.ToArray() } }
    $keys = @(if ($script:addBlobGeometry) { 'Location' })
    if ($Operation -eq 'controlRead') { return [pscustomobject]@{ decoded = $true; propertyKeys = $keys; objectReferences = @() } }
    if ($Operation -ne 'inventoryBatchRead') { throw "Unexpected fixture native operation: $Operation" }
    $results = @(foreach ($job in $Payload.items) {
        if ($job.kind -eq 'layerRead' -and $job.key.EndsWith([string]$templateId) -and $script:failTemplateLayer) {
            [pscustomobject]@{ key = $job.key; error = 'injected template decode error' }
            continue
        }
        $decoded = switch ($job.kind) {
            'screenRead' { $nativeScreen }
            'layerRead' {
                $layers = $projectLayers
                if ($job.key.EndsWith([string]$templateId)) { $layers = $templateLayers }
                [pscustomobject]@{ decoded = $true; layers = $layers.ToArray() }
            }
            'controlRead' { [pscustomobject]@{ decoded = $true; propertyKeys = $keys; objectReferences = @() } }
            'groupRead' { [pscustomobject]@{ decoded = $true; members = @([string]$groupChildId) } }
            'dynamicInventoryRead' {
                [pscustomobject]@{ decoded = $true; hmiSubType = $dynamicType; parentProperties = @('ProcessValue'); dynamicState = 'Enabled'
                    triggers = @([pscustomobject]@{ tag = [pscustomobject]@{ id = $tagId; type = $tagType }; cycle = $null }) }
            }
            'fontRead' { [pscustomobject]@{ decoded = $true; unit = 'Point'; description = $job.fontDescription } }
            default { throw "Unexpected fixture inventory kind: $($job.kind)" }
        }
        [pscustomobject]@{ key = $job.key; decoded = $decoded }
    })
    return [pscustomobject]@{ results = $results }
}
function Invoke-SmartNonQuery($Context, [string]$Sql, $Parameters) {
    if ($Sql -notmatch '^UPDATE dbo\.HmiScreenItemTable SET LocationX=@after_x' -or
        $Sql -match 'SET [^\n]*LocationY=' -or $Sql -notmatch 'SizeX=@before_width AND SizeY=@before_height') {
        throw "Unexpected fixture mutation: $Sql"
    }
    if ($script:staleAtUpdate) { return 0 }
    if ($Parameters.before_x -ne $staticItems[0].LocationX) { return 0 }
    $staticItems[0].LocationX = $Parameters.after_x
    $script:updates++
    return 1
}

$context = [pscustomobject]@{ Transaction = $null }
$inventory = Get-SmartProjectInventory $context
$page = $inventory.screens | Where-Object id -eq $screenId
$template = $inventory.screens | Where-Object id -eq $templateId
Assert-Result ($inventory.projectWrites -eq $false -and $script:updates -eq 0) 'Inventory must not mutate rows'
Assert-Result ($page.membership.layerSlots.Count -eq 33 -and $page.membership.layerSlots[1].ids[0] -eq [string]$itemId) 'Native layer order or 33-slot count lost'
Assert-Result ($template.membership.layerSlots[32].ids[0] -eq [string]$groupId -and $template.membership.memberIds[1] -eq $groupChildId) 'Group expansion omitted final layer or child'
Assert-Result ($page.membershipAuditComplete -and $page.inheritedTemplateId -eq $templateId -and $groupChildId -in $page.inheritedMemberIds) 'V5021 template inheritance was not expanded'
Assert-Result ($inventory.bindings[0].issues.Count -eq 0 -and $inventory.bindings[0].ownerTypedReferences[0].id -eq $dynamicId) 'Typed dynamic/back-reference contract differs'
Assert-Result ($inventory.tags[0].asTypeId -eq 'Long' -and $inventory.fonts[0].languageFontIds[0].native.unit -eq 'Point') 'Tag data type or native font details missing'

# The serialized owner preimage must remain usable without reconstructing it
# from decoded references: SQL NULL, empty varbinary and one packed ref differ.
foreach ($shape in @(
    [pscustomobject]@{ Name = 'null'; Value = $null; RefCount = 0 }
    [pscustomobject]@{ Name = 'empty'; Value = ''; RefCount = 0 }
    [pscustomobject]@{ Name = 'nonempty'; Value = (New-PackedRef 3 $dynamicId); RefCount = 1 }
)) {
    $basic[2].ForwardRefs = $shape.Value
    $observed = @( (Get-SmartProjectInventory $context).controls | Where-Object id -eq $itemId )[0]
    $wire = ConvertFrom-Json (ConvertTo-Json -InputObject $observed -Depth 12)
    Assert-Result ('ownerForwardRefs' -in $wire.PSObject.Properties.Name -and
        ($null -eq $wire.ownerForwardRefs) -eq ($null -eq $shape.Value) -and
        $wire.ownerForwardRefs -ceq $shape.Value -and
        @($wire.typedForwardReferences).Count -eq $shape.RefCount) "Raw $($shape.Name) owner preimage or decoded references changed after JSON serialization"
}
$basic[2].ForwardRefs = $null

$script:failTemplateLayer = $true
$basic[3].ForwardRefs = New-PackedRef 4 $dynamicId
$inventory = Get-SmartProjectInventory $context
$page = $inventory.screens | Where-Object id -eq $screenId
Assert-Result (-not $page.membershipAuditComplete -and $inventory.nativeDecodeFailures.Count -eq 1) 'Unresolved inherited layer should remain incomplete'
Assert-Result ($inventory.typedReferenceIssues[0].reason -eq 'typed_forward_target_unresolved' -and
    'dynamic_owner_typed_forward_ref_missing_or_inexact' -in $inventory.bindings[0].issues.reason) 'Incorrect owner reference type was not reported'
Assert-Rejected { ConvertFrom-SmartTypedReferences 'AQID' } '20-byte'

$spec = [ordered]@{
    version = 1; operation = 'layout'; screenId = [string]$screenId; controlId = [string]$itemId
    before = [ordered]@{ x = 2; y = 2; width = 30; height = 10 }
    after = [ordered]@{ x = 8; y = 2; width = 30; height = 10 }
}
$plan = New-SmartExactPatchPlan $context $spec
Assert-Result ($script:updates -eq 0 -and $plan.Changes.Count -eq 1 -and $plan.Changes[0].Before.LocationX -eq 2 -and
    $plan.Changes[0].After.LocationX -eq 8 -and $plan.Changes[0].After.Count -eq 1) 'Layout plan is mutating or allows extra changed columns'
$projectLayers[1] = [string[]]@($itemId, $itemId)
Assert-Rejected { New-SmartExactPatchPlan $context $spec } 'exactly once'
$projectLayers[1] = [string[]]@($itemId)
$projectLayers[2] = [string[]]@($itemId)
Assert-Rejected { New-SmartExactPatchPlan $context $spec } 'exactly once'
$projectLayers[2] = [string[]]@()
Assert-Rejected { Invoke-SmartExactPatchPlan $context $plan } 'runner-owned transaction'
$context.Transaction = [object]::new()
$forged = New-SmartExactPatchPlan $context $spec
$forged.Changes[0].After.LocationX = 9
Assert-Rejected { Invoke-SmartExactPatchPlan $context $forged } 'differ from the current exact plan'
$script:staleAtUpdate = $true
Assert-Rejected { Invoke-SmartExactPatchPlan $context $plan } 'preimage changed'
$script:staleAtUpdate = $false
Invoke-SmartExactPatchPlan $context $plan
$readback = Test-SmartExactPatchReadback $context $plan
Assert-Result ($readback.all_passed -and $readback.observed.layout.x -eq 8 -and $script:updates -eq 1) 'Layout patch did not validate the exact destination geometry'
Assert-Rejected { Invoke-SmartExactPatchPlan $context $plan } 'expected x'
$next = ConvertFrom-Json -AsHashtable (ConvertTo-Json -InputObject $spec -Depth 5)
$next.before = $next.after
$next.after = [ordered]@{ x = 801; y = 2; width = 30; height = 10 }
Assert-Rejected { New-SmartExactPatchPlan $context $next } 'exceeds the native screen dimensions'
$next.after.x = 10
$script:addBlobGeometry = $true
Assert-Rejected { New-SmartExactPatchPlan $context $next } 'geometry stored only in SQL'
$script:addBlobGeometry = $false
$script:requireDeviceMismatch = $true
Assert-Rejected { New-SmartExactPatchPlan $context $next } 'Unsupported target device contract'
$script:requireDeviceMismatch = $false
$staticItems[0].HmiSubType = 'Button'
Assert-Rejected { New-SmartExactPatchPlan $context $next } 'Rectangle or TextField'
$next.after.x = '3'
Assert-Rejected { Assert-SmartPatchSpecification $next } 'must be an integer'
[pscustomobject]@{passed=$true;assertion_count=$script:checks;scope='Isolated inventory/layout synthetic database/native responses';sql_connected=$false;vendor_loaded=$false} | ConvertTo-Json -Depth 5
