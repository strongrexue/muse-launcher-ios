import Foundation
import SwiftUI

/// One account's quota snapshot, parsed from the muse.ai Settings → Usage
/// page's visible text. There is no public usage JSON API, so the page text
/// is the only source (see UsageQuotaProbe). Any field that could not be
/// read is nil; the UI shows a placeholder for it and never guesses a
/// number. Port of the friend's Windows UsageQuota.cs (UsageQuotaSnapshot).
struct UsageQuotaSnapshot {
    /// Weekly (plan/base) used percent, 0...100.
    var weeklyUsedPct: Double?
    /// Permanent top-up (additional tokens, never expire) used percent.
    var topupUsedPct: Double?
    /// The page's own remaining-top-up wording, e.g. "1B tokens left" /
    /// "剩余 30B tokens". Shown in the detail text only.
    var topupLeftLabel: String?
    /// Plan name as written on the page, e.g. Free / Power / Maximum.
    var plan: String?
    var fetchedAt: Date

    /// The single-bar display (Muse Switcher rule): the bar shows the
    /// base (weekly/plan) used %; only when base is full (>= 99%) it
    /// flips to the extra (top-up) used %. Returns nil when there is no
    /// usable percent at all (the sheet then shows "额度未知").
    var barDisplay: (pct: Int, label: String)? {
        if let weekly = weeklyUsedPct {
            let base = Int(weekly.rounded())
            if Double(base) >= UsageQuota.baseFullThreshold {
                if let topup = topupUsedPct {
                    let extra = Int(topup.rounded())
                    return (pct: extra, label: "基础已满 · 额外 \(extra)%")
                }
                return (pct: 100, label: "基础已满")
            }
            return (pct: base, label: "基础 \(base)%")
        }
        if let topup = topupUsedPct {
            let extra = Int(topup.rounded())
            return (pct: extra, label: "额外 \(extra)%")
        }
        if let plan,
           plan.range(of: "无限", options: .caseInsensitive) != nil
            || plan.range(of: "unlimited", options: .caseInsensitive) != nil {
            return (pct: 0, label: "无限额度")
        }
        return nil
    }

    /// The never-resetting allowance (top-up / unlimited plan), shown next
    /// to the weekly bar so the "no weekly reset" quota is visible instead
    /// of only the base progress bar. nil when there is nothing to show.
    /// Matches the official Settings → Usage wording, shortened for the
    /// narrow drawer: "X%（剩Y亿）"; "已用" is omitted because the 周/永
    /// tag plus a progress bar already make it clear this is usage.
    var extraQuotaLabel: String? {
        if let plan,
           plan.range(of: "无限", options: .caseInsensitive) != nil
            || plan.range(of: "unlimited", options: .caseInsensitive) != nil {
            return "总额度不限"
        }
        let used = topupUsedPct.map { "\(Int($0.rounded()))%" }
        let left = topupLeftLabel.flatMap { UsageQuota.normalizedTopUpAmount($0) }
            .map { "剩\($0)亿" }
        switch (used, left) {
        case let (u?, l?): return "\(u)（\(l)）"
        case let (u?, nil): return u
        case let (nil, l?): return l
        default: return nil
        }
    }
}

/// Progress-bar color band: unknown (no data) / normal (blue) /
/// warn >= 80% (orange) / danger >= 95% (red).
enum UsageBand {
    case unknown, normal, warn, danger
}

/// Pure quota parsing. Port of the friend's Windows UsageQuota.cs.
/// Parsing prefers the measured Usage section (Usage/用量起, Language/语言止;
/// the "Additional tokens/额外令牌" line divides weekly from top-up), and
/// only falls back to near-label matching when there is no section.
enum UsageQuota {
    static let refreshInterval: TimeInterval = 30 * 60
    static let failureRetryInterval: TimeInterval = 3 * 60
    static let warnThreshold = 80.0
    static let dangerThreshold = 95.0
    /// Base quota counts as full at this used percent. Muse Switcher's
    /// mobile single-bar rule flips to the extra bar here.
    static let baseFullThreshold = 99.0

    /// Bar color for a used percent: blue normal, orange >= 80% warn,
    /// red >= 95% danger.
    static func color(for pct: Int) -> Color {
        if pct >= Int(dangerThreshold) { return .red }
        if pct >= Int(warnThreshold) { return .orange }
        return .blue
    }

    private static let weeklyKeywords = [
        "weekly usage allowance", "weekly limit", "weekly usage", "weekly allowance",
        "weekly quota", "weekly",
        "每周额度", "每周用量", "每周限额", "每週額度", "每週用量", "每週限額",
        "周额度", "周用量", "周限额", "每周上限", "每週上限", "周上限", "本周额度", "本周用量", "本週額度", "本週用量",
        "本周", "本週", "每周", "每週",
    ]

    /// Generic allowance is only a fallback: additional/extra allowance is
    /// top-up, and must not be claimed as the weekly quota.
    private static let genericAllowanceKeywords = ["usage allowance", "allowance", "使用额度", "使用額度"]

    private static let resetKeywords = ["resets", "reset", "重置", "重設"]

    private static let topupKeywords = [
        "additional tokens", "extra tokens", "bonus tokens", "additional allowance",
        "extra allowance", "bonus allowance", "additional quota", "extra quota",
        "additional credits", "extra credits", "bonus credits", "remaining credits",
        "credit balance", "credits balance", "token balance", "tokens balance",
        "top-up", "topup", "top up",
        "额外额度", "额外令牌", "額外額度", "額外令牌", "附加额度", "附加令牌",
        "加购额度", "加購額度", "永久额度", "永久額度", "永久 tokens",
        "额外 tokens", "額外 tokens", "附加 tokens", "额外", "附加", "加购",
    ]

    private static let planLabelKeywords = [
        "current plan", "your plan", "subscription plan", "当前套餐", "目前套餐",
        "当前计划", "目前計劃", "订阅套餐", "訂閱套餐", "套餐", "plan",
    ]

    private static let knownPlans = ["Free", "Power", "Maximum"]

    // "已用 37%" / "37% used" — both word orders are recognised; a bare
    // percent is the last resort.
    private static let percentAfterWord = makeRegex(#"(?:used|usage|已用|使用率|使用)\s*[:：]?\s*(\d{1,3}(?:\.\d+)?)\s*%"#, caseInsensitive: true)
    private static let percentBeforeWord = makeRegex(#"(\d{1,3}(?:\.\d+)?)\s*%\s*(?:used|usage|已用|使用率|使用)"#, caseInsensitive: true)
    private static let remainingPercentAfterWord = makeRegex(#"(?:remaining|left|剩余|剩餘|还剩|還剩)\s*[:：]?\s*(\d{1,3}(?:\.\d+)?)\s*%"#, caseInsensitive: true)
    private static let remainingPercentBeforeWord = makeRegex(#"(\d{1,3}(?:\.\d+)?)\s*%\s*(?:remaining|left|剩余|剩餘|还剩|還剩)"#, caseInsensitive: true)
    private static let barePercent = makeRegex(#"(\d{1,3}(?:\.\d+)?)\s*%"#)
    private static let topupLeftParen = makeRegex(#"[\(（]\s*([^()（）]{0,60}?(?:(?:tokens?|credits?)\s*(?:left|remaining)|remaining\s*(?:tokens?|credits?)|剩余|剩餘|还剩|還剩)[^()（）]{0,60}?)\s*[\)）]"#, caseInsensitive: true)
    private static let topupLeftBare = makeRegex(#"(\d[\d,.]*\s*[BMK]?\s*(?:tokens?|credits?)\s*(?:left|remaining)|remaining\s*\d[\d,.]*\s*[BMK]?\s*(?:tokens?|credits?)|(?:剩余|剩餘|还剩|還剩)\s*\d[\d,.]*\s*[BMK]?(?:\s*(?:tokens?|credits?))?)"#, caseInsensitive: true)
    private static let usageSectionStart = makeRegex(#"^(?:Usage|用量|使用量)\s*[:：]?$"#, caseInsensitive: true)
    private static let usageSectionEnd = makeRegex(#"^(?:Language|语言|語言)(?:\s*[:：].*)?$"#, caseInsensitive: true)
    private static let additionalTokensDivider = makeRegex(#"^(?:Additional tokens|额外令牌|額外令牌)\s*[:：]?$"#, caseInsensitive: true)
    private static let englishPlanLine = makeRegex(#"^([A-Za-z][A-Za-z0-9_-]*)\s+plan$"#, caseInsensitive: true)
    private static let chinesePlanLine = makeRegex(#"^(.{1,12}?)(?:计划|計劃)$"#)
    // credits / 剩余 tokens only count as a label at the start of a line,
    // so the "(1B tokens left)" inside the weekly line is not mistaken for
    // the top-up label and does not steal the weekly percent.
    private static let topupFallbackLabel = makeRegex(#"^\s*(?:credits?|剩余\s*tokens?|剩餘\s*tokens?|还剩\s*tokens?|還剩\s*tokens?)(?:\s|:|：|$)"#, caseInsensitive: true)
    private static let compactAmountNumber = makeRegex(#"(\d[\d,.]*)\s*([BMK])?"#, caseInsensitive: true)

    /// Normalize a remaining-top-up label to a plain number of 亿 (10^8)
    /// tokens, matching the official Chinese usage page. "30B" → "300",
    /// "剩余 308 亿个词元" → "308", "1B tokens left" → "10".
    static func normalizedTopUpAmount(_ label: String) -> String? {
        guard let match = firstMatch(compactAmountNumber, in: label),
              let number = group(match, 1, in: label),
              let value = Double(number.replacingOccurrences(of: ",", with: "")) else { return nil }
        let unit = group(match, 2, in: label)?.uppercased() ?? ""
        let yi: Double
        switch unit {
        case "B": yi = value * 10          // 1B = 10亿
        case "M": yi = value / 10          // 1M = 100万 = 0.1亿
        case "K": yi = value / 100_000     // 1K = 1000 = 0.001亿
        default:  yi = value               // 页面原本就是「亿」
        }
        guard yi.isFinite, yi >= 0 else { return nil }
        if yi == yi.rounded() { return String(Int(yi)) }
        return String(format: "%.1f", yi)
    }

    private static func makeRegex(_ pattern: String, caseInsensitive: Bool = false) -> NSRegularExpression {
        let options: NSRegularExpression.Options = caseInsensitive ? .caseInsensitive : []
        // The patterns are compile-time constants copied from the working
        // reference parser; (?!) never matches, so a typo degrades to
        // "no data" instead of a crash.
        return (try? NSRegularExpression(pattern: pattern, options: options))
            ?? (try! NSRegularExpression(pattern: "(?!)", options: []))
    }

    private static func firstMatch(_ regex: NSRegularExpression, in text: String) -> NSTextCheckingResult? {
        let range = NSRange(text.startIndex..., in: text)
        return regex.firstMatch(in: text, options: [], range: range)
    }

    private static func group(_ match: NSTextCheckingResult, _ index: Int, in text: String) -> String? {
        guard index < match.numberOfRanges else { return nil }
        let nsRange = match.range(at: index)
        guard nsRange.location != NSNotFound, let range = Range(nsRange, in: text) else { return nil }
        return String(text[range])
    }

    private static func matches(_ regex: NSRegularExpression, in text: String) -> Bool {
        firstMatch(regex, in: text) != nil
    }

    private static func containsKeyword(_ line: String, _ keywords: [String]) -> Bool {
        keywords.contains { line.range(of: $0, options: .caseInsensitive) != nil }
    }

    private static func contains(_ line: String, _ word: String) -> Bool {
        line.range(of: word, options: .caseInsensitive) != nil
    }

    static func clampPercent(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(100, max(0, value))
    }

    static func bandOf(_ usedPct: Double?) -> UsageBand {
        guard let pct = usedPct else { return .unknown }
        if pct >= dangerThreshold { return .danger }
        if pct >= warnThreshold { return .warn }
        return .normal
    }

    /// Parse a quota snapshot from the Usage page's visible text. Returns
    /// nil when weekly, top-up and plan were all unrecognised.
    static func tryParsePageText(_ text: String?, fetchedAt: Date) -> UsageQuotaSnapshot? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let lines = text
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return nil }

        if let snapshot = tryParseUsageSection(lines, fetchedAt: fetchedAt) { return snapshot }

        let (weekly, _) = findWeeklyPercent(lines)
        var (topup, topupLine) = findPercentNearLabel(lines, keywords: topupKeywords, skipLine: { line in
            containsKeyword(line, weeklyKeywords)
                && !contains(line, "additional") && !contains(line, "extra") && !contains(line, "bonus")
                && !line.contains("额外") && !line.contains("附加") && !line.contains("永久")
        })
        if topup == nil {
            (topup, topupLine) = findPercentNearMatchingLabel(lines, label: topupFallbackLabel)
        }
        let left = topup != nil && topupLine >= 0 ? findTopupLeftLabel(lines, labelLine: topupLine) : nil
        let plan = findPlan(lines)
        guard weekly != nil || topup != nil || plan != nil else { return nil }
        return UsageQuotaSnapshot(weeklyUsedPct: weekly, topupUsedPct: topup, topupLeftLabel: left, plan: plan, fetchedAt: fetchedAt)
    }

    /// Measured Settings > General section parse: Usage/用量起, Language/语言止;
    /// the Additional tokens/额外令牌 line divides weekly (before it) from
    /// top-up (after it). When the section exists it wins, so percents from
    /// below Language or outside the dialog cannot leak in.
    private static func tryParseUsageSection(_ lines: [String], fetchedAt: Date) -> UsageQuotaSnapshot? {
        guard let start = lines.firstIndex(where: { matches(usageSectionStart, in: $0) }) else { return nil }
        var end = lines.count
        for i in (start + 1)..<lines.count where matches(usageSectionEnd, in: lines[i]) {
            end = i
            break
        }
        let section = Array(lines[start..<end])
        let divider = section.firstIndex(where: { matches(additionalTokensDivider, in: $0) }) ?? -1

        var weekly: Double?
        var topup: Double?
        for i in section.indices {
            guard let pct = extractUsedPercent(section[i]) else { continue }
            if divider < 0 || i < divider {
                if weekly == nil { weekly = pct }
            } else if i > divider {
                if topup == nil { topup = pct }
            }
            if weekly != nil && (divider < 0 || topup != nil) { break }
        }
        if weekly == nil { (weekly, _) = findWeeklyPercent(section) }
        var topupLine = divider >= 0 ? start + divider : -1
        if topup == nil {
            let (found, line) = findPercentNearLabel(section, keywords: topupKeywords)
            topup = found
            if topup != nil { topupLine = start + line }
        }
        if topup == nil {
            let (found, line) = findPercentNearMatchingLabel(section, label: topupFallbackLabel)
            topup = found
            if topup != nil { topupLine = start + line }
        }
        let left = topup != nil && topupLine >= 0 ? findTopupLeftLabel(lines, labelLine: topupLine) : nil
        let plan = findSectionPlan(section) ?? findPlan(lines)
        guard weekly != nil || topup != nil || plan != nil else { return nil }
        return UsageQuotaSnapshot(weeklyUsedPct: weekly, topupUsedPct: topup, topupLeftLabel: left, plan: plan, fetchedAt: fetchedAt)
    }

    private static func extractUsedPercent(_ line: String) -> Double? {
        for regex in [percentAfterWord, percentBeforeWord] {
            guard let match = firstMatch(regex, in: line),
                  let raw = group(match, 1, in: line),
                  let value = Double(raw) else { continue }
            return clampPercent(value)
        }
        return nil
    }

    private static func findSectionPlan(_ section: [String]) -> String? {
        for line in section {
            if let match = firstMatch(englishPlanLine, in: line),
               let name = group(match, 1, in: line),
               !["Current", "Your", "Subscription"].contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                return name
            }
            if let match = firstMatch(chinesePlanLine, in: line),
               let name = group(match, 1, in: line)?.trimmingCharacters(in: .whitespaces),
               !["当前", "目前", "订阅", "訂閱"].contains(name) {
                return name
            }
        }
        return nil
    }

    private static func findWeeklyPercent(_ lines: [String]) -> (Double?, Int) {
        let (specific, line) = findPercentNearLabel(lines, keywords: weeklyKeywords, skipLine: { line in
            containsKeyword(line, topupKeywords) && !containsKeyword(line, weeklyKeywords)
        })
        if specific != nil { return (specific, line) }

        let (generic, genericLine) = findPercentNearLabel(lines, keywords: genericAllowanceKeywords, skipLine: { line in
            containsKeyword(line, topupKeywords)
        })
        if generic != nil { return (generic, genericLine) }

        // With no weekly label, the percent near a reset/resets/重置 line is
        // usually the weekly quota; still require the reset context so a
        // bare percent on an ordinary chat page is not misreported.
        for i in lines.indices {
            guard containsKeyword(lines[i], resetKeywords) else { continue }
            for j in max(0, i - 2)..<min(lines.count, i + 3) {
                if containsKeyword(lines[j], topupKeywords) { continue }
                if j > 0 && containsKeyword(lines[j - 1], topupKeywords) { continue }
                if let pct = extractPercent(lines[j]) { return (pct, j) }
            }
        }
        return (nil, -1)
    }

    private static func findPercentNearMatchingLabel(_ lines: [String], label: NSRegularExpression) -> (Double?, Int) {
        for i in lines.indices {
            guard matches(label, in: lines[i]) else { continue }
            if containsKeyword(lines[i], weeklyKeywords) { continue }
            for j in i..<min(lines.count, i + 3) {
                if let pct = extractPercent(lines[j]) { return (pct, i) }
            }
        }
        return (nil, -1)
    }

    /// Find the first percent on a label line and the 2 lines after it.
    /// Returns the percent and the label line index (-1 when not found).
    private static func findPercentNearLabel(_ lines: [String], keywords: [String], skipLine: ((String) -> Bool)? = nil) -> (Double?, Int) {
        for i in lines.indices {
            if skipLine?(lines[i]) == true { continue }
            guard containsKeyword(lines[i], keywords) else { continue }
            for j in i..<min(lines.count, i + 3) {
                if let pct = extractPercent(lines[j]) { return (pct, i) }
            }
        }
        return (nil, -1)
    }

    private static func extractPercent(_ line: String) -> Double? {
        for regex in [percentAfterWord, percentBeforeWord] {
            guard let match = firstMatch(regex, in: line),
                  let raw = group(match, 1, in: line),
                  let value = Double(raw) else { continue }
            return clampPercent(value)
        }
        // "剩余 88%" / "88% remaining" is a remaining ratio; the UI shows
        // the used ratio, so convert it.
        for regex in [remainingPercentAfterWord, remainingPercentBeforeWord] {
            guard let match = firstMatch(regex, in: line),
                  let raw = group(match, 1, in: line),
                  let remaining = Double(raw) else { continue }
            return clampPercent(100 - clampPercent(remaining))
        }
        if let match = firstMatch(barePercent, in: line),
           let raw = group(match, 1, in: line),
           let value = Double(raw) {
            return clampPercent(value)
        }
        return nil
    }

    private static func findTopupLeftLabel(_ lines: [String], labelLine: Int) -> String? {
        for j in labelLine..<min(lines.count, labelLine + 3) {
            if let match = firstMatch(topupLeftParen, in: lines[j]),
               let label = group(match, 1, in: lines[j])?.trimmingCharacters(in: .whitespaces) {
                return label
            }
            if let match = firstMatch(topupLeftBare, in: lines[j]),
               let label = group(match, 1, in: lines[j])?.trimmingCharacters(in: .whitespaces) {
                return label
            }
        }
        return nil
    }

    private static func findPlan(_ lines: [String]) -> String? {
        for i in lines.indices {
            guard containsKeyword(lines[i], planLabelKeywords) else { continue }
            if let sameLine = knownPlans.first(where: { contains(lines[i], $0) }) { return sameLine }
            if i + 1 < lines.count, let next = matchKnownPlan(lines[i + 1]) { return next }
        }
        for line in lines {
            if let standalone = matchKnownPlan(line) { return standalone }
        }
        return nil
    }

    private static func matchKnownPlan(_ line: String) -> String? {
        knownPlans.first { $0.caseInsensitiveCompare(line) == .orderedSame }
    }
}
