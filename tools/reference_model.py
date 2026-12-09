# Reference implementation of the RU/EN decision engine (ported 1:1 to Swift LanguageEngine.swift)
import math, re, bisect
LAMBDA = 0.9            # dictionary weight while a word is still being typed
W3, W2, W1 = 0.6, 0.3, 0.1
UNI_ADD = 0.5
PRIOR_FINAL, PRIOR_LIVE, PRIOR_BOTH = 0.75, 0.9, 0.99
# While typing: both readings are beginnings of dictionary words (strong inertia, so the
# draft does not jump on the first letters).
PRIOR_PREFIX = 0.97
# While typing, after the draft has already switched to the other language: keep it there
# unless the next letters clearly say otherwise (no "п → gi → пше → git" for github).
PRIOR_SWITCHED = 0.6
# Build 3: a complete word that is not in the dictionary is less likely the shorter it is:
# nearly every real two- or three-letter word is in the dictionary, so "rer" must not beat
# the Russian word "кук". Weight of the letter model by word length (longer: OOV_LONG).
OOV_BY_LEN = {1: 0.1, 2: 0.01, 3: 0.01, 4: 0.03}
OOV_LONG = 0.1
EDGE = {',': 0.1, '.': 0.1, ':': 0.1, '"': 0.3, ';': 0.1, "'": 0.1, '{': 0.01, '}': 0.01}
EDGE_DEFAULT = 0.001
# A comma or semicolon practically never starts an English word ("беру" must not become
# ",the" in any context). A period can (.zshrc, .env), so it keeps its normal penalty, as do
# quotes.
LEAD_EDGE = {',': 0.00001, ';': 0.00001, ':': 0.001}
# The stronger prior PRIOR_BOTH is for two real words. A reading counts as a real word only
# when its marks cost no more than this: "it." and "hello," do, ",the" and "to`" ("ещё") do not.
REAL_MARKS = 0.01
# A token of marks only ("''", "...", a lone ";") is itself unlikely: MARK_TOKEN, and
# MARK_RUN for each mark after the first. Then "'''" does not beat the Russian word "эээ",
# and the first key of "жизнь" (";") shows "ж", not ";".
MARK_TOKEN = 0.01
MARK_RUN = 0.1
DOT_JOIN = 0.05
CONTRACTION_PEN = 0.1
CONTR = ['s', 't', 'm', 're', 'll', 've', 'd']
NEG = -1e9
MAX_RANK_2 = 3000
MAX_RANK_3 = 20000
# Build 3: subtitles recognised by OCR contain "lf", "lt", "ln" for "If", "It", "In". An
# English word that starts with "l" is dropped when the same word with "i" is this many
# times more frequent ("lf" is "да" in the Russian layout).
OCR_RATIO = 20
RU_ALPHA = 'абвгдеёжзийклмнопрстуфхцчшщъыьэюя'
EN_ALPHA = 'abcdefghijklmnopqrstuvwxyz'
RU_SINGLES = set('авикосуя'); EN_SINGLES = set('ai')

def logaddexp(a, b):
    if a < b: a, b = b, a
    return a + math.log1p(math.exp(b - a))

def load_counts(path, lang, lo=0, hi=10**9):
    alpha = RU_ALPHA if lang == 'ru' else EN_ALPHA
    singles = RU_SINGLES if lang == 'ru' else EN_SINGLES
    raw = {}
    for line in open(path, encoding='utf-8'):
        parts = line.split()
        if len(parts) == 2 and parts[0] not in raw: raw[parts[0]] = int(parts[1])
    words = {}
    for i, line in enumerate(open(path, encoding='utf-8')):
        if i < lo or i >= hi: continue
        parts = line.split()
        if len(parts) != 2: continue
        w, c = parts[0], int(parts[1])
        if not w or any(ch not in alpha for ch in w): continue
        if len(w) == 1 and w not in singles: continue
        if len(w) == 2 and i >= MAX_RANK_2: continue
        if len(w) == 3 and i >= MAX_RANK_3: continue
        if lang == 'en' and w[0] == 'l' and raw.get('i' + w[1:], 0) >= OCR_RATIO * c: continue
        words[w] = words.get(w, 0) + c
    return words

def oov_weight(n):
    return OOV_BY_LEN.get(n, OOV_LONG)

class Lexicon:
    def __init__(self, words, alpha, extras=None):
        self.alpha = set(alpha)
        self.total = float(sum(words.values()))
        self.logp = {w: math.log(c / self.total) for w, c in words.items()}
        # Extra words (abbreviations, IT terms) count as words and as word beginnings
        # (build 3: so "github" is not shown in Russian until the space), but they do not
        # change the letter model.
        all_words = dict(words)
        for w, c in (extras or {}).items():
            if w not in self.logp:
                self.logp[w] = math.log(c / self.total)
                all_words[w] = c
        self.sorted = sorted(all_words)  # codepoint order
        self.cum = [0.0]
        for w in self.sorted: self.cum.append(self.cum[-1] + all_words[w] / self.total)
        self.V = len(alpha) + 1
        self.c1 = {}; self.h1 = 0.0; self.c2 = {}; self.h2 = {}; self.c3 = {}; self.h3 = {}
        for w, c in words.items():
            wt = math.log(1.0 + c)
            s = '^^' + w + '$'
            for i in range(2, len(s)):
                a, b, ch = s[i-2], s[i-1], s[i]
                self.c1[ch] = self.c1.get(ch, 0.0) + wt; self.h1 += wt
                self.c2[(b, ch)] = self.c2.get((b, ch), 0.0) + wt; self.h2[b] = self.h2.get(b, 0.0) + wt
                self.c3[(a, b, ch)] = self.c3.get((a, b, ch), 0.0) + wt; self.h3[(a, b)] = self.h3.get((a, b), 0.0) + wt

    def pchar(self, a, b, ch):
        p1 = (self.c1.get(ch, 0.0) + UNI_ADD) / (self.h1 + UNI_ADD * self.V)
        h2 = self.h2.get(b, 0.0); p2 = self.c2.get((b, ch), 0.0) / h2 if h2 > 0 else 0.0
        h3 = self.h3.get((a, b), 0.0); p3 = self.c3.get((a, b, ch), 0.0) / h3 if h3 > 0 else 0.0
        return W3 * p3 + W2 * p2 + W1 * p1

    def ngram_logp(self, w, final):
        s = '^^' + w + ('$' if final else '')
        return sum(math.log(self.pchar(s[i-2], s[i-1], s[i])) for i in range(2, len(s)))

    def prefix_mass(self, p):
        lo = bisect.bisect_left(self.sorted, p)
        hi = bisect.bisect_left(self.sorted, p + '\U0010ffff')
        return max(0.0, self.cum[hi] - self.cum[lo])

    def word_logp(self, w, final, by_length=True):
        if final:
            oov = oov_weight(len(w)) if by_length else 1 - LAMBDA
            ng = math.log(oov) + self.ngram_logp(w, True)
            if w in self.logp: return logaddexp(math.log(1 - oov) + self.logp[w], ng)
            return ng
        ng = math.log(1 - LAMBDA) + self.ngram_logp(w, False)
        m = self.prefix_mass(w)
        return logaddexp(math.log(LAMBDA) + math.log(m), ng) if m > 0 else ng

    def known(self, w, final=True):
        return (w in self.logp) if final else (self.prefix_mass(w) > 0)

def edge_pen(ch): return math.log(EDGE.get(ch, EDGE_DEFAULT))
def lead_pen(ch): return math.log(LEAD_EDGE.get(ch, EDGE.get(ch, EDGE_DEFAULT)))

def load_extras(path, alpha, default_count):
    """Abbreviations and IT words missing from the subtitle lists: 'word' or 'word count' per line, '#' comments."""
    extras = {}
    for line in open(path, encoding='utf-8'):
        line = line.split('#', 1)[0].strip()
        if not line: continue
        parts = line.split()
        w = parts[0].lower()
        assert all(ch in alpha for ch in w), (path, w)
        extras[w] = int(parts[1]) if len(parts) > 1 else default_count
    return extras

def contraction_ok(lex, base, suf, final):
    """don't, it's, I'm, we'll... Only "'s" may follow a word missing from the dictionary
    (Peter's); the others need a dictionary word ("c've" is not English), "'t" needs n't."""
    cands = [suf] if final else [c for c in CONTR if c.startswith(suf)]
    for c in cands:
        if c not in CONTR: continue
        if c == 's': return True
        if base not in lex.logp: continue
        if c == 't' and not base.endswith('n'): continue
        if c == 'm' and base != 'i': continue
        return True
    return False

def side_score(lex, token, final, is_en):
    t = token.lower()
    pen = 0.0
    i, j = 0, len(t)
    while i < j and t[i] not in lex.alpha:
        pen += lead_pen(t[i]); i += 1
    while j > i and t[j-1] not in lex.alpha:
        pen += edge_pen(t[j-1]); j -= 1
    real = pen >= math.log(REAL_MARKS) - 1e-9
    if i == j:  # marks only (a lone comma, '', ...)
        return (math.log(MARK_TOKEN) + sum(edge_pen(ch) for ch in t) + (len(t) - 1) * math.log(MARK_RUN),
                False, False)
    t = t[i:j]
    if all(ch in lex.alpha for ch in t):
        return lex.word_logp(t, final) + pen, real and lex.known(t), real and lex.known(t, False)
    if is_en and t.count("'") == 1:
        base, suf = t.split("'")
        if base and all(ch in lex.alpha for ch in base) and all(ch in lex.alpha for ch in suf):
            if contraction_ok(lex, base, suf, final):
                k = real and lex.known(base)
                return lex.word_logp(base, True) + math.log(CONTRACTION_PEN) + pen, k, k
        return NEG, False, False
    if is_en and '.' in t:
        parts = t.split('.')
        if any((not p) or any(ch not in lex.alpha for ch in p) for p in parts): return NEG, False, False
        s = 0.0
        for k, p in enumerate(parts):
            last = (k == len(parts) - 1)
            s += lex.word_logp(p, final if last else True, by_length=False)
        return s + (len(parts) - 1) * math.log(DOT_JOIN) + pen, False, False
    return NEG, False, False

def prior(final, ctx, w_ru, w_en, p_ru, p_en, switched=False):
    """Probability that the word keeps the language of the previous word. w_*: the reading
    is a complete real word; p_*: it is the beginning of one (while typing)."""
    if w_ru and w_en: return PRIOR_BOTH
    if final: return PRIOR_FINAL
    if switched: return PRIOR_SWITCHED
    if p_ru and p_en: return PRIOR_PREFIX
    same, other = (p_ru, p_en) if ctx == 'ru' else (p_en, p_ru)
    # Build 3: when only the other language's reading can still become a dictionary word
    # ("uel" after an English word: "гуд" can, "uel" cannot), the draft uses the prior of
    # the final decision, so it shows what the space will commit.
    if other and not same: return PRIOR_FINAL
    return PRIOR_LIVE

def decide(ru_lex, en_lex, ru_tok, en_tok, ctx, final, switched=False):
    s_ru, w_ru, p_ru = side_score(ru_lex, ru_tok, final, False)
    s_en, w_en, p_en = side_score(en_lex, en_tok, final, True)
    if s_ru <= NEG and s_en <= NEG: return ctx
    p = prior(final, ctx, w_ru, w_en, p_ru, p_en, switched)
    if ctx == 'ru': s_ru += math.log(p); s_en += math.log(1 - p)
    else: s_en += math.log(p); s_ru += math.log(1 - p)
    if s_ru > s_en: return 'ru'
    if s_en > s_ru: return 'en'
    return ctx

def decide_live(ru_lex, en_lex, ru_tok, en_tok, ctx, shown):
    """What the draft shows while a word is typed. `shown`: the language the draft was in
    before this key (None for the first key). Mirrors RuEnInputController.liveDecision."""
    if shown is not None and shown != ctx:
        return decide(ru_lex, en_lex, ru_tok, en_tok, shown, False, True)
    return decide(ru_lex, en_lex, ru_tok, en_tok, ctx, False)
