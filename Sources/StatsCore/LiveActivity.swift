import Foundation

/// A separate view of the latest turn. Observed time is never written to
/// Turn.duration or the historical aggregates.
public struct LiveActivity: Identifiable, Sendable {
    public static let quietLimit: TimeInterval = 15 * 60
    public static let clockTolerance: TimeInterval = 60
    public let session: Session
    public let turn: Turn
    public let observed: Date
    public let running: Bool
    public let pinned: Bool
    public var id: String { session.id }
    public var status: String {
        running ? "进行中" : (turn.status == .open ? "缺少结束" : turn.status.rawValue)
    }
    public var metrics: Metrics { turn.metrics }

    public static func isRunning(_ turn: Turn, in session: Session, at now: Date) -> Bool {
        guard !session.archived, turn.status == .open, turn.end == nil, turn.duration == nil,
              turn.id == session.turns.last?.id,
              now.timeIntervalSince(turn.start) >= -clockTolerance else { return false }
        return (-clockTolerance...quietLimit).contains(now.timeIntervalSince(turn.lastActivity ?? turn.start))
    }

    public init?(_ session: Session, pinned: Bool, at now: Date) {
        guard let last = session.turns.last else { return nil }
        self.session = session
        turn = last
        self.pinned = pinned
        observed = last.lastActivity ?? last.end ?? last.start
        running = LiveActivity.isRunning(last,in:session,at:now)
    }

    public static func clock(since start: Date, at now: Date) -> String {
        let seconds = Int(max(0,now.timeIntervalSince(start)))
        return String(format:"%02ld:%02ld:%02ld",seconds/3600,seconds%3600/60,seconds%60)
    }
}

public struct LiveSnapshot: Sendable {
    public static let recentLimit = 12
    public let rows: [LiveActivity]
    public let active: Metrics
    public let earliest: Date?
    public let nextTransition: Date?

    public init(_ sessions: [Session] = [], pinned: Set<String> = [], at now: Date = Date()) {
        var change: Date?
        var items = [LiveActivity]()
        for session in sessions {
            guard let row = LiveActivity(session,pinned:pinned.contains(session.id),at:now) else { continue }
            if row.running {
                let deadline = row.observed.addingTimeInterval(LiveActivity.quietLimit)
                change = min(change ?? deadline,deadline)
            } else if !session.archived, row.turn.status == .open {
                let eligibility = max(row.observed,row.turn.start).addingTimeInterval(-LiveActivity.clockTolerance)
                if eligibility > now { change = min(change ?? eligibility,eligibility) }
            }
            items.append(row)
        }
        nextTransition = change
        items.sort { a,b in a.observed == b.observed ? a.id < b.id : a.observed > b.observed }
        let visible = items.enumerated().compactMap { index, item in
            index < Self.recentLimit || item.running || item.pinned ? item : nil
        }
        rows = visible.sorted { a,b in a.pinned == b.pinned ? a.running && !b.running : a.pinned }
        let running = rows.filter(\.running)
        active = running.reduce(Metrics()) { $0 + $1.metrics }
        earliest = running.map(\.turn.start).min()
    }
}
