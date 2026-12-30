# Arrowcut

**A folder of raw clips in, a finished video out.** Arrowcut is a Mac app that watches your footage, picks the best moments, cuts them to music, colors them, and writes the title, description and tags for YouTube.

It runs entirely on your Mac: no account, no upload, no internet. Your original clips are only read, never changed.

![The storyboard, with every shot of the film and all clips beside it](docs/images/storyboard.png)

## What it does

- **Picks the shots.** It looks for key moments, leaves out dark clips, the camera facing the ground and people setting up, and never shows the same moment twice while there is something else. It knows archery and riding best, and works with any footage.
- **Cuts to the music.** Five styles: Epic trailer, Fast reel, Slow cinematic, Natural sound and Vlog. From 5 seconds to 5 hours.
- **Lets you decide.** Drag shots to another place and the music follows. Swap, pin, remove, cut from-to, slow down, speed up, undo.
- **Finishes the job.** Color looks, slow motion, opening title, end card with your logo, landscape and vertical video, thumbnails, and text for YouTube and Shorts.

![Choosing a look and a style](docs/images/options.png)

## Install

You need macOS 26 or later and Xcode 26 or later. Then, in Terminal:

```bash
git clone https://github.com/xyz996/Arrowcut.git
cd Arrowcut
./build.sh
open Arrowcut.app
```

Building takes about a minute. There is nothing else to install.

## Use

1. Choose the folder with your clips.
2. Pick a look, a style and a length, and press **Start**.
3. Check the shots on the storyboard, and press **Make Video**.

The results are in `output/<date and time>/` inside your folder. The [guide](docs/GUIDE.md) explains everything else.

No footage at hand? Let the app paint some, and open that folder:

```bash
Arrowcut.app/Contents/MacOS/Arrowcut --demo ~/Movies/Demo
```

## Good to know

- It is made and tested on a Mac with Apple silicon. Intel Macs are untested.
- With Apple Intelligence turned on, the titles and descriptions are written by the model on your Mac. Without it they are simpler.
- Your storyboards are kept in `~/Library/Application Support/Arrowcut`.

## Contributing

Bug reports and pull requests are welcome, see [CONTRIBUTING.md](CONTRIBUTING.md). [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) shows where things are in the code. Changes are listed in the [changelog](CHANGELOG.md).

## License

The code is under the [MIT license](LICENSE). The three bundled songs are by Kevin MacLeod (incompetech.com) under [CC BY 4.0](Resources/MUSIC.md): if you publish a video with them, keep the credit Arrowcut writes into its description.

Made with love by Abdulrahman Gharaibeh.
