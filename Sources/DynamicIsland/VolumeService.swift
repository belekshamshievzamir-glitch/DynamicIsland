import AppKit
import CoreAudio
import AudioToolbox

/// Громкость системного вывода.
/// - Клавиши громкости перехватываются (CGEventTap, нужен Универсальный доступ):
///   остров сам меняет громкость, и системный индикатор не появляется.
/// - Изменения из Пункта управления, AirPods и т. п. ловим слушателем CoreAudio.
final class VolumeService: ObservableObject {
    @Published private(set) var volume: Float = 0
    @Published private(set) var muted = false

    /// Громкость изменилась — показать индикатор.
    var onChange: (() -> Void)?
    /// Клавиши яркости (true — ярче). Если задано — клавиши перехватываются.
    var onBrightnessKey: ((Bool) -> Void)?

    private static let keysKey = "volumeKeysInIsland"
    /// Перехватывать клавиши громкости (иначе показывается системный индикатор).
    var handlesKeys: Bool {
        get { UserDefaults.standard.object(forKey: Self.keysKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.keysKey) }
    }

    private var device = AudioObjectID(kAudioObjectUnknown)
    private var deviceListener: AudioObjectPropertyListenerBlock?
    private var tap: CFMachPort?
    private var tapRetry: Timer?

    private static let step: Float = 1.0 / 16.0
    private static let fineStep: Float = 1.0 / 64.0

    init() {
        bind(to: Self.defaultOutputDevice())

        var addr = Self.address(kAudioHardwarePropertyDefaultOutputDevice, scope: kAudioObjectPropertyScopeGlobal)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main) { [weak self] _, _ in
            self?.bind(to: Self.defaultOutputDevice())
        }

        startKeyTap()
    }

    // MARK: Публичное управление

    func set(volume v: Float) {
        let v = min(max(v, 0), 1)
        var value = v
        var addr = Self.volumeAddress
        if AudioObjectSetPropertyData(device, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &value) == noErr {
            volume = v
            if v > 0 && muted { setMuted(false) }
        }
    }

    func setMuted(_ m: Bool) {
        var value: UInt32 = m ? 1 : 0
        var addr = Self.muteAddress
        if AudioObjectSetPropertyData(device, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr {
            muted = m
        }
    }

    var canSetVolume: Bool {
        var addr = Self.volumeAddress
        var settable: DarwinBoolean = false
        return AudioObjectHasProperty(device, &addr)
            && AudioObjectIsPropertySettable(device, &addr, &settable) == noErr
            && settable.boolValue
    }

    // MARK: Устройство

    private func bind(to newDevice: AudioObjectID) {
        if let block = deviceListener {
            var v = Self.volumeAddress, m = Self.muteAddress
            AudioObjectRemovePropertyListenerBlock(device, &v, .main, block)
            AudioObjectRemovePropertyListenerBlock(device, &m, .main, block)
        }
        device = newDevice
        read(notify: false)

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.read(notify: true) }
        deviceListener = block
        var v = Self.volumeAddress, m = Self.muteAddress
        AudioObjectAddPropertyListenerBlock(device, &v, .main, block)
        AudioObjectAddPropertyListenerBlock(device, &m, .main, block)
    }

    private func read(notify: Bool) {
        var v: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        var addr = Self.volumeAddress
        let gotVolume = AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &v) == noErr

        var m: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        var maddr = Self.muteAddress
        let gotMute = AudioObjectGetPropertyData(device, &maddr, 0, nil, &size, &m) == noErr

        let newVolume = gotVolume ? v : volume
        let newMuted = gotMute ? m != 0 : muted
        let changed = abs(newVolume - volume) > 0.001 || newMuted != muted
        volume = newVolume
        muted = newMuted
        if notify && changed { onChange?() }
    }

    private static func defaultOutputDevice() -> AudioObjectID {
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = address(kAudioHardwarePropertyDefaultOutputDevice, scope: kAudioObjectPropertyScopeGlobal)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        return id
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioDevicePropertyScopeOutput) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    private static let volumeAddress = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
    private static let muteAddress = address(kAudioDevicePropertyMute)

    // MARK: Клавиши громкости

    private func handleKey(_ key: Int, fine: Bool) {
        let step = fine ? Self.fineStep : Self.step
        switch key {
        case 0: // громче
            if muted { setMuted(false) }
            set(volume: (volume / step).rounded() * step + step)
        case 1: // тише
            set(volume: (volume / step).rounded() * step - step)
        case 7: // без звука
            setMuted(!muted)
        default:
            return
        }
        onChange?()
    }

    private func startKeyTap() {
        guard AXIsProcessTrusted() else {
            // Разрешение может появиться позже — проверяем раз в несколько секунд.
            tapRetry?.invalidate()
            tapRetry = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] t in
                guard AXIsProcessTrusted() else { return }
                t.invalidate()
                self?.startKeyTap()
            }
            return
        }

        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let me = Unmanaged<VolumeService>.fromOpaque(refcon).takeUnretainedValue()

            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = me.tap { CGEvent.tapEnable(tap: tap, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            // NX_SYSDEFINED (14), подтип 8 — мультимедийные клавиши.
            guard type.rawValue == 14,
                  let ns = NSEvent(cgEvent: event),
                  ns.subtype.rawValue == 8
            else { return Unmanaged.passUnretained(event) }

            let key = (ns.data1 & 0xFFFF0000) >> 16
            let state = (ns.data1 & 0xFF00) >> 8   // 0xA — нажата, 0xB — отпущена

            // Яркость (2 — ярче, 3 — темнее): если остров умеет — сам меняет и показывает индикатор.
            if (key == 2 || key == 3), Feature.brightnessHUD.isOn, let handler = me.onBrightnessKey {
                if state == 0xA { DispatchQueue.main.async { handler(key == 2) } }
                return nil
            }

            guard [0, 1, 7].contains(key), me.handlesKeys, me.canSetVolume
            else { return Unmanaged.passUnretained(event) }

            if state == 0xA {
                let fine = ns.modifierFlags.contains(.option) && ns.modifierFlags.contains(.shift)
                me.handleKey(key, fine: fine)
            }
            return nil   // съедаем — системный индикатор не появится
        }

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(1 << 14),
            callback: callback,
            userInfo: refcon
        ) else {
            NSLog("DynamicIsland: failed to intercept volume keys")
            return
        }
        self.tap = tap
        let src = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }
}
