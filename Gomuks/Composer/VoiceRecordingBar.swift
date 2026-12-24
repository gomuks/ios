import SwiftUI

struct VoiceRecordingBar: View {
	let recorder: VoiceRecorder
	let finish: () -> Void

	var body: some View {
		HStack(spacing: 10) {
			Button("Delete recording", systemImage: "trash", role: .destructive) {
				withAnimation(.snappy) { recorder.cancel() }
			}
			.foregroundStyle(.red)
			.frame(width: 44, height: 44)
			Text(Duration.seconds(recorder.duration), format: .time(pattern: .minuteSecond))
				.font(.callout.monospacedDigit())
			HStack(spacing: 2) {
				ForEach(Array(recorder.levels.enumerated()), id: \.offset) { _, level in
					Capsule()
						.fill(.tint)
						.frame(width: 3, height: 3 + level * 23)
				}
			}
			.frame(maxWidth: .infinity, maxHeight: 26, alignment: .trailing)
			.clipped()
			.accessibilityHidden(true)
			Button("Finish recording", systemImage: "stop.circle.fill") {
				withAnimation(.snappy, finish)
			}
			.font(.title)
			.foregroundStyle(.tint)
			.frame(width: 44, height: 44)
		}
		.labelStyle(.iconOnly)
		.buttonStyle(.plain)
	}
}
