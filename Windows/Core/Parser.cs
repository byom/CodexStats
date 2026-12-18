using System.Text;
using System.Text.Json;

namespace CodexStats.Core;

internal static class Fields
{
    public static bool Has(this ReadOnlySpan<byte> s, ReadOnlySpan<byte> fragment) => s.IndexOf(fragment) >= 0;

    public static JsonElement Field(this JsonElement obj, string name) =>
        obj.ValueKind == JsonValueKind.Object && obj.TryGetProperty(name, out var value) ? value : default;

    public static string? Text(this JsonElement obj, string name)
    {
        var value = obj.Field(name);
        return value.ValueKind == JsonValueKind.String ? value.GetString() : null;
    }

    public static long? Number(this JsonElement obj, string name)
    {
        var value = obj.Field(name);
        return value.ValueKind == JsonValueKind.Number && value.TryGetInt64(out var v) ? v : null;
    }

    public static Tokens Usage(this JsonElement obj)
    {
        long? Count(string key) => obj.Number(key) is long x && x is >= 0 and < 1_000_000_000_000 ? x : null;
        var input = Count("input_tokens") ?? 0;
        var output = Count("output_tokens") ?? 0;
        return Tokens.Clamp(input, Count("cached_input_tokens") ?? 0, Count("cache_write_input_tokens") ?? 0,
            output, Count("reasoning_output_tokens") ?? 0, Count("total_tokens") ?? input + output);
    }

    public static string Clean(string? input, int maxLength)
    {
        if (string.IsNullOrWhiteSpace(input)) return "";
        var text = input.AsSpan(0, Math.Min(input.Length, maxLength * 4));
        var output = new StringBuilder(maxLength);
        bool spaced = false;
        foreach (var c in text)
        {
            if (char.IsWhiteSpace(c) || char.IsControl(c))
            {
                spaced = output.Length != 0;
                continue;
            }
            if (spaced) output.Append(' ');
            spaced = false;
            if (output.Length == maxLength) break;
            output.Append(c);
            if (output.Length == maxLength) break;
        }
        if (output.Length > 0 && char.IsHighSurrogate(output[^1])) output.Length--;
        return output.ToString().TrimEnd();
    }

    public static DateTimeOffset? Unix(long? epoch)
    {
        if (epoch is not (> 0 and < 100_000_000_000_000)) return null;
        return epoch >= 100_000_000_000 ? DateTimeOffset.FromUnixTimeMilliseconds(epoch.Value)
            : DateTimeOffset.FromUnixTimeSeconds(epoch.Value);
    }

    public static DateTimeOffset? Timestamp(this JsonElement e, long? epoch = null)
    {
        var raw = e.Field("timestamp");
        DateTimeOffset? value = raw.ValueKind == JsonValueKind.String && raw.TryGetDateTimeOffset(out var d)
            ? d.ToUniversalTime() : Unix(e.Number("timestamp"));
        if (Unix(epoch) is not { } instant) return value;
        return value is { } ts && Math.Abs((ts - instant).TotalSeconds) < 1 ? ts : instant;
    }
}

internal sealed class Parser
{
    private readonly Fragment part;
    private readonly Dictionary<string, Turn> turns;
    private readonly Dictionary<string, string>? labels;
    private readonly string? expectedId;
    private Turn? Active => part.Active is { } id ? turns.GetValueOrDefault(id) : null;
    private Turn? Target(string? id) => id == null ? Active : turns.GetValueOrDefault(id);

    private static void Touch(Turn? turn, DateTimeOffset? date)
    {
        if (turn != null && date > (turn.LastActivity ?? turn.Start)) turn.LastActivity = date;
    }

    private bool Owns(string? thread)
    {
        var id = string.IsNullOrEmpty(part.Id) ? expectedId : part.Id;
        return thread == null || string.IsNullOrEmpty(id) || thread == id;
    }

    internal Parser(Fragment part, Dictionary<string, string>? labels = null, string? expectedId = null)
    {
        this.part = part;
        this.labels = labels;
        this.expectedId = expectedId;
        turns = part.Turns.ToDictionary(t => t.Id);
    }

    internal void ParseLine(ReadOnlyMemory<byte> bytes, bool oversized, bool tail)
    {
        if (bytes.Span.StartsWith(Encoding.UTF8.Preamble)) bytes = bytes[3..];
        if (bytes.Span.Trim((byte)'\r').IsEmpty) return;

        // Fast-path frequent events without decoding large command outputs or base64 assets.
        var header = bytes.Span[..Math.Min(205, bytes.Length)];
        if (header.Has("\"type\":\"world_state\""u8)
            || header.Has("\"type\":\"inter_agent_communication_metadata\""u8)) return;
        var response = header.Has("\"type\":\"response_item\""u8);
        var item = header.Has("\"type\":\"item_completed\""u8);
        var prompt = header.Has("\"type\":\"user_message\""u8);
        if (response && labels != null) return;
        if (labels is not null && (header.Has("\"type\":\"token_usage_record\""u8)
            || (item && !bytes.Span.Has("\"type\":\"UserMessage\""u8)))) return;
        try
        {
            if (labels is null && (response || item || prompt))
            {
                if (!oversized) CompactActivity(bytes.Span, response);
                return;
            }
            if (oversized) { part.Skipped++; return; }
            using var doc = JsonDocument.Parse(bytes);
            Consume(doc.RootElement);
        }
        catch (Exception ex) when (ex is JsonException or InvalidOperationException or ArgumentOutOfRangeException)
        {
            if (!tail) part.Skipped++;
        }
    }

    // Read only envelope metadata. Do not decode tool arguments, command outputs or
    // media. An incomplete final JSON line must not count as a tool or an activity.
    private void CompactActivity(ReadOnlySpan<byte> bytes, bool response)
    {
        if (turns.Count == 0) return;
        string? turn = null, thread = null;
        DateTimeOffset? stamp = null;
        bool tool = false, prompt = false, completed = false, userItem = false;
        var r = new Utf8JsonReader(bytes);
        while (r.Read())
        {
            if (r.TokenType != JsonTokenType.PropertyName) continue;
            if (r.CurrentDepth == 1 && r.ValueTextEquals("timestamp"u8) && r.Read())
            {
                if (r.TokenType == JsonTokenType.String && r.TryGetDateTimeOffset(out var d))
                    stamp = d.ToUniversalTime();
                else if (r.TokenType == JsonTokenType.Number && r.TryGetInt64(out var n)) stamp = Fields.Unix(n);
            }
            else if (r.CurrentDepth == 2 && r.ValueTextEquals("turn_id"u8) && r.Read())
                turn = r.TokenType == JsonTokenType.String ? r.GetString() : null;
            else if (r.CurrentDepth == 2 && r.ValueTextEquals("thread_id"u8) && r.Read())
                thread = r.TokenType == JsonTokenType.String ? r.GetString() : null;
            else if (r.CurrentDepth == 2 && r.ValueTextEquals("type"u8) && r.Read() && r.TokenType == JsonTokenType.String)
            {
                if (response)
                    tool = r.ValueTextEquals("function_call"u8) || r.ValueTextEquals("custom_tool_call"u8)
                        || r.ValueTextEquals("web_search_call"u8) || r.ValueTextEquals("local_shell_call"u8);
                else
                {
                    prompt = r.ValueTextEquals("user_message"u8);
                    completed = r.ValueTextEquals("item_completed"u8);
                }
            }
            else if (!response && r.CurrentDepth == 2 && r.ValueTextEquals("item"u8)
                && r.Read() && r.TokenType == JsonTokenType.StartObject)
            {
                while (r.Read() && r.TokenType != JsonTokenType.EndObject)
                {
                    if (r.TokenType == JsonTokenType.PropertyName && r.ValueTextEquals("type"u8)
                        && r.Read() && r.TokenType == JsonTokenType.String) userItem = r.ValueTextEquals("UserMessage"u8);
                    else r.Skip();
                }
            }
            else if (r.CurrentDepth >= 2 || !r.ValueTextEquals("payload"u8)) r.Skip();
        }
        if (!Owns(thread) || Target(turn) is not { } target) return;
        if (tool) target.Calls++;
        if (prompt || (completed && userItem)) target.HasUserMessage = true;
        Touch(target, stamp);
    }

    private void Consume(JsonElement e)
    {
        var type = e.Text("type");
        var p = e.Field("payload");
        if (p.ValueKind != JsonValueKind.Object) return;
        var subtype = p.Text("type");
        var id = p.Text("turn_id");
        if (type == "session_meta" && string.IsNullOrEmpty(part.Id))
        {
            part.Id = p.Text("id") ?? p.Text("thread_id") ?? p.Text("session_id") ?? "";
            part.FirstDate = e.Timestamp();
            part.Directory = p.Text("cwd") ?? "";
            part.Kind = Kinds.Parse(p.Text("thread_source") ?? p.Text("source") ??
                (p.Field("source").Field("subagent").ValueKind is not (JsonValueKind.Undefined or JsonValueKind.Null) ? "subagent" : "user"));
            return;
        }
        if (!Owns(p.Text("thread_id"))) return;
        if (labels is not null)
        {
            if (type == "event_msg") ReadLabel(e, p, subtype, id);
            return;
        }
        var target = Target(id);
        if (target != null && (type is "turn_context" or "token_usage_record" or "response_item"
            || (type == "event_msg" && subtype is not ("task_started" or "turn_started"))))
            Touch(target, e.Timestamp());
        switch (type)
        {
            case "event_msg":
                switch (subtype)
                {
                    case "task_started" or "turn_started": Begin(e, p, id); break;
                    case "task_complete" or "turn_completed" or "turn_aborted" or "task_aborted":
                        Complete(e, p, id ?? part.Active, subtype); break;
                    case "token_count": Snapshot(e, p, id); break;
                    case "user_message" or "item_completed":
                        if (target != null && (subtype == "user_message" || p.Field("item").Text("type") == "UserMessage"))
                            target.HasUserMessage = true;
                        break;
                    case "thread_settings_applied": Context(p.Field("thread_settings"), true, target); break;
                }
                break;
            case "turn_context": Context(p, false, target); break;
            case "token_usage_record": Detailed(e, p, id ?? part.Active); break;
            case "response_item":
                if (subtype is "function_call" or "custom_tool_call" or "web_search_call" or "local_shell_call"
                    && target != null) target.Calls++;
                break;
        }
    }

    private void ReadLabel(JsonElement e, JsonElement p, string? type, string? id)
    {
        if (type is "task_started" or "turn_started") { Begin(e, p, id); return; }
        id ??= part.Active;
        if (id == null || labels!.ContainsKey(id)) return;
        string? text = null;
        if (type == "user_message") text = p.Text("message");
        else if (type == "item_completed" && p.Field("item") is var item && item.Text("type") == "UserMessage"
            && item.Field("content") is { ValueKind: JsonValueKind.Array } parts)
            text = string.Join(" ", parts.EnumerateArray().Select(c => c.Text("text")));
        var clean = Fields.Clean(text, 120);
        if (clean.Length != 0 && !clean.StartsWith("<environment_context>", StringComparison.Ordinal)
            && !clean.StartsWith("<permissions", StringComparison.Ordinal))
            labels[id] = clean;
    }

    private void Context(JsonElement p, bool settings, Turn? turn)
    {
        if (p.ValueKind != JsonValueKind.Object) return;
        part.Model = p.Text("model") ?? part.Model;
        part.Tier = p.Text("service_tier") ?? (settings ? "default" : part.Tier);
        if (string.IsNullOrEmpty(part.Directory)) part.Directory = p.Text("cwd") ?? "";
        if (turn is null) return;
        turn.Model = part.Model;
        turn.Tier = part.Tier;
        turn.Effort = p.Text("effort") ?? p.Text("reasoning_effort") ?? turn.Effort;
    }

    private Turn? Begin(JsonElement e, JsonElement p, string? id)
    {
        if ((e.Timestamp(p.Number("started_at")) ?? part.FirstDate) is not { } start)
        {
            part.Skipped++;
            return null;
        }
        part.Active = id ?? $"legacy-{start.ToUnixTimeMilliseconds()}-{turns.Count}";
        if (turns.TryGetValue(part.Active, out var existing)) { Touch(existing, start); return existing; }
        var t = new Turn { Id = part.Active, Start = start, LastActivity = start, Model = part.Model, Tier = part.Tier };
        part.Turns.Add(t);
        turns.Add(t.Id, t);
        return t;
    }

    private void Complete(JsonElement e, JsonElement p, string? key, string subtype)
    {
        if (key == null || !turns.TryGetValue(key, out var t)) { part.OrphanEnds++; return; }
        if (t.Status != "open" && t.DurationMs != null) return;
        var end = e.Timestamp(p.Number("completed_at"));
        Touch(t, end);
        var duration = p.Number("duration_ms");
        if (duration is >= 0 and < 31_536_000_000)
            t.DurationMs = duration;
        else if (end is { } instant && (instant - t.Start).TotalMilliseconds is >= 0 and < 31_536_000_000)
        {
            t.DurationMs = (long)Math.Round((instant - t.Start).TotalMilliseconds, MidpointRounding.AwayFromZero);
            t.Estimated = true;
        }
        t.Status = subtype.Contains("abort", StringComparison.Ordinal) ? "interrupted" : "completed";
        t.End = t.DurationMs is long ms ? t.Start.AddMilliseconds(ms) : end;
        t.FirstTokenMs = p.Number("time_to_first_token_ms") is long ttft && ttft >= 0 ? ttft : null;
        if (part.Active == key) part.Active = null;
    }

    private void Detailed(JsonElement e, JsonElement p, string? key)
    {
        if (p.Field("usage") is not { ValueKind: JsonValueKind.Object } usage) return;
        var mark = p.Field("thread_token_usage").Number("total_tokens");
        if (mark is > 0 && mark == part.LastMark) return;
        part.LastMark = mark;
        var t = key is null ? Active : turns.GetValueOrDefault(key) ?? Begin(e, p, key);
        if (t is null) return;
        if (t.IsFallback) { t.Buckets.Clear(); t.IsFallback = false; }
        t.Add(usage.Usage(), p.Text("model") ?? t.Model, p.Text("service_tier") ?? t.Tier);
        part.RecordCount++;
    }

    private void Snapshot(JsonElement e, JsonElement p, string? id)
    {
        var info = p.Field("info");
        var total = info.Field("total_token_usage");
        if (total.ValueKind != JsonValueKind.Object) return;
        var current = total.Usage();
        var prior = part.Previous;
        if (current.Total == prior?.Total) return;
        part.Previous = current;
        if (part.Turns.Count == 0) Begin(e, p, id);
        if (Target(id) is not { } t || (t.Buckets.Count > 0 && !t.IsFallback)) return;
        var usage = prior is { } before && current.Total > before.Total ? current.Since(before)
            : info.Field("last_token_usage") is { ValueKind: JsonValueKind.Object } last ? last.Usage() : current;
        if (usage.Total <= 0) return;
        t.Add(usage, t.Model, t.Tier);
        t.IsFallback = true;
    }
}
