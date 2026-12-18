using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using CodexStats.Core;
using ZstdSharp;

internal static partial class Program
{
    // Tests/StatsCoreTests/ParityTests.swift uses exactly the same synthetic source
    // and hand-calculated expectations. Run the entire pipeline twice to cover caching.
    private static async Task SharedWindowsCodexFixture()
    {
        var fixtures = Path.Combine(AppContext.BaseDirectory, "Fixtures", "WindowsCodex");
        var manifest = JsonNode.Parse(File.ReadAllText(Path.Combine(fixtures, "expected.txt")))!;
        var source = Root("shared Windows Codex");
        foreach (var (input, relative) in manifest["inputs"]!.AsObject())
        {
            var path = Path.Combine(source, relative!.GetValue<string>());
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            var text = File.ReadAllText(Path.Combine(fixtures, input)).ReplaceLineEndings("\r\n");
            var bytes = Encoding.UTF8.GetBytes("\uFEFF" + text);
            if (path.EndsWith(".zst", StringComparison.Ordinal))
            {
                using var compressor = new Compressor();
                bytes = compressor.Wrap(bytes).ToArray();
            }
            File.WriteAllBytes(path, bytes);
        }

        var index = new LogIndex(source, Cache);
        foreach (var warm in new[] { false, true })
        {
            var result = await index.ScanAsync();
            Check(result.Report.Cached == (warm ? result.Report.Files : 0), "shared fixture cache");
            var report = result.Report;
            var summary = new
            {
                Report = new
                {
                    report.Files,
                    report.Compressed,
                    report.Duplicates,
                    report.Inherited,
                    report.OrphanEnds,
                    report.DetailedRecords,
                    report.Failures,
                    report.Skipped
                },
                Sessions = result.Sessions.ToDictionary(s => s.Id, s => new
                {
                    s.Title,
                    s.Directory,
                    s.Kind,
                    s.Archived,
                    Turns = s.Turns.ToDictionary(t => t.Id, t =>
                    {
                        var usage = t.Buckets;
                        var count = usage.Sum(b => b.Requests);
                        var priced = usage.Where(b => b.CostUsd.HasValue).ToArray();
                        // Whole microdollars avoid differences in float-to-string formatting.
                        long? cost = priced.Length == 0 ? null
                            : (long)Math.Round(priced.Sum(b => b.CostUsd!.Value) * 1_000_000, MidpointRounding.AwayFromZero);
                        return new
                        {
                            OrdinaryInput = usage.Sum(b => b.Input - b.Cached - b.Written),
                            LastActivityMs = t.LastActivity?.ToUnixTimeMilliseconds(),
                            t.DurationMs,
                            t.FirstTokenMs,
                            t.Estimated,
                            t.Status,
                            t.Model,
                            t.Tier,
                            Requests = t.IsFallback ? 0 : count,
                            Snapshots = t.IsFallback ? count : 0,
                            t.Calls,
                            Input = usage.Sum(b => b.Input),
                            Cached = usage.Sum(b => b.Cached),
                            Written = usage.Sum(b => b.Written),
                            Output = usage.Sum(b => b.Output),
                            Reasoning = usage.Sum(b => b.Reasoning),
                            Total = usage.Sum(b => b.Total),
                            CostMicrosUsd = cost
                        };
                    })
                })
            };
            var actual = JsonSerializer.SerializeToNode(summary, JsonSerializerOptions.Web);
            Check(JsonNode.DeepEquals(actual, manifest["expected"]), $"shared Windows Codex fixture: {actual}");
        }
    }
}
