# SPDX-License-Identifier: MIT
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$TemplatePath,
    [string]$SpecPath,
    [string]$ComparisonPath,
    [ValidateSet('Generate','Preflight','Inventory','Diff','Patch')][string]$Mode='Generate',
    [string]$OutputDirectory,
    [Parameter(Mandatory)][string]$InstallRoot
)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'Database.ps1')
. (Join-Path $PSScriptRoot 'ProjectFiles.ps1')
. (Join-Path $PSScriptRoot 'Install.ps1')
$workspace = [IO.Path]::GetFullPath((Split-Path $PSScriptRoot -Parent))
$template = [IO.Path]::GetFullPath($TemplatePath)
$install = [IO.Path]::GetFullPath($InstallRoot)
$inputs = @($template)
if ($Mode -eq 'Diff') { $inputs += [IO.Path]::GetFullPath($ComparisonPath) }
foreach ($inputPath in $inputs) {
    if (-not (Test-SmartPathWithin $inputPath (Join-Path $workspace 'templates'))) { throw 'Use staged immutable project copies under workspace/templates' }
    Assert-SmartCoordination $inputPath (Join-Path $workspace 'coordination')
}
$metadata = Get-SmartInstallMetadata $install
Assert-SmartInstallMetadata $metadata
$spec = $null
$specRecord = $null
if ($Mode -in @('Generate','Preflight','Patch')) {
    Assert-SmartPlainPath $SpecPath
    $specRecord = Get-SmartFileRecord ([IO.Path]::GetFullPath($SpecPath))
    $spec = Get-Content -LiteralPath $specRecord.path -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-SmartFileManifest @($specRecord) @(Get-SmartFileRecord $specRecord.path)
    if ($Mode -eq 'Patch') {
        . (Join-Path $PSScriptRoot 'modules/ExactPatch.ps1')
        Assert-SmartPatchSpecification -PatchSpec $spec
    } else {
        [void](Assert-SmartInteger $spec.version 'version' 1 1)
        if ($spec.screens -isnot [array] -or $spec.screens.Count -ne 1) { throw 'Generation requires one new screen' }
        Assert-SmartScreenSpecification $spec.screens[0] -RequireTargetTemplates
    }
}
$allowedRuns = Join-Path $workspace 'verification/runs'
if (-not $OutputDirectory) {
    $OutputDirectory = Join-Path $allowedRuns ([DateTime]::UtcNow.ToString('yyyyMMdd_HHmmss')+'_'+[Guid]::NewGuid().ToString('N').Substring(0,8))
}
$runDirectory = [IO.Path]::GetFullPath($OutputDirectory)
Assert-SmartPlainPath $runDirectory
if ($runDirectory -ieq $allowedRuns -or -not (Test-SmartPathWithin $runDirectory $allowedRuns)) { throw 'Output must be a fresh subdirectory under verification/runs' }
if (Test-Path -LiteralPath $runDirectory) { throw 'Refusing to overwrite an existing run directory' }
$reportDirectory = Join-Path $runDirectory 'reports'
$testDirectory = Join-Path $runDirectory $(if ($Mode -in @('Patch','Generate')) {'generated_project'} else {'scratch'})
New-Item -ItemType Directory -Path $reportDirectory,$testDirectory | Out-Null
$projectSets = @(foreach ($index in 0..($inputs.Count-1)) {
    $inputPath = $inputs[$index]
    $destination = $testDirectory
    if ($Mode -eq 'Diff') {
        $destination = Join-Path $testDirectory ([string]$index)
        New-Item -ItemType Directory -Path $destination | Out-Null
    }
    $manifest = @(Get-SmartProjectManifest $inputPath)
    $copies = @(Copy-SmartProjectFiles $inputPath $destination $manifest)
    [pscustomobject]@{source_project=$inputPath;source=$manifest;copies=$copies;copy_project=(Join-Path $destination ([IO.Path]::GetFileName($inputPath)))}
})
Write-SmartJson (Join-Path $reportDirectory 'template_copy_manifest.json') $projectSets
Write-SmartJson (Join-Path $reportDirectory 'component_metadata.json') $metadata
if ($specRecord) { Copy-SmartVerifiedFile $specRecord (Join-Path $reportDirectory 'layout.json') | Out-Null }
$localDbTool = $metadata.localdb_path
$dotnet = $metadata.dotnet_path
$sourceArchive = Join-Path $reportDirectory 'tool_source'
$sourceRecords = @(Get-SmartToolkitManifest $PSScriptRoot)
Copy-SmartToolkit $PSScriptRoot $sourceArchive $sourceRecords
Write-SmartJson (Join-Path $reportDirectory 'tool_source_manifest.json') $sourceRecords
. (Join-Path $sourceArchive 'Database.ps1')
. (Join-Path $sourceArchive 'ProjectFiles.ps1')
. (Join-Path $sourceArchive 'Install.ps1')
$nativeDll = $null
if ($Mode -ne 'Diff') {
    $nativeProject = Join-Path $sourceArchive 'NativeInterop/NativeInterop.csproj'
    $nativeDll = Join-Path $sourceArchive 'NativeInterop/bin/Release/net10.0-windows/NativeInterop.dll'
    $buildLog = @(& $dotnet build $nativeProject --configuration Release --nologo --verbosity minimal --ignore-failed-sources 2>&1 | ForEach-Object { [string]$_ })
    $buildLog | Set-Content -LiteralPath (Join-Path $reportDirectory 'native_build.txt') -Encoding UTF8
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $nativeDll)) { throw 'Native data-only helper build failed' }
}
. (Join-Path $sourceArchive 'modules/StaticScreen.ps1')
. (Join-Path $sourceArchive 'modules/InteractiveControls.ps1')
. (Join-Path $sourceArchive 'modules/GeneratedScreen.ps1')
. (Join-Path $sourceArchive 'modules/ExactChanges.ps1')
if ($Mode -in @('Inventory','Patch')) {
    . (Join-Path $sourceArchive 'modules/Inventory.ps1')
    . (Join-Path $sourceArchive 'modules/ResourceAudit.ps1')
}
if ($Mode -eq 'Patch') { . (Join-Path $sourceArchive 'modules/ExactPatch.ps1') }
$instance = 'CodexHmismartVerify_'+[Guid]::NewGuid().ToString('N').Substring(0,12)
$database = 'CodexSmartWork'
$events = [Collections.Generic.List[object]]::new()
$created = $false
$attached = $false
$connection = $null
$context = $null
$failure = $null
$before = $null
$summary = [ordered]@{
    mode=$Mode;started_utc=[DateTime]::UtcNow.ToString('o');instance=$instance;database=$database;template=$template
    output_project=$(if ($Mode -in @('Generate','Patch')) { $projectSets[0].copy_project });native_cli=$nativeDll
    native_cli_sha256=$(if ($nativeDll) { (Get-SmartFileRecord $nativeDll).sha256 })
    engineering_host_started=$false;engineering_project_loaded=$false;engineering_compiled=$false;runtime_or_download_performed=$false;success=$false
}
function Invoke-OwnLocalDb([string[]]$Arguments){
    $output=@(& $localDbTool @Arguments 2>&1 | ForEach-Object {[string]$_})
    $code=$LASTEXITCODE
    $events.Add([pscustomobject]@{utc=[DateTime]::UtcNow.ToString('o');arguments=$Arguments;exit_code=$code;output=$output})
    Write-SmartJson (Join-Path $reportDirectory 'lifecycle.json') $events.ToArray()
    if($code -ne 0){throw ('LocalDB command failed: '+($Arguments -join ' ')+': '+($output -join ' '))}
    return $output
}
function Attach-GeneratedCopy([string]$ProjectPath) {
    $parent = Split-Path $ProjectPath -Parent
    $logPath = Join-Path $parent ([IO.Path]::GetFileNameWithoutExtension($ProjectPath) + '_log.ldfsmart')
    $data=$ProjectPath.Replace("'","''");$log=$logPath.Replace("'","''")
    # Option 3 reads file-list metadata directly from the scratch primary file.
    # Additional stored SQL files could make ATTACH follow paths beyond the copy.
    $storedFiles = @(Invoke-SmartQuery $context "DBCC CHECKPRIMARYFILE(N'$data', 3) WITH NO_INFOMSGS;")
    Write-SmartJson (Join-Path $reportDirectory ('attach_file_metadata_'+[Guid]::NewGuid().ToString('N')+'.json')) $storedFiles
    if ($storedFiles.Count -ne 2 -or @($storedFiles | Where-Object fileid -eq 1).Count -ne 1 -or
        @($storedFiles | Where-Object fileid -eq 2).Count -ne 1) {
        throw 'Only a standard primary SQL data file and paired SQL log are supported'
    }
    Invoke-SmartNonQuery $context "CREATE DATABASE [$database] ON (FILENAME=N'$data'),(FILENAME=N'$log') FOR ATTACH;" | Out-Null
    $script:attached=$true
    Invoke-SmartNonQuery $context "USE [$database];" | Out-Null
    $attachedFiles = @(Invoke-SmartQuery $context 'SELECT file_id,type,physical_name FROM sys.database_files;')
    $dataRows = @($attachedFiles | Where-Object { $_.file_id -eq 1 -and $_.type -eq 0 -and $_.physical_name -ieq $ProjectPath })
    $logRows = @($attachedFiles | Where-Object { $_.file_id -eq 2 -and $_.type -eq 1 -and $_.physical_name -ieq $logPath })
    if ($attachedFiles.Count -ne 2 -or $dataRows.Count -ne 1 -or $logRows.Count -ne 1) { throw 'Attached files do not match the exact scratch pair' }
}
function Detach-GeneratedCopy {
    Invoke-SmartNonQuery $context 'USE [master];' | Out-Null
    Invoke-SmartNonQuery $context 'EXEC master.dbo.sp_detach_db @dbname=@database;' @{database=$database} | Out-Null
    $script:attached=$false
}
function Invoke-SmartNative {
    param($Context,[Parameter(Mandatory)][string]$Operation,[Parameter(Mandatory)]$Payload)
    if($Operation -notmatch '^[A-Za-z]+$'){throw 'Invalid native operation name'}
    $nativeDirectory=Join-Path $Context.OutputDirectory ('native_'+$Operation+'_'+[Guid]::NewGuid().ToString('N').Substring(0,8))
    New-Item -ItemType Directory -Path $nativeDirectory | Out-Null
    $inputFile=Join-Path $nativeDirectory 'input.json';$outputFile=Join-Path $nativeDirectory 'output.json'
    $types=Get-Content -LiteralPath $Context.TypesMapPath -Raw -Encoding UTF8 | ConvertFrom-Json
    Write-SmartJson $inputFile ([ordered]@{installRoot=$Context.InstallRoot;typeMap=$types;operation=$Operation;payload=$Payload})
    # Start only our own data console, hidden, with a bounded execution time.
    # Quote Windows argv correctly; JSON encoding is not shell quoting.
    $arguments=@($Context.NativeCli,$inputFile,$outputFile | ForEach-Object {'"'+[regex]::Replace([regex]::Replace($_,'(\\*)"','$1$1\"'),'(\\+)$','$1$1')+'"'})
    $process=Start-Process -FilePath $dotnet -ArgumentList $arguments -WindowStyle Hidden -PassThru -RedirectStandardOutput (Join-Path $nativeDirectory 'stdout.txt') -RedirectStandardError (Join-Path $nativeDirectory 'stderr.txt')
    try {
        if(-not $process.WaitForExit(60000)){$process.Kill();throw "Native $Operation exceeded 60 seconds; only its own helper process was stopped"}
        $nativeExit=$process.ExitCode
    } finally {$process.Dispose()}
    if($nativeExit -ne 0 -or -not (Test-Path -LiteralPath $outputFile)){throw "Native $Operation failed; see $nativeDirectory"}
    $result=Get-Content -LiteralPath $outputFile -Raw -Encoding UTF8 | ConvertFrom-Json
    if($result.error){throw "Native $Operation failed: $($result.error)"}
    return $result
}
try {
    $summary.existing_instances_before=@(Invoke-OwnLocalDb @('info'))
    if ($summary.existing_instances_before -contains $instance) { throw 'Disposable instance name collision' }
    Invoke-OwnLocalDb @('create',$instance,'16.0') | Out-Null
    $created=$true
    Invoke-OwnLocalDb @('start',$instance) | Out-Null
    $summary.instance_info=@(Invoke-OwnLocalDb @('info',$instance))
    Add-Type -AssemblyName System.Data
    $connection = [Data.SqlClient.SqlConnection]::new('Data Source=(localdb)\'+$instance+';Initial Catalog=master;Integrated Security=True;Pooling=False;Connect Timeout=30')
    $connection.Open()
    $context = [pscustomobject]@{
        Connection=$connection;Transaction=$null;OutputDirectory=$reportDirectory;NativeCli=$nativeDll;InstallRoot=$install
        TypesMapPath=(Join-Path $reportDirectory 'type_map.json');ProcedureCalls=[Collections.Generic.List[object]]::new()
    }
    Attach-GeneratedCopy $projectSets[0].copy_project
    $version = @(Invoke-SmartQuery $context "SELECT CONVERT(nvarchar(40),SERVERPROPERTY('ProductVersion')) sql_version, DATABASEPROPERTYEX(DB_NAME(),'Version') database_format, DB_NAME() database_name;")
    Write-SmartJson (Join-Path $reportDirectory 'attached_version.json') $version
    if ($version.Count -ne 1 -or $version[0].sql_version -notmatch '^16\.') { throw 'Only SQL Server LocalDB 16 is supported' }
    $before = @(Get-SmartTableSnapshot $context)
    Write-SmartJson (Join-Path $reportDirectory 'snapshot_before.json') $before
    if ($Mode -eq 'Diff') {
        Detach-GeneratedCopy
        Attach-GeneratedCopy $projectSets[1].copy_project
        $after = @(Get-SmartTableSnapshot $context)
        Write-SmartJson (Join-Path $reportDirectory 'snapshot_comparison.json') $after
        $summary.diff_file = Join-Path $reportDirectory 'diff.json'
        $changes = @(Compare-SmartSnapshots $before $after)
        $summary.changed_table_count = $changes.Count
        Write-SmartJson $summary.diff_file $changes
    } else {
        Write-SmartJson $context.TypesMapPath @(Invoke-SmartQuery $context 'SELECT TypeCode,TypeName FROM dbo.HmiTypeTable ORDER BY TypeCode;')
        $context.Transaction = $connection.BeginTransaction([Data.IsolationLevel]::Serializable)
        if ($Mode -eq 'Inventory') {
            $summary.inventory_file = Join-Path $reportDirectory 'inventory.json'
            $inventory = Get-SmartProjectInventory -Context $context
            $inventory | Add-Member -NotePropertyName resourceAudit -NotePropertyValue (Get-SmartResourceAudit -Context $context -Inventory $inventory)
            Write-SmartJson $summary.inventory_file $inventory
        } else {
            if ($Mode -eq 'Patch') {
                $plan = New-SmartExactPatchPlan -Context $context -PatchSpec $spec
                $planRows = @($plan.Changes)
            } else {
                $plan = New-GeneratedScreenPlan -Context $context -ScreenSpec $spec.screens[0]
                Assert-SmartProcedurePlans -Context $context -Calls $plan.Calls
                $planRows = @(Get-SmartProcedureRowChanges $plan.Calls $plan.BackReferences $plan.StaticPlan.ScreenParameters.layerBlob $plan.ScreenId)
            }
            Write-SmartJson (Join-Path $reportDirectory 'generation_plan.json') $plan
            $expected = New-SmartExpectedSnapshot -Context $context -Before $before -Changes $planRows
            Write-SmartJson (Join-Path $reportDirectory 'expected_rows_before_write.json') $expected.Rows
            $summary.exact_plan_prepared = $true
            if ($Mode -eq 'Generate') { Invoke-GeneratedScreenPlan -Context $context -Plan $plan }
            if ($Mode -eq 'Patch') { Invoke-SmartExactPatchPlan -Context $context -Plan $plan | Out-Null }
        }
        $after = @(Get-SmartTableSnapshot $context)
        Write-SmartJson (Join-Path $reportDirectory 'snapshot_after_operation.json') $after
        $changes = @(Compare-SmartSnapshots $before $after)
        Write-SmartJson (Join-Path $reportDirectory 'operation_changes.json') $changes
        if ($Mode -in @('Generate','Patch')) {
            Assert-SmartExactChanges $expected $after
            $summary.expected_changes_verified = $true
            $context.Transaction.Commit()
        } else {
            if ($changes.Count) { throw 'Read-only operation changed user table rows' }
            $context.Transaction.Rollback()
            $summary.no_user_table_changes = $true
        }
        $context.Transaction.Dispose()
        $context.Transaction = $null
        Detach-GeneratedCopy
        Attach-GeneratedCopy $projectSets[0].copy_project
        $reloaded = @(Get-SmartTableSnapshot $context)
        Write-SmartJson (Join-Path $reportDirectory 'snapshot_after_reload.json') $reloaded
        $reloadChanges = @(Compare-SmartSnapshots $after $reloaded)
        Write-SmartJson (Join-Path $reportDirectory 'reload_changes.json') $reloadChanges
        if ($reloadChanges.Count) { throw 'Reload changed user-table contents' }
        $summary.reload_all_tables_identical = $true
        $summary.user_table_count = $reloaded.Count
        $summary.checkdb = @(Invoke-SmartQuery $context "DBCC CHECKDB ([$database]) WITH NO_INFOMSGS;")
        if ($summary.checkdb.Count) { throw 'CHECKDB reported diagnostics' }
        $summary.checkdb_pass = $true
        if ($Mode -eq 'Generate') { $summary.native_readback = Test-GeneratedScreenReadback -Context $context -Plan $plan }
        if ($Mode -eq 'Patch') { $summary.native_readback = Test-SmartExactPatchReadback -Context $context -Plan $plan }
        if ($Mode -in @('Generate','Patch')) { Assert-SmartReadbackResult $summary.native_readback }
        Write-SmartJson (Join-Path $reportDirectory 'native_procedure_calls.json') $context.ProcedureCalls.ToArray()
    }
    $summary.success = $true
} catch {
    $failure = $_
    $summary.error = $_.Exception.ToString()
    $summary.error_stack = $_.ScriptStackTrace
    if ($context -and $context.Transaction) {
        try { $context.Transaction.Rollback(); $summary.transaction_rolled_back=$true }
        catch { $summary.rollback_error=$_.Exception.Message }
        $context.Transaction.Dispose()
        $context.Transaction=$null
        if ($summary.transaction_rolled_back -eq $true -and $before) {
            try {
                $rolledBack = @(Get-SmartTableSnapshot $context)
                Write-SmartJson (Join-Path $reportDirectory 'snapshot_after_rollback.json') $rolledBack
                $rollbackChanges = @(Compare-SmartSnapshots $before $rolledBack)
                Write-SmartJson (Join-Path $reportDirectory 'rollback_changes.json') $rollbackChanges
                $summary.rollback_user_tables_unchanged = $rollbackChanges.Count -eq 0
                if ($rollbackChanges.Count) { $summary.rollback_verification_error = 'User-table rows differ from the full pre-operation baseline after rollback' }
            } catch { $summary.rollback_verification_error=$_.Exception.ToString() }
        }
    }
} finally {
    if ($connection -and $connection.State -eq 'Open') {
        try { if ($attached) { Detach-GeneratedCopy }; $summary.final_detach_succeeded=$true }
        catch { $summary.detach_error=$_.Exception.ToString(); $summary.success=$false }
        $connection.Close()
        $connection.Dispose()
    }
    if ($created) {
        try { Invoke-OwnLocalDb @('stop',$instance) | Out-Null; $summary.instance_stopped=$true }
        catch { $summary.stop_error=$_.Exception.ToString(); $summary.success=$false }
        try { Invoke-OwnLocalDb @('delete',$instance) | Out-Null; $summary.instance_deleted=$true }
        catch { $summary.delete_error=$_.Exception.ToString(); $summary.success=$false }
    }
    $summary.project_files = @(foreach ($set in $projectSets) {
        $record = [ordered]@{source_project=$set.source_project;copy_project=$set.copy_project;source_before=$set.source;copy_before=$set.copies}
        try {
            $record.source_after = @(Get-SmartProjectManifest $set.source_project)
            $record.copy_after = @(Get-SmartProjectManifest $set.copy_project)
            Assert-SmartFileManifest $record.source_before $record.source_after
            Assert-SmartFileManifest $record.copy_before $record.copy_after -NamesOnly
            Assert-SmartFileManifest @($record.copy_before | Where-Object { $_.name.EndsWith('.data',[StringComparison]::OrdinalIgnoreCase) }) @($record.copy_after | Where-Object { $_.name.EndsWith('.data',[StringComparison]::OrdinalIgnoreCase) })
            $record.verified = $true
        } catch { $record.error=$_.Exception.ToString(); $record.verified=$false; $summary.success=$false }
        [pscustomobject]$record
    })
    if ($summary.output_project) { $summary.output_hashes = $summary.project_files[0].copy_after }
    $summary.finished_utc = [DateTime]::UtcNow.ToString('o')
    Write-SmartJson (Join-Path $reportDirectory 'summary.json') $summary
    Write-Output ('Report: '+(Join-Path $reportDirectory 'summary.json'))
}
if ($failure) { throw $failure }
if (-not $summary.success) { throw 'Offline operation or cleanup failed; consult summary.json' }
