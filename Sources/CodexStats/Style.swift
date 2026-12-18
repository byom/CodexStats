import SwiftUI
import StatsCore

extension Color {
    init(_ rgb: Int) {
        self.init(.sRGB,red:Double((rgb>>16)&255)/255,green:Double((rgb>>8)&255)/255,blue:Double(rgb&255)/255)
    }
    static func adaptive(_ light: Int, _ dark: Int) -> Color {
        Color(nsColor:NSColor(name:nil) { appearance in
            let n = appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed:CGFloat((n>>16)&255)/255,green:CGFloat((n>>8)&255)/255,blue:CGFloat(n&255)/255,alpha:1)
        })
    }
    static let canvas = adaptive(0xF7F8FB,0x15161B)
    static let panel = adaptive(0xFFFFFF,0x202127)
    static let sidebar = adaptive(0xEFF1F6,0x1B1C21)
    static let rule = adaptive(0xE5E8EF,0x34363F)
    static let ink = adaptive(0x202333,0xF7F8FB)
    static let muted = adaptive(0x636B80,0xA9AFC0)
    static let faint = adaptive(0x798198,0x969CAF)
    static let accent = adaptive(0x485EE8,0x8B99FF)
    static let accentWash = adaptive(0xE6EBFF,0x333B64)
    static let teal = adaptive(0x119C90,0x42C7B4)
    static let amber = adaptive(0xC27713,0xFFC270)
    static let orangeBar = adaptive(0xF8A442,0xFFB559)
    static let violet = adaptive(0x8864D9,0xB497FE)
    static let subtle = adaptive(0xF3F5FA,0x2A2C33)
    static let good = adaptive(0x168869,0x43D2AB)
    static let category: [Color] = [.accent,.teal,.orangeBar,.violet,adaptive(0xEC7593,0xFA89A5),adaptive(0x489EDA,0x6CBEEF)]
}

extension Metric {
    var tint: Color { switch self { case .duration: return .accent; case .tokens: return .teal; case .cost: return .amber } }
    var figure: String { switch self { case .duration: return "clock"; case .tokens: return "square.stack.3d.up"; case .cost: return "dollarsign.circle" } }
    var heading: String { switch self { case .duration: return "执行耗时"; case .tokens: return "Token 用量"; case .cost: return "API 估算" } }
    func label(_ m: Metrics) -> String {
        switch self {
        case .duration: return Fmt.time(m)
        case .tokens: return Fmt.tokens(m)
        case .cost: return Fmt.money(m)
        }
    }
    func tick(_ v: Double) -> String {
        switch self {
        case .duration: return Fmt.shortSpan(v)
        case .tokens: return Fmt.shortNumber(v,precision:1)
        case .cost: return "$" + Fmt.shortNumber(v,precision:v < 0.01 ? 4 : v < 1 ? 3 : 2)
        }
    }
}

enum Fmt {
    private static let locale = Locale(identifier:"en_US_POSIX")
    private static let integer: NumberFormatter = {
        let f = NumberFormatter(); f.locale = Locale(identifier:"en_US"); f.numberStyle = .decimal; f.usesGroupingSeparator = true; f.groupingSeparator = ","; f.groupingSize = 3; f.maximumFractionDigits = 0; return f
    }()
    private static let currency: NumberFormatter = {
        let f = NumberFormatter(); f.locale = Locale(identifier:"en_US"); f.numberStyle = .decimal; f.usesGroupingSeparator = true; f.groupingSeparator = ","; f.groupingSize = 3; f.minimumFractionDigits = 2; f.maximumFractionDigits = 2; return f
    }()
    static func comma(_ n: Int64) -> String { integer.string(from:NSNumber(value:n)) ?? String(n) }
    static func span(_ seconds: Double, precise: Bool = false) -> String {
        let s = max(0,Int(seconds.rounded()))
        if seconds > 0 && seconds < 1 { return "<1 秒" }
        if s >= 3600 { return "\(s/3600)时 \(s%3600/60)分" + (precise ? " \(s%60)秒" : "") }
        if s >= 60 { return "\(s/60)分 \(s%60)秒" }
        return "\(s)秒"
    }
    static func shortSpan(_ seconds: Double) -> String {
        guard seconds >= 1 else { return seconds > 0 ? "<1s" : "0" }
        if seconds >= 3600 { return decimal(seconds/3600,digits:2)+"h" }
        if seconds >= 60 { return decimal(seconds/60,digits:2)+"m" }
        return decimal(seconds,digits:1)+"s"
    }
    static func time(_ m: Metrics) -> String { m.timed == 0 ? "—" : span(Double(m.milliseconds)/1000) }
    static func ms(_ v: Int64?) -> String {
        guard let v else { return "—" }
        if v < 1000 { return "\(v) ms" }
        if v < 60000 { return decimal(Double(v)/1000,digits:2) + " 秒" }
        return span(Double(v)/1000,precise:true)
    }
    static func percent(_ value: Double, digits: Int = 1) -> String { decimal(value*100,digits:digits)+"%" }
    static func decimal(_ value: Double, digits: Int = 2) -> String {
        var s = String(format:"%.*f",locale:locale,digits,value)
        if s.contains(".") {
            while s.last == "0" { s.removeLast() }
            if s.last == "." { s.removeLast() }
        }
        return s
    }
    static func shortNumber(_ d: Double, precision: Int = 2) -> String {
        if abs(d) >= 100_000_000 {
            return decimal((d / 1_000_000).rounded()/100,digits:2) + "亿"
        }
        for (limit,unit) in [(1e6,"M"),(1e3,"K")] where abs(d) >= limit {
            if limit == 1e6, (abs(d)/limit + 0.5 / pow(10,Double(precision))) >= 100 {
                return d < 0 ? ">-1亿" : "<1亿"
            }
            return decimal(d/limit,digits:precision)+unit
        }
        return decimal(d,digits:precision)
    }
    /// Keep threshold decisions in integer space, including exact half-million ties.
    static func short(_ n: Int64, precision: Int = 2) -> String {
        guard n.magnitude >= 100_000_000 else { return shortNumber(Double(n),precision:precision) }
        let million = (n.magnitude + 500_000) / 1_000_000
        let fraction = million % 100
        var text = (n < 0 ? "-" : "") + String(million / 100)
        if fraction != 0 {
            text += "." + (fraction < 10 ? "0" : "") + String(fraction % 10 == 0 ? fraction / 10 : fraction)
        }
        return text + "亿"
    }
    static func count(_ n: Int64) -> String { n.magnitude >= 100_000_000 ? short(n) : comma(n) }
    static func tokenHint(_ m: Metrics) -> String {
        m.measured == 0 ? "未记录 Token" : comma(m.tokens.total) + " Token"
    }
    static func tokens(_ m: Metrics) -> String { m.measured == 0 ? "—" : short(m.tokens.total) }
    static func cash(_ d: Double) -> String {
        if abs(d) >= 1e8 { return "$" + shortNumber(d) }
        if d > 0 && d < 0.005 { return "<$0.01" }
        return "$" + (currency.string(from:NSNumber(value:d)) ?? String(format:"%.2f",d))
    }
    static func money(_ m: Metrics) -> String {
        guard let value = m.cost else { return "—" }
        return cash(value) + (m.missingPrice ? "*" : "")
    }
    static func preciseCash(_ d: Double) -> String {
        "$" + (abs(d) >= 1e8 ? shortNumber(d) : decimal(d,digits:6))
    }
    static func priceHint(_ m: Metrics) -> String {
        var msg = "按公开 API 价格估算，实际费用以账单为准。"
        if m.missingPrice {
            msg += m.unpriced > 0 ? "\n有 \(comma(m.unpriced)) Token 未计价，覆盖率 \(percent(m.tokenCoverage))。" : "\n存在缺少价格且日志总数为零的记录。"
        }
        if m.measured < m.turns { msg += "\n另有 \(m.turns-m.measured) 轮缺少用量记录。" }
        return msg
    }
    static func timeHint(_ m: Metrics) -> String {
        "\(m.timed) / \(m.turns) 轮有耗时记录，包含 \(m.estimatedTimes) 轮按起止时间推算。\n只累加已结束的轮次，排除轮间空闲，并行轮次分别计时。"
    }
    private static var dates: [String:DateFormatter] = [:]
    static func date(_ d: Date, _ pattern: String = "MM/dd HH:mm") -> String {
        if let f = dates[pattern] { return f.string(from:d) }
        let f = DateFormatter(); f.locale = Locale(identifier:"zh_CN"); f.timeZone = .autoupdatingCurrent; f.dateFormat = pattern
        dates[pattern] = f; return f.string(from:d)
    }
    static func range(_ days: Days) -> String {
        if days.count == 1 { return date(days.start,"yyyy年M月d日 EEEE") }
        let across = !days.calendar.isDate(days.start,equalTo:days.last,toGranularity:.year)
        return date(days.start,"yyyy年M月d日") + " – " + date(days.last,across ? "yyyy年M月d日" : "M月d日")
    }
}

struct Panel<Content: View>: View {
    var inset: CGFloat = 20
    @ViewBuilder var content: () -> Content
    var body: some View {
        content().padding(inset).background(Color.panel,in:RoundedRectangle(cornerRadius:16,style:.continuous))
            .overlay(RoundedRectangle(cornerRadius:16,style:.continuous).strokeBorder(Color.rule,lineWidth:0.9))
    }
}

struct Hairline: View {
    var vertical = false
    var body: some View {
        if vertical { Color.rule.frame(width:1) } else { Color.rule.frame(height:1) }
    }
}

struct Glyph: View {
    let name: String
    var color: Color = .accent
    var size: CGFloat = 30
    var body: some View {
        Image(systemName:name).font(.system(size:size*0.49,weight:.medium))
            .foregroundStyle(color).frame(width:size,height:size)
            .background(color.opacity(0.10),in:RoundedRectangle(cornerRadius:size*0.30))
            .accessibilityHidden(true)
    }
}

struct Pill: View {
    var text: String
    var tint: Color = .muted
    var body: some View {
        Text(text).font(.system(size:11,weight:.medium)).lineLimit(1).padding(.horizontal,7).padding(.vertical,3)
            .foregroundStyle(tint).background(tint.opacity(0.10),in:RoundedRectangle(cornerRadius:5))
    }
}

struct ControlStyle: ButtonStyle {
    var selected = false
    var compact = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size:compact ? 12 : 13,weight:.medium))
            .padding(.horizontal,compact ? 9 : 12).frame(height:compact ? 28 : 34)
            .foregroundStyle(selected ? Color.accent : .ink)
            .background(selected ? Color.accentWash : Color.panel,in:RoundedRectangle(cornerRadius:9))
            .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(selected ? Color.accent.opacity(0.25) : .rule))
            .opacity(configuration.isPressed ? 0.65 : 1)
            .contentShape(Rectangle())
    }
}

struct HoverRow: ViewModifier {
    @State private var hovered = false
    var selected = false
    func body(content: Content) -> some View {
        content.background(selected ? Color.accent.opacity(0.07) : hovered ? Color.accent.opacity(0.055) : .clear)
            .contentShape(Rectangle()).onHover { hovered = $0 }
    }
}

struct MiniBar: View {
    var fraction: Double
    var tint: Color = .accent
    var height: Double = 5
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment:.leading) {
                Capsule().fill(tint.opacity(0.12))
                Capsule().fill(tint).frame(width:fraction <= 0 ? 0 : max(height,geo.size.width*min(fraction,1)))
            }
        }.frame(height:height).accessibilityHidden(true)
    }
}

struct SectionHeading: View {
    let title: String
    var hint: String?
    var body: some View {
        HStack(spacing:6) {
            Text(title).font(.system(size:16,weight:.semibold)).foregroundStyle(Color.ink)
            if let hint {
                Image(systemName:"info.circle").font(.system(size:12)).foregroundStyle(Color.faint).help(hint)
            }
        }
    }
}

extension View {
    func smallText(_ c: Color = .muted) -> some View { font(.system(size:12)).foregroundStyle(c) }
    func numeric(_ size: Double = 13, weight: Font.Weight = .medium) -> some View {
        font(.system(size:size,weight:weight).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.76)
    }
}
