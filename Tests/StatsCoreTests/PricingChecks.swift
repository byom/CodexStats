import XCTest
@testable import StatsCore

final class PricingChecks: XCTestCase {
    private struct Sample: Decodable {
        struct Example: Decodable {
            let model, tier: String
            let long: Bool?
            let usd: Double?
        }
        let effective: String
        let input, cached, written, output: Int64
        let cases: [Example]
    }

    func testUnknownPriceWhenLoggedTotalIsZero() throws {
        var missing = Turn(id:"unknown",start:Date())
        let tokens = Tokens(input:100,output:20,total:0)
        missing.buckets = [UsageBucket(model:"unknown",tokens:tokens)]
        XCTAssertTrue(missing.metrics.missingPrice)
        XCTAssertNil(missing.metrics.cost)
        var known = missing
        known.buckets = [UsageBucket(model:"gpt-6.2-sol",tokens:tokens)]
        let mixed = known.metrics + missing.metrics
        XCTAssertTrue(mixed.missingPrice)
        XCTAssertEqual(try XCTUnwrap(mixed.cost),0.0004,accuracy:1e-12)
        XCTAssertEqual(mixed.tokens.total,0)
    }

    func testSharedPricingSnapshot() throws {
        let url = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/pricing-v1.json")
        let sample = try JSONDecoder().decode(Sample.self,from:Data(contentsOf:url))
        let tokens = Tokens(input:sample.input,cached:sample.cached,written:sample.written,output:sample.output)
        XCTAssertEqual(Pricing.effective,sample.effective)
        XCTAssertEqual(Pricing.rates.count,22)
        XCTAssertEqual(tokens.ordinaryInput,1000)
        XCTAssertEqual(tokens.cacheRate,0.45)
        for item in sample.cases {
            let actual = Pricing.usd(UsageBucket(model:item.model,tier:item.tier,tokens:tokens,long:item.long))
            let label = "\(item.model) \(item.tier), long = \(item.long ?? false)"
            if let expected = item.usd {
                XCTAssertEqual(try XCTUnwrap(actual,label),expected,accuracy:1e-10,label)
            } else { XCTAssertNil(actual,label) }
        }
    }
}
