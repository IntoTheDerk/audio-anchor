# AudioAnchor

I got frustrated with my Mac constantly changing audio devices every time a monitor woke up, a webcam plugged in, or Bluetooth reconnected — so I built this to help.

**AudioAnchor** is a lightweight, zero-dependency native macOS menu bar app that locks your **Output** and **Input** audio devices to an ordered priority queue, gives you a quick floating popup with timed overrides when you actually *want* to switch manually, and optionally mutes your speakers when your headphones disconnect.

---

## Features

- **Output & Input Priority Queues**
  - Rank your audio devices from top to bottom (for example: Bluetooth headphones → built-in speakers → USB interface → monitor audio, and dedicated desk mic → USB mic → headset mic).
  - Whenever your top available device connects or wakes up, AudioAnchor immediately makes it the default.
  - Devices with identical names (e.g. dual DisplayPort/HDMI inputs on a monitor) are tracked by their CoreAudio device UID so they never collide.

- **Movable `New / Unknown Devices` Slot**
  - A special **New / Unknown Devices** tier lives inside each priority list.
  - Put it at the **bottom** if new devices should never hijack your audio, in the **middle** if new gear should beat built-in speakers but not your headphones, or at the **top** if newly plugged-in gear should win immediately.
  - Any currently connected unknown device appears right under that tier with a one-click **Pin** button to promote it into your permanent list.

- **Timed Manual Overrides (`15 min`, `30 min`, `1 hr`, `Until I change back`)**
  - When macOS switches devices because hardware plugged in or woke up, AudioAnchor snaps back silently — no annoying popup.
  - When **you** manually switch devices in Control Center, System Settings, or another app, a small floating prompt pops up near the menu bar asking how long to keep the change:
    - **15 min**
    - **30 min**
    - **1 hr**
    - **Until I change back**
    - Or **Revert** immediately (it auto-reverts after 15s by default if you ignore it).
  - If a higher-priority device reconnects later while an override is active, AudioAnchor automatically clears the override and re-anchors to your preferred device.
  - You can also trigger any timed override directly from the menu bar popover.

- **Auto-Mute on Headphone Disconnect**
  - If your Bluetooth headphones (or any flagged output device) disconnect, AudioAnchor switches to your next-highest output and immediately **mutes** it so audio doesn't blast across the room.
  - A small toast pops up with a one-click **Unmute** button in case you actually wanted speakers right away.

- **Native & Lightweight**
  - Pure Swift + CoreAudio + SwiftUI (`LSUIElement` menu bar app, no Electron, no third-party dependencies).
  - Event-driven via CoreAudio property listeners (no background polling loop when idle).

---

## Requirements

- macOS 13.0 (Ventura) or later
- Xcode Command Line Tools / Swift 5.10+ (to build from source)

---

## Install

```bash
git clone https://github.com/IntoTheDerk/audio-anchor.git
cd audio-anchor
./scripts/install.sh
```

This builds a release `AudioAnchor.app` bundle, copies it to `~/Applications/AudioAnchor.app`, installs a `LaunchAgent` at `~/Library/LaunchAgents/com.intothederk.audioanchor.plist`, and starts it immediately.

On first launch, AudioAnchor creates your initial config at:

```
~/Library/Application Support/AudioAnchor/config.json
```

It seeds your currently active output and input devices at the top of each queue so you can reorder them from the menu bar icon right away.

### Build Only (without installing LaunchAgent)

```bash
./scripts/build-app.sh
open dist/AudioAnchor.app
```

### Uninstall

```bash
./scripts/uninstall.sh
```

Pass `--purge` to also delete `~/Library/Application Support/AudioAnchor`:

```bash
./scripts/uninstall.sh --purge
```

---

## Configuration

You can manage everything from the menu bar popover UI, or edit `~/Library/Application Support/AudioAnchor/config.json` directly:

- `enabled` (`true`/`false`) — global pause/resume toggle.
- `enforceOutput` / `enforceInput` — independently lock output and input devices.
- `syncSystemAlertOutput` — keeps macOS system alert sounds (`Sound Effects`) synced to your active output device.
- `outputPriority` / `inputPriority` — ordered array of `{ "type": "device", "uid": "...", "cachedName": "...", "transport": "..." }` entries plus `{ "type": "unknownDevices" }`.
- `muteOnDisconnectEnabled` / `muteOnDisconnectAllBluetooth` / `muteOnDisconnectDeviceUIDs` — controls automatic muting when headphones disconnect.
- `reassertOnHigherPriorityConnect` — clears an active override when a higher-priority device reconnects.
- `promptAutoRevertSeconds` — how long the manual-change popup waits before reverting (default `15`).
- `topologyGraceWindowSeconds` — window after hardware connect/disconnect events treated as OS auto-switching rather than manual intent (default `2.5`).

---

## FAQ

### Can it do the same for cameras?
Not reliably across macOS apps. Unlike CoreAudio (which has a real system-wide default output and input device), macOS does not enforce a single global default camera across FaceTime, Zoom, Chrome, Meet, and Slack. Most modern apps use `AVCaptureDevice` discovery and remember their own last-used camera independently, so a background daemon cannot reliably override them system-wide.

### Why does my Bluetooth headset audio sound muffled when a mic isn't locked?
macOS often auto-selects a Bluetooth headset's built-in microphone when a call or mic-using app starts, forcing Bluetooth into low-bandwidth HFP/SCO call mode instead of high-quality A2DP playback. Locking your **Input** to a dedicated desk or virtual mic (like a USB mic or Krisp) keeps your Bluetooth headphones in clean stereo mode at all times.

---

## Tests

```bash
swift test
```

## License

[MIT](LICENSE)
