import SwiftUI
import RoomScanCore

struct WallTabletHUD: View {
    var now: Date
    var showClock: Bool
    var weatherText: String?
    var eventText: String?

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            if showClock {
                Text(KioskHUD.clockText(now: now))
                    .font(.title3.monospacedDigit().weight(.semibold))
                    .foregroundStyle(Theme.chalk)
            }
            if let weatherText {
                Text(weatherText)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Theme.mist)
            }
            if let eventText {
                Text(eventText)
                    .font(.caption)
                    .foregroundStyle(Theme.mist)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}
