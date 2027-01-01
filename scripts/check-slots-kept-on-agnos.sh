#!/bin/sh
# Assert that the agnos target keeps a replaced slot for a while, and by the clock.
#
# ⛔ WHY A GATE AND NOT A TEST. One line switches the whole rule on, `var SETU_OLD_BY_TIME = 1;` in the agnos arm of
# src/client.cyr. With a 0 there agnos frees every replaced slot at the next present or poll, and a window loses its
# content while it is resized. kept_slot_test cannot see that in CI: it runs on Linux, where it sets the variable
# itself, and its check of the agnos arm counts only on agnos, for which CI does no more than build it.
#
# Method: leave out what agnos does not compile (`#ifndef CYRIUS_TARGET_AGNOS ... #endif`) and the comments. Of what
# remains, exactly one line may give the variable a value, and it has to be that one.
set -eu
cd "$(dirname "$0")/.."

WANT='var SETU_OLD_BY_TIME = 1;'
GOT=$(awk '
    /^[ \t]*#if/ {
        depth++
        if (!skip && $1 == "#ifndef" && $2 == "CYRIUS_TARGET_AGNOS") { skip = depth }
        next
    }
    /^[ \t]*#endif/ { if (skip == depth) { skip = 0 } depth--; next }
    skip { next }
    { sub(/#.*/, ""); sub(/^[ \t]+/, ""); sub(/[ \t]+$/, "") }
    /SETU_OLD_BY_TIME[ \t]*=[^=]/ { print }
' src/*.cyr)

if [ "$GOT" != "$WANT" ]; then
    echo "FAIL: on agnos a replaced slot is not kept by the clock."
    echo "  wanted, once:   $WANT"
    echo "  agnos compiles: ${GOT:-no such line}"
    exit 1
fi
echo "slots-kept-on-agnos: clean — agnos keeps a replaced slot by the clock"
