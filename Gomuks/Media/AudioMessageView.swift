import GomuksKit
import SwiftUI

struct AudioMessageView: View {
	let media: MediaContent
	@Environment(Session.self) private var session

	private var audio: AudioController { session.audio }
	private var isCurrent: Bool { media.uri != nil && audio.current == media.uri }
	private var duration: TimeInterval { (isCurrent ? audio.duration : nil) ?? media.duration ?? 0 }
	private var progress: Double { isCurrent && duration > 0 ? min(audio.position / duration, 1) : 0 }

	var body: some View {
		if let uri = media.uri, !audio.failed.contains(uri) {
			HStack(spacing: 12) {
				playButton(uri)
				VStack(alignment: .leading, spacing: 4) {
					if media.kind == .audio {
						Text(media.filename).font(.subheadline.weight(.medium)).lineLimit(1)
					}
					progressView
						.frame(height: media.waveform.isEmpty ? 8 : 28)
						.frame(maxWidth: 220)
						.contentShape(.rect)
						.overlay { GeometryReader { seekArea(width: $0.size.width) } }
					Text(isCurrent
						? "\(audio.position.durationDescription) / \(duration.durationDescription)"
						: duration.durationDescription)
						.font(.caption.monospacedDigit())
						.foregroundStyle(.secondary)
				}
			}
			.padding(.vertical, 10)
			.padding(.leading, 10)
			.padding(.trailing, 16)
			.background(.fill.tertiary, in: .rect(cornerRadius: 20))
		} else {
			FileMessageView(media: media, note: "Can't be played on this device")
		}
	}

	private func playButton(_ uri: ContentURI) -> some View {
		Button {
			audio.toggle(uri) { try await session.media.exportFile(media) }
		} label: {
			Image(systemName: isCurrent && audio.isPlaying ? "pause.fill" : "play.fill")
				.contentTransition(.symbolEffect(.replace))
				.font(.title3)
				.foregroundStyle(.white)
				.frame(width: 44, height: 44)
				.background(.tint, in: .circle)
		}
		.buttonStyle(.plain)
		.accessibilityLabel(isCurrent && audio.isPlaying ? "Pause" : "Play")
	}

	@ViewBuilder
	private var progressView: some View {
		if media.waveform.isEmpty {
			ProgressView(value: progress)
		} else {
			WaveformShape(samples: media.waveform)
				.fill(.quaternary)
				.overlay {
					WaveformShape(samples: media.waveform)
						.fill(.tint)
						.mask(alignment: .leading) {
							Rectangle().scaleEffect(x: progress, anchor: .leading)
						}
				}
		}
	}

	private func seekArea(width: Double) -> some View {
		Color.clear
			.contentShape(.rect)
			.onTapGesture { location in
				if isCurrent, width > 0 {
					audio.seek(to: location.x / width * duration)
				}
			}
	}
}

struct WaveformShape: Shape {
	let samples: [Double]

	func path(in rect: CGRect) -> Path {
		let barWidth = 2.5, spacing = 1.5
		let count = max(1, Int((rect.width + spacing) / (barWidth + spacing)))
		return Path { path in
			for index in 0..<count {
				let start = index * samples.count / count
				let end = max(start + 1, (index + 1) * samples.count / count)
				let peak = samples[start..<min(end, samples.count)].max() ?? 0
				let height = max(barWidth, peak * rect.height)
				path.addRoundedRect(
					in: CGRect(
						x: Double(index) * (barWidth + spacing), y: rect.midY - height / 2, width: barWidth, height: height
					),
					cornerSize: CGSize(width: barWidth / 2, height: barWidth / 2)
				)
			}
		}
	}
}
