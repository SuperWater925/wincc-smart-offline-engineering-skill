# SPDX-License-Identifier: MIT
. (Join-Path $PSScriptRoot 'AppearanceOwnerPatch.ps1')
. (Join-Path $PSScriptRoot 'PngResourcePatch.ps1')
. (Join-Path $PSScriptRoot 'OwnedTextPatch.ps1')
. (Join-Path $PSScriptRoot 'TextListPatch.ps1')
. (Join-Path $PSScriptRoot 'ExternalTagPatch.ps1')
. (Join-Path $PSScriptRoot 'ControlBindingPatch.ps1')
. (Join-Path $PSScriptRoot 'BatchPatch.ps1')

function Assert-SmartPatchKeys {
    param($Value, [string[]]$Names, [string]$Label)
    $keys = if ($Value -is [Collections.IDictionary]) { @($Value.Keys) }
        elseif ($Value -is [pscustomobject]) { @($Value.PSObject.Properties.Name) }
        else { throw "$Label must be an object" }
    if ($keys.Count -ne $Names.Count -or @($keys | Where-Object { $_ -cnotin $Names }).Count) {
        throw "$Label must contain exactly: $($Names -join ', ')"
    }
}

function Assert-SmartPatchSpecification {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$PatchSpec)

    $operations = @('layout', 'repairAppearanceOwnerRef', 'replaceGraphicPng', 'replaceOwnedText', 'replaceTextListEntry', 'createScreen', 'createExternalTag', 'updateExternalTag', 'rebindPropertyTag', 'insertScreenControl', 'batch')
    if (($PatchSpec.version -isnot [int] -and $PatchSpec.version -isnot [long]) -or
        $PatchSpec.version -ne 1 -or $PatchSpec.operation -isnot [string] -or $PatchSpec.operation -cnotin $operations) {
        throw 'Patch specification requires version 1 and a supported bounded operation'
    }
    if ($PatchSpec.operation -ceq 'replaceGraphicPng') { Assert-SmartPngPatchSpec $PatchSpec; return }
    if ($PatchSpec.operation -ceq 'replaceOwnedText') { Assert-SmartOwnedTextPatchSpec $PatchSpec; return }
    if ($PatchSpec.operation -ceq 'replaceTextListEntry') { Assert-SmartTextListPatchSpec $PatchSpec; return }
    if ($PatchSpec.operation -ceq 'createScreen') { Assert-SmartCreateScreenPatchSpec $PatchSpec; return }
    if ($PatchSpec.operation -in @('createExternalTag', 'updateExternalTag')) { Assert-SmartExternalTagPatchSpec $PatchSpec; return }
    if ($PatchSpec.operation -in @('rebindPropertyTag', 'insertScreenControl')) { Assert-SmartControlBindingPatchSpec $PatchSpec; return }
    if ($PatchSpec.operation -ceq 'batch') { Assert-SmartBatchPatchSpec $PatchSpec; return }
    $idFields = @('screenId', 'controlId')
    if ($PatchSpec.operation -ceq 'layout') {
        Assert-SmartPatchKeys $PatchSpec @('version', 'operation', 'screenId', 'controlId', 'before', 'after') 'Layout patch specification'
    } else {
        Assert-SmartPatchKeys $PatchSpec @('version', 'operation', 'screenId', 'controlId', 'dynamicId', 'beforeForwardRefs') 'Appearance owner repair specification'
        $idFields += 'dynamicId'
    }
    $ids = [Collections.Generic.HashSet[Guid]]::new()
    foreach ($field in $idFields) {
        $id = [Guid]::Empty
        $value = $PatchSpec.$field
        if (($value -isnot [string] -and $value -isnot [guid]) -or
            -not [Guid]::TryParseExact([string]$value, 'D', [ref]$id) -or $id -eq [Guid]::Empty) {
            throw "$field must be a nonempty hyphenated GUID"
        }
        if (-not $ids.Add($id)) { throw 'Patch object GUIDs must be distinct' }
    }
    if ($PatchSpec.operation -ceq 'repairAppearanceOwnerRef') {
        Assert-SmartAppearanceOwnerRefPreimage $PatchSpec.beforeForwardRefs
        return
    }
    $fields = @('x', 'y', 'width', 'height')
    foreach ($part in @('before', 'after')) {
        $box = $PatchSpec.$part
        Assert-SmartPatchKeys $box $fields $part
        foreach ($field in $fields) {
            $value = $box.$field
            $min = if ($field -in @('width', 'height')) { 1 } else { 0 }
            if (($value -isnot [int] -and $value -isnot [long]) -or $value -lt $min -or $value -gt [int]::MaxValue) {
                throw "$part.$field must be an integer between $min and $([int]::MaxValue)"
            }
        }
    }
    if (@($fields | Where-Object { $PatchSpec.before.$_ -ne $PatchSpec.after.$_ }).Count -eq 0) {
        throw 'Layout patch must change a coordinate or dimension'
    }
}

function Get-SmartPatchBlobDigest {
    param($Value)
    if ($null -eq $Value) { return $null }
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Convert]::FromBase64String($Value)))
}

function Get-SmartStaticLayoutTarget {
    param($Context, $PatchSpec, $ExpectedBox)

    $screenId = [Guid]$PatchSpec.screenId
    $controlId = [Guid]$PatchSpec.controlId
    $screens = @(Invoke-SmartQuery $Context 'SELECT b.*,s.* FROM dbo.HmiBasicTable b JOIN dbo.HmiScreenTable s ON s.Id=b.ObjId AND s.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0 AND s.Number>0;' @{ id = $screenId })
    if ($screens.Count -ne 1 -or $screens[0].ObjName -eq 'Template') { throw 'Expected one live ordinary numbered screen' }
    $screen = $screens[0]
    Assert-SmartOrdinaryScreenType $Context $screen.ObjTypeCode
    Assert-SmartAuditedDevice $screen.ScreenDeviceType
    $items = @(Invoke-SmartQuery $Context 'SELECT b.*,i.* FROM dbo.HmiBasicTable b JOIN dbo.HmiScreenItemTable i ON i.Id=b.ObjId AND i.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0;' @{ id = $controlId })
    if ($items.Count -ne 1 -or $items[0].HmiSubType -cnotin @('Rectangle', 'TextField')) {
        throw 'Layout patch requires one live Rectangle or TextField control'
    }
    $item = $items[0]
    if ($item.ParentId -ne $screenId -or $item.ContainerId -ne $screenId -or
        $item.ObjParentTypeCode -ne $screen.ObjTypeCode -or $item.ContainerType -ne $screen.ObjTypeCode -or
        $item.DeviceNumber -ne $screen.DeviceNumber -or $null -eq $item.Layer -or $item.Layer -lt 0 -or $item.Layer -gt 31) {
        throw 'Control must be a direct screen member with matching parent, container, device, and a regular layer'
    }
    $actualBox = [ordered]@{ x = $item.LocationX; y = $item.LocationY; width = $item.SizeX; height = $item.SizeY }
    foreach ($field in $actualBox.Keys) {
        if ($null -eq $actualBox[$field] -or $actualBox[$field] -ne $ExpectedBox.$field) {
            throw "Stored layout differs from the expected $field"
        }
    }

    $nativeScreen = Invoke-SmartNative -Context $Context -Operation screenRead -Payload @{ byteBlob = $screen.ByteBlob }
    if (-not $nativeScreen.decoded -or $nativeScreen.screenWidth -lt 1 -or $nativeScreen.screenHeight -lt 1 -or
        ($null -ne $nativeScreen.number -and $nativeScreen.number -ne $screen.Number)) {
        throw 'Native screen dimensions or number do not support a layout patch'
    }
    $box = $PatchSpec.after
    if ([long]$box.x + [long]$box.width -gt $nativeScreen.screenWidth -or [long]$box.y + [long]$box.height -gt $nativeScreen.screenHeight) {
        throw 'Requested layout exceeds the native screen dimensions'
    }
    $nativeLayers = Invoke-SmartNative -Context $Context -Operation layerRead -Payload @{ layerBlob = $screen.LayerBlob }
    $slot = [int]$item.Layer + 1
    Assert-SmartUniqueLayerMember $nativeLayers $controlId ([int]$item.Layer)
    $nativeItem = Invoke-SmartNative -Context $Context -Operation controlRead -Payload @{ byteBlob = $item.ByteBlob }
    if (-not $nativeItem.decoded -or @($nativeItem.propertyKeys | Where-Object { $_ -in @('Location', 'Size') }).Count) {
        throw 'Control must have decodable native properties with geometry stored only in SQL columns'
    }

    $children = @(Invoke-SmartQuery $Context 'SELECT b.ObjId,b.ObjTypeCode,b.ObjParentTypeCode,b.ContainerId,b.ContainerType,b.DeviceNumber,t.TextType,t.IsFormattedText,t.IsSystemMessageText FROM dbo.HmiBasicTable b LEFT JOIN dbo.HmiTextTable t ON t.Id=b.ObjId AND t.FkColSessionId=b.SessionId WHERE b.ParentId=@id AND b.SessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0 ORDER BY b.ObjId;' @{ id = $controlId })
    $dependents = @(Invoke-SmartQuery $Context 'SELECT BackRefId,ObjSource,ObjDest,ObjDestTypeCode FROM dbo.HmiBackReferenceTable WHERE (ObjSource=@id OR ObjDest=@id) AND Deleted=0 ORDER BY BackRefId;' @{ id = $controlId })
    $nativeRefs = @($nativeItem.objectReferences | Where-Object { $null -ne $_ -and [Guid]$_.id -ne [Guid]::Empty })
    $typedRefs = @(ConvertFrom-SmartTypedReferences $item.ForwardRefs)
    if ($item.HmiSubType -ceq 'Rectangle') {
        if ($children.Count -ne 0 -or $nativeRefs.Count -ne 0 -or $typedRefs.Count -ne 0 -or $dependents.Count -ne 0) {
            throw 'Rectangle in a layout patch cannot have children, native references, or back-references'
        }
    } else {
        $textHandle = @($nativeRefs | Where-Object { $_.property -ceq 'Text' -and $_.type -ceq 'Siemens.Simatic.Hmi.Utah.Text.HmiText' })
        $fontHandle = @($nativeRefs | Where-Object { $_.property -ceq 'Font' -and $_.type -ceq 'Siemens.Simatic.Hmi.Utah.Text.HmiFontList' })
        if ($nativeRefs.Count -ne 2 -or $textHandle.Count -ne 1 -or $fontHandle.Count -ne 1 -or
            $children.Count -ne 1 -or $children[0].ObjId -ne [Guid]$textHandle[0].id -or
            $children[0].ObjParentTypeCode -ne $item.ObjTypeCode -or $children[0].ContainerId -ne $screenId -or
            $children[0].ContainerType -ne $screen.ObjTypeCode -or $children[0].DeviceNumber -ne $screen.DeviceNumber -or
            $children[0].TextType -cne 'Screens' -or -not $children[0].IsFormattedText -or $children[0].IsSystemMessageText) {
            throw 'TextField needs the native static Text and Font handles and one matching formatted text child'
        }
        $fonts = @(Invoke-SmartQuery $Context 'SELECT b.ObjId,b.ObjTypeCode FROM dbo.HmiBasicTable b JOIN dbo.HmiFontListTable f ON f.Id=b.ObjId AND f.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0;' @{ id = [Guid]$fontHandle[0].id })
        if ($fonts.Count -ne 1 -or $dependents.Count -ne 1 -or $dependents[0].ObjSource -ne $fonts[0].ObjId -or
            $dependents[0].ObjDest -ne $controlId -or $dependents[0].ObjDestTypeCode -ne $item.ObjTypeCode) {
            throw 'TextField must have a live shared font with its sole certified control back-reference'
        }
        if ($typedRefs.Count -gt 0) {
            $textRefs = @($typedRefs | Where-Object { $_.id -eq $children[0].ObjId -and $_.typeCode -eq $children[0].ObjTypeCode })
            $fontRefs = @($typedRefs | Where-Object { $_.id -eq $fonts[0].ObjId -and $_.typeCode -eq $fonts[0].ObjTypeCode })
            if ($typedRefs.Count -ne 2 -or $textRefs.Count -ne 1 -or $fontRefs.Count -ne 1) {
                throw 'TextField has forward references outside the known static Text and Font handles'
            }
        }
    }

    return [pscustomobject]@{
        subtype = $item.HmiSubType; layerSlot = $slot; layout = $actualBox
        width = $nativeScreen.screenWidth; height = $nativeScreen.screenHeight
        screenPropertiesSha256 = Get-SmartPatchBlobDigest $screen.ByteBlob
        screenLayersSha256 = Get-SmartPatchBlobDigest $screen.LayerBlob
        controlPropertiesSha256 = Get-SmartPatchBlobDigest $item.ByteBlob
        controlForwardRefsSha256 = Get-SmartPatchBlobDigest $item.ForwardRefs
        ownedChildIds = @($children | ForEach-Object ObjId)
        backReferenceIds = @($dependents | ForEach-Object BackRefId)
    }
}

function New-SmartExactPatchPlan {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)]$PatchSpec)

    Assert-SmartPatchSpecification $PatchSpec
    if ($PatchSpec.operation -ceq 'repairAppearanceOwnerRef') { return New-SmartAppearanceOwnerPatchPlan $Context $PatchSpec }
    if ($PatchSpec.operation -ceq 'replaceGraphicPng') { return New-SmartPngPatchPlan $Context $PatchSpec }
    if ($PatchSpec.operation -ceq 'replaceOwnedText') { return New-SmartOwnedTextPatchPlan $Context $PatchSpec }
    if ($PatchSpec.operation -ceq 'replaceTextListEntry') { return New-SmartTextListPatchPlan $Context $PatchSpec }
    if ($PatchSpec.operation -ceq 'createScreen') { return New-SmartCreateScreenPatchPlan $Context $PatchSpec }
    if ($PatchSpec.operation -in @('createExternalTag', 'updateExternalTag')) { return New-SmartExternalTagPatchPlan $Context $PatchSpec }
    if ($PatchSpec.operation -in @('rebindPropertyTag', 'insertScreenControl')) { return New-SmartControlBindingPatchPlan $Context $PatchSpec }
    if ($PatchSpec.operation -ceq 'batch') { return New-SmartBatchPatchPlan $Context $PatchSpec }
    $target = Get-SmartStaticLayoutTarget $Context $PatchSpec $PatchSpec.before
    $columns = [ordered]@{ x = 'LocationX'; y = 'LocationY'; width = 'SizeX'; height = 'SizeY' }
    $before = [ordered]@{}
    $after = [ordered]@{}
    $beforeBox = [ordered]@{}
    $afterBox = [ordered]@{}
    foreach ($field in $columns.Keys) {
        $beforeBox[$field] = [int]$PatchSpec.before.$field
        $afterBox[$field] = [int]$PatchSpec.after.$field
        if ($beforeBox[$field] -ne $afterBox[$field]) {
            $column = $columns[$field]
            $before[$column] = $beforeBox[$field]
            $after[$column] = $afterBox[$field]
        }
    }
    return [pscustomobject]@{
        Spec = [pscustomobject]@{
            version = 1; operation = 'layout'; screenId = [Guid]$PatchSpec.screenId; controlId = [Guid]$PatchSpec.controlId
            before = $beforeBox; after = $afterBox
        }
        Target = $target
        Changes = @([pscustomobject]@{
            Table = 'dbo.HmiScreenItemTable'; Key = [ordered]@{ Id = [Guid]$PatchSpec.controlId; FkColSessionId = [int16]-1 }
            Before = $before; After = $after; Kind = 'Update'
        })
    }
}

function Assert-SmartPatchPreservedTarget {
    param($Expected, $Actual)
    if (-not [object]::Equals($Expected.scope, $Actual.scope)) { throw 'Patch target scope differs from the current exact contract' }
    if ($Expected.scope -ceq 'existing unique GraphicView embedded global PNG') {
        if ((ConvertTo-Json -InputObject $Expected -Depth 30 -Compress) -cne (ConvertTo-Json -InputObject $Actual -Depth 30 -Compress)) {
            throw 'PNG resource target, metadata or consumer evidence changed'
        }
        return
    }
    if ($Expected.scope -ceq 'existing Rectangle Appearance owner reference') {
        if ((ConvertTo-Json -InputObject $Expected -Depth 6 -Compress) -cne (ConvertTo-Json -InputObject $Actual -Depth 6 -Compress)) {
            throw 'Appearance owner repair target or dependency evidence changed'
        }
        return
    }
    foreach ($field in @('subtype', 'layerSlot', 'width', 'height', 'screenPropertiesSha256', 'screenLayersSha256', 'controlPropertiesSha256', 'controlForwardRefsSha256')) {
        if ($Expected.$field -cne $Actual.$field) { throw "Patch target changed outside SQL layout: $field" }
    }
    foreach ($field in @('ownedChildIds', 'backReferenceIds')) {
        if (($Expected.$field -join '|') -cne ($Actual.$field -join '|')) { throw "Patch target changed outside SQL layout: $field" }
    }
}

function Invoke-SmartExactPatchPlan {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)]$Plan)
    if (-not $Context.Transaction) { throw 'Exact patch requires the runner-owned transaction' }
    if ($Plan.Spec.operation -ceq 'replaceOwnedText') { Invoke-SmartOwnedTextPatchPlan $Context $Plan; return }
    if ($Plan.Spec.operation -ceq 'replaceTextListEntry') { Invoke-SmartTextListPatchPlan $Context $Plan; return }
    if ($Plan.Spec.operation -ceq 'createScreen') { Invoke-SmartCreateScreenPatchPlan $Context $Plan; return }
    if ($Plan.Spec.operation -in @('createExternalTag', 'updateExternalTag')) { Invoke-SmartExternalTagPatchPlan $Context $Plan; return }
    if ($Plan.Spec.operation -in @('rebindPropertyTag', 'insertScreenControl')) { Invoke-SmartControlBindingPatchPlan $Context $Plan; return }
    if ($Plan.Spec.operation -ceq 'batch') { Invoke-SmartBatchPatchPlan $Context $Plan; return }

    # Resolve the target from the spec again instead of taking a table or a
    # statement from the exported evidence plan.
    $current = New-SmartExactPatchPlan $Context $Plan.Spec
    Assert-SmartPatchPreservedTarget $Plan.Target $current.Target
    if ((ConvertTo-Json -InputObject $current.Changes -Depth 6 -Compress) -cne
        (ConvertTo-Json -InputObject $Plan.Changes -Depth 6 -Compress)) {
        throw 'Patch operations differ from the current exact plan'
    }
    if ($Plan.Spec.operation -ceq 'repairAppearanceOwnerRef') {
        Invoke-SmartAppearanceOwnerReferenceUpdate $Context $current
        return
    }
    if ($Plan.Spec.operation -ceq 'replaceGraphicPng') { Invoke-SmartPngResourceUpdate $Context $current; return }
    $parameters = @{ id = [Guid]$Plan.Spec.controlId }
    foreach ($field in @('x', 'y', 'width', 'height')) {
        $parameters["before_$field"] = [int]$current.Spec.before.$field
        $parameters["after_$field"] = [int]$current.Spec.after.$field
    }
    $assignments = @(
        if ($current.Changes[0].After.Contains('LocationX')) { 'LocationX=@after_x' }
        if ($current.Changes[0].After.Contains('LocationY')) { 'LocationY=@after_y' }
        if ($current.Changes[0].After.Contains('SizeX')) { 'SizeX=@after_width' }
        if ($current.Changes[0].After.Contains('SizeY')) { 'SizeY=@after_height' }
    )
    $sql = 'UPDATE dbo.HmiScreenItemTable SET ' + ($assignments -join ',') + @'

WHERE Id=@id AND FkColSessionId=-1
AND LocationX=@before_x AND LocationY=@before_y
AND SizeX=@before_width AND SizeY=@before_height;
'@
    $rows = Invoke-SmartNonQuery $Context $sql $parameters
    if ($rows -ne 1) { throw 'Layout preimage changed or update affected more than one row' }
}

function Test-SmartExactPatchReadback {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)]$Plan)

    if ($Plan.Spec.operation -ceq 'replaceGraphicPng') { return Test-SmartPngPatchReadback $Context $Plan }
    if ($Plan.Spec.operation -ceq 'replaceOwnedText') { return Test-SmartOwnedTextPatchReadback $Context $Plan }
    if ($Plan.Spec.operation -ceq 'replaceTextListEntry') { return Test-SmartTextListPatchReadback $Context $Plan }
    if ($Plan.Spec.operation -ceq 'createScreen') { return Test-SmartCreateScreenPatchReadback $Context $Plan }
    if ($Plan.Spec.operation -in @('createExternalTag', 'updateExternalTag')) { return Test-SmartExternalTagPatchReadback $Context $Plan }
    if ($Plan.Spec.operation -in @('rebindPropertyTag', 'insertScreenControl')) { return Test-SmartControlBindingPatchReadback $Context $Plan }
    if ($Plan.Spec.operation -ceq 'batch') { return Test-SmartBatchPatchReadback $Context $Plan }

    if ($Plan.Spec.operation -ceq 'repairAppearanceOwnerRef') {
        $actual = Get-SmartAppearanceOwnerTarget $Context $Plan.Spec $Plan.Changes[0].After.ForwardRefs -After
    } else {
        $actual = Get-SmartStaticLayoutTarget $Context $Plan.Spec $Plan.Spec.after
    }
    Assert-SmartPatchPreservedTarget $Plan.Target $actual
    return [pscustomobject]@{
        all_passed = $true; screen_id = $Plan.Spec.screenId; control_id = $Plan.Spec.controlId
        observed = $actual; engineering_host_loaded = $false; compiled = $false
    }
}
