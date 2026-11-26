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
    case decisions
    case projects
    case issues
    case quotas
    case tools
    case settings
    var id: String { rawValue }
    static let primaryTabs: [NotchHubTab] = [.decisions, .projects, .issues, .quotas]
    var label: String {
        switch self {
        case .decisions: return L("等你定", "Decisions")
        case .projects: return L("在跑", "Running")
        case .issues: return L("问题", "Issues")
        case .quotas: return L("额度与花费", "Quotas & Spend")
        case .tools: return L("工具", "Tools")
        case .settings: return L("设置", "Settings")
        }
    }
}

enum NotchToolSection: String, CaseIterable, Identifiable {
    case health
    case accounts
    case system
    case network
    var id: String { rawValue }
    var label: String {
        switch self {
        case .health: return L("模型检查", "Model Checks")
        case .accounts: return L("登录账号", "Accounts")
        case .system: return L("风扇与硬件", "Fans & Hardware")
        case .network: return L("网络出口", "Network")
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
        static let showPoolDots = "vg.notch.showPoolDots.v2"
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
        static let fontScale = UITheme.scaleKey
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
    @Published var fontScale: Double {
        didSet {
            let clamped = min(1.5, max(0.85, fontScale))
            if clamped != fontScale { fontScale = clamped; return }
            defaults.set(clamped, forKey: Keys.fontScale)
        }
    }

    static var fontScalePresets: [(title: String, value: Double)] {
        [
            (L("小", "S"), 0.85),
            (L("标准", "100%"), 1.0),
            (L("大", "115%"), 1.15),
            (L("特大", "130%"), 1.3),
            (L("超大", "145%"), 1.45),
        ]
    }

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
        self.showPoolDots = boolDefault(Keys.showPoolDots, false)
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
        self.fontScale = doubleDefault(Keys.fontScale, 1.0, 0.85...1.5)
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
    var resetAt7d: TimeInterval? = nil
    var resetAt5h: TimeInterval? = nil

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

struct NotchToolShareItem: Identifiable, Equatable {
    var id: String
    var tool: String
    var amountText: String
    var tint: Color
}

struct NotchSystemVitals: Equatable {
    var cpuPct: Int?
    var freeMemPct: Int = 0
    var diskFreeGB: Double = 0
}

struct NotchToolTokenShare: Identifiable, Equatable {
    var id: String
    var tool: String
    var tokens: Int64
    var tokensText: String
    var tint: Color
}

struct NotchQuotaSummary: Equatable {
    var overallRemainingPct: Int?
    var tightestPool: NotchPoolQuota?
    var pools: [NotchPoolQuota] = []
    var deviceRows: [NotchDeviceUsageRow] = []
    var todayTokensText: String = "0"
    var todayCostText: String = ""
    var todayTurns: Int = 0
    var todayToolShares: [NotchToolShareItem] = []
    var todayTokenShares: [NotchToolTokenShare] = []
    var todayHourlyCurve: [Double] = []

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
            let reset = NotchPlainText.countdownChinese(to: (weekQ ?? fiveQ)?.resetAt, now: now) ?? ""
            pools.append(NotchPoolQuota(
                id: "acct:\(card.id)",
                shortName: tool,
                fullName: card.title,
                remaining7d: rem7d,
                remaining5h: rem5h,
                resetText: reset,
                tint: Brand.color(tool),
                capturedAt: (weekQ ?? fiveQ)?.capturedAt,
                resetAt7d: weekQ?.resetAt,
                resetAt5h: fiveQ?.resetAt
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
            let reset = NotchPlainText.countdownChinese(to: (weekQ ?? fiveQ)?.resetAt, now: now) ?? ""
            pools.append(NotchPoolQuota(
                id: "plan:\(plan.id)",
                shortName: shortName,
                fullName: plan.title,
                remaining7d: rem7d,
                remaining5h: rem5h,
                resetText: reset,
                tint: Brand.color(plan.brand),
                capturedAt: (weekQ ?? fiveQ)?.capturedAt,
                resetAt7d: weekQ?.resetAt,
                resetAt5h: fiveQ?.resetAt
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
                let nextReset5h = vmClaude.compactMap { $0.fiveHour }.filter { !$0.isExpired(now: now) }.compactMap(\.resetsAt).min()
                let maxCaptured = vmClaude.map(\.capturedAt).filter { $0 > 0 }.max()
                pools.append(NotchPoolQuota(
                    id: "vm2api:claude",
                    shortName: "Claude VM",
                    fullName: "Claude · vm2api (\(vmClaude.count))",
                    remaining7d: avg7,
                    remaining5h: avg5,
                    resetText: NotchPlainText.countdownChinese(to: nextReset, now: now) ?? "",
                    tint: Brand.color("Claude"),
                    capturedAt: maxCaptured,
                    resetAt7d: nextReset,
                    resetAt5h: nextReset5h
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
        let totalTurns = validSources.values.reduce(0) { $0 + $1.turns }
        var todayCosts: [String: Double] = [:]
        for (src, costs) in history.todayCostBySource where !UsageHistory.isProxySource(src) {
            for (cur, val) in costs { todayCosts[cur, default: 0] += val }
        }
        let costText = todayCosts.isEmpty ? "" : MoneyDisplay.compactFormat(todayCosts, mode: currencyMode, quote: quote, at: now)

        let isCurrDay = OverviewMetricPresentation.isCurrentDay(capturedAt: history.capturedAt, now: now)
        let sharesTarget: String? = (currencyMode == .original) ? nil : currencyMode.code
        let toolShares: [NotchToolShareItem] = isCurrDay
            ? TodayBreakdown.shares(history, scope: .all, hosts: [], target: sharesTarget, quote: quote, now: now)
                .prefix(4)
                .map {
                    NotchToolShareItem(
                        id: $0.id,
                        tool: Brand.name($0.tool),
                        amountText: MoneyDisplay.amount($0.amount, currency: $0.currency),
                        tint: Brand.color($0.tool)
                    )
                }
            : []

        var hourlyCurve: [Double] = []
        if isCurrDay {
            let primaryCur = todayCosts.keys.sorted { a, b in
                if (a == "USD") != (b == "USD") { return a == "USD" }
                return (todayCosts[a] ?? 0) > (todayCosts[b] ?? 0)
            }.first
            let curveCurrency = (currencyMode == .original ? primaryCur : currencyMode.code) ?? todayCosts.keys.first
            if let curveCurrency {
                var byCurrency: [String: [Double]] = [:]
                for (src, perCur) in history.accountUsage.todayHourlyBySource where !UsageHistory.isProxySource(src) {
                    for (cur, vals) in perCur where vals.count == 24 {
                        var sum = byCurrency[cur] ?? Array(repeating: 0, count: 24)
                        for idx in 0..<24 { sum[idx] += vals[idx] }
                        byCurrency[cur] = sum
                    }
                }
                let hour = Calendar.current.component(.hour, from: Date(timeIntervalSince1970: now))
                hourlyCurve = OverviewMetricPresentation.hourly(byCurrency, through: hour) {
                    MoneyDisplay.convertedValue($0, to: curveCurrency, quote: quote, at: now)
                }
            }
        }

        var tokensByTool: [String: Int64] = [:]
        for (src, totals) in validSources where totals.tokenTotal > 0 {
            let cli = UsageHistory.cli(of: src)
            let normalized = (cli == "DSH") ? "DeepSeek" : cli
            tokensByTool[normalized, default: 0] += totals.tokenTotal
        }
        let tokenShares: [NotchToolTokenShare] = tokensByTool
            .map { tool, tokens in
                NotchToolTokenShare(
                    id: tool,
                    tool: Brand.name(tool),
                    tokens: tokens,
                    tokensText: Fmt.tokens(tokens),
                    tint: Brand.color(tool)
                )
            }
            .sorted { a, b in
                if a.tokens != b.tokens { return a.tokens > b.tokens }
                return a.tool < b.tool
            }
            .prefix(6)
            .map { $0 }

        let deviceRows: [NotchDeviceUsageRow] = validSources.map { src, totals in
            let dev = UsageHistory.device(of: src).map { RemoteCollector.displayName(for: $0) } ?? "Mac"
            let cli = UsageHistory.cli(of: src)
            let displayCLI = (cli == "DSH") ? "DeepSeek" : cli
            let srcCost = history.todayCostBySource[src] ?? [:]
            let srcCostStr = srcCost.isEmpty ? "" : MoneyDisplay.compactFormat(srcCost, mode: currencyMode, quote: quote, at: now)
            return NotchDeviceUsageRow(
                id: src,
                label: "\(dev) · \(displayCLI)",
                tokens: totals.tokenTotal,
                tokensText: Fmt.tokens(totals.tokenTotal),
                turns: totals.turns,
                costText: srcCostStr,
                tint: Brand.color(displayCLI)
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
            todayCostText: costText,
            todayTurns: totalTurns,
            todayToolShares: toolShares,
            todayTokenShares: tokenShares,
            todayHourlyCurve: hourlyCurve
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

/// Owner-paused projects from `~/.orca/bots/xixi/tools/progress-watch/hold.json`.
enum NotchHoldReader {
    static let defaultPath = FileManager.default.homeDirectoryForCurrentUser.path + "/.orca/bots/xixi/tools/progress-watch/hold.json"

    static func pausedProjects(from data: Data?) -> [String: String] {
        guard let data,
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        var out: [String: String] = [:]
        for (proj, val) in raw {
            guard let reason = val as? String else { continue }
            let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let low = trimmed.lowercased()
            let hasPause = trimmed.contains("暂停") || trimmed.contains("停线") || trimmed.contains("挂起")
                || trimmed.contains("搁置") || low.contains("paused") || low.contains("stopped")
            let isActiveDelegation = trimmed.contains("负责完整调度") || trimmed.contains("正常推进")
            guard hasPause && !isActiveDelegation else { continue }
            let key = OrcaMonitor.canonicalProjectKey(proj)
            if !key.isEmpty {
                out[key] = trimmed
            }
        }
        return out
    }

    static func load(path: String = defaultPath) -> [String: String] {
        pausedProjects(from: try? Data(contentsOf: URL(fileURLWithPath: path)))
    }
}

/// Plain-Chinese text helpers for the capsule & direct problem list.
enum NotchPlainText {
    private static let mdLinkRegex = try? NSRegularExpression(pattern: #"\[([^\]]+)\]\([^)]+\)"#)
    private static let verdictRegex = try? NSRegularExpression(pattern: #"VERDICT\s*[:：]\s*(?:NEEDS_FIX|PASS|REJECT|CONDITIONAL_PASS)\s*"#, options: [.caseInsensitive])
    private static let absPathRegex = try? NSRegularExpression(pattern: #"/(?:Volumes|Users|home|tmp|var|etc|mnt)/[^\s，。；、）)"']+"#)
    private static let subagentHashParenRegex = try? NSRegularExpression(pattern: #"[（(]\s*(?:子代理|commit|提交)\s*[0-9a-fA-F]{6,40}[^）)]*[）)]"#)
    private static let internalTagRegex = try? NSRegularExpression(pattern: #"\b(?:wave\d+-[a-z0-9-]+|[a-z]{2,6}(?:-[a-z0-9]+){2,})\b"#, options: [.caseInsensitive])
    private static let hexHashRegex = try? NSRegularExpression(pattern: #"\b(?=[a-z0-9]*\d)(?=[a-z0-9]*[a-f])[0-9a-f]{7,40}\b"#)
    private static let emptyParensRegex = try? NSRegularExpression(pattern: #"[（(]\s*[）)]"#)
    private static let trailingCommaParenRegex = try? NSRegularExpression(pattern: #"[,，]\s*([）)])"#)

    // Generic, project-agnostic format cleanup for owner-facing text (never hardcodes per-project terms).
    private static let ownerReplacements: [(regex: NSRegularExpression?, template: String)] = [
        (try? NSRegularExpression(pattern: #"[（(]\s*模型\s*[^）)]*[）)]"#), ""),
        (try? NSRegularExpression(pattern: #"[（(]\s*(?:medium|high|low|xhigh|max|auto)\s*[）)]"#, options: [.caseInsensitive]), ""),
        (try? NSRegularExpression(pattern: #"子代理\s*[0-9a-fA-F]{4,}\s*"#), ""),
        (try? NSRegularExpression(pattern: #"子进程[:：]\s*[^\n。；;]+"#, options: [.caseInsensitive]), "后台任务运行中"),
        (try? NSRegularExpression(pattern: #"\b[\w.-]+\.(?:py|md|json|jsonl|sh|log|txt|csv|db|sqlite)\b"#, options: [.caseInsensitive]), ""),
        (try? NSRegularExpression(pattern: #"--[a-z0-9-]+(?:\s+(?:all|dev|fp32|fp16|bf16|\d+))?"#, options: [.caseInsensitive]), ""),
        (try? NSRegularExpression(pattern: #"(?<![a-z0-9])(?:gemini-\d+[a-z0-9-]*|gpt-\d+[a-z0-9.-]*|claude-[a-z0-9.-]*|qwen[\d.]+-[0-9.]+b)(?![a-z0-9])"#, options: [.caseInsensitive]), ""),
        (try? NSRegularExpression(pattern: #"(?<![a-z0-9])(?:claude|codex|deepseek|gemini|grok|flash|hydrogen|carbon|neon|astra|sol|opus|sonnet|haiku|terra|luna|fable|xhigh)(?![a-z0-9])"#, options: [.caseInsensitive]), ""),
        (try? NSRegularExpression(pattern: #"(?<![a-z0-9])N\s*=\s*\d+\b"#, options: [.caseInsensitive]), ""),
        (try? NSRegularExpression(pattern: #"(?<![a-z0-9])arm[1-9](?:\s*(?:\.\.|…|-|~|至)\s*(?:arm)?[1-9])?(?![a-z0-9])"#, options: [.caseInsensitive]), ""),
        (try? NSRegularExpression(pattern: #"(?<![a-z0-9])[PR]\d+\s*/\s*[PR]\d+(?![a-z0-9])"#, options: [.caseInsensitive]), ""),
        (try? NSRegularExpression(pattern: #"(?<![a-z0-9])(?:wave\d+[\w-]*|t\d+|R\d+|M\d+|P\d+|done/PASS|PASS|NEEDS_FIX|rc=\d+|JSONL?)(?![a-z0-9])"#, options: [.caseInsensitive]), ""),
        (try? NSRegularExpression(pattern: #"\b[a-z][a-z0-9]*_[a-z0-9_]+\b"#), ""),
        (try? NSRegularExpression(pattern: #"[①②③④⑤]"#), ""),
        (try? NSRegularExpression(pattern: #"\s*->\s*"#), "，"),
        (try? NSRegularExpression(pattern: #"\s+\+\s+"#), "、"),
        (try? NSRegularExpression(pattern: #"[（(]\s*[）)]"#), ""),
        (try? NSRegularExpression(pattern: #"。+\s*[；;]+"#), "；"),
        (try? NSRegularExpression(pattern: #"([：:；;，,、])\s*([：:；;，,、])+"#), "$1"),
        (try? NSRegularExpression(pattern: #"[（(]\s*[：:；;，,、]\s*"#), "（"),
        (try? NSRegularExpression(pattern: #"\s*[：:；;，,、]\s*[）)]"#), "）"),
    ]

    static func countdownChinese(to timestamp: TimeInterval?, now: TimeInterval = Date().timeIntervalSince1970) -> String? {
        guard let timestamp, timestamp.isFinite else { return nil }
        let remaining = timestamp - now
        guard remaining > 0 else { return L("已重置", "Reset") }
        guard remaining >= 60 else { return L("不足 1 分钟", "<1m") }
        let totalMin = Int(remaining / 60)
        if totalMin < 60 {
            return L("\(totalMin) 分钟", "\(totalMin)m")
        }
        if totalMin < 1440 {
            let h = totalMin / 60
            let m = totalMin % 60
            return m == 0 ? L("\(h) 小时", "\(h)h") : L("\(h) 小时 \(m) 分钟", "\(h)h \(m)m")
        }
        let d = totalMin / 1440
        let h = (totalMin % 1440) / 60
        return h == 0 ? L("\(d) 天", "\(d)d") : L("\(d) 天 \(h) 小时", "\(d)d \(h)h")
    }

    static func elapsedChinese(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.isFinite ? seconds : 0))
        if s < 60 { return L("刚刚", "just now") }
        if s < 3600 { return L("\(s / 60) 分钟", "\(s / 60)m") }
        if s < 86400 {
            let h = s / 3600
            let m = (s % 3600) / 60
            return m == 0 ? L("\(h) 小时", "\(h)h") : L("\(h) 小时 \(m) 分", "\(h)h \(m)m")
        }
        let d = s / 86400
        let h = (s % 86400) / 3600
        return h == 0 ? L("\(d) 天", "\(d)d") : L("\(d) 天 \(h) 小时", "\(d)d \(h)h")
    }

    static func poolDisplayName(_ pool: NotchPoolQuota) -> String {
        switch pool.shortName {
        case "Agy·3P": return L("Antigravity 三方", "Antigravity 3P")
        case "Gemini": return "Antigravity Gemini"
        case "Claude VM": return L("Claude 共享池", "Claude Shared")
        case "DS·Go": return "OpenDesign"
        default: return pool.shortName
        }
    }

    static func sanitize(_ raw: String, maxLen: Int = 360) -> String {
        var s = raw
        if let r = mdLinkRegex {
            s = r.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..<s.endIndex, in: s), withTemplate: "$1")
        }
        s = s.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
        for regex in [verdictRegex, absPathRegex, subagentHashParenRegex, internalTagRegex, hexHashRegex, emptyParensRegex] {
            if let r = regex {
                s = r.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..<s.endIndex, in: s), withTemplate: " ")
            }
        }
        if let r = trailingCommaParenRegex {
            s = r.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..<s.endIndex, in: s), withTemplate: "$1")
        }
        s = s.replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ·:：;；"))
        guard s.count > maxLen else { return s }
        return String(s.prefix(maxLen)) + "…"
    }

    static func plainOwnerText(_ raw: String, maxLen: Int = 115) -> String {
        var s = sanitize(raw, maxLen: 600)
        for item in ownerReplacements {
            if let r = item.regex {
                s = r.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..<s.endIndex, in: s), withTemplate: item.template)
            }
        }
        s = s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .replacingOccurrences(of: "（ ", with: "（")
            .replacingOccurrences(of: " ）", with: "）")
            .replacingOccurrences(of: "（）", with: "")
            .replacingOccurrences(of: "()", with: "")
            .replacingOccurrences(of: "、）", with: "）")
            .replacingOccurrences(of: "（、", with: "（")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ·:：;；,，、→"))
        guard s.count > maxLen else { return s }
        let prefix = String(s.prefix(maxLen))
        if let cut = prefix.lastIndex(where: { $0 == "。" || $0 == "；" }), prefix.distance(from: prefix.startIndex, to: cut) >= 24 {
            return String(prefix[...cut])
        }
        return prefix.trimmingCharacters(in: CharacterSet(charactersIn: " ·:：;；,，、")) + "…"
    }

    static func plainProjectSummary(
        now: String?,
        result: String?,
        fallback: String = "",
        maxLen: Int = 110
    ) -> String {
        func condense(_ raw: String?, clauseCap: Int, maxClauses: Int) -> String {
            guard let raw else { return "" }
            let clean = plainOwnerText(raw, maxLen: 260)
            guard !clean.isEmpty else { return "" }
            var seen = Set<String>()
            var kept: [String] = []
            for part in clean.split(whereSeparator: { $0 == "；" || $0 == ";" || $0 == "。" }) {
                let s = String(part).trimmingCharacters(in: CharacterSet(charactersIn: " ·:：;；,，、→"))
                guard !s.isEmpty else { continue }
                var pieces: [String] = []
                var pieceSeen = Set<String>()
                for item in s.split(separator: "、") {
                    let p = String(item).trimmingCharacters(in: CharacterSet(charactersIn: " ·:：;；,，、"))
                    guard !p.isEmpty, !pieceSeen.contains(p) else { continue }
                    pieceSeen.insert(p)
                    pieces.append(p)
                }
                let joined = pieces.joined(separator: "、")
                guard !joined.isEmpty, !seen.contains(joined) else { continue }
                seen.insert(joined)
                kept.append(joined)
                if kept.count >= maxClauses { break }
            }
            let condensed = kept
            let out = condensed.joined(separator: "；")
            guard out.count > clauseCap else { return out }
            let prefix = String(out.prefix(clauseCap))
            if let cut = prefix.lastIndex(where: { $0 == "；" || $0 == "，" }), prefix.distance(from: prefix.startIndex, to: cut) >= 16 {
                return String(prefix[..<cut]).trimmingCharacters(in: CharacterSet(charactersIn: " ·:：;；,，、"))
            }
            return prefix.trimmingCharacters(in: CharacterSet(charactersIn: " ·:：;；,，、")) + "…"
        }

        let doing = condense(now, clauseCap: result?.isEmpty == false ? 76 : maxLen, maxClauses: 2)
        let outcome = condense(result, clauseCap: 38, maxClauses: 1)
        if !doing.isEmpty && !outcome.isEmpty && !doing.contains(outcome) {
            let combined = "\(doing)；最新结果：\(outcome)"
            if combined.count <= maxLen { return combined }
            let roomForOutcome = max(20, maxLen - doing.count - 6)
            if roomForOutcome >= 20 {
                let shortOutcome = outcome.count > roomForOutcome ? String(outcome.prefix(roomForOutcome - 1)) + "…" : outcome
                return "\(doing)；\(shortOutcome)"
            }
            return String(combined.prefix(maxLen - 1)) + "…"
        }
        if !doing.isEmpty { return doing }
        if !outcome.isEmpty { return outcome }
        return plainOwnerText(fallback, maxLen: maxLen)
    }

    static func shortProjectTag(_ raw: String, maxLen: Int = 8) -> String {
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty { return L("项目", "Item") }
        if clean.count <= maxLen { return clean }
        return String(clean.prefix(maxLen))
    }

    static func shortCriticalCapsulePhrase(for issue: NotchIssue) -> String {
        let phrase: String
        if issue.id.hasPrefix("quota-empty:") {
            let p = issue.projectOrSource
            if p.contains("三方") || p.contains("3P") {
                phrase = L("三方额度用完", "3P Quota 0%")
            } else if p.contains("Gemini") {
                phrase = L("Gemini用完", "Gemini 0%")
            } else if p.contains("Claude") {
                phrase = L("Claude用完", "Claude 0%")
            } else if p.contains("Codex") {
                phrase = L("Codex用完", "Codex 0%")
            } else {
                phrase = String(p.prefix(6)) + L("额度用完", " 0%")
            }
        } else {
            let tag = shortProjectTag(issue.projectOrSource, maxLen: 8)
            if issue.isDecision {
                phrase = L("\(tag)等你定", "\(tag) needed")
            } else if issue.categoryLabel.contains("失败") || issue.title.contains("失败") || issue.pillHeadline.contains("出错") {
                phrase = L("\(tag)出错", "\(tag) fail")
            } else {
                phrase = L("\(tag)卡住", "\(tag) stuck")
            }
        }
        return phrase.count > 11 ? String(phrase.prefix(11)) : phrase
    }

    static func plainRunningTaskTitle(_ task: MonitoredTask) -> (label: String, detail: String) {
        let lowerTitle = task.title.lowercased()
        let lowerCmd = (task.commandPreview ?? "").lowercased()
        let lowerPhase = task.phaseText.lowercased()
        let combined = "\(lowerTitle) \(lowerCmd) \(lowerPhase)"

        let label: String = {
            switch task.source {
            case .agyRound:
                return L("自动推进主控", "Round supervisor")
            case .swarm:
                return L("多代理协作任务", "Swarm run")
            case .agyJob:
                if combined.contains("colab") {
                    return L("Colab 云端实验", "Colab run")
                }
                if combined.contains("finetune") || combined.contains("train") || combined.contains("micro_ft")
                    || combined.contains("-bg") || combined.contains("1.5b") || combined.contains("15b") {
                    return L("模型训练与微调实验", "Model training run")
                }
                if combined.contains("eval") || combined.contains("bench") || combined.contains("sweep") {
                    return L("批量评测任务", "Evaluation sweep")
                }
                return L("后台实验任务", "Background job")
            case .wslAgent, .wslSched:
                if combined.contains("gem5") || combined.contains("sim") || combined.contains("rtl") {
                    return L("WSL 仿真任务", "WSL simulation")
                }
                if combined.contains("pytest") || combined.contains("test") {
                    return L("WSL 测试任务", "WSL test run")
                }
                return L("WSL 后台任务", "WSL background task")
            case .agentReport:
                let cleanLane = plainOwnerText(task.title, maxLen: 24)
                return cleanLane.isEmpty ? L("后台推进任务", "Background lane") : cleanLane
            case .orcaAgent, .orcaWorker:
                let split = ProjectRegistry.parseSplitLabel(task.title)
                let rawLabel = (split.right?.isEmpty == false ? split.right! : task.title).trimmingCharacters(in: .whitespacesAndNewlines)
                let low = rawLabel.lowercased()
                let genericTokens: Set<String> = ["", "agy", "claude", "codex", "agent", "worker", "zsh", "-zsh", "bash", "-bash", "sh", "-sh", "terminal", "主会话", "会话"]
                let isOpaqueID = low.hasPrefix("task_") || low.hasPrefix("ctx_") || low.hasPrefix("structworker_") || low.hasPrefix("w_") || low.hasPrefix("disp_")
                let projKey = OrcaMonitor.canonicalProjectKey(task.project)
                let labelKey = OrcaMonitor.canonicalProjectKey(rawLabel)
                if !genericTokens.contains(low),
                   !isOpaqueID,
                   !OrcaMonitor.isRawUserQuestion(rawLabel),
                   labelKey != projKey {
                    let clean = plainOwnerText(rawLabel, maxLen: 18)
                    if !clean.isEmpty && clean != task.project {
                        return clean
                    }
                }
                return L("交互会话", "Agent session")
            }
        }()

        let rawPhase = task.phaseText.lowercased().contains("orchestration message")
            ? L("正在处理协同消息", "Handling orchestration message")
            : task.phaseText
        let cleanedPhase = plainOwnerText(rawPhase, maxLen: 90)
        let cleanedTitle = plainOwnerText(task.title, maxLen: 90)
        let detail: String = {
            if !cleanedPhase.isEmpty && cleanedPhase != label && cleanedPhase != task.project {
                return cleanedPhase
            }
            if !cleanedTitle.isEmpty && cleanedTitle != label && cleanedTitle != task.project {
                if (task.source == .orcaAgent || task.source == .orcaWorker) && OrcaMonitor.isRawUserQuestion(cleanedTitle) {
                    return L("正在推进当前会话任务", "Working on active session")
                }
                return cleanedTitle
            }
            return task.host == .mac ? L("本机正在执行", "Running on Mac") : L("WSL 正在执行", "Running on WSL")
        }()
        return (label, detail)
    }
}

enum NotchIssueSeverity: Int, Comparable {
    case critical = 0
    case warning = 1
    static func < (lhs: NotchIssueSeverity, rhs: NotchIssueSeverity) -> Bool { lhs.rawValue < rhs.rawValue }
}

enum NotchIssueAction: Equatable {
    case focusBotAlert(OrcaPendingItem)
    case focusOrcaPending(OrcaPendingItem)
    case focusTask(MonitoredTask)
    case openMainlineProject(String)
    case openTab(NotchHubTab)
    case openDashboardDetail(String)
}

struct NotchIssueGroup: Equatable {
    var active: [NotchIssue] = []
    var decisions: [NotchIssue] = []
    var problems: [NotchIssue] = []
    var acknowledged: [NotchIssue] = []
    var paused: [NotchIssue] = []
    var expired: [NotchIssue] = []
}

struct NotchIssue: Identifiable, Equatable {
    var id: String
    var severity: NotchIssueSeverity
    var priorityRank: Int = 0
    var isDecision: Bool = false
    var categoryLabel: String
    var projectOrSource: String
    var pillHeadline: String
    var title: String
    var detail: String
    var sinceAt: TimeInterval?
    var timeNote: String? = nil
    var actionLabel: String
    var action: NotchIssueAction
    var docPath: String? = nil
    var botAlertItem: OrcaPendingItem? = nil
    var orcaPendingItem: OrcaPendingItem? = nil
    var options: [String] = []
    var dismissUntil: TimeInterval? = nil

    private static func isInternalToolBug(kind: String, options: [String], text: String) -> Bool {
        let lowerKind = kind.lowercased()
        if lowerKind == "discuss" || lowerKind == "decision" || !options.isEmpty { return false }
        let needles = ["自锁", "信号锁", "文件锁", "重入", "退出时序", "退出码", "traceback", "hook", "在修", "修复中", "needs_fix", "rework"]
        let lower = text.lowercased()
        return needles.contains { lower.contains($0) }
    }

    private static func plainToolBugCopy(project: String, raw: String) -> (pill: String, title: String, detail: String) {
        let low = raw.lowercased()
        if low.contains("锁死") || low.contains("自锁") || low.contains("信号锁") || low.contains("文件锁") {
            return (
                L("\(project) 检查任务遇到工具锁冲突", "\(project) check hit an internal lock conflict"),
                L("\(project) 检查任务卡住（工具内部锁冲突，正在修）", "\(project) check stalled on an internal lock conflict"),
                L("原因：程序退出时触发了信号锁冲突导致未能释放状态，已在自动处理，不需要你手动介入。", "An internal exit-hook lock conflict stalled cleanup; it is being fixed automatically.")
            )
        }
        let cleaned = NotchPlainText.plainOwnerText(raw, maxLen: 140)
        return (
            L("\(project) 后台工具有报错提醒", "\(project) background tool notice"),
            L("\(project) 后台任务遇到工具问题（自动处理中）", "\(project) background task hit a tool issue"),
            cleaned.isEmpty ? L("后台脚本运行异常，正在自动排查处理。", "Background script hit an internal error and is recovering.") : cleaned
        )
    }

    /// Project-level fold of a stale `blocked` bot alert after the project moved on to a different lane
    /// (different `dedup_key` / `jobStem`, so the same-stem rule cannot catch it).
    ///
    /// Folds only when ALL hold:
    /// - the alert has a real `created_at` (> 0);
    /// - the project's newest `vibe-report project` summary (hud-projects.json) says `active` with an empty
    ///   `blocker` — a `blocked` / `waiting` / `paused` / `idle` summary, or no summary at all, never folds;
    /// - some progress evidence for the same canonical project key is STRICTLY newer than the alert:
    ///   that summary's own reported `updated_at`, a running lane status's reported `updated_at`
    ///   (hud-status.json), or a running task's `startedAt`.
    /// Fallback timestamps (missing `updated_at` → parse time) are ignored, and equal timestamps keep the alert.
    /// Owner-paused projects are handled earlier (folded under 「已暂停」) and never reach this check; decision /
    /// options alerts are excluded by the caller.
    static func projectProgressSupersedesBlocked(projectKey pKey: String, alertCreatedAt: TimeInterval, orca: OrcaSnapshot) -> Bool {
        guard !pKey.isEmpty, alertCreatedAt.isFinite, alertCreatedAt > 0 else { return false }
        let summaries = orca.agentProjects.filter { OrcaMonitor.canonicalProjectKey($0.project) == pKey }
        guard let summary = summaries.max(by: { $0.updatedAt < $1.updatedAt }),
              summary.statusKind.lowercased() == "active",
              summary.status == .running,
              summary.blocker.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if summary.updatedAtReported && summary.updatedAt > alertCreatedAt { return true }
        if orca.agentStatuses.contains(where: { st in
            st.state == .running && st.updatedAtReported && st.updatedAt > alertCreatedAt
                && OrcaMonitor.canonicalProjectKey(st.project) == pKey
        }) { return true }
        return orca.tasks.contains { t in
            guard t.status == .running, let started = t.startedAt, started > alertCreatedAt else { return false }
            return OrcaMonitor.canonicalProjectKey(t.project) == pKey
        }
    }

    static func collect(
        orca: OrcaSnapshot,
        quota: NotchQuotaSummary,
        mainline: MBRoot?,
        health: NerfReport,
        unconfirmedLogins: [AccountPresence],
        pausedProjects: [String: String] = [:],
        dismissedIDs: Set<String> = [],
        now: TimeInterval
    ) -> [NotchIssue] {
        collectGrouped(
            orca: orca,
            quota: quota,
            mainline: mainline,
            health: health,
            unconfirmedLogins: unconfirmedLogins,
            pausedProjects: pausedProjects,
            dismissedIDs: dismissedIDs,
            now: now
        ).active
    }

    static func collectGrouped(
        orca: OrcaSnapshot,
        quota: NotchQuotaSummary,
        mainline: MBRoot?,
        health: NerfReport,
        unconfirmedLogins: [AccountPresence],
        pausedProjects: [String: String] = [:],
        dismissedIDs: Set<String> = [],
        now: TimeInterval
    ) -> NotchIssueGroup {
        var out: [NotchIssue] = []
        var pausedOut: [NotchIssue] = []
        var expiredOut: [NotchIssue] = []
        var coveredUrgentProjects = Set<String>()
        var coveredDecisionProjects = Set<String>()
        let decisionMaxAge: TimeInterval = 48 * 3600

        func durSuffix(_ ts: TimeInterval?) -> String {
            guard let ts, ts > 0, now - ts >= 60 else { return "" }
            return " " + NotchPlainText.elapsedChinese(now - ts)
        }

        // 1) Urgent bot alerts
        for item in orca.urgentBotAlerts {
            guard let info = item.botAlert else { continue }
            let proj = OrcaMonitor.canonicalProjectName(info.project ?? item.title)
            let pKey = OrcaMonitor.canonicalProjectKey(proj)
            let isDecision = ["discuss", "decision"].contains(info.kind.lowercased()) || !info.options.isEmpty
            let dur = durSuffix(info.createdAt)
            if pausedProjects[pKey] != nil {
                pausedOut.append(NotchIssue(
                    id: item.id,
                    severity: .warning,
                    priorityRank: 7,
                    isDecision: isDecision,
                    categoryLabel: L("已暂停", "Paused"),
                    projectOrSource: proj.isEmpty ? info.sourceLabel : proj,
                    pillHeadline: L("\(proj) 已暂停", "\(proj) paused"),
                    title: L("\(proj) 已按主人决定暂停（暂停前的旧提醒）", "\(proj) paused by owner"),
                    detail: L("该项目已暂停推进，暂停前的待处理提醒已折叠。", "This project is paused by the owner; prior alert is folded."),
                    sinceAt: info.createdAt,
                    timeNote: L("已暂停推进", "Paused"),
                    actionLabel: L("查看项目", "View Project"),
                    action: .openTab(.projects),
                    botAlertItem: item
                ))
                continue
            }
            let lowerKind = info.kind.lowercased()
            if !isDecision && info.options.isEmpty && (lowerKind == "blocked" || lowerKind == "error") {
                let alertStem = OrcaMonitor.jobStem(info.dedupKey).lowercased()
                if !alertStem.isEmpty && orca.tasks.contains(where: { t in
                    t.status == .running
                        && OrcaMonitor.canonicalProjectKey(t.project) == pKey
                        && (t.startedAt ?? 0) > info.createdAt
                        && OrcaMonitor.jobStem(t.title).lowercased() == alertStem
                }) {
                    continue
                }
            }
            if !isDecision && info.options.isEmpty && lowerKind == "blocked"
                && projectProgressSupersedesBlocked(projectKey: pKey, alertCreatedAt: info.createdAt, orca: orca) {
                continue
            }
            if !pKey.isEmpty { coveredUrgentProjects.insert(pKey) }
            let combined = item.title + " " + item.preview
            if isInternalToolBug(kind: info.kind, options: info.options, text: combined) {
                let bugCopy = plainToolBugCopy(project: proj.isEmpty ? info.sourceLabel : proj, raw: combined)
                out.append(NotchIssue(
                    id: item.id,
                    severity: .warning,
                    priorityRank: 4,
                    isDecision: false,
                    categoryLabel: L("提醒", "Notice"),
                    projectOrSource: proj.isEmpty ? info.sourceLabel : proj,
                    pillHeadline: bugCopy.pill,
                    title: bugCopy.title,
                    detail: bugCopy.detail,
                    sinceAt: info.createdAt,
                    actionLabel: L("打开会话", "Open"),
                    action: .focusBotAlert(item),
                    docPath: info.filePath,
                    botAlertItem: item
                ))
                continue
            }
            let headline = isDecision
                ? L("\(proj) 等你拍板\(dur)", "\(proj) needs decision\(dur)")
                : L("\(proj) 卡住\(dur)", "\(proj) blocked\(dur)")
            let cleanTitle = NotchPlainText.plainOwnerText(item.title, maxLen: 110)
            let cleanDetail = NotchPlainText.plainOwnerText(item.preview, maxLen: 200)
            let issue = NotchIssue(
                id: item.id,
                severity: .critical,
                priorityRank: isDecision ? 0 : 1,
                isDecision: isDecision,
                categoryLabel: isDecision ? L("需拍板", "Decision") : L("卡住", "Blocked"),
                projectOrSource: proj.isEmpty ? info.sourceLabel : proj,
                pillHeadline: headline,
                title: cleanTitle.isEmpty ? headline : cleanTitle,
                detail: cleanDetail,
                sinceAt: info.createdAt,
                actionLabel: isDecision ? L("去讨论", "Discuss") : L("打开会话", "Open"),
                action: .focusBotAlert(item),
                docPath: info.filePath,
                botAlertItem: item,
                options: info.options
            )
            if isDecision && info.createdAt > 0 && (now - info.createdAt > decisionMaxAge) {
                expiredOut.append(issue)
                continue
            }
            if isDecision && !pKey.isEmpty { coveredDecisionProjects.insert(pKey) }
            out.append(issue)
        }

        // 2) Orca approvals & inbox questions
        for item in orca.orcaUrgentPending {
            let subLast = item.subtitle.split(separator: "·").last.map { String($0).trimmingCharacters(in: .whitespaces) }
            let rawProj = (subLast?.isEmpty == false ? subLast! : item.title)
            let proj = OrcaMonitor.canonicalProjectName(rawProj)
            let pKey = OrcaMonitor.canonicalProjectKey(proj)
            if OrcaMonitor.isResidentBotProject(proj) { continue }
            if pausedProjects[pKey] != nil {
                pausedOut.append(NotchIssue(
                    id: item.id,
                    severity: .warning,
                    priorityRank: 7,
                    isDecision: true,
                    categoryLabel: L("已暂停", "Paused"),
                    projectOrSource: proj.isEmpty ? "Orca" : proj,
                    pillHeadline: L("\(proj) 已暂停", "\(proj) paused"),
                    title: L("\(proj) 已按主人决定暂停（暂停前的旧待办）", "\(proj) paused by owner"),
                    detail: NotchPlainText.plainOwnerText(item.preview, maxLen: 160),
                    sinceAt: item.updatedAt,
                    timeNote: L("已暂停（主人决定）", "Paused (owner)"),
                    actionLabel: L("查看项目", "View Project"),
                    action: .openTab(.projects),
                    orcaPendingItem: item
                ))
                continue
            }
            let dur = durSuffix(item.updatedAt)
            let headline = L("\(proj) 等你确认\(dur)", "\(proj) to confirm\(dur)")
            let issue = NotchIssue(
                id: item.id,
                severity: .critical,
                priorityRank: 0,
                isDecision: true,
                categoryLabel: item.kind == .approval ? L("待批准", "Approval") : L("待回复", "Inbox"),
                projectOrSource: proj.isEmpty ? "Orca" : proj,
                pillHeadline: headline,
                title: NotchPlainText.plainOwnerText(item.title, maxLen: 120),
                detail: NotchPlainText.plainOwnerText(item.preview, maxLen: 240),
                sinceAt: item.updatedAt,
                actionLabel: L("打开会话", "Open"),
                action: .focusOrcaPending(item),
                orcaPendingItem: item
            )
            if item.updatedAt > 0 && (now - item.updatedAt > decisionMaxAge) {
                expiredOut.append(issue)
                continue
            }
            if !pKey.isEmpty {
                coveredUrgentProjects.insert(pKey)
                coveredDecisionProjects.insert(pKey)
            }
            out.append(issue)
        }

        // 3) Mainline anchor owner decisions (respecting owner-paused projects in hold.json & 48h expiry)
        for p in mainline?.projects ?? [] where p.statusKind == "owner" {
            let pKey = OrcaMonitor.canonicalProjectKey(p.name)
            if coveredDecisionProjects.contains(pKey) { continue }
            guard let rawOwner = p.shell?.board?.owner?.trimmingCharacters(in: .whitespacesAndNewlines), !rawOwner.isEmpty else { continue }
            let proj = OrcaMonitor.canonicalProjectName(p.name)
            let since = p.shell?.pendingSince ?? p.shell?.board?.progressAt
            if let pauseReason = pausedProjects[pKey] {
                pausedOut.append(NotchIssue(
                    id: "mainline-owner:\(pKey)",
                    severity: .warning,
                    priorityRank: 7,
                    isDecision: true,
                    categoryLabel: L("已暂停", "Paused"),
                    projectOrSource: proj,
                    pillHeadline: L("\(proj) 已暂停", "\(proj) paused"),
                    title: L("\(proj) 已按主人决定暂停（暂停前旧待拍板）", "\(proj) paused by owner"),
                    detail: L("已按主人决定暂停推进：", "Paused by owner: ") + NotchPlainText.plainOwnerText(pauseReason, maxLen: 140),
                    sinceAt: since,
                    timeNote: L("已暂停（主人决定）", "Paused (owner)"),
                    actionLabel: L("查看项目", "View Project"),
                    action: .openMainlineProject(p.key)
                ))
                continue
            }
            let dur = durSuffix(since)
            let headline = L("\(proj) 等你拍板\(dur)", "\(proj) needs decision\(dur)")
            let issue = NotchIssue(
                id: "mainline-owner:\(pKey)",
                severity: .critical,
                priorityRank: 0,
                isDecision: true,
                categoryLabel: L("需拍板", "Decision"),
                projectOrSource: proj,
                pillHeadline: headline,
                title: L("\(proj) 有事项等你拍板", "\(proj) awaits your decision"),
                detail: NotchPlainText.plainOwnerText(rawOwner, maxLen: 220),
                sinceAt: since,
                actionLabel: L("查看项目", "View Project"),
                action: .openMainlineProject(p.key)
            )
            if let since, since > 0, (now - since > decisionMaxAge) {
                expiredOut.append(issue)
                continue
            }
            out.append(issue)
        }

        // 4) Quota exhausted (0%) -> critical; quota tight (1...15%) -> warning
        for pool in quota.pools {
            let name = NotchPlainText.poolDisplayName(pool)
            let checkWindow: (pct: Int, label: String, idSuffix: String)? = {
                if let r7 = pool.remaining7d {
                    if r7 != 0, let r5 = pool.remaining5h, r5 == 0 {
                        return (0, L("5 小时额度", "5h quota"), "5h")
                    }
                    return (r7, L("周额度", "7d quota"), "7d")
                }
                if let r5 = pool.remaining5h {
                    return (r5, L("5 小时额度", "5h quota"), "5h")
                }
                return nil
            }()
            guard let win = checkWindow else { continue }
            let winResetAt: TimeInterval? = (win.idSuffix == "7d") ? (pool.resetAt7d ?? pool.resetAt5h) : (pool.resetAt5h ?? pool.resetAt7d)
            let cycleDismissUntil = winResetAt.map { $0 + 120 }
            if win.pct == 0 {
                let resetMsg = pool.resetText.isEmpty
                    ? L("当前已无可用额度，请先改用其他可用模型池。", "Quota exhausted; switch to another pool.")
                    : L("当前已无可用额度，预计 \(pool.resetText) 后重置。", "Exhausted; resets in \(pool.resetText).")
                out.append(NotchIssue(
                    id: "quota-empty:\(pool.id):\(win.idSuffix)",
                    severity: .critical,
                    priorityRank: 2,
                    categoryLabel: L("额度用完", "Exhausted"),
                    projectOrSource: name,
                    pillHeadline: L("\(name)\(win.label)用完", "\(name) \(win.label) empty"),
                    title: L("\(name)\(win.label)已用完（剩余 0%）", "\(name) \(win.label) exhausted (0% left)"),
                    detail: resetMsg,
                    sinceAt: pool.capturedAt,
                    timeNote: pool.resetText.isEmpty ? nil : L("\(pool.resetText) 后重置", "Resets in \(pool.resetText)"),
                    actionLabel: L("查看额度", "View Quotas"),
                    action: .openTab(.quotas),
                    dismissUntil: cycleDismissUntil
                ))
            } else if win.pct <= 15 {
                let resetMsg = pool.resetText.isEmpty
                    ? L("余量偏低，建议留意切换模型池。", "Low remaining quota; consider switching pools.")
                    : L("余量偏低，预计 \(pool.resetText) 后重置。", "Low remaining quota; resets in \(pool.resetText).")
                out.append(NotchIssue(
                    id: "quota-low:\(pool.id):\(win.idSuffix)",
                    severity: .warning,
                    priorityRank: 3,
                    categoryLabel: L("额度紧张", "Low Quota"),
                    projectOrSource: name,
                    pillHeadline: L("\(name)\(win.label)仅剩 \(win.pct)%", "\(name) \(win.label) \(win.pct)% left"),
                    title: L("\(name)\(win.label)仅剩 \(win.pct)%", "\(name) \(win.label) only \(win.pct)% left"),
                    detail: resetMsg,
                    sinceAt: pool.capturedAt,
                    timeNote: pool.resetText.isEmpty ? nil : L("\(pool.resetText) 后重置", "Resets in \(pool.resetText)"),
                    actionLabel: L("查看额度", "View Quotas"),
                    action: .openTab(.quotas),
                    dismissUntil: cycleDismissUntil
                ))
            }
        }

        // 5) Active blocked / failed tasks
        for task in orca.tasks where task.status == .blocked || task.status == .failed {
            let proj = OrcaMonitor.canonicalProjectName(task.project)
            let pKey = OrcaMonitor.canonicalProjectKey(proj)
            if coveredUrgentProjects.contains(pKey) { continue }
            let since = task.lastActivityAt ?? task.startedAt
            let rawText = task.phaseText.isEmpty ? task.title : task.phaseText
            if pausedProjects[pKey] != nil {
                pausedOut.append(NotchIssue(
                    id: "task:\(task.id)",
                    severity: .warning,
                    priorityRank: 7,
                    categoryLabel: L("已暂停", "Paused"),
                    projectOrSource: proj.isEmpty ? task.hostLabel : proj,
                    pillHeadline: L("\(proj) 已暂停", "\(proj) paused"),
                    title: L("\(proj) 已按主人决定暂停", "\(proj) paused by owner"),
                    detail: L("该项目已暂停推进，相关旧状态已折叠。", "This project is paused; old task status is folded."),
                    sinceAt: since,
                    timeNote: L("已暂停推进", "Paused"),
                    actionLabel: L("查看项目", "View Project"),
                    action: .openTab(.projects)
                ))
                continue
            }
            if isInternalToolBug(kind: "blocked", options: [], text: task.title + " " + rawText) {
                let bugCopy = plainToolBugCopy(project: proj.isEmpty ? task.hostLabel : proj, raw: task.title + " " + rawText)
                out.append(NotchIssue(
                    id: "task:\(task.id)",
                    severity: .warning,
                    priorityRank: 4,
                    categoryLabel: L("提醒", "Notice"),
                    projectOrSource: proj.isEmpty ? task.hostLabel : proj,
                    pillHeadline: bugCopy.pill,
                    title: bugCopy.title,
                    detail: bugCopy.detail,
                    sinceAt: since,
                    actionLabel: L("打开终端", "Open Terminal"),
                    action: .focusTask(task)
                ))
                continue
            }
            let dur = durSuffix(since)
            let isFail = task.status == .failed
            let headline = isFail ? L("\(proj) 出错\(dur)", "\(proj) failed\(dur)") : L("\(proj) 卡住\(dur)", "\(proj) blocked\(dur)")
            let detail = NotchPlainText.plainOwnerText(rawText, maxLen: 200)
            out.append(NotchIssue(
                id: "task:\(task.id)",
                severity: .critical,
                priorityRank: 1,
                categoryLabel: isFail ? L("运行失败", "Failed") : L("任务卡住", "Blocked"),
                projectOrSource: proj.isEmpty ? task.hostLabel : proj,
                pillHeadline: headline,
                title: NotchPlainText.plainOwnerText(task.title.isEmpty ? headline : task.title, maxLen: 110),
                detail: detail,
                sinceAt: since,
                actionLabel: L("打开终端", "Open Terminal"),
                action: .focusTask(task)
            ))
        }

        // 6) Model health check (.watch or .alert)
        if health.status >= .watch {
            let latestTs = health.findings.map(\.timestamp).max() ?? (health.capturedAt > 0 ? health.capturedAt : nil)
            let topFindings = health.findings
                .filter { $0.severity >= .soft }
                .sorted { a, b in
                    if a.severity != b.severity { return a.severity > b.severity }
                    return a.timestamp > b.timestamp
                }
                .prefix(2)
            let findingSummary = topFindings.map { f in
                let d = NotchPlainText.sanitize(f.detail, maxLen: 80)
                let t = NotchPlainText.sanitize(f.title, maxLen: 80)
                return d.isEmpty ? "\(f.source)：\(t)" : "\(f.source)：\(t)（\(d)）"
            }.joined(separator: "；")
            let isAlert = health.status == .alert
            let headline = isAlert ? L("模型检查发现异常", "Model check alert") : L("模型检查有提醒", "Model checks need attention")
            let titleText = NotchPlainText.sanitize(health.headline, maxLen: 140)
            let stableFindingTs = Int(health.findings.map(\.timestamp).max() ?? 0)
            out.append(NotchIssue(
                id: "health:\(health.status.rawValue):\(stableFindingTs)",
                severity: .warning,
                priorityRank: 4,
                categoryLabel: isAlert ? L("模型异常", "Model Alert") : L("模型提醒", "Model Check"),
                projectOrSource: L("模型检查", "Model Check"),
                pillHeadline: headline,
                title: titleText.isEmpty ? headline : titleText,
                detail: findingSummary.isEmpty ? L("检测到模型或推理档位波动，点右侧查看完整记录。", "Model or reasoning-tier drift detected; open details to inspect.") : findingSummary,
                sinceAt: latestTs,
                actionLabel: L("查看检查详情", "Open Details"),
                action: .openDashboardDetail(DashboardView.healthPage)
            ))
        }

        // 7) Unconfirmed account logins (grouped into ONE warning)
        if !unconfirmedLogins.isEmpty {
            let count = unconfirmedLogins.count
            let names = Array(Set(unconfirmedLogins.map { login in
                let dev = login.deviceID == "local" ? L("本机", "Local") : RemoteCollector.displayName(for: login.deviceID)
                return "\(login.tool)（\(dev)）"
            })).sorted()
            let sig = names.joined(separator: ",")
            let shown = names.prefix(4).joined(separator: "、")
            let extra = names.count > 4 ? L(" 等 \(names.count) 处", " +\(names.count - 4) more") : ""
            out.append(NotchIssue(
                id: "unconfirmed-logins:\(count):\(sig)",
                severity: .warning,
                priorityRank: 5,
                categoryLabel: L("登录待确认", "Unconfirmed"),
                projectOrSource: L("账号状态", "Accounts"),
                pillHeadline: L("\(count) 个账号登录待确认", "\(count) sign-ins unconfirmed"),
                title: L("有 \(count) 个账号登录状态未确认", "\(count) account sign-ins unconfirmed"),
                detail: L("涉及：\(shown)\(extra)。未确认登录可能影响额度统计。", "Affects: \(shown)\(extra). Unconfirmed sign-ins may affect quota tracking."),
                sinceAt: unconfirmedLogins.map(\.sampledAt).filter { $0 > 0 }.max(),
                actionLabel: L("去核对账号", "Check Accounts"),
                action: .openDashboardDetail(DashboardView.accountsPage)
            ))
        }

        // 8) Collector offline & WSL warnings
        for col in orca.collectors where !col.reachable {
            out.append(NotchIssue(
                id: "collector-offline:\(col.id)",
                severity: .warning,
                priorityRank: 6,
                categoryLabel: L("连接断开", "Offline"),
                projectOrSource: col.label,
                pillHeadline: L("\(col.label) 已离线", "\(col.label) offline"),
                title: L("\(col.label) 无法连接", "\(col.label) unreachable"),
                detail: NotchPlainText.sanitize(col.warning ?? col.detail, maxLen: 260),
                sinceAt: col.updatedAt,
                actionLabel: L("查看项目", "View Projects"),
                action: .openTab(.projects)
            ))
        }
        var seenWSLWarns = Set<String>()
        for w in orca.wslSummary?.warnings ?? [] where !w.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let clean = NotchPlainText.sanitize(w, maxLen: 260)
            guard !clean.isEmpty, seenWSLWarns.insert(clean).inserted else { continue }
            out.append(NotchIssue(
                id: "wsl-warn:\(clean)",
                severity: .warning,
                priorityRank: 6,
                categoryLabel: L("环境提醒", "WSL Notice"),
                projectOrSource: "WSL",
                pillHeadline: L("WSL 有环境提醒", "WSL warning"),
                title: NotchPlainText.sanitize(w, maxLen: 120),
                detail: clean,
                sinceAt: orca.wslSummary?.updatedAt,
                actionLabel: L("查看状态", "View Status"),
                action: .openTab(.quotas)
            ))
        }

        let sortIssues: (NotchIssue, NotchIssue) -> Bool = { a, b in
            if a.severity != b.severity { return a.severity < b.severity }
            if a.priorityRank != b.priorityRank { return a.priorityRank < b.priorityRank }
            let ta = a.sinceAt ?? 0, tb = b.sinceAt ?? 0
            if ta != tb { return ta > tb }
            return a.id < b.id
        }
        let active = out.filter { !dismissedIDs.contains($0.id) }.sorted(by: sortIssues)
        let decisions = active.filter(\.isDecision)
        let problems = active.filter { !$0.isDecision }
        let acknowledged = out.filter { dismissedIDs.contains($0.id) }.sorted(by: sortIssues)
        return NotchIssueGroup(
            active: active,
            decisions: decisions,
            problems: problems,
            acknowledged: acknowledged,
            paused: pausedOut.sorted(by: sortIssues),
            expired: expiredOut.sorted(by: sortIssues)
        )
    }
}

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

enum NotchCapsuleDotLevel: Equatable {
    case green
    case orange
    case red
    case gray
}

struct NotchCapsuleModel: Equatable {
    var dot: NotchCapsuleDotLevel
    var runningCount: Int
    var decisionCount: Int
    var criticalPhrase: String?
    var topCriticalIsDecision: Bool
    var tooltip: String
}

struct NotchCapsuleLayout: Equatable {
    var totalWidth: CGFloat
    var runningRange: ClosedRange<CGFloat>
    var decisionRange: ClosedRange<CGFloat>
    var criticalRange: ClosedRange<CGFloat>?
}

final class NotchHUDState: ObservableObject {
    @Published var orca = OrcaSnapshot()
    @Published var quota = NotchQuotaSummary()
    @Published var issues: [NotchIssue] = []
    @Published var decisions: [NotchIssue] = []
    @Published var problems: [NotchIssue] = []
    @Published var runningTasks: [MonitoredTask] = []
    @Published var acknowledgedIssues: [NotchIssue] = []
    @Published var pausedIssues: [NotchIssue] = []
    @Published var pausedProjects: [String: String] = [:]
    @Published var hasInitialScan: Bool = false
    @Published var mainline: MBRoot? = nil
    @Published var health = NerfReport()
    @Published var unconfirmedLogins: [AccountPresence] = []
    @Published var scanReport = ScanReport()
    @Published var dismissedIssueIDs: Set<String> = []
    @Published var pillAlert: NotchPillAlert? = nil
    @Published var placements: [UInt32: NotchGeometry.Placement] = [:]
    @Published var panelExpandedScreenID: UInt32? = nil
    @Published var visualExpandedScreenID: UInt32? = nil
    @Published var pinnedScreenID: UInt32? = nil
    @Published var hoveredScreenID: UInt32? = nil
    @Published var menuBarAnchorFractionX: CGFloat = 0.5
    @Published var menuBarPillWidth: CGFloat = 186
    @Published var activeTab: NotchHubTab = .projects
    @Published var activeToolSection: NotchToolSection = .health
    @Published var activeReplyOpen: Bool = false
    @Published var showTaskDetails: Bool = false
    @Published var showUnreadDone: Bool = false
    @Published var showAckDecisions: Bool = false
    @Published var showPausedDecisions: Bool = false
    @Published var showAckIssues: Bool = false
    @Published var showPausedIssues: Bool = false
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
    private var pillClockTimer: Timer?
    private var hoverExpandWork: DispatchWorkItem?
    private var hoverLeaveWork: DispatchWorkItem?
    private var hoverCollapseWork: DispatchWorkItem?
    private var panelShrinkWork: DispatchWorkItem?
    private var toastClearWork: DispatchWorkItem?
    private var latestReport = ScanReport()
    private var openDashboardAction: ((String?) -> Void)?
    private var onQuitAction: (() -> Void)?
    private var onCleanOrphansAction: (() -> Void)?
    static let dismissedIssuesDefaultsKey = "vg.notch.dismissedIssues.v1"

    private var onRefreshHealthAction: ((@escaping (NerfReport) -> Void) -> Void)?
    private var dismissedIssueExpiries: [String: TimeInterval] = [:]
    private var started = false

    private override init() { super.init() }

    func start(
        openDashboard: @escaping (String?) -> Void,
        onQuit: @escaping () -> Void = {},
        onCleanOrphans: @escaping () -> Void = {},
        onRefreshHealth: @escaping (@escaping (NerfReport) -> Void) -> Void = { $0(NerfDetector.shared.snapshot()) }
    ) {
        guard !started else { return }
        started = true
        self.openDashboardAction = openDashboard
        self.onQuitAction = onQuit
        self.onCleanOrphansAction = onCleanOrphans
        self.onRefreshHealthAction = onRefreshHealth

        // `io.github.xixilys.vibedeck.openTasks` (distributed notification): open the hub on the 项目 tab of the
        // screen under the pointer. Lets scripts and the owner's bots jump straight to the board without a hotkey.
        let dnc = DistributedNotificationCenter.default()
        distributedObservers.forEach { dnc.removeObserver($0) }
        distributedObservers.removeAll()
        distributedObservers.append(dnc.addObserver(forName: Notification.Name("io.github.xixilys.vibedeck.openTasks"),
                                                    object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.state.activeTab = .projects
            if self.state.visualExpandedScreenID == nil { self.toggleDrawerOnActiveScreen() }
        })
        for (name, tab) in [
            ("io.github.xixilys.vibedeck.openDecisions", NotchHubTab.decisions),
            ("io.github.xixilys.vibedeck.openIssues", NotchHubTab.issues),
            ("io.github.xixilys.vibedeck.openProjects", NotchHubTab.projects),
            ("io.github.xixilys.vibedeck.openQuotas", NotchHubTab.quotas),
            ("io.github.xixilys.vibedeck.openTools", NotchHubTab.tools),
            ("io.github.xixilys.vibedeck.openSettings", NotchHubTab.settings),
        ] {
            distributedObservers.append(dnc.addObserver(forName: Notification.Name(name),
                                                        object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.state.activeTab = tab
                if self.state.visualExpandedScreenID == nil { self.toggleDrawerOnActiveScreen() }
            })
        }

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
                self.rebuildIssues()
                self.rescheduleSnoozeTimer()
                self.reconcileAllPanels()
            }
            .store(in: &cancellables)

        MainlineMonitor.shared.$root
            .receive(on: DispatchQueue.main)
            .sink { [weak self] root in
                guard let self else { return }
                self.state.mainline = root
                self.rebuildIssues()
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

        let startNow = Date().timeIntervalSince1970
        dismissedIssueExpiries = Self.loadDismissedExpiries(now: startNow)
        state.dismissedIssueIDs = Self.activeDismissedIDs(from: dismissedIssueExpiries, now: startNow)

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
                expandedSize: NSSize(width: Self.expandedWidth(fontScale: CGFloat(cfg.fontScale)), height: Self.expandedHeight(for: state, fontScale: CGFloat(cfg.fontScale)))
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
        if let top = state.decisions.first ?? state.problems.first ?? state.issues.first {
            executeIssueAction(top, onScreenID: targetSID)
            return
        }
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
        state.activeTab = Self.defaultTab(decisionsCount: state.decisions.count, problemsCount: state.problems.count)
        if state.visualExpandedScreenID == nil {
            toggleDrawerOnActiveScreen()
        }
    }

    func executeIssueAction(_ issue: NotchIssue, onScreenID: UInt32? = nil) {
        let sid = onScreenID ?? state.visualExpandedScreenID ?? state.hoveredScreenID
        switch issue.action {
        case .focusBotAlert(let item):
            if let hint = OrcaMonitor.shared.focusBotAlert(item), let sid {
                showToast(hint, on: sid)
            }
            collapseDrawer()
        case .focusOrcaPending(let item):
            OrcaMonitor.shared.focusItem(item)
            collapseDrawer()
        case .focusTask(let task):
            OrcaMonitor.shared.focusTask(task)
            collapseDrawer()
        case .openMainlineProject:
            state.activeTab = .projects
            if state.visualExpandedScreenID == nil {
                toggleDrawerOnActiveScreen()
            } else {
                reconcileAllPanels()
            }
        case .openTab(let tab):
            state.activeTab = tab
            if state.visualExpandedScreenID == nil {
                toggleDrawerOnActiveScreen()
            } else {
                reconcileAllPanels()
            }
        case .openDashboardDetail(let page):
            openToolsSection(detailPage: page)
        }
    }

    func openToolsSection(detailPage: String?) {
        let section: NotchToolSection
        if detailPage == DashboardView.accountsPage {
            section = .accounts
        } else if detailPage == "__system" {
            section = .system
        } else if detailPage == "__network" {
            section = .network
        } else {
            section = .health
        }
        state.activeToolSection = section
        state.activeTab = .tools
        if state.visualExpandedScreenID == nil {
            toggleDrawerOnActiveScreen()
        } else {
            reconcileAllPanels()
        }
    }

    static func dismissExpiry(for issue: NotchIssue, now: TimeInterval) -> TimeInterval {
        if let until = issue.dismissUntil, until > now {
            return until
        }
        if issue.id.hasPrefix("quota-empty:") || issue.id.hasPrefix("quota-low:") {
            return now + (issue.id.hasSuffix(":5h") ? 5 * 3600 : 24 * 3600)
        }
        return now + 24 * 3600
    }

    static func activeDismissedIDs(from expiries: [String: TimeInterval], now: TimeInterval) -> Set<String> {
        Set(expiries.filter { $0.value > now }.keys)
    }

    static func loadDismissedExpiries(defaults: UserDefaults = .standard, now: TimeInterval = Date().timeIntervalSince1970) -> [String: TimeInterval] {
        guard let raw = defaults.dictionary(forKey: dismissedIssuesDefaultsKey) else { return [:] }
        var out: [String: TimeInterval] = [:]
        for (k, v) in raw {
            let ts: TimeInterval? = (v as? NSNumber)?.doubleValue ?? (v as? Double)
            if let ts, ts.isFinite, ts > now {
                out[k] = ts
            }
        }
        return out
    }

    static func saveDismissedExpiries(_ expiries: [String: TimeInterval], defaults: UserDefaults = .standard, now: TimeInterval = Date().timeIntervalSince1970) {
        let pruned = expiries.filter { $0.value.isFinite && $0.value > now }
        if pruned.isEmpty {
            defaults.removeObject(forKey: dismissedIssuesDefaultsKey)
        } else {
            defaults.set(pruned, forKey: dismissedIssuesDefaultsKey)
        }
    }

    func dismissLocalIssue(_ issue: NotchIssue) {
        let now = Date().timeIntervalSince1970
        dismissedIssueExpiries[issue.id] = Self.dismissExpiry(for: issue, now: now)
        Self.saveDismissedExpiries(dismissedIssueExpiries, now: now)
        state.dismissedIssueIDs = Self.activeDismissedIDs(from: dismissedIssueExpiries, now: now)
        rebuildIssues(now: now)
        reconcileAllPanels()
    }

    func restoreDismissedIssue(_ issue: NotchIssue) {
        let now = Date().timeIntervalSince1970
        dismissedIssueExpiries.removeValue(forKey: issue.id)
        Self.saveDismissedExpiries(dismissedIssueExpiries, now: now)
        state.dismissedIssueIDs = Self.activeDismissedIDs(from: dismissedIssueExpiries, now: now)
        rebuildIssues(now: now)
        reconcileAllPanels()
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
        pillClockTimer?.invalidate()
        pillClockTimer = nil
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

    func update(report: ScanReport, health: NerfReport = NerfDetector.shared.snapshot()) {
        latestReport = report
        state.hasInitialScan = true
        state.scanReport = report
        let nextVitals = NotchSystemVitals(
            cpuPct: vitalsStore.vitals.cpuPct ?? SystemMonitor.shared.latest.cpu.map { max(0, min(100, Int(round($0 * 100)))) },
            freeMemPct: report.freePercentage,
            diskFreeGB: report.diskFreeGB
        )
        if vitalsStore.vitals != nextVitals {
            vitalsStore.vitals = nextVitals
        }
        if state.health != health {
            state.health = health
        }
        let now = Date().timeIntervalSince1970
        let unconfirmed = AccountPresentation.unconfirmedLogins(from: report.accountPresence, now: now)
        if state.unconfirmedLogins != unconfirmed {
            state.unconfirmedLogins = unconfirmed
        }
        rebuildQuotaSummary()
        rebuildIssues()
        reconcileAllPanels()
    }

    static func liveRunningTasks(from orca: OrcaSnapshot) -> [MonitoredTask] {
        orca.tasks.filter { task in
            guard task.status == .running else { return false }
            let raw = task.project.trimmingCharacters(in: .whitespacesAndNewlines)
            if !raw.isEmpty {
                if OrcaMonitor.isResidentBotProject(raw) { return false }
                let cname = OrcaMonitor.canonicalProjectName(raw)
                if !cname.isEmpty && OrcaMonitor.isResidentBotProject(cname) { return false }
            }
            return true
        }
    }

    static func activeProjectCardCount(for state: NotchHUDState) -> Int {
        var keys = Set<String>()
        for t in state.runningTasks {
            let raw = t.project.trimmingCharacters(in: .whitespaces).isEmpty ? L("未归类任务", "Uncategorized") : t.project
            keys.insert(OrcaMonitor.canonicalProjectKey(raw))
        }
        for t in state.orca.tasks where t.status == .blocked || t.status == .failed {
            if OrcaMonitor.isResidentBotProject(t.project) { continue }
            let raw = t.project.trimmingCharacters(in: .whitespaces).isEmpty ? L("未归类任务", "Uncategorized") : t.project
            keys.insert(OrcaMonitor.canonicalProjectKey(raw))
        }
        for key in state.pausedProjects.keys where !OrcaMonitor.isResidentBotProject(key) {
            keys.insert(key)
        }
        for p in state.orca.agentProjects where p.statusKind == "active" || p.statusKind == "blocked" || p.statusKind == "waiting" {
            let cname = OrcaMonitor.canonicalProjectName(p.project)
            if OrcaMonitor.isResidentBotProject(cname) { continue }
            let key = OrcaMonitor.canonicalProjectKey(cname)
            if !key.isEmpty { keys.insert(key) }
        }
        if keys.isEmpty {
            for p in (state.mainline?.projects ?? []) where p.hasActivity && !OrcaMonitor.isResidentBotProject(p.name) {
                keys.insert(OrcaMonitor.canonicalProjectKey(p.name))
            }
            return min(6, keys.count)
        }
        return keys.count
    }

    static func expandedWidth(fontScale: CGFloat = 1.0) -> CGFloat {
        let clamped = min(1.5, max(0.85, fontScale))
        guard clamped > 1.0 else { return 680 }
        return round(680 * min(1.38, 1.0 + (clamped - 1.0) * 0.85))
    }

    static func expandedHeight(for state: NotchHUDState, projectCardCount: Int? = nil, fontScale: CGFloat = 1.0) -> CGFloat {
        let clamped = min(1.5, max(0.85, fontScale))
        let hScale: CGFloat = clamped > 1.0 ? min(1.38, 1.0 + (clamped - 1.0) * 0.85) : 1.0
        let maxH: CGFloat = round(440 * hScale)
        let chrome: CGFloat = 116
        let activeProj = projectCardCount ?? activeProjectCardCount(for: state)

        func estimatedIssueCardHeight(_ issue: NotchIssue) -> CGFloat {
            var h: CGFloat = 88
            if issue.title.count > 28 { h += 16 }
            if !issue.detail.isEmpty {
                h += issue.detail.count > 75 ? 46 : (issue.detail.count > 34 ? 32 : 18)
            }
            if !issue.options.isEmpty { h += 24 }
            return h + 7
        }

        switch state.activeTab {
        case .issues:
            let issues = state.problems
            let ackProblems = state.acknowledgedIssues.filter { !$0.isDecision }
            let pausedProblems = state.pausedIssues.filter { !$0.isDecision }
            let unread = state.orca.unreadPending
            var body: CGFloat = 0
            if issues.isEmpty {
                body += 64
                if activeProj > 0 {
                    body += 22 + CGFloat(min(2, activeProj)) * 70
                }
            } else {
                for issue in issues.prefix(4) {
                    body += estimatedIssueCardHeight(issue)
                }
            }
            if !ackProblems.isEmpty {
                body += 24
                if state.showAckIssues {
                    body += CGFloat(min(4, ackProblems.count)) * 30
                }
            }
            if !pausedProblems.isEmpty {
                body += 24
                if state.showPausedIssues {
                    body += CGFloat(min(2, pausedProblems.count)) * 104
                }
            }
            if !unread.isEmpty {
                body += 26
                if state.showUnreadDone {
                    body += CGFloat(min(5, unread.count)) * 50
                }
            }
            return min(maxH, ceil(max(196, 106 + body) * hScale))

        case .decisions:
            let decisions = state.decisions
            let ackDecisions = state.acknowledgedIssues.filter(\.isDecision)
            let pausedDecisions = state.pausedIssues.filter(\.isDecision)
            var body: CGFloat = 0
            if decisions.isEmpty {
                body += 92
            } else {
                for issue in decisions.prefix(4) {
                    body += estimatedIssueCardHeight(issue)
                }
            }
            if !ackDecisions.isEmpty {
                body += 26
                if state.showAckDecisions {
                    body += CGFloat(min(4, ackDecisions.count)) * 32
                }
            }
            if !pausedDecisions.isEmpty {
                body += 26
                if state.showPausedDecisions {
                    body += CGFloat(min(2, pausedDecisions.count)) * 110
                }
            }
            return min(maxH, ceil(max(218, chrome + body) * hScale))

        case .projects:
            if state.showTaskDetails { return maxH }
            let body = CGFloat(max(1, activeProj)) * 76 + CGFloat(state.runningTasks.count) * 29 + 46
            return min(maxH, ceil(max(250, chrome + body) * hScale))

        case .quotas, .tools, .settings:
            return maxH
        }
    }

    static func reconciledRunningProjectCount(runningTasks: [MonitoredTask], pausedProjects: [String: String]) -> Int {
        var countsByKey: [String: Int] = [:]
        for task in runningTasks {
            let trimmed = task.project.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawName = trimmed.isEmpty ? L("未归类任务", "Uncategorized") : trimmed
            let key = OrcaMonitor.canonicalProjectKey(rawName)
            countsByKey[key, default: 0] += 1
        }
        return countsByKey.values.reduce(0, +)
    }

    struct ProjectCard: Identifiable {
        var id: String
        var name: String
        var status: TaskStatus
        var pausedReason: String? = nil
        var action: String
        var blocker: String?
        var mac: Int
        var wsl: Int
        var runningTasks: [MonitoredTask] = []
        var lastAt: TimeInterval?
        var focus: MonitoredTask?
    }

    private static func isGenericPhaseText(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty || t == "运行中" || t == "Working" || t == "WSL Orca 运行中" || t == "WSL Orca active"
    }

    static func projectCards(from orca: OrcaSnapshot, runningTasks: [MonitoredTask], mainline: MBRoot?, pausedProjects: [String: String]) -> [ProjectCard] {
        let live = orca.tasks
        let recent = orca.recentTasks
        let runningByKey = Dictionary(grouping: runningTasks) { task -> String in
            let trimmed = task.project.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawName = trimmed.isEmpty ? L("未归类任务", "Uncategorized") : trimmed
            return OrcaMonitor.canonicalProjectKey(rawName)
        }
        var order: [String] = []
        var displayName: [String: String] = [:]
        var groups: [String: [MonitoredTask]] = [:]
        for t in runningTasks {
            let trimmed = t.project.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawName = trimmed.isEmpty ? L("未归类任务", "Uncategorized") : trimmed
            let key = OrcaMonitor.canonicalProjectKey(rawName)
            let cname = OrcaMonitor.canonicalProjectName(rawName)
            if groups[key] == nil {
                order.append(key)
                displayName[key] = cname.isEmpty ? rawName : cname
            }
            groups[key, default: []].append(t)
        }
        for t in live + recent {
            let trimmed = t.project.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawName = trimmed.isEmpty ? L("未归类任务", "Uncategorized") : trimmed
            if OrcaMonitor.isResidentBotProject(rawName) { continue }
            let key = OrcaMonitor.canonicalProjectKey(rawName)
            let cname = OrcaMonitor.canonicalProjectName(rawName)
            if !cname.isEmpty && OrcaMonitor.isResidentBotProject(cname) { continue }
            if groups[key] == nil {
                order.append(key)
                displayName[key] = cname.isEmpty ? rawName : cname
            }
            groups[key, default: []].append(t)
        }
        var mbByKey: [String: MBProject] = [:]
        for p in (mainline?.projects ?? []) {
            if OrcaMonitor.isResidentBotProject(p.name) { continue }
            let key = OrcaMonitor.canonicalProjectKey(p.name)
            let cname = OrcaMonitor.canonicalProjectName(p.name)
            if OrcaMonitor.isResidentBotProject(cname) { continue }
            mbByKey[key] = p
            let isPaused = (pausedProjects[key] != nil)
            if groups[key] == nil && (p.hasActivity || isPaused) {
                order.append(key)
                displayName[key] = cname.isEmpty ? p.name : cname
                groups[key] = []
            } else if !cname.isEmpty {
                displayName[key] = cname
            }
        }
        var agentProjectByKey: [String: AgentProjectSummary] = [:]
        for p in orca.agentProjects {
            let cname = OrcaMonitor.canonicalProjectName(p.project)
            if OrcaMonitor.isResidentBotProject(cname) { continue }
            let key = OrcaMonitor.canonicalProjectKey(cname)
            guard !key.isEmpty else { continue }
            if let prev = agentProjectByKey[key], prev.updatedAt >= p.updatedAt { continue }
            agentProjectByKey[key] = p
            let isVisibleStatus = (p.statusKind == "active" || p.statusKind == "blocked" || p.statusKind == "waiting" || p.statusKind == "paused")
            if groups[key] == nil && isVisibleStatus {
                order.append(key)
                displayName[key] = cname.isEmpty ? p.project : cname
                groups[key] = []
            } else if !cname.isEmpty && displayName[key] == nil {
                displayName[key] = cname
            }
        }
        let liveIDs = Set(live.map(\.id))
        var cards: [ProjectCard] = order.compactMap { key in
            let ts = groups[key] ?? []
            let mb = mbByKey[key]
            let agentProj = agentProjectByKey[key]
            if ts.isEmpty && mb == nil && agentProj == nil { return nil }
            let name = mb.map { OrcaMonitor.canonicalProjectName($0.name) } ?? displayName[key] ?? key
            let pauseReason = pausedProjects[key]
                ?? (agentProj?.statusKind == "paused" ? (agentProj?.doing.isEmpty == false ? agentProj?.doing : L("已暂停推进", "Paused")) : nil)
            let current = ts.filter { liveIDs.contains($0.id) }
            let blocked = ts.first { $0.status == .blocked || ($0.status == .failed && liveIDs.contains($0.id)) }
            let cardRunning = runningByKey[key] ?? []
            let macCount = cardRunning.filter { $0.host == .mac }.count
            let wslCount = cardRunning.filter { $0.host != .mac }.count

            if let pauseReason, cardRunning.isEmpty {
                let cleanReason = NotchPlainText.plainOwnerText(pauseReason, maxLen: 80)
                let summary = cleanReason.isEmpty
                    ? L("已按主人决定暂停推进，暂不自动派活。", "Paused by owner; auto-scheduling is stopped.")
                    : cleanReason
                return ProjectCard(
                    id: key,
                    name: name.isEmpty ? (displayName[key] ?? key) : name,
                    status: .waiting,
                    pausedReason: pauseReason,
                    action: summary,
                    blocker: nil,
                    mac: 0,
                    wsl: 0,
                    runningTasks: [],
                    lastAt: nil,
                    focus: nil
                )
            }

            let status: TaskStatus = {
                let mbIsTrulyActive = (mb?.statusKind == "active")
                    && ((mb?.activeAgents ?? 0) > 0 || (mb?.laneList.contains(where: { $0.status == "running" }) ?? false))
                if blocked != nil || agentProj?.status == .blocked || mb?.statusKind == "blocked" { return .blocked }
                if !cardRunning.isEmpty || agentProj?.status == .running || mbIsTrulyActive { return .running }
                if agentProj?.status == .waiting || mb?.statusKind == "waiting" || mb?.statusKind == "owner" || (mb?.statusKind == "active" && !mbIsTrulyActive) { return .waiting }
                return current.first?.status ?? ts.first?.status ?? .waiting
            }()
            let agentProjSummary: String? = agentProj.flatMap { ap in
                let formatted = NotchPlainText.plainProjectSummary(
                    now: ap.doing,
                    result: ap.result.isEmpty ? nil : ap.result,
                    maxLen: 110
                )
                return formatted.isEmpty ? nil : formatted
            }
            let reportLead = current.first { $0.source == .agentReport }
            let technicalLead = cardRunning.first(where: { $0.source != .orcaAgent && !isGenericPhaseText($0.phaseText) })
                ?? cardRunning.first(where: { !isGenericPhaseText($0.phaseText) })
                ?? current.first
                ?? ts.first
            let lead = reportLead ?? technicalLead
            let reportSummary = reportLead.map { NotchPlainText.plainOwnerText($0.phaseText.isEmpty ? $0.title : $0.phaseText, maxLen: 110) }
            let rawNow = mb?.shell?.board?.now
            let rawResult = mb?.shell?.board?.result
            let rawNext = mb?.shell?.board?.next
            let rawFallback = technicalLead.map {
                let txt = isGenericPhaseText($0.phaseText) ? "" : $0.phaseText
                return NotchPlainText.plainOwnerText(txt, maxLen: 110)
            } ?? ""
            let boardSummary = NotchPlainText.plainProjectSummary(
                now: rawNow,
                result: rawResult,
                fallback: rawFallback.isEmpty ? (rawNext ?? "") : rawFallback,
                maxLen: 110
            )
            let action: String = {
                if let ap = agentProjSummary, !ap.isEmpty { return ap }
                if !boardSummary.isEmpty { return boardSummary }
                if let r = reportSummary, !r.isEmpty { return r }
                if let next = agentProj?.nextStep, !next.isEmpty {
                    let cleanNext = NotchPlainText.plainOwnerText(next, maxLen: 110)
                    if !cleanNext.isEmpty { return cleanNext }
                }
                if macCount + wslCount > 0 {
                    return L("多路任务正在后台推进中", "Multiple tasks running in background")
                }
                return L("等待下一轮推进", "Waiting for next step")
            }()
            let cleanBlocker: String? = {
                let b1 = blocked.map { NotchPlainText.plainOwnerText($0.phaseText.isEmpty ? $0.title : $0.phaseText, maxLen: 100) }
                let b2 = agentProj.flatMap { $0.blocker.isEmpty ? nil : NotchPlainText.plainOwnerText($0.blocker, maxLen: 100) }
                let b3 = mb?.shell?.board?.blocker.map { NotchPlainText.plainOwnerText($0, maxLen: 100) }
                let candidate = [b1, b2, b3].compactMap { $0 }.first(where: { !$0.isEmpty }) ?? ""
                guard !candidate.isEmpty, candidate != action else { return nil }
                return candidate
            }()
            let lastAt = [ts.compactMap(\.lastActivityAt).max(), agentProj?.updatedAt, mb?.shell?.board?.progressAt].compactMap { $0 }.max()
            return ProjectCard(
                id: key,
                name: name.isEmpty ? (displayName[key] ?? key) : name,
                status: status,
                pausedReason: nil,
                action: action,
                blocker: cleanBlocker,
                mac: macCount,
                wsl: wslCount,
                runningTasks: cardRunning,
                lastAt: lastAt,
                focus: blocked ?? lead
            )
        }
        func rank(_ c: ProjectCard) -> Int {
            if c.pausedReason != nil { return 4 }
            if !c.runningTasks.isEmpty { return 0 }
            switch c.status {
            case .blocked, .failed: return 1
            case .running: return 2
            case .waiting: return 3
            case .done: return 5
            }
        }
        cards.sort {
            let ra = rank($0), rb = rank($1)
            if ra != rb { return ra < rb }
            if $0.mac + $0.wsl != $1.mac + $1.wsl { return $0.mac + $0.wsl > $1.mac + $1.wsl }
            return ($0.lastAt ?? 0) > ($1.lastAt ?? 0)
        }
        let primary = cards.filter { !$0.runningTasks.isEmpty || $0.status == .blocked || $0.status == .failed || $0.status == .running || $0.pausedReason != nil }
        if !primary.isEmpty {
            return primary
        }
        return Array(cards.prefix(6))
    }

    static func projectCardPreviewSummary(from orca: OrcaSnapshot, runningTasks: [MonitoredTask], mainline: MBRoot? = nil, pausedProjects: [String: String] = [:]) -> [(name: String, status: TaskStatus, action: String, runningCount: Int)] {
        projectCards(from: orca, runningTasks: runningTasks, mainline: mainline, pausedProjects: pausedProjects).map {
            ($0.name, $0.status, $0.action, $0.runningTasks.count)
        }
    }

    static func defaultTab(decisionsCount: Int, problemsCount: Int) -> NotchHubTab {
        if decisionsCount > 0 { return .decisions }
        if problemsCount > 0 { return .issues }
        return .projects
    }

    func rebuildIssues(now: TimeInterval = Date().timeIntervalSince1970) {
        if !dismissedIssueExpiries.isEmpty {
            let active = dismissedIssueExpiries.filter { $0.value > now }
            if active.count != dismissedIssueExpiries.count {
                dismissedIssueExpiries = active
                Self.saveDismissedExpiries(active, now: now)
            }
            let activeIDs = Set(active.keys)
            if state.dismissedIssueIDs != activeIDs {
                state.dismissedIssueIDs = activeIDs
            }
        }
        let paused = NotchHoldReader.load()
        if state.pausedProjects != paused {
            state.pausedProjects = paused
        }
        let running = Self.liveRunningTasks(from: state.orca)
        if state.runningTasks != running {
            state.runningTasks = running
        }
        let grouped = NotchIssue.collectGrouped(
            orca: state.orca,
            quota: state.quota,
            mainline: state.mainline,
            health: state.health,
            unconfirmedLogins: state.unconfirmedLogins,
            pausedProjects: paused,
            dismissedIDs: state.dismissedIssueIDs,
            now: now
        )
        if state.decisions != grouped.decisions {
            state.decisions = grouped.decisions
        }
        if state.problems != grouped.problems {
            state.problems = grouped.problems
        }
        if state.issues != grouped.active {
            state.issues = grouped.active
        }
        if state.acknowledgedIssues != grouped.acknowledged {
            state.acknowledgedIssues = grouped.acknowledged
        }
        if state.pausedIssues != grouped.paused {
            state.pausedIssues = grouped.paused
        }
        syncPillClockTimer()
    }

    private func syncPillClockTimer() {
        let needsClock = !state.issues.isEmpty
        if needsClock {
            if pillClockTimer == nil {
                pillClockTimer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
                    guard let self else { return }
                    self.rebuildIssues()
                    self.reconcileAllPanels()
                }
            }
        } else {
            pillClockTimer?.invalidate()
            pillClockTimer = nil
        }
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
            rebuildIssues(now: now)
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

    static func capsuleSummary(
        issues: [NotchIssue],
        acknowledgedCount: Int = 0,
        hasInitialScan: Bool = true,
        orca: OrcaSnapshot,
        quota: NotchQuotaSummary,
        config: NotchConfig
    ) -> (isIssue: Bool, isCritical: Bool, primaryText: String, secondaryText: String?) {
        if let top = issues.first {
            let extra = issues.count > 1 ? L("另有 \(issues.count - 1) 条", "+\(issues.count - 1) more") : nil
            return (true, top.severity == .critical, top.pillHeadline, extra)
        }
        var parts: [String] = []
        if config.showRunning && orca.activeTaskCount > 0 {
            parts.append(L("运行 \(orca.activeTaskCount) 项", "\(orca.activeTaskCount) active"))
        }
        if config.showQuota {
            if config.quotaStyle == .tightest, let tight = quota.tightestPool, let pct = tight.primaryRemaining {
                parts.append("\(NotchPlainText.poolDisplayName(tight))余 \(pct)%")
            } else if let pct = quota.overallRemainingPct {
                parts.append(L("额度余 \(pct)%", "Quota \(pct)%"))
            }
        }
        if config.showTokens && quota.todayTokensText != "0" {
            parts.append(quota.todayTokensText)
        }
        if acknowledgedCount > 0 {
            return (false, false, L("正常（\(acknowledgedCount) 条已知晓）", "OK (\(acknowledgedCount) acked)"), parts.isEmpty ? nil : parts.joined(separator: " · "))
        }
        if !hasInitialScan {
            return (false, false, L("检测中…", "Checking…"), parts.isEmpty ? nil : parts.joined(separator: " · "))
        }
        return (false, false, L("正常", "OK"), parts.isEmpty ? nil : parts.joined(separator: " · "))
    }

    static func capsuleModel(
        decisions: [NotchIssue],
        problems: [NotchIssue],
        runningCount: Int,
        acknowledgedCount: Int = 0,
        hasInitialScan: Bool = true,
        orca: OrcaSnapshot
    ) -> NotchCapsuleModel {
        let topRedProblem = problems.first { $0.severity == .critical }
        let topRedDecision = decisions.first
        let hasRed = (topRedDecision != nil || topRedProblem != nil)
        let hasOrange = !hasRed && !problems.isEmpty
        let dot: NotchCapsuleDotLevel = {
            if hasRed { return .red }
            if hasOrange { return .orange }
            return (hasInitialScan && orca.anyReachable) ? .green : .gray
        }()
        let criticalIssue = topRedProblem ?? topRedDecision
        let criticalPhrase = criticalIssue.map { NotchPlainText.shortCriticalCapsulePhrase(for: $0) }
        let topIsDecision = (topRedProblem == nil && topRedDecision != nil)

        var lines: [String] = [
            L("在跑 \(runningCount) 项 · 等你定 \(decisions.count) 项", "Running \(runningCount) · Decisions \(decisions.count)")
        ]
        if !decisions.isEmpty {
            lines.append(L("等你拍板：", "Needs decision:"))
            for d in decisions.prefix(4) {
                lines.append("  · \(d.projectOrSource)：\(d.title)")
            }
        }
        if !problems.isEmpty {
            lines.append(L("当前问题：", "Problems:"))
            for p in problems.prefix(4) {
                lines.append("  · [\(p.categoryLabel)] \(p.title)")
            }
        }
        if acknowledgedCount > 0 {
            lines.append(L("另有 \(acknowledgedCount) 条已知晓", "+\(acknowledgedCount) acknowledged"))
        }

        return NotchCapsuleModel(
            dot: dot,
            runningCount: runningCount,
            decisionCount: decisions.count,
            criticalPhrase: criticalPhrase,
            topCriticalIsDecision: topIsDecision,
            tooltip: lines.joined(separator: "\n")
        )
    }

    static func clampedPillFontScale(_ fontScale: CGFloat) -> CGFloat {
        min(1.22, max(0.88, fontScale))
    }

    static func capsuleLayout(model: NotchCapsuleModel, hasToast: Bool = false, fontScale: CGFloat = 1.0) -> NotchCapsuleLayout {
        let pillScale = clampedPillFontScale(fontScale)
        let sizeScale = max(1.0, pillScale)
        if hasToast {
            return NotchCapsuleLayout(
                totalWidth: round(196 * sizeScale),
                runningRange: (20 * sizeScale)...(95 * sizeScale),
                decisionRange: (96 * sizeScale)...(176 * sizeScale),
                criticalRange: nil
            )
        }
        let pt = (11 * pillScale * 2).rounded() / 2
        let labelFont = NSFont.systemFont(ofSize: pt, weight: .medium)
        let numFont = NSFont.monospacedDigitSystemFont(ofSize: pt, weight: .bold)
        let critFont = NSFont.systemFont(ofSize: pt, weight: .bold)
        let sepW = ("·" as NSString).size(withAttributes: [.font: labelFont]).width

        let runLabelW = (L("在跑", "Run") as NSString).size(withAttributes: [.font: labelFont]).width
        let runNumW = ("\(model.runningCount)" as NSString).size(withAttributes: [.font: numFont]).width
        let runW = runLabelW + 3 + runNumW

        let decLabelW = (L("等你定", "Decide") as NSString).size(withAttributes: [.font: labelFont]).width
        let decNumW = ("\(model.decisionCount)" as NSString).size(withAttributes: [.font: numFont]).width
        let decW = decLabelW + 3 + decNumW

        let critW: CGFloat = model.criticalPhrase.map {
            ($0 as NSString).size(withAttributes: [.font: critFont]).width
        } ?? 0

        // Matches MenuBarPillView: 3pt outer + 9pt inner + 10pt dot + 5pt spacing
        let leadingOffset: CGFloat = 3 + 9 + 10 + 5
        let gap: CGFloat = 5
        var contentW = leadingOffset + runW + gap + sepW + gap + decW + 9 + 3
        if model.criticalPhrase != nil {
            contentW += gap + sepW + gap + critW
        }
        let totalW = ceil(min(round(340 * sizeScale), max(round(136 * sizeScale), contentW)))
        let centeringOffset = max(0, (totalW - contentW) / 2)

        let runStart = centeringOffset + leadingOffset
        let runEnd = runStart + runW
        let decStart = runEnd + gap + sepW + gap
        let decEnd = decStart + decW
        let critRange: ClosedRange<CGFloat>? = model.criticalPhrase.map { _ in
            let cs = decEnd + gap + sepW + gap
            return (cs - 2)...(cs + critW + 3)
        }
        return NotchCapsuleLayout(
            totalWidth: totalW,
            runningRange: (runStart - 2)...(runEnd + 2),
            decisionRange: (decStart - 2)...(decEnd + 2),
            criticalRange: critRange
        )
    }

    static func tabForCapsuleClick(
        x: CGFloat?,
        layout: NotchCapsuleLayout,
        model: NotchCapsuleModel,
        problemsCount: Int
    ) -> NotchHubTab {
        if let x {
            if layout.runningRange.contains(x) { return .projects }
            if layout.decisionRange.contains(x) { return .decisions }
            if let cr = layout.criticalRange, cr.contains(x) {
                return model.topCriticalIsDecision ? .decisions : .issues
            }
        }
        return defaultTab(decisionsCount: model.decisionCount, problemsCount: problemsCount)
    }

    private func collapsedDimensions(hasToast: Bool) -> (wingWidth: CGFloat, noNotchWidth: CGFloat) {
        let model = Self.capsuleModel(
            decisions: state.decisions,
            problems: state.problems,
            runningCount: state.runningTasks.count,
            acknowledgedCount: state.acknowledgedIssues.count,
            hasInitialScan: state.hasInitialScan,
            orca: state.orca
        )
        let fs = CGFloat(NotchConfig.shared.fontScale)
        let noNotch = Self.capsuleLayout(model: model, hasToast: hasToast, fontScale: fs).totalWidth
        let wing: CGFloat = round((model.criticalPhrase != nil ? 116 : 96) * max(1.0, Self.clampedPillFontScale(fs)))
        return (wing, noNotch)
    }

    private func menuBarLength(hasToast: Bool) -> CGFloat {
        let model = Self.capsuleModel(
            decisions: state.decisions,
            problems: state.problems,
            runningCount: state.runningTasks.count,
            acknowledgedCount: state.acknowledgedIssues.count,
            hasInitialScan: state.hasInitialScan,
            orca: state.orca
        )
        return Self.capsuleLayout(model: model, hasToast: hasToast, fontScale: CGFloat(NotchConfig.shared.fontScale)).totalWidth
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
            if state.visualExpandedScreenID == sid && state.pinnedScreenID == sid && state.activeTab == .settings {
                collapseDrawer()
            } else {
                expandDrawer(screenID: sid, pinned: true, explicitTab: .settings)
            }
            return
        }

        let clickX: CGFloat? = {
            guard let event, let btn = menuBarStatusItem?.button else { return nil }
            return btn.convert(event.locationInWindow, from: nil).x
        }()
        let model = Self.capsuleModel(
            decisions: state.decisions,
            problems: state.problems,
            runningCount: state.runningTasks.count,
            acknowledgedCount: state.acknowledgedIssues.count,
            hasInitialScan: state.hasInitialScan,
            orca: state.orca
        )
        let layout = Self.capsuleLayout(model: model, hasToast: !state.toastByScreen.isEmpty, fontScale: CGFloat(NotchConfig.shared.fontScale))
        let targetTab = Self.tabForCapsuleClick(x: clickX, layout: layout, model: model, problemsCount: state.problems.count)

        if state.visualExpandedScreenID == sid {
            if state.activeTab != targetTab {
                state.activeTab = targetTab
                state.pinnedScreenID = sid
                reconcileAllPanels()
            } else {
                let justHoverExpanded = (state.pinnedScreenID == nil) && (Date().timeIntervalSince1970 - lastHoverExpandAt < 0.65)
                if justHoverExpanded {
                    state.pinnedScreenID = sid
                } else {
                    collapseDrawer()
                }
            }
        } else {
            expandDrawer(screenID: sid, pinned: true, explicitTab: targetTab)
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
            onOpenDashboard: { [weak self] page in
                self?.collapseDrawer()
                self?.openDashboardAction?(page)
            },
            onExecuteIssue: { [weak self] issue in
                self?.executeIssueAction(issue, onScreenID: screenID)
            },
            onDismissLocalIssue: { [weak self] issue in
                self?.dismissLocalIssue(issue)
            },
            onRestoreLocalIssue: { [weak self] issue in
                self?.restoreDismissedIssue(issue)
            },
            onQuit: { [weak self] in
                self?.collapseDrawer()
                self?.onQuitAction?()
            },
            onCleanOrphans: { [weak self] in
                self?.onCleanOrphansAction?()
            },
            onRefreshHealth: { [weak self] in
                self?.onRefreshHealthAction? { report in
                    DispatchQueue.main.async {
                        self?.state.health = report
                        self?.rebuildIssues()
                        self?.reconcileAllPanels()
                    }
                }
            },
            onFocusDone: { [weak self] in self?.collapseDrawer() },
            onActionToast: { [weak self] text in self?.showToast(text, on: screenID) },
            onRelayout: { [weak self] in self?.reconcileAllPanels() },
            vitals: vitalsStore
        )
        let host = NSHostingView(rootView: root)
        // The panel frame is driven by `reconcileAllPanels`; don't let SwiftUI re-measure the 680x440 tree for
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
        let fs = CGFloat(cfg.fontScale)
        let expSize = NSSize(width: Self.expandedWidth(fontScale: fs), height: Self.expandedHeight(for: state, fontScale: fs))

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

    func expandDrawer(screenID: UInt32, pinned: Bool, explicitTab: NotchHubTab? = nil) {
        hoverExpandWork?.cancel()
        hoverExpandWork = nil
        hoverCollapseWork?.cancel()
        panelShrinkWork?.cancel()

        if pinned {
            state.pinnedScreenID = screenID
        }
        state.activeTab = explicitTab ?? Self.defaultTab(decisionsCount: state.decisions.count, problemsCount: state.problems.count)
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
    private var pillFontScale: CGFloat { NotchHUDController.clampedPillFontScale(CGFloat(config.fontScale)) }
    private func pillFont(_ size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        .system(size: (size * pillFontScale * 2).rounded() / 2, weight: weight, design: design)
    }

    private var isDarkChrome: Bool {
        switch config.surface {
        case .frostedGlass: return colorScheme == .dark
        case .tintedGlass, .solidBlack: return true
        case .lightPaper, .warmPaper, .mistGray, .followSystem: return !palette.isLight
        }
    }

    private var alertInk: Color {
        palette.red
    }

    private var hasUrgentBotAlert: Bool { !state.orca.urgentBotAlerts.isEmpty }

    private var activeToast: String? {
        state.toastByScreen.values.first
    }

    private var hasCollectorOffline: Bool {
        state.orca.collectors.contains(where: { !$0.reachable })
    }

    private var capsuleModel: NotchCapsuleModel {
        NotchHUDController.capsuleModel(
            decisions: state.decisions,
            problems: state.problems,
            runningCount: state.runningTasks.count,
            acknowledgedCount: state.acknowledgedIssues.count,
            hasInitialScan: state.hasInitialScan,
            orca: state.orca
        )
    }

    private var accentColor: Color {
        switch capsuleModel.dot {
        case .red: return palette.red
        case .orange: return palette.orange
        case .green: return palette.green
        case .gray: return primaryInk
        }
    }

    private var warningInk: Color {
        palette.orange
    }

    private var pillTooltipText: String {
        capsuleModel.tooltip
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

    private var pillShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 8.5, style: .continuous)
    }

    @ViewBuilder
    private var pillFill: some View {
        switch config.surface {
        case .lightPaper, .warmPaper, .mistGray, .followSystem:
            pillShape
                .fill(palette.baseColor.opacity(isHoveredOrExpanded ? 0.99 : max(0.92, config.idleOpacity)))
        case .frostedGlass:
            if colorScheme == .dark {
                pillShape
                    .fill(Color.white.opacity((isHoveredOrExpanded ? 0.20 : 0.11) * max(0.45, config.idleOpacity)))
            } else {
                pillShape
                    .fill(Color.black.opacity((isHoveredOrExpanded ? 0.115 : 0.068) * max(0.45, config.idleOpacity)))
            }
        case .tintedGlass:
            pillShape
                .fill(Color(red: 0.07, green: 0.08, blue: 0.11).opacity(isHoveredOrExpanded ? max(0.88, config.idleOpacity) : max(0.42, config.idleOpacity * 0.78)))
        case .solidBlack:
            pillShape
                .fill(Color(red: 0.035, green: 0.035, blue: 0.045).opacity(isHoveredOrExpanded ? 0.98 : max(0.88, config.idleOpacity)))
        }
    }

    private var pillStroke: Color {
        if isHoveredOrExpanded {
            return accentColor.opacity(isDarkChrome ? 0.60 : 0.55)
        }
        return palette.panelStroke
    }

    var body: some View {
        // Hover / expand changes already arrive inside the controller's `withAnimation`; no second spring here.
        pillCapsule
            .padding(.horizontal, 3)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .environment(\.colorScheme, palette.isLight ? .light : .dark)
    }

    private var pillCapsule: some View {
        let model = capsuleModel
        return HStack(spacing: 5) {
            if let toast = activeToast {
                Image(systemName: "display")
                    .font(pillFont(10, weight: .semibold))
                    .foregroundStyle(accentColor)
                Text(toast)
                    .font(pillFont(11, weight: .semibold))
                    .foregroundStyle(primaryInk)
                    .lineLimit(1)
            } else {
                ZStack {
                    switch model.dot {
                    case .red:
                        Circle().fill(palette.red.opacity(0.22)).frame(width: 10, height: 10)
                        Circle().fill(palette.red).frame(width: 6, height: 6)
                    case .orange:
                        Circle().fill(palette.orange).frame(width: 6, height: 6)
                    case .green:
                        Circle().fill(runningGreen).frame(width: 6, height: 6)
                    case .gray:
                        Circle().fill(palette.ink(0.38)).frame(width: 6, height: 6)
                    }
                }
                .frame(width: 10, height: 10)

                HStack(spacing: 3) {
                    Text(L("在跑", "Run"))
                        .font(pillFont(11, weight: .medium))
                        .foregroundStyle(primaryInk)
                    Text("\(model.runningCount)")
                        .font(pillFont(11, weight: .bold).monospacedDigit())
                        .foregroundStyle(model.runningCount > 0 ? runningGreen : mutedInk)
                }
                .fixedSize()

                Text("·")
                    .font(pillFont(11, weight: .medium))
                    .foregroundStyle(mutedInk)
                    .fixedSize()

                HStack(spacing: 3) {
                    Text(L("等你定", "Decide"))
                        .font(pillFont(11, weight: .medium))
                        .foregroundStyle(model.decisionCount > 0 ? palette.red : mutedInk)
                    Text("\(model.decisionCount)")
                        .font(pillFont(11, weight: .bold).monospacedDigit())
                        .foregroundStyle(model.decisionCount > 0 ? palette.red : mutedInk)
                }
                .fixedSize()

                if let phrase = model.criticalPhrase {
                    Text("·")
                        .font(pillFont(11, weight: .medium))
                        .foregroundStyle(mutedInk)
                        .fixedSize()
                    Text(phrase)
                        .font(pillFont(11, weight: .bold))
                        .foregroundStyle(palette.red)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
        }
        .padding(.horizontal, 9)
        .frame(height: min(24, max(20, round(22 * pillFontScale))))
        .background(pillFill)
        .overlay(
            pillShape.strokeBorder(pillStroke, lineWidth: isHoveredOrExpanded ? 1.0 : 0.75)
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
    let onOpenDashboard: (String?) -> Void
    let onExecuteIssue: (NotchIssue) -> Void
    let onDismissLocalIssue: (NotchIssue) -> Void
    var onRestoreLocalIssue: (NotchIssue) -> Void = { _ in }
    var onQuit: () -> Void = {}
    var onCleanOrphans: () -> Void = {}
    var onRefreshHealth: () -> Void = {}
    let onFocusDone: () -> Void
    let onActionToast: (String) -> Void
    var onRelayout: () -> Void = {}
    /// Not observed here: only `NotchVitalsFooter` subscribes, so CPU ticks don't diff the whole hub.
    let vitals: NotchVitalsStore
    var isStaticPreview: Bool = false

    @State private var replyingMessageId: String? = nil
    @State private var replyText: String = ""
    @State private var sendingMessageId: String? = nil
    @State private var replyErrorMessageId: String? = nil
    @State private var expandedTaskIDs: Set<String> = []
    @State private var collapsedProjectKeys: Set<String> = []
    @State private var taskFilter: NotchTaskFilter = .all
    @State private var actionToast: String? = nil

    private var uiScale: CGFloat { CGFloat(config.fontScale) }
    private var colScale: CGFloat { max(1.0, uiScale) }
    private var iconBtnSize: CGFloat { max(24, round(24 * uiScale)) }
    private func sf(_ size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        .system(size: (size * uiScale * 2).rounded() / 2, weight: weight, design: design)
    }

    private var placement: NotchGeometry.Placement {
        state.placements[screenID] ?? NotchGeometry.Placement(
            frame: NSRect(x: 0, y: 0, width: 236, height: 24),
            collapsedWidth: 236,
            collapsedHeight: 24,
            expandedWidth: NotchHUDController.expandedWidth(fontScale: uiScale),
            expandedHeight: NotchHUDController.expandedHeight(for: state, fontScale: uiScale),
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
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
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
                        .font(sf(10, weight: .semibold))
                        .foregroundStyle(accentColor)
                    Text(toast)
                        .font(sf(11, weight: .semibold))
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
                    .font(sf(10, weight: .semibold))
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
        let model = NotchHUDController.capsuleModel(
            decisions: state.decisions,
            problems: state.problems,
            runningCount: state.runningTasks.count,
            acknowledgedCount: state.acknowledgedIssues.count,
            hasInitialScan: state.hasInitialScan,
            orca: state.orca
        )
        let dotColor: Color = {
            switch model.dot {
            case .red: return Color(red: 1.0, green: 0.42, blue: 0.35)
            case .orange: return .orange
            case .green: return Color(red: 0.30, green: 0.88, blue: 0.56)
            case .gray: return Color.white.opacity(0.45)
            }
        }()
        HStack(spacing: 5) {
            Circle().fill(dotColor).frame(width: 6, height: 6)
            Text(L("在跑 \(model.runningCount)", "Run \(model.runningCount)"))
                .font(sf(11, weight: .bold))
                .foregroundStyle(model.runningCount > 0 ? Color(red: 0.30, green: 0.88, blue: 0.56) : .white.opacity(0.9))
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private var collapsedClusterRight: some View {
        let model = NotchHUDController.capsuleModel(
            decisions: state.decisions,
            problems: state.problems,
            runningCount: state.runningTasks.count,
            acknowledgedCount: state.acknowledgedIssues.count,
            hasInitialScan: state.hasInitialScan,
            orca: state.orca
        )
        HStack(spacing: 4) {
            Text(L("等你定 \(model.decisionCount)", "Decide \(model.decisionCount)"))
                .font(sf(10.5, weight: model.decisionCount > 0 ? .bold : .medium))
                .foregroundStyle(model.decisionCount > 0 ? Color(red: 1.0, green: 0.42, blue: 0.35) : .white.opacity(0.65))
                .lineLimit(1)
            if let phrase = model.criticalPhrase {
                Text("· \(phrase)")
                    .font(sf(10.5, weight: .bold))
                    .foregroundStyle(Color(red: 1.0, green: 0.42, blue: 0.35))
                    .lineLimit(1)
            }
        }
    }

    private func quotaColor(_ pct: Int?) -> Color {
        guard let pct else { return .white.opacity(0.55) }
        if pct >= 40 { return Color(red: 0.30, green: 0.86, blue: 0.56) }
        if pct >= 15 { return Color.orange }
        return Color(red: 1.0, green: 0.38, blue: 0.38)
    }

    // MARK: Unified Single-Window 4-Tab Hub

    private var expandedHub: some View {
        VStack(alignment: .leading, spacing: 8) {
            if placement.topClearance > 0 {
                Spacer().frame(height: placement.topClearance - 2)
            }
            hubTopBar
            Group {
                switch state.activeTab {
                case .decisions:
                    decisionsTab
                case .projects:
                    projectsTab
                case .issues:
                    issuesTab
                case .quotas:
                    quotasTab
                case .tools:
                    toolsTab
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
        .environment(\.colorScheme, palette.isLight ? .light : .dark)
    }

    private var hubTopBar: some View {
        HStack(spacing: 6) {
            // 4 Primary Tabs: 等你定 / 在跑 / 问题 / 额度与花费
            HStack(spacing: 3) {
                ForEach(NotchHubTab.primaryTabs) { tab in
                    let selected = state.activeTab == tab
                    let badgeInfo: (count: Int, color: Color)? = {
                        switch tab {
                        case .decisions:
                            return state.decisions.isEmpty ? nil : (state.decisions.count, palette.red)
                        case .projects:
                            return state.runningTasks.isEmpty ? nil : (state.runningTasks.count, palette.green)
                        case .issues:
                            guard !state.problems.isEmpty else { return nil }
                            let hasCrit = state.problems.contains { $0.severity == .critical }
                            return (state.problems.count, hasCrit ? palette.red : palette.orange)
                        case .quotas, .tools, .settings:
                            return nil
                        }
                    }()
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            state.activeTab = tab
                        }
                        onRelayout()
                    } label: {
                        HStack(spacing: 4) {
                            Text(tab.label)
                            if let badgeInfo {
                                Text("\(badgeInfo.count)")
                                    .font(sf(9.5, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(Capsule().fill(badgeInfo.color))
                                    .foregroundStyle(.white)
                            }
                        }
                        .font(sf(11, weight: selected ? .semibold : .medium))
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
                                .font(sf(10, weight: .semibold))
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
            if isStaticPreview {
                Image(systemName: config.soundMode.iconName)
                    .font(sf(10.5, weight: .medium))
                    .foregroundStyle(config.soundMode == .muted ? palette.ink(0.42) : palette.ink(0.75))
                    .frame(width: iconBtnSize, height: iconBtnSize)
                    .background(Circle().fill(palette.ink(0.07)))
                Image(systemName: "paintpalette")
                    .font(sf(10.5, weight: .medium))
                    .foregroundStyle(palette.ink(0.70))
                    .frame(width: iconBtnSize, height: iconBtnSize)
                    .background(Circle().fill(palette.ink(0.07)))
            } else {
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
                        onRelayout()
                    }
                } label: {
                    Image(systemName: config.soundMode.iconName)
                        .font(sf(10.5, weight: .medium))
                        .foregroundStyle(config.soundMode == .muted ? palette.ink(0.42) : palette.ink(0.75))
                        .frame(width: iconBtnSize, height: iconBtnSize)
                        .background(Circle().fill(palette.ink(0.07)))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(L("提示音模式：\(config.soundMode.label)", "Sound mode: \(config.soundMode.label)"))

                // Quick theme & font-size switch (persisted via NotchConfig, applies immediately).
                Menu {
                    Section(L("主题", "Theme")) {
                        ForEach(NotchSurface.allCases) { surf in
                            Button { config.surface = surf } label: {
                                Text((config.surface == surf ? "✓ " : "   ") + surf.label)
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
                    Section(L("字号", "Text Size")) {
                        ForEach(NotchConfig.fontScalePresets, id: \.value) { preset in
                            Button { config.fontScale = preset.value } label: {
                                let selected = abs(config.fontScale - preset.value) < 0.025
                                let pct = Int(round(preset.value * 100))
                                let label = preset.title.contains("%") ? preset.title : "\(preset.title) \(pct)%"
                                Text((selected ? "✓ " : "   ") + label)
                            }
                        }
                    }
                    Divider()
                    Button(L("更多外观设置…", "More appearance…")) {
                        withAnimation(.easeInOut(duration: 0.16)) { state.activeTab = .settings }
                        onRelayout()
                    }
                } label: {
                    Image(systemName: "paintpalette")
                        .font(sf(10.5, weight: .medium))
                        .foregroundStyle(palette.ink(0.70))
                        .frame(width: iconBtnSize, height: iconBtnSize)
                        .background(Circle().fill(palette.ink(0.07)))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(L("切换主题 / 强调色 / 字号", "Theme, accent & text size"))
            }

            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    state.activeTab = (state.activeTab == .tools)
                        ? NotchHUDController.defaultTab(decisionsCount: state.decisions.count, problemsCount: state.problems.count)
                        : .tools
                }
                onRelayout()
            } label: {
                let active = state.activeTab == .tools
                Image(systemName: "wrench.and.screwdriver")
                    .font(sf(10, weight: .medium))
                    .foregroundStyle(active ? palette.selectedInk : palette.ink(0.70))
                    .frame(width: iconBtnSize, height: iconBtnSize)
                    .background(Circle().fill(active ? palette.selectedFill(0.20) : palette.ink(0.07)))
            }
            .buttonStyle(.plain)
            .help(L("工具（模型检查 / 账号 / 风扇 / 网络）", "Tools"))

            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    state.activeTab = (state.activeTab == .settings)
                        ? NotchHUDController.defaultTab(decisionsCount: state.decisions.count, problemsCount: state.problems.count)
                        : .settings
                }
                onRelayout()
            } label: {
                let active = state.activeTab == .settings
                Image(systemName: "gearshape")
                    .font(sf(10.5, weight: .medium))
                    .foregroundStyle(active ? palette.selectedInk : palette.ink(0.70))
                    .frame(width: iconBtnSize, height: iconBtnSize)
                    .background(Circle().fill(active ? palette.selectedFill(0.20) : palette.ink(0.07)))
            }
            .buttonStyle(.plain)
            .help(L("面板设置", "Settings"))

            Button(action: onTogglePin) {
                Image(systemName: isPinned ? "pin.fill" : "pin")
                    .font(sf(10.5, weight: .medium))
                    .foregroundStyle(isPinned ? palette.tone(Color(red: 0.42, green: 0.78, blue: 1.0)) : palette.ink(0.70))
                    .frame(width: iconBtnSize, height: iconBtnSize)
                    .background(Circle().fill(isPinned ? palette.ink(0.16) : palette.ink(0.07)))
            }
            .buttonStyle(.plain)
            .help(isPinned ? L("已固定展开（点击取消）", "Pinned (click to unpin)") : L("固定展开（移开不收起）", "Pin open"))
        }
    }

    // MARK: Tab 1 — Decisions (等你定 M)

    @ViewBuilder
    private var decisionsTab: some View {
        if isStaticPreview {
            decisionsTabContent(now: Date().timeIntervalSince1970)
        } else {
            TimelineView(liveTicker) { ctx in
                decisionsTabContent(now: ctx.date.timeIntervalSince1970)
            }
        }
    }

    private func decisionsTabContent(now: TimeInterval) -> some View {
        let decisions = state.decisions
        let ackDecisions = state.acknowledgedIssues.filter(\.isDecision)
        let pausedDecisions = state.pausedIssues.filter(\.isDecision)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                if decisions.isEmpty {
                    Image(systemName: "checkmark.circle.fill")
                        .font(sf(11, weight: .semibold))
                        .foregroundStyle(palette.green)
                    Text(pausedDecisions.isEmpty
                         ? L("当前没有等你拍板的事项", "No decisions waiting on you")
                         : L("当前活跃项目无待拍板 · \(pausedDecisions.count) 项已暂停", "No active decisions · \(pausedDecisions.count) paused"))
                        .font(sf(11.5, weight: .semibold))
                        .foregroundStyle(palette.ink(0.9))
                } else {
                    Text(L("\(decisions.count) 项等你拍板", "\(decisions.count) awaiting your decision"))
                        .font(sf(11.5, weight: .bold))
                        .foregroundStyle(palette.red)
                }
                Spacer()
                Button { OrcaMonitor.shared.refreshNow(includeRemote: true) } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.clockwise")
                        Text(L("刷新", "Refresh"))
                    }
                    .font(sf(10, weight: .medium))
                    .foregroundStyle(palette.ink(0.65))
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Capsule().fill(palette.ink(0.07)))
                }
                .buttonStyle(.plain)
            }

            if isStaticPreview {
                VStack(alignment: .leading, spacing: 7) {
                    decisionsListRows(decisions: Array(decisions.prefix(4)), ackDecisions: ackDecisions, pausedDecisions: pausedDecisions, now: now)
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .clipped()
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 7) {
                        decisionsListRows(decisions: decisions, ackDecisions: ackDecisions, pausedDecisions: pausedDecisions, now: now)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func decisionsListRows(
        decisions: [NotchIssue],
        ackDecisions: [NotchIssue],
        pausedDecisions: [NotchIssue],
        now: TimeInterval
    ) -> some View {
        if decisions.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(L("所有正在推进的项目当前都可以自动继续，不需要你介入选择。", "All active projects can keep moving automatically without your intervention right now."))
                    .font(sf(11))
                    .foregroundStyle(palette.ink(0.66))
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    if !state.runningTasks.isEmpty {
                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) { state.activeTab = .projects }
                            onRelayout()
                        } label: {
                            Text(L("查看在跑 \(state.runningTasks.count) 项 →", "View \(state.runningTasks.count) running →"))
                                .font(sf(10.5, weight: .semibold))
                                .padding(.horizontal, 9).padding(.vertical, 4)
                                .background(Capsule().fill(palette.green.opacity(0.14)))
                                .foregroundStyle(palette.green)
                        }
                        .buttonStyle(.plain)
                    }
                    if !state.problems.isEmpty {
                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) { state.activeTab = .issues }
                            onRelayout()
                        } label: {
                            Text(L("查看 \(state.problems.count) 个问题提醒 →", "View \(state.problems.count) issues →"))
                                .font(sf(10.5, weight: .semibold))
                                .padding(.horizontal, 9).padding(.vertical, 4)
                                .background(Capsule().fill(palette.orange.opacity(0.14)))
                                .foregroundStyle(palette.orange)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(palette.card))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(palette.cardStroke, lineWidth: 0.75))
        } else {
            ForEach(decisions) { issue in
                issueCard(issue, now: now)
            }
        }

        if !ackDecisions.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { state.showAckDecisions.toggle() }
                    onRelayout()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: state.showAckDecisions ? "chevron.down" : "chevron.right")
                            .font(sf(9, weight: .semibold))
                        Text(L("已知晓的待定项 (\(ackDecisions.count))", "Acknowledged decisions (\(ackDecisions.count))"))
                            .font(sf(10.5, weight: .semibold))
                        Spacer()
                    }
                    .foregroundStyle(palette.ink(0.62))
                }
                .buttonStyle(.plain)
                if state.showAckDecisions {
                    ForEach(ackDecisions) { issue in
                        HStack(spacing: 6) {
                            Text(issue.projectOrSource).font(sf(10, weight: .bold)).foregroundStyle(palette.ink(0.75))
                            Text(issue.title).font(sf(10)).foregroundStyle(palette.ink(0.62)).lineLimit(1)
                            Spacer()
                            Button { onRestoreLocalIssue(issue) } label: {
                                Text(L("恢复提醒", "Restore"))
                                    .font(sf(9.5, weight: .medium))
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Capsule().fill(palette.ink(0.08)))
                                    .foregroundStyle(palette.ink(0.75))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.card))
                    }
                }
            }
            .padding(.top, 2)
        }

        if !pausedDecisions.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { state.showPausedDecisions.toggle() }
                    onRelayout()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: state.showPausedDecisions ? "chevron.down" : "chevron.right")
                            .font(sf(9, weight: .semibold))
                        Text(L("已暂停项目 · 暂停前旧待定 (\(pausedDecisions.count))", "Paused projects · prior decisions (\(pausedDecisions.count))"))
                            .font(sf(10.5, weight: .semibold))
                        Spacer()
                    }
                    .foregroundStyle(palette.ink(0.55))
                }
                .buttonStyle(.plain)
                if state.showPausedDecisions {
                    ForEach(pausedDecisions) { issue in
                        issueCard(issue, now: now)
                    }
                }
            }
            .padding(.top, 2)
        }
    }

    // MARK: Tab 3 — Issues (问题 P)

    /// Pauses the 5 s relative-time ticker while the dropdown is hidden (orderOut / collapsed).
    private var liveTicker: PeriodicTimelineSchedule {
        .periodic(from: .now, by: isVisuallyExpanded ? 5 : 86_400)
    }

    @ViewBuilder
    private var issuesTab: some View {
        if isStaticPreview {
            issuesTabContent(now: Date().timeIntervalSince1970)
        } else {
            TimelineView(liveTicker) { ctx in
                issuesTabContent(now: ctx.date.timeIntervalSince1970)
            }
        }
    }

    private func issuesTabContent(now: TimeInterval) -> some View {
        let issues = state.problems
        let ackProblems = state.acknowledgedIssues.filter { !$0.isDecision }
        let pausedProblems = state.pausedIssues.filter { !$0.isDecision }
        let critCount = issues.filter { $0.severity == .critical }.count
        let warnCount = issues.count - critCount
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                if issues.isEmpty {
                    Image(systemName: ackProblems.isEmpty ? "checkmark.circle.fill" : "info.circle.fill")
                        .font(sf(11, weight: .semibold))
                        .foregroundStyle(ackProblems.isEmpty ? palette.green : palette.orange)
                    Text(ackProblems.isEmpty
                         ? (pausedProblems.isEmpty ? L("一切正常，当前无异常问题", "All clear — no active issues") : L("运行项目无异常 · \(pausedProblems.count) 项已暂停", "Active projects OK · \(pausedProblems.count) paused"))
                         : L("暂无待处理 · \(ackProblems.count) 条已知晓", "No active issues · \(ackProblems.count) acknowledged"))
                        .font(sf(11.5, weight: .semibold))
                        .foregroundStyle(palette.ink(0.9))
                } else {
                    if critCount > 0 {
                        Text(L("\(critCount) 项需处理", "\(critCount) critical"))
                            .font(sf(11, weight: .bold))
                            .foregroundStyle(palette.red)
                    }
                    if warnCount > 0 {
                        if critCount > 0 {
                            Text("·").foregroundStyle(palette.ink(0.35))
                        }
                        Text(L("\(warnCount) 项提醒", "\(warnCount) warnings"))
                            .font(sf(11, weight: .semibold))
                            .foregroundStyle(palette.orange)
                    }
                }
                Spacer()
                Button { OrcaMonitor.shared.refreshNow(includeRemote: true) } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.clockwise")
                        Text(L("刷新", "Refresh"))
                    }
                    .font(sf(10, weight: .medium))
                    .foregroundStyle(palette.ink(0.65))
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Capsule().fill(palette.ink(0.07)))
                }
                .buttonStyle(.plain)
                .help(L("立即刷新任务、额度与健康状态", "Refresh tasks, quotas and health"))
            }

            if isStaticPreview {
                VStack(alignment: .leading, spacing: 7) {
                    issuesListRows(issues: Array(issues.prefix(4)), ackProblems: ackProblems, pausedProblems: pausedProblems, now: now)
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .clipped()
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 7) {
                        issuesListRows(issues: issues, ackProblems: ackProblems, pausedProblems: pausedProblems, now: now)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func issuesListRows(issues: [NotchIssue], ackProblems: [NotchIssue], pausedProblems: [NotchIssue], now: TimeInterval) -> some View {
        if issues.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(ackProblems.isEmpty
                     ? L("正在运行的项目均无阻塞，订阅额度与登录状态正常。", "Active projects have no blockers and quotas are healthy.")
                     : L("以上问题你已标记「已知晓」，可在下方展开查看或恢复提醒。", "Dismissed issues below are marked acknowledged; expand to review or restore."))
                    .font(sf(11))
                    .foregroundStyle(palette.ink(0.66))
                    .fixedSize(horizontal: false, vertical: true)
                let cards = projectCards()
                if !cards.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(L("当前项目速览", "Active projects"))
                                .font(sf(10.5, weight: .semibold))
                                .foregroundStyle(palette.ink(0.65))
                            Spacer()
                            Button {
                                withAnimation(.easeInOut(duration: 0.16)) { state.activeTab = .projects }
                                onRelayout()
                            } label: {
                                Text(L("查看全部在跑 →", "All running →"))
                                    .font(sf(10, weight: .medium))
                                    .foregroundStyle(palette.accent)
                            }
                            .buttonStyle(.plain)
                        }
                        ForEach(cards.prefix(2)) { card in
                            projectCardRow(card, now: now)
                        }
                    }
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(palette.card))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(palette.cardStroke, lineWidth: 0.75))
        } else {
            ForEach(issues) { issue in
                issueCard(issue, now: now)
            }
        }

        if !ackProblems.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { state.showAckIssues.toggle() }
                    onRelayout()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: state.showAckIssues ? "chevron.down" : "chevron.right")
                            .font(sf(9, weight: .semibold))
                        Text(L("已知晓的问题 (\(ackProblems.count))", "Acknowledged issues (\(ackProblems.count))"))
                            .font(sf(10.5, weight: .semibold))
                        Spacer()
                    }
                    .foregroundStyle(palette.ink(0.62))
                }
                .buttonStyle(.plain)
                if state.showAckIssues {
                    ForEach(ackProblems) { issue in
                        HStack(spacing: 6) {
                            Text(issue.projectOrSource)
                                .font(sf(10, weight: .bold))
                                .foregroundStyle(palette.ink(0.75))
                            Text(issue.title)
                                .font(sf(10))
                                .foregroundStyle(palette.ink(0.62))
                                .lineLimit(1)
                            Spacer()
                            Button { onRestoreLocalIssue(issue) } label: {
                                Text(L("恢复提醒", "Restore"))
                                    .font(sf(9.5, weight: .medium))
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Capsule().fill(palette.ink(0.08)))
                                    .foregroundStyle(palette.ink(0.75))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.card))
                    }
                }
            }
            .padding(.top, 2)
        }

        if !pausedProblems.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { state.showPausedIssues.toggle() }
                    onRelayout()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: state.showPausedIssues ? "chevron.down" : "chevron.right")
                            .font(sf(9, weight: .semibold))
                        Text(L("已暂停项目 · 历史问题 (\(pausedProblems.count))", "Paused projects · old issues (\(pausedProblems.count))"))
                            .font(sf(10.5, weight: .semibold))
                        Spacer()
                    }
                    .foregroundStyle(palette.ink(0.55))
                }
                .buttonStyle(.plain)
                if state.showPausedIssues {
                    ForEach(pausedProblems) { issue in
                        issueCard(issue, now: now)
                    }
                }
            }
            .padding(.top, 2)
        }

        let others = state.orca.unreadPending
        if !others.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) { state.showUnreadDone.toggle() }
                        onRelayout()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: state.showUnreadDone ? "chevron.down" : "chevron.right")
                                .font(sf(9, weight: .semibold))
                            Text(L("近期已完成 / 未读 (\(others.count))", "Recent completions / unread (\(others.count))"))
                                .font(sf(10.5, weight: .semibold))
                        }
                        .foregroundStyle(palette.ink(0.6))
                    }
                    .buttonStyle(.plain)
                    Spacer()
                    Button {
                        OrcaMonitor.shared.dismissAllUnread()
                    } label: {
                        Text(L("全部已读", "Dismiss all"))
                            .font(sf(9.5, weight: .medium))
                            .foregroundStyle(palette.ink(0.65))
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Capsule().fill(palette.ink(0.07)))
                    }
                    .buttonStyle(.plain)
                }
                if state.showUnreadDone {
                    ForEach(others.prefix(5)) { item in
                        if item.kind == .botAlert {
                            botAlertRow(item)
                        } else {
                            pendingRow(item)
                        }
                    }
                }
            }
            .padding(.top, 4)
        }
    }

    private func issueCard(_ issue: NotchIssue, now: TimeInterval) -> some View {
        let isCrit = issue.severity == .critical
        let accent = isCrit ? palette.red : palette.orange
        let timeLabel: String = {
            if let note = issue.timeNote, !note.isEmpty { return note }
            if let since = issue.sinceAt, since > 0 {
                return L("已持续 ", "For ") + NotchPlainText.elapsedChinese(now - since)
            }
            return ""
        }()
        return VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(issue.categoryLabel)
                        .font(sf(9.5, weight: .bold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(accent.opacity(0.14)))
                        .foregroundStyle(accent)
                    Text(issue.projectOrSource)
                        .font(sf(11, weight: .bold))
                        .foregroundStyle(palette.ink(0.92))
                    Spacer(minLength: 4)
                    if !timeLabel.isEmpty {
                        Text(timeLabel)
                            .font(sf(10, design: .monospaced))
                            .foregroundStyle(palette.ink(0.54))
                    }
                }

                Text(issue.title)
                    .font(sf(11.5, weight: .semibold))
                    .foregroundStyle(palette.ink(0.95))
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)

                if !issue.detail.isEmpty {
                    Text(issue.detail)
                        .font(sf(10.5))
                        .foregroundStyle(palette.ink(0.68))
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !issue.options.isEmpty {
                    HStack(spacing: 5) {
                        ForEach(Array(issue.options.prefix(3).enumerated()), id: \.offset) { _, opt in
                            Text(opt)
                                .font(sf(9.5))
                                .foregroundStyle(palette.ink(0.75))
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(Capsule().fill(palette.ink(0.06)))
                                .lineLimit(1)
                        }
                    }
                }

                HStack(spacing: 6) {
                    if let pending = issue.orcaPendingItem, pending.kind == .inbox, let msgId = pending.messageId {
                        Button {
                            sendingMessageId = msgId
                            replyErrorMessageId = nil
                            OrcaMonitor.shared.quickConfirmInbox(messageId: msgId, reply: "确认，按此方案继续", environment: pending.environment) { ok in
                                sendingMessageId = nil
                                if !ok { replyErrorMessageId = msgId }
                            }
                        } label: {
                            Text(sendingMessageId == msgId ? "…" : L("确认继续", "Confirm"))
                                .font(sf(10, weight: .semibold))
                                .padding(.horizontal, 8).padding(.vertical, 3.5)
                                .background(Capsule().fill(palette.green.opacity(0.20)))
                                .foregroundStyle(palette.green)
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
                                .font(sf(10, weight: .medium))
                                .padding(.horizontal, 8).padding(.vertical, 3.5)
                                .background(Capsule().fill(palette.ink(0.08)))
                                .foregroundStyle(palette.ink(0.78))
                        }
                        .buttonStyle(.plain)
                    }

                    Button { onExecuteIssue(issue) } label: {
                        Text(issue.actionLabel)
                            .font(sf(10, weight: .semibold))
                            .padding(.horizontal, 9).padding(.vertical, 3.5)
                            .background(Capsule().fill(accent.opacity(0.15)))
                            .foregroundStyle(accent)
                    }
                    .buttonStyle(.plain)

                    if let docPath = issue.docPath, !docPath.isEmpty {
                        Button {
                            OrcaMonitor.shared.openFilePath(docPath)
                        } label: {
                            Text(L("打开文档", "Doc"))
                                .font(sf(10, weight: .medium))
                                .padding(.horizontal, 7).padding(.vertical, 3.5)
                                .background(Capsule().fill(palette.ink(0.07)))
                                .foregroundStyle(palette.ink(0.75))
                        }
                        .buttonStyle(.plain)
                        .help(docPath)
                    }

                    Spacer(minLength: 4)

                    if let botItem = issue.botAlertItem {
                        Button { OrcaMonitor.shared.snoozePending(botItem, duration: 900) } label: {
                            Text(L("15 分钟后提醒", "Snooze 15m"))
                                .font(sf(9.5, weight: .medium))
                                .padding(.horizontal, 7).padding(.vertical, 3.5)
                                .background(Capsule().fill(palette.ink(0.07)))
                                .foregroundStyle(palette.ink(0.68))
                        }
                        .buttonStyle(.plain)

                        Button { OrcaMonitor.shared.ackBotAlert(botItem) } label: {
                            Text(L("已读", "Read"))
                                .font(sf(9.5, weight: .medium))
                                .padding(.horizontal, 7).padding(.vertical, 3.5)
                                .background(Capsule().fill(palette.ink(0.07)))
                                .foregroundStyle(palette.ink(0.72))
                        }
                        .buttonStyle(.plain)
                    } else if let pending = issue.orcaPendingItem {
                        Button { OrcaMonitor.shared.dismissPending(pending) } label: {
                            Text(L("已读", "Ack"))
                                .font(sf(9.5, weight: .medium))
                                .padding(.horizontal, 7).padding(.vertical, 3.5)
                                .background(Capsule().fill(palette.ink(0.07)))
                                .foregroundStyle(palette.ink(0.72))
                        }
                        .buttonStyle(.plain)
                    } else {
                        Button { onDismissLocalIssue(issue) } label: {
                            Text(L("已知晓", "Dismiss"))
                                .font(sf(9.5, weight: .medium))
                                .padding(.horizontal, 7).padding(.vertical, 3.5)
                                .background(Capsule().fill(palette.ink(0.07)))
                                .foregroundStyle(palette.ink(0.72))
                        }
                        .buttonStyle(.plain)
                    }
                }

                if let pending = issue.orcaPendingItem, let msgId = pending.messageId, replyingMessageId == msgId {
                    HStack(spacing: 5) {
                        TextField(L("输入回复并回车…", "Type reply & Enter…"), text: $replyText)
                            .textFieldStyle(.roundedBorder)
                            .font(sf(10.5))
                            .onSubmit { submitReply(msgId: msgId, environment: pending.environment) }
                        Button(L("发送", "Send")) { submitReply(msgId: msgId, environment: pending.environment) }
                            .font(sf(10, weight: .semibold))
                            .buttonStyle(.plain)
                    }
                    if replyErrorMessageId == msgId {
                        Text(L("发送失败", "Send failed"))
                            .font(sf(9.5, weight: .semibold))
                            .foregroundStyle(palette.red)
                    }
                }
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(palette.card))
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(accent)
                .frame(width: 3.5)
                .padding(.vertical, 7)
                .padding(.leading, 6)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(isCrit ? accent.opacity(0.28) : palette.cardStroke, lineWidth: 0.75)
        )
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
                    .font(sf(9.5, weight: .bold))
                    .lineLimit(1)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(tint.opacity(0.16)))
                    .foregroundStyle(tint)
                if let proj = info?.project, !proj.isEmpty {
                    Text(proj)
                        .font(sf(9.5, weight: .semibold))
                        .lineLimit(1)
                        .padding(.horizontal, 5.5).padding(.vertical, 1.5)
                        .background(Capsule().fill(palette.ink(0.08)))
                        .foregroundStyle(palette.ink(0.75))
                }
                Text(kindText)
                    .font(sf(9, weight: .bold))
                    .lineLimit(1)
                    .padding(.horizontal, 5).padding(.vertical, 1.5)
                    .background(Capsule().fill(kindColor.opacity(0.15)))
                    .foregroundStyle(kindColor)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        if let badge = info?.badge, !badge.isEmpty {
                            Text(badge)
                                .font(sf(10, weight: .bold))
                                .foregroundStyle(item.isUrgentBotAlert ? palette.alert : palette.ink(0.6))
                        }
                        Text(item.title)
                            .font(sf(11, weight: .semibold))
                            .foregroundStyle(palette.ink(0.94))
                            .lineLimit(1)
                    }
                    if !item.preview.isEmpty {
                        Text(item.preview)
                            .font(sf(10))
                            .foregroundStyle(palette.ink(0.65))
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 4)
                HStack(spacing: 4) {
                    Button { openBotAlert(item) } label: {
                        Text(L(item.isUrgentBotAlert ? "去讨论" : "跳转", "Open"))
                            .font(sf(9.5, weight: .semibold))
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
                                .font(sf(9.5, weight: .medium))
                                .padding(.horizontal, 6).padding(.vertical, 3)
                                .background(Capsule().fill(palette.ink(0.07)))
                                .foregroundStyle(palette.ink(0.75))
                        }
                        .buttonStyle(.plain)
                        .help(filePath)
                    }
                    Button { OrcaMonitor.shared.snoozePending(item, duration: 900) } label: {
                        Text(L("15 分钟后", "15m"))
                            .font(sf(9.5, weight: .medium))
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(Capsule().fill(palette.ink(0.07)))
                            .foregroundStyle(palette.ink(0.68))
                    }
                    .buttonStyle(.plain)
                    .help(L("15 分钟后再提醒我", "Snooze for 15 minutes"))
                    Button { OrcaMonitor.shared.ackBotAlert(item) } label: {
                        Text(L("已读", "Read"))
                            .font(sf(9.5, weight: .medium))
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
                            .font(sf(9.5))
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

    // Core projects: one card per project (fuses MainlineMonitor .agy_ops anchors + OrcaMonitor tasks / agent reports).
    private typealias ProjectCard = NotchHUDController.ProjectCard

    private func projectCards() -> [ProjectCard] {
        NotchHUDController.projectCards(
            from: state.orca,
            runningTasks: state.runningTasks,
            mainline: state.mainline ?? MainlineMonitor.shared.root,
            pausedProjects: state.pausedProjects
        )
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
        let isPaused = (c.pausedReason != nil)
        let (label, tint): (String, Color) = isPaused
            ? (L("已暂停（主人决定）", "Paused (owner)"), palette.ink(0.55))
            : projectStatusText(c.status)
        let isRealBlocker = !isPaused && (c.status == .blocked || c.status == .failed)
        let hasTasks = !isPaused && !c.runningTasks.isEmpty
        let isExpanded = hasTasks && (isStaticPreview || !collapsedProjectKeys.contains(c.id))

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Circle().fill(isPaused ? palette.ink(0.35) : tint).frame(width: 7, height: 7).padding(.top, 4.5)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(c.name)
                            .font(sf(11.5, weight: .semibold))
                            .foregroundStyle(palette.ink(0.94))
                            .lineLimit(1)
                        if !isPaused && c.mac > 0 {
                            Text("Mac \(c.mac)")
                                .font(sf(9, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 4.5).padding(.vertical, 1)
                                .background(Capsule().fill(palette.green.opacity(0.13)))
                                .foregroundStyle(palette.green)
                        }
                        if !isPaused && c.wsl > 0 {
                            Text("WSL \(c.wsl)")
                                .font(sf(9, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 4.5).padding(.vertical, 1)
                                .background(Capsule().fill(palette.cyan.opacity(0.13)))
                                .foregroundStyle(palette.cyan)
                        }
                        Spacer(minLength: 4)
                        Text(label)
                            .font(sf(9.5, weight: .semibold))
                            .foregroundStyle(tint)
                        if !isPaused, let fresh = Optional(formatFreshness(c.lastAt, now: now)), !fresh.isEmpty {
                            Text(fresh)
                                .font(sf(9, design: .monospaced))
                                .foregroundStyle(palette.ink(0.42))
                        }
                        if hasTasks {
                            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                .font(sf(8.5, weight: .semibold))
                                .foregroundStyle(palette.ink(0.45))
                        }
                    }
                    Text(c.action)
                        .font(sf(10.5))
                        .foregroundStyle(palette.ink(isPaused ? 0.56 : 0.72))
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                    if let b = c.blocker, !b.isEmpty {
                        HStack(alignment: .top, spacing: 4) {
                            if isRealBlocker {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(sf(8.5, weight: .bold))
                                    .padding(.top, 2)
                            }
                            Text(isRealBlocker ? b : L("当前瓶颈：", "Bottleneck: ") + b)
                                .lineLimit(nil)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .font(sf(10, weight: isRealBlocker ? .medium : .regular))
                        .foregroundStyle(isRealBlocker ? palette.red : palette.ink(0.58))
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if hasTasks {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        if collapsedProjectKeys.contains(c.id) {
                            collapsedProjectKeys.remove(c.id)
                        } else {
                            collapsedProjectKeys.insert(c.id)
                        }
                    }
                } else if let t = c.focus {
                    OrcaMonitor.shared.focusTask(t)
                    onFocusDone()
                }
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(c.runningTasks) { task in
                        let plain = NotchPlainText.plainRunningTaskTitle(task)
                        let hostBadge: String = {
                            if task.host != .mac { return "WSL" }
                            return (task.source == .orcaAgent || task.source == .orcaWorker) ? L("Mac 会话", "Mac Session") : L("Mac 后台", "Mac BG")
                        }()
                        let ageText = task.startedAt.map { NotchPlainText.elapsedChinese(now - $0) }
                            ?? formatFreshness(task.lastActivityAt, now: now)
                        HStack(alignment: .center, spacing: 6) {
                            Circle().fill(palette.green).frame(width: 5, height: 5)
                            Text(hostBadge)
                                .font(sf(8.5, weight: .semibold))
                                .padding(.horizontal, 5).padding(.vertical, 1.5)
                                .background(Capsule().fill((task.host != .mac ? palette.cyan : palette.green).opacity(0.13)))
                                .foregroundStyle(task.host != .mac ? palette.cyan : palette.green)
                            Text(plain.label)
                                .font(sf(10, weight: .semibold))
                                .foregroundStyle(palette.ink(0.88))
                                .lineLimit(1)
                            Text(plain.detail)
                                .font(sf(10))
                                .foregroundStyle(palette.ink(0.62))
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if !ageText.isEmpty {
                                Text(ageText)
                                    .font(sf(9, design: .monospaced))
                                    .foregroundStyle(palette.ink(0.45))
                            }
                            if task.terminalHandle != nil || task.worktreeId != nil || task.paneKey != nil {
                                Button {
                                    OrcaMonitor.shared.focusTask(task)
                                    onFocusDone()
                                } label: {
                                    Text(L("打开", "Open"))
                                        .font(sf(9, weight: .semibold))
                                        .padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(Capsule().fill(palette.ink(0.08)))
                                        .foregroundStyle(palette.ink(0.75))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 7).padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(palette.ink(0.035)))
                    }
                }
                .padding(.leading, 14)
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(palette.card))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(isRealBlocker ? palette.red.opacity(0.28) : palette.cardStroke, lineWidth: 0.75))
    }

    // MARK: Tab 2 — Projects (Merged Cards + Collapsible Observability Console)

    @ViewBuilder
    private var projectsTab: some View {
        if isStaticPreview {
            projectsTabContent(now: Date().timeIntervalSince1970)
        } else {
            TimelineView(liveTicker) { ctx in
                projectsTabContent(now: ctx.date.timeIntervalSince1970)
            }
        }
    }

    @ViewBuilder
    private func projectsTabContent(now: TimeInterval) -> some View {
        let cards = projectCards()
        if isStaticPreview {
            VStack(alignment: .leading, spacing: 7) {
                projectsListBody(cards: Array(cards.prefix(4)), now: now)
            }
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .clipped()
        } else {
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 8) {
                    projectsListBody(cards: cards, now: now)
                }
                .padding(.vertical, 2)
            }
        }
    }

    @ViewBuilder
    private func projectsListBody(cards: [ProjectCard], now: TimeInterval) -> some View {
        HStack(spacing: 6) {
            Text(L("正在运行", "Running Now"))
                .font(sf(11.5, weight: .semibold))
                .foregroundStyle(palette.ink(0.9))
            Text(L("在跑 \(state.runningTasks.count) 项", "\(state.runningTasks.count) running"))
                .font(sf(10, weight: .semibold))
                .foregroundStyle(state.runningTasks.isEmpty ? palette.ink(0.5) : palette.green)
            if state.orca.blockedTaskCount > 0 {
                Text(L("卡住 \(state.orca.blockedTaskCount)", "\(state.orca.blockedTaskCount) blocked"))
                    .font(sf(10, weight: .medium))
                    .foregroundStyle(palette.red)
            }
            Spacer()
            Button { OrcaMonitor.shared.refreshNow(includeRemote: true) } label: {
                HStack(spacing: 3) {
                    Image(systemName: "arrow.clockwise")
                    Text(L("刷新", "Refresh"))
                }
                .font(sf(10, weight: .medium))
                .foregroundStyle(palette.ink(0.65))
                .padding(.horizontal, 7).padding(.vertical, 3)
                .background(Capsule().fill(palette.ink(0.07)))
            }
            .buttonStyle(.plain)
        }

        if !state.orca.anyReachable && cards.isEmpty {
            Text(L("Orca 与远端探针均离线", "Orca and remote probes offline"))
                .font(sf(10.5))
                .foregroundStyle(palette.orange)
                .padding(.vertical, 6)
        } else if cards.isEmpty {
            Text(L("暂无运行中或待确认项目", "No active projects right now"))
                .font(sf(10.5))
                .foregroundStyle(palette.ink(0.5))
                .padding(.vertical, 6)
        } else {
            ForEach(cards) { card in
                projectCardRow(card, now: now)
            }
        }

        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { state.showTaskDetails.toggle() }
                onRelayout()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: state.showTaskDetails ? "chevron.down" : "chevron.right")
                    Text(L("任务观测台（车道详情与原始日志）", "Task Console (lanes & raw logs)"))
                    Spacer()
                }
                .font(sf(11, weight: .medium))
                .foregroundStyle(palette.ink(0.78))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if state.showTaskDetails {
                MainlineBoardView()
                    .padding(4)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.ink(0.03)))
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

    private var taskDetailList: some View {
        let now = Date().timeIntervalSince1970
        let items = filteredTasks()
        return VStack(alignment: .leading, spacing: 5) {
            if items.isEmpty {
                Text(L("这个筛选条件下没有任务", "No tasks match current filter"))
                    .font(sf(11))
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
                    .font(sf(9.5, weight: .semibold))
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
            Text(col.label).font(sf(10, weight: .semibold))
            if let ms = col.latencyMs {
                Text("\(ms)ms")
                    .font(sf(9, design: .monospaced))
                    .foregroundStyle(palette.ink(0.48))
            }
            Text(col.detail)
                .font(sf(9.5))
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
                    .font(sf(10))
                    .foregroundStyle(palette.orange)
                Text(alertMessages.joined(separator: " · "))
                    .font(sf(10, weight: .medium))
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
                        .font(sf(10, weight: sel ? .semibold : .medium))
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
                .font(sf(9.5, weight: .semibold))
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
                .font(sf(9.5, design: .monospaced))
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
                            .font(sf(10.5))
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
                    .font(sf(10, weight: .semibold))
                    .lineLimit(1)
                if let r7 = pool.remaining7d, let r5 = pool.remaining5h, r5 < r7 {
                    Text(L("5 小时 \(r5)%", "5h \(r5)%"))
                        .font(sf(9, design: .monospaced))
                        .foregroundStyle(palette.quota(r5))
                } else if let staleAge {
                    Text(NotchPlainText.elapsedChinese(TimeInterval(staleAge)) + L("前", " ago"))
                        .font(sf(8.5))
                        .foregroundStyle(palette.ink(0.42))
                }
                Spacer(minLength: 2)
                Text(pool.primaryRemaining.map { "\($0)%" } ?? "—")
                    .font(sf(10, weight: .bold, design: .monospaced))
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
              + (pool.resetText.isEmpty ? "" : " · " + L("\(pool.resetText) 后重置", "Resets in \(pool.resetText)"))
              + (staleAge.map { " · " + L("读数于 ", "sampled ") + NotchPlainText.elapsedChinese(TimeInterval($0)) + L("前", " ago") } ?? ""))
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
                        .font(sf(11, weight: .semibold))
                        .foregroundStyle(palette.ink(0.95))
                        .lineLimit(1)
                    if !item.subtitle.isEmpty {
                        Text(item.subtitle)
                            .font(sf(9.5))
                            .foregroundStyle(palette.ink(0.48))
                            .lineLimit(1)
                    }
                    if !item.preview.isEmpty {
                        Text(item.preview)
                            .font(sf(10))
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
                                    .font(sf(9.5, weight: .semibold))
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
                                    .font(sf(9.5, weight: .medium))
                                    .padding(.horizontal, 6).padding(.vertical, 2.5)
                                    .background(Capsule().fill(palette.ink(0.10)))
                            }
                            .buttonStyle(.plain)
                        }
                        if replyErrorMessageId == msgId {
                            Text(L("发送失败", "Send failed"))
                                .font(sf(9, weight: .semibold))
                                .foregroundStyle(palette.tone(Color(red: 1.0, green: 0.42, blue: 0.42)))
                        } else if item.worktreeId != nil || item.paneKey != nil {
                            Button {
                                OrcaMonitor.shared.focusItem(item)
                                onFocusDone()
                            } label: {
                                Text(L("跳 Orca", "Focus"))
                                    .font(sf(9))
                                    .foregroundStyle(palette.ink(0.52))
                            }
                            .buttonStyle(.plain)
                        }
                    } else {
                        HStack(spacing: 4) {
                            if item.kind == .botAlert {
                                Button { openBotAlert(item) } label: {
                                    Text(L("跳转", "Open"))
                                        .font(sf(9.5, weight: .semibold))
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
                                        .font(sf(9.5, weight: .semibold))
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
                                    .font(sf(9.5, weight: .medium))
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
                        .font(sf(10.5))
                        .onSubmit { submitReply(msgId: msgId, environment: item.environment) }
                    Button(L("发送", "Send")) { submitReply(msgId: msgId, environment: item.environment) }
                        .font(sf(10, weight: .semibold))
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
        if s < 60 { return L("\(s) 秒", "\(s)s") }
        if s < 3600 { return L("\(s / 60) 分 \(s % 60) 秒", "\(s / 60)m\(String(format: "%02d", s % 60))s") }
        return L("\(s / 3600) 小时 \((s % 3600) / 60) 分", "\(s / 3600)h\(String(format: "%02d", (s % 3600) / 60))m")
    }

    private func formatFreshness(_ ts: TimeInterval?, now: TimeInterval) -> String {
        guard let ts, ts > 0 else { return "" }
        let age = max(0, Int(now - ts))
        if age < 30 { return L("刚刚", "now") }
        if age < 60 { return L("\(age) 秒前", "\(age)s ago") }
        if age < 3600 { return L("\(age / 60) 分钟前", "\(age / 60)m ago") }
        if age < 86400 { return L("\(age / 3600) 小时前", "\(age / 3600)h ago") }
        return L("\(age / 86400) 天前", "\(age / 86400)d ago")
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
                    .font(sf(8.5, weight: .bold))
                    .padding(.horizontal, 4.5).padding(.vertical, 1.5)
                    .background(Capsule().fill(badgeColor.opacity(0.20)))
                    .foregroundStyle(badgeColor)

                Text(task.project)
                    .font(sf(10.5, weight: .semibold))
                    .foregroundStyle(palette.ink(0.95))
                    .lineLimit(1)

                if !task.title.isEmpty && task.title != task.project {
                    Text(task.title)
                        .font(sf(10))
                        .foregroundStyle(palette.ink(0.68))
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if !task.agentOrModel.isEmpty {
                    Text(task.agentOrModel)
                        .font(sf(8.5, weight: .medium, design: .monospaced))
                        .padding(.horizontal, 4.5).padding(.vertical, 1)
                        .background(Capsule().fill(palette.ink(0.08)))
                        .foregroundStyle(palette.ink(0.75))
                        .lineLimit(1)
                }

                if !elapsedText.isEmpty && task.status == .running {
                    Text(elapsedText)
                        .font(sf(9, design: .monospaced))
                        .foregroundStyle(palette.ink(0.55))
                }

                if canFocusOrca && !isExpanded {
                    Button {
                        OrcaMonitor.shared.focusTask(task)
                        onFocusDone()
                    } label: {
                        Text(L("查看", "View"))
                            .font(sf(9, weight: .medium))
                            .padding(.horizontal, 5.5).padding(.vertical, 1.5)
                            .background(Capsule().fill(palette.ink(0.10)))
                    }
                    .buttonStyle(.plain)
                }

                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(sf(8.5, weight: .semibold))
                    .foregroundStyle(palette.ink(0.45))
            }

            HStack(spacing: 6) {
                Text(task.phaseText.isEmpty ? task.status.rawValue : task.phaseText)
                    .font(sf(compact ? 9.5 : 10))
                    .foregroundStyle(task.status == .blocked || task.status == .failed ? palette.tone(Color(red: 1.0, green: 0.56, blue: 0.50)) : palette.ink(0.64))
                    .lineLimit(compact ? 1 : 2)

                Spacer(minLength: 4)

                if let rss = task.rssMB, !compact {
                    Text(String(format: "%.0fM", rss))
                        .font(sf(8.5, design: .monospaced))
                        .foregroundStyle(palette.ink(0.45))
                }

                if stale, let act = task.lastActivityAt {
                    let mins = max(1, Int((now - act) / 60))
                    Text(L("静默 \(mins) 分钟", "Silent \(mins)m"))
                        .font(sf(8.5, weight: .bold))
                        .padding(.horizontal, 4.5).padding(.vertical, 1)
                        .background(Capsule().fill(palette.orange.opacity(0.24)))
                        .foregroundStyle(palette.orange)
                } else if !freshText.isEmpty {
                    Text(freshText)
                        .font(sf(8.5, design: .monospaced))
                        .foregroundStyle(palette.ink(0.45))
                }
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: 4) {
                    if !task.logTail.isEmpty {
                        Text(task.logTail)
                            .font(sf(9, design: .monospaced))
                            .foregroundStyle(palette.ink(0.82))
                            .lineLimit(compact ? 4 : 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(5)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(palette.isLight ? palette.ink(0.05) : Color.black.opacity(0.32)))
                    }

                    HStack(spacing: 6) {
                        if let pid = task.pid {
                            Text("PID \(pid)")
                                .font(sf(8.5, design: .monospaced))
                                .foregroundStyle(palette.ink(0.48))
                        }
                        if let rss = task.rssMB {
                            Text(String(format: "%.0f MB", rss))
                                .font(sf(8.5, design: .monospaced))
                                .foregroundStyle(palette.ink(0.48))
                        }
                        if let cwd = task.cwd, !cwd.isEmpty {
                            Text(cwd)
                                .font(sf(8.5, design: .monospaced))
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
                                    .font(sf(9, weight: .semibold))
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
                                    .font(sf(9, weight: .semibold))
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

    // MARK: Tab 3 — Quotas & Spend (Chinese 7d/5h + Today API-Equivalent Spend + Device Breakdown)

    @ViewBuilder
    private var quotasTab: some View {
        if isStaticPreview {
            VStack(alignment: .leading, spacing: 6) {
                quotasTabBody
            }
            .frame(maxWidth: .infinity, maxHeight: 374, alignment: .topLeading)
            .clipped()
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 7) {
                    quotasTabBody
                }
            }
        }
    }

    @ViewBuilder
    private var quotasTabBody: some View {
        if state.quota.todayTokensText != "0" || !state.quota.todayCostText.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(L("今日 API 等价花费", "Today API-Equivalent Spend"))
                        .font(sf(10.5, weight: .semibold))
                        .foregroundStyle(palette.ink(0.66))
                    Spacer()
                    Text(L("\(state.quota.todayTokensText) token", "\(state.quota.todayTokensText) tokens")
                         + (state.quota.todayTurns > 0 ? L(" · \(state.quota.todayTurns) 次对话", " · \(state.quota.todayTurns) req") : ""))
                        .font(sf(10, design: .monospaced))
                        .foregroundStyle(palette.ink(0.56))
                }
                HStack(alignment: .center, spacing: 10) {
                    if !state.quota.todayCostText.isEmpty {
                        Text(state.quota.todayCostText)
                            .font(sf(18, weight: .bold, design: .rounded))
                            .foregroundStyle(palette.ink(0.95))
                    }
                    if !state.quota.todayToolShares.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(state.quota.todayToolShares) { share in
                                HStack(spacing: 4) {
                                    Circle().fill(share.tint).frame(width: 5, height: 5)
                                    Text(share.tool)
                                        .font(sf(9.5, weight: .medium))
                                        .foregroundStyle(palette.ink(0.70))
                                    Text(share.amountText)
                                        .font(sf(9.5, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(palette.ink(0.90))
                                }
                                .padding(.horizontal, 6).padding(.vertical, 2.5)
                                .background(Capsule().fill(palette.ink(0.05)))
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                if state.quota.todayHourlyCurve.count > 1, (state.quota.todayHourlyCurve.max() ?? 0) > 0 {
                    Sparkline(values: state.quota.todayHourlyCurve, tint: palette.accent, lineWidth: 1.4)
                        .frame(height: 14)
                        .clipped()
                }
                if !state.quota.todayTokenShares.isEmpty {
                    HStack(spacing: 5) {
                        Text(L("Token", "Tokens"))
                            .font(sf(9.5, weight: .semibold))
                            .foregroundStyle(palette.ink(0.50))
                        ForEach(state.quota.todayTokenShares.prefix(5)) { item in
                            HStack(spacing: 3.5) {
                                Circle().fill(item.tint).frame(width: 4.5, height: 4.5)
                                Text(item.tool)
                                    .font(sf(9.5, weight: .medium))
                                    .foregroundStyle(palette.ink(0.72))
                                    .lineLimit(1)
                                Text(item.tokensText)
                                    .font(sf(9.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(palette.ink(0.90))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 5.5).padding(.vertical, 2)
                            .background(Capsule().fill(palette.ink(0.045)))
                            .help(L("\(item.tool) 今日 \(item.tokensText) token", "\(item.tool) today: \(item.tokensText) tokens"))
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(palette.card))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.cardStroke, lineWidth: 0.75))
        }

        if !state.quota.pools.isEmpty {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 5) {
                ForEach(state.quota.pools) { pool in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Circle().fill(pool.tint).frame(width: 5.5, height: 5.5)
                            Text(NotchPlainText.poolDisplayName(pool))
                                .font(sf(10.5, weight: .semibold))
                                .foregroundStyle(palette.ink(0.94))
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            if !pool.resetText.isEmpty {
                                Text(L("\(pool.resetText) 后重置", "Resets in \(pool.resetText)"))
                                    .font(sf(9))
                                    .foregroundStyle(palette.ink(0.50))
                                    .lineLimit(1)
                            }
                        }
                        if let r7 = pool.remaining7d {
                            windowBar(label: L("7 天", "7d"), pct: r7)
                        }
                        if let r5 = pool.remaining5h {
                            windowBar(label: L("5 小时", "5h"), pct: r5)
                        }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 5.5)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(palette.card))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.cardStroke, lineWidth: 0.75))
                }
            }
        }

        if !state.quota.deviceRows.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text(L("今日设备与工具明细", "Today by Device & CLI"))
                    .font(sf(10.5, weight: .semibold))
                    .foregroundStyle(palette.ink(0.72))
                ForEach(state.quota.deviceRows.prefix(isStaticPreview ? 3 : 8)) { row in
                    HStack(spacing: 7) {
                        Circle().fill(row.tint).frame(width: 5, height: 5)
                        Text(row.label)
                            .font(sf(10.5, weight: .medium))
                            .lineLimit(1)
                        Spacer()
                        Text(L("\(row.turns) 次", "\(row.turns) req"))
                            .font(sf(9.5, design: .monospaced))
                            .foregroundStyle(palette.ink(0.48))
                        Text(row.tokensText)
                            .font(sf(10.5, weight: .semibold, design: .monospaced))
                            .frame(width: round(56 * colScale), alignment: .trailing)
                        if !row.costText.isEmpty {
                            Text(row.costText)
                                .font(sf(10, design: .monospaced))
                                .foregroundStyle(palette.ink(0.68))
                                .frame(width: round(52 * colScale), alignment: .trailing)
                        }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(palette.card))
                }
            }
        }

        VStack(alignment: .leading, spacing: 3) {
            Text(L("本机与远程算力状态", "Host Vitals"))
                .font(sf(10.5, weight: .semibold))
                .foregroundStyle(palette.ink(0.72))
            HStack(spacing: 12) {
                NotchVitalsFooter(store: vitals, palette: palette)
                if let wsl = state.orca.wslSummary {
                    if wsl.reachable {
                        HStack(spacing: 5) {
                            Text("WSL").foregroundStyle(palette.cyan)
                            if let mf = wsl.memFreeGB {
                                Text(L("可用内存 \(String(format: "%.1fG", mf))", "\(String(format: "%.1fG", mf))"))
                            }
                            if let df = wsl.scratchDiskFreeGB ?? wsl.rootDiskFreeGB {
                                Text("·").foregroundStyle(palette.ink(0.3))
                                Text(L("磁盘余 \(String(format: "%.0fG", df))", "\(String(format: "%.0fG", df))"))
                            }
                            if let ld = wsl.load1m {
                                Text("·").foregroundStyle(palette.ink(0.3))
                                Text(L("负载 \(String(format: "%.1f", ld))", "Load \(String(format: "%.1f", ld))"))
                            }
                        }
                        .help(wslSummaryTooltip(wsl))
                    } else {
                        HStack(spacing: 4) {
                            Text("WSL").foregroundStyle(palette.orange)
                            Text(wsl.error ?? L("离线", "Offline")).foregroundStyle(palette.orange.opacity(0.85))
                        }
                    }
                }
            }
            .font(sf(9.5, weight: .medium))
            .foregroundStyle(palette.ink(0.60))
        }
        .padding(.top, 2)
    }

    private func windowBar(label: String, pct: Int) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(sf(9.5, weight: .medium))
                .foregroundStyle(palette.ink(0.55))
                .frame(width: round(34 * colScale), alignment: .leading)
            Capsule().fill(palette.ink(0.10))
                .frame(height: 4)
                .overlay(alignment: .leading) {
                    Capsule().fill(palette.quota(pct))
                        .scaleEffect(x: max(0.02, min(1, CGFloat(pct) / 100.0)), y: 1, anchor: .leading)
                }
            Text("\(pct)%")
                .font(sf(9.5, weight: .bold, design: .monospaced))
                .foregroundStyle(palette.quota(pct))
                .frame(width: round(32 * colScale), alignment: .trailing)
        }
    }

    // MARK: Tab 4 — Unified Tools (Model Check / Accounts / Fans & Hardware / Network)

    private var toolsTab: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                ForEach(NotchToolSection.allCases) { sec in
                    let sel = (state.activeToolSection == sec)
                    Button {
                        withAnimation(.easeInOut(duration: 0.14)) { state.activeToolSection = sec }
                    } label: {
                        Text(sec.label)
                            .font(sf(10, weight: sel ? .semibold : .medium))
                            .padding(.horizontal, 8).padding(.vertical, 3.5)
                            .background(Capsule().fill(sel ? palette.selectedFill(0.20) : palette.ink(0.06)))
                            .foregroundStyle(sel ? palette.selectedInk : palette.ink(0.65))
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Button { onQuit() } label: {
                    Text(L("退出 VibeDeck", "Quit"))
                        .font(sf(9.5, weight: .medium))
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Capsule().fill(palette.ink(0.07)))
                        .foregroundStyle(palette.ink(0.65))
                }
                .buttonStyle(.plain)
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 8) {
                    switch state.activeToolSection {
                    case .health:
                        toolsHealthSection
                    case .accounts:
                        toolsAccountsSection
                    case .system:
                        toolsSystemSection
                    case .network:
                        NetworkTabView(
                            snapshot: NetworkScanner.shared.snapshot(),
                            onRetest: { NetworkScanner.shared.forceRefresh() },
                            width: 632
                        )
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private var toolsHealthSection: some View {
        let h = state.health
        let now = Date().timeIntervalSince1970
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Image(systemName: h.status.symbol)
                    .font(sf(15, weight: .semibold))
                    .foregroundStyle(h.status.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(h.status.label)
                        .font(sf(12, weight: .bold))
                        .foregroundStyle(palette.ink(0.95))
                    Text(NotchPlainText.sanitize(h.headline, maxLen: 160))
                        .font(sf(10.5))
                        .foregroundStyle(palette.ink(0.68))
                        .fixedSize(horizontal: false, vertical: true)
                    if h.sessionsScanned > 0 {
                        Text(L("近 48 小时已扫描 \(h.sessionsScanned) 个会话 · \(h.turnsScanned) 轮对话", "Last 48h: \(h.sessionsScanned) sessions · \(h.turnsScanned) turns"))
                            .font(sf(9.5))
                            .foregroundStyle(palette.ink(0.50))
                    }
                }
                Spacer()
                Button { onRefreshHealth() } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.clockwise")
                        Text(L("重新检测", "Recheck"))
                    }
                    .font(sf(10, weight: .medium))
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Capsule().fill(palette.ink(0.08)))
                    .foregroundStyle(palette.ink(0.75))
                }
                .buttonStyle(.plain)
            }
            .padding(9)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(palette.card))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.cardStroke, lineWidth: 0.75))

            if h.findings.isEmpty {
                Text(L("暂未发现模型替换或推理降级记录。", "No model replacement or tier degradation found."))
                    .font(sf(10.5))
                    .foregroundStyle(palette.ink(0.62))
                    .padding(8)
            } else {
                ForEach(h.findings.prefix(6)) { f in
                    HStack(alignment: .top, spacing: 7) {
                        Image(systemName: f.severity.symbol)
                            .font(sf(10.5, weight: .semibold))
                            .foregroundStyle(f.severity.tint)
                            .padding(.top, 2)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(NotchPlainText.sanitize(f.title, maxLen: 100))
                                    .font(sf(10.5, weight: .semibold))
                                    .foregroundStyle(palette.ink(0.92))
                                Spacer()
                                Text(formatFreshness(f.timestamp, now: now))
                                    .font(sf(9))
                                    .foregroundStyle(palette.ink(0.48))
                            }
                            if !f.detail.isEmpty {
                                Text(NotchPlainText.sanitize(f.detail, maxLen: 140))
                                    .font(sf(10))
                                    .foregroundStyle(palette.ink(0.65))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(palette.card))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(palette.cardStroke, lineWidth: 0.6))
                }
            }
        }
    }

    private var toolsAccountsSection: some View {
        let now = Date().timeIntervalSince1970
        let presences = AccountPresentation.latestPresence(state.scanReport.accountPresence)
        let monitored = AccountPresentation.monitoredLoginDevices()
        return VStack(alignment: .leading, spacing: 6) {
            if presences.isEmpty {
                Text(L("等待首次账号状态扫描完成…", "Waiting for account sign-in scan…"))
                    .font(sf(10.5))
                    .foregroundStyle(palette.ink(0.58))
                    .padding(8)
            } else {
                ForEach(presences) { p in
                    let dev = p.deviceID == "local" ? L("本机", "Local") : RemoteCollector.displayName(for: p.deviceID)
                    let ok = AccountPresentation.isConfirmedLogin(p, now: now)
                    let isIdleCloud = !monitored.contains(p.deviceID) && !ok
                    let subtitle: String = {
                        if !AccountPresentation.isCurrent(p, now: now) {
                            return isIdleCloud
                                ? L("已预留云端接口，当前暂无运行工具", "Cloud hook ready; no active CLI")
                                : L("登录状态已过期，等待设备更新", "Login status stale; awaiting update")
                        }
                        if p.method == "token" {
                            return L("已通过代理 / 令牌接入", "Connected via proxy / token")
                        }
                        if isIdleCloud {
                            return L("已预留云端接口，当前暂无运行工具", "Cloud hook ready; no active CLI")
                        }
                        return p.basis.label
                    }()
                    let dotColor = ok ? palette.green : (isIdleCloud ? palette.ink(0.35) : palette.orange)
                    let statusText = ok ? L("已确认", "Confirmed") : (isIdleCloud ? L("云端空闲", "Cloud idle") : p.state.label)
                    HStack(spacing: 8) {
                        Circle().fill(dotColor).frame(width: 6, height: 6)
                        VStack(alignment: .leading, spacing: 1.5) {
                            Text("\(p.tool) · \(dev)")
                                .font(sf(11, weight: .semibold))
                                .foregroundStyle(palette.ink(0.92))
                            Text(subtitle)
                                .font(sf(9.5))
                                .foregroundStyle(palette.ink(0.58))
                        }
                        Spacer()
                        Text(statusText)
                            .font(sf(10, weight: .semibold))
                            .foregroundStyle(ok ? palette.green : (isIdleCloud ? palette.ink(0.55) : palette.orange))
                        if p.sampledAt > 0 {
                            Text(formatFreshness(p.sampledAt, now: now))
                                .font(sf(9))
                                .foregroundStyle(palette.ink(0.45))
                        }
                    }
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(palette.card))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(palette.cardStroke, lineWidth: 0.6))
                }
            }
        }
    }

    private var toolsSystemSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            FanControlCard().id(config.fontScale)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(palette.card))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(palette.cardStroke, lineWidth: 0.75))

            let r = state.scanReport
            if r.totalMemoryGB > 0 || r.totalOrphanCount > 0 {
                HStack(spacing: 10) {
                    if r.totalMemoryGB > 0 {
                        Text(L("可用内存 \(r.freePercentage)% · 磁盘可用 \(String(format: "%.0f GB", r.diskFreeGB))", "Free Mem \(r.freePercentage)% · Disk \(String(format: "%.0f GB", r.diskFreeGB))"))
                            .font(sf(10))
                            .foregroundStyle(palette.ink(0.68))
                    }
                    Spacer()
                    if r.totalOrphanCount > 0 {
                        Button { onCleanOrphans() } label: {
                            Text(L("清理 \(r.totalOrphanCount) 个断链进程", "Clean \(r.totalOrphanCount) orphans"))
                                .font(sf(10, weight: .semibold))
                                .padding(.horizontal, 8).padding(.vertical, 3.5)
                                .background(Capsule().fill(palette.orange.opacity(0.16)))
                                .foregroundStyle(palette.orange)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 9).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(palette.card))
            }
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
                Text(L("主题", "Theme")).font(sf(10.5)).foregroundStyle(palette.ink(0.58)).frame(width: round(48 * colScale), alignment: .leading)
                ForEach(NotchSurface.allCases) { sf in
                    chipButton(sf.label, selected: config.surface == sf) { config.surface = sf }
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 7) {
                Text(L("强调色", "Accent")).font(sf(10.5)).foregroundStyle(palette.ink(0.58)).frame(width: round(48 * colScale), alignment: .leading)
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
                    .font(sf(10))
                    .controlSize(.mini)
                    .fixedSize()
                Spacer()
                Text(L("背景", "Background")).font(sf(10.5)).foregroundStyle(palette.ink(0.58))
                ColorPicker("", selection: customBackgroundBinding, supportsOpacity: false)
                    .labelsHidden()
                    .controlSize(.mini)
                if !config.customBackgroundHex.isEmpty {
                    chipButton(L("恢复主题底色", "Reset"), selected: false) { config.customBackgroundHex = "" }
                }
            }
            HStack(spacing: 8) {
                Text(L("面板", "Panel")).font(sf(10.5)).foregroundStyle(palette.ink(0.58)).frame(width: round(48 * colScale), alignment: .leading)
                Slider(value: $config.panelOpacity, in: 0.80...1.0)
                    .controlSize(.mini)
                    .frame(width: 110)
                Text("\(Int(round(config.panelOpacity * 100)))%")
                    .font(sf(10, design: .monospaced))
                    .foregroundStyle(palette.ink(0.7))
                    .frame(width: round(34 * colScale), alignment: .leading)
                Spacer()
                Text(L("文字对比", "Contrast")).font(sf(10.5)).foregroundStyle(palette.ink(0.58))
                Slider(value: $config.textContrast, in: 0.8...1.3)
                    .controlSize(.mini)
                    .frame(width: 110)
                Text(String(format: "%.2f×", config.textContrast))
                    .font(sf(10, design: .monospaced))
                    .foregroundStyle(palette.ink(0.7))
                    .frame(width: round(40 * colScale), alignment: .leading)
            }
            HStack(spacing: 6) {
                Text(L("字号", "Text")).font(sf(10.5)).foregroundStyle(palette.ink(0.58)).frame(width: round(48 * colScale), alignment: .leading)
                ForEach(NotchConfig.fontScalePresets, id: \.value) { preset in
                    chipButton(preset.title, selected: abs(config.fontScale - preset.value) < 0.025) {
                        config.fontScale = preset.value
                    }
                }
                Spacer(minLength: 4)
                Slider(value: $config.fontScale, in: 0.85...1.5, step: 0.05)
                    .controlSize(.mini)
                    .frame(width: 96)
                Text("\(Int(round(config.fontScale * 100)))%")
                    .font(sf(10, design: .monospaced))
                    .foregroundStyle(palette.ink(0.7))
                    .frame(width: round(42 * colScale), alignment: .trailing)
            }
        }
    }

    private var settingsTab: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Text(L("形态", "Style")).font(sf(10.5)).foregroundStyle(palette.ink(0.58)).frame(width: round(48 * colScale), alignment: .leading)
                    ForEach(NotchStyle.allCases) { st in
                        chipButton(st.label, selected: config.style == st) { config.style = st }
                    }
                    Spacer()
                }

                appearanceSettings

                HStack(spacing: 8) {
                    Text(L("透光度", "Opacity")).font(sf(10.5)).foregroundStyle(palette.ink(0.58)).frame(width: round(48 * colScale), alignment: .leading)
                    Slider(value: $config.idleOpacity, in: 0.35...1.0)
                        .controlSize(.mini)
                        .frame(width: 140)
                    Text("\(Int(round(config.idleOpacity * 100)))%")
                        .font(sf(10, design: .monospaced))
                        .foregroundStyle(palette.ink(0.7))
                        .frame(width: round(34 * colScale), alignment: .leading)
                    Spacer()
                    if config.style == .menuBar {
                        Text(L("悬停", "Hover")).font(sf(10.5)).foregroundStyle(palette.ink(0.58))
                        ForEach(NotchHoverExpand.allCases) { he in
                            chipButton(he.label, selected: config.hoverExpand == he) { config.hoverExpand = he }
                        }
                    } else {
                        Text(L("常态", "Idle")).font(sf(10.5)).foregroundStyle(palette.ink(0.58))
                        ForEach(NotchDisplayMode.allCases) { mode in
                            chipButton(mode.label, selected: config.displayMode == mode) { config.displayMode = mode }
                        }
                    }
                }

                if config.style == .menuBar {
                    HStack(spacing: 7) {
                        Text(L("菜单栏", "Bar")).font(sf(10.5)).foregroundStyle(palette.ink(0.58)).frame(width: round(48 * colScale), alignment: .leading)
                        Text(L("已合并为单一胶囊入口", "Unified single capsule entry"))
                            .font(sf(10))
                            .foregroundStyle(palette.ink(0.70))
                        Spacer()
                        Text(L("顶距", "Gap")).font(sf(10.5)).foregroundStyle(palette.ink(0.58))
                        Slider(value: $config.verticalGap, in: 0...20, step: 1)
                            .controlSize(.mini)
                            .frame(width: 96)
                        Text("\(Int(config.verticalGap))px")
                            .font(sf(10, design: .monospaced))
                            .foregroundStyle(palette.ink(0.68))
                            .frame(width: round(28 * colScale), alignment: .trailing)
                    }
                    Text(L("按住 ⌘ 拖动胶囊可自由摆放 · 点「在跑」/「等你定」直达对应页 · 右键胶囊打开设置", "Hold ⌘ + drag pill · Click Running/Decide to jump · Right-click for settings"))
                        .font(sf(9.5))
                        .foregroundStyle(palette.ink(0.46))
                        .lineLimit(1)
                        .padding(.leading, round(54 * colScale))
                } else {
                    HStack(spacing: 8) {
                        Text(L("位置", "Offset")).font(sf(10.5)).foregroundStyle(palette.ink(0.58)).frame(width: round(48 * colScale), alignment: .leading)
                        Slider(value: $config.horizontalOffset, in: -400...400, step: 8)
                            .controlSize(.mini)
                            .frame(width: 150)
                        chipButton(L("居中", "Center"), selected: abs(config.horizontalOffset) < 1) {
                            config.horizontalOffset = 0
                        }
                        Spacer()
                        if config.style == .floatingIsland {
                            Text(L("顶距", "Gap")).font(sf(10.5)).foregroundStyle(palette.ink(0.58))
                            Slider(value: $config.verticalGap, in: 0...20, step: 1)
                                .controlSize(.mini)
                                .frame(width: 86)
                            Text("\(Int(config.verticalGap))px")
                                .font(sf(10, design: .monospaced))
                                .foregroundStyle(palette.ink(0.68))
                                .frame(width: round(30 * colScale), alignment: .trailing)
                        }
                    }

                    HStack(spacing: 8) {
                        Text(L("悬停", "Hover")).font(sf(10.5)).foregroundStyle(palette.ink(0.58)).frame(width: round(48 * colScale), alignment: .leading)
                        ForEach(NotchHoverExpand.allCases) { he in
                            chipButton(he.label, selected: config.hoverExpand == he) { config.hoverExpand = he }
                        }
                        Spacer()
                        Text(L("屏幕", "Screen")).font(sf(10.5)).foregroundStyle(palette.ink(0.58))
                        ForEach(NotchScreenScope.allCases) { sc in
                            chipButton(sc.label, selected: config.screenScope == sc) { config.screenScope = sc }
                        }
                    }

                    if config.screenScope == .single && state.screenNames.count > 1 {
                        HStack(spacing: 6) {
                            Text(L("指定", "Target")).font(sf(10.5)).foregroundStyle(palette.ink(0.58)).frame(width: round(48 * colScale), alignment: .leading)
                            ForEach(state.screenNames, id: \.id) { scr in
                                chipButton(L("屏\(scr.index + 1) · \(scr.name)", "D\(scr.index + 1) · \(scr.name)"), selected: config.pinnedScreenIndex == scr.index) {
                                    config.pinnedScreenIndex = scr.index
                                }
                            }
                        }
                    }
                }

                HStack(spacing: 6) {
                    Text(L("指标", "Chips")).font(sf(10.5)).foregroundStyle(palette.ink(0.58)).frame(width: round(48 * colScale), alignment: .leading)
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
                    Text(L("热键", "Keys")).font(sf(10.5)).foregroundStyle(palette.ink(0.58)).frame(width: round(48 * colScale), alignment: .leading)
                    chipButton(config.hotkeyEnabled ? L("已开启", "On") : L("已关闭", "Off"), selected: config.hotkeyEnabled) {
                        config.hotkeyEnabled.toggle()
                    }
                    if config.hotkeyEnabled {
                        Spacer()
                        Text(L("点按「录制」后直接按下键盘组合（Esc 取消）", "Click Record then press shortcut (Esc cancels)"))
                            .font(sf(9.5))
                            .foregroundStyle(palette.ink(0.45))
                    }
                }

                if config.hotkeyEnabled {
                    HStack(spacing: 5) {
                        Text(L("切屏", "Switch")).font(sf(10.5)).foregroundStyle(palette.ink(0.58)).frame(width: round(48 * colScale), alignment: .leading)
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
                        Text(L("展开", "Hub")).font(sf(10.5)).foregroundStyle(palette.ink(0.58)).frame(width: round(48 * colScale), alignment: .leading)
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
                        Text(L("跳讨论", "Jump")).font(sf(10.5)).foregroundStyle(palette.ink(0.58)).frame(width: round(48 * colScale), alignment: .leading)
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
                    .font(sf(11, weight: .semibold))
                    .foregroundStyle(palette.ink(0.9))

                HStack(spacing: 5) {
                    Text(L("模式", "Mode")).font(sf(10.5)).foregroundStyle(palette.ink(0.58)).frame(width: round(48 * colScale), alignment: .leading)
                    ForEach(NotchSoundMode.allCases) { mode in
                        chipButton(mode.label, selected: config.soundMode == mode) {
                            config.soundMode = mode
                        }
                    }
                }

                HStack(spacing: 6) {
                    Text(L("长会话", "Session")).font(sf(10.5)).foregroundStyle(palette.ink(0.58)).frame(width: round(48 * colScale), alignment: .leading)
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
                    Text(L("音量", "Vol")).font(sf(10.5)).foregroundStyle(palette.ink(0.58)).frame(width: round(48 * colScale), alignment: .leading)
                    Slider(value: $config.soundVolume, in: 0.1...1.0, step: 0.05)
                        .controlSize(.mini)
                    Text("\(Int(round(config.soundVolume * 100)))%")
                        .font(sf(10, design: .monospaced))
                        .foregroundStyle(palette.ink(0.65))
                        .frame(width: round(34 * colScale), alignment: .trailing)
                }
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(palette.ink(0.05)))
        }
    }

    private func soundPickerChip(title: String, selection: Binding<String>) -> some View {
        HStack(spacing: 3) {
            Text(title)
                .font(sf(10))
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
                    .font(sf(10, weight: .semibold))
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
                    .font(sf(11))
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
                    .font(sf(10, weight: .semibold, design: .monospaced))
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
                .font(sf(10, weight: selected ? .semibold : .medium))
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
                .font(sf(9.5, design: .monospaced))
                .foregroundStyle(hasAlerts ? palette.tone(Color(red: 1.0, green: 0.80, blue: 0.48)) : palette.ink(0.54))
                .lineLimit(1)
            Spacer()
            if config.hotkeyEnabled {
                Text("\(config.switchHotkey.label) \(L("切屏", "Switch")) · \(config.drawerHotkey.label) \(L("固定/收起", "Pin/Hide"))")
                    .font(sf(9.5, design: .monospaced))
                    .foregroundStyle(palette.ink(0.45))
            }
        }
    }
}

extension NotchHUDController {
    /// Headless SwiftUI preview factory for `--debug-hud --render-dir`.
    static func makePreviewCapsuleView(state: NotchHUDState, config: NotchConfig = .shared) -> some View {
        let fs = CGFloat(config.fontScale)
        let model = capsuleModel(
            decisions: state.decisions,
            problems: state.problems,
            runningCount: state.runningTasks.count,
            acknowledgedCount: state.acknowledgedIssues.count,
            hasInitialScan: state.hasInitialScan,
            orca: state.orca
        )
        let len = capsuleLayout(model: model, hasToast: false, fontScale: fs).totalWidth
        return MenuBarPillView(state: state, config: config)
            .frame(width: len, height: 28)
            .padding(6)
    }

    static func makePreviewHubView(state: NotchHUDState, vitals: NotchVitalsStore, config: NotchConfig = .shared) -> some View {
        let fs = CGFloat(config.fontScale)
        let w = expandedWidth(fontScale: fs)
        let h = expandedHeight(for: state, fontScale: fs)
        return NotchPillContainerView(
            screenID: 1,
            state: state,
            config: config,
            onTapCollapsed: {},
            onTogglePin: {},
            onHoverChanged: { _ in },
            onSwitchScreen: { _ in },
            onOpenDashboard: { _ in },
            onExecuteIssue: { _ in },
            onDismissLocalIssue: { _ in },
            onFocusDone: {},
            onActionToast: { _ in },
            onRelayout: {},
            vitals: vitals,
            isStaticPreview: true
        )
        .frame(width: w, height: h)
    }
}
