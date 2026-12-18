# SPDX-License-Identifier: MIT
# Atomic multi-operation Patch batching with shared tagRefName / screenRefName symbol resolution,
# per-screen coalesced LayerBlob updates (and direct LayerBlob embedding for newly created screens),
# full 94-table exact-row verification, and per-operation native readback.

function Assert-SmartBatchPatchSpec {
    param($Spec)
    Assert-SmartAllowedKeys $Spec @('version','operation','operations') @('description') 'batch patch specification'
    if (($Spec.version -isnot [int] -and $Spec.version -isnot [long]) -or $Spec.version -ne 1 -or $Spec.operation -cne 'batch') {
        throw 'Batch patch requires version 1 and operation batch'
    }
    $ops = @($Spec.operations)
    if ($ops.Count -lt 1 -or $ops.Count -gt 400) { throw 'Batch patch requires 1..400 sub-operations' }
    $allowedSubOps = @('createScreen','createExternalTag','updateExternalTag','rebindPropertyTag','insertScreenControl','replaceOwnedText','layout')
    foreach ($op in $ops) {
        if ($null -eq $op -or $op.operation -isnot [string] -or $op.operation -cnotin $allowedSubOps) {
            throw "Unsupported batch sub-operation: $($op.operation)"
        }
        Assert-SmartPatchSpecification -PatchSpec $op
    }
}

function New-SmartBatchPatchPlan {
    param($Context, $Spec)
    Assert-SmartBatchPatchSpec $Spec

    $batchState = [pscustomobject]@{
        TagIdByName = @{}
        TagTypeById = @{}
        TagInfoById = @{}
        ScreenIdByName = @{}
        ScreenRowsById = @{}
        ScreenLayers = @{}
        CreatedControlNamesByScreen = @{}
    }

    $subPlans = [Collections.Generic.List[object]]::new()
    $allChanges = [Collections.Generic.List[object]]::new()

    foreach ($opSpec in @($Spec.operations)) {
        $subPlan = switch -Exact ($opSpec.operation) {
            'createScreen' { New-SmartCreateScreenPatchPlan $Context $opSpec $batchState }
            { $_ -in @('createExternalTag','updateExternalTag') } { New-SmartExternalTagPatchPlan $Context $opSpec $batchState }
            { $_ -in @('rebindPropertyTag','insertScreenControl') } { New-SmartControlBindingPatchPlan $Context $opSpec $batchState }
            'replaceOwnedText' { New-SmartOwnedTextPatchPlan $Context $opSpec }
            'layout' { New-SmartExactPatchPlan $Context $opSpec }
            default { throw "Unsupported batch sub-operation: $($opSpec.operation)" }
        }
        $subPlans.Add($subPlan)
        foreach ($ch in @($subPlan.Changes)) { $allChanges.Add($ch) }
    }

    # Finalize coalesced LayerBlob for every modified screen:
    # - New screens created in this batch embed final LayerBlob directly in their spInsertScreen Insert row
    # - Existing screens emit one coalesced Update row
    $layerUpdates = [Collections.Generic.List[object]]::new()
    foreach ($sidKey in ($batchState.ScreenLayers.Keys | Sort-Object)) {
        $ls = $batchState.ScreenLayers[$sidKey]
        if (-not $ls.Dirty) { continue }
        $finalLayers = @($ls.LayerLists | ForEach-Object { ,@($_.ToArray()) })
        $builtLayer = Invoke-SmartNative -Context $Context -Operation layerBuild -Payload @{ layers = $finalLayers }
        if (-not $builtLayer.semanticRoundtripEqual) { throw "Coalesced native LayerBlob build failed for screen $sidKey" }
        $finalBlob = [string]$builtLayer.layerBlob

        if ($ls.IsNewScreen) {
            $csPlan = $ls.CreateScreenPlan
            $csPlan.Calls[0].Parameters.layerBlob = ConvertTo-SmartStaticBytes $finalBlob
            $csPlan.Target.finalLayerBlob = $finalBlob
            foreach ($ch in $allChanges) {
                if ($ch.Table -ceq 'dbo.HmiScreenTable' -and $ch.Kind -ceq 'Insert' -and [Guid]$ch.Key.Id -eq $ls.ScreenId) {
                    $ch.After.LayerBlob = ConvertTo-SmartStaticBytes $finalBlob
                }
            }
        } elseif ($finalBlob -cne $ls.OriginalLayerBlob) {
            $layerUpdates.Add([pscustomobject]@{ ScreenId = $ls.ScreenId; OriginalLayerBlob = $ls.OriginalLayerBlob; FinalLayerBlob = $finalBlob; MembershipCount = $builtLayer.membershipCount })
            $allChanges.Add([pscustomobject]@{
                Table = 'dbo.HmiScreenTable'
                Key = [ordered]@{ Id = $ls.ScreenId; FkColSessionId = [int16]-1 }
                Before = [ordered]@{ LayerBlob = $ls.OriginalLayerBlob }
                After = [ordered]@{ LayerBlob = $finalBlob }
                Kind = 'Update'
            })
        }
    }

    return [pscustomobject]@{
        Spec = $Spec
        Target = [pscustomobject]@{
            scope = 'atomic multi-operation offline batch patch'
            operationCount = $subPlans.Count
            createdScreenCount = $batchState.ScreenIdByName.Count
            createdTagCount = $batchState.TagIdByName.Count
            modifiedScreenLayerCount = $layerUpdates.Count
            totalRowChanges = $allChanges.Count
        }
        SubPlans = $subPlans.ToArray()
        LayerUpdates = $layerUpdates.ToArray()
        Changes = $allChanges.ToArray()
    }
}

function Invoke-SmartBatchPatchPlan {
    param($Context, $Plan)
    if (-not $Context.Transaction) { throw 'Batch patch requires the runner-owned transaction' }

    # Phase 0: Newly created ordinary screens (with final coalesced LayerBlob already embedded)
    foreach ($sub in @($Plan.SubPlans)) {
        if ($sub.Spec.operation -ceq 'createScreen') {
            Invoke-SmartCreateScreenPatchPlan $Context $sub
        }
    }
    # Phase 1: External tags (create/update) so downstream bindings see live tags
    foreach ($sub in @($Plan.SubPlans)) {
        if ($sub.Spec.operation -in @('createExternalTag','updateExternalTag')) {
            Invoke-SmartExternalTagPatchPlan $Context $sub
        }
    }
    # Phase 2: Controls, rebinds, owned text, layout
    foreach ($sub in @($Plan.SubPlans)) {
        switch -Exact ($sub.Spec.operation) {
            'rebindPropertyTag' { Invoke-SmartControlBindingPatchPlan $Context $sub }
            'insertScreenControl' { Invoke-SmartControlBindingPatchPlan $Context $sub -SkipLayerUpdate }
            'replaceOwnedText' { Invoke-SmartOwnedTextPatchPlan $Context $sub }
            'layout' { Invoke-SmartExactPatchPlan $Context $sub }
        }
    }
    # Phase 3: Existing-screen coalesced HmiScreenTable.LayerBlob updates
    foreach ($lu in @($Plan.LayerUpdates)) {
        Invoke-SmartScreenLayerBlobUpdate $Context ([Guid]$lu.ScreenId) ([string]$lu.OriginalLayerBlob) ([string]$lu.FinalLayerBlob)
    }
}

function Test-SmartBatchPatchReadback {
    param($Context, $Plan)
    $modifiedScreenIds = [Collections.Generic.HashSet[Guid]]::new()
    foreach ($lu in @($Plan.LayerUpdates)) { [void]$modifiedScreenIds.Add([Guid]$lu.ScreenId) }
    $results = [Collections.Generic.List[object]]::new()
    foreach ($sub in @($Plan.SubPlans)) {
        $res = switch -Exact ($sub.Spec.operation) {
            'createScreen' { Test-SmartCreateScreenPatchReadback $Context $sub }
            { $_ -in @('createExternalTag','updateExternalTag') } { Test-SmartExternalTagPatchReadback $Context $sub }
            { $_ -in @('rebindPropertyTag','insertScreenControl') } { Test-SmartControlBindingPatchReadback $Context $sub }
            'replaceOwnedText' {
                if ($modifiedScreenIds.Contains([Guid]$sub.Spec.screenId)) {
                    $txRows = @(Invoke-SmartQuery $Context 'SELECT b.*, t.* FROM dbo.HmiBasicTable b JOIN dbo.HmiTextTable t ON t.Id=b.ObjId AND t.FkColSessionId=b.SessionId WHERE b.ObjId=@id AND b.SessionId=-1 AND b.Deleted=0;' @{ id = [Guid]$sub.Spec.textId })
                    if ($txRows.Count -ne 1) { throw "Reloaded owned text $($sub.Spec.textId) missing" }
                    foreach ($field in $sub.Changes[0].After.Keys) {
                        if ($txRows[0].$field -cne $sub.Changes[0].After[$field]) { throw "Batch owned text readback differs at $field" }
                    }
                    $slots = @(Get-SmartSingleLanguageSlots $Context)
                    $nat = Invoke-SmartNative $Context ownedTextRead @{ textHashtable = $txRows[0].TextHashtable; miscellaneousHashtable = $txRows[0].MiscellaneousHashtable; languageSlots = @($slots) }
                    if (-not $nat.decoded -or -not $nat.NativeRoundtripEqual -or $nat.plainText -cne $sub.Spec.afterText) { throw 'Batch owned text native readback mismatch' }
                    [pscustomobject]@{ all_passed = $true; operation = 'replaceOwnedText'; screen_id = $sub.Spec.screenId; control_id = $sub.Spec.controlId; text_id = $sub.Spec.textId; plain_text = $nat.plainText; engineering_host_loaded = $false; compiled = $false }
                } else {
                    Test-SmartOwnedTextPatchReadback $Context $sub
                }
            }
            'layout' {
                if ($modifiedScreenIds.Contains([Guid]$sub.Spec.screenId)) {
                    $itRows = @(Invoke-SmartQuery $Context 'SELECT LocationX, LocationY, SizeX, SizeY FROM dbo.HmiScreenItemTable WHERE Id=@id AND FkColSessionId=-1;' @{ id = [Guid]$sub.Spec.controlId })
                    if ($itRows.Count -ne 1 -or $itRows[0].LocationX -ne $sub.Spec.after.x -or $itRows[0].LocationY -ne $sub.Spec.after.y -or $itRows[0].SizeX -ne $sub.Spec.after.width -or $itRows[0].SizeY -ne $sub.Spec.after.height) {
                        throw "Batch layout readback mismatch on $($sub.Spec.controlId)"
                    }
                    [pscustomobject]@{ all_passed = $true; operation = 'layout'; screen_id = $sub.Spec.screenId; control_id = $sub.Spec.controlId; engineering_host_loaded = $false; compiled = $false }
                } else {
                    Test-SmartExactPatchReadback $Context $sub
                }
            }
        }
        if ($null -eq $res -or $res.all_passed -ne $true) {
            throw "Batch sub-operation readback failed: $($sub.Spec.operation)"
        }
        $results.Add($res)
    }
    foreach ($lu in @($Plan.LayerUpdates)) {
        $scrRows = @(Invoke-SmartQuery $Context 'SELECT LayerBlob FROM dbo.HmiScreenTable WHERE Id=@id AND FkColSessionId=-1;' @{ id = [Guid]$lu.ScreenId })
        if ($scrRows.Count -ne 1 -or $scrRows[0].LayerBlob -cne $lu.FinalLayerBlob) {
            throw "Batch coalesced LayerBlob readback mismatch for screen $($lu.ScreenId)"
        }
        $decoded = Invoke-SmartNative -Context $Context -Operation layerRead -Payload @{ layerBlob = $scrRows[0].LayerBlob }
        if (-not $decoded.decoded -or [int]$decoded.membershipCount -ne [int]$lu.MembershipCount) {
            throw "Batch coalesced LayerBlob native decode mismatch for screen $($lu.ScreenId)"
        }
    }
    return [pscustomobject]@{
        all_passed = $true; operation = 'batch'; sub_operation_count = $results.Count
        modified_screens = @($Plan.LayerUpdates | ForEach-Object { [pscustomobject]@{ screen_id = $_.ScreenId; membership_count = $_.MembershipCount } })
        results = $results.ToArray()
        engineering_host_loaded = $false; compiled = $false
    }
}
