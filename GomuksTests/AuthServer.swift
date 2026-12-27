import Foundation
import Network

/// Accepts every login and returns the tokens `token-1`, `token-2` and so on.
actor AuthServer {
	nonisolated let url: URL
	private let listener: NWListener
	private var requestCount = 0
	private var isHolding = false
	private var held: [CheckedContinuation<Void, Never>] = []

	init() async throws {
		let listener = try NWListener(using: .tcp, on: .any)
		self.listener = listener
		let (requests, continuation) = AsyncStream.makeStream(of: NWConnection.self)
		listener.newConnectionHandler = { continuation.yield($0) }
		let port = await withCheckedContinuation { ready in
			listener.stateUpdateHandler = { state in
				if case .ready = state {
					listener.stateUpdateHandler = nil
					ready.resume(returning: listener.port?.rawValue ?? 0)
				}
			}
			listener.start(queue: .global())
		}
		url = URL(string: "http://localhost:\(port)")!
		Task { [weak self] in
			for await connection in requests {
				Task { await self?.respond(to: connection) }
			}
		}
	}

	deinit {
		listener.cancel()
	}

	/// Makes responses wait until `release` is called.
	func hold() {
		isHolding = true
	}

	func waitForHeldRequest() async throws {
		for _ in 0..<500 where held.isEmpty {
			try await Task.sleep(for: .milliseconds(10))
		}
		guard !held.isEmpty else {
			throw URLError(.timedOut)
		}
	}

	func release() {
		isHolding = false
		held.forEach { $0.resume() }
		held = []
	}

	private func respond(to connection: NWConnection) async {
		connection.start(queue: .global())
		await withCheckedContinuation { received in
			connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, _, _ in received.resume() }
		}
		if isHolding {
			await withCheckedContinuation { held.append($0) }
		}
		requestCount += 1
		let body = #"{"token":"token-\#(requestCount)"}"#
		let response = "HTTP/1.1 200 OK\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
		connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
	}
}
