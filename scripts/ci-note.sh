#!/bin/bash
# ci-note.sh <branch> <file>: keeps one job's short result on its own branch, so it can be read without GitHub's API.
set -e
stage=$(mktemp -d)
cp "$2" "$stage/result.txt"
cd "$stage"
sed -i.bak $'s/\x1b\\[[0-9;]*m//g' result.txt && rm -f result.txt.bak
echo "$GITHUB_SHA" > commit.txt
git init -q -b "$1"
git config user.name "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
git add -A
git commit -q -m "Result for ${GITHUB_SHA::9}"
git push -q -f "https://x-access-token:${GITHUB_TOKEN}@github.com/${GITHUB_REPOSITORY}.git" "$1"
