# SPDX-License-Identifier: MIT
#requires -Version 7.0
$ErrorActionPreference = 'Stop'
$source = Join-Path (Split-Path $PSScriptRoot -Parent) 'skills/wincc-smart-offline-engineering'
$tempParent = (Get-Item -LiteralPath ([IO.Path]::GetTempPath())).FullName.TrimEnd([IO.Path]::DirectorySeparatorChar)
$tempName = 'smart-skill-update-' + [guid]::NewGuid().ToString('N')
$copy = Join-Path $tempParent $tempName
$entry = Join-Path $copy 'scripts/Test-SmartSkillUpdate.ps1'
$receipt = Join-Path $copy 'references/installed-upstream-commit.txt'
$web = 'https://github.com/SuperWater925/wincc-smart-offline-engineering-skill'
$compareApi = 'https://api.github.com/repos/SuperWater925/wincc-smart-offline-engineering-skill/compare'
$tagSha = 'a' * 40
$tipSha = 'b' * 40
$pinnedSha = 'c' * 40
$mock = @{
    Requests = [Collections.Generic.List[string]]::new()
    Status = 'identical'
    Base = $tagSha
}

function Invoke-RestMethod($Uri) {
    $mock.Requests.Add([string]$Uri)
    if ($mock.Status -eq 'offline') { throw 'Synthetic offline request' }
    $commits = @()
    if ($mock.Status -eq 'ahead') {
        $commits = @(
            @{ sha = ('d' * 40); commit = @{ message = "First change`n`nDetails" } }
            @{ sha = $tipSha; commit = @{ message = 'Second change' } }
        )
    }
    return [pscustomobject]@{
        status = $mock.Status
        base_commit = @{ sha = $mock.Base }
        ahead_by = $commits.Count
        total_commits = $commits.Count
        commits = $commits
        files = @(@{ filename = 'README.md' })
    }
}

function Assert-Check([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Invoke-Case([string]$Status, [string]$Ref, [string]$ExpectedState) {
    $mock.Status = $Status
    $mock.Requests.Clear()
    $result = & $entry | ConvertFrom-Json
    Assert-Check ($result.state -eq $ExpectedState) "$Status with '$Ref' returned $($result.state): $($result.reason)"
    if ($Ref) {
        Assert-Check ($mock.Requests.Count -eq 1 -and $mock.Requests[0] -eq "$compareApi/$Ref...HEAD") "Unexpected GitHub requests: $($mock.Requests)"
    } else {
        Assert-Check ($mock.Requests.Count -eq 0) 'Invalid receipt caused a network request'
    }
    return $result
}

$originalPath = $env:PATH
try {
    Copy-Item -LiteralPath $source -Destination $copy -Recurse
    $env:PATH = $copy  # No git executable available to the fallback in this test.
    $version = (Get-Content -LiteralPath (Join-Path $copy 'references/upstream-version.txt') -Raw).Trim()
    Assert-Check ($version -match '^v\d+\.\d+\.\d+$') 'Missing release tag'
    Assert-Check (!(Test-Path -LiteralPath (Join-Path $copy '.git'))) 'Fixture must be a plain directory installation'
    Assert-Check (!(Test-Path -LiteralPath $receipt)) 'Public skill includes a machine-local install receipt'
    $same = Invoke-Case 'identical' $version 'current'
    Assert-Check ($same.installed_commit -eq $tagSha -and $same.upstream_commit -eq $tagSha) 'Tag was not resolved to the installed commit'

    $ahead = Invoke-Case 'ahead' $version 'update_available'
    Assert-Check ($ahead.upstream_commit -eq $tipSha -and $ahead.commit_count -eq 2) 'Wrong target or number of new commits'
    Assert-Check ($ahead.compare_url -eq "$web/compare/$tagSha...$tipSha") 'User comparison link is not pinned to the verified commits'
    Assert-Check (($ahead.commit_titles -join '|') -ceq 'First change|Second change') 'Expected the first line of each commit message'
    Assert-Check ($ahead.changed_files -contains 'README.md') 'Expected changed-file summary'
    foreach ($relationship in 'behind', 'diverged') {
        $null = Invoke-Case $relationship $version 'history_mismatch'
    }
    $null = Invoke-Case 'offline' $version 'unavailable'
    Assert-Check (!(Test-Path -LiteralPath $receipt)) 'Read-only checks created a receipt'

    Set-Content -LiteralPath $receipt -Value $pinnedSha
    $mock.Base = $pinnedSha
    $pinned = Invoke-Case 'identical' $pinnedSha 'current'
    Assert-Check ($pinned.installed_commit -eq $pinnedSha) 'Local receipt did not take precedence over the release tag'
    Set-Content -LiteralPath $receipt -Value 'invalid'
    $null = Invoke-Case 'identical' '' 'unavailable'
    Assert-Check ((Get-Content -LiteralPath $receipt -Raw).Trim() -ceq 'invalid') 'Check changed an invalid receipt'
    'PASS: plain-copy tag, update summary, behind, diverged, offline, pinned receipt, invalid receipt'
} finally {
    $env:PATH = $originalPath
    if (Test-Path -LiteralPath $copy) {
        $resolved = (Resolve-Path -LiteralPath $copy).ProviderPath
        if ((Split-Path $resolved -Parent) -ne $tempParent -or (Split-Path $resolved -Leaf) -ne $tempName) {
            throw "Unexpected fixture path: $resolved"
        }
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
