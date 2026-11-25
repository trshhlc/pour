import Foundation

enum PourDate {
    static func full(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated).year().hour().minute().second()
            .locale(Locale(identifier: "ru_RU")))
    }

    static func compact(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.twoDigits).hour().minute()
            .locale(Locale(identifier: "ru_RU")))
    }
}
