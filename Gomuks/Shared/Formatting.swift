import Foundation

extension Date {
	/// The time for today, the weekday for the last week and the date for anything older.
	var listDescription: String {
		let calendar = Calendar.current
		if calendar.isDateInToday(self) {
			return formatted(date: .omitted, time: .shortened)
		} else if calendar.isDateInYesterday(self) {
			return "Yesterday"
		} else if self > .now.addingTimeInterval(-6 * 24 * 60 * 60) {
			return formatted(.dateTime.weekday(.abbreviated))
		} else if calendar.isDate(self, equalTo: .now, toGranularity: .year) {
			return formatted(.dateTime.day().month(.abbreviated))
		}
		return formatted(date: .numeric, time: .omitted)
	}

	var timeDescription: String { formatted(date: .omitted, time: .shortened) }
	var fullDescription: String { formatted(date: .abbreviated, time: .standard) }
}

extension TimeInterval {
	var durationDescription: String {
		Duration.seconds(self).formatted(.time(pattern: self >= 3600 ? .hourMinuteSecond : .minuteSecond))
	}
}
