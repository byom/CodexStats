import XCTest
@testable import StatsCore

final class MetricsTests: XCTestCase {
    let base = Date(timeIntervalSince1970:1_700_000_000)
    func turn(_ id:String,_ start:Double,_ seconds:Int64,model:String="gpt-6.3-astra",input:Int64=100) -> Turn {
        var t = Turn(id:id,start:base.addingTimeInterval(start),model:model)
        t.duration = seconds * 1000
        t.end = t.start.addingTimeInterval(Double(seconds)); t.status = .completed
        t.buckets = [UsageBucket(model:model,tokens:Tokens(input:input,cached:input/2,output:10,reasoning:6))]
        return t
    }
    func testRateCoverageAndDisjointCache() throws {
        let u = Tokens(input:1_000_000,cached:800_000,written:100_000,output:100_000,reasoning:60_000)
        let b = UsageBucket(model:"gpt-6.3-astra",tokens:u)
        XCTAssertTrue(b.long)
        let expected = (0.1*16.0) + (0.8*0.8) + (0.1*20.0) + (0.1*60.0)
        XCTAssertEqual(try XCTUnwrap(Pricing.usd(b)),expected,accuracy:1e-8)
        XCTAssertEqual(u.total,1_100_000)
        XCTAssertEqual(u.plain,200_000)
        XCTAssertEqual(u.cacheRate,0.8)
        XCTAssertEqual(try XCTUnwrap(Pricing.usd(UsageBucket(model:b.model,tier:"priority",tokens:u))),2*expected,accuracy:1e-8)
        XCTAssertNil(Pricing.usd(UsageBucket(model:"future",tokens:u)))
        XCTAssertNil(Pricing.usd(UsageBucket(model:b.model,tier:"unknown_tier",tokens:u)))
        XCTAssertEqual(Pricing.canonical("gpt-6.1-sol-2026-10-01"),"gpt-6.1-sol")
        XCTAssertEqual(Pricing.canonical("gpt-6.1-sol-other"),"gpt-6.1-sol-other")
    }
    func testPerRequestThreshold() throws {
        let a = UsageBucket(model:"gpt-6.2-sol",tokens:Tokens(input:272_000))
        let b = UsageBucket(model:"gpt-6.2-sol",tokens:Tokens(input:272_001))
        XCTAssertFalse(a.long); XCTAssertTrue(b.long)
        var t = Turn(id:"1",start:base)
        t.append(a); t.append(a); t.append(b)
        XCTAssertEqual(t.buckets.count,2)
        XCTAssertEqual(try XCTUnwrap(t.metrics.cost),(544_000*2.0 + 272_001*4.0)/1e6,accuracy:1e-8)
        XCTAssertEqual(t.metrics.requests,3)
    }
    func testUnpricedNotRepresentedAsZero() throws {
        let u = turn("u",0,10,model:"unlisted")
        let v = turn("v",12,3)
        XCTAssertNil(u.metrics.cost)
        let combined = u.metrics + v.metrics
        XCTAssertEqual(combined.cost,v.metrics.cost)
        XCTAssertEqual(combined.tokenCoverage,0.5)
        XCTAssertEqual(combined.tokens.total,220)
        XCTAssertNil(Turn(id:"empty",start:base).metrics.cost)
    }
    func testOverlapAndGaps() {
        let t = [turn("a",0,10),turn("b",5,12),turn("c",6,1),turn("d",40,2),turn("e",42,2)]
        let row = SessionRow(Session(id:"s",title:"title",directory:"",turns:t))
        XCTAssertEqual(row.span,44); XCTAssertEqual(row.gap,23)
        XCTAssertEqual(row.metrics.milliseconds,27000)
        let elapsed = Dashboard.mergedTime(t)
        XCTAssertEqual(elapsed.elapsed,21); XCTAssertEqual(elapsed.peak,3)
        let open = Turn(id:"open",start:base.addingTimeInterval(50))
        XCTAssertNil(SessionRow(row.session,turns:t+[open]).gap)
        XCTAssertEqual(Dashboard.mergedTime([open]).elapsed,0)
    }
    func testQueriesAndAggregation() {
        let a = Session(id:"a",title:"Title1",directory:"/tmp/one",turns:[
            turn("1",-86400,25),turn("2",0,9),turn("3",12,4,model:"test-model")])
        let b = Session(id:"b",title:"Title2",directory:"/tmp/two",kind:.child,turns:[turn("4",2,4)])
        let c = Session(id:"c",title:"Title3",directory:"/tmp/one",kind:.delegated,archived:true,turns:[turn("5",3,3)])
        let s = [a,b,c]
        var q = Query(now:base); q.period = .today
        var d = Dashboard(s,query:q,now:base)
        XCTAssertEqual(d.rows.count,2); XCTAssertEqual(d.priorCount,1)
        XCTAssertEqual(d.totals.milliseconds,16_000)
        XCTAssertEqual(d.prior.milliseconds,25_000)
        XCTAssertEqual(d.projects.count,1); XCTAssertEqual(d.archivedCount,1)
        XCTAssertEqual(d.totals.tokens.total,d.buckets.map { $0.metrics.tokens.total }.reduce(0,+))
        q.scope = .all; q.includeArchived = false
        d = Dashboard(s,query:q,now:base)
        XCTAssertEqual(d.projects.count,2); XCTAssertEqual(d.totals.turns,3)
        q.project = "/tmp/one"; q.model = "test-model"
        d = Dashboard(s,query:q,now:base)
        XCTAssertEqual(d.totals.turns,1); XCTAssertEqual(d.models.count,1)
        XCTAssertNil(d.totals.cost)
        q.scope = .agents; q.project = nil; q.model = nil
        XCTAssertEqual(Dashboard(s,query:q,now:base).rows.first?.id,b.id)
    }
    func testCalendarBoundariesAndDST() throws {
        var cal = Calendar(identifier:.gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(identifier:"America/Los_Angeles"))
        let start = try XCTUnwrap(cal.date(from:DateComponents(year:2026,month:3,day:8)))
        let before = start.addingTimeInterval(-1)
        let during = start.addingTimeInterval(6*3600)
        let t = [Turn(id:"1",start:before),Turn(id:"2",start:during)]
        var q = Query(now:during); q.period = .today
        let d = Dashboard([Session(id:"a",title:"title",directory:"",turns:t)],query:q,now:during,calendar:cal)
        XCTAssertEqual(d.buckets.count,23); XCTAssertEqual(d.totals.turns,1)
        XCTAssertEqual(d.prior.turns,1); XCTAssertFalse(d.days.contains(d.days.until))
        let autumn = try XCTUnwrap(cal.date(from:DateComponents(year:2026,month:11,day:1)))
        XCTAssertEqual(Dashboard([],query:q,now:autumn,calendar:cal).buckets.count,25)
        q.period = .custom; q.custom = Days(start:autumn,last:start,calendar:cal)
        XCTAssertTrue(q.custom.contains(start)); XCTAssertTrue(q.custom.contains(autumn))
        XCTAssertFalse(q.custom.contains(before))
    }
    func testMissingDurationsAndMixedModel() {
        var t = turn("a",0,4)
        t.append(UsageBucket(model:"second",tokens:Tokens(input:5,output:8)))
        let empty = Turn(id:"open",start:base)
        let s = Session(id:"s",title:"",directory:"",turns:[t,empty])
        var q = Query(now:base); q.period = .today
        let d = Dashboard([s],query:q,now:base)
        XCTAssertEqual(d.totals.turns,2); XCTAssertEqual(d.totals.measured,1)
        XCTAssertEqual(d.totals.timed,1); XCTAssertEqual(d.totals.tokens.total,123)
        XCTAssertEqual(d.models.reduce(0) { $0 + $1.metrics.tokens.total },123)
        q.model = "second"
        let filtered = Dashboard([s],query:q,now:base)
        XCTAssertTrue(filtered.overlappingModels)
        XCTAssertEqual(filtered.totals.tokens.total,13)
        XCTAssertEqual(filtered.totals.milliseconds,4000)
    }
    func testExportQuoting() {
        let s = CSV.render([["标题","=X","-2","A,\"B\"","a\nb"," @mention"]])
        XCTAssertEqual(s,"\u{feff}\"标题\",\"'=X\",\"'-2\",\"A,\"\"B\"\"\",\"a\nb\",\"' @mention\"\r\n")
    }

    func testTiersRespectUnsupportedModes() throws {
        let tokens = Tokens(input:100000,output:1000)
        func cost(_ model:String,_ tier:String) -> Double? { Pricing.usd(UsageBucket(model:model,tier:tier,tokens:tokens)) }
        XCTAssertEqual(try XCTUnwrap(cost("gpt-5.5","fast")),1.325,accuracy:1e-10)
        XCTAssertEqual(try XCTUnwrap(cost("gpt-5.3-codex","priority")),0.378,accuracy:1e-10)
        XCTAssertNil(cost("gpt-6.1-terra","ultrafast"))
        XCTAssertNil(cost("gpt-6.3-astra","flex"))
        XCTAssertEqual(try XCTUnwrap(cost("gpt-6.3-astra","batch")),0.42,accuracy:1e-10)
    }
}
