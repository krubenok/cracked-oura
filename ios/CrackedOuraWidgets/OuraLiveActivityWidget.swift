import ActivityKit
import SwiftUI
import UIKit
import WidgetKit

struct OuraLiveActivityWidget: Widget {
    private let rose = Color(red: 0.984, green: 0.443, blue: 0.522)
    private let amber = Color(red: 0.984, green: 0.749, blue: 0.141)
    private let emerald = Color(red: 0.204, green: 0.827, blue: 0.600)

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: OuraLiveActivityAttributes.self) { context in
            // Adaptive Lock Screen / StandBy Live Activity Banner
            LiveActivityBannerView(context: context)
                .activityBackgroundTint(
                    Color(UIColor { traits in
                        traits.userInterfaceStyle == .dark
                            ? UIColor(red: 0.075, green: 0.098, blue: 0.145, alpha: 0.92)
                            : UIColor(white: 1.0, alpha: 0.94)
                    })
                )
                .activitySystemActionForegroundColor(
                    Color(UIColor { traits in
                        traits.userInterfaceStyle == .dark ? .white : UIColor(red: 0.059, green: 0.090, blue: 0.165, alpha: 1)
                    })
                )
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 5) {
                        Image(systemName: "heart.fill").foregroundStyle(rose)
                        Text(context.state.restingHeartRate.map { "\($0)" } ?? "—")
                            .font(.system(size: 18, weight: .bold, design: .rounded).monospacedDigit())
                        Text("RHR").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    HStack(spacing: 5) {
                        Image(systemName: "flame.fill").foregroundStyle(amber)
                        Text("\(context.state.activeCalories)")
                            .font(.system(size: 18, weight: .bold, design: .rounded).monospacedDigit())
                        Text("kcal").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Label("\(context.state.steps.formatted()) steps", systemImage: "figure.walk")
                            .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(emerald)
                        Spacer()
                        if let bat = context.state.batteryLevel {
                            Text("Battery \(bat)%")
                                .font(.system(size: 12, weight: .medium).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, 4)
                }
            } compactLeading: {
                HStack(spacing: 3) {
                    Image(systemName: "heart.fill").font(.system(size: 10)).foregroundStyle(rose)
                    Text(context.state.restingHeartRate.map { "\($0)" } ?? "—")
                        .font(.system(size: 12, weight: .bold, design: .rounded).monospacedDigit())
                }
            } compactTrailing: {
                HStack(spacing: 3) {
                    Image(systemName: "flame.fill").font(.system(size: 10)).foregroundStyle(amber)
                    Text("\(context.state.activeCalories)")
                        .font(.system(size: 12, weight: .bold, design: .rounded).monospacedDigit())
                }
            } minimal: {
                Image(systemName: "heart.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(rose)
            }
        }
    }
}

private struct LiveActivityBannerView: View {
    @Environment(\.colorScheme) var colorScheme
    let context: ActivityViewContext<OuraLiveActivityAttributes>

    private var textPrimary: Color {
        colorScheme == .dark
            ? Color(red: 0.945, green: 0.961, blue: 0.976)
            : Color(red: 0.059, green: 0.090, blue: 0.165)
    }

    private var textMuted: Color {
        colorScheme == .dark
            ? Color(red: 0.620, green: 0.682, blue: 0.765)
            : Color(red: 0.392, green: 0.455, blue: 0.545)
    }

    private var rose: Color {
        colorScheme == .dark
            ? Color(red: 0.984, green: 0.443, blue: 0.522)
            : Color(red: 0.882, green: 0.114, blue: 0.282)
    }

    private var amber: Color {
        colorScheme == .dark
            ? Color(red: 0.984, green: 0.749, blue: 0.141)
            : Color(red: 0.851, green: 0.467, blue: 0.024)
    }

    private var emerald: Color {
        colorScheme == .dark
            ? Color(red: 0.204, green: 0.827, blue: 0.600)
            : Color(red: 0.020, green: 0.588, blue: 0.412)
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                HStack(spacing: 6) {
                    Circle()
                        .strokeBorder(emerald, lineWidth: 2.5)
                        .frame(width: 14, height: 14)
                    Text(context.attributes.ringName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(textPrimary)
                }
                Spacer()
                if let bat = context.state.batteryLevel {
                    Text("\(bat)%")
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(emerald)
                }
            }

            HStack(spacing: 0) {
                bannerStat(
                    icon: "heart.fill",
                    color: rose,
                    value: context.state.restingHeartRate.map { "\($0)" } ?? "—",
                    unit: "bpm RHR"
                )
                Spacer()
                bannerStat(
                    icon: "flame.fill",
                    color: amber,
                    value: "\(context.state.activeCalories)",
                    unit: "active kcal"
                )
                Spacer()
                bannerStat(
                    icon: "figure.walk",
                    color: emerald,
                    value: context.state.steps.formatted(),
                    unit: "steps"
                )
            }
        }
        .padding(16)
    }

    private func bannerStat(icon: String, color: Color, value: String, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 11)).foregroundStyle(color)
                Text(value)
                    .font(.system(size: 20, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(textPrimary)
            }
            Text(unit)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(textMuted)
        }
    }
}
