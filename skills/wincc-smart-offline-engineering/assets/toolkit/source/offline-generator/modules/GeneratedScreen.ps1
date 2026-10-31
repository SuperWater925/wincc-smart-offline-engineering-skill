# SPDX-License-Identifier: MIT
function Add-GeneratedScreen {
    param($Context,$ScreenSpec)
    Assert-SmartScreenSpecification $ScreenSpec
    $interactive=@($ScreenSpec.controls | Where-Object {$_.kind -notin @('rectangle','text')})
    if($interactive.Count -eq 0){
        $staticPlan=Add-StaticScreen -Context $Context -ScreenSpec $ScreenSpec -PrepareOnly
        Assert-SmartProcedurePlans -Context $Context -Calls @(Get-StaticScreenProcedureCalls $staticPlan)
        Invoke-StaticScreenPlan -Context $Context -Plan $staticPlan
        return $staticPlan
    }
    if(-not (Get-Command Add-InteractiveControls -ErrorAction SilentlyContinue)){throw 'Interactive generation module is not available'}
    $staticProperties=[ordered]@{}
    foreach($property in $ScreenSpec.PSObject.Properties){$staticProperties[$property.Name]=$property.Value}
    if($staticProperties.Contains('tags')){$staticProperties.Remove('tags')}
    $staticProperties.controls=@($ScreenSpec.controls | Where-Object {$_.kind -in @('rectangle','text')})
    if($staticProperties.controls.Count -eq 0){throw 'Representative screens require at least one verified static control'}
    $staticPlan=Add-StaticScreen -Context $Context -ScreenSpec ([pscustomobject]$staticProperties) -PrepareOnly
    $interactivePlan=Add-InteractiveControls -Context $Context -StaticPlan $staticPlan -ScreenSpec $ScreenSpec -PrepareOnly
    $calls=@(Get-StaticScreenProcedureCalls $staticPlan)+@($interactivePlan.Records)
    Assert-SmartProcedurePlans -Context $Context -Calls $calls
    Invoke-StaticScreenPlan -Context $Context -Plan $staticPlan
    Invoke-InteractiveControlsPlan -Context $Context -StaticPlan $staticPlan -Plan $interactivePlan
    # Both modules can create objects independently; layer stacking follows the
    # original specification order, including interleaved control kinds.
    $allObjects=@($staticPlan.Objects)+@($interactivePlan.Objects)
    if($allObjects.Count -ne @($ScreenSpec.controls).Count){throw 'Not every specified control was generated'}
    $layers=New-Object 'Collections.Generic.List[object]'
    foreach($index in 0..32){$layers.Add((New-Object 'Collections.Generic.List[Guid]'))}
    foreach($control in $ScreenSpec.controls){
        $matches=@($allObjects | Where-Object {$_.Name -ceq $control.name})
        if($matches.Count -ne 1){throw 'Generated control identity does not match specification'}
        $layers[$matches[0].Layer+1].Add([Guid]$matches[0].Id)
    }
    $orderedLayers=@($layers | ForEach-Object {,@($_.ToArray())})
    $layerNative=Invoke-SmartNative -Context $Context -Operation layerBuild -Payload @{layers=$orderedLayers}
    if(-not $layerNative.semanticRoundtripEqual -or $layerNative.membershipCount -ne $allObjects.Count){throw 'Final specification layer order failed native verification'}
    $layerBytes=[Convert]::FromBase64String($layerNative.layerBlob)
    $changed=Invoke-SmartNonQuery -Context $Context -Sql 'UPDATE dbo.HmiScreenTable SET LayerBlob=@blob WHERE Id=@id AND FkColSessionId=-1;' -Parameters @{blob=$layerBytes;id=[Guid]$staticPlan.ScreenId}
    if($changed -ne 1){throw 'Final new-screen layer order was not saved exactly once'}
    $interactivePlan.FinalLayerGuids=$orderedLayers
    $expected=[ordered]@{}
    foreach($table in $staticPlan.ExpectedTableChanges.Keys){$value=$staticPlan.ExpectedTableChanges[$table];$expected[$table]=@{added=[int]$value.added;removed=[int]$value.removed}}
    foreach($table in $interactivePlan.ExpectedTableChanges.Keys){
        $value=$interactivePlan.ExpectedTableChanges[$table]
        if(-not $expected.Contains($table)){$expected[$table]=@{added=0;removed=0}}
        $expected[$table].added += [int]$value.added
        $expected[$table].removed += [int]$value.removed
    }
    [pscustomobject]@{Kind='representative';ScreenId=$staticPlan.ScreenId;ScreenName=$staticPlan.ScreenName;ScreenNumber=$staticPlan.ScreenNumber;StaticPlan=$staticPlan;InteractivePlan=$interactivePlan;ExpectedTableChanges=$expected}
}

function Test-GeneratedScreenReadback {
    param($Context,$Plan)
    if($Plan.Kind -ne 'representative'){return Test-StaticScreenReadback -Context $Context -Plan $Plan}
    $staticResult=Test-StaticScreenReadback -Context $Context -Plan $Plan.StaticPlan -ExpectedLayerGuids $Plan.InteractivePlan.FinalLayerGuids -ExpectedItemCount (@($Plan.StaticPlan.Objects).Count+@($Plan.InteractivePlan.Objects).Count)
    Assert-SmartReadbackResult $staticResult
    $interactiveResult=Test-InteractiveControlsReadback -Context $Context -StaticPlan $Plan.StaticPlan -Plan $Plan.InteractivePlan
    Assert-SmartReadbackResult $interactiveResult
    [pscustomobject]@{all_passed=$true;static=$staticResult;interactive=$interactiveResult;engineering_host_loaded=$false;compiled=$false}
}
