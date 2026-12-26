import Foundation

// MARK: - API Response Models (Matches Cloudflare Worker /api/state)

public struct UserTag: Codable, Equatable, Identifiable, Sendable {
    public let id: Int
    public let dayKey: String
    public let eventTimeMs: Double
    public let label: String
    public let category: String
    public let notes: String?
    public let source: String?

    public var date: Date { Date(timeIntervalSince1970: eventTimeMs / 1000.0) }
}

public struct OuraStateResponse: Codable, Equatable, Sendable {
    public let mode: String?
    public let today: String
    public let now: Double
    public let profile: UserProfile
    public let ring: RingInfo
    public internal(set) var summary: DaySummary
    public let tags: [UserTag]?
    public internal(set) var tagLabels: [String]?
    public internal(set) var recentCounts: [String: Int]?
}

public struct UserProfile: Codable, Equatable, Sendable {
    public var weightLbs: Double
    public var heightFeet: Int
    public var heightInches: Int
    public var weightKg: Double
    public var heightCm: Double

    public static let `default` = UserProfile(
        weightLbs: 195,
        heightFeet: 6,
        heightInches: 1,
        weightKg: 88.45,
        heightCm: 185.42
    )
}

public struct RingInfo: Codable, Equatable, Sendable {
    public let id: String?
    public let name: String
    public let status: String
    public let authenticated: Bool
    public let syncing: Bool
    public let rssi: Int?
    public let lastSyncAt: Double?
    public let advFlags: AdvFlags?
    public let battery: BatteryInfo?
    public let version: RingVersion?
}

public struct AdvFlags: Codable, Equatable, Sendable {
    public let onCharger: Bool
    public let fullyCharged: Bool
}

public struct BatteryInfo: Codable, Equatable, Sendable {
    public let level: Int
    public let chargeState: Int?
    public let updatedAt: Double
}

public struct RingVersion: Codable, Equatable, Sendable {
    public let api: String
    public let firmware: String
    public let bootloader: String
    public let btStack: String
    public let mac: String?
}

public struct HRZoneMinutes: Codable, Equatable, Sendable {
    public let z1: Int
    public let z2: Int
    public let z3: Int
    public let z4: Int
    public let z5: Int
}

public struct EffortBout: Codable, Equatable, Identifiable, Sendable {
    public var id: Double { startMs }
    public let startMs: Double
    public let endMs: Double
    public let durationMin: Double
    public let peakMet: Double
    public let avgMet: Double
    public let estSteps: Int
    public let estKcal: Int
    public let highIntensitySec: Int

    public var startDate: Date { Date(timeIntervalSince1970: startMs / 1000.0) }
    public var endDate: Date { Date(timeIntervalSince1970: endMs / 1000.0) }
}

public struct DayStrainBreakdown: Codable, Equatable, Sendable {
    public let rawLoad: Double
    public let activeKcalLoad: Double
    public let vigorousLoad: Double
    public let cardioLoad: Double
    public let peakMetLoad: Double
    public let workoutLoad: Double?
    public let ambientLoad: Double?
    public let workoutStrainScore: Double?
    public let ambientStrainScore: Double?
    public let workoutKcal: Int?
    public let ambientKcal: Int?
    public let workoutMinutes: Double?
    public let maxHrEst: Int
    public let hrZoneMinutes: HRZoneMinutes
    public let effortBouts: [EffortBout]
}

public struct ConfirmedActivity: Codable, Equatable, Identifiable, Sendable {
    public let id: Int
    public let dayKey: String
    public let startMs: Double
    public let endMs: Double
    public let durationMin: Double
    public let activityType: String
    public let title: String
    public let category: String
    public let intensity: String
    public let strainScore: Double
    public let rawLoad: Double
    public let activeKcal: Int
    public let avgMet: Double
    public let peakMet: Double
    public let estSteps: Int
    public let highIntensitySec: Int
    public let avgHrBpm: Int?
    public let maxHrBpm: Int?
    public let hrZoneMinutes: HRZoneMinutes?
    public let notes: String?
    public let source: String?

    public var startDate: Date { Date(timeIntervalSince1970: startMs / 1000.0) }
    public var endDate: Date { Date(timeIntervalSince1970: endMs / 1000.0) }
}

public struct DetectedActivityCandidate: Codable, Equatable, Identifiable, Sendable {
    public var id: String { candidateKey }
    public let candidateKey: String
    public let startMs: Double
    public let endMs: Double
    public let durationMin: Double
    public let suggestedType: String
    public let suggestedTitle: String
    public let confidence: String
    public let strainScore: Double
    public let estKcal: Int
    public let avgMet: Double
    public let peakMet: Double
    public let estSteps: Int
    public let highIntensitySec: Int
    public let avgHrBpm: Int?
    public let maxHrBpm: Int?
    public let hrZoneMinutes: HRZoneMinutes?

    public var startDate: Date { Date(timeIntervalSince1970: startMs / 1000.0) }
    public var endDate: Date { Date(timeIntervalSince1970: endMs / 1000.0) }
}

public struct ActivityUpsertRequest: Codable, Equatable, Sendable {
    public let dayKey: String
    public let startMs: Double
    public let endMs: Double
    public let activityType: String
    public let title: String
    public let intensity: String
    public let status: String
    public let notes: String?
    public let source: String
    public let tzOffsetMin: Int

    public init(
        dayKey: String,
        startMs: Double,
        endMs: Double,
        activityType: String,
        title: String,
        intensity: String = "moderate",
        status: String = "confirmed",
        notes: String? = nil,
        source: String = "ios",
        tzOffsetMin: Int = -TimeZone.current.secondsFromGMT() / 60
    ) {
        self.dayKey = dayKey
        self.startMs = startMs
        self.endMs = endMs
        self.activityType = activityType
        self.title = title
        self.intensity = intensity
        self.status = status
        self.notes = notes
        self.source = source
        self.tzOffsetMin = tzOffsetMin
    }
}

public struct ActivityTypeOption: Identifiable, Equatable, Sendable {
    public var id: String { type }
    public let type: String
    public let label: String
    public let emoji: String
    public let sfSymbol: String

    public static let all: [ActivityTypeOption] = [
        .init(type: "strength_training", label: "Strength", emoji: "🏋️", sfSymbol: "dumbbell.fill"),
        .init(type: "crossfit",          label: "CrossFit", emoji: "🔥", sfSymbol: "flame.fill"),
        .init(type: "hiit",              label: "HIIT",     emoji: "⚡", sfSymbol: "bolt.fill"),
        .init(type: "running",           label: "Running",  emoji: "🏃", sfSymbol: "figure.run"),
        .init(type: "cycling",           label: "Cycling",  emoji: "🚴", sfSymbol: "figure.outdoor.cycle"),
        .init(type: "rowing",            label: "Rowing",   emoji: "🚣", sfSymbol: "figure.rower"),
        .init(type: "surfing",           label: "Surfing",  emoji: "🏄", sfSymbol: "figure.surfing"),
        .init(type: "swimming",          label: "Swimming", emoji: "🏊", sfSymbol: "figure.pool.swim"),
        .init(type: "walking",           label: "Walking",  emoji: "🚶", sfSymbol: "figure.walk"),
        .init(type: "hiking",            label: "Hiking",   emoji: "🥾", sfSymbol: "figure.hiking"),
        .init(type: "yoga",              label: "Yoga",     emoji: "🧘", sfSymbol: "figure.yoga"),
        .init(type: "pilates",           label: "Pilates",  emoji: "🤸", sfSymbol: "figure.pilates"),
        .init(type: "climbing",          label: "Climbing", emoji: "🧗", sfSymbol: "figure.climbing"),
        .init(type: "boxing",            label: "Boxing",   emoji: "🥊", sfSymbol: "figure.boxing"),
        .init(type: "sports",            label: "Sports",   emoji: "🎾", sfSymbol: "figure.tennis"),
        .init(type: "skiing",            label: "Skiing",   emoji: "⛷️", sfSymbol: "figure.skiing.downhill"),
        .init(type: "sauna",             label: "Sauna",    emoji: "🧖", sfSymbol: "humidity.fill"),
        .init(type: "other",             label: "Workout",  emoji: "💪", sfSymbol: "figure.strengthtraining.traditional"),
    ]

    public static func forType(_ type: String) -> ActivityTypeOption {
        all.first { $0.type == type } ?? all.last!
    }
}

public struct DayStrainSummary: Codable, Equatable, Sendable {
    public let score: Double
    public let max: Double
    public let level: String
    public let breakdown: DayStrainBreakdown?
}

public struct ReadinessFactors: Codable, Equatable, Sendable {
    public let baseScore: Int
    public let hrvImpact: Int
    public let rhrImpact: Int
    public let tempImpact: Int
    public let sleepImpact: Int
}

public struct ReadinessSummary: Codable, Equatable, Sendable {
    public let score: Int?
    public let provisionalScore: Int?
    public let status: String
    public let isCalibrating: Bool?
    public let baselineDaysAvailable: Int?
    public let daysUntilCalibrated: Int?
    public let factors: ReadinessFactors?

    public var isCurrentlyCalibrating: Bool {
        (isCalibrating ?? false) || score == nil
    }
}

public struct RingReadings: Codable, Equatable, Sendable {
    public struct Reading: Codable, Equatable, Sendable {
        let tick: Int
        let ts: Double
        let value: Int
    }
    let pulse, steps: [Reading]
}

public struct DaytimeSummary: Codable, Equatable, Sendable {
    struct Nap: Codable, Equatable, Sendable {
        let start: Double
        let minutes: Int
    }
    let naps: [Nap]
    let quietPulse: [Int]
}

// Times use the same epoch milliseconds as the raw Worker samples. Sum and
// count are preserved so rebinning never averages averages or invents data.
public struct ChartInterval: Codable, Equatable, Sendable {
    let ts: Double
    var sum: Double
    var count: Int
    var low, high: Double
    var steps, vigorous: Int?
    var gait: Bool?

    static func combine(_ points: [Self], minutes: Int) -> [Self] {
        let size = Double(max(1, minutes)) * 60000
        var result: [Self] = []
        for point in points where point.count > 0 {
            let start = floor(point.ts / size) * size
            if let last = result.last, last.ts == start {
                let i = result.count - 1
                result[i].sum += point.sum
                result[i].count += point.count
                result[i].low = min(last.low, point.low)
                result[i].high = max(last.high, point.high)
                if let steps = point.steps { result[i].steps = (last.steps ?? 0) + steps }
                if let seconds = point.vigorous { result[i].vigorous = (last.vigorous ?? 0) + seconds }
                if let gait = point.gait { result[i].gait = last.gait == true || gait }
            } else {
                result.append(Self(ts: start, sum: point.sum, count: point.count, low: point.low, high: point.high,
                                   steps: point.steps, vigorous: point.vigorous, gait: point.gait))
            }
        }
        return result
    }
}

public struct DayTimeline: Codable, Equatable, Sendable {
    let pulse, motion, temperature: [ChartInterval]
}

public struct DaySummary: Codable, Equatable, Sendable {
    public internal(set) var timeline: DayTimeline?
    public internal(set) var isPartialDay: Bool?
    public internal(set) var motionCoveragePct: Int?
    public internal(set) var daytime: DaytimeSummary?
    public internal(set) var nightlyMedianTempF: Double?
    public internal(set) var health: RingReadings?
    public let selectedDate: String
    public let availableDates: [String]
    public let totalEvents: Int
    public let allTimeEvents: Int?
    public let maxRingTs: Int
    public let dayStrain: DayStrainSummary?
    public let readiness: ReadinessSummary?
    public let activities: [ConfirmedActivity]?
    public let detectedActivities: [DetectedActivityCandidate]?
    public let heartRate: HeartRateSummary?
    public let hrvRmssd: Int?
    public let spo2Avg: Double?
    public let breathAvg: Double?
    public let breathSource: String?
    public let sleep: SleepSummary?
    public let latestTemp: TempPoint?
    public let tempSeries: [TempPoint]
    public let motionCount: Int
    public let motionEvents: [MotionPoint]
    public let activityMets: [MetPoint]
    public let totalSteps: Int
    public let estDistanceMiles: Double
    public let activeSeconds: Int
    public let highIntensitySeconds: Int
    public let peakMet: Double
    public let activeKcal: Int
    public let totalKcal: Int

    public static let empty = DaySummary(
        selectedDate: DateFormatter.dayKey.string(from: Date()),
        availableDates: [DateFormatter.dayKey.string(from: Date())],
        totalEvents: 0,
        allTimeEvents: 0,
        maxRingTs: 0,
        dayStrain: nil,
        readiness: nil,
        activities: [],
        detectedActivities: [],
        heartRate: nil,
        hrvRmssd: nil,
        spo2Avg: nil,
        breathAvg: nil,
        breathSource: nil,
        sleep: nil,
        latestTemp: nil,
        tempSeries: [],
        motionCount: 0,
        motionEvents: [],
        activityMets: [],
        totalSteps: 0,
        estDistanceMiles: 0,
        activeSeconds: 0,
        highIntensitySeconds: 0,
        peakMet: 1.0,
        activeKcal: 0,
        totalKcal: 0
    )
}

public struct HeartRateSummary: Codable, Equatable, Sendable {
    public let latest: Int
    public let resting: Int?
    public let avg: Int
    public let min: Int
    public let max: Int
    public let beatCount: Int
    public let series: [HeartRatePoint]
}

public struct HeartRatePoint: Codable, Equatable, Identifiable, Sendable {
    public var id: Int { ringTs }
    public let ringTs: Int
    public let ts: Double
    public let bpm: Int
    public let min: Int
    public let max: Int
    public let beats: Int

    public var date: Date { Date(timeIntervalSince1970: ts / 1000.0) }
}

public struct TempPoint: Codable, Equatable, Identifiable, Sendable {
    public var id: Int { ringTs }
    public let ringTs: Int
    public let ts: Double
    public let t1: Double
    public let t2: Double
    public let t3: Double
    public let maxC: Double
    public let maxF: Double

    public var date: Date { Date(timeIntervalSince1970: ts / 1000.0) }
}

public struct MotionPoint: Codable, Equatable, Identifiable, Sendable {
    public var id: Int { ringTs }
    public let ringTs: Int
    public let ts: Double
    public let orientation: Int
    public let motionSeconds: Int
    public let rhythmicGait: Bool
    public let lowIntensity: Int
    public let highIntensity: Int
    public let estSteps: Int
    public let estMet: Double

    public var date: Date { Date(timeIntervalSince1970: ts / 1000.0) }

    public var intensityZone: String {
        if highIntensity >= 15 { return "Vigorous" }
        if rhythmicGait { return "Walking" }
        return "Resting"
    }
}

public struct MetPoint: Codable, Equatable, Sendable {
    public let ringTs: Int
    public let ts: Double
    public let met: Double
}

public struct SleepHypnogramPoint: Codable, Equatable, Identifiable, Sendable {
    public var id: Double { ts }
    public let ts: Double
    public let stage: String

    public var date: Date { Date(timeIntervalSince1970: ts / 1000.0) }
    public var stageRank: Int {
        switch stage {
        case "deep": return 0
        case "light": return 1
        case "rem": return 2
        default: return 3 // awake
        }
    }
    public var stageLabel: String {
        switch stage {
        case "deep": return "Deep"
        case "light": return "Light"
        case "rem": return "REM"
        default: return "Awake"
        }
    }
}

public struct OvernightVitalPoint: Codable, Equatable, Identifiable, Sendable {
    public var id: Double { ts }
    public let ts: Double
    public let bpm: Int
    public let hrv: Int

    public var date: Date { Date(timeIntervalSince1970: ts / 1000.0) }
}

public struct SleepSummary: Codable, Equatable, Sendable {
    public let score: Int?
    public let scoreStatus: String?
    public let durationMin: Int
    public let timeInBedMin: Int?
    public let efficiencyPct: Int?
    public let latencyMin: Int?
    public let restfulnessPct: Int?
    public let bedtimeMs: Double?
    public let wakeTimeMs: Double?
    public let lowestHrBpm: Int?
    public let lowestHrTimeMs: Double?
    public let avgHrBpm: Int?
    public let avgHrvMs: Int?
    public let peakHrvMs: Int?
    public let phases: SleepPhases
    public let totalEpochs: Int
    public let hypnogram: [SleepHypnogramPoint]?
    public let overnightVitals: [OvernightVitalPoint]?

    public var bedtimeDate: Date? { bedtimeMs.map { Date(timeIntervalSince1970: $0 / 1000.0) } }
    public var wakeDate: Date? { wakeTimeMs.map { Date(timeIntervalSince1970: $0 / 1000.0) } }
    public var lowestHrDate: Date? { lowestHrTimeMs.map { Date(timeIntervalSince1970: $0 / 1000.0) } }
}

public struct SleepPhases: Codable, Equatable, Sendable {
    public let deep: Int
    public let light: Int
    public let rem: Int
    public let awake: Int
}

// MARK: - Ingest Payload Models

public struct IngestEventPayload: Codable, Equatable, Sendable {
    public let tag: String
    public let ringTs: Int
    public let eventTimeMs: Int64
    public let dayKey: String
    public let hex: String

    public init(tag: String, ringTs: Int, eventTimeMs: Int64, dayKey: String, hex: String) {
        self.tag = tag
        self.ringTs = ringTs
        self.eventTimeMs = eventTimeMs
        self.dayKey = dayKey
        self.hex = hex
    }
}

public struct IngestStatusPayload: Codable, Equatable, Sendable {
    public let name: String?
    public let firmware: String?
    public let api: String?
    public let bootloader: String?
    public let btStack: String?
    public let mac: String?
    public let batteryLevel: Int?
    public let chargeState: Int?
    public let onCharger: Bool?
    public let fullyCharged: Bool?
    public let rssi: Int?

    public init(
        name: String? = "Oura Ring",
        firmware: String? = nil,
        api: String? = nil,
        bootloader: String? = nil,
        btStack: String? = nil,
        mac: String? = nil,
        batteryLevel: Int? = nil,
        chargeState: Int? = nil,
        onCharger: Bool? = nil,
        fullyCharged: Bool? = nil,
        rssi: Int? = nil
    ) {
        self.name = name
        self.firmware = firmware
        self.api = api
        self.bootloader = bootloader
        self.btStack = btStack
        self.mac = mac
        self.batteryLevel = batteryLevel
        self.chargeState = chargeState
        self.onCharger = onCharger
        self.fullyCharged = fullyCharged
        self.rssi = rssi
    }
}

public struct IngestRequest: Codable, Equatable, Sendable {
    public let ringId: String
    public let tzOffsetMin: Int
    public let events: [IngestEventPayload]
    public let status: IngestStatusPayload?

    public init(
        ringId: String = "0x59",
        tzOffsetMin: Int = -(TimeZone.current.secondsFromGMT() / 60),
        events: [IngestEventPayload],
        status: IngestStatusPayload?
    ) {
        self.ringId = ringId
        self.tzOffsetMin = tzOffsetMin
        self.events = events
        self.status = status
    }
}

public struct IngestResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let inserted: Int?
    public let totalEvents: Int?
    public let maxRingTs: Int?
}

// MARK: - Widget & Live Activity Snapshot

public struct WidgetMetricsSnapshot: Codable, Equatable, Sendable {
    public let restingHeartRate: Int?
    public let latestHeartRate: Int?
    public let activeCalories: Int
    public let totalCalories: Int
    public let steps: Int
    public let distanceMiles: Double
    public let batteryLevel: Int?
    public let hrvRmssd: Int?
    public let skinTempF: Double?
    public let day: String
    public let lastSyncAt: Double?
    public let sleepScore: Int?
    public let readinessScore: Int?
    public let hasData: Bool

    public var syncDate: Date? { lastSyncAt.map { Date(timeIntervalSince1970: $0 / 1000) } }

    public static func make(_ summary: DaySummary, _ ring: RingInfo?) -> Self {
        Self(restingHeartRate: summary.heartRate?.resting ?? summary.heartRate?.min,
             latestHeartRate: summary.heartRate?.latest, activeCalories: summary.activeKcal,
             totalCalories: summary.totalKcal, steps: summary.totalSteps, distanceMiles: summary.estDistanceMiles,
             batteryLevel: ring?.battery?.level, hrvRmssd: summary.hrvRmssd, skinTempF: summary.latestTemp?.maxF,
             day: summary.selectedDate, lastSyncAt: ring?.lastSyncAt, sleepScore: summary.sleep?.score,
             readinessScore: summary.readiness?.score, hasData: summary.totalEvents > 0 || summary.sleep != nil)
    }

    public static let empty = make(.empty, nil)

    public static let placeholder = WidgetMetricsSnapshot(
        restingHeartRate: 58,
        latestHeartRate: 72,
        activeCalories: 248,
        totalCalories: 1640,
        steps: 1453,
        distanceMiles: 0.72,
        batteryLevel: 93,
        hrvRmssd: 69,
        skinTempF: 91.4,
        day: DateFormatter.dayKey.string(from: Date()),
        lastSyncAt: Date().timeIntervalSince1970 * 1000,
        sleepScore: 81, readinessScore: 74, hasData: true
    )
}

// MARK: - Date Formatting Helpers

public extension DateFormatter {
    static let dayKey: DateFormatter = {
        let df = DateFormatter()
        df.calendar = Calendar(identifier: .gregorian)
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = .autoupdatingCurrent
        df.dateFormat = "yyyy-MM-dd"
        return df
    }()

    static let friendlyDay: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "EEE, MMM d"
        return df
    }()
}
