import Foundation

func quotaDateText(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = .current
    formatter.timeZone = .current
    formatter.dateFormat = "MM-dd HH:mm"
    return formatter.string(from: date)
}

func quotaMoneyText(_ value: Double?) -> String {
    value.map { String(format: "$%.2f", $0) } ?? "-"
}

func cursorIncludedUsageText(_ state: CursorLimitState) -> String {
    "Included: \(quotaMoneyText(state.includedSpendUSD)) / \(quotaMoneyText(state.limitUSD)) · Bonus: \(quotaMoneyText(state.bonusSpendUSD))"
}

func quotaResetText(_ date: Date, windowMinutes: Double? = nil, now: Date = Date()) -> String {
    let seconds = date.timeIntervalSince(now)
    let remaining: String
    if seconds <= 0 {
        remaining = "reset due"
    } else if let windowMinutes, windowMinutes > 0, windowMinutes <= 300 {
        let minutes = Int(seconds / 60)
        if minutes >= 60 {
            remaining = "\(minutes / 60)h \(minutes % 60)m left"
        } else {
            remaining = minutes > 0 ? "\(minutes)m left" : "<1m left"
        }
    } else {
        let days = Calendar.current.dateComponents(
            [.day], from: Calendar.current.startOfDay(for: now), to: Calendar.current.startOfDay(for: date)
        ).day ?? 0
        remaining = days <= 0 ? "today" : "\(days)d left"
    }
    return "\(quotaDateText(date)) (\(remaining))"
}

func codexLimitResetText(_ bucket: LimitBucket?, now: Date = Date()) -> String? {
    guard let timestamp = bucket?.resetAt else { return nil }
    return quotaResetText(Date(timeIntervalSince1970: timestamp), windowMinutes: bucket?.windowMinutes, now: now)
}

func claudeAPICostText(_ state: ClaudeAPICostState) -> String {
    guard let month = state.monthUSD else { return state.message ?? "" }
    var text = "API spend: \(quotaMoneyText(month)) this month · Today: \(quotaMoneyText(state.todayUSD))"
    if let top = state.topModels.first, top.usd > 0 {
        text += " · \(top.model.replacingOccurrences(of: "claude-", with: "")) \(quotaMoneyText(top.usd))"
    }
    return text + (state.isStale ? " (cached)" : "")
}
