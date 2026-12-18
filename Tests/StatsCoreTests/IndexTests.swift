import XCTest
import CLogStream
import SQLite3
@testable import StatsCore

final class IndexTests: XCTestCase {
    var root: URL!
    var dir: URL!
    var indexer: Indexer!
    let id = "aaaaaaaa-0000-4000-8000-000000000001"
    let childID = "aaaaaaaa-0000-4000-8000-000000000002"
    let hidden = "private body should never be written to the usage database"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("codex-stats-test-\(UUID().uuidString)")
        dir = root.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        indexer = Indexer(root:root,cache:root.appendingPathComponent("cache/fixture.sqlite"))
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at:root) }
    func meta(_ thread:String, type:String = "user") -> [String:Any] {
        ["type":"session_meta","timestamp":"2026-12-10T09:00:00Z",
         "payload":["id":thread,"thread_source":type,"cwd":"/tmp/example","base_instructions":["text":hidden]]]
    }
    func start(_ t: String, stamp:String="2026-12-10T09:00:01.000Z") -> [String:Any] {
        ["type":"event_msg","timestamp":stamp,"payload":["type":"task_started","turn_id":t]]
    }
    func end(_ t:String) -> [String:Any] {
        ["type":"event_msg","timestamp":"2026-12-10T09:01:01Z","payload":["type":"task_complete","turn_id":t,"duration_ms":59920,"time_to_first_token_ms":420,"last_agent_message":hidden]]
    }
    func turn(_ t:String,model:String="gpt-6.2-sol") -> [String:Any] {
        ["type":"turn_context","timestamp":"2026-12-10T09:00:01.010Z","payload":["turn_id":t,"model":model,"effort":"high"]]
    }
    func label(_ t:String) -> [String:Any] {
        ["type":"event_msg","payload":["type":"item_completed","turn_id":t,"item":["type":"UserMessage","content":[["type":"text","text":hidden]]]]]
    }
    func usage(_ t:String,total:Int,amount:Int,thread:String?=nil) -> [String:Any] {
        ["type":"token_usage_record","timestamp":"2026-12-10T09:00:03Z",
         "payload":["thread_id":thread ?? id,"turn_id":t,"response_id":"reused",
                    "usage":["input_tokens":amount-10,"output_tokens":10,"cached_input_tokens":5,"total_tokens":amount],
                    "thread_token_usage":["total_tokens":total]]]
    }
    func snapshot(_ total:Int,_ last:Int) -> [String:Any] {
        ["type":"event_msg","payload":["type":"token_count","info":["total_token_usage":["input_tokens":total,"total_tokens":total],"last_token_usage":["input_tokens":last,"total_tokens":last]]]]
    }
    func data(_ events:[[String:Any]]) throws -> Data {
        var out = Data()
        for e in events { out.append(try JSONSerialization.data(withJSONObject:e)); out.append(10) }
        return out
    }
    func zipped(_ data:Data) throws -> Data {
        var result = Data(count:data.count*2+500)
        let n = result.withUnsafeMutableBytes { output in
            data.withUnsafeBytes { input in cs_zstd_test_fixture(input.baseAddress,input.count,output.baseAddress,output.count) }
        }
        XCTAssertGreaterThan(n,0)
        return Data(result.prefix(n))
    }
    func append(_ d:Data, to url:URL) throws {
        let handle = try FileHandle(forWritingTo:url)
        defer { try? handle.close() }
        try handle.seekToEnd(); try handle.write(contentsOf:d)
    }

    func testRequestEventsAndMirrorSuppression() async throws {
        let url = dir.appendingPathComponent("turns.jsonl")
        let settings: JSON = ["type":"event_msg","payload":["type":"thread_settings_applied","thread_settings":["service_tier":"priority","model":"gpt-6.2-sol"]]]
        let calls = Data("{\"type\":\"response_item\",\"payload\":{\"type\":\"function_call\",\"name\":\"tool\"}}\n".utf8)
        let records = [meta(id),start("t"),turn("t"),settings,label("t"),usage("t",total:100,amount:100),snapshot(100,100),snapshot(100,100),usage("t",total:300,amount:200),snapshot(300,200)]
        try (data(records)+calls+data([end("t")])).write(to:url)
        let result = try await indexer.scan()
        let s = try XCTUnwrap(result.sessions.first)
        let t = try XCTUnwrap(s.turns.first)
        XCTAssertEqual(t.duration,59920); XCTAssertEqual(t.firstToken,420)
        XCTAssertEqual(t.model,"gpt-6.2-sol"); XCTAssertEqual(t.effort,"high")
        XCTAssertEqual(t.metrics.tokens.total,300)
        XCTAssertEqual(t.metrics.requests,2); XCTAssertEqual(t.calls,1)
        XCTAssertEqual(t.buckets.first?.tier,"priority")
        XCTAssertEqual(Indexer.labels(for:s)["t"],hidden)
        XCTAssertNil(try Data(contentsOf:indexer.cache).range(of:Data(hidden.utf8)))
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath:indexer.cache.path)[.posixPermissions] as? NSNumber)?.intValue,0o600)
    }

    func testFallbackAndRepeatedSnapshots() async throws {
        let records = [meta(id),start("a"),turn("a"),snapshot(1200,200),snapshot(1200,200),snapshot(1500,300),end("a"),start("b"),snapshot(1500,300),snapshot(1750,250),end("b")]
        try data(records).write(to:dir.appendingPathComponent("legacy.jsonl"))
        let r = try await indexer.scan()
        let ts = try XCTUnwrap(r.sessions.first?.turns)
        XCTAssertEqual(ts.count,2); XCTAssertEqual(ts[0].metrics.tokens.total,500)
        XCTAssertEqual(ts[1].metrics.tokens.total,250)
        XCTAssertTrue(ts.allSatisfy(\.isFallback))
    }

    func testAppendReuseAndReplacement() async throws {
        let url = dir.appendingPathComponent("events.jsonl")
        try data([meta(id),start("one"),turn("one"),usage("one",total:170,amount:170)]).write(to:url)
        let first = try await indexer.scan()
        XCTAssertEqual(first.sessions[0].turns[0].status,.open)
        XCTAssertNil(first.sessions[0].turns[0].duration)
        let second = try await indexer.scan()
        XCTAssertEqual(second.report.cached,1)
        try append(data([end("one"),start("two"),turn("two"),usage("two",total:450,amount:280),end("two")]),to:url)
        let third = try await indexer.scan()
        XCTAssertEqual(third.report.resumed,1)
        XCTAssertEqual(third.sessions[0].turns.count,2)
        XCTAssertEqual(SessionRow(third.sessions[0]).metrics.tokens.total,450)
        let full = try await indexer.scan(force:true)
        XCTAssertEqual(full.report.resumed,0)
        XCTAssertEqual(SessionRow(third.sessions[0]).metrics,SessionRow(full.sessions[0]).metrics)
        try data([meta(id),start("replaced"),turn("replaced")]).write(to:url,options:.atomic)
        let replaced = try await indexer.scan()
        XCTAssertEqual(replaced.report.resumed,0); XCTAssertEqual(replaced.sessions[0].turns[0].id,"replaced")
        try FileManager.default.removeItem(at:url)
        let none = try await indexer.scan()
        XCTAssertTrue(none.sessions.isEmpty)
    }

    func testArchivedZstdAndSplitCopies() async throws {
        let archive = root.appendingPathComponent("archived_sessions")
        try FileManager.default.createDirectory(at:archive,withIntermediateDirectories:true)
        let a = [meta(id),start("a"),turn("a"),usage("a",total:200,amount:200),end("a")]
        let b = [meta(id),start("b",stamp:"2026-12-11T09:00:01Z"),turn("b"),usage("b",total:530,amount:330),end("b")]
        try zipped(data(a)).write(to:archive.appendingPathComponent("thread.jsonl.zst"))
        try data(a).write(to:archive.appendingPathComponent("thread-copy.jsonl"))
        try zipped(data(b)).write(to:archive.appendingPathComponent("thread-2.jsonl.zst"))
        let result = try await indexer.scan()
        XCTAssertEqual(result.report.compressed,2); XCTAssertEqual(result.report.duplicates,1)
        XCTAssertEqual(result.sessions.count,1)
        XCTAssertEqual(result.sessions[0].turns.count,2); XCTAssertTrue(result.sessions[0].archived)
        XCTAssertEqual(SessionRow(result.sessions[0]).metrics.tokens.total,530)
    }

    func testSubagentCopiedHistoryAndForeignMetadata() async throws {
        let main = [meta(id),start("t1"),turn("t1"),usage("t1",total:120,amount:120),end("t1")]
        let sub = [meta(childID,type:"subagent")] + main + [start("t2"),turn("t2"),usage("t2",total:180,amount:180,thread:childID),end("t2")]
        try data(main).write(to:dir.appendingPathComponent("main.jsonl"))
        try data(sub).write(to:dir.appendingPathComponent("sub.jsonl"))
        let result = try await indexer.scan()
        XCTAssertEqual(result.report.inherited,1)
        XCTAssertEqual(result.sessions.count,2)
        let child = try XCTUnwrap(result.sessions.first(where: { $0.kind == .child }))
        XCTAssertEqual(child.turns.map(\.id),["t2"])
        XCTAssertEqual(SessionRow(child).metrics.tokens.total,180)
    }

    func testChildRequestOwnershipAcrossLegacyCopies() async throws {
        let parent = [meta(id), start("same"), usage("same",total:41,amount:41), end("same"),
                      start("empty"),end("empty")]
        let child = [meta(childID,type:"subagent"),start("unique"),snapshot(14,14),end("unique"),
                     start("empty"),snapshot(29,15),end("empty"),
                     start("same"),usage("same",total:20,amount:20,thread:childID),end("same")]
        let copy = [meta(childID,type:"subagent"),start("same"),snapshot(999,999),end("same")]
        let sibling = [meta("sibling",type:"subagent"),start("same"),end("same"),start("empty"),end("empty")]
        for (name, events) in [("parent",parent),("child",child),("copy",copy),("sibling",sibling)] {
            try data(events).write(to:dir.appendingPathComponent(name+".jsonl"))
        }
        for _ in 0..<2 {
            let scan = try await indexer.scan()
            XCTAssertEqual(scan.report.inherited,3)
            XCTAssertEqual(scan.sessions.first { $0.id == "sibling" }?.turns.count,0)
            let work = try XCTUnwrap(scan.sessions.first { $0.id == childID }?.turns)
            XCTAssertEqual(work.count,2)
            XCTAssertEqual(work.first { $0.id == "same" }?.metrics.tokens.total,20)
            XCTAssertEqual(work.first { $0.id == "unique" }?.metrics.tokens.total,14)
        }
    }

    func testSimultaneousLegacyTurnsWithoutIDs() async throws {
        let begin: JSON = ["type":"event_msg","timestamp":"2026-12-10T09:01:01.000Z","payload":["type":"task_started"]]
        let finish: JSON = ["type":"event_msg","payload":["type":"task_complete","duration_ms":500]]
        for (source,tokens) in [("user",14),("subagent",20)] {
            let records = [meta(source,type:source),begin,snapshot(tokens,tokens),finish]
            try data(records).write(to:dir.appendingPathComponent(source+".jsonl"))
        }
        let scan = try await indexer.scan()
        XCTAssertEqual(scan.report.inherited,0)
        XCTAssertEqual(scan.sessions.flatMap(\.turns).reduce(0) { $0+$1.metrics.tokens.total },34)
    }

    func testAbortedMirrorAndDanglingEnd() async throws {
        let interrupted: JSON = ["type":"event_msg","timestamp":"2026-12-10T09:00:12Z","payload":["type":"turn_aborted","turn_id":"abort"]]
        let records = [meta(id),start("abort"),turn("abort"),snapshot(990706,81646),interrupted,end("stray"),start("next"),turn("next"),usage("next",total:990806,amount:100),end("next")]
        try data(records).write(to:dir.appendingPathComponent("fork.jsonl"))
        let result = try await indexer.scan()
        let s = result.sessions[0]
        XCTAssertEqual(result.report.orphanEnds,1)
        XCTAssertEqual(s.turns.count,2)
        let abort = try XCTUnwrap(s.turns.first { $0.id == "abort" })
        XCTAssertEqual(abort.status,.interrupted); XCTAssertTrue(abort.estimated)
        XCTAssertEqual(abort.duration,11000)
        XCTAssertEqual(abort.metrics.measured,0)
        XCTAssertEqual(SessionRow(s).metrics.tokens.total,100)
    }

    func testDamagedFilesDoNotLoseGoodOnes() async throws {
        try Data("bad zstd".utf8).write(to:dir.appendingPathComponent("bad.jsonl.zst"))
        let file = dir.appendingPathComponent("partial.jsonl")
        let first = try data([meta(id),start("one"),turn("one")])
        let last = try data([end("one")])
        try (first+Data("not valid\n".utf8)+last.prefix(18)).write(to:file)
        let a = try await indexer.scan()
        XCTAssertEqual(a.report.failures,1); XCTAssertEqual(a.report.skipped,1)
        XCTAssertEqual(a.sessions.first?.turns.first?.status,.open)
        try append(Data(last.dropFirst(18)),to:file)
        let b = try await indexer.scan()
        XCTAssertEqual(b.sessions.first?.turns.first?.status,.completed)
        XCTAssertEqual(b.report.resumed,0)
    }

    func testIndexNamesAndReadOnlySQLite() async throws {
        let file = dir.appendingPathComponent("thread.jsonl")
        try data([meta(id),start("a"),end("a")]).write(to:file)
        let names: JSON = ["id":id,"thread_name":"local name"]
        try data([names]).write(to:root.appendingPathComponent("session_index.jsonl"))
        let one = try await indexer.scan()
        XCTAssertEqual(one.sessions.first?.title,"local name")
        let path = root.appendingPathComponent("state_5.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path.path,&db),SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db,"CREATE TABLE threads(id TEXT,name TEXT,archived INTEGER); INSERT INTO threads VALUES('\(id)','custom title',1)",nil,nil,nil),SQLITE_OK)
        sqlite3_close(db)
        let before = try Data(contentsOf:path)
        let two = try await indexer.scan()
        XCTAssertEqual(two.report.cached,1)
        XCTAssertEqual(two.sessions.first?.title,"custom title")
        XCTAssertEqual(two.sessions.first?.archived,true)
        XCTAssertEqual(try Data(contentsOf:path),before)
        XCTAssertNil(try Data(contentsOf:indexer.cache).range(of:Data("custom title".utf8)))
    }

    func testLogUpgradeKeepsLegacyCounts() async throws {
        let file = dir.appendingPathComponent("upgrade.jsonl")
        try data([meta(id),start("legacy"),turn("legacy"),snapshot(120,120),end("legacy")]).write(to:file)
        let one = try await indexer.scan()
        XCTAssertEqual(one.sessions[0].turns[0].metrics.tokens.total,120)
        try append(data([start("modern"),turn("modern"),usage("modern",total:230,amount:110),snapshot(230,110),end("modern")]),to:file)
        let two = try await indexer.scan()
        let totals = SessionRow(two.sessions[0]).metrics
        XCTAssertEqual(totals.tokens.total,230)
        XCTAssertEqual(totals.snapshots,1)
        XCTAssertEqual(totals.requests,1)
        XCTAssertEqual(two.report.resumed,1)
    }
    func testCorruptReplacementDoesNotRetainOldIndex() async throws {
        let file = dir.appendingPathComponent("replaced.jsonl.zst")
        try zipped(data([meta(id),start("one"),end("one")])).write(to:file)
        let one = try await indexer.scan()
        XCTAssertEqual(one.sessions.count,1)
        try Data("broken".utf8).write(to:file,options:.atomic)
        let two = try await indexer.scan()
        XCTAssertEqual(two.report.failures,1)
        XCTAssertTrue(two.sessions.isEmpty)
    }

    func testFileCanGrowBetweenDiscoveryAndRead() throws {
        let file = dir.appendingPathComponent("live.jsonl")
        let before = try data([meta(id),start("live"),turn("live"),usage("live",total:100,amount:100)])
        try before.write(to:file)
        let discovered = try XCTUnwrap(DiskFile.discover(root).first)
        try append(data([usage("live",total:600,amount:500),end("live")]),to:file)
        let first = LogParser()
        try first.read(file,through:discovered.size)
        XCTAssertEqual(first.offset,Int64(before.count))
        XCTAssertEqual(first.part.turns[0].metrics.tokens.total,100)
        XCTAssertEqual(first.part.turns[0].status,.open)
        let second = LogParser(seed:first.part)
        try second.read(file,from:first.offset)
        XCTAssertEqual(second.part.turns[0].metrics.tokens.total,600)
        XCTAssertEqual(second.part.turns[0].status,.completed)
        XCTAssertThrowsError(try LogParser().read(file,through:second.offset+1))
    }
}
