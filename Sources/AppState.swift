// AppState.swift
// Shared state of the input method process: the language engine, the keyboard
// layouts, settings, learned words and a privacy-safe diagnostics log.

import Foundation

enum OutputMode: String {
    /// The current word is shown as underlined "marked text" until a space or
    /// punctuation commits it in the chosen language. Nothing is ever erased.
    case marked
    /// Letters go straight into the document; when the decision changes, the
    /// word is replaced in place through the text input API (no Backspace, no clipboard).
    case direct
}

final class AppState {
    static let shared = AppState()

    let engine: LanguageEngine?
    let layouts: LayoutPair?
    /// Build 5: lessons with their context and app (Lessons.swift). The lessons of builds 1-4
    /// are taken over from UserDefaults "learnedWords" on the first start.
    let lessons: Lessons

    /// Language of the most recent word, used for the first word in a new text field.
    var lastLanguage: Lang {
        get { Lang(rawValue: UserDefaults.standard.string(forKey: "lastLanguage") ?? "") ?? .ru }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "lastLanguage") }
    }

    var mode: OutputMode {
        get { OutputMode(rawValue: UserDefaults.standard.string(forKey: "outputMode") ?? "") ?? .marked }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "outputMode") }
    }

    /// A capital letter typed as a word of its own ("D" in "Ctrl+D") stays Latin. When off,
    /// it stays Latin only after an English word, so "Я" and "В" can start a Russian sentence.
    var loneCapitalLatin: Bool {
        get { UserDefaults.standard.string(forKey: "loneCapital") != "context" }
        set { UserDefaults.standard.set(newValue ? "latin" : "context", forKey: "loneCapital") }
    }

    /// Build 5, terminal mode: the language letters are typed in, kept apart from other apps
    /// so that a Russian note does not make htop receive Russian letters. English at first.
    var terminalLanguage: Lang {
        get { Lang(rawValue: UserDefaults.standard.string(forKey: "terminalLanguage") ?? "") ?? .en }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "terminalLanguage") }
    }

    /// Terminal mode is on by default in terminals (ControlPrefix.isTerminal) and can be
    /// switched on or off for any app from the menu.
    func isTerminalMode(_ bundleID: String) -> Bool {
        if let choice = (UserDefaults.standard.dictionary(forKey: "terminalApps") as? [String: Bool])?[bundleID] {
            return choice
        }
        return ControlPrefix.isTerminal(bundleID)
    }

    /// Build 6: how a Shift fix is sent in a terminal: "text" (default) or "draft" (a draft
    /// committed at once). Set with `defaults write dev.ruenauto.inputmethod.RuEnAuto terminalFix draft`.
    var terminalFixMethod: String {
        UserDefaults.standard.string(forKey: "terminalFix") == "draft" ? "draft" : "text"
    }

    /// Build 7: apps where a wrong-language word in terminal mode is erased and typed again
    /// after the space. Off by default: in htop, mc or iftop the fix would arrive as keys.
    var autoFixApps: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: "autoFixApps") ?? [])
    }

    func isAutoFix(_ bundleID: String) -> Bool {
        autoFixApps.contains(bundleID)
    }

    func setAutoFix(_ bundleID: String, _ on: Bool) {
        var apps = autoFixApps
        if on {
            apps.insert(bundleID)
        } else {
            apps.remove(bundleID)
        }
        UserDefaults.standard.set(apps.sorted(), forKey: "autoFixApps")
    }

    /// Build 7: the apps the user chose for terminal mode (menu or app list window).
    var terminalChoices: [String: Bool] {
        UserDefaults.standard.dictionary(forKey: "terminalApps") as? [String: Bool] ?? [:]
    }

    func setTerminalMode(_ bundleID: String, _ on: Bool) {
        var choices = UserDefaults.standard.dictionary(forKey: "terminalApps") as? [String: Bool] ?? [:]
        choices[bundleID] = on
        UserDefaults.standard.set(choices, forKey: "terminalApps")
    }

    private init() {
        let started = Date()
        engine = LanguageEngine.loadFromBundle()
        layouts = LayoutPair.detect()
        lessons = Lessons.loadDefault()
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        Diagnostics.shared.write("start build=\(build) engine=\(engine != nil ? "ok" : "MISSING") "
            + "ru=\(layouts?.ru.id ?? "none") en=\(layouts?.en.id ?? "none") load_ms=\(ms)")
        if lessons.droppedOnLoad > 0 {
            Diagnostics.shared.write("learned: dropped \(lessons.droppedOnLoad) single-letter lessons")
        }
        if lessons.migrated > 0 {
            Diagnostics.shared.write("learned: moved \(lessons.migrated) lessons to lessons.json")
        }
        if lessons.unreadable {
            Diagnostics.shared.write("learned: lessons.json could not be read")
        }
        // Build 6: in Termius a Shift fix in build 5 changed nothing on screen, so the lessons it
        // taught there (often a second Shift that flipped the word back) are dropped once.
        if !UserDefaults.standard.bool(forKey: "termiusLessonsCleaned") {
            let removed = lessons.removeAll(forApps: Lessons.termiusApps)
            UserDefaults.standard.set(true, forKey: "termiusLessonsCleaned")
            if removed > 0 {
                Diagnostics.shared.write("learned: removed \(removed) lessons from Termius (build 5 fixes did not reach it)")
            }
        }
        Diagnostics.shared.write("learned: \(lessons.count) active of \(lessons.allCount)")
    }
}

/// Words the user corrected by hand (Shift tap). Key: the keystrokes as typed in the
/// English layout, lowercased ("signature"). Stored locally in the app's preferences.
///
/// Build 5: the input method itself uses Lessons (Lessons.swift). This class remains for
/// its rules about signatures, for reading the old lessons once and for the self-test.
///
/// Build 4: a word typed in capitals only ("D", "CD") has its own lesson, so a lesson about
/// "D" does not change "d". A lesson about a lowercase word also covers its capitals ("cd"
/// covers "CD"). A single lowercase letter is never learned: "в", "и", "я" are too common
/// to be fixed by one Shift tap.
///
/// An English word is stored without the marks typed after it, so a lesson about "wtf"
/// also covers "wtf," and "wtf." (in the Russian layout these keys are the letters
/// б ю ж э х ъ ё, so a Russian word always keeps its full signature). Marks before a
/// word are never stripped: ",the" is how the Russian word "беру" looks in English.
final class LearnedWords {
    private var map: [String: String]
    private let store: UserDefaults?
    private static let key = "learnedWords"
    private static let lower = Set("abcdefghijklmnopqrstuvwxyz")
    private static let upper = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
    private static let letters = lower.union(upper)
    /// Lessons removed when loading (single lowercase letters learned by build 3 and older).
    private(set) var droppedOnLoad = 0

    /// `store` nil keeps the words in memory only (used by the self-test).
    init(store: UserDefaults? = .standard) {
        self.store = store
        let saved = store?.dictionary(forKey: LearnedWords.key) as? [String: String] ?? [:]
        map = LearnedWords.cleaned(saved)
        droppedOnLoad = saved.count - map.count
        if droppedOnLoad > 0 { save() }
    }

    /// The lessons without single lowercase letters. Builds 1-3 stored "d" for a lesson about
    /// "D" (Ctrl+D), which turned every Russian "в" into "d".
    static func cleaned(_ saved: [String: String]) -> [String: String] {
        saved.filter { !isSingleLowercase($0.key) }
    }

    /// The key of a lesson: the keys in the English layout, lowercased unless the word was
    /// typed in capitals only ("Ghbdtn" -> "ghbdtn", but "D" and "CD" stay as they are).
    static func signature(_ keys: String) -> String {
        isCaps(keys) ? keys : keys.lowercased()
    }

    /// Capital letters and no lowercase ones: "D", "CD", "WTF,".
    static func isCaps(_ text: String) -> Bool {
        text.contains { upper.contains($0) } && !text.contains { lower.contains($0) }
    }

    static func isSingleLowercase(_ text: String) -> Bool {
        text.count == 1 && lower.contains(text.first!)
    }

    var count: Int { map.count }

    /// All lessons, sorted, for the menu.
    var entries: [(signature: String, lang: Lang)] {
        var result: [(signature: String, lang: Lang)] = []
        for (key, value) in map {
            if let lang = Lang(rawValue: value) {
                result.append((signature: key, lang: lang))
            }
        }
        return result.sorted { $0.signature < $1.signature }
    }

    /// The signature without the non-letter keys at its end: "wtf," -> "wtf".
    static func core(_ signature: String) -> String {
        var chars = Array(signature)
        while let last = chars.last, !letters.contains(last) {
            chars.removeLast()
        }
        return String(chars)
    }

    func lookup(_ signature: String) -> Lang? {
        if let lang = exactLookup(signature) { return lang }
        // A lesson about the lowercase word also covers it in capitals ("cd" covers "CD").
        let lowered = signature.lowercased()
        if lowered != signature, !LearnedWords.isSingleLowercase(lowered) {
            return exactLookup(lowered)
        }
        return nil
    }

    private func exactLookup(_ signature: String) -> Lang? {
        if let value = map[signature] {
            return Lang(rawValue: value)
        }
        let key = LearnedWords.core(signature)
        if key != signature, map[key] == Lang.en.rawValue {
            return .en
        }
        return nil
    }

    func remember(_ signature: String, _ lang: Lang) {
        guard !signature.isEmpty else { return }
        let core = LearnedWords.core(signature)
        let key = lang == .en && !core.isEmpty ? core : signature
        // A single lowercase letter is never learned ("d" would turn every "в" into "d").
        guard !LearnedWords.isSingleLowercase(key) else { return }
        if key != signature {
            map.removeValue(forKey: signature)
        }
        map[key] = lang.rawValue
        save()
    }

    /// Drops the lesson that decided this word: the exact one, or else the English one
    /// for the same word without the marks after it.
    func forget(_ signature: String) {
        if map.removeValue(forKey: signature) == nil {
            let key = LearnedWords.core(signature)
            guard key != signature, map[key] == Lang.en.rawValue else { return }
            map.removeValue(forKey: key)
        }
        save()
    }

    /// Removes exactly this entry (menu item).
    func remove(_ signature: String) {
        guard map.removeValue(forKey: signature) != nil else { return }
        save()
    }

    func reset() {
        map = [:]
        save()
    }

    private func save() {
        store?.set(map, forKey: LearnedWords.key)
    }
}

/// Appends short technical lines to ~/Library/Logs/RuEnAuto.log.
/// It never records typed text: only app IDs, modes and whether operations worked.
final class Diagnostics {
    static let shared = Diagnostics()

    let url: URL
    /// Build 10: short event lines in RuEnAuto-trace.log (see trace).
    let traceURL: URL
    private var once = Set<String>()
    private let formatter: DateFormatter
    private let traceFormatter: DateFormatter
    /// The trace file is started over when it grows past this many bytes.
    static let traceLimit = 256 * 1024

    private init() {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library")
        let logs = library.appendingPathComponent("Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        url = logs.appendingPathComponent("RuEnAuto.log")
        traceURL = logs.appendingPathComponent("RuEnAuto-trace.log")
        formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        traceFormatter = DateFormatter()
        traceFormatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
    }

    /// Build 10: the order of activations, drafts and clicks, one short line each, in
    /// ~/Library/Logs/RuEnAuto-trace.log. Never typed text. Past 256 KB the file is kept as
    /// RuEnAuto-trace.old.log and a new one is started, so it never grows large.
    func trace(_ line: @autoclosure () -> String) {
        let text = "\(traceFormatter.string(from: Date())) \(line())\n"
        guard let data = text.data(using: .utf8) else { return }
        let files = FileManager.default
        if let size = (try? files.attributesOfItem(atPath: traceURL.path))?[.size] as? NSNumber,
           size.intValue > Diagnostics.traceLimit {
            let old = traceURL.deletingLastPathComponent().appendingPathComponent("RuEnAuto-trace.old.log")
            try? files.removeItem(at: old)
            try? files.moveItem(at: traceURL, to: old)
        }
        if let handle = try? FileHandle(forWritingTo: traceURL) {
            handle.seekToEndOfFile()
            handle.write(data)
            handle.closeFile()
        } else {
            try? data.write(to: traceURL)
        }
    }

    func write(_ line: String) {
        let text = "\(formatter.string(from: Date())) \(line)\n"
        guard let data = text.data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            handle.closeFile()
        } else {
            try? data.write(to: url)
        }
    }

    /// Writes the line only the first time this key is seen in this process. The line
    /// is built only then, so the questions it asks the app are not repeated on every key.
    func writeOnce(_ key: String, _ line: @autoclosure () -> String) {
        guard !once.contains(key) else { return }
        once.insert(key)
        write(line())
    }
}

/// Measures how long the input method spends on each key press and writes the average
/// and the maximum to the log every 500 keys. Only numbers are written, never text.
final class KeyTimer {
    static let shared = KeyTimer()

    private static let batch = 500
    private var keys = 0
    private var totalNs: UInt64 = 0
    private var maxNs: UInt64 = 0
    private var engineNs: UInt64 = 0
    private var engineMaxNs: UInt64 = 0

    /// Time spent in the language model alone (build 4), to tell it apart from the time
    /// the app takes to answer (drawing the draft, inserting text).
    func recordEngine(_ nanoseconds: UInt64) {
        engineNs &+= nanoseconds
        engineMaxNs = max(engineMaxNs, nanoseconds)
    }

    func record(_ nanoseconds: UInt64) {
        keys += 1
        totalNs &+= nanoseconds
        maxNs = max(maxNs, nanoseconds)
        guard keys >= KeyTimer.batch else { return }
        let averageUs = (totalNs / UInt64(keys) + 500) / 1000
        let maxUs = (maxNs + 500) / 1000
        let engineAverageUs = (engineNs / UInt64(keys) + 500) / 1000
        let engineMaxUs = (engineMaxNs + 500) / 1000
        Diagnostics.shared.write("perf keys=\(keys) avg_us=\(averageUs) max_us=\(maxUs) "
            + "engine_avg_us=\(engineAverageUs) engine_max_us=\(engineMaxUs)")
        keys = 0
        totalNs = 0
        maxNs = 0
        engineNs = 0
        engineMaxNs = 0
    }
}
