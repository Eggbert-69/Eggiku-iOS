#!/bin/bash
# Replaces the ci-restore-results branch with this run's report and screenshots.
set -e
cd build/out
echo "$GITHUB_SHA" > commit.txt
git init -q -b ci-restore-results
git config user.name "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
git add -A
git commit -q -m "Results for ${GITHUB_SHA::9}"
git push -q -f "https://x-access-token:${GITHUB_TOKEN}@github.com/${GITHUB_REPOSITORY}.git" ci-restore-results
