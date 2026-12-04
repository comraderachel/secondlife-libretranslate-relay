// ============================================================
// Opossum Labs - Local Chat Translator
// Version: 0.9.8 (beta). The same version is shown at runtime
// in the touch menu and the startup message; compare it with
// the repository before updating a deployed copy.
//
// Open source, GPL-3.0 (see LICENSE in the repository).
//
// Translates nearby residents' channel-0 chat into your chosen
// language through LibreTranslate. Works with the official
// https://libretranslate.com/ service or your own server.
//
// - First start: paste your translation server URL (the
//   official libretranslate.com, your own server, or any
//   managed LibreTranslate instance), then an API key, or
//   submit the box blank for keyless operation if your
//   server allows it.
// - Server URL and API key are stored in password-protected
//   linkset data (TRKEY.*), surviving script resets and
//   inventory round trips; change them any time via the menu.
//   The storage password ships in this open source script, so
//   change STORE_PASS before deploying this script alongside
//   scripts you do not trust. Transferring the object wipes
//   the stored key.
// - Listens to channel 0 (local chat) only, avatars only.
//   Your own chat is never translated.
// - Layer-1 heuristics skip lines that are plainly English or
//   contain no text, so server requests are only spent on lines
//   that might need translating.
// - Server-side detection is the final arbiter: if a line turns
//   out to already be in the target language, the result is
//   dropped instead of displayed.
// ============================================================

string HELP_CARD = "Translator Help";
string VERSION  = "0.9.8";    // beta until field-verified; 1.0.0 = first stable
string VERSION_URL = "https://raw.githubusercontent.com/comraderachel/secondlife-libretranslate-relay/main/VERSION";

integer BOX_CH  = -731855;   // llTextBox responses
integer MENU_CH = -731856;   // dialog buttons
integer OPT_CH  = -731857;   // resident opt-out dialog

// Narrates every send and every silent drop to the owner while
// TRUE. Toggle from the menu. Defaults off for release use.
integer DEBUG = FALSE;

// Translations whose detected-language confidence is below
// this (percent) are dropped on the public channel. Post-fix
// field data: real foreign lines roll 90-100; wrong-language
// guesses on languages the server does not model (Creole read
// as Tagalog 57, French 43) roll 43-57; garbage rolls 11-29.
// So 60 splits the classes with margin on both sides. Tune
// with the confidence numbers the debug narration prints.
integer MIN_CONF = 60;

// llHTTPRequest parameter ids, defined explicitly so the script
// compiles even where the built-in constants are missing.
// The API key travels in the JSON body ("api_key" field), the
// method LibreTranslate's own web UI uses, so no custom
// Authorization header is needed.
integer P_METHOD    = 0;
integer P_MIME      = 1;
integer P_BODYMAX   = 2;

// Linkset-data storage slots, readable only with this password.
// The default is a placeholder: set your own value before
// deploying this script in a linkset with scripts you do not
// trust. Alone in the linkset, no other script can read the
// data at all. Ownership transfer wipes these slots, and a
// leaked key can be revoked on the server.
string STORE_KEY  = "TRKEY.api_key";
string STORE_URL  = "TRKEY.api_url";
string STORE_DONE = "TRKEY.setup_done";
string STORE_PACE = "TRKEY.pace";
string STORE_QUEUE = "TRKEY.queue";
string OPT_PREFIX = "TRKEY.opt.";    // per-resident opt-out entries
string STORE_PASS = "ol-tr-v1";

// ---------- state ----------

key     gOwner;
string  gKey = "";           // LibreTranslate API key, "" = keyless
string  gServer = "";        // translate endpoint URL, "" = not chosen yet
string  gTarget = "en";      // ISO code of the output language
integer gOn = TRUE;
integer gBoxHandle = 0;
integer gMenuHandle = 0;
integer gOptHandle = 0;
integer gAskMode = 0;         // which question a text box is asking
integer ASK_KEY = 0;
integer ASK_URL = 1;
integer ASK_TEST = 2;
// per-request flag bits packed into gFlags; three parallel flag
// lists cost three list elements per queued line, and the heap
// is the tightest resource in LSL
integer F_PRIV  = 1;         // owner-only display
integer F_RETRY = 2;         // already rerolled once
integer F_TEST  = 4;         // test mode
integer gPace = 2;            // seconds between requests, ~30/min
integer gQueue = 3;           // max in-flight requests
key     gTestReq = NULL_KEY;
key     gVerReq = NULL_KEY;    // in-flight version check
string  gVerNew = "";          // newer version found in the repository
list    gReq = [];           // in-flight HTTP request ids
list    gWho = [];           // speaker name per in-flight request
list    gMsg = [];           // original text per in-flight request
list    gFlags = [];         // packed per-request flags (F_PRIV/F_RETRY/F_TEST)
list    gSrc = [];           // speaker's shared viewer language per request
integer gLastSend = 0;       // unix time of last outgoing request
integer gRateLimited = FALSE; // latch so the public rate-limit notice is said once
string  gStatus = "";        // floating status text currently shown, "" = none

// One hit from this list means "already English" when the
// target language is English. Single most common words only.
string ENGLISH_MARKERS = " the a an i you your it its is are was were am been this that these those what when where who how why have has had do does did dont cant wont should would could not no me my mine our ours we us they them he she his her hers there here with for from about just like love know think get got go going goes come came back now then than so very really oh hey hi ok okay yeah and but or if at in on of to by as up out down over under again please thanks thank sorry hello bye lol brb afk";

// Lone words worth posting publicly even though lone words are
// normally shown to the owner only: the universal replies and
// courtesies ("si", "oui", "gracias"). Pad with spaces and
// match whole-word, like ENGLISH_MARKERS.
string REPLY_WORDS = " si ja da oui hai nein nyet hola adios ciao danke gracias merci bitte salut grazie prego";

// Words that are not English but are very common in languages
// the server supports (Scandinavian, German, Dutch, and
// plain-ASCII Spanish/French/Italian). One hit on a multi-word
// line overrides the English-marker skip: the line is probably
// not English, so the server should judge it. Words that are
// also English ("hat", "die", "men", "son", "for", "at") are
// deliberately left out.
string FOREIGN_HINTS = " que el la un una es por para pero muy como esto je tu il elle nous pas est avec mais che di sono molto bene ist nicht ich und der das ein eine mit wie auch noch dann sehr wenn og jeg det som med til ikke kan vil eller hva wat niet een maar dat wat";

list LANGS = ["English","Spanish","French","German","Portuguese","Italian","Japanese","Russian","Dutch","Polish"];
list CODES = ["en","es","fr","de","pt","it","ja","ru","nl","pl"];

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
// is sent as a \uXXXX escape so the request body is pure ASCII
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

// Accepts LibreTranslate's auto-generated UUID-style key
// (xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx) or a raw hex key.
integer validKey(string k)
{
    string compact = llDumpList2String(llParseString2List(k, ["-"], []), "");
    integer n = llStringLength(compact);
    if (n != 32 && n != 64) return FALSE;
    string hex = "0123456789abcdef";
    integer i;
    for (i = 0; i < n; i++)
    {
        if (llSubStringIndex(hex, llGetSubString(compact, i, i)) < 0) return FALSE;
    }
    return TRUE;
}

// Checks a pasted server URL and normalizes it: the /translate
// endpoint is appended if the user gave a bare host.
string normalizeUrl(string u)
{
    u = llStringTrim(u, STRING_TRIM);
    if (llStringLength(u) < 10) return "";
    if (llGetSubString(u, 0, 7) != "https://" &&
        llGetSubString(u, 0, 6) != "http://") return "";
    if (llGetSubString(u, llStringLength(u) - 1, llStringLength(u) - 1) == "/")
        u = llGetSubString(u, 0, llStringLength(u) - 2);
    if (llGetSubString(u, -10, -1) != "/translate") u += "/translate";
    return u;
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
// sending to the server at all.
// Returns 0 = skip, 1 = show publicly, 2 = show owner-only.
// Lone pure-ASCII words ("treee", "Hjorf") are translated but
// shown to the owner only: field logs show the detector reports
// 100.0 confidence on such nonsense, so no threshold can catch
// it, while single-word content in native script (non-ASCII)
// returns 1 and posts publicly.
integer needsTranslation(string msg)
{
    msg = llStringTrim(llToLower(msg), STRING_TRIM);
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
    if (foreign) return 1;            // accents, CJK, Cyrillic: never English
    if (letters < 3) return 0;        // ":O", "xD", lone letters, pure emoji
    if (!vowels) return 0;            // emote noise: pffft, brrr, thx

    list words = llParseString2List(msg,
        [" ", ",", ".", "!", "?", ";", ":", "'", "\"", "-", "(", ")", "*"], []);
    integer n = llGetListLength(words);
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
    if (n == 1) return 2;             // lone ASCII word: owner-only display
    return 1;
}

// ---------- UI ----------

string keyState()
{
    if (gKey == "") return "none (keyless)";
    return "set";
}

// TRUE when the object is deeded to a group: the owner key is
// then the group's, so owner-only UI cannot work.
integer groupOwned()
{
    list own = llGetObjectDetails(llGetKey(), [OBJECT_OWNER, OBJECT_GROUP]);
    return llList2Key(own, 0) == llList2Key(own, 1);
}

// Floating status line. A healthy box shows no text at all;
// when something is wrong (server unreachable, key rejected,
// rate limited, needs setup) the box says so in floating text,
// so the owner and anyone nearby can see it is not silently
// ignoring chat. The line clears itself on the next successful
// request. llSetText is a prim property that survives script
// resets, so state_entry clears stale text explicitly.
showStatus(string msg, vector color)
{
    if (msg == gStatus) return;      // avoid redundant updates
    gStatus = msg;
    llSetText(msg, color, 1.0);
}

clearStatus()
{
    gStatus = "";
    llSetText("", ZERO_VECTOR, 0.0);
}

// TRUE if version b is newer than version a. Both are plain
// dot-separated numbers (major.minor.patch); missing parts
// count as zero. Text suffixes like "-beta" are ignored.
integer isNewer(string a, string b)
{
    list pa = llParseString2List(a, ["."], []);
    list pb = llParseString2List(b, ["."], []);
    integer i;
    for (i = 0; i < 3; i++)
    {
        integer da = (integer)llList2String(pa, i);
        integer db = (integer)llList2String(pb, i);
        if (db > da) return TRUE;
        if (db < da) return FALSE;
    }
    return FALSE;
}

// Fetches the repository's VERSION file (a raw GitHub fetch,
// not the API, so there are no API rate limits to share with
// every other script in Second Life). The result lands in
// gVerNew and surfaces in the menu and one owner notice.
startVersionCheck()
{
    if (gVerReq != NULL_KEY) return;      // already in flight
    gVerReq = llHTTPRequest(VERSION_URL,
        [HTTP_METHOD, "GET", HTTP_VERBOSE_THROTTLE, FALSE], "");
}

// Shared setup for the owner text-box prompts: one listen on
// the box channel plus the shared entry timeout. Deduplicated
// from three copies to save bytecode heap.
boxListen()
{
    llListenRemove(gBoxHandle);
    gBoxHandle = llListen(BOX_CH, "", gOwner, "");
    llSetTimerEvent(120.0);
}

// Shared setup for owner dialogs on the menu channel.
menuListen()
{
    llListenRemove(gMenuHandle);
    gMenuHandle = llListen(MENU_CH, "", gOwner, "");
}

askKey()
{
    gAskMode = ASK_KEY;
    boxListen();
    llTextBox(gOwner,
        "Paste your LibreTranslate API key, or leave the box blank (or type none) if your server needs no key:",
        BOX_CH);
}

askUrl()
{
    gAskMode = ASK_URL;
    boxListen();
    llTextBox(gOwner,
        "Enter your LibreTranslate server URL, e.g. https://libretranslate.com/translate or https://example.com:5000 (/translate is added for you)",
        BOX_CH);
}

saveServer(string url)
{
    gServer = url;
    llLinksetDataWriteProtected(STORE_URL, gServer, STORE_PASS);
    llOwnerSay("Server set to " + gServer);
    llOwnerSay("Now the API key. Submit it blank if your server needs none.");
    askKey();
}

askTest()
{
    gAskMode = ASK_TEST;
    boxListen();
    llTextBox(gOwner,
        "Enter a line to test. It runs through the translator exactly as if a resident had said it; the outcome is reported to you only:",
        BOX_CH);
}

// Resident opt-out: anyone except the owner can touch the box
// and stop their own chat from being translated. One protected
// linkset-data key per resident, off the script heap (the heap
// is the scarce resource in LSL); checked before any other
// filtering, so opted-out text never leaves the region.
integer optedOut(key id)
{
    return llLinksetDataReadProtected(OPT_PREFIX + (string)id, STORE_PASS) != "";
}

askOptOut(key id)
{
    string stateTxt = "Your nearby local chat is translated by this device when it is not in the target language.";
    if (optedOut(id))
        stateTxt = "You are opted out: your chat is not translated and is never sent to the translation server.";
    llListenRemove(gOptHandle);
    gOptHandle = llListen(OPT_CH, "", id, "");
    llDialog(id,
        "Opossum Labs Chat Translator\n\n" + stateTxt + "\n\nWhat would you like to do?",
        ["Stop Translating Me", "Translate Me", "Never Mind"], OPT_CH);
    llSetTimerEvent(120.0);
}

handleOptOut(key id, string msg)
{
    if (msg == "Stop Translating Me")
    {
        if (!optedOut(id))
            llLinksetDataWriteProtected(OPT_PREFIX + (string)id, "1", STORE_PASS);
        if (optedOut(id))
            llInstantMessage(id, "Opted out. This device will not translate your chat or send it to the translation server.");
        else
            llInstantMessage(id, "The device's storage is full; ask the owner to make room.");
    }
    else if (msg == "Translate Me")
    {
        llLinksetDataDeleteProtected(OPT_PREFIX + (string)id, STORE_PASS);
        llInstantMessage(id, "Opted back in. Your chat can be translated again when needed.");
    }
}

mainMenu()
{
    menuListen();
    string on = "ON";
    if (!gOn) on = "OFF";
    integer ti = llListFindList(CODES, [gTarget]);
    string lang = "English";
    if (ti >= 0) lang = llList2String(LANGS, ti);
    string srv = gServer;
    if (srv == "") srv = "not set";
    llDialog(gOwner,
        llGetObjectName() + "\n\nStatus: " + on +
        "\nTarget language: " + lang +
        "\nServer: " + srv +
        "\nAPI key: " + keyState() +
        "\nLimits: 1 line/" + (string)gPace + "s, queue " + (string)gQueue +
        "\nDebug: " + (string)DEBUG +
        "\nVersion: " + VERSION +
        llList2String(["", "\nUpdate available: " + gVerNew], gVerNew != "") +
        "\n\nTranslating: nearby residents' local chat.",
        ["On/Off", "Target", "Set Key", "Server", "Limits", "Debug", "Test", "Update", "Clear Key", "Help"], MENU_CH);
}

targetMenu()
{
    menuListen();
    list buttons = LANGS + ["Back"];
    llDialog(gOwner, "Translate incoming chat into which language?", buttons, MENU_CH);
}

limitsMenu()
{
    menuListen();
    llDialog(gOwner,
        "Request limits protect your API budget.\n" +
        "Current: one line every " + (string)gPace + "s, queue " + (string)gQueue + ".\n\n" +
        "60/min suits high-tier keys, but bursts can hit the region HTTP throttle and get dropped.",
        ["30/min", "60/min", "Back"], MENU_CH);
}

setLimits(integer pace, integer queue)
{
    gPace = pace;
    gQueue = queue;
    llLinksetDataWriteProtected(STORE_PACE, (string)gPace, STORE_PASS);
    llLinksetDataWriteProtected(STORE_QUEUE, (string)gQueue, STORE_PASS);
    llOwnerSay("Limits set: one line every " + (string)gPace + "s, queue " + (string)gQueue + ".");
}

help()
{
    // the full guide notecard if the creator stocked it in the prim
    if (llGetInventoryType(HELP_CARD) == INVENTORY_NOTECARD)
    {
        llGiveInventory(gOwner, HELP_CARD);
        llOwnerSay("Check the notecard that just opened for the full guide.");
        return;
    }
    llOwnerSay(llGetObjectName() +
        ": full instructions are in the repository: https://github.com/comraderachel/secondlife-libretranslate-relay");
}

// ---------- server ----------

// debug view of a request body, with the API key masked out so
// debug logs can be shared without leaking the key
string maskedBody(string body)
{
    if (gKey == "") return body;
    return llDumpList2String(llParseStringKeepNulls(body, [gKey], []), "[key]");
}

// One place that maps an HTTP status to the floating line:
// 200 clears it, anything else shows the matching problem.
// 499 is the viewer's own timeout, i.e. the server never
// answered at all.
flagStatus(integer status)
{
    if (status == 200)
    {
        clearStatus();
        return;
    }
    if (status == 429)
    {
        showStatus("Rate limited by server", <1.0, 0.4, 0.0>);
        return;
    }
    if (status == 401 || status == 403)
    {
        showStatus("API key rejected", <1.0, 0.15, 0.15>);
        return;
    }
    if (status == 499 || status == 0)
    {
        showStatus("No server response", <1.0, 0.15, 0.15>);
        return;
    }
    showStatus("Server error " + (string)status, <1.0, 0.15, 0.15>);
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

sendTranslation(string name, string msg, integer priv, integer retry, string slang, integer tst)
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
        llList2String(["", " (owner-only)"], priv) +
        llList2String(["", " (reroll)"], retry) + ": " + msg);
    // explicit source only on the unsure-detection retry, when
    // the tie-break decided the speaker's language is what the
    // detector missed; first sends always auto-detect
    string source = "auto";
    if (retry && llListFindList(CODES, [slang]) >= 0) source = slang;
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
    gFlags += [priv * F_PRIV + retry * F_RETRY + tst * F_TEST];
    gSrc += [slang];
}

// Owner test mode: run a line through the pipeline exactly as
// if another resident had said it, but report the outcome to
// the owner only, so testing never speaks in local chat.
runTest(string msg)
{
    msg = llStringTrim(msg, STRING_TRIM);
    if (msg == "") return;
    integer v = needsTranslation(msg);
    if (v == 0)
    {
        llOwnerSay("[test] heuristic skip: the box would not send this line.");
        return;
    }
    llOwnerSay("[test] running through the pipeline" +
        llList2String(["", " (single word: owner-only in a real run)"], v == 2) + ".");
    sendTranslation("You (test)", msg, v == 2, FALSE, "", TRUE);
}

handleResponse(key id, integer status, string body)
{
    if (id == gTestReq)
    {
        gTestReq = NULL_KEY;
        flagStatus(status);
        if (status == 200)
        {
            if (gKey == "") llOwnerSay("Server works without a key. Translator is ready.");
            else llOwnerSay("API key works. Translator is ready.");
        }
        else if (status == 401 || status == 403)
        {
            if (gKey == "") llOwnerSay("This server requires an API key. Touch me and choose Set Key.");
            else llOwnerSay("The server rejected that key. Use Set Key to try another.");
        }
        else llOwnerSay("Server test failed, server said " + (string)status + ". Check the server address and that it is running.");
        return;
    }

    integer idx = llListFindList(gReq, [id]);
    if (idx < 0) return;
    string name = llList2String(gWho, idx);
    string orig = llList2String(gMsg, idx);
    integer flags = llList2Integer(gFlags, idx);
    integer priv = (flags & F_PRIV) != 0;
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
        llOwnerSay("Translator: server rate limit hit, some chat was skipped.");
        // say it in local chat once too: the limit can last a
        // while, and a room without the owner present should
        // know the box is throttled, not broken
        if (!gRateLimited)
        {
            gRateLimited = TRUE;
            llSay(0, llGetObjectName() + ": server rate limit hit, some chat is not being translated right now.");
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
        llSay(0, llGetObjectName() + ": rate limit cleared, translating again.");
    }
    string txt = llJsonGetValue(body, ["translatedText"]);
    if (txt == JSON_INVALID || txt == JSON_NULL || txt == "")
    {
        showStatus("Server response error", <1.0, 0.15, 0.15>);
        llOwnerSay("Translator: unexpected server response.");
        return;
    }
    string det = llJsonGetValue(body, ["detectedLanguage", "language"]);
    string conf = llJsonGetValue(body, ["detectedLanguage", "confidence"]);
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
                llListFindList(CODES, [slang]) >= 0)
            {
                if (DEBUG || tst) llOwnerSay("[debug] unsure detection (" + det +
                    " " + conf + "), retrying with source " + slang + ": " + orig);
                sendTranslation(name, orig, priv, TRUE, slang, tst);
                return;
            }
            if (cf > 0.0)
            {
                if (DEBUG || tst) llOwnerSay("[debug] unsure detection (" + det +
                    " " + conf + "), rolling again: " + orig);
                sendTranslation(name, orig, priv, TRUE, "", tst);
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
    // low-confidence lines are dropped. Owner-only (lone-word)
    // lines are exempt: their only audience already opted into
    // seeing them, and field data shows real ambiguous lines
    // ("naïve café") can roll confidences this low.
    if (!priv && cf >= 0.0 && cf < MIN_CONF)
    {
        if (DEBUG || tst) llOwnerSay("[debug] dropped, low confidence " + det +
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
        if (DEBUG || tst) llOwnerSay("[debug] dropped, no-op translation: " + orig);
        return;
    }
    // a mostly-echoed "translation" means the model did not
    // know the language: unsupported languages (Haitian Creole
    // read as Tagalog at 57) come back with most words copied.
    // Real translations echo little besides names, so drop lines
    // where more than half the input words appear in the output
    // unchanged.
    list iw = llParseString2List(llToLower(orig),
        [" ", ",", ".", "!", "?", ";", ":", "'", "\"", "-", "(", ")", "*"], []);
    list ow = llParseString2List(llToLower(txt),
        [" ", ",", ".", "!", "?", ";", ":", "'", "\"", "-", "(", ")", "*"], []);
    integer iw_n = llGetListLength(iw);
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
        llOwnerSay("[test] result" +
            llList2String([" (would say in local chat)", " (single word: owner-only in a real run)"], priv) +
            ": [" + det + " > " + gTarget + "] " + name + ": " + txt);
        return;
    }
    if (priv)
        llOwnerSay("[" + det + " > " + gTarget + "] " + name + ": " + txt +
            " (single word, shown to you only)");
    else
        llSay(0, "[" + det + " > " + gTarget + "] " + name + ": " + txt);
}

// ---------- events ----------

default
{
    state_entry()
    {
        gOwner = llGetOwner();
        // group-deed guard: when deeded, the owner key is the
        // group's, so the menu, setup text boxes and all owner
        // notices would target a non-avatar and vanish. Say so
        // once in local chat and stay inert instead. Group mode
        // with admin permission lists is on the roadmap.
        if (groupOwned())
        {
            showStatus("Deeded to group: disabled", <1.0, 0.15, 0.15>);
            llSay(0, llGetObjectName() + ": this device does not function when deeded to a group. Take it back into personal ownership to configure it.");
            return;
        }
        llListen(0, "", NULL_KEY, "");            // channel 0 only
        string k = llLinksetDataReadProtected(STORE_KEY, STORE_PASS);
        if (validKey(k)) gKey = k;
        else gKey = "";
        string u = llLinksetDataReadProtected(STORE_URL, STORE_PASS);
        if (llStringLength(u) > 10) gServer = u;
        string p = llLinksetDataReadProtected(STORE_PACE, STORE_PASS);
        if (p != "") gPace = llList2Integer([p], 0);
        if (gPace < 1) gPace = 2;
        string q = llLinksetDataReadProtected(STORE_QUEUE, STORE_PASS);
        if (q != "") gQueue = llList2Integer([q], 0);
        if (gQueue < 1) gQueue = 3;
        string done = llLinksetDataReadProtected(STORE_DONE, STORE_PASS);
        if (done != "1" || gServer == "")
        {
            showStatus("Needs setup", <1.0, 1.0, 0.0>);
            llOwnerSay("First-time setup: enter your translation server URL. New to LibreTranslate? Open the \"" +
                HELP_CARD + "\" notecard first.");
            askUrl();
        }
        else
        {
            clearStatus();      // llSetText survives script resets
            llOwnerSay(llGetObjectName() + " v" + VERSION + " ready. Touch me for options.");
        }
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
            // new owner; the wizard starts fresh for them
            llLinksetDataDeleteProtected(STORE_KEY, STORE_PASS);
            llLinksetDataDeleteProtected(STORE_URL, STORE_PASS);
            llLinksetDataDeleteProtected(STORE_DONE, STORE_PASS);
            llLinksetDataDeleteProtected(STORE_PACE, STORE_PASS);
            llLinksetDataDeleteProtected(STORE_QUEUE, STORE_PASS);
            // wipe every per-resident opt-out entry; chunked so
            // the key list stays small on a tight heap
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
        if (change & CHANGED_INVENTORY) llResetScript();
    }

    touch_start(integer total)
    {
        if (groupOwned()) return;      // inert when deeded
        if (llDetectedKey(0) == gOwner) mainMenu();
        else askOptOut(llDetectedKey(0));
    }

    timer()
    {
        llSetTimerEvent(0.0);
        if (gBoxHandle)
        {
            llListenRemove(gBoxHandle);
            gBoxHandle = 0;
            llOwnerSay("Entry timed out. Touch me and choose Server or Set Key when ready.");
        }
        if (gOptHandle)
        {
            llListenRemove(gOptHandle);
            gOptHandle = 0;
        }
    }

    listen(integer chan, string name, key id, string msg)
    {
        if (id != gOwner)
        {
            if (chan == OPT_CH)
            {
                llListenRemove(gOptHandle);
                gOptHandle = 0;
                handleOptOut(id, msg);
                return;
            }
            if (chan != 0) return;                        // UI is owner-only
            if (!gOn || gServer == "") return;            // keyless is allowed
            if (llGetAgentSize(id) == ZERO_VECTOR) return; // objects never
            if (optedOut(id)) return; // opted out, never sent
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
            integer v = needsTranslation(msg);
            // the speaker's shared viewer language, if any, rides
            // along to break unsure-detection ties
            if (v > 0) sendTranslation(speaker, msg, v == 2, FALSE, llGetAgentLanguage(id), FALSE);
            else if (DEBUG) llOwnerSay("[debug] heuristic skip: " + msg);
            return;
        }

        if (chan == BOX_CH)
        {
            llListenRemove(gBoxHandle);
            gBoxHandle = 0;
            llSetTimerEvent(0.0);
            if (gAskMode == ASK_URL)
            {
                string u = normalizeUrl(msg);
                if (u == "")
                {
                    llOwnerSay("That does not look like a server URL. It must start with http:// or https://.");
                    askUrl();
                    return;
                }
                saveServer(u);
                return;
            }
            if (gAskMode == ASK_TEST)
            {
                runTest(msg);
                return;
            }
            string k = llStringTrim(msg, STRING_TRIM);
            if (k == "" || llToLower(k) == "none")
            {
                // keyless operation: some self-hosted servers need no key
                llLinksetDataDeleteProtected(STORE_KEY, STORE_PASS);
                gKey = "";
                llLinksetDataWriteProtected(STORE_DONE, "1", STORE_PASS);
                llOwnerSay("No key it is. Testing the server...");
                testKey();
                return;
            }
            if (!validKey(k))
            {
                llOwnerSay("That does not look like a valid API key. Try Set Key again.");
                return;
            }
            gKey = k;
            llLinksetDataWriteProtected(STORE_KEY, gKey, STORE_PASS);
            llLinksetDataWriteProtected(STORE_DONE, "1", STORE_PASS);
            llOwnerSay("API key saved. Testing it...");
            testKey();
            return;
        }

        if (chan == MENU_CH)
        {
            if (msg == "Target")
            {
                targetMenu();
                return;
            }
            if (msg == "Set Key")
            {
                askKey();
                return;
            }
            if (msg == "Server")
            {
                askUrl();
                return;
            }
            if (msg == "Test")
            {
                askTest();
                return;
            }
            if (msg == "Update")
            {
                llOwnerSay("Checking the repository for updates...");
                startVersionCheck();
                return;
            }
            if (msg == "Limits")
            {
                limitsMenu();
                return;
            }
            if (msg == "30/min")
            {
                setLimits(2, 3);
            }
            else if (msg == "60/min")
            {
                setLimits(1, 6);
            }
            if (msg == "Help")
            {
                help();
                return;
            }
            if (msg == "Back")
            {
                mainMenu();
                return;
            }
            if (msg == "On/Off")
            {
                gOn = !gOn;
                if (gOn) llOwnerSay("Translating enabled.");
                else llOwnerSay("Translating paused.");
            }
            else if (msg == "Clear Key")
            {
                llLinksetDataDeleteProtected(STORE_KEY, STORE_PASS);
                gKey = "";
                llOwnerSay("API key cleared. Touch me and choose Set Key to enter one.");
            }
            else if (msg == "Debug")
            {
                DEBUG = !DEBUG;
                llOwnerSay("Debug narration " + llList2String(["off.", "on."], DEBUG) +
                    " Free memory: " + (string)llGetFreeMemory() + " bytes.");
            }
            else
            {
                integer li = llListFindList(LANGS, [msg]);
                if (li >= 0)
                {
                    gTarget = llList2String(CODES, li);
                    llOwnerSay("Translations now target " + msg + ".");
                }
            }
            mainMenu();
        }
    }

    http_response(key id, integer status, list meta, string body)
    {
        if (id == gVerReq)
        {
            gVerReq = NULL_KEY;
            if (status == 200)
            {
                string v = llStringTrim(body, STRING_TRIM);
                if (llStringLength(v) > 0 && llStringLength(v) < 12 &&
                    v != VERSION && isNewer(VERSION, v))
                {
                    gVerNew = v;
                    llOwnerSay("Update available: version " + v +
                        " is published in the repository. Yours is " + VERSION + ".");
                }
                else
                {
                    gVerNew = "";
                    llOwnerSay("You are up to date: version " + VERSION + ".");
                }
            }
            else
            {
                llOwnerSay("Update check failed: could not reach the repository (HTTP " +
                    (string)status + ").");
            }
            return;
        }
        handleResponse(id, status, body);
    }
}
