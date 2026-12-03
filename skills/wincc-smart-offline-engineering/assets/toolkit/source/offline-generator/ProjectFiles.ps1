# SPDX-License-Identifier: MIT
function Assert-SmartPlainPath {
    param([string]$Path)
    for ($current = [IO.Path]::GetFullPath($Path); $current; $current = [IO.Path]::GetDirectoryName($current)) {
        if ((Test-Path -LiteralPath $current) -and
            ((Get-Item -LiteralPath $current -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Reparse points are unsupported on protected paths: $current"
        }
    }
}

function Test-SmartPathWithin {
    param([string]$Path,[string]$Directory)
    $base = $Directory.TrimEnd('\','/')
    return $Path.Equals($base,[StringComparison]::OrdinalIgnoreCase) -or
        $Path.StartsWith($base + [IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)
}

function Get-SmartStreamHash {
    param([IO.Stream]$Stream)
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Stream))
}

function Get-SmartFileRecord {
    param([string]$Path)
    Assert-SmartPlainPath $Path
    $stream = [IO.File]::Open($Path,'Open','Read','Read')
    try {
        [pscustomobject]@{name=[IO.Path]::GetFileName($Path);path=$Path;bytes=$stream.Length;sha256=(Get-SmartStreamHash $stream)}
    } finally { $stream.Dispose() }
}

function Get-SmartProjectFilePaths {
    param([string]$ProjectPath)
    $project = [IO.Path]::GetFullPath($ProjectPath)
    Assert-SmartPlainPath $project
    if ([IO.Path]::GetExtension($project) -ine '.hmismart') { throw 'Project must be .hmismart' }
    $folder = Split-Path $project -Parent
    $base = [IO.Path]::GetFileNameWithoutExtension($project)
    $log = Join-Path $folder ($base + '_log.ldfsmart')
    if (-not (Test-Path -LiteralPath $project -PathType Leaf)) { throw 'Project file missing' }
    if (-not (Test-Path -LiteralPath $log -PathType Leaf)) { throw 'Matching _log.ldfsmart is required; do not rebuild a missing log' }
    $project
    $log
    Get-ChildItem -LiteralPath $folder -Force -File |
        Where-Object { $_.Extension -ieq '.data' -and ($_.BaseName -ieq $base -or $_.Name.StartsWith($base+'_',[StringComparison]::OrdinalIgnoreCase)) } |
        Sort-Object Name | ForEach-Object { $_.FullName }
}

function Get-SmartProjectManifest {
    param([string]$ProjectPath)
    foreach ($path in Get-SmartProjectFilePaths $ProjectPath) { Get-SmartFileRecord $path }
}

function Assert-SmartFileManifest {
    param($Expected,$Actual,[switch]$NamesOnly)
    if (@($Expected).Count -ne @($Actual).Count) { throw 'File set membership changed' }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($record in $Expected) {
        if (-not $seen.Add($record.name)) { throw "Duplicate file in expected manifest: $($record.name)" }
        $match = @($Actual | Where-Object { $_.name -ceq $record.name })
        if ($match.Count -ne 1 -or (-not $NamesOnly -and ($match[0].sha256 -cne $record.sha256 -or $match[0].bytes -ne $record.bytes))) {
            throw "File set no longer matches manifest: $($record.name)"
        }
    }
}

function Copy-SmartVerifiedFile {
    param($Record,[string]$Destination)
    Assert-SmartPlainPath $Destination
    $reader = [IO.File]::Open($Record.path,'Open','Read','Read')
    try {
        $before = Get-SmartStreamHash $reader
        if ($before -cne $Record.sha256 -or $reader.Length -ne $Record.bytes) { throw "Input changed before copy: $($Record.path)" }
        $reader.Position = 0
        $writer = [IO.File]::Open($Destination,'CreateNew','Write','None')
        try { $reader.CopyTo($writer) } finally { $writer.Dispose() }
        $copy = Get-SmartFileRecord $Destination
        $reader.Position = 0
        if ($copy.sha256 -cne $before -or (Get-SmartStreamHash $reader) -cne $before) { throw "Source/copy hash protection failed: $($Record.name)" }
        $copy
    } finally { $reader.Dispose() }
}

function Copy-SmartProjectFiles {
    param([string]$ProjectPath,[string]$Destination,$Manifest)
    if ($null -eq $Manifest) { $Manifest = @(Get-SmartProjectManifest $ProjectPath) }
    $held = [Collections.Generic.List[IO.FileStream]]::new()
    try {
        $actual = @(foreach ($path in Get-SmartProjectFilePaths $ProjectPath) {
            Assert-SmartPlainPath $path
            $stream = [IO.File]::Open($path,'Open','Read','Read')
            $held.Add($stream)
            [pscustomobject]@{name=[IO.Path]::GetFileName($path);path=$path;bytes=$stream.Length;sha256=(Get-SmartStreamHash $stream)}
        })
        Assert-SmartFileManifest $Manifest $actual
        foreach ($record in $actual) {
            $expected = $Manifest | Where-Object { $_.name -ceq $record.name }
            if ($expected.path -ine $record.path) { throw "Manifest path does not identify this project's file: $($record.name)" }
        }
        $copied = @(foreach ($record in $actual) { Copy-SmartVerifiedFile $record (Join-Path $Destination $record.name) })
        $copiedProject = Join-Path $Destination ([IO.Path]::GetFileName($ProjectPath))
        Assert-SmartFileManifest $actual @(Get-SmartProjectManifest $ProjectPath)
        Assert-SmartFileManifest $actual @(Get-SmartProjectManifest $copiedProject)
        return $copied
    } finally {
        foreach ($stream in $held) { $stream.Dispose() }
    }
}

function Get-SmartToolkitManifest {
    param([string]$Root)
    Assert-SmartPlainPath $Root
    foreach ($relative in @('Database.ps1','Generate-Project.ps1','ProjectFiles.ps1','Install.ps1')) {
        Get-SmartToolkitRecord $Root (Join-Path $Root $relative)
    }
    foreach ($subfolder in @('modules','NativeInterop')) {
        $folder = Join-Path $Root $subfolder
        Assert-SmartPlainPath $folder
        foreach ($file in Get-ChildItem -LiteralPath $folder -Force -File | Sort-Object Name) {
            if (($subfolder -eq 'modules' -and $file.Extension -eq '.ps1') -or
                ($subfolder -eq 'NativeInterop' -and ($file.Extension -in @('.cs','.csproj') -or $file.Name -eq 'NuGet.Config'))) {
                Get-SmartToolkitRecord $Root $file.FullName
            }
        }
    }
}

function Get-SmartToolkitRecord {
    param([string]$Root,[string]$Path)
    $record = Get-SmartFileRecord $Path
    $record.name = [IO.Path]::GetRelativePath($Root,$Path)
    return $record
}

function Copy-SmartToolkit {
    param([string]$Root,[string]$Destination,$Manifest)
    if ($null -eq $Manifest) { $Manifest = @(Get-SmartToolkitManifest $Root) }
    foreach ($record in $Manifest) {
        $target = Join-Path $Destination $record.name
        New-Item -ItemType Directory -Path (Split-Path $target -Parent) -Force | Out-Null
        Copy-SmartVerifiedFile $record $target | Out-Null
    }
    Assert-SmartFileManifest $Manifest @(Get-SmartToolkitManifest $Root)
    Assert-SmartFileManifest $Manifest @(Get-SmartToolkitManifest $Destination)
}

function Assert-SmartCoordination {
    param([string]$ProjectPath,[string]$Directory)
    if (-not $Directory) { return }
    Assert-SmartPlainPath $Directory
    if (-not (Test-Path -LiteralPath $Directory -PathType Container)) { throw 'Supplied coordination directory is missing' }
    foreach ($file in Get-ChildItem -LiteralPath $Directory -Filter '*.lock.json' -Force -File) {
        Assert-SmartPlainPath $file.FullName
        $lock = Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($lock.data_file -and [IO.Path]::GetFullPath($lock.data_file) -ieq $ProjectPath -and
            ($lock.offline_access_allowed -isnot [bool] -or -not $lock.offline_access_allowed)) {
            throw "Project is reserved for GUI or lock is invalid: $($file.FullName)"
        }
    }
}
