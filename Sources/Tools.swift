// Tools.swift
// Command-line helpers used by build.sh: registration and a self-test.

import Carbon
import Foundation

enum Installer {
    /// Registers the bundle with the Text Input Sources system, so it appears in
    /// System Settings without logging out.
    static func register() -> Bool {
        let url = Bundle.main.bundleURL
        let status = TISRegisterInputSource(url as CFURL)
        if status == 0 {
            print("OK: метод ввода зарегистрирован (\(url.path))")
            return true
        }
        print("Ошибка TISRegisterInputSource: \(status) (\(url.path))")
        return false
    }
}

enum SelfTest {
    static func run() -> Bool {
        var ok = true

        // 1. Dictionaries and engine.
        let started = Date()
        guard let engine = LanguageEngine.loadFromBundle() else {
            print("ОШИБКА: словари ru.txt / en.txt не найдены в Resources")
            return false
        }
        let loadMs = Int(Date().timeIntervalSince(started) * 1000)
        print("Словари: RU \(engine.ru.wordCount) слов + \(engine.ru.extraCount) сокращений и IT-слов, "
            + "EN \(engine.en.wordCount) слов + \(engine.en.extraCount) сокращений и IT-слов, загрузка \(loadMs) мс")

        // 2. Decisions must match the reference model the parameters were tuned on.
        if let url = Bundle.main.url(forResource: "selftest", withExtension: "tsv"),
           let text = try? String(contentsOf: url, encoding: .utf8) {
            var total = 0
            var failed = 0
            for line in text.split(separator: "\n") {
                let f = line.split(separator: "\t", omittingEmptySubsequences: false).map { String($0) }
                guard f.count == 5, let context = Lang(rawValue: f[2]), let expected = Lang(rawValue: f[4]) else {
                    continue
                }
                total += 1
                // Mode 1: complete word; 0: being typed; 2: being typed, the draft has switched.
                let got = engine.decide(ru: f[1], en: f[0], context: context, complete: f[3] == "1",
                                        switched: f[3] == "2")
                if got != expected {
                    failed += 1
                    if failed <= 5 {
                        print("  расхождение: \(f[0]) / \(f[1]) контекст=\(f[2]) ждали=\(f[4]) получили=\(got.rawValue)")
                    }
                }
            }
            print("Проверка алгоритма: \(total - failed) из \(total) совпали с эталоном")
            if total == 0 || failed * 100 > total {
                ok = false
            }
        } else {
            print("ОШИБКА: selftest.tsv не найден")
            ok = false
        }

        // 3. Build 3: the collisions and the flickering draft found in build 2.
        if !BuildChecks.run(engine) { ok = false }

        // 4. Learned words: marks typed after an English word do not matter, marks before
        //    it do, and Russian lessons keep the full keystrokes. Uses memory only.
        let words = LearnedWords(store: nil)
        var learnedOK = LearnedWords.core("wtf,") == "wtf"
        words.remember("wtf,", Lang.en)
        learnedOK = learnedOK && words.lookup("wtf") == Lang.en
        learnedOK = learnedOK && words.lookup("wtf.") == Lang.en
        learnedOK = learnedOK && words.lookup(",wtf") == nil
        words.remember("ckjdj", Lang.ru)
        learnedOK = learnedOK && words.lookup("ckjdj") == Lang.ru
        learnedOK = learnedOK && words.lookup("ckjdj.") == nil
        words.forget("wtf;")
        learnedOK = learnedOK && words.lookup("wtf") == nil
        learnedOK = learnedOK && words.count == 1
        print("Выученные слова: \(learnedOK ? "логика в порядке" : "ОШИБКА в логике")")
        if !learnedOK { ok = false }

        // 5. Build 4: capitals, tmux. Lessons about "D" do not touch "d", a single lowercase
        //    letter is never learned, "cd" also covers "CD"; "D" alone stays Latin; the key
        //    after ⌃B in a terminal goes to the app.
        if !Build4Checks.run() { ok = false }

        // 6. Build 5: lessons with context and app, erase-and-retype, terminal mode.
        if !Build5Checks.run(engine) { ok = false }

        // 7. Build 6: Shift fixes in Termius, a modifier event seen twice.
        if !Build6Checks.run() { ok = false }

        // 8. Build 7: terminal auto-fix.
        if !Build7Checks.run(engine) { ok = false }

        // 9. Build 9: the mouse events asked for keep Safari's clicks in order.
        if !Build9Checks.run() { ok = false }

        // 10. Build 10: clicks are asked for only while they matter.
        if !Build10Checks.run() { ok = false }

        // 11. Keyboard layouts: the keys G H B D T N must give "привет" and "ghbdtn".
        if let layouts = LayoutPair.detect() {
            print("Раскладки: RU = \(layouts.ru.name) [\(layouts.ru.id)], EN = \(layouts.en.name) [\(layouts.en.id)]")
            let keys: [UInt16] = [5, 4, 11, 2, 17, 45]
            let ru = keys.compactMap { layouts.ru.character(keyCode: $0, shift: false, capsLock: false) }.joined()
            let en = keys.compactMap { layouts.en.character(keyCode: $0, shift: false, capsLock: false) }.joined()
            print("Клавиши G H B D T N: RU «\(ru)», EN «\(en)»")
            if ru != "привет" || en != "ghbdtn" {
                print("ВНИМАНИЕ: раскладки дают неожиданные символы, проверьте, какие раскладки включены (README, раздел «Включение»)")
            }
            let shownInMenu = layouts.russian(fromSignature: "uel")
            print("Выученное «uel» в меню показывается как «\(shownInMenu)»")
            if shownInMenu != "гуд" {
                print("ВНИМАНИЕ: русские буквы в меню выученных слов могут отображаться неверно")
            }
            let decided = engine.decide(ru: "привет", en: "ghbdtn", context: .en, complete: true)
            print("Набор «ghbdtn» при английском контексте распознан как: \(decided == .ru ? "«привет»" : "английское слово")")
            if decided != .ru { ok = false }
        } else {
            print("ОШИБКА: не нашёл русскую и английскую раскладки")
            ok = false
        }

        print(ok ? "Самопроверка пройдена" : "Самопроверка НЕ пройдена")
        return ok
    }
}

/// Named checks for the cases fixed in build 3, printed so the user can read them.
enum BuildChecks {
    private struct Final {
        let ru: String
        let en: String
        let context: Lang
        let expected: Lang
    }

    /// Complete words. The last two show the other side of the fix: when both readings
    /// are real words, the language of the previous word wins.
    private static let finals: [Final] = [
        Final(ru: "беру", en: ",the", context: .en, expected: .ru),
        Final(ru: "рук", en: "her", context: .ru, expected: .ru),
        Final(ru: "шею", en: "it.", context: .ru, expected: .ru),
        Final(ru: "эээ", en: "'''", context: .ru, expected: .ru),
        Final(ru: "кук", en: "rer", context: .ru, expected: .ru),
        Final(ru: "сэму", en: "c've", context: .ru, expected: .ru),
        Final(ru: "да", en: "lf", context: .en, expected: .ru),
        Final(ru: "руки", en: "herb", context: .en, expected: .en),
        Final(ru: "душа", en: "leif", context: .en, expected: .en),
        Final(ru: "сные", en: "cyst", context: .en, expected: .en),
        Final(ru: "ещё", en: "to`", context: .en, expected: .ru),
        Final(ru: "руки", en: "herb", context: .ru, expected: .ru),
        Final(ru: "рук", en: "her", context: .en, expected: .en),
    ]

    /// The draft key by key: `expected` is the language it must show after each key.
    private struct Draft {
        let ru: String
        let en: String
        let context: Lang
        let expected: [Lang]
    }

    private static let drafts: [Draft] = [
        // github after a Russian word: п → gi → git → gith → githu → github, no jump back
        Draft(ru: "пшерги", en: "github", context: .ru, expected: [.ru, .en, .en, .en, .en, .en]),
        // гуд after an English word: «гуд» from the third key, not only after the space
        Draft(ru: "гуд", en: "uel", context: .en, expected: [.en, .en, .ru]),
        // жизнь after a Russian word: the first key shows «ж», not «;»
        Draft(ru: "жизнь", en: ";bpym", context: .ru, expected: [.ru, .ru, .ru, .ru, .ru]),
    ]

    static func run(_ engine: LanguageEngine) -> Bool {
        var failures: [String] = []
        for c in finals {
            let got = engine.decide(ru: c.ru, en: c.en, context: c.context, complete: true)
            if got != c.expected {
                let after = c.context == .ru ? "русского" : "английского"
                failures.append("«\(c.en)» / «\(c.ru)» после \(after) слова: ждали «\(c.expected == .ru ? c.ru : c.en)», "
                    + "получили «\(got == .ru ? c.ru : c.en)»")
            }
        }
        for d in drafts {
            let got = sequence(engine, ru: d.ru, en: d.en, context: d.context)
            if got != d.expected {
                let ru = Array(d.ru)
                let en = Array(d.en)
                let shown = got.enumerated().map { index, lang in
                    String(lang == .ru ? ru[0...index] : en[0...index])
                }
                failures.append("черновик «\(d.en)»: \(shown.joined(separator: " → "))")
            }
        }
        let total = finals.count + drafts.count
        print("Проверки сборки 3 (коллизии, «беру», черновик github и гуд): \(total - failures.count) из \(total)")
        for line in failures {
            print("  ошибка: \(line)")
        }
        return failures.isEmpty
    }

    /// What the draft shows after each key, the same way as RuEnInputController.liveDecision.
    private static func sequence(_ engine: LanguageEngine, ru: String, en: String, context: Lang) -> [Lang] {
        let ruChars = Array(ru)
        let enChars = Array(en)
        var shown: Lang?
        var result: [Lang] = []
        for i in 1...enChars.count {
            let lang = engine.decideLive(ru: String(ruChars[0..<i]), en: String(enChars[0..<i]),
                                         context: context, shown: shown)
            result.append(lang)
            shown = lang
        }
        return result
    }
}

/// Checks for build 4: capital letters, lessons and the key after ⌃ in terminals.
enum Build4Checks {
    static func run() -> Bool {
        var failures: [String] = []
        var total = 0
        func check(_ condition: Bool, _ what: String) {
            total += 1
            if !condition { failures.append(what) }
        }

        // Lessons.
        check(LearnedWords.signature("Ghbdtn") == "ghbdtn", "подпись «Ghbdtn»")
        check(LearnedWords.signature("D") == "D" && LearnedWords.signature("CD") == "CD", "подпись заглавных")
        check(LearnedWords.core("WTF,") == "WTF", "«WTF,» без запятой")
        check(LearnedWords.cleaned(["d": "en", "h": "en", "cd": "en", "uel": "ru"]) == ["cd": "en", "uel": "ru"],
              "старые уроки из одной строчной буквы удаляются")
        let words = LearnedWords(store: nil)
        words.remember("d", Lang.en)
        check(words.count == 0 && words.lookup("d") == nil, "строчная «d» не запоминается")
        words.remember("D", Lang.en)
        check(words.lookup("D") == Lang.en && words.lookup("d") == nil, "урок «D» не меняет «d»")
        words.remember("cd", Lang.en)
        check(words.lookup("cd") == Lang.en && words.lookup("CD") == Lang.en, "урок «cd» действует и на «CD»")

        // A capital letter alone.
        check(LanguageEngine.loneCapital(ru: "В", en: "D", context: .en, alwaysLatin: false) == .en,
              "«D» после английского слова")
        check(LanguageEngine.loneCapital(ru: "В", en: "D", context: .ru, alwaysLatin: true) == .en,
              "«D» всегда латинская")
        check(LanguageEngine.loneCapital(ru: "Я", en: "Z", context: .ru, alwaysLatin: false) == nil,
              "«Я» после русского слова при выключенной настройке")
        check(LanguageEngine.loneCapital(ru: "в", en: "d", context: .en, alwaysLatin: true) == nil,
              "строчная «d» решается моделью")
        check(LanguageEngine.loneCapital(ru: "Пр", en: "Gh", context: .en, alwaysLatin: true) == nil,
              "слово с заглавной буквы решается моделью")

        // The key after ⌃ in a terminal.
        check(ControlPrefix.isTerminal("com.apple.Terminal") && ControlPrefix.isTerminal("com.termius-dmg.mac")
              && ControlPrefix.isTerminal("com.googlecode.iterm2") && !ControlPrefix.isTerminal("com.apple.Safari"),
              "список терминалов")
        var prefix = ControlPrefix()
        prefix.arm(at: 100)
        let first = prefix.take(at: 100.4)
        let second = prefix.take(at: 100.6)
        prefix.arm(at: 200)
        let late = prefix.take(at: 203)
        check(first && !second && !late, "клавиша после ⌃B проходит один раз и только сразу")

        print("Проверки сборки 4 (заглавные буквы, уроки, tmux ⌃B D): \(total - failures.count) из \(total)")
        for line in failures {
            print("  ошибка: \(line)")
        }
        return failures.isEmpty
    }
}

/// Checks for build 5: lessons that know the word before and the app, the erase-and-retype
/// signal, lesson strength, and terminal mode. Lessons are kept in memory only here.
enum Build5Checks {
    static func run(_ engine: LanguageEngine) -> Bool {
        var failures: [String] = []
        var total = 0
        func check(_ condition: Bool, _ what: String) {
            total += 1
            if !condition { failures.append(what) }
        }
        let notes = "com.apple.Notes"
        let telegram = "ru.keepcoder.Telegram"
        let terminal = "com.apple.Terminal"

        // The lessons of builds 1-4 are taken over and work everywhere, as before.
        let old = Lessons(file: nil, legacy: ["cd": "en", "d": "en", "uel": "ru"])
        check(old.migrated == 2 && old.droppedOnLoad == 1, "перенос старых уроков")
        check(old.lookup("cd", prev: .ru, app: notes, modelOdds: nil)?.lang == .en
              && old.lookup("CD", prev: .en, app: terminal, modelOdds: nil)?.lang == .en
              && old.lookup("uel", prev: .en, app: telegram, modelOdds: nil)?.lang == .ru
              && old.lookup("d", prev: .ru, app: notes, modelOdds: nil) == nil,
              "старые уроки действуют везде")

        // "her -> рук" learned after a Russian word does not break the English "her".
        let lessons = Lessons(file: nil, legacy: [:])
        lessons.teach("her", .ru, prev: .ru, app: notes)
        check(lessons.lookup("her", prev: .ru, app: notes, modelOdds: nil)?.lang == .ru,
              "«рук» после русского слова")
        check(lessons.lookup("her", prev: .ru, app: telegram, modelOdds: nil)?.lang == .ru,
              "урок действует и в другом приложении")
        let herOdds = engine.logOdds(ru: "рук", en: "her", context: .en, complete: true) ?? 0
        check(lessons.lookup("her", prev: .en, app: notes, modelOdds: herOdds) == nil,
              "«her» после английского слова остаётся английским")

        // After a word in the other language a lesson only nudges the model.
        lessons.teach("zxq", .ru, prev: .ru, app: notes)
        check(lessons.lookup("zxq", prev: .en, app: notes, modelOdds: -1.0)?.lang == .ru
              && lessons.lookup("zxq", prev: .en, app: notes, modelOdds: -8.0) == nil,
              "урок из другого контекста только подталкивает модель")

        // Erased and typed again: a weak lesson, active from the second time.
        lessons.recordRetype("ndbn", .ru, prev: .en, app: telegram)
        let afterOne = lessons.lookup("ndbn", prev: .en, app: telegram, modelOdds: nil)
        lessons.recordRetype("ndbn", .ru, prev: .en, app: telegram)
        check(afterOne == nil && lessons.lookup("ndbn", prev: .en, app: telegram, modelOdds: nil)?.lang == .ru,
              "стёр и набрал заново: урок со второго раза")

        // Lessons from two apps that disagree: each app follows its own, a third the model.
        lessons.teach("ls", .en, prev: .ru, app: terminal)
        lessons.teach("ls", .ru, prev: .ru, app: notes)
        check(lessons.lookup("ls", prev: .ru, app: terminal, modelOdds: nil)?.lang == .en
              && lessons.lookup("ls", prev: .ru, app: notes, modelOdds: nil)?.lang == .ru
              && lessons.lookup("ls", prev: .ru, app: telegram, modelOdds: nil) == nil,
              "уроки разных приложений")

        // Strength: a kept word makes a lesson stronger, an erased and retyped one weaker.
        let id = "ujl|ru|\(notes)"
        lessons.teach("ujl", .ru, prev: .ru, app: notes)
        lessons.contradict(id)
        let removed = lessons.strength(of: id) == nil
        lessons.teach("ujl", .ru, prev: .ru, app: notes)
        lessons.confirm(id)
        lessons.confirm(id)
        lessons.contradict(id)
        check(removed && lessons.strength(of: id) == 2
              && lessons.lookup("ujl", prev: .ru, app: notes, modelOdds: nil)?.lang == .ru,
              "сила урока растёт и падает")

        // Shift back to the model's choice drops the lesson here.
        lessons.forget("her", prev: .ru, app: notes)
        check(lessons.lookup("her", prev: .ru, app: notes, modelOdds: nil) == nil, "второй Shift стирает урок")

        // The rules of build 4: case and marks after a word.
        lessons.teach("d", .en, prev: .ru, app: notes)
        lessons.teach("D", .en, prev: .ru, app: notes)
        lessons.teach("wtf,", .en, prev: .ru, app: notes)
        check(lessons.lookup("d", prev: .ru, app: notes, modelOdds: nil) == nil
              && lessons.lookup("D", prev: .ru, app: notes, modelOdds: nil)?.lang == .en
              && lessons.lookup("wtf.", prev: .ru, app: notes, modelOdds: nil)?.lang == .en
              && lessons.lookup(",wtf", prev: .ru, app: notes, modelOdds: nil) == nil,
              "регистр и знаки после слова")

        // Erasing a word: complete exactly when the word and its space are gone.
        var erasure = WordErasure(keys: "ghbdtn", lang: .en, contextBefore: .ru, lesson: nil, length: 7)
        var steps: [WordErasure.Step] = []
        for _ in 0..<8 {
            steps.append(erasure.backspace())
        }
        check(steps[5] == .erasing && steps[6] == .complete && steps[7] == .beyond, "стирание слова целиком")

        // Terminal mode: only a clear verdict switches the next word, commands never do.
        check(engine.terminalVerdict(ru: "привет", en: "ghbdtn") == .ru
              && engine.terminalVerdict(ru: "ыгвщ", en: "sudo") == .en
              && engine.terminalVerdict(ru: "приветб", en: "ghbdtn,") == .ru,
              "терминал: следующее слово на другом языке")
        check(engine.terminalVerdict(ru: "ды", en: "ls") == nil
              && engine.terminalVerdict(ru: "сфе", en: "cat") == nil
              && engine.terminalVerdict(ru: "ашдуюече", en: "file.txt") == nil,
              "терминал: команды не переключают язык")
        check(TerminalText.replacement(erasing: 4, with: "git ") == "\u{7f}\u{7f}\u{7f}\u{7f}git ",
              "терминал: стирание и повторный набор")

        print("Проверки сборки 5 (уроки с контекстом, повторный набор, терминал): \(total - failures.count) из \(total)")
        for line in failures {
            print("  ошибка: \(line)")
        }
        return failures.isEmpty
    }
}

/// Checks for build 6: the Shift fix in Termius is sent after the key-up, a repeated modifier
/// event is ignored, and the lessons build 5 taught in Termius are dropped.
enum Build6Checks {
    static func run() -> Bool {
        var failures: [String] = []
        var total = 0
        func check(_ condition: Bool, _ what: String) {
            total += 1
            if !condition { failures.append(what) }
        }

        var dedupe = EventDedupe()
        let first = dedupe.isRepeat(time: 10.0, key: 56, flags: 0)
        let copy = dedupe.isRepeat(time: 10.0, key: 56, flags: 0)
        let next = dedupe.isRepeat(time: 10.3, key: 56, flags: 0)
        check(!first && copy && !next, "одно нажатие Shift считается один раз")

        check(TerminalText.delay >= 0.05 && TerminalText.delay <= 0.3, "исправление уходит после отпускания Shift")

        let lessons = Lessons(file: nil, legacy: ["uel": "ru"])
        lessons.teach("ghbdtn", .en, prev: .en, app: "com.termius-dmg.mac")
        lessons.teach("vjq", .ru, prev: .en, app: "com.apple.Terminal")
        let removed = lessons.removeAll(forApps: Lessons.termiusApps)
        check(removed == 1 && lessons.allCount == 2
              && lessons.lookup("ghbdtn", prev: .en, app: "com.termius-dmg.mac", modelOdds: nil) == nil,
              "неверные уроки из Termius удаляются, остальные остаются")

        print("Проверки сборки 6 (Shift в Termius): \(total - failures.count) из \(total)")
        for line in failures {
            print("  ошибка: \(line)")
        }
        return failures.isEmpty
    }
}

/// Checks for build 7: the terminal auto-fix rewrites the wrong word and keeps what was typed
/// after it in order.
enum Build7Checks {
    static func run(_ engine: LanguageEngine) -> Bool {
        var failures: [String] = []
        var total = 0
        func check(_ condition: Bool, _ what: String) {
            total += 1
            if !condition { failures.append(what) }
        }
        let del = String(TerminalText.erase)

        // "ghbdtn " then "vbh" typed before the pause: all of it is typed again, corrected.
        var fix = TerminalAutoFix(erase: 7, base: "привет ")
        fix.typed("м")
        fix.typed("и")
        fix.typed("h")
        let erased = fix.backspace()
        fix.typed("р")
        check(erased && fix.replacement == String(repeating: del, count: 10) + "привет мир",
              "автоисправление: слово и всё набранное после него остаются по порядку")

        var empty = TerminalAutoFix(erase: 4, base: "git ")
        check(!empty.backspace() && empty.replacement == String(repeating: del, count: 4) + "git ",
              "автоисправление: Backspace по самому слову отменяет его")

        check(TerminalText.immediateApps.contains("com.apple.Terminal")
              && !TerminalText.immediateApps.contains("com.termius-dmg.mac")
              && TerminalText.autoFixPause > TerminalText.delay,
              "автоисправление: в Терминале сразу, в Termius после паузы")

        check(engine.terminalVerdict(ru: "привет", en: "ghbdtn") == .ru
              && engine.terminalVerdict(ru: "ды", en: "ls") == nil,
              "автоисправление: только явные слова, команды не трогает")

        print("Проверки сборки 7 (автоисправление в терминале): \(total - failures.count) из \(total)")
        for line in failures {
            print("  ошибка: \(line)")
        }
        return failures.isEmpty
    }
}

/// Checks for build 9: the input method asks for the press, the release and the drag of
/// every mouse button, so Safari passes them on in order; the check-only settings "down"
/// (builds 2-8) and "off" (build 1) still work.
enum Build9Checks {
    static func run() -> Bool {
        var failures: [String] = []
        var total = 0
        func check(_ condition: Bool, _ what: String) {
            total += 1
            if !condition { failures.append(what) }
        }

        let all = MouseEvents.covers("all")
        check(all.keys && all.press && all.release && all.drag,
              "щелчки: нажатие, отпускание и перетаскивание идут одной очередью")

        let down = MouseEvents.covers("down")
        check(down.keys && down.press && !down.release && !down.drag,
              "щелчки: настройка down работает как в сборках 2-8")

        let off = MouseEvents.covers("off")
        check(off.keys && !off.press && !off.release && !off.drag,
              "щелчки: настройка off работает как в сборке 1")

        check(MouseEvents.name("что-то") == "draft" && MouseEvents.name(nil) == "draft",
              "щелчки: неизвестная настройка считается обычной")

        print("Проверки сборки 9 (щелчки в Safari): \(total - failures.count) из \(total)")
        for line in failures {
            print("  ошибка: \(line)")
        }
        return failures.isEmpty
    }
}

/// Checks for build 10: by default clicks are asked for only while they matter (a draft, a
/// waiting terminal fix, a press before its release); otherwise Safari gets them at once.
enum Build10Checks {
    static func run() -> Bool {
        var failures: [String] = []
        var total = 0
        func check(_ condition: Bool, _ what: String) {
            total += 1
            if !condition { failures.append(what) }
        }

        let idle = MouseEvents.covers(nil, wanted: false)
        check(idle.keys && !idle.press && !idle.release && !idle.drag,
              "щелчки: без черновика метод ввода их не просит, Safari получает их сразу")

        let drafting = MouseEvents.covers(nil, wanted: true)
        check(drafting.keys && drafting.press && drafting.release && drafting.drag,
              "щелчки: пока слово в черновике, нажатие и отпускание идут одной очередью")

        let all = MouseEvents.covers("all", wanted: false)
        check(all.press && all.release, "щелчки: настройка all работает как в сборке 9")

        check(Diagnostics.shared.traceURL.lastPathComponent == "RuEnAuto-trace.log"
              && Diagnostics.traceLimit <= 1024 * 1024,
              "журнал событий: отдельный файл, не больше 256 КБ")

        print("Проверки сборки 10 (щелчки только при черновике): \(total - failures.count) из \(total)")
        for line in failures {
            print("  ошибка: \(line)")
        }
        return failures.isEmpty
    }
}
