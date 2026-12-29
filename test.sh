#!/bin/zsh
# Tests scanning and cleaning in a temporary home folder. Your own files are not touched.
set -e
cd "${0:A:h}"
T=$(mktemp -d /private/tmp/raccooncleaner-test.XXXXXX)
trap 'rm -rf "$T"' EXIT
swiftc -swift-version 5 Sources/Stats.swift Sources/Scan.swift Tests/main.swift -o "$T/test"
mkdir "$T/home"
CFFIXED_USER_HOME="$T/home" "$T/test"
