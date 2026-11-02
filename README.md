<img src="docs/icon.png" width="64" alt="">

# MicPin

A tiny macOS menu bar app that keeps Bluetooth headphones in high-quality mode by pinning the default input to the built-in mic, and logs which app knocked them into headset mode when it happens anyway.

Requires macOS 14.2+. No dependencies.

## Why headphones drop to "phone quality"

Bluetooth headphones have two profiles:

- **A2DP** — stereo, 44.1/48 kHz, playback only.
- **HFP** — mono, ~16 kHz, playback + mic.

When the headphones' mic is needed, macOS switches the whole device to HFP, so music and video drop to call quality too. macOS also makes the headphones the default input when they connect, so any app that opens the default input (voice assistants, chat apps, browser tabs) triggers the switch. In practice the output can stay in HFP for as long as the headphones' mic is the default input, even with no app recording.

MicPin moves the default input back to the built-in mic whenever it becomes a Bluetooth device. Apps that open the default input then use the built-in mic and the headphones stay in A2DP. If HFP still happens, an app opened the headphones' mic directly; MicPin records which one.

## Install

```sh
make install                      # build and install to ~/Applications, then launch
make install PREFIX=/Applications
make uninstall
make dump                         # print devices, HFP status and mic users; changes nothing
```

The app is ad-hoc signed. If Gatekeeper complains on first launch, right-click the app and choose Open.

## Use

Menu bar icon: a waveform with two peaks = stereo (A2DP); a single peak = dropped to mono (HFP: Bluetooth output at ≤ 24 kHz or 1 channel); faded = output is not Bluetooth.

The menu shows:

- apps currently capturing audio input
- input and output device pickers
- **Pin Input to Built-in Mic** (on by default; choosing a Bluetooth mic from the menu turns it off)
- **Launch at Login** (enabled on first launch from an Applications folder)
- recent HFP drops

Events are appended to `~/Library/Logs/MicPin.log` as tab-separated lines:

```
2026-01-01 12:00:00	INPUT-RESTORED	My Headphones	-> MacBook Pro Microphone
2026-01-01 12:05:00	HFP	My Headphones 16kHz 1ch	mic: Some App (com.example.someapp)
```

`mic: (none)` means no process was capturing input around the switch.

## License

MIT
