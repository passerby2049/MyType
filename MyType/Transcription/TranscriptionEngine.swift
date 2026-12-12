// Abstract:
// Errors of the speech-to-text path.

import Foundation

enum TranscriptionError: LocalizedError {
    case couldNotDownloadModel
    case localeNotSupported

    var errorDescription: String? {
        switch self {
        case .couldNotDownloadModel: "Could not download the model."
        case .localeNotSupported: "This locale is not yet supported by SpeechAnalyzer."
        }
    }
}
