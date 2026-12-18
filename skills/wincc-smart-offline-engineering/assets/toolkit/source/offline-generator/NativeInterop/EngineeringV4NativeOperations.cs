// SPDX-License-Identifier: MIT
using System.Collections;
using System.Globalization;
using System.Reflection;
using System.Runtime.Loader;
using System.Text.Json;
using System.Text.RegularExpressions;
using SmartOfflineResearch;

namespace SmartOfflineGenerator;

public static class EngineeringV4NativeOperations
{
    private static readonly Regex ValidFormatPattern = new(@"^[sS]?[90]+(\.[90]+)?$", RegexOptions.Compiled);
    private static readonly HashSet<string> SupportedDbTypes = new(StringComparer.Ordinal) { "Bool", "Int", "DInt", "Real" };

    // Pure data-only serializer operations for SIMATIC S7 Classic DB addresses,
    // IOField format/mode cloning & patching, and Switch cloning.
    // Never starts HmiES, connects to SQL, launches Runtime or downloads to a device.
    public static object Execute(string install, IReadOnlyList<ProjectTypeEntry> types, string operation, JsonElement payload)
    {
        var codec = new Codec(install, types);
        return operation switch
        {
            "addressRead" => ReadAddress(codec, payload),
            "addressBuild" => BuildAddress(codec, payload),
            "ioPatchBuild" => BuildIoPatch(codec, install, payload),
            "switchRead" => ReadSwitch(codec, payload),
            "switchBuild" => BuildSwitch(codec, payload),
            "screenPatchBuild" => BuildScreenPatch(codec, payload),
            "eventPatchBuild" => BuildEventPatch(codec, payload),
            _ => throw new ArgumentException("Unsupported v0.4 native operation: " + operation)
        };
    }

    private static object ReadAddress(Codec codec, JsonElement payload)
    {
        var data = codec.Decode(Convert.FromBase64String(payload.GetProperty("byteBlob").GetString()!));
        return new
        {
            decoded = true,
            count = data["Count"]?.ToString(),
            area = data["FieldValue_0"]?.ToString(),
            dataType = data["FieldValue_1"]?.ToString(),
            dbNumber = data["FieldValue_2"]?.ToString(),
            byteOffset = data["FieldValue_3"]?.ToString(),
            bitOffset = data["FieldValue_4"]?.ToString(),
            rangeArea = data["RangeId_0"]?.ToString(),
            rangeFormat = data["RangeId_1"]?.ToString(),
            rangeDb = data["RangeId_2"]?.ToString(),
            rangeAddr = data["RangeId_3"]?.ToString(),
            rangeBit = data["RangeId_4"]?.ToString()
        };
    }

    private static object BuildAddress(Codec codec, JsonElement payload)
    {
        var dataType = payload.GetProperty("dataType").GetString()!;
        if (!SupportedDbTypes.Contains(dataType))
            throw new NotSupportedException("Unsupported S7 Classic DB address DataType: " + dataType);

        int dbNumber = payload.GetProperty("dbNumber").GetInt32();
        int byteOffset = payload.GetProperty("byteOffset").GetInt32();
        if (dbNumber is < 1 or > 65535) throw new ArgumentOutOfRangeException(nameof(dbNumber), "dbNumber must be within 1..65535");
        if (byteOffset is < 0 or > 65535) throw new ArgumentOutOfRangeException(nameof(byteOffset), "byteOffset must be within 0..65535");

        int? bitOffset = null;
        if (payload.TryGetProperty("bitOffset", out var bitElem) && bitElem.ValueKind != JsonValueKind.Null)
            bitOffset = bitElem.GetInt32();

        if (dataType == "Bool")
        {
            if (bitOffset is null or < 0 or > 7)
                throw new ArgumentException("Bool DB address requires bitOffset within 0..7");
        }
        else if (bitOffset is not null)
        {
            throw new ArgumentException("Non-Bool DB address must not specify bitOffset");
        }

        var data = codec.Decode(Convert.FromBase64String(payload.GetProperty("templateBlob").GetString()!));
        if (!Equals(data["Count"]?.ToString(), "5") ||
            !Equals(data["FieldValue_0"]?.ToString(), "DB") ||
            !Equals(data["FieldValue_1"]?.ToString(), dataType) ||
            !Equals(data["TypeId_2"]?.ToString(), "DBNr") ||
            !Equals(data["TypeId_3"]?.ToString(), "Address") ||
            !Equals(data["TypeId_4"]?.ToString(), "BitNr"))
        {
            throw new InvalidDataException("Address template blob does not match expected SIMATIC S7 Classic DB " + dataType + " structure");
        }

        data["FieldValue_2"] = dbNumber.ToString(CultureInfo.InvariantCulture);
        data["FieldValue_3"] = byteOffset.ToString(CultureInfo.InvariantCulture);
        if (dataType == "Bool")
        {
            data["FieldValue_4"] = bitOffset!.Value.ToString(CultureInfo.InvariantCulture);
        }
        else
        {
            data["FieldValue_4"] = null;
        }

        var encoded = codec.Encode(data);
        var reread = codec.Decode(encoded);
        if (Canonical(data) != Canonical(reread))
            throw new InvalidDataException("Native HmiAddress ByteBlob roundtrip verification failed");

        string addressText = dataType switch
        {
            "Bool" => $"DB {dbNumber} DBX {byteOffset}.{bitOffset!.Value}",
            "Int" => $"DB {dbNumber} DBW {byteOffset}",
            "DInt" or "Real" => $"DB {dbNumber} DBD {byteOffset}",
            _ => throw new NotSupportedException("Unsupported DataType: " + dataType)
        };

        return new
        {
            byteBlob = encoded,
            addressText,
            dataType,
            dbNumber,
            byteOffset,
            bitOffset,
            semanticRoundtripEqual = true
        };
    }

    private static object BuildIoPatch(Codec codec, string install, JsonElement payload)
    {
        var data = codec.Decode(Convert.FromBase64String(payload.GetProperty("templateBlob").GetString()!));

        bool hasLower = payload.TryGetProperty("lowerErrorTextId", out var lowerEl) && lowerEl.ValueKind != JsonValueKind.Null;
        bool hasUpper = payload.TryGetProperty("upperErrorTextId", out var upperEl) && upperEl.ValueKind != JsonValueKind.Null;
        if (hasLower != hasUpper)
            throw new ArgumentException("Specify both lowerErrorTextId and upperErrorTextId when cloning an IOField");

        if (hasLower)
        {
            var lowId = lowerEl.GetGuid();
            var highId = upperEl.GetGuid();
            if (lowId == Guid.Empty || highId == Guid.Empty || lowId == highId)
                throw new ArgumentException("Cloned IOField error text GUIDs must be distinct and nonempty");
            if (!data.Contains("LowerLimitViolationErrorMessage") || !data.Contains("UpperLimitViolationErrorMessage"))
                throw new InvalidDataException("IOField template lacks native limit error text handles");
            data["LowerLimitViolationErrorMessage"] = codec.NewHandle("Siemens.Simatic.Hmi.Utah.Text.HmiText", lowId);
            data["UpperLimitViolationErrorMessage"] = codec.NewHandle("Siemens.Simatic.Hmi.Utah.Text.HmiText", highId);
            data.Remove("Location");
            data.Remove("Size");
            data.Remove("TabIndex");
        }

        CheckAllowedReferences(codec, data, ["Font", "LowerLimitViolationErrorMessage", "UpperLimitViolationErrorMessage"]);

        if (payload.TryGetProperty("formatPattern", out var fmtEl) && fmtEl.ValueKind == JsonValueKind.String)
        {
            var fmt = fmtEl.GetString()!;
            if (!ValidFormatPattern.IsMatch(fmt) || fmt.Length > 20)
                throw new ArgumentException("Unsupported IOField FormatPattern: " + fmt);
            data["FormatPattern"] = fmt;
            int flen = fmt.Length;
            if (payload.TryGetProperty("fieldLength", out var flEl) && flEl.ValueKind == JsonValueKind.Number)
            {
                flen = flEl.GetInt32();
                if (flen < fmt.Length || flen > 32)
                    throw new ArgumentOutOfRangeException("fieldLength", "fieldLength must be >= formatPattern.Length and <= 32");
            }
            data["FieldLength"] = flen;
        }
        else if (payload.TryGetProperty("fieldLength", out var flOnlyEl) && flOnlyEl.ValueKind == JsonValueKind.Number)
        {
            int flen = flOnlyEl.GetInt32();
            if (flen is < 1 or > 32) throw new ArgumentOutOfRangeException("fieldLength");
            data["FieldLength"] = flen;
        }

        if (payload.TryGetProperty("mode", out var modeEl) && modeEl.ValueKind == JsonValueKind.String)
        {
            var modeName = modeEl.GetString()!;
            if (modeName is not ("Input" or "Output" or "InOutput"))
                throw new ArgumentException("Unsupported IOField Mode: " + modeName);
            var modeType = data["Mode"]?.GetType() ?? ResolveEnumType(install, "IOFieldType");
            if (modeType is null)
                throw new InvalidDataException("Could not resolve native IOFieldType enum from installed SMART V5 assemblies");
            data["Mode"] = Enum.Parse(modeType, modeName, ignoreCase: false);
        }

        var encoded = codec.Encode(data);
        var reread = codec.Decode(encoded);
        if (Canonical(data) != Canonical(reread))
            throw new InvalidDataException("Native IOField ByteBlob roundtrip verification failed");

        return new
        {
            byteBlob = encoded,
            semanticRoundtripEqual = true,
            objectReferences = codec.References(reread),
            formatPattern = reread["FormatPattern"]?.ToString(),
            fieldLength = reread["FieldLength"],
            mode = reread["Mode"]?.ToString() ?? "InOutput"
        };
    }

    private static object ReadSwitch(Codec codec, JsonElement payload)
    {
        var data = codec.Decode(Convert.FromBase64String(payload.GetProperty("byteBlob").GetString()!));
        return new
        {
            decoded = true,
            objectReferences = codec.References(data),
            propertyKeys = data.Keys.Cast<string>().ToArray(),
            mode = data["Mode"]?.ToString(),
            onValue = data["OnValue"]
        };
    }

    private static object BuildSwitch(Codec codec, JsonElement payload)
    {
        var data = codec.Decode(Convert.FromBase64String(payload.GetProperty("templateBlob").GetString()!));
        if (!data.Contains("TextOff") || !data.Contains("TextOn") || !data.Contains("Font"))
            throw new InvalidDataException("Switch template must contain native TextOff, TextOn and Font handles");
        CheckAllowedReferences(codec, data, ["Font", "TextOff", "TextOn"]);

        var textOffId = payload.GetProperty("textOffId").GetGuid();
        var textOnId = payload.GetProperty("textOnId").GetGuid();
        if (textOffId == Guid.Empty || textOnId == Guid.Empty || textOffId == textOnId)
            throw new ArgumentException("Switch TextOff and TextOn GUIDs must be distinct and nonempty");

        data["TextOff"] = codec.NewHandle("Siemens.Simatic.Hmi.Utah.Text.HmiText", textOffId);
        data["TextOn"] = codec.NewHandle("Siemens.Simatic.Hmi.Utah.Text.HmiText", textOnId);
        data.Remove("Location");
        data.Remove("Size");
        data.Remove("TabIndex");

        if (payload.TryGetProperty("onValue", out var onValEl) && onValEl.ValueKind == JsonValueKind.Number)
            data["OnValue"] = onValEl.GetInt32();

        var encoded = codec.Encode(data);
        var reread = codec.Decode(encoded);
        if (Canonical(data) != Canonical(reread))
            throw new InvalidDataException("Native Switch ByteBlob roundtrip verification failed");

        return new
        {
            byteBlob = encoded,
            semanticRoundtripEqual = true,
            objectReferences = codec.References(reread),
            mode = reread["Mode"]?.ToString(),
            onValue = reread["OnValue"]
        };
    }

    private static object BuildScreenPatch(Codec codec, JsonElement payload)
    {
        var data = codec.Decode(Convert.FromBase64String(payload.GetProperty("templateBlob").GetString()!));
        foreach (var reference in codec.References(data))
            if (reference.Id != Guid.Empty)
                throw new NotSupportedException("Source screen template has an unhandled object reference: " + reference.Property);

        int number = payload.GetProperty("number").GetInt32();
        if (number is < 1 or > 32767)
            throw new ArgumentOutOfRangeException(nameof(number), "Screen number must be within 1..32767");

        bool usingTemplate = true;
        if (payload.TryGetProperty("usingTemplate", out var utEl) && utEl.ValueKind is JsonValueKind.True or JsonValueKind.False)
            usingTemplate = utEl.GetBoolean();

        data["Number"] = number;
        data["UsingTemplate"] = usingTemplate;

        var encoded = codec.Encode(data);
        var reread = codec.Decode(encoded);
        if (Canonical(data) != Canonical(reread))
            throw new InvalidDataException("Native Screen ByteBlob roundtrip verification failed");

        var size = reread["ScreenDeviceSize"];
        int? screenWidth = size?.GetType().FullName == "System.Drawing.Size" ? (int)size.GetType().GetProperty("Width")!.GetValue(size)! : null;
        int? screenHeight = size?.GetType().FullName == "System.Drawing.Size" ? (int)size.GetType().GetProperty("Height")!.GetValue(size)! : null;

        return new
        {
            byteBlob = encoded,
            semanticRoundtripEqual = true,
            screenWidth,
            screenHeight,
            number,
            usingTemplate
        };
    }

    private static object BuildEventPatch(Codec codec, JsonElement payload)
    {
        var data = codec.Decode(Convert.FromBase64String(payload.GetProperty("templateBlob").GetString()!));
        if (!Equals(data["HmiSubType"]?.ToString(), "Siemens.Simatic.Hmi.Utah.Dynamics.EventScript"))
            throw new ArgumentException("eventV4Build requires an EventScript template");

        var eventName = payload.TryGetProperty("eventName", out var evEl) && evEl.ValueKind == JsonValueKind.String
            ? evEl.GetString()!
            : "OnButtonUp";
        if (eventName is not ("OnButtonUp" or "OnButtonDown"))
            throw new ArgumentException("Unsupported button eventName: " + eventName);

        data["ParentProperties"] = new ArrayList { eventName };

        var encoded = codec.Encode(data);
        var reread = codec.Decode(encoded);
        if (Canonical(data) != Canonical(reread))
            throw new InvalidDataException("Native EventScript ByteBlob roundtrip verification failed");

        return new
        {
            byteBlob = encoded,
            semanticRoundtripEqual = true,
            parentProperties = reread["ParentProperties"] as ArrayList
        };
    }

    private static Type? ResolveEnumType(string install, string simpleName)
    {
        foreach (var asm in AppDomain.CurrentDomain.GetAssemblies())
        {
            try
            {
                var found = asm.GetTypes().FirstOrDefault(t => t.IsEnum && t.Name == simpleName);
                if (found != null) return found;
            }
            catch { }
        }
        foreach (var candidate in new[] { "GraphX.Interfaces.dll", "GraphX.ScreenItems.dll", "Common.Interfaces.dll", "ScreenItems.Interfaces.dll" })
        {
            var path = Path.Combine(install, candidate);
            if (!File.Exists(path)) continue;
            try
            {
                var asm = AssemblyLoadContext.Default.LoadFromAssemblyPath(path);
                var found = asm.GetTypes().FirstOrDefault(t => t.IsEnum && t.Name == simpleName);
                if (found != null) return found;
            }
            catch { }
        }
        return null;
    }

    private static void CheckAllowedReferences(Codec codec, IDictionary data, string[] allowed)
    {
        foreach (var reference in codec.References(data))
            if (reference.Id != Guid.Empty && !allowed.Contains(reference.Property))
                throw new NotSupportedException("Unhandled native object reference: " + reference.Property);
    }

    private sealed record Reference(string Property, Guid Id, string? Type);

    private sealed class Codec
    {
        private readonly object transformer, mapper;
        private readonly MethodInfo decode, encode;
        private readonly Type handle;
        private readonly FieldInfo idField, typeField;

        public Codec(string install, IReadOnlyList<ProjectTypeEntry> types)
        {
            _ = new NativeTextBuilder(install);
            var conversion = AssemblyLoadContext.Default.LoadFromAssemblyPath(Path.Combine(install, "Database.Conversion.dll"));
            var provider = conversion.GetType("Siemens.Simatic.Hmi.Utah.Database.Conversion.SimpleTypeInfoProvider", true)!;
            mapper = Activator.CreateInstance(provider, BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.Instance, null,
                [types.ToDictionary(entry => entry.TypeCode, entry => entry.TypeName), types.ToDictionary(entry => entry.TypeName, entry => entry.TypeCode)], CultureInfo.InvariantCulture)!;
            var native = AssemblyLoadContext.Default.LoadFromAssemblyPath(Path.Combine(install, "Transformers/HmiBasicTransformer.dll"))
                .GetType("Siemens.Simatic.Hmi.Utah.Database.Transformer.TransformerBlobHandling", true)!;
            transformer = Activator.CreateInstance(native)!;
            decode = native.GetMethods().Single(method => method.Name == "DeScrambleBlob" && method.GetParameters().Length == 3);
            encode = native.GetMethods().Single(method => method.Name == "ScrambleBlob" && method.GetParameters().Length == 4);
            handle = AssemblyLoadContext.Default.LoadFromAssemblyPath(Path.Combine(install, "Common.Interfaces.dll"))
                .GetType("Siemens.Simatic.Hmi.Utah.Common.Base.HmiObjectHandle", true)!;
            idField = handle.GetField("id", BindingFlags.NonPublic | BindingFlags.Instance)!;
            typeField = handle.GetField("hmiType", BindingFlags.NonPublic | BindingFlags.Instance)!;
        }

        public IDictionary Decode(byte[] bytes)
        {
            IDictionary result = new Hashtable();
            decode.Invoke(transformer, [result, bytes, mapper]);
            return result;
        }

        public byte[] Encode(IDictionary data) => (byte[])encode.Invoke(transformer, [null, data, true, mapper])!;
        public Guid HandleId(object value) => (Guid)idField.GetValue(value)!;
        public object NewHandle(string hmiType, Guid id) => Activator.CreateInstance(handle, [hmiType, id])!;
        public Reference[] References(IDictionary data) => data.Cast<DictionaryEntry>()
            .Where(entry => entry.Value?.GetType() == handle)
            .Select(entry => new Reference(entry.Key.ToString()!, HandleId(entry.Value!), (string?)typeField.GetValue(entry.Value)))
            .ToArray();
    }

    private static string Canonical(object? value) => JsonSerializer.Serialize(Describe(value));
    private static object? Describe(object? value)
    {
        if (value is null) return null;
        var type = value.GetType();
        if (value is string || type.IsPrimitive || type.IsEnum || value is Guid)
            return new { type = type.FullName, value = Convert.ToString(value, CultureInfo.InvariantCulture) };
        if (value is IDictionary dictionary)
            return dictionary.Cast<DictionaryEntry>()
                .OrderBy(entry => entry.Key.ToString(), StringComparer.Ordinal)
                .ToDictionary(entry => entry.Key.ToString()!, entry => Describe(entry.Value));
        if (value is IList list)
            return list.Cast<object?>().Select(Describe).ToArray();
        var fields = new SortedDictionary<string, object?>();
        for (Type? current = type; current is not null && current != typeof(object); current = current.BaseType)
            foreach (var field in current.GetFields(BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.DeclaredOnly))
                fields[current.FullName + ":" + field.Name] = Describe(field.GetValue(value));
        return new { type = type.FullName, fields };
    }
}
