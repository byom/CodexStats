using CodexStats.Core;
using System.Text.Json;

internal static partial class Program
{
    private sealed record Example(string Model, string Tier, bool Long, double? Usd);
    private sealed record PricingSample(string Effective, long Input, long Cached, long Written, long Output, Example[] Cases);

    private static void SharedPricingChecks()
    {
        var path = Path.Combine(AppContext.BaseDirectory, "Fixtures", "pricing-v1.json");
        var sample = JsonSerializer.Deserialize<PricingSample>(File.ReadAllBytes(path), JsonSerializerOptions.Web)!;
        Check(Pricing.Effective == sample.Effective, "Shared pricing snapshot");
        foreach (var item in sample.Cases)
        {
            var bucket = new Bucket
            {
                Model = item.Model, Tier = item.Tier, LongContext = item.Long, Input = sample.Input,
                Cached = sample.Cached, Written = sample.Written, Output = sample.Output,
                Total = sample.Input + sample.Output, Requests = 1
            };
            var label = $"{item.Model}/{item.Tier} (long={item.Long})";
            if (item.Usd is double usd) Near(bucket.CostUsd, usd, label);
            else Check(bucket.CostUsd == null, label);
        }
    }
}
