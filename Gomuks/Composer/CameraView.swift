import SwiftUI
import UniformTypeIdentifiers

struct CameraView: UIViewControllerRepresentable {
	let onCapture: (URL) -> Void
	@Environment(\.dismiss) private var dismiss

	static var isAvailable: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

	func makeCoordinator() -> Coordinator {
		Coordinator(onCapture: onCapture) { dismiss() }
	}

	func makeUIViewController(context: Context) -> UIImagePickerController {
		let picker = UIImagePickerController()
		picker.sourceType = .camera
		picker.mediaTypes = [UTType.image.identifier, UTType.movie.identifier]
		picker.delegate = context.coordinator
		return picker
	}

	func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

	final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
		private let onCapture: (URL) -> Void
		private let dismiss: () -> Void

		init(onCapture: @escaping (URL) -> Void, dismiss: @escaping () -> Void) {
			self.onCapture = onCapture
			self.dismiss = dismiss
		}

		func imagePickerController(
			_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
		) {
			let timestamp = Date.now.formatted(.iso8601.dateSeparator(.omitted).timeSeparator(.omitted))
			if let video = info[.mediaURL] as? URL {
				let name = "VID_\(timestamp).\(video.pathExtension)"
				if let file = try? Attachment.temporaryCopy(of: video, named: name) {
					onCapture(file)
				}
			} else if let image = info[.originalImage] as? UIImage, let data = image.jpegData(compressionQuality: 0.85),
				let file = try? Attachment.temporaryFile(named: "IMG_\(timestamp).jpg") {
				if (try? data.write(to: file)) != nil {
					onCapture(file)
				}
			}
			dismiss()
		}

		func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
			dismiss()
		}
	}
}
