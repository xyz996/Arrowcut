# Contributing

Thank you for helping. Small, focused changes are the easiest to look at.

## Reporting a bug

Say what you did, what happened and what you expected, with your macOS version and the version from **About Arrowcut**. If it is about certain footage, what the clips are like (length, size, frame rate, phone or camera) helps more than the clips themselves. Please don't post footage of people who haven't agreed to it.

## Changing the code

1. Build with `./build.sh` and run the tests with `./test.sh`. They paint their own clips, so you need no footage.
2. Format with `swift format -i -r Sources Tests`.
3. For anything about picking or arranging shots, also run the check for it from [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) on a folder of your own.
4. Say in the pull request what changes for the person using the app.

## What Arrowcut stands for

Changes should keep these promises:

- **It works offline.** Nothing is sent anywhere, and nothing is downloaded.
- **It never changes or deletes the original clips.**
- **It doesn't show the same moment twice** while there is something else to show.
- **It stays simple.** A good default is better than another option.
- **No packages.** What macOS offers has been enough so far.

Only add music, fonts or pictures whose license allows it, and name the license beside them.

By contributing you agree that your work is published under the [MIT license](LICENSE).
