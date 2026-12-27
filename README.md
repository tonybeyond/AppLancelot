# AppLancelot

A fast app launcher and window manager for macOS 27 and later, written in Swift and AppKit. It lives in the menu bar, uses about 20 MB of memory and no CPU while idle.

- **Launcher.** ⌥Space opens a search field. It finds apps and window actions, and learns which ones you use.
- **Window arrangements.** Halves, corners, thirds, fourths and sixths, plus size, position and display actions, from the keyboard, the menu or the launcher.
- **Automatic tiling.** Optional, off by default, inspired by Hyprland.

The interface is in English and French.

## Build

You need Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

1. In `project.yml`, replace `DEVELOPMENT_TEAM` and `PRODUCT_BUNDLE_IDENTIFIER` with your own.
2. Run `scripts/run.sh`. It runs the tests, builds the app, installs it in `~/Applications` and opens it.

## Access to other apps

macOS asks you to allow any app that moves the windows of others. From macOS 27.3, go to System Settings > Privacy & Security > System & App Protection Override, add AppLancelot, then choose the apps it may control. Access to the whole Mac is not needed. The launcher works without any permission.

AppLancelot reads and changes the position, size and focus of windows. It has no network code and collects nothing.

## Credits

The list of arrangements and their shortcuts follow [Rectangle](https://github.com/rxhanson/Rectangle). The tiling follows ideas from [Hyprland](https://hyprland.org) and [AeroSpace](https://github.com/nikitabobko/AeroSpace). The code is original.

## License

[MIT](LICENSE)
