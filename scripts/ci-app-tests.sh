#!/bin/bash
# Runs the app's own tests on the iPhone Duo simulator.
set -o pipefail
ID=$(xcrun simctl list devices available -j | python3 -c "
import json,sys
d=json.load(sys.stdin)['devices']
print([x['udid'] for r in sorted(d) for x in d[r] if x['name']=='iPhone Duo'][-1])")
xcodebuild -scheme Eggiku -configuration Debug -destination "id=$ID" -derivedDataPath build/dd \
  -clonedSourcePackagesDirPath build/spm -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO -test-iterations 10 test-without-building > build/tests.log 2>&1
code=$?
grep -E '✔|✘|error:|Test run|recorded|Restarting|crash' build/tests.log | grep -v 'Test case' | sort | uniq -c | sort -rn | head -80 > build/out/app-tests.txt
[ $code -eq 0 ] || tail -40 build/tests.log >> build/out/app-tests.txt
echo "app tests exit $code" >> build/out/app-tests.txt
exit $code
