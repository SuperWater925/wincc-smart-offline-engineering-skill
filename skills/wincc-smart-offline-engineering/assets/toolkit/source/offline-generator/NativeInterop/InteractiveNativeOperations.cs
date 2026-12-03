// SPDX-License-Identifier: MIT
using System.Collections;
using System.Globalization;
using System.Reflection;
using System.Runtime.Loader;
using System.Text.Json;
using SmartOfflineResearch;

namespace SmartOfflineGenerator;

public static class InteractiveNativeOperations
{
    // Data-only operations for the fixed representative page. No editor host,
    // database connection, Runtime execution or PLC download is performed here.
    public static object Execute(string install, IReadOnlyList<ProjectTypeEntry> types, string operation, JsonElement payload)
    {
        if (operation == "propertyTagBuild")
        {
            var dynamicCode = types.Single(entry => entry.TypeName == "Siemens.Simatic.Hmi.Utah.Dynamics.HmiDynamic").TypeCode;
            return new NativePropertyTagBuilder(install, types).Build(Convert.FromBase64String(payload.GetProperty("templateBlob").GetString()!), payload.GetProperty("tagId").GetGuid(), payload.GetProperty("dynamicId").GetGuid(), dynamicCode);
        }
        var codec = new Codec(install, types);
        if (operation == "parameterBuild")
        {
            double value = payload.GetProperty("value").GetDouble();
            if (value != 1) throw new NotSupportedException("The first representative button only supports SetValue=1");
            var properties = new Hashtable { ["NativeValue"] = value };
            var bytes = codec.Encode(properties);
            var reread = codec.Decode(bytes);
            if (reread["NativeValue"] is not double observed || observed != value) throw new InvalidDataException("Native numeric function parameter changed during serialization");
            return new { byteBlob = bytes, nativeValue = observed, nativeValueType = "System.Double", semanticRoundtripEqual = true };
        }
        bool reading = operation.EndsWith("Read", StringComparison.Ordinal);
        var data = codec.Decode(Convert.FromBase64String(payload.GetProperty(reading ? "byteBlob" : "templateBlob").GetString()!));
        if (reading)
        {
            if (operation is "buttonStyleRead" or "ioStyleRead" or "symbolicIoStyleRead")
                return TemplateStyleNativeOperations.ReadStyle(install, data,
                    operation == "buttonStyleRead" ? "Button" : operation == "ioStyleRead" ? "IOField" : "SymbolicIOField");
            var refs = codec.References(data);
            if (operation == "propertyTagRead")
            {
                var triggerList = (ArrayList)data["Triggers"]!;
                if (triggerList.Count != 1) throw new NotSupportedException("Only a single target tag is supported");
                var trigger = triggerList[0]!;
                var handle = trigger.GetType().GetProperty("TriggerHandle")!.GetValue(trigger)!;
                var cycle = trigger.GetType().GetProperty("CycleHandle")!.GetValue(trigger)!;
                return new { decoded = true, tagId = codec.HandleId(handle), cycleId = codec.HandleId(cycle), parentProperties = (ArrayList)data["ParentProperties"]!, dynamicState = data["DynamicState"], hmiSubType = data["HmiSubType"] };
            }
            if (operation == "eventRead") return new { decoded = true, parentProperties = (ArrayList)data["ParentProperties"]!, hmiSubType = data["HmiSubType"], dynamicState = data["DynamicState"] };
            if (operation == "parameterRead") return new { decoded = true, nativeValue = data["NativeValue"], nativeValueType = data["NativeValue"]?.GetType().FullName };
            if (operation is not ("buttonRead" or "ioRead")) throw new ArgumentException("Unknown interactive read operation");
            return new { decoded = true, objectReferences = refs, propertyKeys = data.Keys.Cast<string>().ToArray(), mode = data["Mode"]?.ToString(), formatPattern = data["FormatPattern"], fieldLength = data["FieldLength"] };
        }
        if (operation == "eventBuild")
        {
            if (!Equals(data["HmiSubType"], "Siemens.Simatic.Hmi.Utah.Dynamics.EventScript")) throw new ArgumentException("Use the actual EventScript template");
            data["ParentProperties"] = new ArrayList { "OnButtonDown" };
        }
        else if (operation == "buttonBuild")
        {
            if (data["Mode"]?.ToString() == "Invisible") throw new ArgumentException("Use the actual visible button GUI sample");
            ReplaceHandle("TextOff", "textOffId"); ReplaceHandle("TextOn", "textOnId");
            CheckAllowedReferences(["Font", "TextOff", "TextOn"]);
            data.Remove("Location"); data.Remove("Size");
        }
        else if (operation == "ioBuild")
        {
            ReplaceHandle("LowerLimitViolationErrorMessage", "lowerErrorTextId"); ReplaceHandle("UpperLimitViolationErrorMessage", "upperErrorTextId");
            CheckAllowedReferences(["Font", "LowerLimitViolationErrorMessage", "UpperLimitViolationErrorMessage"]);
            // A six digit numeric pattern suffices for the internal value 0/1.
            data["FormatPattern"] = "999999"; data["FieldLength"] = 6;
            data.Remove("Location"); data.Remove("Size");
        }
        else throw new ArgumentException("Unknown interactive build operation: " + operation);
        var blob = codec.Encode(data);
        var read = codec.Decode(blob);
        if (Canonical(data) != Canonical(read)) throw new InvalidDataException("Native interactive property roundtrip failed");
        return new { byteBlob = blob, semanticRoundtripEqual = true, objectReferences = codec.References(read), parentProperties = read["ParentProperties"] as ArrayList, mode = read["Mode"]?.ToString(), formatPattern = read["FormatPattern"] };

        void ReplaceHandle(string property, string argument)
        {
            if (!data.Contains(property)) throw new ArgumentException("Template property is missing: " + property);
            var id = payload.GetProperty(argument).GetGuid();
            if (id == Guid.Empty) throw new ArgumentException("New child text identifier must not be empty");
            data[property] = codec.NewTextHandle(id);
        }
        void CheckAllowedReferences(string[] allowed)
        {
            foreach (var reference in codec.References(data))
                if (reference.Id != Guid.Empty && !allowed.Contains(reference.Property)) throw new NotSupportedException("Unhandled native object reference: " + reference.Property);
        }
    }

    private sealed record Reference(string Property, Guid Id, string? Type);
    private sealed class Codec
    {
        readonly object transformer, mapper;
        readonly MethodInfo decode, encode;
        readonly Type handle;
        readonly FieldInfo idField, typeField;
        public Codec(string install, IReadOnlyList<ProjectTypeEntry> types)
        {
            _ = new NativeTextBuilder(install);
            var conversion = AssemblyLoadContext.Default.LoadFromAssemblyPath(Path.Combine(install, "Database.Conversion.dll"));
            var provider = conversion.GetType("Siemens.Simatic.Hmi.Utah.Database.Conversion.SimpleTypeInfoProvider", true)!;
            mapper = Activator.CreateInstance(provider, BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.Instance, null, [types.ToDictionary(entry => entry.TypeCode, entry => entry.TypeName), types.ToDictionary(entry => entry.TypeName, entry => entry.TypeCode)], CultureInfo.InvariantCulture)!;
            var native = AssemblyLoadContext.Default.LoadFromAssemblyPath(Path.Combine(install, "Transformers/HmiBasicTransformer.dll")).GetType("Siemens.Simatic.Hmi.Utah.Database.Transformer.TransformerBlobHandling", true)!;
            transformer = Activator.CreateInstance(native)!;
            decode = native.GetMethods().Single(method => method.Name == "DeScrambleBlob" && method.GetParameters().Length == 3);
            encode = native.GetMethods().Single(method => method.Name == "ScrambleBlob" && method.GetParameters().Length == 4);
            handle = AssemblyLoadContext.Default.LoadFromAssemblyPath(Path.Combine(install, "Common.Interfaces.dll")).GetType("Siemens.Simatic.Hmi.Utah.Common.Base.HmiObjectHandle", true)!;
            idField = handle.GetField("id", BindingFlags.NonPublic | BindingFlags.Instance)!;
            typeField = handle.GetField("hmiType", BindingFlags.NonPublic | BindingFlags.Instance)!;
        }
        public IDictionary Decode(byte[] bytes) { IDictionary result = new Hashtable(); decode.Invoke(transformer, [result, bytes, mapper]); return result; }
        public byte[] Encode(IDictionary data) => (byte[])encode.Invoke(transformer, [null, data, true, mapper])!;
        public Guid HandleId(object value) => (Guid)idField.GetValue(value)!;
        public object NewTextHandle(Guid id) => Activator.CreateInstance(handle, ["Siemens.Simatic.Hmi.Utah.Text.HmiText", id])!;
        public Reference[] References(IDictionary data) => data.Cast<DictionaryEntry>().Where(entry => entry.Value?.GetType() == handle).Select(entry => new Reference(entry.Key.ToString()!, HandleId(entry.Value!), (string?)typeField.GetValue(entry.Value))).ToArray();
    }
    private static string Canonical(object? value) => JsonSerializer.Serialize(Describe(value));
    private static object? Describe(object? value)
    {
        if (value is null) return null;
        var type = value.GetType();
        if (value is string || type.IsPrimitive || type.IsEnum || value is Guid) return new { type = type.FullName, value = Convert.ToString(value, CultureInfo.InvariantCulture) };
        if (value is IDictionary dictionary) return dictionary.Cast<DictionaryEntry>().OrderBy(entry => entry.Key.ToString(), StringComparer.Ordinal).ToDictionary(entry => entry.Key.ToString()!, entry => Describe(entry.Value));
        if (value is IList list) return list.Cast<object?>().Select(Describe).ToArray();
        var fields = new SortedDictionary<string, object?>();
        for (Type? current = type; current is not null && current != typeof(object); current = current.BaseType)
            foreach (var field in current.GetFields(BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.DeclaredOnly)) fields[current.FullName + ":" + field.Name] = Describe(field.GetValue(value));
        return new { type = type.FullName, fields };
    }
}
