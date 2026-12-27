// ============================================================
// Opossum Labs - Local Chat Translator (translation core)
// Version: 1.0.3. The same version is shown at runtime
// in the touch menu and the startup message; compare it with
// the repository before updating a deployed copy.
//
// Open source, MPL-2.0 (see LICENSE in the repository).
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
// The script is MPL-2.0 and must remain full permission and
// source-visible if you redistribute it.
//
// Translation core of the two-script product: this script
// listens to nearby residents' channel-0 chat, runs the
// zero-request heuristics, talks to the LibreTranslate server
// and posts the translations. The touch menus, the first-setup
// wizard, the resident opt-out dialogs, limits management and
// the repository update check live in the companion
// chat-translator-ui.lsl script in the same prim. The optional
// third script, chat-translator-reverse.lsl, delivers the
// room's chat to enrolled residents in their own language; it
// shares this core's API budget and pauses and resumes with
// the rate-limit latch this core broadcasts as LM_RLIMIT.
// Configuration is shared through password-protected linkset
// data (TRKEY.*), and the UI tells this core to reload after
// any change. The product was split in two because the single
// script no longer fit the runtime memory budget (repeated
// Stack-Heap Collisions in the field).
//
// - Listens to channel 0 (local chat) only, avatars only.
//   Your own chat is never translated.
// - Layer-1 heuristics skip lines that are plainly English or
//   contain no text, so server requests are only spent on
//   lines that might need translating.
// - Server-side detection is the final arbiter: if a line
//   turns out to already be in the target language, the result
//   is dropped instead of displayed.
// - Floating text reports problems (no response, server error,
//   rejected key, rate limit, needs setup) and replaces the
//   touch hint while a problem lasts; a healthy box shows the
//   hint ("Touch for translation options", plus the same line
//   in nearby speakers' shared languages).
// ============================================================

string VERSION  = "1.0.3";    // stable release

// Link message numbers shared with the other scripts,
// namespaced into the product's channel range so unrelated
// scripts in the linkset can ignore them. The UI and reverse
// scripts send; this core receives.
integer LM_RELOAD  = 731850;  // re-read stored configuration
integer LM_ONOFF   = 731851;  // "1" = translating, "0" = paused
integer LM_DEBUG   = 731852;  // "1"/"0"
integer LM_TEST    = 731853;  // string = line to run through the pipeline
integer LM_TESTKEY = 731854;  // run the server/key test request
integer LM_RLIMIT  = 731855;  // rate-limit latch broadcast: "1" set, "0" clear
integer LM_RSTATUS = 731857;  // reverse listener health: str = problem, "" = healthy

// Translations whose detected-language confidence is below
// this (percent) are dropped on the public channel. Post-fix
// field data: real foreign lines roll 90-100; wrong-language
// guesses on languages the server does not model (Creole read
// as Tagalog 57, French 43) roll 43-57; garbage rolls 11-29.
// So 60 splits the classes with margin on both sides. Tune
// with the confidence numbers the debug narration prints.
integer MIN_CONF = 60;

// Confidence bar for very short lines (one or two words).
// CLD2 is confidently wrong on short strings: a field name
// call ("nini razzy") read as Polish over the 60 bar and the
// box posted a garbage translation; "oki" once read pl 100.
// Short lines must be nearly certain before they post
// publicly; real short words ("pobrecito", "danke") roll
// 90-100 and still clear it.
integer SHORT_CONF = 90;

// llHTTPRequest parameter ids, defined explicitly so the script
// compiles even where the built-in constants are missing.
// The API key travels in the JSON body ("api_key" field), the
// method LibreTranslate's own web UI uses, so no custom
// Authorization header is needed.
integer P_METHOD    = 0;
integer P_MIME      = 1;
integer P_BODYMAX   = 2;

// Linkset-data storage slots, written by the UI script and
// read by both. Readable only with this password. Ownership
// transfer wipes them (the UI script does the wiping).
string STORE_KEY  = "TRKEY.api_key";
string STORE_URL  = "TRKEY.api_url";
string STORE_DONE = "TRKEY.setup_done";
string STORE_PACE = "TRKEY.pace";
string STORE_QUEUE = "TRKEY.queue";
string STORE_TARGET = "TRKEY.target";
string STORE_LANGS = "TRKEY.langs";  // server language list this core fetches
string STORE_REV   = "TRKEY.rev";    // reverse listener's "active" flag
string OPT_PREFIX = "TRKEY.opt.";    // per-resident opt-out entries
string STORE_PASS = "ol-tr-v1";

// ---------- state ----------
key     gOwner;
string  gKey = "";           // LibreTranslate API key, "" = keyless
string  gServer = "";        // translate endpoint URL, "" = not set
string  gTarget = "en";      // ISO code of the output language
integer gOn = TRUE;
integer DEBUG = FALSE;
integer gPace = 2;            // seconds between requests, ~30/min
integer gQueue = 3;           // max in-flight requests
key     gTestReq = NULL_KEY;
integer gLastSend = 0;       // unix time of last outgoing request
integer gRateLimited = FALSE; // latch so the public rate-limit notice is said once
string  gStatus = "";        // floating text currently shown, "" = none
string  gCoreErr = "";       // own last HTTP problem, "" = healthy
vector  gCoreCol = <1.0, 0.15, 0.15>;  // its display color
string  gRevErr = "";        // reverse listener's reported problem, "" = healthy
list    gHintLangs = [];     // distinct nearby viewer languages with a hint line (max 2)
list    gSpkKey = [];        // per-speaker viewer-language cache (bounded)
list    gSpkLang = [];
integer SPK_CACHE = 12;
float   HINT_SWEEP = 30.0;   // seconds between passive hint-language sweeps
list    gReq = [];           // in-flight HTTP request ids
list    gWho = [];           // speaker name per in-flight request
list    gMsg = [];           // original text per in-flight request
list    gFlags = [];         // packed per-request flags (F_RETRY/F_TEST)
list    gSrc = [];            // speaker's shared viewer language per request
integer F_RETRY = 2;         // already rerolled once
integer F_TEST  = 4;         // test mode
list    gLangs = [];          // codes the server actually supports
key     gLangReq = NULL_KEY;  // in-flight /languages discovery request
string  gLangServer = "";     // server whose language request is in flight or answered
integer gHintSensorStarted = FALSE;  // passive hint sweep lifecycle guard

// One hit from this list means "already English" when the
// target language is English. Single most common words only.
string ENGLISH_MARKERS = " the a an i you your it its is are was were am been this that these those what when where who how why have has had do does did dont cant wont should would could not no me my mine our ours we us they them he she his her hers there here with for from about just like love want know think get got go going goes come came back now then than so very really oh hey hi ok okay yeah and but or if at in on of to by as up out down over under again please thanks thank sorry hello bye lol brb afk okie lul lulz lel lawl";

// Universal reply and courtesy words ("si", "oui", "gracias"):
// always sent to the server even though lone words face the
// short-line confidence bar, because courtesies carry real
// translation value. Pad with spaces and match whole-word,
// like ENGLISH_MARKERS.
string REPLY_WORDS = " si ja da oui hai nein nyet hola adios ciao danke gracias merci bitte salut grazie prego";

// Laughter and other vocalizations. They carry no translation
// value in any language the server supports, and the detector
// confidently misreads them ("hihi Rachels!" as German "hi
// Hi"), so they are skipped whole, matching whole words only.
string VOCALS = " haha hihi hehe hoho muahaha mwahaha";

// Words that are not English but are very common in languages
// the server supports (Scandinavian, German, Dutch, and
// plain-ASCII Spanish/French/Italian). One hit on a multi-word
// line overrides the English-marker skip: the line is probably
// not English, so the server should judge it. Words that are
// also English ("hat", "die", "men", "son", "for", "at") are
// deliberately left out.
string FOREIGN_HINTS = " que el la un una es por para pero muy como esto je tu il elle nous pas est avec mais che di sono molto bene ist nicht ich und der das ein eine mit wie auch noch dann sehr wenn og jeg det som med til ikke kan vil eller hva wat niet een maar dat wat";

// Word-split separators shared by the heuristic and the echo
// check: one definition instead of three identical copies.
list SEPS = [" ", ",", ".", "!", "?", ";", ":", "'", "\"", "-", "(", ")", "*"];

list CODES = ["en","es","fr","de","pt","it","ja","ru","nl","pl"];

// ---------- server languages ----------

// Every CODES call site goes through here: the server's own
// /languages list when it is known, the hardcoded fallback
// otherwise. Build it with buildLangs() (loadConfig and the
// discovery response do); do not parse the stored string per
// chat line.
list serverLangs()
{
    if (llGetListLength(gLangs) == 0) return CODES;
    return gLangs;
}

// Re-reads TRKEY.langs ("code|Name,code|Name,...") into gLangs.
// Written by this core from the server's /languages response;
// empty or unparseable keeps the hardcoded CODES fallback.
buildLangs()
{
    gLangs = [];
    string s = llLinksetDataReadProtected(STORE_LANGS, STORE_PASS);
    if (s == "") return;
    list pairs = llParseString2List(s, [","], []);
    integer n = llGetListLength(pairs);
    list out = [];
    integer i;
    for (i = 0; i < n; i++)
    {
        string c = llList2String(llParseString2List(llList2String(pairs, i), ["|"], []), 0);
        if (c != "") out += [c];
    }
    if (llGetListLength(out) > 0) gLangs = out;
}

// Asks the server which languages it has loaded. GET, no API
// key: LibreTranslate's /languages endpoint is keyless and
// rate-limit-exempt, so nothing secret travels and the request
// never counts against the key's budget. The result is parsed
// in handleResponse and stored under TRKEY.langs; on any
// failure the existing language list quietly stays in force.
fetchLanguages()
{
    if (gServer == "" || gLangReq != NULL_KEY) return;
    integer cut = llStringLength(gServer) - 10;   // strip "/translate"
    gLangReq = llHTTPRequest(llGetSubString(gServer, 0, cut - 1) + "/languages",
        [P_METHOD, "GET", P_MIME, "application/json", P_BODYMAX, 16384], "");
}

// ---------- helpers ----------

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

// JSON string escaper. Every character outside printable ASCII
// is sent as a \\uXXXX escape so the request body is pure ASCII
// on the wire: field testing showed llHTTPRequest mangles
// non-ASCII body text (accented input arrived corrupted and
// the model translated garbage), while the server decodes JSON
// escapes itself, so nothing non-ASCII ever crosses the
// transport. Worst case stays under the 2048-byte body cap:
// 254 chars x 6 bytes = 1524.
string jsonEsc(string s)
{
    string out = "";
    integer len = llStringLength(s);
    integer i;
    for (i = 0; i < len; i++)
    {
        integer c = llOrd(s, i);
        if (c == 0x5C) out += "\\\\";           // backslash
        else if (c == 0x22) out += "\\\"";      // quote
        else if (c == 0x0A) out += "\\n";
        else if (c == 0x0D) out += "\\r";
        else if (c == 0x09) out += "\\t";
        else if (c < 0x20 || c > 0x7E) out += "\\u" + hex4(c);
        else out += llGetSubString(s, i, i);
    }
    return out;
}

// The response path re-encodes UTF-8 bytes as Latin-1: "naïve"
// arrives as "naÃ¯ve" and an en dash (E2 80 93) arrives as "â"
// plus two invisible control chars. This rebuilds any valid
// multibyte sequence (2-4 byte UTF-8 shapes) back into real
// characters, including surrogate pairs for astral output like
// emoji. It only fires on a lead byte followed by continuation
// bytes (0x80-0xBF), which clean text almost never contains.
string repairMojibake(string s)
{
    integer len = llStringLength(s);
    integer i;
    integer hi = -1;                          // first high char
    for (i = 0; i < len && hi < 0; i++)
    {
        if (llOrd(s, i) >= 0x80) hi = i;      // needs repair
    }
    if (hi < 0) return s;                     // pure ASCII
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

// Layer 1: decide, with zero requests, whether a line is worth
// sending to the server at all. Returns 0 = skip, 1 = send.
// Lone words are sent too (0.10.1): they post publicly only
// when the server is confident in the language and the result
// passes the junk filters, so "pobrecito" reaches the room
// while misdetected names and nonsense still drop silently.
integer needsTranslation(string msg, key id)
{
    msg = llStringTrim(llToLower(msg), STRING_TRIM);
    // Skip the whole line for :// or www.; translation can corrupt URL punctuation.
    if (llSubStringIndex(msg, "://") >= 0 ||
        llSubStringIndex(msg, "www.") >= 0) return 0;
    integer len = llStringLength(msg);
    // universal replies post publicly even though they are lone
    // (and often two-letter) words
    if (llSubStringIndex(REPLY_WORDS, " " + msg + " ") >= 0) return 1;
    if (len < 2) return 0;
    if (len > 254)
    {
        msg = llGetSubString(msg, 0, 253);
        len = 254;
    }

    integer i;
    integer letters = 0;
    integer foreign = FALSE;
    integer vowels = FALSE;
    for (i = 0; i < len; i++)
    {
        integer c = llOrd(msg, i);
        if (c > 127)
        {
            // letter-like non-ASCII counts as foreign; symbols,
            // punctuation, hearts, emoji and surrogate pairs do not
            if (c < 0x2000 || c > 0x2BFF)
            {
                if (c < 0xD800 || c > 0xDFFF)
                {
                    if (c < 0xFE00 || c > 0xFEFF) foreign = TRUE;
                }
            }
        }
        else if (c >= 97 && c <= 122)
        {
            letters++;
            if (llSubStringIndex("aeiouy", llGetSubString(msg, i, i)) >= 0)
                vowels = TRUE;
        }
    }
    // ":O", "xD", lone letters, pure emoji. The letter and vowel
    // minimums are ASCII junk tests: letter-like non-ASCII (Cyrillic,
    // CJK, accented) sets foreign, and a foreign-script line is never
    // junk, so the minimums stand down when foreign is set (a pure
    // Cyrillic sentence has zero ASCII letters but is real text).
    if (letters < 3 && !foreign) return 0;
    if (!vowels && !foreign) return 0;  // ASCII emote noise: pffft, brrr

    list words = llParseString2List(msg, SEPS, []);
    integer n = llGetListLength(words);
    // Vocalizations and elongations are noise in every language
    // and must skip BEFORE the foreign shortcut below. 0.10.4
    // field log: "¿Hoooola!" sailed past this gate (the scan
    // used to live after the shortcut) and burned a request the
    // server then dropped with no language signal.
    if (n < 3)
    {
        integer vw;                      // vocalization or elongation scan
        for (vw = 0; vw < n; vw++)
        {
            string w = llList2String(words, vw);
            if (llStringLength(w) > 0 &&
                llSubStringIndex(" " + VOCALS + " ", " " + w + " ") >= 0)
                return 0;
            // three or more identical letters in a row is
            // an elongation; no real word in a supported
            // language contains one
            integer wl = llStringLength(w);
            integer run = 1;
            integer ci;
            for (ci = 1; ci < wl; ci++)
            {
                if (llGetSubString(w, ci, ci) ==
                    llGetSubString(w, ci - 1, ci - 1))
                {
                    run++;
                    if (run >= 3) return 0;
                }
                else run = 1;
            }
        }
    }
    if (foreign) return 1;            // accents, CJK, Cyrillic: never English
    // Plain ASCII with an English target: skip obvious English.
    // Two unambiguous marker hits are required, and the words
    // English shares with Dutch/German ("is was in of") do not
    // count toward them: those appear in real Dutch and German
    // lines, and counting them was killing those lines. True
    // English chat carries several unambiguous markers at once;
    // weak lines go to the server, which drops real English
    // with high confidence.
    if (gTarget == "en")
    {
        // lone English marker words ("lol", "ok", "what") carry
        // no translation value: they always detect as English
        // and drop, after wasting a request slot. Skipping them
        // up front also keeps busy-room pacing from spending
        // its budget on them instead of real foreign lines.
        if (n == 1 &&
            llSubStringIndex(" " + ENGLISH_MARKERS + " ",
                " " + llList2String(words, 0) + " ") >= 0)
            return 0;
        // Short plain-ASCII lines (one or two words) default to
        // skip: field data shows the detector is confidently
        // wrong exactly here ("nini razzy" as Polish "common",
        // "okie" as Polish "eyes", "lul" as Dutch "dick").
        // Vocalizations and elongations were already skipped
        // above, before the foreign shortcut, in every target
        // language. A known reply word, a foreign hint or a
        // non-English shared viewer language are the only
        // things that let a hintless short line through.
        if (n < 3 && !foreign)
        {
            integer allow = FALSE;
            integer aw;
            for (aw = 0; aw < n && !allow; aw++)
            {
                string w = llList2String(words, aw);
                if (llStringLength(w) > 0 &&
                    (llSubStringIndex(" " + REPLY_WORDS + " ",
                        " " + w + " ") >= 0 ||
                     llSubStringIndex(" " + FOREIGN_HINTS + " ",
                        " " + w + " ") >= 0))
                    allow = TRUE;
            }
            if (!allow)
            {
                // the speaker's shared viewer language is the
                // backup signal: empty or unrecognized returns
                // mean no information, and "en"/"en-us" count
                // as English, never as an allow
                string vl = llGetAgentLanguage(id);
                if (vl != "" && llGetSubString(vl, 0, 1) != "en" &&
                    llListFindList(serverLangs(), [vl]) >= 0)
                    allow = TRUE;
            }
            if (!allow) return 0;
        }
        // foreign hints: a word that is common in another
        // supported language and never English means the line
        // is probably not English. Stand the marker skip down
        // and let the server decide. This rescues the marker
        // overlap with Dutch, German, Scandinavian, and
        // plain-ASCII Romance lines ("no me gusta" class).
        integer hint = FALSE;
        for (i = 0; i < n && !hint; i++)
        {
            string w = llList2String(words, i);
            if (llStringLength(w) > 0 &&
                llSubStringIndex(" " + FOREIGN_HINTS + " ", " " + w + " ") >= 0)
                hint = TRUE;
        }
        if (hint && n > 1) return 1;
        integer hits = 0;
        for (i = 0; i < n && hits < 2; i++)
        {
            string w = llList2String(words, i);
            if (llStringLength(w) > 0 &&
                llSubStringIndex(" " + ENGLISH_MARKERS + " ", " " + w + " ") >= 0)
            {
                if (llSubStringIndex(" is was in of ", " " + w + " ") < 0)
                    hits++;
            }
        }
        if (hits >= 2) return 0;
    }
    return 1;
}

// ---------- status ----------

// Touch-hint translations, hardcoded (not machine-translated:
// a sign should be right). One line per detected nearby viewer
// language, English first. Flat strided list, codes at even
// indexes.
list HINTS = [
    "es", "Toca para opciones de traducción",
    "fr", "Touchez pour les options de traduction",
    "de", "Tippen für Übersetzungsoptionen",
    "pt", "Toque para opções de tradução",
    "it", "Tocca per le opzioni di traduzione",
    "ru", "Коснитесь, чтобы выбрать перевод",
    "nl", "Tik voor vertaalopties",
    "pl", "Dotknij, aby wybrać tłumaczenie",
    "ja", "タッチして翻訳設定を開く"
];

string hintText(string code)
{
    integer i = llListFindList(HINTS, [code]);
    if (i < 0) return "";
    return llList2String(HINTS, i + 1);
}

// Floating text. A healthy box shows the touch hint
// ("Touch for translation options", plus one translated line
// per nearby viewer language the listen has seen); a problem
// (server unreachable, key rejected, rate limited, reverse
// listener down) replaces the hint until the next success. The
// hint invites exactly what a working box can deliver, so it
// never shows while something is wrong. llSetText is a prim
// property that survives script resets, so state_entry renders
// fresh text explicitly.
showStatus(string msg, vector color)
{
    if (msg == gStatus) return;      // avoid redundant updates
    gStatus = msg;
    llSetText(msg, color, 1.0);
}

// Builds the line for the current state: an error wins over the
// hint; a healthy box shows the hint plus up to two translated
// lines. White at 0.85 stays calmer than the full-alpha error
// text but reads over mid-tone ground textures (0.55 washed
// out against gravel in the field). One call colors the whole
// text at once.
renderStatus()
{
    if (gCoreErr != "")
    {
        showStatus(gCoreErr, gCoreCol);
        return;
    }
    if (gRevErr != "")
    {
        showStatus("Reverse: " + gRevErr, <1.0, 0.4, 0.0>);
        return;
    }
    string t = "Touch for translation options";
    integer n = llGetListLength(gHintLangs);
    integer i;
    for (i = 0; i < n; i++)
    {
        t += "\n" + hintText(llList2String(gHintLangs, i));
    }
    if (t == gStatus) return;
    gStatus = t;
    llSetText(t, <1.0, 1.0, 1.0>, 0.85);
}

// One place that maps an HTTP status to the floating line:
// 200 restores the hint, anything else replaces it with the
// matching problem. 499 is the viewer's own timeout, i.e. the
// server never answered at all.
flagStatus(integer status)
{
    if (status == 200)
    {
        gCoreErr = "";
        renderStatus();
        return;
    }
    if (status == 429)
    {
        gCoreErr = "Rate limited";
        gCoreCol = <1.0, 0.4, 0.0>;
    }
    else if (status == 401 || status == 403)
    {
        gCoreErr = "API key rejected";
        gCoreCol = <1.0, 0.15, 0.15>;
    }
    else if (status == 499 || status == 0)
    {
        gCoreErr = "No response";
        gCoreCol = <1.0, 0.15, 0.15>;
    }
    else
    {
        gCoreErr = "Server error " + (string)status;
        gCoreCol = <1.0, 0.15, 0.15>;
    }
    renderStatus();
}

// A raw viewer-language answer as a 2-letter code, "" when it
// earns no hint line: unreadable, English, unsupported by the
// hint list, or unsupported by the server.
string qualify(string v)
{
    if (v == "" || v == "none") return "";
    v = llGetSubString(v, 0, 1);
    if (v == "en") return "";                // "en-us" too
    if (hintText(v) == "") return "";        // no line for it
    if (llListFindList(serverLangs(), [v]) < 0) return "";
    return v;
}

// Resolves a resident's viewer language through the bounded
// per-resident cache and returns the qualified code ("" = no
// hint line). Arrivals are noticed by the passive sensor sweep
// and speakers by the channel-0 listen (both 20m, like chat).
// An unreadable language (fresh login, or not shared with
// objects) is cached as "none" and re-asked on later sightings
// instead of being permanent.
string spkLang(key id)
{
    integer i = llListFindList(gSpkKey, [id]);
    string vl;
    if (i >= 0)
    {
        vl = llList2String(gSpkLang, i);
        if (vl != "none") return qualify(vl);
        vl = llGetAgentLanguage(id);
        if (vl == "") return "";             // still unreadable
        if (DEBUG) llOwnerSay("[debug] hint lang " +
            llGetDisplayName(id) + ": " + vl);
        gSpkLang = llListReplaceList(gSpkLang, [vl], i, i);
    }
    else
    {
        vl = llGetAgentLanguage(id);
        if (vl == "") vl = "none";
        if (DEBUG) llOwnerSay("[debug] hint lang " +
            llGetDisplayName(id) + ": " + vl);
        gSpkKey += [id];
        gSpkLang += [vl];
        if (llGetListLength(gSpkKey) > SPK_CACHE)
        {
            gSpkKey = llDeleteSubList(gSpkKey, 0, 0);
            gSpkLang = llDeleteSubList(gSpkLang, 0, 0);
        }
    }
    return qualify(vl);
}

// Adds a language to the hint if it is new and there is room.
addHintLang(string vl)
{
    if (vl == "") return;
    if (llListFindList(gHintLangs, [vl]) >= 0) return;
    if (llGetListLength(gHintLangs) >= 2) return;  // keep it short
    gHintLangs += [vl];
    renderStatus();
}

// ---------- configuration ----------

// TRUE when the object is deeded to a group: the owner key is
// then the group's, so owner-only UI cannot work. llGetOwner()
// is documented to return the group's key when deeded; the
// OBJECT_OWNER entry of llGetObjectDetails does not reliably
// match OBJECT_GROUP on deeded objects (field-verified 0.10.5:
// a deeded box sailed past this guard), so the comparison goes
// through llGetOwner() instead.
integer groupOwned()
{
    return llGetOwner() == llList2Key(llGetObjectDetails(llGetKey(), [OBJECT_GROUP]), 0);
}

// Resident opt-out check: one protected linkset-data key per
// resident, off the script heap (the heap is the scarce
// resource in LSL); checked before any other filtering, so
// opted-out text never leaves the region. The UI script writes
// the entries; this core only reads them.
integer optedOut(key id)
{
    return llLinksetDataReadProtected(OPT_PREFIX + (string)id, STORE_PASS) != "";
}

// Re-reads everything the UI script stores. Called at startup
// and again on every LM_RELOAD after the owner changes
// something, so a menu change takes effect without a reset.
loadConfig()
{
    gKey = llLinksetDataReadProtected(STORE_KEY, STORE_PASS);
    gServer = llLinksetDataReadProtected(STORE_URL, STORE_PASS);
    if (llStringLength(gServer) < 10) gServer = "";
    gPace = (integer)llLinksetDataReadProtected(STORE_PACE, STORE_PASS);
    if (gPace < 1) gPace = 2;
    gQueue = (integer)llLinksetDataReadProtected(STORE_QUEUE, STORE_PASS);
    if (gQueue < 1) gQueue = 3;
    gTarget = llLinksetDataReadProtected(STORE_TARGET, STORE_PASS);
    buildLangs();
    if (llListFindList(serverLangs(), [gTarget]) < 0) gTarget = "en";
}

// Starts the configured hint services from normal startup and from
// LM_RELOAD. The UI finishes first-time setup with LM_RELOAD, so this
// must not live only in state_entry. The sensor starts once per script
// lifetime; language discovery runs for a new URL or after a failure.
startConfigured()
{
    string done = llLinksetDataReadProtected(STORE_DONE, STORE_PASS);
    if (done != "1" || gServer == "") return;
    renderStatus();
    if (!gHintSensorStarted)
    {
        // Passive sweep: notice non-English viewers who walk in without
        // speaking. The 16-result cap is fine for a chat audience, and
        // the per-resident cache keeps repeated sweeps cheap.
        llSensorRepeat("", NULL_KEY, AGENT, 20.0, PI, HINT_SWEEP);
        gHintSensorStarted = TRUE;
    }
    if (gLangServer != gServer && gLangReq == NULL_KEY)
    {
        fetchLanguages();
        // A throttled request returns NULL_KEY and leaves the previous
        // marker in place so a later reload can retry.
        if (gLangReq != NULL_KEY) gLangServer = gServer;
    }
}

// ---------- server ----------

// debug view of a request body, with the API key masked out so
// debug logs can be shared without leaking the key
string maskedBody(string body)
{
    if (gKey == "") return body;
    return llDumpList2String(llParseStringKeepNulls(body, [gKey], []), "[key]");
}

testKey()
{
    if (gServer == "") return;
    string body = "{\"q\":\"hello\",\"source\":\"auto\",\"target\":\"" +
        gTarget + "\",\"format\":\"text\"";
    if (gKey != "") body += ",\"api_key\":\"" + gKey + "\"";
    body += "}";
    if (DEBUG) llOwnerSay("[debug] api test: " + maskedBody(body));
    gTestReq = llHTTPRequest(gServer,
        [P_METHOD, "POST",
         P_MIME, "application/json",
         P_BODYMAX, 16384], body);
}

sendTranslation(string name, string msg, integer retry, string slang, integer tst)
{
    integer now = llGetUnixTime();
    // global pacing; a reroll is the second half of the same
    // line, not a new send, so it is exempt
    if (!retry && now - gLastSend < gPace)
    {
        if (DEBUG) llOwnerSay("[debug] pacing skip: " + msg);
        return;
    }
    if (llGetListLength(gReq) >= gQueue)           // queue depth cap
    {
        if (DEBUG) llOwnerSay("[debug] queue skip: " + msg);
        return;
    }
    gLastSend = now;
    if (DEBUG) llOwnerSay("[debug] sending" +
        llList2String(["", " (reroll)"], retry) + ": " + msg);
    // explicit source only on the unsure-detection retry, when
    // the tie-break decided the speaker's language is what the
    // detector missed; first sends always auto-detect
    string source = "auto";
    if (retry && llListFindList(serverLangs(), [slang]) >= 0) source = slang;
    string body = "{\"q\":\"" + jsonEsc(msg) +
        "\",\"source\":\"" + source + "\",\"target\":\"" + gTarget +
        "\",\"format\":\"text\"";
    if (gKey != "") body += ",\"api_key\":\"" + gKey + "\"";
    body += "}";
    if (DEBUG) llOwnerSay("[debug] api: " + maskedBody(body));
    key req = llHTTPRequest(gServer,
        [P_METHOD, "POST",
         P_MIME, "application/json",
         P_BODYMAX, 16384], body);
    if (req == NULL_KEY)                           // sim-side HTTP throttle
    {
        if (DEBUG) llOwnerSay("[debug] request throttled by region: " + msg);
        return;
    }
    gReq += [req];
    gWho += [name];
    gMsg += [msg];
    gFlags += [retry * F_RETRY + tst * F_TEST];
    gSrc += [slang];
}

// Owner test mode: run a line through the pipeline exactly as
// if another resident had said it, but report the outcome to
// the owner only, so testing never speaks in local chat. The
// UI script asks for the line and forwards it via link message.
runTest(string msg)
{
    msg = llStringTrim(msg, STRING_TRIM);
    if (msg == "") return;
    integer v = needsTranslation(msg, NULL_KEY);
    if (v == 0)
    {
        llOwnerSay("[test] heuristic skip: would not send this line.");
        return;
    }
    llOwnerSay("[test] running through the pipeline.");
    sendTranslation("You (test)", msg, FALSE, "", TRUE);
}

handleResponse(key id, integer status, string body)
{
    if (id == gTestReq)
    {
        gTestReq = NULL_KEY;
        flagStatus(status);
        if (status == 200)
        {
            if (gKey == "") llOwnerSay("Server works without a key. Ready.");
            else llOwnerSay("API key works. Ready.");
        }
        else if (status == 401 || status == 403)
        {
            if (gKey == "") llOwnerSay("This server requires an API key. Touch > Set Key.");
            else llOwnerSay("The server rejected that key. Touch > Set Key.");
        }
        else llOwnerSay("Server test failed, HTTP " + (string)status + ". Check the address.");
        return;
    }

    // language discovery response: [{"code":"en","name":...},...]
    if (id == gLangReq)
    {
        gLangReq = NULL_KEY;
        if (gLangServer != gServer)
        {
            // The URL changed while this request was in flight. Discard
            // the stale list and fetch from the current server instead.
            startConfigured();
            return;
        }
        if (status != 200)
        {
            // Keep the existing list and let a later reload retry.
            gLangServer = "";
            return;
        }
        string pairs = "";
        integer done = FALSE;
        integer i;
        for (i = 0; !done; i++)
        {
            string code = llJsonGetValue(body, [i, "code"]);
            if (code == JSON_INVALID || code == JSON_NULL || code == "")
                done = TRUE;
            else
            {
                string nm = llJsonGetValue(body, [i, "name"]);
                if (nm == JSON_INVALID || nm == JSON_NULL || nm == "") nm = code;
                if (pairs != "") pairs += ",";
                pairs += code + "|" + nm;
            }
        }
        if (pairs != "")
        {
            llLinksetDataWriteProtected(STORE_LANGS, pairs, STORE_PASS);
            buildLangs();
            if (DEBUG) llOwnerSay("[debug] server languages: " +
                llDumpList2String(serverLangs(), ","));
        }
        return;
    }

    integer idx = llListFindList(gReq, [id]);
    if (idx < 0) return;
    string name = llList2String(gWho, idx);
    string orig = llList2String(gMsg, idx);
    integer flags = llList2Integer(gFlags, idx);
    integer retry = (flags & F_RETRY) != 0;
    integer tst = (flags & F_TEST) != 0;
    string slang = llList2String(gSrc, idx);
    gReq = llDeleteSubList(gReq, idx, idx);
    gWho = llDeleteSubList(gWho, idx, idx);
    gMsg = llDeleteSubList(gMsg, idx, idx);
    gFlags = llDeleteSubList(gFlags, idx, idx);
    gSrc = llDeleteSubList(gSrc, idx, idx);

    flagStatus(status);
    if (status == 429)
    {
        llOwnerSay("Translator: rate limit hit, some chat skipped.");
        // say it in local chat once too: the limit can last a
        // while, and a room without the owner present should
        // know the box is throttled, not broken
        if (!gRateLimited)
        {
            gRateLimited = TRUE;
            // tell the linkset (the reverse listener shares this
            // API budget) before the public notice
            llMessageLinked(LINK_SET, LM_RLIMIT, "1", "");
            llSay(0, llGetObjectName() + ": server rate limit hit, some chat is not translated right now.");
        }
        return;
    }
    if (status != 200)
    {
        llOwnerSay("Translator: server error " + (string)status + ".");
        return;
    }
    if (gRateLimited)
    {
        gRateLimited = FALSE;
        llMessageLinked(LINK_SET, LM_RLIMIT, "0", "");
        llSay(0, llGetObjectName() + ": rate limit cleared, translating again.");
    }
    string txt = llJsonGetValue(body, ["translatedText"]);
    if (txt == JSON_INVALID || txt == JSON_NULL || txt == "")
    {
        llOwnerSay("Translator: unexpected server response.");
        return;
    }
    string det = llJsonGetValue(body, ["detectedLanguage", "language"]);
    string conf = llJsonGetValue(body, ["detectedLanguage", "confidence"]);
    // a response without a parsable detection carries no language
    // signal: llJsonGetValue returns the JSON_INVALID marker (a
    // non-printing placeholder glyph) when the path is missing, and
    // the field showed the result of trusting such a response: an
    // emote posted publicly with an invalid-language tag, because
    // with no language and no confidence every detection-based drop
    // was bypassed. Treat it like any other no-signal line.
    if (det == JSON_INVALID)
    {
        if (DEBUG || tst) llOwnerSay("[debug] dropped, no language signal: " + orig);
        return;
    }
    // the server reports confidence as a percent (0-100)
    float cf = -1.0;
    if (conf != JSON_INVALID && conf != JSON_NULL && conf != "") cf = (float)conf;
    if (det == gTarget || det == "en")             // already target/English
    {
        // detection is non-deterministic: the same sentence can
        // roll "en (4.0)" once and "es (45)" the next time, so a
        // low-confidence same-language verdict is not a verdict.
        // The speaker's shared viewer language breaks the tie:
        // a known language the detector missed gets one retry
        // with that source forced, anything else rerolls auto.
        if (cf >= 0.0 && cf < MIN_CONF && !retry)
        {
            if (slang != "" && slang != det &&
                llListFindList(serverLangs(), [slang]) >= 0)
            {
                if (DEBUG || tst) llOwnerSay("[debug] unsure (" + det +
                    " " + conf + "), retry src " + slang + ": " + orig);
                sendTranslation(name, orig, TRUE, slang, tst);
                return;
            }
            if (cf > 0.0)
            {
                if (DEBUG || tst) llOwnerSay("[debug] unsure (" + det +
                    " " + conf + "), reroll: " + orig);
                sendTranslation(name, orig, TRUE, "", tst);
                return;
            }
            // confidence 0.0 with no language hint: the server has
            // no signal at all (typically a language it does not
            // have loaded), and a plain reroll does not change
            // that. Drop now instead of spending a second request.
            if (DEBUG || tst) llOwnerSay("[debug] dropped, no language signal: " + orig);
            return;
        }
        if (DEBUG || tst) llOwnerSay("[debug] dropped, " + det + " (" +
            conf + "): " + orig);
        return;
    }
    // the detector is not sure what language this is, and unsure
    // guesses on nonsense produce garbage translations, so
    // low-confidence lines are dropped. Very short lines (one or
    // two words, e.g. a name call like "nini razzy") face a
    // higher bar: short strings are exactly where the detector
    // is confidently wrong, while real short words still clear
    // it. The heuristic layer now denies short hintless lines
    // before they are sent; this bar is the backstop for the
    // short lines that still arrive with a hint, an accent or
    // the speaker's shared viewer language.
    list iw = llParseString2List(llToLower(orig), SEPS, []);
    integer iw_n = llGetListLength(iw);
    integer minconf = MIN_CONF;
    if (iw_n < 3) minconf = SHORT_CONF;
    if (cf >= 0.0 && cf < minconf)
    {
        if (DEBUG || tst) llOwnerSay("[debug] dropped, low conf " + det +
            " (" + conf + "): " + orig);
        return;
    }
    // undo the server's Latin-1 re-encoding of accented text
    txt = repairMojibake(txt);
    // nothing changed: the detector guessed a language for a word
    // it did not actually know ("teehee" etc.), so drop it
    if (llStringTrim(llToLower(txt), STRING_TRIM) ==
        llStringTrim(llToLower(orig), STRING_TRIM))
    {
        if (DEBUG || tst) llOwnerSay("[debug] dropped, no-op: " + orig);
        return;
    }
    // a mostly-echoed "translation" means the model did not
    // know the language: unsupported languages (Haitian Creole
    // read as Tagalog at 57) come back with most words copied.
    // Real translations echo little besides names, so drop lines
    // where more than half the input words appear in the output
    // unchanged.
    list ow = llParseString2List(llToLower(txt), SEPS, []);
    integer hits = 0;
    integer k;
    for (k = 0; k < iw_n; k++)
    {
        if (llListFindList(ow, [llList2String(iw, k)]) >= 0) hits++;
    }
    if (iw_n > 1 && hits * 2 > iw_n)
    {
        if (DEBUG || tst) llOwnerSay("[debug] dropped, untranslatable: " + orig);
        return;
    }
    if (DEBUG || tst) llOwnerSay("[debug] show " + det + " (" + conf + "): " + orig);
    if (tst)
    {
        llOwnerSay("[test] result (would post publicly): [" +
            det + " > " + gTarget + "] " + name + ": " + txt);
        return;
    }
    llSay(0, "[" + det + " > " + gTarget + "] " + name + ": " + txt);
}

// ---------- events ----------

default
{
    state_entry()
    {
        gOwner = llGetOwner();
        // group-deed guard: when deeded, the owner key is the
        // group's, so owner notices would target a non-avatar
        // and vanish. Say so once, show it in floating text and
        // stay inert (no listen is ever registered). Group mode
        // with admin permission lists is on the roadmap.
        if (groupOwned())
        {
            showStatus("Deeded: disabled", <1.0, 0.15, 0.15>);
            llSay(0, llGetObjectName() + ": not functional when deeded to a group. Take it back into personal ownership.");
            return;
        }
        llListen(0, "", NULL_KEY, "");            // channel 0 only
        loadConfig();
        string done = llLinksetDataReadProtected(STORE_DONE, STORE_PASS);
        if (done != "1" || gServer == "")
        {
            // the UI script drives the first-time setup wizard
            showStatus("Needs setup", <1.0, 1.0, 0.0>);
            return;
        }
        startConfigured();  // llSetText survives script resets
        llOwnerSay(llGetObjectName() + " v" + VERSION + " ready. Touch me for options.");
    }

    on_rez(integer param)
    {
        llResetScript();
    }

    changed(integer change)
    {
        if (change & CHANGED_OWNER)
        {
            // never hand the previous owner's server or key to a
            // new owner: wipe the stored config and every
            // per-resident opt-out, then restart (chunked so the
            // key list stays small). The UI script runs the same
            // wipe in its own handler, so the pair stays correct
            // no matter which script's event lands first; both
            // then come back empty and the UI starts its wizard
            // for the new owner.
            llLinksetDataDeleteProtected(STORE_KEY, STORE_PASS);
            llLinksetDataDeleteProtected(STORE_URL, STORE_PASS);
            llLinksetDataDeleteProtected(STORE_DONE, STORE_PASS);
            llLinksetDataDeleteProtected(STORE_PACE, STORE_PASS);
            llLinksetDataDeleteProtected(STORE_QUEUE, STORE_PASS);
            llLinksetDataDeleteProtected(STORE_TARGET, STORE_PASS);
            llLinksetDataDeleteProtected(STORE_LANGS, STORE_PASS);
            llLinksetDataDeleteProtected(STORE_REV, STORE_PASS);
            integer found = TRUE;
            while (found)
            {
                found = FALSE;
                list ks = llLinksetDataListKeys(0, 50);
                integer n = llGetListLength(ks);
                integer i;
                for (i = 0; i < n; i++)
                {
                    string kk = llList2String(ks, i);
                    if (llSubStringIndex(kk, OPT_PREFIX) == 0)
                    {
                        llLinksetDataDeleteProtected(kk, STORE_PASS);
                        found = TRUE;
                    }
                }
            }
            llResetScript();
        }
    }

    link_message(integer from, integer num, string str, key id)
    {
        if (num == LM_RELOAD)
        {
            loadConfig();
            startConfigured();
            return;
        }
        if (num == LM_ONOFF)
        {
            gOn = (str == "1");
            return;
        }
        if (num == LM_DEBUG)
        {
            DEBUG = (str == "1");
            llOwnerSay("Debug narration " + llList2String(["off.", "on."], DEBUG) +
                " Core free memory: " + (string)llGetFreeMemory() + " bytes.");
            return;
        }
        if (num == LM_TEST)
        {
            runTest(str);
            return;
        }
        if (num == LM_TESTKEY)
        {
            testKey();
            return;
        }
        if (num == LM_RSTATUS)
        {
            gRevErr = str;
            renderStatus();
        }
    }

    listen(integer chan, string name, key id, string msg)
    {
        if (id == gOwner) return;                    // own chat never translated
        if (chan != 0) return;                       // pipeline is channel 0
        if (!gOn || gServer == "") return;          // paused or unconfigured
        if (llGetAgentSize(id) == ZERO_VECTOR) return; // objects never
        if (optedOut(id)) return; // opted out, never sent
        addHintLang(spkLang(id)); // hint line for their language, if any
        string speaker = llGetDisplayName(id);
        if (speaker == "" || speaker == "none") speaker = llKey2Name(id);
        if (speaker == "") speaker = "Someone";
        // chat-relay lines carry an English prefix
        // ("[Discord] DarthBunny : hello") that pollutes
        // language detection for the real message. Strip it
        // before deciding and credit the relayed sender.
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
        integer v = needsTranslation(msg, id);
        // the speaker's shared viewer language, if any, rides
        // along to break unsure-detection ties
        if (v > 0) sendTranslation(speaker, msg, FALSE, llGetAgentLanguage(id), FALSE);
        else if (DEBUG) llOwnerSay("[debug] heuristic skip: " + msg);
    }

    sensor(integer num)
    {
        // Rebuild the hint languages from the residents found in
        // this sweep, so a departure drops their line within one
        // sweep. no_sensor handles the empty-area fallback (the
        // sensor reports the closest agents first, so with more
        // than two languages present the two closest set the
        // sign; chat still adds a language instantly between
        // sweeps)
        if (DEBUG) llOwnerSay("[debug] sweep: " + (string)num +
            " agent(s) in range");
        list want = [];
        integer i;
        for (i = 0; i < num; i++)
        {
            string vl = spkLang(llDetectedKey(i));
            if (vl != "" && llListFindList(want, [vl]) < 0)
                want += [vl];
        }
        integer w = llGetListLength(want);
        if (w > 2) w = 2;
        list keep = [];
        for (i = 0; i < w; i++)
        {
            keep += [llList2String(want, i)];
        }
        if (keep == gHintLangs) return;
        if (DEBUG)
        {
            string dl = llDumpList2String(keep, ",");
            if (dl == "") dl = "(english only)";
            llOwnerSay("[debug] hint langs now: " + dl);
        }
        gHintLangs = keep;
        renderStatus();
    }

    no_sensor()
    {
        if (DEBUG) llOwnerSay("[debug] sweep: 0 agent(s) in range");
        if (gHintLangs == []) return;
        if (DEBUG) llOwnerSay("[debug] hint langs now: (english only)");
        gHintLangs = [];
        renderStatus();
    }

    http_response(key id, integer status, list meta, string body)
    {
        handleResponse(id, status, body);
    }
}

