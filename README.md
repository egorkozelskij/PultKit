<p align="center">
  <img src="Assets/spaceboard-icon.png" width="104" height="104" alt="Spaceboard app icon">
</p>

# Spaceboard

**English** · [Русский](README.ru.md) · [简体中文](README.zh-Hans.md)

**One board for Spaces across every display.**

[Build and install](#install) · [Keyboard and gestures](#use-the-board) · [Support](#settings-and-support)

Spaceboard puts macOS desktops and full-screen windows on one two-dimensional board. The layout is shared across displays, so a Space keeps its place on the board when macOS moves it to another monitor. Use the board with the mouse, the keyboard, or a trackpad gesture assigned in BetterTouchTool.

![Spaceboard grid with example workspaces across a built-in and an external display](docs/images/board.png)

*The example layout uses macOS app icons and fictional display names.*

## What it does

- Shows spaces from all connected displays together. Display names are optional on each card.
- Saves your arrangement locally. Drag a card to a new cell or swap two occupied cells. The app preserves placements for temporarily unavailable Spaces.
- Opens a searchable palette from the menu bar, `⌥⇧⌘M`, or the local URL `spaceboard://show`.
- Optionally takes over `⌘Tab` to navigate the board. Tap once to return to a recent app or Space. Hold Command and tap Tab to advance in reading order. Hold Tab to repeat, use the arrows to move in two dimensions, then release Command to switch.
- Enable `⌃Tab` in **Settings → Shortcuts** to return to the last app without opening the board. Both quick shortcuts remember windows and prefer a recent window on the current display if the last window is already visible on another display.
- Lets you record a global keyboard shortcut for any Space. You can give a familiar workspace a shortcut such as `⌘1`, or pick a combination that avoids conflicts with shortcuts you already use.
- Supports English, Russian, and Simplified Chinese.
- Runs locally and is free to use. It has no account requirement, advertising, or telemetry. GitHub and donation links open only when you choose them.

Spaceboard arranges *cards*. It leaves the order of native Spaces in Mission Control intact.

## Install

The source builds with Swift 6 and the macOS SDK included with Xcode 16 or newer. The deployment target is macOS 15. The initial workflow was exercised on Apple silicon with macOS 27.2 and two displays. macOS versions expose Spaces differently, especially through Mission Control. Check the behavior on your version before replacing an existing switcher.

### Install from a disk image

1. Download `Spaceboard-<version>-macos-universal.dmg` if it is listed in [GitHub Releases](https://github.com/egorkozelskij/egorkozelskij-mac-spaceboard/releases). The disk image works on Apple silicon and Intel Macs running macOS 15 or later.
2. Open the DMG and drag Spaceboard onto the Applications shortcut. If you are updating, quit Spaceboard before replacing the installed copy.
3. Eject the disk image and open Spaceboard from Applications.

For releases that provide source archives, use the local build steps below.

### Build locally

```sh
git clone https://github.com/egorkozelskij/egorkozelskij-mac-spaceboard.git
cd egorkozelskij-mac-spaceboard
./build.sh
ditto build/Spaceboard.app /Applications/Spaceboard.app
open /Applications/Spaceboard.app
```

The build produces `build/Spaceboard.app` for the current machine. Copy the application to `/Applications` and open that copy before configuring its permissions. Quit the old copy before replacing an installed app. There are no package dependencies.

### First launch

1. Open Spaceboard from Applications. It shows Settings on first launch and adds a grid icon to the menu bar.
2. In **Settings → General**, check **Control your Mac**. In **System Settings → Privacy & Security**, enable Spaceboard in **Accessibility** or **Device Control and Data Access**, depending on your macOS version. This lets it switch Spaces. Approve Input Monitoring if your version asks for it when you enable global shortcuts.
3. Choose **Settings → Shortcuts → Use ⌘Tab for Spaces** when ready to try it. If another switcher handles the same key combination, disable that binding or quit the other switcher first.
4. Spaceboard registers to open at login on first launch. macOS may ask you to allow it in Login Items. You can turn it off in **Settings → General**.

Rebuilding with a local ad hoc signature can invalidate a previously granted macOS permission. Remove and add the current app again if its permission is shown as enabled but Spaceboard still asks for it.

Choose the app’s language in **System Settings → General → Language & Region → Applications** and reopen Spaceboard.

## Use the board

| Action | Control |
| --- | --- |
| Open the board | Choose **Open board** in the menu bar, press `⌥⇧⌘M`, or open `spaceboard://show` |
| Jump to a known Space | Type part of its name or display name and press Return |
| Move the selection | Use arrows, Tab, or Shift+Tab |
| Switch | Click a card or press Return |
| Dismiss | Press Esc or click outside the palette |
| Rearrange or assign a shortcut | Choose the sliders button, then drag a card or click it. **Move** lets you select the destination directly |
| Set a shortcut | In edit mode, click the card, then press the desired keys. Include Command, Option, or Control |
| Remove a shortcut | In edit mode, select the card and choose **Remove shortcut** |

### Open the board with a four-finger swipe

In **Settings → Trackpad**, enable **Allow gestures from BetterTouchTool** and copy the Spaceboard URL. In [BetterTouchTool](https://folivora.ai/), assign **Four Finger Swipe Up** to **Open URL**, with `spaceboard://show` as the URL. If Mission Control also opens, disable its four-finger-up gesture in **System Settings → Trackpad → More Gestures**. The regular horizontal macOS swipe can still be used.

### Multiple displays

The board holds one set of coordinates, independent of display. To show where each Space currently lives, enable **Show display names on cards** in **Settings → General**. The app makes a best-effort match when a single full-screen window for an app is recreated. Multiple recreated full-screen windows from the same app may need to be arranged again. For predictable native switching with two monitors, enable **Displays have separate Spaces** in macOS Mission Control settings.

Keyboard shortcuts activate the target full-screen app or use macOS’s Control+arrow navigation. If a keyboard jump fails, Spaceboard shows the selected card. Clicking that card can fall back to Mission Control. Spaceboard uses read-only SkyLight calls to list Spaces and standard input or Accessibility to switch. A macOS update can change those interfaces.

## Settings and support

Open **Settings** from the grid icon in the menu bar, the gear in the palette, or the Spaceboard app in Applications. Choose a section in the left sidebar. **General** has permissions, login launch, and display labels, which are hidden by default. In **Shortcuts**, record a global shortcut for opening the board and toggle ⌘Tab and per-Space shortcuts independently. In **Trackpad**, manage the gesture integration. Keyboard and gesture access can be used together. **Support** links to GitHub and to the creator’s Lava.top page for optional tips.

<!-- support-links:start -->
[★ Star Spaceboard on GitHub](https://github.com/egorkozelskij/egorkozelskij-mac-spaceboard) · [♡ Send a tip on Lava.top](https://app.lava.top/egorkozelskij)
<!-- support-links:end -->

![Spaceboard Support tab](docs/images/support.png)

*The palette preview uses fictional workspaces and macOS app icons. The Support preview shows the locally built Settings tab.*

Your layout is stored in `~/Library/Application Support/Spaceboard/board.json`. On the first run, Spaceboard can read an existing local MacGrid arrangement to seed the board. There is no dependency on MacGrid, and the original settings are left in place.

## Release packaging

Run `./package.sh --dmg --local` to build a universal, ad hoc signed DMG for local verification. The file name ends in `-universal-local.dmg`. Run `./package.sh --local` for a local ZIP.

For public distribution, install a **Developer ID Application** certificate and its private key in Keychain. Create a notarization profile once by running `xcrun notarytool store-credentials spaceboard-notary` and following the prompts. [Apple distribution and notarization instructions](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution)

```sh
SPACEBOARD_SIGNING_IDENTITY="Developer ID Application: Example (TEAMID)" \
SPACEBOARD_NOTARY_PROFILE="spaceboard-notary" \
./package.sh --dmg
```

The script builds for Apple silicon and Intel, signs the app and disk image, then attaches and validates Apple's notarization ticket. After it succeeds, upload `Spaceboard-<version>-macos-universal.dmg` and its `.sha256` file from `dist/` to the matching GitHub Release. Omit `--dmg` to publish a ZIP instead. Keep signing credentials in Keychain or the release environment. Set `SPACEBOARD_SUPPORT_URL` to override the public Lava.top donation link.

The README preview can be regenerated with:

```sh
build/Spaceboard.app/Contents/MacOS/Spaceboard --render-demo docs/images/board.png
build/Spaceboard.app/Contents/MacOS/Spaceboard --render-demo docs/images/support.png --support -AppleLanguages '(en)'
```

## License

[MIT](LICENSE)
