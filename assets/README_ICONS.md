# README (Icons)

To generate new icons:

1. Update the `psd/` files you need.
2. Export as you wish, to this directory.

## App icons

```bash
$ npm run tauri icon -p ./assets/icon.png

# Commit!
```

## Sound cues

1. Bounce the audio.
2. This may include a silent audio tail, which you need to trim:

```bash
f=assets/sound_mute.mp3
ffmpeg -i "$f" \
  -af "silenceremove=start_periods=1:start_threshold=-60dB,areverse,silenceremove=start_periods=1:start_threshold=-60dB,areverse" \
  -ar 48000 -ac 2 -b:a 160k \
  trimmed.mp3 && mv trimmed.mp3 "$f"
```