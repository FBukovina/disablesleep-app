import Foundation

enum DetectedAgent: String, CaseIterable, Identifiable, Sendable, Hashable {
    case claudeCode = "claude_code"
    case antigravity = "agy"
    case cursor = "cursor"
    case devin = "devin"
    case grok = "grok"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .claudeCode:  return "Claude Code"
        case .antigravity: return "AGY"
        case .cursor:      return "Cursor"
        case .devin:       return "Devin"
        case .grok:        return "Grok"
        }
    }

    var shortBadgeLabel: String {
        switch self {
        case .claudeCode:  return "claude"
        case .antigravity: return "agy"
        case .cursor:      return "cursor"
        case .devin:       return "devin"
        case .grok:        return "grok"
        }
    }
}

enum WakeDuration: String, CaseIterable, Identifiable, Sendable {
    case indefinite = "indefinite"
    case minutes30 = "30m"
    case hour1 = "1h"
    case hours2 = "2h"
    case hours4 = "4h"
    case hours8 = "8h"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .indefinite: return "Until Turned Off"
        case .minutes30:  return "30 Minutes"
        case .hour1:      return "1 Hour"
        case .hours2:     return "2 Hours"
        case .hours4:     return "4 Hours"
        case .hours8:     return "8 Hours"
        }
    }

    var chipLabel: String {
        switch self {
        case .indefinite: return "∞"
        case .minutes30:  return "30m"
        case .hour1:      return "1h"
        case .hours2:     return "2h"
        case .hours4:     return "4h"
        case .hours8:     return "8h"
        }
    }

    var seconds: TimeInterval? {
        switch self {
        case .indefinite: return nil
        case .minutes30:  return 30 * 60
        case .hour1:      return 60 * 60
        case .hours2:     return 2 * 60 * 60
        case .hours4:     return 4 * 60 * 60
        case .hours8:     return 8 * 60 * 60
        }
    }
}

enum LowBatteryCutoff: Int, CaseIterable, Identifiable, Sendable {
    case off = 0
    case percent10 = 10
    case percent15 = 15
    case percent20 = 20

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .off:       return "Off"
        case .percent10: return "10%"
        case .percent15: return "15%"
        case .percent20: return "20%"
        }
    }
}

struct BatteryStatus: Equatable, Sendable {
    var hasBattery: Bool
    var percentage: Int
    var isOnACPower: Bool
    var isCharging: Bool
    var timeRemainingMinutes: Int?

    static let desktopDefault = BatteryStatus(
        hasBattery: false,
        percentage: 100,
        isOnACPower: true,
        isCharging: false,
        timeRemainingMinutes: nil
    )

    var symbolName: String {
        if !hasBattery {
            return "powerplug"
        }
        if isCharging || isOnACPower {
            return "battery.100percent.bolt"
        }
        switch percentage {
        case 85...100: return "battery.100percent"
        case 60..<85:  return "battery.75percent"
        case 35..<60:  return "battery.50percent"
        case 15..<35:  return "battery.25percent"
        default:       return "battery.0percent"
        }
    }

    var summaryText: String {
        if !hasBattery {
            return "AC Power"
        }
        let source: String
        if isCharging {
            source = "Charging"
        } else if isOnACPower {
            source = "AC Power"
        } else if let mins = timeRemainingMinutes, mins > 0 {
            let h = mins / 60
            let m = mins % 60
            source = h > 0 ? "\(h)h \(m)m left" : "\(m)m left"
        } else {
            source = "Battery"
        }
        return "\(percentage)% · \(source)"
    }
}

enum TimeFormatter {
    static func formatCountdown(_ totalSeconds: Int) -> String {
        let clamped = max(0, totalSeconds)
        let hours = clamped / 3600
        let minutes = (clamped % 3600) / 60
        let seconds = clamped % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        } else {
            return String(format: "%02d:%02d", minutes, seconds)
        }
    }

    static func formatCompactMenuBar(_ totalSeconds: Int) -> String {
        let clamped = max(0, totalSeconds)
        let hours = clamped / 3600
        let minutes = (clamped % 3600) / 60
        let seconds = clamped % 60
        if hours > 0 {
            return String(format: "%dh%02dm", hours, minutes)
        } else if minutes > 0 {
            return String(format: "%dm", minutes)
        } else {
            return String(format: "%ds", seconds)
        }
    }
}
