"""Builds Resources/ru.txt, en.txt, ru_extra.txt, en_extra.txt and selftest.tsv.

Usage (run on any computer with Python 3):
    python3 tools/make_resources.py ru_50k.txt en_50k.txt Resources/

The input lists are hermitdave/FrequencyWords, content/2018/{ru,en}/{ru,en}_50k.txt
(https://github.com/hermitdave/FrequencyWords, built from OpenSubtitles 2018). Their content is
licensed CC BY-SA 4.0, so the generated ru.txt, en.txt and selftest.tsv are too (see THIRD_PARTY.md).
tools/extra_ru.txt and tools/extra_en.txt add abbreviations and IT words the subtitles lack;
without an explicit count each gets the count of the word at rank EXTRA_RANK of its list.
reference_model.py is the Python model the Swift engine (Sources/LanguageEngine.swift)
mirrors; selftest.tsv holds its decisions so the Swift port can be checked on the Mac.
Columns: keys (English layout), Russian reading, context, mode, expected language. Mode 1:
the word is complete; 0: it is still being typed; 2: it is still being typed and the draft
has already switched to the language in the context column (LanguageEngine.decideLive).
"""
import os, random, sys, unicodedata
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from reference_model import *

ru_path, en_path, out = sys.argv[1], sys.argv[2], sys.argv[3]
EN2RU = dict(zip("qwertyuiop[]asdfghjkl;'zxcvbnm,.`" + 'QWERTYUIOP{}ASDFGHJKL:"ZXCVBNM<>~',
                 "йцукенгшщзхъфывапролджэячсмитьбюё" + "ЙЦУКЕНГШЩЗХЪФЫВАПРОЛДЖЭЯЧСМИТЬБЮЁ"))
RU2EN = {v: k for k, v in EN2RU.items()}
to_ru = lambda k: ''.join(EN2RU.get(c, c) for c in k)
rk = lambda w: ''.join(RU2EN[c] for c in w)

EXTRA_RANK = 3000
here = os.path.dirname(os.path.abspath(__file__))
def count_at(path, rank):
    with open(path, encoding='utf-8') as f:
        for i, line in enumerate(f):
            if i == rank: return int(line.split()[1])
ru_w = load_counts(ru_path, 'ru'); en_w = load_counts(en_path, 'en')
ru_x = {w: c for w, c in load_extras(os.path.join(here, 'extra_ru.txt'), RU_ALPHA, count_at(ru_path, EXTRA_RANK)).items() if w not in ru_w}
en_x = {w: c for w, c in load_extras(os.path.join(here, 'extra_en.txt'), EN_ALPHA, count_at(en_path, EXTRA_RANK)).items() if w not in en_w}
for name, words in (('ru', ru_w), ('en', en_w), ('ru_extra', ru_x), ('en_extra', en_x)):
    with open(os.path.join(out, name + '.txt'), 'w', encoding='utf-8', newline='\n') as f:
        for w, c in words.items():
            assert unicodedata.normalize('NFC', w) == w
            f.write(f"{w} {c}\n")
ru = Lexicon(ru_w, RU_ALPHA, ru_x); en = Lexicon(en_w, EN_ALPHA, en_x)

random.seed(7)
def freq_sample(d, n):
    ws = list(d); return random.choices(ws, weights=[d[w] for w in ws], k=n)
def perturb(w, alpha):
    i = random.randrange(len(w)); return w[:i] + random.choice(alpha) + w[i+1:]
keysets = []
keysets += [rk(w) for w in freq_sample(ru_w, 500)] + [rk(w) for w in random.sample(list(ru_w), 300)]
keysets += freq_sample(en_w, 500) + random.sample(list(en_w), 300)
keysets += [rk(perturb(w, RU_ALPHA)) for w in random.sample([w for w in ru_w if len(w) > 4], 200)]
keysets += [perturb(w, EN_ALPHA) for w in random.sample([w for w in en_w if len(w) > 4], 200)]
keysets += [w.capitalize() for w in random.sample(list(en_w), 50)] + [rk(w).upper() for w in random.sample(list(ru_w), 50)]
keysets += [w + ',' for w in random.sample(list(en_w), 50)] + [w + '.' for w in random.sample(list(en_w), 50)]
keysets += ['ghbdtn', 'hello,', 'hello.', "don't", "it's", 'github.com', 'e.g.', 'k.,k.', 'k.,jdm', 'ndjq', 'z', 'f', 'b',
            'c', 'd', 'yt', 'lf', 'Vjcrdf', 'CIF', '"hello"', 'to`', 'he,firf', 'ok', 'jr', 'rfr', 'ltkf', 'file.txt',
            'README.md', 'tim', 'here', ',', '.', '...', ';', '[', "'", 'I', 'A', "students'", 'xnj', "'nj", 'ckjdj']
# build 2: abbreviations and IT words, words that start with a comma or semicolon key, dotfiles
keysets += sorted(en_x) + [rk(w) for w in sorted(ru_x)] + ['WTF', 'PDF', 'Github', rk('сша').upper()]
keysets += [',the', ',then', ',by', ';fkm', ',tcgjrjqcz', 'vsckb', ',fiyt', '.,th', '.zshrc', '.env', '.bashrc',
            'dr', 'dr.', 'ha', 'np', 'vue', 'wtf,', 'pdf.', '"api"', 'uel', 'uen']
# build 3: the collisions of build 2 (рук = her, шею = it., кук = rer, сэму = c've, эээ = three
# quotes, herb = руки, leif = душа, cyst = сные, lf = да) and their other side (here = руку),
# marks-only tokens, contractions, ещё / еще after English, words whose draft flickered
# (github, uel) and OCR words of the subtitles (lt = де)
keysets += ['her', 'it.', "'" * 3, "'" * 4, 'rer', 'ner', 'cer', "c've", 'lt', 'ls', 'ln', 'herb', 'leif',
            'cyst', 'cnst', 'pfff', 'tot', ',tub', ',thb', ';le', "''", '""', "we'll", "isn't", "c'm",
            "Peter's", 'gitlab', 'iphone', 'hne', 'pe,', 'vj.', ':D']
SEQUENCES = ['github', 'gitlab', 'iphone', 'uel', 'tot', 'xcode', 'wtf', 'ghbdtn', 'hello', ';bpym', 'inerf',
             'wtkm', ',the', 'herb', 'her', 'k.,k.']
rows = set()
switch_rng = random.Random(8)  # a separate generator, so the rows of build 2 stay as they were
for k in keysets:
    r = to_ru(k)
    for ctx in ('ru', 'en'):
        rows.add((k, r, ctx, '1', decide(ru, en, r, k, ctx, True)))
        if len(k) > 2:
            p = k[:random.randint(1, len(k) - 1)]
            rows.add((p, to_ru(p), ctx, '0', decide(ru, en, to_ru(p), p, ctx, False)))
            p = k[:switch_rng.randint(2, len(k))]
            rows.add((p, to_ru(p), ctx, '2', decide(ru, en, to_ru(p), p, ctx, False, True)))
# every key of these words, as typed and after the draft switched
for k in SEQUENCES:
    for i in range(1, len(k) + 1):
        p = k[:i]
        for ctx in ('ru', 'en'):
            rows.add((p, to_ru(p), ctx, '0', decide(ru, en, to_ru(p), p, ctx, False)))
            if i > 1:
                rows.add((p, to_ru(p), ctx, '2', decide(ru, en, to_ru(p), p, ctx, False, True)))
with open(os.path.join(out, 'selftest.tsv'), 'w', encoding='utf-8', newline='\n') as f:
    for row in sorted(rows):
        f.write('\t'.join(row) + '\n')
print('ok', len(rows), 'vectors;', len(ru_w), 'ru words +', len(ru_x), 'extra;', len(en_w), 'en words +', len(en_x), 'extra')
