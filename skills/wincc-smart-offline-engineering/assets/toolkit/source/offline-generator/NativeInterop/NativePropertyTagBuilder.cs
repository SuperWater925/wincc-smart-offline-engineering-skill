// SPDX-License-Identifier: MIT
using System.Buffers.Binary;
using System.Collections;
using System.Globalization;
using System.Reflection;
using System.Runtime.Loader;

namespace SmartOfflineResearch;

public sealed record NativePropertyTagPayload(byte[] ByteBlob, byte[] OwnerForwardRefs, Guid TargetTagId, Guid DynamicId, Guid TriggerIdentification, bool NativeRoundtripEqual);

// Data-only binding builder. A real exported PropertyTag supplies all defaults.
// It constructs only the pure DynamicTrigger and HmiObjectHandle data objects.
public sealed class NativePropertyTagBuilder
{
    private readonly object mapper;
    private readonly object transformer;
    private readonly MethodInfo decode;
    private readonly MethodInfo encode;
    private readonly Type handleType;
    private readonly Type triggerType;

    public NativePropertyTagBuilder(string installDirectory, IReadOnlyList<ProjectTypeEntry> typeEntries)
    {
        // NativeTextBuilder installs the version-compatible dependency resolver.
        _ = new NativeTextBuilder(installDirectory);
        var codeToName = typeEntries.ToDictionary(entry => entry.TypeCode, entry => entry.TypeName);
        var nameToCode = typeEntries.ToDictionary(entry => entry.TypeName, entry => entry.TypeCode);
        var conversion = AssemblyLoadContext.Default.LoadFromAssemblyPath(Path.Combine(installDirectory, "Database.Conversion.dll"));
        var provider = conversion.GetType("Siemens.Simatic.Hmi.Utah.Database.Conversion.SimpleTypeInfoProvider", true)!;
        mapper = Activator.CreateInstance(provider, BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.Instance, null, [codeToName, nameToCode], CultureInfo.InvariantCulture)!;
        var native = AssemblyLoadContext.Default.LoadFromAssemblyPath(Path.Combine(installDirectory, "Transformers/HmiBasicTransformer.dll"));
        var blobType = native.GetType("Siemens.Simatic.Hmi.Utah.Database.Transformer.TransformerBlobHandling", true)!;
        transformer = Activator.CreateInstance(blobType)!;
        decode = blobType.GetMethods().Single(method => method.Name == "DeScrambleBlob" && method.GetParameters().Length == 3);
        encode = blobType.GetMethods().Single(method => method.Name == "ScrambleBlob" && method.GetParameters().Length == 4);
        handleType = AssemblyLoadContext.Default.LoadFromAssemblyPath(Path.Combine(installDirectory, "Common.Interfaces.dll")).GetType("Siemens.Simatic.Hmi.Utah.Common.Base.HmiObjectHandle", true)!;
        triggerType = AssemblyLoadContext.Default.LoadFromAssemblyPath(Path.Combine(installDirectory, "Dynamics.Interfaces.dll")).GetType("Siemens.Simatic.Hmi.Utah.Dynamics.DynamicTrigger", true)!;
    }

    public NativePropertyTagPayload Build(byte[] realTemplateBlob, Guid targetTagId, Guid dynamicId, int dynamicTypeCode)
    {
        if (targetTagId == Guid.Empty || dynamicId == Guid.Empty) throw new ArgumentException("New identifiers must not be empty");
        IDictionary data = Decode(realTemplateBlob);
        if (!Equals(data["HmiSubType"], "Siemens.Simatic.Hmi.Utah.Dynamics.PropertyTag")) throw new ArgumentException("Template must be an actual native PropertyTag");
        if (data["ParentProperties"] is not ArrayList parentProperties || parentProperties.Count != 1 || !Equals(parentProperties[0], "ProcessValue")) throw new NotSupportedException("Only a single IOField ProcessValue binding is supported");
        if (data["Triggers"] is not ArrayList triggers || triggers.Count != 1 || triggers[0]!.GetType() != triggerType) throw new NotSupportedException("Only the real single-tag PropertyTag template is supported");
        var oldCycleHandle = triggerType.GetProperty("CycleHandle")!.GetValue(triggers[0]);
        if (HandleId(oldCycleHandle!) != Guid.Empty) throw new NotSupportedException("Cycle-based bindings are outside this builder's scope");
        var tagHandle = Activator.CreateInstance(handleType, ["Siemens.Simatic.Hmi.Utah.Tag.HmiTag", targetTagId])!;
        var trigger = Activator.CreateInstance(triggerType, [tagHandle, oldCycleHandle])!;
        var triggerId = (Guid)triggerType.GetProperty("InternalIdentification")!.GetValue(trigger)!;
        data["Triggers"] = new ArrayList { trigger };
        var blob = (byte[])encode.Invoke(transformer, [null, data, true, mapper])!;
        IDictionary reread = Decode(blob);
        var newTriggers = (ArrayList)reread["Triggers"]!;
        var rereadTrigger = newTriggers[0]!;
        bool valid = newTriggers.Count == 1
            && HandleId(triggerType.GetProperty("TriggerHandle")!.GetValue(rereadTrigger)!) == targetTagId
            && HandleId(triggerType.GetProperty("CycleHandle")!.GetValue(rereadTrigger)!) == Guid.Empty
            && (Guid)triggerType.GetProperty("InternalIdentification")!.GetValue(rereadTrigger)! == triggerId
            && data.Keys.Cast<object>().Where(key => !Equals(key, "Triggers")).All(key => Equivalent(data[key], reread[key]));
        if (!valid) throw new InvalidDataException("Native PropertyTag roundtrip changed binding or other properties");
        var refs = new byte[20];
        BinaryPrimitives.WriteInt32LittleEndian(refs, dynamicTypeCode);
        dynamicId.ToByteArray().CopyTo(refs, 4);
        return new(blob, refs, targetTagId, dynamicId, triggerId, valid);
    }

    private IDictionary Decode(byte[] bytes)
    {
        IDictionary data = new Hashtable();
        decode.Invoke(transformer, [data, bytes, mapper]);
        return data;
    }
    private Guid HandleId(object handle) => (Guid)handleType.GetField("id", BindingFlags.NonPublic | BindingFlags.Instance)!.GetValue(handle)!;
    private static bool Equivalent(object? left, object? right)
    {
        if (left is IList list && right is IList other) return list.Count == other.Count && list.Cast<object?>().Zip(other.Cast<object?>()).All(pair => Equals(pair.First, pair.Second));
        return Equals(left, right);
    }
}
