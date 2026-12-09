// Lessons.swift
// Build 5: what the input method has learned from the user, with the situation it was
// learned in. A lesson remembers the keys of a word, the language the user wanted, the
// language of the word before it and the app. Stored as JSON in
// ~/Library/Application Support/RuEnAuto/lessons.json.
//
// How a lesson is used:
// - Learned after a word in the same language (or in any context, as the lessons from
//   builds 1-4): it decides the word. A lesson from this app comes first; lessons from
//   other apps decide only when they agree with each other.
// - Learned after a word in the other language: it only nudges the model (20:1). So
//   "her -> рук" taught after a Russian word does not turn the English "her" into "рук"
//   after an English word, but a made-up word taught once still works everywhere.
//
// Strength: a Shift correction makes a lesson active at once (strength 2). Erasing a word
// and typing the same keys again is a weaker signal (strength 1): the lesson becomes active
// when it happens a second time. Every time a lesson decides a word and the user keeps it,
// it gets stronger (up to 9); a word decided by a lesson and then erased and retyped makes
// it weaker by 2, and at 0 it is removed.

import Foundation

struct Lesson: Codable {
    var key: String       // keys in the English layout (see LearnedWords.signature)
    var lang: String      // "ru" or "en"
    var prev: String      // language of the word before: "ru", "en" or "*" (any)
    var app: String       // bundle ID of the app, or "*" (any)
    var strength: Int
    var updated: Double   // seconds since 1970

    var id: String { "\(key)|\(prev)|\(app)" }
    var language: Lang? { Lang(rawValue: lang) }
    var active: Bool { strength >= Lessons.activeStrength }
}

/// A lesson that decided a word.
struct LessonHit {
    let lang: Lang
    let id: String
    /// false: the lesson only nudged the model (learned after a word in the other language).
    let hard: Bool
}

final class Lessons {
    static let activeStrength = 2
    static let maxStrength = 9
    static let limit = 2000
    /// How much a lesson from the other context nudges the model: 20 to 1.
    static let softBias = log(20.0)

    private var byKey: [String: [Lesson]] = [:]
    private let file: URL?
    /// Lessons taken over from builds 1-4 (UserDefaults "learnedWords") on the first start.
    private(set) var migrated = 0
    /// Single lowercase letters found in the old lessons and dropped.
    private(set) var droppedOnLoad = 0
    /// The file existed but could not be read.
    private(set) var unreadable = false

    /// `file` nil keeps the lessons in memory only (self-test).
    init(file: URL?, legacy: [String: String]) {
        self.file = file
        if let file = file, FileManager.default.fileExists(atPath: file.path) {
            if let data = try? Data(contentsOf: file),
               let saved = try? JSONDecoder().decode([Lesson].self, from: data) {
                for lesson in saved where lesson.language != nil && !LearnedWords.isSingleLowercase(lesson.key) {
                    insert(lesson)
                }
                return
            }
            unreadable = true
        }
        let cleaned = LearnedWords.cleaned(legacy)
        droppedOnLoad = legacy.count - cleaned.count
        let now = Date().timeIntervalSince1970
        for (key, value) in cleaned where Lang(rawValue: value) != nil {
            insert(Lesson(key: key, lang: value, prev: "*", app: "*", strength: Lessons.activeStrength, updated: now))
        }
        migrated = allCount
        if migrated > 0 { save() }
    }

    static func loadDefault() -> Lessons {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let file = support.appendingPathComponent("RuEnAuto", isDirectory: true)
            .appendingPathComponent("lessons.json")
        let legacy = UserDefaults.standard.dictionary(forKey: "learnedWords") as? [String: String] ?? [:]
        return Lessons(file: file, legacy: legacy)
    }

    // MARK: - Reading

    var allCount: Int { byKey.values.reduce(0) { $0 + $1.count } }

    /// Active lessons, sorted, for the menu.
    var entries: [Lesson] {
        byKey.values.flatMap { $0 }.filter { $0.active }.sorted { ($0.key, $0.prev, $0.app) < ($1.key, $1.prev, $1.app) }
    }

    var count: Int { entries.count }

    /// The keys a word's lessons may be stored under, in order: the keys as typed; for an
    /// English lesson the keys without the marks after the word ("wtf," -> "wtf"); then the
    /// same for the lowercase word ("CD" also follows a lesson about "cd").
    static func keys(for signature: String) -> [(key: String, englishOnly: Bool)] {
        var result: [(key: String, englishOnly: Bool)] = [(key: signature, englishOnly: false)]
        let core = LearnedWords.core(signature)
        if core != signature && !core.isEmpty { result.append((key: core, englishOnly: true)) }
        let lowered = signature.lowercased()
        if lowered != signature && !LearnedWords.isSingleLowercase(lowered) {
            result.append((key: lowered, englishOnly: false))
            let lowCore = LearnedWords.core(lowered)
            if lowCore != lowered && !lowCore.isEmpty { result.append((key: lowCore, englishOnly: true)) }
        }
        return result
    }

    private func candidates(_ signature: String) -> [Lesson] {
        for key in Lessons.keys(for: signature) {
            let found = (byKey[key.key] ?? []).filter { $0.active && (!key.englishOnly || $0.lang == Lang.en.rawValue) }
            if !found.isEmpty { return found }
        }
        return []
    }

    /// The lesson for this word, if one applies. `modelOdds` is the model's log(P(ru)/P(en))
    /// for the word in this context; without it (while the word is still being typed) only
    /// lessons learned in this context are used.
    func lookup(_ signature: String, prev: Lang, app: String, modelOdds: Double?) -> LessonHit? {
        let list = candidates(signature)
        guard !list.isEmpty else { return nil }
        let sameContext = list.filter { $0.prev == prev.rawValue || $0.prev == "*" }
        if !sameContext.isEmpty {
            let here = sameContext.filter { $0.app == app }
            guard let pick = Lessons.agreed(here.isEmpty ? sameContext : here) else { return nil }
            return LessonHit(lang: pick.lang, id: pick.id, hard: true)
        }
        guard let odds = modelOdds, let pick = Lessons.agreed(list) else { return nil }
        let nudged = odds + (pick.lang == .ru ? Lessons.softBias : -Lessons.softBias)
        let lang: Lang = nudged > 0 ? .ru : (nudged < 0 ? .en : prev)
        return lang == pick.lang ? LessonHit(lang: lang, id: pick.id, hard: false) : nil
    }

    /// The language all these lessons agree on and the strongest of them; nil if they disagree.
    private static func agreed(_ pool: [Lesson]) -> (lang: Lang, id: String)? {
        guard let first = pool.first, let lang = first.language,
              pool.allSatisfy({ $0.lang == first.lang }) else { return nil }
        var best = first
        for lesson in pool where (lesson.strength, lesson.updated) > (best.strength, best.updated) {
            best = lesson
        }
        return (lang: lang, id: best.id)
    }

    func strength(of id: String) -> Int? {
        find(id).map { byKey[$0.key]![$0.index].strength }
    }

    // MARK: - Learning

    /// Where a lesson about this word is stored: English lessons without the marks after the
    /// word. A single lowercase letter is never learned ("в", "и", "я" are too common).
    static func storageKey(_ signature: String, _ lang: Lang) -> String? {
        guard !signature.isEmpty else { return nil }
        let core = LearnedWords.core(signature)
        let key = lang == .en && !core.isEmpty ? core : signature
        return LearnedWords.isSingleLowercase(key) ? nil : key
    }

    /// A Shift correction: active at once.
    func teach(_ signature: String, _ lang: Lang, prev: Lang, app: String) {
        guard let key = Lessons.storageKey(signature, lang) else { return }
        if key != signature, let old = find("\(signature)|\(prev.rawValue)|\(app)") {
            byKey[old.key]?.remove(at: old.index)
        }
        let id = "\(key)|\(prev.rawValue)|\(app)"
        var strength = Lessons.activeStrength
        if let found = find(id) {
            let old = byKey[found.key]![found.index]
            if old.lang == lang.rawValue { strength = max(strength, old.strength) }
            byKey[found.key]!.remove(at: found.index)
        }
        insert(Lesson(key: key, lang: lang.rawValue, prev: prev.rawValue, app: app, strength: strength,
                      updated: Date().timeIntervalSince1970))
        save()
    }

    /// Erased and typed again with the same keys: a weaker signal. Returns the new strength.
    @discardableResult
    func recordRetype(_ signature: String, _ lang: Lang, prev: Lang, app: String) -> Int {
        guard let key = Lessons.storageKey(signature, lang) else { return 0 }
        let id = "\(key)|\(prev.rawValue)|\(app)"
        var strength = 1
        if let found = find(id) {
            let old = byKey[found.key]![found.index]
            strength = old.lang == lang.rawValue ? min(old.strength + 1, Lessons.maxStrength) : 1
            byKey[found.key]!.remove(at: found.index)
        }
        insert(Lesson(key: key, lang: lang.rawValue, prev: prev.rawValue, app: app, strength: strength,
                      updated: Date().timeIntervalSince1970))
        save()
        return strength
    }

    /// The word a lesson decided was kept: the lesson gets stronger.
    func confirm(_ id: String) {
        guard let found = find(id) else { return }
        var lesson = byKey[found.key]![found.index]
        guard lesson.strength < Lessons.maxStrength else { return }
        lesson.strength += 1
        lesson.updated = Date().timeIntervalSince1970
        byKey[found.key]![found.index] = lesson
        save()
    }

    /// The word a lesson decided was erased and typed again: the lesson gets weaker.
    func contradict(_ id: String) {
        guard let found = find(id) else { return }
        var lesson = byKey[found.key]![found.index]
        lesson.strength -= 2
        if lesson.strength <= 0 {
            byKey[found.key]!.remove(at: found.index)
            if byKey[found.key]!.isEmpty { byKey.removeValue(forKey: found.key) }
        } else {
            lesson.updated = Date().timeIntervalSince1970
            byKey[found.key]![found.index] = lesson
        }
        save()
    }

    /// Shift back to the model's choice: drops the lessons that decided this word here
    /// (this context or any, this app or any). Lessons from other apps stay.
    func forget(_ signature: String, prev: Lang, app: String) {
        for key in Lessons.keys(for: signature).prefix(2) {
            guard var list = byKey[key.key] else { continue }
            let before = list.count
            list.removeAll { lesson in
                (!key.englishOnly || lesson.lang == Lang.en.rawValue)
                    && (lesson.prev == prev.rawValue || lesson.prev == "*")
                    && (lesson.app == app || lesson.app == "*")
            }
            guard list.count != before else { continue }
            byKey[key.key] = list.isEmpty ? nil : list
            save()
            return
        }
    }

    /// Termius by bundle ID (build 6 cleanup).
    static let termiusApps: Set<String> = ["com.termius-dmg.mac", "com.termius.mac"]

    /// Removes every lesson learned in these apps. Returns how many were removed.
    @discardableResult
    func removeAll(forApps apps: Set<String>) -> Int {
        var removed = 0
        for (key, list) in byKey {
            let kept = list.filter { !apps.contains($0.app) }
            removed += list.count - kept.count
            byKey[key] = kept.isEmpty ? nil : kept
        }
        if removed > 0 { save() }
        return removed
    }

    /// Removes exactly this lesson (menu item).
    func remove(_ id: String) {
        guard let found = find(id) else { return }
        byKey[found.key]!.remove(at: found.index)
        if byKey[found.key]!.isEmpty { byKey.removeValue(forKey: found.key) }
        save()
    }

    func reset() {
        byKey = [:]
        save()
    }

    // MARK: - Storage

    private func find(_ id: String) -> (key: String, index: Int)? {
        guard let bar = id.firstIndex(of: "|") else { return nil }
        let key = String(id[..<bar])
        guard let index = byKey[key]?.firstIndex(where: { $0.id == id }) else { return nil }
        return (key: key, index: index)
    }

    private func insert(_ lesson: Lesson) {
        byKey[lesson.key, default: []].append(lesson)
        if allCount > Lessons.limit { trim() }
    }

    /// Keeps the file small: drops the weakest, oldest lessons first.
    private func trim() {
        let all = byKey.values.flatMap { $0 }.sorted { ($0.strength, $0.updated) < ($1.strength, $1.updated) }
        for lesson in all.prefix(allCount - Lessons.limit) {
            byKey[lesson.key]?.removeAll { $0.id == lesson.id }
            if byKey[lesson.key]?.isEmpty == true { byKey.removeValue(forKey: lesson.key) }
        }
    }

    private func save() {
        guard let file = file else { return }
        let all = byKey.values.flatMap { $0 }.sorted { ($0.key, $0.prev, $0.app) < ($1.key, $1.prev, $1.app) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(all) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
