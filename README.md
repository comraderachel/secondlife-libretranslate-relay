# Second Life LibreTranslate Chat Relay

An open-source LSL chat translator for Second Life. Rezzed in-world, it listens to nearby residents' local chat and relays translations into local chat, tagged with the speaker's name:

> [es > en] Their Name: Where is the train station?

It works with any LibreTranslate server: the official libretranslate.com service (paid API key), your own self-hosted server (free, keyless supported), or any managed LibreTranslate instance.

## Repository contents

| File | Purpose | License |
|---|---|---|
| chat-translator.lsl | Translation core script (listen, heuristics, server requests) | GPL-3.0 |
| chat-translator-ui.lsl | Owner interface script (menus, setup wizard, opt-out dialogs) | GPL-3.0 |
| help-notecard.txt | Text for the in-world help notecard | CC BY 4.0 |
| LICENSE | GPL-3.0 full text (the code) | |
| NOTECARD-LICENSE.txt | CC BY 4.0 full text (the notecard) | |

## Install in Second Life

1. Rez a prim and name it whatever you want the product to be called. The scripts read the object's own name for their menu title and messages, so no renaming of code is needed.
2. Create a new script in the prim, replace its contents with chat-translator.lsl (the translation core), and save.
3. Create a second script in the same prim, replace its contents with chat-translator-ui.lsl (the owner interface), and save.
4. Create a notecard named exactly Translator Help, paste the help-notecard.txt text into it, and put it in the prim.
5. Rez the object. On first run it asks for your server URL in a text box, then an API key. Submit the key box blank (or type none) if your server needs no key.

## Server options

- Official service: https://libretranslate.com/ (API keys are a paid product, see https://portal.libretranslate.com/)
- Self-hosted, free: https://github.com/LibreTranslate/LibreTranslate
- Any other managed LibreTranslate instance

The /translate endpoint is appended automatically if you leave it off.

## Menu (touch the object)

On/Off, Target (10 output languages), Server, Set Key, Limits (30/min default, 60/min option), Debug, Test (run any line through the pipeline, reported to the owner only), Update (check the repository for a newer version), Clear Key, Help.

The object shows floating text when something is wrong (needs setup, no server response, server error, API key rejected, rate limited, deeded to group). A healthy box shows no text at all: the status line clears itself on the next successful request.

## How it filters chat

The script was tuned on live field logs from a working venue. In order, cheaply first:

- Channel 0, avatars only, about 20m range. The owner's own chat and object chat are never translated.
- Zero-request heuristics skip obvious English, emotes, lone English words like lol, and text with no letters.
- Lone words are translated and posted publicly when detection is confident and the result passes the junk filters, so "pobrecito" reaches the room while misdetected names and nonsense still drop silently. Universal replies (si, oui, gracias, danke...) post publicly.
- Server-side language detection is the final arbiter. Lines already in the target language are dropped, with one retry when the detector is unsure.
- Low-confidence detections are dropped on the public channel (real lines measured 90-100, garbage 11-29).
- No-op translations and mostly-copied output are dropped: words and languages the model does not know stay silent instead of producing word salad.
- Request pacing (30/min default) and a queue cap protect your API budget.

## Known limits

- Translation quality is the server's model, not this script. Vocabulary misses happen, romaji/pinyin usually do not translate, very short lines like Was ist das? can misdetect, and languages the server does not model (Haitian Creole, Klingon...) are dropped as untranslatable.
- The script repairs transport mojibake on both the request and response paths, but only the server can improve translation quality itself.
- Discord-style relay prefixes ([Relay] Name :) are stripped and credited before translation.
- In-world update check: the menu's Update button fetches the repository's VERSION file (raw GitHub, no API rate limits) and reports whether a newer version is published.
- Per-resident opt-out: anyone can touch the box and choose Stop Translating Me; opted-out chat is never translated and never sent to the server. Opt-outs are stored as protected linkset-data entries off the script heap and clear on owner transfer.
- Group-deeded objects are not supported: the box announces it cannot run and stays inert. Keep it in personal ownership; group mode with admin permission lists is on the roadmap.

## Roadmap

Planned for the 1.x line, in priority order:

1. Multi-box mesh coverage: heartbeat discovery and master election so several boxes cover a large area without duplicate translations, the coordination model of the historical HR Universal Translator rebuilt on modern LSL.
2. Group ownership mode: configuration and admin permission lists for group-deeded venue equipment.
3. Per-recipient language targeting: deliver each nearby resident their own language.
4. Dynamic target-language discovery: query the server's /languages endpoint at setup and build the Target menu from what the server actually supports, with paging; the input side already auto-detects every language the server models.

## Branding

Opossum Labs and the Opossum Labs Chat Translator name and branding belong to Opossum Labs. If you build your own product from this script, do not use the Opossum Labs name, branding, or product naming: rename your object (the script uses the object's own name) and ship your own Translator Help notecard. The GPL-3.0 license lets you use, modify, and distribute the code; CC BY 4.0 lets you reuse the guide text with attribution.

## Security note

The storage password in the script (STORE_PASS, default "ol-tr-v1") is only a placeholder. Before deploying the script in any linkset that contains more than one script, ideally change it to your own custom value: the default is public in this repository, so any script written against this project knows it. If this script is the only script in the linkset, this is likely no problem at all, since no other script can read its linkset data. For completeness: any script with modify rights on the object could read a mod-perm script's source, so treat the API key as visible to anything you give modify rights to, and revoke a key you suspect has leaked.

## Versioning

Versions below 1.0.0 are beta: the feature set is complete but individual behaviors may still change as field testing continues. 1.0.0 will mark the first stable release.
Both scripts carry the same VERSION constant, shown in the touch menu and in the startup message. Compare a deployed object's version against this repository before updating it: the commit history tracks line-by-line changes to both script files, so replacing the scripts inside an existing object is the update path (rezzed objects keep their stored server and key; the notecard name does not change between versions). Since 0.10.0 the product is two scripts per object and both must be present in the prim.

## License

- Code (chat-translator.lsl): GPL-3.0, see LICENSE.
- Help notecard text (help-notecard.txt): CC BY 4.0, see NOTECARD-LICENSE.txt.

Questions or feedback: contact rachel.possum in world.
