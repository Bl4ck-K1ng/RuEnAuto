// InputController.swift
// The input method itself. macOS creates one controller per text input session and
// sends it every key press while "RU/EN Auto" is the selected input source.
//
// Each physical key is turned into its Russian and its English character. Letters
// (and the Russian-letter keys , . ; ' [ ] `) build the current word; the engine
// decides which language the word was meant in, and the word appears in that
// language. No event taps, no simulated Backspace, no clipboard.
//
// Build 2: a mouse click finishes the draft; Shift after a word checks that the app
// really replaced it; direct mode falls back to the draft in apps that ignore
// replacements; the app is asked for its ID once per activation, not on every key;
// the time spent per key is written to the log as numbers only.
//
// Build 3: the draft uses LanguageEngine.decideLive, which also knows the language the
// draft is shown in, so a word that has switched languages does not flicker back.
//
// Build 4: pressing ⌃, ⌘ or ⌥ finishes the draft at once; in terminals the key right
// after a ⌃ combination goes to the app as is (tmux: ⌃B then D); a capital letter typed
// as a word of its own stays Latin ("Ctrl+D"); the log separates the model's time.
//
// Build 5: terminal mode. In terminals letters reach the app at once (htop, mc and iftop
// react to single keys); the word is never changed by itself, only the next word may start
// in the other language, and Shift erases the word (DEL, as the Backspace key does) and
// types it again. Learning: lessons know the language of the word before and the app
// (Lessons.swift); erasing a word and typing the same keys again gives the other language
// and teaches it gently; a lesson whose word is kept gets stronger.
//
// Build 6: in Termius (Electron, xterm.js) text sent while the Shift key is still down is
// dropped by the terminal, so a Shift fix in a terminal is sent a moment after Shift is
// released. A second way to send it (as a short draft that is committed at once) can be
// chosen with `defaults write dev.ruenauto.inputmethod.RuEnAuto terminalFix draft`.
// A modifier event that arrives twice is handled once.
//
// Build 7: terminal auto-fix, only in apps the user chose (menu or the app list window).
// When a word ends with a space and clearly reads as the other language, it is erased and
// typed again, as Shift would do. Terminal and iTerm2 get the fix at once; other terminals
// (Termius) a moment later, after a pause in typing, with whatever was typed meanwhile typed
// again after it. Any other key (Enter, arrows, shortcuts) cancels a waiting fix.
//
// Build 9: clicks in Safari. While a text field has focus, Safari (WebKit) hands every mouse
// event to the input method and waits for the answer; events the input method did not ask
// for are answered at once. Builds 2-8 asked only for the press, so a light tap's release
// could reach the page before its press, and the page took a later click for a press at the
// old place (WebKit bugs 219670 and 240562). Now the press, the release and the drag are all
// asked for, so they pass the same queue and stay in order. MouseEvents below.
//
// Build 10: Safari still opened a page on a click after the user typed with another layout,
// opened a new tab, switched to RU/EN Auto, visited the new tab and came back. Clicks are now
// asked for only while they matter: while a word is still a draft, while a terminal fix is
// waiting, or between a press we saw and its release. The rest of the time the input method
// does not ask for clicks at all, so Safari passes them to the page at once, exactly as with
// the ABC layout. Activation, the end of a draft and the clicks are written to the log as
// short "trace" lines (never the text), so a repeat of the problem can be read from the log.

import Cocoa
import InputMethodKit

private let noReplacement = NSRange(location: NSNotFound, length: 0)

private enum VirtualKey {
    static let returnKey: UInt16 = 36
    static let tab: UInt16 = 48
    static let space: UInt16 = 49
    static let delete: UInt16 = 51
    static let escape: UInt16 = 53
    static let leftShift: UInt16 = 56
    static let rightShift: UInt16 = 60
    static let keypadEnter: UInt16 = 76
}

/// Build 9: the mouse events the input method asks macOS for. A click is used only to finish
/// the draft (the press); the release and the drag are asked for so that Safari keeps the
/// three in order (see the build 9 note above). Build 10: by default ("draft") clicks are asked
/// for only while the controller needs them (`wanted`): a draft, a waiting terminal fix, or a
/// press whose release has not come yet. The other settings are for checking only:
/// `defaults write dev.ruenauto.inputmethod.RuEnAuto mouseEvents all` behaves as build 9,
/// `... down` as builds 2-8, `... off` as build 1 (no clicks at all); `defaults delete ...
/// mouseEvents` returns to the default.
enum MouseEvents {
    static let key = "mouseEvents"

    /// "draft", "all", "down" or "off"; anything else counts as "draft".
    static func name(_ setting: String?) -> String {
        if let value = setting, value == "all" || value == "down" || value == "off" {
            return value
        }
        return "draft"
    }

    static func mask(_ setting: String?, wanted: Bool = true) -> NSEvent.EventTypeMask {
        var mask: NSEvent.EventTypeMask = [.keyDown, .flagsChanged]
        let press: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        let rest: NSEvent.EventTypeMask = [.leftMouseUp, .rightMouseUp, .otherMouseUp,
                                           .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        switch name(setting) {
        case "off":
            break
        case "down":
            mask.formUnion(press)
        case "all":
            mask.formUnion(press)
            mask.formUnion(rest)
        default:
            if wanted {
                mask.formUnion(press)
                mask.formUnion(rest)
            }
        }
        return mask
    }

    /// For the self-test, without AppKit types: does the mask ask for the keys, and for the
    /// press, the release and the drag of all three mouse buttons.
    static func covers(_ setting: String?, wanted: Bool = true) -> (keys: Bool, press: Bool, release: Bool, drag: Bool) {
        let m = mask(setting, wanted: wanted)
        return (keys: m.contains(.keyDown) && m.contains(.flagsChanged),
                press: m.contains(.leftMouseDown) && m.contains(.rightMouseDown) && m.contains(.otherMouseDown),
                release: m.contains(.leftMouseUp) && m.contains(.rightMouseUp) && m.contains(.otherMouseUp),
                drag: m.contains(.leftMouseDragged) && m.contains(.rightMouseDragged) && m.contains(.otherMouseDragged))
    }
}

/// How the current word is typed.
private enum WordMode {
    case marked    // a draft (marked text) until the word ends
    case direct    // straight into the document, replaced in place when the decision changes
    case terminal  // build 5: straight into the terminal, never changed by itself
}

/// One key press of the current word, rendered in both layouts.
private struct Stroke {
    let ru: String
    let en: String

    func text(_ lang: Lang) -> String { lang == .ru ? ru : en }
}

/// The word committed last, kept so that a Shift tap right after it can fix it.
private struct CommittedWord {
    let start: Int  // UTF-16 offset of the word in the document
    let text: String
    let strokes: [Stroke]
    let lang: Lang
    let contextBefore: Lang  // language of the word before it: what the model decided with
    var trailingSpaces: Int
    var terminal = false     // typed in terminal mode: fixed by erasing and typing again
    var lesson: String? = nil  // the lesson that decided its language, if one did

    /// The keys in the English layout, as typed.
    var keys: String { strokes.map { $0.en }.joined() }
}

/// Build 5: a word being erased with Backspace right after it was typed. When all of it is
/// gone (with the spaces after it) and the same keys are typed again, the user wanted the
/// other language.
struct WordErasure {
    let keys: String         // the word's keys in the English layout, as typed
    let lang: Lang           // the language it was committed in
    let contextBefore: Lang  // the language of the word before it
    let lesson: String?      // the lesson that chose `lang`, if one did
    private(set) var remaining: Int

    enum Step {
        case erasing   // part of the word is still there
        case complete  // the word and the spaces after it are gone
        case beyond    // the user went on erasing what came before
    }

    init(keys: String, lang: Lang, contextBefore: Lang, lesson: String?, length: Int) {
        self.keys = keys
        self.lang = lang
        self.contextBefore = contextBefore
        self.lesson = lesson
        remaining = length
    }

    mutating func backspace() -> Step {
        remaining -= 1
        if remaining > 0 { return .erasing }
        return remaining == 0 ? .complete : .beyond
    }
}

/// Build 5: in a terminal a word is replaced by erasing it with DEL (what the Backspace key
/// sends) and typing it again: the shell, nano and mc then show the new word.
enum TerminalText {
    static let erase: Character = "\u{7f}"
    /// Build 6: how long after Shift is released the fix is sent. Termius (xterm.js) ignores
    /// text from an input method while a key is down; the key-up must reach it first.
    static let delay: TimeInterval = 0.1
    /// Build 7: auto-fix in terminals other than these waits for a pause this long after the
    /// last key, so that no key is down when the fix arrives.
    static let autoFixPause: TimeInterval = 0.25
    /// Terminals that accept a fix while the space key is still down: fixed at once.
    static let immediateApps: Set<String> = ["com.apple.Terminal", "com.googlecode.iterm2"]
    /// A waiting fix is dropped when more than this much is typed after the word.
    static let autoFixTailLimit = 64

    static func replacement(erasing count: Int, with text: String) -> String {
        String(repeating: erase, count: max(0, count)) + text
    }
}

/// Build 7: a terminal auto-fix waiting for a pause in typing. Everything typed after the wrong
/// word is typed again after the corrected one, so the text stays in order.
struct TerminalAutoFix {
    let erase: Int      // the wrong word and the space after it
    let base: String    // the word in the other language and the space
    private(set) var tail = ""  // what was typed after the space, as it was sent

    init(erase: Int, base: String) {
        self.erase = erase
        self.base = base
    }

    mutating func typed(_ text: String) {
        tail += text
    }

    /// Backspace: false when it would reach the space or the word itself.
    mutating func backspace() -> Bool {
        guard !tail.isEmpty else { return false }
        tail.removeLast()
        return true
    }

    var replacement: String {
        TerminalText.replacement(erasing: erase + tail.count, with: base + tail)
    }
}

/// Build 6: some apps deliver the same modifier event twice; the second copy is ignored so
/// one Shift tap is one fix.
struct EventDedupe {
    private var lastTime: TimeInterval = -1
    private var lastKey: UInt16 = 0
    private var lastFlags: UInt = 0

    mutating func isRepeat(time: TimeInterval, key: UInt16, flags: UInt) -> Bool {
        if time == lastTime && key == lastKey && flags == lastFlags {
            return true
        }
        lastTime = time
        lastKey = key
        lastFlags = flags
        return false
    }
}

/// Result of an in-place replacement in direct mode.
private enum Replacement {
    case done     // the word now reads in the new language
    case skipped  // nothing was changed in the document
    case failed   // the app put the new text after the old one instead of replacing it
}

/// tmux, screen and Emacs read a ⌃ combination and then one more key as a command (⌃B D
/// detaches tmux). In a terminal that key must reach the app at once and as typed, not
/// wait in the draft. Only ⌃ counts: after ⌘A or ⌘V the next word is ordinary text.
struct ControlPrefix {
    /// The key after ⌃ is passed on only if it comes within this many seconds.
    static let window: TimeInterval = 2
    /// Terminal apps by bundle ID; any ID containing "term" counts too (iTerm2, WezTerm).
    static let terminals: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.termius-dmg.mac", "com.termius.mac",
        "dev.warp.Warp-Stable", "net.kovidgoyal.kitty", "org.alacritty", "io.alacritty",
        "com.mitchellh.ghostty", "co.zeit.hyper", "com.github.wez.wezterm", "com.panic.Prompt3",
    ]

    private var until: TimeInterval = -1

    static func isTerminal(_ bundleID: String) -> Bool {
        terminals.contains(bundleID) || bundleID.lowercased().contains("term")
    }

    /// A ⌃ combination was pressed at `time`.
    mutating func arm(at time: TimeInterval) {
        until = time + ControlPrefix.window
    }

    /// True if the key pressed at `time` is the one right after a ⌃ combination. Any key
    /// uses the chance up.
    mutating func take(at time: TimeInterval) -> Bool {
        let pass = time <= until
        until = -1
        return pass
    }

    mutating func reset() {
        until = -1
    }
}

@objc(RuEnInputController)
final class RuEnInputController: IMKInputController {
    /// Apps where an in-place replacement was ignored. There new words use the draft
    /// even in direct mode, and Shift no longer converts a finished word.
    private static var appsWithoutReplace = Set<String>()
    /// After a pause this long between keys, check that the draft is still in the text.
    private static let pauseBeforeCheck: TimeInterval = 0.5
    /// Learned words listed in the menu.
    private static let menuLimit = 20
    /// Terminal mode: after a pause this long the letters before it count as a finished word
    /// (a key for htop or mc, or the end of a command), so Shift does not erase them.
    private static let terminalWordPause: TimeInterval = 2

    private let state = AppState.shared
    private var strokes: [Stroke] = []
    private var wordMode: WordMode = .marked  // how the current word is typed
    private var shown: Lang = .ru          // language the current word is displayed in
    private var forced: Lang?              // chosen by hand (Shift tap) for the current word
    private lazy var context: Lang = state.lastLanguage  // language of the previous word
    private var wordStart = NSNotFound     // direct mode: where the word starts in the document
    private var typedText = ""             // direct mode: what this word put into the document
    private var lastWord: CommittedWord?
    private var shiftArmed = false
    private var shiftDownAt: TimeInterval = 0
    private var appID: String?             // the client's bundle ID, asked once per activation
    private var markedSeen = false         // the client has reported the draft's range
    private var lastKeyAt: TimeInterval = 0
    private var pause: TimeInterval = 0    // seconds between the previous key and this one
    private var controlPrefix = ControlPrefix()  // terminals: the key after ⌃B goes to the app
    private var terminalApp = false        // build 5: this app uses terminal mode
    private var appliedLesson: String?     // the lesson that decided the current word
    private var pendingConfirm: String?    // the last word's lesson: stronger once the next word ends
    private var erasure: WordErasure?      // the last word being erased with Backspace
    private var retype: WordErasure?       // the word just erased completely
    private var matchedRetype: WordErasure?  // the current word repeats the erased one
    private var strokeAdded = false        // this key went into the current word
    private var deleteSeen = false         // this key was Backspace
    private var flagsDedupe = EventDedupe()   // build 6: a modifier event seen twice counts once
    private var pendingTerminalText: (text: String, client: IMKTextInput)?  // build 6: a fix to send
    private var pendingTerminalWork: DispatchWorkItem?
    private var autoFixTarget: Lang?            // build 7: the word just finished should be auto-fixed
    private var autoFix: TerminalAutoFix?       // build 7: an auto-fix waiting for a pause
    private var autoFixClient: IMKTextInput?
    private var autoFixResult: CommittedWord?   // the word as it reads after the fix
    private var autoFixWork: DispatchWorkItem?
    private var autoFixKept = false             // this key was typed into the waiting fix's tail
    private var shiftDown = false               // Shift is held (from modifier events)
    private var mouseHeldSince: TimeInterval?   // build 10: a press we saw, its release not yet
    private var maskQueries = 0                 // build 10: how often the client asked for the mask
    private var lastMaskHadMouse: Bool?         // build 10: the last answer, for the trace
    private lazy var traceID: Int = {           // build 10: a short number for this controller
        RuEnInputController.traceCounter += 1
        return RuEnInputController.traceCounter
    }()
    private static var traceCounter = 0
    /// A press whose release never came stops counting after this many seconds.
    private static let mouseHoldLimit: TimeInterval = 3

    // MARK: - IMKInputController overrides

    override func recognizedEvents(_ sender: Any!) -> Int {
        // InputMethodKit finishes the draft on a click by itself only for input methods
        // that handle key presses alone, so clicks are requested here as well. Build 9: the
        // release and the drag too, so that Safari keeps a tap's press before its release.
        // Build 10: by default only while clicks matter (see needsClicks).
        let setting = UserDefaults.standard.string(forKey: MouseEvents.key)
        Diagnostics.shared.writeOnce("mouse-events|\(MouseEvents.name(setting))",
                                     "mouse-events=\(MouseEvents.name(setting))")
        let mask = MouseEvents.mask(setting, wanted: needsClicks)
        let hasMouse = mask.contains(.leftMouseDown)
        maskQueries += 1
        if lastMaskHadMouse != hasMouse {
            lastMaskHadMouse = hasMouse
            Diagnostics.shared.trace("ctl=\(traceID) mask=\(hasMouse ? "mouse" : "keys") queries=\(maskQueries)")
        }
        return Int(mask.rawValue)
    }

    /// Build 10: clicks matter while the word is still a draft (a click must finish it before
    /// the app moves the caret), while a terminal fix waits to be sent (a click cancels it),
    /// and between a press we saw and its release (so the release keeps its place in line).
    private var needsClicks: Bool {
        if wordMode == .marked && !strokes.isEmpty { return true }
        if autoFix != nil || pendingTerminalText != nil { return true }
        if let since = mouseHeldSince,
           ProcessInfo.processInfo.systemUptime - since < RuEnInputController.mouseHoldLimit {
            return true
        }
        return false
    }

    /// Build 10: a line for the trace: does the current word wait as a draft.
    private var draftState: String {
        strokes.isEmpty ? "none" : (wordMode == .marked ? "draft" : (wordMode == .direct ? "direct" : "terminal"))
    }

    override func activateServer(_ sender: Any!) {
        super.activateServer(sender)
        appID = nil
        markedSeen = false
        if let client = sender as? IMKTextInput {
            if let english = state.layouts?.en.id {
                // Keys we pass through (shortcuts, arrows) use the English layout.
                client.overrideKeyboard(withKeyboardNamed: english)
            }
            let id = app(client)
            Diagnostics.shared.trace("ctl=\(traceID) activate app=\(id)")
            terminalApp = state.isTerminalMode(id)
            if terminalApp {
                context = state.terminalLanguage
                Diagnostics.shared.writeOnce("term|\(id)", "app=\(id) terminal-mode=on")
            }
        }
        resetWord()
        lastWord = nil
        clearSignals()
        cancelAutoFix("activate")
        controlPrefix.reset()
    }

    override func deactivateServer(_ sender: Any!) {
        Diagnostics.shared.trace("ctl=\(traceID) deactivate word=\(draftState)")
        mouseHeldSince = nil
        flushTerminalText()
        cancelAutoFix("deactivate")
        if let client = sender as? IMKTextInput {
            finishWord(client)
        }
        resetWord()
        lastWord = nil
        clearSignals()
        super.deactivateServer(sender)
    }

    override func commitComposition(_ sender: Any!) {
        Diagnostics.shared.trace("ctl=\(traceID) commit-request word=\(draftState)")
        flushTerminalText()
        cancelAutoFix("commit")
        if let client = sender as? IMKTextInput {
            finishWord(client)
        } else {
            resetWord()
        }
        lastWord = nil
    }

    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event = event, let client = sender as? IMKTextInput else { return false }
        guard state.engine != nil, state.layouts != nil else { return false }
        switch event.type {
        case .flagsChanged:
            if flagsDedupe.isRepeat(time: event.timestamp, key: event.keyCode,
                                    flags: event.modifierFlags.rawValue) {
                Diagnostics.shared.writeOnce("dupflags|\(app(client))", "app=\(app(client)) flags=repeated")
                return false
            }
            handleFlags(event, client: client)
            return false
        case .keyDown:
            // A fix still waiting to be sent goes first, so the text stays in order.
            flushTerminalText()
            shiftArmed = false
            let started = DispatchTime.now().uptimeNanoseconds
            pause = event.timestamp - lastKeyAt
            lastKeyAt = event.timestamp
            strokeAdded = false
            deleteSeen = false
            let hadAutoFix = autoFix != nil
            autoFixKept = false
            let handled = handleKeyDown(event, client: client)
            if hadAutoFix && !autoFixKept {
                // Enter, Tab, arrows, shortcuts: the text can no longer be rewritten safely.
                cancelAutoFix("key")
            }
            if !deleteSeen {
                // Anything but Backspace ends an erasure; anything but a letter of the
                // new word ends the chance that it repeats the erased one.
                erasure = nil
                if !strokeAdded { retype = nil }
            }
            KeyTimer.shared.record(DispatchTime.now().uptimeNanoseconds - started)
            return handled
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            // A click moves the caret: the word is finished where it stands, and the
            // click then goes to the app as usual.
            shiftArmed = false
            let id = app(client)
            Diagnostics.shared.writeOnce("mouse|\(id)", "app=\(id) mouse=delivered")
            Diagnostics.shared.trace("ctl=\(traceID) mouse=down word=\(draftState)")
            mouseHeldSince = ProcessInfo.processInfo.systemUptime
            flushTerminalText()
            cancelAutoFix("click")
            finishWord(client)
            lastWord = nil
            clearSignals()
            controlPrefix.reset()
            return false
        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            // Build 9: asked for only to keep Safari's mouse events in order; the app gets
            // them at once, untouched. Build 10: the press is over, clicks matter no more.
            if mouseHeldSince != nil {
                Diagnostics.shared.trace("ctl=\(traceID) mouse=up")
            }
            mouseHeldSince = nil
            return false
        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            return false
        default:
            return false
        }
    }

    // MARK: - Keys

    private func handleKeyDown(_ event: NSEvent, client: IMKTextInput) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let keyCode = event.keyCode

        // ⌘, ⌃ and ⌥ combinations belong to the app.
        if !flags.intersection([.command, .control, .option]).isEmpty {
            finishWord(client)
            lastWord = nil
            if flags.contains(.control) && !flags.contains(.command) {
                let id = app(client)
                let terminal = terminalApp || ControlPrefix.isTerminal(id)
                if terminal {
                    controlPrefix.arm(at: event.timestamp)
                }
                Diagnostics.shared.writeOnce("ctrl|\(id)",
                    "app=\(id) ctrl-prefix=\(terminal ? "terminal" : "off")")
            } else {
                controlPrefix.reset()
            }
            return false
        }

        // Terminals: the key right after a ⌃ combination is a command for tmux, screen or
        // Emacs (⌃B D). It goes to the app at once, as typed in the English layout.
        if controlPrefix.take(at: event.timestamp) {
            finishWord(client)
            lastWord = nil
            let id = app(client)
            Diagnostics.shared.writeOnce("ctrlkey|\(id)", "app=\(id) key-after-ctrl=passed")
            return false
        }

        switch keyCode {
        case VirtualKey.delete:
            return handleDelete(client)
        case VirtualKey.space:
            let waiting = autoFix != nil
            let hadWord = !strokes.isEmpty
            finishWord(client)
            lastWord?.trailingSpaces += 1
            // Only the word this space ends can be auto-fixed.
            let fixWanted = hadWord && autoFixTarget != nil
            autoFixTarget = nil
            if waiting {
                appendAutoFix(" ")
            } else if fixWanted, let word = lastWord, word.terminal {
                return startAutoFix(word, client: client)
            }
            return false  // the app types the space itself
        case VirtualKey.returnKey, VirtualKey.keypadEnter, VirtualKey.tab, VirtualKey.escape:
            finishWord(client)
            lastWord = nil
            return false
        default:
            break
        }

        // Arrows, Home/End, Page Up/Down, F-keys and the numeric keypad.
        if flags.contains(.function) || flags.contains(.numericPad) {
            finishWord(client)
            lastWord = nil
            return false
        }

        guard let layouts = state.layouts else { return false }
        let shift = flags.contains(.shift)
        let caps = flags.contains(.capsLock)
        guard let ru = layouts.ru.character(keyCode: keyCode, shift: shift, capsLock: caps),
              let en = layouts.en.character(keyCode: keyCode, shift: shift, capsLock: caps),
              RuEnInputController.isPrintable(ru), RuEnInputController.isPrintable(en) else {
            finishWord(client)
            lastWord = nil
            return false
        }

        if layouts.isWordKey(keyCode) {
            return addStroke(Stroke(ru: ru, en: en), client: client)
        }

        // Digits and punctuation end the word and are typed in the language of that word.
        finishWord(client)
        lastWord = nil
        if terminalApp {
            appendAutoFix(context == .ru ? ru : en)
        }
        if terminalApp && context == .en {
            return false  // the terminal types it itself, as with the ABC layout
        }
        client.insertText(context == .ru ? ru : en, replacementRange: noReplacement)
        return true
    }

    private static func isPrintable(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        return text.unicodeScalars.allSatisfy { scalar in
            scalar.value >= 0x20 && scalar.value != 0x7F && !(0xF700...0xF8FF).contains(scalar.value)
        }
    }

    private func handleDelete(_ client: IMKTextInput) -> Bool {
        deleteSeen = true
        if autoFix != nil, autoFix!.backspace() {
            autoFixKept = true  // erased something typed after the wrong word: the fix still waits
            scheduleAutoFix()
        }
        guard !strokes.isEmpty else {
            pendingConfirm = nil  // the word before is being changed: no confirmation
            trackErasure()
            return false  // the app deletes a character as usual
        }
        lastWord = nil
        if draftLost(client) {
            resetWord()
            return false  // the app deletes a character as usual
        }
        strokes.removeLast()
        switch wordMode {
        case .marked:
            if strokes.isEmpty {
                client.setMarkedText("", selectionRange: NSRange(location: 0, length: 0), replacementRange: noReplacement)
                resetWord()
            } else {
                updateRetype()
                shown = forced ?? liveDecision()
                showMarked(client)
            }
            return true
        case .direct, .terminal:
            if !typedText.isEmpty { typedText.removeLast() }
            if strokes.isEmpty { resetWord() }
            return false  // the app deletes the character itself
        }
    }

    /// Backspace with no word in progress. Draft and direct modes: counts how much of the
    /// last word is erased; once all of it is gone, typing the same keys again gives the
    /// other language. Terminal mode: Backspace over the spaces after a word keeps it
    /// fixable with Shift.
    private func trackErasure() {
        if let word = lastWord {
            lastWord = nil
            if word.terminal {
                if word.trailingSpaces > 0 {
                    var shorter = word
                    shorter.trailingSpaces -= 1
                    lastWord = shorter
                }
                return
            }
            erasure = WordErasure(keys: word.keys, lang: word.lang, contextBefore: word.contextBefore,
                                  lesson: word.lesson, length: word.text.count + word.trailingSpaces)
        }
        retype = nil
        guard var current = erasure else { return }
        switch current.backspace() {
        case .erasing:
            erasure = current
        case .complete:
            erasure = nil
            retype = current
            // The word is gone: the next one follows the word before it.
            setContext(current.contextBefore)
        case .beyond:
            erasure = nil
        }
    }

    /// The current word has the same keys as the word just erased: show the other language.
    /// One more letter (or one less) and the model decides again.
    private func updateRetype() {
        guard let candidate = retype, wordMode != .terminal else { return }
        if render(.en) == candidate.keys {
            if forced == nil {
                forced = candidate.lang.other
                matchedRetype = candidate
            }
        } else if matchedRetype != nil {
            forced = nil
            matchedRetype = nil
        }
    }

    private func clearSignals() {
        erasure = nil
        retype = nil
        pendingConfirm = nil
    }

    private func handleFlags(_ event: NSEvent, client: IMKTextInput) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
        let isShiftKey = event.keyCode == VirtualKey.leftShift || event.keyCode == VirtualKey.rightShift
        shiftDown = flags.contains(.shift)
        if !flags.intersection([.control, .command, .option]).isEmpty {
            cancelAutoFix("shortcut")
            // ⌃, ⌘ or ⌥ went down: a shortcut follows, so the word is finished now and the
            // shortcut reaches the app with the text already in place.
            shiftArmed = false
            erasure = nil
            retype = nil
            if !strokes.isEmpty {
                finishWord(client)
                lastWord = nil
            }
            return
        }
        if isShiftKey && flags == .shift {
            shiftArmed = true
            shiftDownAt = event.timestamp
        } else if isShiftKey && flags.isEmpty && shiftArmed {
            shiftArmed = false
            if event.timestamp - shiftDownAt < 0.5 {
                pause = event.timestamp - lastKeyAt
                lastKeyAt = event.timestamp
                flip(client)
            }
        } else {
            shiftArmed = false
        }
    }

    // MARK: - Words

    private func render(_ lang: Lang) -> String {
        strokes.map { $0.text(lang) }.joined()
    }

    private var signature: String {
        LearnedWords.signature(render(.en))
    }

    /// The app's bundle ID as asked at activation.
    private var currentApp: String { appID ?? "unknown" }

    private func liveDecision() -> Lang {
        // While typing, only lessons learned in this context are used; the others need the
        // model's verdict on the complete word.
        if let hit = state.lessons.lookup(signature, prev: context, app: currentApp, modelOdds: nil) {
            return hit.lang
        }
        guard let engine = state.engine else { return context }
        let started = DispatchTime.now().uptimeNanoseconds
        // From the second key on, the language the draft is shown in counts too: once it
        // has switched to the other language it does not jump back on one letter.
        let lang = engine.decideLive(ru: render(.ru), en: render(.en), context: context,
                                     shown: strokes.count > 1 ? shown : nil)
        KeyTimer.shared.recordEngine(DispatchTime.now().uptimeNanoseconds - started)
        return lang
    }

    private func finalDecision() -> Lang {
        let started = DispatchTime.now().uptimeNanoseconds
        let model = modelVerdict(ru: render(.ru), en: render(.en), context: context)
        KeyTimer.shared.recordEngine(DispatchTime.now().uptimeNanoseconds - started)
        if let hit = state.lessons.lookup(signature, prev: context, app: currentApp, modelOdds: model.odds) {
            appliedLesson = hit.id
            return hit.lang
        }
        return model.lang
    }

    /// The final choice without lessons: a lone capital letter stays Latin ("Ctrl+D"),
    /// everything else is up to the language model. `odds` is log(P(ru)/P(en)).
    private func modelVerdict(ru: String, en: String, context: Lang) -> (lang: Lang, odds: Double?) {
        if let lang = LanguageEngine.loneCapital(ru: ru, en: en, context: context,
                                                 alwaysLatin: state.loneCapitalLatin) {
            return (lang: lang, odds: lang == .ru ? 50 : -50)
        }
        guard let engine = state.engine,
              let odds = engine.logOdds(ru: ru, en: en, context: context, complete: true) else {
            return (lang: context, odds: nil)
        }
        let lang: Lang = odds > 0 ? .ru : (odds < 0 ? .en : context)
        return (lang: lang, odds: odds)
    }

    /// Terminal mode: the language of the next word. A lesson learned in this context or a
    /// clear dictionary verdict can switch it; the finished word stays as typed (Shift fixes it).
    private func terminalNext() -> Lang? {
        if let hit = state.lessons.lookup(signature, prev: context, app: currentApp, modelOdds: nil) {
            return hit.lang
        }
        guard let verdict = state.engine?.terminalVerdict(ru: render(.ru), en: render(.en)) else { return nil }
        if verdict != shown {
            Diagnostics.shared.write("app=\(currentApp) terminal next-word=\(verdict.rawValue)")
        }
        return verdict
    }

    /// The language of the previous word. Terminals keep their own, so that a Russian note
    /// in another app does not send Russian letters to htop.
    private func setContext(_ lang: Lang) {
        context = lang
        if terminalApp {
            state.terminalLanguage = lang
        } else {
            state.lastLanguage = lang
        }
    }

    /// Adds a letter to the current word. Returns false when the app should type the key
    /// itself (terminal mode, English letter).
    private func addStroke(_ stroke: Stroke, client: IMKTextInput) -> Bool {
        strokeAdded = true
        if !strokes.isEmpty && wordMode == .terminal && pause > RuEnInputController.terminalWordPause {
            // After a long pause in a terminal the letters before it were a key for htop or
            // mc, or a finished command: they are not part of this word.
            finishWord(client)
            lastWord = nil
        }
        if !strokes.isEmpty && (draftLost(client) || (wordMode == .direct && !caretInsideWord(client))) {
            // The caret was moved (for example with the mouse): start a new word.
            resetWord()
        }
        if strokes.isEmpty {
            beginWord(client)
        }
        strokes.append(stroke)
        if wordMode == .terminal {
            return typeTerminal(stroke, client: client)
        }
        updateRetype()
        let lang = forced ?? liveDecision()
        switch wordMode {
        case .marked:
            shown = lang
            showMarked(client)
        case .direct:
            typeDirect(stroke, lang: lang, client: client)
        case .terminal:
            break
        }
        return true
    }

    /// Terminal mode: the letter reaches the terminal at once, in the language of the word.
    /// An English letter is left to the terminal itself, as with the ABC layout.
    private func typeTerminal(_ stroke: Stroke, client: IMKTextInput) -> Bool {
        let lang = forced ?? context
        shown = lang
        let text = stroke.text(lang)
        typedText += text
        appendAutoFix(text)
        if lang == .en {
            return false
        }
        client.insertText(text, replacementRange: noReplacement)
        return true
    }

    private func beginWord(_ client: IMKTextInput) {
        lastWord = nil
        forced = nil
        matchedRetype = nil
        appliedLesson = nil
        shown = context
        typedText = ""
        wordStart = NSNotFound
        wordMode = effectiveMode(client)
        if wordMode == .direct {
            wordStart = client.selectedRange().location
        }
    }

    /// The mode for a new word: terminal mode in terminals; direct mode falls back to the
    /// draft in apps that ignored a replacement.
    private func effectiveMode(_ client: IMKTextInput) -> WordMode {
        if terminalApp {
            return .terminal
        }
        if state.mode == .direct && !RuEnInputController.appsWithoutReplace.contains(app(client)) {
            return .direct
        }
        return .marked
    }

    /// The client's bundle ID. Asking the app is a round trip to its process, so it is
    /// asked once per activation instead of on every key.
    private func app(_ client: IMKTextInput) -> String {
        if let id = appID { return id }
        let id = client.bundleIdentifier() ?? "unknown"
        appID = id
        return id
    }

    /// Draft mode: true when the draft has vanished although the word is not finished
    /// (the app ended it itself, for example on a click it did not pass to us). Asked
    /// only after a pause and only in apps that report the draft, so normal typing
    /// costs no extra requests and apps that do not report it are never misjudged.
    private func draftLost(_ client: IMKTextInput) -> Bool {
        guard wordMode == .marked, markedSeen, pause > RuEnInputController.pauseBeforeCheck else { return false }
        guard client.markedRange().location == NSNotFound else { return false }
        Diagnostics.shared.write("app=\(app(client)) mode=marked draft=ended-by-app")
        return true
    }

    private func resetWord() {
        strokes = []
        forced = nil
        matchedRetype = nil
        appliedLesson = nil
        typedText = ""
        wordStart = NSNotFound
    }

    /// Direct mode: the caret is still within the word we are typing. Some apps report
    /// the caret position with a delay, so anything between the start and the end counts.
    private func caretInsideWord(_ client: IMKTextInput) -> Bool {
        guard wordStart != NSNotFound else { return true }
        let selection = client.selectedRange()
        guard selection.location != NSNotFound else { return true }
        let end = wordStart + (typedText as NSString).length
        return selection.length == 0 && selection.location >= wordStart && selection.location <= end
    }

    private func showMarked(_ client: IMKTextInput) {
        let text = render(shown)
        let length = (text as NSString).length
        client.setMarkedText(text, selectionRange: NSRange(location: length, length: 0), replacementRange: noReplacement)
        let id = app(client)
        // The check below runs once per app; on later keys the line is not even built.
        Diagnostics.shared.writeOnce("marked|\(id)",
            "app=\(id) mode=marked marked_text=\(client.markedRange().location != NSNotFound ? "ok" : "not-reported")")
    }

    private func typeDirect(_ stroke: Stroke, lang: Lang, client: IMKTextInput) {
        if strokes.count == 1 {
            shown = lang
            insertDirect(stroke.text(lang), client)
            return
        }
        if lang != shown {
            switch replaceWord(with: render(lang), client: client, reason: "live") {
            case .done, .failed:
                // After a failure the new text, with this key in it, follows the old one.
                shown = lang
                return
            case .skipped:
                break
            }
        }
        insertDirect(stroke.text(shown), client)
    }

    private func insertDirect(_ text: String, _ client: IMKTextInput) {
        client.insertText(text, replacementRange: noReplacement)
        typedText += text
    }

    /// Direct mode: replaces the word typed so far with `newText` in one step.
    private func replaceWord(with newText: String, client: IMKTextInput, reason: String) -> Replacement {
        let id = app(client)
        guard !RuEnInputController.appsWithoutReplace.contains(id) else { return .skipped }
        guard wordStart != NSNotFound else {
            Diagnostics.shared.writeOnce("nostart|\(id)", "app=\(id) mode=direct replace=skipped why=no-caret-position")
            return .skipped
        }
        let oldLength = (typedText as NSString).length
        let range = NSRange(location: wordStart, length: oldLength)
        let current = client.attributedSubstring(from: range)?.string
        if let current = current, current != typedText {
            Diagnostics.shared.write("app=\(id) mode=direct replace=skipped why=text-mismatch")
            return .skipped
        }
        client.insertText(newText, replacementRange: range)
        let newLength = (newText as NSString).length
        let after = client.selectedRange().location
        var caret = "unknown"
        if after == wordStart + newLength {
            caret = "exact"
        } else if after == wordStart + oldLength + newLength {
            // The app inserted instead of replacing. Keep following the new copy; the
            // next words in this app are typed as a draft.
            RuEnInputController.appsWithoutReplace.insert(id)
            wordStart += oldLength
            typedText = newText
            Diagnostics.shared.write("app=\(id) mode=direct replace=FAILED reason=\(reason) readable=\(current != nil) next=draft")
            return .failed
        } else if after != NSNotFound {
            caret = "offset\(after - (wordStart + newLength))"
        }
        Diagnostics.shared.write("app=\(id) mode=direct replace=done reason=\(reason) readable=\(current != nil) caret=\(caret)")
        typedText = newText
        return .done
    }

    /// Ends the current word: applies the final decision and commits it.
    private func finishWord(_ client: IMKTextInput) {
        guard !strokes.isEmpty else { return }
        // The word before this one was kept as it was: the lesson that decided it was right.
        if let id = pendingConfirm {
            state.lessons.confirm(id)
        }
        pendingConfirm = nil
        autoFixTarget = nil
        let contextBefore = context
        appliedLesson = nil
        // In a terminal the letters are already there: the word stays as typed.
        let decided = wordMode == .terminal ? shown : (forced ?? finalDecision())
        var start = NSNotFound
        var text = ""
        var next: Lang?
        switch wordMode {
        case .marked:
            text = render(decided)
            start = client.markedRange().location
            if start != NSNotFound { markedSeen = true }
            client.insertText(text, replacementRange: noReplacement)
            shown = decided
        case .direct:
            if decided != shown {
                switch replaceWord(with: render(decided), client: client, reason: "final") {
                case .done, .failed:
                    shown = decided
                case .skipped:
                    break
                }
            }
            text = typedText
            start = wordStart
        case .terminal:
            text = typedText
            start = 0  // not used: a terminal word is fixed by erasing it
            if forced == nil {
                next = terminalNext()
                if let lang = next, lang != shown, state.isAutoFix(currentApp) {
                    autoFixTarget = lang
                }
            }
        }
        if let erased = matchedRetype, let lang = forced {
            learnFromRetype(erased, lang, ru: render(.ru), en: render(.en), context: contextBefore)
        } else if let manual = forced {
            learn(signature, manual, ru: render(.ru), en: render(.en), context: contextBefore)
        }
        setContext(next ?? shown)
        let lesson = forced == nil ? appliedLesson : nil
        if start != NSNotFound {
            lastWord = CommittedWord(start: start, text: text, strokes: strokes, lang: shown,
                                     contextBefore: contextBefore, trailingSpaces: 0,
                                     terminal: wordMode == .terminal, lesson: lesson)
        } else {
            lastWord = nil
        }
        pendingConfirm = lesson
        resetWord()
    }

    /// Remembers a choice made with Shift, with the language of the word before and the app.
    /// If the choice is what the model decides by itself, the lessons that decided the word
    /// here are dropped instead: a second Shift tap undoes the first one.
    private func learn(_ signature: String, _ lang: Lang, ru: String, en: String, context: Lang) {
        let model = modelVerdict(ru: ru, en: en, context: context)
        let id = currentApp
        if model.lang == lang {
            state.lessons.forget(signature, prev: context, app: id)
            // A lesson from another app or about "cd" (for "CD") may still apply: overrule it here.
            if let still = state.lessons.lookup(signature, prev: context, app: id, modelOdds: model.odds),
               still.lang != lang {
                state.lessons.teach(signature, lang, prev: context, app: id)
                Diagnostics.shared.write("learned: shift taught")
            } else {
                Diagnostics.shared.write("learned: shift forgot")
            }
        } else {
            state.lessons.teach(signature, lang, prev: context, app: id)
            Diagnostics.shared.write("learned: shift taught")
        }
    }

    /// The user erased a word and typed the same keys again, and got the other language.
    /// The lesson that chose the erased word's language gets weaker; a new lesson starts weak
    /// (it works from the second time) unless the model already agrees.
    private func learnFromRetype(_ erased: WordErasure, _ lang: Lang, ru: String, en: String, context: Lang) {
        if let id = erased.lesson {
            state.lessons.contradict(id)
            if let left = state.lessons.strength(of: id), left >= Lessons.activeStrength {
                Diagnostics.shared.write("learned: retype weakened a lesson, left=\(left)")
                return
            }
        }
        if modelVerdict(ru: ru, en: en, context: context).lang == lang {
            Diagnostics.shared.write("learned: retype, model agrees")
            return
        }
        let strength = state.lessons.recordRetype(LearnedWords.signature(en), lang, prev: context, app: currentApp)
        Diagnostics.shared.write("learned: retype strength=\(strength)")
    }

    // MARK: - Manual switch (Shift tap)

    private func flip(_ client: IMKTextInput) {
        // A Shift tap before a waiting auto-fix was sent: the user fixes it by hand instead.
        cancelAutoFix("shift")
        pendingConfirm = nil
        erasure = nil
        retype = nil
        if !strokes.isEmpty && draftLost(client) {
            resetWord()
            lastWord = nil
        }
        if !strokes.isEmpty {
            let target = shown.other
            matchedRetype = nil  // a choice made by hand
            switch wordMode {
            case .marked:
                forced = target
                shown = target
                showMarked(client)
            case .direct:
                switch replaceWord(with: render(target), client: client, reason: "manual") {
                case .done, .failed:
                    forced = target
                    shown = target
                case .skipped:
                    break
                }
            case .terminal:
                let newText = render(target)
                sendTerminalText(TerminalText.replacement(erasing: typedText.count, with: newText), client: client)
                typedText = newText
                forced = target
                shown = target
                Diagnostics.shared.write("app=\(app(client)) terminal fix=word")
            }
            return
        }
        if let word = lastWord, fixLastWord(word, client: client) {
            return
        }
        // Nothing to fix: the next word starts in the other language.
        setContext(context.other)
    }

    /// Converts the word just committed (and the spaces after it) to the other language.
    private func fixLastWord(_ word: CommittedWord, client: IMKTextInput) -> Bool {
        if word.terminal {
            return fixTerminalWord(word, client: client)
        }
        let id = app(client)
        guard !RuEnInputController.appsWithoutReplace.contains(id) else {
            Diagnostics.shared.write("app=\(id) fix-last=skipped why=no-replace")
            return false
        }
        let spaces = String(repeating: " ", count: word.trailingSpaces)
        let oldText = word.text + spaces
        let oldLength = (oldText as NSString).length
        let selection = client.selectedRange()
        guard selection.location == word.start + oldLength, selection.length == 0 else {
            Diagnostics.shared.write("app=\(id) fix-last=skipped why=caret-moved")
            return false
        }
        let range = NSRange(location: word.start, length: oldLength)
        let current = client.attributedSubstring(from: range)?.string
        if let current = current, current != oldText {
            Diagnostics.shared.write("app=\(id) fix-last=skipped why=text-mismatch")
            return false
        }
        let target = word.lang.other
        let newWord = word.strokes.map { $0.text(target) }.joined()
        let newText = newWord + spaces
        client.insertText(newText, replacementRange: range)
        let after = client.selectedRange().location

        let ruText = word.strokes.map { $0.ru }.joined()
        let enText = word.strokes.map { $0.en }.joined()
        learn(LearnedWords.signature(enText), target, ru: ruText, en: enText, context: word.contextBefore)
        setContext(target)

        if after == word.start + oldLength + (newText as NSString).length {
            // The app put the new word after the old one instead of replacing it: both are
            // in the text now. From here on Shift does not convert finished words in this app.
            RuEnInputController.appsWithoutReplace.insert(id)
            Diagnostics.shared.write("app=\(id) fix-last=FAILED readable=\(current != nil)")
            lastWord = nil
            return true
        }
        let caret = after == word.start + (newText as NSString).length ? "exact" : "unknown"
        Diagnostics.shared.write("app=\(id) fix-last=done readable=\(current != nil) caret=\(caret)")
        lastWord = CommittedWord(start: word.start, text: newWord, strokes: word.strokes, lang: target,
                                 contextBefore: word.contextBefore, trailingSpaces: word.trailingSpaces)
        return true
    }

    /// Build 7: the word just finished with a space reads as the other language and auto-fix is
    /// on for this app. Returns true when the space was typed by us as part of the fix.
    private func startAutoFix(_ word: CommittedWord, client: IMKTextInput) -> Bool {
        autoFixTarget = nil
        let target = word.lang.other
        let newWord = word.strokes.map { $0.text(target) }.joined()
        let id = app(client)
        let fixed = CommittedWord(start: 0, text: newWord, strokes: word.strokes, lang: target,
                                  contextBefore: word.contextBefore, trailingSpaces: 1, terminal: true)
        if TerminalText.immediateApps.contains(id) {
            // The space has not been typed yet: erase the word, type it again and the space.
            client.insertText(TerminalText.replacement(erasing: word.text.count, with: newWord + " "),
                              replacementRange: noReplacement)
            lastWord = fixed
            Diagnostics.shared.write("app=\(id) terminal auto-fix=done")
            return true
        }
        // The space goes to the app now; the fix follows after a pause in typing.
        autoFix = TerminalAutoFix(erase: word.text.count + 1, base: newWord + " ")
        autoFixClient = client
        autoFixResult = fixed
        scheduleAutoFix()
        return false
    }

    /// Something typed while a fix waits: it is typed again after the corrected word.
    private func appendAutoFix(_ text: String) {
        guard autoFix != nil else { return }
        autoFix!.typed(text)
        autoFixKept = true
        if autoFix!.tail.count > TerminalText.autoFixTailLimit {
            cancelAutoFix("long")
        } else {
            scheduleAutoFix()
        }
    }

    private func scheduleAutoFix() {
        autoFixWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.fireAutoFix()
        }
        autoFixWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + TerminalText.autoFixPause, execute: work)
    }

    private func fireAutoFix() {
        autoFixWork = nil
        guard let fix = autoFix, let client = autoFixClient else { return }
        if shiftDown {
            // Shift is held (a capital letter is coming): Termius would drop the text now.
            scheduleAutoFix()
            return
        }
        client.insertText(fix.replacement, replacementRange: noReplacement)
        if fix.tail.isEmpty && strokes.isEmpty, let fixed = autoFixResult, lastWord != nil {
            lastWord = fixed  // Shift right after it now turns the word back
        }
        autoFix = nil
        autoFixClient = nil
        autoFixResult = nil
        Diagnostics.shared.write("app=\(appID ?? "unknown") terminal auto-fix=done after-pause")
    }

    private func cancelAutoFix(_ why: String) {
        guard autoFix != nil else { return }
        autoFixWork?.cancel()
        autoFixWork = nil
        autoFix = nil
        autoFixClient = nil
        autoFixResult = nil
        Diagnostics.shared.write("app=\(appID ?? "unknown") terminal auto-fix=skipped why=\(why)")
    }

    /// Build 6: sends a terminal fix a moment later, after the Shift key-up has reached the
    /// app. Termius (xterm.js) drops text from an input method while a key is still down.
    private func sendTerminalText(_ text: String, client: IMKTextInput) {
        flushTerminalText()
        pendingTerminalText = (text: text, client: client)
        let work = DispatchWorkItem { [weak self] in
            self?.flushTerminalText()
        }
        pendingTerminalWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + TerminalText.delay, execute: work)
    }

    /// Sends the waiting fix now. Default: as typed text. `terminalFix draft`: as a draft
    /// that is committed at once, the way input methods for Chinese and Japanese send text.
    private func flushTerminalText() {
        pendingTerminalWork?.cancel()
        pendingTerminalWork = nil
        guard let pending = pendingTerminalText else { return }
        pendingTerminalText = nil
        let method = state.terminalFixMethod
        if method == "draft" {
            let length = (pending.text as NSString).length
            pending.client.setMarkedText(pending.text, selectionRange: NSRange(location: length, length: 0),
                                         replacementRange: noReplacement)
        }
        pending.client.insertText(pending.text, replacementRange: noReplacement)
        let id = appID ?? "unknown"
        Diagnostics.shared.writeOnce("termsend|\(id)|\(method)", "app=\(id) terminal send=\(method)")
    }

    /// Terminal mode: erases the word just typed (and the spaces after it) with DEL and
    /// types it again in the other language.
    private func fixTerminalWord(_ word: CommittedWord, client: IMKTextInput) -> Bool {
        let target = word.lang.other
        let newWord = word.strokes.map { $0.text(target) }.joined()
        let spaces = String(repeating: " ", count: word.trailingSpaces)
        sendTerminalText(TerminalText.replacement(erasing: word.text.count + word.trailingSpaces,
                                                  with: newWord + spaces), client: client)
        let ruText = word.strokes.map { $0.ru }.joined()
        learn(LearnedWords.signature(word.keys), target, ru: ruText, en: word.keys, context: word.contextBefore)
        setContext(target)
        Diagnostics.shared.write("app=\(app(client)) terminal fix=last-word")
        lastWord = CommittedWord(start: 0, text: newWord, strokes: word.strokes, lang: target,
                                 contextBefore: word.contextBefore, trailingSpaces: word.trailingSpaces,
                                 terminal: true)
        return true
    }

    // MARK: - Menu (shown in the input menu while RU/EN Auto is selected)

    override func menu() -> NSMenu! {
        let menu = NSMenu(title: "RU/EN Auto")

        let markedItem = NSMenuItem(title: "Режим: черновик (слово подчёркнуто до пробела)",
                                    action: #selector(useMarkedMode(_:)), keyEquivalent: "")
        markedItem.target = self
        markedItem.state = state.mode == .marked ? .on : .off
        menu.addItem(markedItem)

        let directItem = NSMenuItem(title: "Режим: прямой ввод с заменой слова",
                                    action: #selector(useDirectMode(_:)), keyEquivalent: "")
        directItem.target = self
        directItem.state = state.mode == .direct ? .on : .off
        menu.addItem(directItem)

        menu.addItem(NSMenuItem.separator())

        // Build 4. On: "D" alone is always Latin (Ctrl+D). Off: only after an English word,
        // so "Я" and "В" can start a Russian sentence.
        let capitalItem = NSMenuItem(title: "Одиночная заглавная буква всегда латинская",
                                     action: #selector(toggleLoneCapital(_:)), keyEquivalent: "")
        capitalItem.target = self
        capitalItem.state = state.loneCapitalLatin ? .on : .off
        menu.addItem(capitalItem)

        // Build 5: terminal mode for the app in front.
        let id = menuApp()
        let terminalItem = NSMenuItem(title: "Терминальный режим в «\(RuEnInputController.shortName(id))»: буквы сразу, без черновика",
                                      action: #selector(toggleTerminalMode(_:)), keyEquivalent: "")
        terminalItem.target = self
        terminalItem.state = state.isTerminalMode(id) ? .on : .off
        terminalItem.isEnabled = id != "unknown"
        menu.addItem(terminalItem)

        // Build 7: auto-fix for this app (terminal mode only) and the window with the app list.
        let fixItem = NSMenuItem(title: "Автоисправление слов в «\(RuEnInputController.shortName(id))» (стирает и печатает заново)",
                                 action: #selector(toggleAutoFix(_:)), keyEquivalent: "")
        fixItem.target = self
        fixItem.state = state.isAutoFix(id) ? .on : .off
        fixItem.isEnabled = id != "unknown" && state.isTerminalMode(id)
        menu.addItem(fixItem)

        let listItem = NSMenuItem(title: "Приложения терминального режима…",
                                  action: #selector(openAppList(_:)), keyEquivalent: "")
        listItem.target = self
        menu.addItem(listItem)

        menu.addItem(NSMenuItem.separator())

        let layoutsItem = NSMenuItem(title: "Раскладки: \(state.layouts?.ru.name ?? "?") + \(state.layouts?.en.name ?? "?")",
                                     action: nil, keyEquivalent: "")
        layoutsItem.isEnabled = false
        menu.addItem(layoutsItem)

        menu.addItem(NSMenuItem.separator())
        addLearnedWords(to: menu)

        let learnedItem = NSMenuItem(title: "Забыть все выученные слова (\(state.lessons.count))",
                                     action: #selector(resetLearned(_:)), keyEquivalent: "")
        learnedItem.target = self
        menu.addItem(learnedItem)
        menu.addItem(NSMenuItem.separator())

        let logItem = NSMenuItem(title: "Открыть журнал диагностики",
                                 action: #selector(openLog(_:)), keyEquivalent: "")
        logItem.target = self
        menu.addItem(logItem)

        return menu
    }

    @objc private func useMarkedMode(_ sender: Any?) {
        switchMode(.marked)
    }

    @objc private func useDirectMode(_ sender: Any?) {
        switchMode(.direct)
    }

    /// Lists the active lessons; a click on one removes just that lesson.
    private func addLearnedWords(to menu: NSMenu) {
        let entries = state.lessons.entries
        let header = NSMenuItem(title: entries.isEmpty ? "Выученных слов пока нет"
                                                       : "Выученные слова (щелчок удаляет слово):",
                                action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        for lesson in entries.prefix(RuEnInputController.menuLimit) {
            let item = NSMenuItem(title: lessonTitle(lesson),
                                  action: #selector(forgetLearnedWord(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = lesson.id
            item.indentationLevel = 1
            menu.addItem(item)
        }
        if entries.count > RuEnInputController.menuLimit {
            let more = NSMenuItem(title: "… и ещё \(entries.count - RuEnInputController.menuLimit)",
                                  action: nil, keyEquivalent: "")
            more.isEnabled = false
            more.indentationLevel = 1
            menu.addItem(more)
        }
    }

    /// "гуд  (вместо uel)" for a Russian lesson, "uen  (вместо гут)" for an English one,
    /// then where it applies: "после русского слова, Notes".
    private func lessonTitle(_ lesson: Lesson) -> String {
        let russian = state.layouts?.russian(fromSignature: lesson.key) ?? lesson.key
        var title = lesson.language == .ru ? "\(russian)  (вместо \(lesson.key))" : "\(lesson.key)  (вместо \(russian))"
        if lesson.prev == Lang.ru.rawValue {
            title += ", после русского слова"
        } else if lesson.prev == Lang.en.rawValue {
            title += ", после английского слова"
        }
        if lesson.app != "*" {
            title += ", \(RuEnInputController.shortName(lesson.app))"
        }
        return title
    }

    /// "com.apple.Terminal" -> "Terminal".
    private static func shortName(_ bundleID: String) -> String {
        bundleID.split(separator: ".").last.map(String.init) ?? bundleID
    }

    /// The app the menu is shown for.
    private func menuApp() -> String {
        if let id = appID { return id }
        if let client = client(), let id = client.bundleIdentifier() {
            appID = id
            return id
        }
        return "unknown"
    }

    @objc private func forgetLearnedWord(_ sender: Any?) {
        // InputMethodKit passes a dictionary; the clicked item is under kIMKCommandMenuItemName.
        var item = sender as? NSMenuItem
        if item == nil, let info = sender as? [String: Any] {
            item = info[kIMKCommandMenuItemName] as? NSMenuItem
        }
        if item == nil, let info = sender as? NSDictionary {
            item = info.object(forKey: kIMKCommandMenuItemName) as? NSMenuItem
        }
        guard let clicked = item else {
            Diagnostics.shared.write("learned: menu click without an item")
            return
        }
        var id = clicked.representedObject as? String
        if id == nil {
            id = state.lessons.entries.first { lessonTitle($0) == clicked.title }?.id
        }
        guard let lessonID = id else { return }
        state.lessons.remove(lessonID)
        Diagnostics.shared.write("learned: one word removed from the menu, left=\(state.lessons.count)")
    }

    @objc private func toggleAutoFix(_ sender: Any?) {
        let id = menuApp()
        guard id != "unknown" else { return }
        cancelAutoFix("menu")
        let on = !state.isAutoFix(id)
        state.setAutoFix(id, on)
        Diagnostics.shared.write("app=\(id) auto-fix=\(on ? "on" : "off") by=menu")
    }

    @objc private func openAppList(_ sender: Any?) {
        AppListWindowController.shared.show()
    }

    @objc private func toggleTerminalMode(_ sender: Any?) {
        let id = menuApp()
        guard id != "unknown" else { return }
        cancelAutoFix("menu")
        if let client = client() {
            finishWord(client)
        }
        resetWord()
        lastWord = nil
        clearSignals()
        let on = !state.isTerminalMode(id)
        state.setTerminalMode(id, on)
        terminalApp = on
        context = on ? state.terminalLanguage : state.lastLanguage
        Diagnostics.shared.write("app=\(id) terminal-mode=\(on ? "on" : "off") by=menu")
    }

    @objc private func resetLearned(_ sender: Any?) {
        state.lessons.reset()
        Diagnostics.shared.write("learned: all words removed")
    }

    @objc private func openLog(_ sender: Any?) {
        Diagnostics.shared.write("log opened")
        _ = NSWorkspace.shared.open(Diagnostics.shared.url)
    }

    @objc private func toggleLoneCapital(_ sender: Any?) {
        state.loneCapitalLatin.toggle()
        Diagnostics.shared.write("lone-capital=\(state.loneCapitalLatin ? "latin" : "context")")
    }

    private func switchMode(_ mode: OutputMode) {
        if let client = client() {
            finishWord(client)
        }
        resetWord()
        lastWord = nil
        state.mode = mode
        Diagnostics.shared.write("mode=\(mode.rawValue)")
    }
}
