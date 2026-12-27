import AVFoundation
import GomuksKit
import ImageIO
import QuickLook
import QuickLookThumbnailing
import SwiftUI

/// Adjusts how a file is processed and sent before uploading it.
struct UploadOptionsView: View {
	let attachment: Attachment
	let onUpload: () -> Void

	@State private var options: UploadOptions
	@State private var isSpoiler: Bool
	@State private var thumbnail: UIImage?
	@State private var preview: URL?
	@Environment(\.dismiss) private var dismiss
	@Environment(\.displayScale) private var displayScale
	@Environment(\.dynamicTypeSize) private var typeSize

	init(attachment: Attachment, onUpload: @escaping () -> Void) {
		self.attachment = attachment
		self.onUpload = onUpload
		_options = State(initialValue: attachment.options ?? UploadOptions(filename: attachment.name, mimeType: ""))
		_isSpoiler = State(initialValue: attachment.isSpoiler)
	}

	private var isVisual: Bool { options.kind == .image || options.kind == .video }

	private var byteCount: Int? {
		attachment.file.flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }
	}

	var body: some View {
		NavigationStack {
			Form {
				Section {
					previewButton
				}
				.listRowBackground(Color.clear)
				.listRowInsets(EdgeInsets())
				Section {
					LabeledContent("Name") {
						TextField("File name", text: $options.filename)
							.multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
							.textInputAutocapitalization(.never)
							.autocorrectionDisabled()
							.submitLabel(.done)
					}
					LabeledContent("Original type", value: options.mimeType)
					if let byteCount {
						LabeledContent("Original size", value: Int64(byteCount).formatted(.byteCount(style: .file)))
					}
				}
				Section {
					if options.kind != .file {
						Toggle("Send as file", isOn: $options.sendAsFile)
					}
					if isVisual {
						Toggle("Mark as spoiler", isOn: $isSpoiler).disabled(options.sendAsFile)
					}
					Toggle("Encrypt", isOn: $options.encrypt)
				}
				if !options.availableEncodings.isEmpty {
					conversionSection
				}
			}
			.dialogKeys(cancel: cancel, confirm: upload)
			.navigationTitle("Upload attachment")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button(role: .close, action: cancel)
				}
				ToolbarItem(placement: .confirmationAction) {
					Button("Upload", systemImage: "arrow.up", action: upload)
				}
			}
		}
		.interactiveDismissDisabled()
		.quickLookPreview($preview)
		.task { await loadFile() }
	}

	private func cancel() {
		attachment.discard()
		dismiss()
	}

	private func upload() {
		attachment.options = options
		attachment.isSpoiler = isSpoiler
		dismiss()
		onUpload()
	}

	private var previewButton: some View {
		Button {
			preview = attachment.file
		} label: {
			Group {
				if let thumbnail {
					Image(uiImage: thumbnail).resizable().scaledToFit().clipShape(.rect(cornerRadius: 12))
				} else {
					Image(systemName: options.kind == .audio ? "waveform" : "doc.fill")
						.font(.largeTitle)
						.foregroundStyle(.tint)
				}
			}
			.overlay {
				if options.kind == .video {
					Image(systemName: "play.fill")
						.font(.title2)
						.frame(width: 52, height: 52)
						.background(.regularMaterial, in: .circle)
				}
			}
			.frame(maxWidth: .infinity)
			.frame(height: isVisual ? 200 : 80)
			.contentShape(.rect)
		}
		.buttonStyle(.plain)
		.accessibilityLabel("Preview")
	}

	private var conversionSection: some View {
		Section("Conversion") {
			Picker("Format", selection: $options.encoding) {
				Text("Original").tag(UploadOptions.Encoding?.none)
				ForEach(options.availableEncodings, id: \.self) { Text($0.title).tag(Optional($0)) }
			}
			if options.canResize {
				slider("Resize", value: $options.resizePercent, description: "\(options.resizePercent)%")
			}
			if let size = options.resizedDimensions {
				LabeledContent("Dimensions", value: "\(Int(size.width))×\(Int(size.height))")
			}
			if let encoding = options.encoding, encoding.hasQuality {
				slider(
					"Quality", value: $options.quality,
					description: encoding == .webp && options.quality == 100 ? "Lossless" : "\(options.quality)%"
				)
			}
		}
	}

	private func slider(_ title: String, value: Binding<Int>, description: String) -> some View {
		VStack(alignment: .leading, spacing: 4) {
			LabeledContent(title, value: description).monospacedDigit().accessibilityHidden(true)
			Slider(value: Binding { Double(value.wrappedValue) } set: { value.wrappedValue = Int($0.rounded()) }, in: 1...100) {
				Text(title)
			}
			.accessibilityValue(description)
		}
	}

	private func loadFile() async {
		guard let file = attachment.file else {
			return
		}
		async let dimensions = Self.dimensions(of: file, kind: options.kind)
		let request = QLThumbnailGenerator.Request(
			fileAt: file, size: CGSize(width: 400, height: 200), scale: displayScale, representationTypes: .thumbnail
		)
		thumbnail = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).uiImage
		options.dimensions = await dimensions
	}

	/// Returns the size after applying the rotation in the metadata, like the backend does before resizing.
	private nonisolated static func dimensions(of file: URL, kind: UploadOptions.Kind) async -> CGSize? {
		switch kind {
		case .image:
			guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
				let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
				let width = properties[kCGImagePropertyPixelWidth] as? Double,
				let height = properties[kCGImagePropertyPixelHeight] as? Double else {
				return nil
			}
			let orientation = properties[kCGImagePropertyOrientation] as? UInt32 ?? 1
			return orientation > 4 ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
		case .video:
			guard let track = try? await AVURLAsset(url: file).loadTracks(withMediaType: .video).first,
				let (size, transform) = try? await track.load(.naturalSize, .preferredTransform) else {
				return nil
			}
			let rotated = CGRect(origin: .zero, size: size).applying(transform)
			return CGSize(width: rotated.width.rounded(), height: rotated.height.rounded())
		case .audio, .file:
			return nil
		}
	}
}
