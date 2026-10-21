#!/bin/sh
# Build the nudge binary. Compiles to a temp file first so a failed build never replaces a working one.
set -e
cd "$(dirname "$0")"
swiftc -O -swift-version 5 Nudge.swift -o nudge.new
mv nudge.new nudge
