import AppKit
import SwiftUI

/// Окно настроек: все функции острова в одном месте.
enum SettingsWindow {
    private static var window: NSWindow?

    static func show(model: IslandModel) {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 700),
                             styleMask: [.titled, .closable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "Dynamic Island"
            w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: SettingsView(model: model))
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct SettingsView: View {
    @ObservedObject var model: IslandModel
    @State private var refresh = 0

    var body: some View {
        Form {
            Section("Features") {
                ForEach(Feature.allCases.filter { $0 != .liquidGlass }) { f in
                    Toggle(f.title, isOn: binding(f))
                }
            }

            Section("Pixel buddy") {
                BuddyLookEditor()
            }

            Section("Appearance") {
                if #available(macOS 26, *) {
                    Toggle("Liquid Glass", isOn: $model.liquidGlass)
                }
                Picker("Unlock animation", selection: Binding(
                    get: { UnlockStyle.current },
                    set: { UnlockStyle.current = $0; refresh += 1 }
                )) {
                    Text("Lock").tag(UnlockStyle.lock)
                    Text("Fingerprint").tag(UnlockStyle.fingerprint)
                }
            }

            Section("System") {
                Toggle("Launch at login", isOn: Binding(
                    get: { _ = refresh; return LaunchAgent.isEnabled },
                    set: { $0 ? LaunchAgent.enable() : LaunchAgent.disable(); refresh += 1 }
                ))
                if !model.notificationsAllowed {
                    Button("Allow Accessibility (for notifications and keys)…") {
                        NSWorkspace.shared.open(URL(string:
                            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                    }
                }
            }

            Section {
                HStack {
                    Text("Clipboard history: \(model.clipboard.entries.count) items")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Clear") { model.clipboard.clear() }
                }
                HStack {
                    Text("Focus sessions today: \(model.timer.focusToday)")
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 440, height: 700)
    }

    private func binding(_ f: Feature) -> Binding<Bool> {
        Binding(get: { _ = refresh; return f.isOn },
                set: { f.isOn = $0; refresh += 1; model.objectWillChange.send(); FlyController.shared?.refresh() })
    }
}

/// Внешность человечка: кожа, волосы, футболка, очки — с живым превью.
struct BuddyLookEditor: View {
    @State private var look = BuddyLook.current

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(spacing: 6) {
                Image(decorative: look.image(.wave), scale: 1)
                    .resizable().interpolation(.none)
                    .frame(width: 64, height: 80)
                Text("Preview").font(.caption).foregroundStyle(.secondary)
            }
            .frame(width: 90)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.25)))

            VStack(alignment: .leading, spacing: 8) {
                Picker("Character", selection: $look.character) {
                    ForEach(BuddyCharacter.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                if look.character == .popKing {
                    Picker("Outfit", selection: Binding(
                        get: { look.fixedOutfit },
                        set: { look.fixedOutfit = $0; if let o = $0 { look.outfit = o } }
                    )) {
                        Text("Change with every song").tag(PopOutfit?.none)
                        ForEach(PopOutfit.allCases, id: \.self) { Text($0.title).tag(PopOutfit?.some($0)) }
                    }
                    Text("Sings and moonwalks while music is playing.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    swatches("Skin", BuddyLook.skins, selected: look.skin) { look.skin = $0 }
                    swatches("Hair", BuddyLook.hairs, selected: look.hair) { look.hair = $0 }
                    swatches("Shirt", BuddyLook.shirts, selected: look.shirt) { look.shirt = $0 }
                    Toggle("Glasses", isOn: $look.glasses)
                }
            }
        }
        .onChange(of: look) { _, l in BuddyLook.current = l }
    }

    private func swatches(_ title: String, _ items: [(String, NSColor)], selected: Int,
                          set: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 6) {
            Text(title).frame(width: 40, alignment: .leading)
            ForEach(items.indices, id: \.self) { i in
                Circle()
                    .fill(Color(nsColor: items[i].1))
                    .frame(width: 20, height: 20)
                    .overlay(Circle().stroke(selected == i ? Color.accentColor : .white.opacity(0.3),
                                             lineWidth: selected == i ? 2.5 : 1))
                    .help(items[i].0)
                    .onTapGesture { set(i) }
            }
        }
    }
}
