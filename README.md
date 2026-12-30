# AppLancelot

A fast app launcher and window manager for macOS 27 and later, written in Swift and AppKit. It lives in the menu bar, uses about 20 MB of memory and no CPU while idle.

- **Launcher.** ⌥Space opens a search field. It finds apps, open windows and window actions, and learns which ones you use.
- **App shortcuts.** Give an app its own shortcut to open it, or bring it to the front, without the launcher.
- **Window arrangements.** Halves, corners, thirds, fourths and sixths, plus size, position and display actions, from the keyboard, the menu or the launcher.
- **Automatic tiling.** Optional, off by default, inspired by Hyprland's dwindle layout. Focus, swap, send and resize windows with the arrow keys.
- **Custom grid.** Draw your own zones for each display, then hold a key while dragging a window to see them and drop the window in one.

The interface is in English and French.

## Shortcuts

All of them can be turned off in the menu. Keys are physical: they stay in the same place on every keyboard layout, and the menu shows the character printed on yours.

| Keys | Action |
| --- | --- |
| ⌥Space | Open the launcher (⌃⌥Space and ⌘Space are also available) |
| ⌃⌥ ← → ↑ ↓ | Left, right, top and bottom half |
| ⌃⌥ U I J K | Corners |
| ⌃⌥ D F G | Left, center and right third |
| ⌃⌥ E R T | Left, center and right two thirds |
| ⌃⌥ Return | Fill the screen |
| ⌃⌥ = and - | Larger and smaller |
| ⌃⌥ C | Center |
| ⌃⌥ Delete | Restore the original size and place |
| ⌃⌥⇧ ↑ | Full height |
| ⌃⌥⌘ ← → | Previous and next display |
| ⌃⌥⇧ T | Turn tiling on or off |

### Your own, for apps

In the launcher, select an app, press ⌘K, then type the shortcut you want. It needs ⌃ or ⌥, or a function key. Type ⌫ instead to remove it. The launcher shows the shortcut beside the app, and App Shortcuts in the menu lists them all.

### Open windows

Type part of the title of a window, or the name of its app, and press Return to go to it. The launcher finds the windows of the current Space, and those minimized or hidden, of the apps you allowed (see [Access to other apps](#access-to-other-apps)). Titles are read when the launcher opens, never saved, and forgotten when it closes.

To see at a glance which window has the keyboard, turn on Windows > Outline the Active Window in the menu. It is off by default, and also works only for the apps you allowed.

### While tiling

| Keys | Action |
| --- | --- |
| ⌃⌥ + arrow | Move the focus in that direction |
| ⌃⌥⇧ + arrow | Swap with the window in that direction |
| ⌃⌥⌘ + arrow | Send the window beside the one in that direction, or to the next display |
| ⌃⌥ = and - | Give the window more or less room |
| ⌃⌥⇧ S | Turn the split: side by side or one above the other |
| ⌃⌥ Return | Fill the screen for a moment, and back |
| ⌃⌥⇧ F | Take the window out of the tiling, or put it back |

With the mouse, drop a window on another one to swap them, or drag an edge to resize both sides. A new window splits the one that had the focus. When the minimum sizes of the windows leave no room for one more, it shares the place of another window instead of overlapping several. A window with tabs keeps its place when you open, close or change tabs. The apps to tile and the gaps, which each display has of its own, are in the menu.

## Custom grid

Choose Custom Grid > Edit Grid in the menu bar. Start from a template or from the current grid:

- click in a zone to split it, with ⇧ held for a horizontal line;
- drag a line to move it, to the point; with the pointer on it, the arrow keys move it by 1 point, or by 10 with ⇧;
- drag from one zone to another to join them.

Before you click, the editor shows the size of the two zones you would get, as a share of the screen and in points, gaps left out. Each zone shows its own, and a line shows the size on each side while you point at it or move it. Lines are drawn to the middle, the thirds, the quarters and each other: hold ⌥ to ignore these guides.

Then drag any window with fn held down. The zones appear, and the window takes the one where you drop it. Near the line between two zones, it takes both. The key and the gap between windows can be changed in the menu; the gap is the same as for tiling on that display.

To start AppLancelot with your Mac, choose Open at Login in the menu.

## Build

You need Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

1. In `project.yml`, replace `DEVELOPMENT_TEAM` and `PRODUCT_BUNDLE_IDENTIFIER` with your own.
2. Run `scripts/run.sh`. It runs the tests, builds the app, installs it in `~/Applications` and opens it.

`scripts/release.sh` makes a notarized disk image. It needs a Developer ID certificate.

### How it is organized

| Folder | Content |
| --- | --- |
| `App/macOS` | The app: launcher panel, menus, shortcuts, grid overlay and editor |
| `Packages/LauncherKit/Sources/LauncherKit` | App scan, search and ranking by use |
| `Packages/LauncherKit/Sources/WindowKit` | Window geometry, tiling tree, custom grids and the Accessibility engine |

A Debug build run with `--selfcheck <folder>` drives the interface by itself and saves pictures in the folder.

## Access to other apps

macOS asks you to allow any app that moves the windows of others. From macOS 27.3, go to System Settings > Privacy & Security > System & App Protection Override, add AppLancelot, then choose the apps it may control. Access to the whole Mac is not needed. The launcher works without any permission.

The grid shows without permission too, but dropping a window in a zone needs access to its app.

AppLancelot reads the title of windows, and reads and changes their position, size and focus. It has no network code and collects nothing.

## Known limits

- Tiling has no animations and no emulated workspaces.
- It works on windows of the current Space, and only for the apps you allowed.
- It uses one private function, `_AXUIElementGetWindow`, to match windows, as other window managers do. Without it, window frames are compared.
- The app cannot be on the Mac App Store: its sandbox forbids moving the windows of other apps.

## Credits

The list of arrangements and their shortcuts follow [Rectangle](https://github.com/rxhanson/Rectangle). The custom grid is inspired by FancyZones in [PowerToys](https://github.com/microsoft/PowerToys). The tiling follows ideas from [Hyprland](https://hyprland.org) and [AeroSpace](https://github.com/nikitabobko/AeroSpace). The code is original.

## License

[MIT](LICENSE)
