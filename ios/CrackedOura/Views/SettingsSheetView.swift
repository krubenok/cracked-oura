import ComposableArchitecture
import SwiftUI

struct SettingsSheetView: View {
    @Bindable var store: StoreOf<AppFeature>
    @AppStorage("refreshSchedule") private var refreshSchedule = "No refresh requested yet"
    @AppStorage("refreshOutcome") private var refreshOutcome = "No background run recorded"
    @AppStorage("checkRingFeatures") private var checkRingFeatures = false
    @AppStorage("ringFeatureModes") private var ringFeatureModes = ""
    @State private var url = DeviceSettings.workerURL
    @State private var token = DeviceSettings.syncToken
    @State private var key = DeviceSettings.ringKey
    @State private var tag = DeviceSettings.ringTag
    @State private var weightLbs: Double = 195
    @State private var heightFeet: Int = 6
    @State private var heightInches: Int = 1

    var body: some View {
        NavigationStack {
            Form {
                Section("Body Profile") {
                    HStack {
                        Text("Weight")
                        Spacer()
                        TextField("lbs", value: $weightLbs, format: .number)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 70)
                        Text("lbs").foregroundStyle(.secondary)
                    }
                    Picker("Height (ft)", selection: $heightFeet) {
                        ForEach(4...7, id: \.self) { Text("\($0) ft").tag($0) }
                    }
                    Picker("Height (in)", selection: $heightInches) {
                        ForEach(0...11, id: \.self) { Text("\($0) in").tag($0) }
                    }
                    Button("Update Profile") {
                        store.send(.saveProfile(weightLbs: weightLbs, heightFeet: heightFeet, heightInches: heightInches))
                    }
                    .foregroundStyle(Theme.emerald)
                }

                HealthSettings()
                HealthExportSettings(date: store.selectedDateKey)

                Section("Background sync") {
                    if UIApplication.shared.backgroundRefreshStatus != .available {
                        Text("Background App Refresh is unavailable. Check Settings and Low Power Mode.")
                            .foregroundStyle(Theme.amber)
                    }
                    SyncSettings()
                    Text(refreshSchedule)
                    Text(refreshOutcome)
                    Text("iOS decides when to run background refresh. Reopening the app after a minute also triggers a sync.")
                        .font(.footnote).foregroundStyle(.secondary)
                }

                Section("Live Activity & Widgets") {
                    Toggle(
                        "Pin Live Activity (Lock Screen & Dynamic Island)",
                        isOn: Binding(
                            get: { store.isLiveActivityActive },
                            set: { _ in store.send(.toggleLiveActivity) }
                        )
                    )
                    .tint(Theme.emerald)
                }

                if store.ring?.version?.firmware == "2.2.14" && !store.ringAuthKeyHex.isEmpty {
                    Section("Ring sensor modes") {
                        Toggle("Read modes on next sync", isOn: $checkRingFeatures)
                        if !ringFeatureModes.isEmpty {
                            Text(ringFeatureModes).font(.caption.monospacedDigit())
                        }
                        Text("These modes describe the last sensor configuration check. They do not establish whether a measurement was recorded.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }

                Section("Cloudflare Sync & Ring Security") {
                    if let message = store.errorMessage {
                        Text(message).font(.footnote).foregroundStyle(Theme.amber)
                    }
                    TextField("Worker URL", text: $url)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Sync Token", text: $token)
                    SecureField("Ring AES-128 Key (32 hex)", text: $key)
                    TextField("Locked Ring Tag (e.g. 59)", text: $tag)
                        .textInputAutocapitalization(.never)
                }
            }
            .navigationTitle("Ring Settings")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                weightLbs = store.profile.weightLbs
                heightFeet = store.profile.heightFeet
                heightInches = store.profile.heightInches
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { store.send(.setSettingsPresented(false)) }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save") { store.send(.saveSettings(url, token, key, tag)) }
                        .fontWeight(.semibold)
                }
            }
        }
    }
}
