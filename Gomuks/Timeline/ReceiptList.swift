import GomuksKit
import SwiftUI

struct ReceiptList: View {
	let eventIDs: [String]
	let room: RoomStore

	@Environment(Client.self) private var client
	@State private var isExpanded = false

	private static let maxAvatars = 5

	var body: some View {
		let receipts = room.receipts(for: eventIDs).filter { $0.userID != client.userID }
		if !receipts.isEmpty {
			Button {
				isExpanded = true
			} label: {
				HStack(spacing: -4) {
					ForEach(receipts.suffix(Self.maxAvatars), id: \.userID) { receipt in
						AvatarView(userID: receipt.userID, profile: room.member(receipt.userID), size: 16)
							.overlay { Circle().stroke(Color(uiColor: .systemBackground), lineWidth: 1) }
					}
					if receipts.count > Self.maxAvatars {
						Text("+\(receipts.count - Self.maxAvatars)")
							.font(.caption2)
							.foregroundStyle(.secondary)
							.padding(.leading, 8)
					}
				}
				.frame(maxWidth: .infinity, alignment: .trailing)
				.contentShape(.rect)
			}
			.buttonStyle(.plain)
			.accessibilityLabel("Read by \(humanJoin(receipts.map { room.displayName($0.userID) }))")
			.task(id: receipts.map(\.userID)) {
				receipts.suffix(Self.maxAvatars).forEach { client.requestMember($0.userID, in: room) }
			}
			.popover(isPresented: $isExpanded) {
				ReceiptDetails(receipts: receipts, room: room)
			}
		}
	}
}

private struct ReceiptDetails: View {
	let receipts: [Receipt]
	let room: RoomStore
	@Environment(Client.self) private var client

	var body: some View {
		ScrollView {
			LazyVStack(alignment: .leading, spacing: 10) {
				ForEach(receipts.reversed(), id: \.userID) { receipt in
					HStack {
						AvatarView(userID: receipt.userID, profile: room.member(receipt.userID), size: 28)
						Text(room.displayName(receipt.userID)).lineLimit(1)
						Spacer()
						Text(Date(timeIntervalSince1970: Double(receipt.timestamp) / 1000).listDescription)
							.foregroundStyle(.secondary)
					}
					.font(.subheadline)
					.task { client.requestMember(receipt.userID, in: room) }
				}
			}
			.padding()
		}
		.frame(minWidth: 260, maxWidth: 340, maxHeight: 360)
		.fixedSize(horizontal: false, vertical: true)
		.presentationCompactAdaptation(.popover)
	}
}
