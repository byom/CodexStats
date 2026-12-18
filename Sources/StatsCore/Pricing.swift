import Foundation

/// USD per million tokens. Both desktop applications ship the same immutable snapshot.
public struct Price: Decodable, Equatable, Sendable {
    public let input: Double
    public let cached: Double
    public let output: Double
    public let write: Double
    public let longAvailable: Bool
    fileprivate let priority: Double?
    fileprivate let priorityShortOnly: Bool?
    fileprivate let priorityPrices: Override?
    fileprivate let ultrafast: Double?
    fileprivate let flex: Bool
    fileprivate let batchNoCached: Bool?

    fileprivate struct Override: Decodable, Equatable, Sendable {
        let input, cached, output, write: Double
    }
}

public enum Pricing {
    private struct Catalog: Decodable {
        let schema: Int
        let effective, source, currency: String
        let unit, longInputThreshold: Int64
        let longInputMultiplier, longOutputMultiplier, batchMultiplier, flexMultiplier: Double
        let models: [String:Price]
    }

    private static let catalog: Catalog? = {
        // SwiftPM provides a resource bundle for the CLI. The signed app includes
        // its own copy so it can move between Macs without the build directory.
        #if CODEXSTATS_STANDALONE
        let bundle = Bundle.main
        #else
        let bundle = Bundle.module
        #endif
        guard let url = bundle.url(forResource:"pricing-v1",withExtension:"json"),
              let data = try? Data(contentsOf:url),
              let c = try? JSONDecoder().decode(Catalog.self,from:data),
              c.schema == 1, c.currency == "USD", c.unit == 1_000_000,
              c.longInputThreshold > 0, !c.models.isEmpty else { return nil }
        return c
    }()
    public static let effective = catalog?.effective ?? "不可用"
    public static let source = catalog?.source ?? "https://developers.openai.com/api/docs/pricing/"
    public static let rates = catalog?.models ?? [:]
    static let longInputThreshold = catalog?.longInputThreshold ?? 272_000

    public static func canonical(_ model: String) -> String {
        let key = model.lowercased()
        if rates[key] != nil || key.utf8.count <= 11 { return key }
        // Strip a dated snapshot only if the suffix is a valid ISO calendar date.
        let end = key.suffix(11)
        guard end.first == "-", end.utf8.count == 11,
              end.utf8.enumerated().allSatisfy({ [0,5,8].contains($0.offset) ? $0.element == 45 : (48...57).contains($0.element) }),
              let year = Int(end.dropFirst().prefix(4)), year > 0,
              let month = Int(end.dropFirst(6).prefix(2)), let day = Int(end.suffix(2)),
              DateComponents(calendar:Calendar(identifier:.gregorian),year:year,month:month,day:day).isValidDate
        else { return key }
        return String(key.dropLast(11))
    }

    public static func usd(_ b: UsageBucket) -> Double? {
        guard let c = catalog, let rate = rates[canonical(b.model)] else { return nil }
        let multiplier: Double
        var prices: Price.Override?
        switch b.tier.lowercased() {
        case "default","standard","auto","": multiplier = 1
        case "priority","fast":
            guard !b.long || rate.priorityShortOnly != true else { return nil }
            if let p = rate.priorityPrices { prices = p; multiplier = 1 }
            else if let value = rate.priority { multiplier = value }
            else { return nil }
        case "flex":
            guard rate.flex else { return nil }
            multiplier = c.flexMultiplier
        case "batch":
            guard rate.batchNoCached != true || b.tokens.cached == 0 else { return nil }
            multiplier = c.batchMultiplier
        case "ultrafast":
            guard let value = rate.ultrafast else { return nil }
            multiplier = value
        default: return nil
        }
        let u = b.tokens
        let input = Double(u.ordinaryInput) * (prices?.input ?? rate.input)
            + Double(u.written) * (prices?.write ?? rate.write)
            + Double(u.cached) * (prices?.cached ?? rate.cached)
        let output = Double(u.output) * (prices?.output ?? rate.output)
        let long = b.long && rate.longAvailable
        return (input * (long ? c.longInputMultiplier : 1) + output * (long ? c.longOutputMultiplier : 1))
            * multiplier / Double(c.unit)
    }
}
