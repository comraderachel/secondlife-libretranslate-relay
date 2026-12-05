// ============================================================
// Opossum Labs - Local Chat Translator (reverse listener)
// Version: 0.14.3 (beta). The same version is shown at the
// startup message; compare it with the repository before
// updating a deployed copy.
//
// Open source, GPL-3.0 (see LICENSE in the repository).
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
// visitor dialog offers it whenever this script is active),
// or say "/731858 <language>" within 20 meters (for example
// "/731858 es", or just "/731858" to get the same dialog;
// "/731858 stop" leaves). At most two languages are served
// at once (API budget) and the refusal is honest about it.
// The box's public target language is never offered: the
// core already posts those translations in open chat.
//
// The owner's own chat is deliberately included: enrolled
// listeners asked for the room's chat, and the owner is part
// of the room. Speakers who opted out are never translated.
//
// Enrollment dialogs, confirmations and status notices are
// localized: the English wording is machine-translated by
// the server once per language and cached in protected
// linkset data (region-side, off the script heap), so the
// cost stays flat no matter how many languages the server
// loads. English is the base and always the fallback.
//
// The server URL, API key, target language and language list
// are read from the password-protected linkset data the UI
// script owns; this script adds no configuration of its own.
// The API budget is shared with the core: the core broadcasts
// its rate-limit latch (LM_RLIMIT), this script latches on
// its own 429s, and both tell the enrolled listeners when
// reverse translation pauses and resumes.
// ============================================================

string VERSION  = "0.14.3";   // beta until field-verified; 1.0.0 = first stable

integer ENROLL_CH  = -731858;  // enrollment commands: /731858 <language>
integer RDIALOG_CH = -731859;  // enrollment dialog responses

// Link message numbers shared with the other two scripts,
// namespaced into the product's channel range. The UI sends
// LM_RELOAD/LM_ONOFF/LM_DEBUG/LM_ENROLL; the core sends
// LM_RLIMIT.
integer LM_RELOAD  = 731850;  // configuration changed: re-read stored state
integer LM_ONOFF   = 731851;  // "1" = translating, "0" = paused
integer LM_DEBUG   = 731852;  // "1"/"0"
integer LM_RLIMIT   = 731855;  // core rate-limit latch: "1" set, "0" clear
integer LM_ENROLL   = 731856;  // toucher (id) wants the language dialog

// Linkset-data storage slots, written by the UI script (and
// TRKEY.langs by the core) and only read here.
string STORE_KEY   = "TRKEY.api_key";
string STORE_URL   = "TRKEY.api_url";
string STORE_DONE  = "TRKEY.setup_done";
string STORE_TARGET = "TRKEY.target";
string STORE_LANGS = "TRKEY.langs";
string STORE_REV   = "TRKEY.rev";    // this script's "active" flag
string STORE_I18N  = "TRKEY.i18n.rev.";// localized prompt cache, per language
string OPT_PREFIX  = "TRKEY.opt.";
string STORE_PASS  = "ol-tr-v1";

integer MAX_LANGS     = 2;      // languages served at once (API budget)
integer MAX_LISTENERS = 8;      // enrolled residents at once
float   ENROLL_RANGE  = 20.0;   // meters to accept an enrollment
float   DROP_RANGE    = 25.0;   // sweep drops listeners beyond this (hysteresis)
integer IDLE_EXPIRE   = 1800;   // seconds unspoken and unserved before expiry
integer MAX_INFLIGHT  = 2;      // concurrent batch requests
integer BATCH_CHARS   = 256;    // raw chars per batch: escaped stays under the wire cap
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
// line is probably English and worth translating. Same list
// as the core, including the is/was/in/of overlap exclusion
// handled in scanWords.
string ENGLISH_MARKERS = " the a an i you your it its is are was were am been this that these those what when where who how why have has had do does did dont cant wont should would could not no me my mine our ours we us they them he she his her hers there here with for from about just like love know think get got go going goes come came back now then than so very really oh hey hi ok okay yeah and but or if at in on of to by as up out down over under again please thanks thank sorry hello bye lol brb afk okie lul lulz lel lawl";

// Per-language plain-ASCII hint words: a hit means the line
// is probably that language, so a listener of that language
// skips it client-side without spending a request. ja and ru
// are covered by the CJK/Cyrillic scans instead of words.
string HINT_ES = " que el la un una es por para pero como esto muy si no me se lo los las mas ya hoy";
string HINT_FR = " je tu il elle nous vous pas est avec mais le les des une du au et qui";
string HINT_DE = " ist nicht ich und der das ein eine mit wie auch noch dann sehr wenn du er es den dem";
string HINT_IT = " che di sono molto bene non con per questo quello anche come sto ciao e la le gli";
string HINT_PT = " nao uma com voce isso mas como muito bem sim o os um";
string HINT_NL = " wat niet een maar dat heb je jij zo over voor met ik is zijn";
string HINT_PL = " nie jest tak ale jak czy tego co dla";
// Built in state_entry: LSL global initializers must be
// constant expressions and cannot reference other globals
// (a global-to-global concat here is a syntax error).
string HINTS_ALL;

// ---------- visitor text (localization source) ----------
// English source text for everything an enrolled or
// enrolling resident can be shown. The whole table is
// machine-translated once per language (askI18n) and cached
// in protected linkset data, off the script heap; the cache
// value is this script's version, then one string per line,
// so a wording change in a new version invalidates it.
// trAll() hands out the cached strings or this list. Insert
// points (language names, counts, the active-language list)
// sit between fragments so the server only ever translates
// plain sentences. Nothing here may be edited without a
// version bump.
list REV_SET = [
    "Pick your language: nearby local chat will be translated to you privately.",   // 0 dialog
    "Say /731858 stop anytime to leave.",                                             // 1 dialog footer
    "Stop",                                                                          // 2 dialog button
    "You were not enrolled. Say /731858 <language> to receive local chat in your language.",  // 3
    "Reverse translation off. Say /731858 <language> to come back anytime.",         // 4
    " already posts translations in ",                                               // 5 A
    " in open chat; you are covered without enrolling.",                             // 6 B
    "You are already enrolled: local chat reaches you in ",                          // 7 A
    ". Say /731858 stop to leave.",                                                   // 8 B (shared suffix)
    "Reverse translation switched to ",                                              // 9 A
    "Reverse translation on: local chat will reach you in ",                         // 10 A
    " serves at most ",                                                               // 11 A
    " reverse listeners at once; it is full right now. A personal translation app can help you meanwhile.",  // 12 B
    " translates into at most ",                                                     // 13 A
    " languages at once (server budget); ",                                           // 14 B
    " are active. A personal translation app can help you meanwhile.",               // 15 C
    ": paused by the owner; reverse translation pauses with it.",                     // 16 notice
    ": translating again; reverse translation resumed.",                              // 17 notice
    ": rate limit cleared, reverse translation resumed.",                             // 18 notice
    ": server rate limit hit, reverse translation pauses with the box.",              // 19 notice
    ": server rate limit hit, reverse translation pauses for about a minute.",        // 20 notice
    ": reverse translation resumed."                                                 // 21 notice
];
integer SET_PICK     = 0;   // indices into REV_SET
integer SET_FOOTER   = 1;
integer SET_STOPBTN  = 2;
integer SET_NOTENR   = 3;
integer SET_OFF      = 4;
integer SET_TGT_A    = 5;
integer SET_TGT_B    = 6;
integer SET_ALRDY_A  = 7;
integer SET_STOPSUF  = 8;
integer SET_SW_A     = 9;
integer SET_ON_A     = 10;
integer SET_FULL_A   = 11;
integer SET_FULL_B   = 12;
integer SET_MAX_A    = 13;
integer SET_MAX_B    = 14;
integer SET_MAX_C    = 15;
integer SET_N_PAUSE  = 16;
integer SET_N_RESUME = 17;
integer SET_N_RLC    = 18;
integer SET_N_RLHIT  = 19;
integer SET_N_RLMIN  = 20;
integer SET_N_BACK   = 21;

// ---------- state ----------
key     gOwner;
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
list gReqMeta = [];           // per request: [["name","text","speaker"],...] JSON

list gLangCodes = [];         // server languages (discovered or fallback)
list gLangNames = [];

integer gChatHandle = 0;      // channel-0 listen
integer gEnrollHandle = 0;    // enrollment command listen
integer gRDialogHandle = 0;   // enrollment dialog listen
key     gRDialogAv = NULL_KEY;
list gRDialogCodes = [];      // languages offered in the open dialog
list gRDialogNames = [];
integer gRDialogPage = 0;
integer gRDialogExpire = 0;
integer gTick = 0;
key     gI18nReq = NULL_KEY;    // in-flight visitor-text translation
string  gI18nLang = "";         // its target language
string  gRDialogLang = "";       // visitor language of the open enrollment dialog

// per-line scan results (set by scanChars/scanWords, consumed
// in the same event; LSL has no out parameters)
integer gCForeign;
integer gCCJK;
integer gCCyr;
integer gCLetters;
integer gCVowels;
integer gWHits;               // unambiguous English marker hits
integer gWHintAny;            // hint hit of any supported language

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
// the core: accented output arrives mangled otherwise.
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

// debug view of a request body with the API key masked out
string maskedBody(string body)
{
    if (gKey == "") return body;
    return llDumpList2String(llParseStringKeepNulls(body, [gKey], []), "[key]");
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

// ---------- visitor-text localization ----------

// UTF-8 size on the wire: the viewer truncates dialog text at
// 512 bytes and buttons at 24, and llStringLength counts
// characters, so the byte count is what has to be checked
// before showing a translation. Surrogate halves count as two
// bytes each (half of a four-byte character).
integer utf8Bytes(string s)
{
    integer n = llStringLength(s);
    integer b = 0;
    integer i;
    for (i = 0; i < n; i++)
    {
        integer c = llOrd(s, i);
        if (c < 0x80) b += 1;
        else if (c < 0x800) b += 2;
        else if (c < 0xD800 || c > 0xDFFF) b += 3;
        else b += 2;
    }
    return b;
}

// TRUE when a version-current, complete translation of REV_SET
// is cached for this language.
integer i18nCached(string code)
{
    string v = llLinksetDataReadProtected(STORE_I18N + code, STORE_PASS);
    if (v == "") return FALSE;
    list parts = llParseString2List(v, ["\n"], []);
    return llGetListLength(parts) == llGetListLength(REV_SET) + 1 &&
        llList2String(parts, 0) == VERSION;
}

// The visitor text table for a language: the cached strings
// when they are current, the English table otherwise. An empty
// code (language not shared or not supported) is English.
list trAll(string code)
{
    if (code == "") return REV_SET;
    string v = llLinksetDataReadProtected(STORE_I18N + code, STORE_PASS);
    if (v == "") return REV_SET;
    list parts = llParseString2List(v, ["\n"], []);
    if (llGetListLength(parts) != llGetListLength(REV_SET) + 1 ||
        llList2String(parts, 0) != VERSION) return REV_SET;
    return llList2List(parts, 1, -1);
}

// Translates the whole REV_SET table into one language: one
// request, source pinned to English, result cached in
// protected linkset data under TRKEY.i18n.rev.<code>. The
// first resident per language still sees English while the
// request is in flight; every later prompt is localized.
// Only a complete response is cached (http_response), so a
// partial translation can never misalign the strings.
askI18n(string code)
{
    if (gServer == "" || gI18nReq != NULL_KEY) return;
    string body = "{\"q\":" + llList2Json(JSON_ARRAY, REV_SET) +
        ",\"source\":\"en\",\"target\":\"" + code + "\",\"format\":\"text\"";
    if (gKey != "") body += ",\"api_key\":\"" + gKey + "\"";
    body += "}";
    gI18nLang = code;
    gI18nReq = llHTTPRequest(gServer,
        [P_METHOD, "POST", P_MIME, "application/json", P_BODYMAX, 16384], body);
    if (gI18nReq == NULL_KEY) gI18nLang = "";
}

// The resident's language when the server can translate it:
// a two-letter code, "" when unknown. llGetAgentLanguage is
// empty for anyone not sharing their language with objects,
// in the first seconds after login, and on older viewers;
// "en" and unrecognized values are no signal, so English
// applies. A missing or stale localization is requested here:
// one batched request per language ever, then the cache
// serves every later dialog and message.
string langFor(key id)
{
    string vl = llGetAgentLanguage(id);
    if (vl == "") return "";
    vl = llGetSubString(vl, 0, 1);
    if (vl == "en") return "";
    if (llListFindList(gLangCodes, [vl]) < 0) return "";
    if (!i18nCached(vl)) askI18n(vl);
    return vl;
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
    gEnrollHandle = llListen(ENROLL_CH, "", NULL_KEY, "");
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

// Marker and hint hits over the parsed words, stored for the
// per-language selection below.
scanWords(list words, integer n)
{
    gWHits = 0;
    gWHintAny = FALSE;
    integer i;
    for (i = 0; i < n; i++)
    {
        string w = llList2String(words, i);
        if (llStringLength(w) > 0)
        {
            if (llSubStringIndex(" " + ENGLISH_MARKERS + " ", " " + w + " ") >= 0 &&
                llSubStringIndex(" is was in of ", " " + w + " ") < 0)
                gWHits++;
            if (llSubStringIndex(" " + HINTS_ALL + " ", " " + w + " ") >= 0)
                gWHintAny = TRUE;
        }
    }
}

integer anyHintOf(string hints, list words, integer n)
{
    integer i;
    for (i = 0; i < n; i++)
    {
        string w = llList2String(words, i);
        if (llStringLength(w) > 0 &&
            llSubStringIndex(" " + hints + " ", " " + w + " ") >= 0)
            return TRUE;
    }
    return FALSE;
}

string hintList(string lang)
{
    if (lang == "es") return HINT_ES;
    if (lang == "fr") return HINT_FR;
    if (lang == "de") return HINT_DE;
    if (lang == "it") return HINT_IT;
    if (lang == "pt") return HINT_PT;
    if (lang == "nl") return HINT_NL;
    if (lang == "pl") return HINT_PL;
    return "";
}

// Worth translating into this language? Junk already passed.
// The listener's own language skips client-side (no request
// spent on words they already read); everything else worth
// reading goes through and the server's own detection plus
// the no-op and echo checks drop what the hints missed.
integer selectFor(string lang, list words, integer n)
{
    if (lang == "en" && gWHits >= 2) return FALSE;
    if (lang == "ja" && gCCJK) return FALSE;
    if (lang == "ru" && gCCyr) return FALSE;
    string hl = hintList(lang);
    if (hl != "" && anyHintOf(hl, words, n)) return FALSE;
    if (gCForeign) return TRUE;
    if (gWHits >= 2) return TRUE;
    if (gWHintAny) return TRUE;
    return FALSE;
}

// ---------- helpers: listeners ----------

// Status notice to every enrolled listener, each in the
// language they enrolled for (the one they asked to read),
// English as the fallback. The box's name leads untranslated,
// like a sender name.
notifyIdx(integer idx)
{
    integer i;
    integer n = llGetListLength(gLKey);
    for (i = 0; i < n; i++)
        llRegionSayTo(llList2Key(gLKey, i), 0, llGetObjectName() +
            llList2String(trAll(llList2String(gLLang, i)), idx));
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

string langListText(list langs)
{
    string out = "";
    integer i;
    integer n = llGetListLength(langs);
    for (i = 0; i < n; i++)
    {
        if (out != "") out += " and ";
        out += langName(llList2String(langs, i));
    }
    return out;
}

// Honest refusal when the language budget is full, naming the
// active languages so the resident knows why.
refuseLangs(key id, list active)
{
    list T = trAll(langFor(id));
    llRegionSayTo(id, 0, llGetObjectName() + llList2String(T, SET_MAX_A) +
        (string)MAX_LANGS + llList2String(T, SET_MAX_B) +
        langListText(active) + llList2String(T, SET_MAX_C));
}

unenroll(key id)
{
    list T = trAll(langFor(id));
    integer i = llListFindList(gLKey, [id]);
    if (i < 0)
    {
        llRegionSayTo(id, 0, llList2String(T, SET_NOTENR));
        return;
    }
    gLKey = llDeleteSubList(gLKey, i, i);
    gLLang = llDeleteSubList(gLLang, i, i);
    gLName = llDeleteSubList(gLName, i, i);
    gLLast = llDeleteSubList(gLLast, i, i);
    llRegionSayTo(id, 0, llList2String(T, SET_OFF));
}

enroll(key id, string code)
{
    list T = trAll(langFor(id));
    if (code == gTarget)
    {
        llRegionSayTo(id, 0, llGetObjectName() + llList2String(T, SET_TGT_A) +
            langName(code) + llList2String(T, SET_TGT_B));
        return;
    }
    integer si = llListFindList(gLKey, [id]);
    if (si >= 0)
    {
        if (llList2String(gLLang, si) == code)
        {
            llRegionSayTo(id, 0, llList2String(T, SET_ALRDY_A) +
                langName(code) + llList2String(T, SET_STOPSUF));
            return;
        }
        // a language switch only needs a slot when the new
        // language is not already served by someone else
        list others = otherLangs(id);
        if (llListFindList(others, [code]) < 0 &&
            llGetListLength(others) >= MAX_LANGS)
        {
            refuseLangs(id, others);
            return;
        }
        gLLang = llListReplaceList(gLLang, [code], si, si);
        gLLast = llListReplaceList(gLLast, [llGetUnixTime()], si, si);
        llRegionSayTo(id, 0, llList2String(T, SET_SW_A) + langName(code) +
            llList2String(T, SET_STOPSUF));
        return;
    }
    if (listenerCount() >= MAX_LISTENERS)
    {
        llRegionSayTo(id, 0, llGetObjectName() + llList2String(T, SET_FULL_A) +
            (string)MAX_LISTENERS + llList2String(T, SET_FULL_B));
        return;
    }
    list all = otherLangs(NULL_KEY);
    if (llListFindList(all, [code]) < 0 && llGetListLength(all) >= MAX_LANGS)
    {
        refuseLangs(id, all);
        return;
    }
    string nm = llGetDisplayName(id);
    if (nm == "" || nm == "none") nm = llKey2Name(id);
    if (nm == "") nm = "Someone";
    gLKey += [id];
    gLLang += [code];
    gLName += [nm];
    gLLast += [llGetUnixTime()];
    llRegionSayTo(id, 0, llList2String(T, SET_ON_A) + langName(code) +
        llList2String(T, SET_STOPSUF));
}

// ---------- helpers: enrollment dialog ----------

closeRDialog()
{
    if (gRDialogHandle) llListenRemove(gRDialogHandle);
    gRDialogHandle = 0;
    gRDialogAv = NULL_KEY;
    gRDialogCodes = [];
    gRDialogNames = [];
    gRDialogLang = "";
}

openRDialog(key id)
{
    refreshLangs();
    // the core's public target language is never offered: the
    // room already hears those translations in open chat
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
    gRDialogCodes = codes;
    gRDialogNames = names;
    // the prompt is localized to the toucher's shared viewer
    // language when the server can translate it; the buttons
    // stay language names (they are the selection), except the
    // Stop button, which is localized under the viewer's
    // 24-byte button cap with English as the fallback
    string vl = langFor(id);
    gRDialogLang = vl;
    list T = trAll(vl);
    string stopBtn = llList2String(T, SET_STOPBTN);
    if (utf8Bytes(stopBtn) > 24) stopBtn = llList2String(REV_SET, SET_STOPBTN);
    integer n2 = llGetListLength(names);
    list buttons = [];
    integer pages = 1;
    string txt = "";
    if (n2 <= 10)
    {
        gRDialogPage = 0;
        buttons = names + [stopBtn];
    }
    else
    {
        pages = (n2 + 8) / 9;    // 9 names + Stop + nav = 12 buttons
        if (gRDialogPage < 0) gRDialogPage = 0;
        if (gRDialogPage >= pages) gRDialogPage = pages - 1;
        integer first = gRDialogPage * 9;
        integer last = first + 8;
        if (last >= n2) last = n2 - 1;
        for (i = first; i <= last; i++)
            buttons += [llList2String(names, i)];
        buttons += [stopBtn, "Next >", "< Prev"];
    }
    txt = llGetObjectName() + "\n\n" + llList2String(T, SET_PICK) +
        "\n" + llList2String(T, SET_FOOTER);
    if (pages > 1)
        txt += "\nPage " + (string)(gRDialogPage + 1) + " of " + (string)pages;
    // the viewer truncates dialog text at 512 bytes: an
    // over-long translation falls back to the English prompt
    if (utf8Bytes(txt) > 500)
    {
        txt = llGetObjectName() + "\n\n" + llList2String(REV_SET, SET_PICK) +
            "\n" + llList2String(REV_SET, SET_FOOTER);
        if (pages > 1)
            txt += "\nPage " + (string)(gRDialogPage + 1) + " of " + (string)pages;
    }
    if (gRDialogHandle) llListenRemove(gRDialogHandle);
    gRDialogHandle = llListen(RDIALOG_CH, "", id, "");
    gRDialogAv = id;
    gRDialogExpire = llGetUnixTime() + 120;
    llDialog(id, txt, buttons, RDIALOG_CH);
}

handleRDialog(key id, string msg)
{
    // Stop may arrive localized or as the English label (an
    // over-long translation never left the ground)
    if (msg == "Stop" ||
        msg == llList2String(trAll(gRDialogLang), SET_STOPBTN))
    {
        closeRDialog();
        unenroll(id);
        return;
    }
    if (msg == "Next >")
    {
        gRDialogPage++;
        openRDialog(id);
        return;
    }
    if (msg == "< Prev")
    {
        gRDialogPage--;
        openRDialog(id);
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
    openRDialog(id);
}

// ---------- batch pipeline ----------

// Flushes the head language of the queue into one batched
// request: one request per language per timer tick (~1s
// window). Lines that would push the batch over the raw-char
// cap stay queued for the next tick, so the escaped body
// always stays under the transport limit (256 x 6 bytes).
flushDue()
{
    if (llGetListLength(gQLang) == 0) return;
    if (llGetListLength(gReq) >= MAX_INFLIGHT) return;
    if (!gOn || gCoreLimited || gOwnLimited) return;
    string lang = llList2String(gQLang, 0);
    string qj = "";
    string meta = "";
    integer total = 0;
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
        if (l == lang && total + llStringLength(tx) <= BATCH_CHARS)
        {
            if (qj != "")
            {
                qj += ",";
                meta += ",";
            }
            qj += "\"" + jsonEsc(tx) + "\"";
            meta += "[\"" + jsonEsc(llList2String(gQName, i)) + "\",\"" +
                jsonEsc(tx) + "\",\"" + (string)llList2Key(gQSpk, i) + "\"]";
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
    if (DEBUG) llOwnerSay("[reverse debug] api: " + maskedBody(body));
    key req = llHTTPRequest(gServer,
        [P_METHOD, "POST",
         P_MIME, "application/json",
         P_BODYMAX, 16384], body);
    if (req == NULL_KEY)
    {
        if (DEBUG) llOwnerSay("[reverse debug] request throttled by region");
        return;
    }
    gReq += [req];
    gReqLang += [lang];
    gReqMeta += [meta];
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
    list iw = llParseString2List(llToLower(orig), SEPS, []);
    integer iw_n = llGetListLength(iw);
    if (iw_n > 1)
    {
        list ow = llParseString2List(llToLower(txt), SEPS, []);
        integer hits = 0;
        integer k;
        for (k = 0; k < iw_n; k++)
        {
            if (llListFindList(ow, [llList2String(iw, k)]) >= 0) hits++;
        }
        if (hits * 2 > iw_n) return;
    }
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
    string meta = llList2String(gReqMeta, idx);
    gReq = llDeleteSubList(gReq, idx, idx);
    gReqLang = llDeleteSubList(gReqLang, idx, idx);
    gReqMeta = llDeleteSubList(gReqMeta, idx, idx);
    if (status == 429)
    {
        if (!gOwnLimited)
        {
            gOwnLimited = TRUE;
            gLimitAt = llGetUnixTime();
            if (DEBUG) llOwnerSay("[reverse debug] rate limited, latching");
            notifyIdx(SET_N_RLMIN);
        }
        return;
    }
    if (status != 200)
    {
        if (DEBUG) llOwnerSay("[reverse debug] server error " + (string)status);
        return;
    }
    // {"translatedText":["...", ...]}: element order matches
    // the request's q array, and meta carries the speaker name,
    // original text and speaker key per element
    integer i = 0;
    integer go = TRUE;
    while (go)
    {
        string txt = llJsonGetValue(body, ["translatedText", i]);
        string nm = llJsonGetValue(meta, [i, 0]);
        string orig = llJsonGetValue(meta, [i, 1]);
        string spk = llJsonGetValue(meta, [i, 2]);
        if (txt == JSON_INVALID || nm == JSON_INVALID || orig == JSON_INVALID)
            go = FALSE;
        else
        {
            deliverElement(lang, nm, orig, spk, txt);
            i++;
        }
    }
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
        gOwner = llGetOwner();
        HINTS_ALL = HINT_ES + HINT_FR + HINT_DE + HINT_IT +
            HINT_PT + HINT_NL + HINT_PL;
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
            // the UI's visitor dialog handed over a toucher
            if (gChatHandle) openRDialog(id);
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
                notifyIdx(llList2Integer([SET_N_PAUSE, SET_N_RESUME], gOn));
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
                notifyIdx(llList2Integer([SET_N_RLC, SET_N_RLHIT], gCoreLimited));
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
            notifyIdx(SET_N_BACK);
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
        if (gCLetters < 3) return;        // ":O", "xD", lone letters, pure emoji
        if (!gCVowels) return;            // emote noise: pffft, brrr, thx
        list words = llParseString2List(low, SEPS, []);
        integer n = llGetListLength(words);
        if (n < 1) return;
        if (vocalOrElong(words, n)) return;
        if (onlyInterjections(words, n)) return;
        scanWords(words, n);
        // speaker activity bookkeeping
        integer si = llListFindList(gLKey, [id]);
        if (si >= 0)
            gLLast = llListReplaceList(gLLast, [llGetUnixTime()], si, si);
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
            if (selectFor(l, words, n) && llGetListLength(gQLang) < 40)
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
        // visitor-text translation response: only a complete,
        // well-formed array is cached, so a partial or garbled
        // translation can never misalign the strings; English
        // simply stays in force on any failure
        if (id == gI18nReq)
        {
            string code = gI18nLang;
            gI18nReq = NULL_KEY;
            gI18nLang = "";
            if (status != 200) return;
            list parts = [VERSION];
            integer i = 0;
            integer go = TRUE;
            while (go)
            {
                string txt = llJsonGetValue(body, ["translatedText", i]);
                if (txt == JSON_INVALID || txt == JSON_NULL || txt == "")
                    go = FALSE;
                else
                {
                    parts += txt;
                    i++;
                }
            }
            if (llGetListLength(parts) == llGetListLength(REV_SET) + 1)
                llLinksetDataWriteProtected(STORE_I18N + code,
                    llDumpList2String(parts, "\n"), STORE_PASS);
            return;
        }
        handleResponse(id, status, body);
    }
}
