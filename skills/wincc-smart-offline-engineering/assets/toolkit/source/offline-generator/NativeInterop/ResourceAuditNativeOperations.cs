// SPDX-License-Identifier: MIT
using System.Buffers.Binary;
using System.Collections;
using System.Drawing;
using System.Drawing.Imaging;
using System.Globalization;
using System.IO.Compression;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Runtime.Loader;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Xml;
using System.Xml.Linq;
using SmartOfflineResearch;

namespace SmartOfflineGenerator;

// Read-only data inspection. No engineering host, UI, SQL or device operations.
public static class ResourceAuditNativeOperations
{
    public const int MaxCompressedImageBytes = 16 * 1024 * 1024;
    public const int MaxPngBytes = 64 * 1024 * 1024;
    public const int MaxImageDimension = 8192;
    public const long MaxImagePixels = 16L * 1024 * 1024;
    private const int MaxBlobBytes = 8 * 1024 * 1024;
    private const int MaxTextBytes = 2 * 1024 * 1024;

    public static object Execute(string install, IReadOnlyList<ProjectTypeEntry> types, JsonElement payload)
    {
        if (payload.ValueKind != JsonValueKind.Object || payload.EnumerateObject().Any(x => x.Name != "items"))
            throw new ArgumentException("Resource payload contains only items");
        var items = payload.GetProperty("items");
        if (items.ValueKind != JsonValueKind.Array || items.GetArrayLength() > 32)
            throw new ArgumentException("Resource batches contain at most 32 items");
        var keys = new HashSet<string>(StringComparer.Ordinal);
        foreach (var item in items.EnumerateArray())
        {
            var key = item.GetProperty("key").GetString();
            if (string.IsNullOrWhiteSpace(key) || key.Length > 256 || !keys.Add(key))
                throw new ArgumentException("Resource keys must be nonempty and unique");
        }
        Codec? codec = null;
        NativeTextBuilder? text = null;
        var results = new List<object>();
        foreach (var item in items.EnumerateArray())
        {
            string key = item.GetProperty("key").GetString()!;
            try
            {
                string kind = item.GetProperty("kind").GetString()!;
                string[] allowed = kind switch
                {
                    "text" => ["key", "kind", "textHashtable", "languageSlots", "isFormattedText"],
                    "blob" => ["key", "kind", "byteBlob"],
                    "image" => ["key", "kind", "oleStream", "imageType", "fileExtension"],
                    _ => throw new ArgumentException("Unknown resource kind")
                };
                if (item.EnumerateObject().Any(x => !allowed.Contains(x.Name, StringComparer.Ordinal)))
                    throw new ArgumentException("Unexpected resource observation property");
                object decoded = kind switch
                {
                    "text" => ReadText(text ??= new NativeTextBuilder(install), item),
                    "blob" => (codec ??= new Codec(install, types)).Read(item),
                    "image" => ReadImage(item),
                    _ => throw new InvalidOperationException()
                };
                results.Add(new { key, decoded });
            }
            catch (Exception exception)
            {
                while (exception is TargetInvocationException { InnerException: not null }) exception = exception.InnerException!;
                results.Add(new { key, error = exception.GetType().Name + ": " + exception.Message });
            }
        }
        return new { decoded = true, results, engineeringHostStarted = false, sqlConnected = false };
    }

    private static byte[] LimitedBytes(JsonElement item, string name, int maximum)
    {
        string value = item.GetProperty(name).GetString() ?? throw new ArgumentException(name + " must be Base64");
        if (value.Length > (long)(maximum + 2) / 3 * 4) throw new InvalidDataException(name + " exceeds the encoded limit");
        byte[] bytes = Convert.FromBase64String(value);
        if (bytes.Length > maximum || Convert.ToBase64String(bytes) != value)
            throw new InvalidDataException(name + " must use bounded canonical Base64");
        return bytes;
    }

    private static object ReadText(NativeTextBuilder builder, JsonElement item)
    {
        byte[] bytes = LimitedBytes(item, "textHashtable", MaxTextBytes);
        var format = item.GetProperty("isFormattedText");
        if (format.ValueKind is not (JsonValueKind.True or JsonValueKind.False))
            throw new InvalidDataException("The persisted IsFormattedText flag must be a known Boolean; null is not inferred");
        bool isFormattedText = format.GetBoolean();
        var table = builder.Decode(bytes);
        var stored = new SortedDictionary<string, string?>(StringComparer.Ordinal);
        var formatted = new SortedDictionary<string, string?>(StringComparer.Ordinal);
        var plain = new SortedDictionary<string, string?>(StringComparer.Ordinal);
        var issues = new List<object>();
        foreach (DictionaryEntry pair in table)
        {
            if (pair.Key is not string language || pair.Value is not string xml)
            {
                issues.Add(new { reason = "non_string_language_or_text", keyType = pair.Key?.GetType().FullName, valueType = pair.Value?.GetType().FullName });
                continue;
            }
            stored.Add(language, xml);
            if (!isFormattedText) { plain.Add(language, xml); continue; }
            formatted.Add(language, xml);
            try
            {
                using var reader = XmlReader.Create(new StringReader(xml), new XmlReaderSettings
                {
                    DtdProcessing = DtdProcessing.Prohibit, XmlResolver = null,
                    MaxCharactersInDocument = MaxTextBytes
                });
                var element = XElement.Load(reader);
                if (element.Name.LocalName != "text") throw new InvalidDataException("Expected the native text XML root");
                plain.Add(language, element.Value);
            }
            catch (Exception error) when (error is XmlException or InvalidDataException)
            {
                plain.Add(language, null);
                issues.Add(new { reason = "text_xml_unreadable", language, error = error.Message });
            }
        }
        var slots = item.GetProperty("languageSlots").EnumerateArray().Select(x =>
            new { name = x.GetProperty("name").GetString(), number = x.GetProperty("number").GetInt32() }).ToArray();
        if (slots.Any(x => string.IsNullOrWhiteSpace(x.name) || x.number is < 0 or > 31)
            || slots.Select(x => x.name).Distinct(StringComparer.Ordinal).Count() != slots.Length
            || slots.Select(x => x.number).Distinct().Count() != slots.Length)
            throw new InvalidDataException("Project language slots must have unique names and numbers 0..31");
        return new
        {
            decoded = true, complete = issues.Count == 0, isFormattedText, storedTexts = stored, formattedTexts = formatted, plainTexts = plain,
            languageKeys = stored.Keys.ToArray(), projectLanguageSlots = slots,
            missingProjectLanguages = slots.Where(x => !stored.ContainsKey(x.name!)).Select(x => x.name).ToArray(),
            unexpectedLanguageKeys = stored.Keys.Where(x => !slots.Any(s => s.name == x)).ToArray(),
            byteLength = bytes.Length, byteSha256 = Hash(bytes), issues,
            scope = "Read all stored language keys only; no text or language configuration is changed"
        };
    }

    private static object ReadImage(JsonElement item)
    {
        if (item.GetProperty("imageType").GetInt32() != 1 ||
            !string.Equals(item.GetProperty("fileExtension").GetString(), ".png", StringComparison.OrdinalIgnoreCase))
            throw new NotSupportedException("Only the audited ImageType 1 PNG payload is supported");
        byte[] compressed = LimitedBytes(item, "oleStream", MaxCompressedImageBytes);
        if (compressed.Length < 18 || compressed[0] != 0x1f || compressed[1] != 0x8b)
            throw new InvalidDataException("Expected a gzip PNG OleStream");
        using var packed = new MemoryStream(compressed, false);
        using var gzip = new GZipStream(packed, CompressionMode.Decompress);
        using var output = new MemoryStream();
        byte[] buffer = new byte[81920];
        int read;
        while ((read = gzip.Read(buffer, 0, buffer.Length)) != 0)
        {
            if (output.Length + read > MaxPngBytes) throw new InvalidDataException("Inflated PNG exceeds the hard byte limit");
            output.Write(buffer, 0, read);
        }
        byte[] png = output.ToArray();
        if (png.Length < 45 || !png.AsSpan(0, 8).SequenceEqual(new byte[] { 137, 80, 78, 71, 13, 10, 26, 10 }))
            throw new InvalidDataException("The inflated payload is not PNG");
        int offset = 8, chunks = 0, width = 0, height = 0, colorType = -1, bitDepth = -1;
        bool header = false, data = false, end = false, transparency = false, palette = false, dataEnded = false;
        int paletteEntries = 0;
        while (offset < png.Length)
        {
            if (png.Length - offset < 12) throw new InvalidDataException("Truncated PNG chunk");
            uint length = BinaryPrimitives.ReadUInt32BigEndian(png.AsSpan(offset, 4));
            if (length > MaxPngBytes || (long)offset + 12 + length > png.Length)
                throw new InvalidDataException("PNG chunk length escapes the payload");
            string name = Encoding.ASCII.GetString(png, offset + 4, 4);
            if (name.Any(x => !char.IsAsciiLetter(x))) throw new InvalidDataException("Invalid PNG chunk name");
            if (!char.IsAsciiLetterUpper(name[2])) throw new NotSupportedException("The static PNG policy requires an uppercase reserved chunk letter");
            uint expectedCrc = BinaryPrimitives.ReadUInt32BigEndian(png.AsSpan(offset + 8 + (int)length, 4));
            if (Crc32(png.AsSpan(offset + 4, 4 + (int)length)) != expectedCrc)
                throw new InvalidDataException("PNG chunk CRC differs: " + name);
            if (++chunks > 100000) throw new InvalidDataException("PNG chunk count exceeds the hard limit");
            if (!header && name != "IHDR") throw new InvalidDataException("IHDR must be the first PNG chunk");
            if (name is "acTL" or "fcTL" or "fdAT") throw new NotSupportedException("Animated PNG is outside the static resource contract");
            if (data && name != "IDAT") dataEnded = true;
            if (name == "IHDR")
            {
                if (header || length != 13) throw new InvalidDataException("PNG requires one exact IHDR");
                uint w = BinaryPrimitives.ReadUInt32BigEndian(png.AsSpan(offset + 8, 4));
                uint h = BinaryPrimitives.ReadUInt32BigEndian(png.AsSpan(offset + 12, 4));
                if (w == 0 || h == 0 || w > MaxImageDimension || h > MaxImageDimension || (long)w * h > MaxImagePixels)
                    throw new InvalidDataException("PNG dimensions exceed the hard contract");
                width = (int)w; height = (int)h; bitDepth = png[offset + 16]; colorType = png[offset + 17];
                bool validDepth = colorType switch
                {
                    0 => bitDepth is 1 or 2 or 4 or 8 or 16,
                    2 or 4 or 6 => bitDepth is 8 or 16,
                    3 => bitDepth is 1 or 2 or 4 or 8,
                    _ => false
                };
                if (!validDepth || png[offset + 18] != 0 || png[offset + 19] != 0 || png[offset + 20] > 1)
                    throw new InvalidDataException("Unsupported PNG header methods or color type");
                header = true;
            }
            else if (name == "PLTE")
            {
                if (palette || data || transparency || colorType is 0 or 4 || length == 0 || length % 3 != 0 || length > 768)
                    throw new InvalidDataException("PNG PLTE duplication/order/color/length is outside the contract");
                paletteEntries = (int)length / 3;
                if (colorType == 3 && paletteEntries > (1 << bitDepth))
                    throw new InvalidDataException("PNG palette exceeds the indexed bit depth");
                palette = true;
            }
            else if (name == "IDAT")
            {
                if (dataEnded || (colorType == 3 && !palette))
                    throw new InvalidDataException("PNG IDAT must be consecutive and indexed images need PLTE first");
                data = true;
            }
            else if (name == "tRNS")
            {
                if (transparency || data || colorType is 4 or 6 ||
                    (colorType == 0 && length != 2) || (colorType == 2 && length != 6) ||
                    (colorType == 3 && (!palette || length == 0 || length > paletteEntries)))
                    throw new InvalidDataException("PNG tRNS duplication/order/color/length is outside the contract");
                if (colorType is 0 or 2 && bitDepth < 16)
                    for (int i = 0; i < length; i += 2)
                        if (BinaryPrimitives.ReadUInt16BigEndian(png.AsSpan(offset + 8 + i, 2)) >= (1 << bitDepth))
                            throw new InvalidDataException("PNG tRNS sample exceeds the channel bit depth");
                transparency = true;
            }
            else if (name == "IEND")
            {
                if (length != 0 || !data || (long)offset + 12 != png.Length)
                    throw new InvalidDataException("PNG IEND/data/trailing bytes are invalid");
                end = true;
            }
            else if (char.IsAsciiLetterUpper(name[0]) && name != "PLTE")
                throw new NotSupportedException("Unknown critical PNG chunk: " + name);
            offset += checked(12 + (int)length);
        }
        if (!header || !data || !end) throw new InvalidDataException("PNG structure is incomplete");
        using var imageStream = new MemoryStream(png, false);
        using var image = Image.FromStream(imageStream, false, true);
        if (image.RawFormat.Guid != ImageFormat.Png.Guid || image.Width != width || image.Height != height)
            throw new InvalidDataException("PNG decoder disagrees with IHDR");
        using var raster = new Bitmap(image);
        var rectangle = new Rectangle(0, 0, width, height);
        var locked = raster.LockBits(rectangle, ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
        long nonOpaque = 0, transparent = 0;
        byte minAlpha = 255, maxAlpha = 0;
        using var rasterHash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        try
        {
            byte[] row = new byte[checked(width * 4)];
            for (int y = 0; y < height; y++)
            {
                Marshal.Copy(IntPtr.Add(locked.Scan0, checked(y * locked.Stride)), row, 0, row.Length);
                rasterHash.AppendData(row);
                for (int x = 3; x < row.Length; x += 4)
                {
                    byte alpha = row[x];
                    minAlpha = Math.Min(minAlpha, alpha); maxAlpha = Math.Max(maxAlpha, alpha);
                    if (alpha < 255) nonOpaque++;
                    if (alpha == 0) transparent++;
                }
            }
        }
        finally { raster.UnlockBits(locked); }
        return new
        {
            decoded = true, complete = true, format = "png", compression = "gzip",
            pngSha256 = Hash(png), compressedSha256 = Hash(compressed),
            width, height, pngByteLength = png.Length, compressedByteLength = compressed.Length,
            png_header_valid = true, png_chunk_crc_valid = true, png_chunk_order_policy_valid = true, png_decoder_valid = true,
            fullRasterDecodeVerified = true, pngColorType = colorType, pngBitDepth = bitDepth,
            hasAlphaChannel = colorType is 4 or 6 || transparency, hasNonOpaquePixels = nonOpaque > 0,
            nonOpaquePixelCount = nonOpaque, transparentPixelCount = transparent,
            minAlpha, maxAlpha, alphaSampleBits = 8, decoderPixelFormat = image.PixelFormat.ToString(),
            rasterSha256 = Convert.ToHexString(rasterHash.GetHashAndReset()),
            scope = "CRC, bounded static chunk-order policy and GDI raster decoding; not a general PNG conformance validator or SMART rendering/loading/compilation test"
        };
    }

    private static string Hash(byte[] bytes) => Convert.ToHexString(SHA256.HashData(bytes));
    private static readonly uint[] CrcTable = MakeCrcTable();
    private static uint[] MakeCrcTable()
    {
        var table = new uint[256];
        for (uint n = 0; n < table.Length; n++)
        {
            uint value = n;
            for (int bit = 0; bit < 8; bit++) value = (value & 1) != 0 ? 0xedb88320U ^ (value >> 1) : value >> 1;
            table[n] = value;
        }
        return table;
    }
    private static uint Crc32(ReadOnlySpan<byte> bytes)
    {
        uint crc = 0xffffffffU;
        foreach (byte value in bytes) crc = CrcTable[(crc ^ value) & 0xff] ^ (crc >> 8);
        return crc ^ 0xffffffffU;
    }

    private sealed class Codec
    {
        private readonly object mapper, transformer;
        private readonly MethodInfo decode;
        private readonly Type handleType;
        private readonly FieldInfo handleId, handleName;
        private readonly object messageTypeResolution;
        public Codec(string install, IReadOnlyList<ProjectTypeEntry> types)
        {
            string messagePath = Path.GetFullPath(Path.Combine(install, "Message.Interfaces.dll"));
            var messageIdentity = AssemblyName.GetAssemblyName(messagePath);
            string? messageProductVersion = System.Diagnostics.FileVersionInfo.GetVersionInfo(messagePath).ProductVersion;
            if (messageIdentity.Name != "Message.Interfaces" || messageIdentity.Version != new Version(500, 201, 0, 0) || messageProductVersion != "5.0.2.1")
                throw new NotSupportedException("The Message.Interfaces data contract requires product5.0.2.1 and assembly500.201.0.0");
            _ = new NativeTextBuilder(install);
            var messageAssembly = AssemblyLoadContext.Default.LoadFromAssemblyPath(messagePath);
            if (!string.Equals(Path.GetFullPath(messageAssembly.Location), messagePath, StringComparison.OrdinalIgnoreCase))
                throw new InvalidDataException("Message data assembly was resolved from another location");
            var viewTypes = messageAssembly.GetType("Siemens.Simatic.Hmi.Utah.Message.ViewTypes", true)!;
            var expectedViewValues = new SortedDictionary<string, short>(StringComparer.Ordinal)
                { ["FwViewTypeComplex"] = 0, ["FwViewTypeSimple"] = 16, ["FwViewTypeLine"] = 32, ["None"] = 33 };
            if (!viewTypes.IsEnum || Enum.GetUnderlyingType(viewTypes) != typeof(short) ||
                !Enum.GetNames(viewTypes).OrderBy(x => x, StringComparer.Ordinal).SequenceEqual(expectedViewValues.Keys, StringComparer.Ordinal) ||
                expectedViewValues.Any(x => Convert.ToInt16(Enum.Parse(viewTypes, x.Key), CultureInfo.InvariantCulture) != x.Value))
                throw new NotSupportedException("Message ViewTypes is outside the audited enum shape");
            messageTypeResolution = new { assembly = messageIdentity.Name, assemblyVersion = messageIdentity.Version.ToString(), productVersion = messageProductVersion, type = viewTypes.FullName, underlyingType = "System.Int16", values = expectedViewValues, dataOnly = true };
            var provider = AssemblyLoadContext.Default.LoadFromAssemblyPath(Path.Combine(install, "Database.Conversion.dll"))
                .GetType("Siemens.Simatic.Hmi.Utah.Database.Conversion.SimpleTypeInfoProvider", true)!;
            mapper = Activator.CreateInstance(provider, BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.Instance, null,
                [types.ToDictionary(x => x.TypeCode, x => x.TypeName), types.ToDictionary(x => x.TypeName, x => x.TypeCode)], CultureInfo.InvariantCulture)!;
            var type = AssemblyLoadContext.Default.LoadFromAssemblyPath(Path.Combine(install, "Transformers/HmiBasicTransformer.dll"))
                .GetType("Siemens.Simatic.Hmi.Utah.Database.Transformer.TransformerBlobHandling", true)!;
            transformer = Activator.CreateInstance(type)!;
            decode = type.GetMethods().Single(x => x.Name == "DeScrambleBlob" && x.GetParameters().Length == 3);
            handleType = AssemblyLoadContext.Default.LoadFromAssemblyPath(Path.Combine(install, "Common.Interfaces.dll"))
                .GetType("Siemens.Simatic.Hmi.Utah.Common.Base.HmiObjectHandle", true)!;
            handleId = handleType.GetField("id", BindingFlags.Instance | BindingFlags.NonPublic)!;
            handleName = handleType.GetField("hmiType", BindingFlags.Instance | BindingFlags.NonPublic)!;
            _ = AssemblyLoadContext.Default.LoadFromAssemblyPath(Path.Combine(install, "Dynamics.Interfaces.dll"));
        }

        public object Read(JsonElement item)
        {
            byte[] bytes = LimitedBytes(item, "byteBlob", MaxBlobBytes);
            IDictionary data = new Hashtable();
            decode.Invoke(transformer, [data, bytes, mapper]);
            var references = new List<object>();
            var issues = new List<string>();
            var visited = new HashSet<object>(ReferenceEqualityComparer.Instance);
            int nodes = 0;
            object? Describe(object? value, string path, int depth)
            {
                if (value is null) return null;
                var type = value.GetType();
                if (++nodes > 20000 || depth > 16)
                {
                    issues.Add("inspection_limit:" + path);
                    return new { type = type.FullName, incomplete = true };
                }
                if (type == handleType)
                {
                    var id = (Guid)handleId.GetValue(value)!;
                    var name = (string?)handleName.GetValue(value);
                    if (id != Guid.Empty) references.Add(new { path, id, type = name });
                    return new { type = type.FullName, id, hmiType = name };
                }
                if (value is string text)
                {
                    if (text.Length > 32768) { issues.Add("string_limit:" + path); return new { type = type.FullName, length = text.Length, sha256 = Hash(Encoding.UTF8.GetBytes(text)), incomplete = true }; }
                    return new { type = type.FullName, value = text };
                }
                if (type.IsEnum)
                    return new { type = type.FullName, assembly = type.Assembly.GetName().Name, value = Convert.ToString(value, CultureInfo.InvariantCulture), numericValue = Convert.ToString(Convert.ChangeType(value, Enum.GetUnderlyingType(type), CultureInfo.InvariantCulture), CultureInfo.InvariantCulture) };
                if (type.IsPrimitive || value is Guid || value is decimal)
                    return new { type = type.FullName, value = Convert.ToString(value, CultureInfo.InvariantCulture) };
                if (value is byte[] binary) return new { type = type.FullName, byteLength = binary.Length, sha256 = Hash(binary) };
                if (!type.IsValueType && !visited.Add(value)) return new { type = type.FullName, sharedReference = true };
                if (value is IDictionary map)
                {
                    if (map.Count > 4096) { issues.Add("dictionary_limit:" + path); return new { type = type.FullName, count = map.Count, incomplete = true }; }
                    return map.Cast<DictionaryEntry>().OrderBy(x => x.Key.ToString(), StringComparer.Ordinal)
                        .ToDictionary(x => x.Key.ToString()!, x => Describe(x.Value, path.Length == 0 ? x.Key.ToString()! : path + "." + x.Key, depth + 1), StringComparer.Ordinal);
                }
                if (value is IList list)
                {
                    if (list.Count > 4096) { issues.Add("list_limit:" + path); return new { type = type.FullName, count = list.Count, incomplete = true }; }
                    return new { type = type.FullName, items = list.Cast<object?>().Select((x, n) => Describe(x, path + "[" + n + "]", depth + 1)).ToArray() };
                }
                var fields = new SortedDictionary<string, object?>(StringComparer.Ordinal);
                for (Type? current = type; current is not null && current != typeof(object); current = current.BaseType)
                    foreach (var field in current.GetFields(BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.DeclaredOnly))
                    {
                        string key = current.FullName + "::" + field.Name;
                        fields[key] = Describe(field.GetValue(value), path + "." + key, depth + 1);
                    }
                return new { type = type.FullName, fields };
            }
            object? properties = Describe(data, "", 0);
            object? nativeValue = properties is IDictionary<string, object?> map && map.TryGetValue("NativeValue", out var observedValue)
                ? observedValue : null;
            return new
            {
                decoded = true, complete = issues.Count == 0, properties,
                propertyKeys = data.Keys.Cast<string>().OrderBy(x => x, StringComparer.Ordinal).ToArray(),
                hasNativeValue = data.Contains("NativeValue"),
                nativeValue,
                objectReferences = references, byteLength = bytes.Length, byteSha256 = Hash(bytes), issues, messageTypeResolution,
                scope = "Stored data fields/handles only; no host getters or runtime semantics"
            };
        }
    }
}
