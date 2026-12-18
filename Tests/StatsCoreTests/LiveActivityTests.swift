import XCTest
@testable import StatsCore

final class LiveActivityTests: XCTestCase {
    private let now = Date(timeIntervalSince1970:1_797_566_400)

    private func sample(_ id: String, last: TimeInterval = -1, archived: Bool = false,
                        status: TurnStatus = .open) -> Session {
        var t = Turn(id:id,start:now.addingTimeInterval(min(last,-91_000)),model:"gpt-6.2-sol")
        t.status = status
        t.lastActivity = now.addingTimeInterval(last)
        t.buckets = [UsageBucket(model:t.model,tokens:Tokens(input:120_000_000,output:3_456_789))]
        if status != .open { t.duration = 25_000; t.end = t.lastActivity }
        return Session(id:id,title:"Sample",directory:"",archived:archived,turns:[t])
    }

    func testStatusThresholdsAndNoVirtualBilling() {
        let s = sample("a",last:-900)
        let d = LiveSnapshot([s],at:now)
        XCTAssertEqual(d.active.turns,1)
        XCTAssertEqual(d.active.timed,0)
        XCTAssertEqual(d.active.milliseconds,0)
        XCTAssertEqual(d.active.tokens.total,123_456_789)
        XCTAssertEqual(d.active.cost,s.turns[0].metrics.cost)
        XCTAssertEqual(d.nextTransition,now)
        XCTAssertEqual(d.rows.first?.status,"进行中")
        XCTAssertEqual(LiveSnapshot([s],at:now.addingTimeInterval(0.1)).rows.first?.status,"缺少结束")
        XCTAssertEqual(LiveSnapshot([sample("a",last:60)],at:now).active.turns,1)
        XCTAssertEqual(LiveSnapshot([sample("a",last:61)],at:now).active.turns,0)
        XCTAssertEqual(LiveSnapshot([sample("a",archived:true)],at:now).active.turns,0)
        let all = [s,sample("b",status:.completed),sample("c",status:.interrupted)]
        let total = Dashboard(all,query:Query(now:now),now:now).totals
        XCTAssertEqual(total.milliseconds,50_000)
        XCTAssertEqual(total.timed,2)
        XCTAssertEqual(total.tokens.total,370_370_367)
        XCTAssertEqual(LiveSnapshot(all,at:now).active.tokens.total,123_456_789)
        XCTAssertNil(s.turns.first?.duration)
        XCTAssertEqual(LiveActivity.clock(since:s.turns[0].start,at:now),"25:16:40")
        XCTAssertEqual(LiveActivity.clock(since:now.addingTimeInterval(2),at:now),"00:00:00")
    }

    func testRecentLimitAndPinnedSource() throws {
        let finished = (0..<20).map { sample(String($0),last:Double(-$0),status:.completed) }
        let active = sample("active",last:-300)
        let empty = Session(id:"empty",title:"",directory:"",turns:[])
        let result = LiveSnapshot(finished+[active,empty],pinned:["19","empty"],at:now)
        XCTAssertEqual(result.rows.count,14)
        XCTAssertEqual(result.rows.prefix(3).map(\.id),["19","active","0"])
        XCTAssertEqual(result.rows.filter(\.pinned).count,1)
        XCTAssertEqual(result.rows.filter(\.running).count,1)
        XCTAssertTrue(LiveSnapshot([empty],at:now).rows.isEmpty)
        var s = sample("a")
        let t = s.turns[0]
        s.turns.append(sample("b",status:.interrupted).turns[0])
        XCTAssertFalse(LiveActivity.isRunning(t,in:s,at:now))
        XCTAssertEqual(LiveSnapshot([s],at:now).rows.first?.status,"已中断")
    }

    func testCustomIntervalFollowsLocalTimeZoneAndPreservesNumbers() throws {
        var west = Calendar(identifier:.gregorian)
        west.timeZone = try XCTUnwrap(TimeZone(identifier:"America/Los_Angeles"))
        var east = west
        east.timeZone = try XCTUnwrap(TimeZone(identifier:"Asia/Shanghai"))
        let first = try XCTUnwrap(west.date(from:DateComponents(year:2026,month:11,day:1,hour:8)))
        var q = Query(now:first)
        q.custom = Days(start:first,last:first,calendar:west)
        q.period = .custom
        let range = q.interval(now:first,calendar:east,earliest:nil)
        XCTAssertEqual(range.calendar.timeZone,east.timeZone)
        XCTAssertEqual(east.component(.day,from:range.start),1)
        XCTAssertEqual(east.component(.hour,from:range.start),0)
        XCTAssertEqual(range.count,1)
        let before = Turn(id:"before",start:range.start.addingTimeInterval(-1))
        let middle = Turn(id:"inside",start:range.start)
        let after = Turn(id:"after",start:range.until)
        let session = Session(id:"s",title:"",directory:"",turns:[before,middle,after])
        let d = Dashboard([session],query:q,now:first,calendar:east)
        XCTAssertEqual(d.buckets.count,24)
        XCTAssertEqual(d.rows.first?.numbered.map(\.number),[2])
        XCTAssertEqual(d.rows.first?.numbered.first?.turn.id,"inside")
    }

    func testCivilDayThatSkipsMidnight() throws {
        var cal = Calendar(identifier:.gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(identifier:"America/Sao_Paulo"))
        let first = try XCTUnwrap(cal.date(from:DateComponents(year:2018,month:11,day:4,hour:12)))
        let next = try XCTUnwrap(cal.date(from:DateComponents(year:2018,month:11,day:5,hour:0,minute:15)))
        let day = Days(start:first,last:first,calendar:cal)
        XCTAssertEqual(day.until.timeIntervalSince(day.start),23*3600)
        XCTAssertEqual(day.last,day.start)
        XCTAssertEqual(cal.component(.hour,from:day.previous.start),0)
        XCTAssertEqual(day.count,1)
        XCTAssertEqual(Days(start:first,last:next,calendar:cal).count,2)
        var t = Turn(id:"inside",start:first)
        t.duration = 1000
        let session = Session(id:"s",title:"",directory:"",turns:[t,Turn(id:"outside",start:next)])
        var q = Query(now:first); q.period = .today
        let d = Dashboard([session],query:q,now:first,calendar:cal)
        XCTAssertEqual(d.totals.turns,1)
        XCTAssertEqual(d.buckets.count,23)
        XCTAssertEqual(TimelineDay.make(rows:d.rows,calendar:cal).first?.length,23*3600)
        q.period = .week
        let weekly = Dashboard([session],query:q,now:next,calendar:cal)
        XCTAssertEqual(weekly.buckets.count,7)
        XCTAssertEqual(weekly.buckets.suffix(2).map(\.metrics.turns),[1,1])
    }

    func testOptimizedAggregationMatchesDirectGrouping() throws {
        var cal = Calendar(identifier:.gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(identifier:"America/Los_Angeles"))
        let date = try XCTUnwrap(cal.date(from:DateComponents(year:2026,month:11,day:1,hour:12)))
        let start = cal.startOfDay(for:date)
        let turns = (0..<400).map { i -> Turn in
            let offset = i < 25 ? Double(i)*3600 : -Double(i-24)*86_400
            var t = Turn(id:"t\(i)",start:start.addingTimeInterval(offset),model:"gpt-6.2-sol")
            t.buckets = [UsageBucket(model:t.model,tokens:Tokens(input:Int64(2000+i),cached:900,written:100,output:300))]
            if i % 9 == 0 { t.buckets.append(UsageBucket(model:"gpt-5.4",tokens:Tokens(input:11))) }
            return t
        }.sorted { $0.start < $1.start }
        let s = Session(id:"many",title:"",directory:"",turns:turns)
        for period in [Period.today,.week,.month,.custom,.all] {
            var q = Query(now:date); q.period = period
            q.custom = Days(start:date.addingTimeInterval(-100*86400),last:date,calendar:cal)
            for filter in [nil,"gpt-5.4","gpt-6.2-sol"] as [String?] {
                q.model = filter
                let d = Dashboard([s],query:q,now:date,calendar:cal)
                let direct = turns.compactMap { original -> Turn? in
                    guard d.days.contains(original.start) else { return nil }
                    var t = original
                    if let filter {
                        guard t.models.contains(filter) else { return nil }
                        t.buckets.removeAll { $0.model != filter }
                    }
                    return t
                }
                let row = SessionRow(s,turns:direct)
                XCTAssertEqual(row.metrics,d.totals)
                XCTAssertEqual(row.models,d.rows.first?.models)
                XCTAssertEqual(d.models.reduce(Int64(0)) { $0 + $1.metrics.tokens.total },row.metrics.tokens.total)
                for b in d.buckets {
                    let expected = direct.filter { b.start <= $0.start && $0.start < b.end }
                    XCTAssertEqual(b.metrics,expected.reduce(Metrics()) { $0 + $1.metrics })
                }
            }
        }
    }
}
