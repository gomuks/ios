import Foundation

public struct GIF: Sendable, Hashable, Identifiable {
	public let id: String
	public let filename: String
	public let title: String
	/// The media ID on a server that proxies the provider.
	public let uri: ContentURI
	public let url: URL
	public let width: Int
	public let height: Int
	public let byteCount: Int

	public var messageContent: JSONValue {
		[
			"msgtype": "m.image", "body": .string(filename), "filename": .string(filename), "url": .string(uri.string),
			"info": [
				"mimetype": "image/webp", "size": .int(Int64(byteCount)), "w": .int(Int64(width)),
				"h": .int(Int64(height)), "is_animated": true,
			],
		]
	}
}

/// GIF services, using the same API keys as gomuks web.
public enum GIFProvider: String, CaseIterable, Sendable {
	case giphy, tenor, klipy

	public var name: String { rawValue.capitalized }

	private static let session: URLSession = {
		let configuration = URLSessionConfiguration.ephemeral
		configuration.httpShouldSetCookies = false
		configuration.timeoutIntervalForRequest = 20
		configuration.httpAdditionalHeaders = browserHeaders
		return URLSession(configuration: configuration)
	}()

	/// The requests should look the same as the ones made by gomuks web in Safari. The system version in the
	/// user agent is frozen in the real one too.
	private static let browserHeaders = {
		let version = ProcessInfo.processInfo.operatingSystemVersion
		return [
			"User-Agent": """
				Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) \
				Version/\(version.majorVersion).\(version.minorVersion) Mobile/15E148 Safari/604.1
				""",
			"Accept": "*/*",
			"Sec-Fetch-Dest": "empty",
			"Sec-Fetch-Mode": "cors",
			"Sec-Fetch-Site": "cross-site",
		]
	}()

	/// Returns trending GIFs if the query is empty.
	public func search(_ query: String) async throws -> [GIF] {
		let (data, response) = try await Self.session.data(from: url(query: query))
		let status = (response as? HTTPURLResponse)?.statusCode ?? 0
		guard status == 200 else {
			throw BackendError.unexpectedStatus(status, nil)
		}
		return parse(try JSONValue(parsing: data))
	}

	public static func download(_ gif: GIF) async throws -> Data {
		let (data, response) = try await session.data(from: gif.url)
		let status = (response as? HTTPURLResponse)?.statusCode ?? 0
		guard status == 200 else {
			throw BackendError.unexpectedStatus(status, nil)
		}
		return data
	}

	private func url(query: String) -> URL {
		let isSearch = !query.isEmpty
		let (base, parameters) = switch self {
		case .giphy: (
			"https://api.giphy.com/v1/gifs/\(isSearch ? "search" : "trending")",
			[("api_key", "HQku8974Uq5MZn3MZns46kXn2R4GDm75")]
		)
		case .tenor: (
			"https://tenor.googleapis.com/v2/\(isSearch ? "search" : "featured")",
			[
				("key", "AIzaSyCZt6SSh5VgVPzD9fhyzG1DprdPRhtoaR4"), ("client_key", "tenor_web"), ("media_filter", "webp"),
			]
		)
		case .klipy: (
			"https://api.klipy.com/v2/\(isSearch ? "search" : "featured")",
			[
				("key", "Qy1TVEgEphESxOxmLkKghRD6O0ZZB7TOBTEKZavPBoZcmfUWv2ydB3NzjKguRvTR"), ("media_filter", "webp"),
			]
		)
		}
		let query = isSearch ? [("q", query)] : []
		return URL(string: base)!.appending(queryItems: (parameters + query + [("limit", "50")]).map(URLQueryItem.init))
	}

	func parse(_ response: JSONValue) -> [GIF] {
		(response[self == .giphy ? "data" : "results"]?.array ?? []).compactMap { entry in
			self == .giphy ? Self.parseGiphy(entry) : parseTenor(entry)
		}
	}

	private static func parseGiphy(_ entry: JSONValue) -> GIF? {
		let image = entry["images"]?["original"]
		func number(_ key: String) -> Int? { image?[key]?.string.flatMap(Int.init) }
		guard let id = entry["id"]?.string, let uri = ContentURI("mxc://giphy.mau.dev/\(id)"),
			let url = image?["webp"]?.string.flatMap(URL.init(string:)),
			let width = number("width"), let height = number("height")
		else {
			return nil
		}
		return GIF(
			id: id, filename: "\(entry["slug"]?.nonEmptyString ?? id).webp",
			title: entry["alt_text"]?.nonEmptyString ?? entry["title"]?.string ?? "",
			uri: uri, url: url, width: width, height: height, byteCount: number("webp_size") ?? 0
		)
	}

	/// Klipy's API is compatible with Tenor.
	private func parseTenor(_ entry: JSONValue) -> GIF? {
		let media = entry["media_formats"]?["webp"]
		guard let id = entry["id"]?.string, let link = media?["url"]?.string, let url = URL(string: link),
			let uri = proxiedURI(link), let size = media?["dims"]?.array?.compactMap(\.int), size.count == 2
		else {
			return nil
		}
		return GIF(
			id: id, filename: "\(id).webp",
			title: entry["content_description"]?.nonEmptyString ?? entry["title"]?.string ?? "",
			uri: uri, url: url, width: size[0], height: size[1], byteCount: media?["size"]?.int ?? 0
		)
	}

	private func proxiedURI(_ url: String) -> ContentURI? {
		if self == .tenor {
			return url.firstMatch(of: /^https:\/\/media\.tenor\.com\/([A-Za-z0-9_\-]+)\//)
				.flatMap { ContentURI("mxc://tenor.mau.dev/\($0.1)") }
		}
		return url.firstMatch(
			of: /^https:\/\/static\.klipy\.com\/ii\/([a-f0-9]{32})\/([a-f0-9]{2})\/([a-f0-9]{2})\/([A-Za-z0-9]+)\.webp/
		).flatMap { ContentURI("mxc://klipy.mau.dev/\($0.1)\($0.2)\($0.3)\($0.4)") }
	}
}
