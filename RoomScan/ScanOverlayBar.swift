import SwiftUI
import RoomScanCore

/// Fades the raw coloured scan against the RoomPlan model, and shows the wall-fit summary.
struct ScanOverlayBar: View {
    @Binding var modelMix: Double
    @Binding var tolerance: Double
    var summary: WallFitSummary?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text("Overlay")
                        .font(.caption.weight(.semibold))
                    Spacer(minLength: 8)
                    Text(mixLabel)
                        .font(.caption.monospacedDigit())
                }
                HStack {
                    Text("Raw scan")
                    Spacer(minLength: 8)
                    Text("RoomPlan")
                }
                .font(.caption2)
                Slider(value: $modelMix, in: 0...1)
                    .accessibilityLabel("Overlay")
                    .accessibilityValue(mixLabel)
            }
            if let summary {
                VStack(alignment: .leading, spacing: 2) {
                    Text(summary.headline)
                        .font(.caption.weight(.semibold))
                    Text(summary.detail)
                        .font(.caption2)
                    HStack {
                        Text("Tolerance \(Int(tolerance.rounded())) mm")
                            .monospacedDigit()
                        Spacer(minLength: 8)
                        Text("1–60")
                            .monospacedDigit()
                    }
                    .font(.caption2)
                    Slider(value: $tolerance, in: 1...60, step: 1)
                        .accessibilityLabel("Wall fit tolerance")
                }
            }
        }
        .foregroundStyle(Theme.chalk)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Theme.navy.opacity(0.92), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, 12)
    }

    private var mixLabel: String {
        if modelMix >= 0.995 { return "100% RoomPlan" }
        if modelMix <= 0.005 { return "0% raw scan" }
        return "\(Int((modelMix * 100).rounded()))% RoomPlan"
    }
}
