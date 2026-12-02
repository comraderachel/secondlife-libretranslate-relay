# Second Life LibreTranslate Chat Relay

An open-source LSL script that turns any Second Life object into a local-chat translator. Rezzed in-world, it listens to nearby residents' channel-0 chat and relays a translation into local chat, tagged with the speaker's name:

    [es > en] Their Name: Where is the train station?

It is powered by LibreTranslate and works with the official libretranslate.com service (paid API key), your own self-hosted server (free), or any managed LibreTranslate instance.

## Contents

| File | What it is | License |
| --- | --- | --- |
| chat-translator.lsl | The LSL script | GPL-3.0 |
| help-notecard.txt | The in-world help notecard text | CC BY 4.0 |
| LICENSE | GPL-3.0 full text, applies to the code | |
| NOTECARD-LICENSE.txt | CC BY 4.0 legal code, applies to the notecard text | |

## Installation in Second Life

1. Create or rez any object.
2. In its Contents, create a New Script and replace the default script with the full contents of chat-translator.lsl. Save.
3. Create a notecard named exactly Translator Help, paste the contents of help-notecard.txt into it, and put it in the object's Contents.
4. On first rez the script asks for your translation server URL, then your API key. Submit the key box blank (or type none) if your self-hosted server needs no key.
5. Touch the object to open the options menu.

## Menu reference

- On/Off: pause or resume translating.
- Target: pick the language foreign chat is translated into (English, Spanish, French, German, Portuguese, Italian, Japanese, Russian, Dutch, Polish).
- Server: change or fix the translation server URL.
- Set Key: enter or replace the API key. Blank means keyless.
- Limits: request pacing and queue size. Default is about 30 requests per minute with a queue of 3, which protects small API budgets. 60/min is available for bigger budgets.
- Clear Key: erase the stored key. Use before selling or gifting a unit.
- Debug: owner-only narration of every send and every silent drop, including the exact JSON body sent to the server (with the API key masked) and the detected language and confidence of each line.
- Help: hands out the Translator Help notecard.

## How it decides what to translate

The script was tuned on live field logs in a multi-language venue. Everything it filters is visible in Debug mode.

- Channel 0 only, avatars only, normal chat range. The owner's own chat is never translated.
- A free heuristic layer skips plainly English lines and lines with no text, so server requests are only spent on lines that might need translating. Words English shares with Dutch and German do not count as English evidence, so real Dutch and German lines still translate.
- Lines the server detects as already being in the target language are dropped. If that detection is low confidence (an unsure verdict), the line is re-requested once before giving up, because language detection is probabilistic.
- Lone words are translated but shown to the owner only, keeping nonsense out of public chat. Universal replies (si, oui, gracias, danke, and similar) post publicly.
- Low-confidence detections are dropped on the public channel. Field data: real foreign lines score 90 to 100, wrong-language guesses score 40 to 60, garbage scores under 30. The threshold (MIN_CONF) is one constant at the top of the script.
- No-op translations (the model echoed the input back) are dropped, as are mostly-echoed translations, which is what unsupported languages look like.
- Accented characters in results are repaired automatically: the script rebuilds the UTF-8 that the response path re-encodes as Latin-1, including en dashes, curly quotes and emoji.

## Known limitations

- Translation quality is your server's models. Vocabulary misses are normal machine-translation behavior, not script bugs.
- Romanized text (romaji, pinyin) usually does not translate; the detector sees plain Latin letters. Type foreign text in its native script.
- Very short lines can misdetect. "Was ist das?" in particular is below the detector's resolution.
- Languages your server has no model for are detected as their nearest neighbor and dropped as untranslatable rather than shown as word salad.
- Default pacing is about 30 requests per minute. In a very fast conversation some lines are skipped by design; raise it in the menu if your budget allows.

## Using this in your own product

The script is GPL-3.0: you may use, modify and redistribute it, including in commercial products, as long as your users receive the source and the license. Please do not use the Opossum Labs name, product name or branding in derivative products; this is a courtesy request and a trademark matter, not a license restriction. The script is deliberately generic where it matters: it looks for a notecard named Translator Help rather than a branded one, so ship your own notecard under your own name. The help notecard text is CC BY 4.0: reuse it freely with attribution, for example a link to this repository.

## Credits and support

Built by Opossum Labs. Questions or feedback: contact rachel.possum in world.

- Script: GPL-3.0, see LICENSE
- Help notecard: CC BY 4.0, see NOTECARD-LICENSE.txt
- Translation engine: LibreTranslate, https://libretranslate.com/