# Keyboard36

A macOS menu bar app for [makes-sense/keyboard-36kb](https://huggingface.co/makes-sense/keyboard-36kb):
word hints and autocomplete in any app, run on the Mac.

    ./fetch-models.sh   # once
    ./build.sh
    open build/Keyboard36.app

`./dmg.sh` packs it into `dist/Keyboard36.dmg`. The image is not notarized.

Allow it in System Settings → Privacy & Security → Accessibility for hints outside its own Playground window.

| Key | Does |
|---|---|
| Tab | accepts the suggestion, or completes the word you are typing with the first word offered |
| Tab again | swaps in the next choice, and after the last one what you had typed |
| Tab held down | turns the one word into two (needs key repeat on) |
| ⌥1 ⌥2 ⌥3 | picks a word |
| ⌥Tab | fixes the typo in the last word |

The menu switches between the 3.55M model (default) and the 36 KB one, and turns on automatic typo fixing.

- `Sources/Core` is a Swift port of the model and of the decision rules in
  [narasim-teja/makes-sense](https://github.com/narasim-teja/makes-sense). The word picker is this app's own addition.
- `Sources/Eval` scores the port on that repo's benchmark:
  `swiftc -O Sources/Core/*.swift Sources/Eval/main.swift -o eval && ./eval Models s0 <eval_sets>/complete-oasst2-seed1.jsonl`
- The extra dictionary, `extra-dictionary.txt`, adds tech terms, Gen Z slang and the job talk of the Blind app (TC,
  YOE, leetcode) to the English choices, from three typed letters on. Edit it freely, or turn it off in the menu. The
  tech terms were picked by hand from [agentic_security](https://github.com/msoedov/agentic_security), with help
  from `tools/tech-words.py`.
- Ukrainian is picked up from Cyrillic letters. The models above cannot read it, so `Sources/Core/Ukrainian.swift`
  counts words instead: [FrequencyWords](https://github.com/hermitdave/FrequencyWords) (CC BY-SA 4.0) and
  [Tatoeba](https://tatoeba.org) sentences (CC BY 2.0 FR), checked against the macOS Ukrainian dictionary.
- It reads keystrokes to know the current line, keeps them in memory only, and skips password fields.
  The keyboard's Enter guard for secrets and abuse is not ported.
