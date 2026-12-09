# Сторонние материалы

[English](THIRD_PARTY.md) · **Русский**

Код RU/EN Auto распространяется по лицензии MIT (см. `LICENSE`, русский перевод для справки —
`LICENSE.ru.md`). Перечисленные ниже файлы под неё не подпадают.

Юридически действует английский текст этого документа: [THIRD_PARTY.md](THIRD_PARTY.md).
Русская версия — перевод для удобства.

## Частотные списки слов FrequencyWords

- **Файлы в этом репозитории:** `Resources/ru.txt`, `Resources/en.txt`, `Resources/selftest.tsv`.
- **Источник:** [hermitdave/FrequencyWords](https://github.com/hermitdave/FrequencyWords),
  файлы `content/2018/ru/ru_50k.txt` и `content/2018/en/en_50k.txt`.
- **Автор:** Hermit Dave.
- **Лицензия:** [Creative Commons «Атрибуция — На тех же условиях» 4.0 Международная (CC BY-SA 4.0)](https://creativecommons.org/licenses/by-sa/4.0/deed.ru).
  В FrequencyWords код распространяется по лицензии MIT, а содержимое (списки слов) — по
  CC BY-SA 4.0. RU/EN Auto использует только содержимое.
- **Что изменено:** списки преобразованы скриптом `tools/make_resources.py`. Оставлены только
  слова, целиком написанные русскими или английскими буквами; убраны редкие слова из одной, двух
  и трёх букв; убраны английские «слова», которые на самом деле ошибки распознавания «I» как «l»
  (например, «lf» вместо «if»). `Resources/selftest.tsv` содержит слова, выбранные из обоих
  списков, вместе с решениями эталонной модели из `tools/reference_model.py`.
- **Лицензия изменённых файлов:** три файла выше — переработки, и они тоже распространяются по
  [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/deed.ru). Если вы
  распространяете их или свою переработку, сохраняйте это указание авторства и ту же лицензию.
- **Без гарантий:** материал предоставляется «как есть», без каких-либо гарантий, как сказано
  в лицензии.

Списки FrequencyWords построены по корпусу OpenSubtitles 2018, который распространяет
[OPUS](http://opus.nlpl.eu/OpenSubtitles2018.php); корпус основан на субтитрах с
[opensubtitles.org](http://www.opensubtitles.org/). Ссылка на корпус: P. Lison, J. Tiedemann,
M. Kouylekov. [OpenSubtitles2018: Statistical Rescoring of Sentence Alignments in Large, Noisy
Parallel Corpora](https://aclanthology.org/L18-1275/). LREC 2018.

## На что это указание не распространяется

`Resources/ru_extra.txt` и `Resources/en_extra.txt` (сокращения и IT-слова, сделаны из
`tools/extra_ru.txt` и `tools/extra_en.txt`), `Resources/icon.png` и всё остальное в
репозитории — части RU/EN Auto и распространяются по лицензии MIT.
