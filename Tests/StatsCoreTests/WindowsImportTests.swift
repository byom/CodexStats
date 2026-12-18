import XCTest
import SQLite3
@testable import StatsCore

extension IndexTests {
    private func backup(_ name: String = "Windows 备份", folders: [String] = ["sessions"]) throws -> URL {
        let directory = root.appendingPathComponent(name).appendingPathComponent(".codex")
        for folder in folders {
            try FileManager.default.createDirectory(at:directory.appendingPathComponent(folder),withIntermediateDirectories:true)
        }
        return directory
    }

    private func windowsLog(_ thread: String, _ path: String, _ task: String) throws -> Data {
        let header: JSON = ["type":"session_meta","timestamp":"2026-12-10T09:00:00Z",
                            "payload":["id":thread,"cwd":path,"originator":"Codex Desktop"]]
        let records = try data([header,start(task),turn(task),label(task),usage(task,total:150,amount:150,thread:thread),end(task)])
        let crlf = String(decoding:records,as:UTF8.self).replacingOccurrences(of:"\n",with:"\r\n")
        return Data(("\u{feff}" + crlf).utf8)
    }

    func testWindowsBackupSelectionAndCacheIsolation() async throws {
        let base = try backup(folders:["sessions","archived_sessions"])
        let other = try backup("secondary",folders:["archived_sessions"])
        let imported = try Indexer.source(at:base.deletingLastPathComponent(),local:indexer)
        XCTAssertTrue(imported.imported)
        XCTAssertEqual(imported.root.path,base.resolvingSymlinksInPath().path)
        XCTAssertFalse(imported.cache.path.hasPrefix(imported.root.path + "/"))
        XCTAssertNotEqual(imported.cache,indexer.cache)
        for directory in [base,base.appendingPathComponent("sessions"),base.appendingPathComponent("archived_sessions")] {
            XCTAssertEqual(try Indexer.source(at:directory,local:indexer).cache,imported.cache)
        }
        XCTAssertEqual(Indexer.source(root:base,local:indexer).cache,imported.cache)
        let archived = try Indexer.source(at:other.appendingPathComponent("archived_sessions"),local:indexer)
        XCTAssertNotEqual(archived.cache,imported.cache)
        let original = try Indexer.source(at:dir,local:indexer)
        XCTAssertFalse(original.imported)
        XCTAssertEqual(original.cache,indexer.cache)
        let active = base.appendingPathComponent("sessions/2026/12/10")
        try FileManager.default.createDirectory(at:active,withIntermediateDirectories:true)
        let first = try windowsLog(id,#"\\?\c:\代码\项目"#,"task1")
        let second = try windowsLog(childID,"C:/代码/项目/","task2")
        let copy = active.appendingPathComponent("active.JSONL")
        try first.write(to:copy)
        try zipped(second).write(to:base.appendingPathComponent("archived_sessions/archive.JsonL.ZST"))
        try data([["id":id,"thread_name":"中文标题"]]).write(to:base.appendingPathComponent("session_index.jsonl"))
        let scan = try await imported.scan()
        try scan.checkSource()
        XCTAssertEqual(scan.report.compressed,1)
        XCTAssertEqual(scan.report.skipped,0)
        XCTAssertEqual(scan.sessions.count,2)
        XCTAssertEqual(Set(scan.sessions.map(\.directory)),[#"C:\代码\项目"#])
        XCTAssertEqual(Set(scan.sessions.map(\.project)),["项目"])
        XCTAssertEqual(scan.sessions.filter(\.archived).map(\.id),[childID])
        let one = try XCTUnwrap(scan.sessions.first(where:{ $0.id == id }))
        XCTAssertEqual(one.title,"中文标题")
        XCTAssertEqual(Indexer.labels(for:one)["task1"],hidden)
        XCTAssertEqual(one.turns.first?.duration,59920)
        XCTAssertEqual(one.turns.first?.metrics.tokens.total,150)
        XCTAssertEqual(try Data(contentsOf:copy),first)
        XCTAssertFalse(FileManager.default.fileExists(atPath:indexer.cache.path))
        XCTAssertNil(try Data(contentsOf:imported.cache).range(of:Data(hidden.utf8)))
        let cached = try await imported.scan()
        XCTAssertEqual(cached.report.cached,2)
        XCTAssertEqual(cached.sessions.map(\.directory),scan.sessions.map(\.directory))
    }

    func testWindowsPathsAndProjectLabels() {
        XCTAssertEqual(ProjectPath.normalized(#"c:\work\a\..\app\."#),#"C:\work\app"#)
        XCTAssertEqual(ProjectPath.normalized(#"\\?\UNC\Host\Share\Team\..\repo"#),#"\\Host\Share\repo"#)
        XCTAssertEqual(ProjectPath.normalized("//host/share/../../repo"),#"\\host\share\repo"#)
        XCTAssertEqual(ProjectPath.normalized(#"\??\d:\work\测试"#),#"D:\work\测试"#)
        XCTAssertEqual(ProjectPath.normalized("d:/"),#"D:\"#)
        XCTAssertEqual(ProjectPath.normalized(#"/home/shared/foo\bar"#),#"/home/shared/foo\bar"#)
        var sessions = [#"D:\Work\Repo"#,"d:/work/repo",#"\\Host\Share\Project"#,#"\\host\share\project"#,
                        #"/home/me/Repo"#,#"/home/me/repo"#,#"\\wsl.localhost\Ubuntu\home\Repo"#,#"\\wsl.localhost\Ubuntu\home\repo"#]
            .enumerated().map { Session(id:String($0.offset),title:"",directory:$0.element,turns:[]) }
        ProjectPath.unify(&sessions)
        XCTAssertEqual(sessions[0].directory,sessions[1].directory)
        XCTAssertEqual(sessions[2].directory,sessions[3].directory)
        XCTAssertNotEqual(sessions[4].directory,sessions[5].directory)
        XCTAssertNotEqual(sessions[6].directory,sessions[7].directory)
        let paths = [#"C:\work\repo"#,#"D:\work\repo"#,#"\\host\share\repo"#,"/tmp/repo","/Users/me/Solo","/leaf","","/"]
        let labels = ProjectPath.labels(for:paths)
        XCTAssertEqual(paths.compactMap { labels[$0] }, [paths[0],paths[1],#"share\repo"#,"tmp/repo","Solo","leaf","未指定项目","/"])
    }

    func testWindowsBackupInvalidSourceAndSymlinks() async throws {
        let fm = FileManager.default
        let folder = try backup()
        let active = folder.appendingPathComponent("sessions")
        let external = dir.appendingPathComponent("outside.jsonl")
        try windowsLog(id,"C:/private","a").write(to:external)
        try fm.createSymbolicLink(at:active.appendingPathComponent("linked.jsonl"),withDestinationURL:external)
        try fm.createSymbolicLink(at:folder.appendingPathComponent("archived_sessions"),withDestinationURL:dir)
        let imported = try Indexer.source(at:folder,local:indexer)
        XCTAssertThrowsError(try Indexer.source(at:external,local:indexer))
        XCTAssertThrowsError(try Indexer.source(at:folder.appendingPathComponent("missing"),local:indexer))
        let unrelated = root.appendingPathComponent("unrelated")
        try fm.createDirectory(at:unrelated,withIntermediateDirectories:false)
        XCTAssertThrowsError(try Indexer.source(at:unrelated,local:indexer))
        do {
            _ = try await imported.scan()
            XCTFail("Empty or linked backups cannot replace the current source")
        } catch Indexer.SourceFailure.noFiles {}
        let plain = active.appendingPathComponent("empty.jsonl")
        try data([meta(id)]).write(to:plain)
        let noTask = try await imported.scan()
        XCTAssertThrowsError(try noTask.checkSource()) { XCTAssertEqual($0 as? Indexer.SourceFailure,.noTurns) }
        try fm.removeItem(at:plain)
        try Data("incomplete".utf8).write(to:active.appendingPathComponent("bad.jsonl.zst"))
        let damaged = try await imported.scan()
        XCTAssertThrowsError(try damaged.checkSource()) { XCTAssertEqual($0 as? Indexer.SourceFailure,.allFailed) }
        try fm.removeItem(at:folder)
        do {
            _ = try await imported.scan()
            XCTFail("Detached backup must report unavailability")
        } catch Indexer.SourceFailure.unreadable {}
    }

    func testWindowsBackupStateAndWALAreReadOnly() async throws {
        let fm = FileManager.default
        let folder = try backup("备份 #1 ?")
        try windowsLog(id,"C:/fallback","a").write(to:folder.appendingPathComponent("sessions/log.jsonl"))
        let imported = try Indexer.source(at:folder,local:indexer)
        let live = root.appendingPathComponent("live.sqlite")
        let state = folder.appendingPathComponent("state_5.sqlite")
        let wal = URL(fileURLWithPath:state.path + "-wal")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(live.path,&db),SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = """
        PRAGMA journal_mode=WAL;
        PRAGMA wal_autocheckpoint=0;
        CREATE TABLE threads(id TEXT, name TEXT, cwd TEXT);
        INSERT INTO threads VALUES('\(id)', '原始标题', 'c:/workspace/code');
        PRAGMA wal_checkpoint(TRUNCATE);
        UPDATE threads SET name='更新标题';
        """
        XCTAssertEqual(sqlite3_exec(db,sql,nil,nil,nil),SQLITE_OK)
        try fm.copyItem(at:live,to:state)
        let before = try Data(contentsOf:state)
        let baseOnly = try await imported.scan()
        XCTAssertEqual(baseOnly.sessions.first?.title,"原始标题")
        XCTAssertEqual(baseOnly.sessions.first?.directory,#"C:\workspace\code"#)
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath:folder.path)),["sessions","state_5.sqlite"])
        try fm.copyItem(at:URL(fileURLWithPath:live.path + "-wal"),to:wal)
        let walBefore = try Data(contentsOf:wal)
        let withWAL = try await imported.scan()
        XCTAssertEqual(withWAL.sessions.first?.title,"更新标题")
        XCTAssertEqual(try Data(contentsOf:state),before)
        XCTAssertEqual(try Data(contentsOf:wal),walBefore)
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath:folder.path)),["sessions","state_5.sqlite","state_5.sqlite-wal"])
    }
}
