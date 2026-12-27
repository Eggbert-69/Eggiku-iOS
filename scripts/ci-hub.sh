#!/bin/bash
# Looks for a way to show the app on the simulated Duo's inner display.
OUT=build/out
t() { perl -e 'alarm shift; exec @ARGV' "$@"; }
ID=$(xcrun simctl list devices booted -j | python3 -c "
import json,sys
d=json.load(sys.stdin)['devices']
print([x['udid'] for r in d for x in d[r] if x['name']=='iPhone Duo'][-1])")
dc() { echo "##### $*"; t 30 xcrun devicectl device "$@" --device "$ID"; }
{
  for c in "orientation set" "orientation rotate" "appResize start" "appResize set"; do t 25 xcrun devicectl help device $c; done
  dc orientation get; dc info appResize
  xcrun simctl launch --terminate-running-process "$ID" app.eggiku.phone -demo library
  dc appResize start; sleep 4; dc info appResize; dc info displays
} > $OUT/hub-help.txt 2>&1
xcrun simctl io "$ID" screenshot --type=jpeg --display=1 $OUT/hub-outer.jpg
xcrun simctl io "$ID" screenshot --type=jpeg --display=3 $OUT/hub-inner.jpg
exit 0
