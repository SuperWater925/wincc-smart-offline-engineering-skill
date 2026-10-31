// SPDX-License-Identifier: MIT
using System.Collections;
using System.Reflection;
using System.Runtime.Loader;
using System.Text;
using System.Xml;

namespace SmartOfflineResearch;

public sealed record LanguageSlot(string Name, int Number);
public sealed record NativeTextPayload(
    byte[] TextHashtable,
    byte[] MiscellaneousHashtable,
    int[] Hashcodes,
    IReadOnlyDictionary<string, string?> LanguageColumns,
    IReadOnlyDictionary<string, string> FormattedTexts,
    bool NativeRoundtripEqual);

// Pure data helper. It loads the already installed native serializer and text
// hashing component; it never starts HmiES, creates UI, connects to SQL or PLC.
// Current supported scope: one existing project language, unstyled plain text.
public sealed class NativeTextBuilder
{
    private readonly MethodInfo serialize;
    private readonly MethodInfo deserialize;
    private readonly MethodInfo calculateMd5;
    private readonly MethodInfo hashWords;
    private readonly object databaseMode;
    private readonly object optimalCompression;

    public NativeTextBuilder(string installDirectory)
    {
        string[] subdirectories = ["", "Transformers", "Services", "Animations", "Managers", "Extern/Microsoft", "Extern"];
        AssemblyLoadContext.Default.Resolving += (context, name) =>
        {
            foreach (var directory in subdirectories)
            {
                var path = Path.Combine(installDirectory, directory, name.Name + ".dll");
                if (File.Exists(path)) return context.LoadFromAssemblyPath(path);
            }
            return null;
        };
        foreach (var assembly in new[] { "Common.Interfaces", "Common.InterfacesUI", "Common.Base", "VersionStore.Interfaces", "Managers/VersionStore.LogFileManager" })
            AssemblyLoadContext.Default.LoadFromAssemblyPath(Path.Combine(installDirectory, assembly + ".dll"));
        var formatterAssembly = AssemblyLoadContext.Default.LoadFromAssemblyPath(Path.Combine(installDirectory, "Common.Utils.Serialization.dll"));
        var formatter = formatterAssembly.GetType("Siemens.Simatic.Hmi.Utah.Common.Utils.Serialization.UtahBinaryFormatter", true)!;
        serialize = formatter.GetMethods().Single(method => method.Name == "Serialize" && !method.IsGenericMethod && method.GetParameters().Length == 3 && method.GetParameters()[0].ParameterType == typeof(object));
        deserialize = formatter.GetMethods().Single(method => method.Name == "Deserialize" && !method.IsGenericMethod && method.GetParameters().Length == 1 && method.GetParameters()[0].ParameterType == typeof(byte[]));
        // Native TextHashtableHelper uses Serialize(object, Database=1, Optimal=0).
        databaseMode = Enum.ToObject(serialize.GetParameters()[1].ParameterType, 1);
        optimalCompression = Enum.ToObject(serialize.GetParameters()[2].ParameterType, 0);
        var textAssembly = AssemblyLoadContext.Default.LoadFromAssemblyPath(Path.Combine(installDirectory, "Text.Interfaces.dll"));
        var dactylogram = textAssembly.GetType("Siemens.Simatic.Hmi.Utah.Text.DactylogramHelper", true)!;
        calculateMd5 = dactylogram.GetMethod("CalculateMD5", BindingFlags.Public | BindingFlags.Static)!;
        hashWords = dactylogram.GetMethod("ConvertByteArrayToUIntArray", BindingFlags.Public | BindingFlags.Static)!;
    }

    public Hashtable Decode(byte[] bytes) => (Hashtable)deserialize.Invoke(null, [bytes])!;
    public byte[] Encode(Hashtable table) => (byte[])serialize.Invoke(null, [table, databaseMode, optimalCompression])!;

    public int[] CalculateHashcodes(IReadOnlyList<LanguageSlot> languageSlots, Hashtable formattedTexts)
    {
        ValidateLanguages(languageSlots);
        var names = new ArrayList(languageSlots.Select(slot => slot.Name).ToArray());
        var md5 = (byte[])calculateMd5.Invoke(null, [names, formattedTexts, new StringBuilder()])!;
        var words = (uint[])hashWords.Invoke(null, [md5])!;
        if (words.Length != 4) throw new InvalidDataException("Native text hash did not contain four words");
        return words.Select(word => unchecked((int)word)).ToArray();
    }

    public NativeTextPayload Build(IReadOnlyList<LanguageSlot> languageSlots, IReadOnlyDictionary<string, string> plainTexts)
    {
        ValidateLanguages(languageSlots);
        if (plainTexts.Count != languageSlots.Count || plainTexts.Keys.Any(key => !languageSlots.Any(slot => slot.Name == key)))
            throw new ArgumentException("Provide exactly the existing project language key; do not add or omit languages");
        var formatted = new Hashtable();
        var displayColumns = Enumerable.Range(0, 32).ToDictionary(number => "Language" + number, _ => (string?)null);
        var formattedOutput = new Dictionary<string, string>();
        foreach (var slot in languageSlots)
        {
            var plain = plainTexts[slot.Name] ?? throw new ArgumentException("Text cannot be null");
            var xml = ToFormattedXml(plain);
            formatted.Add(slot.Name, xml);
            formattedOutput.Add(slot.Name, xml);
            // These are search/display caches. The full text remains in the Blob.
            var cacheLength = Math.Min(plain.Length, 100);
            if (cacheLength < plain.Length && cacheLength > 0 && char.IsHighSurrogate(plain[cacheLength - 1]) && char.IsLowSurrogate(plain[cacheLength])) cacheLength--;
            displayColumns["Language" + slot.Number] = plain[..cacheLength];
        }
        var misc = new Hashtable { ["SkipEmptyTextInit"] = true };
        var blob = Encode(formatted);
        var miscBlob = Encode(misc);
        var decoded = Decode(blob);
        var reread = decoded.Count == formatted.Count && formatted.Keys.Cast<string>().All(key => Equals(formatted[key], decoded[key]));
        var miscReread = Decode(miscBlob);
        if (!reread || !Equals(miscReread["SkipEmptyTextInit"], true)) throw new InvalidDataException("Native text serialization roundtrip failed");
        return new(blob, miscBlob, CalculateHashcodes(languageSlots, formatted), displayColumns, formattedOutput, reread);
    }

    public static string ToFormattedXml(string plainText)
    {
        XmlConvert.VerifyXmlChars(plainText);
        var buffer = new StringBuilder();
        using (var writer = XmlWriter.Create(buffer, new XmlWriterSettings
        {
            OmitXmlDeclaration = true,
            ConformanceLevel = ConformanceLevel.Fragment,
            NewLineHandling = NewLineHandling.Entitize,
            CheckCharacters = true
        }))
        {
            writer.WriteStartElement("text");
            writer.WriteString(plainText);
            writer.WriteFullEndElement();
        }
        var xml = buffer.ToString();
        using var reader = XmlReader.Create(new StringReader(xml), new XmlReaderSettings { DtdProcessing = DtdProcessing.Prohibit });
        reader.MoveToContent();
        if (reader.ReadElementContentAsString() != plainText) throw new InvalidDataException("Plain text XML roundtrip changed content");
        return xml;
    }

    private static void ValidateLanguages(IReadOnlyList<LanguageSlot> languageSlots)
    {
        if (languageSlots.Count != 1) throw new NotSupportedException("This first module supports exactly one existing project language; multi-language ordering requires further native evidence");
        var slot = languageSlots[0];
        if (string.IsNullOrWhiteSpace(slot.Name) || slot.Number is < 0 or > 31) throw new ArgumentException("Language must be a real project language numbered 0..31, excluding prototypes");
    }
}
