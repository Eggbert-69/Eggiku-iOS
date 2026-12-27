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
for screen in library series reader options new search settings; do
  open_app -demo $screen; sleep 5; shot $screen 3
done
shot outer 1
for color in grey red purple green; do open_app -demo series -glass $color; sleep 4.5; shot series-$color 3; done
for screen in library series reader; do open_app -demo $screen -turn yes; sleep 6; shot $screen-wide 3; done

# Can this simulator be folded from a script?
{
  echo "== power"; xcrun simctl io "$ID" screenConfig --display=3 power off; sleep 4
  shot folded-try 1
  xcrun simctl io "$ID" screenConfig --display=3 power on
  DEV=$(xcode-select -p); echo "== apps"; ls "$DEV/Applications" "$DEV/../Applications"
  echo "== tools"; ls "$DEV/usr/bin" | grep -iE 'sim|device|hub'
  xcrun devicectl help 2>&1 | head -40
  echo "== hinge"
  grep -rlaiE 'hinge' "$DEV/Applications" "$DEV/../Applications" "$DEV/../SharedFrameworks/"*Sim* "$DEV/Library/PrivateFrameworks" /Library/Developer/PrivateFrameworks/CoreSimulator.framework 2>/dev/null | head -30
} > $OUT/fold.txt 2>&1
while read -r f; do [ -f "$f" ] && { echo "## $f"; strings -a "$f" 2>/dev/null | grep -iE 'hinge|foldState|posture' | sort -u | head -40; }; done < <(sed -n '/== hinge/,$p' $OUT/fold.txt | tail -n +2) > $OUT/hinge.txt
exit 0
