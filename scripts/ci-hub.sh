#!/bin/bash
# Looks for a way to open the simulated Duo from Apple's Device Hub.
mkdir -p build/out
exec 2>>build/out/hub-stderr.txt
# macOS has no timeout command; perl's alarm does the job
t() { perl -e 'alarm shift; exec @ARGV' "$@"; }
X=$(xcode-select -p); H="$X/../Applications/DeviceHub.app"
{ for c in orientation "orientation set" capture "capture screenshot" appResize notification settings; do echo "##### $c"; t 25 xcrun devicectl help device $c | sed -n '1,4p;/SUBCOMMANDS/,$p;/ARGUMENTS/,/OUTPUT/p'; done; } > build/out/hub-help.txt 2>&1
ID=$(xcrun simctl list devices available -j | python3 -c "
import json,sys
d=json.load(sys.stdin)['devices']
print([x['udid'] for r in sorted(d) for x in d[r] if x['name']=='iPhone Duo'][-1])")
xcrun simctl boot $ID; t 240 xcrun simctl bootstatus $ID -b >/dev/null
{ t 25 xcrun devicectl list devices | grep -i duo; t 25 xcrun devicectl device info --help | sed -n '/SUBCOMMANDS/,$p'; t 25 xcrun devicectl device info displays --device $ID; } > build/out/hub-device.txt 2>&1
t 30 open -a "$H" --args -CurrentDeviceUDID $ID; sleep 15
t 20 screencapture -x build/out/hub.png; sips -Z 1600 -s format jpeg build/out/hub.png --out build/out/hub.jpg >/dev/null; rm build/out/hub.png
{ t 60 osascript <<'A'
tell application "System Events" to tell (first process whose name contains "DeviceHub" or name contains "Device Hub")
  set frontmost to true
  set r to {}
  repeat with b in menu bar items of menu bar 1
    set end of r to "== " & (name of b)
    try
      repeat with m in menu items of menu 1 of b
        set end of r to (name of m as text)
        try
          repeat with n in menu items of menu 1 of m
            set end of r to "    " & (name of n as text)
          end repeat
        end try
      end repeat
    end try
  end repeat
  set AppleScript's text item delimiters to linefeed
  return r as text
end tell
A
echo "== windows"
t 60 osascript -e 'tell application "System Events" to tell (first process whose name contains "DeviceHub" or name contains "Device Hub") to get {role, description, help} of entire contents of window 1' | tr ',' '\n' | sort | uniq -c | head -80; } > build/out/hub-menus.txt 2>&1
{ grep -rlaE 'hingeAngle|HingeAngle|setHinge' "$H" /Library/Developer/PrivateFrameworks 2>/dev/null | grep -v Platforms | head -20 | while read -r f; do echo "## $f"; strings -a "$f" | grep -iE 'hinge|unfold|posture' | sort -u | head -60; done; } | cut -c1-300 > build/out/hub-hinge.txt

exit 0
