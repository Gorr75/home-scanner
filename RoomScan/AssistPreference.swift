import Foundation

enum AssistSpeechPath: String, CaseIterable, Identifiable {
    case onDevice
    case homeAssistant

    var id: String { rawValue }

    var title: String {
        switch self {
        case .onDevice: return "On this device"
        case .homeAssistant: return "Home Assistant speech-to-text"
        }
    }
}

enum AssistPreference {
    static let speechPathKey = "se.jansson.homescan.assist.speechPath"
    static let wakeWordKey = "se.jansson.homescan.assist.wakeWord"

    static var speechPath: AssistSpeechPath {
        let raw = UserDefaults.standard.string(forKey: speechPathKey) ?? AssistSpeechPath.onDevice.rawValue
        return AssistSpeechPath(rawValue: raw) ?? .onDevice
    }

    static var wakeWordEnabled: Bool {
        UserDefaults.standard.bool(forKey: wakeWordKey)
    }
}
