# RU/EN Auto

**English** · [Русский](README.ru.md)

RU/EN Auto is a macOS input source that types Russian and English without switching layouts.
You type as usual, and it decides for each word whether you meant the Russian or the English
reading of the keys you pressed: `ghbdtn` becomes «привет», `руддщ` becomes "hello".
It runs fully offline and learns from your corrections.

Status: early prototype (version 0.10). Tested on macOS 27 on Apple Silicon.

## How it differs from Punto Switcher, RuSwitcher and similar tools

Classic layout switchers watch the keyboard from the outside with an event tap. When they
notice that a word was typed in the wrong layout, they erase it with Backspace and retype it,
or paste it through the clipboard. That needs the Accessibility and Input Monitoring
permissions, can race with the app, and overwrites the clipboard.

RU/EN Auto is an input source itself, built on Apple's
[Input Method Kit](https://developer.apple.com/documentation/inputmethodkit), like the
Chinese and Japanese input methods. The language is decided while you type, before the text
reaches the app:

- The current word is shown as an underlined draft (marked text) and committed in the right
  language at a space or punctuation mark. Nothing is erased afterwards, and the clipboard is
  not touched.
- No Accessibility or Input Monitoring permissions are needed.
- The decision uses a frequency dictionary, letter trigrams and the language of the previous
  word, not a fixed list of exceptions.
- It learns from your corrections, and each lesson remembers its context: the language of the
  previous word and the app.

## Features

- **Automatic language for each word**, decided live while you type and finally at a space or
  punctuation mark. Abbreviations and IT words (`github`, `WTF`, `.zshrc`) are in extra
  dictionaries.
- **A single Shift tap** flips the language of the current word, or of the word you have just
  typed if only a space follows it. The correction becomes a lesson. A second Shift that
  restores the model's choice removes the lesson.
- **Learning with context.** A lesson learned after a word in the same language decides at
  once. A lesson learned in another context only nudges the model. Lessons of the current app
  come first. Erasing a whole word and retyping the same keys is a weak signal that also
  teaches. Lessons get stronger when you keep the word and weaker when you retype it.
- **Two output modes** (menu "RE"): draft (marked text, works almost everywhere) and direct
  input (letters go straight into the text, and the word is replaced when the decision changes).
- **Terminal mode** for Terminal, iTerm2, Termius, Warp, kitty, Alacritty, Ghostty, Hyper,
  WezTerm, Prompt and apps you add yourself. There is no draft: each letter goes to the program
  at once, so htop, mc, iftop and tmux shortcuts (⌃B, then D) react instantly. The language
  sticks from word to word. The next word switches when one reading is a dictionary word and
  the other is not a word at all. Shift erases the word with DEL and retypes it in the other
  language, in Termius too.
- **Terminal auto-fix**, opt-in for each app: a word that is clearly in the wrong language is
  retyped after the space. Short commands (`ls`, `cd`, `df`) and words with two real readings
  (`cat` / «сфе») are left alone.
- **Terminal apps window** (menu "RE" → «Приложения терминального режима…»): the list of
  terminal mode apps, each with an auto-fix checkbox. Add apps with "+" or by dragging them
  from Finder, and remove them with "−".
- A single capital Latin letter stays Latin (menu toggle).
- **Clicks are left alone.** The input method asks macOS for mouse clicks only while a word is
  still a draft (a click must finish it first) or a terminal fix is waiting. The rest of the
  time Safari and other apps get clicks at once, as with the ABC layout. While clicks are asked
  for, the press, the release and the drag go together, because Safari passes the events the
  input method did not ask for at once, and a tap's release could overtake its press
  ([WebKit bug 219670](https://bugs.webkit.org/show_bug.cgi?id=219670)). To check the order,
  open `tools/click-test.html` in Safari. For checks only:
  `defaults write dev.ruenauto.inputmethod.RuEnAuto mouseEvents all` (always, as build 9),
  `down` (only the press, as builds 2-8) or `off` (never, as build 1); `defaults delete
  dev.ruenauto.inputmethod.RuEnAuto mouseEvents` returns to the default.

The menus are in Russian for now.

## Requirements

- macOS 14 or later.
- Command Line Tools for Xcode (`xcode-select --install`). Full Xcode is not needed.
- The standard "Russian" and "ABC" (or "U.S.") layouts enabled: RU/EN Auto takes the
  characters from them.

## Build and install

```
bash build.sh
```

The script compiles the app with `swiftc`, signs it ad hoc, runs the self-test, installs
`RuEnAuto.app` into `~/Library/Input Methods` and registers it. No administrator rights are
needed.

Then open System Settings → Keyboard → Input Sources → Edit… → "+", find "RU/EN Auto"
(language: Russian) and add it. Choose it in the input menu in the menu bar. Keep the
"Russian" and "ABC" layouts enabled.

## Uninstall

```
bash uninstall.sh
```

It removes the app, the learned lessons and the settings. If "RU/EN Auto" stays in the list of
input sources, remove it in System Settings → Keyboard.

## Privacy

- Everything runs on the Mac. The app has no network code and sends nothing anywhere.
- The diagnostic log `~/Library/Logs/RuEnAuto.log` holds only app identifiers and technical
  results (for example `app=com.apple.Safari replace=done`). Typed text is never logged.
- The event trace `~/Library/Logs/RuEnAuto-trace.log` holds the order of activations, drafts
  and clicks, one short line each (for example `ctl=3 mouse=down word=none`), never text. It is
  started over past 256 KB.
- Lessons (only the words you corrected) are kept locally in
  `~/Library/Application Support/RuEnAuto/lessons.json`. The menu lists them and lets you
  delete one or all of them.

## Repository layout

| Path | What it is |
|---|---|
| `Sources/InputController.swift` | the input controller: keys, the current word, modes, Shift, terminal mode |
| `Sources/LanguageEngine.swift` | language choice: frequency dictionary, letter trigrams, context |
| `Sources/Lessons.swift` | lessons with context and app, their strength, `lessons.json` |
| `Sources/KeyboardLayouts.swift` | characters of the installed layouts via `UCKeyTranslate` |
| `Sources/AppState.swift` | settings and the diagnostic log |
| `Sources/AppListWindow.swift` | the terminal apps window |
| `Sources/Tools.swift`, `Sources/main.swift` | launch, registration, self-test |
| `Resources/` | dictionaries, self-test vectors, icon |
| `tools/` | the Python reference model, the generator of `Resources/`, the click order test page `click-test.html` |
| `build.sh`, `uninstall.sh` | build and install, uninstall |
| `README`, `CHANGELOG`, `THIRD_PARTY`, `LICENSE` | documents; each has a Russian `.ru.md` version |

## Development

`tools/reference_model.py` is the Python model that the Swift engine mirrors. To rebuild the
dictionaries and `Resources/selftest.tsv`, download `ru/ru_50k.txt` and `en/en_50k.txt` from
[FrequencyWords, content/2018](https://github.com/hermitdave/FrequencyWords/tree/master/content/2018)
and run:

```
python3 tools/make_resources.py ru_50k.txt en_50k.txt Resources/
```

`build.sh` runs the self-test: the Swift engine must agree with the Python vectors, and the
named checks of each version must pass. The history is in [CHANGELOG.md](CHANGELOG.md).

Every document in this repository is in English and Russian: the Russian version sits next to
the English one with the `.ru.md` ending (`README.ru.md`, `CHANGELOG.ru.md`, `THIRD_PARTY.ru.md`,
`LICENSE.ru.md`).

## License

The code is released under the [MIT License](LICENSE) (an unofficial Russian translation is in
[LICENSE.ru.md](LICENSE.ru.md); the English text is the binding one).

The dictionaries `Resources/ru.txt` and `Resources/en.txt` and the test data
`Resources/selftest.tsv` are adapted from
[FrequencyWords](https://github.com/hermitdave/FrequencyWords) by Hermit Dave. They are licensed
[CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/), not MIT. See
[THIRD_PARTY.md](THIRD_PARTY.md).
