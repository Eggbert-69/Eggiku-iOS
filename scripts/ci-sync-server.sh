#!/bin/bash
# Starts SyncYomi 1.9.1's real sync code on this machine only, with an empty throwaway database.
set -e
git clone -q --depth 1 --branch v1.9.1 https://github.com/syncyomi/syncyomi.git build/syncyomi
cp scripts/syncyomi_fixture_test.go build/syncyomi/internal/http/eggiku_fixture_test.go
cd build/syncyomi
mkdir -p web/dist && touch web/dist/keep
go test -c -o ../sync-server ./internal/http
cd ../..
EGGIKU_FIXTURE=127.0.0.1:18282 nohup build/sync-server -test.run TestEggikuFixtureServer -test.timeout 20m > build/sync-server.log 2>&1 &
for _ in $(seq 1 40); do
  curl -s -o /dev/null -H 'X-API-Token: fixture-ready' http://127.0.0.1:18282/api/sync/v2/capabilities && exit 0
  sleep 0.5
done
cat build/sync-server.log
exit 1
