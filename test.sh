#!/bin/zsh
# Runs the tests. They paint their own clips, so no footage is needed. Takes about half a minute once it is built.
# Optimized, because looking at video in a debug build takes many times longer.
cd "$(dirname "$0")"
exec swift test -c release -Xswiftc -enable-testing --scratch-path .build/tests "$@"
