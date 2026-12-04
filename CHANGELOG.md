# Changelog

## 2.1.0 — unreleased

- **The Dock stays put when displays change.** macOS moves the Dock by itself when a display is added or
  removed (a tablet extending the desktop, for one). Dock Max now notices and calls it back to the display
  you chose, once the pointer is resting, so "keep the Dock on one display" holds through display changes too.
- **The bar stays on the Dock when displays change.** Adding or removing a display could leave the bar sitting
  one Dock-height above the Dock, with the real Dock showing beneath it. The bar now goes back over the Dock.
- **The bar and other apps' windows find the Dock after it moves.** macOS can keep the Dock's space reserved on
  a display the Dock has left and reserve none where it went: the bar hid itself, and maximized windows ran
  under the Dock. While drawing over the Dock, Dock Max now follows the Dock itself, and restarts the Dock when
  its space stays on the wrong display, which puts it right.
- **Dock Max no longer quits at midnight.** It crashed each night when the date changed, so it was gone by
  morning. It now stays open.
- **Menu bar settings.** Choose when the menu bar hides (always, on the desktop only, in full screen only, or
  never) and whether it shows a background, from the Windows section; the same settings as System Settings ›
  Menu Bar.

## 2.0.0 — 2026-11-13

A rewrite for macOS 26 and Liquid Glass, and a new name: Max is now Dock Max.

- **Draw over the Dock.** Dock Max covers Apple's Dock with a full-width bar and draws the Dock's icons,
  running indicators, and badges where the Dock draws them; the Dock still handles every click, menu,
  label, and drag. Needs Accessibility access; without it the bar sits behind the Dock.
- **Live details.** Launch bounces, today's date on Calendar, and a full Trash (with Full Disk
  Access). Running dots, badges, and bounces can each be turned off.
- **Size.** Dock size (resizes the Dock itself), icon size, and extra height with the icons centered.
- **Dock profiles.** Save the Dock's arrangement and switch between profiles from Settings or the menu
  bar; add spacers; restore the original Dock from a backup.
- **Keep the Dock on one display.**
- **Screen care.** Icons shift by a pixel every few minutes, and the bar can dim when you're idle, to
  avoid image retention from a bar that never moves.
- **Window corners.** Set every app's window corner radius, down to square, with per-app exceptions.
- **Looks.** Liquid Glass, Clear Glass, Blur, or Solid, with color, opacity, and corner radius.
- **Settings** redesigned: a 4:3 window with a dock of sections along the bottom, a live preview, and
  light and dark themes after the app icon.
- Follows the Dock across displays and when it auto-hides; ⌃⌥⌘M toggles the bar; launch at login.
- New app icon and menu bar icon.
- Settings from 1.0, and from builds under the old name, carry over on first launch.

## 1.0.0

The first version: a blurred overlay behind the Dock with selectable materials, blending modes,
opacity, an optional color and gradient, and launch at login.
