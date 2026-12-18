namespace CodexStats.Core;

public sealed record ScanProgress(int Done, int Total);
public sealed record ScanResult(IReadOnlyList<Session> Sessions, ScanReport Report);

public sealed class ScanReport
{
    public int Files { get; internal set; }
    public int Compressed { get; internal set; }
    public int Cached { get; internal set; }
    public int Resumed { get; internal set; }
    public int Failures { get; internal set; }
    public int Skipped { get; internal set; }
    public int Inherited { get; internal set; }
    public long Bytes { get; internal set; }
    public int Duplicates { get; internal set; }
    public int OrphanEnds { get; internal set; }
    public int DetailedRecords { get; internal set; }
}

// The UI never receives source file paths or the transcript through this contract.
public sealed record Session(string Id, string Title, string Directory, string Kind,
    bool Archived, IReadOnlyList<Turn> Turns);

public sealed class Turn
{
    public required string Id { get; init; }
    public DateTimeOffset Start { get; set; }
    // Last event belonging to this turn. Never used to infer a duration.
    public DateTimeOffset? LastActivity { get; set; }
    // Indicates that a prompt is available for an on-demand label read. No text.
    public bool HasUserMessage { get; set; }
    public DateTimeOffset? End { get; set; }
    public long? DurationMs { get; set; }
    public long? FirstTokenMs { get; set; }
    public bool Estimated { get; set; }
    public string Status { get; set; } = "open";
    public string Model { get; set; } = "未知模型";
    public string? Effort { get; set; }
    public string Tier { get; set; } = "default";
    public int Calls { get; set; }
    public List<Bucket> Buckets { get; set; } = [];
    public bool IsFallback { get; set; }

    internal void Add(Tokens tokens, string model, string tier)
    {
        var isLong = tokens.Input > Pricing.LongInputThreshold;
        var bucket = Buckets.Find(b => b.Model == model && b.Tier == tier && b.LongContext == isLong);
        if (bucket is null)
        {
            bucket = new Bucket { Model = model, Tier = tier, LongContext = isLong };
            Buckets.Add(bucket);
        }
        bucket.Requests++;
        bucket.Input += tokens.Input;
        bucket.Cached += tokens.Cached;
        bucket.Written += tokens.Written;
        bucket.Output += tokens.Output;
        bucket.Reasoning += tokens.Reasoning;
        bucket.Total += tokens.Total;
    }
}

public sealed class Bucket
{
    public required string Model { get; init; }
    public required string Tier { get; init; }
    public bool LongContext { get; init; }
    public int Requests { get; set; }
    public long Input { get; set; }
    public long Cached { get; set; }
    public long Written { get; set; }
    public long Output { get; set; }
    public long Reasoning { get; set; }
    public long Total { get; set; }
    public double? CostUsd => Pricing.Estimate(this);
}

internal readonly record struct Tokens(long Input, long Cached, long Written, long Output, long Reasoning, long Total)
{
    public static Tokens Clamp(long input, long cached, long written, long output, long reasoning, long total)
    {
        input = Math.Max(0, input);
        cached = Math.Clamp(cached, 0, input);
        return new(input, cached, Math.Clamp(written, 0, input - cached), Math.Max(0, output),
            Math.Max(0, reasoning), Math.Max(0, total));
    }

    public Tokens Since(Tokens before) => Clamp(Input - before.Input, Cached - before.Cached,
        Written - before.Written, Output - before.Output, Reasoning - before.Reasoning, Total - before.Total);
}

// Persist only statistics and parsing state. Titles and message text must never enter this object.
internal sealed class Fragment
{
    public string Id { get; set; } = "";
    public string Directory { get; set; } = "";
    public string Kind { get; set; } = "user";
    public DateTimeOffset? FirstDate { get; set; }
    public string? Active { get; set; }
    public Tokens? Previous { get; set; }
    public long? LastMark { get; set; }
    public string Model { get; set; } = "未知模型";
    public string Tier { get; set; } = "default";
    public List<Turn> Turns { get; set; } = [];
    public int Skipped { get; set; }
    public int OrphanEnds { get; set; }
    public int RecordCount { get; set; }
}

internal static class Kinds
{
    internal static string Parse(string? value) => value switch
    {
        "subagent" or "child" => "child",
        "guardian_review" or "review" => "review",
        "agent_created_thread" or "delegated" => "delegated",
        _ => "user"
    };

    internal static string Display(string kind) => kind switch
    {
        "child" => "子任务",
        "review" => "自动审查",
        "delegated" => "委派会话",
        _ => "用户会话"
    };
}
