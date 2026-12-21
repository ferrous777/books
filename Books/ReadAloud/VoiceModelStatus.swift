import Foundation
import SpeechKit

/// What the reader is told about the model the neural (Kokoro) voices speak with, which is
/// downloaded the first time one of them is chosen or used.
enum VoiceModelStatus: Equatable {
    /// The chosen voice is a system voice, which needs no model.
    case none
    /// A neural voice is chosen and its model is not on the device yet.
    case notDownloaded
    /// From 0 to 1.
    case downloading(Double)
    case ready
    /// The download failed, with the reason to show.
    case failed(String)

    /// - Parameters:
    ///   - voiceID: The voice saved for the book's language. `nil` is the system default.
    ///   - model: The state of the neural voices' model.
    init(voiceID: String?, model: KokoroModel.State) {
        guard KokoroVoice.isKokoro(voiceID) else {
            self = .none
            return
        }
        switch model {
        case .notDownloaded: self = .notDownloaded
        case .downloading(let progress): self = .downloading(min(max(progress, 0), 1))
        case .ready: self = .ready
        case .failed(let message): self = .failed(message.isEmpty ? Self.unknownFailure : message)
        }
    }

    /// The size of the download, for telling the reader before it starts.
    static let downloadSize = "327 MB"
    static let unknownFailure = "The voice model could not be downloaded."

    /// True while a reading with this voice is silent because its model is still on the way.
    var isWaiting: Bool {
        switch self {
        case .notDownloaded, .downloading: true
        case .none, .ready, .failed: false
        }
    }

    /// One line for the reader, or `nil` when there is nothing to say.
    var message: String? {
        switch self {
        case .none: nil
        case .notDownloaded: "This voice downloads its model (\(Self.downloadSize)) the first time it is used."
        case .downloading(let progress): "Downloading the voice model, \(progress.formatted(.percent.precision(.fractionLength(0))))"
        case .ready: "The voice model is on this device."
        case .failed(let message): message
        }
    }
}
