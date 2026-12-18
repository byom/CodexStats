import Foundation
import SQLite3
import XCTest
@testable import StatsCore

extension IndexTests {
    private func millis(_ date: Date?) -> Int64? {
        date.map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) }
    }

    func testSharedActivityAndPartialWrites() async throws {
        let fixture = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/WindowsCodex/activity.ndjson")
        let base = try String(contentsOf:fixture,encoding:.utf8).trimmingCharacters(in:.newlines) + "\n"
        let url = dir.appendingPathComponent("live.jsonl")
        try Data(base.utf8).write(to:url)
        let first = try await indexer.scan()
        let session = try XCTUnwrap(first.sessions.first)
        XCTAssertEqual(session.kind,.delegated)
        XCTAssertEqual(session.turns.map(\.id),["old","job"])
        let past = session.turns[0], live = session.turns[1]
        XCTAssertEqual(millis(past.start),1_796_119_200_125)
        XCTAssertEqual(millis(past.lastActivity),1_796_119_201_359)
        XCTAssertTrue(past.estimated)
        XCTAssertEqual(past.duration,1234)
        XCTAssertEqual(millis(live.start),1_796_119_202_125)
        XCTAssertEqual(millis(live.lastActivity),1_796_120_940_222)
        XCTAssertEqual(live.calls,1)
        XCTAssertEqual(live.status,.open)
        XCTAssertNil(live.duration)
        XCTAssertEqual(live.metrics.tokens.ordinaryInput,99_999_200)
        XCTAssertEqual(live.metrics.tokens.total,100_000_400)
        XCTAssertEqual(SessionRow(session).metrics.milliseconds,1234)
        XCTAssertNil(try Data(contentsOf:indexer.cache).range(of:Data("private text".utf8)))

        let tail = #"{"timestamp":1796121000123,"type":"response_item","payload":{"type":"local_shell_call","turn_id":"job","arguments":"#
        try append(Data(tail.utf8),to:url)
        let partial = try await indexer.scan()
        XCTAssertEqual(partial.report.resumed,1)
        XCTAssertEqual(partial.report.skipped,0)
        XCTAssertEqual(partial.sessions.first?.turns.last?.calls,1)
        XCTAssertEqual(partial.sessions.first?.turns.last?.lastActivity,live.lastActivity)
        try append(Data(#""done"}}"#.utf8),to:url)
        let valid = try await indexer.scan()
        XCTAssertEqual(valid.report.resumed,0)
        XCTAssertEqual(valid.sessions.first?.turns.last?.calls,2)
        XCTAssertEqual(millis(valid.sessions.first?.turns.last?.lastActivity),1_796_121_000_123)
        try append(Data("\n".utf8),to:url)
        let newline = try await indexer.scan()
        XCTAssertEqual(newline.sessions.first?.turns.last?.calls,2)
        try append(Data("""
        {"timestamp":"2026-12-01T10:31:00.000Z","type":"event_msg","payload":{"type":"turn_aborted","turn_id":"job","duration_ms":382}}

        """.utf8),to:url)
        let ended = try await indexer.scan()
        let done = try XCTUnwrap(ended.sessions.first?.turns.last)
        XCTAssertEqual(ended.report.resumed,1)
        XCTAssertEqual(done.duration,382)
        XCTAssertEqual(done.status,.interrupted)
        XCTAssertEqual(done.calls,2)
        XCTAssertEqual(millis(done.lastActivity),1_796_121_060_000)
        XCTAssertEqual(done.metrics.tokens,live.metrics.tokens)
        let rebuilt = try await indexer.scan(force:true)
        let warm = try await indexer.scan()
        XCTAssertEqual(warm.report.cached,1)
        for result in [rebuilt,warm] {
            XCTAssertEqual(result.sessions.first?.turns.last?.metrics,done.metrics)
            XCTAssertEqual(result.sessions.first?.turns.last?.lastActivity,done.lastActivity)
        }
    }

    func testActivityAliasesAndEventOwnership() async throws {
        for (name,kind) in [("child",SourceKind.child),("review",.review),("delegated",.delegated)] {
            XCTAssertEqual(SourceKind.parse(name),kind)
            let header: JSON = ["type":"session_meta","payload":["id":name,"source":name]]
            let events = [header,start(name),turn(name)]
            try data(events).write(to:dir.appendingPathComponent(name+".jsonl"))
        }
        let result = try await indexer.scan()
        XCTAssertEqual(Set(result.sessions.map(\.kind)),[.review,.child,.delegated])
        let events = """
        {"timestamp":1796119200000,"type":"session_meta","payload":{"id":"main"}}
        {"timestamp":1796119200123,"type":"event_msg","payload":{"type":"task_started","turn_id":"a"}}
        {"timestamp":1796119201,"type":"event_msg","payload":{"type":"task_started","turn_id":"b"}}
        {"timestamp":1796119202000,"type":"response_item","payload":{"type":"function_call","turn_id":"a"}}
        {"timestamp":1796119203000,"type":"event_msg","payload":{"type":"agent_message","turn_id":"a"}}
        {"timestamp":1796119204000,"type":"event_msg","payload":{"type":"turn_completed","turn_id":"a"}}
        {"timestamp":1796119205000,"type":"event_msg","payload":{"type":"token_count","info":null}}
        {"timestamp":1796119206000,"type":"event_msg","payload":{"type":"item_completed","thread_id":"foreign","turn_id":"b"}}
        {"timestamp":1796119207000,"type":"event_msg","payload":{"type":"task_complete","turn_id":"ghost"}}
        {"timestamp":1796119208000,"type":"world_state","payload":{"turn_id":"b"}}
        """
        let url = dir.appendingPathComponent("main.jsonl.zst")
        try zipped(Data(events.utf8)).write(to:url)
        let latest = try await indexer.scan()
        let turns = try XCTUnwrap(latest.sessions.first(where:{ $0.id == "main" })?.turns)
        XCTAssertEqual(turns.map(\.calls),[1,0])
        XCTAssertEqual(turns.map { millis($0.lastActivity) },[1_796_119_204_000,1_796_119_205_000])
        XCTAssertEqual(turns.map(\.duration),[3877,nil])
        XCTAssertEqual(latest.report.orphanEnds,1)
    }

    func testMergeRetainsUntimedTerminalAndNewestActivity() async throws {
        let terminal: JSON = ["type":"event_msg","payload":["type":"task_complete","turn_id":"job"]]
        let action: JSON = ["type":"event_msg","timestamp":"2026-12-10T09:15:00Z",
                            "payload":["type":"agent_message","turn_id":"job"]]
        try data([meta(id),start("job"),usage("job",total:40,amount:40)])
            .write(to:dir.appendingPathComponent("count.jsonl"))
        try data([meta(id),start("job"),action,terminal])
            .write(to:dir.appendingPathComponent("end.jsonl"))
        let scan = try await indexer.scan()
        let t = try XCTUnwrap(scan.sessions.first?.turns.first)
        XCTAssertEqual(t.status,.completed)
        XCTAssertNil(t.duration)
        XCTAssertEqual(t.metrics.tokens.total,40)
        XCTAssertEqual(t.lastActivity,t.start.addingTimeInterval(899))
    }

    func testActivityCacheUpgradeIsOneTime() async throws {
        let url = dir.appendingPathComponent("upgrade.jsonl")
        try data([meta(id),start("live"),turn("live")]).write(to:url)
        let original = try await indexer.scan()
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(indexer.cache.path,&db),SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db,"PRAGMA user_version=3",nil,nil,nil),SQLITE_OK)
        sqlite3_close(db)
        let fresh = try await indexer.scan()
        let warm = try await indexer.scan()
        XCTAssertEqual(fresh.report.cached,0)
        XCTAssertEqual(warm.report.cached,1)
        XCTAssertEqual(original.sessions.first?.turns.first?.lastActivity,warm.sessions.first?.turns.first?.lastActivity)
    }

    func testLatePromptsAreThreadAndTurnScoped() async throws {
        let file = dir.appendingPathComponent("late.jsonl")
        let foreign = """
        {"type":"session_meta","payload":{"id":"local"}}
        {"timestamp":1796119200000,"type":"event_msg","payload":{"type":"task_started","turn_id":"job"}}
        {"type":"event_msg","payload":{"thread_id":"foreign","type":"user_message","turn_id":"job","message":"incorrect"}}
        {"type":"event_msg","payload":{"thread_id":"foreign","type":"item_completed","turn_id":"job","item":{"type":"UserMessage","content":[{"text":"wrong"}]}}}
        {"type":"event_msg","payload":{"type":"user_message","turn_id":"unknown","message":"unowned"}}

        """
        try Data(foreign.utf8).write(to:file)
        let bad = try await indexer.scan()
        let first = try XCTUnwrap(bad.sessions.first)
        XCTAssertFalse(first.turns[0].hasUserMessage)
        XCTAssertTrue(Indexer.labels(for:first).isEmpty)
        let lines = """
        {"type":"event_msg","payload":{"type":"user_message","thread_id":"local","turn_id":"job","message":"late message"}}
        {"timestamp":1796119201000,"type":"event_msg","payload":{"type":"task_started","turn_id":"two"}}
        {"type":"event_msg","payload":{"type":"item_completed","turn_id":"two","item":{"type":"UserMessage","content":[{"text":"late item"}]}}}
        {"timestamp":1796119202000,"type":"event_msg","payload":{"type":"task_started","turn_id":"three"}}
        {"type": "event_msg","payload":{"type": "user_message","message":"plain layout"}}

        """
        try append(Data(lines.utf8),to:file)
        let good = try await indexer.scan()
        let session = try XCTUnwrap(good.sessions.first)
        XCTAssertEqual(good.report.resumed,1)
        XCTAssertEqual(good.report.skipped,0)
        XCTAssertEqual(session.turns.map(\.hasUserMessage),[true,true,true])
        XCTAssertEqual(Indexer.labels(for:session),["job":"late message","two":"late item","three":"plain layout"])
        let restarted = try await Indexer(root:root,cache:indexer.cache).scan()
        XCTAssertTrue(restarted.sessions.flatMap(\.turns).allSatisfy(\.hasUserMessage))
        let snapshot = try Data(contentsOf:indexer.cache)
        for hidden in ["incorrect","wrong","unowned","late message","late item","plain layout"] {
            XCTAssertNil(snapshot.range(of:Data(hidden.utf8)))
        }
        // Another log now occupies the old path and reuses the turn IDs.
        try Data((foreign+lines).replacingOccurrences(of:"local",with:"other").utf8).write(to:file,options:.atomic)
        XCTAssertTrue(Indexer.labels(for:session).isEmpty)
    }

    func testMergedCopyContributesOnlyPromptFlag() async throws {
        try data([meta(id),start("job"),usage("job",total:110,amount:110),end("job")])
            .write(to:dir.appendingPathComponent("usage.jsonl"))
        try data([meta(id),start("job"),label("job")])
            .write(to:dir.appendingPathComponent("copy.jsonl"))
        let result = try await indexer.scan()
        let session = try XCTUnwrap(result.sessions.first)
        XCTAssertEqual(session.turns.count,1)
        XCTAssertTrue(session.turns[0].hasUserMessage)
        XCTAssertEqual(session.turns[0].metrics.tokens.total,110)
        XCTAssertEqual(Indexer.labels(for:session),["job":hidden])
    }
}
