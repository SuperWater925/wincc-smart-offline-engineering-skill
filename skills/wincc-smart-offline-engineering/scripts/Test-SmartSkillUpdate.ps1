#requires -Version 7.0
# SPDX-License-Identifier: MIT
$ErrorActionPreference = 'Stop'
$repo = 'https://github.com/SuperWater925/wincc-smart-offline-engineering-skill'
$api = 'https://api.github.com/repos/SuperWater925/wincc-smart-offline-engineering-skill'
$refs = Join-Path $PSScriptRoot '../references'
$shaPattern = '^[0-9a-f]{40}$'

function Compare-WithGit([string]$baseline) {
    # Use the system HTTP proxy on Windows as Invoke-RestMethod does.
    $git = (Get-Command git -CommandType Application -TotalCount 1 -ErrorAction Stop).Source
    $options = @('-c','credential.helper=', '-c','credential.interactive=false',
                 '-c','http.lowSpeedLimit=100', '-c','http.lowSpeedTime=12')
    $proxy = [Net.WebRequest]::GetSystemWebProxy().GetProxy([uri]$repo)
    if ($proxy -and $proxy.Host -ne ([uri]$repo).Host -and -not $proxy.UserInfo) {
        $options += @('-c', "http.proxy=$($proxy.AbsoluteUri)")
    }
    $isTag = $baseline.StartsWith('v')
    $remoteBase = if ($isTag) { "refs/tags/$baseline" } else { $baseline }
    $remoteRefs = & $git @options ls-remote $repo HEAD $remoteBase "$remoteBase^{}"
    if ($LASTEXITCODE) { throw 'Git 无法读取仓库引用。' }
    $oids = @{}
    foreach ($row in $remoteRefs) {
        $oid, $name = $row -split "`t", 2
        if ($name -and $oid -match $shaPattern) { $oids[$name] = $oid }
    }
    $head = $oids['HEAD']
    $base = if (-not $isTag) { $baseline } elseif ($oids["$remoteBase^{}"]) { $oids["$remoteBase^{}"] } else { $oids[$remoteBase] }
    if (-not $head -or -not $base) { throw 'GitHub 缺少默认分支或安装版本标签。' }
    if ($head -eq $base) {
        return @{state='current'; installed_commit=$base; upstream_commit=$head}
    }

    # Fetch the two observed commits into a disposable bare repository.
    $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
    $name = 'smart-skill-compare-' + [guid]::NewGuid().ToString('N')
    $scratch = Join-Path $tempRoot $name
    $null = New-Item -ItemType Directory -Path $scratch -ErrorAction Stop
    try {
        $null = & $git init --bare --quiet $scratch
        if ($LASTEXITCODE) { throw '无法初始化临时 Git 比较目录。' }
        $local = @('--git-dir', $scratch)
        $null = & $git @options @local fetch --quiet --no-tags $repo $head $base
        if ($LASTEXITCODE) { throw '无法获取待比较的提交。' }
        & $git @local merge-base --is-ancestor $base $head
        if ($LASTEXITCODE -eq 1) {
            return @{state='history_mismatch'; installed_commit=$base; upstream_commit=$head; reason='远端提交不继承本机基线。'}
        }
        if ($LASTEXITCODE) { throw '无法核对 Git 历史。' }
        $titles = @(& $git @local log --reverse --format=%s "$base..$head")
        if ($LASTEXITCODE) { throw '无法读取提交说明。' }
        $files = @(& $git -c core.quotePath=false @local diff --name-only $base $head)
        if ($LASTEXITCODE) { throw '无法读取差异文件清单。' }
        return @{state='update_available'; installed_commit=$base; upstream_commit=$head
                 commit_count=$titles.Count; commit_titles=$titles; changed_files=$files; compare_url="$repo/compare/$base...$head"}
    } finally {
        $resolved = (Resolve-Path -LiteralPath $scratch).ProviderPath
        if ([IO.Path]::GetRelativePath($tempRoot, $resolved) -ceq $name) {
            Remove-Item -Recurse -Force -LiteralPath $resolved
        }
    }
}

$result = [ordered]@{state='unavailable'; repository=$repo}
try {
    $receipt = Join-Path $refs 'installed-upstream-commit.txt'
    if (Test-Path -LiteralPath $receipt) {
        $baseline = (Get-Content -LiteralPath $receipt -Raw).Trim()
        if ($baseline -notmatch $shaPattern) { throw '本机安装记录缺少有效的完整提交号。' }
    } else {
        $baseline = (Get-Content -LiteralPath (Join-Path $refs 'upstream-version.txt') -Raw).Trim()
        if ($baseline -notmatch '^v[0-9]+\.[0-9]+\.[0-9]+$') { throw '安装版本标签无效。' }
    }
    $result.installed_ref = $baseline
    $diff = $null
    try {
        $headers = @{'User-Agent'='wincc-smart-offline-engineering'; Accept='application/vnd.github+json'; 'Cache-Control'='no-cache'}
        $diff = Invoke-RestMethod -Uri "$api/compare/$baseline...HEAD" -Headers $headers -TimeoutSec 12
    } catch {
        $apiFailure = $_.Exception.Message
        try {
            $fallback = Compare-WithGit $baseline
            foreach ($key in $fallback.Keys) { $result[$key] = $fallback[$key] }
        } catch {
            throw "GitHub API 查询失败（$apiFailure）。Git 查询失败（$($_.Exception.Message)）。"
        }
    }
    if ($null -ne $diff) {
        $base = $diff.base_commit.sha
        if ($base -notmatch $shaPattern) { throw 'GitHub 未返回有效的基线提交。' }
        $result.installed_commit = $base
        switch ($diff.status) {
            'identical' {
                $result.upstream_commit = $base
                $result.state = 'current'
            }
            'ahead' {
                $commits = @($diff.commits)
                $head = $commits[-1].sha
                if ($head -notmatch $shaPattern -or $diff.ahead_by -lt 1) { throw 'GitHub 未返回有效的更新提交。' }
                $result.upstream_commit = $head
                $result.compare_url = "$repo/compare/$base...$head"
                $result.commit_count = $diff.ahead_by
                $result.commit_titles = @($commits | ForEach-Object { ($_.commit.message -split '\r?\n', 2)[0] })
                $result.changed_files = @($diff.files | ForEach-Object { $_.filename })
                $result.state = 'update_available'
            }
            { $_ -in 'diverged', 'behind' } {
                $result.state = 'history_mismatch'
                $result.reason = "GitHub 提交历史关系为 $($diff.status)。"
            }
            default { throw 'GitHub 未能确认两个提交的先后关系。' }
        }
    } elseif ($result.state -eq 'unavailable') { throw 'GitHub 没有返回比较结果。' }
} catch {
    $result.reason = $_.Exception.Message
}
[pscustomobject]$result | ConvertTo-Json -Depth 4
