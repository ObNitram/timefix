#!/usr/bin/env bash
# Builds and starts a development server on http://127.0.0.1:5080, for the jobs
# that test the application against it. Its log is $RUNNER_TEMP/server.log.
set -euo pipefail
cd "$(dirname "$0")/../../backend/src/TimeFix.Server"
export ASPNETCORE_URLS=http://127.0.0.1:5080 ASPNETCORE_ENVIRONMENT=Development
export RateLimit__PermitsPerMinute=100000
dotnet build -c Release
nohup dotnet run -c Release --no-build --no-launch-profile > "$RUNNER_TEMP/server.log" 2>&1 &
for _ in $(seq 60); do
  if curl -fsS "$ASPNETCORE_URLS/health"; then exit 0; fi
  sleep 1
done
cat "$RUNNER_TEMP/server.log"
exit 1
