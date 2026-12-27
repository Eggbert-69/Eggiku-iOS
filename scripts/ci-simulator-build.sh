#!/bin/bash
# Compiles the app for the simulator and keeps a short error report in build/out.
set -o pipefail
mkdir -p build/out
xcodebuild -version | tee build/out/versions.txt
xcrun simctl list devices available | grep -iE 'duo|18 pro|-- iOS' >> build/out/versions.txt
xcrun simctl help 2>&1 | grep -iE 'hinge|fold|pose|ui ' >> build/out/versions.txt
(cd Packages/EggikuSources && swift test) > build/out/package-tests.txt 2>&1 &
tests=$!
start=$(date +%s)
xcodebuild -scheme Eggiku -configuration Debug -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' ARCHS=arm64 ONLY_ACTIVE_ARCH=YES \
  -derivedDataPath build/dd -clonedSourcePackagesDirPath build/spm \
  -skipPackagePluginValidation -skipMacroValidation CODE_SIGNING_ALLOWED=NO build-for-testing > build/full.log 2>&1
code=$?
echo "exit $code after $(( $(date +%s) - start ))s" | tee build/out/result.txt
grep -E '(error|fatal error):' build/full.log | sort -u | head -150 > build/out/errors.txt
grep -E 'Eggiku(Tests)?/.*warning:' build/full.log | sort -u | head -60 > build/out/warnings.txt
tail -30 build/full.log > build/out/tail.txt
cat build/out/errors.txt
wait $tests || { echo "package tests failed"; tail -40 build/out/package-tests.txt; [ $code -ne 0 ] || code=1; }
exit $code
