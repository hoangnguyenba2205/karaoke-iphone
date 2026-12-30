import AVFoundation

enum AudioSession {
    static func activate(recording: Bool) throws {
        let session = AVAudioSession.sharedInstance()
        if recording {
            // A2DP giữ chất lượng nhạc trên tai nghe Bluetooth; giọng thu bằng micro của iPhone.
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
        } else {
            try session.setCategory(.playback, mode: .default)
        }
        try session.setPreferredIOBufferDuration(0.01)
        try session.setActive(true)
    }

    static func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    static var hasHeadphones: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains {
            [.headphones, .bluetoothA2DP, .bluetoothLE, .bluetoothHFP, .usbAudio].contains($0.portType)
        }
    }

    static func requestMicrophone() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }
}
