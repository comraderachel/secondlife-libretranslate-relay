// ============================================================
// Opossum Labs - Local Chat Translator (reverse listener)
// Version: 1.0.3. The same version is shown at the
// startup message; compare it with the repository before
// updating a deployed copy.
//
// Open source, MPL-2.0 (see LICENSE in the repository).
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
// The script is MPL-2.0 and must remain full permission and
// source-visible if you redistribute it.
//
// Third script of the product. The core translates nearby
// foreign chat into the box's public target language; this
// script covers the opposite need: a resident who reads
// another language better than the room's chat. Enrolled
// listeners receive nearby local chat translated into their
// chosen language, delivered privately with llRegionSayTo
// (their own chat window: no forced per-message delay, no
// offline email, no instant-message throttle), prefixed with
// the speaker's name because delivery order is not
// guaranteed.
//
// Enrollment: touch the box and pick "My Language" (the
// visitor dialog offers it whenever this script is active;
// this script hosts the language picker), or say
// "/731858 <language>" within 20 meters (for example
// "/731858 es"; "/731858 stop" leaves).
// At most two languages are served at once (API budget) and
// the refusal is honest about it. The box's public target
// language is never offered: the core already posts those
// translations in open chat.
//
// The owner's own chat is deliberately included: enrolled
// listeners asked for the room's chat, and the owner is part
// of the room. Speakers who opted out are never translated.
//
// Everything this script says is English, including the
// language picker (the UI script keeps the localized visitor
// dialog and is now the memory-tight one). This script runs
// close to the 64KB cap (stack-heap collisions were seen at
// 0.14.3 and 0.14.4), so it keeps no translatable text, a
// small queue and small HTTP bodies.
//
// The server URL, API key, target language and language list
// are read from the password-protected linkset data the UI
// script owns; this script adds no configuration of its own.
// The API budget is shared with the core: the core broadcasts
// its rate-limit latch (LM_RLIMIT), this script latches on
// its own 429s, and both tell the enrolled listeners when
// reverse translation pauses and resumes.
// ============================================================

string VERSION  = "1.0.3";    // stable release

integer ENROLL_CH  = -731858;  // enrollment commands: /731858 <language>
integer RDIALOG_CH = -731859;  // language-picker dialog responses

// Link message numbers shared with the other two scripts,
// namespaced into the product's channel range. The UI sends
// LM_RELOAD/LM_ONOFF/LM_DEBUG/LM_ENROLL; the core sends
// LM_RLIMIT; this script sends LM_RSTATUS.
integer LM_RELOAD  = 731850;  // configuration changed: re-read stored state
integer LM_ONOFF   = 731851;  // "1" = translating, "0" = paused
integer LM_DEBUG   = 731852;  // "1"/"0"
integer LM_RLIMIT   = 731855;  // core rate-limit latch: "1" set, "0" clear
integer LM_ENROLL   = 731856;  // str empty: open picker; else str = code, id = resident
integer LM_RSTATUS  = 731857;  // to the core: str = problem text, "" = healthy again

// Linkset-data storage slots, written by the UI script (and
// TRKEY.langs by the core) and only read here.
string STORE_KEY   = "TRKEY.api_key";
string STORE_URL   = "TRKEY.api_url";
string STORE_DONE  = "TRKEY.setup_done";
string STORE_TARGET = "TRKEY.target";
string STORE_LANGS = "TRKEY.langs";
string STORE_REV   = "TRKEY.rev";    // this script's "active" flag
string OPT_PREFIX  = "TRKEY.opt.";
string STORE_PASS  = "ol-tr-v1";

integer MAX_LANGS     = 2;      // languages served at once (API budget)
integer MAX_LISTENERS = 8;      // enrolled residents at once
float   ENROLL_RANGE  = 20.0;   // meters to accept an enrollment
float   DROP_RANGE    = 25.0;   // sweep drops listeners beyond this (hysteresis)
integer IDLE_EXPIRE   = 1800;   // seconds unspoken and unserved before expiry
integer MAX_INFLIGHT  = 2;      // concurrent batch requests
integer BATCH_CHARS   = 192;    // raw chars per batch: escaped stays under the wire cap
integer QUEUE_MAX     = 3;      // queued lines: each holds up to 254 chars, 2 bytes each on the heap (3 since 0.15.13: first 0.15.12 field reading was 4,388 free, under the 5KB floor; 4 left too little burst margin)
integer LIMIT_HOLD    = 60;     // seconds to hold the own-429 latch
integer SWEEP_TICKS   = 15;     // 1s timer ticks between sweeps

// llHTTPRequest parameter ids, defined explicitly so the script
// compiles even where the built-in constants are missing.
integer P_METHOD    = 0;
integer P_MIME      = 1;
integer P_BODYMAX   = 2;

list CODES = ["en","es","fr","de","pt","it","ja","ru","nl","pl"];
list LANGS = ["English","Spanish","French","German","Portuguese","Italian","Japanese","Russian","Dutch","Polish"];

// ---------- junk gate data (duplicated from the core:
// separate scripts cannot share constants) ----------
// Laughter and vocalizations carry nothing to translate in
// any supported language, and the detector misreads them.
string VOCALS = " haha hihi hehe hoho muahaha mwahaha";
// Common chat shorthand: a line made only of these has no
// content worth a request, even though the words are real.
string INTERJECTIONS = " lol lul lmao brb afk omg rawr meow oof thx ty np gg wb";
// Word-split separators shared by the gate and the echo checks.
list SEPS = [" ", ",", ".", "!", "?", ";", ":", "'", "\"", "-", "(", ")", "*"];

// English content markers: two unambiguous hits means the
// line is probably English and worth translating. Close
// subset of the core's list, trimmed to keep this script's
// heap small; the is/was/in/of overlap exclusion is handled
// in scanWords.
string ENGLISH_MARKERS = " the a an i you your it its is are was were am been this that these those what when where who how why have has had do does did not no me my we us they them he she there here with for from about like want know think get go come back now then so very really hey hi ok yeah and but or if at in on of to by as up out down over under again please thanks thank sorry hello bye lol brb afk";

// ---------- state ----------
string  gKey = "";            // LibreTranslate API key, "" = keyless
string  gServer = "";         // translate endpoint URL, "" = not set
string  gTarget = "en";       // the core's public target language
integer gOn = TRUE;
integer DEBUG = FALSE;
integer gOwnLimited = FALSE;  // own 429 latch
integer gLimitAt = 0;         // when the own latch set
integer gCoreLimited = FALSE; // mirror of the core's rate-limit latch

list gLKey = [];              // enrolled residents
list gLLang = [];             // their language codes
list gLName = [];             // display names at enrollment
list gLLast = [];             // unix time of their last chat or delivery

list gQLang = [];             // queued lines: one entry per (language, line)
list gQName = [];
list gQText = [];
list gQSpk = [];              // speaker key per queued line

list gReq = [];               // in-flight request ids
list gReqLang = [];
list gBatch0 = [];            // in-flight slot 0: flat [name, text, speaker] triplets
list gBatch1 = [];            // in-flight slot 1 (LSL lists cannot contain lists)
key  gBatch0Req = NULL_KEY;   // the request id that owns slot 0: batches are
key  gBatch1Req = NULL_KEY;   // keyed to their request, never to queue position

list gLangCodes = [];         // server languages (discovered or fallback)
list gLangNames = [];

integer gChatHandle = 0;      // channel-0 listen (set once configured)
integer gRDialogHandle = 0;   // language-picker dialog listen
key     gRDialogAv = NULL_KEY;
list    gRDialogCodes = [];   // languages offered in the open picker
list    gRDialogNames = [];
integer gRDialogExpire = 0;
integer gRDialogPage = 0;    // current picker page
integer gPgPages = 1;       // page count from the last pageSlice() call
integer gTick = 0;

// per-line scan results (set by scanChars/scanWords, consumed
// in the same event; LSL has no out parameters)
integer gCForeign;
integer gCCJK;
integer gCCyr;
integer gCLetters;
integer gCVowels;
integer gWHits;               // unambiguous English marker hits

// ---------- helpers: wire and text ----------

string hex4(integer v)
{
    string h = "0123456789abcdef";
    string r = "";
    integer i;
    for (i = 12; i >= 0; i -= 4)
    {
        integer d = (v >> i) & 0xF;
        r += llGetSubString(h, d, d);
    }
    return r;
}

// JSON string escaper, same as the core: pure ASCII on the
// wire, the server decodes the escapes itself.
string jsonEsc(string s)
{
    string out = "";
    integer len = llStringLength(s);
    integer i;
    for (i = 0; i < len; i++)
    {
        integer c = llOrd(s, i);
        if (c == 0x5C) out += "\\\\";
        else if (c == 0x22) out += "\\\"";
        else if (c == 0x0A) out += "\\n";
        else if (c == 0x0D) out += "\\r";
        else if (c == 0x09) out += "\\t";
        else if (c < 0x20 || c > 0x7E) out += "\\u" + hex4(c);
        else out += llGetSubString(s, i, i);
    }
    return out;
}

// Rebuilds the server's Latin-1 re-encoding of UTF-8, same as
// the core: translated deliveries arrive mangled otherwise.
string repairMojibake(string s)
{
    integer len = llStringLength(s);
    integer i;
    integer hi = -1;
    for (i = 0; i < len && hi < 0; i++)
    {
        if (llOrd(s, i) >= 0x80) hi = i;
    }
    if (hi < 0) return s;
    string out = "";
    i = 0;
    while (i < len)
    {
        integer c = llOrd(s, i);
        integer nb = 0;
        integer cp = 0;
        if (c >= 0xC2 && c <= 0xDF) { nb = 1; cp = c - 0xC0; }
        else if (c >= 0xE0 && c <= 0xEF) { nb = 2; cp = c - 0xE0; }
        else if (c >= 0xF0 && c <= 0xF4) { nb = 3; cp = c - 0xF0; }
        integer used = 0;
        if (nb > 0)
        {
            integer ok = TRUE;
            integer j;
            for (j = 1; j <= nb; j++)
            {
                if (i + j >= len) ok = FALSE;
                else
                {
                    integer d = llOrd(s, i + j);
                    if (d < 0x80 || d > 0xBF) ok = FALSE;
                    cp = (cp << 6) | (d & 0x3F);
                }
            }
            if (ok)
            {
                if (cp <= 0xFFFF) out += llChar(cp);
                else
                {
                    cp -= 0x10000;
                    out += llChar(0xD800 + (cp >> 10)) +
                        llChar(0xDC00 + (cp & 0x3FF));
                }
                used = nb + 1;
            }
        }
        if (used == 0)
        {
            out += llGetSubString(s, i, i);
            used = 1;
        }
        i += used;
    }
    return out;
}

// ---------- helpers: product ----------

// TRUE when the object is deeded to a group, same test as the
// other two scripts (llGetOwner() returns the group's key
// when deeded; OBJECT_OWNER does not reliably match).
integer groupOwned()
{
    return llGetOwner() == llList2Key(llGetObjectDetails(llGetKey(), [OBJECT_GROUP]), 0);
}

// Resident opt-out check: opted-out speakers are never
// translated, here exactly as in the core.
integer optedOut(key id)
{
    return llLinksetDataReadProtected(OPT_PREFIX + (string)id, STORE_PASS) != "";
}

// Language list from the core's TRKEY.langs, same format and
// fallback as the UI script's menu builder.
refreshLangs()
{
    gLangCodes = CODES;
    gLangNames = LANGS;
    string s = llLinksetDataReadProtected(STORE_LANGS, STORE_PASS);
    if (s == "") return;
    list pairs = llParseString2List(s, [","], []);
    integer n = llGetListLength(pairs);
    if (n == 0) return;
    list codes = [];
    list names = [];
    integer i;
    for (i = 0; i < n; i++)
    {
        list kv = llParseString2List(llList2String(pairs, i), ["|"], []);
        string c = llList2String(kv, 0);
        string nm = llList2String(kv, 1);
        if (nm == "") nm = c;
        if (c != "")
        {
            codes += [c];
            names += [nm];
        }
    }
    if (llGetListLength(codes) > 0)
    {
        gLangCodes = codes;
        gLangNames = names;
    }
}

// Re-reads the shared configuration. The UI script owns these
// slots; this script only ever reads them.
loadConfig()
{
    gKey = llLinksetDataReadProtected(STORE_KEY, STORE_PASS);
    gServer = llLinksetDataReadProtected(STORE_URL, STORE_PASS);
    if (llStringLength(gServer) < 10) gServer = "";
    gTarget = llLinksetDataReadProtected(STORE_TARGET, STORE_PASS);
    if (gTarget == "") gTarget = "en";
    refreshLangs();
}

string langName(string code)
{
    integer i = llListFindList(gLangCodes, [code]);
    if (i >= 0) return llList2String(gLangNames, i);
    return code;
}

// Starts listening once the box is configured; safe to call
// again (setup wizard completing, LM_RELOAD) and does nothing
// when already active or still unconfigured. Also publishes
// the presence flag the UI reads to offer touch enrollment:
// a visitor dialog button that would talk to an absent script
// would be a dead button, so the UI shows it only while this
// flag says the listener is live.
activate()
{
    if (gChatHandle) return;
    if (gServer == "") return;
    string done = llLinksetDataReadProtected(STORE_DONE, STORE_PASS);
    if (done != "1") return;
    gChatHandle = llListen(0, "", NULL_KEY, "");
    llListen(ENROLL_CH, "", NULL_KEY, "");   // enrollment listen: lives until reset
    llSetTimerEvent(1.0);
    llLinksetDataWriteProtected(STORE_REV, "1", STORE_PASS);
}

// ---------- helpers: line gate ----------

// One pass over the lowered line: letter/vowel counts for the
// junk gate, script classes for per-language skips.
scanChars(string msg)
{
    gCForeign = FALSE;
    gCCJK = FALSE;
    gCCyr = FALSE;
    gCLetters = 0;
    gCVowels = FALSE;
    integer len = llStringLength(msg);
    integer i;
    for (i = 0; i < len; i++)
    {
        integer c = llOrd(msg, i);
        if (c > 127)
        {
            if ((c >= 0x3040 && c <= 0x30FF) || (c >= 0x4E00 && c <= 0x9FFF))
                gCCJK = TRUE;
            else if (c >= 0x400 && c <= 0x4FF) gCCyr = TRUE;
            // letter-like non-ASCII is foreign; symbols, emoji
            // and surrogate halves are not (same ranges as the
            // core's needsTranslation)
            if (c < 0x2000 || c > 0x2BFF)
            {
                if (c < 0xD800 || c > 0xDFFF)
                {
                    if (c < 0xFE00 || c > 0xFEFF) gCForeign = TRUE;
                }
            }
        }
        else if (c >= 97 && c <= 122)
        {
            gCLetters++;
            if (llSubStringIndex("aeiouy", llGetSubString(msg, i, i)) >= 0)
                gCVowels = TRUE;
        }
    }
}

// Vocalization or elongation in any word: noise in every
// language, same scan as the core's short-line gate.
integer vocalOrElong(list words, integer n)
{
    integer vw;
    for (vw = 0; vw < n; vw++)
    {
        string w = llList2String(words, vw);
        if (llStringLength(w) > 0 &&
            llSubStringIndex(" " + VOCALS + " ", " " + w + " ") >= 0)
            return TRUE;
        integer wl = llStringLength(w);
        integer run = 1;
        integer ci;
        for (ci = 1; ci < wl; ci++)
        {
            if (llGetSubString(w, ci, ci) == llGetSubString(w, ci - 1, ci - 1))
            {
                run++;
                if (run >= 3) return TRUE;
            }
            else run = 1;
        }
    }
    return FALSE;
}

// TRUE when every word is chat shorthand: nothing to translate.
integer onlyInterjections(list words, integer n)
{
    integer i;
    for (i = 0; i < n; i++)
    {
        string w = llList2String(words, i);
        if (llStringLength(w) == 0 ||
            llSubStringIndex(" " + INTERJECTIONS + " ", " " + w + " ") < 0)
            return FALSE;
    }
    return TRUE;
}

// Marker hits over the parsed words, stored for the
// per-language selection below.
scanWords(list words, integer n)
{
    gWHits = 0;
    integer i;
    for (i = 0; i < n; i++)
    {
        string w = llList2String(words, i);
        if (llStringLength(w) > 0 &&
            llSubStringIndex(" " + ENGLISH_MARKERS + " ", " " + w + " ") >= 0 &&
            llSubStringIndex(" is was in of ", " " + w + " ") < 0)
            gWHits++;
    }
}

// Worth translating into this language? Junk already passed.
// The listener's own language skips client-side (no request
// spent on words they already read); everything else worth
// reading goes through and the server's own detection plus
// the no-op check drop what the markers missed.
integer selectFor(string lang, list words, integer n, string spkL)
{
    if (lang == "en" && gWHits >= 2) return FALSE;
    if (lang == "ja" && gCCJK) return FALSE;
    if (lang == "ru" && gCCyr) return FALSE;
    if (gCForeign) return TRUE;
    if (gWHits >= 2) return TRUE;
    // the speaker is enrolled in spkL: a line with no other
    // signal is presumed to be in that language (clearly
    // English lines were already caught by the marker count
    // above), so short remarks still reach listeners of other
    // languages; the speaker's own language is skipped, the
    // server would only echo it back
    if (spkL != "" && lang != spkL) return TRUE;
    return FALSE;
}

// ---------- helpers: listeners ----------

// Status notice to every enrolled listener, in English. The
// box's name leads untranslated, like a sender name.
notifyListeners(string msg)
{
    integer i;
    integer n = llGetListLength(gLKey);
    for (i = 0; i < n; i++)
        llRegionSayTo(llList2Key(gLKey, i), 0, llGetObjectName() + msg);
}

integer listenerCount()
{
    return llGetListLength(gLKey);
}

// Distinct languages among listeners other than id.
list otherLangs(key id)
{
    list out = [];
    integer i;
    integer n = llGetListLength(gLKey);
    for (i = 0; i < n; i++)
    {
        if (llList2Key(gLKey, i) != id)
        {
            string l = llList2String(gLLang, i);
            if (llListFindList(out, [l]) < 0) out += [l];
        }
    }
    return out;
}

// Honest refusal when the language budget is full.
refuseLangs(key id)
{
    llRegionSayTo(id, 0, llGetObjectName() + " translates into at most " +
        (string)MAX_LANGS + " languages at once (server budget); it is full right now. A personal translation app can help you meanwhile.");
}

unenroll(key id)
{
    integer i = llListFindList(gLKey, [id]);
    if (i < 0)
    {
        llRegionSayTo(id, 0, "You were not enrolled. Say /731858 <language> to receive local chat in your language.");
        return;
    }
    gLKey = llDeleteSubList(gLKey, i, i);
    gLLang = llDeleteSubList(gLLang, i, i);
    gLName = llDeleteSubList(gLName, i, i);
    gLLast = llDeleteSubList(gLLast, i, i);
    llRegionSayTo(id, 0, "Reverse translation off. Say /731858 <language> to come back anytime.");
}

enroll(key id, string code)
{
    if (code == gTarget)
    {
        llRegionSayTo(id, 0, llGetObjectName() + " already posts translations in " +
            langName(code) + " in open chat; you are covered without enrolling.");
        return;
    }
    integer si = llListFindList(gLKey, [id]);
    if (si >= 0)
    {
        if (llList2String(gLLang, si) == code)
        {
            llRegionSayTo(id, 0, "You are already enrolled: local chat reaches you in " +
                langName(code) + ". Say /731858 stop to leave.");
            return;
        }
        // a language switch only needs a slot when the new
        // language is not already served by someone else
        list others = otherLangs(id);
        if (llListFindList(others, [code]) < 0 &&
            llGetListLength(others) >= MAX_LANGS)
        {
            refuseLangs(id);
            return;
        }
        gLLang = llListReplaceList(gLLang, [code], si, si);
        gLLast = llListReplaceList(gLLast, [llGetUnixTime()], si, si);
        llRegionSayTo(id, 0, "Reverse translation switched to " + langName(code) +
            ". Say /731858 stop to leave.");
        return;
    }
    if (listenerCount() >= MAX_LISTENERS)
    {
        llRegionSayTo(id, 0, llGetObjectName() + " serves at most " +
            (string)MAX_LISTENERS + " reverse listeners at once; it is full right now. A personal translation app can help you meanwhile.");
        return;
    }
    list all = otherLangs(NULL_KEY);
    if (llListFindList(all, [code]) < 0 && llGetListLength(all) >= MAX_LANGS)
    {
        refuseLangs(id);
        return;
    }
    string nm = llGetDisplayName(id);
    if (nm == "" || nm == "none") nm = llKey2Name(id);
    if (nm == "") nm = "Someone";
    gLKey += [id];
    gLLang += [code];
    gLName += [nm];
    gLLast += [llGetUnixTime()];
    llRegionSayTo(id, 0, "Reverse translation on: local chat will reach you in " +
        langName(code) + ". Say /731858 stop to leave.");
}

// ---------- helpers: language picker ----------

closeRDialog()
{
    if (gRDialogHandle) llListenRemove(gRDialogHandle);
    gRDialogHandle = 0;
    gRDialogAv = NULL_KEY;
    gRDialogCodes = [];
    gRDialogNames = [];
    gRDialogPage = 0;
}

// The language picker, hosted here: this script has the memory
// headroom (the UI script is the tight one). English prompt,
// paged with the shared pager: ten language names plus Stop on
// one dialog, nine plus Prev/Next on longer lists (twelve
// buttons is the viewer's cap), minus the public target
// language, which the room already hears.
// Universal dialog pager (identical to the UI script's copy;
// separate LSL scripts cannot share code). Ten items plus the
// fixed control fit one dialog; longer lists page at nine plus
// the arrows, inside the viewer's twelve-button cap.
list pageSlice(list items, integer pg)
{
    integer n = llGetListLength(items);
    integer per = 10;
    gPgPages = 1;
    if (n > 10)
    {
        per = 9;
        gPgPages = (n + 8) / 9;
    }
    if (pg < 0) pg = 0;
    if (pg >= gPgPages) pg = gPgPages - 1;
    integer end = pg * per + per - 1;
    if (end > n - 1) end = n - 1;
    return llList2List(items, pg * per, end);
}

list pageNav(integer pg)
{
    list out = [];
    if (pg > 0) out += ["< Prev"];
    if (pg < gPgPages - 1) out += ["Next >"];
    return out;
}

openRDialog(key id)
{
    refreshLangs();
    list codes = [];
    list names = [];
    integer i;
    integer n = llGetListLength(gLangCodes);
    for (i = 0; i < n; i++)
    {
        string c = llList2String(gLangCodes, i);
        if (c != gTarget)
        {
            codes += [c];
            names += [llList2String(gLangNames, i)];
        }
    }
    gRDialogCodes = codes;    // full offered list: the response
    gRDialogNames = names;   // match and the pager slice from it
    if (gRDialogHandle) llListenRemove(gRDialogHandle);
    gRDialogHandle = llListen(RDIALOG_CH, "", id, "");
    gRDialogAv = id;
    gRDialogExpire = llGetUnixTime() + 120;
    dialogPage();
}

// Draws the current picker page; listener and expiry are set up.
dialogPage()
{
    list items = pageSlice(gRDialogNames, gRDialogPage);
    llDialog(gRDialogAv, llGetObjectName() + "\n\nPick your language: nearby local chat will be translated to you privately.\nSay /731858 stop anytime to leave.",
        items + pageNav(gRDialogPage) + ["Stop"], RDIALOG_CH);
}

handleRDialog(key id, string msg)
{
    if (msg == "Stop")
    {
        closeRDialog();
        unenroll(id);
        return;
    }
    if (msg == "Next >" || msg == "< Prev")
    {
        if (msg == "Next >") gRDialogPage++;
        else gRDialogPage--;
        if (gRDialogPage < 0) gRDialogPage = 0;
        if (gRDialogPage >= gPgPages) gRDialogPage = gPgPages - 1;
        gRDialogExpire = llGetUnixTime() + 120;
        dialogPage();
        return;
    }
    integer ni = llListFindList(gRDialogNames, [msg]);
    if (ni >= 0)
    {
        string code = llList2String(gRDialogCodes, ni);
        closeRDialog();
        enroll(id, code);
        return;
    }
    // anything else: let the dialog time out untouched
}

// ---------- helpers: enrollment command ----------

handleEnroll(key id, string msg)
{
    if (llGetAgentSize(id) == ZERO_VECTOR) return;  // objects never
    vector p = llList2Vector(llGetObjectDetails(id, [OBJECT_POS]), 0);
    if (p == ZERO_VECTOR) return;                  // not found
    if (llVecDist(llGetPos(), p) > ENROLL_RANGE) return;
    msg = llStringTrim(llToLower(msg), STRING_TRIM);
    if (msg == "stop" || msg == "off" || msg == "leave")
    {
        unenroll(id);
        return;
    }
    // direct language match: code ("es") or name ("spanish")
    refreshLangs();
    integer i;
    integer n = llGetListLength(gLangCodes);
    integer hit = -1;
    for (i = 0; i < n && hit < 0; i++)
    {
        if (llList2String(gLangCodes, i) == msg ||
            llToLower(llList2String(gLangNames, i)) == msg) hit = i;
    }
    if (hit >= 0)
    {
        enroll(id, llList2String(gLangCodes, hit));
        return;
    }
    // no direct match: open the language picker
    openRDialog(id);
}

// ---------- batch pipeline ----------

// Flushes the head language of the queue into one batched
// request: one request per language per timer tick (~1s
// window). The first line of the head language always goes,
// even when it alone exceeds the batch cap, so the queue can
// never jam; further lines join while the batch stays under
// the cap, keeping the escaped body under the wire limit.
// Speaker metadata rides a parallel list, not the JSON body,
// so the request body only carries the q array.
flushDue()
{
    if (llGetListLength(gQLang) == 0) return;
    if (llGetListLength(gReq) >= MAX_INFLIGHT) return;
    if (!gOn || gCoreLimited || gOwnLimited) return;
    string lang = llList2String(gQLang, 0);
    string qj = "";
    integer total = 0;
    list batch = [];
    list kLang = [];
    list kName = [];
    list kText = [];
    list kSpk = [];
    integer i;
    integer n = llGetListLength(gQLang);
    for (i = 0; i < n; i++)
    {
        string l = llList2String(gQLang, i);
        string tx = llList2String(gQText, i);
        if (l == lang && (qj == "" || total + llStringLength(tx) <= BATCH_CHARS))
        {
            if (qj != "") qj += ",";
            qj += "\"" + jsonEsc(tx) + "\"";
            batch += [llList2String(gQName, i), tx, (string)llList2Key(gQSpk, i)];
            total += llStringLength(tx);
        }
        else
        {
            kLang += [l];
            kName += [llList2String(gQName, i)];
            kText += [tx];
            kSpk += [llList2Key(gQSpk, i)];
        }
    }
    gQLang = kLang;
    gQName = kName;
    gQText = kText;
    gQSpk = kSpk;
    string body = "{\"q\":[" + qj + "],\"source\":\"auto\",\"target\":\"" +
        lang + "\",\"format\":\"text\"";
    if (gKey != "") body += ",\"api_key\":\"" + gKey + "\"";
    body += "}";
    if (DEBUG) llOwnerSay("[reverse debug] api request sent, " + (string)llStringLength(body) + " bytes.");
    key req = llHTTPRequest(gServer,
        [P_METHOD, "POST",
         P_MIME, "application/json",
         P_BODYMAX, 1024], body);
    if (req == NULL_KEY)
    {
        if (DEBUG) llOwnerSay("[reverse debug] request throttled by region");
        return;
    }
    gReq += [req];
    gReqLang += [lang];
    // the slot a batch lands in must be keyed to this request id:
    // queue position shifts when an earlier response deletes its
    // entry, and picking the batch by position on the response
    // side then hands the second batch's text to the wrong slot
    if (gBatch0Req == NULL_KEY)
    {
        gBatch0 = batch;
        gBatch0Req = req;
    }
    else
    {
        gBatch1 = batch;
        gBatch1Req = req;
    }
}

// Delivers one translated element of a batch: drops
// same-language no-ops and mostly-echoed "translations" (the
// model did not know the language), then reaches every
// listener of that language except the speaker themselves.
deliverElement(string lang, string nm, string orig, string spk, string txt)
{
    if (llStringTrim(llToLower(txt), STRING_TRIM) ==
        llStringTrim(llToLower(orig), STRING_TRIM))
        return;
    txt = repairMojibake(txt);
    integer now = llGetUnixTime();
    integer li;
    integer ln = llGetListLength(gLKey);
    for (li = 0; li < ln; li++)
    {
        if (llList2String(gLLang, li) == lang)
        {
            key lk = llList2Key(gLKey, li);
            if ((string)lk != spk)
            {
                llRegionSayTo(lk, 0, "[" + nm + "] " + txt);
                gLLast = llListReplaceList(gLLast, [now], li, li);
            }
        }
    }
}

handleResponse(key id, integer status, string body)
{
    integer idx = llListFindList(gReq, [id]);
    if (idx < 0) return;
    string lang = llList2String(gReqLang, idx);
    list batch;
    // match the batch by the request that carried it, never by
    // queue position: once an earlier response deletes its entry
    // the remaining request slides to the front, and a positional
    // match then reads the emptied slot and drops the whole batch
    if (id == gBatch0Req)
    {
        batch = gBatch0;
        gBatch0 = [];
        gBatch0Req = NULL_KEY;
    }
    else
    {
        batch = gBatch1;
        gBatch1 = [];
        gBatch1Req = NULL_KEY;
    }
    gReq = llDeleteSubList(gReq, idx, idx);
    gReqLang = llDeleteSubList(gReqLang, idx, idx);
    if (status == 429)
    {
        if (!gOwnLimited)
        {
            gOwnLimited = TRUE;
            gLimitAt = llGetUnixTime();
            if (DEBUG) llOwnerSay("[reverse debug] rate limited, latching");
            notifyListeners(": server rate limit hit, reverse translation pauses for about a minute.");
        }
        llMessageLinked(LINK_SET, LM_RSTATUS, "rate limited", "");
        return;
    }
    if (status != 200)
    {
        if (DEBUG) llOwnerSay("[reverse debug] server error " + (string)status);
        llMessageLinked(LINK_SET, LM_RSTATUS, "server error " + (string)status, "");
        return;
    }
    llMessageLinked(LINK_SET, LM_RSTATUS, "", "");
    // {"translatedText":["...", ...]}: element order matches
    // the request's q array, and the flat batch list carries
    // name, original text and speaker key per element (3 slots each)
    integer i = 0;
    integer go = TRUE;
    while (go)
    {
        string txt = llJsonGetValue(body, ["translatedText", i]);
        if (txt == JSON_INVALID || txt == JSON_NULL || (i + 1) * 3 > llGetListLength(batch))
            go = FALSE;
        else
        {
            deliverElement(lang, llList2String(batch, i * 3),
                llList2String(batch, i * 3 + 1), llList2String(batch, i * 3 + 2), txt);
            i++;
        }
    }
    if (DEBUG) llOwnerSay("[reverse debug] response " + (string)status +
        " for " + lang + ", " + (string)i + " element(s).");
}

// Drops listeners who left the region, drifted out of range or
// went idle: gone means an empty llGetObjectDetails result.
sweep()
{
    integer now = llGetUnixTime();
    integer i = 0;
    while (i < llGetListLength(gLKey))
    {
        key lk = llList2Key(gLKey, i);
        list d = llGetObjectDetails(lk, [OBJECT_POS]);
        integer drop = FALSE;
        if (llGetListLength(d) == 0) drop = TRUE;
        else if (llVecDist(llGetPos(), llList2Vector(d, 0)) > DROP_RANGE) drop = TRUE;
        else if (now - llList2Integer(gLLast, i) > IDLE_EXPIRE) drop = TRUE;
        if (drop)
        {
            if (DEBUG) llOwnerSay("[reverse debug] dropped listener " +
                llList2String(gLName, i));
            gLKey = llDeleteSubList(gLKey, i, i);
            gLLang = llDeleteSubList(gLLang, i, i);
            gLName = llDeleteSubList(gLName, i, i);
            gLLast = llDeleteSubList(gLLast, i, i);
            // the next listener slid into slot i: do not advance
        }
        else i++;
    }
}

// ---------- events ----------

default
{
    state_entry()
    {
        if (groupOwned()) return;      // inert when deeded, like the others
        loadConfig();
        activate();
        if (gChatHandle)
            llOwnerSay("[reverse] " + llGetObjectName() + " v" + VERSION +
                " ready. Say /731858 <language> to enroll.");
    }

    on_rez(integer param)
    {
        llResetScript();
    }

    changed(integer change)
    {
        // no protected data of its own to wipe; the other two
        // scripts own the stored configuration
        if (change & CHANGED_OWNER) llResetScript();
        if (change & CHANGED_INVENTORY) llResetScript();
    }

    link_message(integer from, integer num, string str, key id)
    {
        if (num == LM_ENROLL)
        {
            // the UI's visitor dialog handed over a toucher:
            // empty str opens the picker, a code enrolls directly
            if (!gChatHandle) return;
            if (str == "") openRDialog(id);
            else enroll(id, str);
            return;
        }
        if (num == LM_RELOAD)
        {
            loadConfig();
            activate();      // comes alive after first-time setup completes
            return;
        }
        if (num == LM_ONOFF)
        {
            integer was = gOn;
            gOn = (str == "1");
            if (gOn != was && listenerCount() > 0)
                notifyListeners(llList2String([
                    ": paused by the owner; reverse translation pauses with it.",
                    ": translating again; reverse translation resumed."], gOn));
            return;
        }
        if (num == LM_DEBUG)
        {
            DEBUG = (str == "1");
            llOwnerSay("Debug narration " + llList2String(["off.", "on."], DEBUG) +
                " Reverse listener free memory: " + (string)llGetFreeMemory() + " bytes.");
            return;
        }
        if (num == LM_RLIMIT)
        {
            integer was = gCoreLimited;
            gCoreLimited = (str == "1");
            if (gCoreLimited != was && listenerCount() > 0)
                notifyListeners(llList2String([
                    ": rate limit cleared, reverse translation resumed.",
                    ": server rate limit hit, reverse translation pauses with the box."],
                    gCoreLimited));
            return;
        }
    }

    timer()
    {
        gTick++;
        if (gRDialogHandle && llGetUnixTime() > gRDialogExpire) closeRDialog();
        if (gOwnLimited && llGetUnixTime() - gLimitAt > LIMIT_HOLD)
        {
            gOwnLimited = FALSE;
            notifyListeners(": reverse translation resumed.");
            llMessageLinked(LINK_SET, LM_RSTATUS, "", "");
        }
        flushDue();
        if (gTick >= SWEEP_TICKS)
        {
            gTick = 0;
            sweep();
        }
    }

    listen(integer chan, string name, key id, string msg)
    {
        if (chan == ENROLL_CH)
        {
            handleEnroll(id, msg);
            return;
        }
        if (chan == RDIALOG_CH)
        {
            handleRDialog(id, msg);
            return;
        }
        if (chan != 0) return;
        if (llGetAgentSize(id) == ZERO_VECTOR) return;  // objects never; also skips the box's own output
        if (!gOn || gServer == "" || listenerCount() == 0) return;
        if (gCoreLimited || gOwnLimited) return;
        if (optedOut(id)) return;
        // the owner's chat is deliberately included: enrolled
        // listeners asked for the room's chat
        string speaker = llGetDisplayName(id);
        if (speaker == "" || speaker == "none") speaker = llKey2Name(id);
        if (speaker == "") speaker = "Someone";
        // chat-relay lines carry an English prefix, same strip
        // as the core: credit the relayed sender, detect on the
        // real message
        if (llGetSubString(msg, 0, 0) == "[")
        {
            integer rb = llSubStringIndex(msg, "]");
            if (rb > 0)
            {
                integer rc = llSubStringIndex(msg, " : ");
                if (rc > rb)
                {
                    string relay = llStringTrim(
                        llGetSubString(msg, rb + 2, rc - 1), STRING_TRIM);
                    if (llStringLength(relay) > 0) speaker = relay + " (Discord)";
                    msg = llStringTrim(llGetSubString(msg, rc + 3, -1), STRING_TRIM);
                }
            }
        }
        string line = llStringTrim(msg, STRING_TRIM);
        if (llStringLength(line) > 254) line = llGetSubString(line, 0, 253);
        string low = llStringTrim(llToLower(line), STRING_TRIM);
        if (llStringLength(low) < 2) return;
        scanChars(low);
        // ":O", "xD", lone letters, pure emoji. The letter and vowel
        // minimums are ASCII junk tests and stand down when the line
        // carries a foreign script (a pure Cyrillic sentence has zero
        // ASCII letters but is real text).
        if (gCLetters < 3 && !gCForeign) return;
        if (!gCVowels && !gCForeign) return;  // ASCII emote noise: pffft, brrr
        list words = llParseString2List(low, SEPS, []);
        integer n = llGetListLength(words);
        if (n < 1) return;
        // elongations and vocalizations only gate short lines, as in
        // the core: a long sentence containing "hmmmm" still translates
        if (n < 3 && vocalOrElong(words, n)) return;
        if (onlyInterjections(words, n)) return;
        scanWords(words, n);
        // speaker activity bookkeeping
        integer si = llListFindList(gLKey, [id]);
        string spkL = "";
        if (si >= 0)
        {
            gLLast = llListReplaceList(gLLast, [llGetUnixTime()], si, si);
            spkL = llList2String(gLLang, si);
        }
        // Skip the whole line for :// or www., after preserving speaker activity.
        if (llSubStringIndex(low, "://") >= 0 ||
            llSubStringIndex(low, "www.") >= 0) return;
        // queue once per distinct enrolled language that wants it
        list langs = [];
        integer li;
        integer ln = llGetListLength(gLKey);
        for (li = 0; li < ln; li++)
        {
            string l = llList2String(gLLang, li);
            if (llListFindList(langs, [l]) < 0) langs += [l];
        }
        integer di;
        integer dn = llGetListLength(langs);
        for (di = 0; di < dn; di++)
        {
            string l = llList2String(langs, di);
            if (selectFor(l, words, n, spkL) && llGetListLength(gQLang) < QUEUE_MAX)
            {
                gQLang += [l];
                gQName += [speaker];
                gQText += [line];
                gQSpk += [id];
            }
        }
    }

    http_response(key id, integer status, list meta, string body)
    {
        handleResponse(id, status, body);
    }
}

