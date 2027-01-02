import Foundation

enum RecordingTime {
    static func format(_ seconds: Double) -> String {
        let total = Int(max(0, seconds).rounded(.up))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
