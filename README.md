<p align="center">
  <img src="Assets/pultkit-icon.png" width="104" height="104" alt="PultKit app icon">
</p>

# PultKit

**English** · [Русский](README.ru.md) · [简体中文](README.zh-Hans.md)

**Mac utilities in your menu bar.**

[Build and install](#install) · [Keyboard and gestures](#use-the-board) · [Support](#settings-and-support)

PultKit is the new name for Spaceboard. **Spaceboard** remains the name of the workspace grid, the first tool in PultKit.

Spaceboard puts macOS desktops and full-screen windows on one two-dimensional board. Choose a shared grid or a separate layout for each display. Open the board with a four-finger swipe, the keyboard, or the menu bar.

![PultKit grid with example workspaces across a built-in and an external display](docs/images/board.webp)

*PultKit at 100% with thumbnails and display names enabled. These examples use the actual app UI with demo workspaces and drawn thumbnails.*

## What it does

- Shows spaces from all connected displays together. Display names are optional on each card.
- Saves your arrangement locally. Drag a card to a new cell or swap two occupied cells. The app preserves placements for temporarily unavailable Spaces.
- Opens a searchable palette from the menu bar, `⌥⇧⌘M`, or the local URL `pultkit://show`.
- Optionally takes over `⌘Tab` to navigate the board. Tap once to return to a recent app or Space. Hold Command and tap Tab to advance in reading order. Hold Tab to repeat, use the arrows to move in two dimensions, then release Command to switch.
- Enable `⌃Tab` in **Settings → Shortcuts** to return to the last app without opening the board. Both quick shortcuts remember windows and prefer a recent window on the current display if the last window is already visible on another display.
- Lets you record a global keyboard shortcut for any Space. You can give a familiar workspace a shortcut such as `⌘1`, or pick a combination that avoids conflicts with shortcuts you already use.
- Supports English, Russian, and Simplified Chinese.
- Runs locally and is free to use. It has no account requirement, advertising, or telemetry. GitHub and donation links open only when you choose them.

PultKit arranges *cards*. It leaves the order of native Spaces in Mission Control intact.

## Install

The source builds with Swift 6 and the macOS SDK included with Xcode 16 or newer. The deployment target is macOS 15. The initial workflow was exercised on Apple silicon with macOS 27.2 and two displays. macOS versions expose Spaces differently, especially through Mission Control. Check the behavior on your version before replacing an existing switcher.

### Install from a disk image

Earlier releases are listed as Spaceboard. Quit the old app before launching PultKit. Existing layouts, preferences and `spaceboard://` links still work. macOS may ask you to renew access for the new build.

1. Download `PultKit-<version>-macos-universal.dmg` if it is listed in [GitHub Releases](https://github.com/egorkozelskij/PultKit/releases). The disk image works on Apple silicon and Intel Macs running macOS 15 or later.
2. Open the DMG and drag PultKit onto the Applications shortcut. If you are updating, quit PultKit before replacing the installed copy.
3. Eject the disk image and open PultKit from Applications.

For releases that provide source archives, use the local build steps below.

### Build locally

```sh
git clone https://github.com/egorkozelskij/PultKit.git
cd PultKit
./build.sh
ditto build/PultKit.app /Applications/PultKit.app
open /Applications/PultKit.app
```

The build produces `build/PultKit.app` for the current machine. Copy the application to `/Applications` and open that copy before configuring its permissions. Quit the old copy before replacing an installed app. There are no package dependencies.

### First launch

1. Open PultKit from Applications. It shows Settings on first launch and adds a grid icon to the menu bar.
2. In **Settings → General**, check **Control your Mac**. In **System Settings → Privacy & Security**, enable PultKit in **Accessibility** or **Device Control and Data Access**, depending on your macOS version. This lets it switch Spaces. Approve Input Monitoring if your version asks for it when you enable global shortcuts.
3. Choose **Settings → Shortcuts → Use ⌘Tab for Spaces** when ready to try it. If another switcher handles the same key combination, disable that binding or quit the other switcher first.
4. PultKit registers to open at login on first launch. macOS may ask you to allow it in Login Items. You can turn it off in **Settings → General**.

Rebuilding with a local ad hoc signature can invalidate a previously granted macOS permission. Remove and add the current app again if its permission is shown as enabled but PultKit still asks for it.

Choose the app’s language in **System Settings → General → Language & Region → Applications** and reopen PultKit.

## Use the board

| Action | Control |
| --- | --- |
| Open the board | Choose **Open board** in the menu bar, press `⌥⇧⌘M`, or open `pultkit://show` |
| Jump to a known Space | Type part of its name or display name and press Return |
| Move the selection | Use arrows, Tab, or Shift+Tab |
| Switch | Click a card or press Return |
| Dismiss | Press Esc or click outside the palette |
| Move a pinned card | Drag it to another cell. In Edit Layout, you can also select **Move** and choose the destination |
| Set a shortcut | In edit mode, click the card, then press the desired keys. Include Command, Option, or Control |
| Remove a shortcut | In edit mode, select the card and choose **Remove shortcut** |

### Pin and arrange your workspaces

1. On a fresh install, the grid starts empty. Drag an app or desktop from **Open apps and desktops** into any empty cell. The strip scrolls horizontally. Click its heading to collapse it to one line. PultKit remembers that choice. The strip shows only items that are not pinned to this grid. Drag a pinned card back onto the strip or its collapsed heading to free the cell.
2. Drag a pinned card to rearrange it at any time. To assign a shortcut, click the sliders icon, select a pinned card, then press a combination with Command, Option, or Control. Click **Done** when finished.
3. Shortcuts appear at the top right of a card. The number under an app icon counts its open windows. Right-click the card and choose **Windows** to pick one. A dimmed icon and red dot mark a pinned app without an open window. Its cell and shortcut are kept.

![Edit Layout at 100%, with visible empty cells, the Done button, and the horizontal strip of open apps and desktops](docs/images/board-edit.webp)

To record a two-step shortcut, press both combinations within 800 ms of each other. Several cards can share the first step, for example `⌘⇧1 → ⌘⇧2` and `⌘⇧1 → ⌘⇧3`. To save a single shortcut, wait or press Return. Press Esc after selecting a card, before entering a shortcut, to unpin it.

Shortcut hints are enabled by default. Hold the starting modifiers to see cards with matching shortcuts. The first key narrows the list, and the second opens the assigned Space. If the first step has its own Space and every continuation uses the same modifiers, releasing any of those modifiers opens that Space immediately. If a continuation uses different modifiers, you have 800 ms after releasing them to enter the second step. Turn off **Show shortcut hints while holding modifiers** in **Settings → Shortcuts** to open the single-step Space on keypress while still allowing 800 ms for the second step.

### Apply the grid order in Mission Control

In Edit Layout, click **Apply order in Mission Control** on the display you want to arrange. PultKit applies the pinned order from left to right, row by row. Multiple apps on one desktop count as one Space. Unpinned Spaces keep their positions. Turn off **Automatically rearrange Spaces based on most recent use** in **System Settings → Desktop & Dock** to keep this order.

### Change the grid zoom

Click **−** or **+** at the bottom right, or pinch with two fingers over the grid. The six steps are **35%, 50%, 70%, 100%, 125%, and 150%**. The smaller steps fit more columns on screen. Larger steps give thumbnails more room. Click the percentage to return to **100%**.

In **Settings → General**, turn on **Expand the board to fill the display** to fit more cards at the same zoom. The compact panel is the default.

**50% · Compact cards with thumbnails off**

![PultKit at 50% with icons, more columns, and the open-app strip collapsed](docs/images/board-compact.webp)

**150% · Large thumbnails with the open-app strip collapsed**

![PultKit at 150% with large thumbnails, a prominent shortcut badge, and the app window count below its icon](docs/images/board-large.webp)

### Open and close the board with four-finger swipes

In **Settings → Trackpad**, enable **Use four-finger trackpad swipes**. Swipe up to reveal the board and its blurred background, or down to dismiss them. The opacity follows the gesture. With Control your Mac allowed, PultKit filters scroll events for the four-finger gesture. Two-finger scrolling and mouse-wheel scrolling still work. If macOS also handles either gesture, turn off that system gesture in **System Settings → Trackpad → More Gestures**.

### Space thumbnails

Enable **Show Space thumbnails** in **Settings → General** and grant screen recording permission. PultKit keeps thumbnail images in memory. Full-screen windows can show previews from other Spaces. A regular desktop shows its last captured preview after you visit it.

### Multiple displays

PultKit uses a shared grid by default. To arrange each monitor independently, enable **Settings → General → Use a separate grid on each display**. The first time you enable it, PultKit sorts existing pins by their current display. Pins it cannot associate with an open Space go on the primary display. The shared and per-display layouts are saved separately.

With separate grids, a four-finger swipe up opens a panel on each connected monitor. Each panel shows its own pins, open apps, desktops, zoom, and strip state. Each app has one card across the connected displays. Use the card’s **Windows** menu to reach its other windows. If two displays use the same shortcut for different apps, PultKit tries the focused display first, then the others.

The **Open apps and desktops** strip stays visible on each panel, even when it is empty or collapsed. Drag a card onto a free cell on another monitor to move the window or desktop and transfer its pin. Its shortcut follows if the destination grid has no conflicting assignment. Drop it on the target strip to move it without pinning. A preview follows the pointer, and a blue outline marks the target display. PultKit focuses the transferred window and keeps the panels open for further moves.

**Blur the background behind the board** in **Settings → General** controls the background on the displays where the board is open.

Disconnecting a monitor keeps its layout. macOS relocates its windows to the remaining displays, where PultKit lists them according to their current location. When the monitor returns, PultKit tries to move back the same pinned windows and Spaces that it saw on the display before disconnection. A successful manual cross-display move takes priority over that automatic return. PultKit moves a full-screen Space as a unit and preserves its full-screen layout.

To show where each Space currently lives, enable **Show display names on cards** in **Settings → General**. For predictable native switching with two monitors, enable **Displays have separate Spaces** in macOS Mission Control settings.

To move a Space, drag its card out of the board onto the destination display or right-click it and choose **Move to display**. PultKit transfers the Space directly and focuses it on the target display. Each display must keep at least one regular desktop.

An app shortcut prefers its remembered window and can reconnect to another window of the same app after a restart. Keyboard shortcuts switch without opening Mission Control. On macOS 27, PultKit can use native horizontal swipes on the display under the pointer. The system’s Control+arrow shortcut can also move to an adjacent Space. If a keyboard switch fails, click the card to allow Mission Control to select the target. PultKit verifies the visible Space and focused window. A macOS update can change the system interfaces used for switching.

## Settings and support

Open **Settings** from the grid icon in the menu bar or the PultKit app in Applications. Choose a section in the left sidebar. **General** has permissions, login launch, display labels, and thumbnails. In **Shortcuts**, record a global shortcut for opening the board and toggle ⌘Tab and per-Space shortcuts independently. **Trackpad** controls four-finger swipes. **Support** links to GitHub and to the creator’s Lava.top page for optional tips.

![Settings with the sidebar and the controls for Command+Tab, Control+Tab, and the board shortcut](docs/images/settings.png)

<!-- support-links:start -->
[★ Star PultKit on GitHub](https://github.com/egorkozelskij/PultKit) · [♡ Send a tip on Lava.top](https://app.lava.top/egorkozelskij)
<!-- support-links:end -->

![PultKit Support tab](docs/images/support.png)

PultKit stores the shared grid in `~/Library/Application Support/Spaceboard/board.json` and the per-display grids in `display-layouts.json` in the same folder. When upgrading from an earlier Spaceboard layout, PultKit backs up the old layout, preserves assigned shortcuts, and consolidates extra automatically added windows into one app entry.

## Release packaging

Run `./package.sh --dmg --local` to build a universal, ad hoc signed DMG for local verification. The file name ends in `-universal-local.dmg`. Run `./package.sh --local` for a local ZIP.

For public distribution, install a **Developer ID Application** certificate and its private key in Keychain. Create a notarization profile once by running `xcrun notarytool store-credentials pultkit-notary` and following the prompts. [Apple distribution and notarization instructions](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution)

```sh
PULTKIT_SIGNING_IDENTITY="Developer ID Application: Example (TEAMID)" \
PULTKIT_NOTARY_PROFILE="pultkit-notary" \
./package.sh --dmg
```

The script builds for Apple silicon and Intel, signs the app and disk image, then attaches and validates Apple's notarization ticket. After it succeeds, upload `PultKit-<version>-macos-universal.dmg` and its `.sha256` file from `dist/` to the matching GitHub Release. Omit `--dmg` to publish a ZIP instead. Keep signing credentials in Keychain or the release environment. Set `PULTKIT_SUPPORT_URL` to override the public Lava.top donation link.

## Regenerate the demo images

Build PultKit, then run the bundled demo renderer from the repository root. The four board images are encoded with `cwebp` from the WebP tools. The settings images use PNG.

```sh
./build.sh
renderer=build/PultKit.app/Contents/MacOS/PultKit

for view in board board-edit board-compact board-large; do
  case "$view" in
    board) set -- ;;
    board-edit) set -- --editing ;;
    board-compact) set -- --compact ;;
    board-large) set -- --large ;;
  esac
  "$renderer" --render-demo "build/$view.png" "$@" -AppleLanguages '(en)'
  cwebp -q 94 -sharp_yuv "build/$view.png" -o "docs/images/$view.webp"
done

"$renderer" --render-demo docs/images/settings.png --settings -AppleLanguages '(en)'
"$renderer" --render-demo docs/images/support.png --support -AppleLanguages '(en)'
```

## License

[MIT](LICENSE)
