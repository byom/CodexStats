using System.Text.Json;
using Microsoft.Data.Sqlite;

namespace CodexStats.Core;

internal sealed record DirectoryEntry(string Title, string Directory = "", string? Kind = null, bool? Archived = null);

internal static class SessionDirectory
{
    internal static Dictionary<string, DirectoryEntry> Load(string root, CancellationToken token)
    {
        var names = new Dictionary<string, DirectoryEntry>();
        var json = Path.Combine(root, "session_index.jsonl");
        try
        {
            if (File.Exists(json) && !File.GetAttributes(json).HasFlag(FileAttributes.ReparsePoint))
            {
                using var file = LogReader.Open(json);
                LogReader.Read(file, 0, file.Length, false, (bytes, large, _) =>
                {
                    if (large) return;
                    try
                    {
                        if (bytes.Span.StartsWith(System.Text.Encoding.UTF8.Preamble)) bytes = bytes[3..];
                        using var doc = JsonDocument.Parse(bytes);
                        var obj = doc.RootElement;
                        var title = Fields.Clean(obj.Text("thread_name"), 300);
                        if (obj.Text("id") is { } id && title != "") names[id] = new(title);
                    }
                    catch (Exception e) when (e is JsonException or InvalidOperationException) { }
                }, token);
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }

        // These optional sources provide titles and thread metadata. Older schemas may lack some columns.
        try
        {
            var state = Directory.EnumerateFiles(root, "state_*.sqlite", SearchOption.TopDirectoryOnly)
                .Where(file => !File.GetAttributes(file).HasFlag(FileAttributes.ReparsePoint))
                .OrderByDescending(name => int.TryParse(Path.GetFileNameWithoutExtension(name)[6..], out int n) ? n : -1)
                .FirstOrDefault();
            if (state == null) return names;
            // Opening a closed WAL-mode database with mode=ro alone can still create
            // -wal/-shm files beside the source. Read its checkpoint without sidecars.
            // For live Codex, use the existing WAL to see recent title edits.
            var hasWal = File.Exists(state + "-wal") && File.Exists(state + "-shm");
            var sourcePath = hasWal ? state : new Uri(state).AbsoluteUri + "?immutable=1";
            var options = new SqliteConnectionStringBuilder
            {
                DataSource = sourcePath,
                Mode = SqliteOpenMode.ReadOnly,
                Pooling = false,
                DefaultTimeout = 1
            };
            using var db = new SqliteConnection(options.ConnectionString);
            db.Open();
            using var command = db.CreateCommand();
            command.CommandText = "PRAGMA trusted_schema=OFF; PRAGMA query_only=ON;";
            command.ExecuteNonQuery();
            command.CommandText = "PRAGMA table_info(threads)";
            var columns = new HashSet<string>();
            using (var reader = command.ExecuteReader()) while (reader.Read()) columns.Add(reader.GetString(1));
            if (!columns.Contains("id")) return names;
            var fields = new[] { "id", "name", "title", "cwd", "thread_source", "archived" };
            command.CommandText = $"SELECT {string.Join(",", fields.Select(f => columns.Contains(f) ? f : "NULL"))} FROM threads";
            using var rows = command.ExecuteReader();
            while (rows.Read())
            {
                token.ThrowIfCancellationRequested();
                string Text(int index) => rows.IsDBNull(index) ? "" : rows.GetString(index);
                var id = Text(0);
                if (id == "") continue;
                var name = Fields.Clean(Text(1), 300);
                if (name == "") name = names.GetValueOrDefault(id)?.Title ?? Fields.Clean(Text(2), 300);
                var source = Text(4);
                names[id] = new(name, Text(3), source.Length == 0 ? null : Kinds.Parse(source),
                    rows.IsDBNull(5) ? null : rows.GetInt64(5) != 0);
            }
        }
        catch (Exception e) when (e is SqliteException or IOException or UnauthorizedAccessException or FormatException or InvalidCastException) { }
        return names;
    }
}

internal sealed record CachedFile(long Size, long Modified, long Created, bool Complete, string Signature, Fragment Part);

internal sealed class IndexStorage : IDisposable
{
    private readonly SqliteConnection db;
    // V1.1 did not set user_version (0). Its summaries contain no per-turn activity.
    private const int Schema = 2; // per-turn activity and label availability
    // Serialization schema lives in the application-owned cache only.
    private static readonly JsonSerializerOptions Options = new() { IgnoreReadOnlyProperties = true };

    private static readonly string[] DatabaseSuffixes = ["", "-wal", "-shm", "-journal"];

    private static void RejectLinks(string file)
    {
        if (new DirectoryInfo(Path.GetDirectoryName(file)!).LinkTarget != null ||
            DatabaseSuffixes.Any(suffix => new FileInfo(file + suffix).LinkTarget != null))
            throw new IOException("统计索引不能指向链接文件。");
    }

    // SQLite can discard a damaged index's WAL when a writer first opens it.
    // Check the schema before that can happen, including on an ordinary refresh.
    private static void CheckSchema(string file, bool verify)
    {
        var options = new SqliteConnectionStringBuilder
        {
            // Even SELECT can try to recover a hot rollback journal. A damaged
            // header and its journal must remain untouched until manual rebuild.
            DataSource = File.Exists(file + "-journal") ? new Uri(file).AbsoluteUri + "?immutable=1" : file,
            Mode = SqliteOpenMode.ReadOnly,
            Pooling = false,
            DefaultTimeout = 1
        };
        using var probe = new SqliteConnection(options.ConnectionString);
        probe.Open();
        using var command = probe.CreateCommand();
        command.CommandText = """
            PRAGMA trusted_schema=OFF;
            SELECT count(*) FROM sqlite_schema
            WHERE type='table' AND name NOT LIKE 'sqlite_%' AND name <> 'summaries';
            """;
        if (Convert.ToInt32(command.ExecuteScalar()) != 0)
            throw new IOException("目标文件不属于 Codex Stats。");
        if (verify)
        {
            command.CommandText = "PRAGMA quick_check(1)";
            if (command.ExecuteScalar() is not "ok")
                throw new SqliteException("索引完整性检查失败。", SQLitePCL.raw.SQLITE_CORRUPT);
        }
    }

    internal IndexStorage(string file, bool verify = false)
    {
        RejectLinks(file);
        if (File.Exists(file)) CheckSchema(file, verify);
        var folder = Path.GetDirectoryName(file)!;
        if (OperatingSystem.IsWindows()) Directory.CreateDirectory(folder);
        else Directory.CreateDirectory(folder, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
        var options = new SqliteConnectionStringBuilder
        {
            DataSource = file,
            Mode = SqliteOpenMode.ReadWriteCreate,
            Pooling = false,
            DefaultTimeout = 5
        };
        db = new SqliteConnection(options.ConnectionString);
        try
        {
            db.Open();
            if (!OperatingSystem.IsWindows()) File.SetUnixFileMode(file, UnixFileMode.UserRead | UnixFileMode.UserWrite);
            using var command = db.CreateCommand();
            command.CommandText = """
                PRAGMA trusted_schema=OFF;
                PRAGMA journal_mode=WAL;
                PRAGMA synchronous=NORMAL;
                CREATE TABLE IF NOT EXISTS summaries (
                    path TEXT PRIMARY KEY, size INTEGER, modified INTEGER, created INTEGER,
                    complete INTEGER, signature TEXT, fragment BLOB
                );
                """;
            command.ExecuteNonQuery();
            command.CommandText = "PRAGMA user_version";
            if (Convert.ToInt32(command.ExecuteScalar()) != Schema)
            {
                using var migration = db.BeginTransaction();
                command.Transaction = migration;
                command.CommandText = $"DELETE FROM summaries; PRAGMA user_version={Schema};";
                command.ExecuteNonQuery();
                migration.Commit();
            }
        }
        catch { db.Dispose(); throw; }
    }

    // Only the explicit rebuild path can quarantine a damaged statistics index.
    // Source metadata, failed reads, busy databases and permissions never enter this handler.
    internal static void Rebuild(string file, IReadOnlyCollection<LogFile> files, IReadOnlyList<ReadResult> results,
        CancellationToken token)
    {
        void Write()
        {
            using var store = new IndexStorage(file, verify:true);
            store.Save(files, results, token, replace:true);
        }

        var original = new FileInfo(file);
        bool existed = original.Exists;
        try { Write(); }
        catch (SqliteException e) when (existed && e.SqliteErrorCode is SQLitePCL.raw.SQLITE_CORRUPT or SQLitePCL.raw.SQLITE_NOTADB)
        {
            token.ThrowIfCancellationRequested();
            Quarantine(original);
            Write();
        }
    }

    private static void Quarantine(FileInfo original)
    {
        var file = original.FullName;
        RejectLinks(file);
        var backup = file + ".corrupt-" + Guid.NewGuid().ToString("N");
        var suffixes = DatabaseSuffixes.Where(suffix => File.Exists(file + suffix)).ToArray();
        var handles = new List<FileStream>();
        var moved = new Stack<string>();
        try
        {
            // Deny concurrent readers and writers but allow renaming these open files on Windows.
            foreach (var suffix in suffixes)
                handles.Add(File.Open(file + suffix, FileMode.Open, FileAccess.Read,
                    OperatingSystem.IsWindows() ? FileShare.Delete : FileShare.None));
            var current = new FileInfo(file);
            if (!current.Exists || current.Length != original.Length || current.LastWriteTimeUtc != original.LastWriteTimeUtc ||
                current.CreationTimeUtc != original.CreationTimeUtc)
                throw new IOException("统计索引已变更，请稍后重新尝试。");

            foreach (var suffix in suffixes)
            {
                File.Move(file + suffix, backup + suffix);
                moved.Push(suffix);
            }
        }
        catch
        {
            // Never overwrite a newly created index while rolling back a partial move.
            foreach (var suffix in moved)
                if (!File.Exists(file + suffix)) File.Move(backup + suffix, file + suffix);
            throw;
        }
        finally { foreach (var handle in handles) handle.Dispose(); }
    }

    internal Dictionary<string, CachedFile> Load(CancellationToken token)
    {
        var result = new Dictionary<string, CachedFile>();
        using var command = db.CreateCommand();
        command.CommandText = "SELECT path, size, modified, created, complete, signature, fragment FROM summaries";
        using var rows = command.ExecuteReader();
        while (rows.Read())
        {
            token.ThrowIfCancellationRequested();
            try
            {
                var part = JsonSerializer.Deserialize<Fragment>((byte[])rows[6], Options);
                if (part == null || string.IsNullOrEmpty(part.Id) || part.Turns == null || part.Directory == null) continue;
                var seen = new HashSet<string>();
                // A V1.1 process can still overwrite individual rows after this
                // cache has migrated. Rebuild those rows on demand as well.
                if (part.Turns.Any(t => t == null || string.IsNullOrEmpty(t.Id) || !seen.Add(t.Id) ||
                    t.LastActivity == null || t.Model == null || t.Tier == null ||
                    t.Buckets == null || t.Buckets.Any(b => b?.Model == null || b.Tier == null))) continue;
                result[rows.GetString(0)] = new(rows.GetInt64(1), rows.GetInt64(2), rows.GetInt64(3),
                    rows.GetBoolean(4), rows.GetString(5), part);
            }
            catch (Exception e) when (e is JsonException or InvalidCastException or FormatException)
            {
                // The entry is regenerated from its log.
            }
        }
        return result;
    }

    internal void Save(IReadOnlyCollection<LogFile> files, IReadOnlyList<ReadResult> results, CancellationToken token,
        bool replace = false)
    {
        var live = files.Select(f => f.Key).ToHashSet();
        var remove = new List<string>();
        using var transaction = db.BeginTransaction();
        using var command = db.CreateCommand();
        command.Transaction = transaction;
        if (replace)
        {
            command.CommandText = "DELETE FROM summaries";
            command.ExecuteNonQuery();
        }
        else
        {
            command.CommandText = "SELECT path FROM summaries";
            using var rows = command.ExecuteReader();
            while (rows.Read()) if (!live.Contains(rows.GetString(0))) remove.Add(rows.GetString(0));
        }
        command.CommandText = "DELETE FROM summaries WHERE path=$path";
        var path = command.Parameters.Add("$path", SqliteType.Text);
        foreach (var key in remove)
        {
            path.Value = key;
            command.ExecuteNonQuery();
        }
        command.CommandText = "INSERT OR REPLACE INTO summaries VALUES($path,$size,$modified,$created,$complete,$signature,$fragment)";
        var size = command.Parameters.Add("$size", SqliteType.Integer);
        var modified = command.Parameters.Add("$modified", SqliteType.Integer);
        var created = command.Parameters.Add("$created", SqliteType.Integer);
        var complete = command.Parameters.Add("$complete", SqliteType.Integer);
        var signature = command.Parameters.Add("$signature", SqliteType.Text);
        var body = command.Parameters.Add("$fragment", SqliteType.Blob);
        foreach (var result in results)
        {
            token.ThrowIfCancellationRequested();
            if (result.Cached || result.Part == null) continue;
            path.Value = result.File.Key;
            size.Value = result.File.Length;
            modified.Value = result.File.Modified;
            created.Value = result.File.Created;
            complete.Value = result.Complete;
            signature.Value = result.Signature;
            body.Value = JsonSerializer.SerializeToUtf8Bytes(result.Part, Options);
            command.ExecuteNonQuery();
        }
        transaction.Commit();
    }

    public void Dispose() => db.Dispose();
}
