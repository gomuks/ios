import Foundation

public struct GeoLocation: Sendable, Hashable {
	public let latitude: Double
	public let longitude: Double

	public init(latitude: Double, longitude: Double) {
		self.latitude = latitude
		self.longitude = longitude
	}

	public init?(uri: String?) {
		guard let uri, uri.hasPrefix("geo:") else {
			return nil
		}
		let coordinates = uri.dropFirst("geo:".count).prefix { $0 != ";" }.split(separator: ",").map { Double($0) }
		guard coordinates.count >= 2, let latitude = coordinates[0], let longitude = coordinates[1],
			abs(latitude) <= 90, abs(longitude) <= 180
		else {
			return nil
		}
		self.init(latitude: latitude, longitude: longitude)
	}

	public var uri: String {
		let style = FloatingPointFormatStyle<Double>(locale: Locale(identifier: "en_US_POSIX"))
			.precision(.fractionLength(0...6)).grouping(.never)
		return "geo:\(latitude.formatted(style)),\(longitude.formatted(style))"
	}
}
