# SPDX-License-Identifier: MIT
# Executable synthetic query/native contracts. No SQL connection, vendor codec,
# engineering host, GUI or device operation is created by this test.
$ErrorActionPreference='Stop'
$kit=Join-Path (Split-Path $PSScriptRoot -Parent) 'skills/wincc-smart-offline-engineering/assets/toolkit/source/offline-generator'
. (Join-Path $kit 'Database.ps1')
. (Join-Path $kit 'Install.ps1')
. (Join-Path $kit 'modules/Inventory.ps1')
. (Join-Path $kit 'modules/ExactPatch.ps1')
. (Join-Path $kit 'modules/OwnedTextPatch.ps1')
. (Join-Path $kit 'modules/TextListPatch.ps1')
$checks=[Collections.Generic.List[string]]::new()
function Check([string]$Name,[bool]$Value){if(-not $Value){throw $Name};$checks.Add($Name)}
function Reject([string]$Name,[scriptblock]$Action,[string]$Expected){$message=$null;try{& $Action|Out-Null}catch{$message=$_.Exception.Message};if(-not $message -or $message -notlike "*$Expected*"){throw "$Name expected '$Expected'; got '$message'"};$checks.Add($Name)}
function Copy-Value($Value){ConvertFrom-Json (ConvertTo-Json -InputObject $Value -Depth 30)}
function Encode([string]$Text){[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Text))}
function Ref([int]$Type,[Guid]$Id){[Convert]::ToBase64String([BitConverter]::GetBytes($Type)+$Id.ToByteArray())}
$listId=[Guid]::NewGuid();$rangeId=[Guid]::NewGuid();$textId=[Guid]::NewGuid();$folderId=[Guid]::NewGuid();$screenId=[Guid]::NewGuid();$firstId=[Guid]::NewGuid();$secondId=[Guid]::NewGuid();$otherId=[Guid]::NewGuid()
$names=@('Siemens.Simatic.Hmi.Utah.Text.HmiTextList','Siemens.Simatic.Hmi.Utah.Text.HmiTextImageRange','Siemens.Simatic.Hmi.Utah.Text.HmiText','Siemens.Simatic.Hmi.Utah.Project.HmiFolder','Siemens.Simatic.Hmi.Utah.GraphX.HmiScreenItem','Siemens.Simatic.Hmi.Utah.GraphX.HmiScreen')
$typeRows=@(for($n=0;$n -lt $names.Count;$n++){[pscustomobject]@{TypeCode=$n+1;TypeName=$names[$n]}})
$context=[pscustomobject]@{Transaction=[object]::new();OutputDirectory=$null}
function Reset-Fixture {
    $script:updates=0;$script:stale=$false;$script:badNative=$false;$script:badBuild=$false;$script:rangeBackrefs=@()
    $script:list=[pscustomobject]@{ObjId=$listId;ObjTypeCode=1;ListType='TextList';ListRange='Decimal';EntriesCount=1;ParentId=$folderId;ObjParentTypeCode=4;DeviceNumber=1;ContainerId=$null;ContainerType=$null;ForwardRefs=(Ref 2 $rangeId)}
    $script:folder=[pscustomobject]@{ObjId=$folderId;ObjTypeCode=4;DeviceNumber=1}
    $script:range=[pscustomobject]@{ObjId=$rangeId;ObjTypeCode=2;ParentId=$listId;ObjParentTypeCode=1;ContainerId=$listId;ContainerType=1;DeviceNumber=1;RangeType=16;RangeFrom=7;RangeTo=7;EntryHandleType=3;EntryHandleId=$textId;ForwardRefs=$null}
    $script:ranges=@($script:range)
    $script:text=[pscustomobject]@{ObjId=$textId;Id=$textId;ObjTypeCode=3;ParentId=$rangeId;ObjParentTypeCode=2;ContainerId=$listId;ContainerType=1;DeviceNumber=1;ForwardRefs=$null;TextType='Others';IsFormattedText=$true;IsHiddenText=$false;IsSystemMessageText=$false;IsMultiline=$true;MaxLength=0;HmiFontListId=$null;TextHashtable=(Encode 'before');MiscellaneousHashtable='AQID';Hashcode0=1;Hashcode1=2;Hashcode2=3;Hashcode3=4;Language0='before'}
    foreach($n in 1..31){$script:text|Add-Member -NotePropertyName "Language$n" -NotePropertyValue $null}
    $script:rangeChildren=@([pscustomobject]@{ObjId=$textId});$script:textChildren=@()
    $script:screen=[pscustomobject]@{ObjId=$screenId;ObjTypeCode=6;ObjName='UserPage';Number=1;ContainerId=$null;ContainerType=$null;DeviceNumber=1;LayerBlob='BAUG';ScreenDeviceType='Siemens.Simatic.Hmi.Utah.Device.DeviceProxy_SLPV1ColorI06_V5021'}
    $script:items=@([pscustomobject]@{ObjId=$firstId;ObjTypeCode=5;HmiSubType='SymbolicIOField';ParentId=$screenId;ObjParentTypeCode=6;ContainerId=$screenId;ContainerType=6;DeviceNumber=1;Layer=0;LocationX=20;SizeX=100;ByteBlob=(Encode 'tag-trigger-font-1');ForwardRefs=$null},[pscustomobject]@{ObjId=$secondId;ObjTypeCode=5;HmiSubType='SymbolicIOField';ParentId=$screenId;ObjParentTypeCode=6;ContainerId=$screenId;ContainerType=6;DeviceNumber=1;Layer=1;LocationX=160;SizeX=100;ByteBlob=(Encode 'tag-trigger-font-2');ForwardRefs=$null})
    $script:layers=[Collections.Generic.List[object]]::new();foreach($n in 0..32){$script:layers.Add([string[]]@())};$script:layers[1]=[string[]]@($firstId);$script:layers[2]=[string[]]@($secondId)
    $script:languages=@([pscustomobject]@{name='zh-CN';number=0})
    $script:textEdges=@([pscustomobject]@{sourceId=$rangeId;targetId=$textId;targetTypeCode=3;provenance='textListRange';path='EntryHandleId';resolved=$true},[pscustomobject]@{sourceId=$rangeId;targetId=$textId;targetTypeCode=3;provenance='sqlGuidColumn';path='HmiTextImageRangeTable.EntryHandleId';resolved=$true})
    $script:rangeEdges=@([pscustomobject]@{sourceId=$listId;targetId=$rangeId;targetTypeCode=2;provenance='typedForwardRefs';path='ForwardRefs';resolved=$true})
    $script:listEdges=@(foreach($ownerId in @($firstId,$secondId)){[pscustomobject]@{sourceId=$ownerId;targetId=$listId;targetTypeCode=1;provenance='native/controls';path='TextList';nativeType=$names[0];resolved=$true};[pscustomobject]@{sourceId=$ownerId;targetId=$listId;targetTypeCode=1;provenance='sqlBackReference';path=[string]$ownerId;resolved=$true}})
    $script:auditComplete=$true
    $script:spec=[pscustomobject]@{version=1;operation='replaceTextListEntry';listId=[string]$listId;rangeId=[string]$rangeId;textId=[string]$textId;rawTextHashtableSha256=(Get-SmartPatchBlobDigest $script:text.TextHashtable);afterText='after <label> & 中文';expectedConsumerIds=@([string]$firstId,[string]$secondId)}
}
function Invoke-SmartQuery($Context,[string]$Sql,$Parameters){
    if($Sql -match 'FROM dbo.HmiTypeTable'){return Copy-Value $typeRows}
    if($Sql -match 'HmiProjectLanguageTable'){return Copy-Value $script:languages}
    if($Sql -match 'JOIN dbo.HmiTextListTable'){return Copy-Value $script:list}
    if($Sql -match 'JOIN dbo.HmiTextImageRangeTable'){return Copy-Value $script:ranges}
    if($Sql -match 'JOIN dbo.HmiTextTable'){return Copy-Value $script:text}
    if($Sql -match 'JOIN dbo.HmiScreenItemTable'){return Copy-Value @($script:items|Where-Object ObjId -eq $Parameters.id)}
    if($Sql -match 'JOIN dbo.HmiScreenTable'){if($script:screen.Number -gt 0 -and $Parameters.id -eq $screenId){return Copy-Value $script:screen};return}
    if($Sql -match 'HmiBackReferenceTable'){return Copy-Value $script:rangeBackrefs}
    if($Sql -match 'WHERE ParentId=@id'){if($Parameters.id -eq $rangeId){return Copy-Value $script:rangeChildren};if($Parameters.id -eq $textId){return Copy-Value $script:textChildren}}
    if($Sql -match 'FROM dbo.HmiBasicTable WHERE ObjId=@id'){return Copy-Value $script:folder}
    throw "Unexpected TextList fixture SQL: $Sql"
}
function Get-SmartResourceConsumerAudit($Context,[Guid]$TargetId){if($TargetId -ne $textId){throw 'Wrong label consumer target'};[pscustomobject]@{complete=$script:auditComplete;consumers=(Copy-Value $script:textEdges);referenceEdges=(Copy-Value @($script:textEdges+$script:rangeEdges+$script:listEdges));issues=@();coverage=@{scope='synthetic fixed V5021 declared reference protocol'}}}
function Invoke-SmartNative($Context,[string]$Operation,$Payload){
    if($Operation -ceq 'layerRead'){return [pscustomobject]@{decoded=$true;layers=$script:layers.ToArray()}}
    if($Operation -cnotin @('ownedTextRead','ownedTextBuild')){throw "Unexpected TextList fixture native operation: $Operation"}
    $plain=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Payload.textHashtable));$beforePlain=$plain
    $hashes=if($plain -ceq 'before'){@(1,2,3,4)}else{@(5,6,7,8)}
    if($Operation -ceq 'ownedTextBuild'){if($Payload.afterText -ceq $plain){throw 'must change the plain text'};$plain=$Payload.afterText;$hashes=@(5,6,7,8)}
    $cache=[ordered]@{};foreach($n in 0..31){$cache["Language$n"]=if($n -eq 0){$plain}else{$null}}
    [pscustomobject]@{decoded=$true;NativeRoundtripEqual=(-not $script:badNative -and -not ($Operation -ceq 'ownedTextBuild' -and $script:badBuild));plainText=$plain;TextHashtable=(Encode $plain);MiscellaneousHashtable=$Payload.miscellaneousHashtable;Hashcodes=$hashes;LanguageColumns=$cache;rawTextHashtableSha256=(Get-SmartPatchBlobDigest (Encode $plain));beforeTextHashtableSha256=(Get-SmartPatchBlobDigest (Encode $beforePlain))}
}
function Invoke-SmartNonQuery($Context,[string]$Sql,$Parameters){
    if($Sql -notmatch '^UPDATE dbo.HmiTextTable SET ' -or $Sql -notmatch 'WHERE Id=@id AND FkColSessionId=-1' -or $Sql -notmatch 'DATALENGTH\(\[TextHashtable\]\)=DATALENGTH\(@old_TextHashtable\)' -or $Sql -notmatch 'CONVERT\(varbinary\(max\),\[TextHashtable\]\)=@old_TextHashtable' -or $Parameters.id -ne $textId){throw 'List-label update escaped exact row/blob/length preimage'}
    if($script:stale){return 0}
    foreach($key in @($Parameters.Keys|Where-Object {$_ -like 'old_*'})){$field=$key.Substring(4);$old=if($field -ceq 'TextHashtable'){[Convert]::ToBase64String($Parameters[$key])}else{$Parameters[$key]};if($script:text.$field -cne $old){return 0}}
    foreach($key in @($Parameters.Keys|Where-Object {$_ -like 'new_*'})){$field=$key.Substring(4);if($field -cnotmatch '^(TextHashtable|Hashcode[0-3]|Language([0-9]|[12][0-9]|3[01]))$'){throw 'List-label update changed noncache fields'};$script:text.$field=if($field -ceq 'TextHashtable'){[Convert]::ToBase64String($Parameters[$key])}else{$Parameters[$key]}}
    $script:updates++;return 1
}
Reset-Fixture
$beforeDependencies=Get-SmartOwnedTextObjectDigest @($script:list,$script:ranges,$script:items,$script:screen)
$plan=New-SmartTextListPatchPlan $context $spec
Check 'Planning changes one existing Text row with only blob/hash/active cache' ($script:updates -eq 0 -and $plan.Changes.Count -eq 1 -and $plan.Changes[0].Table -ceq 'dbo.HmiTextTable' -and $plan.Changes[0].Key.Id -eq $textId -and $plan.Changes[0].After.Count -eq 6 -and $plan.Target.consumerRows.Count -eq 2)
Invoke-SmartTextListPatchPlan $context $plan
$readback=Test-SmartTextListPatchReadback $context $plan
Check 'Write/readback synchronize all four hashes, full blob and 32 language caches' ($script:updates -eq 1 -and $readback.all_passed -and $script:text.Language0 -ceq $spec.afterText -and $script:text.Hashcode0 -eq 5 -and $script:text.Hashcode3 -eq 8 -and @((1..31)|Where-Object {$null -ne $script:text.("Language$_")}).Count -eq 0)
Check 'List/ranges/consumers/tag-trigger-font bytes/layout and Misc are preserved' ($beforeDependencies -ceq (Get-SmartOwnedTextObjectDigest @($script:list,$script:ranges,$script:items,$script:screen)) -and $script:text.MiscellaneousHashtable -ceq 'AQID' -and $script:text.HmiFontListId -eq $null)
$cases=@(
    @('wrong raw hash',{$script:spec.rawTextHashtableSha256='A'*64},'raw TextHashtable preimage'),
    @('consumer omitted',{$script:spec.expectedConsumerIds=@([string]$firstId)},'consumer IDs differ'),
    @('extra expected consumer',{$script:spec.expectedConsumerIds+=([string]$otherId)},'consumer IDs differ'),
    @('duplicate expected consumer',{$script:spec.expectedConsumerIds+=([string]$firstId)},'must be unique'),
    @('unknown list consumer edge',{$script:listEdges+=([pscustomobject]@{sourceId=$firstId;targetId=$listId;targetTypeCode=1;provenance='unknown';resolved=$true})},'extra or duplicate edges'),
    @('typed list consumer edge',{$script:listEdges+=([pscustomobject]@{sourceId=$firstId;targetId=$listId;targetTypeCode=1;provenance='typedForwardRefs';resolved=$true})},'extra or duplicate edges'),
    @('duplicate backref edge',{$script:listEdges+=($script:listEdges|Where-Object provenance -ceq 'sqlBackReference'|Select-Object -First 1)},'extra or duplicate edges'),
    @('wrong native handle path',{$script:listEdges[0].path='Other'},'one native TextList'),
    @('wrong list edge type',{$script:listEdges[0].targetTypeCode=99},'one native TextList'),
    @('unresolved consumer',{$script:listEdges[0].resolved=$false},'unavailable or unresolved'),
    @('shared label text',{$script:textEdges+=([pscustomobject]@{sourceId=$otherId;targetId=$textId;provenance='textListRange';resolved=$true})},'Label Text is shared'),
    @('duplicate label edge',{$script:textEdges+=($script:textEdges[0])},'Label Text is shared'),
    @('range external consumer',{$script:rangeEdges+=([pscustomobject]@{sourceId=$otherId;targetId=$rangeId;provenance='typedForwardRefs';resolved=$true})},'Range has consumers outside'),
    @('range or text backref',{$script:rangeBackrefs=@([pscustomobject]@{ObjSource=$textId;ObjDest=$rangeId})},'additional BackReferences'),
    @('incomplete audit',{$script:auditComplete=$false},'declared reference observation'),
    @('wrong selected range',{$script:spec.rangeId=[string]$otherId},'Range/Text pair'),
    @('range interval',{$script:range.RangeTo=8},'single-value native text ranges'),
    @('unsupported range type',{$script:range.RangeType=17},'single-value native text ranges'),
    @('fractional range',{$script:range.RangeFrom=7.5;$script:range.RangeTo=7.5},'single-value native text ranges'),
    @('duplicate range value',{$r=Copy-Value $script:range;$r.ObjId=$otherId;$script:ranges+=($r);$script:list.EntriesCount=2},'single-value native text ranges'),
    @('missing range count',{$script:list.EntriesCount=2},'EntriesCount differs'),
    @('duplicate list membership',{$script:list.ForwardRefs=[Convert]::ToBase64String([Convert]::FromBase64String((Ref 2 $rangeId))+[Convert]::FromBase64String((Ref 2 $rangeId)))},'membership is incomplete or duplicated'),
    @('nondecimal list',{$script:list.ListRange='Bit'},'existing Decimal TextList'),
    @('text wrong parent',{$script:text.ParentId=$otherId},'Range-owned plain formatted Text'),
    @('text has font override',{$script:text.HmiFontListId=$otherId},'Range-owned plain formatted Text'),
    @('text has children',{$script:textChildren=@([pscustomobject]@{ObjId=$otherId})},'childless Text'),
    @('unsupported device',{$script:screen.ScreenDeviceType='unsupported'},'Unsupported target device'),
    @('consumer wrong device',{$script:items[0].DeviceNumber=2},'same-device SymbolicIOField'),
    @('wrong consumer subtype',{$script:items[0].HmiSubType='IOField'},'same-device SymbolicIOField'),
    @('missing layer member',{$script:layers[1]=[string[]]@()},'exactly once'),
    @('duplicate layer member',{$script:layers[3]=[string[]]@($firstId)},'exactly once'),
    @('wrong layer count',{$script:layers.RemoveAt(32)},'33 slots'),
    @('template consumer',{$script:screen.ObjName='Template'},'direct ordinary-screen'),
    @('popup consumer',{$script:screen.ObjTypeCode=99},'direct ordinary-screen'),
    @('nonnumbered page',{$script:screen.Number=0},'direct ordinary-screen'),
    @('group consumer',{$script:items[0].ParentId=$otherId},'direct ordinary-screen'),
    @('stale hash cache',{$script:text.Hashcode2=99},'native hash cache differs'),
    @('stale active search cache',{$script:text.Language0='stale'},'language cache differs'),
    @('stale inactive cache',{$script:text.Language31='unexpected'},'language cache differs'),
    @('multiple project languages',{$script:languages+=([pscustomobject]@{name='en-US';number=1})},'one existing project language'),
    @('native read failure',{$script:badNative=$true},'failed exact readback'),
    @('native build failure',{$script:badBuild=$true},'rewrite failed exact'),
    @('no-op text',{$script:spec.afterText='before'},'must change the plain text'),
    @('length policy',{$script:text.MaxLength=3},'length or multiline'),
    @('multiline policy',{$script:text.IsMultiline=$false;$script:spec.afterText="a`nb"},'length or multiline')
)
foreach($case in $cases){Reset-Fixture;& $case[1];Reject $case[0] {New-SmartTextListPatchPlan $context $spec} $case[2];Check "$($case[0]) refuses before UPDATE" ($script:updates -eq 0)}
foreach($case in @(@('boolean operation',{$script:spec.operation=$true},'operation replaceTextListEntry'),@('boolean label',{$script:spec.afterText=$true},'plain text'),@('boolean version',{$script:spec.version=$true},'version 1'),@('invalid XML label',{$script:spec.afterText=[string][char]0},'invalid XML'),@('duplicate identity',{$script:spec.textId=[string]$rangeId},'distinct'),@('unknown spec key',{$script:spec|Add-Member -NotePropertyName extra -NotePropertyValue $true},'exactly'))){Reset-Fixture;& $case[1];Reject $case[0] {Assert-SmartTextListPatchSpec $spec} $case[2]}
Reset-Fixture;$plan=New-SmartTextListPatchPlan $context $spec;$context.Transaction=$null;Reject 'Transaction required before update' {Invoke-SmartTextListPatchPlan $context $plan} 'runner-owned transaction';$context.Transaction=[object]::new()
foreach($tamper in @('cache','table','key','noncache','scope')){Reset-Fixture;$plan=New-SmartTextListPatchPlan $context $spec;switch($tamper){cache{$plan.Changes[0].After.Language0='forged'}table{$plan.Changes[0].Table='dbo.HmiTagTable'}key{$plan.Changes[0].Key.Id=$otherId}noncache{$plan.Changes[0].After['HmiFontListId']=$otherId}scope{$plan.Target.scope='forged'}};Reject "Forged plan $tamper rejected" {Invoke-SmartTextListPatchPlan $context $plan} 'plan differs';Check "Forged $tamper refuses before UPDATE" ($script:updates -eq 0)}
Reset-Fixture;$plan=New-SmartTextListPatchPlan $context $spec;$script:stale=$true;Reject 'Concurrent SQL blob/cache preimage loss rejected' {Invoke-SmartTextListPatchPlan $context $plan} 'preimage changed'
foreach($change in @('binding','range','misc','cache')){Reset-Fixture;$plan=New-SmartTextListPatchPlan $context $spec;Invoke-SmartTextListPatchPlan $context $plan;switch($change){binding{$script:items[0].ByteBlob=Encode 'changed-binding'}range{$script:range.RangeFrom=8;$script:range.RangeTo=8}misc{$script:text.MiscellaneousHashtable='BAUG'}cache{$script:text.Language0='changed'}};Reject "Readback detects changed $change" {Test-SmartTextListPatchReadback $context $plan} $(if($change -eq 'cache'){'language cache differs'}else{'changed outside the label'})}
[pscustomobject]@{passed=$true;assertion_count=$checks.Count;assertions=$checks.ToArray();sql_connected=$false;vendor_loaded=$false;engineering_host_started=$false;scope='Synthetic TextList exact label row changes, consumers/ranges/device/layers/preimage and preservation contracts only; native text codec is mocked'}|ConvertTo-Json -Depth 8
