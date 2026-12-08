import SwiftUI

enum OperationState {
    case idle, running, succeeded, failed, cancelled

    var title: String {
        switch self {
        case .idle: return ""
        case .running: return "Выполняется…"
        case .succeeded: return "Готово"
        case .failed: return "Не завершено — подробности в журнале"
        case .cancelled: return "Остановлено — подробности в журнале"
        }
    }

    var symbol: String {
        switch self {
        case .succeeded: return "checkmark.circle"
        case .failed: return "exclamationmark.circle"
        case .cancelled: return "stop.circle"
        case .idle, .running: return "clock"
        }
    }

    var color: Color {
        switch self {
        case .succeeded: return PourColor.green.color
        case .failed: return PourColor.orange.color
        case .idle, .running, .cancelled: return PourStyle.secondary
        }
    }
}
