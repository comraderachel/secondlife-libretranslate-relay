# Changelog

All notable changes to this project are documented in this file.

## Unreleased

## 1.0.0 - 2026-12-11

- **Changed:** First stable release, field-verified through the 0.16.x line: 0.16.0 floating touch hint with reverse health reporting (LM_RSTATUS 731857), 0.16.1 hint languages from walk-ins via the sensor sweep plus the non-sticky language cache, 0.16.2 presence-tracked hint languages, 0.16.3 hint alpha readable over ground textures. No functional changes since 0.16.3; this release drops the beta wording from the script headers.

### 1.0.1 - 2026-12-13

- **Added:** Debug narration for the touch-hint sweep: each 30-second sensor pass logs how many agents it found and every hint-language change (including the return to English-only), so a silent hint in the field can be attributed to its cause: no sweep lines at all means the deployed core predates the sensor, a sweep line with no language means the viewer language was not readable, and a language line without the text changing means a render problem.

### 1.0.2 - 2026-12-23

- **Fixed:** First-time setup now starts the passive hint sensor and language discovery when configuration completes through LM_RELOAD, without requiring a manual reset. Configured startup is shared with normal startup, the sensor starts only once per script lifetime, and language lists are refetched when the server URL changes. A language response from a previous server is discarded instead of overwriting the current server's list.
- **Fixed:** Empty sensor scans now clear translated hint lines and restore the English-only floating text through a no_sensor handler. The UI and reverse scripts are version-bump only; reverse memory behavior is unchanged.

### 1.0.3 - 2026-12-27

- **Fixed:** Core and reverse now skip the whole chat line when its lowercased text contains `://` or `www.`, before translation requests or reverse queueing. This prevents LibreTranslate from rewriting URL punctuation, as seen when a Bluesky link returned with spaces around every slash. The original chat remains untouched; accompanying text on the same line is not translated. Bare domains without `://` or `www.` are not detected. Reverse speaker-activity bookkeeping still runs before the skip.
- **Changed:** The owner's main menu no longer has a separate Clear Key button or handler. Submitting Set Key with blank input or `none` is the menu's key-clearing path: it deletes the stored API key, clears the UI's key state, marks setup complete, reloads the core, and tests the server.

## 0.16.0 - 2026-12-10

- **Added:** Floating touch hint: a healthy box now shows "Touch for translation options" in low-alpha floating text instead of no text, with the same line in up to two nearby speakers' shared viewer languages (hardcoded translations; the channel-0 listen provides proximity, one language check per speaker through a bounded cache, no sensor). Problems (no response, server error, rejected key, rate limit) replace the hint and the next success restores it, and the reverse listener now reports its own failures to the core over a new link message (LM_RSTATUS 731857) so a stalled reverse side shows in the floating text too.
- **Changed:** Reverse enrolled-speaker presumption: a line with no other selection signal from a speaker who has enrolled a language is presumed to be in that language, so short remarks (such as "gracias") now reach listeners of other languages instead of being dropped; clearly English lines were already caught by the marker count, and the speaker's own language is skipped to avoid a server echo. The UI script changes are a version bump only.

### 0.16.1 - 2026-12-11

- **Added:** The touch hint now notices nearby residents without waiting for them to speak: a passive 20-meter agent sensor sweep every 30 seconds feeds the same per-resident language cache, so a non-English viewer language earns its hint line when someone walks in (the sensor caps at 16 results, which a chat audience does not exceed; cached residents cost nothing per sweep).
- **Fixed:** A resident first seen while their viewer language was unreadable (fresh login, or language not shared with objects yet) was cached as permanently language-less and could never earn a hint line; the cache now re-asks on later sightings until a language comes back, and hint-language detection narrates in debug.

### 0.16.2 - 2026-12-11

- **Changed:** The touch hint now tracks presence: each 30-second sensor sweep rebuilds the hint languages from the residents it finds within range, so a departure drops their translated line within one sweep and an empty area falls back to the English-only hint (with more than two languages present, the two closest set the sign; chat still adds a language instantly between sweeps). Language resolution moved into a shared helper that qualifies a viewer language against the hint list and the server's language list.

### 0.16.3 - 2026-12-11

- **Changed:** The healthy-box touch hint renders at alpha 0.85 instead of 0.55; the lower value washed out against mid-tone ground textures (gravel at Luskwood). Still calmer than the full-alpha error text.

## 0.15.0 - 2026-12-05

- **Fixed:** The reverse script still died with a stack-heap collision after 0.14.4. Field readings showed the memory model was far off at these sizes: the UI (33.4KB source) reported 12,462 bytes free and the core (39.6KB) 11,992, so the reverse script at 45KB was over the 64KB cap before any runtime spike. Calibrated model: used = code bytes + 2 x string-literal bytes + 26,400 (predicts the core's reading to within 2 bytes). The reverse script was cut to 33.6KB source (predicted about 11.6KB free, same operating point as the field-proven core): the whole visitor-text localization block was removed (REV_SET, trAll/askI18n/i18nCached/langFor/utf8Bytes, the TRKEY.i18n.rev cache and its http_response branch), the enrollment dialog was removed from it, repairMojibake and the masked debug body were dropped, ENGLISH_MARKERS was trimmed, the queue cap is now QUEUE_MAX 6, BATCH_CHARS 96 and P_BODYMAX 2048.
- **Changed:** Touch enrollment no longer hands off to a dialog inside the reverse listener. The UI script now hosts the language picker itself (new LANG_CH -731860, paged like the owner's target menu, prompt localized via two new UI_SET strings, public target language excluded) and sends the chosen code over LM_ENROLL (str = language code, id = resident); the reverse script enrolls directly. A bare /731858 now replies with a usage hint pointing at touch > My Language. The UI keeps its full localization; its predicted free memory is about 10KB, and it holds no growing queues. Core change is a version bump only. README and help notecard updated to match.

### 0.15.1 - 2026-12-05

- **Fixed:** 0.15.0 runs without a collision, but the field readings showed too little headroom left: reverse 5,424 bytes free, UI 5,404 (core 11,946, which the calibrated model predicts to within 2 bytes; the model underestimates the two dialog-heavy scripts, so margin matters). The reverse script was cut further to 30.7KB source: the per-language hint-word system is gone (HINT_* strings, anyHintOf, hintList, the gWHintAny path; the server-side no-op check still drops same-language lines at delivery), the echo check in deliverElement is gone (the no-op check stays), the language-budget refusal no longer lists the active languages, and the caps tightened to QUEUE_MAX 4, BATCH_CHARS 64, P_BODYMAX 1024, so the worst burst spike is about 4KB. The UI's language picker no longer pages (up to nine languages plus Never Mind on one dialog). Core change is a version bump only.

### 0.15.2 - 2026-12-05

- **Fixed:** Localized visitor text showed mojibake in-world (accents as Latin-1 garbage): the translation server's response bytes need the same UTF-8 recombination the core applies, which the UI's i18n cache never did. The UI now runs every cached string through repairMojibake before storing it, and the reverse listener repairs each delivered translation again.
- **Fixed:** The first visitor in a language saw the dialog in English and only later touches were localized, because the dialog was drawn before the one-time wording translation landed. The UI now holds that first dialog back (up to about 8 seconds, 10-second timer fallback) and shows it localized once the translation is cached; English still applies instantly when the viewer shares no language or the request fails.

### 0.15.3 - 2026-12-05

- **Fixed:** 0.15.2's field readings: reverse 10,172 bytes free, core 16,990, but the UI only 2,758, and a visitor click collided it (stack-heap collision while building the dialog). The scripts were rebalanced: the language picker moved back into the reverse listener (English prompt, one unpaged dialog of up to nine languages plus Stop, minus the public target; LM_ENROLL with empty str opens it, a code enrolls directly), which shed about 4.6KB from the UI (picker code, its channel and state, two UI_SET strings) and the owner's target menu no longer pages either (first ten languages plus Back). UI is now 35.2KB source, predicted around 7KB free; reverse 34.5KB, predicted around 8KB free with its 4KB worst burst. The UI keeps the localized opt-out dialog, the mojibake repair and the first-per-language hold. Core change is a version bump only. README and help notecard updated (bare /731858 opens the picker again).

### 0.15.4 - 2026-12-05

- **Fixed:** The reverse listener enrolled but never delivered: with BATCH_CHARS cut to 64 in 0.15.1, any chat line longer than 64 characters could never join a batch, so it sat at the head of the queue forever and every tick sent an empty q array (the one 148-byte request in the field log), whose empty response delivered nothing, silently. flushDue now always takes the first line of the head language even when it alone exceeds the batch cap, so the queue always drains; BATCH_CHARS is 192 again. The per-element metadata (speaker name, original text, speaker key) moved out of the JSON body into a parallel list (gReqBatch), so the request body only carries the q array and stays under the wire cap. Debug narration now also logs each response with its element count. Core and UI changes are a version bump only.

### 0.15.5 - 2026-12-05

- **Fixed:** The 0.15.4 reverse script did not compile: the two new llList2List calls were missing the end argument (llList2List(gReqBatch, idx) and llList2List(batch, i); the signature needs start and end). Both now pass idx, idx and i, i. Core and UI changes are a version bump only.

### 0.15.6 - 2026-12-05

- **Fixed:** The 0.15.5 reverse script compiled but crashed at runtime with "Lists may not contain lists": the batch metadata was stored as a list of lists (gReqBatch of per-request lists of [name, text, speaker] triples), which LSL forbids. The batch metadata is now two flat per-slot lists (gBatch0/gBatch1, one per in-flight request since MAX_INFLIGHT is 2), each holding name, text, speaker as three consecutive elements per queued line. Audited for any other nested-list construction: none left. Core and UI changes are a version bump only.

### 0.15.7 - 2026-12-05

- **Fixed:** The reverse listener ran its vocalization/elongation scan on every line, while the core only applies that scan to one- and two-word lines. Any sentence containing an elongated word ("hmmmm you know ...") was dropped whole and never reached enrolled listeners, while clean lines from the same conversation translated normally. The reverse gate now applies only when the line has fewer than three words, matching the core. Core and UI changes are a version bump only.

### 0.15.8 - 2026-12-06

- **Fixed:** Lines written in a non-Latin script (Cyrillic, CJK, Greek) never reached the server: the junk gate's letter and vowel minimums count ASCII characters only, so a pure Cyrillic sentence scored zero letters and was heuristic-skipped before the foreign-character shortcut could send it (Test mode answered "heuristic skip, would not send this line" on plain Russian and Bulgarian sentences). Both the core and the reverse listener now stand those minimums down when the line carries a foreign script; pure-emoji, symbol and short ASCII junk still skip as before. UI changes are a version bump only.

### 0.15.9 - 2026-12-06

- **Added:** Universal dialog paging, restored so servers with long language lists lose nothing to the menus. A shared pageSlice/pageNav helper pair (duplicated per script, since LSL scripts cannot share code) slices any menu list at ten items plus the fixed control on a single page, nine plus Prev/Next once paging is needed, inside the viewer's twelve-button cap. The owner's target menu pages through every language the server reports again (the 0.15.3 cut truncated it at ten, which left later languages unreachable), and the reverse listener's language picker pages the same way instead of offering only the first nine. The /731858 command still covers every language directly. Core changes are a version bump only.

### 0.15.10 - 2026-12-06

- **Fixed:** "want" was missing from the English marker list, so an English line like "i want burgers" scored a single marker hit, reached the server, and was read as Dutch over the 60 confidence bar ("want" and "burgers" are real Dutch words), posting a garbage translation publicly ("[nl > en] i for citizens" in the field log). "want" is now an English marker in both the core, where such lines skip client-side like the English they are, and the reverse listener, where English lines containing it previously failed the two-marker selection and never reached enrolled listeners. UI changes are a version bump only.

### 0.15.11 - 2026-12-07

- **Fixed:** A server response whose translatedText parsed but whose detectedLanguage path did not posted publicly with an invalid-language tag (the field showed an emote relayed with a placeholder glyph where the language belongs): with no language and no confidence, every detection-based drop was bypassed. The core now drops such responses as no-signal lines, the same treatment a zero-confidence detection already gets. Reverse and UI changes are a version bump only.

### 0.15.12 - 2026-12-08

- **Fixed:** With two reverse batches in flight at once, the second batch's translations were dropped whenever its request finished after the first: the response handler picked the batch by the request's queue position, which shifts as soon as an earlier response deletes its own entry, so the later response read an already-emptied slot and delivered nothing. Batches are now keyed to the request id that carried them. Core and UI changes are a version bump only.
- **Changed:** Dead code removed from the reverse listener: an unused owner global (this script deliberately includes the owner's chat and never keys on the owner key), a write-only enrollment listen handle, and an unused parameter left on the language-budget refusal when 0.15.1 stopped naming the active languages. A comment that claimed its English-marker list matches the core's now says it is a trimmed subset. Core and UI changes are a version bump only.

### 0.15.13 - 2026-12-08

- **Changed:** First 0.15.12 field readings (idle, after reset, debug on): reverse 4,388 bytes free, under the 5KB watch floor set when dialog paging was restored, and a worst queue burst of about 4KB would have left roughly 400 bytes. The reverse queue cap drops from QUEUE_MAX 4 to 3, cutting the worst heap burst by about half a kilobyte; sustained-flood buffering holds three lines instead of four. Core (11,986 free) and UI (8,472, inside the predicted 8-8.5K band) needed no trim and change by version bump only.

### 0.15.14 - 2026-12-08

- **Changed:** The visitor dialog's opt-out buttons became one state-reflecting toggle: "Ignore My Chat" while the toucher's chat is being sent to the server, "Listen To My Chat" once opted out, replacing the "Stop Translating Me"/"Translate Me" pair (the opt-out is about nothing leaving for a server, not only about translation, so an English speaker may want it too). Responses still match both the English and localized labels, and the per-language wording caches are stamped with the script version, so they invalidate and retranslate on the first visit per language. Core and reverse changes are a version bump only.

## 0.14.0 - 2026-12-05

- **Added:** Localized visitor text. Everything a non-owner can be shown, the opt-out dialog and its messages in the UI and the enrollment dialog, confirmations, refusals and pause/resume notices in the reverse listener, now appears in the resident's language: the English source tables are machine-translated by the server once per language (one batched request with the source pinned to English) and cached in protected linkset data (TRKEY.i18n.ui.`<code>`, TRKEY.i18n.rev.`<code>`), so the script cost stays flat no matter how many languages the server loads. The cache is stamped with the script version, so a wording change invalidates it, and only a complete, well-formed response is ever cached: a partial or garbled translation can never misalign the strings. The first resident in a given language still sees English while the request is in flight. Language detection is the shared viewer language (llGetAgentLanguage), which is empty for anyone not sharing it with objects, in the first seconds after login, or on older viewers; "en" and unrecognized values are no signal, and English is always the fallback. Status notices go to each listener in the language they enrolled for, with the box name leading untranslated. The viewer's dialog limits are respected: text over 512 bytes and buttons over 24 bytes fall back to their English wording, and dialog responses are matched against both. The core script's change is a version bump only.

### 0.14.1 - 2026-12-05

- **Fixed:** The UI's visitor-text translation request named a nonexistent constant (HTTP_MIME_TYPE; the LSL constant is HTTP_MIMETYPE), so the 0.14.0 UI script failed to compile with "name not defined within scope". The request now uses the same explicitly declared llHTTPRequest parameter ids the core and reverse scripts already use (P_METHOD, P_MIME, P_BODYMAX), which compile everywhere regardless of the viewer's built-in constant set. Core and reverse changes are a version bump only.

### 0.14.2 - 2026-12-05

- **Fixed:** The 0.14.1 UI script still failed to compile: the string-table index constants (SET_STATE, SET_OPTED, SET_REVNOTE, SET_QUESTION, SET_BTN_STOP, SET_IM_OFF) were referenced but never declared, the first failure point being the state-text lookup in the visitor dialog. They are now declared next to the UI_SET table, matching the reverse listener's already-complete set. Core and reverse changes are a version bump only. A full identifier audit of all three scripts found no other undefined names.

### 0.14.3 - 2026-12-05

- **Fixed:** The reverse script failed to compile with a syntax error at the HINTS_ALL line: LSL global initializers must be constant expressions and cannot reference other global variables, so `string HINTS_ALL = HINT_ES + HINT_FR + ...` never compiled (in the script since 0.12.0, never compiled in-world until now). HINTS_ALL is now declared without an initializer and built once in state_entry. A full audit of all three scripts found no other global-to-global initializer, no duplicate local declarations, no unterminated string literals, and no trailing commas in list literals. Core and UI changes are a version bump only.

### 0.14.4 - 2026-12-05

- **Fixed:** The reverse script crashed in-world with a stack-heap collision at 0.14.3: at about 46.8KB of source it starts near the top of the 64KB script memory budget, and the queued chat lines (up to 40 entries of 254 chars, about 2 bytes per char on the Mono heap) or a large HTTP response body (allowed up to 16KB, 32KB as a string) pushed it over. The reverse script now keeps only the three enrollment-dialog strings as translatable text; confirmations, refusals and pause/resume notices are English literals again, the hint-word scan checks the per-language hint strings one at a time instead of a concatenated copy, the queue is capped at 12 lines (QUEUE_MAX) and both HTTP responses are capped at 4KB (P_BODYMAX). The UI keeps its full localized dialog and messages (it has ample headroom), and the core's change is a version bump only. Docs updated to match: the reverse dialog is localized, its confirmations and notices are English.

## 0.13.0 - 2026-12-05

- **Added:** Touch enrollment for the reverse listener. The visitor dialog (what a non-owner gets when touching the box) gains a "My Language" button that opens the same language dialog as the /731858 command, so nobody has to know the command to find the feature: the touch that offers the opt-out now also offers enrollment. The button appears only while the reverse listener script is installed, active and configured: the listener publishes a presence flag in protected linkset data when it starts serving, the UI clears that flag on inventory changes and owner transfer (an owner-change wipe now also clears it in the core), and a still-installed listener rewrites the flag as it resets, so the menu never offers a button that talks to an absent script. The hand-off rides a new LM_ENROLL link message carrying the toucher, which is why sendCore gained a key field; the chat command stays as the quiet alternative.

## 0.12.0 - 2026-12-05

- **Added:** Reverse listener mode, a new third script: chat-translator-reverse.lsl. Residents say "/731858 `<language>`" within 20 meters (or just "/731858" for a language dialog, "/731858 stop" to leave) and receive nearby local chat translated into their language, delivered privately with llRegionSayTo (the recipient's own chat window: no forced per-message delay, no instant-message throttle, no offline email), prefixed with the speaker's name because delivery order is not guaranteed. Lines pass the same junk gates as the core (vocalizations, elongations, emote noise, interjection-only lines), a listener's own language skips client-side via per-language hint lists plus CJK/Cyrillic scans, and everything else worth reading reaches the listener regardless of source language, with the no-op and majority-echo checks dropping same-language and untranslatable lines. The owner's own chat is deliberately included; opted-out speakers are respected. Requests batch per language (one batched request per language per second, raw-char capped so the escaped body stays under the transport limit), at most two languages and eight listeners at once with an honest refusal naming the active languages, and a 15-second sweep drops listeners who leave the region, drift beyond 25 meters or go 30 minutes without speaking or being served. The script reads the shared linkset configuration and adds none of its own; UI changes are a version bump only.
- **Added:** The core broadcasts its rate-limit latch to the linkset (LM_RLIMIT 731855, "1" when a 429 sets it, "0" when a success clears it) so the reverse listener pauses and resumes in step with the shared API budget instead of racing it.

## 0.11.0 - 2026-12-05

- **Added:** Language discovery. At startup the core asks the server which languages it has loaded and stores the code and name list in protected linkset data (TRKEY.langs). The endpoint is GET /languages, keyless and rate-limit-exempt in LibreTranslate, so no API key travels anywhere and the fetch never touches the key's request budget. Every hardcoded CODES use now goes through the discovered list with the old list as fallback: the viewer-language allow gate, the unsure-detection tie-break retry, and target-language validation. The UI's target menu and the main-menu language name build from the same stored list, so newly loaded server languages appear without a script edit; a failed or unparseable response quietly keeps the fallback.
- **Changed:** The target menu pages when the language list cannot fit one dialog: up to ten languages plus Back stay on a single page, longer lists show nine per page with Next/Prev navigation. The viewer caps dialogs at twelve buttons, so an unpaged menu would silently lose languages once the server list grows.
- **Changed:** The main menu now reads "Debug: enabled" or "Debug: disabled" instead of 1/0.
- **Changed:** Ownership transfer also wipes TRKEY.langs: the new owner's server may load different languages.

## 0.10.0 - 2026-12-04

- **Changed:** The product is now two scripts in one prim. The single script outgrew the 64KB LSL runtime memory budget: field Stack-Heap Collisions survived a bytecode trim (0.9.8) and a string-table diet (0.9.9), so the feature set was split instead of cut. chat-translator.lsl is now the translation core (channel-0 listen, heuristics, HTTP pipeline, floating status text, request pacing); the new chat-translator-ui.lsl carries the owner interface (touch menus, setup wizard, key/server/limits management, resident opt-out dialogs, repository update check). They share configuration through the existing protected linkset data and namespaced link messages. Existing deployments must add the new UI script to the prim; stored server, key and opt-outs carry over unchanged. The chosen target language is now persisted across resets (new TRKEY.target slot), and the Debug toggle reports each script's free memory separately.

### 0.10.1 - 2026-12-04

- **Changed:** Lone words now translate publicly when the pipeline can vouch for them, instead of being shown to the owner only (field-driven: "pobrecito" was being hidden from the room). A single word posts to local chat only when the detected language is foreign, confidence clears the existing 60 threshold, and the result survives the no-op and untranslatable filters; misdetected names and nonsense still drop silently. The owner-only single-word display path and its flag were removed entirely, slightly shrinking the core script.

### 0.10.2 - 2026-12-04

- **Changed:** Lines of one or two words now need 90% detection confidence to post publicly, up from 60. Field log: a name call ("nini razzy") was read as Polish over the 60 bar and the box posted a garbage translation; the detector is confidently wrong on exactly these short strings ("oki" once read pl 100). Real short words ("pobrecito", "danke") roll 90-100 and still post.

### 0.10.3 - 2026-12-04

- **Changed:** Short lines (one or two words) are now gated by the zero-request heuristic layer before any API request is spent. Field logs showed the detector is confidently wrong exactly on short strings, and the 90% confidence bar from 0.10.2 was being cleared by junk: a name call ("nini razzy") posted as Polish "common", "okie" as Polish "eyes", "lul" relayed from Discord as Dutch "dick", and near-copies dodged the server-side filters (the elongated "Meeeeechii" came back one letter shorter, "hihi Rachels!" as German "hi Hi"). New gate: laughter tokens (haha, hihi, hehe, hoho) and any word with three or more identical letters in a row are skipped outright; other plain-ASCII short lines default to skip and only reach the server when they contain a universal reply word, a foreign-hint word, or the speaker's shared viewer language is non-English (llGetAgentLanguage; empty, unrecognized and "en"/"en-us" values carry no signal). The 90% confidence bar remains as the server-side backstop for short lines that still arrive with a hint or an accent. Common chat slang (okie, lul, lulz, lel, lawl) joined the English marker list.

### 0.10.4 - 2026-12-05

- **Fixed:** UI-to-core link messages were sent to LINK_ALL_OTHERS, which delivers only to prims other than the one holding the UI script. With both scripts in the same prim (the documented layout, and the field box after the 0.10.3 update), the core never received them: Debug narration, Test mode, Pause/Resume and config reload silently stopped working while translation itself kept running. sendCore now uses LINK_SET, which reaches every prim including the sender's own; the UI has no link_message handler, so its own copy of each message is dropped harmlessly, and the channel works in single-prim and multi-prim linksets alike.

### 0.10.5 - 2026-12-05

- **Fixed:** The 0.10.3 vocalization and elongation scan ran after the foreign-character shortcut in needsTranslation, so accented forms never reached it: the 0.10.4 field test sent "¿Hoooola!" to the server, which dropped it with no language signal, instead of skipping it client-side. The scan now runs before the foreign shortcut and applies to every target language; the plain-ASCII short-line default-deny stays in the English-target block, unchanged.

### 0.10.6 - 2026-12-05

- **Fixed:** Group-deed detection. groupOwned() compared the OBJECT_OWNER and OBJECT_GROUP entries from llGetObjectDetails, but those two do not match on a group-deeded object, so a deeded box sailed past the guard in both scripts (0.10.5 field test: the deed ran the owner-change wipe, the box came up "Needs setup" and offered its former owner the visitor opt-out dialog instead of the disabled notice). The test now compares llGetOwner(), which returns the group's key for a deeded object, against OBJECT_GROUP; a deeded box again shows "Deeded: disabled", says "not functional when deeded to a group" and stays inert. The CHANGED_OWNER wipe itself behaved correctly: the stored key, server URL and opt-outs were erased at deed time as designed.

## 0.9.1 - 2026-12-03

Initial public beta, distilled from six live field-test sessions in a working venue.

- **Added:** First-rez setup wizard: server URL and API key entry, keyless mode for self-hosted servers, server test on save.
- **Added:** Password-protected linkset-data storage for server URL and key; wiped automatically on owner transfer. The storage password ships in this open source script: change it before deploying alongside scripts you do not trust.
- **Added:** Zero-request filter layer: English marker words (two-unambiguous-hit rule with a shared-word exemption for is/was/in/of), a foreign-hint word list that rescues non-English lines sharing words with English (Scandinavian, German, Dutch, plain-ASCII Romance), vowel/letter and emote checks.
- **Added:** Lone-word handling: lone ASCII words translate to the owner only; universal replies (si, oui, gracias, danke...) post publicly.
- **Added:** Confidence gate (60) on the public channel, same-language drop with one auto reroll for unsure detections, and a speaker-language tie-break that retries with an explicit source when the speaker shares a language the detector missed (llGetAgentLanguage).
- **Added:** No-op translation check and echo-ratio check that drop words and unsupported languages the model cannot translate.
- **Added:** Pure-ASCII JSON wire (all non-ASCII sent as escapes) and a general 2-4 byte mojibake repair on responses, including surrogate pairs for emoji.
- **Added:** Discord-style relay prefix stripping, with the relayed sender credited in the translation tag.
- **Added:** Request pacing (30/min default, 60/min option), queue cap, and a latched public rate-limit announcement with recovery notice.
- **Added:** Touch menu: On/Off, Target (10 languages), Server, Set Key, Limits, Debug, Clear Key, Help; debug narration with the API key masked; version shown in menu and startup.
- **Added:** Group-deed guard: deeded objects are detected and announced in local chat instead of failing silently.
- **Added:** Owner Test mode: menu > Test runs any line through the full pipeline as if another resident said it, with the outcome reported to the owner only.
- **Added:** Help notecard text (CC BY 4.0) and this README.

**Known issues:**

- Very short ambiguous lines can be misdetected and dropped (e.g. "Was ist das?" from an English-interface speaker).
- Translation quality is bounded by the server's models; romaji/pinyin rarely translate.
- Languages the server does not model (e.g. Haitian Creole) are dropped as untranslatable rather than mistranslated.
- The accented-response path, rate-limit announcement, and agent-language retry are implemented but not yet field-verified; 1.0.0 follows their verification.

### 0.9.2 - 2026-12-03

- **Added:** Per-resident opt-out: anyone except the owner can touch the box and choose Stop Translating Me; their chat is never translated and never sent to the server. Opt-outs persist in protected linkset data (capped at 100, oldest evicted) and clear on owner transfer.

### 0.9.3 - 2026-12-03

- **Added:** In-world update check: the box fetches the repository's VERSION file (raw GitHub, no API rate limits) on startup and menu open, and shows an update notice to the owner when a newer version is published.

### 0.9.4 - 2026-12-03

- **Changed:** The update check is now manual: the menu's Update button fetches the repository's VERSION file and reports the result, including up-to-date and unreachable cases. The automatic checks on startup and menu open were removed.

### 0.9.5 - 2026-12-03

- **Fixed:** Stack-heap collision (script memory exhaustion) in field use: the opt-out registry now stores one protected linkset-data key per resident, off the script heap, replacing an in-heap list, its startup rebuild loop, and its 100-entry cap. The owner-transfer wipe removes the per-resident entries in chunks.
- **Changed:** The Debug toggle now reports the script's free memory, so growth is visible before it collides.
- **Changed:** The no-notecard fallback help is one line pointing to the GitHub repository; the full guide lives in the notecard.

### 0.9.6 - 2026-12-03

- **Changed:** Low-confidence rerolls no longer fire when the server returns zero language confidence (typically a language it does not have loaded): those lines now drop immediately, halving the request cost of unsupported-language lines. The viewer-language tie-break reroll is unchanged.

### 0.9.7 - 2026-12-04

- **Added:** Floating status text (llSetText): when something is wrong the box now says so above the prim, so the owner and bystanders can see it is not silently ignoring chat. States: "Needs setup" (yellow), "No server response", "Server error `<code>`", "API key rejected", "Deeded to group: disabled", "Server response error" (red), "Rate limited by server" (orange). A healthy box shows no text at all; any successful request clears the line again, and startup clears text left over from before a script reset (llSetText is a prim property).

### 0.9.8 - 2026-12-04

- **Fixed:** Stack-Heap Collision observed in the field on 0.9.7. Per-request bookkeeping now packs the owner-only, rerolled and test-mode flags into a single bitmasked list instead of three parallel lists (two fewer list elements per queued line, two fewer global lists), and the listen-setup code duplicated across four prompt functions and three menus is deduplicated into shared helpers, reclaiming bytecode heap. No behavior changes; the 0.9.7 floating status text stays.

### 0.9.9 - 2026-12-04

- **Fixed:** Continued Stack-Heap Collision relief after 0.9.8 proved insufficient in the field. The string table went on a diet: debug, status, test, setup and error messages were reworded tersely with the same information (e.g. "[debug] unsure detection (...), retrying with source" became "[debug] unsure (...), retry src"), the word-split separator list is defined once instead of three identical copies, floating status strings were shortened ("Rate limited", "No response", "Deeded: disabled"), and the rare bad-response-body status state was dropped in favor of the existing owner notice. No behavioral changes.

