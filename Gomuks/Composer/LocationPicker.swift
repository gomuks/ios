import CoreLocation
import GomuksKit
import MapKit
import SwiftUI

/// Picks the location in the center of a map.
struct LocationPicker: View {
	let isEditing: Bool
	let onSend: (GeoLocation, _ description: String) -> Void

	@State private var position = MapCameraPosition.userLocation(fallback: .automatic)
	@State private var center: CLLocationCoordinate2D?
	@State private var description: String
	@State private var locationManager = CLLocationManager()
	@Environment(\.dismiss) private var dismiss

	init(description: String, isEditing: Bool, onSend: @escaping (GeoLocation, _ description: String) -> Void) {
		self.isEditing = isEditing
		self.onSend = onSend
		_description = State(initialValue: description)
	}

	var body: some View {
		NavigationStack {
			Map(position: $position) { UserAnnotation() }
				.mapControls {
					MapUserLocationButton()
					MapCompass()
				}
				.onMapCameraChange(frequency: .continuous) { center = $0.camera.centerCoordinate }
				.overlay {
					Image(systemName: "mappin")
						.font(.largeTitle)
						.foregroundStyle(.red)
						.shadow(radius: 2)
						.visualEffect { content, geometry in content.offset(y: -geometry.size.height / 2) }
						.allowsHitTesting(false)
						.accessibilityHidden(true)
				}
				.safeAreaInset(edge: .bottom) {
					TextField("Description (optional)", text: $description)
						.padding(.horizontal, 16)
						.padding(.vertical, 12)
						.glassEffect()
						.padding()
				}
				.navigationTitle(isEditing ? "Change to location" : "Send location")
				.navigationBarTitleDisplayMode(.inline)
				.dialogKeys(cancel: { dismiss() })
				.toolbar {
					ToolbarItem(placement: .cancellationAction) {
						Button(role: .close) { dismiss() }
					}
					ToolbarItem(placement: .confirmationAction) {
						Button(isEditing ? "Save edit" : "Send", systemImage: isEditing ? "checkmark" : "arrow.up") {
							if let center {
								dismiss()
								onSend(GeoLocation(latitude: center.latitude, longitude: center.longitude), description)
							}
						}
						.disabled(center == nil)
					}
				}
		}
		.interactiveDismissDisabled()
		.onAppear { locationManager.requestWhenInUseAuthorization() }
	}
}
