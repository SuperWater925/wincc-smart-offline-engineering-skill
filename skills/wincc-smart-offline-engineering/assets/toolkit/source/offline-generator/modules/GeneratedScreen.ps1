# SPDX-License-Identifier: MIT
function New-GeneratedScreenPlan {
    param($Context,$ScreenSpec)
    Assert-SmartScreenSpecification $ScreenSpec
    $interactive=@($ScreenSpec.controls | Where-Object {$_.kind -notin @('rectangle','text')})
    if($interactive.Count -eq 0){
        $staticPlan=Add-StaticScreen -Context $Context -ScreenSpec $ScreenSpec -PrepareOnly
        return [pscustomobject]@{Kind='static';ScreenId=$staticPlan.ScreenId;StaticPlan=$staticPlan;Calls=@(Get-StaticScreenProcedureCalls $staticPlan);BackReferences=@($staticPlan.BackReferences)}
    }
    if(-not (Get-Command Add-InteractiveControls -ErrorAction SilentlyContinue)){throw 'Interactive generation module is not available'}
    $staticProperties=[ordered]@{}
    foreach($property in $ScreenSpec.PSObject.Properties){$staticProperties[$property.Name]=$property.Value}
    if($staticProperties.Contains('tags')){$staticProperties.Remove('tags')}
    $staticProperties.controls=@($ScreenSpec.controls | Where-Object {$_.kind -in @('rectangle','text')})
    if($staticProperties.controls.Count -eq 0){throw 'Representative screens require at least one verified static control'}
    $staticPlan=Add-StaticScreen -Context $Context -ScreenSpec ([pscustomobject]$staticProperties) -PrepareOnly
    $interactivePlan=Add-InteractiveControls -Context $Context -StaticPlan $staticPlan -ScreenSpec $ScreenSpec -PrepareOnly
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
    $staticPlan.ScreenParameters.layerBlob=[Convert]::FromBase64String($layerNative.layerBlob)
    $interactivePlan.FinalLayerGuids=$orderedLayers
    [pscustomobject]@{
        Kind='representative';ScreenId=$staticPlan.ScreenId;StaticPlan=$staticPlan;InteractivePlan=$interactivePlan
        Calls=(@(Get-StaticScreenProcedureCalls $staticPlan)+@($interactivePlan.Records))
        BackReferences=(@($staticPlan.BackReferences)+@($interactivePlan.References))
    }
}

function Invoke-GeneratedScreenPlan {
    param($Context,$Plan)
    Invoke-StaticScreenPlan -Context $Context -Plan $Plan.StaticPlan
    if ($Plan.Kind -eq 'representative') { Invoke-InteractiveControlsPlan -Context $Context -StaticPlan $Plan.StaticPlan -Plan $Plan.InteractivePlan }
}

function Test-GeneratedScreenReadback {
    param($Context,$Plan)
    if($Plan.Kind -ne 'representative'){return Test-StaticScreenReadback -Context $Context -Plan $Plan.StaticPlan}
    $staticResult=Test-StaticScreenReadback -Context $Context -Plan $Plan.StaticPlan -ExpectedLayerGuids $Plan.InteractivePlan.FinalLayerGuids -ExpectedItemCount (@($Plan.StaticPlan.Objects).Count+@($Plan.InteractivePlan.Objects).Count)
    Assert-SmartReadbackResult $staticResult
    $interactiveResult=Test-InteractiveControlsReadback -Context $Context -StaticPlan $Plan.StaticPlan -Plan $Plan.InteractivePlan
    Assert-SmartReadbackResult $interactiveResult
    [pscustomobject]@{all_passed=$true;static=$staticResult;interactive=$interactiveResult;engineering_host_loaded=$false;compiled=$false}
}
