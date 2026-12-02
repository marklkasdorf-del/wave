import CoreAudio

/// Reads the current output volume (0...1) for the HUD bar. Returns nil if the device has no
/// readable volume (some HDMI/USB outputs); the HUD then just says "Volume up/down".
enum SystemVolume {
    static func level() -> Double? {
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else { return nil }
        // Try the main element, then channels 1 and 2 (averaged).
        func read(_ element: UInt32) -> Float32? {
            var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
                                               mScope: kAudioDevicePropertyScopeOutput, mElement: element)
            guard AudioObjectHasProperty(device, &a) else { return nil }
            var v: Float32 = 0
            var sz = UInt32(MemoryLayout<Float32>.size)
            return AudioObjectGetPropertyData(device, &a, 0, nil, &sz, &v) == noErr ? v : nil
        }
        if let v = read(kAudioObjectPropertyElementMain) { return Double(v) }
        let ch = [read(1), read(2)].compactMap { $0 }
        return ch.isEmpty ? nil : Double(ch.reduce(0, +) / Float32(ch.count))
    }
}
