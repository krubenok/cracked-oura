import SwiftUI
import WidgetKit

@main
struct CrackedOuraWidgetBundle: WidgetBundle {
    var body: some Widget {
        OuraMetricsWidget()
        OuraLiveActivityWidget()
    }
}
