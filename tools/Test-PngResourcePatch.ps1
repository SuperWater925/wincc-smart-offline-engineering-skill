# SPDX-License-Identifier: MIT
# Synthetic SQL/native responses test engineering guards, never PNG decoding.
$ErrorActionPreference='Stop'
$kit=Join-Path (Split-Path $PSScriptRoot -Parent) 'skills/wincc-smart-offline-engineering/assets/toolkit/source/offline-generator'
. (Join-Path $kit 'Database.ps1');. (Join-Path $kit 'Install.ps1');. (Join-Path $kit 'modules/Inventory.ps1');. (Join-Path $kit 'modules/ExactPatch.ps1')
$assertions=[Collections.Generic.List[string]]::new()
function Check([string]$Name,[bool]$Value){if(-not $Value){throw $Name};$assertions.Add($Name)}
function Reject([string]$Name,[scriptblock]$Action,[string]$Message){$errorText=$null;try{& $Action|Out-Null}catch{$errorText=$_.Exception.Message};if(-not $errorText -or $errorText -notlike "*$Message*"){throw "$Name expected '$Message', observed '$errorText'"};$assertions.Add($Name)}
function Copy-Data($Value){ConvertFrom-Json (ConvertTo-Json -InputObject $Value -Depth 30)}
function Ref([int]$Type,[Guid]$Id){[Convert]::ToBase64String([BitConverter]::GetBytes($Type)+$Id.ToByteArray())}
$screenId=[Guid]::NewGuid();$controlId=[Guid]::NewGuid();$imageId=[Guid]::NewGuid();$internalId=[Guid]::NewGuid();$folderId=[Guid]::NewGuid()
$oldBytes=[Text.Encoding]::UTF8.GetBytes('old synthetic PNG data');$newBytes=[Text.Encoding]::UTF8.GetBytes('new synthetic PNG data')
$oldSha=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($oldBytes));$newEncoded=[Convert]::ToBase64String($newBytes)
$typeNames=@('Siemens.Simatic.Hmi.Utah.GraphX.HmiScreen','Siemens.Simatic.Hmi.Utah.GraphX.HmiScreenItem','Siemens.Simatic.Hmi.Utah.Text.HmiImage','Siemens.Simatic.Hmi.Utah.Text.HmiInternalImage','Siemens.Simatic.Hmi.Utah.Project.HmiFolder')
$typeRows=@(for($n=0;$n -lt $typeNames.Count;$n++){[pscustomobject]@{TypeCode=$n+1;TypeName=$typeNames[$n]}})
$spec=[ordered]@{version=1;operation='replaceGraphicPng';screenId=[string]$screenId;controlId=[string]$controlId;imageId=[string]$imageId;internalImageId=[string]$internalId;beforePngSha256=$oldSha;pngBase64=$newEncoded}
$context=[pscustomobject]@{Transaction=[object]::new()}
function Reset-Fixture {
    $script:updates=0;$script:stale=$false;$script:replacementWidth=24;$script:rejectNewDecode=$false;$script:children=@();$script:innerChildren=@()
    $script:screen=[pscustomobject]@{ObjId=$screenId;ObjTypeCode=1;ObjName='Ordinary';DeviceNumber=1;ContainerId=$null;ContainerType=$null;Number=2;ScreenDeviceType='Siemens.Simatic.Hmi.Utah.Device.DeviceProxy_SLPV1ColorI06_V5021';ByteBlob='AQID';LayerBlob='AQID'}
    $script:item=[pscustomobject]@{ObjId=$controlId;ObjTypeCode=2;ParentId=$screenId;ObjParentTypeCode=1;ContainerId=$screenId;ContainerType=1;DeviceNumber=1;HmiSubType='GraphicView';Layer=0;ByteBlob='AQID';ForwardRefs=(Ref 3 $imageId)}
    $script:outer=[pscustomobject]@{ObjId=$imageId;basicId=$imageId;ObjTypeCode=3;ParentId=$folderId;ObjParentTypeCode=5;ContainerId=$null;ContainerType=$null;DeviceNumber=0;ForwardRefs=(Ref 4 $internalId);DefaultInternalImageHandle=$internalId;HmiInternalImageType=4;ImagePath='';DeviceDependentMaxSize='AQID'}
    foreach($n in 0..31){$script:outer|Add-Member -NotePropertyName ('Language'+$n) -NotePropertyValue $null}
    $script:inner=[pscustomobject]@{ObjId=$internalId;basicId=$internalId;ObjTypeCode=4;ParentId=$imageId;ObjParentTypeCode=3;ContainerId=$null;ContainerType=$null;DeviceNumber=0;ForwardRefs=$null;ImageType=1;FileExtension='.png';Image=$null;OleStream=[Convert]::ToBase64String((ConvertTo-SmartPngGzip $oldBytes))}
    $script:folder=[pscustomobject]@{ObjId=$folderId;ObjTypeCode=5;DeviceNumber=0;ContainerId=$null;ContainerType=$null}
    $script:layers=[Collections.Generic.List[object]]::new();foreach($n in 0..32){$script:layers.Add([string[]]@())};$script:layers[1]=[string[]]@($controlId)
    $script:backrefs=@([pscustomobject]@{BackRefId=[Guid]::NewGuid();ObjSource=$internalId;ObjDest=$imageId;ObjDestTypeCode=3},[pscustomobject]@{BackRefId=[Guid]::NewGuid();ObjSource=$imageId;ObjDest=$controlId;ObjDestTypeCode=2})
    $script:outerEdges=@([pscustomobject]@{sourceId=$controlId;targetId=$imageId;provenance='typedForwardRefs';path='ForwardRefs';resolved=$true},[pscustomobject]@{sourceId=$controlId;targetId=$imageId;provenance='sqlBackReference';path='sourceBack';resolved=$true},[pscustomobject]@{sourceId=$controlId;targetId=$imageId;provenance='native/controls';path='Picture';nativeType=$typeNames[2];resolved=$true})
    $script:innerEdges=@([pscustomobject]@{sourceId=$imageId;targetId=$internalId;provenance='typedForwardRefs';path='ForwardRefs';resolved=$true},[pscustomobject]@{sourceId=$imageId;targetId=$internalId;provenance='sqlBackReference';path='sourceInnerBack';resolved=$true},[pscustomobject]@{sourceId=$imageId;targetId=$internalId;provenance='imageDefault';path='DefaultInternalImageHandle';resolved=$true})
    $script:auditComplete=$true;$spec.operation='replaceGraphicPng';$spec.beforePngSha256=$oldSha;$spec.pngBase64=$newEncoded
}
function Invoke-SmartQuery($Context,[string]$Sql,$Parameters){
    if($Sql -match 'FROM dbo.HmiTypeTable'){return $typeRows}
    if($Sql -match 'JOIN dbo.HmiScreenTable'){if($Sql -notmatch 'DATALENGTH\(s.ByteBlob\)' -or $Sql -notmatch 'DATALENGTH\(s.LayerBlob\)'){throw 'Screen read is unbounded'};return Copy-Data $script:screen}
    if($Sql -match 'JOIN dbo.HmiScreenItemTable'){if($Sql -notmatch 'DATALENGTH\(i.ByteBlob\)'){throw 'Control read is unbounded'};return Copy-Data $script:item}
    if($Sql -match 'JOIN dbo.HmiImageDataTable'){return Copy-Data $script:outer}
    if($Sql -match 'JOIN dbo.HmiInternalImageTable'){if($Sql -notmatch 'd.Image IS NULL' -or $Sql -notmatch 'DATALENGTH\(d.OleStream\)'){throw 'Image cache or stream read is unbounded'};return Copy-Data $script:inner}
    if($Sql -match 'FROM dbo.HmiBackReferenceTable'){return $script:backrefs}
    if($Sql -match 'WHERE ParentId=@id'){
        if($Parameters.id -eq $imageId){return [pscustomobject]@{ObjId=$internalId}}
        if($Parameters.id -eq $internalId){return $script:innerChildren};return $script:children
    }
    if($Sql -match 'FROM dbo.HmiBasicTable WHERE ObjId=@id'){return Copy-Data $script:folder}
    throw "Unexpected fixture query: $Sql"
}
function Get-SmartResourceConsumerAudit($Context,$TargetId){[pscustomobject]@{complete=$script:auditComplete;issues=@();consumers=$script:outerEdges;referenceEdges=@($script:outerEdges)+@($script:innerEdges)}}
function Invoke-SmartNative($Context,[string]$Operation,$Payload){
    if($Operation -ceq 'layerRead'){return [pscustomobject]@{decoded=$true;layers=$script:layers.ToArray()}}
    if($Operation -ceq 'controlRead'){return [pscustomobject]@{decoded=$true;objectReferences=@([pscustomobject]@{property='Picture';type=$typeNames[2];id=$imageId})}}
    if($Operation -cne 'resourceBatchRead'){throw 'Unexpected fixture native operation'}
    $packed=[Convert]::FromBase64String($Payload.items[0].oleStream);$inputStream=[IO.MemoryStream]::new($packed,$false);$gzip=[IO.Compression.GZipStream]::new($inputStream,[IO.Compression.CompressionMode]::Decompress);$expanded=[IO.MemoryStream]::new()
    try{$gzip.CopyTo($expanded);$bytes=$expanded.ToArray()}finally{$gzip.Dispose();$inputStream.Dispose();$expanded.Dispose()}
    $sha=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes));$isNew=$sha -cne $oldSha
    if($isNew -and $script:rejectNewDecode){return [pscustomobject]@{results=@([pscustomobject]@{key='patchPng';error='injected native decoder rejection'})}}
    $info=[pscustomobject]@{decoded=$true;complete=$true;format='png';compression='gzip';png_header_valid=$true;png_chunk_crc_valid=$true;png_chunk_order_policy_valid=$true;png_decoder_valid=$true;fullRasterDecodeVerified=$true;pngSha256=$sha;rasterSha256=$sha;width=$(if($isNew){$script:replacementWidth}else{24});height=24;pngColorType=$(if($isNew){6}else{2});pngBitDepth=8;hasAlphaChannel=$isNew;nonOpaquePixelCount=$(if($isNew){288}else{0});transparentPixelCount=$(if($isNew){144}else{0});minAlpha=$(if($isNew){0}else{255});maxAlpha=255}
    [pscustomobject]@{results=@([pscustomobject]@{key='patchPng';decoded=$info})}
}
function Invoke-SmartNonQuery($Context,[string]$Sql,$Parameters){
    if($Sql -notmatch '^UPDATE dbo.HmiInternalImageTable SET OleStream=@after' -or $Sql -notmatch 'Image IS NULL' -or $Sql -notmatch 'DATALENGTH\(OleStream\)=@length'){throw 'PNG mutation escaped its single-column exact preimage'}
    if($script:stale -or $script:inner.OleStream -cne [Convert]::ToBase64String($Parameters.before)){return 0}
    $script:inner.OleStream=[Convert]::ToBase64String($Parameters.after);$script:updates++;return 1
}
Reset-Fixture
$plan=New-SmartExactPatchPlan $context $spec
Check 'PNG plan has only the exact existing OleStream field and no writes' ($plan.Changes.Count -eq 1 -and $plan.Changes[0].Table -ceq 'dbo.HmiInternalImageTable' -and $plan.Changes[0].After.Count -eq 1 -and $script:updates -eq 0)
Invoke-SmartExactPatchPlan $context $plan
$readback=Test-SmartExactPatchReadback $context $plan
Check 'PNG exact mutation and raster/alpha readback pass the synthetic contract' ($script:updates -eq 1 -and $readback.all_passed -and $readback.png.transparentPixelCount -eq 144)
$cases=@(
    @('wrong PNG preimage hash',{$spec.beforePngSha256=('A'*64)},'Stored PNG SHA256'),
    @('different pixel dimensions',{$script:replacementWidth=25},'existing pixel dimensions'),
    @('corrupt native PNG',{$script:rejectNewDecode=$true},'Native PNG observation failed'),
    @('shared image consumer',{$script:outerEdges+=([pscustomobject]@{sourceId=[Guid]::NewGuid();targetId=$imageId;resolved=$true;provenance='native/controls';path='Picture'})},'resource is shared'),
    @('aliased internal image',{$script:innerEdges+=([pscustomobject]@{sourceId=[Guid]::NewGuid();targetId=$internalId;resolved=$true;provenance='imageLanguage';path='Language1'})},'Internal PNG has language aliases'),
    @('incomplete consumer observation',{$script:auditComplete=$false},'Complete declared resource-reference'),
    @('language image override',{$script:outer.Language31=$internalId},'32 language image handles'),
    @('nonnull cache',{$script:inner.Image=''},'Unsupported global embedded PNG'),
    @('external image path',{$script:outer.ImagePath='external.png'},'Unsupported global embedded PNG'),
    @('non-global resource device',{$script:outer.DeviceNumber=1},'Unsupported global embedded PNG'),
    @('wrong inner parent',{$script:inner.ParentId=$folderId},'Unsupported global embedded PNG'),
    @('unmapped root folder',{$script:folder.ObjTypeCode=99},'live mapped global Folder'),
    @('unknown control child',{$script:children=@([pscustomobject]@{ObjId=[Guid]::NewGuid()})},'cannot own events or dynamics'),
    @('unknown internal child',{$script:innerChildren=@([pscustomobject]@{ObjId=[Guid]::NewGuid()})},'cannot own further live objects'),
    @('extra backref',{$script:backrefs+=($script:backrefs[0])},'missing, shared or unknown BackReferences'),
    @('duplicate layer member',{$script:layers[2]=[string[]]@($controlId)},'exactly once'),
    @('wrong Picture typed ref',{$script:item.ForwardRefs=Ref 4 $imageId},'typed Picture reference'),
    @('ordinary-screen popup substitute',{$script:screen.ObjTypeCode=99},'ordinary numbered screen')
)
foreach($case in $cases){Reset-Fixture;& $case[1];Reject $case[0] {New-SmartExactPatchPlan $context $spec} $case[2];Check ($case[0]+' never mutates') ($script:updates -eq 0)}
Reset-Fixture;$spec.operation=$true
Reject 'Boolean operation cannot coerce into PNG operation' {Assert-SmartPngPatchSpec $spec} 'version 1 and operation'
Reset-Fixture;$spec.pngBase64=$newEncoded+' '
Reject 'Noncanonical Base64 is rejected' {Assert-SmartPngPatchSpec $spec} 'canonical Base64'
Reset-Fixture;$plan=New-SmartExactPatchPlan $context $spec;$plan.Changes[0].After.OleStream='AQID'
Reject 'Forged PNG plan cannot bypass native derivation' {Invoke-SmartExactPatchPlan $context $plan} 'differ from the current exact plan'
foreach($scope in @('layout',$null,$true)){
    Reset-Fixture;$plan=New-SmartExactPatchPlan $context $spec;$plan.Target.scope=$scope
    Reject 'Changed or removed PNG scope cannot fall through to layout audit' {Invoke-SmartExactPatchPlan $context $plan} 'target scope differs'
}
Reset-Fixture;$plan=New-SmartExactPatchPlan $context $spec;$context.Transaction=$null
Reject 'Public PNG invoke requires transaction' {Invoke-SmartExactPatchPlan $context $plan} 'runner-owned transaction'
Reject 'Private PNG update also requires transaction' {Invoke-SmartPngResourceUpdate $context $plan} 'runner-owned transaction';$context.Transaction=[object]::new()
Reset-Fixture;$plan=New-SmartExactPatchPlan $context $spec;$script:stale=$true
Reject 'Changed complete compressed preimage is rejected' {Invoke-SmartExactPatchPlan $context $plan} 'preimage changed'
[pscustomobject]@{passed=$true;assertion_count=$assertions.Count;assertions=$assertions.ToArray();sql_connected=$false;vendor_loaded=$false;scope='Synthetic PNG target/consumer/spec/transaction/plan guards; no actual PNG decoder or engineering software'}|ConvertTo-Json -Depth 6
