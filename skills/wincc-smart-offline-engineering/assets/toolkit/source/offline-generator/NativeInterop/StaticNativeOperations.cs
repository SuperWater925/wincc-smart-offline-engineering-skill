// SPDX-License-Identifier: MIT
using System.Collections;
using System.Globalization;
using System.Reflection;
using System.Runtime.Loader;
using System.Text.Json;
using System.Xml.Linq;
using SmartOfflineResearch;

namespace SmartOfflineGenerator;

public static class StaticNativeOperations
{
    // Called by the generator's isolated native console. No SQL or editor host.
    public static object Execute(string install, IReadOnlyList<ProjectTypeEntry> types, string operation, JsonElement payload)
    {
        var textBuilder = new NativeTextBuilder(install);
        if (operation == "textBuild")
        {
            var slots = payload.GetProperty("languageSlots").EnumerateArray().Select(row => new LanguageSlot(row.GetProperty("name").GetString()!, row.GetProperty("number").GetInt32())).ToArray();
            var texts = payload.GetProperty("texts").EnumerateObject().ToDictionary(entry => entry.Name, entry => entry.Value.GetString()!);
            return textBuilder.Build(slots, texts);
        }
        if (operation == "textRead")
        {
            var slots = payload.GetProperty("languageSlots").EnumerateArray().Select(row => new LanguageSlot(row.GetProperty("name").GetString()!, row.GetProperty("number").GetInt32())).ToArray();
            var table = textBuilder.Decode(Convert.FromBase64String(payload.GetProperty("textHashtable").GetString()!));
            var texts = table.Keys.Cast<string>().ToDictionary(key => key, key => (string)table[key]!);
            return new { decoded = true, formattedTexts = texts, plainTexts = texts.ToDictionary(entry => entry.Key, entry => XElement.Parse(entry.Value).Value), hashcodes = textBuilder.CalculateHashcodes(slots, table) };
        }
        if (operation is "layerBuild" or "layerRead")
        {
            var formatter = AssemblyLoadContext.Default.LoadFromAssemblyPath(Path.Combine(install, "Common.Utils.Serialization.dll")).GetType("Siemens.Simatic.Hmi.Utah.Common.Utils.Serialization.UtahBinaryFormatter", true)!;
            var serialize = formatter.GetMethods().Single(method => method.Name == "Serialize" && !method.IsGenericMethod && method.GetParameters().Length == 3 && method.GetParameters()[0].ParameterType == typeof(object));
            var deserialize = formatter.GetMethods().Single(method => method.Name == "Deserialize" && !method.IsGenericMethod && method.GetParameters().Length == 1 && method.GetParameters()[0].ParameterType == typeof(byte[]));
            if (operation == "layerRead")
            {
                var actual = (ArrayList[])deserialize.Invoke(null, [Convert.FromBase64String(payload.GetProperty("layerBlob").GetString()!)])!;
                if (actual.Length != 33 || actual.SelectMany(layer => layer.Cast<Guid>()).Any(id => id == Guid.Empty)) throw new InvalidDataException("Stored layer structure is invalid");
                var ids = actual.SelectMany(layer => layer.Cast<Guid>()).ToArray();
                if (ids.Distinct().Count() != ids.Length) throw new InvalidDataException("Stored layer membership has duplicates");
                return new { decoded = true, layers = actual.Select(layer => layer.Cast<Guid>().ToArray()).ToArray(), membershipCount = ids.Length };
            }
            var definitions = payload.GetProperty("layers").EnumerateArray().ToArray();
            if (definitions.Length != 33) throw new ArgumentException("Native screens require 33 layer lists");
            var seen = new HashSet<Guid>();
            ArrayList[] layers = definitions.Select(definition => new ArrayList(definition.EnumerateArray().Select(value =>
            {
                var id = value.GetGuid();
                if (id == Guid.Empty || !seen.Add(id)) throw new ArgumentException("Layer membership contains an empty or repeated object identifier");
                return (object)id;
            }).ToArray())).ToArray();
            var bytes = (byte[])serialize.Invoke(null, [layers, Enum.ToObject(serialize.GetParameters()[1].ParameterType, 1), Enum.ToObject(serialize.GetParameters()[2].ParameterType, 0)])!;
            var reread = (ArrayList[])deserialize.Invoke(null, [bytes])!;
            bool equivalent = reread.Length == 33 && Enumerable.Range(0, 33).All(index => layers[index].Cast<Guid>().SequenceEqual(reread[index].Cast<Guid>()));
            if (!equivalent) throw new InvalidDataException("Native layer roundtrip failed");
            return new { layerBlob = bytes, semanticRoundtripEqual = equivalent, membershipCount = seen.Count };
        }
        if (operation is not ("controlBuild" or "screenBuild" or "controlRead" or "screenRead")) throw new ArgumentException("Unsupported static operation: " + operation);
        var converter = AssemblyLoadContext.Default.LoadFromAssemblyPath(Path.Combine(install, "Database.Conversion.dll"));
        var provider = converter.GetType("Siemens.Simatic.Hmi.Utah.Database.Conversion.SimpleTypeInfoProvider", true)!;
        var mapper = Activator.CreateInstance(provider, BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.Instance, null,
            [types.ToDictionary(entry => entry.TypeCode, entry => entry.TypeName), types.ToDictionary(entry => entry.TypeName, entry => entry.TypeCode)], CultureInfo.InvariantCulture)!;
        var blobType = AssemblyLoadContext.Default.LoadFromAssemblyPath(Path.Combine(install, "Transformers/HmiBasicTransformer.dll")).GetType("Siemens.Simatic.Hmi.Utah.Database.Transformer.TransformerBlobHandling", true)!;
        var codec = Activator.CreateInstance(blobType)!;
        var decode = blobType.GetMethods().Single(method => method.Name == "DeScrambleBlob" && method.GetParameters().Length == 3);
        var encode = blobType.GetMethods().Single(method => method.Name == "ScrambleBlob" && method.GetParameters().Length == 4);
        IDictionary properties = new Hashtable();
        decode.Invoke(codec, [properties, Convert.FromBase64String(payload.GetProperty(operation.EndsWith("Read", StringComparison.Ordinal) ? "byteBlob" : "templateBlob").GetString()!), mapper]);
        var handleType = AssemblyLoadContext.Default.LoadFromAssemblyPath(Path.Combine(install, "Common.Interfaces.dll")).GetType("Siemens.Simatic.Hmi.Utah.Common.Base.HmiObjectHandle", true)!;
        var idField = handleType.GetField("id", BindingFlags.NonPublic | BindingFlags.Instance)!;
        var typeField = handleType.GetField("hmiType", BindingFlags.NonPublic | BindingFlags.Instance)!;
        var size = properties["ScreenDeviceSize"];
        int? screenWidth = size?.GetType().FullName == "System.Drawing.Size" ? (int)size.GetType().GetProperty("Width")!.GetValue(size)! : null;
        int? screenHeight = size?.GetType().FullName == "System.Drawing.Size" ? (int)size.GetType().GetProperty("Height")!.GetValue(size)! : null;
        if (operation.EndsWith("Read", StringComparison.Ordinal))
        {
            var references = properties.Cast<DictionaryEntry>().Where(entry => entry.Value?.GetType() == handleType).Select(entry => new { property = entry.Key.ToString(), id = (Guid)idField.GetValue(entry.Value)!, type = typeField.GetValue(entry.Value) }).ToArray();
            return new { decoded = true, objectReferences = references, propertyKeys = properties.Keys.Cast<string>().ToArray(), screenWidth, screenHeight, number = properties["Number"], usingTemplate = properties["UsingTemplate"] };
        }
        if (operation == "screenBuild" && properties.Cast<DictionaryEntry>().Any(entry => entry.Value?.GetType() == handleType && (Guid)idField.GetValue(entry.Value)! != Guid.Empty)) throw new NotSupportedException("The ordinary source screen has an unhandled object reference");
        if (operation == "screenBuild")
        {
            var number = payload.GetProperty("number").GetInt32();
            if (number is < 1 or > 32767) throw new ArgumentException("New screen number must be within 1..32767");
            // The native screen's Number is also present in its property Blob.
            // Keep it consistent with HmiScreenTable.Number. New static pages
            // use their own objects and do not inherit the seed's template UI.
            properties["Number"] = number;
            properties["UsingTemplate"] = false;
        }
        var removedGeometry = new List<string>();
        if (operation == "controlBuild")
        {
            foreach (var name in new[] { "Location", "Size" }) if (properties.Contains(name)) { properties.Remove(name); removedGeometry.Add(name); }
            foreach (DictionaryEntry entry in properties)
                if (entry.Value?.GetType() == handleType && entry.Key.ToString() is not ("Text" or "Font") && (Guid)idField.GetValue(entry.Value)! != Guid.Empty)
                    throw new NotSupportedException("Static control contains an unhandled object reference: " + entry.Key);
            if (payload.TryGetProperty("textId", out var textId))
            {
                if (!properties.Contains("Text")) throw new ArgumentException("Text template must have a native Text handle");
                properties["Text"] = Activator.CreateInstance(handleType, ["Siemens.Simatic.Hmi.Utah.Text.HmiText", textId.GetGuid()]);
            }
            if (payload.TryGetProperty("fontId", out var fontId)) properties["Font"] = Activator.CreateInstance(handleType, ["Siemens.Simatic.Hmi.Utah.Text.HmiFontList", fontId.GetGuid()]);
        }
        var encoded = (byte[])encode.Invoke(codec, [null, properties, true, mapper])!;
        IDictionary rereadProperties = new Hashtable();
        decode.Invoke(codec, [rereadProperties, encoded, mapper]);
        bool semanticallyEqual = Canonical(properties) == Canonical(rereadProperties);
        if (!semanticallyEqual) throw new InvalidDataException("Native static property roundtrip failed");
        Guid? sharedFontId = properties["Font"]?.GetType() == handleType ? (Guid)idField.GetValue(properties["Font"])! : null;
        var objectReferences = properties.Cast<DictionaryEntry>().Where(entry => entry.Value?.GetType() == handleType).Select(entry => new { property = entry.Key.ToString(), id = (Guid)idField.GetValue(entry.Value)!, type = typeField.GetValue(entry.Value) }).ToArray();
        return new { byteBlob = encoded, semanticRoundtripEqual = semanticallyEqual, fontId = sharedFontId, objectReferences, removedSourceGeometry = removedGeometry, screenWidth, screenHeight };
    }

    private static string Canonical(object? value) => JsonSerializer.Serialize(Describe(value));
    private static object? Describe(object? value)
    {
        if (value is null) return null;
        var type = value.GetType();
        if (value is string || type.IsPrimitive || type.IsEnum || value is Guid || value is decimal) return new { type = type.FullName, value = Convert.ToString(value, CultureInfo.InvariantCulture) };
        if (value is IDictionary dictionary) return dictionary.Cast<DictionaryEntry>().OrderBy(entry => entry.Key.ToString(), StringComparer.Ordinal).ToDictionary(entry => entry.Key.ToString()!, entry => Describe(entry.Value));
        if (value is IList list) return list.Cast<object?>().Select(Describe).ToArray();
        var fields = new SortedDictionary<string, object?>();
        for (Type? current = type; current is not null && current != typeof(object); current = current.BaseType)
            foreach (var field in current.GetFields(BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.DeclaredOnly)) fields[current.FullName + ":" + field.Name] = Describe(field.GetValue(value));
        return new { type = type.FullName, fields };
    }
}
