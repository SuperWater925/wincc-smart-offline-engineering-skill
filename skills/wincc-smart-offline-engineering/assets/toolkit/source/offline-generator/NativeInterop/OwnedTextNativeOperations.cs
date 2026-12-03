// SPDX-License-Identifier: MIT
using System.Collections;
using System.Security.Cryptography;
using System.Text.Json;
using System.Xml;
using System.Xml.Linq;
using SmartOfflineResearch;

namespace SmartOfflineGenerator;

// Data-only replacement of the already certified, unstyled single-language
// text shape. SQL ownership and all consumer checks belong to the caller.
public static class OwnedTextNativeOperations
{
    private const int MaxBlobBytes = 2 * 1024 * 1024;
    public const int MaxTextCharacters = 262144;

    public static object Execute(string install, IReadOnlyList<ProjectTypeEntry> types, string operation, JsonElement payload)
    {
        _ = types;
        bool build = operation == "ownedTextBuild";
        if (!build && operation != "ownedTextRead") throw new NotSupportedException(operation);
        string[] allowed = build
            ? ["textHashtable", "miscellaneousHashtable", "languageSlots", "afterText"]
            : ["textHashtable", "miscellaneousHashtable", "languageSlots"];
        if (payload.ValueKind != JsonValueKind.Object || payload.EnumerateObject().Count() != allowed.Length ||
            payload.EnumerateObject().Any(x => !allowed.Contains(x.Name, StringComparer.Ordinal)) ||
            payload.EnumerateObject().Select(x => x.Name).Distinct(StringComparer.Ordinal).Count() != allowed.Length)
            throw new ArgumentException("Owned text payload has an unexpected, duplicated, or missing property");
        var languages = payload.GetProperty("languageSlots");
        if (languages.ValueKind != JsonValueKind.Array || languages.GetArrayLength() != 1)
            throw new NotSupportedException("Owned text supports exactly one existing project language");
        var language = languages[0];
        if (language.ValueKind != JsonValueKind.Object || language.EnumerateObject().Count() != 2 ||
            language.EnumerateObject().Any(x => x.Name is not ("name" or "number")))
            throw new ArgumentException("Language slot contains only name and number");
        string name = language.GetProperty("name").GetString() ?? throw new ArgumentException("Language name is missing");
        int number = language.GetProperty("number").GetInt32();
        if (string.IsNullOrWhiteSpace(name) || name.Length > 128 || number is < 0 or > 31)
            throw new ArgumentException("Invalid existing project language");
        LanguageSlot[] slots = [new(name, number)];
        byte[] beforeBlob = Bytes(payload, "textHashtable");
        byte[] miscellaneous = Bytes(payload, "miscellaneousHashtable");
        var builder = new NativeTextBuilder(install);
        var table = builder.Decode(beforeBlob);
        if (table.Count != 1 || !table.ContainsKey(name) || table[name] is not string beforeXml)
            throw new NotSupportedException("Stored text must contain only the exact existing project language");
        string beforePlain = ReadPlainXml(beforeXml);
        var misc = builder.Decode(miscellaneous);
        if (misc.Count != 0 && (misc.Count != 1 || !misc.ContainsKey("SkipEmptyTextInit") || misc["SkipEmptyTextInit"] is not true))
            throw new NotSupportedException("Unknown miscellaneous text metadata is not rewritten");
        string plain = build ? payload.GetProperty("afterText").GetString() ?? throw new ArgumentException("afterText must be a string") : beforePlain;
        ValidatePlain(plain);
        if (build && plain == beforePlain) throw new ArgumentException("Owned text replacement must change the plain text");
        var generated = build ? builder.Build(slots, new Dictionary<string, string> { [name] = plain }) : null;
        byte[] blob = generated?.TextHashtable ?? beforeBlob;
        string xml = generated is null ? beforeXml : generated.FormattedTexts[name];
        var reread = builder.Decode(blob);
        if (reread.Count != 1 || reread[name] is not string rereadXml || ReadPlainXml(rereadXml) != plain || xml != rereadXml)
            throw new InvalidDataException("Owned text native roundtrip changed its language, XML or plain text");
        var columns = Enumerable.Range(0, 32).ToDictionary(x => "Language" + x, _ => (string?)null);
        columns["Language" + number] = SearchCache(plain);
        return new
        {
            decoded = true, languageSlots = new[] { new { name, number } }, plainText = plain, formattedText = xml,
            TextHashtable = blob, MiscellaneousHashtable = miscellaneous,
            Hashcodes = builder.CalculateHashcodes(slots, reread), LanguageColumns = columns,
            NativeRoundtripEqual = true, rawTextHashtableSha256 = Hash(blob), miscellaneousHashtableSha256 = Hash(miscellaneous),
            beforePlainText = beforePlain, beforeFormattedText = beforeXml, beforeTextHashtableSha256 = Hash(beforeBlob),
            engineeringHostStarted = false, sqlConnected = false
        };
    }

    public static string ReadPlainXml(string xml)
    {
        if (xml.Length > MaxTextCharacters * 6 + 64) throw new InvalidDataException("Text XML exceeds the hard limit");
        using var reader = XmlReader.Create(new StringReader(xml), new XmlReaderSettings
        {
            DtdProcessing = DtdProcessing.Prohibit, XmlResolver = null,
            MaxCharactersInDocument = MaxTextCharacters * 6 + 64, IgnoreWhitespace = false
        });
        var document = XDocument.Load(reader, LoadOptions.PreserveWhitespace);
        var root = document.Root;
        if (document.Declaration is not null || document.Nodes().Any(x => x != root) || root is null ||
            root.Name != XName.Get("text") || root.HasAttributes ||
            root.Nodes().Any(x => x is not XText || x is XCData))
            throw new NotSupportedException("Only an unstyled <text> element with plain text is supported; formatted spans and unknown XML are rejected");
        string plain = root.Value;
        ValidatePlain(plain);
        return plain;
    }

    public static string SearchCache(string plain)
    {
        ValidatePlain(plain);
        int length = Math.Min(100, plain.Length);
        if (length < plain.Length && length > 0 && char.IsHighSurrogate(plain[length - 1]) && char.IsLowSurrogate(plain[length])) length--;
        return plain[..length];
    }

    private static void ValidatePlain(string plain)
    {
        if (plain.Length > MaxTextCharacters) throw new InvalidDataException("Plain text exceeds the hard UTF-16 limit");
        XmlConvert.VerifyXmlChars(plain);
    }

    private static byte[] Bytes(JsonElement payload, string property)
    {
        string value = payload.GetProperty(property).GetString() ?? throw new ArgumentException(property + " must be Base64");
        if (value.Length > (long)(MaxBlobBytes + 2) / 3 * 4) throw new InvalidDataException("Text blob exceeds the hard limit");
        byte[] bytes = Convert.FromBase64String(value);
        if (bytes.Length == 0 || bytes.Length > MaxBlobBytes || Convert.ToBase64String(bytes) != value)
            throw new InvalidDataException(property + " must be nonempty bounded canonical Base64");
        return bytes;
    }

    private static string Hash(byte[] bytes) => Convert.ToHexString(SHA256.HashData(bytes));
}
