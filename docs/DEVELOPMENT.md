# How it is built

Arrowcut is one Swift package without dependencies. SwiftUI draws the window, AVFoundation reads and writes video, Vision and Core Image look at pictures and color them, and Accelerate does the sound.

## From a folder to a video

1. **Watch.** `Analyzer` looks at every clip four times a second. `Action` finds key moments in that, `Release` the instant an arrow is let go, and `Voice` where somebody speaks.
2. **Read the music.** `Music` finds the beats and the drop. `Score` cuts a song to a length by joining it where it repeats itself.
3. **Choose the shots.** `Editor` lays the cuts on the beats and `Board` fills them with the best takes. `Vlog` does this for a whole day in order.
4. **Decide.** The storyboard changes the `Board`. `Preview` plays it straight from the clips.
5. **Make it.** `Renderer` draws the pictures, `Mixer` the sound, and `Kit` writes the text for YouTube. `Pipeline` runs all of this in order.

## Where things are

| Folder | What is in it |
|---|---|
| `App` | The window: start, options, progress, About. `AppModel` holds what it shows, `Store` saves storyboards |
| `Storyboard` | The storyboard, the clip library, the cutting bar and the preview |
| `Footage` | Looking at and listening to clips |
| `Film` | Which shot comes when: settings, takes, cuts, music |
| `Output` | Color, titles, picture, sound, files and text |
| `Checks` | The commands for Terminal, the checks behind them, and the demo clips |

Two words that come up often: a **take** is a piece of a clip chosen for the film, and a **slot** is its place on the storyboard.

## Tests

`./test.sh` paints a few clips, makes storyboards in every style, changes them in every way, and makes a finished video. It takes about half a minute once it is built. `./test.sh --filter RuleTests` runs only one group.

`swift test` works too, but takes several minutes, because looking at video is slow in a debug build.

## Checks with real footage

The tests can't tell whether a film is any good. For that there are commands that work on a folder of your own:

```bash
Arrowcut.app/Contents/MacOS/Arrowcut --help
```

| After a change to | Run |
|---|---|
| Picking shots | `--pick <folder> 20,45,240 --decide`, and `--sheet <folder>` with it for a picture of every film |
| The storyboard's rules | `--pick <folder> 45 --decide` |
| Music | `--music-check -v`, and `--steady` |
| Slow motion and time-lapse | `--speeds <folder> --out <folder>`, `--bends <folder>`, `--releases <folder> --out <folder>` |
| Titles | `--titles <clip> <logo> <picture>` |
| Preview, picture or sound | `--preview <folder> 20` |
| Saving | `--keep-check <folder> <work folder>` |

Useful with `--pick`: `--only vlog,epic` leaves the other styles out, and `--seen <file>` watches the footage only once.

Everything that makes a video writes an `output` folder into the footage folder, so use a copy of your clips.

### The window

This clicks and drags through the app by itself and saves a picture of every screen. The window stays behind the others.

```bash
Arrowcut.app/Contents/MacOS/Arrowcut --snap <pictures> --store <storyboards> --open <footage> --auto
```

`--store` keeps test storyboards apart from your own. These go with `--auto` and try one part: `--arrange-only` (moving shots), `--cut-only` (library and cutting), `--speeding` (slow motion), `--moments` (slow-mo on release and titles), `--custom "4 min" vlog` (lengths), and `--leave` followed by a new start with `--continue` (saving).

## Good to know

- **Storyboards outlive versions.** `Settings` and `Board.State` are saved as JSON. New fields need a default, and old files have to stay readable.
- If you change how clips are watched or judged, raise `Footage.version` in `Store.swift`. Otherwise saved folders keep the old judgement.
- **The same settings have to give the same film.** Break ties when sorting, and don't rely on the order of a dictionary.
- The version number is at the top of `build.sh`.
- `Resources/contact.txt` can hold a phone number for the About window of your own builds. Git ignores it.
