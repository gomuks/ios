import GomuksKit
import SwiftUI

/// The sidebar on large screens, which can be collapsed until only the icons are visible.
///
/// The layout is the same in both states, and the column covers everything except the icons when it's narrow. That isn't
/// possible with a list, as its rows always have the width of the column.
struct CollapsibleSpaceList: View {
	static let width = 280.0
	static let collapsedWidth = 64.0
	fileprivate static let selectionSize = 44.0
	fileprivate static let margin = (collapsedWidth - selectionSize) / 2

	@Binding var isCollapsed: Bool
	@Binding var expandedSpaces: Set<String>
	@Environment(Session.self) private var session

	var body: some View {
		ScrollView {
			VStack(alignment: .leading, spacing: 0) {
				ForEach(session.preferences.visibleFilters, id: \.self) { filter in
					CollapsibleRow(filter: filter, isCollapsed: isCollapsed) {
						Image(systemName: filter.icon).font(.title3).foregroundStyle(.tint)
					}
				}
				if !session.store.topLevelSpaces.isEmpty {
					Text("Spaces")
						.font(.subheadline.weight(.semibold))
						.foregroundStyle(.secondary)
						.padding(EdgeInsets(top: 20, leading: Self.margin + 6, bottom: 8, trailing: 0))
						.frame(height: isCollapsed ? 0 : nil, alignment: .bottom)
						.opacity(isCollapsed ? 0 : 1)
						.accessibilityHidden(isCollapsed)
						.accessibilityAddTraits(.isHeader)
				}
				ForEach(session.store.topLevelSpaces, id: \.self) {
					CollapsibleSpaceRow(
						spaceID: $0, ancestors: [], isCollapsed: isCollapsed, expandedSpaces: $expandedSpaces
					)
				}
			}
			.padding(.bottom, 8)
		}
		.scrollIndicators(.hidden)
		.frame(width: Self.width)
		.scrollEdgeEffectStyle(.soft, for: .top)
		.safeAreaBar(edge: .top, alignment: .leading, spacing: 0) { header }
		.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
		.toolbarVisibility(.hidden, for: .navigationBar)
	}

	/// A toolbar would hide the button in a menu when collapsed, and doesn't move its items in sync with the column.
	private var header: some View {
		ZStack(alignment: isCollapsed ? .bottomLeading : .topTrailing) {
			HStack(spacing: 12) {
				Button {
					withAnimation(.smooth(duration: 0.35)) { isCollapsed.toggle() }
				} label: {
					Image(systemName: "sidebar.leading")
						.font(.title3)
						.frame(width: Self.selectionSize, height: Self.selectionSize)
						.contentShape(.circle)
				}
				.glassEffect(.regular.interactive(), in: .circle)
				.accessibilityLabel(isCollapsed ? "Expand sidebar" : "Collapse sidebar")
				Text("gomuks")
					.font(.headline)
					.accessibilityHidden(isCollapsed)
					.accessibilityAddTraits(.isHeader)
			}
			.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
			SettingsButton(isInToolbar: false).frame(width: Self.selectionSize, height: Self.selectionSize)
		}
		.buttonStyle(.plain)
		.dynamicTypeSize(...DynamicTypeSize.xLarge)
		.padding(.horizontal, Self.margin)
		.padding(.top, 1)
		.padding(.bottom, 6)
		.frame(width: Self.width, height: isCollapsed ? 103 : 51)
	}
}

private struct CollapsibleRow<Icon: View, Accessory: View>: View {
	let filter: RoomFilter
	let isCollapsed: Bool
	let indentation: Double
	let icon: Icon
	let accessory: Accessory
	@Environment(Session.self) private var session
	@Environment(\.dynamicTypeSize) private var dynamicTypeSize
	@Environment(\.theme) private var theme

	init(
		filter: RoomFilter, isCollapsed: Bool, indentation: Double = 0,
		@ViewBuilder icon: () -> Icon, @ViewBuilder accessory: () -> Accessory = { EmptyView() }
	) {
		self.filter = filter
		self.isCollapsed = isCollapsed
		self.indentation = indentation
		self.icon = icon()
		self.accessory = accessory()
	}

	private var badge: (count: Int, color: Color)? {
		let counts = session.store.unreadCounts(filter)
		return if counts.highlights > 0 {
			(counts.highlights, .red)
		} else if counts.notifications > 0 {
			(counts.notifications, theme.accent)
		} else if counts.messages > 0 {
			(counts.messages, .gray)
		} else {
			nil
		}
	}

	var body: some View {
		let title = filter.title(in: session.store)
		let badge = badge
		let isSelected = session.visibleFilter == filter
		let size = CollapsibleSpaceList.selectionSize
		HStack(spacing: 0) {
			Button { session.filter = filter } label: {
				// Collapsing only uses offsets, as titles that are truncated differently don't move along with the rest.
				HStack(spacing: 8) {
					icon
						.frame(width: size, height: size)
						.overlay(alignment: .topTrailing) {
							if let badge {
								iconBadge(badge.count, color: badge.color)
									.scaleEffect(isCollapsed ? 1 : 0.5)
									.opacity(isCollapsed ? 1 : 0)
							}
						}
						// The width of the column is fixed, and larger badges would cover the icons.
						.dynamicTypeSize(...DynamicTypeSize.xLarge)
						.offset(x: isCollapsed ? -indentation : 0)
						.padding(.leading, indentation)
					Text(title)
						.lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
						.fixedSize(horizontal: false, vertical: true)
						// The edge of the column would cut off the first letter otherwise.
						.offset(x: isCollapsed ? 12 : 0)
					Spacer(minLength: 0)
					if let badge {
						Text(badge.count, format: .number)
							.foregroundStyle(badge.color == .gray ? AnyShapeStyle(.secondary) : AnyShapeStyle(badge.color))
							.fontWeight(badge.color == .gray ? .regular : .bold)
					}
				}
				.contentShape(.interaction, visibleShape(width: size))
			}
			.contentShape(.accessibility, visibleShape(width: size))
			.accessibilityLabel(title)
			.accessibilityValue(badge.map { "\($0.count) unread" } ?? "")
			.accessibilityAddTraits(isSelected ? .isSelected : [])
			accessory
				.allowsHitTesting(!isCollapsed)
				.accessibilityHidden(isCollapsed)
		}
		.buttonStyle(.plain)
		.padding(.trailing, 16)
		.frame(minHeight: size)
		.frame(height: isCollapsed ? size : nil)
		.background(alignment: .leading) {
			if isSelected {
				Capsule().fill(Color(.secondarySystemFill)).frame(width: isCollapsed ? size : nil)
			}
		}
		.padding(.horizontal, CollapsibleSpaceList.margin)
		.padding(.vertical, 4)
		.contentShape([.interaction, .contextMenuPreview], visibleShape(width: CollapsibleSpaceList.collapsedWidth))
		.help(title)
	}

	private func visibleShape(width: Double) -> LeadingRectangle {
		LeadingRectangle(width: isCollapsed ? width : .infinity)
	}

	private func iconBadge(_ count: Int, color: Color) -> some View {
		Text(count > 99 ? "99+" : "\(count)")
			.font(.caption2.bold().monospacedDigit())
			.foregroundStyle(color == theme.accent ? theme.onAccent : .white)
			.padding(.horizontal, 5)
			.padding(.vertical, 1)
			.background(color, in: .capsule)
			.fixedSize()
			.offset(x: 4, y: 1)
	}
}

private struct LeadingRectangle: Shape {
	let width: Double

	func path(in rect: CGRect) -> Path {
		Path(CGRect(x: rect.minX, y: rect.minY, width: min(width, rect.width), height: rect.height))
	}
}

private struct CollapsibleSpaceRow: View {
	let spaceID: String
	let ancestors: Set<String>
	let isCollapsed: Bool
	@Binding var expandedSpaces: Set<String>
	@Environment(Session.self) private var session

	var body: some View {
		let children = session.store.childSpaces(of: spaceID, excluding: ancestors)
		CollapsibleRow(filter: .space(spaceID), isCollapsed: isCollapsed, indentation: Double(ancestors.count) * 24) {
			SpaceAvatar(spaceID: spaceID, size: ancestors.isEmpty ? 32 : 26)
		} accessory: {
			if !children.isEmpty {
				SpaceExpandButton(spaceID: spaceID, expandedSpaces: $expandedSpaces).padding(.trailing, -12)
			}
		}
		.modifier(SpaceMenu(spaceID: spaceID))
		if expandedSpaces.contains(spaceID) {
			ForEach(children, id: \.self) {
				CollapsibleSpaceRow(
					spaceID: $0, ancestors: ancestors.union([spaceID]), isCollapsed: isCollapsed,
					expandedSpaces: $expandedSpaces
				)
			}
		}
	}
}
