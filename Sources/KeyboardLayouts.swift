// KeyboardLayouts.swift
// Turns a physical key (virtual key code + Shift/Caps Lock) into the character it
// produces in the user's Russian and English keyboard layouts, using the system
// layout data (UCKeyTranslate), so "Russian", "Russian – PC", "ABC", "U.S." all work.

import Carbon
import Foundation

final class KeyboardLayout {
    let id: String
    let name: String
    private let layoutData: Data

    init?(source: TISInputSource) {
        guard let id = KeyboardLayout.stringProperty(source, kTISPropertyInputSourceID),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return nil
        }
        let cfData = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue()
        self.id = id
        self.name = KeyboardLayout.stringProperty(source, kTISPropertyLocalizedName) ?? id
        self.layoutData = cfData as Data
    }

    /// The character produced by the key, or nil when the key produces nothing.
    func character(keyCode: UInt16, shift: Bool, capsLock: Bool) -> String? {
        var modifierState: UInt32 = 0
        if shift { modifierState |= UInt32((shiftKey >> 8) & 0xFF) }
        if capsLock { modifierState |= UInt32((alphaLock >> 8) & 0xFF) }
        var deadKeyState: UInt32 = 0
        var length = 0
        var chars = [UniChar](repeating: 0, count: 8)
        let maxLength = chars.count
        let status: OSStatus = layoutData.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) -> OSStatus in
            guard let base = buffer.baseAddress else { return -1 }
            let layout = base.assumingMemoryBound(to: UCKeyboardLayout.self)
            return UCKeyTranslate(layout,
                                  keyCode,
                                  UInt16(kUCKeyActionDown),
                                  modifierState,
                                  UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysMask),
                                  &deadKeyState,
                                  maxLength,
                                  &length,
                                  &chars)
        }
        guard status == 0, length > 0 else { return nil }
        return String(utf16CodeUnits: chars, count: length)
    }

    // MARK: - Text Input Sources helpers

    static func stringProperty(_ source: TISInputSource, _ key: CFString) -> String? {
        guard let raw = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
    }

    static func languages(_ source: TISInputSource) -> [String] {
        guard let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages) else { return [] }
        let array = Unmanaged<CFArray>.fromOpaque(raw).takeUnretainedValue() as NSArray
        return array.compactMap { $0 as? String }
    }

    /// Keyboard layouts (not input methods). Only enabled ones unless `includeAllInstalled`.
    static func keyboardLayoutSources(includeAllInstalled: Bool) -> [TISInputSource] {
        let filter = [kTISPropertyInputSourceType as String: kTISTypeKeyboardLayout as String] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, includeAllInstalled) else { return [] }
        return list.takeRetainedValue() as! [TISInputSource]
    }
}

/// The pair of layouts the input method types with.
final class LayoutPair {
    let ru: KeyboardLayout
    let en: KeyboardLayout
    /// Keys that produce a letter in at least one of the two layouts (letters, and in
    /// the Russian layout also the keys of , . ; ' [ ] `). These keys build words.
    private(set) var wordKeys = Set<UInt16>()
    /// English character -> Russian character on the same key (both lowercased). Learned
    /// words are stored as English keystrokes; the menu shows them in Russian too.
    private var enToRu: [Character: Character] = [:]

    init(ru: KeyboardLayout, en: KeyboardLayout) {
        self.ru = ru
        self.en = en
        for code in UInt16(0)..<UInt16(128) {
            let r = ru.character(keyCode: code, shift: false, capsLock: false)
            let e = en.character(keyCode: code, shift: false, capsLock: false)
            if LayoutPair.isLetter(r) || LayoutPair.isLetter(e) {
                wordKeys.insert(code)
            }
        }
        for shift in [false, true] {
            for code in UInt16(0)..<UInt16(128) {
                guard let e = en.character(keyCode: code, shift: shift, capsLock: false)?.lowercased(),
                      let r = ru.character(keyCode: code, shift: shift, capsLock: false)?.lowercased(),
                      e.count == 1, r.count == 1, let from = e.first, let to = r.first,
                      enToRu[from] == nil else {
                    continue
                }
                enToRu[from] = to
            }
        }
    }

    func isWordKey(_ keyCode: UInt16) -> Bool {
        wordKeys.contains(keyCode)
    }

    /// The Russian reading of a learned word's keystrokes: "uel" -> "гуд", "D" -> "В".
    func russian(fromSignature signature: String) -> String {
        let text = String(signature.map { ch -> Character in
            enToRu[ch] ?? ch.lowercased().first.flatMap { enToRu[$0] } ?? ch
        })
        return LearnedWords.isCaps(signature) ? text.uppercased() : text
    }

    private static func isLetter(_ text: String?) -> Bool {
        guard let text = text, text.count == 1, let ch = text.first else { return false }
        return ch.isLetter
    }

    static let ruFallbackIDs = ["com.apple.keylayout.RussianWin", "com.apple.keylayout.Russian"]
    static let enFallbackIDs = ["com.apple.keylayout.ABC", "com.apple.keylayout.US"]
    private static let ruDefaultsKey = "ruLayoutID"
    private static let enDefaultsKey = "enLayoutID"

    /// Finds the user's Russian and English layouts: first among enabled layouts,
    /// then the remembered IDs, then the standard Apple layouts.
    static func detect() -> LayoutPair? {
        let defaults = UserDefaults.standard
        let enabled = KeyboardLayout.keyboardLayoutSources(includeAllInstalled: false)
        let installed = KeyboardLayout.keyboardLayoutSources(includeAllInstalled: true)

        func byID(_ id: String?) -> KeyboardLayout? {
            guard let id = id else { return nil }
            for source in installed where KeyboardLayout.stringProperty(source, kTISPropertyInputSourceID) == id {
                return KeyboardLayout(source: source)
            }
            return nil
        }

        func firstEnabled(language: String) -> KeyboardLayout? {
            for source in enabled {
                if let primary = KeyboardLayout.languages(source).first, primary.hasPrefix(language) {
                    if let layout = KeyboardLayout(source: source) { return layout }
                }
            }
            return nil
        }

        var ru = firstEnabled(language: "ru") ?? byID(defaults.string(forKey: ruDefaultsKey))
        if ru == nil { ru = ruFallbackIDs.lazy.compactMap { byID($0) }.first }
        var en = firstEnabled(language: "en") ?? byID(defaults.string(forKey: enDefaultsKey))
        if en == nil { en = enFallbackIDs.lazy.compactMap { byID($0) }.first }

        guard let ruLayout = ru, let enLayout = en else { return nil }
        defaults.set(ruLayout.id, forKey: ruDefaultsKey)
        defaults.set(enLayout.id, forKey: enDefaultsKey)
        return LayoutPair(ru: ruLayout, en: enLayout)
    }
}
