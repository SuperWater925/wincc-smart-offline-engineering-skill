// SPDX-License-Identifier: MIT
using System.Collections;
using System.Globalization;
using System.Reflection;
using System.Runtime.Loader;
using System.Text.Json;
using SmartOfflineResearch;

namespace SmartOfflineGenerator;

internal static class InventoryNativeOperations
{
    public static object Execute(string install, IReadOnlyList<ProjectTypeEntry> types, JsonElement payload)
    {
        InventoryCodec? codec = null;
        var results = new List<object>();
        var items = payload.GetProperty("items");
        if (items.GetArrayLength() > 32) throw new ArgumentException("Inventory batch supports at most 32 observations");
        foreach (var item in items.EnumerateArray())
        {
            var key = item.GetProperty("key").GetString();
            var kind = item.GetProperty("kind").GetString();
            try
            {
                object decoded = kind switch
                {
                    "screenRead" or "layerRead" or "controlRead" =>
                        StaticNativeOperations.Execute(install, types, kind, item),
                    "buttonRead" or "ioRead" or "buttonStyleRead" or "ioStyleRead" or "symbolicIoStyleRead" =>
                        InteractiveNativeOperations.Execute(install, types, kind, item),
                    "fontRead" => TemplateStyleNativeOperations.ReadFont(install, item),
                    "groupRead" or "dynamicInventoryRead" =>
                        (codec ??= new InventoryCodec(install, types)).Read(kind, item.GetProperty("byteBlob").GetBytesFromBase64()),
                    _ => throw new ArgumentException("Unknown inventory item kind")
                };
                results.Add(new { key, decoded });
            }
            catch (Exception exception)
            {
                while (exception is TargetInvocationException { InnerException: not null }) exception = exception.InnerException!;
                results.Add(new { key, error = exception.GetType().Name + ": " + exception.Message });
            }
        }
        return new { results };
    }

    private sealed class InventoryCodec
    {
        private readonly object transformer, mapper;
        private readonly MethodInfo decode;
        private readonly Type handleType, triggerType;
        private readonly FieldInfo handleId, handleTypeName;

        public InventoryCodec(string install, IReadOnlyList<ProjectTypeEntry> types)
        {
            _ = new NativeTextBuilder(install);
            var conversion = AssemblyLoadContext.Default.LoadFromAssemblyPath(Path.Combine(install, "Database.Conversion.dll"));
            var provider = conversion.GetType("Siemens.Simatic.Hmi.Utah.Database.Conversion.SimpleTypeInfoProvider", true)!;
            mapper = Activator.CreateInstance(provider, BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.Instance, null,
                [types.ToDictionary(row => row.TypeCode, row => row.TypeName), types.ToDictionary(row => row.TypeName, row => row.TypeCode)], CultureInfo.InvariantCulture)!;
            var serializer = AssemblyLoadContext.Default.LoadFromAssemblyPath(Path.Combine(install, "Transformers/HmiBasicTransformer.dll"))
                .GetType("Siemens.Simatic.Hmi.Utah.Database.Transformer.TransformerBlobHandling", true)!;
            transformer = Activator.CreateInstance(serializer)!;
            decode = serializer.GetMethods().Single(method => method.Name == "DeScrambleBlob" && method.GetParameters().Length == 3);
            handleType = AssemblyLoadContext.Default.LoadFromAssemblyPath(Path.Combine(install, "Common.Interfaces.dll"))
                .GetType("Siemens.Simatic.Hmi.Utah.Common.Base.HmiObjectHandle", true)!;
            handleId = handleType.GetField("id", BindingFlags.Instance | BindingFlags.NonPublic)!;
            handleTypeName = handleType.GetField("hmiType", BindingFlags.Instance | BindingFlags.NonPublic)!;
            triggerType = AssemblyLoadContext.Default.LoadFromAssemblyPath(Path.Combine(install, "Dynamics.Interfaces.dll"))
                .GetType("Siemens.Simatic.Hmi.Utah.Dynamics.DynamicTrigger", true)!;
        }

        public object Read(string kind, byte[] blob)
        {
            IDictionary data = new Hashtable();
            decode.Invoke(transformer, [data, blob, mapper]);
            if (kind == "groupRead")
            {
                if (data["HmiScreenItems"] is not IList members || members.Cast<object?>().Any(member => member is not Guid))
                    throw new NotSupportedException("Group has no known ordered GUID member list");
                return new { decoded = true, members = members.Cast<Guid>().ToArray() };
            }

            var parentProperties = Array.Empty<string>();
            if (data["ParentProperties"] is { } parent)
            {
                if (parent is not IList properties || properties.Cast<object?>().Any(property => property is not string))
                    throw new NotSupportedException("Unknown ParentProperties representation");
                parentProperties = properties.Cast<string>().ToArray();
            }
            var triggers = new List<object>();
            if (data["Triggers"] is { } triggerValue)
            {
                if (triggerValue is not IList list) throw new NotSupportedException("Unknown Triggers representation");
                foreach (var trigger in list)
                {
                    if (trigger?.GetType() != triggerType) throw new NotSupportedException("Unknown trigger data type");
                    triggers.Add(new
                    {
                        tag = ReadHandle(triggerType.GetProperty("TriggerHandle")!.GetValue(trigger)),
                        cycle = ReadHandle(triggerType.GetProperty("CycleHandle")!.GetValue(trigger)),
                        id = (Guid)triggerType.GetProperty("InternalIdentification")!.GetValue(trigger)!
                    });
                }
            }
            var handles = data.Cast<DictionaryEntry>().Where(entry => entry.Value?.GetType() == handleType)
                .OrderBy(entry => (string)entry.Key, StringComparer.Ordinal)
                .Select(entry => new { property = (string)entry.Key, handle = ReadHandle(entry.Value) }).ToArray();
            var hmiSubType = data["HmiSubType"] as string;
            return new
            {
                decoded = true,
                parentProperties,
                triggers,
                handles,
                hmiSubType,
                dynamicState = data["DynamicState"]?.ToString(),
                appearance = hmiSubType == "Siemens.Simatic.Hmi.Utah.Dynamics.Appearance" ? ReadAppearance(data) : null
            };
        }

        private static object ReadAppearance(IDictionary data)
        {
            string[] auditedKeys = ["HmiSubType", "DynamicType", "DynamicState", "AppearanceDataType", "AppearanceBitPosition", "ParentProperties", "Triggers", "AppearanceDescriptions"];
            var description = data["AppearanceDescriptions"] as IList;
            var dataType = data["AppearanceDataType"] as string;
            int? bit = data["AppearanceBitPosition"] as int?;
            var category = data["DynamicType"];
            bool audited = data.Count == auditedKeys.Length && auditedKeys.All(data.Contains)
                && category?.GetType().FullName == "Siemens.Simatic.Hmi.Utah.Dynamics.CategoryType" && category.ToString() == "Dynamics"
                && dataType == "Bit" && bit == 0 && description?.Count == 2
                && IsKnownAppearanceRow(description[0], 0) && IsKnownAppearanceRow(description[1], 1);
            return new { dataType, bitPosition = bit, rowCount = description?.Count, auditedBitShape = audited };
        }

        private static bool IsKnownAppearanceRow(object? row, int value)
        {
            var type = row?.GetType();
            if (type?.FullName != "Siemens.Simatic.Hmi.Utah.Dynamics.AppearanceDescription") return false;
            object? Field(string name) => type.GetField(name, BindingFlags.Public | BindingFlags.Instance)?.GetValue(row);
            const string colorType = "Siemens.Simatic.Hmi.Utah.Common.Base.ComplexColor";
            var flashing = Field("flashingType");
            return Field("range") is false && Equals(Field("rangeFrom"), value) && Equals(Field("rangeTo"), value)
                && Equals(Field("correspondingGridAppearanceDataID"), -1) && flashing?.GetType().FullName == "Siemens.Simatic.Hmi.Utah.Dynamics.FlashingType"
                && Convert.ToInt32(flashing, CultureInfo.InvariantCulture) == 0
                && Field("foreColor")?.GetType().FullName == colorType && Field("backColor")?.GetType().FullName == colorType;
        }

        private object? ReadHandle(object? handle)
        {
            if (handle is null) return null;
            if (handle.GetType() != handleType) throw new NotSupportedException("Unknown reference handle data type");
            return new { id = (Guid)handleId.GetValue(handle)!, type = (string?)handleTypeName.GetValue(handle) };
        }
    }
}
