# SPDX-License-Identifier: MIT
# Edit one existing list label, explicitly affecting every declared SymbolicIO
# consumer of that list. Never rebinds a control, tag, trigger, range or font.
function Assert-SmartTextListPatchSpec {
    param($Spec)
    Assert-SmartPatchKeys $Spec @('version','operation','listId','rangeId','textId','rawTextHashtableSha256','afterText','expectedConsumerIds') 'TextList entry patch specification'
    if(($Spec.version -isnot [int] -and $Spec.version -isnot [long]) -or $Spec.version -ne 1 -or $Spec.operation -isnot [string] -or $Spec.operation -cne 'replaceTextListEntry'){throw 'TextList patch requires version 1 and operation replaceTextListEntry'}
    $seen=[Collections.Generic.HashSet[Guid]]::new()
    foreach($field in @('listId','rangeId','textId')){$id=[Guid]::Empty;if(($Spec.$field -isnot [string] -and $Spec.$field -isnot [Guid]) -or -not [Guid]::TryParseExact([string]$Spec.$field,'D',[ref]$id) -or $id -eq [Guid]::Empty -or -not $seen.Add($id)){throw 'TextList, Range and Text IDs must be distinct nonempty hyphenated GUIDs'}}
    if($Spec.rawTextHashtableSha256 -isnot [string] -or $Spec.rawTextHashtableSha256 -cnotmatch '^[0-9A-F]{64}$'){throw 'rawTextHashtableSha256 must be the exact uppercase stored TextHashtable SHA256'}
    if($Spec.afterText -isnot [string] -or $Spec.afterText.Length -gt 262144){throw 'afterText must be plain text of at most 262144 UTF-16 code units'}
    try{[void][Xml.XmlConvert]::VerifyXmlChars($Spec.afterText)}catch{throw 'afterText contains invalid XML characters'}
    if($Spec.expectedConsumerIds -isnot [array] -or $Spec.expectedConsumerIds.Count -lt 1 -or $Spec.expectedConsumerIds.Count -gt 256){throw 'expectedConsumerIds must explicitly list 1..256 current SymbolicIO consumers of the whole list'}
    $consumerIds=[Collections.Generic.HashSet[Guid]]::new()
    foreach($value in $Spec.expectedConsumerIds){$id=[Guid]::Empty;if(($value -isnot [string] -and $value -isnot [Guid]) -or -not [Guid]::TryParseExact([string]$value,'D',[ref]$id) -or $id -eq [Guid]::Empty -or -not $consumerIds.Add($id)){throw 'Expected TextList consumer IDs must be unique nonempty hyphenated GUIDs'}}
}

function Get-SmartTextListTarget {
    param($Context,$Spec,[AllowNull()]$ExpectedTextHashtable)
    $listId=[Guid]$Spec.listId;$rangeId=[Guid]$Spec.rangeId;$textId=[Guid]$Spec.textId
    $types=Get-SmartInventoryIndex @(Invoke-SmartQuery $Context 'SELECT TypeCode,TypeName FROM dbo.HmiTypeTable ORDER BY TypeCode;') TypeName
    $names=@('Siemens.Simatic.Hmi.Utah.Text.HmiTextList','Siemens.Simatic.Hmi.Utah.Text.HmiTextImageRange','Siemens.Simatic.Hmi.Utah.Text.HmiText','Siemens.Simatic.Hmi.Utah.Project.HmiFolder','Siemens.Simatic.Hmi.Utah.GraphX.HmiScreenItem','Siemens.Simatic.Hmi.Utah.GraphX.HmiScreen')
    foreach($name in $names){if(-not $types.ContainsKey($name)){throw "TextList patch lacks type mapping: $name"}}
    $listType=$types[$names[0]].TypeCode;$rangeType=$types[$names[1]].TypeCode;$textType=$types[$names[2]].TypeCode;$folderType=$types[$names[3]].TypeCode;$itemType=$types[$names[4]].TypeCode;$screenType=$types[$names[5]].TypeCode
    $lists=@(Invoke-SmartQuery $Context 'SELECT b.*,l.* FROM dbo.HmiBasicTable b JOIN dbo.HmiTextListTable l ON l.Id=b.ObjId AND l.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0;' @{id=$listId})
    if($lists.Count -ne 1){throw 'Expected one live TextList'};$list=$lists[0]
    if($list.ObjTypeCode -ne $listType -or $list.ListType -cne 'TextList' -or $list.ListRange -cne 'Decimal' -or $null -ne $list.ContainerId -or $null -ne $list.ContainerType -or $list.EntriesCount -lt 1 -or $list.EntriesCount -gt 1024){throw 'Only an existing Decimal TextList with bounded entries and empty container is supported'}
    $folders=@(Invoke-SmartQuery $Context 'SELECT * FROM dbo.HmiBasicTable WHERE ObjId=@id AND SessionId=-1 AND Prototype=0 AND Deleted=0 AND Destroyed=0;' @{id=$list.ParentId})
    if($folders.Count -ne 1 -or $folders[0].ObjTypeCode -ne $folderType -or $list.ObjParentTypeCode -ne $folderType -or $folders[0].DeviceNumber -ne $list.DeviceNumber){throw 'TextList parent must be a live same-device mapped Folder'}
    $ranges=@(Invoke-SmartQuery $Context 'SELECT b.*,r.* FROM dbo.HmiBasicTable b LEFT JOIN dbo.HmiTextImageRangeTable r ON r.Id=b.ObjId AND r.FkColSessionId=b.SessionId WHERE b.ParentId=@id AND b.SessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0 ORDER BY b.ObjId;' @{id=$listId})
    if($ranges.Count -ne $list.EntriesCount){throw 'TextList EntriesCount differs from its complete live Range children'}
    $values=[Collections.Generic.HashSet[long]]::new();$rangeIds=[Collections.Generic.HashSet[Guid]]::new()
    foreach($row in $ranges){
        if($row.ObjTypeCode -ne $rangeType -or $row.ObjParentTypeCode -ne $listType -or $row.ContainerId -ne $listId -or $row.ContainerType -ne $listType -or $row.DeviceNumber -ne $list.DeviceNumber -or $row.RangeType -ne 16 -or
           ($row.RangeFrom -isnot [int] -and $row.RangeFrom -isnot [long]) -or ($row.RangeTo -isnot [int] -and $row.RangeTo -isnot [long]) -or $row.RangeFrom -ne $row.RangeTo -or -not $values.Add([long]$row.RangeFrom) -or -not $rangeIds.Add([Guid]$row.ObjId) -or $row.EntryHandleType -ne $textType -or -not $row.EntryHandleId){throw 'TextList must retain distinct existing integer single-value native text ranges'}
    }
    $forward=@(ConvertFrom-SmartTypedReferences $list.ForwardRefs)
    if($forward.Count -ne $ranges.Count -or @($forward|Where-Object {$_.typeCode -ne $rangeType -or -not $rangeIds.Contains([Guid]$_.id)}).Count -or @($forward.id|Sort-Object -Unique).Count -ne $ranges.Count){throw 'TextList ordered typed Range membership is incomplete or duplicated'}
    $selected=@($ranges|Where-Object ObjId -eq $rangeId)
    if($selected.Count -ne 1 -or $selected[0].EntryHandleId -ne $textId){throw 'Specified Range/Text pair is not the existing exact TextList entry'};$range=$selected[0]
    $texts=@(Invoke-SmartQuery $Context 'SELECT b.*,t.* FROM dbo.HmiBasicTable b JOIN dbo.HmiTextTable t ON t.Id=b.ObjId AND t.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0 AND DATALENGTH(t.TextHashtable)<=2097152 AND DATALENGTH(t.MiscellaneousHashtable)<=2097152;' @{id=$textId})
    if($texts.Count -ne 1){throw 'Expected one bounded live TextList label Text'};$text=$texts[0]
    if($text.ObjTypeCode -ne $textType -or $text.ParentId -ne $rangeId -or $text.ObjParentTypeCode -ne $rangeType -or $text.ContainerId -ne $listId -or $text.ContainerType -ne $listType -or $text.DeviceNumber -ne $list.DeviceNumber -or $text.TextType -cne 'Others' -or $text.IsFormattedText -ne $true -or $text.IsHiddenText -ne $false -or $text.IsSystemMessageText -ne $false -or $null -ne $text.HmiFontListId){throw 'Unsupported TextList Range-owned plain formatted Text metadata'}
    $children=@(Invoke-SmartQuery $Context 'SELECT ObjId FROM dbo.HmiBasicTable WHERE ParentId=@id AND SessionId=-1 AND Prototype=0 AND Deleted=0 AND Destroyed=0 ORDER BY ObjId;' @{id=$rangeId})
    if($children.Count -ne 1 -or $children[0].ObjId -ne $textId -or @(Invoke-SmartQuery $Context 'SELECT ObjId FROM dbo.HmiBasicTable WHERE ParentId=@id AND SessionId=-1 AND Prototype=0 AND Deleted=0 AND Destroyed=0;' @{id=$textId}).Count){throw 'Range must own only the specified childless Text'}
    if(@(ConvertFrom-SmartTypedReferences $range.ForwardRefs).Count -or @(ConvertFrom-SmartTypedReferences $text.ForwardRefs).Count){throw 'Only the evidenced explicit SQL Range-to-Text shape with empty child ForwardRefs is supported'}
    $refs=@(Invoke-SmartQuery $Context 'SELECT BackRefId,ObjSource,ObjDest,ObjDestTypeCode FROM dbo.HmiBackReferenceTable WHERE (ObjSource=@range OR ObjDest=@range OR ObjSource=@text OR ObjDest=@text) AND Deleted=0 ORDER BY BackRefId;' @{range=$rangeId;text=$textId})
    if($refs.Count){throw 'TextList Range/Text has additional BackReferences outside this entry contract'}
    $audit=Get-SmartResourceConsumerAudit $Context $textId
    if($audit.complete -ne $true -or @($audit.issues).Count -or 'referenceEdges' -notin $audit.PSObject.Properties.Name){throw 'Complete declared reference observation is required for TextList entry replacement'}
    $textConsumers=@($audit.consumers|Sort-Object provenance,sourceId,path)
    if($textConsumers.Count -ne 2 -or @($textConsumers|Where-Object {$_.sourceId -ne $rangeId -or $_.resolved -ne $true}).Count -or
       @($textConsumers|Where-Object {$_.provenance -ceq 'textListRange' -and $_.path -ceq 'EntryHandleId'}).Count -ne 1 -or
       @($textConsumers|Where-Object {$_.provenance -ceq 'sqlGuidColumn' -and $_.path -ceq 'HmiTextImageRangeTable.EntryHandleId'}).Count -ne 1){throw 'Label Text is shared or has unresolved/non-Range consumers'}
    $rangeConsumers=@($audit.referenceEdges|Where-Object targetId -eq $rangeId|Sort-Object provenance,sourceId,path)
    if($rangeConsumers.Count -ne 1 -or $rangeConsumers[0].sourceId -ne $listId -or $rangeConsumers[0].provenance -cne 'typedForwardRefs' -or $rangeConsumers[0].resolved -ne $true){throw 'Range has consumers outside its exact parent TextList membership'}
    $listConsumers=@($audit.referenceEdges|Where-Object targetId -eq $listId|Sort-Object provenance,sourceId,path)
    if(-not $listConsumers.Count -or @($listConsumers|Where-Object resolved -ne $true).Count){throw 'List consumers are unavailable or unresolved'}
    $consumerIds=@($listConsumers|ForEach-Object {[Guid]$_.sourceId}|Sort-Object -Unique)
    $expectedIds=@($Spec.expectedConsumerIds|ForEach-Object {[Guid]$_}|Sort-Object -Unique)
    if(($consumerIds -join '|') -cne ($expectedIds -join '|')){throw 'Complete TextList consumer IDs differ from expectedConsumerIds; this edit affects the whole shared list'}
    $consumerRows=[Collections.Generic.List[object]]::new()
    foreach($consumerId in $consumerIds){
        $items=@(Invoke-SmartQuery $Context 'SELECT b.*,i.* FROM dbo.HmiBasicTable b JOIN dbo.HmiScreenItemTable i ON i.Id=b.ObjId AND i.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0 AND DATALENGTH(i.ByteBlob)<=8388608;' @{id=$consumerId})
        if($items.Count -ne 1 -or $items[0].ObjTypeCode -ne $itemType -or $items[0].HmiSubType -cne 'SymbolicIOField' -or $items[0].DeviceNumber -ne $list.DeviceNumber){throw 'Every declared list consumer must be a live same-device SymbolicIOField'}
        $item=$items[0]
        $screens=@(Invoke-SmartQuery $Context 'SELECT b.*,s.* FROM dbo.HmiBasicTable b JOIN dbo.HmiScreenTable s ON s.Id=b.ObjId AND s.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0 AND s.Number>0 AND DATALENGTH(s.ByteBlob)<=8388608 AND DATALENGTH(s.LayerBlob)<=8388608;' @{id=$item.ParentId})
        if($screens.Count -ne 1 -or $screens[0].ObjTypeCode -ne $screenType -or $screens[0].ObjName -ceq 'Template' -or $null -ne $screens[0].ContainerId -or $null -ne $screens[0].ContainerType -or $screens[0].DeviceNumber -ne $list.DeviceNumber -or $item.ObjParentTypeCode -ne $screenType -or $item.ContainerId -ne $item.ParentId -or $item.ContainerType -ne $screenType -or $null -eq $item.Layer -or $item.Layer -lt 0 -or $item.Layer -gt 31){throw 'TextList consumers must be direct ordinary-screen members; Group, Popup and Template consumers are unsupported'}
        Assert-SmartAuditedDevice $screens[0].ScreenDeviceType
        $layers=Invoke-SmartNative $Context layerRead @{layerBlob=$screens[0].LayerBlob}
        Assert-SmartUniqueLayerMember $layers ([Guid]$consumerId) ([int]$item.Layer)
        $nativeRef=@($listConsumers|Where-Object {$_.sourceId -eq $consumerId -and $_.provenance -ceq 'native/controls' -and $_.path -ceq 'TextList' -and $_.nativeType -ceq $names[0]})
        $ownerEdges=@($listConsumers|Where-Object sourceId -eq $consumerId)
        $backRef=@($ownerEdges|Where-Object provenance -ceq 'sqlBackReference')
        if($ownerEdges.Count -ne 2 -or $nativeRef.Count -ne 1 -or $backRef.Count -ne 1 -or @($ownerEdges|Where-Object targetTypeCode -ne $listType).Count){throw 'Each SymbolicIO consumer must have only one native TextList handle and one exact SQL BackReference; extra or duplicate edges are unsupported'}
        $consumerRows.Add([pscustomobject]@{id=$consumerId;metadataSha256=Get-SmartOwnedTextObjectDigest $item;screenId=$screens[0].ObjId;screenSha256=Get-SmartOwnedTextObjectDigest $screens[0];layerSlot=([int]$item.Layer+1)})
    }
    $languages=@(Invoke-SmartQuery $Context 'SELECT b.ObjName AS name,l.LanguageNumber AS number FROM dbo.HmiBasicTable b JOIN dbo.HmiProjectLanguageTable l ON l.Id=b.ObjId AND l.FkColSessionId=b.SessionId WHERE b.SessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0 AND l.LanguageNumber>=0 ORDER BY l.LanguageNumber;')
    if($languages.Count -ne 1 -or $languages[0].number -notin (0..31) -or [string]::IsNullOrWhiteSpace($languages[0].name)){throw 'TextList label replacement supports one existing project language'}
    $slots=@($languages|ForEach-Object {[pscustomobject]@{name=[string]$_.name;number=[int]$_.number}})
    $native=Invoke-SmartNative $Context ownedTextRead @{textHashtable=$text.TextHashtable;miscellaneousHashtable=$text.MiscellaneousHashtable;languageSlots=$slots}
    if($native.decoded -ne $true -or $native.NativeRoundtripEqual -ne $true -or $native.MiscellaneousHashtable -cne $text.MiscellaneousHashtable -or $native.rawTextHashtableSha256 -cne (Get-SmartPatchBlobDigest $text.TextHashtable)){throw 'Native TextList label bytes or metadata failed exact readback'}
    foreach($n in 0..3){if($null -eq $text.("Hashcode$n") -or $text.("Hashcode$n") -ne $native.Hashcodes[$n]){throw 'TextList label native hash cache differs'}}
    foreach($n in 0..31){if($text.("Language$n") -cne $native.LanguageColumns.("Language$n")){throw 'TextList label language cache differs'}}
    if($null -eq $ExpectedTextHashtable){if($native.rawTextHashtableSha256 -cne $Spec.rawTextHashtableSha256){throw 'TextList label raw TextHashtable preimage differs'}}elseif($text.TextHashtable -cne $ExpectedTextHashtable -or $native.plainText -cne $Spec.afterText){throw 'TextList replacement bytes or plain label differ from the exact plan'}
    if(($text.MaxLength -gt 0 -and $Spec.afterText.Length -gt $text.MaxLength) -or ($text.IsMultiline -ne $true -and $Spec.afterText -match '[\r\n]')){throw 'New label exceeds stored length or multiline policy'}
    $stableText=[ordered]@{};foreach($property in $text.PSObject.Properties){if($property.Name -cnotmatch '^(TextHashtable|Hashcode[0-3]|Language([0-9]|[12][0-9]|3[01]))$'){$stableText[$property.Name]=$property.Value}}
    return [pscustomobject]@{Evidence=[pscustomobject]@{scope='existing TextList single-value label affecting all declared SymbolicIO consumers';listId=$listId;rangeId=$rangeId;textId=$textId;listSha256=Get-SmartOwnedTextObjectDigest $list;rangesSha256=Get-SmartOwnedTextObjectDigest $ranges;folderSha256=Get-SmartOwnedTextObjectDigest $folders[0];textMetadataSha256=Get-SmartOwnedTextObjectDigest $stableText;textConsumers=$textConsumers;rangeConsumers=$rangeConsumers;listConsumers=$listConsumers;consumerRows=$consumerRows.ToArray();languageSlots=$slots};Row=$text;Native=$native;LanguageSlots=$slots}
}

function New-SmartTextListPatchPlan {
    param($Context,$Spec)
    Assert-SmartTextListPatchSpec $Spec
    $target=Get-SmartTextListTarget $Context $Spec $null
    $built=Invoke-SmartNative $Context ownedTextBuild @{textHashtable=$target.Row.TextHashtable;miscellaneousHashtable=$target.Row.MiscellaneousHashtable;languageSlots=@($target.LanguageSlots);afterText=$Spec.afterText}
    if($built.decoded -ne $true -or $built.NativeRoundtripEqual -ne $true -or $built.beforeTextHashtableSha256 -cne $Spec.rawTextHashtableSha256 -or $built.plainText -cne $Spec.afterText -or $built.MiscellaneousHashtable -cne $target.Row.MiscellaneousHashtable){throw 'Native list-label rewrite failed exact before/after metadata checks'}
    $before=[ordered]@{};$after=[ordered]@{}
    foreach($field in @('TextHashtable')+@(0..3|ForEach-Object {"Hashcode$_"})+@(0..31|ForEach-Object {"Language$_"})){
        $value=if($field -ceq 'TextHashtable'){$built.TextHashtable}elseif($field -like 'Hashcode*'){[int]$built.Hashcodes[[int]$field.Substring(8)]}else{$built.LanguageColumns.$field}
        if($target.Row.$field -cne $value){$before[$field]=$target.Row.$field;$after[$field]=$value}
    }
    if(-not $after.Contains('TextHashtable')){throw 'TextList label rewrite must change the native TextHashtable'}
    [pscustomobject]@{Spec=$Spec;Target=$target.Evidence;Changes=@([pscustomobject]@{Table='dbo.HmiTextTable';Key=[ordered]@{Id=[Guid]$Spec.textId;FkColSessionId=[int16]-1};Before=$before;After=$after;Kind='Update'})}
}

function Invoke-SmartTextListPatchPlan {
    param($Context,$Plan)
    if(-not $Context.Transaction){throw 'TextList mutation requires the runner-owned transaction'}
    $current=New-SmartTextListPatchPlan $Context $Plan.Spec
    if((Get-SmartOwnedTextObjectDigest $current.Target) -cne (Get-SmartOwnedTextObjectDigest $Plan.Target) -or (Get-SmartOwnedTextObjectDigest $current.Changes) -cne (Get-SmartOwnedTextObjectDigest $Plan.Changes)){throw 'TextList plan differs from the current exact target or changes'}
    $parameters=@{id=[Guid]$Plan.Spec.textId};$set=[Collections.Generic.List[string]]::new();$where=[Collections.Generic.List[string]]::new()
    foreach($field in $current.Changes[0].After.Keys){
        if($field -cnotmatch '^(TextHashtable|Hashcode[0-3]|Language([0-9]|[12][0-9]|3[01]))$'){throw 'List-label update escaped its exact text cache fields'}
        $old=$current.Changes[0].Before[$field];$new=$current.Changes[0].After[$field]
        if($field -ceq 'TextHashtable'){
            $parameters["old_$field"]=[Convert]::FromBase64String($old);$parameters["new_$field"]=[Convert]::FromBase64String($new)
            $where.Add("DATALENGTH([$field])=DATALENGTH(@old_$field) AND CONVERT(varbinary(max),[$field])=@old_$field")
        }else{
            $parameters["old_$field"]=$old;$parameters["new_$field"]=$new
            if($null -eq $old){$where.Add("[$field] IS NULL")}elseif($field -like 'Language*'){$where.Add("DATALENGTH([$field])=DATALENGTH(@old_$field) AND CONVERT(varbinary(max),[$field])=CONVERT(varbinary(max),@old_$field)")}else{$where.Add("[$field]=@old_$field")}
        }
        $set.Add("[$field]=@new_$field")
    }
    $sql='UPDATE dbo.HmiTextTable SET '+($set -join ',')+' WHERE Id=@id AND FkColSessionId=-1 AND '+($where -join ' AND ')+';'
    if((Invoke-SmartNonQuery $Context $sql $parameters) -ne 1){throw 'TextList label full cache/blob preimage changed or update was not exactly one row'}
}

function Test-SmartTextListPatchReadback {
    param($Context,$Plan)
    $actual=Get-SmartTextListTarget $Context $Plan.Spec $Plan.Changes[0].After.TextHashtable
    if((Get-SmartOwnedTextObjectDigest $actual.Evidence) -cne (Get-SmartOwnedTextObjectDigest $Plan.Target)){throw 'List/ranges/consumers/bindings or preserved text metadata changed outside the label'}
    foreach($field in $Plan.Changes[0].After.Keys){if($actual.Row.$field -cne $Plan.Changes[0].After[$field]){throw "List-label native cache readback differs at $field"}}
    [pscustomobject]@{all_passed=$true;list_id=$Plan.Spec.listId;range_id=$Plan.Spec.rangeId;text_id=$Plan.Spec.textId;plain_text=$actual.Native.plainText;raw_text_hashtable_sha256=$actual.Native.rawTextHashtableSha256;observed=$actual.Evidence;engineering_host_loaded=$false;compiled=$false}
}
