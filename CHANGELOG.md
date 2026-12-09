# Changelog

This project follows semantic versioning. Release dates use ISO 8601 format.

## 1.3.2 - 2026-12-09

- Fixed BarCut using a large share of one processor core all the time in 1.3.0 and 1.3.1. The new
  menu bar item redrew itself in a loop. It was worst with more than one display.

## 1.3.1 - 2026-12-09

- No changes to the app. This release confirms that 1.3.0 updates itself.

## 1.3.0 - 2026-12-09

- BarCut now updates itself. It checks GitHub for a new release when it starts and once a day, and
  installs it while the history and the editor are closed. Turn Update Automatically off in the
  BarCut menu to stop the check. Until now BarCut made no network requests. This check is the only
  one, and it sends nothing about you or your images.
- The menu bar item now shows your latest image beside the BarCut mark, on a faint pill that follows
  the menu bar's light or dark colour.

## 1.2.1 - 2026-11-24

- New app icon, with light, dark and tinted versions.
- The installer window now shows where to drag BarCut.

## 1.2.0

- Added a drag-to-Applications disk image for Mac downloads.

- ⇧⌘2 now copies the newest image at once, like ⌘Tab. Keep ⇧⌘ held and press 2 or the arrow keys to
  pick an older image, then let go to copy it.
- Rebuilt the annotation editor. Arrows have a tapered shaft and a filled head, can curve, and stay
  readable on light and dark images. Boxes join arrows and text.
- Added cropping. The crop stays adjustable until you finish, and the editor shows only the cropped
  part while you annotate it.
- Annotations can now be selected, moved, recolored, deleted and undone.
- Typing in the editor adds text without picking the text tool, and labels the arrow you just drew.
- The editor works from the keyboard. 1 to 4 pick a tool, Return copies and closes, Escape cancels.
- The editor toolbar sits below the image and no longer covers its corner.

## 1.1.0 - 2026-11-11

- Added a one-line installer. Paste it into Terminal to install or update BarCut.
- Fixed screenshots going missing after the screenshot folder moves, such as when Desktop & Documents
  moves to iCloud Drive or the macOS screenshot location changes.
- Made the whole thumbnail the copy target and moved the annotation controls to its corner, so a
  near miss still copies.
- The menu closes after a copy and opens at the newest image.
- Added the ⇧⌘2 shortcut, which opens the history. The arrow keys and Return copy without the mouse.
- Added removing a single image from history.
- Moved Clear into the history menu as Clear History, which now asks for confirmation.

## 1.0.0

- Added a menu bar history for screenshots and clipboard images.
- Added text and arrow annotation.
- Added persistent local history with a ten-image limit.
- Added an opt-in launch-at-login setting.
- Kept full-size images on disk and thumbnails in memory.
