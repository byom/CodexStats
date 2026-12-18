import Foundation
import SQLite3
import XCTest
@testable import StatsCore

extension IndexTests {
    private func prepareRecovery() async throws -> URL {
        let file = dir.appendingPathComponent("source.jsonl")
        try data([meta(id),start("test"),turn("test"),end("test")]).write(to:file)
        _ = try await indexer.scan()
        return file
    }

    private func backups() throws -> Set<URL> {
        let folder = indexer.cache.deletingLastPathComponent()
        return Set(try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)
            .filter { $0.lastPathComponent.hasPrefix(indexer.cache.lastPathComponent + ".corrupt-") })
    }

    private func expectDatabaseError(_ source: Indexer, force: Bool, codes: Set<Int32>) async throws {
        do {
            _ = try await source.scan(force:force)
            XCTFail("Expected SQLite failure")
        } catch LogError.database(_, let code) {
            XCTAssertTrue(codes.contains(code),"Unexpected error \(code)")
        }
    }

    func testManualIndexRecoveryQuarantinesOnlyCorruptCache() async throws {
        let file = try await prepareRecovery()
        let source = try Data(contentsOf:file)
        let state = root.appendingPathComponent("state_15.sqlite")
        let other = indexer.cache.deletingLastPathComponent().appendingPathComponent("other.sqlite")
        let otherBytes = Data("must not be modified".utf8)
        try otherBytes.write(to:state)
        try otherBytes.write(to:other)

        for code in [SQLITE_NOTADB,SQLITE_CORRUPT] {
            var broken = try Data(contentsOf:indexer.cache)
            broken[code == SQLITE_NOTADB ? 0 : 100] = 0
            try broken.write(to:indexer.cache)
            if code == SQLITE_NOTADB {
                for suffix in ["-wal","-shm","-journal"] {
                    try Data(suffix.utf8).write(to:URL(fileURLWithPath:indexer.cache.path + suffix))
                }
            }
            let before = try backups()
            try await expectDatabaseError(indexer,force:false,codes:[code])
            XCTAssertEqual(try backups(),before)
            XCTAssertEqual(try Data(contentsOf:indexer.cache),broken)
            let rebuilt = try await indexer.scan(force:true)
            XCTAssertEqual(rebuilt.report.cached,0)
            XCTAssertEqual(rebuilt.sessions.first?.turns.first?.duration,59920)
            let isolated = try backups().subtracting(before)
            let path = try XCTUnwrap(isolated.first { (try? Data(contentsOf:$0)) == broken })
            if code == SQLITE_NOTADB {
                for suffix in ["-wal","-shm","-journal"] {
                    XCTAssertTrue(FileManager.default.fileExists(atPath:path.path + suffix))
                }
                XCTAssertEqual(try Data(contentsOf:URL(fileURLWithPath:path.path+"-wal")),Data("-wal".utf8))
            }
            let warm = try await indexer.scan()
            XCTAssertEqual(warm.report.cached,1)
        }
        XCTAssertEqual(try Data(contentsOf:state),otherBytes)
        XCTAssertEqual(try Data(contentsOf:other),otherBytes)
        XCTAssertEqual(try Data(contentsOf:file),source)
    }

    func testLockedIndexIsNeverReplaced() async throws {
        _ = try await prepareRecovery()
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(indexer.cache.path,&db),SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db,"PRAGMA journal_mode=DELETE; BEGIN EXCLUSIVE;",nil,nil,nil),SQLITE_OK)
        try await expectDatabaseError(indexer,force:true,codes:[SQLITE_BUSY,SQLITE_LOCKED])
        XCTAssertEqual(sqlite3_exec(db,"ROLLBACK",nil,nil,nil),SQLITE_OK)
        XCTAssertTrue(try backups().isEmpty)
        let scan = try await indexer.scan()
        XCTAssertEqual(scan.report.cached,1)
    }

    func testCacheRejectsLinkedFilesAndOverlappingSources() async throws {
        let file = try await prepareRecovery()
        let source = try Data(contentsOf:file)
        let fm = FileManager.default
        for folder in [root!,dir!,root.appendingPathComponent("archived_sessions/nested")] {
            let unsafe = Indexer(root:root,cache:folder.appendingPathComponent("state_5.sqlite"))
            try await expectDatabaseError(unsafe,force:true,codes:[0])
            XCTAssertFalse(fm.fileExists(atPath:unsafe.cache.path))
        }
        let foreign = indexer.cache.deletingLastPathComponent().appendingPathComponent("foreign.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(foreign.path,&db),SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db,"CREATE TABLE threads(id TEXT);",nil,nil,nil),SQLITE_OK)
        sqlite3_close(db)
        let original = try Data(contentsOf:foreign)
        try await expectDatabaseError(Indexer(root:root,cache:foreign),force:true,codes:[0])
        XCTAssertEqual(try Data(contentsOf:foreign),original)
        for suffix in ["-wal","-shm","-journal",""] {
            let link = URL(fileURLWithPath:indexer.cache.path+suffix)
            if fm.fileExists(atPath:link.path) { try fm.removeItem(at:link) }
            try fm.createSymbolicLink(at:link,withDestinationURL:file)
            try await expectDatabaseError(indexer,force:true,codes:[0])
            try fm.removeItem(at:link)
        }
        try fm.linkItem(at:file,to:indexer.cache)
        try await expectDatabaseError(indexer,force:true,codes:[0])
        XCTAssertEqual(try Data(contentsOf:file),source)
        XCTAssertTrue(try backups().isEmpty)
    }

    func testRebuildDoesNotQuarantineWhenAllLogsFail() async throws {
        let url = try await prepareRecovery()
        let corrupt = Data("corrupt index".utf8)
        try corrupt.write(to:indexer.cache)
        try Data("corrupt log".utf8).write(to:url)
        let report = try await indexer.scan(force:true).report
        XCTAssertEqual(report.failures,1)
        XCTAssertEqual(try Data(contentsOf:indexer.cache),corrupt)
        XCTAssertTrue(try backups().isEmpty)
    }

    func testHotCacheRejectsChangedSummaryAndReloadsFromDisk() async throws {
        let file = try await prepareRecovery()
        let normal = try await indexer.scan()
        XCTAssertEqual(normal.report.cached,1)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(indexer.cache.path,&db),SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db,"UPDATE log_index SET summary=X'01';",nil,nil,nil),SQLITE_OK)
        sqlite3_close(db)
        let fresh = try await indexer.scan()
        XCTAssertEqual(fresh.report.cached,0)
        XCTAssertEqual(fresh.sessions.first?.turns.first?.duration,59920)
        let reopened = try await Indexer(root:root,cache:indexer.cache).scan()
        XCTAssertEqual(reopened.report.cached,1)
        XCTAssertEqual(fresh.sessions.first?.turns.first?.metrics,reopened.sessions.first?.turns.first?.metrics)
        XCTAssertEqual(fresh.sessions.first?.turns.first?.lastActivity,reopened.sessions.first?.turns.first?.lastActivity)
        try append(data([start("more"),end("more")]),to:file)
        let next = try await indexer.scan()
        XCTAssertEqual(next.report.resumed,1)
        XCTAssertEqual(next.sessions.first?.turns.count,2)
        XCTAssertEqual(fresh.sessions.first?.turns.count,1)
    }
}
