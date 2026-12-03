# SPDX-License-Identifier: MIT
function ConvertTo-SmartStaticBytes {
    param($Value)
    if ($Value -is [byte[]]) { return ,$Value }
    return ,[Convert]::FromBase64String([string]$Value)
}

function New-SmartStaticBasicParameters {
    param($Template,[Guid]$Id,[AllowNull()][string]$Name,[Guid]$ParentId,[int]$ParentTypeCode,[byte]$DeviceNumber,$ContainerId,$ContainerType)
    $now=[DateTime]::Now
    [ordered]@{
        objId=$Id;objName=$Name;parentId=$ParentId;objParentTypeCode=$ParentTypeCode;objTypeCode=$Template.ObjTypeCode;
        createTime=$now;lastModified=$now;deleted=$false;destroyed=$false;undeletable=$false;constant=$false;internal=$false;
        tmpSessionId=[int16]-1;objMajorVersion=$Template.ObjMajorVersion;objMinorVersion=$Template.ObjMinorVersion;
        created=$true;modified=$null;locked=$null;sessionId=[int16]-1;forwardRefs=$null;
        deviceNumber=$DeviceNumber;containerId=$ContainerId;containerType=$ContainerType;prototype=$false
    }
}

function Add-StaticScreen {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Context,[Parameter(Mandatory)]$ScreenSpec,[switch]$PrepareOnly)
    Assert-SmartScreenSpecification $ScreenSpec
    if (-not $Context.Transaction) { throw 'Static screen creation requires the generator-owned transaction' }
    $name=[string]$ScreenSpec.name
    if ([string]::IsNullOrWhiteSpace($name) -or $name.Length -gt 150) { throw 'Screen name must contain 1..150 characters' }
    $deviceNumber=if($null -ne $ScreenSpec.deviceNumber){[byte]$ScreenSpec.deviceNumber}else{[byte]1}
    $existing=@(Invoke-SmartQuery -Context $Context -Sql 'SELECT b.*,s.* FROM dbo.HmiBasicTable b JOIN dbo.HmiScreenTable s ON s.Id=b.ObjId AND s.FkColSessionId=b.SessionId WHERE b.SessionId=-1 AND b.DeviceNumber=@device AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0 AND s.Number>0 ORDER BY s.Number,b.ObjId;' -Parameters @{device=$deviceNumber})
    if ($existing.Count -eq 0) { throw 'No real ordinary user screen exists for the selected device' }
    if (@($existing | Where-Object {$_.ObjName -eq $name}).Count) { throw 'Screen name already exists' }
    if ($ScreenSpec.templateScreenId) {
        $screenTemplate=@($existing | Where-Object {[Guid]$_.ObjId -eq [Guid]$ScreenSpec.templateScreenId})
        if ($screenTemplate.Count -ne 1) { throw 'Screen template must be a real ordinary user screen in this device' }
        $screenTemplate=$screenTemplate[0]
    } else { $screenTemplate=$existing[0] }
    Assert-SmartOrdinaryScreenType $Context $screenTemplate.ObjTypeCode
    Assert-SmartAuditedDevice $screenTemplate.ScreenDeviceType
    $number=if($null -ne $ScreenSpec.number){[int]$ScreenSpec.number}else{[int](($existing | Measure-Object Number -Maximum).Maximum)+1}
    if($number -lt 1 -or $number -gt 32767 -or @($existing | Where-Object {$_.Number -eq $number}).Count) { throw 'Screen number must be unique and within 1..32767' }
    if($screenTemplate.ContainerId -or $screenTemplate.ContainerType){throw 'Only ordinary screens with the verified empty Container fields are supported'}
    $folder=@(Invoke-SmartQuery -Context $Context -Sql 'SELECT * FROM dbo.HmiBasicTable WHERE ObjId=@id AND SessionId=-1 AND Deleted=0 AND Prototype=0;' -Parameters @{id=[Guid]$screenTemplate.ParentId})
    if($folder.Count -ne 1 -or $folder[0].ObjTypeCode -ne $screenTemplate.ObjParentTypeCode){throw 'Screen parent folder/type is inconsistent'}
    $specControls=@($ScreenSpec.controls)
    if($specControls.Count -eq 0){throw 'Provide at least one static control'}
    $screenId=[Guid]::NewGuid()
    $screenNative=Invoke-SmartNative -Context $Context -Operation screenBuild -Payload @{templateBlob=$screenTemplate.ByteBlob;number=$number}
    if(-not $screenNative.semanticRoundtripEqual -or $screenNative.screenWidth -le 0 -or $screenNative.screenHeight -le 0){throw 'Native screen verification and positive device dimensions are required'}
    $controls=New-Object 'Collections.Generic.List[object]'
    $textObjects=New-Object 'Collections.Generic.List[object]'
    $backReferences=New-Object 'Collections.Generic.List[object]'
    $names=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $layerLists=New-Object 'Collections.Generic.List[object]'
    foreach($index in 0..32){$layerLists.Add((New-Object 'Collections.Generic.List[Guid]'))}
    $languageSlots=$null
    foreach($spec in $specControls){
        $kind=[string]$spec.kind
        if($kind -notin @('rectangle','text')){throw 'This module supports rectangle and text controls only'}
        $controlName=[string]$spec.name
        if([string]::IsNullOrWhiteSpace($controlName) -or $controlName.Length -gt 150 -or -not $names.Add($controlName)){throw 'Control names must be nonempty and unique within the new screen'}
        foreach($field in @('x','y','width','height')){
            if($null -eq $spec.$field -or [string]$spec.$field -notmatch '^\d+$'){throw "Control $field must be a nonnegative integer"}
        }
        $x=[int]$spec.x;$y=[int]$spec.y;$width=[int]$spec.width;$height=[int]$spec.height
        $layer=if($null -ne $spec.layer){[int]$spec.layer}else{0}
        if($width -lt 1 -or $height -lt 1 -or $layer -lt 0 -or $layer -gt 31){throw 'Control size must be positive, layer must be 0..31'}
        if([long]$x+$width -gt $screenNative.screenWidth -or [long]$y+$height -gt $screenNative.screenHeight){throw 'Static control exceeds the target screen bounds'}
        $subtype=if($kind -eq 'text'){'TextField'}else{'Rectangle'}
        $filter=if($spec.templateId){' AND b.ObjId=@template'}else{''}
        $queryParameters=@{device=$deviceNumber;subtype=$subtype}
        if($spec.templateId){$queryParameters.template=[Guid]$spec.templateId}
        $templates=@(Invoke-SmartQuery -Context $Context -Sql ('SELECT TOP (1) b.*,i.* FROM dbo.HmiBasicTable b JOIN dbo.HmiScreenItemTable i ON i.Id=b.ObjId AND i.FkColSessionId=b.SessionId WHERE b.SessionId=-1 AND b.DeviceNumber=@device AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0 AND i.HmiSubType=@subtype'+$filter+' ORDER BY CASE WHEN b.ForwardRefs IS NULL THEN 0 ELSE 1 END,b.ObjId;') -Parameters $queryParameters)
        if($templates.Count -ne 1){throw "No real $subtype template found"}
        $template=$templates[0]
        if($template.ForwardRefs){throw 'Use a static template with no owner dynamics or other forward references'}
        $ownedDynamics=@(Invoke-SmartQuery -Context $Context -Sql 'SELECT b.ObjId FROM dbo.HmiBasicTable b JOIN dbo.HmiDynamicTable d ON d.Id=b.ObjId AND d.FkColSessionId=b.SessionId WHERE b.ParentId=@owner AND b.SessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0;' -Parameters @{owner=[Guid]$template.ObjId})
        if($ownedDynamics.Count){throw 'Use a static template with no owned events or dynamics, even when ForwardRefs is empty'}
        $id=[Guid]::NewGuid()
        $nativePayload=@{templateBlob=$template.ByteBlob}
        $textId=$null
        $textPlan=$null
        if($kind -eq 'text'){
            if($null -eq $spec.text){throw 'Text control requires a plain text value'}
            $textId=[Guid]::NewGuid()
            $nativePayload.textId=$textId
            $sourceTexts=@(Invoke-SmartQuery -Context $Context -Sql 'SELECT b.*,t.* FROM dbo.HmiBasicTable b JOIN dbo.HmiTextTable t ON t.Id=b.ObjId AND t.FkColSessionId=b.SessionId WHERE b.ParentId=@owner AND b.SessionId=-1 AND b.Deleted=0 AND b.Destroyed=0 AND t.TextType=@textType AND t.IsSystemMessageText=0 AND t.IsFormattedText=1;' -Parameters @{owner=[Guid]$template.ObjId;textType='Screens'})
            if($sourceTexts.Count -ne 1){throw 'Static TextField must have exactly one real formatted Text child'}
            $sourceText=$sourceTexts[0]
            if(-not $languageSlots){
                $languages=@(Invoke-SmartQuery -Context $Context -Sql 'SELECT b.ObjName AS name,l.LanguageNumber AS number FROM dbo.HmiBasicTable b JOIN dbo.HmiProjectLanguageTable l ON l.Id=b.ObjId AND l.FkColSessionId=b.SessionId WHERE b.SessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND l.LanguageNumber>=0 ORDER BY l.LanguageNumber;')
                if($languages.Count -ne 1){throw 'Current native text builder supports exactly one real project language'}
                $languageSlots=@($languages | ForEach-Object {[pscustomobject]@{name=[string]$_.name;number=[int]$_.number}})
            }
            $texts=@{};$texts[$languageSlots[0].name]=[string]$spec.text
            $textNative=Invoke-SmartNative -Context $Context -Operation textBuild -Payload @{languageSlots=$languageSlots;texts=$texts}
            if(-not $textNative.NativeRoundtripEqual){throw 'Native text verification failed'}
            $textParameters=New-SmartStaticBasicParameters $sourceText $textId $null $id ([int]$template.ObjTypeCode) $deviceNumber $screenId ([int]$screenTemplate.ObjTypeCode)
            # PowerShell [string] parameters coerce null to an empty string; the
            # native source has SQL NULL, so assign it explicitly after copying.
            $textParameters.objName=$null
            $textParameters.maxLength=$sourceText.MaxLength;$textParameters.hmiFontListId=$sourceText.HmiFontListId;$textParameters.textType='Screens'
            $textParameters.isHiddenText=$false;$textParameters.isFormattedText=$true;$textParameters.isSystemMessageText=$false;$textParameters.isMultiline=$sourceText.IsMultiline
            foreach($index in 0..3){$textParameters['hashcode'+$index]=[int]$textNative.Hashcodes[$index]}
            foreach($index in 0..31){$textParameters['language'+$index]=$textNative.LanguageColumns.('Language'+$index)}
            $textParameters.textHashtable=ConvertTo-SmartStaticBytes $textNative.TextHashtable
            $textParameters.miscellaneousHashtable=ConvertTo-SmartStaticBytes $textNative.MiscellaneousHashtable
            $textPlan=[pscustomobject]@{Id=$textId;OwnerId=$id;ScreenId=$screenId;SourceId=[Guid]$sourceText.ObjId;PlainText=[string]$spec.text;Parameters=$textParameters}
        }
        $native=Invoke-SmartNative -Context $Context -Operation controlBuild -Payload $nativePayload
        if(-not $native.semanticRoundtripEqual){throw 'Native control property verification failed'}
        $fontAudit=$null
        if($kind -eq 'text'){
            $fontId=[Guid]$native.fontId
            $fontAudit=Get-SmartAuditedFont -Context $Context -FontId $fontId -LanguageSlot $languageSlots[0]
            $backReferences.Add([pscustomobject]@{BackRefId=[Guid]::NewGuid();ObjSource=$fontId;ObjDest=$id;ObjDestTypeCode=[int]$template.ObjTypeCode;Deleted=$false})
            $textObjects.Add($textPlan)
        } elseif (@($native.objectReferences | Where-Object { [Guid]$_.id -ne [Guid]::Empty }).Count) {
            throw 'Static rectangle template has unhandled object references'
        }
        $parameters=New-SmartStaticBasicParameters $template $id $controlName $screenId ([int]$screenTemplate.ObjTypeCode) $deviceNumber $screenId ([int]$screenTemplate.ObjTypeCode)
        $parameters.hmiSubType=$template.HmiSubType;$parameters.layer=$layer;$parameters.locationX=$x;$parameters.locationY=$y;$parameters.sizeX=$width;$parameters.sizeY=$height
        $parameters.byteBlob=ConvertTo-SmartStaticBytes $native.byteBlob
        $controls.Add([pscustomobject]@{Id=$id;Name=$controlName;Kind=$kind;TextId=$textId;SourceId=[Guid]$template.ObjId;ScreenId=$screenId;Layer=$layer;X=$x;Y=$y;Width=$width;Height=$height;Parameters=$parameters;Native=$native;FontAudit=$fontAudit})
        $layerLists[$layer+1].Add($id)
    }
    $layers=@($layerLists | ForEach-Object {,@($_.ToArray())})
    $layerNative=Invoke-SmartNative -Context $Context -Operation layerBuild -Payload @{layers=$layers}
    if(-not $layerNative.semanticRoundtripEqual -or $layerNative.membershipCount -ne $controls.Count){throw 'Native layer membership verification failed'}
    $screenParameters=New-SmartStaticBasicParameters $screenTemplate $screenId $name ([Guid]$screenTemplate.ParentId) ([int]$screenTemplate.ObjParentTypeCode) $deviceNumber $null $null
    $screenParameters.screenDeviceType=$screenTemplate.ScreenDeviceType;$screenParameters.byteBlob=ConvertTo-SmartStaticBytes $screenNative.byteBlob
    $screenParameters.layerBlob=ConvertTo-SmartStaticBytes $layerNative.layerBlob;$screenParameters.number=$number
    $expected=[ordered]@{HmiBasicTable=@{added=1+$controls.Count+$textObjects.Count;removed=0};HmiScreenTable=@{added=1;removed=0};HmiScreenItemTable=@{added=$controls.Count;removed=0}}
    if($textObjects.Count){$expected.HmiTextTable=@{added=$textObjects.Count;removed=0};$expected.HmiBackReferenceTable=@{added=$backReferences.Count;removed=0}}
    $plan=[pscustomobject]@{ScreenId=$screenId;ScreenName=$name;ScreenNumber=$number;DeviceNumber=$deviceNumber;ParentFolderId=[Guid]$screenTemplate.ParentId;TemplateScreenId=[Guid]$screenTemplate.ObjId;Objects=@($controls.ToArray());TextObjects=@($textObjects.ToArray());BackReferences=@($backReferences.ToArray());ExpectedTableChanges=$expected;ScreenParameters=$screenParameters;LayerGuids=$layers;LanguageSlots=$languageSlots}
    $planFile=Join-Path $Context.OutputDirectory ('static_screen_plan_'+$screenId.ToString('N')+'.json')
    Write-SmartJson -Path $planFile -Value $plan
    if(-not $PrepareOnly){Invoke-StaticScreenPlan -Context $Context -Plan $plan}
    return $plan
}

function Get-StaticScreenProcedureCalls {
    param($Plan)
    [pscustomobject]@{Procedure='dbo.spInsertScreen';Parameters=$Plan.ScreenParameters}
    foreach($control in $Plan.Objects){[pscustomobject]@{Procedure='dbo.spInsertScreenItem';Parameters=$control.Parameters}}
    foreach($textObject in $Plan.TextObjects){[pscustomobject]@{Procedure='dbo.spInsertText';Parameters=$textObject.Parameters}}
}

function Invoke-StaticScreenPlan {
    param($Context,$Plan)
    $calls=@(Get-StaticScreenProcedureCalls $Plan)
    Assert-SmartProcedurePlans -Context $Context -Calls $calls
    foreach($call in $calls){Invoke-SmartProcedure -Context $Context -Name $call.Procedure -Parameters $call.Parameters}
    foreach($reference in $Plan.BackReferences){
        Invoke-SmartNonQuery -Context $Context -Sql 'INSERT INTO dbo.HmiBackReferenceTable(BackRefId,ObjSource,ObjDest,ObjDestTypeCode,Deleted) VALUES(@id,@source,@destination,@type,@deleted);' -Parameters @{id=$reference.BackRefId;source=$reference.ObjSource;destination=$reference.ObjDest;type=$reference.ObjDestTypeCode;deleted=$false} | Out-Null
    }
    $stored=@(Invoke-SmartQuery -Context $Context -Sql 'SELECT COUNT(*) AS itemCount FROM dbo.HmiScreenItemTable i JOIN dbo.HmiBasicTable b ON b.ObjId=i.Id AND b.SessionId=i.FkColSessionId WHERE b.ParentId=@screen AND b.ContainerId=@screen AND b.SessionId=-1;' -Parameters @{screen=[Guid]$Plan.ScreenId})
    if($stored.Count -ne 1 -or $stored[0].itemCount -ne @($Plan.Objects).Count){throw 'Stored static object membership is inconsistent'}
}

function Test-StaticScreenReadback {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Context,[Parameter(Mandatory)]$Plan,$ExpectedLayerGuids=$null,$ExpectedItemCount=$null)
    $evidence=New-Object 'Collections.Generic.List[object]'
    $screens=@(Invoke-SmartQuery -Context $Context -Sql 'SELECT b.*,s.* FROM dbo.HmiBasicTable b JOIN dbo.HmiScreenTable s ON s.Id=b.ObjId AND s.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1;' -Parameters @{id=[Guid]$Plan.ScreenId})
    if($screens.Count -ne 1){throw 'Generated screen did not reload uniquely'}
    $screen=$screens[0]
    if($screen.ObjName -ne $Plan.ScreenName -or $screen.Number -ne $Plan.ScreenNumber -or [Guid]$screen.ParentId -ne [Guid]$Plan.ParentFolderId -or $screen.DeviceNumber -ne $Plan.DeviceNumber -or $screen.ForwardRefs){throw 'Reloaded screen identity, folder, device, number, or static reference state changed'}
    $nativeScreen=Invoke-SmartNative -Context $Context -Operation screenRead -Payload @{byteBlob=$screen.ByteBlob}
    if(-not $nativeScreen.decoded -or $nativeScreen.number -ne $Plan.ScreenNumber -or $nativeScreen.usingTemplate -ne $false -or @($nativeScreen.objectReferences | Where-Object {[Guid]$_.id -ne [Guid]::Empty}).Count){throw 'Reloaded static screen has unsupported references, a conflicting Blob number, or inherited template UI'}
    $layers=Invoke-SmartNative -Context $Context -Operation layerRead -Payload @{layerBlob=$screen.LayerBlob}
    if($null -eq $ExpectedLayerGuids){$ExpectedLayerGuids=$Plan.LayerGuids}
    if($null -eq $ExpectedItemCount){$ExpectedItemCount=@($Plan.Objects).Count}
    if(-not $layers.decoded -or @($layers.layers).Count -ne 33 -or $layers.membershipCount -ne $ExpectedItemCount){throw 'Reloaded layer structure differs from generated plan'}
    foreach($index in 0..32){
        if((@($layers.layers[$index]) -join '|') -ne (@($ExpectedLayerGuids[$index]) -join '|')){throw "Reloaded layer $index membership/order differs"}
    }
    foreach($planned in $Plan.Objects){
        $items=@(Invoke-SmartQuery -Context $Context -Sql 'SELECT b.*,i.* FROM dbo.HmiBasicTable b JOIN dbo.HmiScreenItemTable i ON i.Id=b.ObjId AND i.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1;' -Parameters @{id=[Guid]$planned.Id})
        if($items.Count -ne 1){throw 'Generated control did not reload uniquely'}
        $item=$items[0]
        if([Guid]$item.ParentId -ne [Guid]$Plan.ScreenId -or [Guid]$item.ContainerId -ne [Guid]$Plan.ScreenId -or $item.ContainerType -ne $Plan.ScreenParameters.objTypeCode -or $item.ObjParentTypeCode -ne $Plan.ScreenParameters.objTypeCode -or $item.DeviceNumber -ne $Plan.DeviceNumber -or $item.ObjName -ne $planned.Name -or $item.ForwardRefs -or $item.Layer -ne $planned.Layer -or $item.LocationX -ne $planned.X -or $item.LocationY -ne $planned.Y -or $item.SizeX -ne $planned.Width -or $item.SizeY -ne $planned.Height){throw 'Reloaded static control layout or object tree differs'}
        $nativeItem=Invoke-SmartNative -Context $Context -Operation controlRead -Payload @{byteBlob=$item.ByteBlob}
        if(-not $nativeItem.decoded -or @($nativeItem.propertyKeys | Where-Object {$_ -in @('Location','Size')}).Count){throw 'Reloaded control has conflicting Blob geometry'}
        $children=@(Invoke-SmartQuery -Context $Context -Sql 'SELECT ObjId,ObjTypeCode FROM dbo.HmiBasicTable WHERE ParentId=@id AND SessionId=-1 AND Deleted=0 AND Destroyed=0;' -Parameters @{id=[Guid]$planned.Id})
        $refs=@(Invoke-SmartQuery -Context $Context -Sql 'SELECT * FROM dbo.HmiBackReferenceTable WHERE ObjDest=@id AND Deleted=0;' -Parameters @{id=[Guid]$planned.Id})
        if($planned.Kind -eq 'text'){
            $textRefs=@($nativeItem.objectReferences | Where-Object {$_.property -eq 'Text'})
            $fontRefs=@($nativeItem.objectReferences | Where-Object {$_.property -eq 'Font'})
            if($textRefs.Count -ne 1 -or [Guid]$textRefs[0].id -ne [Guid]$planned.TextId -or $textRefs[0].type -ne 'Siemens.Simatic.Hmi.Utah.Text.HmiText' -or $fontRefs.Count -ne 1 -or [Guid]$fontRefs[0].id -ne [Guid]$planned.Native.fontId -or $fontRefs[0].type -ne 'Siemens.Simatic.Hmi.Utah.Text.HmiFontList' -or @($nativeItem.objectReferences).Count -ne 2){throw 'Reloaded native text/font handles differ'}
            if($children.Count -ne 1 -or [Guid]$children[0].ObjId -ne [Guid]$planned.TextId){throw 'Text ownership or absence of dynamics differs'}
            if($refs.Count -ne 1 -or [Guid]$refs[0].ObjSource -ne [Guid]$fontRefs[0].id -or $refs[0].ObjDestTypeCode -ne $item.ObjTypeCode){throw 'Shared font back-reference differs'}
        } elseif($children.Count -ne 0 -or $refs.Count -ne 0 -or @($nativeItem.objectReferences | Where-Object {[Guid]$_.id -ne [Guid]::Empty}).Count){throw 'Static rectangle unexpectedly acquired children/references'}
        $evidence.Add([pscustomobject]@{kind=$planned.Kind;id=$planned.Id;native=$nativeItem;child_count=$children.Count;back_reference_count=$refs.Count;layout_verified=$true})
    }
    foreach($planned in $Plan.TextObjects){
        $texts=@(Invoke-SmartQuery -Context $Context -Sql 'SELECT b.*,t.* FROM dbo.HmiBasicTable b JOIN dbo.HmiTextTable t ON t.Id=b.ObjId AND t.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1;' -Parameters @{id=[Guid]$planned.Id})
        if($texts.Count -ne 1){throw 'Generated text object did not reload uniquely'}
        $text=$texts[0]
        if([Guid]$text.ParentId -ne [Guid]$planned.OwnerId -or [Guid]$text.ContainerId -ne [Guid]$Plan.ScreenId -or $text.ObjParentTypeCode -ne $planned.Parameters.objParentTypeCode -or $text.ObjTypeCode -ne $planned.Parameters.objTypeCode -or $text.ContainerType -ne $planned.Parameters.containerType -or $null -ne $text.ObjName -or $text.ForwardRefs -or -not $text.IsFormattedText -or $text.IsSystemMessageText -or $text.IsHiddenText -or $text.TextType -ne 'Screens'){throw 'Reloaded text ownership/flags differ'}
        $nativeText=Invoke-SmartNative -Context $Context -Operation textRead -Payload @{textHashtable=$text.TextHashtable;languageSlots=@($Plan.LanguageSlots)}
        $languageKey=$Plan.LanguageSlots[0].name
        if(-not $nativeText.decoded -or @($nativeText.plainTexts.PSObject.Properties).Count -ne 1 -or $nativeText.plainTexts.$languageKey -cne $planned.PlainText){throw 'Reloaded native text content differs'}
        foreach($index in 0..3){if([int]$text.('Hashcode'+$index) -ne [int]$nativeText.hashcodes[$index] -or [int]$text.('Hashcode'+$index) -ne [int]$planned.Parameters['hashcode'+$index]){throw 'Reloaded native text hash cache differs'}}
        foreach($index in 0..31){if($text.('Language'+$index) -cne $planned.Parameters['language'+$index]){throw 'Reloaded text language cache differs'}}
        $evidence.Add([pscustomobject]@{kind='text_object';id=$planned.Id;native=$nativeText;language_cache_verified=$true})
    }
    $result=[pscustomobject]@{all_passed=$true;screen_id=$Plan.ScreenId;screen_native=$nativeScreen;layers_native=$layers;objects=$evidence.ToArray();engineering_host_loaded=$false;compiled=$false}
    Write-SmartJson -Path (Join-Path $Context.OutputDirectory ('static_screen_native_readback_'+([Guid]$Plan.ScreenId).ToString('N')+'.json')) -Value $result
    return $result
}
