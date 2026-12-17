import Foundation
import CoreAudio
import CoreMediaIO

/// Индикатор приватности, как на iPhone: камера (зелёная точка) и микрофон (оранжевая).
/// Работает на слушателях CoreAudio / CoreMediaIO — без опроса.
final class PrivacyMonitor: ObservableObject {
    @Published private(set) var micInUse = false
    @Published private(set) var cameraInUse = false

    var isActive: Bool { micInUse || cameraInUse }

    private var micDevice = AudioObjectID(kAudioObjectUnknown)
    private var micListener: AudioObjectPropertyListenerBlock?
    private var cameraDevices: [CMIOObjectID] = []

    init() {
        bindMic()
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main) { [weak self] _, _ in
            self?.bindMic()
        }

        bindCameras()
        var devs = Self.cmioAddress(CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices))
        CMIOObjectAddPropertyListenerBlock(CMIOObjectID(kCMIOObjectSystemObject), &devs, .main) { [weak self] _, _ in
            self?.bindCameras()
        }
    }

    // MARK: Микрофон

    private static var runningAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)

    private func bindMic() {
        if let block = micListener {
            AudioObjectRemovePropertyListenerBlock(micDevice, &Self.runningAddress, .main, block)
        }
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        micDevice = id

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.readMic() }
        micListener = block
        AudioObjectAddPropertyListenerBlock(micDevice, &Self.runningAddress, .main, block)
        readMic()
    }

    private func readMic() {
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        AudioObjectGetPropertyData(micDevice, &Self.runningAddress, 0, nil, &size, &running)
        let v = running != 0
        if v != micInUse { micInUse = v }
    }

    // MARK: Камера

    private static func cmioAddress(_ selector: CMIOObjectPropertySelector) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: selector,
                                  mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                  mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }

    private func bindCameras() {
        var addr = Self.cmioAddress(CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices))
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(CMIOObjectID(kCMIOObjectSystemObject), &addr, 0, nil, &size) == 0 else { return }
        let count = Int(size) / MemoryLayout<CMIOObjectID>.size
        var ids = [CMIOObjectID](repeating: 0, count: count)
        var used: UInt32 = 0
        CMIOObjectGetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &addr, 0, nil, size, &used, &ids)

        for id in ids where !cameraDevices.contains(id) {
            var running = Self.cmioAddress(CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere))
            CMIOObjectAddPropertyListenerBlock(id, &running, .main) { [weak self] _, _ in self?.readCameras() }
        }
        cameraDevices = ids
        readCameras()
    }

    private func readCameras() {
        var any = false
        for id in cameraDevices {
            var addr = Self.cmioAddress(CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere))
            var running: UInt32 = 0
            var used: UInt32 = 0
            if CMIOObjectGetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &running) == 0,
               running != 0 { any = true }
        }
        if any != cameraInUse { cameraInUse = any }
    }
}
