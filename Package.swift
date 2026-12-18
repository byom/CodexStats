// swift-tools-version: 5.10
import PackageDescription
import Foundation

let native = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent(".build/native").path
let zstd = ProcessInfo.processInfo.environment["ZSTD_PREFIX"] ??
    (FileManager.default.fileExists(atPath: native + "/lib/libzstd.a") ? native :
    (FileManager.default.fileExists(atPath: "/opt/homebrew/opt/zstd/include/zstd.h") ? "/opt/homebrew/opt/zstd" : "/usr/local/opt/zstd"))

let package = Package(
    name: "CodexStats",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "CodexStats", targets: ["CodexStats"])],
    targets: [
        .target(name: "CLogStream",
            cSettings: [.unsafeFlags(["-I", "\(zstd)/include"])],
            linkerSettings: [.unsafeFlags(["-Xlinker", "\(zstd)/lib/libzstd.a"])]),
        .target(name: "StatsCore", dependencies: ["CLogStream"],
            resources: [.copy("Resources/pricing-v1.json")],
            linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "CodexStats", dependencies: ["StatsCore"]),
        .testTarget(name: "StatsCoreTests", dependencies: ["StatsCore", "CLogStream"])
    ]
)
