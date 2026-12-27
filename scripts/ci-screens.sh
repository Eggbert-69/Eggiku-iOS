#!/bin/bash
# Opens each screen on the iPhone Duo with made-up series and takes pictures.
APP=build/dd/Build/Products/Debug-iphonesimulator/Eggiku.app
OUT=build/out
ID=$(xcrun simctl list devices available -j | python3 -c "
import json,sys
d=json.load(sys.stdin)['devices']
print([x['udid'] for r in sorted(d) for x in d[r] if x['name']=='iPhone Duo'][-1])")
xcrun simctl boot "$ID"; xcrun simctl bootstatus "$ID" -b > /dev/null
xcrun simctl install "$ID" "$APP" || exit 1
xcrun simctl io "$ID" enumerate > $OUT/displays.txt 2>&1
xcrun simctl help > $OUT/simctl.txt 2>&1
xcrun simctl io help > $OUT/simctl-io.txt 2>&1
xcrun simctl ui "$ID" > $OUT/simctl-ui.txt 2>&1
for screen in library series reader options new search settings; do
  xcrun simctl launch --terminate-running-process "$ID" app.eggiku.phone -demo $screen > /dev/null
  sleep 6
  xcrun simctl io "$ID" screenshot --type=jpeg $OUT/$screen.jpg 2>> $OUT/shots.txt
done
xcrun simctl spawn "$ID" launchctl list | grep -i eggiku > $OUT/running.txt
cp ~/Library/Logs/DiagnosticReports/Eggiku* $OUT/ 2>/dev/null
exit 0
