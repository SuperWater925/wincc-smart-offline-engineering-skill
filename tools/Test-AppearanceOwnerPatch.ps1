# SPDX-License-Identifier: MIT
# Isolated query/native fixtures only; never connects to SQL or loads vendor code.
$ErrorActionPreference = 'Stop'
$generator = Join-Path (Split-Path $PSScriptRoot -Parent) 'skills/wincc-smart-offline-engineering/assets/toolkit/source/offline-generator'
. (Join-Path $generator 'Database.ps1')
. (Join-Path $generator 'Install.ps1')
. (Join-Path $generator 'modules/Inventory.ps1')
. (Join-Path $generator 'modules/ExactPatch.ps1')
. (Join-Path $generator 'modules/StaticScreen.ps1')
$assertions = [Collections.Generic.List[string]]::new()
function Check([string]$Name,[bool]$Value) { if(-not $Value){throw $Name};$assertions.Add($Name) }
function Reject([string]$Name,[scriptblock]$Action,[string]$Expected) {
    $message=$null;try {& $Action | Out-Null}catch{$message=$_.Exception.Message}
    if(-not $message -or $message -notlike "*$Expected*"){throw "$Name expected '$Expected'; got '$message'"}
    $assertions.Add($Name)
}
function Copy-Row($Value) { ConvertFrom-Json (ConvertTo-Json -InputObject $Value -Depth 12) }
$screenId=[Guid]'00000001-0000-0000-0000-000000000001'
$controlId=[Guid]'00000002-0000-0000-0000-000000000002'
$dynamicId=[Guid]'00000003-0000-0000-0000-000000000003'
$tagId=[Guid]'00000004-0000-0000-0000-000000000004'
$entryId=[Guid]'00000005-0000-0000-0000-000000000005'
$connectionId=[Guid]'00000006-0000-0000-0000-000000000006'
$addressId=[Guid]'00000007-0000-0000-0000-000000000007'
$triggerId=[Guid]'00000008-0000-0000-0000-000000000008'
$backId=[Guid]'00000009-0000-0000-0000-000000000009'
$device='Siemens.Simatic.Hmi.Utah.Device.DeviceProxy_SLPV1ColorI06_V5021'
$appearance='Siemens.Simatic.Hmi.Utah.Dynamics.Appearance'
$typeNames=@('Siemens.Simatic.Hmi.Utah.GraphX.HmiScreen','Siemens.Simatic.Hmi.Utah.GraphX.HmiScreenItem','Siemens.Simatic.Hmi.Utah.Dynamics.HmiDynamic','Siemens.Simatic.Hmi.Utah.Tag.HmiTag','Siemens.Simatic.Hmi.Utah.Tag.HmiDataType','Siemens.Simatic.Hmi.Utah.Tag.HmiStructureEntry','Siemens.Simatic.Hmi.Utah.Communication.HmiConnection','Siemens.Simatic.Hmi.Utah.Communication.HmiAddress')
$typeRows=@(for($n=0;$n -lt $typeNames.Count;$n++){[pscustomobject]@{TypeCode=$n+1;TypeName=$typeNames[$n]}})
$spec=[ordered]@{version=1;operation='repairAppearanceOwnerRef';screenId=[string]$screenId;controlId=[string]$controlId;dynamicId=[string]$dynamicId;beforeForwardRefs=$null}
$context=[pscustomobject]@{Transaction=[object]::new();OutputDirectory=$null}
function Reset-Fixture {
    $script:updates=0;$script:stale=$false;$script:staticMode=$false
    $script:screen=[pscustomobject]@{ObjId=$screenId;ObjTypeCode=1;ObjName='Fixture';DeviceNumber=1;Number=1;ScreenDeviceType=$device;ByteBlob='AQID';LayerBlob='AQID';ParentId=$entryId;ObjParentTypeCode=6;ContainerId=$null;ContainerType=$null}
    $script:item=[pscustomobject]@{ObjId=$controlId;ObjTypeCode=2;ParentId=$screenId;ObjParentTypeCode=1;ContainerId=$screenId;ContainerType=1;DeviceNumber=1;ForwardRefs=$null;HmiSubType='Rectangle';Layer=0;ByteBlob='AQID'}
    $script:dynamic=[pscustomobject]@{ObjId=$dynamicId;ObjTypeCode=3;ObjParentTypeCode=2;ContainerId=$screenId;ContainerType=1;DeviceNumber=1;ForwardRefs=$null;DynamicType=1;HmiSubType=$appearance;ScriptHmiObjectId=$null;InputHmiObjectType=$null;InputHmiObjectId=$null;OutputHmiObjectType=$null;OutputHmiObjectId=$null;ByteBlob='AQID'}
    $script:tag=[pscustomobject]@{ObjTypeCode=4;DeviceNumber=1;ConnectionId=$connectionId;AddressId=$addressId;StructureEntryId=$null;DataTypeId=$entryId;DataTypeType=5;ArrayCount=1;IsArray=$false;IsArrayElement=$false;IsStructure=$false;IsStructureElement=$false;UseMultiplexing=$false;LinearScaling=$false;DataTypeCode=5;AsId='SIMATIC S7 Classic';AsTypeId='Bool';IsSigned=$false;ByteCount=0;BitCount=1;InternalDataType=1;DataTypeArrayCount=1}
    $script:trigger=[pscustomobject]@{id=$triggerId;tag=[pscustomobject]@{id=$tagId;type=$typeNames[3]};cycle=[pscustomobject]@{id=[Guid]::Empty;type=$null}}
    $script:native=[pscustomobject]@{decoded=$true;hmiSubType=$appearance;dynamicState='Enabled';parentProperties=@('Flashing','AnimationBackColorAttribute','AnimationForeColorAttribute');appearance=[pscustomobject]@{auditedBitShape=$true};triggers=@($script:trigger)}
    $script:layers=[Collections.Generic.List[object]]::new();foreach($n in 0..32){$script:layers.Add([string[]]@())};$script:layers[1]=[string[]]@($controlId)
    $script:children=@($script:dynamic);$script:entryRows=@([pscustomobject]@{ObjId=$entryId});$script:connectionRows=@([pscustomobject]@{Id=$connectionId});$script:addressRows=@([pscustomobject]@{Id=$addressId;Address='M0.0';DataType='Bool'})
    $script:ownerBackRefs=@();$script:backRefs=@([pscustomobject]@{BackRefId=$backId;ObjSource=$tagId;ObjDest=$dynamicId;ObjDestTypeCode=3})
    $script:objectRefs=@();$script:nativeKey='ownerRepairAppearance'
    $spec.beforeForwardRefs=$null
}
function Invoke-SmartQuery($Context,[string]$Sql,$Parameters) {
    if($Sql -match 'WHERE TypeName=@name'){return [pscustomobject]@{TypeCode=1}}
    if($Sql -match 'FROM dbo.HmiTypeTable'){return $typeRows}
    if($Sql -match 'JOIN dbo.HmiScreenTable'){return Copy-Row $script:screen}
    if($Sql -match 'JOIN dbo.HmiScreenItemTable'){return Copy-Row $script:item}
    if($Sql -match 'JOIN dbo.HmiTagTable'){return Copy-Row $script:tag}
    if($Sql -match 'FROM dbo.HmiConnectionTable'){return $script:connectionRows}
    if($Sql -match 'FROM dbo.HmiAddressTable'){return $script:addressRows}
    if($Sql -match 'HmiBackReferenceTable'){
        if($Parameters.id -eq $controlId){return $script:ownerBackRefs};return $script:backRefs
    }
    if($Sql -match 'WHERE b.ParentId=@id' -or $Sql -match 'WHERE b.ParentId=@owner'){return $script:children}
    if($Sql -match 'FROM dbo.HmiBasicTable WHERE ObjId=@id'){
        if($script:staticMode){return [pscustomobject]@{ObjTypeCode=6}};return $script:entryRows
    }
    throw "Unexpected fixture SQL: $Sql"
}
function Invoke-SmartNative($Context,[string]$Operation,$Payload) {
    switch($Operation){
        layerRead {return [pscustomobject]@{decoded=$true;layers=$script:layers.ToArray()}}
        controlRead {return [pscustomobject]@{decoded=$true;objectReferences=$script:objectRefs}}
        screenBuild {return [pscustomobject]@{semanticRoundtripEqual=$true;screenWidth=800;screenHeight=480}}
        inventoryBatchRead {return [pscustomobject]@{results=@([pscustomobject]@{key=$script:nativeKey;decoded=(Copy-Row $script:native)})}}
        default {throw "Unexpected fixture native operation: $Operation"}
    }
}
function Invoke-SmartNonQuery($Context,[string]$Sql,$Parameters) {
    if($Sql -notmatch '^UPDATE dbo.HmiBasicTable SET ForwardRefs=@newBytes' -or $Sql -notmatch 'DATALENGTH\(ForwardRefs\)=@oldLength' -or $Sql -notmatch 'ForwardRefs IS NULL'){throw 'Mutation escaped the exact owner column/preimage contract'}
    if($script:stale){return 0}
    if(($null -eq $script:item.ForwardRefs) -ne $Parameters.oldIsNull -or [Convert]::ToBase64String($Parameters.oldBytes) -cne [string]$script:item.ForwardRefs){return 0}
    $script:item.ForwardRefs=[Convert]::ToBase64String($Parameters.newBytes);$script:updates++;return 1
}
Reset-Fixture
$plan=New-SmartExactPatchPlan $context $spec
Check 'S7 scalar Bool produces only one complete owner ForwardRefs change' ($plan.Changes.Count -eq 1 -and $plan.Changes[0].Table -ceq 'dbo.HmiBasicTable' -and $plan.Changes[0].After.Count -eq 1 -and $script:updates -eq 0)
Invoke-SmartExactPatchPlan $context $plan
$readback=Test-SmartExactPatchReadback $context $plan
Check 'Exact owner mutation and native readback preserve dependencies' ($script:updates -eq 1 -and $readback.all_passed -and $readback.observed.tagId -eq $tagId)
Reset-Fixture;$script:tag.IsStructureElement=$true;$script:tag.StructureEntryId=$entryId
$leaf=New-SmartExactPatchPlan $context $spec
Check 'Existing external scalar Bool structure leaf is permitted' ($leaf.Target.tagBefore.IsStructureElement -and $leaf.Target.tagBefore.IsStructure -eq $false)
Reset-Fixture;$script:tag.AsId='Internal';$script:tag.ConnectionId=$null;$script:tag.AddressId=$null
Check 'Existing internal scalar Bool is permitted' ($null -ne (New-SmartExactPatchPlan $context $spec))
Reset-Fixture;$script:item.ForwardRefs='';$spec.beforeForwardRefs=''
$empty=New-SmartExactPatchPlan $context $spec;Invoke-SmartExactPatchPlan $context $empty
Check 'Empty binary and null owner preimages remain distinct' ($script:updates -eq 1)
$cases=@(
    @('array tag',{ $script:tag.IsArray=$true },'scalar native Bool'),
    @('array element',{ $script:tag.IsArrayElement=$true },'scalar native Bool'),
    @('structure aggregate',{ $script:tag.IsStructure=$true },'scalar native Bool'),
    @('multiplexing',{ $script:tag.UseMultiplexing=$true },'scalar native Bool'),
    @('scaling',{ $script:tag.LinearScaling=$true },'scalar native Bool'),
    @('signed value',{ $script:tag.IsSigned=$true },'scalar native Bool'),
    @('wrong datatype',{ $script:tag.AsTypeId='Byte' },'scalar native Bool'),
    @('wrong datatype code',{ $script:tag.DataTypeCode=99 },'scalar native Bool'),
    @('wrong device',{ $script:tag.DeviceNumber=2 },'scalar native Bool'),
    @('missing structure entry',{ $script:tag.IsStructureElement=$true },'typed structure-entry'),
    @('unresolved structure entry',{ $script:tag.IsStructureElement=$true;$script:tag.StructureEntryId=$entryId;$script:entryRows=@() },'cannot be resolved'),
    @('extraneous structure entry',{ $script:tag.StructureEntryId=$entryId },'unexpected structure entry'),
    @('internal structure leaf',{ $script:tag.AsId='Internal';$script:tag.ConnectionId=$null;$script:tag.AddressId=$null;$script:tag.IsStructureElement=$true },'unexpected connection, address, or structure'),
    @('unreviewed driver',{ $script:tag.AsId='Other' },'outside the audited'),
    @('missing external connection',{ $script:connectionRows=@() },'unique live same-device'),
    @('wrong external address type',{ $script:addressRows[0].DataType='Byte' },'unique live same-device'),
    @('two triggers',{ $script:native.triggers=@($script:trigger,$script:trigger) },'two-row, no-cycle Bool'),
    @('cycle-bound trigger',{ $script:trigger.cycle.id=$entryId },'two-row, no-cycle Bool'),
    @('wrong native key',{ $script:nativeKey='wrong' },'requested record'),
    @('wrong native appearance shape',{ $script:native.appearance.auditedBitShape=$false },'two-row, no-cycle Bool'),
    @('duplicate child',{ $script:children=@($script:dynamic,$script:dynamic) },'own only'),
    @('unrelated owner backref',{ $script:ownerBackRefs=$script:backRefs },'other back-references'),
    @('missing typed tag backref',{ $script:backRefs=@() },'sole exact'),
    @('same-slot duplicate',{ $script:layers[1]=[string[]]@($controlId,$controlId) },'exactly once'),
    @('cross-slot duplicate',{ $script:layers[2]=[string[]]@($controlId) },'exactly once'),
    @('popup type masquerading as numbered screen',{ $script:screen.ObjTypeCode=99 },'ordinary Screen type')
)
foreach($case in $cases){Reset-Fixture;& $case[1];Reject $case[0] {New-SmartExactPatchPlan $context $spec} $case[2]}
Reset-Fixture;$script:item.ForwardRefs=[Convert]::ToBase64String([BitConverter]::GetBytes([int]3)+$dynamicId.ToByteArray());$spec.beforeForwardRefs=$script:item.ForwardRefs
Reject 'Existing target typed ref is rejected' {New-SmartExactPatchPlan $context $spec} 'already present'
Reset-Fixture;$spec.beforeForwardRefs=''
Reject 'Null versus empty preimage mismatch is rejected' {New-SmartExactPatchPlan $context $spec} 'complete expected preimage'
Reset-Fixture;$plan=New-SmartExactPatchPlan $context $spec;$context.Transaction=$null
Reject 'Mutation requires runner transaction' {Invoke-SmartExactPatchPlan $context $plan} 'runner-owned transaction';$context.Transaction=[object]::new()
Reset-Fixture;$plan=New-SmartExactPatchPlan $context $spec;$plan.Changes[0].After.ForwardRefs='AQID'
Reject 'Forged owner change plan is rejected' {Invoke-SmartExactPatchPlan $context $plan} 'differ from the current exact plan'
Reset-Fixture;$plan=New-SmartExactPatchPlan $context $spec;$script:stale=$true
Reject 'Concurrent preimage loss is rejected' {Invoke-SmartExactPatchPlan $context $plan} 'preimage changed'
foreach($kind in @('rectangle','text')){
    Reset-Fixture;$script:staticMode=$true;$script:item.HmiSubType=if($kind -eq 'text'){'TextField'}else{'Rectangle'}
    $staticSpec=[pscustomobject]@{name='New';deviceNumber=1;templateScreenId=[string]$screenId;controls=@([pscustomobject]@{kind=$kind;name='Child';x=0;y=0;width=10;height=10;layer=0;templateId=[string]$controlId;text='x'})}
    Reject "Static $kind seed with owned dynamic and empty ForwardRefs is rejected" {Add-StaticScreen $context $staticSpec -PrepareOnly} 'no owned events or dynamics'
}
[pscustomobject]@{passed=$true;assertion_count=$assertions.Count;assertions=$assertions.ToArray();sql_connected=$false;vendor_loaded=$false;scope='Synthetic owner repair and static-template negative contracts only'} | ConvertTo-Json -Depth 5
