#!/bin/bash
# Opens the app on the iPhone Duo and takes a picture, so results can be checked without a Mac.
set -e
APP=build/dd/Build/Products/Debug-iphonesimulator/Eggiku.app
ID=$(xcrun simctl list devices available -j | python3 -c "
import json,sys
d=json.load(sys.stdin)['devices']
print([x['udid'] for r in sorted(d) for x in d[r] if x['name']=='iPhone Duo'][-1])")
xcrun simctl boot "$ID"; xcrun simctl bootstatus "$ID" -b > /dev/null
xcrun simctl install "$ID" "$APP"
xcrun simctl launch "$ID" app.eggiku.phone
sleep 6
xcrun simctl io "$ID" enumerate > build/out/displays.txt 2>&1 || true
xcrun simctl io help > build/out/simctl-io.txt 2>&1 || true
xcrun simctl help > build/out/simctl.txt 2>&1 || true
xcrun simctl io "$ID" screenshot build/out/first.png
