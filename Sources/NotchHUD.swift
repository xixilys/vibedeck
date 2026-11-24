import Carbon.HIToolbox
import Cocoa
import Combine
import SwiftUI
import os

private let notchLog = Logger(subsystem: "io.github.xixilys.vibedeck", category: "notch")

// MARK: - Configuration

enum NotchStyle: String, CaseIterable, Identifiable {
    case menuBar
    case floatingIsland
    case topNotch
    var id: String { rawValue }
    var label: String {
        switch self {
        case .menuBar: return L("菜单栏", "Menu Bar")
        case .floatingIsland: return L("浮岛", "Island")
        case .topNotch: return L("刘海", "Notch")
        }
    }
}

enum NotchSurface: String, CaseIterable, Identifiable {
    /// White paper card with dark ink: the default since the owner found the dark hub tiring to read.
    case lightPaper
    /// Warm off-white (eye comfort).
    case warmPaper
    /// Light grey mist.
    case mistGray
    /// Light or dark following the macOS appearance.
    case followSystem
    case frostedGlass
    case tintedGlass
    case solidBlack
    var id: String { rawValue }
    /// Always-light themes (followSystem depends on the current appearance; see `NotchPalette`).
    var isLight: Bool { self == .lightPaper || self == .warmPaper || self == .mistGray }
    var label: String {
        switch self {
        case .lightPaper: return L("白底", "Light")
        case .warmPaper: return L("暖白护眼", "Warm")
        case .mistGray: return L("雾白", "Mist")
        case .followSystem: return L("跟随系统", "System")
        case .frostedGlass: return L("毛玻璃", "Frosted")
        case .tintedGlass: return L("轻透", "Translucent")
        case .solidBlack: return L("深色", "Dark")
        }
    }
}

/// Accent used for the hub's highlights (selected tab, links, pending blue). `.custom` reads `customAccentHex`.
enum NotchAccent: String, CaseIterable, Identifiable {
    case blue, teal, green, purple, orange, pink, custom
    var id: String { rawValue }
    var label: String {
        switch self {
        case .blue: return L("蓝", "Blue")
        case .teal: return L("青", "Teal")
        case .green: return L("绿", "Green")
        case .purple: return L("紫", "Purple")
        case .orange: return L("橙", "Orange")
        case .pink: return L("粉", "Pink")
        case .custom: return L("自定义", "Custom")
        }
    }
    /// (light-theme ink, dark-theme ink)
    var presetRGB: (light: (Double, Double, Double), dark: (Double, Double, Double))? {
        switch self {
        case .blue: return ((0.08, 0.42, 0.88), (0.38, 0.74, 1.0))
        case .teal: return ((0.0, 0.52, 0.56), (0.30, 0.85, 0.85))
        case .green: return ((0.06, 0.56, 0.30), (0.34, 0.86, 0.56))
        case .purple: return ((0.46, 0.28, 0.86), (0.72, 0.58, 1.0))
        case .orange: return ((0.86, 0.42, 0.02), (1.0, 0.64, 0.28))
        case .pink: return ((0.84, 0.20, 0.50), (1.0, 0.52, 0.74))
        case .custom: return nil
        }
    }
}

extension Color {
    /// `#RRGGBB` / `RRGGBB` → sRGB colour; nil for anything else.
    init?(notchHex raw: String) {
        let hex = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "#", with: "")
        guard hex.count == 6, let v = UInt32(hex, radix: 16) else { return nil }
        self = Color(.sRGB, red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255, opacity: 1)
    }

    var notchHex: String {
        guard let ns = NSColor(self).usingColorSpace(.sRGB) else { return "" }
        let r = Int(round(ns.redComponent * 255)), g = Int(round(ns.greenComponent * 255)), b = Int(round(ns.blueComponent * 255))
        return String(format: "#%02X%02X%02X", max(0, min(255, r)), max(0, min(255, g)), max(0, min(255, b)))
    }

    var notchLuminance: Double {
        guard let ns = NSColor(self).usingColorSpace(.sRGB) else { return 0 }
        return Double(0.2126 * ns.redComponent + 0.7152 * ns.greenComponent + 0.0722 * ns.blueComponent)
    }
}

enum NotchDisplayMode: String, CaseIterable, Identifiable {
    case always
    case hover
    var id: String { rawValue }
    var label: String {
        switch self {
        case .always: return L("常驻", "Always")
        case .hover: return L("隐身条", "Stealth")
        }
    }
}

enum NotchHoverExpand: String, CaseIterable, Identifiable {
    case fast
    case gentle
    case clickOnly
    var id: String { rawValue }
    var label: String {
        switch self {
        case .fast: return L("快 0.2s", "Fast 0.2s")
        case .gentle: return L("稳 0.4s", "Calm 0.4s")
        case .clickOnly: return L("仅点击", "Click only")
        }
    }
    var delay: TimeInterval? {
        switch self {
        case .fast: return 0.20
        case .gentle: return 0.40
        case .clickOnly: return nil
        }
    }
}

enum NotchScreenScope: String, CaseIterable, Identifiable {
    case all
    case active
    case single
    var id: String { rawValue }
    var label: String {
        switch self {
        case .all: return L("全部屏幕", "All displays")
        case .active: return L("跟随鼠标", "Follow cursor")
        case .single: return L("指定单屏", "Single display")
        }
    }
}

enum NotchQuotaStyle: String, CaseIterable, Identifiable {
    case overall
    case tightest
    var id: String { rawValue }
    var label: String {
        switch self {
        case .overall: return L("总剩余 %", "Overall %")
        case .tightest: return L("最紧池 %", "Tightest %")
        }
    }
}

struct NotchHotkey: Equatable {
    var keyCode: UInt32
    var modifiers: UInt32

    static let defaultSwitch = NotchHotkey(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(shiftKey | cmdKey))
    static let defaultDrawer = NotchHotkey(keyCode: UInt32(kVK_ANSI_N), modifiers: UInt32(optionKey | cmdKey))
    static let defaultJump = NotchHotkey(keyCode: UInt32(kVK_ANSI_J), modifiers: UInt32(optionKey | cmdKey))

    static let switchPresets: [NotchHotkey] = [
        NotchHotkey(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(shiftKey | cmdKey)),
        NotchHotkey(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(shiftKey | optionKey)),
        NotchHotkey(keyCode: UInt32(kVK_ANSI_Q), modifiers: UInt32(optionKey)),
        NotchHotkey(keyCode: UInt32(kVK_Tab), modifiers: UInt32(controlKey | optionKey)),
    ]

    static let drawerPresets: [NotchHotkey] = [
        NotchHotkey(keyCode: UInt32(kVK_ANSI_N), modifiers: UInt32(optionKey | cmdKey)),
        NotchHotkey(keyCode: UInt32(kVK_ANSI_N), modifiers: UInt32(shiftKey | optionKey)),
        NotchHotkey(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey)),
    ]

    static let jumpPresets: [NotchHotkey] = [
        NotchHotkey(keyCode: UInt32(kVK_ANSI_J), modifiers: UInt32(optionKey | cmdKey)),
        NotchHotkey(keyCode: UInt32(kVK_ANSI_J), modifiers: UInt32(shiftKey | optionKey)),
        NotchHotkey(keyCode: UInt32(kVK_ANSI_J), modifiers: UInt32(controlKey | optionKey)),
    ]

    var label: String {
        Self.displayString(keyCode: keyCode, modifiers: modifiers)
    }

    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var mod: UInt32 = 0
        if flags.contains(.control) { mod |= UInt32(controlKey) }
        if flags.contains(.option) { mod |= UInt32(optionKey) }
        if flags.contains(.shift) { mod |= UInt32(shiftKey) }
        if flags.contains(.command) { mod |= UInt32(cmdKey) }
        return mod
    }

    static func isValidCustom(keyCode: UInt32, modifiers: UInt32) -> Bool {
        let nonShift = UInt32(cmdKey | optionKey | controlKey)
        return (modifiers & nonShift) != 0
    }

    static func displayString(keyCode: UInt32, modifiers: UInt32) -> String {
        var s = ""
        if (modifiers & UInt32(controlKey)) != 0 { s += "⌃" }
        if (modifiers & UInt32(shiftKey)) != 0 { s += "⇧" }
        if (modifiers & UInt32(optionKey)) != 0 { s += "⌥" }
        if (modifiers & UInt32(cmdKey)) != 0 { s += "⌘" }
        s += keyName(keyCode)
        return s
    }

    static func keyName(_ keyCode: UInt32) -> String {
        switch Int(keyCode) {
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_Space: return "Space"
        case kVK_Tab: return "Tab"
        case kVK_Return: return "↩"
        case kVK_Delete: return "⌫"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_ANSI_Grave: return "`"
        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Backslash: return "\\"
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Slash: return "/"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        default: return "#\(keyCode)"
        }
    }
}

enum NotchHubTab: String, CaseIterable, Identifiable {
    case overview
    case tasks
    case quotas
    case settings
    var id: String { rawValue }
    var label: String {
        switch self {
        case .overview: return L("总览", "Overview")
        case .tasks: return L("任务观测", "Tasks")
        case .quotas: return L("额度 & 用量", "Quotas")
        case .settings: return L("设置", "Settings")
        }
    }
}

enum NotchTaskFilter: String, CaseIterable, Identifiable {
    case all
    case running
    case mac
    case wsl
    case recent
    var id: String { rawValue }
    var label: String {
        switch self {
        case .all: return L("全部", "All")
        case .running: return L("运行中", "Running")
        case .mac: return "Mac/Orca"
        case .wsl: return "WSL"
        case .recent: return L("近期/异常", "Recent/Alert")
        }
    }
}

final class NotchConfig: ObservableObject {
    static let shared = NotchConfig()

    private enum Keys {
        static let enabled = "vg.notch.enabled"
        static let style = "vg.notch.style"
        // v2: the default moved to `.lightPaper`; the old key (often `tintedGlass`) is deliberately not read any more.
        static let surface = "vg.notch.surface.v2"
        static let idleOpacity = "vg.notch.idleOpacity"
        static let displayMode = "vg.notch.displayMode"
        static let hoverExpand = "vg.notch.hoverExpand"
        static let horizontalOffset = "vg.notch.offsetX"
        static let verticalGap = "vg.notch.gapY"
        static let screenScope = "vg.notch.screenScope"
        static let pinnedScreenIndex = "vg.notch.pinnedScreenIndex"
        static let showRunning = "vg.notch.showRunning"
        static let showPending = "vg.notch.showPending"
        static let showQuota = "vg.notch.showQuota"
        static let showPoolDots = "vg.notch.showPoolDots"
        static let showTokens = "vg.notch.showTokens"
        static let quotaStyle = "vg.notch.quotaStyle"
        static let hotkeyEnabled = "vg.notch.hotkeyEnabled"
        static let switchKeyCode = "vg.notch.switchKeyCode"
        static let switchModifiers = "vg.notch.switchModifiers"
        static let drawerKeyCode = "vg.notch.drawerKeyCode"
        static let drawerModifiers = "vg.notch.drawerModifiers"
        static let mergeMenuBarIcon = "vg.notch.mergeMenuBarIcon"
        static let accent = "vg.notch.accent"
        static let customAccentHex = "vg.notch.customAccentHex"
        static let customBackgroundHex = "vg.notch.customBackgroundHex"
        static let panelOpacity = "vg.notch.panelOpacity"
        static let textContrast = "vg.notch.textContrast"
        static let soundMode = "vg.notch.soundMode"
        static let discussSound = "vg.notch.discussSound"
        static let alertSound = "vg.notch.alertSound"
        static let doneSound = "vg.notch.doneSound"
        static let soundVolume = "vg.notch.soundVolume"
        static let autoSessionChimeSec = "vg.notch.autoSessionChimeSec"
        static let systemBannerEnabled = "vg.notch.systemBannerEnabled"
        static let jumpKeyCode = "vg.notch.jumpKeyCode"
        static let jumpModifiers = "vg.notch.jumpModifiers"
    }

    private let defaults: UserDefaults

    @Published var enabled: Bool { didSet { defaults.set(enabled, forKey: Keys.enabled) } }
    @Published var style: NotchStyle { didSet { defaults.set(style.rawValue, forKey: Keys.style) } }
    @Published var surface: NotchSurface { didSet { defaults.set(surface.rawValue, forKey: Keys.surface) } }
    @Published var idleOpacity: Double { didSet { defaults.set(idleOpacity, forKey: Keys.idleOpacity) } }
    @Published var displayMode: NotchDisplayMode { didSet { defaults.set(displayMode.rawValue, forKey: Keys.displayMode) } }
    @Published var hoverExpand: NotchHoverExpand { didSet { defaults.set(hoverExpand.rawValue, forKey: Keys.hoverExpand) } }
    @Published var horizontalOffset: Double { didSet { defaults.set(horizontalOffset, forKey: Keys.horizontalOffset) } }
    @Published var verticalGap: Double { didSet { defaults.set(verticalGap, forKey: Keys.verticalGap) } }
    @Published var screenScope: NotchScreenScope { didSet { defaults.set(screenScope.rawValue, forKey: Keys.screenScope) } }
    @Published var pinnedScreenIndex: Int { didSet { defaults.set(pinnedScreenIndex, forKey: Keys.pinnedScreenIndex) } }
    @Published var showRunning: Bool { didSet { defaults.set(showRunning, forKey: Keys.showRunning) } }
    @Published var showPending: Bool { didSet { defaults.set(showPending, forKey: Keys.showPending) } }
    @Published var showQuota: Bool { didSet { defaults.set(showQuota, forKey: Keys.showQuota) } }
    @Published var showPoolDots: Bool { didSet { defaults.set(showPoolDots, forKey: Keys.showPoolDots) } }
    @Published var showTokens: Bool { didSet { defaults.set(showTokens, forKey: Keys.showTokens) } }
    @Published var quotaStyle: NotchQuotaStyle { didSet { defaults.set(quotaStyle.rawValue, forKey: Keys.quotaStyle) } }
    @Published var hotkeyEnabled: Bool { didSet { defaults.set(hotkeyEnabled, forKey: Keys.hotkeyEnabled) } }
    @Published var switchHotkey: NotchHotkey {
        didSet {
            defaults.set(Int(switchHotkey.keyCode), forKey: Keys.switchKeyCode)
            defaults.set(Int(switchHotkey.modifiers), forKey: Keys.switchModifiers)
        }
    }
    @Published var drawerHotkey: NotchHotkey {
        didSet {
            defaults.set(Int(drawerHotkey.keyCode), forKey: Keys.drawerKeyCode)
            defaults.set(Int(drawerHotkey.modifiers), forKey: Keys.drawerModifiers)
        }
    }
    @Published var jumpHotkey: NotchHotkey {
        didSet {
            defaults.set(Int(jumpHotkey.keyCode), forKey: Keys.jumpKeyCode)
            defaults.set(Int(jumpHotkey.modifiers), forKey: Keys.jumpModifiers)
        }
    }
    @Published var mergeMenuBarIcon: Bool { didSet { defaults.set(mergeMenuBarIcon, forKey: Keys.mergeMenuBarIcon) } }
    @Published var accent: NotchAccent { didSet { defaults.set(accent.rawValue, forKey: Keys.accent) } }
    @Published var customAccentHex: String { didSet { defaults.set(customAccentHex, forKey: Keys.customAccentHex) } }
    /// Empty = use the theme's own background.
    @Published var customBackgroundHex: String { didSet { defaults.set(customBackgroundHex, forKey: Keys.customBackgroundHex) } }
    /// Expanded hub opacity (1 = fully opaque so terminal text never bleeds through).
    @Published var panelOpacity: Double { didSet { defaults.set(panelOpacity, forKey: Keys.panelOpacity) } }
    /// Text contrast multiplier for secondary ink (1 = default).
    @Published var textContrast: Double { didSet { defaults.set(textContrast, forKey: Keys.textContrast) } }
    @Published var soundMode: NotchSoundMode { didSet { defaults.set(soundMode.rawValue, forKey: Keys.soundMode) } }
    @Published var discussSound: String { didSet { defaults.set(discussSound, forKey: Keys.discussSound) } }
    @Published var alertSound: String { didSet { defaults.set(alertSound, forKey: Keys.alertSound) } }
    @Published var doneSound: String { didSet { defaults.set(doneSound, forKey: Keys.doneSound) } }
    @Published var soundVolume: Double { didSet { defaults.set(soundVolume, forKey: Keys.soundVolume) } }
    @Published var autoSessionChimeSec: Double { didSet { defaults.set(autoSessionChimeSec, forKey: Keys.autoSessionChimeSec) } }
    @Published var systemBannerEnabled: Bool { didSet { defaults.set(systemBannerEnabled, forKey: Keys.systemBannerEnabled) } }

    var shouldHideStandaloneDogIcon: Bool {
        NotchGeometry.shouldHideStandaloneDogIcon(enabled: enabled, style: style, mergeMenuBarIcon: mergeMenuBarIcon)
    }

    private init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let boolDefault: (String, Bool) -> Bool = { key, fallback in
            defaults.object(forKey: key) == nil ? fallback : defaults.bool(forKey: key)
        }
        let doubleDefault: (String, Double, ClosedRange<Double>) -> Double = { key, fallback, bounds in
            guard defaults.object(forKey: key) != nil else { return fallback }
            let val = defaults.double(forKey: key)
            return min(bounds.upperBound, max(bounds.lowerBound, val.isFinite ? val : fallback))
        }
        let hotkeyDefault: (String, String, NotchHotkey) -> NotchHotkey = { kcKey, modKey, fallback in
            guard defaults.object(forKey: kcKey) != nil, defaults.object(forKey: modKey) != nil else {
                return fallback
            }
            let kc = UInt32(max(0, defaults.integer(forKey: kcKey)))
            let mod = UInt32(max(0, defaults.integer(forKey: modKey)))
            return NotchHotkey.isValidCustom(keyCode: kc, modifiers: mod) ? NotchHotkey(keyCode: kc, modifiers: mod) : fallback
        }
        self.enabled = boolDefault(Keys.enabled, true)
        self.style = NotchStyle(rawValue: defaults.string(forKey: Keys.style) ?? "") ?? .menuBar
        self.surface = NotchSurface(rawValue: defaults.string(forKey: Keys.surface) ?? "") ?? .lightPaper
        self.idleOpacity = doubleDefault(Keys.idleOpacity, 0.78, 0.35...1.0)
        self.displayMode = NotchDisplayMode(rawValue: defaults.string(forKey: Keys.displayMode) ?? "") ?? .always
        self.hoverExpand = NotchHoverExpand(rawValue: defaults.string(forKey: Keys.hoverExpand) ?? "") ?? .fast
        self.horizontalOffset = doubleDefault(Keys.horizontalOffset, 0, -400...400)
        self.verticalGap = doubleDefault(Keys.verticalGap, 4, 0...20)
        self.screenScope = NotchScreenScope(rawValue: defaults.string(forKey: Keys.screenScope) ?? "") ?? .all
        self.pinnedScreenIndex = max(0, defaults.integer(forKey: Keys.pinnedScreenIndex))
        self.showRunning = boolDefault(Keys.showRunning, true)
        self.showPending = boolDefault(Keys.showPending, true)
        self.showQuota = boolDefault(Keys.showQuota, true)
        self.showPoolDots = boolDefault(Keys.showPoolDots, true)
        self.showTokens = boolDefault(Keys.showTokens, false)
        self.quotaStyle = NotchQuotaStyle(rawValue: defaults.string(forKey: Keys.quotaStyle) ?? "") ?? .overall
        self.hotkeyEnabled = boolDefault(Keys.hotkeyEnabled, true)
        self.switchHotkey = hotkeyDefault(Keys.switchKeyCode, Keys.switchModifiers, .defaultSwitch)
        self.drawerHotkey = hotkeyDefault(Keys.drawerKeyCode, Keys.drawerModifiers, .defaultDrawer)
        self.jumpHotkey = hotkeyDefault(Keys.jumpKeyCode, Keys.jumpModifiers, .defaultJump)
        self.mergeMenuBarIcon = boolDefault(Keys.mergeMenuBarIcon, true)
        self.accent = NotchAccent(rawValue: defaults.string(forKey: Keys.accent) ?? "") ?? .blue
        self.customAccentHex = defaults.string(forKey: Keys.customAccentHex) ?? "#1A6BE0"
        self.customBackgroundHex = defaults.string(forKey: Keys.customBackgroundHex) ?? ""
        self.panelOpacity = doubleDefault(Keys.panelOpacity, 1.0, 0.80...1.0)
        self.textContrast = doubleDefault(Keys.textContrast, 1.0, 0.8...1.3)
        self.soundMode = NotchSoundMode(rawValue: defaults.string(forKey: Keys.soundMode) ?? "") ?? .all
        self.discussSound = defaults.string(forKey: Keys.discussSound) ?? "Glass"
        self.alertSound = defaults.string(forKey: Keys.alertSound) ?? "Hero"
        self.doneSound = defaults.string(forKey: Keys.doneSound) ?? "Tink"
        self.soundVolume = doubleDefault(Keys.soundVolume, 0.75, 0.1...1.0)
        let chimeVal = doubleDefault(Keys.autoSessionChimeSec, 30.0, 0.0...120.0)
        self.autoSessionChimeSec = (chimeVal == 0 || chimeVal == 60) ? chimeVal : 30.0
        self.systemBannerEnabled = boolDefault(Keys.systemBannerEnabled, false)
    }
}

// MARK: - Hub Palette (light paper default, dark surfaces optional)

/// Ink / fill tokens for the hub and pill so every surface keeps readable contrast.
struct NotchPalette {
    let isLight: Bool
    let surface: NotchSurface
    private let customBackground: Color?
    private let accentColor: Color
    private let opacity: Double
    private let contrast: Double

    init(config: NotchConfig, scheme: ColorScheme) {
        surface = config.surface
        customBackground = config.customBackgroundHex.isEmpty ? nil : Color(notchHex: config.customBackgroundHex)
        if let bg = customBackground {
            isLight = bg.notchLuminance > 0.5
        } else {
            isLight = config.surface.isLight || (config.surface == .followSystem && scheme == .light)
        }
        opacity = config.panelOpacity
        contrast = config.textContrast
        let light = isLight
        if let rgb = config.accent.presetRGB {
            let c = light ? rgb.light : rgb.dark
            accentColor = Color(red: c.0, green: c.1, blue: c.2)
        } else {
            accentColor = Color(notchHex: config.customAccentHex) ?? Color(red: 0.08, green: 0.42, blue: 0.88)
        }
    }

    /// Theme background before opacity (also the light pill's fill).
    var baseColor: Color {
        if let customBackground { return customBackground }
        switch surface {
        case .warmPaper: return Color(red: 0.988, green: 0.968, blue: 0.930)
        case .mistGray: return Color(red: 0.925, green: 0.935, blue: 0.948)
        case .lightPaper: return Color(red: 0.975, green: 0.978, blue: 0.985)
        default: return isLight ? Color(red: 0.975, green: 0.978, blue: 0.985) : Color(red: 0.045, green: 0.048, blue: 0.06)
        }
    }
    /// Panel base (opaque by default so terminal text never bleeds through the numbers).
    var panelBase: Color { baseColor.opacity(opacity) }
    var card: Color {
        guard isLight else { return Color.white.opacity(0.05) }
        switch surface {
        case .warmPaper where customBackground == nil: return Color(red: 1.0, green: 0.992, blue: 0.975)
        case .mistGray where customBackground == nil: return Color.white.opacity(0.86)
        default: return Color.white.opacity(customBackground == nil ? 1 : 0.7)
        }
    }
    var cardStroke: Color { isLight ? Color.black.opacity(0.07) : Color.white.opacity(0.06) }
    var panelStroke: Color { isLight ? Color.black.opacity(0.12) : Color.white.opacity(0.12) }
    /// `ink(0.95)` = primary text, `ink(0.55)` = secondary, `ink(0.08)` = subtle fill; scaled by text contrast.
    func ink(_ o: Double) -> Color {
        let v = min(1, o * contrast)
        return isLight ? Color(red: 0.08, green: 0.09, blue: 0.11).opacity(min(1, v * 1.02)) : Color.white.opacity(v)
    }
    /// Selected chip/tab/segment fill. On light themes a near-solid dark ink pill (white text on it is ~13:1);
    /// on dark themes the original translucent white fill. Never pair `.white` text with `ink(...)` fills on light.
    func selectedFill(_ darkOpacity: Double) -> Color {
        isLight ? Color(red: 0.08, green: 0.09, blue: 0.11).opacity(0.88) : Color.white.opacity(darkOpacity)
    }
    /// Text on `selectedFill`: white on both (dark pill on light themes, translucent white on dark themes).
    var selectedInk: Color { Color.white }
    var accent: Color { accentColor }
    var green: Color { isLight ? Color(red: 0.06, green: 0.58, blue: 0.30) : Color(red: 0.30, green: 0.86, blue: 0.56) }
    var orange: Color { isLight ? Color(red: 0.86, green: 0.42, blue: 0.02) : .orange }
    var red: Color { isLight ? Color(red: 0.82, green: 0.16, blue: 0.16) : Color(red: 1.0, green: 0.40, blue: 0.38) }
    var blue: Color { accentColor }
    var cyan: Color { isLight ? Color(red: 0.02, green: 0.50, blue: 0.72) : Color(red: 0.44, green: 0.88, blue: 0.99) }
    /// Amber/red used for urgent bot alerts (pill badge, 「重要待看」 strip).
    var alert: Color { isLight ? Color(red: 0.90, green: 0.30, blue: 0.06) : Color(red: 1.0, green: 0.52, blue: 0.20) }

    /// Bright accents tuned for the dark hub get darkened on white so they keep text-level contrast.
    func tone(_ c: Color) -> Color {
        guard isLight, let ns = NSColor(c).usingColorSpace(.sRGB) else { return c }
        let k: CGFloat = 0.66
        return Color(.sRGB, red: Double(ns.redComponent * k), green: Double(ns.greenComponent * k), blue: Double(ns.blueComponent * k), opacity: Double(ns.alphaComponent))
    }

    func quota(_ pct: Int?) -> Color {
        guard let pct else { return ink(0.45) }
        if pct >= 40 { return green }
        if pct >= 15 { return orange }
        return red
    }
}

// MARK: - Authentic Concave Notch Shape & Frosted Backdrop

/// C1-continuous concave-ear notch shape modeled on boring.notch.
struct NotchShape: InsettableShape {
    var topCornerRadius: CGFloat
    var bottomCornerRadius: CGFloat
    var insetAmount: CGFloat = 0

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topCornerRadius, bottomCornerRadius) }
        set {
            topCornerRadius = newValue.first
            bottomCornerRadius = newValue.second
        }
    }

    func inset(by amount: CGFloat) -> NotchShape {
        var copy = self
        copy.insetAmount += amount
        return copy
    }

    func path(in rawRect: CGRect) -> Path {
        let rect = rawRect.insetBy(dx: insetAmount, dy: insetAmount)
        let w = max(0, rect.width)
        let h = max(0, rect.height)
        guard w > 1, h > 1 else { return Path() }

        let topR = max(0, min(topCornerRadius, w * 0.25, h * 0.5))
        let botR = max(0, min(bottomCornerRadius, max(0, (w - 2 * topR) * 0.5), h - topR))

        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addQuadCurve(
            to: CGPoint(x: rect.minX + topR, y: rect.minY + topR),
            control: CGPoint(x: rect.minX + topR, y: rect.minY)
        )
        p.addLine(to: CGPoint(x: rect.minX + topR, y: rect.maxY - botR))
        p.addQuadCurve(
            to: CGPoint(x: rect.minX + topR + botR, y: rect.maxY),
            control: CGPoint(x: rect.minX + topR, y: rect.maxY)
        )
        p.addLine(to: CGPoint(x: rect.maxX - topR - botR, y: rect.maxY))
        p.addQuadCurve(
            to: CGPoint(x: rect.maxX - topR, y: rect.maxY - botR),
            control: CGPoint(x: rect.maxX - topR, y: rect.maxY)
        )
        p.addLine(to: CGPoint(x: rect.maxX - topR, y: rect.minY + topR))
        p.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY),
            control: CGPoint(x: rect.maxX - topR, y: rect.minY)
        )
        p.closeSubpath()
        return p
    }
}

private struct AnyNotchShape: InsettableShape {
    let usesConcaveNotch: Bool
    let topCornerRadius: CGFloat
    let bottomCornerRadius: CGFloat
    var insetAmount: CGFloat = 0

    func inset(by amount: CGFloat) -> AnyNotchShape {
        var copy = self
        copy.insetAmount += amount
        return copy
    }

    func path(in rect: CGRect) -> Path {
        if usesConcaveNotch {
            return NotchShape(
                topCornerRadius: topCornerRadius,
                bottomCornerRadius: bottomCornerRadius,
                insetAmount: insetAmount
            ).path(in: rect)
        }
        return RoundedRectangle(cornerRadius: max(0, bottomCornerRadius - insetAmount), style: .continuous)
            .path(in: rect.insetBy(dx: insetAmount, dy: insetAmount))
    }
}

private struct NotchBlurBackdrop: NSViewRepresentable {
    var opacity: Double

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        view.alphaValue = opacity
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        if abs(nsView.alphaValue - opacity) > 0.01 {
            nsView.alphaValue = opacity
        }
    }
}

// MARK: - Remaining Quota, Device Usage & System Vitals

struct NotchPoolQuota: Identifiable, Equatable {
    var id: String
    var shortName: String
    var fullName: String
    var remaining7d: Int?
    var remaining5h: Int?
    var resetText: String
    var tint: Color
    var capturedAt: TimeInterval? = nil

    var primaryRemaining: Int? { remaining7d ?? remaining5h }
}

struct NotchDeviceUsageRow: Identifiable, Equatable {
    var id: String
    var label: String
    var tokens: Int64
    var tokensText: String
    var turns: Int
    var costText: String
    var tint: Color
}

struct NotchSystemVitals: Equatable {
    var cpuPct: Int?
    var freeMemPct: Int = 0
    var diskFreeGB: Double = 0
}

struct NotchQuotaSummary: Equatable {
    var overallRemainingPct: Int?
    var tightestPool: NotchPoolQuota?
    var pools: [NotchPoolQuota] = []
    var deviceRows: [NotchDeviceUsageRow] = []
    var todayTokensText: String = "0"
    var todayCostText: String = ""

    static func build(
        accountCards: [AccountPresentation],
        plans: [PlanQuota],
        vmAccounts: [VM2APIQuota.Account],
        history: UsageHistory.Snapshot,
        monitoredSubsRaw: String,
        currencyMode: DisplayCurrency = .usd,
        quote: ExchangeQuote? = nil,
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> NotchQuotaSummary {
        let selection = Set(
            monitoredSubsRaw
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        )
        let hidesAll = selection.contains("__none__")
        func isMonitored(_ id: String) -> Bool {
            if hidesAll { return false }
            if selection.isEmpty { return true }
            return selection.contains(id)
        }

        var pools: [NotchPoolQuota] = []

        // 1) Confirmed subscription accounts (Codex / Claude)
        for card in accountCards where isMonitored(card.id) {
            let active = card.currentQuotas(at: now).filter { q in
                q.resetAt.map { $0 > now } ?? true
            }
            guard !active.isEmpty else { continue }
            let weekQ = active.first { $0.window == "week" || $0.window == "7d" }
            let fiveQ = active.first { $0.window == "5h" }
            let rem7d = weekQ.map { max(0, min(100, Int(round(100.0 - $0.usedPercent)))) }
            let rem5h = fiveQ.map { max(0, min(100, Int(round(100.0 - $0.usedPercent)))) }
            guard rem7d != nil || rem5h != nil else { continue }

            let provider = card.account?.provider ?? active.first?.provider ?? ""
            let tool = provider == "openai" ? "Codex" : provider == "anthropic" ? "Claude" : card.title
            let reset = UIFormat.countdown(to: (weekQ ?? fiveQ)?.resetAt, now: now) ?? ""
            pools.append(NotchPoolQuota(
                id: "acct:\(card.id)",
                shortName: tool,
                fullName: card.title,
                remaining7d: rem7d,
                remaining5h: rem5h,
                resetText: reset,
                tint: Brand.color(tool),
                capturedAt: (weekQ ?? fiveQ)?.capturedAt
            ))
        }

        // 2) Coding plans (Antigravity Gemini / 3P, Grok, GLM, OpenDesign)
        for plan in plans where isMonitored("plan:" + plan.id) {
            let active = plan.observations.filter { q in
                q.resetAt.map { $0 > now } ?? true
            }
            let weekQ = active.first { $0.window == "week" || $0.window == "7d" }
            let fiveQ = active.first { $0.window == "5h" }
            let rem7d = weekQ.map { max(0, min(100, Int(round(100.0 - $0.usedPercent)))) }
            let rem5h = fiveQ.map { max(0, min(100, Int(round(100.0 - $0.usedPercent)))) }
            guard rem7d != nil || rem5h != nil else { continue }

            let shortName: String = {
                if plan.title.contains("Gemini") { return "Gemini" }
                if plan.title.contains("3P") || plan.title.contains("三方") { return "Agy·3P" }
                if plan.brand == "OpenDesign" { return "DS·Go" }
                return plan.brand
            }()
            let reset = UIFormat.countdown(to: (weekQ ?? fiveQ)?.resetAt, now: now) ?? ""
            pools.append(NotchPoolQuota(
                id: "plan:\(plan.id)",
                shortName: shortName,
                fullName: plan.title,
                remaining7d: rem7d,
                remaining5h: rem5h,
                resetText: reset,
                tint: Brand.color(plan.brand),
                capturedAt: (weekQ ?? fiveQ)?.capturedAt
            ))
        }

        // 3) vm2api Claude accounts only (vm2api Codex is strictly excluded per user global rules)
        let vmClaude = vmAccounts.filter { acct in
            acct.provider == .claude && isMonitored(acct.id) && acct.note.isEmpty
        }
        if !vmClaude.isEmpty {
            let r7s = vmClaude.compactMap { acct -> Int? in
                guard let q = acct.sevenDay, !q.isExpired(now: now) else { return nil }
                return max(0, min(100, 100 - q.usedPct))
            }
            let r5s = vmClaude.compactMap { acct -> Int? in
                guard let q = acct.fiveHour, !q.isExpired(now: now) else { return nil }
                return max(0, min(100, 100 - q.usedPct))
            }
            if !r7s.isEmpty || !r5s.isEmpty {
                let avg7 = r7s.isEmpty ? nil : Int(round(Double(r7s.reduce(0, +)) / Double(r7s.count)))
                let avg5 = r5s.isEmpty ? nil : Int(round(Double(r5s.reduce(0, +)) / Double(r5s.count)))
                let nextReset = vmClaude.compactMap { $0.sevenDay }.filter { !$0.isExpired(now: now) }.compactMap(\.resetsAt).min()
                let maxCaptured = vmClaude.map(\.capturedAt).filter { $0 > 0 }.max()
                pools.append(NotchPoolQuota(
                    id: "vm2api:claude",
                    shortName: "Claude VM",
                    fullName: "Claude · vm2api (\(vmClaude.count))",
                    remaining7d: avg7,
                    remaining5h: avg5,
                    resetText: UIFormat.countdown(to: nextReset, now: now) ?? "",
                    tint: Brand.color("Claude"),
                    capturedAt: maxCaptured
                ))
            }
        }

        let sortedPools = pools.sorted { a, b in
            let pa = a.primaryRemaining ?? 999
            let pb = b.primaryRemaining ?? 999
            if pa != pb { return pa < pb }
            return a.shortName < b.shortName
        }

        let primaries = sortedPools.compactMap(\.primaryRemaining)
        let overall: Int? = primaries.isEmpty ? nil : Int(round(Double(primaries.reduce(0, +)) / Double(primaries.count)))
        let tightest = sortedPools.first { $0.primaryRemaining != nil }

        // Today tokens + per-device/per-CLI breakdown across all devices (Mac + WSL + agy)
        let todaySources = history.currentDaySources(at: now)
        let validSources = todaySources.filter { !UsageHistory.isProxySource($0.key) && ($0.value.tokenTotal > 0 || $0.value.turns > 0) }
        let totalTokens = validSources.values.reduce(Int64(0)) { $0 + $1.tokenTotal }
        var todayCosts: [String: Double] = [:]
        for (src, costs) in history.todayCostBySource where !UsageHistory.isProxySource(src) {
            for (cur, val) in costs { todayCosts[cur, default: 0] += val }
        }
        let costText = todayCosts.isEmpty ? "" : MoneyDisplay.compactFormat(todayCosts, mode: currencyMode, quote: quote, at: now)

        let deviceRows: [NotchDeviceUsageRow] = validSources.map { src, totals in
            let dev = UsageHistory.device(of: src).map { RemoteCollector.displayName(for: $0) } ?? "Mac"
            let cli = UsageHistory.cli(of: src)
            let srcCost = history.todayCostBySource[src] ?? [:]
            let srcCostStr = srcCost.isEmpty ? "" : MoneyDisplay.compactFormat(srcCost, mode: currencyMode, quote: quote, at: now)
            return NotchDeviceUsageRow(
                id: src,
                label: "\(dev) · \(cli)",
                tokens: totals.tokenTotal,
                tokensText: Fmt.tokens(totals.tokenTotal),
                turns: totals.turns,
                costText: srcCostStr,
                tint: Brand.color(cli)
            )
        }.sorted { a, b in
            if a.tokens != b.tokens { return a.tokens > b.tokens }
            return a.label < b.label
        }

        return NotchQuotaSummary(
            overallRemainingPct: overall,
            tightestPool: tightest,
            pools: sortedPools,
            deviceRows: deviceRows,
            todayTokensText: totalTokens > 0 ? Fmt.tokens(totalTokens) : "0",
            todayCostText: costText
        )
    }
}

// MARK: - Menu-Bar-Safe Screen Geometry

enum NotchGeometry {
    struct Placement: Equatable {
        var frame: NSRect
        var collapsedWidth: CGFloat
        var collapsedHeight: CGFloat
        var expandedWidth: CGFloat
        var expandedHeight: CGFloat
        var hasHardwareNotch: Bool
        var usesConcaveNotch: Bool
        var notchWidth: CGFloat
        var notchHeight: CGFloat
        var leftWingWidth: CGFloat
        var rightWingWidth: CGFloat
        var topClearance: CGFloat
    }

    static func compute(
        screenFrame: NSRect,
        visibleMaxY: CGFloat? = nil,
        safeAreaTop: CGFloat,
        auxLeft: NSRect?,
        auxRight: NSRect?,
        style: NotchStyle = .floatingIsland,
        horizontalOffset: CGFloat = 0,
        verticalGap: CGFloat = 4,
        collapsedWingWidth: CGFloat = 104,
        collapsedWidth: CGFloat = 236,
        expandedSize: NSSize = NSSize(width: 580, height: 316),
        isExpanded: Bool,
        isHoverPeekOnly: Bool = false
    ) -> Placement {
        let hasNotch = safeAreaTop > 0
        if hasNotch {
            let notchH = max(32, safeAreaTop)
            let leftAvail = auxLeft?.width ?? max(0, screenFrame.width * 0.35)
            let rightAvail = auxRight?.width ?? max(0, screenFrame.width * 0.35)
            let derivedNotchW: CGFloat = {
                if let l = auxLeft, let r = auxRight, l.width + r.width < screenFrame.width {
                    return max(150, screenFrame.width - l.width - r.width)
                }
                return 190
            }()

            let wingW = isHoverPeekOnly
                ? CGFloat(14)
                : min(collapsedWingWidth, max(56, min(leftAvail, rightAvail) - 8))
            let collW = derivedNotchW + 2 * wingW
            let expW = min(screenFrame.width - 24, max(expandedSize.width, derivedNotchW + 200))
            let expH = min(screenFrame.height - 40, notchH + expandedSize.height)

            let activeW = isExpanded ? expW : collW
            let activeH = isExpanded ? expH : notchH
            let frame = NSRect(
                x: round(screenFrame.midX - activeW / 2),
                y: screenFrame.maxY - activeH,
                width: activeW,
                height: activeH
            )
            return Placement(
                frame: frame,
                collapsedWidth: collW,
                collapsedHeight: notchH,
                expandedWidth: expW,
                expandedHeight: expH,
                hasHardwareNotch: true,
                usesConcaveNotch: true,
                notchWidth: derivedNotchW,
                notchHeight: notchH,
                leftWingWidth: isExpanded ? max(0, (expW - derivedNotchW) / 2) : wingW,
                rightWingWidth: isExpanded ? max(0, (expW - derivedNotchW) / 2) : wingW,
                topClearance: notchH
            )
        } else {
            let detectedBar = visibleMaxY.map { screenFrame.maxY - $0 } ?? 0
            let isFloating = (style == .floatingIsland)
            let menuBarClearance: CGFloat = isFloating
                ? min(44, max(30, detectedBar))
                : 0
            let topAnchorY = screenFrame.maxY - (isFloating ? (menuBarClearance + max(0, verticalGap)) : 0)

            let collH: CGFloat = isHoverPeekOnly
                ? 8
                : (isFloating ? 24 : ((detectedBar >= 22 && detectedBar <= 44) ? detectedBar : 28))
            let collW: CGFloat = isHoverPeekOnly ? 96 : min(screenFrame.width - 40, collapsedWidth)
            let expW = min(screenFrame.width - 24, expandedSize.width)
            let maxAvailH = max(240, (topAnchorY - screenFrame.minY) - 24)
            let expH = min(maxAvailH, expandedSize.height)

            let activeW = isExpanded ? expW : collW
            let activeH = isExpanded ? expH : collH

            let minX = screenFrame.minX + 12
            let maxX = max(minX, screenFrame.maxX - activeW - 12)
            let desiredX = round(screenFrame.midX + horizontalOffset - activeW / 2)
            let clampedX = min(maxX, max(minX, desiredX))

            let frame = NSRect(
                x: clampedX,
                y: topAnchorY - activeH,
                width: activeW,
                height: activeH
            )
            return Placement(
                frame: frame,
                collapsedWidth: collW,
                collapsedHeight: collH,
                expandedWidth: expW,
                expandedHeight: expH,
                hasHardwareNotch: false,
                usesConcaveNotch: !isFloating,
                notchWidth: 0,
                notchHeight: activeH,
                leftWingWidth: 0,
                rightWingWidth: 0,
                topClearance: 0
            )
        }
    }

    static func sortedScreens(_ screens: [NSScreen] = NSScreen.screens) -> [NSScreen] {
        screens.sorted { a, b in
            if abs(a.frame.origin.x - b.frame.origin.x) > 1 { return a.frame.origin.x < b.frame.origin.x }
            return a.frame.origin.y < b.frame.origin.y
        }
    }

    static func mirroredStatusItemRect(
        on screenFrame: NSRect,
        visibleMaxY: CGFloat?,
        anchorScreenFrame: NSRect,
        statusItemFrame: NSRect
    ) -> NSRect {
        let detectedBar = visibleMaxY.map { screenFrame.maxY - $0 } ?? 0
        let barH: CGFloat = min(44, max(30, detectedBar))
        let rightInset = anchorScreenFrame.maxX - statusItemFrame.maxX
        let width = max(40, statusItemFrame.width)
        let rawX = screenFrame.maxX - rightInset - width
        let clampedX = round(min(screenFrame.maxX - width, max(screenFrame.minX, rawX)))
        return NSRect(x: clampedX, y: screenFrame.maxY - barH, width: width, height: barH)
    }

    static func computeMenuBarDropdown(
        screenFrame: NSRect,
        visibleMaxY: CGFloat?,
        anchorRect: NSRect?,
        verticalGap: CGFloat = 4,
        expandedSize: NSSize = NSSize(width: 580, height: 316)
    ) -> Placement {
        let detectedBar = visibleMaxY.map { screenFrame.maxY - $0 } ?? 0
        let menuBarClearance: CGFloat = min(44, max(30, detectedBar))
        let topAnchorY = screenFrame.maxY - menuBarClearance - max(0, verticalGap)
        let expW = min(screenFrame.width - 24, expandedSize.width)
        let maxAvailH = max(240, (topAnchorY - screenFrame.minY) - 24)
        let expH = min(maxAvailH, expandedSize.height)

        let minX = screenFrame.minX + 12
        let maxX = max(minX, screenFrame.maxX - expW - 12)
        let anchorMidX = anchorRect?.midX ?? screenFrame.midX
        let desiredX = round(anchorMidX - expW / 2)
        let clampedX = min(maxX, max(minX, desiredX))

        let frame = NSRect(x: clampedX, y: topAnchorY - expH, width: expW, height: expH)
        return Placement(
            frame: frame,
            collapsedWidth: anchorRect?.width ?? 180,
            collapsedHeight: menuBarClearance,
            expandedWidth: expW,
            expandedHeight: expH,
            hasHardwareNotch: false,
            usesConcaveNotch: false,
            notchWidth: 0,
            notchHeight: menuBarClearance,
            leftWingWidth: 0,
            rightWingWidth: 0,
            topClearance: 0
        )
    }

    static func isMenuBarWindowPlaced(_ rect: NSRect, on screenFrame: NSRect) -> Bool {
        rect.width > 10 && rect.maxY >= screenFrame.maxY - 60
    }

    static func shouldHideStandaloneDogIcon(enabled: Bool, style: NotchStyle, mergeMenuBarIcon: Bool) -> Bool {
        enabled && style == .menuBar && mergeMenuBarIcon
    }

    static func cgScreenRect(for screenFrame: NSRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: screenFrame.minX, y: primaryHeight - screenFrame.maxY, width: screenFrame.width, height: screenFrame.height)
    }

    static func screenID(for screen: NSScreen) -> UInt32 {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}

// MARK: - Global Carbon Hotkeys

final class GlobalHotkeyManager {
    static let shared = GlobalHotkeyManager()
    private static weak var activeInstance: GlobalHotkeyManager?

    private var handlerRef: EventHandlerRef?
    private var switchHotKeyRef: EventHotKeyRef?
    private var drawerHotKeyRef: EventHotKeyRef?
    private var jumpHotKeyRef: EventHotKeyRef?
    private var onSwitchScreen: (() -> Void)?
    private var onToggleDrawer: (() -> Void)?
    private var onJumpAttention: (() -> Void)?

    private static let signature: OSType = 0x56444E48 // 'VDNH'
    private static let switchID: UInt32 = 1
    private static let drawerID: UInt32 = 2
    private static let jumpID: UInt32 = 3

    private init() {}

    func register(
        enabled: Bool,
        switchHotkey: NotchHotkey,
        drawerHotkey: NotchHotkey,
        jumpHotkey: NotchHotkey,
        onSwitchScreen: @escaping () -> Void,
        onToggleDrawer: @escaping () -> Void,
        onJumpAttention: @escaping () -> Void
    ) {
        unregister()
        self.onSwitchScreen = onSwitchScreen
        self.onToggleDrawer = onToggleDrawer
        self.onJumpAttention = onJumpAttention
        guard enabled else { return }

        Self.activeInstance = self
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: OSType(kEventHotKeyPressed)
        )
        let callback: EventHandlerUPP = { _, eventRef, _ -> OSStatus in
            guard let eventRef else { return noErr }
            var hkID = EventHotKeyID()
            let err = GetEventParameter(
                eventRef,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hkID
            )
            guard err == noErr, hkID.signature == GlobalHotkeyManager.signature else { return noErr }
            DispatchQueue.main.async {
                guard let mgr = GlobalHotkeyManager.activeInstance else { return }
                if hkID.id == GlobalHotkeyManager.switchID { mgr.onSwitchScreen?() }
                else if hkID.id == GlobalHotkeyManager.drawerID { mgr.onToggleDrawer?() }
                else if hkID.id == GlobalHotkeyManager.jumpID { mgr.onJumpAttention?() }
            }
            return noErr
        }
        InstallEventHandler(GetApplicationEventTarget(), callback, 1, &eventSpec, nil, &handlerRef)

        let swID = EventHotKeyID(signature: Self.signature, id: Self.switchID)
        let swErr = RegisterEventHotKey(switchHotkey.keyCode, switchHotkey.modifiers, swID, GetApplicationEventTarget(), 0, &switchHotKeyRef)

        let drID = EventHotKeyID(signature: Self.signature, id: Self.drawerID)
        let drErr = RegisterEventHotKey(drawerHotkey.keyCode, drawerHotkey.modifiers, drID, GetApplicationEventTarget(), 0, &drawerHotKeyRef)

        let jpID = EventHotKeyID(signature: Self.signature, id: Self.jumpID)
        let jpErr = RegisterEventHotKey(jumpHotkey.keyCode, jumpHotkey.modifiers, jpID, GetApplicationEventTarget(), 0, &jumpHotKeyRef)
        notchLog.notice("hotkeys registered switch=\(switchHotkey.label, privacy: .public)(\(swErr)) drawer=\(drawerHotkey.label, privacy: .public)(\(drErr)) jump=\(jumpHotkey.label, privacy: .public)(\(jpErr))")
    }

    func unregister() {
        if let ref = switchHotKeyRef { UnregisterEventHotKey(ref); switchHotKeyRef = nil }
        if let ref = drawerHotKeyRef { UnregisterEventHotKey(ref); drawerHotKeyRef = nil }
        if let ref = jumpHotKeyRef { UnregisterEventHotKey(ref); jumpHotKeyRef = nil }
        if let h = handlerRef { RemoveEventHandler(h); handlerRef = nil }
    }
}

final class HotkeyRecorderSession: ObservableObject {
    static let shared = HotkeyRecorderSession()

    enum Target: Equatable {
        case switchScreen
        case toggleDrawer
        case jumpAlert
    }

    @Published var activeTarget: Target? = nil
    private var monitor: Any?

    private init() {}

    func toggle(target: Target, onCapture: @escaping (NotchHotkey) -> Void) {
        if activeTarget == target {
            cancel()
            return
        }
        cancel()
        GlobalHotkeyManager.shared.unregister()
        activeTarget = target
        NotchHUDController.shared.setRecordingHotkey(true)

        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.activeTarget == target else { return event }
            let mods = NotchHotkey.carbonModifiers(from: event.modifierFlags)
            let nonShiftMask = UInt32(cmdKey | optionKey | controlKey)
            if event.keyCode == 53 && (mods & nonShiftMask) == 0 {
                DispatchQueue.main.async { self.cancel() }
                return nil
            }
            let captured = NotchHotkey(keyCode: UInt32(event.keyCode), modifiers: mods)
            guard NotchHotkey.isValidCustom(keyCode: captured.keyCode, modifiers: captured.modifiers) else {
                NSSound.beep()
                return nil
            }
            DispatchQueue.main.async {
                if let m = self.monitor {
                    NSEvent.removeMonitor(m)
                    self.monitor = nil
                }
                self.activeTarget = nil
                NotchHUDController.shared.setRecordingHotkey(false)
                onCapture(captured)
                NotchHUDController.shared.reregisterHotkeys()
            }
            return nil
        }
    }

    func cancel() {
        if let m = monitor {
            NSEvent.removeMonitor(m)
            monitor = nil
        }
        guard activeTarget != nil else { return }
        activeTarget = nil
        NotchHUDController.shared.setRecordingHotkey(false)
        NotchHUDController.shared.reregisterHotkeys()
    }
}

// MARK: - Nonactivating Notch Panel

final class NotchPanel: NSPanel {
    var allowsKeyFocus = false

    override var canBecomeKey: Bool { allowsKeyFocus }
    override var canBecomeMain: Bool { false }

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        ignoresMouseEvents = false
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)))
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        animationBehavior = .none
    }
}

// MARK: - Pass-Through Hosting & Menu Bar Hover Proxy

private final class PassThroughHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class MenuBarHoverProxy: NSResponder {
    var onEnter: (() -> Void)?
    var onExit: (() -> Void)?

    override func mouseEntered(with event: NSEvent) {
        onEnter?()
    }

    override func mouseExited(with event: NSEvent) {
        onExit?()
    }
}

// MARK: - HUD State & Controller

/// High-frequency CPU / memory / disk readings live apart from `NotchHUDState`, so a 1 Hz CPU tick only re-renders
/// the small vitals footer and never the menu bar pill or the whole hub tree.
final class NotchVitalsStore: ObservableObject {
    @Published var vitals = NotchSystemVitals()
}

/// What the menu bar pill shows for the newest unread urgent bot alert.
struct NotchPillAlert: Equatable {
    var id: String
    var badge: String
    var sourceLabel: String
    var kind: String = "alert"
    var urgentCount: Int = 1
    /// Badge text is shown inside the pill until `sticky_pill_sec` runs out (or sticky <= 0 until handled).
    var showsBadge: Bool
}

final class NotchHUDState: ObservableObject {
    @Published var orca = OrcaSnapshot()
    @Published var quota = NotchQuotaSummary()
    @Published var pillAlert: NotchPillAlert? = nil
    @Published var placements: [UInt32: NotchGeometry.Placement] = [:]
    @Published var panelExpandedScreenID: UInt32? = nil
    @Published var visualExpandedScreenID: UInt32? = nil
    @Published var pinnedScreenID: UInt32? = nil
    @Published var hoveredScreenID: UInt32? = nil
    @Published var menuBarAnchorFractionX: CGFloat = 0.5
    @Published var menuBarPillWidth: CGFloat = 186
    @Published var activeTab: NotchHubTab = .overview
    @Published var activeReplyOpen: Bool = false
    @Published var toastByScreen: [UInt32: String] = [:]
    @Published var screenCount: Int = 1
    @Published var screenNames: [(id: UInt32, index: Int, name: String)] = []
}

final class NotchHUDController: NSObject {
    static let shared = NotchHUDController()

    private static let statusAutosaveName = "VibeDeckNotchHUD"

    private let state = NotchHUDState()
    private let vitalsStore = NotchVitalsStore()
    private let attentionEngine = NotchAttentionEngine()
    private var deferredRefreshWork: DispatchWorkItem?
    private var pillAlertWork: DispatchWorkItem?
    private var snoozeWakeWork: DispatchWorkItem?
    private var prewarmWork: DispatchWorkItem?
    private var panels: [UInt32: (panel: NotchPanel, host: NSHostingView<NotchPillContainerView>)] = [:]
    private var menuBarStatusItem: NSStatusItem?
    private var menuBarHost: PassThroughHostingView<MenuBarPillView>?
    private var menuBarHoverProxy: MenuBarHoverProxy?
    private var menuBarHoverArea: NSTrackingArea?
    private var menuBarMouseMonitor: Any?
    private var lastMenuBarHoveredScreenID: UInt32?
    private var lastAnchorScreenFrame: NSRect?
    private var lastStatusItemFrame: NSRect?
    private var activeMenuBarAnchorRect: NSRect?
    private var lastHoverExpandAt: TimeInterval = 0
    private var mainPopoverVisible = false
    private var isRecordingHotkey = false
    private var cancellables: Set<AnyCancellable> = []
    private var screenObserver: NSObjectProtocol?
    private var activeSpaceObserver: NSObjectProtocol?
    /// Block-based DistributedNotificationCenter tokens (openTasks / openBoardWindow / alertsUpdated); removed in
    /// stop() so a stop()+start() cycle never registers the same handler twice.
    private var distributedObservers: [NSObjectProtocol] = []
    private var globalMouseMonitor: Any?
    private var localKeyMonitor: Any?
    private var activeScreenTimer: Timer?
    private var hoverExpandWork: DispatchWorkItem?
    private var hoverLeaveWork: DispatchWorkItem?
    private var hoverCollapseWork: DispatchWorkItem?
    private var panelShrinkWork: DispatchWorkItem?
    private var toastClearWork: DispatchWorkItem?
    private var latestReport = ScanReport()
    private var openDashboardAction: (() -> Void)?
    private var started = false

    private override init() { super.init() }

    func start(openDashboard: @escaping () -> Void) {
        guard !started else { return }
        started = true
        self.openDashboardAction = openDashboard

        // `io.github.xixilys.vibedeck.openTasks` (distributed notification): open the hub on the 任务观测 tab of the
        // screen under the pointer. Lets scripts and the owner's bots jump straight to the board without a hotkey.
        let dnc = DistributedNotificationCenter.default()
        distributedObservers.forEach { dnc.removeObserver($0) }
        distributedObservers.removeAll()
        distributedObservers.append(dnc.addObserver(forName: Notification.Name("io.github.xixilys.vibedeck.openTasks"),
                                                    object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.state.activeTab = .tasks
            if self.state.visualExpandedScreenID == nil { self.toggleDrawerOnActiveScreen() }
        })

        distributedObservers.append(dnc.addObserver(forName: Notification.Name("io.github.xixilys.vibedeck.openBoardWindow"),
                                                    object: nil, queue: .main) { _ in
            MainlineWindowController.shared.show()
        })

        // `notify-owner --hud` / `vibe-report` rewrites hud-alerts.json or hud-status.json and posts this: re-read at once.
        distributedObservers.append(dnc.addObserver(forName: OrcaMonitor.botAlertsUpdatedNotification,
                                                    object: nil, queue: .main) { _ in
            OrcaMonitor.shared.reloadBotAlertsNow()
            MainlineMonitor.shared.refreshIfVisible()
        })

        let cfg = NotchConfig.shared

        NotificationCenter.default.publisher(for: OrcaMonitor.snoozeScheduleChangedNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.rescheduleSnoozeTimer()
            }
            .store(in: &cancellables)

        OrcaMonitor.shared.$snapshot
            .receive(on: DispatchQueue.main)
            .sink { [weak self] snap in
                guard let self else { return }
                self.state.orca = snap
                self.evaluateAttention(snapshot: snap)
                self.syncPillAlert()
                self.rescheduleSnoozeTimer()
                self.reconcileAllPanels()
            }
            .store(in: &cancellables)

        VM2APIQuotaStore.shared.$snapshot
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.rebuildQuotaSummary()
            }
            .store(in: &cancellables)

        ExchangeRates.shared.$quote
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.rebuildQuotaSummary()
            }
            .store(in: &cancellables)

        SystemMonitor.shared.cpuSample
            .receive(on: DispatchQueue.main)
            .sink { [weak self] cpu in
                guard let self else { return }
                let pct = max(0, min(100, Int(round(cpu * 100))))
                if self.vitalsStore.vitals.cpuPct != pct {
                    self.vitalsStore.vitals.cpuPct = pct
                }
            }
            .store(in: &cancellables)

        cfg.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    self?.registerHotkeys()
                    self?.syncActiveScreenTimer()
                    self?.reconcileAllPanels()
                }
            }
            .store(in: &cancellables)

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.reconcileAllPanels()
        }

        activeSpaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.reconcileAllPanels()
        }

        syncActiveScreenTimer()
        registerHotkeys()
        rebuildQuotaSummary()
        reconcileAllPanels()
        OrcaMonitor.shared.reloadBotAlertsNow()

        // Build the hub's view tree once, invisibly, so the first hover doesn't pay a ~300-500 ms cold build.
        let warm = DispatchWorkItem { [weak self] in self?.prewarmPanel() }
        prewarmWork = warm
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: warm)
    }

    /// Silent pre-build of the main screen's panel: alpha 0, mouse-transparent, one layout pass, then ordered out.
    private func prewarmPanel() {
        prewarmWork = nil
        let cfg = NotchConfig.shared
        guard cfg.enabled, state.panelExpandedScreenID == nil else { return }
        let screen = menuBarStatusItem?.button?.window?.screen ?? NSScreen.main ?? NotchGeometry.sortedScreens().first
        guard let screen else { return }
        let sid = NotchGeometry.screenID(for: screen)
        guard panels[sid] == nil else { return }
        let placement: NotchGeometry.Placement
        if cfg.style == .menuBar {
            placement = NotchGeometry.computeMenuBarDropdown(
                screenFrame: screen.frame,
                visibleMaxY: screen.visibleFrame.maxY,
                anchorRect: anchorRect(for: screen),
                verticalGap: CGFloat(cfg.verticalGap),
                expandedSize: NSSize(width: 680, height: 400)
            )
            state.placements[sid] = placement
        } else {
            guard let existing = state.placements[sid] else { return }
            placement = existing
        }
        let pair = ensureFloatingPanel(for: sid, placement: placement, config: cfg)
        guard cfg.style == .menuBar else { return }
        pair.panel.alphaValue = 0
        pair.panel.ignoresMouseEvents = true
        pair.panel.orderFrontRegardless()
        pair.host.layoutSubtreeIfNeeded()
        pair.panel.displayIfNeeded()
        DispatchQueue.main.async { [weak self] in
            pair.panel.alphaValue = 1
            pair.panel.ignoresMouseEvents = false
            guard let self, self.state.panelExpandedScreenID != sid else { return }
            pair.panel.orderOut(nil)
        }
    }

    private func evaluateAttention(snapshot: OrcaSnapshot) {
        let cfg = NotchConfig.shared
        let now = Date().timeIntervalSince1970
        let snoozed = OrcaMonitor.shared.activeSnoozedIDs(at: now)
        if let event = attentionEngine.evaluate(
            snapshot: snapshot,
            now: now,
            mode: cfg.soundMode,
            minSessionSec: cfg.autoSessionChimeSec,
            snoozedIDs: snoozed
        ) {
            NotchSoundPlayer.play(event: event, config: cfg)
        }
    }

    private func rescheduleSnoozeTimer() {
        snoozeWakeWork?.cancel()
        snoozeWakeWork = nil
        guard let wakeAt = OrcaMonitor.shared.earliestSnoozeWakeTime() else { return }
        let now = Date().timeIntervalSince1970
        let delay = max(0.2, wakeAt - now + 0.05)
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.snoozeWakeWork = nil
            let woken = OrcaMonitor.shared.unsnoozeDueNow(now: Date().timeIntervalSince1970)
            let cfg = NotchConfig.shared
            for item in woken {
                if let event = self.attentionEngine.evaluateSnoozeWake(item: item, now: Date().timeIntervalSince1970, mode: cfg.soundMode) {
                    NotchSoundPlayer.play(event: event, config: cfg)
                    break
                }
            }
            self.rescheduleSnoozeTimer()
        }
        snoozeWakeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func jumpToTopAttention() {
        let targetScreen = menuBarStatusItem?.button?.window?.screen ?? NSScreen.main ?? NotchGeometry.sortedScreens().first
        let targetSID = state.visualExpandedScreenID ?? state.hoveredScreenID ?? targetScreen.map { NotchGeometry.screenID(for: $0) }
        if let top = state.orca.urgentBotAlerts.first {
            if let hint = OrcaMonitor.shared.focusBotAlert(top), let targetSID {
                showToast(hint, on: targetSID)
            }
            return
        }
        if let first = state.orca.orcaUrgentPending.first {
            OrcaMonitor.shared.focusItem(first)
            return
        }
        state.activeTab = .overview
        if state.visualExpandedScreenID == nil {
            toggleDrawerOnActiveScreen()
        }
    }

    /// Pill badge for the newest unread urgent bot alert; schedules its own shrink-back when `sticky_pill_sec` ends.
    private func syncPillAlert() {
        pillAlertWork?.cancel()
        pillAlertWork = nil
        let now = Date().timeIntervalSince1970
        let urgentCount = state.orca.urgentBotAlerts.count
        let next: NotchPillAlert? = state.orca.urgentBotAlerts.first.flatMap { item in
            guard let info = item.botAlert else { return nil }
            return NotchPillAlert(
                id: item.id,
                badge: info.badge,
                sourceLabel: info.sourceLabel,
                kind: info.kind,
                urgentCount: urgentCount,
                showsBadge: info.isSticky(at: now)
            )
        }
        if state.pillAlert != next {
            withAnimation(.spring(response: 0.36, dampingFraction: 0.86)) {
                state.pillAlert = next
            }
            reconcileAllPanels()
        }
        // Wake exactly when the earliest still-sticky badge (or the earliest expiry) is due.
        var wakeAt: TimeInterval?
        for item in state.orca.pending where item.kind == .botAlert {
            guard let info = item.botAlert else { continue }
            let stickyEnd: TimeInterval? = (info.stickyPillSec > 0 && info.isSticky(at: now)) ? (info.createdAt + info.stickyPillSec) : nil
            let candidates = [stickyEnd, info.expiresAt].compactMap { $0 }
            for c in candidates where c > now { wakeAt = min(wakeAt ?? c, c) }
        }
        if let wakeAt {
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.pillAlertWork = nil
                if self.state.orca.pending.contains(where: { ($0.botAlert?.expiresAt ?? .infinity) <= Date().timeIntervalSince1970 }) {
                    OrcaMonitor.shared.reloadBotAlertsNow()
                }
                self.syncPillAlert()
            }
            pillAlertWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0.2, wakeAt - now + 0.05), execute: work)
        }
    }

    func stop() {
        HotkeyRecorderSession.shared.cancel()
        GlobalHotkeyManager.shared.unregister()
        removeDismissMonitors()
        removeMenuBarStatusItem()
        activeScreenTimer?.invalidate()
        activeScreenTimer = nil
        hoverExpandWork?.cancel()
        hoverLeaveWork?.cancel()
        hoverCollapseWork?.cancel()
        panelShrinkWork?.cancel()
        toastClearWork?.cancel()
        deferredRefreshWork?.cancel()
        pillAlertWork?.cancel()
        snoozeWakeWork?.cancel()
        prewarmWork?.cancel()
        if let obs = screenObserver { NotificationCenter.default.removeObserver(obs); screenObserver = nil }
        if let obs = activeSpaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(obs); activeSpaceObserver = nil }
        distributedObservers.forEach { DistributedNotificationCenter.default().removeObserver($0) }
        distributedObservers.removeAll()
        for (_, pair) in panels { pair.panel.close() }
        panels.removeAll()
        cancellables.removeAll()
        started = false
    }

    func update(report: ScanReport) {
        latestReport = report
        let nextVitals = NotchSystemVitals(
            cpuPct: vitalsStore.vitals.cpuPct ?? SystemMonitor.shared.latest.cpu.map { max(0, min(100, Int(round($0 * 100)))) },
            freeMemPct: report.freePercentage,
            diskFreeGB: report.diskFreeGB
        )
        if vitalsStore.vitals != nextVitals {
            vitalsStore.vitals = nextVitals
        }
        rebuildQuotaSummary()
    }

    func rebuildQuotaSummary() {
        let now = Date().timeIntervalSince1970
        let history = UsageHistory.shared.snapshot()
        let quotas = AccountMonitor.shared.snapshot()
        let effectiveQuotas = quotas.isEmpty ? AccountUsage.quotaObservations(report: latestReport) : quotas
        let accountCards = AccountPresentation.currentCards(
            usage: history.accountUsage,
            quotas: effectiveQuotas,
            presence: latestReport.accountPresence,
            now: now
        )
        let plans = PlanQuota.collect(local: latestReport.detectedLLMs, remote: latestReport.remoteLLMs, now: now)
        let planIDs = Set(plans.map { $0.card.id })
        var monitored = UserDefaults.standard.string(forKey: "vg.monitoredSubs") ?? ""
        if !planIDs.isEmpty {
            let seenRaw = UserDefaults.standard.string(forKey: "vg.seenPlanIDs") ?? ""
            let seen = Set(seenRaw.split(separator: ",").map(String.init))
            let fresh = planIDs.subtracting(seen)
            if !fresh.isEmpty {
                UserDefaults.standard.set(seen.union(fresh).sorted().joined(separator: ","), forKey: "vg.seenPlanIDs")
                let selection = Set(monitored.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
                if !selection.isEmpty && !selection.contains("__none__") {
                    monitored = selection.union(fresh).sorted().joined(separator: ",")
                    UserDefaults.standard.set(monitored, forKey: "vg.monitoredSubs")
                }
            }
        }
        let vmAccounts = VM2APIQuotaStore.shared.snapshot.accounts
        let mode = DisplayCurrency(rawValue: UserDefaults.standard.string(forKey: DisplayCurrency.defaultsKey) ?? "usd") ?? .usd

        let summary = NotchQuotaSummary.build(
            accountCards: accountCards,
            plans: plans,
            vmAccounts: vmAccounts,
            history: history,
            monitoredSubsRaw: monitored,
            currencyMode: mode,
            quote: ExchangeRates.shared.quote,
            now: now
        )
        if state.quota != summary {
            state.quota = summary
            reconcileAllPanels()
        }
    }

    private func syncActiveScreenTimer() {
        let cfg = NotchConfig.shared
        let needsTimer = cfg.enabled && cfg.style != .menuBar && cfg.screenScope == .active
        if needsTimer {
            if activeScreenTimer == nil {
                activeScreenTimer = Timer.scheduledTimer(withTimeInterval: 0.75, repeats: true) { [weak self] _ in
                    self?.reconcileAllPanels()
                }
            }
        } else {
            activeScreenTimer?.invalidate()
            activeScreenTimer = nil
        }
    }

    func setRecordingHotkey(_ recording: Bool) {
        isRecordingHotkey = recording
        state.activeReplyOpen = recording
        if recording, let expID = state.panelExpandedScreenID, let pair = panels[expID] {
            NSApp.activate(ignoringOtherApps: true)
            pair.panel.makeKey()
        }
    }

    func reregisterHotkeys() {
        registerHotkeys()
    }

    private func registerHotkeys() {
        let cfg = NotchConfig.shared
        GlobalHotkeyManager.shared.register(
            enabled: cfg.enabled && cfg.hotkeyEnabled,
            switchHotkey: cfg.switchHotkey,
            drawerHotkey: cfg.drawerHotkey,
            jumpHotkey: cfg.jumpHotkey,
            onSwitchScreen: { [weak self] in self?.switchToNextScreen() },
            onToggleDrawer: { [weak self] in self?.toggleDrawerOnActiveScreen() },
            onJumpAttention: { [weak self] in self?.jumpToTopAttention() }
        )
    }

    private func targetScreens() -> [NSScreen] {
        let sorted = NotchGeometry.sortedScreens()
        let newNames = sorted.enumerated().map { idx, scr in
            (id: NotchGeometry.screenID(for: scr), index: idx, name: scr.localizedName)
        }
        if state.screenCount != sorted.count {
            state.screenCount = sorted.count
        }
        if state.screenNames.map(\.id) != newNames.map(\.id) || state.screenNames.map(\.name) != newNames.map(\.name) {
            state.screenNames = newNames
        }
        guard NotchConfig.shared.enabled, !sorted.isEmpty else { return [] }
        if NotchConfig.shared.style == .menuBar {
            return sorted
        }

        switch NotchConfig.shared.screenScope {
        case .all:
            return sorted
        case .single:
            let idx = min(max(0, NotchConfig.shared.pinnedScreenIndex), sorted.count - 1)
            return [sorted[idx]]
        case .active:
            let mouse = NSEvent.mouseLocation
            if let underMouse = sorted.first(where: { $0.frame.contains(mouse) }) {
                return [underMouse]
            }
            if let expID = state.panelExpandedScreenID,
               let expanded = sorted.first(where: { NotchGeometry.screenID(for: $0) == expID }) {
                return [expanded]
            }
            return [sorted[0]]
        }
    }

    private func collapsedDimensions(hasToast: Bool) -> (wingWidth: CGFloat, noNotchWidth: CGFloat) {
        let cfg = NotchConfig.shared
        var noNotch: CGFloat = 24
        if cfg.showRunning {
            noNotch += 42
            if state.orca.wslActiveCount > 0 { noNotch += 26 }
            if state.orca.blockedTaskCount > 0 { noNotch += 14 }
        }
        if cfg.showPending { noNotch += 42 }
        if cfg.showQuota {
            noNotch += (cfg.quotaStyle == .tightest ? 96 : 62)
        }
        if cfg.showPoolDots && !state.quota.pools.isEmpty {
            noNotch += CGFloat(min(6, state.quota.pools.count)) * 8 + 8
        }
        if cfg.showTokens { noNotch += 56 }
        noNotch = max(112, noNotch)
        if hasToast {
            noNotch = max(noNotch, 196)
        }

        var leftChips = (cfg.showRunning ? 1 : 0) + (cfg.showPending ? 1 : 0)
        var rightChips = (cfg.showQuota ? 1 : 0) + (cfg.showTokens ? 1 : 0)
        if cfg.showPoolDots && !state.quota.pools.isEmpty { rightChips += 1 }
        leftChips = max(1, leftChips)
        rightChips = max(1, rightChips)
        let wing: CGFloat = max(leftChips, rightChips) <= 1 ? 68 : (max(leftChips, rightChips) == 2 ? 96 : 122)
        return (wing, noNotch)
    }

    private func menuBarLength(hasToast: Bool) -> CGFloat {
        let cfg = NotchConfig.shared
        var w: CGFloat = 28
        if cfg.showRunning {
            w += 30
            if state.orca.wslActiveCount > 0 { w += 26 }
            if state.orca.blockedTaskCount > 0 || state.orca.collectors.contains(where: { !$0.reachable }) {
                w += 10
            }
        }
        if cfg.showPending { w += 32 }
        if let alert = state.pillAlert, alert.showsBadge {
            let font = NSFont.systemFont(ofSize: 10.5, weight: .bold)
            let extra = alert.urgentCount > 1 ? " +\(alert.urgentCount - 1)" : ""
            let textW = ((alert.badge + extra) as NSString).size(withAttributes: [.font: font]).width
            w += ceil(textW) + 32
        }
        let hasLeft = cfg.showRunning || cfg.showPending
        let hasRight = cfg.showQuota || (cfg.showPoolDots && !state.quota.pools.isEmpty) || cfg.showTokens
        if hasLeft && hasRight { w += 9 }
        if cfg.showQuota {
            w += (cfg.quotaStyle == .tightest ? 94 : 52)
        }
        if cfg.showPoolDots && !state.quota.pools.isEmpty {
            w += CGFloat(min(6, state.quota.pools.count)) * 7 + 5
        }
        if cfg.showTokens { w += 52 }
        w = max(90, w)
        if hasToast {
            w = max(w, 164)
        }
        return ceil(min(w, 320))
    }

    private func ensureMenuBarStatusItem(hasToast: Bool) {
        let cfg = NotchConfig.shared
        let pillLen = menuBarLength(hasToast: hasToast)
        if abs(state.menuBarPillWidth - pillLen) > 0.5 {
            state.menuBarPillWidth = pillLen
        }

        if let existing = menuBarStatusItem {
            if abs(existing.length - pillLen) > 0.5 {
                existing.length = pillLen
            }
            cacheMenuBarButtonFrameIfAvailable()
            syncMenuBarHoverMonitor(enabled: true)
            return
        }

        let item = NSStatusBar.system.statusItem(withLength: pillLen)
        item.autosaveName = Self.statusAutosaveName
        if let button = item.button {
            button.title = ""
            button.image = nil
            button.target = self
            button.action = #selector(handleMenuBarButtonClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])

            let root = MenuBarPillView(state: state, config: cfg)
            let host = PassThroughHostingView(rootView: root)
            host.sizingOptions = []
            host.translatesAutoresizingMaskIntoConstraints = false
            button.addSubview(host)
            NSLayoutConstraint.activate([
                host.leadingAnchor.constraint(equalTo: button.leadingAnchor),
                host.trailingAnchor.constraint(equalTo: button.trailingAnchor),
                host.topAnchor.constraint(equalTo: button.topAnchor),
                host.bottomAnchor.constraint(equalTo: button.bottomAnchor),
            ])

            let proxy = MenuBarHoverProxy()
            proxy.onEnter = { [weak self] in
                guard let self else { return }
                let screen = self.menuBarStatusItem?.button?.window?.screen ?? self.screenUnderMouseOrMain()
                if let screen {
                    self.activeMenuBarAnchorRect = self.anchorRect(for: screen)
                    self.handleHover(screenID: NotchGeometry.screenID(for: screen), inside: true)
                }
            }
            proxy.onExit = { [weak self] in
                guard let self else { return }
                let sid = (self.menuBarStatusItem?.button?.window?.screen ?? self.screenUnderMouseOrMain())
                    .map { NotchGeometry.screenID(for: $0) } ?? self.state.hoveredScreenID
                if let sid {
                    self.handleHover(screenID: sid, inside: false)
                }
            }
            let area = NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: proxy,
                userInfo: nil
            )
            button.addTrackingArea(area)
            self.menuBarHost = host
            self.menuBarHoverProxy = proxy
            self.menuBarHoverArea = area
        }
        self.menuBarStatusItem = item
        syncMenuBarHoverMonitor(enabled: true)

        DispatchQueue.main.async { [weak self] in
            self?.cacheMenuBarButtonFrameIfAvailable()
            if self?.state.panelExpandedScreenID != nil {
                self?.reconcileAllPanels()
            }
        }
    }

    private func removeMenuBarStatusItem() {
        syncMenuBarHoverMonitor(enabled: false)
        if let button = menuBarStatusItem?.button, let area = menuBarHoverArea {
            button.removeTrackingArea(area)
        }
        menuBarHoverArea = nil
        menuBarHoverProxy = nil
        menuBarHost?.removeFromSuperview()
        menuBarHost = nil
        if let item = menuBarStatusItem {
            NSStatusBar.system.removeStatusItem(item)
            menuBarStatusItem = nil
        }
        lastAnchorScreenFrame = nil
        lastStatusItemFrame = nil
        activeMenuBarAnchorRect = nil
    }

    private func liveVisiblePillRect() -> (screen: NSScreen, rect: NSRect)? {
        guard let btn = menuBarStatusItem?.button,
              let win = btn.window,
              let scr = win.screen,
              win.frame.width > 10 else { return nil }
        let inWin = btn.convert(btn.bounds, to: nil)
        let fullRect = win.convertToScreen(inWin)
        guard NotchGeometry.isMenuBarWindowPlaced(fullRect, on: scr.frame) else { return nil }
        return (scr, fullRect)
    }

    private func cacheMenuBarButtonFrameIfAvailable() {
        guard let live = liveVisiblePillRect() else { return }
        lastAnchorScreenFrame = live.screen.frame
        lastStatusItemFrame = live.rect
    }

    private func screenUnderMouseOrMain() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        let sorted = NotchGeometry.sortedScreens()
        return sorted.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main ?? sorted.first
    }

    private func anchorRect(for screen: NSScreen) -> NSRect? {
        cacheMenuBarButtonFrameIfAvailable()
        let targetID = NotchGeometry.screenID(for: screen)
        if let cachedAnchor = lastAnchorScreenFrame,
           let cachedItem = lastStatusItemFrame {
            if let btnWinScr = menuBarStatusItem?.button?.window?.screen,
               NotchGeometry.screenID(for: btnWinScr) == targetID {
                return cachedItem
            }
            return NotchGeometry.mirroredStatusItemRect(
                on: screen.frame,
                visibleMaxY: screen.visibleFrame.maxY,
                anchorScreenFrame: cachedAnchor,
                statusItemFrame: cachedItem
            )
        }
        return nil
    }

    private func syncMenuBarHoverMonitor(enabled: Bool) {
        if !enabled {
            if let m = menuBarMouseMonitor {
                NSEvent.removeMonitor(m)
                menuBarMouseMonitor = nil
            }
            lastMenuBarHoveredScreenID = nil
            return
        }
        guard menuBarMouseMonitor == nil else { return }
        menuBarMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
            guard let self,
                  NotchConfig.shared.enabled,
                  NotchConfig.shared.style == .menuBar else { return }
            let mouse = NSEvent.mouseLocation
            var hitScreen: NSScreen?
            for screen in NSScreen.screens {
                guard screen.frame.contains(mouse),
                      mouse.y >= screen.frame.maxY - 40 else { continue }
                if let rect = self.anchorRect(for: screen) {
                    var hit = rect.insetBy(dx: -4, dy: -4)
                    // Bridge the gap down to an open dropdown so crossing it never reads as "left the pill".
                    let sid = NotchGeometry.screenID(for: screen)
                    if self.state.visualExpandedScreenID == sid, let panelFrame = self.panels[sid]?.panel.frame {
                        hit = hit.union(NSRect(x: rect.minX - 4, y: panelFrame.maxY - 2, width: rect.width + 8, height: max(0, rect.minY - panelFrame.maxY) + 4))
                    }
                    if hit.contains(mouse) {
                        hitScreen = screen
                        break
                    }
                }
            }
            let hitSID = hitScreen.map { NotchGeometry.screenID(for: $0) }
            if hitSID == self.lastMenuBarHoveredScreenID { return }
            let prevSID = self.lastMenuBarHoveredScreenID
            self.lastMenuBarHoveredScreenID = hitSID
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if let prevSID, prevSID != hitSID {
                    self.handleHover(screenID: prevSID, inside: false)
                }
                if let hitScreen, let hitSID {
                    self.activeMenuBarAnchorRect = self.anchorRect(for: hitScreen)
                    self.handleHover(screenID: hitSID, inside: true)
                }
            }
        }
    }

    var menuBarAnchorButton: NSStatusBarButton? {
        menuBarStatusItem?.button
    }

    var menuBarVisibleAnchorRectInButton: NSRect? {
        guard let btn = menuBarStatusItem?.button else { return nil }
        let b = btn.bounds
        let w = min(b.width, state.menuBarPillWidth)
        return NSRect(x: 0, y: 0, width: w > 10 ? w : b.width, height: b.height)
    }

    func setMainPopoverVisible(_ visible: Bool) {
        mainPopoverVisible = visible
        if visible {
            collapseDrawerImmediate()
            reconcileAllPanels()
        }
    }

    @objc private func handleMenuBarButtonClick(_ sender: Any?) {
        guard NotchConfig.shared.enabled, NotchConfig.shared.style == .menuBar else { return }
        let event = NSApp.currentEvent
        let isRightClick = (event?.type == .rightMouseUp || event?.type == .rightMouseDown)
        let targetScreen = screenUnderMouseOrMain() ?? menuBarStatusItem?.button?.window?.screen
        guard let targetScreen else { return }
        let sid = NotchGeometry.screenID(for: targetScreen)
        activeMenuBarAnchorRect = anchorRect(for: targetScreen)

        if isRightClick {
            if NotchConfig.shared.mergeMenuBarIcon {
                collapseDrawer()
                openDashboardAction?()
                return
            }
            state.activeTab = .settings
            if state.visualExpandedScreenID == sid && state.pinnedScreenID == sid {
                collapseDrawer()
            } else {
                expandDrawer(screenID: sid, pinned: true)
            }
            return
        }

        if mainPopoverVisible {
            openDashboardAction?()
            expandDrawer(screenID: sid, pinned: true)
            return
        }

        if state.visualExpandedScreenID == sid {
            let justHoverExpanded = (state.pinnedScreenID == nil) && (Date().timeIntervalSince1970 - lastHoverExpandAt < 0.65)
            if justHoverExpanded {
                state.pinnedScreenID = sid
            } else {
                collapseDrawer()
            }
        } else {
            expandDrawer(screenID: sid, pinned: true)
        }
    }

    private func ensureFloatingPanel(
        for screenID: UInt32,
        placement: NotchGeometry.Placement,
        config: NotchConfig
    ) -> (panel: NotchPanel, host: NSHostingView<NotchPillContainerView>) {
        if let existing = panels[screenID] {
            return existing
        }
        let panel = NotchPanel(contentRect: placement.frame)
        let root = NotchPillContainerView(
            screenID: screenID,
            state: state,
            config: config,
            onTapCollapsed: { [weak self] in self?.handleTapCollapsed(screenID: screenID) },
            onTogglePin: { [weak self] in self?.togglePin(screenID: screenID) },
            onHoverChanged: { [weak self] inside in self?.handleHover(screenID: screenID, inside: inside) },
            onSwitchScreen: { [weak self] idx in self?.switchToScreen(index: idx) },
            onOpenDashboard: { [weak self] in
                self?.collapseDrawer()
                self?.openDashboardAction?()
            },
            onFocusDone: { [weak self] in self?.collapseDrawer() },
            onActionToast: { [weak self] text in self?.showToast(text, on: screenID) },
            vitals: vitalsStore
        )
        let host = NSHostingView(rootView: root)
        // The panel frame is driven by `reconcileAllPanels`; don't let SwiftUI re-measure the 680x400 tree for
        // intrinsic size / min-max constraints on every state change (that showed up as dropped frames on hover).
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: placement.frame.size)
        panel.contentView = host
        let created = (panel, host)
        panels[screenID] = created
        return created
    }

    func reconcileAllPanels() {
        let targets = targetScreens()
        let cfg = NotchConfig.shared
        let expSize = NSSize(width: 680, height: 400)

        guard cfg.enabled, !targets.isEmpty else {
            removeMenuBarStatusItem()
            for (sid, pair) in panels {
                pair.panel.orderOut(nil)
                pair.panel.close()
                panels.removeValue(forKey: sid)
                state.placements.removeValue(forKey: sid)
            }
            collapseDrawerImmediate()
            return
        }

        if cfg.style == .menuBar {
            ensureMenuBarStatusItem(hasToast: !state.toastByScreen.isEmpty)

            let wantedIDs = Set(targets.map { NotchGeometry.screenID(for: $0) })
            if let expID = state.panelExpandedScreenID, !wantedIDs.contains(expID) {
                collapseDrawerImmediate()
            }

            let expSID = state.panelExpandedScreenID
            for (sid, pair) in panels where sid != expSID {
                pair.panel.orderOut(nil)
            }

            guard let expSID,
                  let screen = targets.first(where: { NotchGeometry.screenID(for: $0) == expSID }) else {
                return
            }

            let anchor = anchorRect(for: screen) ?? activeMenuBarAnchorRect
            let placement = NotchGeometry.computeMenuBarDropdown(
                screenFrame: screen.frame,
                visibleMaxY: screen.visibleFrame.maxY,
                anchorRect: anchor,
                verticalGap: CGFloat(cfg.verticalGap),
                expandedSize: expSize
            )
            if state.placements[expSID] != placement {
                state.placements[expSID] = placement
            }
            if let anchorMid = anchor?.midX, placement.frame.width > 0 {
                let frac = min(0.88, max(0.12, (anchorMid - placement.frame.minX) / placement.frame.width))
                if abs(state.menuBarAnchorFractionX - frac) > 0.01 {
                    state.menuBarAnchorFractionX = frac
                }
            }

            let pair = ensureFloatingPanel(for: expSID, placement: placement, config: cfg)
            pair.panel.allowsKeyFocus = true
            if pair.panel.frame != placement.frame {
                pair.panel.setFrame(placement.frame, display: true, animate: false)
                pair.host.frame = NSRect(origin: .zero, size: placement.frame.size)
            }
            if !pair.panel.isVisible {
                pair.panel.orderFrontRegardless()
            }
            if state.visualExpandedScreenID == expSID && state.activeReplyOpen {
                pair.panel.makeKey()
            }
            return
        }

        // Overlay modes (.floatingIsland / .topNotch)
        removeMenuBarStatusItem()
        let wantedIDs = Set(targets.map { NotchGeometry.screenID(for: $0) })

        for (sid, pair) in panels where !wantedIDs.contains(sid) {
            pair.panel.orderOut(nil)
            pair.panel.close()
            panels.removeValue(forKey: sid)
            state.placements.removeValue(forKey: sid)
        }

        if let expID = state.panelExpandedScreenID, !wantedIDs.contains(expID) {
            collapseDrawerImmediate()
        }

        for screen in targets {
            let sid = NotchGeometry.screenID(for: screen)
            let isPanelExpanded = state.panelExpandedScreenID == sid
            let isVisualExpanded = state.visualExpandedScreenID == sid
            let isHovered = state.hoveredScreenID == sid
            let hasToast = state.toastByScreen[sid] != nil
            let isHoverPeekOnly = (cfg.displayMode == .hover) && !isPanelExpanded && !isHovered && !hasToast
            let dims = collapsedDimensions(hasToast: hasToast)

            let placement = NotchGeometry.compute(
                screenFrame: screen.frame,
                visibleMaxY: screen.visibleFrame.maxY,
                safeAreaTop: screen.safeAreaInsets.top,
                auxLeft: screen.auxiliaryTopLeftArea,
                auxRight: screen.auxiliaryTopRightArea,
                style: cfg.style,
                horizontalOffset: CGFloat(cfg.horizontalOffset),
                verticalGap: CGFloat(cfg.verticalGap),
                collapsedWingWidth: dims.wingWidth,
                collapsedWidth: dims.noNotchWidth,
                expandedSize: expSize,
                isExpanded: isPanelExpanded,
                isHoverPeekOnly: isHoverPeekOnly
            )

            if state.placements[sid] != placement {
                state.placements[sid] = placement
            }

            let pair = ensureFloatingPanel(for: sid, placement: placement, config: cfg)
            pair.panel.allowsKeyFocus = isPanelExpanded
            if pair.panel.frame != placement.frame {
                pair.panel.setFrame(placement.frame, display: true, animate: false)
                pair.host.frame = NSRect(origin: .zero, size: placement.frame.size)
            }
            if !pair.panel.isVisible {
                pair.panel.orderFrontRegardless()
            }
            if isVisualExpanded && state.activeReplyOpen {
                pair.panel.makeKey()
            }
        }
    }

    // MARK: - Interactions & Hover Bloom

    func toggleDrawerOnActiveScreen() {
        let sorted = NotchGeometry.sortedScreens()
        guard !sorted.isEmpty else { return }
        let mouse = NSEvent.mouseLocation
        let target: NSScreen = {
            if NotchConfig.shared.style != .menuBar && NotchConfig.shared.screenScope == .single {
                let idx = min(max(0, NotchConfig.shared.pinnedScreenIndex), sorted.count - 1)
                return sorted[idx]
            }
            return sorted.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main ?? sorted[0]
        }()
        let sid = NotchGeometry.screenID(for: target)
        if NotchConfig.shared.style == .menuBar {
            activeMenuBarAnchorRect = anchorRect(for: target)
        }
        if state.visualExpandedScreenID == sid {
            collapseDrawer()
        } else {
            expandDrawer(screenID: sid, pinned: true)
        }
    }

    private func handleTapCollapsed(screenID: UInt32) {
        if state.visualExpandedScreenID == screenID {
            collapseDrawer()
        } else {
            expandDrawer(screenID: screenID, pinned: true)
        }
    }

    private func togglePin(screenID: UInt32) {
        if state.pinnedScreenID == screenID {
            state.pinnedScreenID = nil
        } else {
            state.pinnedScreenID = screenID
        }
    }

    func expandDrawer(screenID: UInt32, pinned: Bool) {
        hoverExpandWork?.cancel()
        hoverExpandWork = nil
        hoverCollapseWork?.cancel()
        panelShrinkWork?.cancel()

        if pinned {
            state.pinnedScreenID = screenID
        }
        if NotchConfig.shared.style == .menuBar,
           let targetScreen = NotchGeometry.sortedScreens().first(where: { NotchGeometry.screenID(for: $0) == screenID }) {
            activeMenuBarAnchorRect = anchorRect(for: targetScreen)
        }
        state.panelExpandedScreenID = screenID
        installDismissMonitors()
        reconcileAllPanels()

        // Commit the collapsed first frame before animating, so the spring starts from a drawn state instead of
        // "stall half a beat, then pop". This is the only expand animation (the views no longer add their own).
        if let pair = panels[screenID] {
            pair.host.layoutSubtreeIfNeeded()
            pair.panel.displayIfNeeded()
        }
        CATransaction.flush()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.state.panelExpandedScreenID == screenID else { return }
            withAnimation(Self.expandAnimation) {
                self.state.visualExpandedScreenID = screenID
            }
        }

        // Orca CLI refresh spawns subprocesses and republishes the snapshot; run it after the animation lands
        // (cancelled if the drawer closes first) so the spring is never interrupted mid-flight.
        deferredRefreshWork?.cancel()
        let refresh = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.deferredRefreshWork = nil
            guard self.state.panelExpandedScreenID == screenID else { return }
            OrcaMonitor.shared.refreshNow(includeRemote: false)
            OrcaMonitor.shared.refreshRemoteIfStale(minInterval: 10.0)
            if NotchConfig.shared.style == .menuBar, let pair = self.panels[screenID] {
                pair.panel.hasShadow = true
                pair.panel.invalidateShadow()
            }
        }
        deferredRefreshWork = refresh
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.38, execute: refresh)
    }

    static let expandAnimation = Animation.spring(response: 0.32, dampingFraction: 0.86)
    static let collapseAnimation = Animation.spring(response: 0.24, dampingFraction: 0.90)

    func collapseDrawer() {
        HotkeyRecorderSession.shared.cancel()
        hoverExpandWork?.cancel()
        hoverExpandWork = nil
        hoverCollapseWork?.cancel()
        guard state.panelExpandedScreenID != nil || state.visualExpandedScreenID != nil else { return }
        state.pinnedScreenID = nil
        state.activeReplyOpen = false
        removeDismissMonitors()
        deferredRefreshWork?.cancel()
        deferredRefreshWork = nil
        // The native window shadow is computed from a still frame; drop it while the content fades out.
        for (_, pair) in panels where pair.panel.hasShadow { pair.panel.hasShadow = false }

        withAnimation(Self.collapseAnimation) {
            state.visualExpandedScreenID = nil
        }

        panelShrinkWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.state.visualExpandedScreenID == nil else { return }
            self.state.panelExpandedScreenID = nil
            self.reconcileAllPanels()
        }
        panelShrinkWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26, execute: work)
    }

    private func collapseDrawerImmediate() {
        deferredRefreshWork?.cancel()
        deferredRefreshWork = nil
        for (_, pair) in panels where pair.panel.hasShadow { pair.panel.hasShadow = false }
        hoverExpandWork?.cancel()
        hoverExpandWork = nil
        hoverCollapseWork?.cancel()
        panelShrinkWork?.cancel()
        state.pinnedScreenID = nil
        state.activeReplyOpen = false
        state.visualExpandedScreenID = nil
        state.panelExpandedScreenID = nil
        removeDismissMonitors()
    }

    func switchToNextScreen() {
        let sorted = NotchGeometry.sortedScreens()
        guard !sorted.isEmpty else { return }
        if sorted.count == 1 {
            let sid = NotchGeometry.screenID(for: sorted[0])
            showToast(L("仅 1 块屏幕", "Only 1 display"), on: sid)
            return
        }
        let mouse = NSEvent.mouseLocation
        let currentIndex: Int = {
            if NotchConfig.shared.style != .menuBar && NotchConfig.shared.screenScope == .single {
                return min(max(0, NotchConfig.shared.pinnedScreenIndex), sorted.count - 1)
            }
            return sorted.firstIndex(where: { $0.frame.contains(mouse) }) ?? 0
        }()
        let nextIndex = (currentIndex + 1) % sorted.count
        switchToScreen(index: nextIndex)
    }

    private func focusTopmostAppOnScreen(_ target: NSScreen, primaryHeight: CGFloat) {
        let cgRect = NotchGeometry.cgScreenRect(for: target.frame, primaryHeight: primaryHeight)
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return
        }
        let selfPID = ProcessInfo.processInfo.processIdentifier
        for w in list {
            let layer = w[kCGWindowLayer as String] as? Int ?? -1
            guard layer == 0 else { continue }
            let alpha = w[kCGWindowAlpha as String] as? Double ?? 1
            guard alpha > 0.01 else { continue }
            let pid = w[kCGWindowOwnerPID as String] as? Int32 ?? 0
            guard pid > 0, pid != selfPID else { continue }
            let b = w[kCGWindowBounds as String] as? [String: Any] ?? [:]
            let r = CGRect(
                x: b["X"] as? Double ?? 0,
                y: b["Y"] as? Double ?? 0,
                width: b["Width"] as? Double ?? 0,
                height: b["Height"] as? Double ?? 0
            )
            guard r.width >= 80, r.height >= 60 else { continue }
            if cgRect.contains(CGPoint(x: r.midX, y: r.midY)) {
                NSRunningApplication(processIdentifier: pid)?.activate()
                return
            }
        }
    }

    func switchToScreen(index: Int) {
        let sorted = NotchGeometry.sortedScreens()
        guard !sorted.isEmpty else { return }
        let targetIndex = min(max(0, index), sorted.count - 1)
        let target = sorted[targetIndex]
        let targetSID = NotchGeometry.screenID(for: target)
        let wasExpanded = state.panelExpandedScreenID != nil
        let wasPinned = state.pinnedScreenID != nil

        if NotchConfig.shared.style != .menuBar && NotchConfig.shared.screenScope == .single {
            NotchConfig.shared.pinnedScreenIndex = targetIndex
        }

        let primaryHeight = sorted.first(where: { $0.frame.origin == .zero })?.frame.height ?? sorted[0].frame.height
        let cgPoint = CGPoint(x: target.frame.midX, y: primaryHeight - target.frame.midY)
        CGWarpMouseCursorPosition(cgPoint)
        CGAssociateMouseAndMouseCursorPosition(boolean_t(1))
        if !wasExpanded {
            focusTopmostAppOnScreen(target, primaryHeight: primaryHeight)
        }

        if NotchConfig.shared.style == .menuBar {
            activeMenuBarAnchorRect = anchorRect(for: target)
        }

        let label = target.safeAreaInsets.top > 0
            ? L("屏 \(targetIndex + 1)", "D\(targetIndex + 1)")
            : L("屏 \(targetIndex + 1) · \(target.localizedName)", "Display \(targetIndex + 1) · \(target.localizedName)")

        if wasExpanded {
            expandDrawer(screenID: targetSID, pinned: wasPinned)
        } else {
            reconcileAllPanels()
        }
        showToast(label, on: targetSID)
    }

    private func showToast(_ text: String, on screenID: UInt32) {
        toastClearWork?.cancel()
        state.toastByScreen.removeAll()
        state.toastByScreen[screenID] = text
        reconcileAllPanels()
        let work = DispatchWorkItem { [weak self] in
            self?.state.toastByScreen.removeValue(forKey: screenID)
            self?.reconcileAllPanels()
        }
        toastClearWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.15, execute: work)
    }

    private func handleHover(screenID: UInt32, inside: Bool) {
        hoverLeaveWork?.cancel()
        if inside {
            hoverCollapseWork?.cancel()
            if state.hoveredScreenID != screenID {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.72)) {
                    state.hoveredScreenID = screenID
                }
                if NotchConfig.shared.style != .menuBar && NotchConfig.shared.displayMode == .hover {
                    reconcileAllPanels()
                }
            }
            if state.visualExpandedScreenID == nil,
               !mainPopoverVisible,
               hoverExpandWork == nil,
               let delay = NotchConfig.shared.hoverExpand.delay {
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.hoverExpandWork = nil
                    guard self.state.hoveredScreenID == screenID,
                          self.state.visualExpandedScreenID == nil else { return }
                    self.lastHoverExpandAt = Date().timeIntervalSince1970
                    self.expandDrawer(screenID: screenID, pinned: false)
                }
                hoverExpandWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            }
        } else {
            hoverExpandWork?.cancel()
            hoverExpandWork = nil
            let leaveWork = DispatchWorkItem { [weak self] in
                guard let self else { return }
                if self.state.hoveredScreenID == screenID {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.82)) {
                        self.state.hoveredScreenID = nil
                    }
                    if NotchConfig.shared.style != .menuBar && NotchConfig.shared.displayMode == .hover && self.state.panelExpandedScreenID == nil {
                        self.reconcileAllPanels()
                    }
                }
            }
            hoverLeaveWork = leaveWork
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: leaveWork)

            if state.visualExpandedScreenID == screenID,
               state.pinnedScreenID != screenID,
               !state.activeReplyOpen {
                hoverCollapseWork?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    guard let self,
                          self.state.hoveredScreenID != screenID,
                          self.state.pinnedScreenID != screenID,
                          !self.state.activeReplyOpen else { return }
                    self.collapseDrawer()
                }
                hoverCollapseWork = work
                // Grace period so a slightly-off diagonal move from the pill into the dropdown doesn't close it.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.42, execute: work)
            }
        }
    }

    private func installDismissMonitors() {
        removeDismissMonitors()
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, let expID = self.state.panelExpandedScreenID, let pair = self.panels[expID] else { return }
            let loc = NSEvent.mouseLocation
            if pair.panel.frame.contains(loc) { return }
            if NotchConfig.shared.style == .menuBar {
                for screen in NSScreen.screens where screen.frame.contains(loc) {
                    if let hitRect = self.anchorRect(for: screen), hitRect.insetBy(dx: -4, dy: -4).contains(loc) {
                        return
                    }
                }
            }
            DispatchQueue.main.async { self.collapseDrawer() }
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if HotkeyRecorderSession.shared.activeTarget != nil {
                return event
            }
            if event.keyCode == 53 {
                DispatchQueue.main.async { self?.collapseDrawer() }
                return nil
            }
            return event
        }
    }

    private func removeDismissMonitors() {
        if let m = globalMouseMonitor { NSEvent.removeMonitor(m); globalMouseMonitor = nil }
        if let k = localKeyMonitor { NSEvent.removeMonitor(k); localKeyMonitor = nil }
    }
}

// MARK: - SwiftUI Menu Bar Pill & Hub View

private struct MenuBarPillView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var state: NotchHUDState
    @ObservedObject var config: NotchConfig

    private var isHoveredOrExpanded: Bool {
        state.hoveredScreenID != nil || state.visualExpandedScreenID != nil
    }

    private var palette: NotchPalette { NotchPalette(config: config, scheme: colorScheme) }

    private var isDarkChrome: Bool {
        switch config.surface {
        case .frostedGlass: return colorScheme == .dark
        case .tintedGlass, .solidBlack: return true
        case .lightPaper, .warmPaper, .mistGray, .followSystem: return !palette.isLight
        }
    }

    private var alertInk: Color {
        isDarkChrome ? Color(red: 1.0, green: 0.52, blue: 0.20) : Color(red: 0.90, green: 0.30, blue: 0.06)
    }

    private var hasUrgentBotAlert: Bool { !state.orca.urgentBotAlerts.isEmpty }

    private var activeToast: String? {
        state.toastByScreen.values.first
    }

    private var hasCollectorOffline: Bool {
        state.orca.collectors.contains(where: { !$0.reachable })
    }

    private var accentColor: Color {
        if hasUrgentBotAlert { return alertInk }
        if state.orca.urgentCount > 0 { return isDarkChrome ? .orange : Color(red: 0.88, green: 0.45, blue: 0.05) }
        if state.orca.blockedTaskCount > 0 { return isDarkChrome ? Color(red: 1.0, green: 0.42, blue: 0.35) : Color(red: 0.84, green: 0.18, blue: 0.18) }
        if state.orca.pendingCount > 0 { return isDarkChrome ? Color(red: 0.36, green: 0.72, blue: 1.0) : Color(red: 0.08, green: 0.44, blue: 0.90) }
        if state.orca.activeTaskCount > 0 { return isDarkChrome ? Color(red: 0.30, green: 0.85, blue: 0.56) : Color(red: 0.08, green: 0.62, blue: 0.34) }
        return isDarkChrome ? .white : .black
    }

    private var wslCyan: Color {
        isDarkChrome ? Color(red: 0.36, green: 0.86, blue: 0.98) : Color(red: 0.04, green: 0.52, blue: 0.78)
    }

    private var pillTooltipText: String {
        var parts = [
            "Mac \(state.orca.macActiveCount)",
            "WSL \(state.orca.wslActiveCount)",
            L("待确认 \(state.orca.urgentCount) · 未读 \(state.orca.pendingCount - state.orca.urgentCount)", "To confirm \(state.orca.urgentCount) · unread \(state.orca.pendingCount - state.orca.urgentCount)")
        ]
        if state.orca.blockedTaskCount > 0 {
            parts.append(L("异常 \(state.orca.blockedTaskCount)", "Alert \(state.orca.blockedTaskCount)"))
        }
        let offline = state.orca.collectors.filter { !$0.reachable }.map(\.label)
        if !offline.isEmpty {
            parts.append(L("离线: ", "Offline: ") + offline.joined(separator: ","))
        }
        return parts.joined(separator: " · ")
    }

    private var primaryInk: Color {
        isDarkChrome ? .white.opacity(0.95) : .black.opacity(0.86)
    }

    private var mutedInk: Color {
        isDarkChrome ? .white.opacity(0.62) : .black.opacity(0.55)
    }

    private var runningGreen: Color {
        isDarkChrome ? Color(red: 0.30, green: 0.88, blue: 0.56) : Color(red: 0.06, green: 0.62, blue: 0.34)
    }

    private var pendingBlue: Color {
        isDarkChrome ? Color(red: 0.36, green: 0.74, blue: 1.0) : Color(red: 0.08, green: 0.44, blue: 0.90)
    }

    private func quotaColor(_ pct: Int?) -> Color {
        guard let pct else { return mutedInk }
        if pct >= 40 { return runningGreen }
        if pct >= 15 { return isDarkChrome ? .orange : Color(red: 0.85, green: 0.44, blue: 0.04) }
        return isDarkChrome ? Color(red: 1.0, green: 0.38, blue: 0.38) : Color(red: 0.84, green: 0.18, blue: 0.18)
    }

    @ViewBuilder
    private var pillFill: some View {
        switch config.surface {
        case .lightPaper, .warmPaper, .mistGray, .followSystem:
            Capsule()
                .fill(palette.baseColor.opacity(isHoveredOrExpanded ? 0.99 : max(0.88, config.idleOpacity)))
        case .frostedGlass:
            if colorScheme == .dark {
                Capsule()
                    .fill(Color.white.opacity((isHoveredOrExpanded ? 0.20 : 0.11) * max(0.45, config.idleOpacity)))
            } else {
                Capsule()
                    .fill(Color.black.opacity((isHoveredOrExpanded ? 0.115 : 0.068) * max(0.45, config.idleOpacity)))
            }
        case .tintedGlass:
            Capsule()
                .fill(Color(red: 0.07, green: 0.08, blue: 0.11).opacity(isHoveredOrExpanded ? max(0.88, config.idleOpacity) : max(0.42, config.idleOpacity * 0.78)))
        case .solidBlack:
            Capsule()
                .fill(Color(red: 0.035, green: 0.035, blue: 0.045).opacity(isHoveredOrExpanded ? 0.98 : max(0.88, config.idleOpacity)))
        }
    }

    private var pillStroke: Color {
        if isHoveredOrExpanded {
            return accentColor.opacity(isDarkChrome ? 0.60 : 0.55)
        }
        return isDarkChrome ? Color.white.opacity(0.18) : Color.black.opacity(0.13)
    }

    var body: some View {
        // Hover / expand changes already arrive inside the controller's `withAnimation`; no second spring here.
        pillCapsule
            .padding(.horizontal, 3)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var pillCapsule: some View {
        HStack(spacing: 6) {
            if let toast = activeToast {
                Image(systemName: "display")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(accentColor)
                Text(toast)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(primaryInk)
                    .lineLimit(1)
            } else {
                if let alert = state.pillAlert, alert.showsBadge {
                    // 一抬头直显: unread urgent bot alert shows its short badge right in the menu bar.
                    let icon = (alert.kind == "discuss" || alert.kind == "decision") ? "💬 " : ((alert.kind == "blocked" || alert.kind == "error") ? "⚠️ " : "⚡ ")
                    let suffix = alert.urgentCount > 1 ? " +\(alert.urgentCount - 1)" : ""
                    HStack(spacing: 4) {
                        NotchBreathingDot(color: alertInk)
                        Text(icon + alert.badge + suffix)
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(alertInk)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.85, anchor: .leading)))
                }
                if config.showRunning {
                    HStack(spacing: 3.5) {
                        Circle()
                            .fill(state.orca.blockedTaskCount > 0 ? Color(red: 1.0, green: 0.42, blue: 0.35) : (state.orca.anyReachable ? (state.orca.activeTaskCount > 0 ? runningGreen : mutedInk.opacity(0.45)) : Color.gray.opacity(0.5)))
                            .frame(width: 6, height: 6)
                        Text(state.orca.anyReachable ? "\(state.orca.activeTaskCount)" : "—")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(state.orca.activeTaskCount > 0 ? primaryInk : mutedInk)
                        if state.orca.wslActiveCount > 0 {
                            Text("W\(state.orca.wslActiveCount)")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(wslCyan)
                        }
                        if state.orca.blockedTaskCount > 0 || hasCollectorOffline {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(isDarkChrome ? .orange : Color(red: 0.86, green: 0.42, blue: 0.04))
                        }
                    }
                }

                if config.showPending {
                    let count = state.orca.pendingCount
                    let tint: Color = count == 0 ? mutedInk : (hasUrgentBotAlert ? alertInk : (state.orca.urgentCount > 0 ? (isDarkChrome ? .orange : Color(red: 0.88, green: 0.45, blue: 0.05)) : pendingBlue))
                    HStack(spacing: 2.5) {
                        Image(systemName: count > 0 ? "bell.badge.fill" : "checkmark.circle")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(tint)
                        Text("\(count)")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(count > 0 ? tint : mutedInk)
                    }
                }

                let hasLeft = config.showRunning || config.showPending
                let hasRight = config.showQuota || (config.showPoolDots && !state.quota.pools.isEmpty) || config.showTokens
                if hasLeft && hasRight {
                    Rectangle()
                        .fill(isDarkChrome ? Color.white.opacity(0.18) : Color.black.opacity(0.14))
                        .frame(width: 1, height: 11)
                }

                if config.showQuota {
                    if config.quotaStyle == .tightest, let tight = state.quota.tightestPool, let pct = tight.primaryRemaining {
                        HStack(spacing: 3) {
                            Text(tight.shortName)
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(mutedInk)
                                .lineLimit(1)
                            Text("\(pct)%")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundStyle(quotaColor(pct))
                        }
                    } else {
                        let pct = state.quota.overallRemainingPct
                        HStack(spacing: 2.5) {
                            Text(L("余", "Rem"))
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(mutedInk)
                            Text(pct.map { "\($0)%" } ?? "—")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundStyle(quotaColor(pct))
                        }
                    }
                }

                if config.showPoolDots && !state.quota.pools.isEmpty {
                    HStack(spacing: 2.5) {
                        ForEach(state.quota.pools.prefix(6)) { pool in
                            Circle()
                                .fill(quotaColor(pool.primaryRemaining))
                                .frame(width: 4.5, height: 4.5)
                        }
                    }
                }

                if config.showTokens {
                    Text(state.quota.todayTokensText)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(primaryInk.opacity(0.82))
                        .lineLimit(1)
                }

                if !hasLeft && !hasRight {
                    Image(systemName: "circle.grid.2x2")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(primaryInk)
                }
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 22)
        .background(pillFill)
        .overlay(
            Capsule().strokeBorder(pillStroke, lineWidth: isHoveredOrExpanded ? 1.0 : 0.65)
        )
        .scaleEffect(isHoveredOrExpanded && state.visualExpandedScreenID == nil ? 1.03 : 1.0)
        .help(pillTooltipText)
    }
}

/// Soft pulsing dot for an unread urgent bot alert (only mounted while the badge is sticky, ≤ sticky_pill_sec).
private struct NotchBreathingDot: View {
    let color: Color
    @State private var pulse = false

    var body: some View {
        ZStack {
            Circle().fill(color.opacity(0.35)).frame(width: 10, height: 10).scaleEffect(pulse ? 1.0 : 0.55).opacity(pulse ? 0 : 0.9)
            Circle().fill(color).frame(width: 6, height: 6)
        }
        .frame(width: 10, height: 10)
        .onAppear {
            withAnimation(.easeOut(duration: 1.1).repeatForever(autoreverses: false)) { pulse = true }
        }
    }
}

/// CPU / memory / disk line in the hub; the only view that observes `NotchVitalsStore`.
private struct NotchVitalsFooter: View {
    @ObservedObject var store: NotchVitalsStore
    let palette: NotchPalette

    var body: some View {
        HStack(spacing: 5) {
            Text("Mac").foregroundStyle(palette.ink(0.45))
            Text("CPU " + (store.vitals.cpuPct.map { "\($0)%" } ?? "—"))
            Text("·").foregroundStyle(palette.ink(0.3))
            Text(L("余\(store.vitals.freeMemPct)%", "Mem\(store.vitals.freeMemPct)%"))
            Text("·").foregroundStyle(palette.ink(0.3))
            Text(String(format: "%.0fG", store.vitals.diskFreeGB))
        }
    }
}

private struct NotchPillContainerView: View {
    let screenID: UInt32
    @ObservedObject var state: NotchHUDState
    @ObservedObject var config: NotchConfig
    @ObservedObject private var recorder = HotkeyRecorderSession.shared
    let onTapCollapsed: () -> Void
    let onTogglePin: () -> Void
    let onHoverChanged: (Bool) -> Void
    let onSwitchScreen: (Int) -> Void
    let onOpenDashboard: () -> Void
    let onFocusDone: () -> Void
    let onActionToast: (String) -> Void
    /// Not observed here: only `NotchVitalsFooter` subscribes, so CPU ticks don't diff the whole hub.
    let vitals: NotchVitalsStore

    @State private var replyingMessageId: String? = nil
    @State private var replyText: String = ""
    @State private var sendingMessageId: String? = nil
    @State private var replyErrorMessageId: String? = nil
    @State private var expandedTaskIDs: Set<String> = []
    @State private var taskFilter: NotchTaskFilter = .all
    @State private var showTaskDetails = false
    @State private var actionToast: String? = nil

    private var placement: NotchGeometry.Placement {
        state.placements[screenID] ?? NotchGeometry.Placement(
            frame: NSRect(x: 0, y: 0, width: 236, height: 24),
            collapsedWidth: 236,
            collapsedHeight: 24,
            expandedWidth: 680,
            expandedHeight: 400,
            hasHardwareNotch: false,
            usesConcaveNotch: false,
            notchWidth: 0,
            notchHeight: 24,
            leftWingWidth: 0,
            rightWingWidth: 0,
            topClearance: 0
        )
    }

    @Environment(\.colorScheme) private var colorScheme
    private var palette: NotchPalette { NotchPalette(config: config, scheme: colorScheme) }
    private var isVisuallyExpanded: Bool { state.visualExpandedScreenID == screenID }
    private var isHovered: Bool { state.hoveredScreenID == screenID }
    private var isPinned: Bool { state.pinnedScreenID == screenID }
    private var toastText: String? { state.toastByScreen[screenID] }
    private var isPeekOnly: Bool { config.displayMode == .hover && !isVisuallyExpanded && !isHovered && toastText == nil }

    private var currentWidth: CGFloat {
        isVisuallyExpanded ? placement.expandedWidth : placement.collapsedWidth
    }

    private var currentHeight: CGFloat {
        isVisuallyExpanded ? placement.expandedHeight : placement.collapsedHeight
    }

    private var effectiveOpacity: Double {
        if isVisuallyExpanded { return max(config.idleOpacity, 0.94) }
        if isHovered { return max(config.idleOpacity, 0.95) }
        return config.idleOpacity
    }

    private var accentColor: Color {
        if state.orca.urgentCount > 0 { return .orange }
        if state.orca.blockedTaskCount > 0 { return Color(red: 1.0, green: 0.42, blue: 0.35) }
        if state.orca.pendingCount > 0 { return Color(red: 0.36, green: 0.72, blue: 1.0) }
        if state.orca.activeTaskCount > 0 { return Color(red: 0.30, green: 0.85, blue: 0.56) }
        return .white
    }

    private var islandShape: AnyNotchShape {
        let topR: CGFloat = placement.usesConcaveNotch ? (isVisuallyExpanded ? 14 : 9) : 0
        let botR: CGFloat = isVisuallyExpanded
            ? (placement.usesConcaveNotch ? 22 : 20)
            : (isPeekOnly ? 4 : (placement.usesConcaveNotch ? 13 : 12))
        return AnyNotchShape(usesConcaveNotch: placement.usesConcaveNotch, topCornerRadius: topR, bottomCornerRadius: botR)
    }

    var body: some View {
        if config.style == .menuBar {
            // One opaque static base + the hub. No SwiftUI `.shadow` over the live 680x400 tree (it was re-rasterised
            // off-screen every animation frame); the panel's native window shadow is switched on once expanded.
            // The only animation is the controller's `withAnimation` around `visualExpandedScreenID`.
            ZStack(alignment: .top) {
                ZStack(alignment: .top) {
                    palette.panelBase
                    expandedHub
                }
                .frame(width: placement.expandedWidth, height: placement.expandedHeight)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(
                            palette.isLight
                                ? AnyShapeStyle(palette.panelStroke)
                                : AnyShapeStyle(LinearGradient(colors: [accentColor.opacity(0.42), Color.white.opacity(0.12)],
                                                               startPoint: .top, endPoint: .bottom)),
                            lineWidth: 0.75
                        )
                )
                .scaleEffect(
                    isVisuallyExpanded ? 1.0 : 0.94,
                    anchor: UnitPoint(x: state.menuBarAnchorFractionX, y: 0)
                )
                .opacity(isVisuallyExpanded ? 1.0 : 0.0)
                .allowsHitTesting(isVisuallyExpanded)
                .onHover(perform: onHoverChanged)
            }
            .frame(width: placement.frame.width, height: placement.frame.height, alignment: .top)
        } else {
            ZStack(alignment: .top) {
                ZStack(alignment: .top) {
                    surfaceBackground
                    if isVisuallyExpanded {
                        expandedHub
                            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                    } else {
                        collapsedPill
                            .transition(.opacity)
                    }
                }
                .frame(width: currentWidth, height: currentHeight)
                .clipShape(islandShape)
                .overlay(
                    islandShape.strokeBorder(
                        LinearGradient(
                            colors: [
                                isHovered || isVisuallyExpanded ? accentColor.opacity(0.45) : Color.white.opacity(0.18),
                                Color.white.opacity(isHovered ? 0.22 : 0.08)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: isHovered && !isVisuallyExpanded ? 1.0 : 0.65
                    )
                )
                .shadow(
                    color: isVisuallyExpanded ? .black.opacity(0.42) : (isHovered ? accentColor.opacity(0.24) : .black.opacity(0.18)),
                    radius: isVisuallyExpanded ? 18 : (isHovered ? 9 : 4),
                    y: isVisuallyExpanded ? 8 : 2
                )
                .scaleEffect(isHovered && !isVisuallyExpanded ? 1.035 : 1.0, anchor: .top)
                .contentShape(islandShape)
                .onHover(perform: onHoverChanged)
            }
            .frame(width: placement.frame.width, height: placement.frame.height, alignment: .top)
        }
    }

    /// Overlay modes only. Fixed structure (no `if isVisuallyExpanded` insert/remove): the opaque expanded base
    /// fades in over the collapsed material instead of being mounted mid-animation.
    private var surfaceBackground: some View {
        ZStack {
            surfaceMaterial
            // Expanded hub is fully opaque so terminal text behind the panel never bleeds through the numbers.
            palette.panelBase.opacity(isVisuallyExpanded ? 1 : 0)
        }
    }

    @ViewBuilder
    private var surfaceMaterial: some View {
        switch config.surface {
        case .frostedGlass:
            ZStack {
                NotchBlurBackdrop(opacity: effectiveOpacity)
                Color(red: 0.05, green: 0.055, blue: 0.075)
                    .opacity(0.38 * effectiveOpacity)
            }
        case .tintedGlass:
            Color(red: 0.06, green: 0.065, blue: 0.085)
                .opacity(isVisuallyExpanded || isHovered ? max(config.idleOpacity, 0.90) : config.idleOpacity * 0.85)
        case .solidBlack, .lightPaper, .warmPaper, .mistGray, .followSystem:
            // The collapsed island hugs the black hardware notch, so it stays dark even with the light hub.
            Color(red: 0.035, green: 0.035, blue: 0.045)
                .opacity(isVisuallyExpanded || isHovered ? 0.98 : max(0.88, config.idleOpacity))
        }
    }

    // MARK: Collapsed Pill

    @ViewBuilder
    private var collapsedPill: some View {
        if isPeekOnly {
            HStack(spacing: 5) {
                Circle()
                    .fill(state.orca.blockedTaskCount > 0 ? Color(red: 1.0, green: 0.42, blue: 0.35) : (state.orca.activeTaskCount > 0 ? Color.green : Color.white.opacity(0.28)))
                    .frame(width: 4.5, height: 4.5)
                if state.orca.wslActiveCount > 0 {
                    Circle()
                        .fill(Color(red: 0.36, green: 0.86, blue: 0.98))
                        .frame(width: 4.5, height: 4.5)
                }
                if state.orca.pendingCount > 0 {
                    Circle()
                        .fill(state.orca.urgentCount > 0 ? Color.orange : Color(red: 0.36, green: 0.72, blue: 1.0))
                        .frame(width: 4.5, height: 4.5)
                }
                if let tight = state.quota.tightestPool?.primaryRemaining, tight < 20 {
                    Circle().fill(quotaColor(tight)).frame(width: 4.5, height: 4.5)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture(perform: onTapCollapsed)
        } else if placement.hasHardwareNotch {
            HStack(spacing: 0) {
                leftWing
                    .frame(width: placement.leftWingWidth, height: placement.collapsedHeight)
                Spacer()
                    .frame(width: placement.notchWidth, height: placement.collapsedHeight)
                rightWing
                    .frame(width: placement.rightWingWidth, height: placement.collapsedHeight)
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onTapCollapsed)
        } else {
            HStack(spacing: 7) {
                if let toast = toastText {
                    Image(systemName: "display")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(accentColor)
                    Text(toast)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                } else {
                    collapsedClusterLeft
                    if (config.showRunning || config.showPending) && (config.showQuota || config.showPoolDots || config.showTokens) {
                        Rectangle()
                            .fill(Color.white.opacity(0.16))
                            .frame(width: 1, height: 11)
                    }
                    collapsedClusterRight
                }
            }
            .padding(.horizontal, 11)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture(perform: onTapCollapsed)
        }
    }

    private var leftWing: some View {
        HStack(spacing: 6) {
            collapsedClusterLeft
        }
        .padding(.horizontal, 8)
    }

    private var rightWing: some View {
        HStack(spacing: 5) {
            if let toast = toastText {
                Text(toast)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            } else {
                collapsedClusterRight
            }
        }
        .padding(.horizontal, 8)
    }

    @ViewBuilder
    private var collapsedClusterLeft: some View {
        if config.showRunning {
            HStack(spacing: 3.5) {
                Circle()
                    .fill(state.orca.blockedTaskCount > 0 ? Color(red: 1.0, green: 0.42, blue: 0.35) : (state.orca.anyReachable ? (state.orca.activeTaskCount > 0 ? Color(red: 0.30, green: 0.88, blue: 0.56) : Color.white.opacity(0.28)) : Color.gray.opacity(0.45)))
                    .frame(width: 6, height: 6)
                Text(state.orca.anyReachable ? "\(state.orca.activeTaskCount)" : "—")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(state.orca.activeTaskCount > 0 ? 0.96 : 0.65))
                if state.orca.wslActiveCount > 0 {
                    Text("W\(state.orca.wslActiveCount)")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(Color(red: 0.36, green: 0.86, blue: 0.98))
                }
                if state.orca.blockedTaskCount > 0 || state.orca.collectors.contains(where: { !$0.reachable }) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.orange)
                }
            }
        }
        if config.showPending {
            let count = state.orca.pendingCount
            let tint: Color = count == 0 ? .white.opacity(0.55) : (state.orca.urgentCount > 0 ? .orange : Color(red: 0.36, green: 0.72, blue: 1.0))
            HStack(spacing: 2.5) {
                Image(systemName: count > 0 ? "bell.badge.fill" : "checkmark.circle")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(tint)
                Text("\(count)")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(count > 0 ? tint : .white.opacity(0.65))
            }
        }
    }

    @ViewBuilder
    private var collapsedClusterRight: some View {
        if config.showQuota {
            if config.quotaStyle == .tightest, let tight = state.quota.tightestPool, let pct = tight.primaryRemaining {
                HStack(spacing: 3) {
                    Text(tight.shortName)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.68))
                        .lineLimit(1)
                    Text("\(pct)%")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(quotaColor(pct))
                }
            } else {
                let pct = state.quota.overallRemainingPct
                HStack(spacing: 3) {
                    Text(L("余", "Rem"))
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.62))
                    Text(pct.map { "\($0)%" } ?? "—")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(quotaColor(pct))
                }
            }
        }
        if config.showPoolDots && !state.quota.pools.isEmpty {
            HStack(spacing: 2.5) {
                ForEach(state.quota.pools.prefix(6)) { pool in
                    Circle()
                        .fill(quotaColor(pool.primaryRemaining))
                        .frame(width: 4.5, height: 4.5)
                        .help("\(pool.shortName): \(pool.primaryRemaining.map { "\($0)%" } ?? "—")")
                }
            }
        }
        if config.showTokens {
            Text(state.quota.todayTokensText)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.75))
                .lineLimit(1)
        }
        if !config.showRunning && !config.showPending && !config.showQuota && !config.showPoolDots && !config.showTokens {
            Image(systemName: "circle.grid.2x2")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.75))
        }
    }

    private func quotaColor(_ pct: Int?) -> Color {
        guard let pct else { return .white.opacity(0.55) }
        if pct >= 40 { return Color(red: 0.30, green: 0.86, blue: 0.56) }
        if pct >= 15 { return Color.orange }
        return Color(red: 1.0, green: 0.38, blue: 0.38)
    }

    // MARK: High-Density 3-Tab Landscape Hub

    private var expandedHub: some View {
        VStack(alignment: .leading, spacing: 8) {
            if placement.topClearance > 0 {
                Spacer().frame(height: placement.topClearance - 2)
            }
            hubTopBar
            Group {
                switch state.activeTab {
                case .overview:
                    overviewTab
                case .tasks:
                    tasksTab
                case .quotas:
                    quotasTab
                case .settings:
                    settingsTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            hubFooter
        }
        .padding(.horizontal, 14)
        .padding(.top, placement.hasHardwareNotch ? 4 : 10)
        .padding(.bottom, 10)
        .foregroundStyle(palette.ink(0.92))
    }

    private var hubTopBar: some View {
        HStack(spacing: 6) {
            // 3 Hub Tabs
            HStack(spacing: 3) {
                ForEach(NotchHubTab.allCases) { tab in
                    let selected = state.activeTab == tab
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            state.activeTab = tab
                        }
                    } label: {
                        Text(tab.label)
                            .font(.system(size: 11, weight: selected ? .semibold : .medium))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(
                                Capsule().fill(selected ? palette.selectedFill(0.18) : Color.clear)
                            )
                            .foregroundStyle(selected ? palette.selectedInk : palette.ink(0.62))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(Capsule().fill(palette.ink(0.06)))

            Spacer(minLength: 4)

            if state.screenNames.count > 1 {
                HStack(spacing: 3) {
                    ForEach(state.screenNames, id: \.id) { scr in
                        let isCur = scr.id == screenID
                        Button { onSwitchScreen(scr.index) } label: {
                            Text(L("屏\(scr.index + 1)", "D\(scr.index + 1)"))
                                .font(.system(size: 10, weight: .semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(
                                    Capsule().fill(isCur ? palette.selectedFill(0.20) : palette.ink(0.06))
                                )
                                .foregroundStyle(isCur ? palette.selectedInk : palette.ink(0.62))
                        }
                        .buttonStyle(.plain)
                        .help(scr.name)
                    }
                }
            }

            // Quick sound mode switch (All cues / Important-only / Muted).
            Menu {
                Section(L("提示音模式", "Sound Mode")) {
                    ForEach(NotchSoundMode.allCases) { mode in
                        Button { config.soundMode = mode } label: {
                            Text((config.soundMode == mode ? "✓ " : "   ") + mode.label)
                        }
                    }
                }
                Divider()
                Button(L("更多声音设置…", "Sound settings…")) {
                    withAnimation(.easeInOut(duration: 0.16)) { state.activeTab = .settings }
                }
            } label: {
                Image(systemName: config.soundMode.iconName)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(config.soundMode == .muted ? palette.ink(0.42) : palette.ink(0.75))
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(palette.ink(0.07)))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(L("提示音模式：\(config.soundMode.label)", "Sound mode: \(config.soundMode.label)"))

            // Quick theme switch (persisted via NotchConfig, applies immediately).
            Menu {
                Section(L("主题", "Theme")) {
                    ForEach(NotchSurface.allCases) { sf in
                        Button { config.surface = sf } label: {
                            Text((config.surface == sf ? "✓ " : "   ") + sf.label)
                        }
                    }
                }
                Section(L("强调色", "Accent")) {
                    ForEach(NotchAccent.allCases.filter { $0 != .custom }) { ac in
                        Button { config.accent = ac } label: {
                            Text((config.accent == ac ? "✓ " : "   ") + ac.label)
                        }
                    }
                }
                Divider()
                Button(L("更多外观设置…", "More appearance…")) {
                    withAnimation(.easeInOut(duration: 0.16)) { state.activeTab = .settings }
                }
            } label: {
                Image(systemName: "paintpalette")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(palette.ink(0.70))
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(palette.ink(0.07)))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(L("切换主题 / 强调色", "Theme & accent"))

            Button(action: onTogglePin) {
                Image(systemName: isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(isPinned ? palette.tone(Color(red: 0.42, green: 0.78, blue: 1.0)) : palette.ink(0.70))
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(isPinned ? palette.ink(0.16) : palette.ink(0.07)))
            }
            .buttonStyle(.plain)
            .help(isPinned ? L("已固定展开（点击取消）", "Pinned (click to unpin)") : L("固定展开（移开不收起）", "Pin open"))

            Button(action: onOpenDashboard) {
                HStack(spacing: 4) {
                    Image(systemName: "rectangle.grid.2x2")
                        .font(.system(size: 10, weight: .semibold))
                    Text(L("主面板", "App"))
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .foregroundStyle(palette.ink(0.88))
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(Capsule().fill(palette.ink(0.11)))
            }
            .buttonStyle(.plain)
            .help(L("打开 VibeDeck 完整面板（右键胶囊也可打开）", "Open full VibeDeck panel (or right-click capsule)"))
        }
    }

    // MARK: Tab 1 — Overview (重要待看 strip + 4 project cards + 7d quota bars)

    /// Pauses the 5 s relative-time ticker while the dropdown is hidden (orderOut / collapsed).
    private var liveTicker: PeriodicTimelineSchedule {
        .periodic(from: .now, by: isVisuallyExpanded ? 5 : 86_400)
    }

    private var overviewTab: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !state.orca.urgentBotAlerts.isEmpty || !state.orca.orcaUrgentPending.isEmpty {
                needsAttentionStrip
            }
            HStack(alignment: .top, spacing: 10) {
                projectsColumn
                quotaColumn
            }
        }
    }

    // Zone ①: Unified "需要我讨论 / 拍板" strip (bot urgent/discuss + Orca approval/inbox), collapses away when empty.
    private var needsAttentionStrip: some View {
        let bots = state.orca.urgentBotAlerts
        let orca = state.orca.orcaUrgentPending
        let total = bots.count + orca.count
        let visibleBots = Array(bots.prefix(3))
        let remainingSlots = max(0, 3 - visibleBots.count)
        let visibleOrca = Array(orca.prefix(remainingSlots))
        let overflow = max(0, total - visibleBots.count - visibleOrca.count)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 10, weight: .bold))
                Text(L("需要我讨论 / 拍板 \(total)", "Needs my decision \(total)"))
                    .font(.system(size: 11, weight: .semibold))
                Spacer()
                if overflow > 0 {
                    Text(L("另有 \(overflow) 条", "+\(overflow) more"))
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(palette.ink(0.55))
                }
            }
            .foregroundStyle(palette.alert)
            ForEach(visibleBots) { item in
                botAlertRow(item)
            }
            ForEach(visibleOrca) { item in
                pendingRow(item)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(palette.alert.opacity(palette.isLight ? 0.07 : 0.13)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(palette.alert.opacity(0.28), lineWidth: 0.75))
    }

    private func botSourceTint(_ info: BotAlertInfo?) -> Color {
        let key = ((info?.source ?? "") + (info?.sourceLabel ?? "")).lowercased()
        if key.contains("哈吉米") || key.contains("hajimi") { return palette.blue }
        if key.contains("小雪") || key.contains("xiaoxue") { return palette.tone(Color(red: 0.72, green: 0.56, blue: 1.0)) }
        return palette.ink(0.6)
    }

    private func botKindMeta(_ kind: String) -> (String, Color) {
        switch kind.lowercased() {
        case "discuss", "decision": return (L("讨论", "Discuss"), palette.orange)
        case "blocked", "error": return (L("阻塞", "Blocked"), palette.red)
        case "done": return (L("完成", "Done"), palette.green)
        default: return (L("提醒", "Alert"), palette.alert)
        }
    }

    private func openBotAlert(_ item: OrcaPendingItem) {
        if let hint = OrcaMonitor.shared.focusBotAlert(item) {
            onActionToast(hint)
        }
        onFocusDone()
    }

    private func botAlertRow(_ item: OrcaPendingItem) -> some View {
        let info = item.botAlert
        let tint = botSourceTint(info)
        let (kindText, kindColor) = botKindMeta(info?.kind ?? "alert")
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 6) {
                Text(info?.sourceLabel ?? "agent")
                    .font(.system(size: 9.5, weight: .bold))
                    .lineLimit(1)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(tint.opacity(0.16)))
                    .foregroundStyle(tint)
                if let proj = info?.project, !proj.isEmpty {
                    Text(proj)
                        .font(.system(size: 9.5, weight: .semibold))
                        .lineLimit(1)
                        .padding(.horizontal, 5.5).padding(.vertical, 1.5)
                        .background(Capsule().fill(palette.ink(0.08)))
                        .foregroundStyle(palette.ink(0.75))
                }
                Text(kindText)
                    .font(.system(size: 9, weight: .bold))
                    .lineLimit(1)
                    .padding(.horizontal, 5).padding(.vertical, 1.5)
                    .background(Capsule().fill(kindColor.opacity(0.15)))
                    .foregroundStyle(kindColor)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        if let badge = info?.badge, !badge.isEmpty {
                            Text(badge)
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(item.isUrgentBotAlert ? palette.alert : palette.ink(0.6))
                        }
                        Text(item.title)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.ink(0.94))
                            .lineLimit(1)
                    }
                    if !item.preview.isEmpty {
                        Text(item.preview)
                            .font(.system(size: 10))
                            .foregroundStyle(palette.ink(0.65))
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 4)
                HStack(spacing: 4) {
                    Button { openBotAlert(item) } label: {
                        Text(L(item.isUrgentBotAlert ? "去讨论" : "跳转", "Open"))
                            .font(.system(size: 9.5, weight: .semibold))
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(Capsule().fill((item.isUrgentBotAlert ? palette.alert : palette.blue).opacity(0.16)))
                            .foregroundStyle(item.isUrgentBotAlert ? palette.alert : palette.blue)
                    }
                    .buttonStyle(.plain)
                    if let filePath = info?.filePath, !filePath.isEmpty {
                        Button {
                            OrcaMonitor.shared.openFilePath(filePath)
                        } label: {
                            Text(L("文档", "Doc"))
                                .font(.system(size: 9.5, weight: .medium))
                                .padding(.horizontal, 6).padding(.vertical, 3)
                                .background(Capsule().fill(palette.ink(0.07)))
                                .foregroundStyle(palette.ink(0.75))
                        }
                        .buttonStyle(.plain)
                        .help(filePath)
                    }
                    Button { OrcaMonitor.shared.snoozePending(item, duration: 900) } label: {
                        Text("15m")
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(Capsule().fill(palette.ink(0.07)))
                            .foregroundStyle(palette.ink(0.68))
                    }
                    .buttonStyle(.plain)
                    .help(L("15 分钟后再提醒我", "Snooze for 15 minutes"))
                    Button { OrcaMonitor.shared.ackBotAlert(item) } label: {
                        Text(L("已读", "Read"))
                            .font(.system(size: 9.5, weight: .medium))
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(Capsule().fill(palette.ink(0.07)))
                            .foregroundStyle(palette.ink(0.70))
                    }
                    .buttonStyle(.plain)
                }
            }
            if let opts = info?.options, !opts.isEmpty {
                HStack(spacing: 4) {
                    ForEach(Array(opts.prefix(3).enumerated()), id: \.offset) { _, opt in
                        Text(opt)
                            .font(.system(size: 9.5))
                            .foregroundStyle(palette.ink(0.72))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Capsule().fill(palette.ink(0.06)))
                            .lineLimit(1)
                    }
                }
                .padding(.leading, 4)
            }
        }
        .padding(.horizontal, 7).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.card))
        .contentShape(Rectangle())
        .onTapGesture { openBotAlert(item) }
        .help((info.map { "\($0.sourceLabel) · " } ?? "") + item.title + (item.preview.isEmpty ? "" : "\n" + item.preview))
    }

    // Core projects: one card per project (fuses MainlineMonitor .agy_ops anchors + OrcaMonitor tasks / agent reports), at most 4.
    private struct ProjectCard: Identifiable {
        var id: String
        var name: String
        var status: TaskStatus
        var action: String
        var blocker: String?
        var mac: Int
        var wsl: Int
        var lastAt: TimeInterval?
        var focus: MonitoredTask?
    }

    private func normalizedProjectKey(_ raw: String) -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower == "dse-rsi" || lower == "dse" || lower == "dsersi" || lower == "dseharness" { return "dse-rsi" }
        if lower == "splicekv" || lower == "splice" { return "splicekv" }
        if lower == "diagrtl" || lower == "diag" { return "diagrtl" }
        if lower == "vibedeck" || lower == "vibe" { return "vibedeck" }
        return lower
    }

    private func projectCards() -> [ProjectCard] {
        let live = state.orca.tasks
        let recent = state.orca.recentTasks
        var order: [String] = []
        var displayName: [String: String] = [:]
        var groups: [String: [MonitoredTask]] = [:]
        for t in live + recent {
            let rawName = t.project.trimmingCharacters(in: .whitespaces).isEmpty ? L("其他", "Other") : t.project
            let key = normalizedProjectKey(rawName)
            if groups[key] == nil {
                order.append(key)
                displayName[key] = rawName
            }
            groups[key, default: []].append(t)
        }
        var mbByKey: [String: MBProject] = [:]
        for p in MainlineMonitor.shared.root?.projects ?? [] {
            let key = normalizedProjectKey(p.name)
            mbByKey[key] = p
            if groups[key] == nil && p.hasActivity {
                order.append(key)
                displayName[key] = p.name
                groups[key] = []
            }
        }
        let liveIDs = Set(live.map(\.id))
        var cards: [ProjectCard] = order.compactMap { key in
            let ts = groups[key] ?? []
            let mb = mbByKey[key]
            if ts.isEmpty && mb == nil { return nil }
            let name = mb?.name ?? displayName[key] ?? key
            let current = ts.filter { liveIDs.contains($0.id) }
            let blocked = ts.first { $0.status == .blocked || ($0.status == .failed && liveIDs.contains($0.id)) }
            let running = current.filter { $0.status == .running }
            let status: TaskStatus = {
                if blocked != nil || mb?.statusKind == "blocked" { return .blocked }
                if !running.isEmpty || mb?.statusKind == "active" { return .running }
                if mb?.statusKind == "waiting" || mb?.statusKind == "owner" { return .waiting }
                return current.first?.status ?? ts.first?.status ?? .waiting
            }()
            let reportLead = current.first { $0.source == .agentReport }
            let lead = reportLead ?? running.max { ($0.lastActivityAt ?? 0) < ($1.lastActivityAt ?? 0) } ?? current.first ?? ts.first
            let reportSummary = reportLead.map { ($0.phaseText.isEmpty ? $0.title : $0.phaseText).replacingOccurrences(of: "\n", with: " ") }
            let mbNow = mb?.shell?.board?.now?.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallbackSummary = lead.map { ($0.phaseText.isEmpty ? $0.title : $0.phaseText).replacingOccurrences(of: "\n", with: " ") } ?? ""
            let action = (reportSummary?.isEmpty == false ? reportSummary! : ((mbNow?.isEmpty == false ? mbNow! : fallbackSummary)))
            let blockerText = blocked.map { ($0.phaseText.isEmpty ? $0.title : $0.phaseText).replacingOccurrences(of: "\n", with: " ") }
                ?? mb?.shell?.board?.blocker
            let macCount = max(running.filter { $0.host == .mac }.count, mb?.laneList.filter { $0.status == "running" && $0.host == "mac" }.count ?? 0)
            let wslCount = max(running.filter { $0.host != .mac }.count, mb?.laneList.filter { $0.status == "running" && $0.host == "wsl" }.count ?? 0)
            let lastAt = [ts.compactMap(\.lastActivityAt).max(), mb?.shell?.board?.progressAt].compactMap { $0 }.max()
            return ProjectCard(
                id: key,
                name: name,
                status: status,
                action: action,
                blocker: blockerText?.isEmpty == true ? nil : blockerText,
                mac: macCount,
                wsl: wslCount,
                lastAt: lastAt,
                focus: blocked ?? lead
            )
        }
        func rank(_ c: ProjectCard) -> Int {
            switch c.status {
            case .blocked, .failed: return 0
            case .running: return 1
            case .waiting: return 2
            case .done: return 3
            }
        }
        cards.sort {
            let ra = rank($0), rb = rank($1)
            if ra != rb { return ra < rb }
            if $0.mac + $0.wsl != $1.mac + $1.wsl { return $0.mac + $0.wsl > $1.mac + $1.wsl }
            return ($0.lastAt ?? 0) > ($1.lastAt ?? 0)
        }
        return Array(cards.prefix(4))
    }

    private func projectStatusText(_ s: TaskStatus) -> (String, Color) {
        switch s {
        case .running: return (L("推进中", "Running"), palette.green)
        case .blocked: return (L("卡住", "Blocked"), palette.red)
        case .failed: return (L("失败", "Failed"), palette.red)
        case .waiting: return (L("等待", "Waiting"), palette.blue)
        case .done: return (L("已完成", "Done"), palette.ink(0.5))
        }
    }

    private func projectCardRow(_ c: ProjectCard, now: TimeInterval) -> some View {
        let (label, tint) = projectStatusText(c.status)
        return HStack(alignment: .top, spacing: 8) {
            Circle().fill(tint).frame(width: 7, height: 7).padding(.top, 4.5)
            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 5) {
                    Text(c.name)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(palette.ink(0.94))
                        .lineLimit(1)
                    if c.mac > 0 {
                        Text("Mac \(c.mac)")
                            .font(.system(size: 9, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, 4.5).padding(.vertical, 1)
                            .background(Capsule().fill(palette.green.opacity(0.13)))
                            .foregroundStyle(palette.green)
                    }
                    if c.wsl > 0 {
                        Text("WSL \(c.wsl)")
                            .font(.system(size: 9, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, 4.5).padding(.vertical, 1)
                            .background(Capsule().fill(palette.cyan.opacity(0.13)))
                            .foregroundStyle(palette.cyan)
                    }
                    Spacer(minLength: 4)
                    Text(label)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(tint)
                    Text(formatFreshness(c.lastAt, now: now))
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(palette.ink(0.42))
                }
                Text(c.action.isEmpty ? L("暂无动作描述", "No current action") : c.action)
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.ink(0.64))
                    .lineLimit(1)
                if let b = c.blocker, !b.isEmpty {
                    HStack(spacing: 4) {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 8.5, weight: .bold))
                        Text(b).lineLimit(1)
                    }
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(palette.red)
                }
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(palette.card))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.cardStroke, lineWidth: 0.75))
        .contentShape(Rectangle())
        .onTapGesture {
            if let t = c.focus {
                OrcaMonitor.shared.focusTask(t)
                onFocusDone()
            } else {
                withAnimation(.easeInOut(duration: 0.16)) { state.activeTab = .tasks }
            }
        }
    }

    private var projectsColumn: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(L("核心项目", "Projects"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(palette.ink(0.9))
                Text(L("运行 \(state.orca.activeTaskCount)", "\(state.orca.activeTaskCount) running"))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(state.orca.activeTaskCount > 0 ? palette.green : palette.ink(0.5))
                if state.orca.blockedTaskCount > 0 {
                    Text(L("卡点 \(state.orca.blockedTaskCount)", "\(state.orca.blockedTaskCount) blocked"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(palette.red)
                }
                if !state.orca.orcaUrgentPending.isEmpty {
                    Text(L("待确认 \(state.orca.orcaUrgentPending.count)", "\(state.orca.orcaUrgentPending.count) to confirm"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(palette.orange)
                }
                Spacer()
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) { state.activeTab = .tasks }
                } label: {
                    Text(L("观测台 →", "Console →"))
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(palette.ink(0.6))
                }
                .buttonStyle(.plain)
                Button { OrcaMonitor.shared.refreshNow(includeRemote: true) } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(palette.ink(0.5))
                }
                .buttonStyle(.plain)
                .help(L("立即刷新 Mac + WSL 任务状态", "Refresh Mac + WSL tasks"))
            }

            TimelineView(liveTicker) { ctx in
                let now = ctx.date.timeIntervalSince1970
                let cards = projectCards()
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        if !state.orca.anyReachable && cards.isEmpty {
                            Text(L("Orca 与远端探针均离线", "Orca and remote probes offline"))
                                .font(.system(size: 10.5))
                                .foregroundStyle(palette.orange)
                                .padding(.vertical, 6)
                        } else if cards.isEmpty && state.orca.pending.isEmpty {
                            Text(L("全部任务已处理，暂无运行中或待确认项", "All clear — nothing pending or running"))
                                .font(.system(size: 10.5))
                                .foregroundStyle(palette.ink(0.5))
                                .padding(.vertical, 6)
                        }
                        ForEach(cards) { card in
                            projectCardRow(card, now: now)
                        }
                        // Zone ③: Unread / completed items with one-click Dismiss All
                        let others = state.orca.unreadPending
                        if !others.isEmpty {
                            HStack(spacing: 6) {
                                Text(L("未读完成 \(others.count)", "Unread \(others.count)"))
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(palette.ink(0.55))
                                Spacer()
                                Button {
                                    OrcaMonitor.shared.dismissAllUnread()
                                } label: {
                                    Text(L("全部已读", "Dismiss all"))
                                        .font(.system(size: 9.5, weight: .medium))
                                        .foregroundStyle(palette.ink(0.62))
                                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                                        .background(Capsule().fill(palette.ink(0.07)))
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.top, 2)
                            ForEach(others.prefix(4)) { item in
                                if item.kind == .botAlert {
                                    botAlertRow(item)
                                } else {
                                    pendingRow(item)
                                }
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // Slim quota column: 7d first, red/green at a glance, Mac/WSL vitals at the bottom.
    private var quotaColumn: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(L("额度", "Quota"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(palette.ink(0.9))
                Text(L("7d 剩余", "7d left"))
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(palette.ink(0.45))
                Spacer()
                let pct = state.quota.overallRemainingPct
                Text(pct.map { "\($0)%" } ?? "—")
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(palette.quota(pct))
            }
            HStack(spacing: 5) {
                Text(state.quota.todayTokensText)
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.ink(0.75))
                if !state.quota.todayCostText.isEmpty {
                    Text(state.quota.todayCostText)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(palette.ink(0.5))
                }
                Spacer(minLength: 0)
            }
            .lineLimit(1)

            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(state.quota.pools) { pool in
                        compactPoolBar(pool)
                    }
                    if state.quota.pools.isEmpty {
                        Text(L("暂无订阅额度读数", "No monitored quota readings"))
                            .font(.system(size: 10))
                            .foregroundStyle(palette.ink(0.45))
                    }
                }
            }

            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: 2.5) {
                NotchVitalsFooter(store: vitals, palette: palette)
                if let wsl = state.orca.wslSummary {
                    if wsl.reachable {
                        HStack(spacing: 5) {
                            Text("WSL").foregroundStyle(palette.cyan)
                            if let mf = wsl.memFreeGB {
                                Text(L("余\(String(format: "%.1fG", mf))", "\(String(format: "%.1fG", mf))"))
                            }
                            if let df = wsl.scratchDiskFreeGB ?? wsl.rootDiskFreeGB {
                                Text("·").foregroundStyle(palette.ink(0.3))
                                Text(L("盘\(String(format: "%.0fG", df))", "\(String(format: "%.0fG", df))"))
                            }
                            if let ld = wsl.load1m {
                                Text("·").foregroundStyle(palette.ink(0.3))
                                Text(String(format: "L%.1f", ld))
                            }
                        }
                        .help(wslSummaryTooltip(wsl))
                    } else {
                        HStack(spacing: 4) {
                            Text("WSL").foregroundStyle(palette.orange)
                            Text(wsl.error ?? L("离线", "Offline")).foregroundStyle(palette.orange.opacity(0.85))
                        }
                        .help(wsl.error ?? L("WSL 连接失败", "WSL unreachable"))
                    }
                }
            }
            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
            .foregroundStyle(palette.ink(0.58))
            .lineLimit(1)
        }
        .frame(width: 214, alignment: .topLeading)
        .frame(maxHeight: .infinity)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(palette.card))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(palette.cardStroke, lineWidth: 0.75))
    }

    // MARK: Tab 2 — Tasks Observability Console

    /// Mainline board first (project -> lanes -> lane detail); collector health, process counts and the raw task list
    /// are kept in a collapsed "details" section.
    private var tasksTab: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 8) {
                MainlineBoardView()
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(palette.card))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.cardStroke, lineWidth: 0.75))
                VStack(alignment: .leading, spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { showTaskDetails.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: showTaskDetails ? "chevron.down" : "chevron.right")
                        Text(L("详情：数据来源、进程数和逐条任务", "Details: data sources, process counts and raw task list"))
                        Spacer()
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(palette.ink(0.78))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if showTaskDetails {
                    collectorHealthStrip
                    collectorAlertBanner
                    taskFilterBar
                    taskDetailList
                }
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(palette.card))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.cardStroke, lineWidth: 0.75))
            }
            .padding(8)
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(palette.isLight ? Color.clear : Color(red: 0.07, green: 0.075, blue: 0.09)))
    }

    private var taskDetailList: some View {
        let now = Date().timeIntervalSince1970
        let items = filteredTasks()
        return VStack(alignment: .leading, spacing: 5) {
            if items.isEmpty {
                Text(L("这个筛选条件下没有任务", "No tasks match current filter"))
                    .font(.system(size: 11))
                    .foregroundStyle(palette.ink(0.7))
                    .padding(.vertical, 8)
            } else {
                ForEach(items) { task in
                    monitoredTaskRow(task, compact: false, now: now)
                }
            }
        }
    }

    private var collectorHealthStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(state.orca.collectors) { col in
                    collectorHealthPill(col)
                }

                Button { OrcaMonitor.shared.refreshNow(includeRemote: true) } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.clockwise")
                        Text(L("刷新", "Refresh"))
                    }
                    .font(.system(size: 9.5, weight: .semibold))
                    .padding(.horizontal, 7).padding(.vertical, 4)
                    .background(Capsule().fill(palette.ink(0.11)))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func collectorHealthPill(_ col: CollectorHealth) -> some View {
        let dotColor: Color = col.reachable
            ? (col.warning == nil ? palette.tone(Color(red: 0.30, green: 0.88, blue: 0.56)) : palette.orange)
            : palette.tone(Color(red: 1.0, green: 0.42, blue: 0.35))
        let borderColor: Color = col.reachable ? palette.ink(0.08) : palette.orange.opacity(0.55)
        return HStack(spacing: 4) {
            Circle().fill(dotColor).frame(width: 5.5, height: 5.5)
            Text(col.label).font(.system(size: 10, weight: .semibold))
            if let ms = col.latencyMs {
                Text("\(ms)ms")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(palette.ink(0.48))
            }
            Text(col.detail)
                .font(.system(size: 9.5))
                .foregroundStyle(palette.ink(0.65))
        }
        .padding(.horizontal, 7).padding(.vertical, 4)
        .background(Capsule().fill(palette.ink(col.reachable ? 0.08 : 0.14)))
        .overlay(Capsule().strokeBorder(borderColor, lineWidth: 0.6))
        .help(col.warning ?? col.detail)
    }

    @ViewBuilder
    private var collectorAlertBanner: some View {
        let alertMessages = collectorWarnings()
        if !alertMessages.isEmpty {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(palette.orange)
                Text(alertMessages.joined(separator: " · "))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(palette.tone(Color(red: 1.0, green: 0.82, blue: 0.52)))
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(palette.orange.opacity(0.14)))
        }
    }

    private var taskFilterBar: some View {
        HStack(spacing: 5) {
            ForEach(NotchTaskFilter.allCases) { f in
                let sel = (taskFilter == f)
                Button {
                    taskFilter = f
                } label: {
                    Text(f.label)
                        .font(.system(size: 10, weight: sel ? .semibold : .medium))
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Capsule().fill(sel ? palette.selectedFill(0.22) : palette.ink(0.06)))
                        .foregroundStyle(sel ? palette.selectedInk : palette.ink(0.64))
                }
                .buttonStyle(.plain)
            }
            Spacer()
            taskFilterStatusRight
        }
    }

    @ViewBuilder
    private var taskFilterStatusRight: some View {
        if let toast = actionToast {
            Text(toast)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(palette.tone(Color(red: 0.48, green: 0.95, blue: 0.65)))
        } else if let wsl = state.orca.wslSummary, wsl.reachable {
            let budget = wsl.schedBudgetText.map { raw -> String in
                let t = raw.replacingOccurrences(of: "offpeak", with: L("谷时", "off-peak"))
                    .replacingOccurrences(of: "valley", with: L("谷时", "off-peak"))
                    .replacingOccurrences(of: "peak", with: L("高峰时段", "peak hours"))
                    .replacingOccurrences(of: "/", with: " / ")
                return L("WSL 调度器今日预算 ", "WSL scheduler budget today ") + t
            }
            let schedText = [budget, wsl.schedStateAgeSec.map { L("状态 \($0) 秒前更新", "state updated \($0)s ago") }]
                .compactMap { $0 }
                .joined(separator: " · ")
            Text(schedText)
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(palette.ink(0.45))
        }
    }

    private var taskConsoleList: some View {
        TimelineView(liveTicker) { ctx in
            let now = ctx.date.timeIntervalSince1970
            let items = filteredTasks()
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 5) {
                    if items.isEmpty {
                        Text(L("该筛选条件下暂无任务记录", "No tasks match current filter"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(palette.ink(0.48))
                            .padding(.vertical, 12)
                    } else {
                        ForEach(items) { task in
                            monitoredTaskRow(task, compact: false, now: now)
                        }
                    }
                }
            }
        }
    }

    private func filteredTasks() -> [MonitoredTask] {
        switch taskFilter {
        case .all:
            return state.orca.tasks + state.orca.recentTasks
        case .running:
            return state.orca.tasks.filter { $0.status == .running || $0.status == .blocked }
        case .mac:
            return state.orca.tasks.filter { $0.host == .mac } + state.orca.recentTasks.filter { $0.host == .mac }
        case .wsl:
            return state.orca.tasks.filter { $0.host != .mac } + state.orca.recentTasks.filter { $0.host != .mac }
        case .recent:
            return state.orca.tasks.filter { $0.status == .blocked } + state.orca.recentTasks
        }
    }

    private func collectorWarnings() -> [String] {
        var list: [String] = []
        for col in state.orca.collectors {
            if let w = col.warning, !w.isEmpty {
                list.append(w)
            }
        }
        if let wsl = state.orca.wslSummary {
            for w in wsl.warnings where !list.contains(w) {
                list.append(w)
            }
        }
        return Array(list.prefix(3))
    }

    private func wslSummaryTooltip(_ wsl: WSLHostSummary) -> String {
        var parts: [String] = []
        if let mf = wsl.memFreeGB, let mt = wsl.memTotalGB {
            parts.append("Mem \(String(format: "%.1f/%.1f GB", mf, mt))")
        }
        if let rf = wsl.rootDiskFreeGB { parts.append("/ \(String(format: "%.1f GB", rf))") }
        if let sf = wsl.scratchDiskFreeGB { parts.append("scratch \(String(format: "%.1f GB", sf))") }
        if let cf = wsl.coresFree { parts.append("cores free \(String(format: "%.1f", cf))") }
        parts.append(wsl.schedHubAlive ? "sched.hub alive" : "sched.hub down")
        if let b = wsl.schedBudgetText { parts.append("budget \(b)") }
        return parts.joined(separator: " · ")
    }

    private func compactPoolBar(_ pool: NotchPoolQuota) -> some View {
        let pct = pool.primaryRemaining ?? 0
        let staleAge: Int? = pool.capturedAt.flatMap { at in
            let age = Int(Date().timeIntervalSince1970 - at)
            return age > 3600 ? age : nil
        }
        return VStack(alignment: .leading, spacing: 2.5) {
            HStack(spacing: 4) {
                Circle().fill(pool.tint).frame(width: 5, height: 5)
                Text(pool.shortName)
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
                if let r7 = pool.remaining7d, let r5 = pool.remaining5h, r5 < r7 {
                    Text("5h \(r5)%")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(palette.quota(r5))
                } else if let staleAge {
                    Text(UIFormat.agoShort(staleAge))
                        .font(.system(size: 8.5, design: .monospaced))
                        .foregroundStyle(palette.ink(0.42))
                }
                Spacer(minLength: 2)
                Text(pool.primaryRemaining.map { "\($0)%" } ?? "—")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(palette.quota(pool.primaryRemaining))
            }
            // Plain proportional bar: a full-width capsule scaled from the leading edge (no GeometryReader per row).
            Capsule().fill(palette.ink(0.09))
                .frame(height: 4)
                .overlay(alignment: .leading) {
                    Capsule().fill(palette.quota(pool.primaryRemaining))
                        .scaleEffect(x: max(0.02, min(1, CGFloat(pct) / 100.0)), y: 1, anchor: .leading)
                }
        }
        .help(pool.fullName
              + (pool.resetText.isEmpty ? "" : " · " + L("重置 ", "Resets ") + pool.resetText)
              + (staleAge.map { " · " + L("读数于 ", "sampled ") + UIFormat.agoShort($0) + L("前", " ago") } ?? ""))
    }

    private func pendingRow(_ item: OrcaPendingItem) -> some View {
        let dotColor: Color = {
            switch item.kind {
            case .approval: return palette.tone(Color(red: 1.0, green: 0.42, blue: 0.35))
            case .inbox: return palette.orange
            case .unread: return palette.tone(Color(red: 0.38, green: 0.72, blue: 1.0))
            case .botAlert: return item.isUrgentBotAlert ? palette.alert : palette.blue
            }
        }()
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 6) {
                Circle().fill(dotColor).frame(width: 5.5, height: 5.5).padding(.top, 4.5)
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(item.title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.ink(0.95))
                        .lineLimit(1)
                    if !item.subtitle.isEmpty {
                        Text(item.subtitle)
                            .font(.system(size: 9.5))
                            .foregroundStyle(palette.ink(0.48))
                            .lineLimit(1)
                    }
                    if !item.preview.isEmpty {
                        Text(item.preview)
                            .font(.system(size: 10))
                            .foregroundStyle(palette.ink(0.68))
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 3) {
                    if item.kind == .inbox, let msgId = item.messageId {
                        HStack(spacing: 4) {
                            Button {
                                sendingMessageId = msgId
                                replyErrorMessageId = nil
                                OrcaMonitor.shared.quickConfirmInbox(messageId: msgId, reply: "确认，按此方案继续", environment: item.environment) { ok in
                                    sendingMessageId = nil
                                    if !ok { replyErrorMessageId = msgId }
                                }
                            } label: {
                                Text(sendingMessageId == msgId ? "…" : L("确认", "Confirm"))
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .padding(.horizontal, 6).padding(.vertical, 2.5)
                                    .background(Capsule().fill(palette.green.opacity(0.26)))
                                    .foregroundStyle(palette.tone(Color(red: 0.48, green: 0.95, blue: 0.65)))
                            }
                            .buttonStyle(.plain)
                            .disabled(sendingMessageId == msgId)

                            Button {
                                if replyingMessageId == msgId {
                                    replyingMessageId = nil
                                    state.activeReplyOpen = false
                                } else {
                                    replyingMessageId = msgId
                                    replyText = ""
                                    replyErrorMessageId = nil
                                    state.activeReplyOpen = true
                                }
                            } label: {
                                Text(L("回复", "Reply"))
                                    .font(.system(size: 9.5, weight: .medium))
                                    .padding(.horizontal, 6).padding(.vertical, 2.5)
                                    .background(Capsule().fill(palette.ink(0.10)))
                            }
                            .buttonStyle(.plain)
                        }
                        if replyErrorMessageId == msgId {
                            Text(L("发送失败", "Send failed"))
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(palette.tone(Color(red: 1.0, green: 0.42, blue: 0.42)))
                        } else if item.worktreeId != nil || item.paneKey != nil {
                            Button {
                                OrcaMonitor.shared.focusItem(item)
                                onFocusDone()
                            } label: {
                                Text(L("跳 Orca", "Focus"))
                                    .font(.system(size: 9))
                                    .foregroundStyle(palette.ink(0.52))
                            }
                            .buttonStyle(.plain)
                        }
                    } else {
                        HStack(spacing: 4) {
                            if item.kind == .botAlert {
                                Button { openBotAlert(item) } label: {
                                    Text(L("跳转", "Open"))
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .padding(.horizontal, 6).padding(.vertical, 2.5)
                                        .background(Capsule().fill(dotColor.opacity(0.18)))
                                        .foregroundStyle(palette.ink(0.85))
                                }
                                .buttonStyle(.plain)
                            } else if item.worktreeId != nil || item.paneKey != nil {
                                Button {
                                    OrcaMonitor.shared.focusItem(item)
                                    onFocusDone()
                                } label: {
                                    Text(L("去确认", "Open"))
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .padding(.horizontal, 6).padding(.vertical, 2.5)
                                        .background(Capsule().fill(dotColor.opacity(0.24)))
                                        .foregroundStyle(palette.ink(0.92))
                                }
                                .buttonStyle(.plain)
                            }

                            Button {
                                OrcaMonitor.shared.dismissPending(item)
                            } label: {
                                Text(L("已读", "Ack"))
                                    .font(.system(size: 9.5, weight: .medium))
                                    .padding(.horizontal, 6).padding(.vertical, 2.5)
                                    .background(Capsule().fill(palette.ink(0.09)))
                                    .foregroundStyle(palette.ink(0.72))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            if let msgId = item.messageId, replyingMessageId == msgId {
                HStack(spacing: 5) {
                    TextField(L("输入回复并回车…", "Type reply & Enter…"), text: $replyText)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 10.5))
                        .onSubmit { submitReply(msgId: msgId, environment: item.environment) }
                    Button(L("发送", "Send")) { submitReply(msgId: msgId, environment: item.environment) }
                        .font(.system(size: 10, weight: .semibold))
                        .buttonStyle(.plain)
                }
            }
        }
        .padding(7)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.ink(0.055)))
    }

    private func submitReply(msgId: String, environment: String?) {
        let body = replyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        sendingMessageId = msgId
        replyErrorMessageId = nil
        OrcaMonitor.shared.quickConfirmInbox(messageId: msgId, reply: body, environment: environment) { ok in
            sendingMessageId = nil
            if ok {
                replyingMessageId = nil
                replyText = ""
                state.activeReplyOpen = false
            } else {
                replyErrorMessageId = msgId
            }
        }
    }

    private func sourceBadgeColor(_ source: TaskSource, host: TaskHost) -> Color {
        if host != .mac { return palette.tone(Color(red: 0.34, green: 0.84, blue: 0.98)) }
        switch source {
        case .swarm: return palette.tone(Color(red: 0.72, green: 0.56, blue: 1.0))
        case .agyRound: return palette.tone(Color(red: 0.44, green: 0.64, blue: 1.0))
        case .agyJob: return palette.tone(Color(red: 0.28, green: 0.84, blue: 0.78))
        case .orcaAgent, .orcaWorker: return palette.tone(Color(red: 0.32, green: 0.88, blue: 0.56))
        case .wslAgent, .wslSched: return palette.tone(Color(red: 0.34, green: 0.84, blue: 0.98))
        case .agentReport: return palette.blue
        }
    }

    private func taskDotColor(_ task: MonitoredTask) -> Color {
        switch task.status {
        case .blocked, .failed: return palette.tone(Color(red: 1.0, green: 0.42, blue: 0.35))
        case .running: return palette.tone(Color(red: 0.30, green: 0.88, blue: 0.56))
        case .waiting: return palette.tone(Color(red: 0.48, green: 0.68, blue: 0.95)).opacity(0.75)
        case .done: return palette.ink(0.45)
        }
    }

    private func formatDurationShort(_ seconds: TimeInterval?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "" }
        let s = Int(seconds)
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m\(String(format: "%02d", s % 60))s" }
        return "\(s / 3600)h\(String(format: "%02d", (s % 3600) / 60))m"
    }

    private func formatFreshness(_ ts: TimeInterval?, now: TimeInterval) -> String {
        guard let ts, ts > 0 else { return "" }
        let age = max(0, Int(now - ts))
        if age < 10 { return L("刚刚", "now") }
        if age < 60 { return L("\(age)s前", "\(age)s ago") }
        if age < 3600 { return L("\(age / 60)m前", "\(age / 60)m ago") }
        return L("\(age / 3600)h前", "\(age / 3600)h ago")
    }

    private func showActionToast(_ text: String) {
        actionToast = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            if actionToast == text { actionToast = nil }
        }
    }

    private func monitoredTaskRow(_ task: MonitoredTask, compact: Bool, now: TimeInterval) -> some View {
        let isExpanded = expandedTaskIDs.contains(task.id)
        let badgeColor = sourceBadgeColor(task.source, host: task.host)
        let stale = task.isStaleSilent(at: now)
        let elapsedText = task.startedAt.map { formatDurationShort(now - $0) } ?? ""
        let freshText = formatFreshness(task.lastActivityAt, now: now)
        let canFocusOrca = (task.terminalHandle != nil || task.worktreeId != nil || task.paneKey != nil)

        return VStack(alignment: .leading, spacing: 3.5) {
            HStack(spacing: 5) {
                Circle().fill(taskDotColor(task)).frame(width: 5.5, height: 5.5)

                Text(task.host != .mac ? "WSL · \(task.source.badgeLabel)" : task.source.badgeLabel)
                    .font(.system(size: 8.5, weight: .bold))
                    .padding(.horizontal, 4.5).padding(.vertical, 1.5)
                    .background(Capsule().fill(badgeColor.opacity(0.20)))
                    .foregroundStyle(badgeColor)

                Text(task.project)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(palette.ink(0.95))
                    .lineLimit(1)

                if !task.title.isEmpty && task.title != task.project {
                    Text(task.title)
                        .font(.system(size: 10))
                        .foregroundStyle(palette.ink(0.68))
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if !task.agentOrModel.isEmpty {
                    Text(task.agentOrModel)
                        .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                        .padding(.horizontal, 4.5).padding(.vertical, 1)
                        .background(Capsule().fill(palette.ink(0.08)))
                        .foregroundStyle(palette.ink(0.75))
                        .lineLimit(1)
                }

                if !elapsedText.isEmpty && task.status == .running {
                    Text(elapsedText)
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(palette.ink(0.55))
                }

                if canFocusOrca && !isExpanded {
                    Button {
                        OrcaMonitor.shared.focusTask(task)
                        onFocusDone()
                    } label: {
                        Text(L("查看", "View"))
                            .font(.system(size: 9, weight: .medium))
                            .padding(.horizontal, 5.5).padding(.vertical, 1.5)
                            .background(Capsule().fill(palette.ink(0.10)))
                    }
                    .buttonStyle(.plain)
                }

                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(palette.ink(0.45))
            }

            HStack(spacing: 6) {
                Text(task.phaseText.isEmpty ? task.status.rawValue : task.phaseText)
                    .font(.system(size: compact ? 9.5 : 10))
                    .foregroundStyle(task.status == .blocked || task.status == .failed ? palette.tone(Color(red: 1.0, green: 0.56, blue: 0.50)) : palette.ink(0.64))
                    .lineLimit(compact ? 1 : 2)

                Spacer(minLength: 4)

                if let rss = task.rssMB, !compact {
                    Text(String(format: "%.0fM", rss))
                        .font(.system(size: 8.5, design: .monospaced))
                        .foregroundStyle(palette.ink(0.45))
                }

                if stale, let act = task.lastActivityAt {
                    let mins = max(1, Int((now - act) / 60))
                    Text(L("静默 \(mins)m", "Silent \(mins)m"))
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 4.5).padding(.vertical, 1)
                        .background(Capsule().fill(palette.orange.opacity(0.24)))
                        .foregroundStyle(palette.orange)
                } else if !freshText.isEmpty {
                    Text(freshText)
                        .font(.system(size: 8.5, design: .monospaced))
                        .foregroundStyle(palette.ink(0.45))
                }
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: 4) {
                    if !task.logTail.isEmpty {
                        Text(task.logTail)
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(palette.ink(0.82))
                            .lineLimit(compact ? 4 : 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(5)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(palette.isLight ? palette.ink(0.05) : Color.black.opacity(0.32)))
                    }

                    HStack(spacing: 6) {
                        if let pid = task.pid {
                            Text("PID \(pid)")
                                .font(.system(size: 8.5, design: .monospaced))
                                .foregroundStyle(palette.ink(0.48))
                        }
                        if let rss = task.rssMB {
                            Text(String(format: "%.0f MB", rss))
                                .font(.system(size: 8.5, design: .monospaced))
                                .foregroundStyle(palette.ink(0.48))
                        }
                        if let cwd = task.cwd, !cwd.isEmpty {
                            Text(cwd)
                                .font(.system(size: 8.5, design: .monospaced))
                                .foregroundStyle(palette.ink(0.45))
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                        Spacer(minLength: 4)
                        if canFocusOrca {
                            Button {
                                OrcaMonitor.shared.focusTask(task)
                                onFocusDone()
                            } label: {
                                Text(L("跳 Orca", "Focus Orca"))
                                    .font(.system(size: 9, weight: .semibold))
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Capsule().fill(palette.ink(0.14)))
                            }
                            .buttonStyle(.plain)
                        }
                        if task.logPath != nil || task.host != .mac || task.cwd != nil {
                            Button {
                                if let msg = OrcaMonitor.shared.openTaskLog(task) {
                                    showActionToast(msg)
                                }
                            } label: {
                                Text(task.host == .mac ? L("打开日志", "Open Log") : L("复制 WSL 命令", "Copy WSL Cmd"))
                                    .font(.system(size: 9, weight: .semibold))
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Capsule().fill(badgeColor.opacity(0.22)))
                                    .foregroundStyle(badgeColor)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 7).padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(palette.ink((task.status == .blocked || task.status == .failed) ? 0.085 : 0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder((task.status == .blocked || task.status == .failed) ? palette.orange.opacity(0.42) : Color.clear, lineWidth: 0.6)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.15)) {
                if isExpanded {
                    expandedTaskIDs.remove(task.id)
                } else {
                    expandedTaskIDs.insert(task.id)
                }
            }
        }
    }

    // MARK: Tab 2 — Quotas & Usage (7d/5h + Mac/WSL/agy Breakdown)

    private var quotasTab: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 9) {
                if !state.quota.pools.isEmpty {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 6) {
                        ForEach(state.quota.pools) { pool in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 5) {
                                    Circle().fill(pool.tint).frame(width: 5.5, height: 5.5)
                                    Text(pool.fullName)
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .lineLimit(1)
                                    Spacer(minLength: 2)
                                    if !pool.resetText.isEmpty {
                                        Text(pool.resetText)
                                            .font(.system(size: 9, design: .monospaced))
                                            .foregroundStyle(palette.ink(0.45))
                                    }
                                }
                                if let r7 = pool.remaining7d {
                                    windowBar(label: "7d", pct: r7)
                                }
                                if let r5 = pool.remaining5h {
                                    windowBar(label: "5h", pct: r5)
                                }
                            }
                            .padding(8)
                            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(palette.ink(0.055)))
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(L("今日设备 & CLI 明细", "Today by Device & CLI"))
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(palette.ink(0.72))
                        Spacer()
                        Text(L("合计 \(state.quota.todayTokensText) token", "Total \(state.quota.todayTokensText)")
                             + (state.quota.todayCostText.isEmpty ? "" : " · \(state.quota.todayCostText)"))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(palette.ink(0.55))
                    }
                    if state.quota.deviceRows.isEmpty {
                        Text(L("今日暂无 token 记录", "No token records today"))
                            .font(.system(size: 10))
                            .foregroundStyle(palette.ink(0.45))
                            .padding(.vertical, 4)
                    } else {
                        ForEach(state.quota.deviceRows.prefix(8)) { row in
                            HStack(spacing: 7) {
                                Circle().fill(row.tint).frame(width: 5, height: 5)
                                Text(row.label)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .lineLimit(1)
                                Spacer()
                                Text("\(row.turns) " + L("次", "req"))
                                    .font(.system(size: 9.5, design: .monospaced))
                                    .foregroundStyle(palette.ink(0.48))
                                Text(row.tokensText)
                                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                    .frame(width: 56, alignment: .trailing)
                                Text(row.costText.isEmpty ? "—" : row.costText)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(palette.ink(0.68))
                                    .frame(width: 48, alignment: .trailing)
                            }
                            .padding(.horizontal, 8).padding(.vertical, 3.5)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(palette.ink(0.04)))
                        }
                    }
                }
            }
        }
    }

    private func windowBar(label: String, pct: Int) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                .foregroundStyle(palette.ink(0.52))
                .frame(width: 18, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(palette.ink(0.10))
                    Capsule().fill(palette.quota(pct))
                        .frame(width: max(2, geo.size.width * CGFloat(pct) / 100.0))
                }
            }
            .frame(height: 3.5)
            Text("\(pct)%")
                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                .foregroundStyle(palette.quota(pct))
                .frame(width: 30, alignment: .trailing)
        }
    }

    // MARK: Tab 3 — Live Notch Settings

    private var customAccentBinding: Binding<Color> {
        Binding(
            get: { Color(notchHex: config.customAccentHex) ?? palette.accent },
            set: { config.customAccentHex = $0.notchHex; config.accent = .custom }
        )
    }

    private var customBackgroundBinding: Binding<Color> {
        Binding(
            get: { Color(notchHex: config.customBackgroundHex) ?? palette.baseColor },
            set: { config.customBackgroundHex = $0.notchHex }
        )
    }

    /// Theme / accent / background / opacity / contrast — every change is live and persisted in UserDefaults.
    private var appearanceSettings: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(L("主题", "Theme")).font(.system(size: 10.5)).foregroundStyle(palette.ink(0.58)).frame(width: 48, alignment: .leading)
                ForEach(NotchSurface.allCases) { sf in
                    chipButton(sf.label, selected: config.surface == sf) { config.surface = sf }
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 7) {
                Text(L("强调色", "Accent")).font(.system(size: 10.5)).foregroundStyle(palette.ink(0.58)).frame(width: 48, alignment: .leading)
                ForEach(NotchAccent.allCases.filter { $0 != .custom }) { ac in
                    let rgb = (palette.isLight ? ac.presetRGB?.light : ac.presetRGB?.dark) ?? (0.5, 0.5, 0.5)
                    Button { config.accent = ac } label: {
                        Circle()
                            .fill(Color(red: rgb.0, green: rgb.1, blue: rgb.2))
                            .frame(width: 14, height: 14)
                            .overlay(Circle().strokeBorder(palette.ink(config.accent == ac ? 0.85 : 0.12), lineWidth: config.accent == ac ? 2 : 0.75))
                    }
                    .buttonStyle(.plain)
                    .help(ac.label)
                }
                ColorPicker(L("自定义", "Custom"), selection: customAccentBinding, supportsOpacity: false)
                    .font(.system(size: 10))
                    .controlSize(.mini)
                    .fixedSize()
                Spacer()
                Text(L("背景", "Background")).font(.system(size: 10.5)).foregroundStyle(palette.ink(0.58))
                ColorPicker("", selection: customBackgroundBinding, supportsOpacity: false)
                    .labelsHidden()
                    .controlSize(.mini)
                if !config.customBackgroundHex.isEmpty {
                    chipButton(L("恢复主题底色", "Reset"), selected: false) { config.customBackgroundHex = "" }
                }
            }
            HStack(spacing: 8) {
                Text(L("面板", "Panel")).font(.system(size: 10.5)).foregroundStyle(palette.ink(0.58)).frame(width: 48, alignment: .leading)
                Slider(value: $config.panelOpacity, in: 0.80...1.0)
                    .controlSize(.mini)
                    .frame(width: 110)
                Text("\(Int(round(config.panelOpacity * 100)))%")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(palette.ink(0.7))
                    .frame(width: 34, alignment: .leading)
                Spacer()
                Text(L("文字对比", "Contrast")).font(.system(size: 10.5)).foregroundStyle(palette.ink(0.58))
                Slider(value: $config.textContrast, in: 0.8...1.3)
                    .controlSize(.mini)
                    .frame(width: 110)
                Text(String(format: "%.2f×", config.textContrast))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(palette.ink(0.7))
                    .frame(width: 40, alignment: .leading)
            }
        }
    }

    private var settingsTab: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Text(L("形态", "Style")).font(.system(size: 10.5)).foregroundStyle(palette.ink(0.58)).frame(width: 48, alignment: .leading)
                    ForEach(NotchStyle.allCases) { st in
                        chipButton(st.label, selected: config.style == st) { config.style = st }
                    }
                    Spacer()
                }

                appearanceSettings

                HStack(spacing: 8) {
                    Text(L("透光度", "Opacity")).font(.system(size: 10.5)).foregroundStyle(palette.ink(0.58)).frame(width: 48, alignment: .leading)
                    Slider(value: $config.idleOpacity, in: 0.35...1.0)
                        .controlSize(.mini)
                        .frame(width: 140)
                    Text("\(Int(round(config.idleOpacity * 100)))%")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(palette.ink(0.7))
                        .frame(width: 34, alignment: .leading)
                    Spacer()
                    if config.style == .menuBar {
                        Text(L("悬停", "Hover")).font(.system(size: 10.5)).foregroundStyle(palette.ink(0.58))
                        ForEach(NotchHoverExpand.allCases) { he in
                            chipButton(he.label, selected: config.hoverExpand == he) { config.hoverExpand = he }
                        }
                    } else {
                        Text(L("常态", "Idle")).font(.system(size: 10.5)).foregroundStyle(palette.ink(0.58))
                        ForEach(NotchDisplayMode.allCases) { mode in
                            chipButton(mode.label, selected: config.displayMode == mode) { config.displayMode = mode }
                        }
                    }
                }

                if config.style == .menuBar {
                    HStack(spacing: 7) {
                        Text(L("菜单栏", "Bar")).font(.system(size: 10.5)).foregroundStyle(palette.ink(0.58)).frame(width: 48, alignment: .leading)
                        chipButton(L("合并小狗", "Merge pup"), selected: config.mergeMenuBarIcon) {
                            config.mergeMenuBarIcon.toggle()
                        }
                        Spacer()
                        Text(L("顶距", "Gap")).font(.system(size: 10.5)).foregroundStyle(palette.ink(0.58))
                        Slider(value: $config.verticalGap, in: 0...20, step: 1)
                            .controlSize(.mini)
                            .frame(width: 96)
                        Text("\(Int(config.verticalGap))px")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(palette.ink(0.68))
                            .frame(width: 28, alignment: .trailing)
                    }
                    Text(L("按住 ⌘ 拖动胶囊可自由摆放 · 左键/悬停看状态 · 右键或点「主面板」开 VibeDeck", "Hold ⌘ + drag pill to position · Left-click/hover for status · Right-click or App for VibeDeck"))
                        .font(.system(size: 9.5))
                        .foregroundStyle(palette.ink(0.46))
                        .lineLimit(1)
                        .padding(.leading, 54)
                } else {
                    HStack(spacing: 8) {
                        Text(L("位置", "Offset")).font(.system(size: 10.5)).foregroundStyle(palette.ink(0.58)).frame(width: 48, alignment: .leading)
                        Slider(value: $config.horizontalOffset, in: -400...400, step: 8)
                            .controlSize(.mini)
                            .frame(width: 150)
                        chipButton(L("居中", "Center"), selected: abs(config.horizontalOffset) < 1) {
                            config.horizontalOffset = 0
                        }
                        Spacer()
                        if config.style == .floatingIsland {
                            Text(L("顶距", "Gap")).font(.system(size: 10.5)).foregroundStyle(palette.ink(0.58))
                            Slider(value: $config.verticalGap, in: 0...20, step: 1)
                                .controlSize(.mini)
                                .frame(width: 86)
                            Text("\(Int(config.verticalGap))px")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(palette.ink(0.68))
                                .frame(width: 30, alignment: .trailing)
                        }
                    }

                    HStack(spacing: 8) {
                        Text(L("悬停", "Hover")).font(.system(size: 10.5)).foregroundStyle(palette.ink(0.58)).frame(width: 48, alignment: .leading)
                        ForEach(NotchHoverExpand.allCases) { he in
                            chipButton(he.label, selected: config.hoverExpand == he) { config.hoverExpand = he }
                        }
                        Spacer()
                        Text(L("屏幕", "Screen")).font(.system(size: 10.5)).foregroundStyle(palette.ink(0.58))
                        ForEach(NotchScreenScope.allCases) { sc in
                            chipButton(sc.label, selected: config.screenScope == sc) { config.screenScope = sc }
                        }
                    }

                    if config.screenScope == .single && state.screenNames.count > 1 {
                        HStack(spacing: 6) {
                            Text(L("指定", "Target")).font(.system(size: 10.5)).foregroundStyle(palette.ink(0.58)).frame(width: 48, alignment: .leading)
                            ForEach(state.screenNames, id: \.id) { scr in
                                chipButton(L("屏\(scr.index + 1) · \(scr.name)", "D\(scr.index + 1) · \(scr.name)"), selected: config.pinnedScreenIndex == scr.index) {
                                    config.pinnedScreenIndex = scr.index
                                }
                            }
                        }
                    }
                }

                HStack(spacing: 6) {
                    Text(L("指标", "Chips")).font(.system(size: 10.5)).foregroundStyle(palette.ink(0.58)).frame(width: 48, alignment: .leading)
                    chipButton(L("运行", "Run"), selected: config.showRunning) { config.showRunning.toggle() }
                    chipButton(L("待确认", "Pend"), selected: config.showPending) { config.showPending.toggle() }
                    chipButton(L("额度", "Quota"), selected: config.showQuota) { config.showQuota.toggle() }
                    chipButton(L("池色点", "Dots"), selected: config.showPoolDots) { config.showPoolDots.toggle() }
                    chipButton("Token", selected: config.showTokens) { config.showTokens.toggle() }
                    Spacer()
                    chipButton(config.quotaStyle.label, selected: true) {
                        config.quotaStyle = (config.quotaStyle == .overall ? .tightest : .overall)
                    }
                }

                HStack(spacing: 6) {
                    Text(L("热键", "Keys")).font(.system(size: 10.5)).foregroundStyle(palette.ink(0.58)).frame(width: 48, alignment: .leading)
                    chipButton(config.hotkeyEnabled ? L("已开启", "On") : L("已关闭", "Off"), selected: config.hotkeyEnabled) {
                        config.hotkeyEnabled.toggle()
                    }
                    if config.hotkeyEnabled {
                        Spacer()
                        Text(L("点按「录制」后直接按下键盘组合（Esc 取消）", "Click Record then press shortcut (Esc cancels)"))
                            .font(.system(size: 9.5))
                            .foregroundStyle(palette.ink(0.45))
                    }
                }

                if config.hotkeyEnabled {
                    HStack(spacing: 5) {
                        Text(L("切屏", "Switch")).font(.system(size: 10.5)).foregroundStyle(palette.ink(0.58)).frame(width: 48, alignment: .leading)
                        recorderChipButton(
                            current: config.switchHotkey.label,
                            isRecording: recorder.activeTarget == .switchScreen
                        ) {
                            recorder.toggle(target: .switchScreen) { captured in
                                config.switchHotkey = captured
                            }
                        }
                        ForEach(NotchHotkey.switchPresets, id: \.label) { preset in
                            chipButton(preset.label, selected: config.switchHotkey == preset) {
                                recorder.cancel()
                                config.switchHotkey = preset
                            }
                        }
                    }

                    HStack(spacing: 5) {
                        Text(L("展开", "Hub")).font(.system(size: 10.5)).foregroundStyle(palette.ink(0.58)).frame(width: 48, alignment: .leading)
                        recorderChipButton(
                            current: config.drawerHotkey.label,
                            isRecording: recorder.activeTarget == .toggleDrawer
                        ) {
                            recorder.toggle(target: .toggleDrawer) { captured in
                                config.drawerHotkey = captured
                            }
                        }
                        ForEach(NotchHotkey.drawerPresets, id: \.label) { preset in
                            chipButton(preset.label, selected: config.drawerHotkey == preset) {
                                recorder.cancel()
                                config.drawerHotkey = preset
                            }
                        }
                    }

                    HStack(spacing: 5) {
                        Text(L("跳讨论", "Jump")).font(.system(size: 10.5)).foregroundStyle(palette.ink(0.58)).frame(width: 48, alignment: .leading)
                        recorderChipButton(
                            current: config.jumpHotkey.label,
                            isRecording: recorder.activeTarget == .jumpAlert
                        ) {
                            recorder.toggle(target: .jumpAlert) { captured in
                                config.jumpHotkey = captured
                            }
                        }
                        ForEach(NotchHotkey.jumpPresets, id: \.label) { preset in
                            chipButton(preset.label, selected: config.jumpHotkey == preset) {
                                recorder.cancel()
                                config.jumpHotkey = preset
                            }
                        }
                    }
                }
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(palette.ink(0.05)))

            // Sound & Attention Settings
            VStack(alignment: .leading, spacing: 7) {
                Text(L("提示音与提醒", "Sound & Attention"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.ink(0.9))

                HStack(spacing: 5) {
                    Text(L("模式", "Mode")).font(.system(size: 10.5)).foregroundStyle(palette.ink(0.58)).frame(width: 48, alignment: .leading)
                    ForEach(NotchSoundMode.allCases) { mode in
                        chipButton(mode.label, selected: config.soundMode == mode) {
                            config.soundMode = mode
                        }
                    }
                }

                HStack(spacing: 6) {
                    Text(L("长会话", "Session")).font(.system(size: 10.5)).foregroundStyle(palette.ink(0.58)).frame(width: 48, alignment: .leading)
                    chipButton("30s", selected: config.autoSessionChimeSec == 30) { config.autoSessionChimeSec = 30 }
                    chipButton("60s", selected: config.autoSessionChimeSec == 60) { config.autoSessionChimeSec = 60 }
                    chipButton(L("关闭", "Off"), selected: config.autoSessionChimeSec == 0) { config.autoSessionChimeSec = 0 }
                    Spacer()
                    chipButton(L("系统横幅", "Banner"), selected: config.systemBannerEnabled) {
                        config.systemBannerEnabled.toggle()
                    }
                }

                HStack(spacing: 8) {
                    soundPickerChip(title: L("讨论", "Discuss"), selection: $config.discussSound)
                    soundPickerChip(title: L("告警", "Alert"), selection: $config.alertSound)
                    soundPickerChip(title: L("完成", "Done"), selection: $config.doneSound)
                }

                HStack(spacing: 6) {
                    Text(L("音量", "Vol")).font(.system(size: 10.5)).foregroundStyle(palette.ink(0.58)).frame(width: 48, alignment: .leading)
                    Slider(value: $config.soundVolume, in: 0.1...1.0, step: 0.05)
                        .controlSize(.mini)
                    Text("\(Int(round(config.soundVolume * 100)))%")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(palette.ink(0.65))
                        .frame(width: 34, alignment: .trailing)
                }
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(palette.ink(0.05)))
        }
    }

    private func soundPickerChip(title: String, selection: Binding<String>) -> some View {
        HStack(spacing: 3) {
            Text(title)
                .font(.system(size: 10))
                .foregroundStyle(palette.ink(0.58))
            Menu {
                ForEach(NotchSoundCatalog.builtinNames, id: \.self) { name in
                    Button {
                        selection.wrappedValue = name
                        NotchSoundPlayer.play(named: name, volume: config.soundVolume)
                    } label: {
                        Text((selection.wrappedValue == name ? "✓ " : "   ") + name)
                    }
                }
            } label: {
                Text(selection.wrappedValue)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette.ink(0.88))
                    .padding(.horizontal, 6).padding(.vertical, 2.5)
                    .background(Capsule().fill(palette.ink(0.09)))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            Button {
                NotchSoundPlayer.play(named: selection.wrappedValue, volume: config.soundVolume)
            } label: {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.accent)
            }
            .buttonStyle(.plain)
            .help(L("试听 \(selection.wrappedValue)", "Preview \(selection.wrappedValue)"))
        }
    }

    private func recorderChipButton(current: String, isRecording: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Circle()
                    .fill(isRecording ? palette.tone(Color(red: 0.36, green: 0.74, blue: 1.0)) : palette.ink(0.35))
                    .frame(width: 5, height: 5)
                Text(isRecording ? L("请按组合键…", "Press keys…") : "\(current) · \(L("录制", "Rec"))")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                Capsule().fill(isRecording ? palette.tone(Color(red: 0.24, green: 0.58, blue: 0.96)).opacity(0.35) : palette.ink(0.14))
            )
            .overlay(
                Capsule().strokeBorder(isRecording ? palette.tone(Color(red: 0.44, green: 0.78, blue: 1.0)) : palette.ink(0.22), lineWidth: 0.75)
            )
            .foregroundStyle(palette.ink(0.92))
            .lineLimit(1)
        }
        .buttonStyle(.plain)
    }

    private func chipButton(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: selected ? .semibold : .medium))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(selected ? palette.selectedFill(0.22) : palette.ink(0.07)))
                .foregroundStyle(selected ? palette.selectedInk : palette.ink(0.64))
                .lineLimit(1)
        }
        .buttonStyle(.plain)
    }

    private var hubFooter: some View {
        let offline = state.orca.collectors.filter { !$0.reachable }
        let hasAlerts = !offline.isEmpty || state.orca.blockedTaskCount > 0 || !(state.orca.wslSummary?.warnings.isEmpty ?? true)
        let summaryText: String = {
            if state.orca.collectors.isEmpty {
                return state.orca.anyReachable
                    ? L("采集器初始化中…", "Initializing collectors…")
                    : L("Orca 与远端离线", "Orca & remote offline")
            }
            let okList = state.orca.collectors.filter(\.reachable).map { "\($0.label):\($0.activeCount)" }.joined(separator: " · ")
            if offline.isEmpty {
                return L("在线: ", "Online: ") + okList
            }
            let downNames = offline.map(\.label).joined(separator: ",")
            return (okList.isEmpty ? "" : "\(okList) · ") + L("离线: \(downNames)", "Offline: \(downNames)")
        }()

        return HStack(spacing: 6) {
            Circle()
                .fill(state.orca.anyReachable ? (hasAlerts ? palette.orange : palette.tone(Color(red: 0.30, green: 0.88, blue: 0.56))) : palette.tone(Color(red: 1.0, green: 0.42, blue: 0.35)))
                .frame(width: 5.5, height: 5.5)
            Text(summaryText)
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(hasAlerts ? palette.tone(Color(red: 1.0, green: 0.80, blue: 0.48)) : palette.ink(0.54))
                .lineLimit(1)
            Spacer()
            if config.hotkeyEnabled {
                Text("\(config.switchHotkey.label) \(L("切屏", "Switch")) · \(config.drawerHotkey.label) \(L("固定/收起", "Pin/Hide"))")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(palette.ink(0.45))
            }
        }
    }
}
