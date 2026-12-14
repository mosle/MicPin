<img src="docs/icon.png" width="64" alt="">

# MicPin

A tiny macOS menu bar app that keeps Bluetooth headphones in high-quality mode by keeping the default input off Bluetooth mics, and logs which app knocked them into headset mode when it happens anyway.

Requires macOS 14.2+. No dependencies.

## Why headphones drop to "phone quality"

Bluetooth headphones have two profiles:

- **A2DP** — stereo, 44.1/48 kHz, playback only.
- **HFP** — mono, ~16 kHz, playback + mic.

When the headphones' mic is needed, macOS switches the whole device to HFP, so music and video drop to call quality too. macOS also makes the headphones the default input when they connect, so any app that opens the default input (voice assistants, chat apps, browser tabs) triggers the switch. In practice the output can stay in HFP for as long as the headphones' mic is the default input, even with no app recording.

By default MicPin moves the default input back to the last other mic it saw in use since launch (or the built-in mic) whenever it becomes a Bluetooth mic; each Bluetooth device can be set otherwise. Apps that open the default input then use that mic and the headphones stay in A2DP. This also keeps a multipoint headset connected to your phone: the call profile the Mac would open for the headset's mic can take the headset over. If HFP still happens, an app opened the headphones' mic directly; MicPin records which one.

## Install

Download `MicPin-<version>.dmg` from [Releases](https://github.com/mosle/MicPin/releases), open it and drag MicPin to Applications. A `.zip` of the same app is there too. Release builds are universal, signed with a Developer ID and notarized.

To build from source:

```sh
make install                      # build and install to ~/Applications, then launch
make install PREFIX=/Applications
make uninstall
make dump                         # print devices, HFP status and mic users; changes nothing
```

Builds from source are ad-hoc signed. If macOS blocks the first launch of a copy that came from elsewhere, open System Settings > Privacy & Security and choose Open Anyway.

## Release

The DMG window is laid out by Finder, so the first release may ask to let the terminal control Finder. Needs a Developer ID Application certificate in the keychain, notary credentials stored once with `xcrun notarytool store-credentials MicPin-notary`, and the GitHub CLI signed in (`gh auth login`) with push access to the repository.

```sh
# bump CFBundleShortVersionString in Resources/Info.plist and commit, then:
make release                      # universal build, sign, notarize, staple -> build/MicPin-<version>.dmg and .zip
make publish                      # tag the released commit v<version>, push the tag, create the GitHub release with both
```

## Use

Menu bar icon: a waveform with two peaks = stereo (A2DP); a single peak = dropped to mono (HFP: Bluetooth output at ≤ 24 kHz or 1 channel); faded = output is not Bluetooth. A small mic in the bottom-right corner = the default input is a Bluetooth mic. A dot in the top-right corner = a device set to disconnect keeps reconnecting.

The menu shows:

- apps currently capturing audio input
- input (mic icon) and output (speaker icon) device pickers; a guarded Bluetooth device shows its guard icon there too
- **Bluetooth Default** — what applies to every Bluetooth audio device that has no setting of its own, including ones paired later. **Keep Mic Off** (the default) keeps them all off input, which is what keeps headphones in A2DP.
- **Keep Off This Mac** — paired Bluetooth audio devices. Each one can **Use Default** or take its own setting; the row's icon shows what applies (speaker = output kept off, mic = input kept off, both icons = disconnected), and "default" marks a device that follows the default:
  - **Allow on This Mac** — no guard: use this for a Bluetooth mic you do want on the Mac.
  - **Keep Sound Off** — when the device becomes the default output, output goes back to the last other device in use since MicPin started, or else to the built-in speakers; with neither, it stays. The link stays up, so a multipoint headset keeps playing your phone.
  - **Keep Mic Off** — when the device becomes the default input, input goes back to the last other mic in use since MicPin started (such as a USB mic), or else to the built-in mic; with neither, it stays. Use this for a multipoint headset whose mic would otherwise start a call with the Mac and take the headset away from your phone.
  - **Keep Both Off** — the Bluetooth link is closed whenever the device connects (at once on connect, and checked every 2 s), so headphones in use on your phone stay there. Use this for headphones that connect to one host at a time, such as AirPods. It is a per-device setting only, never the default, so a newly paired headset can always connect. If the device comes back 3 times within a minute, MicPin marks it as a reconnect loop: the menu bar icon gets a dot, the menu says how often it is being cut, and the wait between disconnects grows (10 s, 30 s, 60 s). It goes back to normal after the device stays off for 5 minutes.

  Picking a guarded device in the Input or Output menu lifts that device's guard for that direction only (its other settings and every other device stay as they are). MicPin tells devices apart by the address in their audio device ID, or else by a name only one paired device has; a Bluetooth device it can't tell apart always gets the default, and can't be picked in a direction the default keeps off: change Bluetooth Default to use it. A headset's mic can't be used on the Mac while its sound plays from another device: opening the mic starts a call (HFP) with the Mac, which takes over the headset. Asks for Bluetooth permission the first time.
- **Launch at Login** (enabled on first launch from an Applications folder)
- recent HFP drops

Events are appended to `~/Library/Logs/MicPin.log` as tab-separated lines:

```
2026-01-01 12:00:00	INPUT-RESTORED	My Headphones	-> MacBook Pro Microphone
2026-01-01 12:05:00	HFP	My Headphones 16kHz 1ch	mic: Some App (com.example.someapp)
2026-01-01 12:10:00	BT-BLOCKED	My Earbuds	disconnected from this Mac
2026-01-01 12:10:30	BT-LOOP	My Earbuds	3 reconnects in 60 s; retrying every 10 s
2026-01-01 12:20:00	OUTPUT-RESTORED	My Headset	-> MacBook Pro Speakers
```

`mic: (none)` means no process was capturing input around the switch.

## License

MIT
