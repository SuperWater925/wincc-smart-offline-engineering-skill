# SPDX-License-Identifier: MIT
# Query/native fixtures only. Optional assembly checks call pure XML/cache
# methods and do not construct a serializer or load any Siemens component.
param([string]$NativeAssembly)
$ErrorActionPreference='Stop'
$generator=Join-Path (Split-Path $PSScriptRoot -Parent) 'skills/wincc-smart-offline-engineering/assets/toolkit/source/offline-generator'
. (Join-Path $generator 'Database.ps1')
. (Join-Path $generator 'Install.ps1')
. (Join-Path $generator 'modules/Inventory.ps1')
. (Join-Path $generator 'modules/ExactPatch.ps1')
. (Join-Path $generator 'modules/OwnedTextPatch.ps1')
$checks=[Collections.Generic.List[string]]::new()
function Check([string]$Name,[bool]$Value){if(-not $Value){throw $Name};$checks.Add($Name)}
function Reject([string]$Name,[scriptblock]$Action,[string]$Expected){$message=$null;try{& $Action|Out-Null}catch{$message=$_.Exception.Message};if(-not $message -or $message -notlike "*$Expected*"){throw "$Name expected '$Expected'; got '$message'"};$checks.Add($Name)}
function Copy-Value($Value){ConvertFrom-Json (ConvertTo-Json -InputObject $Value -Depth 30)}
function Encode([string]$Value){[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Value))}
$screenId=[Guid]'00000001-0000-0000-0000-000000000001';$controlId=[Guid]'00000002-0000-0000-0000-000000000002';$textId=[Guid]'00000003-0000-0000-0000-000000000003';$fontId=[Guid]'00000004-0000-0000-0000-000000000004';$backId=[Guid]'00000005-0000-0000-0000-000000000005'
$names=@('Siemens.Simatic.Hmi.Utah.GraphX.HmiScreen','Siemens.Simatic.Hmi.Utah.GraphX.HmiScreenItem','Siemens.Simatic.Hmi.Utah.Text.HmiText','Siemens.Simatic.Hmi.Utah.Text.HmiFontList')
$typeRows=@(for($i=0;$i -lt $names.Count;$i++){[pscustomobject]@{TypeCode=$i+1;TypeName=$names[$i]}})
$context=[pscustomobject]@{Transaction=[object]::new();OutputDirectory=$null}
function Reset-Fixture {
    $script:updates=0;$script:stale=$false;$script:badNative=$false
    $script:screen=[pscustomobject]@{ObjId=$screenId;ObjName='Screen';ObjTypeCode=1;ContainerId=$null;ContainerType=$null;Number=1;DeviceNumber=1;ByteBlob='AQID';LayerBlob='BAUG';ScreenDeviceType='Siemens.Simatic.Hmi.Utah.Device.DeviceProxy_SLPV1ColorI06_V5021'}
    $script:item=[pscustomobject]@{ObjId=$controlId;ObjTypeCode=2;HmiSubType='TextField';ParentId=$screenId;ObjParentTypeCode=1;ContainerId=$screenId;ContainerType=1;DeviceNumber=1;Layer=0;LocationX=20;LocationY=30;SizeX=100;SizeY=40;ByteBlob='BwgJ';ForwardRefs=$null}
    $script:text=[pscustomobject]@{ObjId=$textId;Id=$textId;ObjTypeCode=3;ParentId=$controlId;ObjParentTypeCode=2;ContainerId=$screenId;ContainerType=1;DeviceNumber=1;ForwardRefs=$null;TextType='Screens';IsFormattedText=$true;IsHiddenText=$false;IsSystemMessageText=$false;IsMultiline=$true;MaxLength=0;HmiFontListId=$null;TextHashtable=(Encode 'before');MiscellaneousHashtable='CgsM';Hashcode0=1;Hashcode1=2;Hashcode2=3;Hashcode3=4;Language0='before'}
    foreach($n in 1..31){$script:text|Add-Member -NotePropertyName "Language$n" -NotePropertyValue $null}
    $script:font=[pscustomobject]@{ObjId=$fontId;ObjTypeCode=4;Language0='Arial, 12';Language1=$null}
    $script:fontAudit=[pscustomobject]@{id=$fontId;language=[pscustomobject]@{name='zh-CN';number=0};native=[pscustomobject]@{decoded=$true;font='Arial';height=12}}
    $script:handles=@([pscustomobject]@{property='Text';id=$textId;type=$names[2]},[pscustomobject]@{property='Font';id=$fontId;type=$names[3]})
    $script:children=@([pscustomobject]@{ObjId=$textId});$script:textChildren=@()
    $script:layers=[Collections.Generic.List[object]]::new();foreach($n in 0..32){$script:layers.Add([string[]]@())};$script:layers[1]=[string[]]@($controlId)
    $script:languages=@([pscustomobject]@{name='zh-CN';number=0})
    $script:backrefs=@([pscustomobject]@{BackRefId=$backId;ObjSource=$fontId;ObjDest=$controlId;ObjDestTypeCode=2})
    $script:consumers=[pscustomobject]@{complete=$true;consumers=@([pscustomobject]@{sourceId=$controlId;targetId=$textId;provenance='native/controls';resolved=$true});referenceEdges=@([pscustomobject]@{scope='full graph must not be copied into one-target patch evidence'});issues=@();coverage=[pscustomobject]@{scope='fixture audited reference protocol';opaque=@('unknown')}}
    $script:spec=[pscustomobject]@{version=1;operation='replaceOwnedText';screenId=[string]$screenId;controlId=[string]$controlId;textId=[string]$textId;rawTextHashtableSha256=(Get-SmartPatchBlobDigest $script:text.TextHashtable);afterText='after & <text>'}
}
function Invoke-SmartQuery($Context,[string]$Sql,$Parameters){
    if($Sql -match 'FROM dbo.HmiTypeTable'){return Copy-Value $typeRows}
    if($Sql -match 'HmiProjectLanguageTable'){return Copy-Value $script:languages}
    if($Sql -match 'JOIN dbo.HmiScreenTable'){return Copy-Value $script:screen}
    if($Sql -match 'JOIN dbo.HmiScreenItemTable'){return Copy-Value $script:item}
    if($Sql -match 'JOIN dbo.HmiTextTable'){if($Sql -notmatch 'DATALENGTH\(t.TextHashtable\)<=2097152' -or $Sql -notmatch 'DATALENGTH\(t.MiscellaneousHashtable\)<=2097152'){throw 'Owned Text source blobs were not bounded before materialization'};return Copy-Value $script:text}
    if($Sql -match 'JOIN dbo.HmiFontListTable'){return Copy-Value $script:font}
    if($Sql -match 'HmiBackReferenceTable'){return Copy-Value $script:backrefs}
    if($Sql -match 'WHERE ParentId=@id'){if($Parameters.id -eq $controlId){return Copy-Value $script:children};return Copy-Value $script:textChildren}
    throw "Unexpected fixture SQL: $Sql"
}
function Get-SmartAuditedFont($Context,[Guid]$FontId,$LanguageSlot){return Copy-Value $script:fontAudit}
function Get-SmartResourceConsumerAudit($Context,[Guid]$TargetId){if($TargetId -ne $textId){throw 'Wrong consumer target'};return Copy-Value $script:consumers}
function Invoke-SmartNative($Context,[string]$Operation,$Payload){
    switch($Operation){
        screenRead{return [pscustomobject]@{decoded=$true;number=1;screenWidth=800;screenHeight=480}}
        layerRead{return [pscustomobject]@{decoded=$true;layers=$script:layers.ToArray()}}
        controlRead{return [pscustomobject]@{decoded=$true;objectReferences=(Copy-Value $script:handles)}}
        {$_ -in @('ownedTextRead','ownedTextBuild')}{
            $plain=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Payload.textHashtable));$beforePlain=$plain
            $hashes=if($plain -ceq 'before'){@(1,2,3,4)}else{@(5,6,7,8)}
            if($Operation -ceq 'ownedTextBuild'){if($Payload.afterText -ceq $plain){throw 'must change the plain text'};$plain=$Payload.afterText;$hashes=@(5,6,7,8)}
            $cache=[ordered]@{};foreach($n in 0..31){$cache["Language$n"]=if($n -eq 0){$plain}else{$null}}
            return [pscustomobject]@{decoded=$true;NativeRoundtripEqual=(-not $script:badNative);plainText=$plain;formattedText="<text>$plain</text>";TextHashtable=(Encode $plain);MiscellaneousHashtable=$Payload.miscellaneousHashtable;Hashcodes=$hashes;LanguageColumns=$cache;rawTextHashtableSha256=(Get-SmartPatchBlobDigest (Encode $plain));beforeTextHashtableSha256=(Get-SmartPatchBlobDigest (Encode $beforePlain))}
        }
        default{throw "Unexpected native fixture: $Operation"}
    }
}
function Invoke-SmartNonQuery($Context,[string]$Sql,$Parameters){
    if($Sql -notmatch '^UPDATE dbo.HmiTextTable SET ' -or $Sql -notmatch 'WHERE Id=@id AND FkColSessionId=-1' -or $Sql -notmatch 'CONVERT\(varbinary\(max\),\[TextHashtable\]\)=@old_TextHashtable' -or $Parameters.id -ne $textId){throw 'Update escaped exact text row/blob preimage'}
    if($script:stale){return 0}
    if($Parameters.oldBlobLength -ne [Convert]::FromBase64String($script:text.TextHashtable).Length -or [Convert]::ToBase64String($Parameters.old_TextHashtable) -cne $script:text.TextHashtable){return 0}
    foreach($key in @($Parameters.Keys|Where-Object {$_ -like 'new_*'})){$field=$key.Substring(4);if($field -cnotmatch '^(TextHashtable|Hashcode[0-3]|Language([0-9]|[12][0-9]|3[01]))$'){throw 'Unknown mutable text field'};$script:text.$field=if($field -ceq 'TextHashtable'){[Convert]::ToBase64String($Parameters[$key])}else{$Parameters[$key]}}
    $script:updates++;return 1
}
Reset-Fixture
$plan=New-SmartOwnedTextPatchPlan $context $spec
Check 'Planning is read-only and changes only one existing text row' ($script:updates -eq 0 -and $plan.Changes.Count -eq 1 -and $plan.Changes[0].Table -ceq 'dbo.HmiTextTable' -and $plan.Changes[0].Key.Id -eq $textId -and $plan.Changes[0].After.Count -eq 6)
Check 'Target evidence retains consumer coverage without duplicating the full reference graph' ('referenceEdges' -notin $plan.Target.consumerAudit.PSObject.Properties.Name -and $plan.Target.consumerAudit.complete -and $plan.Target.consumerAudit.coverage.scope -ceq 'fixture audited reference protocol')
Invoke-SmartOwnedTextPatchPlan $context $plan
$readback=Test-SmartOwnedTextPatchReadback $context $plan
Check 'Exact write/readback preserves owner, font, geometry, metadata and consumers' ($script:updates -eq 1 -and $readback.all_passed -and $readback.plain_text -ceq $spec.afterText -and $script:text.MiscellaneousHashtable -ceq 'CgsM' -and $script:item.LocationX -eq 20)
$cases=@(
    @('template screen',{$script:screen.ObjName='Template'},'ordinary numbered screen'),
    @('wrong screen type',{$script:screen.ObjTypeCode=99},'ordinary numbered screen'),
    @('wrong control type',{$script:item.ObjTypeCode=99},'direct ordinary-screen'),
    @('group member',{$script:item.ParentId=$fontId},'direct ordinary-screen'),
    @('wrong device',{$script:item.DeviceNumber=2},'direct ordinary-screen'),
    @('duplicate layer member',{$script:layers[2]=[string[]]@($controlId)},'exactly once'),
    @('invalid layer slots',{$script:layers.RemoveAt(32)},'33 slots'),
    @('wrong native text handle',{$script:handles[0].id=$fontId},'exact static Text and Font'),
    @('extra native handle',{$script:handles+=([pscustomobject]@{property='X';id=$backId;type=$names[2]})},'exact static Text and Font'),
    @('owned dynamic',{$script:children+=([pscustomobject]@{ObjId=$backId})},'must own only'),
    @('text child',{$script:textChildren=@([pscustomobject]@{ObjId=$backId})},'cannot have children'),
    @('text wrong parent',{$script:text.ParentId=$fontId},'parent, container'),
    @('hidden text',{$script:text.IsHiddenText=$true},'static formatted-text'),
    @('nonformatted text',{$script:text.IsFormattedText=$false},'static formatted-text'),
    @('system text',{$script:text.IsSystemMessageText=$true},'static formatted-text'),
    @('wrong font type',{$script:font.ObjTypeCode=99},'mapped FontList'),
    @('missing font backref',{$script:backrefs=@()},'sole typed Font'),
    @('multiple languages',{$script:languages+=([pscustomobject]@{name='en-US';number=1})},'exactly one'),
    @('stale raw sha',{$script:spec.rawTextHashtableSha256='A'*64},'SHA256 preimage'),
    @('stale hash cache',{$script:text.Hashcode0=99},'hashcodes differ'),
    @('stale language cache',{$script:text.Language1='unexpected'},'search cache differs'),
    @('native decode incomplete',{$script:badNative=$true},'readback or original bytes'),
    @('shared consumer',{$script:consumers.consumers+=([pscustomobject]@{sourceId=$backId;provenance='typedForwardRefs';resolved=$true})},'Shared text'),
    @('unresolved consumer',{$script:consumers.consumers[0].resolved=$false},'Shared text'),
    @('incomplete consumer audit',{$script:consumers.complete=$false},'fixed V5021 resource reference protocol'),
    @('missing native consumer',{$script:consumers.consumers[0].provenance='typedForwardRefs'},'native owner handle'),
    @('same text',{$script:spec.afterText='before'},'must change'),
    @('length limit',{$script:text.MaxLength=3},'MaxLength'),
    @('multiline policy',{$script:text.IsMultiline=$false;$script:spec.afterText="line`n2"},'multiline policy')
)
foreach($case in $cases){Reset-Fixture;& $case[1];Reject $case[0] {New-SmartOwnedTextPatchPlan $context $spec} $case[2]}
Reset-Fixture;$spec|Add-Member -NotePropertyName extra -NotePropertyValue $true;Reject 'Unknown spec property rejected' {Assert-SmartOwnedTextPatchSpec $spec} 'exactly'
Reset-Fixture;$spec.afterText=$null;Reject 'Null text rejected' {Assert-SmartOwnedTextPatchSpec $spec} 'plain string'
Reset-Fixture;$spec.afterText=[string][char]0;Reject 'Invalid XML character rejected' {Assert-SmartOwnedTextPatchSpec $spec} 'invalid XML'
Reset-Fixture;$spec.rawTextHashtableSha256=$spec.rawTextHashtableSha256.ToLowerInvariant();Reject 'Lowercase blob digest rejected' {Assert-SmartOwnedTextPatchSpec $spec} 'uppercase SHA256'
Reset-Fixture;$spec.textId=$spec.controlId;Reject 'Duplicate object IDs rejected' {Assert-SmartOwnedTextPatchSpec $spec} 'distinct'
Reset-Fixture;$spec.operation=$true;Reject 'Boolean operation rejected without string coercion' {Assert-SmartOwnedTextPatchSpec $spec} 'operation replaceOwnedText'
Reset-Fixture;$plan=New-SmartOwnedTextPatchPlan $context $spec;$context.Transaction=$null;Reject 'Transaction required' {Invoke-SmartOwnedTextPatchPlan $context $plan} 'runner-owned transaction';$context.Transaction=[object]::new()
Reset-Fixture;$plan=New-SmartOwnedTextPatchPlan $context $spec;$plan.Changes[0].After.Language0='forged';Reject 'Forged plan rejected' {Invoke-SmartOwnedTextPatchPlan $context $plan} 'differs from the current exact'
Reset-Fixture;$plan=New-SmartOwnedTextPatchPlan $context $spec;$script:stale=$true;Reject 'Stale SQL blob preimage rejected' {Invoke-SmartOwnedTextPatchPlan $context $plan} 'preimage changed'
Reset-Fixture;$plan=New-SmartOwnedTextPatchPlan $context $spec;Invoke-SmartOwnedTextPatchPlan $context $plan;$script:item.SizeX++;Reject 'Geometry change detected by readback' {Test-SmartOwnedTextPatchReadback $context $plan} 'changed outside'
Reset-Fixture;$plan=New-SmartOwnedTextPatchPlan $context $spec;Invoke-SmartOwnedTextPatchPlan $context $plan;$script:text.MiscellaneousHashtable='DQ4P';Reject 'Miscellaneous metadata change detected' {Test-SmartOwnedTextPatchReadback $context $plan} 'changed outside'
Reset-Fixture;$plan=New-SmartOwnedTextPatchPlan $context $spec;Invoke-SmartOwnedTextPatchPlan $context $plan;$script:font.Language0='Arial, 14';Reject 'Shared font row change detected' {Test-SmartOwnedTextPatchReadback $context $plan} 'changed outside'
Reset-Fixture;$plan=New-SmartOwnedTextPatchPlan $context $spec;Invoke-SmartOwnedTextPatchPlan $context $plan;$script:fontAudit.native.height=14;Reject 'Font descriptor metric change detected' {Test-SmartOwnedTextPatchReadback $context $plan} 'changed outside'
if($NativeAssembly){
    [void][Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $NativeAssembly).Path)
    Check 'Pure XML recognizes plain Chinese, entities and whitespace' ([SmartOfflineGenerator.OwnedTextNativeOperations]::ReadPlainXml('<text> 空格 &amp; &lt;x&gt; </text>') -ceq ' 空格 & <x> ')
    foreach($xml in @('<text><span>style</span></text>','<text font="Arial">x</text>','<text xmlns="urn:x">x</text>','<text><![CDATA[x]]></text>','<text>x<!--comment--></text>','<?xml version="1.0"?><text>x</text>','<!DOCTYPE text [<!ENTITY x "x">]><text>&x;</text>')){Reject "Unknown formatted XML rejected: $xml" {[SmartOfflineGenerator.OwnedTextNativeOperations]::ReadPlainXml($xml)} ''}
    $emoji=[char]::ConvertFromUtf32(0x1F680);$value=('a'*99)+$emoji+'z'
    Check '100 UTF-16 cache never splits a surrogate pair' ([SmartOfflineGenerator.OwnedTextNativeOperations]::SearchCache($value).Length -eq 99)
    Check 'Cache retains 100 ordinary UTF-16 code units' ([SmartOfflineGenerator.OwnedTextNativeOperations]::SearchCache('中'*101).Length -eq 100)
}
[pscustomobject]@{passed=$true;assertion_count=$checks.Count;assertions=$checks.ToArray();sql_connected=$false;vendor_loaded=$false;scope='Synthetic exact owned-text mutation, consumer refusal and optional pure XML/cache checks; no engineering host'}|ConvertTo-Json -Depth 7
