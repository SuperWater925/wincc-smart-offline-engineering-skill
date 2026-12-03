# SPDX-License-Identifier: MIT
function New-SmartInteractiveRecordParameters {
    param($Template,[Guid]$Id,$Name,[Guid]$ParentId,[int]$ParentType,[byte]$DeviceNumber,$ContainerId,$ContainerType)
    $parameters=New-SmartStaticBasicParameters $Template $Id $Name $ParentId $ParentType $DeviceNumber $ContainerId $ContainerType
    foreach($property in $Template.PSObject.Properties){
        if($property.Name -in @('Id','TagId','FkColSessionId')){continue}
        $key=$property.Name.Substring(0,1).ToLowerInvariant()+$property.Name.Substring(1)
        if(-not $parameters.Contains($key)){$parameters[$key]=$property.Value}
    }
    return $parameters
}

function New-SmartPackedReferences {
    param([int]$TypeCode,[Guid[]]$Ids)
    $result=New-Object byte[] (20*$Ids.Count)
    foreach($index in 0..($Ids.Count-1)){
        [BitConverter]::GetBytes($TypeCode).CopyTo($result,20*$index)
        $Ids[$index].ToByteArray().CopyTo($result,20*$index+4)
    }
    return ,$result
}

function Add-InteractiveControls {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Context,[Parameter(Mandatory)]$StaticPlan,[Parameter(Mandatory)]$ScreenSpec,[switch]$PrepareOnly)
    if(-not $Context.Transaction){throw 'Interactive generation requires the generator-owned transaction'}
    if(Get-Command Assert-SmartScreenSpecification -ErrorAction SilentlyContinue){Assert-SmartScreenSpecification $ScreenSpec -RequireTargetTemplates}
    $tagSpecs=@($ScreenSpec.tags)
    $buttonSpecs=@($ScreenSpec.controls | Where-Object {$_.kind -eq 'button'})
    $ioSpecs=@($ScreenSpec.controls | Where-Object {$_.kind -eq 'io'})
    if($tagSpecs.Count -ne 1 -or $buttonSpecs.Count -ne 1 -or $ioSpecs.Count -ne 1){throw 'The representative page requires one internal tag, one button and one IO field'}
    $tagSpec=$tagSpecs[0];$buttonSpec=$buttonSpecs[0];$ioSpec=$ioSpecs[0]
    if($tagSpec.type -ne 'Int32' -or $tagSpec.initialValue -ne 0 -or [string]::IsNullOrWhiteSpace($tagSpec.name) -or ([string]$tagSpec.name).Length -gt 150){throw 'Only one newly named internal Int32 tag with initial value 0 is supported'}
    if($buttonSpec.onPress.action -ne 'SetValue' -or $buttonSpec.onPress.value -ne 1 -or $buttonSpec.onPress.tag -ne $tagSpec.name -or $ioSpec.tag -ne $tagSpec.name){throw 'Button Press SetValue=1 and IO must target the same new internal tag'}
    $screenId=[Guid]$StaticPlan.ScreenId;$screenType=[int]$StaticPlan.ScreenParameters.objTypeCode;$device=[byte]$StaticPlan.DeviceNumber
    $screenRead=Invoke-SmartNative -Context $Context -Operation screenRead -Payload @{byteBlob=[Convert]::ToBase64String([byte[]]$StaticPlan.ScreenParameters.byteBlob)}
    if(-not $screenRead.decoded -or -not $screenRead.screenWidth -or -not $screenRead.screenHeight){throw 'Actual native screen dimensions are required'}
    $templates=New-Object 'Collections.Generic.List[object]'
    foreach($spec in @($buttonSpec,$ioSpec)){
        if([string]::IsNullOrWhiteSpace($spec.name) -or ([string]$spec.name).Length -gt 150 -or @($StaticPlan.Objects | Where-Object {$_.Name -eq $spec.name}).Count){throw 'Interactive object names must be unique and nonempty'}
        foreach($field in @('x','y','width','height')){if($null -eq $spec.$field -or [string]$spec.$field -notmatch '^\d+$'){throw 'Interactive layout requires nonnegative integer coordinates/sizes'}}
        $layer=if($null -ne $spec.layer){[int]$spec.layer}else{1}
        if([int]$spec.width -lt 1 -or [int]$spec.height -lt 1 -or $layer -lt 0 -or $layer -gt 31){throw 'Interactive size/layer is invalid'}
        if([long]$spec.x+[long]$spec.width -gt $screenRead.screenWidth -or [long]$spec.y+[long]$spec.height -gt $screenRead.screenHeight){throw 'Interactive control exceeds actual native screen bounds'}
        $subtype=if($spec.kind -eq 'button'){'Button'}else{'IOField'}
        $filter=' AND b.ObjId=@template'
        $params=@{device=$device;subtype=$subtype;template=[Guid]$spec.templateId}
        $found=@(Invoke-SmartQuery -Context $Context -Sql ('SELECT b.*,i.* FROM dbo.HmiBasicTable b JOIN dbo.HmiScreenItemTable i ON i.Id=b.ObjId AND i.FkColSessionId=b.SessionId WHERE b.SessionId=-1 AND b.DeviceNumber=@device AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0 AND i.HmiSubType=@subtype'+$filter+';') -Parameters $params)
        if($found.Count -ne 1){throw "The audited $subtype GUI/native template is missing"}
        if($spec.kind -eq 'button' -and $found[0].ForwardRefs){throw 'Visible button sample must have no existing events/dynamics'}
        $templates.Add([pscustomobject]@{Spec=$spec;Row=$found[0];Id=[Guid]::NewGuid();Layer=$layer})
    }
    if($buttonSpec.name -eq $ioSpec.name){throw 'Button and IO names must differ'}
    $tagTemplate=@(Invoke-SmartQuery -Context $Context -Sql 'SELECT TOP (1) b.*,t.* FROM dbo.HmiBasicTable b JOIN dbo.HmiTagTable t ON t.TagId=b.ObjId AND t.FkColSessionId=b.SessionId WHERE b.SessionId=-1 AND b.DeviceNumber=@device AND b.Prototype=0 AND b.Deleted=0 AND t.ConnectionId IS NULL ORDER BY b.ObjId;' -Parameters @{device=$device})
    if($tagTemplate.Count -ne 1){throw 'A real internal tag template is required'}
    $tagTemplate=$tagTemplate[0]
    $type=@(Invoke-SmartQuery -Context $Context -Sql 'SELECT b.ObjTypeCode,d.* FROM dbo.HmiBasicTable b JOIN dbo.HmiDataTypeTable d ON d.Id=b.ObjId AND d.FkColSessionId=b.SessionId WHERE b.SessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND d.AsId=@internal AND d.AsTypeId=@long AND d.IsSigned=1 AND d.ByteCount=4 AND d.BitCount=32;' -Parameters @{internal='Internal';long='Long'})
    if($type.Count -ne 1){throw 'The real signed internal 32-bit Long datatype is missing'}
    $type=$type[0]
    $duplicates=@(Invoke-SmartQuery -Context $Context -Sql 'SELECT ObjId FROM dbo.HmiBasicTable WHERE ObjName=@name AND ObjTypeCode=@type AND DeviceNumber=@device AND SessionId=-1 AND Deleted=0;' -Parameters @{name=[string]$tagSpec.name;type=[int]$tagTemplate.ObjTypeCode;device=$device})
    if($duplicates.Count){throw 'Internal test tag name already exists; source tags are never reused or overwritten'}
    $tagId=[Guid]::NewGuid()
    $tagParameters=New-SmartInteractiveRecordParameters $tagTemplate $tagId ([string]$tagSpec.name) ([Guid]$tagTemplate.ParentId) ([int]$tagTemplate.ObjParentTypeCode) $device $null $null
    $tagParameters.dataTypeType=[int]$type.ObjTypeCode;$tagParameters.dataTypeId=[Guid]$type.Id;$tagParameters.startValue='0';$tagParameters.length=4;$tagParameters.areaPointerValid=$false;$tagParameters.arrayCount=1
    $tagParameters.comment='Offline generated internal test value'
    foreach($key in @('connectionId','addressId','symbolType','symbolId','displayNameId','limitLowType','limitLowId','limitLowHighType','limitLowHighId','limitHighLowType','limitHighLowId','limitHighType','limitHighId','limitLowMessageHandleId','limitLowHighMessageHandleId','limitHighLowMessageHandleId','limitHighMessageHandleId','multiplexIndexId','multiplexArrayId','multiplexTagsId','structureEntryId','dataLogId')){$tagParameters[$key]=$null}
    foreach($key in @('limitLowMessage','limitLowHighMessage','limitHighLowMessage','limitHighMessage','useMultiplexing','isArray','isArrayElement','isStructure','isStructureElement','linearScaling')){$tagParameters[$key]=$false}
    $records=New-Object 'Collections.Generic.List[object]';$objects=New-Object 'Collections.Generic.List[object]';$texts=New-Object 'Collections.Generic.List[object]';$references=New-Object 'Collections.Generic.List[object]'
    function Add-Record([string]$procedure,$parameters,[string]$kind){$records.Add([pscustomobject]@{Procedure=$procedure;Parameters=$parameters;Kind=$kind;Id=[Guid]$parameters.objId})}
    function Add-Reference([Guid]$source,[Guid]$destination,[int]$destinationType){$references.Add([pscustomobject]@{BackRefId=[Guid]::NewGuid();ObjSource=$source;ObjDest=$destination;ObjDestTypeCode=$destinationType;Deleted=$false})}
    Add-Record 'dbo.spInsertTag' $tagParameters 'internal_tag'
    Add-Reference ([Guid]$type.Id) $tagId ([int]$tagTemplate.ObjTypeCode)
    if($tagParameters.acquisitionCycleId){Add-Reference ([Guid]$tagParameters.acquisitionCycleId) $tagId ([int]$tagTemplate.ObjTypeCode)}
    $languages=@(Invoke-SmartQuery -Context $Context -Sql 'SELECT b.ObjName AS name,l.LanguageNumber AS number FROM dbo.HmiBasicTable b JOIN dbo.HmiProjectLanguageTable l ON l.Id=b.ObjId AND l.FkColSessionId=b.SessionId WHERE b.SessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND l.LanguageNumber>=0 ORDER BY l.LanguageNumber;')
    if($languages.Count -ne 1){throw 'Representative text supports one real project language'}
    $languageSlots=@($languages | ForEach-Object {[pscustomobject]@{name=[string]$_.name;number=[int]$_.number}})
    foreach($item in $templates){
        $spec=$item.Spec;$row=$item.Row;$ownerId=[Guid]$item.Id
        $isButton=$spec.kind -eq 'button'
        $original=Invoke-SmartNative -Context $Context -Operation $(if($isButton){'buttonRead'}else{'ioRead'}) -Payload @{byteBlob=$row.ByteBlob}
        $style=Invoke-SmartNative -Context $Context -Operation $(if($isButton){'buttonStyleRead'}else{'ioStyleRead'}) -Payload @{byteBlob=$row.ByteBlob}
        Write-SmartJson (Join-Path $Context.OutputDirectory ("template_style_$($row.ObjId).json")) $style
        if($style.supported -ne $true){throw "Unsupported $($spec.kind) template native style; inspect the template_style report"}
        $roles=if($isButton){@('TextOff','TextOn')}else{@('LowerLimitViolationErrorMessage','UpperLimitViolationErrorMessage')}
        $newIds=New-Object 'Collections.Generic.List[Guid]'
        foreach($role in $roles){
            $roleRefs=@($original.objectReferences | Where-Object {$_.property -eq $role})
            if($roleRefs.Count -ne 1){throw 'Native owned text reference missing from control template'}
            $sourceText=@(Invoke-SmartQuery -Context $Context -Sql 'SELECT b.*,t.* FROM dbo.HmiBasicTable b JOIN dbo.HmiTextTable t ON t.Id=b.ObjId AND t.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.ParentId=@owner AND b.SessionId=-1 AND b.Deleted=0;' -Parameters @{id=[Guid]$roleRefs[0].id;owner=[Guid]$row.ObjId})
            if($sourceText.Count -ne 1){throw 'Native control text ownership is inconsistent'}
            $sourceText=$sourceText[0];$textId=[Guid]::NewGuid();$newIds.Add($textId)
            $p=New-SmartInteractiveRecordParameters $sourceText $textId $null $ownerId ([int]$row.ObjTypeCode) $device $screenId $screenType
            $p.objName=$null
            if($isButton){
                if($null -eq $spec.text -or -not $sourceText.IsFormattedText){throw 'Visible button requires plain label text and formatted source text'}
                $plainTexts=@{};$plainTexts[$languageSlots[0].name]=[string]$spec.text
                $built=Invoke-SmartNative -Context $Context -Operation textBuild -Payload @{languageSlots=$languageSlots;texts=$plainTexts}
                if(-not $built.NativeRoundtripEqual){throw 'Native button label roundtrip failed'}
                foreach($n in 0..3){$p['hashcode'+$n]=[int]$built.Hashcodes[$n]}
                foreach($n in 0..31){$p['language'+$n]=$built.LanguageColumns.('Language'+$n)}
                $p.textHashtable=ConvertTo-SmartStaticBytes $built.TextHashtable;$p.miscellaneousHashtable=ConvertTo-SmartStaticBytes $built.MiscellaneousHashtable
            }else{
                if($sourceText.IsFormattedText -or $sourceText.Language0){throw 'Use the audited IO template with empty plain error texts'}
                $p.textHashtable=ConvertTo-SmartStaticBytes $sourceText.TextHashtable;$p.miscellaneousHashtable=ConvertTo-SmartStaticBytes $sourceText.MiscellaneousHashtable
            }
            Add-Record 'dbo.spInsertText' $p 'control_text'
            $texts.Add([pscustomobject]@{Id=$textId;OwnerId=$ownerId;Role=$role;PlainText=$(if($isButton){[string]$spec.text}else{$null});Parameters=$p})
        }
        $nativePayload=@{templateBlob=$row.ByteBlob}
        if($isButton){$nativePayload.textOffId=$newIds[0];$nativePayload.textOnId=$newIds[1]}else{$nativePayload.lowerErrorTextId=$newIds[0];$nativePayload.upperErrorTextId=$newIds[1]}
        $builtControl=Invoke-SmartNative -Context $Context -Operation $(if($isButton){'buttonBuild'}else{'ioBuild'}) -Payload $nativePayload
        if(-not $builtControl.semanticRoundtripEqual){throw 'Native interactive control roundtrip failed'}
        $font=@($builtControl.objectReferences | Where-Object {$_.property -eq 'Font'})
        if($font.Count -ne 1){throw 'Shared interactive font missing'}
        $fontAudit=Get-SmartAuditedFont -Context $Context -FontId ([Guid]$font[0].id) -LanguageSlot $languageSlots[0]
        Add-Reference ([Guid]$font[0].id) $ownerId ([int]$row.ObjTypeCode)
        $dynamicId=[Guid]::NewGuid()
        $p=New-SmartStaticBasicParameters $row $ownerId ([string]$spec.name) $screenId $screenType $device $screenId $screenType
        $p.hmiSubType=$row.HmiSubType;$p.layer=$item.Layer;$p.locationX=[int]$spec.x;$p.locationY=[int]$spec.y;$p.sizeX=[int]$spec.width;$p.sizeY=[int]$spec.height;$p.byteBlob=ConvertTo-SmartStaticBytes $builtControl.byteBlob
        $objects.Add([pscustomobject]@{Id=$ownerId;Name=[string]$spec.name;Kind=[string]$spec.kind;Layer=$item.Layer;DynamicId=$dynamicId;TextIds=$newIds.ToArray();Parameters=$p;Native=$builtControl;StyleAudit=$style;FontAudit=$fontAudit})
        if(-not $isButton){
            $dyn=@(Invoke-SmartQuery -Context $Context -Sql 'SELECT b.*,d.* FROM dbo.HmiBasicTable b JOIN dbo.HmiDynamicTable d ON d.Id=b.ObjId AND d.FkColSessionId=b.SessionId WHERE b.ParentId=@owner AND b.SessionId=-1 AND d.HmiSubType=@subtype AND b.Deleted=0 AND b.Destroyed=0;' -Parameters @{owner=[Guid]$row.ObjId;subtype='Siemens.Simatic.Hmi.Utah.Dynamics.PropertyTag'})
            if($dyn.Count -ne 1){throw 'Audited IO PropertyTag template is missing'}
            $dyn=$dyn[0]
            $binding=Invoke-SmartNative -Context $Context -Operation propertyTagBuild -Payload @{templateBlob=$dyn.ByteBlob;tagId=$tagId;dynamicId=$dynamicId}
            if(-not $binding.NativeRoundtripEqual){throw 'Native new internal tag binding failed'}
            $dp=New-SmartInteractiveRecordParameters $dyn $dynamicId 'PropertyTag' $ownerId ([int]$row.ObjTypeCode) $device $screenId $screenType
            $dp.byteBlob=ConvertTo-SmartStaticBytes $binding.ByteBlob;$dp.scriptHmiObjectId=$null;$dp.inputHmiObjectType=$null;$dp.inputHmiObjectId=$null;$dp.outputHmiObjectType=$null;$dp.outputHmiObjectId=$null
            $p.forwardRefs=ConvertTo-SmartStaticBytes $binding.OwnerForwardRefs
            Add-Record 'dbo.spInsertDynamic' $dp 'io_property_tag';Add-Reference $tagId $dynamicId ([int]$dyn.ObjTypeCode)
        }
    }
    $button=@($objects | Where-Object {$_.Kind -eq 'button'})[0]
    $entryTemplates=@(Invoke-SmartQuery -Context $Context -Sql 'SELECT b.*,e.* FROM dbo.HmiBasicTable b JOIN dbo.HmiFunctionListEntryTable e ON e.Id=b.ObjId AND e.FkColSessionId=b.SessionId WHERE b.SessionId=-1 AND b.Deleted=0 AND b.ObjId=@entry;' -Parameters @{entry=[Guid]$ScreenSpec.setValueEntryTemplateId})
    $entry=Assert-SmartSetValueEntryTemplate -Rows $entryTemplates
    $lists=@(Invoke-SmartQuery -Context $Context -Sql 'SELECT b.*,f.* FROM dbo.HmiBasicTable b JOIN dbo.HmiFunctionListTable f ON f.Id=b.ObjId AND f.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1;' -Parameters @{id=[Guid]$entry.ParentId})
    if($lists.Count -ne 1){throw 'Audited SetValue function list is missing'}
    $list=$lists[0]
    $events=@(Invoke-SmartQuery -Context $Context -Sql 'SELECT b.*,d.* FROM dbo.HmiBasicTable b JOIN dbo.HmiDynamicTable d ON d.Id=b.ObjId AND d.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND d.HmiSubType=@subtype;' -Parameters @{id=[Guid]$list.ParentId;subtype='Siemens.Simatic.Hmi.Utah.Dynamics.EventScript'})
    if($events.Count -ne 1){throw 'Audited button EventScript template is missing'}
    $event=$events[0];$listId=[Guid]::NewGuid();$entryId=[Guid]::NewGuid();$blankId=[Guid]::NewGuid();$tagParameterId=[Guid]::NewGuid();$valueParameterId=[Guid]::NewGuid()
    $blanks=@(Invoke-SmartQuery -Context $Context -Sql 'SELECT TOP (1) b.*,e.* FROM dbo.HmiBasicTable b JOIN dbo.HmiFunctionListEntryTable e ON e.Id=b.ObjId AND e.FkColSessionId=b.SessionId WHERE b.ParentId=@list AND b.SessionId=-1 AND b.Deleted=0 AND e.FunctionId IS NULL ORDER BY e.Position;' -Parameters @{list=[Guid]$list.ObjId})
    if($blanks.Count -ne 1){throw 'Audited empty function editor slot is missing'}
    $sourceParameters=@(Invoke-SmartQuery -Context $Context -Sql 'SELECT b.*,p.* FROM dbo.HmiBasicTable b JOIN dbo.HmiParameterInstanceTable p ON p.Id=b.ObjId AND p.FkColSessionId=b.SessionId WHERE b.ParentId=@entry AND b.SessionId=-1 AND b.Deleted=0 ORDER BY p.Position;' -Parameters @{entry=[Guid]$entry.ObjId})
    if($sourceParameters.Count -ne 2 -or $sourceParameters[0].Position -ne 0 -or $sourceParameters[1].Position -ne 1){throw 'SetValue must have the two audited parameters'}
    $nativeEvent=Invoke-SmartNative -Context $Context -Operation eventBuild -Payload @{templateBlob=$event.ByteBlob}
    $ep=New-SmartInteractiveRecordParameters $event ([Guid]$button.DynamicId) 'EventScript' ([Guid]$button.Id) ([int]$button.Parameters.objTypeCode) $device $screenId $screenType
    $ep.byteBlob=ConvertTo-SmartStaticBytes $nativeEvent.byteBlob;$ep.scriptHmiObjectId=$listId;$ep.inputHmiObjectType=$null;$ep.inputHmiObjectId=$null;$ep.outputHmiObjectType=$null;$ep.outputHmiObjectId=$null
    $button.Parameters.forwardRefs=New-SmartPackedReferences ([int]$event.ObjTypeCode) @([Guid]$button.DynamicId)
    Add-Record 'dbo.spInsertDynamic' $ep 'press_event'
    $lp=New-SmartInteractiveRecordParameters $list $listId 'HmiFunctionList' ([Guid]$button.DynamicId) ([int]$event.ObjTypeCode) $device $screenId $screenType
    $lp.forwardRefs=New-SmartPackedReferences ([int]$entry.ObjTypeCode) @($entryId,$blankId);$lp.hmiFunctionNumber=$null
    Add-Record 'dbo.spInsertMetaForFunctionList' $lp 'function_list'
    $fp=New-SmartInteractiveRecordParameters $entry $entryId 'HmiFunctionListEntry' $listId ([int]$list.ObjTypeCode) $device $screenId $screenType
    $fp.position=0;$fp.forwardRefs=New-SmartPackedReferences ([int]$sourceParameters[0].ObjTypeCode) @($tagParameterId,$valueParameterId)
    Add-Record 'dbo.spInsertFunctionListEntry' $fp 'setvalue_entry';Add-Reference ([Guid]$entry.FunctionId) $entryId ([int]$entry.ObjTypeCode)
    $blank=New-SmartInteractiveRecordParameters $blanks[0] $blankId 'HmiFunctionListEntry' $listId ([int]$list.ObjTypeCode) $device $screenId $screenType
    $blank.position=1;$blank.functionId=$null;$blank.functionType=$null;$blank.forwardRefs=$null
    Add-Record 'dbo.spInsertFunctionListEntry' $blank 'empty_editor_slot'
    $tp=New-SmartInteractiveRecordParameters $sourceParameters[0] $tagParameterId 'HmiParameterInstance' $entryId ([int]$entry.ObjTypeCode) $device $screenId $screenType
    $tp.hmiObjectValueType=[int]$tagTemplate.ObjTypeCode;$tp.hmiObjectValueId=$tagId;$tp.nativeValueByteBlob=$null;$tp.position=0;$tp.isFromSelection=$false
    Add-Record 'dbo.spInsertParameterInstance' $tp 'setvalue_target';Add-Reference $tagId $tagParameterId ([int]$sourceParameters[0].ObjTypeCode)
    $constant=Invoke-SmartNative -Context $Context -Operation parameterBuild -Payload @{value=1}
    $vp=New-SmartInteractiveRecordParameters $sourceParameters[1] $valueParameterId 'HmiParameterInstance' $entryId ([int]$entry.ObjTypeCode) $device $screenId $screenType
    $vp.hmiObjectValueType=$null;$vp.hmiObjectValueId=$null;$vp.nativeValueByteBlob=ConvertTo-SmartStaticBytes $constant.byteBlob;$vp.position=1;$vp.isFromSelection=$false
    Add-Record 'dbo.spInsertParameterInstance' $vp 'setvalue_one'
    foreach($obj in $objects){Add-Record 'dbo.spInsertScreenItem' $obj.Parameters 'interactive_control'}
    $layerLists=New-Object 'Collections.Generic.List[object]'
    foreach($index in 0..32){$listForLayer=New-Object 'Collections.Generic.List[Guid]';foreach($id in @($StaticPlan.LayerGuids[$index])){$listForLayer.Add([Guid]$id)};$layerLists.Add($listForLayer)}
    foreach($obj in $objects){$layerLists[$obj.Layer+1].Add([Guid]$obj.Id)}
    $finalLayers=@($layerLists | ForEach-Object {,@($_.ToArray())})
    $nativeLayer=Invoke-SmartNative -Context $Context -Operation layerBuild -Payload @{layers=$finalLayers}
    if(-not $nativeLayer.semanticRoundtripEqual){throw 'Combined native layer verification failed'}
    $expected=[ordered]@{HmiBasicTable=@{added=$records.Count;removed=0};HmiTagTable=@{added=1;removed=0};HmiScreenItemTable=@{added=2;removed=0};HmiTextTable=@{added=4;removed=0};HmiDynamicTable=@{added=2;removed=0};HmiFunctionListTable=@{added=1;removed=0};HmiFunctionListEntryTable=@{added=2;removed=0};HmiParameterInstanceTable=@{added=2;removed=0};HmiBackReferenceTable=@{added=$references.Count;removed=0}}
    $plan=[pscustomobject]@{Objects=$objects.ToArray();Tags=@([pscustomobject]@{Id=$tagId;Name=[string]$tagSpec.name;Parameters=$tagParameters;DatatypeId=[Guid]$type.Id});Texts=$texts.ToArray();Records=$records.ToArray();References=$references.ToArray();LanguageSlots=$languageSlots;FinalLayerGuids=$finalLayers;ExpectedTableChanges=$expected;PressChain=[pscustomobject]@{ButtonId=$button.Id;DynamicId=$button.DynamicId;ListId=$listId;EntryId=$entryId;BlankId=$blankId;TagParameterId=$tagParameterId;ValueParameterId=$valueParameterId;TargetTagId=$tagId;FunctionId=[Guid]$entry.FunctionId;Event='OnButtonDown';Value=1}}
    Write-SmartJson -Path (Join-Path $Context.OutputDirectory 'interactive_generation_plan.json') -Value $plan
    if(-not $PrepareOnly){Invoke-InteractiveControlsPlan -Context $Context -StaticPlan $StaticPlan -Plan $plan}
    return $plan
}

function Invoke-InteractiveControlsPlan {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Context,[Parameter(Mandatory)]$StaticPlan,[Parameter(Mandatory)]$Plan)
    if(-not $Context.Transaction){throw 'Prepared interactive execution requires the generator-owned transaction'}
    if(-not (Get-Command Assert-SmartProcedurePlans -ErrorAction SilentlyContinue)){throw 'Batch native procedure preflight is required before execution'}
    Assert-SmartProcedurePlans -Context $Context -Calls @($Plan.Records) | Out-Null
    # Insert ancestors before their children. This preserves the same final
    # records while avoiding transient missing-parent relationships.
    $order=@{'dbo.spInsertTag'=0;'dbo.spInsertScreenItem'=1;'dbo.spInsertDynamic'=2;'dbo.spInsertText'=3;'dbo.spInsertMetaForFunctionList'=3;'dbo.spInsertFunctionListEntry'=4;'dbo.spInsertParameterInstance'=5}
    foreach($record in @($Plan.Records | Sort-Object {$order[$_.Procedure]})){
        Invoke-SmartProcedure -Context $Context -Name $record.Procedure -Parameters $record.Parameters
    }
    foreach($reference in $Plan.References){
        Invoke-SmartNonQuery -Context $Context -Sql 'INSERT INTO dbo.HmiBackReferenceTable(BackRefId,ObjSource,ObjDest,ObjDestTypeCode,Deleted) VALUES(@id,@source,@destination,@type,@deleted);' -Parameters @{id=$reference.BackRefId;source=$reference.ObjSource;destination=$reference.ObjDest;type=$reference.ObjDestTypeCode;deleted=$false}|Out-Null
    }
}

function Test-InteractiveControlsReadback {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Context,[Parameter(Mandatory)]$StaticPlan,[Parameter(Mandatory)]$Plan)
    $evidence=New-Object 'Collections.Generic.List[object]'
    foreach($tag in $Plan.Tags){
        $rows=@(Invoke-SmartQuery -Context $Context -Sql 'SELECT b.*,t.*,d.ByteCount,d.BitCount,d.IsSigned,d.AsId,d.AsTypeId FROM dbo.HmiBasicTable b JOIN dbo.HmiTagTable t ON t.TagId=b.ObjId AND t.FkColSessionId=b.SessionId JOIN dbo.HmiDataTypeTable d ON d.Id=t.DataTypeId AND d.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1;' -Parameters @{id=[Guid]$tag.Id})
        if($rows.Count -ne 1){throw 'Internal tag did not reload uniquely'}
        $row=$rows[0]
        if($row.ObjName -ne $tag.Name -or $row.ConnectionId -or $row.AddressId -or $row.StartValue -ne '0' -or $row.Length -ne 4 -or $row.ByteCount -ne 4 -or $row.BitCount -ne 32 -or $row.ArrayCount -ne 1 -or $row.IsArray -or $row.IsArrayElement -or -not $row.IsSigned -or $row.AsId -ne 'Internal' -or $row.AsTypeId -ne 'Long' -or [Guid]$row.DataTypeId -ne [Guid]$tag.DatatypeId -or $row.DeviceNumber -ne $StaticPlan.DeviceNumber){throw 'Reloaded tag is not the new independent signed internal Int32 scalar value'}
        $evidence.Add([pscustomobject]@{kind='internal_tag';id=$tag.Id;name=$tag.Name;signed_bits=32;array_count=1;is_array=$false;is_array_element=$false;connection_id=$null;initial_value=0})
    }
    foreach($obj in $Plan.Objects){
        $rows=@(Invoke-SmartQuery -Context $Context -Sql 'SELECT b.*,i.* FROM dbo.HmiBasicTable b JOIN dbo.HmiScreenItemTable i ON i.Id=b.ObjId AND i.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1;' -Parameters @{id=[Guid]$obj.Id})
        if($rows.Count -ne 1){throw 'Interactive control did not reload uniquely'}
        $row=$rows[0];$p=$obj.Parameters
        if([Guid]$row.ParentId -ne [Guid]$StaticPlan.ScreenId -or [Guid]$row.ContainerId -ne [Guid]$StaticPlan.ScreenId -or $row.ContainerType -ne $StaticPlan.ScreenParameters.objTypeCode -or $row.ObjName -ne $obj.Name -or $row.Layer -ne $obj.Layer -or $row.LocationX -ne $p.locationX -or $row.LocationY -ne $p.locationY -or $row.SizeX -ne $p.sizeX -or $row.SizeY -ne $p.sizeY){throw 'Reloaded interactive tree/layout differs'}
        if($row.ForwardRefs -ne [Convert]::ToBase64String([byte[]]$p.forwardRefs)){throw 'Reloaded control dynamic ownership references differ'}
        $native=Invoke-SmartNative -Context $Context -Operation $(if($obj.Kind -eq 'button'){'buttonRead'}else{'ioRead'}) -Payload @{byteBlob=$row.ByteBlob}
        if(-not $native.decoded -or @($native.propertyKeys | Where-Object {$_ -in @('Location','Size')}).Count){throw 'Native interactive reading failed or Blob overrides SQL geometry'}
        foreach($expected in $obj.Native.objectReferences){
            $actual=@($native.objectReferences | Where-Object {$_.property -eq $expected.property})
            if($actual.Count -ne 1 -or [Guid]$actual[0].id -ne [Guid]$expected.id -or $actual[0].type -ne $expected.type){throw 'Interactive native text/font reference differs'}
        }
        $children=@(Invoke-SmartQuery -Context $Context -Sql 'SELECT ObjId,ObjTypeCode FROM dbo.HmiBasicTable WHERE ParentId=@id AND SessionId=-1 AND Deleted=0 AND Destroyed=0;' -Parameters @{id=[Guid]$obj.Id})
        if($children.Count -ne 3 -or @($children | Where-Object {[Guid]$_.ObjId -eq [Guid]$obj.DynamicId}).Count -ne 1){throw 'Interactive owned children differ'}
        $dyn=@(Invoke-SmartQuery -Context $Context -Sql 'SELECT b.*,d.* FROM dbo.HmiBasicTable b JOIN dbo.HmiDynamicTable d ON d.Id=b.ObjId AND d.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1;' -Parameters @{id=[Guid]$obj.DynamicId})
        if($dyn.Count -ne 1 -or [Guid]$dyn[0].ParentId -ne [Guid]$obj.Id -or [Guid]$dyn[0].ContainerId -ne [Guid]$StaticPlan.ScreenId){throw 'Interactive dynamic parent/container differs'}
        if($obj.Kind -eq 'button'){
            $event=Invoke-SmartNative -Context $Context -Operation eventRead -Payload @{byteBlob=$dyn[0].ByteBlob}
            if($native.mode -eq 'Invisible' -or $dyn[0].DynamicType -ne 2 -or [Guid]$dyn[0].ScriptHmiObjectId -ne [Guid]$Plan.PressChain.ListId -or @($event.parentProperties).Count -ne 1 -or $event.parentProperties[0] -ne 'OnButtonDown' -or $event.dynamicState -ne 'Enabled'){throw 'Button Press does not target the new SetValue function list'}
        }else{
            $binding=Invoke-SmartNative -Context $Context -Operation propertyTagRead -Payload @{byteBlob=$dyn[0].ByteBlob}
            if($native.formatPattern -ne '999999' -or $native.fieldLength -ne 6 -or $dyn[0].DynamicType -ne 4 -or [Guid]$binding.tagId -ne [Guid]$Plan.Tags[0].Id -or [Guid]$binding.cycleId -ne [Guid]::Empty -or @($binding.parentProperties).Count -ne 1 -or $binding.parentProperties[0] -ne 'ProcessValue' -or $binding.dynamicState -ne 'Enabled'){throw 'IO ProcessValue is not bound to the new independent internal tag'}
        }
        $evidence.Add([pscustomobject]@{kind=$obj.Kind;id=$obj.Id;native=$native;dynamic_id=$obj.DynamicId;owned_children=3;layout_verified=$true})
    }
    foreach($text in $Plan.Texts){
        $rows=@(Invoke-SmartQuery -Context $Context -Sql 'SELECT b.*,t.* FROM dbo.HmiBasicTable b JOIN dbo.HmiTextTable t ON t.Id=b.ObjId AND t.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1;' -Parameters @{id=[Guid]$text.Id})
        if($rows.Count -ne 1 -or [Guid]$rows[0].ParentId -ne [Guid]$text.OwnerId -or [Guid]$rows[0].ContainerId -ne [Guid]$StaticPlan.ScreenId -or $null -ne $rows[0].ObjName){throw 'Interactive text ownership differs'}
        $native=Invoke-SmartNative -Context $Context -Operation textRead -Payload @{textHashtable=$rows[0].TextHashtable;languageSlots=$Plan.LanguageSlots}
        if(-not $native.decoded){throw 'Interactive text native read failed'}
        if($null -ne $text.PlainText){if($native.plainTexts.($Plan.LanguageSlots[0].name) -cne $text.PlainText){throw 'Button state label differs'}}
        elseif(@($native.plainTexts.PSObject.Properties).Count){throw 'IO empty error text unexpectedly acquired content'}
        foreach($index in 0..3){if([int]$rows[0].('Hashcode'+$index) -ne [int]$native.hashcodes[$index]){throw 'Interactive text native hash differs'}}
        $evidence.Add([pscustomobject]@{kind='control_text';id=$text.Id;role=$text.Role;native=$native})
    }
    $chain=$Plan.PressChain
    $lists=@(Invoke-SmartQuery -Context $Context -Sql 'SELECT b.*,f.* FROM dbo.HmiBasicTable b JOIN dbo.HmiFunctionListTable f ON f.Id=b.ObjId AND f.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1;' -Parameters @{id=[Guid]$chain.ListId})
    if($lists.Count -ne 1 -or [Guid]$lists[0].ParentId -ne [Guid]$chain.DynamicId){throw 'Press function list ownership differs'}
    $entries=@(Invoke-SmartQuery -Context $Context -Sql 'SELECT b.*,e.* FROM dbo.HmiBasicTable b JOIN dbo.HmiFunctionListEntryTable e ON e.Id=b.ObjId AND e.FkColSessionId=b.SessionId WHERE b.ParentId=@id AND b.SessionId=-1 AND b.Deleted=0 ORDER BY e.Position;' -Parameters @{id=[Guid]$chain.ListId})
    if($entries.Count -ne 2 -or [Guid]$entries[0].ObjId -ne [Guid]$chain.EntryId -or $entries[0].Position -ne 0 -or [Guid]$entries[0].FunctionId -ne [Guid]$chain.FunctionId -or $entries[1].Position -ne 1 -or $entries[1].FunctionId){throw 'Press must contain only SetValue plus the native empty editor slot'}
    $parameters=@(Invoke-SmartQuery -Context $Context -Sql 'SELECT b.*,p.* FROM dbo.HmiBasicTable b JOIN dbo.HmiParameterInstanceTable p ON p.Id=b.ObjId AND p.FkColSessionId=b.SessionId WHERE b.ParentId=@entry AND b.SessionId=-1 AND b.Deleted=0 ORDER BY p.Position;' -Parameters @{entry=[Guid]$chain.EntryId})
    if($parameters.Count -ne 2 -or $parameters[0].Position -ne 0 -or $parameters[1].Position -ne 1 -or [Guid]$parameters[0].HmiObjectValueId -ne [Guid]$chain.TargetTagId -or $parameters[0].HmiObjectValueType -ne $Plan.Tags[0].Parameters.objTypeCode -or $parameters[0].NativeValueByteBlob -or $parameters[1].HmiObjectValueId -or $parameters[1].HmiObjectValueType){throw 'SetValue parameters do not exclusively target the new internal tag'}
    $constant=Invoke-SmartNative -Context $Context -Operation parameterRead -Payload @{byteBlob=$parameters[1].NativeValueByteBlob}
    if(-not $constant.decoded -or $constant.nativeValueType -ne 'System.Double' -or $constant.nativeValue -ne 1){throw 'SetValue constant is not native numeric 1'}
    foreach($reference in $Plan.References){
        $matches=@(Invoke-SmartQuery -Context $Context -Sql 'SELECT * FROM dbo.HmiBackReferenceTable WHERE BackRefId=@id;' -Parameters @{id=[Guid]$reference.BackRefId})
        if($matches.Count -ne 1 -or [Guid]$matches[0].ObjSource -ne [Guid]$reference.ObjSource -or [Guid]$matches[0].ObjDest -ne [Guid]$reference.ObjDest -or $matches[0].ObjDestTypeCode -ne $reference.ObjDestTypeCode -or $matches[0].Deleted){throw 'Interactive dependency back-reference differs'}
    }
    $result=[pscustomobject]@{all_passed=$true;objects=$evidence.ToArray();press_chain=$chain;constant_native=$constant;reference_count=@($Plan.References).Count;engineering_host_loaded=$false;compiled=$false;runtime_pressed=$false;downloaded=$false}
    Write-SmartJson -Path (Join-Path $Context.OutputDirectory 'interactive_native_readback.json') -Value $result
    return $result
}
