import Foundation

/// Day slices are computed only for turns that pass the dashboard's filters.
/// A long turn may appear on several civil days, but each millisecond occurs once.
public struct TimelineDay: Identifiable, Sendable {
    public struct Slice: Identifiable, Sendable {
        public var id: String
        public var start: Date
        public var end: Date
        public var number: Int
        public var status: TurnStatus
        public var seconds: Double { end.timeIntervalSince(start) }
    }
    public struct Track: Identifiable, Sendable {
        public var id: String { session.id }
        public var session: Session
        public var slices: [Slice]
        public var total: Double { slices.reduce(0) { $0+$1.seconds } }
    }
    public let start: Date
    public let end: Date
    public var id: Date { start }
    public let tracks: [Track]
    public let total: Double
    public let occupied: Double
    public let peak: Int
    public var length: Double { end.timeIntervalSince(start) }

    public static func make(rows: [SessionRow], calendar: Calendar = .current) -> [TimelineDay] {
        var grouped = [Date:[String:Track]]()
        for row in rows {
            for (number,t) in row.numbered {
                guard let duration = t.duration, duration > 0 else { continue }
                let finish = t.start.addingTimeInterval(Double(duration)/1000)
                var cursor = t.start
                while cursor < finish {
                    guard let day = calendar.dateInterval(of:.day,for:cursor), day.end > cursor else { break }
                    let to = min(day.end,finish)
                    let sl = Slice(id:t.id,start:cursor,end:to,number:number,status:t.status)
                    grouped[day.start,default:[:]][row.id,default:Track(session:row.session,slices:[])].slices.append(sl)
                    cursor = to
                }
            }
        }
        return grouped.keys.sorted().compactMap { date in
            guard let group = grouped[date], let end = calendar.dateInterval(of:.day,for:date)?.end else { return nil }
            let tracks = group.values.sorted { a,b in
                let x = a.slices.first?.start ?? date, y = b.slices.first?.start ?? date
                if x == y { return a.id < b.id }
                return x < y
            }
            let clipped = tracks.flatMap { $0.slices }.map { slice -> Turn in
                var t = Turn(id:slice.id,start:slice.start)
                t.duration = Int64((slice.seconds*1000).rounded())
                return t
            }
            let merged = Dashboard.mergedTime(clipped)
            return TimelineDay(start:date,end:end,tracks:tracks,total:tracks.reduce(0) { $0+$1.total },
                               occupied:merged.elapsed,peak:merged.peak)
        }
    }
}
