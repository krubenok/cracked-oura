import ComposableArchitecture
import SwiftUI

@main
struct CrackedOuraApp: App {
    static let store = Store(initialState: AppFeature.State()) {
        AppFeature()
    }

    var body: some Scene {
        WindowGroup {
            DashboardView(store: Self.store)
        }
    }
}
