// SPDX-License-Identifier: MIT
using System.Collections;
using System.Drawing;
using System.Globalization;
using System.Reflection;
using System.Runtime.Loader;
using System.Text.Json;

namespace SmartOfflineGenerator;

// Construct the detached native data model/proxy only. No asset view,
// manager host, engineering UI, Runtime or connection is constructed.
public static class TemplateStyleNativeOperations
{
    public static object ReadFont(string install, JsonElement payload)
    {
        _ = new SmartOfflineResearch.NativeTextBuilder(install);
        var description = payload.GetProperty("fontDescription").GetString();
        if (string.IsNullOrWhiteSpace(description)) throw new InvalidDataException("Missing native font descriptor");
        var generator = Load(install, "Text.Interfaces").GetType("Siemens.Simatic.Hmi.Utah.Text.FontGenerator", true)!;
        var read = generator.GetMethod("CreateFontFromFontId", BindingFlags.Public | BindingFlags.Static)!;
        var write = generator.GetMethods(BindingFlags.Public | BindingFlags.Static).Single(method => method.Name == "CreateFontId" &&
            method.GetParameters().Length == 1 && method.GetParameters()[0].ParameterType == typeof(Font));
        using var font = (Font)read.Invoke(null, [description])!;
        if (font.Unit is not (GraphicsUnit.Point or GraphicsUnit.Pixel) || !float.IsFinite(font.Size) || font.Size <= 0)
            throw new NotSupportedException("Font unit or size is outside the audited Point/Pixel contract");
        var normalized = (string)write.Invoke(null, [font])!;
        using var roundTrip = (Font)read.Invoke(null, [normalized])!;
        if ((string)write.Invoke(null, [roundTrip])! != normalized) throw new InvalidDataException("Native font descriptor did not normalize reproducibly");
        var emPixels = font.Unit == GraphicsUnit.Pixel ? font.Size : font.SizeInPoints * 96f / 72f;
        return new
        {
            decoded = true, description, normalized, name = font.Name, size = font.Size, unit = font.Unit.ToString(),
            style = font.Style.ToString(), charset = font.GdiCharSet, vertical = font.GdiVerticalFont,
            nominalEmPixelsAt96Dpi = emPixels, lineHeightAt96Dpi = font.GetHeight(96),
            displayReviewRequired = font.Unit == GraphicsUnit.Pixel || description != normalized
        };
    }

    public static object ReadStyle(string install, IDictionary stored, string subtype)
    {
        if (subtype is not ("IOField" or "SymbolicIOField" or "Button")) throw new NotSupportedException("Unsupported audited style subtype");
        var models = Load(install, "Managers/GraphX.GraphXManager");
        var modelType = models.GetType("Siemens.Simatic.Hmi.Utah.GraphX.Hmi" + subtype, true)!;
        var model = Activator.CreateInstance(modelType)!;
        var style = (IDictionary)FindField(modelType, "ht").GetValue(model)!;
        var managerType = models.GetType("Siemens.Simatic.Hmi.Utah.GraphX.ScreenItemManager", true)!;
        var manager = Activator.CreateInstance(managerType)!;
        FindField(modelType, "manager").SetValue(model, manager);
        var proxyMode = FindField(managerType, "proxyType");
        proxyMode.SetValue(manager, Enum.ToObject(proxyMode.FieldType, 0));
        var component = Load(install, "GraphXWeb.RenderLayer").GetType("Siemens.Simatic.Hmi.Utah.GraphXWeb." + subtype, true)!;
        FindField(modelType, "mySubType").SetValue(model, component);
        FindField(modelType, "needUpdateSubType").SetValue(model, false);
        FindField(managerType, "storageDefaultsPrototypes").SetValue(manager, new Hashtable { { component, model } });
        foreach (var field in new[] { "context", "managerHost", "dataAccess", "deviceProxyService" })
            if (FindField(managerType, field).GetValue(manager) is not null) throw new InvalidDataException("Style audit manager is connected");
        var device = Load(install, "DeviceProxies/Device.SLPV1ColorI06_V5021");
        var proxyType = device.GetType("Siemens.Simatic.Hmi.Utah.Device.DeviceProxy_Siemens_Simatic_Hmi_Utah_GraphXWeb_" + subtype, true)!;
        var proxy = Activator.CreateInstance(proxyType, [model])!;
        var getDefault = proxyType.GetMethod("GetDefaultValue")!;
        var status = getDefault.GetParameters()[1].ParameterType.GetElementType()!;
        var keys = subtype == "Button"
            ? new[] { "Mode", "PressedAuto", "DisabledAuto", "OnAuto", "OffDisabledAuto", "OnDisabledAuto" }
                .Concat(new[] { "", "Pressed", "Disabled" }.SelectMany(prefix => new[] { "BackColor", "ForeColor", "BorderColor", "ShadowColor" }.Select(name => prefix + name)))
            : new[] { "EdgeStyle", "BorderWidth", "Fill" };
        var defaults = new Dictionary<string, object?>(StringComparer.Ordinal);
        foreach (var key in keys)
        {
            object?[] args = [key, Enum.ToObject(status, 2)];
            var value = getDefault.Invoke(proxy, args);
            if (Convert.ToInt32(args[1], CultureInfo.InvariantCulture) == 1 && value is not null)
            {
                style[key] = value;
                defaults[key] = value;
            }
        }
        foreach (DictionaryEntry field in stored) style[field.Key] = field.Value;
        if (subtype != "Button")
        {
            var edge = proxyType.GetProperty("EdgeStyle")!.GetValue(proxy);
            var width = proxyType.GetProperty("BorderWidth")!.GetValue(proxy);
            var edgeToCheck = stored.Contains("EdgeStyle") ? stored["EdgeStyle"] : defaults.GetValueOrDefault("EdgeStyle");
            var widthToCheck = stored.Contains("BorderWidth") ? stored["BorderWidth"] : defaults.GetValueOrDefault("BorderWidth");
            var edgeValid = IsValid("EdgeStyle", edgeToCheck);
            var widthValid = IsValid("BorderWidth", widthToCheck);
            return new
            {
                decoded = true, supported = edgeValid && widthValid && Equals(edgeToCheck, edge) && Equals(widthToCheck, width),
                subtype, rawEdgeStyle = stored["EdgeStyle"]?.ToString(), rawBorderWidth = stored["BorderWidth"],
                defaultEdgeStyle = defaults.GetValueOrDefault("EdgeStyle")?.ToString(), defaultBorderWidth = defaults.GetValueOrDefault("BorderWidth"),
                actualEdgeStyle = edge?.ToString(), actualBorderWidth = width, edgeValid, widthValid,
                displayReviewRequired = true
            };
        }
        var mode = style["Mode"]?.ToString();
        var autoKeys = new[] { "PressedAuto", "DisabledAuto", "OnAuto", "OffDisabledAuto", "OnDisabledAuto" };
        var states = new[] { "", "Pressed", "Disabled" }.Select(prefix => new
        {
            state = prefix == "" ? "Released" : prefix,
            auto = prefix == "" ? null : DescribeProperty(prefix + "Auto"),
            colors = new[] { "BackColor", "ForeColor", "BorderColor", "ShadowColor" }.ToDictionary(name => name, name => DescribeProperty(prefix + name))
        }).ToArray();
        var validAutos = autoKeys.All(key => !stored.Contains(key) || stored[key] is bool);
        var supported = (mode is "Text" or "TextCheckBack") && validAutos;
        return new
        {
            decoded = true, supported, subtype, mode, rawMode = stored["Mode"]?.ToString(), states,
            autos = autoKeys.ToDictionary(key => key, DescribeProperty), displayReviewRequired = true
        };

        object DescribeProperty(string name) => new
        {
            raw = Describe(stored[name]), nativeDefault = Describe(defaults.GetValueOrDefault(name)),
            source = stored.Contains(name) ? "stored" : defaults.ContainsKey(name) ? "device_default" : "unresolved"
        };

        bool IsValid(string property, object? value)
        {
            var predicate = proxyType.GetMethod(property + "_IsValid", BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.Instance | BindingFlags.Static)!;
            var parameter = predicate.GetParameters().Single().ParameterType;
            return value is not null && parameter.IsInstanceOfType(value) &&
                (bool)predicate.Invoke(predicate.IsStatic ? null : proxy, [value])!;
        }
    }

    private static object? Describe(object? value, int depth = 0)
    {
        if (value is null) return null;
        if (value is Color color) return color.ToArgb().ToString("X8", CultureInfo.InvariantCulture);
        var type = value.GetType();
        if (type.IsPrimitive || type.IsEnum || value is string) return Convert.ToString(value, CultureInfo.InvariantCulture);
        if (value is IEnumerable sequence && depth < 6) return sequence.Cast<object?>().Select(item => Describe(item, depth + 1)).ToArray();
        if (depth >= 6) return type.FullName;
        return new
        {
            type = type.FullName,
            fields = type.GetFields(BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.Instance)
                .ToDictionary(field => field.Name, field => Describe(field.GetValue(value), depth + 1))
        };
    }

    private static FieldInfo FindField(Type type, string name)
    {
        for (Type? current = type; current is not null; current = current.BaseType)
            if (current.GetField(name, BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.Instance | BindingFlags.DeclaredOnly) is FieldInfo field)
                return field;
        throw new MissingFieldException(type.FullName, name);
    }

    private static Assembly Load(string install, string relative) =>
        AssemblyLoadContext.Default.LoadFromAssemblyPath(Path.Combine(install, relative + ".dll"));
}
