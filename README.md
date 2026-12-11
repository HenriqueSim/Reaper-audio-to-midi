# Audio to MIDI for REAPER → MuseScore

A REAPER script that turns a recorded melodic part (voice, sax, guitar line, bass…) into sheet-music-friendly MIDI.

Select one audio track, run the action, and it will:

1. Detect the notes with **[Basic Pitch](https://github.com/spotify/basic-pitch)** (free, by Spotify).
2. Quantize and simplify them for notation: snap to a 16th grid, round to readable durations, and remove tiny rests.
3. Create a new track `<name> (MIDI)` below it, with **ReaSynth**, so you can hear the result.
4. Save `<project folder>/MIDI exports/<track name>.mid` for MuseScore.

You don't need any plugin on the audio track. The script reads the recorded audio files directly, so track FX are ignored, which is better for detecting notes.

## Setup (once)

### 1. Install Basic Pitch

**Windows**

1. Install **Python 3.11** from [python.org](https://www.python.org/downloads/release/python-3119/). On the first screen, tick **"Add python.exe to PATH"**.
2. Open PowerShell and run:
   ```
   py -3.11 -m pip install basic-pitch
   ```
3. Check it works: `basic-pitch --help` should print the help text.

**macOS**

```
python3.11 -m pip install basic-pitch
which basic-pitch
```
Copy the path that `which` prints. You will need it in step 2.

### 2. Add the script to REAPER

1. In REAPER, go to **Options → Show REAPER resource path in explorer/finder**, open the `Scripts` folder, and copy `AudioToMIDI.lua` into it.
2. Go to **Actions → Show action list → New action… → Load ReaScript…** and pick `AudioToMIDI.lua`.
3. Optional: assign it a shortcut, or add it to a toolbar.

On Windows, the script finds Basic Pitch by itself. If it doesn't (and always on macOS), get the full path:

- **Windows:** in PowerShell, run `(Get-Command basic-pitch).Source`
- **macOS:** run `which basic-pitch`

Then paste that path into `BASIC_PITCH` at the top of the script, for example:
```lua
local BASIC_PITCH = [[C:\Users\YOUR_NAME\AppData\Local\Python\pythoncore-3.11-64\Scripts\basic-pitch.exe]]
```

## Usage

1. **Set the project tempo to match the recording** (or record to the click). The quantizing uses REAPER's grid, so this matters most.
2. Select **one** audio track. If more than one is selected, the script stops with an error.
3. Run **Script: AudioToMIDI.lua** from the action list. REAPER freezes while Basic Pitch runs. The first run can take 10–30 s.
4. Open the `.mid` file in MuseScore (**File → Open**).

All unmuted audio items on the track are transcribed into one MIDI item.

## Settings

These are at the top of `AudioToMIDI.lua`:

| Setting | Default | Meaning |
|---|---|---|
| `INSTRUMENT` | `ReaSynth` | Plugin added to the MIDI track (any installed VSTi name) |
| `GRID` | `1/4` | Quantize grid in quarter notes: `1/4` = 16ths, `1/2` = 8ths (simpler score) |
| `MONOPHONIC` | `true` | One note at a time. Set to `false` for chords (piano, rhythm guitar) |
| `FILL_GAPS_UP_TO` | `1/2` | Rests up to an 8th note are removed by extending the previous note. `0` = off |
| `MIN_NOTE_MS` | `100` | Ignore detected notes shorter than this |

## Tips

- Use the cleanest, driest take you have, such as a DI guitar or a close-miked voice without reverb.
- If the score is still too busy, set `GRID = 1/2`. MuseScore's MIDI import panel can also quantize further.
- Octave jumps or wrong notes can happen. Fix them in REAPER's MIDI editor and export again with **File → Export project MIDI…**, or fix them in MuseScore.
