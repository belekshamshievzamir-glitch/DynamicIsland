import AppKit

/// Показ окна поверх экрана блокировки.
///
/// macOS не пускает обычные окна на экран блокировки. Через приватный SkyLight.framework
/// создаём отдельное «пространство» с абсолютным уровнем 400 (выше экрана блокировки)
/// и переносим туда окно. Тот же приём используют Boring Notch и Alcove.
/// Это только отображение — на сам вход в систему окно никак не влияет.
enum LockScreenSpace {
    private typealias MainConnectionID = @convention(c) () -> Int32
    private typealias SpaceCreate = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias SpaceSetAbsoluteLevel = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias ShowSpaces = @convention(c) (Int32, CFArray) -> Int32
    private typealias AddWindows = @convention(c) (Int32, Int32, CFArray, Int32) -> Int32

    private static let lib = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW)

    private static func sym<T>(_ name: String, _ type: T.Type) -> T? {
        guard let lib, let p = dlsym(lib, name) else { return nil }
        return unsafeBitCast(p, to: type)
    }

    private static func makeSpace(level: Int32) -> (connection: Int32, id: Int32)? {
        guard let main = sym("SLSMainConnectionID", MainConnectionID.self),
              let create = sym("SLSSpaceCreate", SpaceCreate.self),
              let setLevel = sym("SLSSpaceSetAbsoluteLevel", SpaceSetAbsoluteLevel.self),
              let show = sym("SLSShowSpaces", ShowSpaces.self)
        else { return nil }
        let cid = main()
        let id = create(cid, 1, 0)
        guard id != 0 else { return nil }
        _ = setLevel(cid, id, level)
        _ = show(cid, [id] as CFArray)
        return (cid, id)
    }

    /// Выше экрана блокировки (он на уровне 300).
    private static let lockSpace = makeSpace(level: 400)
    /// Обычный уровень: не сдвигается при листании рабочих столов, но и не виден на экране блокировки.
    private static let desktopSpace = makeSpace(level: 0)

    private static func add(_ window: NSWindow, to space: (connection: Int32, id: Int32)?) -> Bool {
        guard let space, window.windowNumber > 0,
              let add = sym("SLSSpaceAddWindowsAndRemoveFromSpaces", AddWindows.self)
        else { return false }
        return add(space.connection, space.id, [window.windowNumber] as CFArray, 7) == 0
    }

    /// Окно над экраном блокировки. false — если система не дала.
    @discardableResult
    static func attach(_ window: NSWindow) -> Bool { add(window, to: lockSpace) }

    /// Закрепить окно: при переключении рабочих столов оно остаётся на месте.
    @discardableResult
    static func pin(_ window: NSWindow) -> Bool { add(window, to: desktopSpace) }

    /// Для диагностики: в каких пространствах окно на самом деле.
    static func report(_ window: NSWindow) -> String {
        typealias Copy = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
        guard let s = desktopSpace, let copy = sym("SLSCopySpacesForWindows", Copy.self) else { return "n/a" }
        let got = copy(s.connection, 7, [window.windowNumber] as CFArray)?.takeRetainedValue() as? [Int] ?? []
        return "window=\(window.windowNumber) pinned=\(s.id) spaces=\(got)"
    }
}
