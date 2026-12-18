using System.Globalization;
using System.Text.Json;

namespace CodexStats.Core;

public static class Pricing
{
    // One versioned offline snapshot is embedded in both desktop applications.
    private sealed record Override(double Input, double Cached, double Output, double Write);
    private sealed record Rate(double Input, double Cached, double Output, double Write,
        bool LongAvailable, bool Flex, double? Priority, bool PriorityShortOnly,
        Override? PriorityPrices, double? Ultrafast, bool BatchNoCached);
    private sealed record Catalog(int Schema, string Effective, string Source, string Currency,
        long Unit, long LongInputThreshold, double LongInputMultiplier, double LongOutputMultiplier,
        double BatchMultiplier, double FlexMultiplier, Dictionary<string, Rate> Models);

    private static Catalog? ReadCatalog()
    {
        using var data = typeof(Pricing).Assembly.GetManifestResourceStream("CodexStats.pricing-v1.json");
        if (data == null) return null;
        try
        {
            var result = JsonSerializer.Deserialize<Catalog>(data, JsonSerializerOptions.Web);
            return result is { Schema: 1, Currency: "USD", Unit: 1_000_000,
                LongInputThreshold: > 0, Models.Count: > 0 } ? result : null;
        }
        catch (JsonException) { return null; }
    }

    private static readonly Catalog? Table = ReadCatalog();
    public static string Effective => Table?.Effective ?? "不可用";
    public static string Source => Table?.Source ?? "https://developers.openai.com/api/docs/pricing/";
    internal static long LongInputThreshold => Table?.LongInputThreshold ?? 272_000;

    public static double? Estimate(Bucket b)
    {
        var key = b.Model.ToLowerInvariant();
        if (key.Length > 11 && key[^11] == '-' && DateOnly.TryParseExact(
                key.AsSpan(key.Length - 10), "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out _))
            key = key[..^11];
        if (Table == null || !Table.Models.TryGetValue(key, out var rate)) return null;
        var multiplier = 1d;
        Override? prices = null;
        switch (b.Tier.ToLowerInvariant())
        {
            case "" or "default" or "auto" or "standard":
                break;
            case "fast" or "priority":
                if (b.LongContext && rate.PriorityShortOnly) return null;
                if (rate.PriorityPrices != null) prices = rate.PriorityPrices;
                else if (rate.Priority.HasValue) multiplier = rate.Priority.Value;
                else return null;
                break;
            case "flex":
                if (!rate.Flex) return null;
                multiplier = Table.FlexMultiplier;
                break;
            case "batch":
                if (rate.BatchNoCached && b.Cached > 0) return null;
                multiplier = Table.BatchMultiplier;
                break;
            case "ultrafast":
                if (!rate.Ultrafast.HasValue) return null;
                multiplier = rate.Ultrafast.Value;
                break;
            default: return null;
        }
        var input = (b.Input - b.Cached - b.Written) * (prices?.Input ?? rate.Input)
            + b.Written * (prices?.Write ?? rate.Write) + b.Cached * (prices?.Cached ?? rate.Cached);
        var output = b.Output * (prices?.Output ?? rate.Output);
        var longer = rate.LongAvailable && b.LongContext;
        return (input * (longer ? Table.LongInputMultiplier : 1) + output * (longer ? Table.LongOutputMultiplier : 1))
            * multiplier / Table.Unit;
    }
}
