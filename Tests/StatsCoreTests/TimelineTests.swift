import XCTest
@testable import StatsCore

final class TimelineTests: XCTestCase {
    func testSplitAcrossMidnightAndPeak() throws {
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier:"Asia/Shanghai"))
        let midnight = try XCTUnwrap(calendar.date(from:DateComponents(year:2026,month:12,day:18)))
        func turn(_ key:String, _ start: Double, _ duration: Int64?, _ status:TurnStatus) -> Turn {
            var t = Turn(id:key,start:midnight.addingTimeInterval(start))
            t.duration = duration; t.status = status
            return t
        }
        let a = turn("a",-5,11000,.completed)
        let b = turn("b",2,5000,.interrupted)
        let c = turn("c",7,4000,.completed)
        let d = turn("d",12,nil,.open)
        let rows = [SessionRow(Session(id:"X",title:"X",directory:"",turns:[a,c])),
                    SessionRow(Session(id:"Y",title:"Y",directory:"",turns:[b,d]))]
        let timeline = TimelineDay.make(rows:rows,calendar:calendar)
        XCTAssertEqual(timeline.count,2)
        XCTAssertEqual(timeline[0].total,5)
        XCTAssertEqual(timeline[0].occupied,5)
        XCTAssertEqual(timeline[1].total,15)
        XCTAssertEqual(timeline[1].occupied,11)
        XCTAssertEqual(timeline[1].peak,2)
        XCTAssertEqual(timeline[1].tracks.count,2)
        XCTAssertEqual(timeline[1].tracks.first?.slices.last?.number,2)
        XCTAssertEqual(timeline[1].tracks.last?.slices.first?.status,.interrupted)
        XCTAssertEqual(timeline.map(\.total).reduce(0,+),20)
        XCTAssertEqual(timeline.map(\.occupied).reduce(0,+),Dashboard.mergedTime([a,b,c,d]).elapsed)
    }
    func testSubsecondAndClockChanges() throws {
        var cal = Calendar(identifier:.gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(identifier:"America/New_York"))
        let spring = try XCTUnwrap(cal.date(from:DateComponents(year:2026,month:3,day:8)))
        var t = Turn(id:"1",start:spring)
        t.duration = 23*3600*1000 + 250
        let row = SessionRow(Session(id:"A",title:"A",directory:"",turns:[t]))
        let timeline = TimelineDay.make(rows:[row],calendar:cal)
        XCTAssertEqual(timeline.count,2)
        XCTAssertEqual(timeline.first?.length,82800)
        XCTAssertEqual(timeline.last?.total,0.25)
        XCTAssertEqual(timeline.map(\.occupied).reduce(0,+),82800.25)
    }
    func testTotalDiffersFromComponentSum() {
        let u = Tokens(input:82823,output:405,reasoning:320,total:79231)
        XCTAssertEqual(u.total,79231)
        XCTAssertEqual(u.discrepancy,-3997)
        XCTAssertEqual(u.itemized,83228)
    }
}
