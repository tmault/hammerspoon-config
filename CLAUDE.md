# Hammerspoon Config

## Docs
- API reference: https://www.hammerspoon.org/docs/
- `hs.window`: https://www.hammerspoon.org/docs/hs.window.html
- `hs.spaces`: https://www.hammerspoon.org/docs/hs.spaces.html
- `hs.screen`: https://www.hammerspoon.org/docs/hs.screen.html
- `hs.application`: https://www.hammerspoon.org/docs/hs.application.html
- `hs.hotkey`: https://www.hammerspoon.org/docs/hs.hotkey.html

**Always check the API docs above before adding or editing Hammerspoon commands.**

## Layout
Single file: `init.lua`

## Hotkeys
- `⌥⌘S` — Force OneDrive → Grey Samsung sync
- `⌥⌘P` — Home desk layout: Things 3 / Obsidian / Calendar fullscreen on built-in screen

## Home desk detection
CalDigit Thunderbolt dock connected + at least one external monitor = home desk.
Use `isCalDigitConnected()` and `#hs.screen.allScreens() > 1`.
