import GomuksKit
import SwiftUI

struct ReceiptList: View {
	let eventIDs: [String]
	let room: RoomStore

	@Environment(Client.self) private var client
	@State private var isExpanded = false
	@ScaledMetric(relativeTo: .body) private var avatarSize = 16.0
	@Environment(\.theme) private var theme

	private static let maxAvatars = 5

	var body: some View {
		let receipts = room.receipts(for: eventIDs).filter { $0.userID != client.userID }
		if !receipts.isEmpty {
			Button {
				isExpanded = true
			} label: {
				HStack(spacing: -4) {
					ForEach(receipts.suffix(Self.maxAvatars), id: \.userID) { receipt in
						AvatarView(userID: receipt.userID, profile: room.member(receipt.userID), size: avatarSize)
							.overlay { Circle().stroke(theme.background ?? Color(uiColor: .systemBackground), lineWidth: 1) }
					}
					if receipts.count > Self.maxAvatars {
						Text("+\(receipts.count - Self.maxAvatars)")
							.font(.caption2)
							.foregroundStyle(.secondary)
							.padding(.leading, 8)
					}
				}
			}
			.expandedButton(margin: 10)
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

/// Places receipts next to the end of a message, or below it if the message is too wide.
struct ReceiptLayout: Layout {
	/// Places the message at the trailing edge, with the receipts directly before it.
	var isMirrored = false
	/// Space that's never used by the message, but can contain receipts.
	var minGap = 0.0
	var maxContentWidth = Double.infinity

	private static let verticalSpacing = 2.0
	private var horizontalSpacing: Double { isMirrored ? 6 : 12 }
	/// Centers the receipts on the last line of text.
	private static let bottomInset = 3.0

	private struct Arrangement {
		let content: CGSize
		var receipts = CGSize.zero
		var isBeside = true
	}

	private func arrange(_ subviews: Subviews, width: CGFloat?) -> Arrangement {
		let contentWidth: CGFloat? = width.map { min(max($0 - minGap, 0), maxContentWidth) }
		guard let content = subviews.first?.sizeThatFits(ProposedViewSize(width: contentWidth, height: nil)) else {
			return Arrangement(content: .zero)
		}
		guard subviews.count > 1 else {
			return Arrangement(content: content)
		}
		let receipts = subviews[1].sizeThatFits(.unspecified)
		return Arrangement(
			content: content, receipts: receipts,
			isBeside: content.width + horizontalSpacing + receipts.width <= width ?? .infinity
		)
	}

	func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
		let arrangement = arrange(subviews, width: proposal.width)
		let height = arrangement.isBeside
			? arrangement.content.height
			: arrangement.content.height + Self.verticalSpacing + arrangement.receipts.height
		return CGSize(width: proposal.replacingUnspecifiedDimensions(by: arrangement.content).width, height: height)
	}

	func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
		let arrangement = arrange(subviews, width: bounds.width)
		subviews.first?.place(
			at: CGPoint(x: isMirrored ? bounds.maxX : bounds.minX, y: bounds.minY),
			anchor: isMirrored ? .topTrailing : .topLeading,
			proposal: ProposedViewSize(
				width: min(max(bounds.width - minGap, 0), maxContentWidth), height: arrangement.content.height
			)
		)
		if subviews.count > 1 {
			let isBeforeContent = isMirrored && arrangement.isBeside
			let edge = isBeforeContent ? bounds.maxX - arrangement.content.width - horizontalSpacing : bounds.maxX
			subviews[1].place(
				at: CGPoint(x: edge, y: bounds.maxY - (arrangement.isBeside ? Self.bottomInset : 0)),
				anchor: .bottomTrailing, proposal: .unspecified
			)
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
