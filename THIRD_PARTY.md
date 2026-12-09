# Third-party material

**English** · [Русский](THIRD_PARTY.ru.md)

The code of RU/EN Auto is released under the MIT License (see `LICENSE`).
The files listed below are not covered by it.

## FrequencyWords word frequency lists

- **Files in this repository:** `Resources/ru.txt`, `Resources/en.txt`, `Resources/selftest.tsv`.
- **Source:** [hermitdave/FrequencyWords](https://github.com/hermitdave/FrequencyWords),
  files `content/2018/ru/ru_50k.txt` and `content/2018/en/en_50k.txt`.
- **Author:** Hermit Dave.
- **License:** [Creative Commons Attribution-ShareAlike 4.0 International (CC BY-SA 4.0)](https://creativecommons.org/licenses/by-sa/4.0/).
  FrequencyWords licenses its code under MIT and its content (the word lists) under
  CC BY-SA 4.0. RU/EN Auto uses only the content.
- **Changes made:** the lists were converted by `tools/make_resources.py`. Only words written
  entirely in Russian or English letters were kept, rare one-, two- and three-letter words were
  dropped, and English words that are OCR errors of "I" read as "l" (for example "lf" for "if")
  were dropped. `Resources/selftest.tsv` contains words sampled from both lists together with
  the decisions of the reference model in `tools/reference_model.py`.
- **License of the changed files:** the three files above are adaptations and are licensed
  under [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/) as well.
  If you share them or your own adaptation of them, keep this attribution and the same license.
- **No warranties:** the material is provided as is, without warranties of any kind, as
  stated in the license.

The FrequencyWords lists were built from the OpenSubtitles 2018 corpus distributed by
[OPUS](http://opus.nlpl.eu/OpenSubtitles2018.php), which is based on subtitles from
[opensubtitles.org](http://www.opensubtitles.org/). Corpus reference: P. Lison, J. Tiedemann,
M. Kouylekov. [OpenSubtitles2018: Statistical Rescoring of Sentence Alignments in Large, Noisy
Parallel Corpora](https://aclanthology.org/L18-1275/). LREC 2018.

## Not covered by this notice

`Resources/ru_extra.txt` and `Resources/en_extra.txt` (abbreviations and IT words, made from
`tools/extra_ru.txt` and `tools/extra_en.txt`), `Resources/icon.png` and everything else in the
repository are part of RU/EN Auto and are released under the MIT License.
