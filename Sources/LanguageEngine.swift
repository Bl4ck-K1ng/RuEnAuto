// LanguageEngine.swift
// Decides whether a sequence of keystrokes was meant as a Russian or an English word.
// Pure Swift + Foundation: no AppKit, so the logic can be tested separately.
//
// Model: for each language, P(word) = λ·P_dictionary(word) + (1-λ)·P_trigram(word).
// While a word is still being typed, the dictionary part uses the total probability
// of all dictionary words that start with the typed prefix. The language of the
// previous word acts as a prior (inertia), which is stronger when both readings are
// real words. Extra words (abbreviations, IT terms from ru_extra.txt / en_extra.txt)
// count as words and as word beginnings, but do not change the letter model.
// The parameters mirror the Python reference model (tools/reference_model.py).
//
// Build 3: the weight of the letter model for a complete word depends on its length
// (short real words are nearly all in the dictionary); the stronger prior for two real
// words is 0.99 and needs real words, not ",the" or "to`"; a token of marks only is
// unlikely; contractions need a real base ("c've" is not English); the draft uses the
// prior of the final decision when only the other reading can still become a word
// ("uel" -> "гуд"), and stays in the other language once it has switched to it
// ("github" after a Russian word).

import Foundation

enum Lang: String {
    case ru
    case en

    var other: Lang { self == .ru ? .en : .ru }
}

enum EngineParams {
    static let lambda = 0.9  // dictionary weight while a word is being typed
    static let w3 = 0.6
    static let w2 = 0.3
    static let w1 = 0.1
    static let unigramAdd = 0.5
    static let priorFinal = 0.75
    static let priorLive = 0.9
    /// Both readings are real words ("руку" / "here"): the context decides unless one word
    /// is about 100 times more frequent.
    static let priorBoth = 0.99
    /// While typing, when both readings begin dictionary words.
    static let priorPrefix = 0.97
    /// While typing, after the draft has switched to the other language.
    static let priorSwitched = 0.6
    /// Weight of the letter model for a complete word of 1...4 letters; longer: oovLong.
    static let oovByLength: [Int: Double] = [1: 0.1, 2: 0.01, 3: 0.01, 4: 0.03]
    static let oovLong = 0.1
    static let dotJoin = 0.05
    static let contractionPenalty = 0.1
    static let edgeDefault = 0.001
    static let edge: [Character: Double] = [
        ",": 0.1, ".": 0.1, ":": 0.1, "\"": 0.3, ";": 0.1, "'": 0.1, "{": 0.01, "}": 0.01,
    ]
    /// A comma or semicolon practically never starts an English word ("беру" must not
    /// become ",the" in any context). A period can (.zshrc, .env), so it keeps its penalty.
    static let leadEdge: [Character: Double] = [",": 0.00001, ";": 0.00001, ":": 0.001]
    /// A reading counts as a real word (for priorBoth) only if its marks cost no more than
    /// this: "it." and "hello," do, ",the" and "to`" (ещё) do not.
    static let realMarks = 0.01
    /// A token of marks only (two quotes, "...", a lone ";") is unlikely in itself, and each
    /// further mark costs markRun more, so three quotes do not beat "эээ" and ";" shows "ж".
    static let markToken = 0.01
    static let markRun = 0.1
    static let contractions = ["s", "t", "m", "re", "ll", "ve", "d"]
    static let impossible = -1e9
}

final class Lexicon {
    let alphabet: Set<Character>
    private let vocabularySize: Double
    private var logProb: [String: Double] = [:]
    private var sortedWords: [[UInt32]] = []
    private var cumulative: [Double] = [0]
    private var c1: [UInt32: Double] = [:]
    private var h1 = 0.0
    private var c2: [UInt64: Double] = [:]
    private var h2: [UInt32: Double] = [:]
    private var c3: [UInt64: Double] = [:]
    private var h3: [UInt64: Double] = [:]

    private static let start: UInt32 = 0x5E  // "^"
    private static let end: UInt32 = 0x24    // "$"

    private(set) var extraCount = 0
    var wordCount: Int { logProb.count - extraCount }

    init(entries: [(word: String, count: Int)], alphabet: String, extras: [(word: String, count: Int)] = []) {
        self.alphabet = Set(alphabet)
        vocabularySize = Double(alphabet.count + 1)

        var total = 0.0
        for entry in entries { total += Double(entry.count) }

        var withScalars: [(scalars: [UInt32], probability: Double)] = []
        withScalars.reserveCapacity(entries.count + extras.count)

        for entry in entries {
            let scalars = Lexicon.scalars(entry.word)
            let probability = Double(entry.count) / total
            logProb[entry.word] = log(probability)
            withScalars.append((scalars: scalars, probability: probability))

            let weight = log(1.0 + Double(entry.count))
            let s = [Lexicon.start, Lexicon.start] + scalars + [Lexicon.end]
            for i in 2..<s.count {
                let a = s[i - 2], b = s[i - 1], c = s[i]
                c1[c, default: 0] += weight
                h1 += weight
                c2[Lexicon.key2(b, c), default: 0] += weight
                h2[b, default: 0] += weight
                c3[Lexicon.key3(a, b, c), default: 0] += weight
                h3[Lexicon.key2(a, b), default: 0] += weight
            }
        }

        // Extra words count as words and as word beginnings ("github" is English from its
        // first letters), but they do not change the letter model.
        for entry in extras where logProb[entry.word] == nil {
            let probability = Double(entry.count) / total
            logProb[entry.word] = log(probability)
            withScalars.append((scalars: Lexicon.scalars(entry.word), probability: probability))
            extraCount += 1
        }

        withScalars.sort { $0.scalars.lexicographicallyPrecedes($1.scalars) }
        sortedWords.reserveCapacity(withScalars.count)
        cumulative.reserveCapacity(withScalars.count + 1)
        for item in withScalars {
            sortedWords.append(item.scalars)
            cumulative.append(cumulative[cumulative.count - 1] + item.probability)
        }
    }

    static func scalars(_ text: String) -> [UInt32] {
        text.unicodeScalars.map { $0.value }
    }

    private static func key2(_ a: UInt32, _ b: UInt32) -> UInt64 {
        (UInt64(a) << 21) | UInt64(b)
    }

    private static func key3(_ a: UInt32, _ b: UInt32, _ c: UInt32) -> UInt64 {
        (UInt64(a) << 42) | (UInt64(b) << 21) | UInt64(c)
    }

    private func charProbability(_ a: UInt32, _ b: UInt32, _ c: UInt32) -> Double {
        let p1 = ((c1[c] ?? 0) + EngineParams.unigramAdd) / (h1 + EngineParams.unigramAdd * vocabularySize)
        let hb = h2[b] ?? 0
        let p2 = hb > 0 ? (c2[Lexicon.key2(b, c)] ?? 0) / hb : 0
        let hab = h3[Lexicon.key2(a, b)] ?? 0
        let p3 = hab > 0 ? (c3[Lexicon.key3(a, b, c)] ?? 0) / hab : 0
        return EngineParams.w3 * p3 + EngineParams.w2 * p2 + EngineParams.w1 * p1
    }

    func ngramLogProb(_ word: [UInt32], complete: Bool) -> Double {
        var s = [Lexicon.start, Lexicon.start] + word
        if complete { s.append(Lexicon.end) }
        var sum = 0.0
        for i in 2..<s.count {
            sum += log(charProbability(s[i - 2], s[i - 1], s[i]))
        }
        return sum
    }

    private func lowerBound(_ key: [UInt32]) -> Int {
        var low = 0
        var high = sortedWords.count
        while low < high {
            let mid = (low + high) / 2
            if sortedWords[mid].lexicographicallyPrecedes(key) {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }

    /// Total probability of dictionary words that start with `prefix`.
    func prefixMass(_ prefix: [UInt32]) -> Double {
        let low = lowerBound(prefix)
        let high = lowerBound(prefix + [0x10FFFF])
        return max(0, cumulative[high] - cumulative[low])
    }

    /// Weight of the letter model for a complete word: a short string that is not in the
    /// dictionary is unlikely to be a word ("rer" must not beat the Russian "кук").
    static func oovWeight(length: Int) -> Double {
        EngineParams.oovByLength[length] ?? EngineParams.oovLong
    }

    /// `byLength` false keeps the fixed weight (parts of github.com, file.txt).
    func wordLogProb(_ word: String, complete: Bool, byLength: Bool = true) -> Double {
        let scalars = Lexicon.scalars(word)
        if complete {
            let oov = byLength ? Lexicon.oovWeight(length: scalars.count) : 1 - EngineParams.lambda
            let ngram = log(oov) + ngramLogProb(scalars, complete: true)
            if let lp = logProb[word] {
                return logAddExp(log(1 - oov) + lp, ngram)
            }
            return ngram
        }
        let ngram = log(1 - EngineParams.lambda) + ngramLogProb(scalars, complete: false)
        let mass = prefixMass(scalars)
        return mass > 0 ? logAddExp(log(EngineParams.lambda) + log(mass), ngram) : ngram
    }

    /// `complete` true: a dictionary word; false: the beginning of one.
    func isKnown(_ word: String, complete: Bool) -> Bool {
        complete ? logProb[word] != nil : prefixMass(Lexicon.scalars(word)) > 0
    }
}

func logAddExp(_ x: Double, _ y: Double) -> Double {
    let a = max(x, y)
    let b = min(x, y)
    return a + log1p(exp(b - a))
}

final class LanguageEngine {
    let ru: Lexicon
    let en: Lexicon

    static let ruAlphabet = "абвгдеёжзийклмнопрстуфхцчшщъыьэюя"
    static let enAlphabet = "abcdefghijklmnopqrstuvwxyz"

    init(ru: Lexicon, en: Lexicon) {
        self.ru = ru
        self.en = en
    }

    /// Loads ru.txt and en.txt ("word count" per line) and the optional ru_extra.txt and
    /// en_extra.txt from the given directory.
    static func load(from directory: URL) -> LanguageEngine? {
        guard let ruEntries = readEntries(directory.appendingPathComponent("ru.txt")),
              let enEntries = readEntries(directory.appendingPathComponent("en.txt")),
              !ruEntries.isEmpty, !enEntries.isEmpty else {
            return nil
        }
        let ruExtras = readEntries(directory.appendingPathComponent("ru_extra.txt")) ?? []
        let enExtras = readEntries(directory.appendingPathComponent("en_extra.txt")) ?? []
        return LanguageEngine(ru: Lexicon(entries: ruEntries, alphabet: ruAlphabet, extras: ruExtras),
                              en: Lexicon(entries: enEntries, alphabet: enAlphabet, extras: enExtras))
    }

    static func loadFromBundle() -> LanguageEngine? {
        guard let directory = Bundle.main.resourceURL else { return nil }
        return load(from: directory)
    }

    private static func readEntries(_ url: URL) -> [(word: String, count: Int)]? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        var result: [(word: String, count: Int)] = []
        result.reserveCapacity(50_000)
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: " ")
            guard parts.count == 2, let count = Int(parts[1]) else { continue }
            result.append((word: String(parts[0]), count: count))
        }
        return result
    }

    /// `ru` and `en` are the same keystrokes rendered in the Russian and the English layout.
    /// `complete` is true when the word is complete (a space or punctuation followed it).
    /// `switched`: while typing, the draft has already switched away from the language of
    /// the previous word, and `context` is the language it is shown in now.
    func decide(ru ruToken: String, en enToken: String, context: Lang, complete: Bool,
                switched: Bool = false) -> Lang {
        guard let s = scores(ru: ruToken, en: enToken, context: context, complete: complete,
                             switched: switched) else {
            return context
        }
        if s.ru > s.en { return .ru }
        if s.en > s.ru { return .en }
        return context
    }

    /// Build 5: log(P(ru) / P(en)) for the word, the context prior included; positive means
    /// Russian. nil when neither reading is possible. Lessons learned in another context use
    /// it to nudge the model instead of overruling it.
    func logOdds(ru ruToken: String, en enToken: String, context: Lang, complete: Bool) -> Double? {
        guard let s = scores(ru: ruToken, en: enToken, context: context, complete: complete,
                             switched: false) else {
            return nil
        }
        return s.ru - s.en
    }

    private func scores(ru ruToken: String, en enToken: String, context: Lang, complete: Bool,
                        switched: Bool) -> (ru: Double, en: Double)? {
        let ruSide = score(ru, ruToken, complete: complete, english: false)
        let enSide = score(en, enToken, complete: complete, english: true)
        if ruSide.score <= EngineParams.impossible && enSide.score <= EngineParams.impossible {
            return nil
        }
        let prior = LanguageEngine.prior(complete: complete, context: context, ru: ruSide, en: enSide,
                                         switched: switched)
        var sRu = ruSide.score
        var sEn = enSide.score
        if context == .ru {
            sRu += log(prior)
            sEn += log(1 - prior)
        } else {
            sEn += log(prior)
            sRu += log(1 - prior)
        }
        return (ru: sRu, en: sEn)
    }

    /// What the draft shows while a word is typed. `shown` is the language the draft was
    /// shown in before this key, nil for the first key of a word. Once the draft has
    /// switched to the other language it stays there unless the next letters clearly
    /// disagree, so "github" after a Russian word does not jump back to "пше".
    func decideLive(ru ruToken: String, en enToken: String, context: Lang, shown: Lang?) -> Lang {
        if let shown = shown, shown != context {
            return decide(ru: ruToken, en: enToken, context: shown, complete: false, switched: true)
        }
        return decide(ru: ruToken, en: enToken, context: context, complete: false)
    }

    /// One reading of the keystrokes. `word`: a complete real word; `prefix`: the beginning
    /// of a dictionary word. A reading with unusual marks (",the") is neither.
    private struct Side {
        let score: Double
        let word: Bool
        let prefix: Bool

        static let impossible = Side(score: EngineParams.impossible, word: false, prefix: false)
    }

    /// Probability that the word keeps the language of `context`.
    private static func prior(complete: Bool, context: Lang, ru: Side, en: Side, switched: Bool) -> Double {
        if ru.word && en.word { return EngineParams.priorBoth }
        if complete { return EngineParams.priorFinal }
        if switched { return EngineParams.priorSwitched }
        if ru.prefix && en.prefix { return EngineParams.priorPrefix }
        let same = context == .ru ? ru.prefix : en.prefix
        let other = context == .ru ? en.prefix : ru.prefix
        // Only the other reading can still become a dictionary word ("uel" after an English
        // word: "гуд" can, "uel" cannot): use the prior of the final decision, so the draft
        // already shows what the space will commit.
        if other && !same { return EngineParams.priorFinal }
        return EngineParams.priorLive
    }

    private func edgePenalty(_ ch: Character) -> Double {
        log(EngineParams.edge[ch] ?? EngineParams.edgeDefault)
    }

    private func leadPenalty(_ ch: Character) -> Double {
        log(EngineParams.leadEdge[ch] ?? EngineParams.edge[ch] ?? EngineParams.edgeDefault)
    }

    private func score(_ lex: Lexicon, _ token: String, complete: Bool, english: Bool) -> Side {
        let chars = Array(token.lowercased())
        var penalty = 0.0
        var i = 0
        var j = chars.count
        while i < j && !lex.alphabet.contains(chars[i]) {
            penalty += leadPenalty(chars[i])
            i += 1
        }
        if i == j {
            // Marks only, such as a lone comma: unlikely as a word of its own.
            var sum = log(EngineParams.markToken) + Double(chars.count - 1) * log(EngineParams.markRun)
            for ch in chars { sum += edgePenalty(ch) }
            return Side(score: sum, word: false, prefix: false)
        }
        while j > i && !lex.alphabet.contains(chars[j - 1]) {
            penalty += edgePenalty(chars[j - 1])
            j -= 1
        }
        let real = penalty >= log(EngineParams.realMarks) - 1e-9
        let core = Array(chars[i..<j])
        if core.allSatisfy({ lex.alphabet.contains($0) }) {
            let word = String(core)
            return Side(score: lex.wordLogProb(word, complete: complete) + penalty,
                        word: real && lex.isKnown(word, complete: true),
                        prefix: real && lex.isKnown(word, complete: false))
        }
        if english && core.filter({ $0 == "'" }).count == 1 {
            // Contractions: don't, it's, we'll ...
            let parts = core.split(separator: "'", omittingEmptySubsequences: false)
            let base = String(parts[0])
            let suffix = String(parts[1])
            if !base.isEmpty && base.allSatisfy({ lex.alphabet.contains($0) })
                && suffix.allSatisfy({ lex.alphabet.contains($0) })
                && LanguageEngine.contractionOK(lex, base: base, suffix: suffix, complete: complete) {
                let known = real && lex.isKnown(base, complete: true)
                let value = lex.wordLogProb(base, complete: true) + log(EngineParams.contractionPenalty) + penalty
                return Side(score: value, word: known, prefix: known)
            }
            return Side.impossible
        }
        if english && core.contains(".") {
            // Domains, file names and abbreviations: github.com, file.txt, e.g.
            let parts = core.split(separator: ".", omittingEmptySubsequences: false).map { String($0) }
            let alphabet = lex.alphabet
            let invalid = parts.contains { part in
                part.isEmpty || !part.allSatisfy { alphabet.contains($0) }
            }
            if invalid {
                return Side.impossible
            }
            var sum = 0.0
            for (index, part) in parts.enumerated() {
                let isLast = index == parts.count - 1
                sum += lex.wordLogProb(part, complete: isLast ? complete : true, byLength: false)
            }
            return Side(score: sum + Double(parts.count - 1) * log(EngineParams.dotJoin) + penalty,
                        word: false, prefix: false)
        }
        return Side.impossible
    }

    /// don't, it's, I'm, we'll... Only "'s" may follow a word missing from the dictionary
    /// (Peter's); the others need a dictionary word ("c've" is not English), "'t" needs n't.
    private static func contractionOK(_ lex: Lexicon, base: String, suffix: String, complete: Bool) -> Bool {
        let candidates = complete ? [suffix] : EngineParams.contractions.filter { $0.hasPrefix(suffix) }
        for candidate in candidates where EngineParams.contractions.contains(candidate) {
            if candidate == "s" { return true }
            if !lex.isKnown(base, complete: true) { continue }
            if candidate == "t" && !base.hasSuffix("n") { continue }
            if candidate == "m" && base != "i" { continue }
            return true
        }
        return false
    }
}

extension LanguageEngine {
    /// Build 4: a capital letter typed as a word of its own ("D" in "Ctrl+D", "Plan B") stays
    /// Latin: always when `alwaysLatin`, otherwise only after an English word, so that
    /// "Я" and "В" can still start a Russian sentence. Nil: not such a word, the model decides.
    static func loneCapital(ru: String, en: String, context: Lang, alwaysLatin: Bool) -> Lang? {
        guard en.count == 1, ru.count == 1, let latin = en.unicodeScalars.first,
              latin.value >= 0x41 && latin.value <= 0x5A,  // A...Z
              let russian = ru.first, russian.isUppercase else {
            return nil
        }
        return (alwaysLatin || context == .en) ? Lang.en : nil
    }
}

extension LanguageEngine {
    /// Build 5, terminal mode: the letters are already in the terminal, so a word is never
    /// changed afterwards; only the next word may start in the other language. That happens
    /// when one reading of the finished word is a dictionary word of 3 letters or more and the
    /// other reading is no word at all ("ghbdtn" = "привет", "ыгвщ" = "sudo"). Short commands
    /// (ls, cd, df) and words with two real readings ("cat" / "сфе") never switch it. Marks
    /// typed after the word are ignored.
    func terminalVerdict(ru ruToken: String, en enToken: String) -> Lang? {
        var ruChars = Array(ruToken.lowercased())
        var enChars = Array(enToken.lowercased())
        guard ruChars.count == enChars.count else { return nil }
        while let last = enChars.last, !last.isLetter {
            enChars.removeLast()
            ruChars.removeLast()
        }
        guard enChars.count >= 3 else { return nil }
        let ruKnown = ru.isKnown(String(ruChars), complete: true)
        let enKnown = en.isKnown(String(enChars), complete: true)
        if ruKnown && !enKnown { return .ru }
        if enKnown && !ruKnown { return .en }
        return nil
    }
}
