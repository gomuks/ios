import GomuksKit
import MapKit
import SwiftUI

struct LocationView: View {
	let event: Event

	private var description: String {
		event.content["org.matrix.msc3488.location"]?["description"]?.nonEmptyString
			?? event.content["body"]?.nonEmptyString ?? "Location"
	}

	var body: some View {
		if let location = GeoLocation(uri: event.content["geo_uri"]?.string) {
			Button { open(location) } label: {
				VStack(alignment: .leading, spacing: 6) {
					MapSnapshot(location: location)
					Label(description, systemImage: "mappin.and.ellipse").multilineTextAlignment(.leading)
				}
			}
			.buttonStyle(.plain)
			.foregroundStyle(.tint)
			.accessibilityHint("Opens in Maps")
		} else {
			Label(description, systemImage: "mappin.slash")
		}
	}

	/// `openInMaps` only supports Apple Maps, while this scheme is handled by the default navigation app.
	private func open(_ location: GeoLocation) {
		guard let url = URL(string: "geo-navigation:///place?coordinate=\(location.latitude),\(location.longitude)") else {
			return
		}
		UIApplication.shared.open(url) { isOpened in
			if !isOpened {
				openInMaps(location)
			}
		}
	}

	private func openInMaps(_ location: GeoLocation) {
		let item = MKMapItem(
			location: CLLocation(latitude: location.latitude, longitude: location.longitude), address: nil
		)
		item.name = description
		item.openInMaps()
	}
}

/// A static map image, as interactive maps would be too heavy for the timeline.
private struct MapSnapshot: View {
	let location: GeoLocation
	@State private var image: UIImage?
	@Environment(\.colorScheme) private var colorScheme

	private static let size = CGSize(width: 280, height: 160)
	private static let radius = 1000.0
	private static let cache = NSCache<NSString, UIImage>()

	private var key: String { "\(location.uri) \(colorScheme)" }

	var body: some View {
		Color(uiColor: .secondarySystemFill)
			.overlay {
				if let image {
					Image(uiImage: image).resizable().scaledToFill()
				}
			}
			.overlay {
				Image(systemName: "mappin.circle.fill")
					.font(.title)
					.symbolRenderingMode(.palette)
					.foregroundStyle(.white, .red)
					.shadow(radius: 2)
			}
			.frame(maxWidth: Self.size.width)
			.frame(height: Self.size.height)
			.clipShape(.rect(cornerRadius: 12))
			.task(id: key) { await load() }
			.accessibilityHidden(true)
	}

	private func load() async {
		image = Self.cache.object(forKey: key as NSString)
		guard image == nil else {
			return
		}
		let options = MKMapSnapshotter.Options()
		options.region = MKCoordinateRegion(
			center: CLLocationCoordinate2D(latitude: location.latitude, longitude: location.longitude),
			latitudinalMeters: Self.radius, longitudinalMeters: Self.radius
		)
		options.size = Self.size
		options.traitCollection = UITraitCollection(userInterfaceStyle: colorScheme == .dark ? .dark : .light)
		if let snapshot = try? await MKMapSnapshotter(options: options).start() {
			Self.cache.setObject(snapshot.image, forKey: key as NSString)
			image = snapshot.image
		}
	}
}
