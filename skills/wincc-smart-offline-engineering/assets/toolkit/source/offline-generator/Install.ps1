# SPDX-License-Identifier: MIT
function Get-SmartInstallMetadata {
    param([string]$InstallRoot)
    $components = @(foreach ($stem in @(
        'Common.Base','Common.Interfaces','Common.InterfacesUI','VersionStore.Interfaces','Managers/VersionStore.LogFileManager',
        'Common.Utils.Serialization','Text.Interfaces','Database.Conversion','Transformers/HmiBasicTransformer','Dynamics.Interfaces',
        'GraphX.GraphXTypes','Managers/GraphX.GraphXManager','GraphXWeb.RenderLayer','DeviceProxies/Device.SLPV1ColorI06_V5021',
        'Common.Utils.TextsAndFonts','Message.Interfaces'
    )) {
        $record = [ordered]@{component=$stem;present=$false;compatible=$false}
        if ($InstallRoot) {
            $path = Join-Path $InstallRoot ($stem + '.dll')
            $record.present = Test-Path -LiteralPath $path -PathType Leaf
            if ($record.present) {
                try {
                    $record.product_version = [Diagnostics.FileVersionInfo]::GetVersionInfo($path).ProductVersion
                    $assembly = [Reflection.AssemblyName]::GetAssemblyName($path)
                    $record.assembly_identity = $assembly.FullName
                    $record.assembly_version = $assembly.Version.ToString()
                    $record.sha256 = (Get-SmartFileRecord $path).sha256
                    $record.compatible = $record.product_version -ceq '5.0.2.1' -and $record.assembly_version -ceq '500.201.0.0' -and
                        $assembly.Name -ceq [IO.Path]::GetFileName($stem)
                } catch { $record.error = $_.Exception.Message }
            }
        }
        [pscustomobject]$record
    })
    [pscustomobject]@{
        requested_root=$InstallRoot;expected_product_version='5.0.2.1';expected_assembly_version='500.201.0.0'
        metadata_compatible=(@($components | Where-Object { -not $_.compatible }).Count -eq 0);components=$components
        dotnet_path=(Get-Command dotnet.exe -ErrorAction SilentlyContinue).Source
        localdb_path=(Get-Command SqlLocalDB.exe -ErrorAction SilentlyContinue).Source
    }
}

function Assert-SmartInstallMetadata {
    param($Metadata)
    if (-not $Metadata.metadata_compatible) {
        $unsupported = @($Metadata.components | Where-Object { -not $_.compatible } | ForEach-Object component)
        throw ('Explicit SMART V5 5.0.2.1 / 500.201.0.0 data components required; missing or incompatible: ' + ($unsupported -join ', '))
    }
    if (-not $Metadata.dotnet_path -or -not $Metadata.localdb_path) { throw 'dotnet.exe and SqlLocalDB.exe are required' }
}

function Assert-SmartAuditedDevice {
    param([string]$DeviceType)
    if ($DeviceType -cne 'Siemens.Simatic.Hmi.Utah.Device.DeviceProxy_SLPV1ColorI06_V5021') {
        throw "Unsupported target device contract: $DeviceType"
    }
}

function Get-SmartAuditedFont {
    param($Context,[Guid]$FontId,$LanguageSlot)
    if ($FontId -eq [Guid]::Empty -or $null -eq $LanguageSlot -or $LanguageSlot.number -notin (0..31)) { throw 'Font or active language slot is invalid' }
    $column = 'Language' + [int]$LanguageSlot.number
    $fonts = @(Invoke-SmartQuery $Context "SELECT f.[$column] AS FontDescription FROM dbo.HmiFontListTable f JOIN dbo.HmiBasicTable b ON b.ObjId=f.Id AND b.SessionId=f.FkColSessionId WHERE f.Id=@id AND f.FkColSessionId=-1 AND b.Deleted=0 AND b.Destroyed=0;" @{id=$FontId})
    if ($fonts.Count -ne 1 -or -not $fonts[0].FontDescription) { throw "Shared font/descriptor missing for active slot $column" }
    $audit = Invoke-SmartNative -Context $Context -Operation fontRead -Payload @{fontDescription=$fonts[0].FontDescription}
    if ($audit.decoded -ne $true) { throw 'Native font descriptor audit failed' }
    [pscustomobject]@{id=$FontId;language=$LanguageSlot;native=$audit}
}
