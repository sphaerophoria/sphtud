#!/usr/bin/env bash

set -ex

zig fmt src build.zig build --check

zig build
./zig-out/bin/sphtud_test
