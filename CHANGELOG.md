# Changelog

**English** · [Русский](CHANGELOG.ru.md)

Versions follow the build number: build N is version 0.N. All changes are listed from the
newest. Each build is checked by `build.sh`: the self-test compares the Swift engine with the
Python reference vectors and runs the named checks of the build.

## 0.10 (build 10)

- Fix for Safari opening a page on a click after you type with another layout, open a new tab,
  switch to RU/EN Auto, visit the new tab and come back. The input method now asks macOS for
  clicks only while a word is still a draft, while a terminal fix is waiting, or between a
  press and its release. The rest of the time it does not ask for clicks at all, so Safari
  passes them to the page at once, as with the ABC layout.
- `mouseEvents` setting (checks only): the default is now `draft`; `all` behaves as build 9.
- New event trace `~/Library/Logs/RuEnAuto-trace.log`: activations, the end of drafts and
  clicks, one short line each, never text; started over past 256 KB.
- Self-test: 4 build checks.

## 0.9 (build 9)

- Clicks in Safari keep their order. While a text field had focus, a light tap on the
  trackpad could reach the page as "released" before "pressed", and the page then treated a
  later click as a press at the old place. This is the likely cause of pages that opened by
  themselves after a click in Safari. Cause of the swap: since
  build 2 the input method asked macOS only for mouse presses (to finish the draft), and
  Safari answers the events the input method did not ask for at once, so a release could
  overtake its press ([WebKit bug 219670](https://bugs.webkit.org/show_bug.cgi?id=219670)).
  Now the press, the release and the drag are all asked for, so they stay in order. The
  release and the drag go to the app untouched.
- Check-only setting: `defaults write dev.ruenauto.inputmethod.RuEnAuto mouseEvents down`
  (as builds 2-8) or `off` (as build 1, no clicks); `defaults delete
  dev.ruenauto.inputmethod.RuEnAuto mouseEvents` returns to the default. The log shows
  `mouse-events=all|down|off`.
- `tools/click-test.html`: a local page that counts mouse events arriving out of order.
- Self-test: 4 build checks.

## 0.8 (build 8)

- The terminal apps window opens in front of other apps' windows, on the current desktop.
  It stays on top until you click it, then behaves like a normal window.

## 0.7 (build 7)

- Terminal auto-fix, opt-in for each app. A word that is clearly in the wrong language (one
  reading is a dictionary word of 3 or more letters, the other is not a word) is erased and
  retyped after the space. Short commands (`ls`, `cd`, `df`) and words with two real readings
  (`cat` / «сфе») are left alone. Off by default, because in htop, mc and iftop the fix would
  arrive as key presses.
  - Terminal and iTerm2: the word is fixed at once.
  - Termius and other terminals: the fix comes after a 0.25 s pause in typing, and what was
    typed after the word is retyped after it. Enter, arrows and shortcuts cancel a pending fix.
  - A Shift tap right after a fix restores the word and is remembered.
- New window «Приложения терминального режима…» (menu "RE"): the list of terminal mode apps,
  each with an auto-fix checkbox. Apps are added with "+" or by dragging them from Finder, and
  removed with "−".
- Menu item for auto-fix in the current app.
- Self-test: 4 build checks.

## 0.6 (build 6)

- Shift fix works in Termius. Termius (Electron, xterm.js) drops text from the input method
  while Shift is still held, so the fix is now sent 0.1 s after Shift is released.
- Fallback for terminals where the fix still does not show:
  `defaults write dev.ruenauto.inputmethod.RuEnAuto terminalFix draft` sends the fix as a short
  draft (marked text, then insert).
- Lessons learned in Termius by build 5 are removed once, because there Shift changed nothing
  on screen but lessons were saved.
- A Shift press is counted once even if the app sends the event twice.
- Self-test: 3 build checks.

## 0.5 (build 5)

- Terminal mode for Terminal, iTerm2, Termius, Warp, kitty, Alacritty, Ghostty, Hyper, WezTerm,
  Prompt and any app whose identifier contains "term". There is no draft: each letter goes to
  the program at once, so htop, iftop and mc react to single keys instantly.
  - The language sticks from word to word, separately from other apps, English at first.
  - The next word switches language when one reading of the finished word is a dictionary
    word of 3 or more letters and the other is not a word.
  - Shift erases the current or just typed word with DEL, retypes it in the other language
    and switches the language.
  - After a pause longer than 2 seconds the letters before it count as a separate word.
  - Menu toggle for terminal mode in the current app.
- Learning with context. A lesson stores the language of the previous word and the app.
  A lesson learned after a word in the same language decides at once; one learned in another
  context only nudges the model (20 to 1). Lessons of the current app come first; lessons of
  other apps apply only if they agree.
- Erasing a whole word and retyping the same keys gives the other language and a weak lesson,
  active from the second time.
- Lesson strength: Shift makes a lesson active at once; keeping a word decided by a lesson
  makes it stronger (up to 9); retyping it makes it weaker by 2, and at zero it is removed.
- Lessons are stored in `~/Library/Application Support/RuEnAuto/lessons.json`; lessons of
  earlier builds are moved there. The menu shows where each lesson applies.
- Self-test: 15 build checks.

## 0.4 (build 4)

- ⌃, ⌘ and ⌥ finish the current word; in terminals the key after ⌃ goes straight to the
  program, so tmux ⌃B, then D works.
- A single capital Latin letter stays Latin (menu toggle).
- Lessons are case-aware; one-letter lessons are dropped.
- The `perf` log line shows the engine's own time (`engine_avg_us`).

## 0.3 (build 3)

- Better language model: words that are real words in both layouts are decided by the
  language of the previous word, marks-only tokens and contractions are handled, English
  words that are OCR errors in the subtitles were removed from the dictionary.
- The draft no longer flickers between languages while a word is typed (`github`, `uel`).
- Self-test compares the Swift engine with 10,699 decisions of the Python reference model.

## 0.2 (build 2)

- Extra dictionaries of abbreviations and IT words (`Resources/ru_extra.txt`,
  `Resources/en_extra.txt`).
- A comma or semicolon key at the start of a word favours Russian.
- Learning fixes: a word with and without a trailing mark is one lesson; a second Shift that
  restores the model's choice forgets the lesson; the menu lists learned words, and a click
  removes one.
- A mouse click finishes the draft; Shift after a word checks that the replacement is possible.
- The app identifier is read once per activation, not on every key; `perf` lines in the log.

## 0.1 (build 1)

- First prototype: an Input Method Kit input source "RU/EN Auto" with a frequency dictionary
  and letter trigrams.
- Two output modes: draft (marked text) and direct input with word replacement.
- A single Shift tap flips the language of the current or just typed word and remembers it.
- Diagnostic log without typed text; `build.sh` and `uninstall.sh`.
