import Foundation
import SwiftUI

public enum DashboardSectionID: String, CaseIterable, Codable, Identifiable, Sendable {
    case heroRings
    case goal
    case activities
    case kpiGrid
    case sleepAnalysis
    case heartRateChart
    case effortChart
    case journal
    case tempChart

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .goal: return "Activity goal"
        case .heroRings: return "Day Strain & Readiness"
        case .activities: return "Workouts & Activities"
        case .kpiGrid: return "Daily Vitals Grid"
        case .sleepAnalysis: return "Sleep Analysis"
        case .heartRateChart: return "Heart Rate Timeline"
        case .effortChart: return "Movement & Effort"
        case .journal: return "Journal & Tags"
        case .tempChart: return "Skin Temperature Chart"
        }
    }

    public var icon: String {
        switch self {
        case .goal: return "target"
        case .heroRings: return "circle.circle"
        case .activities: return "figure.run"
        case .kpiGrid: return "square.grid.2x2"
        case .sleepAnalysis: return "bed.double.fill"
        case .heartRateChart: return "heart.fill"
        case .effortChart: return "flame.fill"
        case .journal: return "note.text"
        case .tempChart: return "thermometer.medium"
        }
    }
}

public enum KPICardID: String, CaseIterable, Codable, Identifiable, Sendable {
    case sleepScore
    case restingHR
    case hrv
    case steps
    case activeBurn
    case skinTemp

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .sleepScore: return "Sleep Score"
        case .restingHR: return "Resting HR"
        case .hrv: return "HRV (RMSSD)"
        case .steps: return "Steps"
        case .activeBurn: return "Active Burn"
        case .skinTemp: return "Skin Temperature"
        }
    }
}

public struct DashboardLayoutConfig: Codable, Equatable, Sendable {
    public var sectionOrder: [DashboardSectionID]
    public var hiddenSections: Set<DashboardSectionID>
    public var kpiOrder: [KPICardID]
    public var hiddenKPIs: Set<KPICardID>

    public static let `default` = DashboardLayoutConfig(
        sectionOrder: [
            .heroRings,
            .goal,
            .activities,
            .kpiGrid,
            .sleepAnalysis,
            .heartRateChart,
            .effortChart,
            .journal,
            .tempChart
        ],
        hiddenSections: [.tempChart],
        kpiOrder: [
            .sleepScore,
            .restingHR,
            .hrv,
            .steps,
            .activeBurn,
            .skinTemp
        ],
        hiddenKPIs: [.skinTemp]
    )

    public var visibleSections: [DashboardSectionID] {
        sectionOrder.filter { !hiddenSections.contains($0) }
    }

    public var visibleKPIs: [KPICardID] {
        kpiOrder.filter { !hiddenKPIs.contains($0) }
    }

    private static let storageKey = "oura_dashboard_layout_v1"

    public static func load() -> DashboardLayoutConfig {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              var decoded = try? JSONDecoder().decode(DashboardLayoutConfig.self, from: data)
        else {
            return .default
        }
        // Ensure any newly added enum cases are inserted safely
        if !decoded.sectionOrder.contains(.activities) {
            let insertIdx = min(1, decoded.sectionOrder.count)
            decoded.sectionOrder.insert(.activities, at: insertIdx)
        }
        if !decoded.sectionOrder.contains(.goal) {
            let afterHero = (decoded.sectionOrder.firstIndex(of: .heroRings) ?? -1) + 1
            decoded.sectionOrder.insert(.goal, at: afterHero)
        }
        for s in DashboardSectionID.allCases where !decoded.sectionOrder.contains(s) {
            decoded.sectionOrder.append(s)
        }
        for k in KPICardID.allCases where !decoded.kpiOrder.contains(k) {
            decoded.kpiOrder.append(k)
        }
        return decoded
    }

    public func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }
}
