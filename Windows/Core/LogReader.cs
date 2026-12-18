using System.Buffers;
using System.Security.Cryptography;
using ZstdSharp;
using ZstdSharp.Unsafe;

namespace CodexStats.Core;

internal sealed record LogFile(string Path, string Key, bool Archived, long Length, long Modified, long Created)
{
    public bool Compressed => Path.EndsWith(".zst", StringComparison.OrdinalIgnoreCase);
    public string NameId
    {
        get
        {
            var name = System.IO.Path.GetFileName(Path);
            return name.StartsWith("rollout-", StringComparison.OrdinalIgnoreCase) && name.Length >= 64
                && Guid.TryParseExact(name.AsSpan(28, 36), "D", out var id) ? id.ToString("D") : "";
        }
    }

    public static List<LogFile> Discover(string root, CancellationToken token)
    {
        var results = new List<LogFile>();
        var hasSource = false;
        var settings = new EnumerationOptions
        {
            RecurseSubdirectories = true,
            AttributesToSkip = FileAttributes.ReparsePoint,
            IgnoreInaccessible = false
        };
        foreach (var dir in new[] { "sessions", "archived_sessions" })
        {
            var source = new DirectoryInfo(System.IO.Path.Combine(root, dir));
            if (!source.Exists) continue;
            hasSource = true;
            foreach (var f in source.EnumerateFiles("*", settings))
            {
                token.ThrowIfCancellationRequested();
                if (!f.Name.EndsWith(".jsonl", StringComparison.OrdinalIgnoreCase)
                    && !f.Name.EndsWith(".jsonl.zst", StringComparison.OrdinalIgnoreCase)) continue;
                results.Add(new LogFile(f.FullName, System.IO.Path.GetRelativePath(root, f.FullName), dir == "archived_sessions",
                    f.Length, f.LastWriteTimeUtc.Ticks, f.CreationTimeUtc.Ticks));
            }
        }
        if (!hasSource) throw new DirectoryNotFoundException("此目录没有 sessions 或 archived_sessions。请选取 Codex 主目录。");
        return results.OrderByDescending(f => f.Modified).ThenBy(f => f.Key, StringComparer.Ordinal).ToList();
    }
}

internal static class LogReader
{
    private const int Block = 256 * 1024;
    private const int MaxLine = 8 * 1024 * 1024;

    public static FileStream Open(string path) => new(path, FileMode.Open, FileAccess.Read,
        FileShare.ReadWrite | FileShare.Delete, bufferSize: 4096, options: FileOptions.SequentialScan);

    public static string Signature(FileStream stream, long end)
    {
        if (end <= 0) return "";
        var n = (int)Math.Min(2048, end);
        Span<byte> bytes = stackalloc byte[2 * n];
        stream.Position = 0;
        stream.ReadExactly(bytes[..n]);
        stream.Position = end - n;
        stream.ReadExactly(bytes[n..]);
        return Convert.ToHexString(SHA256.HashData(bytes));
    }

    public delegate void Consume(ReadOnlyMemory<byte> line, bool oversized, bool tail);

    public static bool Read(FileStream input, long start, long limit, bool compressed, Consume consume, CancellationToken token)
    {
        if (limit < start || limit > input.Length || (compressed && (start != 0 || limit == 0)))
            throw new InvalidDataException("日志在扫描时被替换或截断。");
        input.Position = start;
        using var snapshot = new SnapshotStream(input, limit - start);
        using var zstd = compressed ? new DecompressionStream(snapshot) : null;
        zstd?.SetParameter(ZSTD_dParameter.ZSTD_d_windowLogMax, 27);
        var stream = (Stream?)zstd ?? snapshot;
        var pool = ArrayPool<byte>.Shared;
        var block = pool.Rent(Block);
        var pending = pool.Rent(Block);
        var kept = 0;
        var oversized = false;
        try
        {
            while (true)
            {
                token.ThrowIfCancellationRequested();
                var read = stream.Read(block, 0, Block);
                if (read == 0) break;
                int cursor = 0;
                while (cursor < read)
                {
                    var eol = block.AsSpan(cursor, read - cursor).IndexOf((byte)'\n');
                    var n = eol < 0 ? read - cursor : eol;
                    if (kept == 0 && eol >= 0)
                    {
                        if (n > 0) consume(block.AsMemory(cursor, n), false, false);
                    }
                    else
                    {
                        int take = Math.Min(n, MaxLine - kept);
                        if (kept + take > pending.Length)
                        {
                            var next = pool.Rent(Math.Max(kept + take, pending.Length * 2));
                            pending.AsSpan(0, kept).CopyTo(next);
                            pool.Return(pending);
                            pending = next;
                        }
                        block.AsSpan(cursor, take).CopyTo(pending.AsSpan(kept));
                        kept += take;
                        oversized |= n > take;
                        if (eol >= 0)
                        {
                            consume(pending.AsMemory(0, kept), oversized, false);
                            kept = 0;
                            oversized = false;
                        }
                    }
                    cursor += n + (eol >= 0 ? 1 : 0);
                }
            }
            // A final unterminated line might be valid, but never append to its cached state.
            if (kept > 0) consume(pending.AsMemory(0, kept), oversized, true);
            return kept == 0;
        }
        finally
        {
            pool.Return(block);
            pool.Return(pending);
        }
    }

    // All readers share the same immutable byte boundary despite live Codex updates.
    private sealed class SnapshotStream(Stream file, long remaining) : Stream
    {
        public override int Read(byte[] buffer, int offset, int count) => Read(buffer.AsSpan(offset, count));
        public override int Read(Span<byte> buffer)
        {
            if (buffer.IsEmpty || remaining == 0) return 0;
            var n = file.Read(buffer[..(int)Math.Min(buffer.Length, remaining)]);
            if (n <= 0) throw new EndOfStreamException();
            remaining -= n;
            return n;
        }
        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => throw new NotSupportedException();
        public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
        public override void Flush() { }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }
}
