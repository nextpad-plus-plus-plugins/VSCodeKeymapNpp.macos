# VSCodeKeymapNpp (macOS port)

A native macOS port of the Windows Notepad++ plugin
**[VSCode Keymap NPP](https://github.com/14ag/VSCodeKeymapNpp)** by *14ag*, for
the macOS build of Nextpad++ (Notepad++).

It maps a curated set of **VS Code keyboard shortcuts** onto Nextpad++ commands
so the editor feels closer to VS Code when you switch over.

## How it works on macOS (important — read this)

The **Windows** plugin installs a low-level keyboard hook (`SetWindowsHookEx` +
window subclassing) and swallows/redirects keystrokes *live*, before Notepad++
runs its own accelerators. It changes nothing on disk.

**The macOS host has no equivalent.** A plugin on macOS Nextpad++ **cannot**
intercept keystrokes destined for the editor, cannot assign its own command
shortcut (`FuncItem._pShKey` is ignored by the host), and has no shortcut-remap
API (`NPPM_GETSHORTCUTBYCMDID` / `NPPM_REMOVESHORTCUTBYCMDID` are unimplemented;
`NPPN_SHORTCUTREMAPPED` is never sent). This is a genuine **host limitation**,
and the port is not permitted to change the host.

What the host *does* support is its real shortcut-customisation file,
`shortcuts.xml`, whose `<InternalCommands>` block (keyed by each menu command's
internal selector) is applied to the menu shortcuts **at launch** — the same
mechanism the built-in Shortcut Mapper writes.

So this port delivers the plugin's intent through that supported channel: it
**merges a VS Code keymap into your `shortcuts.xml`**, idempotently, marking its
own entries so it can remove them cleanly and leaving every other shortcut,
macro and run-command untouched.

Because the host reads `shortcuts.xml` only at startup, **changes take effect
after you restart Nextpad++.** The plugin tells you this each time.

## Menu commands

`Plugins → VSCode Keymap NPP →`

- **Apply VS Code Keymap** — merge the curated VS Code shortcuts into
  `shortcuts.xml`. Restart to apply.
- **Remove VS Code Keymap** — strip exactly the entries this plugin added.
  Restart to apply.
- **Show Mapping Summary** — list everything that is mapped, plus the VS Code
  shortcuts that are intentionally *not* mapped (no host command, or the key is
  owned by macOS).
- **Plug-in homepage** — open this repository.

## What is mapped

VS Code's `Ctrl` becomes macOS `Cmd`. Highlights:

- File/tab: `Cmd+N` new, `Cmd+O` open, `Cmd+S` save, `Cmd+Shift+S` save as,
  `Cmd+W` close, `Cmd+Shift+N` new window, `Cmd+1` first tab.
- Editing: `Alt+Up`/`Alt+Down` move line, `Alt+Shift+Down` duplicate,
  `Cmd+Shift+K` delete line, `Cmd+Enter` / `Cmd+Shift+Enter` insert line
  below/above, `Cmd+/` toggle line comment, `Alt+Shift+A` block comment,
  `Alt+Z` word wrap, `Cmd+Shift+\` matching brace.
- Search/nav: `Cmd+F` find, `Cmd+H` replace, `Cmd+Shift+F` find in files,
  `F3`/`Shift+F3` find next/prev, `Cmd+D` add next match, `Cmd+G` go to line,
  `Cmd+T` function list.
- View: `Cmd+\` focus other split, `F11` full screen, `Cmd+=`/`Cmd+-`/`Cmd+0`
  zoom, plus `Cmd+Shift+0`/`Cmd+Shift+J` fold/unfold all.

See **Show Mapping Summary** in the app for the full, exact list.

### Not mapped (host limitation)

VS Code shortcuts whose action has no Nextpad++ menu command (e.g. Quick Open
`Ctrl+P`, Reopen Closed `Ctrl+Shift+T`), the whole-line cut/copy/select tricks
that require *live* keystroke interception, and the `Ctrl+K` two-key **chords**
(the macOS host has no chord support — the most useful of those are given single
`Cmd+Shift+<key>` bindings instead). These are listed in the in-app summary.

## Build

```sh
cmake -B build -DCMAKE_BUILD_TYPE=Release
cmake --build build -j
```

Produces a universal (`arm64;x86_64`) `VSCodeKeymapNpp.dylib`.

## Install

Copy `VSCodeKeymapNpp.dylib` to:

```
~/Library/Application Support/Nextpad++/plugins/VSCodeKeymapNpp/VSCodeKeymapNpp.dylib
```

Restart Nextpad++, then use **Plugins → VSCode Keymap NPP → Apply VS Code
Keymap** and restart once more for the shortcuts to take effect.

## License

GPL (matching the Notepad++ plugin ecosystem). See `LICENSE`. The original
Windows plugin is by 14ag; the Windows README is preserved under
`resources/README.windows.md`.
