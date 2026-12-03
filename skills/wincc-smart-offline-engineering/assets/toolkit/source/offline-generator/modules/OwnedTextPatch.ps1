# SPDX-License-Identifier: MIT
# Exact existing-text replacement. Shared text is rejected; no copy-on-write is
# claimed, no new object is created, and no control/font/action/binding is edited.
function Assert-SmartOwnedTextPatchSpec {
    param($Spec)
    Assert-SmartPatchKeys $Spec @('version','operation','screenId','controlId','textId','rawTextHashtableSha256','afterText') 'Owned text patch specification'
    if (($Spec.version -isnot [int] -and $Spec.version -isnot [long]) -or $Spec.version -ne 1 -or $Spec.operation -isnot [string] -or $Spec.operation -cne 'replaceOwnedText') { throw 'Owned text patch requires version 1 and operation replaceOwnedText' }
    $seen = [Collections.Generic.HashSet[Guid]]::new()
    foreach ($field in @('screenId','controlId','textId')) {
        $id = [Guid]::Empty
        if (($Spec.$field -isnot [string] -and $Spec.$field -isnot [Guid]) -or -not [Guid]::TryParseExact([string]$Spec.$field,'D',[ref]$id) -or $id -eq [Guid]::Empty -or -not $seen.Add($id)) { throw 'Owned text IDs must be distinct nonempty hyphenated GUIDs' }
    }
    if ($Spec.rawTextHashtableSha256 -isnot [string] -or $Spec.rawTextHashtableSha256 -cnotmatch '^[0-9A-F]{64}$') { throw 'rawTextHashtableSha256 must be the exact uppercase SHA256 of the stored native blob' }
    if ($Spec.afterText -isnot [string] -or $Spec.afterText.Length -gt 262144) { throw 'afterText must be a plain string of at most 262144 UTF-16 code units' }
    try { [void][Xml.XmlConvert]::VerifyXmlChars($Spec.afterText) } catch { throw 'afterText contains invalid XML characters or an unpaired surrogate' }
}

function Get-SmartOwnedTextObjectDigest {
    param($Value)
    $json = ConvertTo-Json -InputObject $Value -Depth 30 -Compress
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($json)))
}

function Get-SmartOwnedTextConsumerEvidence {
    param($Context,[Guid]$TextId,[Guid]$OwnerId)
    # Certify the fixed V5021 reference protocol (GUID columns, typed/backrefs,
    # screen/item/dynamic/parameter native handles). The auditor separately lists
    # opaque surfaces outside this protocol; it must not claim a whole-file proof.
    if (-not (Get-Command Get-SmartResourceConsumerAudit -ErrorAction SilentlyContinue)) { throw 'Audited-protocol resource consumer auditor is unavailable; owned text replacement cannot proceed' }
    $audit = Get-SmartResourceConsumerAudit $Context $TextId
    if ($audit.complete -ne $true -or @($audit.issues).Count) { throw 'A complete audit of the fixed V5021 resource reference protocol is required for owned text replacement' }
    $consumers = @($audit.consumers | Where-Object { $null -ne $_ })
    if (-not $consumers.Count -or @($consumers | Where-Object { $_.sourceId -ne $OwnerId -or $_.resolved -ne $true }).Count) {
        throw 'Shared text or an unresolved/nonowner consumer is unsupported; copy-on-write is not implemented'
    }
    $native = @($consumers | Where-Object { $_.provenance -like 'native/*' -and $_.sourceId -eq $OwnerId })
    if ($native.Count -ne 1) { throw 'Text must have exactly one certified native owner handle' }
    return [pscustomobject]@{targetId=$TextId;complete=$audit.complete;issues=$audit.issues;consumers=$audit.consumers;coverage=$audit.coverage;limitation=$audit.limitation}
}

function Get-SmartOwnedTextTarget {
    param($Context,$Spec,[AllowNull()]$ExpectedTextHashtable)
    $screenId = [Guid]$Spec.screenId; $controlId = [Guid]$Spec.controlId; $textId = [Guid]$Spec.textId
    $types = @{}
    foreach ($type in @(Invoke-SmartQuery $Context 'SELECT TypeCode,TypeName FROM dbo.HmiTypeTable ORDER BY TypeCode;')) {
        if ($types.ContainsKey([string]$type.TypeName)) { throw 'Native type names must be unique for owned text replacement' }
        $types[[string]$type.TypeName] = $type.TypeCode
    }
    $screenType = $types['Siemens.Simatic.Hmi.Utah.GraphX.HmiScreen']
    $itemType = $types['Siemens.Simatic.Hmi.Utah.GraphX.HmiScreenItem']
    $textType = $types['Siemens.Simatic.Hmi.Utah.Text.HmiText']
    $fontType = $types['Siemens.Simatic.Hmi.Utah.Text.HmiFontList']
    if ($null -eq $screenType -or $null -eq $itemType -or $null -eq $textType -or $null -eq $fontType) { throw 'Owned text replacement requires native Screen, ScreenItem, Text and FontList mappings' }
    $screens = @(Invoke-SmartQuery $Context 'SELECT b.*,s.* FROM dbo.HmiBasicTable b JOIN dbo.HmiScreenTable s ON s.Id=b.ObjId AND s.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0 AND s.Number>0;' @{id=$screenId})
    if ($screens.Count -ne 1 -or $screens[0].ObjTypeCode -ne $screenType -or $screens[0].ObjName -ceq 'Template' -or $screens[0].ContainerId -or $screens[0].ContainerType) { throw 'Owned text replacement requires one live ordinary numbered screen' }
    $screen = $screens[0]; Assert-SmartAuditedDevice $screen.ScreenDeviceType
    $items = @(Invoke-SmartQuery $Context 'SELECT b.*,i.* FROM dbo.HmiBasicTable b JOIN dbo.HmiScreenItemTable i ON i.Id=b.ObjId AND i.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0;' @{id=$controlId})
    if ($items.Count -ne 1) { throw 'Owned text replacement requires one live TextField control' }
    $item = $items[0]
    if ($item.ObjTypeCode -ne $itemType -or $item.HmiSubType -cne 'TextField' -or $item.ParentId -ne $screenId -or $item.ContainerId -ne $screenId -or $item.ObjParentTypeCode -ne $screenType -or $item.ContainerType -ne $screenType -or $item.DeviceNumber -ne $screen.DeviceNumber -or $null -eq $item.Layer -or $item.Layer -lt 0 -or $item.Layer -gt 31) { throw 'TextField must be a direct ordinary-screen member with exact type, device, parent, container and layer' }
    $nativeScreen = Invoke-SmartNative $Context screenRead @{byteBlob=$screen.ByteBlob}
    if (-not $nativeScreen.decoded -or $nativeScreen.screenWidth -lt 1 -or $nativeScreen.screenHeight -lt 1 -or ($null -ne $nativeScreen.number -and $nativeScreen.number -ne $screen.Number)) { throw 'Native screen dimensions or number do not support the text replacement' }
    $layers = Invoke-SmartNative $Context layerRead @{layerBlob=$screen.LayerBlob}
    Assert-SmartUniqueLayerMember $layers $controlId ([int]$item.Layer)
    $nativeItem = Invoke-SmartNative $Context controlRead @{byteBlob=$item.ByteBlob}
    if (-not $nativeItem.decoded) { throw 'Native TextField could not be decoded' }
    $handles = @($nativeItem.objectReferences | Where-Object { $null -ne $_ -and [Guid]$_.id -ne [Guid]::Empty })
    $textHandles = @($handles | Where-Object { $_.property -ceq 'Text' -and $_.type -ceq 'Siemens.Simatic.Hmi.Utah.Text.HmiText' -and [Guid]$_.id -eq $textId })
    $fontHandles = @($handles | Where-Object { $_.property -ceq 'Font' -and $_.type -ceq 'Siemens.Simatic.Hmi.Utah.Text.HmiFontList' })
    if ($handles.Count -ne 2 -or $textHandles.Count -ne 1 -or $fontHandles.Count -ne 1) { throw 'TextField must have only its exact static Text and Font native handles' }
    $fontId = [Guid]$fontHandles[0].id
    $children = @(Invoke-SmartQuery $Context 'SELECT ObjId FROM dbo.HmiBasicTable WHERE ParentId=@id AND SessionId=-1 AND Prototype=0 AND Deleted=0 AND Destroyed=0 ORDER BY ObjId;' @{id=$controlId})
    if ($children.Count -ne 1 -or $children[0].ObjId -ne $textId) { throw 'TextField must own only the specified existing Text; events and dynamics are unsupported' }
    $texts = @(Invoke-SmartQuery $Context 'SELECT b.*,t.* FROM dbo.HmiBasicTable b JOIN dbo.HmiTextTable t ON t.Id=b.ObjId AND t.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0 AND DATALENGTH(t.TextHashtable)<=2097152 AND DATALENGTH(t.MiscellaneousHashtable)<=2097152;' @{id=$textId})
    if ($texts.Count -ne 1) { throw 'Expected one live owned Text row' }
    $text = $texts[0]
    if ($text.ObjTypeCode -ne $textType -or $text.ParentId -ne $controlId -or $text.ObjParentTypeCode -ne $itemType -or $text.ContainerId -ne $screenId -or $text.ContainerType -ne $screenType -or $text.DeviceNumber -ne $screen.DeviceNumber -or $text.TextType -cne 'Screens' -or $text.IsFormattedText -ne $true -or $text.IsHiddenText -ne $false -or $text.IsSystemMessageText -ne $false -or ($text.HmiFontListId -and [Guid]$text.HmiFontListId -ne $fontId)) { throw 'Owned Text parent, container, device, font or static formatted-text shape is unsupported' }
    if (@(Invoke-SmartQuery $Context 'SELECT ObjId FROM dbo.HmiBasicTable WHERE ParentId=@id AND SessionId=-1 AND Prototype=0 AND Deleted=0 AND Destroyed=0;' @{id=$textId}).Count) { throw 'Owned Text cannot have children' }
    $refs = @(ConvertFrom-SmartTypedReferences $item.ForwardRefs)
    if ($refs.Count -and ($refs.Count -ne 2 -or @($refs | Where-Object { $_.id -eq $textId -and $_.typeCode -eq $textType }).Count -ne 1 -or @($refs | Where-Object { $_.id -eq $fontId -and $_.typeCode -eq $fontType }).Count -ne 1)) { throw 'TextField typed forward references are outside the exact static Text/Font pair' }
    if (@(ConvertFrom-SmartTypedReferences $text.ForwardRefs).Count) { throw 'Owned Text cannot reference other objects' }
    $fonts = @(Invoke-SmartQuery $Context 'SELECT b.*,f.* FROM dbo.HmiBasicTable b JOIN dbo.HmiFontListTable f ON f.Id=b.ObjId AND f.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0;' @{id=$fontId})
    if ($fonts.Count -ne 1 -or $fonts[0].ObjTypeCode -ne $fontType) { throw 'Native Font handle must resolve to a live mapped FontList' }
    $backrefs = @(Invoke-SmartQuery $Context 'SELECT BackRefId,ObjSource,ObjDest,ObjDestTypeCode FROM dbo.HmiBackReferenceTable WHERE (ObjSource=@id OR ObjDest=@id) AND Deleted=0 ORDER BY BackRefId;' @{id=$controlId})
    if ($backrefs.Count -ne 1 -or $backrefs[0].ObjSource -ne $fontId -or $backrefs[0].ObjDest -ne $controlId -or $backrefs[0].ObjDestTypeCode -ne $itemType) { throw 'TextField must retain its sole typed Font back-reference' }
    $languages = @(Invoke-SmartQuery $Context 'SELECT b.ObjName AS name,l.LanguageNumber AS number FROM dbo.HmiBasicTable b JOIN dbo.HmiProjectLanguageTable l ON l.Id=b.ObjId AND l.FkColSessionId=b.SessionId WHERE b.SessionId=-1 AND b.Prototype=0 AND b.Deleted=0 AND b.Destroyed=0 AND l.LanguageNumber>=0 ORDER BY l.LanguageNumber;')
    if ($languages.Count -ne 1 -or $languages[0].number -notin (0..31) -or [string]::IsNullOrWhiteSpace($languages[0].name)) { throw 'Owned text replacement supports exactly one existing project language' }
    $slots = @($languages | ForEach-Object { [pscustomobject]@{name=[string]$_.name;number=[int]$_.number} })
    $native = Invoke-SmartNative $Context ownedTextRead @{textHashtable=$text.TextHashtable;miscellaneousHashtable=$text.MiscellaneousHashtable;languageSlots=$slots}
    if (-not $native.decoded -or -not $native.NativeRoundtripEqual -or $native.rawTextHashtableSha256 -cne (Get-SmartPatchBlobDigest $text.TextHashtable) -or $native.MiscellaneousHashtable -cne $text.MiscellaneousHashtable) { throw 'Native owned text readback or original bytes are inconsistent' }
    foreach ($n in 0..3) { if ($null -eq $text.("Hashcode$n") -or $text.("Hashcode$n") -ne $native.Hashcodes[$n]) { throw 'Stored text hashcodes differ from native text' } }
    foreach ($n in 0..31) { if ($text.("Language$n") -cne $native.LanguageColumns.("Language$n")) { throw 'Stored language search cache differs from the exact native text shape' } }
    if ($null -eq $ExpectedTextHashtable) {
        if ($native.rawTextHashtableSha256 -cne $Spec.rawTextHashtableSha256) { throw 'Raw TextHashtable SHA256 preimage differs' }
    } elseif ($text.TextHashtable -cne $ExpectedTextHashtable -or $native.plainText -cne $Spec.afterText) { throw 'Replacement text blob or native plain text differs from the exact plan' }
    if (($text.MaxLength -gt 0 -and $Spec.afterText.Length -gt $text.MaxLength) -or ($text.IsMultiline -ne $true -and $Spec.afterText -match '[\r\n]')) { throw 'Replacement exceeds existing MaxLength or multiline policy' }
    $consumerAudit = Get-SmartOwnedTextConsumerEvidence $Context $textId $controlId
    $fontAudit = Get-SmartAuditedFont $Context $fontId $slots[0]
    $stableText = [ordered]@{}
    foreach ($property in $text.PSObject.Properties) { if ($property.Name -cnotmatch '^(TextHashtable|Hashcode[0-3]|Language([0-9]|[12][0-9]|3[01]))$') { $stableText[$property.Name] = $property.Value } }
    return [pscustomobject]@{
        Evidence = [pscustomobject]@{scope='existing single-owner plain TextField text';screenId=$screenId;controlId=$controlId;textId=$textId;fontId=$fontId;screenSha256=Get-SmartOwnedTextObjectDigest $screen;controlSha256=Get-SmartOwnedTextObjectDigest $item;textMetadataSha256=Get-SmartOwnedTextObjectDigest $stableText;fontSha256=Get-SmartOwnedTextObjectDigest $fonts[0];fontAudit=$fontAudit;backReferenceIds=@($backrefs.BackRefId);consumerAudit=$consumerAudit;languageSlots=$slots}
        Row=$text; Native=$native; LanguageSlots=$slots
    }
}

function New-SmartOwnedTextPatchPlan {
    param($Context,$Spec)
    Assert-SmartOwnedTextPatchSpec $Spec
    $target = Get-SmartOwnedTextTarget $Context $Spec $null
    $built = Invoke-SmartNative $Context ownedTextBuild @{textHashtable=$target.Row.TextHashtable;miscellaneousHashtable=$target.Row.MiscellaneousHashtable;languageSlots=@($target.LanguageSlots);afterText=$Spec.afterText}
    if (-not $built.decoded -or -not $built.NativeRoundtripEqual -or $built.beforeTextHashtableSha256 -cne $Spec.rawTextHashtableSha256 -or $built.plainText -cne $Spec.afterText -or $built.MiscellaneousHashtable -cne $target.Row.MiscellaneousHashtable) { throw 'Native text replacement failed exact before/after or metadata preservation checks' }
    $before = [ordered]@{}; $after = [ordered]@{}
    foreach ($field in @('TextHashtable') + @(0..3 | ForEach-Object { "Hashcode$_" }) + @(0..31 | ForEach-Object { "Language$_" })) {
        $newValue = if ($field -ceq 'TextHashtable') { $built.TextHashtable } elseif ($field -like 'Hashcode*') { [int]$built.Hashcodes[[int]$field.Substring(8)] } else { $built.LanguageColumns.$field }
        if ($target.Row.$field -cne $newValue) { $before[$field]=$target.Row.$field; $after[$field]=$newValue }
    }
    if (-not $after.Contains('TextHashtable')) { throw 'Owned text replacement must change its native TextHashtable' }
    return [pscustomobject]@{Spec=$Spec;Target=$target.Evidence;Changes=@([pscustomobject]@{Table='dbo.HmiTextTable';Key=[ordered]@{Id=[Guid]$Spec.textId;FkColSessionId=[int16]-1};Before=$before;After=$after;Kind='Update'})}
}

function Invoke-SmartOwnedTextPatchPlan {
    param($Context,$Plan)
    if (-not $Context.Transaction) { throw 'Owned text patch requires the runner-owned transaction' }
    $current = New-SmartOwnedTextPatchPlan $Context $Plan.Spec
    if ((Get-SmartOwnedTextObjectDigest $current.Target) -cne (Get-SmartOwnedTextObjectDigest $Plan.Target) -or (Get-SmartOwnedTextObjectDigest $current.Changes) -cne (Get-SmartOwnedTextObjectDigest $Plan.Changes)) { throw 'Owned text plan differs from the current exact target or changes' }
    $parameters = @{id=[Guid]$Plan.Spec.textId}
    $assignments = [Collections.Generic.List[string]]::new(); $conditions=[Collections.Generic.List[string]]::new()
    foreach ($field in $current.Changes[0].After.Keys) {
        if ($field -cnotmatch '^(TextHashtable|Hashcode[0-3]|Language([0-9]|[12][0-9]|3[01]))$') { throw 'Owned text update escaped its audited fields' }
        $old=$current.Changes[0].Before[$field];$new=$current.Changes[0].After[$field]
        $assignments.Add("[$field]=@new_$field")
        if ($field -ceq 'TextHashtable') {
            $parameters["old_$field"]=[Convert]::FromBase64String($old);$parameters["new_$field"]=[Convert]::FromBase64String($new);$parameters.oldBlobLength=$parameters["old_$field"].Length
            $conditions.Add("DATALENGTH([$field])=@oldBlobLength AND CONVERT(varbinary(max),[$field])=@old_$field")
        } else {
            $parameters["new_$field"]=$new
            if ($null -eq $old) { $conditions.Add("[$field] IS NULL") }
            else {
                $parameters["old_$field"]=$old
                if ($field -like 'Language*') { $conditions.Add("DATALENGTH([$field])=DATALENGTH(@old_$field) AND CONVERT(varbinary(max),[$field])=CONVERT(varbinary(max),@old_$field)") }
                else { $conditions.Add("[$field]=@old_$field") }
            }
        }
    }
    $sql='UPDATE dbo.HmiTextTable SET '+($assignments -join ',')+' WHERE Id=@id AND FkColSessionId=-1 AND '+($conditions -join ' AND ')+';'
    if ((Invoke-SmartNonQuery $Context $sql $parameters) -ne 1) { throw 'Owned text preimage changed or update did not affect exactly one row' }
}

function Test-SmartOwnedTextPatchReadback {
    param($Context,$Plan)
    Assert-SmartOwnedTextPatchSpec $Plan.Spec
    $actual = Get-SmartOwnedTextTarget $Context $Plan.Spec $Plan.Changes[0].After.TextHashtable
    if ((Get-SmartOwnedTextObjectDigest $actual.Evidence) -cne (Get-SmartOwnedTextObjectDigest $Plan.Target)) { throw 'Owned text target, font, properties or consumers changed outside the exact text fields' }
    foreach ($field in $Plan.Changes[0].After.Keys) { if ($actual.Row.$field -cne $Plan.Changes[0].After[$field]) { throw "Owned text readback differs at $field" } }
    return [pscustomobject]@{all_passed=$true;screen_id=$Plan.Spec.screenId;control_id=$Plan.Spec.controlId;text_id=$Plan.Spec.textId;observed=$actual.Evidence;plain_text=$actual.Native.plainText;raw_text_hashtable_sha256=$actual.Native.rawTextHashtableSha256;engineering_host_loaded=$false;compiled=$false}
}
