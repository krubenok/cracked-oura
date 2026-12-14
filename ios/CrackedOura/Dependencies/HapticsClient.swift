import ComposableArchitecture
import UIKit

@DependencyClient
public struct HapticsClient: Sendable {
    public var lightTap: @Sendable () async -> Void
    public var mediumTap: @Sendable () async -> Void
    public var selectionTick: @Sendable () async -> Void
    public var success: @Sendable () async -> Void
    public var error: @Sendable () async -> Void
}

extension HapticsClient: DependencyKey {
    public static let liveValue = HapticsClient(
        lightTap: { @MainActor in
            let gen = UIImpactFeedbackGenerator(style: .light)
            gen.prepare()
            gen.impactOccurred()
        },
        mediumTap: { @MainActor in
            let gen = UIImpactFeedbackGenerator(style: .medium)
            gen.prepare()
            gen.impactOccurred()
        },
        selectionTick: { @MainActor in
            let gen = UISelectionFeedbackGenerator()
            gen.prepare()
            gen.selectionChanged()
        },
        success: { @MainActor in
            let gen = UINotificationFeedbackGenerator()
            gen.prepare()
            gen.notificationOccurred(.success)
        },
        error: { @MainActor in
            let gen = UINotificationFeedbackGenerator()
            gen.prepare()
            gen.notificationOccurred(.error)
        }
    )

    public static let testValue = HapticsClient()
}

extension DependencyValues {
    public var haptics: HapticsClient {
        get { self[HapticsClient.self] }
        set { self[HapticsClient.self] = newValue }
    }
}
