# Second Life LibreTranslate Chat Relay

An open-source LSL chat translator for Second Life. Rezzed in-world, it listens to nearby residents' local chat and relays translations into local chat, tagged with the speaker's name:

> [es > en] Their Name: Where is the train station?

It works with any LibreTranslate server: the official libretranslate.com service (paid API key), your own self-hosted server (free, keyless supported), or any managed LibreTranslate instance.

The product is three scripts in one prim: chat-translator.lsl is the translation core, chat-translator-ui.lsl is the owner interface, and chat-translator-reverse.lsl is the optional reverse listener for residents who want the room's chat in their own language. The split keeps each script's memory headroom safe in busy venues.

## Repository contents

| File | Purpose | License |
|---|---|---|
| chat-translator.lsl | Translation core script (listen, heuristics, server requests) | MPL-2.0 |
| chat-translator-ui.lsl | Owner interface script (menus, setup wizard, opt-out dialogs) | MPL-2.0 |
| chat-translator-reverse.lsl | Reverse listener script (enrolled residents get chat in their language) | MPL-2.0 |
| help-notecard.txt | Text for the in-world help notecard | CC BY 4.0 |
| LICENSE | MPL-2.0 full text (the code) | |
| NOTECARD-LICENSE.txt | CC BY 4.0 full text (the notecard) | |

## Set up in Second Life

Build the box once:

1. Rez a prim and name it whatever you want the product to be called. The scripts read the object's own name for their menu title and messages, so no renaming of code is needed.
2. Create a new script in the prim, replace its contents with chat-translator.lsl (the translation core), and save.
3. Create a second script in the same prim, replace its contents with chat-translator-ui.lsl (the owner interface), and save.
4. Optional but recommended: create a third script in the same prim, replace its contents with chat-translator-reverse.lsl (the reverse listener), and save.
5. Create a notecard named exactly Translator Help, paste the help-notecard.txt text into it, and put it in the prim.

Then first run:

6. When the UI script saves (or on the next rez), the box shows "Needs setup" in floating text and asks for your server URL in a text box. Pick a server from the options below; the /translate endpoint is appended automatically if you leave it off.
7. Next it asks for your API key. Submit the box blank (or type none) if your server needs no key.
8. The box immediately tests the server with that configuration and reports the result to you only: "API key works. Ready." or the matching failure. The floating status text clears once a request succeeds.
9. Touch the box any time for the menu. Stored configuration survives rezzes and script resets; selling or gifting the object wipes the key, server and opt-outs for the next owner.

## Server options

- Official service: https://libretranslate.com/ (API keys are a paid product, see https://portal.libretranslate.com/)
- Self-hosted, free: https://github.com/LibreTranslate/LibreTranslate
- Any other managed LibreTranslate instance

The /translate endpoint is appended automatically if you leave it off.

## Menu (touch the object)

On/Off, Target (the languages the server actually supports, paged when the list cannot fit one dialog), Server, Set Key, Limits (30/min default, 60/min option), Debug, Test (run any line through the pipeline, reported to the owner only), Update (check the repository for a newer version), Clear Key, Help.

Anyone other than the owner who touches the box gets the opt-out dialog instead of the menu: Ignore My Chat means their chat is never translated and never sent to the server; once opted out, the same button reads Listen To My Chat and undoes it. Opt-outs are stored as protected linkset-data entries off the script heap and clear on owner transfer. The dialog and its messages appear in the toucher's language when their viewer shares it and the server supports it: the English wording is machine-translated by the server once per language and cached in protected linkset data, English otherwise.

The object shows floating text when something is wrong (needs setup, no server response, server error, API key rejected, rate limited, deeded to group). A healthy box shows a small touch hint instead ("Touch for translation options", plus that line in nearby speakers' languages when their viewers share them); a problem replaces the hint until the next successful request.

## Reverse listener (optional third script)

The core translates foreign chat into the box's target language for the whole room. The reverse listener covers the opposite need: a resident who reads another language better than the room's chat. Two ways to enroll:

- Touch the box and pick "My Language" from the visitor dialog. The button appears whenever the reverse listener is installed and active, so a plain touch is all the discovery anyone needs.
- Or say /731858 es (a language code or name, within 20 meters) for quiet enrollment: nearby local chat is translated into that language and delivered privately to their chat window as [Speaker Name] translated text. A bare /731858 opens the language picker.
- /731858 stop to leave.

Details worth knowing:

- At most two languages and eight listeners are served at once (API budget); a third language request gets an honest refusal naming the active languages.
- The box's public target language is never offered: the core already posts those translations in open chat.
- A listener's own language skips client-side, English and junk lines are filtered with the same gates as the core, and same-language or untranslatable results are dropped, so listeners only receive lines they could not already read.
- The owner's own chat is deliberately included: enrolled listeners asked for the room's chat, and the owner is part of the room. Speakers who opted out are never translated, in either direction.
- Listeners who leave the region, drift beyond 25 meters or go quiet for 30 minutes are dropped automatically; they can re-enroll with the same command.
- Reverse requests share the core's API key and budget. When the server rate-limits either script, both pause and enrolled listeners are told, resuming automatically when the limit clears.
- The language picker (touch, then "My Language") is localized the same way as the opt-out dialog: shown in the resident's language when the server supports it, English otherwise. The reverse listener's confirmations and pause/resume notices stay English.

## How it filters chat

The script was tuned on live field logs from a working venue. In order, cheaply first:

- Channel 0, avatars only, about 20m range. The owner's own chat and object chat are never translated.
- Discord-style relay prefixes ([Relay] Name :) are stripped and credited before translation.
- Zero-request heuristics skip obvious English, emotes, lone English words like lol, and text with no letters.
- One- and two-word lines are gated before any request: laughter (haha, hihi...), elongated words (Meeeeechii, soooo...) and plain-ASCII slang like okie or lul are skipped without spending API budget. A short line only reaches the server when it carries a universal reply word (si, oui, gracias, danke...), a foreign-language hint, or the speaker's shared viewer language is non-English. Anything that still gets through faces 90% detection confidence instead of 60%, so "pobrecito" reaches the room while misdetected names and nonsense still drop silently.
- Server-side language detection is the final arbiter. Lines already in the target language are dropped, with one retry when the detector is unsure.
- Low-confidence detections are dropped on the public channel (real lines measured 90-100, garbage 11-29).
- No-op translations and mostly-copied output are dropped: words and languages the model does not know stay silent instead of producing word salad.
- Request pacing (30/min default) and a queue cap protect your API budget.

## Known limits

- Translation quality is the server's model, not this script. Vocabulary misses happen, romaji/pinyin usually do not translate, very short lines like Was ist das? can misdetect, and languages the server does not model (Haitian Creole, Klingon...) are dropped as untranslatable.
- The script repairs transport mojibake on both the request and response paths, but only the server can improve translation quality itself.
- Group-deeded objects are not supported: the box announces it cannot run and stays inert. Keep it in personal ownership; group mode with admin permission lists is on the roadmap.

## Roadmap

Planned for the 1.x line, in priority order:

1. Multi-box mesh coverage: heartbeat discovery and master election so several boxes cover a large area without duplicate translations, the coordination model of the historical HR Universal Translator rebuilt on modern LSL.
2. Group ownership mode: configuration and admin permission lists for group-deeded venue equipment.

Dynamic target-language discovery (0.11.0) and per-recipient language targeting via the reverse listener (0.12.0) shipped.

## Branding

Opossum Labs and the Opossum Labs Chat Translator name and branding belong to Opossum Labs. If you build your own product from these scripts, do not use the Opossum Labs name, branding, or product naming: rename your object (the scripts use the object's own name) and ship your own Translator Help notecard. The MPL-2.0 license lets you use, modify, and distribute the code; CC BY 4.0 lets you reuse the guide text with attribution.

## Security note

The storage password (STORE_PASS, default "ol-tr-v1") is only a placeholder. Every script of the product must carry the same value to read the shared linkset data. Before deploying alongside any script you do not trust, change the default to your own custom value in all of them: the default is public in this repository, so any script written against this project knows it. With no other scripts in the linkset, no other script can read the linkset data at all. For completeness: any script with modify rights on the object could read a mod-perm script's source, so treat the API key as visible to anything you give modify rights to, and revoke a key you suspect has leaked.

## Versioning

1.0.0 is the first stable release. Behavior changes only with a version bump.
All scripts carry the same VERSION constant, shown in the touch menu and in the startup messages. Compare a deployed object's version against this repository before updating it: the commit history tracks line-by-line changes to the script files, so replacing the scripts inside an existing object is the update path (rezzed objects keep their stored server and key; the notecard name does not change between versions). Since 0.10.0 the product needs the core and UI scripts in the prim; since 0.12.0 the optional reverse listener script can be added the same way, and it picks up the stored configuration by itself.

## License

- Code (chat-translator.lsl, chat-translator-ui.lsl and chat-translator-reverse.lsl): MPL-2.0, see LICENSE. Each script
is MPL-2.0 and must remain full permission and source-visible if you
redistribute it.
- Help notecard text (help-notecard.txt): CC BY 4.0, see NOTECARD-LICENSE.txt.

Questions or feedback: contact rachel.possum in world.

Most of this code was written by an AI coding assistant (Vibe, built by Mistral AI) using Mistral Large and GLM models; comraderachel directed the design, review, and field testing.
