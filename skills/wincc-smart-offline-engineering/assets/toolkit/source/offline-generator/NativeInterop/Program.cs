// SPDX-License-Identifier: MIT
using System.Reflection;
using System.Text.Json;
using SmartOfflineResearch;
using SmartOfflineGenerator;

// This console loads only data serializers. It never starts the HmiES host,
// connects to a database, presents UI, runs Runtime or downloads to a device.
if (args.Length != 2) throw new ArgumentException("Usage: NativeInterop input.json output.json");
var inputPath = Path.GetFullPath(args[0]);
var outputPath = Path.GetFullPath(args[1]);
if (File.Exists(outputPath)) throw new IOException("Refusing to overwrite native evidence output");
Directory.CreateDirectory(Path.GetDirectoryName(outputPath)!);
var options = new JsonSerializerOptions { WriteIndented = true };
try
{
    using var document = JsonDocument.Parse(File.ReadAllText(inputPath).TrimStart('\uFEFF'));
    var root = document.RootElement;
    var install = Path.GetFullPath(root.GetProperty("installRoot").GetString()!);
    var entries = root.GetProperty("typeMap").EnumerateArray().Select(row =>
        new ProjectTypeEntry(row.GetProperty("TypeCode").GetInt32(), row.GetProperty("TypeName").GetString()!)).ToArray();
    var operation = root.GetProperty("operation").GetString()!;
    var payload = root.GetProperty("payload");
    object? result;
    if (operation == "inventoryBatchRead") result = InventoryNativeOperations.Execute(install, entries, payload);
    else if (operation == "resourceBatchRead") result = ResourceAuditNativeOperations.Execute(install, entries, payload);
    else if (operation is "ownedTextBuild" or "ownedTextRead")
    {
        var ownedText = typeof(StaticNativeOperations).Assembly.GetType("SmartOfflineGenerator.OwnedTextNativeOperations")
            ?? throw new NotSupportedException("Owned-text data module is not available");
        result = ownedText.GetMethod("Execute", BindingFlags.Public | BindingFlags.Static)!.Invoke(null, [install, entries, operation, payload]);
    }
    else if (operation == "fontRead") result = TemplateStyleNativeOperations.ReadFont(install, payload);
    else if (operation is "addressRead" or "addressBuild" or "ioPatchBuild" or "switchRead" or "switchBuild" or "screenPatchBuild" or "eventPatchBuild")
        result = EngineeringV4NativeOperations.Execute(install, entries, operation, payload);
    else if (operation is "screenBuild" or "screenRead" or "controlBuild" or "controlRead" or "textBuild" or "textRead" or "layerBuild" or "layerRead")
        result = StaticNativeOperations.Execute(install, entries, operation, payload);
    else
    {
        var interactive = typeof(StaticNativeOperations).Assembly.GetType("SmartOfflineGenerator.InteractiveNativeOperations")
            ?? throw new NotSupportedException("Interactive native module is not available");
        result = interactive.GetMethod("Execute", BindingFlags.Public | BindingFlags.Static)!.Invoke(null, [install, entries, operation, payload]);
    }
    File.WriteAllText(outputPath, JsonSerializer.Serialize(result, options));
    Console.WriteLine(JsonSerializer.Serialize(new { success = true, output = outputPath, engineeringHostStarted = false, sqlConnected = false }));
    return 0;
}
catch (Exception exception)
{
    while (exception is TargetInvocationException && exception.InnerException != null) exception = exception.InnerException;
    File.WriteAllText(outputPath, JsonSerializer.Serialize(new { error = exception.ToString(), engineeringHostStarted = false, sqlConnected = false }, options));
    Console.Error.WriteLine(exception.Message);
    return 1;
}
