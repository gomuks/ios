import Foundation

public struct Credentials: Codable, Sendable, Hashable {
	public var server: URL
	public var username: String
	public var password: String
	public var token: String?

	public init(server: URL, username: String, password: String, token: String? = nil) {
		self.server = server
		self.username = username
		self.password = password
		self.token = token
	}

	/// Accepts addresses with or without a scheme or trailing path.
	public static func parseServer(_ address: String) -> URL? {
		var address = address.trimmingCharacters(in: .whitespacesAndNewlines)
		if !address.contains("://") {
			address = "https://" + address
		}
		guard var components = URLComponents(string: address), components.host?.isEmpty == false,
			components.scheme == "https" || components.scheme == "http"
		else {
			return nil
		}
		components.query = nil
		components.fragment = nil
		while components.path.hasSuffix("/") {
			components.path.removeLast()
		}
		return components.url
	}
}

public enum BackendError: LocalizedError {
	case wrongCredentials
	case untrustedCertificate
	case command(String)
	case unexpectedStatus(Int, String?)
	case invalidResponse

	public var errorDescription: String? {
		switch self {
		case .wrongCredentials:
			"Incorrect username or password"
		case .untrustedCertificate:
			"""
			The server's certificate isn't trusted. If it's signed by your own certificate authority, install the root \
			certificate as a profile, then enable it in Settings → General → About → Certificate Trust Settings.
			"""
		case .command(let message):
			message
		case .unexpectedStatus(let status, let message):
			message.map { "\($0) (HTTP \(status))" } ?? "Unexpected response with HTTP status \(status)"
		case .invalidResponse:
			"The server sent an invalid response. Is this a gomuks backend?"
		}
	}

	static func wrap(_ error: any Error) -> any Error {
		switch (error as? URLError)?.code {
		case .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateHasBadDate,
			.serverCertificateNotYetValid:
			BackendError.untrustedCertificate
		default:
			error
		}
	}
}

/// Authenticated HTTP access to the gomuks backend.
public actor BackendConnection {
	private var credentials: Credentials
	private let onTokenChange: @Sendable (Credentials) -> Void
	private let session: URLSession
	private var authentication: Task<Void, any Error>?

	public nonisolated let server: URL

	public init(credentials: Credentials, onTokenChange: @escaping @Sendable (Credentials) -> Void = { _ in }) {
		self.credentials = credentials
		self.onTokenChange = onTokenChange
		server = credentials.server
		let config = URLSessionConfiguration.default
		// The auth cookie is attached manually so that it can be stored in the keychain.
		config.httpCookieStorage = nil
		config.httpShouldSetCookies = false
		config.urlCache = nil
		config.timeoutIntervalForRequest = 60
		config.httpMaximumConnectionsPerHost = 8
		session = URLSession(configuration: config)
	}

	public nonisolated func url(_ path: String, query: [String: String] = [:]) -> URL {
		let url = server.appending(path: "_gomuks").appending(path: path)
		guard !query.isEmpty, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
			return url
		}
		// URLQueryItem leaves plus signs and semicolons as-is, but the backend would misinterpret them.
		components.percentEncodedQuery = query.sorted { $0.key < $1.key }
			.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")" }
			.joined(separator: "&")
		return components.url ?? url
	}

	public nonisolated func mediaURL(
		_ uri: ContentURI, isEncrypted: Bool = false, isAvatar: Bool = false, authToken: String? = nil
	) -> URL {
		var query = ["encrypted": isEncrypted ? "true" : "false"]
		if isAvatar {
			query["thumbnail"] = "avatar"
		}
		query["image_auth"] = authToken
		return url("media/\(uri.server)/\(uri.mediaID)", query: query)
	}

	// MARK: Authentication

	/// Exchanges the current token or password for a new token.
	public func authenticate() async throws {
		if let authentication {
			return try await authentication.value
		}
		let task = Task { try await requestToken() }
		authentication = task
		defer { authentication = nil }
		try await task.value
	}

	private func requestToken() async throws {
		var request = URLRequest(url: url("auth", query: ["output": "json", "no_prompt": "true"]))
		request.httpMethod = "POST"
		request.timeoutInterval = 30
		if let token = credentials.token {
			request.setValue("gomuks_auth=\(token)", forHTTPHeaderField: "Cookie")
		}
		let basicAuth = Data("\(credentials.username):\(credentials.password)".utf8).base64EncodedString()
		request.setValue("Basic \(basicAuth)", forHTTPHeaderField: "Authorization")
		let (data, response) = try await load(request)
		switch response.statusCode {
		case 200, 201:
			guard let token = (try? JSONValue(parsing: data))?["token"]?.string else {
				throw BackendError.invalidResponse
			}
			credentials.token = token
			onTokenChange(credentials)
		case 204:
			// Authentication is disabled in the backend config.
			credentials.token = nil
		case 401:
			throw BackendError.wrongCredentials
		default:
			throw BackendError.unexpectedStatus(response.statusCode, nil)
		}
	}

	private func load(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
		do {
			let (data, response) = try await session.data(for: request)
			guard let response = response as? HTTPURLResponse else {
				throw BackendError.invalidResponse
			}
			return (try Self.decode(data, response), response)
		} catch {
			throw BackendError.wrap(error)
		}
	}

	private static func decode(_ data: Data, _ response: HTTPURLResponse) throws -> Data {
		guard response.value(forHTTPHeaderField: "Content-Encoding") == "zstd" else {
			return data
		}
		return try ZstdDecompressor().decompress(data)
	}

	private func authorized(_ request: URLRequest) -> URLRequest {
		var request = request
		if let token = credentials.token {
			request.setValue("gomuks_auth=\(token)", forHTTPHeaderField: "Cookie")
		}
		return request
	}

	// MARK: Requests

	/// Performs a request, reauthenticating and retrying once if the token has expired.
	public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
		let result = try await load(authorized(request))
		guard result.1.statusCode == 401 else {
			return result
		}
		try await authenticate()
		return try await load(authorized(request))
	}

	public func execute(_ command: String, _ data: JSONValue) async throws -> JSONValue {
		var request = URLRequest(url: url("exec").appending(path: command))
		request.httpMethod = "POST"
		request.httpBody = data.serialized()
		request.setValue("application/json", forHTTPHeaderField: "Content-Type")
		request.setValue("zstd", forHTTPHeaderField: "Accept-Encoding")
		let (body, response) = try await self.data(for: request)
		let payload = try? JSONValue(parsing: body)
		guard response.statusCode == 200 else {
			if let message = payload?["error"]?.nonEmptyString {
				throw BackendError.command(message)
			}
			throw BackendError.unexpectedStatus(response.statusCode, nil)
		}
		guard let payload else {
			throw BackendError.invalidResponse
		}
		return payload
	}

	/// Finds out the type, name and size of a file without downloading it.
	public func mediaDetails(_ uri: ContentURI) async throws -> MediaContent {
		var request = URLRequest(url: mediaURL(uri))
		request.httpMethod = "HEAD"
		let (_, response) = try await data(for: request)
		guard response.statusCode == 200 else {
			throw BackendError.unexpectedStatus(response.statusCode, nil)
		}
		guard let media = MediaContent(uri, response: response) else {
			throw BackendError.invalidResponse
		}
		return media
	}

	/// Downloads a file to a temporary location that the caller is responsible for deleting.
	public func download(_ url: URL) async throws -> (URL, HTTPURLResponse) {
		func attempt() async throws -> (URL, HTTPURLResponse) {
			do {
				let (file, response) = try await session.download(for: authorized(URLRequest(url: url)))
				guard let response = response as? HTTPURLResponse else {
					throw BackendError.invalidResponse
				}
				return (file, response)
			} catch {
				throw BackendError.wrap(error)
			}
		}
		var result = try await attempt()
		if result.1.statusCode == 401 {
			try await authenticate()
			result = try await attempt()
		}
		guard result.1.statusCode == 200 else {
			let body = (try? Data(contentsOf: result.0)).flatMap { try? JSONValue(parsing: $0) }
			try? FileManager.default.removeItem(at: result.0)
			throw BackendError.unexpectedStatus(result.1.statusCode, body?["error"]?.nonEmptyString)
		}
		return result
	}

	/// Uploads a file and returns the message content generated by the backend.
	public func upload(
		file: URL, options: UploadOptions, onProgress: @escaping @Sendable (Double) -> Void
	) async throws -> JSONValue {
		var query = options.query
		query["progress"] = "true"
		var request = URLRequest(url: url("upload", query: query))
		request.httpMethod = "POST"
		request.timeoutInterval = 600
		request.setValue(options.mimeType, forHTTPHeaderField: "Content-Type")

		var (result, status) = try await attemptUpload(authorized(request), file: file, onProgress: onProgress)
		if status == 401 {
			try await authenticate()
			(result, status) = try await attemptUpload(authorized(request), file: file, onProgress: onProgress)
		}
		if let error = result?["error"]?.nonEmptyString {
			throw BackendError.command(error)
		}
		guard status == 200, let result, result.object != nil else {
			throw BackendError.unexpectedStatus(status, nil)
		}
		return result
	}

	/// The first half of the progress is sending the file to the backend,
	/// the second half is the backend uploading it to the homeserver.
	private func attemptUpload(
		_ request: URLRequest, file: URL, onProgress: @escaping @Sendable (Double) -> Void
	) async throws -> (JSONValue?, Int) {
		let delegate = StreamDelegate { onProgress($0 / 2) }
		var lines = LineSplitter()
		var last: JSONValue?
		do {
			for try await chunk in delegate.start(session.uploadTask(with: request, fromFile: file)) {
				for line in lines.append(chunk) {
					last = try? JSONValue(parsing: line)
					if let progress = last?.double {
						onProgress(0.5 + min(progress, 1) / 2)
					}
				}
			}
		} catch {
			throw BackendError.wrap(error)
		}
		return (last, delegate.statusCode)
	}

	// MARK: Event stream

	struct StreamPosition: Sendable {
		var runID: String?
		var listenerID: Int?
		var lastReceivedEvent: Int?
	}

	struct StreamMessage: Sendable {
		/// Negative IDs can be used for resuming the stream, zero means the event isn't resumable.
		let requestID: Int
		let event: BackendEvent?
	}

	func openEventStream(position: StreamPosition, serverTimestamp: Int?) -> AsyncThrowingStream<StreamMessage, any Error> {
		var query: [String: String] = [:]
		if let runID = position.runID, let lastReceivedEvent = position.lastReceivedEvent {
			query["run_id"] = runID
			query["last_received_event"] = String(lastReceivedEvent)
			query["prev_listener_id"] = position.listenerID.map(String.init)
		}
		query["last_server_ts"] = serverTimestamp.map(String.init)
		var request = URLRequest(url: url("sse", query: query))
		request.setValue("application/jsonl", forHTTPHeaderField: "Accept")
		request.setValue("zstd", forHTTPHeaderField: "Accept-Encoding")
		// There may be long periods without any events. Dead connections are detected by the ping loop instead.
		request.timeoutInterval = 24 * 60 * 60
		let delegate = StreamDelegate()
		let chunks = delegate.start(session.dataTask(with: authorized(request)))
		let (stream, continuation) = AsyncThrowingStream.makeStream(of: StreamMessage.self)
		let task = Task.detached(priority: .userInitiated) {
			do {
				var lines = LineSplitter()
				var decompressor: ZstdDecompressor?
				for try await chunk in chunks {
					guard delegate.statusCode == 200 else {
						throw delegate.statusCode == 401
							? BackendError.wrongCredentials : BackendError.unexpectedStatus(delegate.statusCode, nil)
					}
					if decompressor == nil, delegate.contentEncoding == "zstd" {
						decompressor = ZstdDecompressor()
					}
					for line in lines.append(try decompressor?.decompress(chunk) ?? chunk) {
						let json = try JSONValue(parsing: line)
						guard let command = json["command"]?.string else {
							// Null is sent as a keepalive
							continue
						}
						continuation.yield(StreamMessage(
							requestID: json["request_id"]?.int ?? 0,
							event: BackendEvent(command: command, data: json["data"] ?? .null)
						))
					}
				}
				continuation.finish()
			} catch {
				continuation.finish(throwing: BackendError.wrap(error))
			}
		}
		continuation.onTermination = { _ in task.cancel() }
		return stream
	}

	/// Acknowledges received events. Also used for checking that the backend is still reachable.
	func ping(_ position: StreamPosition) async throws -> PingResult {
		var request = URLRequest(url: url("sse/ping", query: [
			"run_id": position.runID ?? "",
			"listener_id": String(position.listenerID ?? 0),
			"last_received_event": String(position.lastReceivedEvent ?? 0),
		]))
		request.httpMethod = "POST"
		request.timeoutInterval = 20
		let (body, response) = try await data(for: request)
		let code = (try? JSONValue(parsing: body))?["errcode"]?.string
		return response.statusCode != 200 && code == "M_BAD_STATE" ? .backendRestarted : .ok
	}

	enum PingResult {
		case ok, backendRestarted
	}
}

/// Exposes the body of a URLSession task as a stream of chunks.
private final class StreamDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
	private let continuation: AsyncThrowingStream<Data, any Error>.Continuation
	private let stream: AsyncThrowingStream<Data, any Error>
	private let onSendProgress: (@Sendable (Double) -> Void)?
	private let lock = NSLock()
	private var response: HTTPURLResponse?

	init(onSendProgress: (@Sendable (Double) -> Void)? = nil) {
		(stream, continuation) = AsyncThrowingStream.makeStream(of: Data.self)
		self.onSendProgress = onSendProgress
	}

	var statusCode: Int { lock.withLock { response?.statusCode ?? 0 } }
	var contentEncoding: String? { lock.withLock { response?.value(forHTTPHeaderField: "Content-Encoding") } }

	func start(_ task: URLSessionTask) -> AsyncThrowingStream<Data, any Error> {
		task.delegate = self
		continuation.onTermination = { _ in task.cancel() }
		task.resume()
		return stream
	}

	func urlSession(
		_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse
	) async -> URLSession.ResponseDisposition {
		lock.withLock { self.response = response as? HTTPURLResponse }
		return .allow
	}

	func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
		continuation.yield(data)
	}

	func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
		if let error {
			continuation.finish(throwing: error)
		} else {
			continuation.finish()
		}
	}

	func urlSession(
		_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64,
		totalBytesExpectedToSend: Int64
	) {
		if totalBytesExpectedToSend > 0 {
			onSendProgress?(Double(totalBytesSent) / Double(totalBytesExpectedToSend))
		}
	}
}
