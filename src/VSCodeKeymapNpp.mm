// VSCodeKeymapNpp — macOS port
// Original Windows plugin: "VSCode Keymap NPP" (14ag).
// https://github.com/14ag/VSCodeKeymapNpp
//
// What the original does (Windows): installs a pre-accelerator keyboard hook
// (SetWindowsHookEx WH_GETMESSAGE + window subclassing via SetWindowLongPtr) so
// that — BEFORE Notepad++ runs its own accelerators — a curated set of VS Code
// keystrokes (Ctrl+P, Ctrl+W, Alt+Up, Ctrl+/, the Ctrl+K chords, …) are
// swallowed and redirected to the matching Notepad++ command (NPPM_MENUCOMMAND)
// or a Scintilla message. It edits NOTHING on disk; the remap lives purely in
// the live message pump and is gone when the plugin unloads.
//
// ── Why this macOS port works differently (HOST LIMITATION) ──────────────────
// The macOS host exposes NO equivalent of that Windows mechanism, and the port
// is forbidden from changing the host. Concretely, verified against
// notepad-plus-plus-macos/ (read-only):
//
//   * There is no plugin-reachable key-event hook. The Scintilla cocoa backend
//     never emits SCN_KEY, beNotified() carries no key-press notification, and
//     there is no NSEvent monitor / responder pre-empt exposed to plugins. So a
//     plugin cannot intercept or swallow a keystroke the way WH_GETMESSAGE does.
//   * FuncItem._pShKey is honoured by hosts >= 1.1.4, but only for the
//     plugin's OWN menu commands (Cmd/Ctrl chords) — it cannot rebind the
//     host's commands, which is what a keymap needs.
//   * NPPM_GETSHORTCUTBYCMDID / NPPM_REMOVESHORTCUTBYCMDID are defined but
//     unimplemented (the dispatcher's default case returns 0); there is no
//     NPPM_* to assign a shortcut. NPPN_SHORTCUTREMAPPED is never broadcast.
//   * NPPM_MENUCOMMAND dispatches the full IDM command map on current hosts,
//     but invoking a command is not rebinding its key — still no help here.
//   * SCI_ASSIGNCMDKEY pass-through exists but only rebinds Scintilla's built-in
//     caret/edit commands (can't reach host menu commands) and is overwritten by
//     the host on buffer activation — unusable for a faithful keymap.
//
// The host DOES, however, own a real, supported shortcut-customisation path:
// `shortcuts.xml`  <InternalCommands>  entries, keyed by the host menu command's
// Objective-C selector name, applied to the live NSMenuItem.keyEquivalent at
// launch (AppDelegate _loadShortcutOverrides). That is exactly what the host's
// own Shortcut Mapper writes.
//
// So this port faithfully delivers the plugin's INTENT through that supported
// channel: it merges a curated VS Code → host-command keymap into the user's
// shortcuts.xml <InternalCommands> block (idempotently, marking its own entries
// so they can be cleanly removed, and never touching the user's other
// shortcuts/macros/run-commands). Because the host reads shortcuts.xml only at
// startup, the remap takes effect after a restart — the Apply/Remove commands
// say so explicitly. This is the closest faithful behaviour achievable without
// host changes; the live-interception model of the Windows version is a genuine
// host limitation and cannot be reproduced.

#include "NppPluginInterfaceMac.h"
#import <Cocoa/Cocoa.h>

#include <cstring>
#include <string>
#include <vector>

static const char *PLUGIN_NAME = "VSCode Keymap NPP";
static const int   nbFunc      = 5;

// Sentinel marking entries this plugin owns inside shortcuts.xml. Stored as an
// extra XML attribute so Remove can strip exactly our additions and Apply is
// idempotent — without disturbing any user-authored <Shortcut> rows.
static NSString *const kOwnerAttr   = @"vscodeKeymap";
static NSString *const kOwnerValue  = @"1";

namespace {

NppData  nppData;
FuncItem funcItem[nbFunc];

// ── A single VS Code → host mapping ──────────────────────────────────────────
// `selector` is the host menu command's Objective-C selector name (the id= key
// shortcuts.xml uses). Modifier flags are stored the way the host loader reads
// them: Cmd is the primary modifier (VS Code's Ctrl → macOS Cmd), plus optional
// Alt(Option)/Shift/Ctrl(Control). `key` is a Windows-style virtual key code:
//   'A'..'Z'  -> letter (host lower-cases it)
//   '0'..'9'  -> digit
//   112..123  -> F1..F12
// matching AppDelegate _loadShortcutOverrides' decoder exactly.
struct Mapping {
    const char *selector;   // host menu action selector (without the trailing nil)
    bool        cmd;        // macOS Command  (primary; VS Code Ctrl maps here)
    bool        alt;        // macOS Option   (VS Code Alt)
    bool        shift;      // Shift
    bool        ctrl;       // macOS Control  (rarely needed)
    unsigned    key;        // Windows VK code (see above)
    const char *vscode;     // human-readable VS Code shortcut, for the summary
    const char *note;       // optional clarifying note for the summary
};

// Windows VK aliases used below (decimal values per the Win32 SDK).
enum {
    VK_F1 = 112, VK_F2 = 113, VK_F3 = 114, VK_F11 = 122,
};

// Curated keymap. Every entry targets a REAL host menu selector (verified to
// exist in MenuBuilder.mm) so the host applies it on next launch. VS Code
// shortcuts whose action has no host menu command, or whose macOS key is
// reserved by the system / would fight a core macOS binding, are intentionally
// omitted and listed in the summary under "Not mapped".
//
// VS Code Ctrl → macOS Cmd throughout (idiomatic, and what host defaults use).
const std::vector<Mapping> kKeymap = {
    // ── General ──────────────────────────────────────────────────────────────
    {"showPreferences:",        true,  false, false, false, ',',  "Ctrl+,",            "Settings / Preferences"},

    // ── File & tab management ─────────────────────────────────────────────────
    {"newDocument:",            true,  false, false, false, 'N',  "Ctrl+N",            "New file"},
    {"openDocument:",           true,  false, false, false, 'O',  "Ctrl+O",            "Open file"},
    {"saveDocument:",           true,  false, false, false, 'S',  "Ctrl+S",            "Save"},
    {"saveDocumentAs:",         true,  false, true,  false, 'S',  "Ctrl+Shift+S",      "Save As"},
    {"saveAllDocuments:",       true,  true,  false, false, 'S',  "Ctrl+K S",          "Save All (VSCode is a chord; bound to Cmd+Option+S here)"},
    {"closeCurrentTab:",        true,  false, false, false, 'W',  "Ctrl+W",            "Close tab"},
    {"closeAllTabs:",           true,  false, true,  false, 'W',  "Ctrl+K Ctrl+W",     "Close All (VSCode is a chord; bound to Cmd+Shift+W here)"},
    {"openNewWindow:",          true,  false, true,  false, 'N',  "Ctrl+Shift+N",      "New window / instance"},
    {"selectNextTab:",          false, false, false, true,  VK_F1, "Ctrl+Tab (≈)",     "Next tab — bound to Ctrl+F1 (Cmd+Tab is macOS app-switch)"},
    {"selectPreviousTab:",      false, true,  false, true,  VK_F1, "Ctrl+Shift+Tab (≈)","Previous tab — bound to Ctrl+Option+F1"},
    {"selectTab1:",             true,  false, false, false, '1',  "Ctrl+1",            "Go to tab 1"},

    // ── Basic editing ──────────────────────────────────────────────────────────
    {"moveLineUp:",             false, true,  false, false, 0,    "Alt+Up",            ""},   // key 0 filled below via name
    {"moveLineDown:",           false, true,  false, false, 0,    "Alt+Down",          ""},
    {"duplicateLine:",          false, true,  true,  false, 0,    "Alt+Shift+Down",    "Duplicate line"},
    {"deleteLine:",             true,  false, true,  false, 'K',  "Ctrl+Shift+K",      "Delete line"},
    {"insertBlankLineBelow:",   true,  false, false, false, 0,    "Ctrl+Enter",        "Insert line below"},
    {"insertBlankLineAbove:",   true,  false, true,  false, 0,    "Ctrl+Shift+Enter",  "Insert line above"},
    {"goToMatchingBrace:",      true,  false, true,  false, '\\', "Ctrl+Shift+\\",     "Jump to matching bracket"},
    {"toggleLineComment:",      true,  false, false, false, '/',  "Ctrl+/",            "Toggle line comment"},
    {"addBlockComment:",        false, true,  true,  false, 'A',  "Alt+Shift+A",       "Block comment"},
    {"toggleWordWrap:",         false, true,  false, false, 'Z',  "Alt+Z",             "Toggle word wrap"},

    // ── Navigation & search ────────────────────────────────────────────────────
    {"showFunctionList:",       true,  false, false, false, 'T',  "Ctrl+T",            "Go to Symbol (Function List)"},
    {"goToLine:",               true,  false, false, false, 'G',  "Ctrl+G",            "Go to line"},
    {"showFindPanel:",          true,  false, false, false, 'F',  "Ctrl+F",            "Find"},
    {"showReplacePanel:",       true,  true,  false, false, 'F',  "Ctrl+H",            "Replace — bound to Cmd+Option+F (VS Code's own macOS binding; Cmd+H is macOS Hide)"},
    {"showFindInFiles:",        true,  false, true,  false, 'F',  "Ctrl+Shift+F",      "Find in Files"},
    {"findNext:",               false, false, false, false, VK_F3,"F3",                "Find next"},
    {"findPrevious:",           false, false, true,  false, VK_F3,"Shift+F3",          "Find previous"},
    {"multiSelectNextMatchCaseOnly:", true, false, false, false, 'D', "Ctrl+D",        "Add selection to next match"},

    // ── Editor management & display ────────────────────────────────────────────
    {"focusOnAnotherView:",     true,  false, false, false, '\\', "Ctrl+\\",           "Focus other split view"},
    {"toggleFullScreen:",       false, false, false, false, VK_F11,"F11",              "Full screen"},
    {"foldAll:",                true,  false, true,  false, '0',  "Ctrl+K Ctrl+0",     "Fold all (bound to Cmd+Shift+0)"},
    {"unfoldAll:",              true,  false, true,  false, 'J',  "Ctrl+K Ctrl+J",     "Unfold all (bound to Cmd+Shift+J)"},
    {"zoomIn:",                 true,  false, false, false, '=',  "Ctrl+=",            "Zoom in"},
    {"zoomOut:",                true,  false, false, false, '-',  "Ctrl+-",            "Zoom out"},
    {"resetZoom:",              true,  false, false, false, '0',  "Ctrl+0",            "Reset zoom"},
};

// VS Code shortcuts the original maps but that have NO faithful home on this
// host (no menu command, or the key is owned by macOS). Listed in the summary
// so the user knows what was intentionally left out.
const char *kNotMapped =
    "Not mapped on macOS (no host command, or key reserved by macOS):\n"
    "  * Ctrl+P  Quick Open / Go to File  - host has no fuzzy file picker command\n"
    "  * Ctrl+Shift+T  Reopen closed tab  - no host command\n"
    "  * Ctrl+Shift+P / F1  Command Palette  - host palette has its own binding\n"
    "  * Ctrl+Space  Trigger suggestions / Ctrl+I  - bound by host defaults\n"
    "  * Ctrl+Home / Ctrl+End / Ctrl+Up / Ctrl+Down scroll  - Scintilla caret\n"
    "    commands; not remappable from a plugin via shortcuts.xml\n"
    "  * Ctrl+L / Ctrl+X / Ctrl+C whole-line ops  - need live interception\n"
    "  * The Ctrl+K two-key chords  - macOS host has no chord support;\n"
    "    the most useful ones are given single Cmd+Shift+<key> bindings above.";

// ── platform / host helpers ──────────────────────────────────────────────────

// Resolve the directory that holds shortcuts.xml. NPPM_GETNPPSETTINGSDIRPATH
// returns exactly NppConfigDir() (the same base the host's loader uses), so
// this is correct on first run. Falls back to the documented config location.
NSString *settingsDir() {
    char buf[2048];
    buf[0] = '\0';
    intptr_t n = nppData._sendMessage(nppData._nppHandle, NPPM_GETNPPSETTINGSDIRPATH,
                                      (uintptr_t)sizeof(buf), (intptr_t)buf);
    if (n > 0 && buf[0] != '\0') {
        return [NSString stringWithUTF8String:buf];
    }
    // Fallback: <plugins config>/.. /.. is brittle; use the known default.
    NSString *home = NSHomeDirectory();
    return [home stringByAppendingPathComponent:@"Library/Application Support/Nextpad++"];
}

NSString *shortcutsXmlPath() {
    return [settingsDir() stringByAppendingPathComponent:@"shortcuts.xml"];
}

void showAlert(NSString *title, NSString *msg, NSAlertStyle style) {
    @autoreleasepool {
        NSAlert *a = [[NSAlert alloc] init];
        a.alertStyle = style;
        a.messageText = title;
        a.informativeText = msg;
        [a addButtonWithTitle:@"OK"];
        [a runModal];
    }
}

// Load shortcuts.xml into a mutable NSXMLDocument, creating a minimal valid
// document (with the expected root + <InternalCommands>) if the file is missing
// or unparseable. Returns nil only on an unrecoverable error.
NSXMLDocument *loadOrCreateDoc() {
    @autoreleasepool {
        NSString *path = shortcutsXmlPath();
        NSData *data = [NSData dataWithContentsOfFile:path];
        if (data) {
            NSError *err = nil;
            NSXMLDocument *doc = [[NSXMLDocument alloc] initWithData:data
                                                            options:NSXMLNodePreserveWhitespace
                                                              error:&err];
            if (doc && [doc rootElement]) return doc;
        }
        // Build a fresh, minimal document the host will accept.
        NSXMLElement *root = [NSXMLElement elementWithName:@"NotepadPlus"];
        [root addChild:[NSXMLElement elementWithName:@"InternalCommands"]];
        NSXMLDocument *doc = [[NSXMLDocument alloc] initWithRootElement:root];
        doc.version = @"1.0";
        doc.characterEncoding = @"UTF-8";
        doc.standalone = YES;
        return doc;
    }
}

// Find (or create) the <InternalCommands> element under the root.
NSXMLElement *internalCommandsElement(NSXMLDocument *doc) {
    NSXMLElement *root = [doc rootElement];
    if (!root) return nil;
    NSArray *found = [root elementsForName:@"InternalCommands"];
    if (found.count > 0) return (NSXMLElement *)found[0];
    NSXMLElement *ic = [NSXMLElement elementWithName:@"InternalCommands"];
    // Insert as the first child so it reads naturally.
    [root insertChild:ic atIndex:0];
    return ic;
}

NSString *attrStr(NSXMLElement *el, NSString *name) {
    NSXMLNode *n = [el attributeForName:name];
    return n ? [n stringValue] : nil;
}

// Remove every <Shortcut> we previously added (identified by our sentinel attr).
// Returns the count removed.
NSInteger removeOwnedShortcuts(NSXMLElement *ic) {
    NSInteger removed = 0;
    // Iterate a snapshot because we mutate the children.
    NSArray *kids = [[ic elementsForName:@"Shortcut"] copy];
    for (NSXMLElement *sc in kids) {
        NSString *owner = attrStr(sc, kOwnerAttr);
        if ([owner isEqualToString:kOwnerValue]) {
            [ic removeChildAtIndex:[[ic children] indexOfObject:sc]];
            removed++;
        }
    }
    return removed;
}

NSXMLNode *boolAttr(NSString *name, bool on) {
    return [NSXMLNode attributeWithName:name stringValue:(on ? @"yes" : @"no")];
}

// Compute the Windows VK code for a Mapping. Entries that pre-fill `key` use it
// directly; arrow / Enter mappings carry key==0 and are resolved here by name.
unsigned resolveKey(const Mapping &m) {
    if (m.key != 0) return m.key;
    // Arrow + Enter VKs (Win32 SDK decimal values), matching how a host
    // shortcuts.xml stores them. The host decoder treats unknown codes via a
    // %c cast, so these still round-trip into a keyEquivalent the host honours.
    std::string sel = m.selector;
    if (sel == "moveLineUp:")           return 38;  // VK_UP
    if (sel == "moveLineDown:")         return 40;  // VK_DOWN
    if (sel == "duplicateLine:")        return 40;  // VK_DOWN  (Alt+Shift+Down)
    if (sel == "insertBlankLineBelow:") return 13;  // VK_RETURN
    if (sel == "insertBlankLineAbove:") return 13;  // VK_RETURN
    return 0;
}

// Write a single owned <Shortcut> for a mapping into <InternalCommands>.
void appendShortcut(NSXMLElement *ic, const Mapping &m) {
    unsigned key = resolveKey(m);
    if (key == 0) return;  // unresolved; skip rather than emit a dead row
    NSXMLElement *sc = [NSXMLElement elementWithName:@"Shortcut"];
    [sc addAttribute:[NSXMLNode attributeWithName:@"id"
                                       stringValue:[NSString stringWithUTF8String:m.selector]]];
    [sc addAttribute:boolAttr(@"Ctrl",  m.ctrl)];
    [sc addAttribute:boolAttr(@"Alt",   m.alt)];
    [sc addAttribute:boolAttr(@"Shift", m.shift)];
    [sc addAttribute:boolAttr(@"Cmd",   m.cmd)];
    [sc addAttribute:[NSXMLNode attributeWithName:@"Key"
                                       stringValue:[NSString stringWithFormat:@"%u", key]]];
    // Our ownership marker (ignored by the host loader, which only reads the
    // id/modifier/Key attributes).
    [sc addAttribute:[NSXMLNode attributeWithName:kOwnerAttr stringValue:kOwnerValue]];
    [ic addChild:sc];
}

bool writeDoc(NSXMLDocument *doc) {
    @autoreleasepool {
        NSData *out = [doc XMLDataWithOptions:NSXMLNodePrettyPrint];
        if (!out) return false;
        NSString *path = shortcutsXmlPath();
        // Make sure the parent dir exists (first-run safety).
        [[NSFileManager defaultManager] createDirectoryAtPath:[path stringByDeletingLastPathComponent]
                                  withIntermediateDirectories:YES attributes:nil error:nil];
        NSError *err = nil;
        bool ok = [out writeToFile:path options:NSDataWritingAtomic error:&err];
        return ok;
    }
}

// ── commands ──────────────────────────────────────────────────────────────────

void applyKeymap() {
    @autoreleasepool {
        NSXMLDocument *doc = loadOrCreateDoc();
        if (!doc) { showAlert(@"VSCode Keymap NPP",
                              @"Could not read or create shortcuts.xml.",
                              NSAlertStyleCritical); return; }
        NSXMLElement *ic = internalCommandsElement(doc);
        if (!ic) { showAlert(@"VSCode Keymap NPP",
                            @"shortcuts.xml is missing its root element.",
                            NSAlertStyleCritical); return; }

        // Idempotent: clear our prior entries first, then (re)add the full set.
        removeOwnedShortcuts(ic);
        NSInteger added = 0;
        for (const auto &m : kKeymap) {
            unsigned k = resolveKey(m);
            if (k == 0) continue;
            appendShortcut(ic, m);
            added++;
        }

        if (!writeDoc(doc)) {
            showAlert(@"VSCode Keymap NPP",
                      @"Failed to write shortcuts.xml. Check folder permissions.",
                      NSAlertStyleCritical);
            return;
        }

        NSString *msg = [NSString stringWithFormat:
            @"Merged %ld VS Code shortcut(s) into shortcuts.xml.\n\n"
            @"IMPORTANT: Nextpad++ applies keyboard shortcuts only at launch, so "
            @"you must RESTART Nextpad++ for the VS Code keymap to take effect.\n\n"
            @"Your other custom shortcuts, macros and run-commands were left "
            @"untouched. Use “Remove VS Code Keymap” to revert.",
            (long)added];
        showAlert(@"VSCode Keymap applied", msg, NSAlertStyleInformational);
    }
}

void removeKeymap() {
    @autoreleasepool {
        NSString *path = shortcutsXmlPath();
        if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
            showAlert(@"VSCode Keymap NPP",
                      @"No shortcuts.xml found — nothing to remove.",
                      NSAlertStyleInformational);
            return;
        }
        NSXMLDocument *doc = loadOrCreateDoc();
        NSXMLElement *ic = internalCommandsElement(doc);
        NSInteger removed = ic ? removeOwnedShortcuts(ic) : 0;
        if (removed == 0) {
            showAlert(@"VSCode Keymap NPP",
                      @"No VS Code keymap entries were present in shortcuts.xml.",
                      NSAlertStyleInformational);
            return;
        }
        if (!writeDoc(doc)) {
            showAlert(@"VSCode Keymap NPP",
                      @"Failed to write shortcuts.xml. Check folder permissions.",
                      NSAlertStyleCritical);
            return;
        }
        NSString *msg = [NSString stringWithFormat:
            @"Removed %ld VS Code shortcut(s) from shortcuts.xml.\n\n"
            @"RESTART Nextpad++ for the change to take effect.",
            (long)removed];
        showAlert(@"VSCode Keymap removed", msg, NSAlertStyleInformational);
    }
}

void showSummary() {
    @autoreleasepool {
        NSMutableString *s = [NSMutableString string];
        [s appendString:@"VSCode Keymap NPP (macOS) maps a curated set of VS Code "
                        @"shortcuts onto Nextpad++ commands by writing shortcuts.xml "
                        @"<InternalCommands>. VS Code's Ctrl becomes macOS Cmd.\n\n"];
        [s appendString:@"Mapped shortcuts:\n"];
        for (const auto &m : kKeymap) {
            unsigned k = resolveKey(m);
            if (k == 0) continue;
            NSString *note = (m.note && m.note[0]) ? [NSString stringWithFormat:@"  — %s", m.note] : @"";
            [s appendFormat:@"  %-18s → %s%@\n", m.vscode, m.selector, note];
        }
        [s appendString:@"\n"];
        [s appendString:[NSString stringWithUTF8String:kNotMapped]];
        [s appendString:@"\n\nHOST NOTE: the Windows version intercepts keystrokes live; "
                        @"the macOS host offers no plugin key-hook, so this port instead "
                        @"customises shortcuts.xml (applied on restart). See the plugin "
                        @"homepage for details."];
        showAlert(@"VSCode Keymap NPP — mapping summary", s, NSAlertStyleInformational);
    }
}

void visitHomepage() {
    @autoreleasepool {
        [[NSWorkspace sharedWorkspace]
            openURL:[NSURL URLWithString:@"https://github.com/nextpad-plus-plus-plugins/VSCodeKeymapNpp.macos"]];
    }
}

} // namespace

// ── plugin exports ────────────────────────────────────────────────────────────
extern "C" NPP_EXPORT void setInfo(NppData data) {
    nppData = data;
    memset(funcItem, 0, sizeof(funcItem));

    strncpy(funcItem[0]._itemName, "Apply VS Code Keymap", NPP_MENU_ITEM_SIZE - 1);
    funcItem[0]._pFunc = applyKeymap;
    funcItem[0]._pShKey = nullptr;

    strncpy(funcItem[1]._itemName, "Remove VS Code Keymap", NPP_MENU_ITEM_SIZE - 1);
    funcItem[1]._pFunc = removeKeymap;
    funcItem[1]._pShKey = nullptr;

    strncpy(funcItem[2]._itemName, "Show Mapping Summary", NPP_MENU_ITEM_SIZE - 1);
    funcItem[2]._pFunc = showSummary;
    funcItem[2]._pShKey = nullptr;

    // index 3 left as a separator (no _pFunc).
    funcItem[3]._pFunc = nullptr;
    funcItem[3]._pShKey = nullptr;

    strncpy(funcItem[4]._itemName, "Plug-in homepage", NPP_MENU_ITEM_SIZE - 1);
    funcItem[4]._pFunc = visitHomepage;
    funcItem[4]._pShKey = nullptr;
}

extern "C" NPP_EXPORT const char *getName() { return PLUGIN_NAME; }

extern "C" NPP_EXPORT FuncItem *getFuncsArray(int *nbF) { *nbF = nbFunc; return funcItem; }

extern "C" NPP_EXPORT void beNotified(SCNotification *n) {
    (void)n;  // No key hook on macOS; nothing to observe here.
}

extern "C" NPP_EXPORT intptr_t messageProc(uint32_t m, uintptr_t w, intptr_t l) {
    (void)m; (void)w; (void)l; return 1;
}
