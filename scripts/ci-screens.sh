#!/bin/bash
# Opens each screen on the iPhone Duo with made-up series and takes pictures of both displays.
APP=build/dd/Build/Products/Debug-iphonesimulator/Eggiku.app
OUT=build/out
ID=$(xcrun simctl list devices available -j | python3 -c "
import json,sys
d=json.load(sys.stdin)['devices']
print([x['udid'] for r in sorted(d) for x in d[r] if x['name']=='iPhone Duo'][-1])")
xcrun simctl boot "$ID"; xcrun simctl bootstatus "$ID" -b > /dev/null
xcrun simctl install "$ID" "$APP" || exit 1
xcrun simctl status_bar "$ID" override --time 9:41 --batteryLevel 100 --batteryState charged
shot() { # name, display
  xcrun simctl io "$ID" screenshot --type=png --display=$2 --mask=black $OUT/$1.png 2>> $OUT/shots.txt
  sips -s format jpeg -s formatOptions 70 -Z 1100 $OUT/$1.png --out $OUT/$1.jpg > /dev/null 2>&1; rm -f $OUT/$1.png
}
open_app() { xcrun simctl launch --terminate-running-process "$ID" app.eggiku.phone "$@" > /dev/null; }
open_app -demo library; sleep 8
# The simulator starts folded, so these are the outer display.
for screen in library select search categories sort scrolled series about source reader end options new history historylog historypage browse settings; do
  open_app -demo $screen; sleep 5; shot folded-$screen 1
done
for color in grey red purple green; do
  for screen in library series options settings; do open_app -demo $screen -glass $color; sleep 4; shot folded-$screen-$color 1; done
done
# The main transitions, as sheets of the frames that differ.
xcrun simctl io "$ID" recordVideo --codec=h264 --display=1 --force build/tour.mp4 2>> $OUT/shots.txt & REC=$!
sleep 2; open_app -demo tour; sleep 57; kill -INT $REC; wait $REC
swift scripts/frames.swift build/tour.mp4 $OUT > $OUT/tour.txt 2>&1
mkdir -p build/motion
xcrun simctl io "$ID" recordVideo --codec=h264 --display=1 --force build/motion.mp4 2>> $OUT/shots.txt & REC=$!
sleep 2; open_app -demo historytour; sleep 48; kill -INT $REC; wait $REC
swift scripts/frames.swift build/motion.mp4 build/motion > $OUT/motion.txt 2>&1
for f in build/motion/*.jpg; do [ -f "$f" ] && mv "$f" "$OUT/motion-$(basename "$f")"; done
exit 0
