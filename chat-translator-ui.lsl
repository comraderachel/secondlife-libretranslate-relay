// ============================================================
// Opossum Labs - Local Chat Translator (owner interface)
// Version: 0.13.0 (beta). The same version is shown at runtime
// in the touch menu; compare it with the repository before
// updating a deployed copy.
//
// Open source, GPL-3.0 (see LICENSE in the repository).
//
// Owner interface of the two-script product: touch menus, the
// first-time setup wizard, the resident opt-out dialogs, key,
// server and limits management, and the repository update
// check. The translation pipeline (channel-0 listen,
// heuristics, HTTP) lives in the companion chat-translator.lsl
// in the same prim, and the optional reverse listener
// (chat-translator-reverse.lsl) serves enrolled residents who
// want the room's chat in their own language. Configuration is
// stored in password-protected linkset data (TRKEY.*), which
// the scripts read; after any change this script tells the
// core to reload via link message. The product was split in
// two because the single script no longer fit the runtime
// memory budget.
//
// - Server URL and API key survive script resets and inventory
//   round trips; transferring the object wipes them.
// - Anyone except the owner can touch the box and opt out of
//   being translated; opt-outs are stored off the script heap.
// ============================================================

string VERSION  = "0.13.0";   // beta until field-verified; 1.0.0 = first stable
string VERSION_URL = "https://raw.githubusercontent.com/comraderachel/secondlife-libretranslate-relay/main/VERSION";
string HELP_CARD = "Translator Help";

integer BOX_CH  = -731855;   // llTextBox responses
integer MENU_CH = -731856;   // dialog buttons
integer OPT_CH  = -731857;   // resident opt-out dialog

// Link message numbers shared with the core script, namespaced
// into the product's channel range so unrelated scripts in
// the linkset can ignore them. This script sends; the core
// receives.
integer LM_RELOAD  = 731850;  // re-read stored configuration
integer LM_ONOFF   = 731851;  // "1" = translating, "0" = paused
integer LM_DEBUG   = 731852;  // "1"/"0"
integer LM_TEST    = 731853;  // string = line to run through the pipeline
integer LM_TESTKEY = 731854;  // run the server/key test request
integer LM_ENROLL  = 731856;  // reverse listener: key = toucher to enroll

// Linkset-data storage slots, written here and read by both
// scripts. Readable only with this password. The default is a
// placeholder: set your own value before deploying this script
// in a linkset with scripts you do not trust. Ownership
// transfer wipes these slots, and a leaked key can be revoked
// on the server.
string STORE_KEY  = "TRKEY.api_key";
string STORE_URL  = "TRKEY.api_url";
string STORE_DONE = "TRKEY.setup_done";
string STORE_PACE = "TRKEY.pace";
string STORE_QUEUE = "TRKEY.queue";
string STORE_TARGET = "TRKEY.target";
string STORE_LANGS = "TRKEY.langs";  // language list the core fetches
string STORE_REV   = "TRKEY.rev";    // reverse listener's "active" flag
string OPT_PREFIX = "TRKEY.opt.";    // per-resident opt-out entries
string STORE_PASS = "ol-tr-v1";

list LANGS = ["English","Spanish","French","German","Portuguese","Italian","Japanese","Russian","Dutch","Polish"];
list CODES = ["en","es","fr","de","pt","it","ja","ru","nl","pl"];
integer TGT_PAGE = 9;         // languages per target-menu page once paging kicks in

// ---------- state ----------
key     gOwner;
string  gKey = "";           // LibreTranslate API key, "" = keyless
string  gServer = "";        // translate endpoint URL, "" = not chosen yet
string  gTarget = "en";      // ISO code of the output language
integer gOn = TRUE;
integer gDebug = FALSE;      // mirrors the core's debug flag
integer gPace = 2;            // seconds between requests, ~30/min
integer gQueue = 3;           // max in-flight requests
integer gBoxHandle = 0;
integer gMenuHandle = 0;
integer gOptHandle = 0;
integer gAskMode = 0;         // which question a text box is asking
integer ASK_KEY = 0;
integer ASK_URL = 1;
integer ASK_TEST = 2;
key     gVerReq = NULL_KEY;    // in-flight version check
string  gVerNew = "";           // newer version found in the repository
list    gLangCodes = [];        // server languages (discovered or fallback)
list    gLangNames = [];
integer gTgtPage = 0;           // current target-menu page

// ---------- helpers ----------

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

// All messages to the core go through here: LINK_SET, not
// LINK_ALL_OTHERS. LINK_ALL_OTHERS excludes the sender's own
// prim, so with both scripts in the same prim (the documented
// layout) the core received nothing: Debug, Test, Pause and
// config reload silently stopped while translation kept
// working. LINK_SET reaches every prim including this one, so
// the pair works in any layout; the UI has no link_message
// handler, so its own copy is dropped harmlessly. The numbers
// stay namespaced so unrelated scripts ignore them.
sendCore(integer num, string str, key id)
{
    llMessageLinked(LINK_SET, num, str, id);
}

// Re-reads the core's TRKEY.langs ("code|Name,code|Name,...")
// into gLangCodes/gLangNames. Falls back to the hardcoded
// lists when the core has not run its discovery yet, so the
// menus always have something to show.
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

// Re-reads the stored configuration so the menu shows current
// values. The core reloads the same slots on LM_RELOAD.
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
    refreshLangs();
    if (llListFindList(gLangCodes, [gTarget]) < 0) gTarget = "en";
}

// ---------- prompts ----------

// Shared setup for the owner text-box prompts: one listen on
// the box channel plus the shared entry timeout.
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
        "Paste your API key, or leave blank / type none for keyless:",
        BOX_CH);
}

askUrl()
{
    gAskMode = ASK_URL;
    boxListen();
    llTextBox(gOwner,
        "Your server URL, e.g. https://libretranslate.com/translate or https://example.com:5000 (/translate added)",
        BOX_CH);
}

saveServer(string url)
{
    gServer = url;
    llLinksetDataWriteProtected(STORE_URL, gServer, STORE_PASS);
    llOwnerSay("Server set to " + gServer);
    sendCore(LM_RELOAD, "", NULL_KEY);
    llOwnerSay("Now the API key. Leave blank if none needed.");
    askKey();
}

askTest()
{
    gAskMode = ASK_TEST;
    boxListen();
    llTextBox(gOwner,
        "Line to test. It runs through the pipeline exactly like a resident line; results go to you only:",
        BOX_CH);
}

// ---------- opt-out ----------

// Resident opt-out: anyone except the owner can touch the box
// and stop their own chat from being translated. One protected
// linkset-data key per resident, off the script heap; the core
// checks it before any other filtering, so opted-out text
// never leaves the region.
integer optedOut(key id)
{
    return llLinksetDataReadProtected(OPT_PREFIX + (string)id, STORE_PASS) != "";
}

// TRUE when the reverse listener script is installed and
// active: it writes this flag when it starts serving, so the
// visitor dialog can offer touch enrollment without talking
// to an absent script.
integer reverseActive()
{
    return llLinksetDataReadProtected(STORE_REV, STORE_PASS) == "1";
}

askOptOut(key id)
{
    string stateTxt = "This device translates nearby local chat that is not in the target language.";
    if (optedOut(id))
        stateTxt = "You are opted out: your chat is never translated or sent to the server.";
    // the reverse listener (when installed and active) offers
    // touch enrollment alongside the opt-out, so nobody has to
    // know the /731858 command to find it
    list buttons = ["Stop Translating Me", "Translate Me"];
    if (reverseActive())
    {
        buttons += ["My Language"];
        stateTxt += " Or receive the chat translated into your own language.";
    }
    buttons += ["Never Mind"];
    llListenRemove(gOptHandle);
    gOptHandle = llListen(OPT_CH, "", id, "");
    llDialog(id,
        "Opossum Labs Chat Translator\n\n" + stateTxt + "\n\nWhat would you like to do?",
        buttons, OPT_CH);
    llSetTimerEvent(120.0);
}

handleOptOut(key id, string msg)
{
    if (msg == "My Language")
    {
        // hand the toucher to the reverse listener, which opens
        // its own language dialog on its own channel
        sendCore(LM_ENROLL, "", id);
        return;
    }
    if (msg == "Stop Translating Me")
    {
        if (!optedOut(id))
            llLinksetDataWriteProtected(OPT_PREFIX + (string)id, "1", STORE_PASS);
        if (optedOut(id))
            llInstantMessage(id, "Opted out. Your chat will not be translated or sent to the server.");
        else
            llInstantMessage(id, "The device's storage is full; ask the owner to make room.");
    }
    else if (msg == "Translate Me")
    {
        llLinksetDataDeleteProtected(OPT_PREFIX + (string)id, STORE_PASS);
        llInstantMessage(id, "Opted back in. Your chat can be translated again.");
    }
}

// ---------- menus ----------

string keyState()
{
    if (gKey == "") return "none (keyless)";
    return "set";
}

mainMenu()
{
    menuListen();
    refreshLangs();          // names may have arrived since the last look
    string on = "ON";
    if (!gOn) on = "OFF";
    integer ti = llListFindList(gLangCodes, [gTarget]);
    string lang = gTarget;
    if (ti >= 0) lang = llList2String(gLangNames, ti);
    string srv = gServer;
    if (srv == "") srv = "not set";
    llDialog(gOwner,
        llGetObjectName() + "\n\nStatus: " + on +
        "\nTarget language: " + lang +
        "\nServer: " + srv +
        "\nAPI key: " + keyState() +
        "\nLimits: 1 line/" + (string)gPace + "s, queue " + (string)gQueue +
        "\nDebug: " + llList2String(["disabled", "enabled"], gDebug) +
        "\nVersion: " + VERSION +
        llList2String(["", "\nUpdate available: " + gVerNew], gVerNew != "") +
        "\n\nTranslating: nearby residents' local chat.",
        ["On/Off", "Target", "Set Key", "Server", "Limits", "Debug", "Test", "Update", "Clear Key", "Help"], MENU_CH);
}

targetMenu()
{
    menuListen();
    refreshLangs();
    integer n = llGetListLength(gLangCodes);
    list buttons = [];
    string txt = "Translate incoming chat into which language?";
    // up to ten languages plus Back fit one dialog (twelve
    // buttons is the viewer's hard cap, and an over-long list
    // would silently lose the extras); longer lists page
    if (n <= 10)
    {
        gTgtPage = 0;
        buttons = gLangNames + ["Back"];
    }
    else
    {
        integer pages = (n + TGT_PAGE - 1) / TGT_PAGE;
        if (gTgtPage < 0) gTgtPage = 0;
        if (gTgtPage >= pages) gTgtPage = pages - 1;
        integer first = gTgtPage * TGT_PAGE;
        integer last = first + TGT_PAGE - 1;
        if (last >= n) last = n - 1;
        integer i;
        for (i = first; i <= last; i++)
            buttons += [llList2String(gLangNames, i)];
        buttons += ["Back", "Next >", "< Prev"];
        txt += "\nPage " + (string)(gTgtPage + 1) + " of " + (string)pages;
    }
    llDialog(gOwner, txt, buttons, MENU_CH);
}

limitsMenu()
{
    menuListen();
    llDialog(gOwner,
        "Request limits protect your API budget.\n" +
        "Current: one line every " + (string)gPace + "s, queue " + (string)gQueue + ".\n\n" +
        "60/min suits high-tier keys; bursts can still hit the region HTTP limit.",
        ["30/min", "60/min", "Back"], MENU_CH);
}

setLimits(integer pace, integer queue)
{
    gPace = pace;
    gQueue = queue;
    llLinksetDataWriteProtected(STORE_PACE, (string)gPace, STORE_PASS);
    llLinksetDataWriteProtected(STORE_QUEUE, (string)gQueue, STORE_PASS);
    llOwnerSay("Limits set: one line every " + (string)gPace + "s, queue " + (string)gQueue + ".");
    sendCore(LM_RELOAD, "", NULL_KEY);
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

// ---------- events ----------

default
{
    state_entry()
    {
        gOwner = llGetOwner();
        // group-deed guard: the core announces and stays inert;
        // the menus cannot work for a group owner either
        if (groupOwned()) return;
        loadConfig();
        string done = llLinksetDataReadProtected(STORE_DONE, STORE_PASS);
        if (done != "1" || gServer == "")
        {
            llOwnerSay("First-time setup: enter your translation server URL. New to LibreTranslate? Open the \"" +
                HELP_CARD + "\" notecard first.");
            askUrl();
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
            // new owner; the wizard starts fresh for them. The
            // core script runs the same wipe in its own handler,
            // so the pair stays correct no matter which script's
            // event lands first.
            llLinksetDataDeleteProtected(STORE_KEY, STORE_PASS);
            llLinksetDataDeleteProtected(STORE_URL, STORE_PASS);
            llLinksetDataDeleteProtected(STORE_DONE, STORE_PASS);
            llLinksetDataDeleteProtected(STORE_PACE, STORE_PASS);
            llLinksetDataDeleteProtected(STORE_QUEUE, STORE_PASS);
            llLinksetDataDeleteProtected(STORE_TARGET, STORE_PASS);
            llLinksetDataDeleteProtected(STORE_LANGS, STORE_PASS);
            llLinksetDataDeleteProtected(STORE_REV, STORE_PASS);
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
        if (change & CHANGED_INVENTORY)
        {
            // the reverse listener may have been added or
            // removed: clear its presence flag so the visitor
            // dialog cannot offer a button to an absent script.
            // A still-installed listener resets too (its own
            // CHANGED_INVENTORY handler) and rewrites the flag.
            llLinksetDataDeleteProtected(STORE_REV, STORE_PASS);
            llResetScript();
        }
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
            llOwnerSay("Entry timed out. Touch > Server or Set Key.");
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
            }
            return;                        // all other UI is owner-only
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
                string line = llStringTrim(msg, STRING_TRIM);
                if (line != "") sendCore(LM_TEST, line, NULL_KEY);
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
                sendCore(LM_RELOAD, "", NULL_KEY);
                sendCore(LM_TESTKEY, "", NULL_KEY);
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
            sendCore(LM_RELOAD, "", NULL_KEY);
            sendCore(LM_TESTKEY, "", NULL_KEY);
            return;
        }

        if (chan == MENU_CH)
        {
            if (msg == "Target")
            {
                gTgtPage = 0;
                targetMenu();
                return;
            }
            if (msg == "Next >")
            {
                gTgtPage++;
                targetMenu();
                return;
            }
            if (msg == "< Prev")
            {
                gTgtPage--;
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
                sendCore(LM_ONOFF, llList2String(["0", "1"], gOn), NULL_KEY);
                if (gOn) llOwnerSay("Translating enabled.");
                else llOwnerSay("Translating paused.");
            }
            else if (msg == "Clear Key")
            {
                llLinksetDataDeleteProtected(STORE_KEY, STORE_PASS);
                gKey = "";
                sendCore(LM_RELOAD, "", NULL_KEY);
                llOwnerSay("API key cleared. Touch > Set Key.");
            }
            else if (msg == "Debug")
            {
                gDebug = !gDebug;
                sendCore(LM_DEBUG, llList2String(["0", "1"], gDebug), NULL_KEY);
                llOwnerSay("UI free memory: " + (string)llGetFreeMemory() +
                    " bytes; the core reports its own.");
            }
            else
            {
                integer li = llListFindList(gLangNames, [msg]);
                if (li >= 0)
                {
                    gTarget = llList2String(gLangCodes, li);
                    llLinksetDataWriteProtected(STORE_TARGET, gTarget, STORE_PASS);
                    llOwnerSay("Translations now target " + msg + ".");
                    sendCore(LM_RELOAD, "", NULL_KEY);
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
                    llOwnerSay("Update available: " + v +
                        " (yours: " + VERSION + ").");
                }
                else
                {
                    gVerNew = "";
                    llOwnerSay("Up to date: " + VERSION + ".");
                }
            }
            else
            {
                llOwnerSay("Update check failed (HTTP " +
                    (string)status + ").");
            }
            return;
        }
    }
}
