import Foundation
import XCTest
@testable import StatsCore

extension IndexTests {
    /// The .NET CoreTests project reads the same synthetic inputs and independently
    /// calculated expectations. Both runs exercise normal file discovery and caching.
    func testSharedWindowsCodexFixture() async throws {
        let fixtures = URL(fileURLWithPath:#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/WindowsCodex")
        let bytes = try Data(contentsOf:fixtures.appendingPathComponent("expected.txt"))
        let manifest = try XCTUnwrap(try JSONSerialization.jsonObject(with:bytes) as? JSON)
        let inputs = try XCTUnwrap(manifest["inputs"] as? [String:String])
        let expected = try XCTUnwrap(manifest["expected"] as? JSON)
        let source = root.appendingPathComponent("Windows 备份/.codex")
        for (input, path) in inputs {
            // Normalize regardless of Git's checkout line endings on either host.
            let text = try String(contentsOf:fixtures.appendingPathComponent(input),encoding:.utf8)
                .replacingOccurrences(of:"\r\n",with:"\n").replacingOccurrences(of:"\n",with:"\r\n")
            let raw = Data(("\u{FEFF}" + text).utf8)
            let url = source.appendingPathComponent(path)
            try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
            try (path.hasSuffix(".zst") ? zipped(raw) : raw).write(to:url)
        }

        let imported = try Indexer.source(at:source,local:indexer)
        // Verify cold scan, in-memory reuse, then a process-like reload from SQLite.
        for (i,index) in [imported,imported,Indexer.source(root:source,local:indexer)].enumerated() {
            let result = try await index.scan()
            try result.checkSource()
            XCTAssertEqual(result.report.cached,i == 0 ? 0 : result.report.files)
            XCTAssertEqual(try canonical(paritySummary(result)),try canonical(expected))
        }
    }

    private func canonical(_ obj: JSON) throws -> String {
        String(decoding:try JSONSerialization.data(withJSONObject:obj,options:[.sortedKeys,.prettyPrinted]),as:UTF8.self)
    }

    private func paritySummary(_ result: ScanResult) -> JSON {
        let report = result.report
        let counts: JSON = [
            "files":report.files, "compressed":report.compressed, "duplicates":report.duplicates,
            "inherited":report.inherited, "orphanEnds":report.orphanEnds, "detailedRecords":report.detailedRecords,
            "failures":report.failures, "skipped":report.skipped
        ]
        let sessions = Dictionary(uniqueKeysWithValues:result.sessions.map { session -> (String,JSON) in
            let turns = Dictionary(uniqueKeysWithValues:session.turns.map { t -> (String,JSON) in
                let metrics = t.metrics
                let tokens = metrics.tokens
                // The fixture uses whole microdollars so neither runtime's binary
                // floating-point rendering can affect the comparison.
                let cost = metrics.cost.map { Int64(($0 * 1_000_000).rounded()) }
                return (t.id, [
                    "ordinaryInput":tokens.ordinaryInput,
                    "lastActivityMs":t.lastActivity.map { Int64(($0.timeIntervalSince1970*1000).rounded()) } as Any,
                    "durationMs":t.duration as Any, "firstTokenMs":t.firstToken as Any,
                    "estimated":t.estimated, "status":String(describing:t.status),
                    "model":t.model, "tier":t.tier, "requests":metrics.requests,
                    "snapshots":metrics.snapshots, "calls":metrics.calls,
                    "input":tokens.input, "cached":tokens.cached, "written":tokens.written,
                    "output":tokens.output, "reasoning":tokens.reasoning, "total":tokens.total,
                    "costMicrosUsd":cost as Any
                ])
            })
            return (session.id, [
                "title":session.title, "directory":session.directory, "kind":String(describing:session.kind),
                "archived":session.archived, "turns":turns
            ])
        })
        return ["report":counts,"sessions":sessions]
    }
}
