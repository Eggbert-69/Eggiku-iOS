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
for screen in library series reader options new search settings; do
  open_app -demo $screen; sleep 5; shot folded-$screen 1
done
for color in grey red purple green; do open_app -demo library -glass $color; sleep 4; shot folded-library-$color 1; done
# Try to reach the inner display without a hinge control.
cfg() { xcrun simctl io "$ID" screenConfig "$@" >> $OUT/unfold.txt 2>&1; }
cfg --display=1 power off; sleep 3; open_app -demo library; sleep 6; shot try-inner 3
cfg --display=1 power on; sleep 2
cfg --display=1 geometry 2007x2853@3; sleep 3; open_app -demo library; sleep 6; shot try-size 1
exit 0
