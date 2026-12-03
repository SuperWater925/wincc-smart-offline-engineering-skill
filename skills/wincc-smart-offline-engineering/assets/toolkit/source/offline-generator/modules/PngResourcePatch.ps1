# SPDX-License-Identifier: MIT
# Replace only one existing, uniquely consumed embedded PNG. Never creates a
# resource/control, changes a handle, modifies a sidecar or edits PLC bindings.
function Assert-SmartPngPatchSpec {
    param($Spec)
    Assert-SmartPatchKeys $Spec @('version','operation','screenId','controlId','imageId','internalImageId','beforePngSha256','pngBase64') 'PNG resource patch specification'
    if (($Spec.version -isnot [int] -and $Spec.version -isnot [long]) -or $Spec.version -ne 1 -or $Spec.operation -isnot [string] -or $Spec.operation -cne 'replaceGraphicPng') { throw 'PNG patch requires version 1 and operation replaceGraphicPng' }
    $seen=[Collections.Generic.HashSet[Guid]]::new()
    foreach($field in @('screenId','controlId','imageId','internalImageId')) {
        $id=[Guid]::Empty
        if (($Spec.$field -isnot [string] -and $Spec.$field -isnot [Guid]) -or -not [Guid]::TryParseExact([string]$Spec.$field,'D',[ref]$id) -or $id -eq [Guid]::Empty -or -not $seen.Add($id)) { throw 'PNG target IDs must be distinct nonempty hyphenated GUIDs' }
    }
    if ($Spec.beforePngSha256 -isnot [string] -or $Spec.beforePngSha256 -cnotmatch '^[0-9A-F]{64}$') { throw 'beforePngSha256 must be the exact uppercase SHA256 of decompressed stored PNG bytes' }
    if ($Spec.pngBase64 -isnot [string] -or $Spec.pngBase64.Length -eq 0 -or $Spec.pngBase64.Length -gt 89478488) { throw 'PNG input must be canonical Base64 within the 64 MiB decoded-byte limit' }
    try { $bytes=[Convert]::FromBase64String($Spec.pngBase64) } catch { throw 'PNG input is not valid Base64' }
    if ($bytes.Length -gt 67108864 -or [Convert]::ToBase64String($bytes) -cne $Spec.pngBase64) { throw 'PNG input must be canonical Base64 within the 64 MiB decoded-byte limit' }
}

function Get-SmartPngStableDigest {
    param($Value,[string[]]$Except=@())
    $stable=[ordered]@{}
    foreach($property in @($Value.PSObject.Properties | Sort-Object Name)) { if($property.Name -cnotin $Except){$stable[$property.Name]=$property.Value} }
    $json=ConvertTo-Json -InputObject $stable -Depth 30 -Compress
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($json)))
}

function ConvertTo-SmartPngGzip {
    param([byte[]]$Bytes)
    $stream=[IO.MemoryStream]::new()
    try {
        $gzip=[IO.Compression.GZipStream]::new($stream,[IO.Compression.CompressionLevel]::Optimal,$true)
        try { $gzip.Write($Bytes,0,$Bytes.Length) } finally { $gzip.Dispose() }
        $result=$stream.ToArray()
        if($result.Length -gt 16777216){throw 'Compressed PNG exceeds the 16 MiB resource limit'}
        return ,$result
    } finally { $stream.Dispose() }
}

function Read-SmartPngResourceBytes {
    param($Context,[string]$Encoded)
    $read=Invoke-SmartNative $Context resourceBatchRead @{items=@(@{key='patchPng';kind='image';oleStream=$Encoded;imageType=1;fileExtension='.png'})}
    $records=@($read.results)
    if($records.Count -ne 1 -or $records[0].key -cne 'patchPng' -or $records[0].error){throw "Native PNG observation failed: $($records[0].error)"}
    $image=$records[0].decoded
    if($image.decoded -ne $true -or $image.complete -ne $true -or $image.format -cne 'png' -or $image.compression -cne 'gzip' -or
       $image.png_header_valid -ne $true -or $image.png_chunk_crc_valid -ne $true -or $image.png_chunk_order_policy_valid -ne $true -or
       $image.png_decoder_valid -ne $true -or $image.fullRasterDecodeVerified -ne $true -or $image.width -lt 1 -or $image.height -lt 1) {
        throw 'CRC, bounded static PNG and full raster decoder evidence are required'
    }
    return $image
}

function Get-SmartPngResourceTarget {
    param($Context,$Spec,[string]$ExpectedPngSha256)
    $screenId=[Guid]$Spec.screenId;$controlId=[Guid]$Spec.controlId;$imageId=[Guid]$Spec.imageId;$internalId=[Guid]$Spec.internalImageId
    $types=Get-SmartInventoryIndex @(Invoke-SmartQuery $Context 'SELECT TypeCode,TypeName FROM dbo.HmiTypeTable ORDER BY TypeCode;') TypeName
    $names=@('Siemens.Simatic.Hmi.Utah.GraphX.HmiScreen','Siemens.Simatic.Hmi.Utah.GraphX.HmiScreenItem','Siemens.Simatic.Hmi.Utah.Text.HmiImage','Siemens.Simatic.Hmi.Utah.Text.HmiInternalImage','Siemens.Simatic.Hmi.Utah.Project.HmiFolder')
    foreach($name in $names){if(-not $types.ContainsKey($name)){throw "PNG patch lacks target type mapping: $name"}}
    $screenType=$types[$names[0]].TypeCode;$itemType=$types[$names[1]].TypeCode;$imageType=$types[$names[2]].TypeCode;$internalType=$types[$names[3]].TypeCode;$folderType=$types[$names[4]].TypeCode
    $screens=@(Invoke-SmartQuery $Context 'SELECT b.*,s.* FROM dbo.HmiBasicTable b JOIN dbo.HmiScreenTable s ON s.Id=b.ObjId AND s.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0 AND s.Number>0 AND DATALENGTH(s.ByteBlob)<=8388608 AND DATALENGTH(s.LayerBlob)<=8388608;' @{id=$screenId})
    if($screens.Count -ne 1 -or $screens[0].ObjTypeCode -ne $screenType -or $screens[0].ObjName -ceq 'Template' -or $null -ne $screens[0].ContainerId -or $null -ne $screens[0].ContainerType){throw 'PNG patch requires one ordinary numbered screen'}
    $screen=$screens[0];Assert-SmartAuditedDevice $screen.ScreenDeviceType
    $items=@(Invoke-SmartQuery $Context 'SELECT b.*,i.* FROM dbo.HmiBasicTable b JOIN dbo.HmiScreenItemTable i ON i.Id=b.ObjId AND i.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0 AND DATALENGTH(i.ByteBlob)<=8388608;' @{id=$controlId})
    if($items.Count -ne 1){throw 'PNG patch requires one existing GraphicView'};$item=$items[0]
    if($item.ObjTypeCode -ne $itemType -or $item.HmiSubType -cne 'GraphicView' -or $item.ParentId -ne $screenId -or $item.ObjParentTypeCode -ne $screenType -or $item.ContainerId -ne $screenId -or $item.ContainerType -ne $screenType -or $item.DeviceNumber -ne $screen.DeviceNumber -or $null -eq $item.Layer -or $item.Layer -lt 0 -or $item.Layer -gt 31){throw 'GraphicView must be a direct same-device ordinary-screen member'}
    $layers=Invoke-SmartNative $Context layerRead @{layerBlob=$screen.LayerBlob};Assert-SmartUniqueLayerMember $layers $controlId ([int]$item.Layer)
    $native=Invoke-SmartNative $Context controlRead @{byteBlob=$item.ByteBlob}
    $handles=@($native.objectReferences|Where-Object {$null -ne $_ -and [Guid]$_.id -ne [Guid]::Empty})
    if(-not $native.decoded -or $handles.Count -ne 1 -or $handles[0].property -cne 'Picture' -or $handles[0].type -cne $names[2] -or [Guid]$handles[0].id -ne $imageId){throw 'GraphicView must have only the specified native HmiImage Picture handle'}
    if(@(Invoke-SmartQuery $Context 'SELECT ObjId FROM dbo.HmiBasicTable WHERE ParentId=@id AND SessionId=-1 AND Prototype=0 AND Deleted=0 AND Destroyed=0;' @{id=$controlId}).Count){throw 'PNG target GraphicView cannot own events or dynamics'}
    $ownerRefs=@(ConvertFrom-SmartTypedReferences $item.ForwardRefs)
    if($ownerRefs.Count -ne 1 -or $ownerRefs[0].id -ne $imageId -or $ownerRefs[0].typeCode -ne $imageType){throw 'GraphicView typed Picture reference is missing or inexact'}
    $outerRows=@(Invoke-SmartQuery $Context 'SELECT b.*,d.* FROM dbo.HmiBasicTable b JOIN dbo.HmiImageDataTable d ON d.basicId=b.ObjId AND d.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0;' @{id=$imageId})
    $innerRows=@(Invoke-SmartQuery $Context 'SELECT b.*,d.* FROM dbo.HmiBasicTable b JOIN dbo.HmiInternalImageTable d ON d.basicId=b.ObjId AND d.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0 AND d.Image IS NULL AND d.OleStream IS NOT NULL AND DATALENGTH(d.OleStream)<=16777216;' @{id=$internalId})
    if($outerRows.Count -ne 1 -or $innerRows.Count -ne 1){throw 'PNG target image/internal image must resolve uniquely within the byte limit'}
    $outer=$outerRows[0];$inner=$innerRows[0]
    # Actual V5021 project-global resources use device zero. They are not device
    # controls. Only this evidenced empty-container global resource shape is open.
    if($outer.ObjTypeCode -ne $imageType -or $inner.ObjTypeCode -ne $internalType -or $outer.DeviceNumber -ne 0 -or $inner.DeviceNumber -ne 0 -or
       $null -ne $outer.ContainerId -or $null -ne $outer.ContainerType -or $null -ne $inner.ContainerId -or $null -ne $inner.ContainerType -or
       $inner.ParentId -ne $imageId -or $inner.ObjParentTypeCode -ne $imageType -or $outer.DefaultInternalImageHandle -ne $internalId -or $outer.HmiInternalImageType -ne $internalType -or
       $outer.ImagePath -cne '' -or $inner.ImageType -ne 1 -or $inner.FileExtension -cne '.png' -or $null -ne $inner.Image){throw 'Unsupported global embedded PNG ownership, type, path or cache shape'}
    foreach($slot in 0..31){if($null -ne $outer.("Language$slot")){throw 'PNG replacement requires all 32 language image handles to be SQL NULL'}}
    $folders=@(Invoke-SmartQuery $Context 'SELECT * FROM dbo.HmiBasicTable WHERE ObjId=@id AND SessionId=-1 AND Prototype=0 AND Deleted=0 AND Destroyed=0;' @{id=$outer.ParentId})
    if($folders.Count -ne 1 -or $folders[0].ObjTypeCode -ne $folderType -or $outer.ObjParentTypeCode -ne $folderType -or $folders[0].DeviceNumber -ne 0 -or $null -ne $folders[0].ContainerId -or $null -ne $folders[0].ContainerType){throw 'PNG global resource must belong to a live mapped global Folder'}
    $outerRefs=@(ConvertFrom-SmartTypedReferences $outer.ForwardRefs)
    if($outerRefs.Count -ne 1 -or $outerRefs[0].id -ne $internalId -or $outerRefs[0].typeCode -ne $internalType -or @(ConvertFrom-SmartTypedReferences $inner.ForwardRefs).Count){throw 'Image typed internal reference layout is not the known single embedded PNG chain'}
    $children=@(Invoke-SmartQuery $Context 'SELECT ObjId FROM dbo.HmiBasicTable WHERE ParentId=@id AND SessionId=-1 AND Prototype=0 AND Deleted=0 AND Destroyed=0 ORDER BY ObjId;' @{id=$imageId})
    if($children.Count -ne 1 -or $children[0].ObjId -ne $internalId){throw 'Image must own only its explicitly named internal PNG'}
    if(@(Invoke-SmartQuery $Context 'SELECT ObjId FROM dbo.HmiBasicTable WHERE ParentId=@id AND SessionId=-1 AND Prototype=0 AND Deleted=0 AND Destroyed=0;' @{id=$internalId}).Count){throw 'Internal PNG cannot own further live objects'}
    $refs=@(Invoke-SmartQuery $Context 'SELECT BackRefId,ObjSource,ObjDest,ObjDestTypeCode FROM dbo.HmiBackReferenceTable WHERE (ObjSource=@image OR ObjDest=@image OR ObjSource=@internal OR ObjDest=@internal OR ObjSource=@control OR ObjDest=@control) AND Deleted=0 ORDER BY BackRefId;' @{image=$imageId;internal=$internalId;control=$controlId})
    $innerBack=@($refs|Where-Object {$_.ObjSource -eq $internalId -and $_.ObjDest -eq $imageId -and $_.ObjDestTypeCode -eq $imageType})
    $controlBack=@($refs|Where-Object {$_.ObjSource -eq $imageId -and $_.ObjDest -eq $controlId -and $_.ObjDestTypeCode -eq $itemType})
    if($refs.Count -ne 2 -or $innerBack.Count -ne 1 -or $controlBack.Count -ne 1){throw 'PNG chain has missing, shared or unknown BackReferences'}
    $audit=Get-SmartResourceConsumerAudit $Context $imageId
    if($audit.complete -ne $true -or @($audit.issues).Count -or 'referenceEdges' -notin $audit.PSObject.Properties.Name){throw 'Complete declared resource-reference observation is required for PNG replacement'}
    $incoming=@($audit.consumers|Where-Object {$null -ne $_}|Sort-Object provenance,sourceId,path)
    $innerIncoming=@($audit.referenceEdges|Where-Object {$_.targetId -eq $internalId}|Sort-Object provenance,sourceId,path)
    if($incoming.Count -ne 3 -or @($incoming|Where-Object {$_.sourceId -ne $controlId -or $_.resolved -ne $true}).Count -or
       @($incoming|Where-Object {$_.provenance -ceq 'native/controls' -and $_.path -ceq 'Picture' -and $_.nativeType -ceq $names[2]}).Count -ne 1 -or
       @($incoming|Where-Object provenance -ceq 'typedForwardRefs').Count -ne 1 -or @($incoming|Where-Object provenance -ceq 'sqlBackReference').Count -ne 1){throw 'PNG resource is shared, unresolved or has consumers outside the single native Picture chain'}
    if($innerIncoming.Count -ne 3 -or @($innerIncoming|Where-Object {$_.sourceId -ne $imageId -or $_.resolved -ne $true}).Count -or
       @($innerIncoming|Where-Object provenance -ceq 'imageDefault').Count -ne 1 -or @($innerIncoming|Where-Object provenance -ceq 'typedForwardRefs').Count -ne 1 -or @($innerIncoming|Where-Object provenance -ceq 'sqlBackReference').Count -ne 1){throw 'Internal PNG has language aliases, shared or unknown consumers'}
    $image=Read-SmartPngResourceBytes $Context $inner.OleStream
    if($image.pngSha256 -cne $ExpectedPngSha256){throw 'Stored PNG SHA256 differs from the complete expected preimage'}
    return [pscustomobject]@{
        Structure=[pscustomobject]@{scope='existing unique GraphicView embedded global PNG';screenId=$screenId;controlId=$controlId;imageId=$imageId;internalImageId=$internalId;resourceContext='project-global device 0';controlDevice=$screen.DeviceNumber;screen=Get-SmartPngStableDigest $screen;control=Get-SmartPngStableDigest $item;outer=Get-SmartPngStableDigest $outer;inner=Get-SmartPngStableDigest $inner @('OleStream');folder=Get-SmartPngStableDigest $folders[0];backReferences=$refs;outerConsumers=$incoming;innerConsumers=$innerIncoming}
        Inner=$inner;Image=$image
    }
}

function New-SmartPngPatchPlan {
    param($Context,$Spec)
    Assert-SmartPngPatchSpec $Spec
    $target=Get-SmartPngResourceTarget $Context $Spec $Spec.beforePngSha256
    $png=[Convert]::FromBase64String($Spec.pngBase64);$compressed=ConvertTo-SmartPngGzip $png;$encoded=[Convert]::ToBase64String($compressed)
    $after=Read-SmartPngResourceBytes $Context $encoded
    $sha=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($png))
    if($after.pngSha256 -cne $sha -or $after.width -ne $target.Image.width -or $after.height -ne $target.Image.height){throw 'Replacement PNG must decode to the exact requested bytes and the existing pixel dimensions'}
    if($after.pngSha256 -ceq $target.Image.pngSha256){throw 'PNG replacement must change the decompressed stored PNG bytes'}
    return [pscustomobject]@{Spec=$Spec;Target=$target.Structure;PngBefore=$target.Image;PngAfter=$after;Changes=@([pscustomobject]@{Table='dbo.HmiInternalImageTable';Key=[ordered]@{basicId=[Guid]$Spec.internalImageId;FkColSessionId=[int16]-1};Before=[ordered]@{OleStream=$target.Inner.OleStream};After=[ordered]@{OleStream=$encoded};Kind='Update'})}
}

function Invoke-SmartPngResourceUpdate {
    param($Context,$Plan)
    if(-not $Context.Transaction){throw 'PNG mutation requires the runner-owned transaction'}
    $before=[Convert]::FromBase64String($Plan.Changes[0].Before.OleStream)
    $rows=Invoke-SmartNonQuery $Context 'UPDATE dbo.HmiInternalImageTable SET OleStream=@after WHERE basicId=@id AND FkColSessionId=-1 AND ImageType=1 AND FileExtension=@extension AND Image IS NULL AND DATALENGTH(OleStream)=@length AND CONVERT(varbinary(max),OleStream)=@before;' @{after=[Convert]::FromBase64String($Plan.Changes[0].After.OleStream);id=[Guid]$Plan.Spec.internalImageId;extension='.png';length=$before.Length;before=$before}
    if($rows -ne 1){throw 'PNG complete OleStream preimage changed or update did not affect exactly one row'}
}

function Test-SmartPngPatchReadback {
    param($Context,$Plan)
    $current=Get-SmartPngResourceTarget $Context $Plan.Spec $Plan.PngAfter.pngSha256
    if((ConvertTo-Json -InputObject $current.Structure -Depth 30 -Compress) -cne (ConvertTo-Json -InputObject $Plan.Target -Depth 30 -Compress)){throw 'PNG resource dependencies or metadata changed outside OleStream'}
    if($current.Inner.OleStream -cne $Plan.Changes[0].After.OleStream){throw 'Native PNG stored bytes differ from the exact planned OleStream'}
    foreach($field in @('pngSha256','rasterSha256','width','height','pngColorType','pngBitDepth','hasAlphaChannel','nonOpaquePixelCount','transparentPixelCount','minAlpha','maxAlpha')){if($current.Image.$field -cne $Plan.PngAfter.$field){throw "PNG raster/alpha readback differs at $field"}}
    return [pscustomobject]@{all_passed=$true;screen_id=$Plan.Spec.screenId;control_id=$Plan.Spec.controlId;image_id=$Plan.Spec.imageId;internal_image_id=$Plan.Spec.internalImageId;observed=$current.Structure;png=$current.Image;engineering_host_loaded=$false;compiled=$false}
}
