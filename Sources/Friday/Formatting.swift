import Foundation
import SwiftUI
import FridayCore

enum Format {
    static func bytes(_ value: UInt64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var size = Double(value)
        var unit = 0
        while size >= 1024, unit < units.count - 1 {
            size /= 1024
            unit += 1
        }
        return size >= 100 || unit == 0
            ? String(format: "%.0f %@", size, units[unit])
            : String(format: "%.1f %@", size, units[unit])
    }

    /// Very short byte form for tight spaces: "37G", "870M".
    static func compactBytes(_ value: UInt64) -> String {
        let units: [(UInt64, String)] = [
            (1_099_511_627_776, "T"), (1_073_741_824, "G"), (1_048_576, "M"), (1024, "K")
        ]
        for (scale, suffix) in units where value >= scale {
            let scaled = Double(value) / Double(scale)
            return scaled >= 10
                ? String(format: "%.0f%@", scaled, suffix)
                : String(format: "%.1f%@", scaled, suffix)
        }
        return "\(value)B"
    }

    static func rate(_ bytesPerSecond: Double) -> String {
        bytes(UInt64(max(bytesPerSecond, 0))) + "/s"
    }

    static func percent(_ fraction: Double) -> String {
        String(format: "%.0f%%", fraction * 100)
    }

    static func temperature(_ celsius: Double) -> String {
        String(format: "%.0f°", celsius)
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 3600, (total % 3600) / 60)
    }
}

extension ThermalStatus {
    var tint: Color {
        switch self {
        case .cool: return .green
        case .warm: return .yellow
        case .hot: return .orange
        case .critical: return .red
        }
    }
}

/// Green through red for any 0...1 load figure.
func loadTint(_ fraction: Double) -> Color {
    switch fraction {
    case ..<0.5: return .green
    case ..<0.75: return .yellow
    case ..<0.9: return .orange
    default: return .red
    }
}
