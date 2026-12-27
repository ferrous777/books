import SpeechKit
import SpeechKitUI
import SwiftUI
import SwiftUIKit

/// Voice and speed for reading aloud. A new voice reads at once, a new speed on closing.
///
/// A neural (Kokoro) voice needs a model that is downloaded once. Choosing one starts the
/// download, and the sheet shows how far it has got, or why it failed and a way to try again.
struct VoiceSettingsView: View {
    let language: String
    let preferences: VoicePreferences
    let catalog: VoiceCatalog
    var model: KokoroModel = .shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Voice", selection: selection) {
                        Text("System default").tag(String?.none)
                        ForEach(catalog.voices(for: language)) { voice in
                            Text(VoicePicker.label(for: voice)).tag(Optional(voice.id))
                        }
                    }
                    .accessibilityIdentifier("voice.picker")
                    if let missing = missingVoiceNote {
                        Text(missing)
                            .textStyle(.caption, color: .secondary)
                            .accessibilityIdentifier("voice.missing")
                    }
                    modelStatus
                } footer: {
                    Text("The Kokoro voices are neural voices that run on this device. They share one model (\(VoiceModelStatus.downloadSize)), downloaded the first time one is chosen. While you use another app they read on for up to about \(Int(ReadAloudModel.secondsAhead / 60)) minutes, then wait until you open Books. Locking the device stops any voice.")
                }
                Section("Speed") {
                    SpeechRateSlider(preferences: preferences)
                }
                Section {
                    Text("Download more voices in Settings, under Accessibility, Spoken Content.")
                        .textStyle(.caption, color: .secondary)
                }
            }
            .navigationTitle("Voice and speed")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            // Choosing a neural voice fetches its model now, rather than when it first speaks.
            .task(id: preferences.voiceIdentifier(for: language)) {
                guard status == .notDownloaded else { return }
                await download()
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var selection: Binding<String?> {
        Binding(
            get: { preferences.voiceIdentifier(for: language) },
            set: { preferences.setVoiceIdentifier($0, for: language) })
    }

    /// Says which voice reads when the chosen one has been removed from the device.
    private var missingVoiceNote: String? {
        guard let id = preferences.voiceIdentifier(for: language), catalog.voice(id: id) == nil else { return nil }
        let best = catalog.bestInstalledVoice(for: language, neuralModelIsReady: VoiceModelStatus.neuralVoicesCanStandIn(modelIsReady: model.isReady))
        return "The voice you chose is no longer on this device. "
            + (best.map { "\(VoicePicker.label(for: $0)) reads until you choose another." } ?? "Choose another.")
    }

    private var status: VoiceModelStatus {
        VoiceModelStatus(voiceID: preferences.voiceIdentifier(for: language), model: model.state)
    }

    @ViewBuilder
    private var modelStatus: some View {
        switch status {
        case .none:
            EmptyView()
        case .notDownloaded, .ready:
            if let message = status.message {
                Text(message)
                    .textStyle(.caption, color: .secondary)
                    .accessibilityIdentifier("voice.modelStatus")
            }
        case .downloading(let progress):
            ProgressView(value: progress) {
                Text(status.message ?? "")
                    .textStyle(.caption, color: .secondary)
            }
            .accessibilityIdentifier("voice.modelStatus")
        case .failed(let message):
            VStack(alignment: .leading, spacing: 4) {
                Label("The voice model was not downloaded", systemImage: "exclamationmark.triangle")
                    .textStyle(.caption, color: .danger)
                Text(message)
                    .textStyle(.caption, color: .secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("voice.modelStatus")
            Button("Try again") { Task { await download() } }
        }
    }

    /// Fetches the model. A failure is kept in the model's state, which the sheet shows
    /// with a way to try again, so there is nothing more to do with it here.
    private func download() async {
        do {
            try await model.prepare()
        } catch {
            return
        }
    }
}
