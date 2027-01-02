#!/bin/bash
# Runs the iOS tests in CI. If they fail, saves the results and any crash reports.
#
# Very rarely, the Simulator's audio server stops answering, and Apple's audio code
# crashes the app on purpose. As far as we know that isn't our bug, so this runs the tests
# once more, with a warning. Any other failure fails straight away.
#
# Usage: ios/ci-test.sh <folder to save failures in>
set -euo pipefail
failures="$1"
results="$(mktemp -d)"

run_tests() { # <action> <name for the results>
  xcodebuild "$1" -project ios/Mumbo.xcodeproj -scheme Mumbo \
    -destination 'platform=iOS Simulator,name=iPhone Air' \
    -resultBundlePath "$results/$2.xcresult" 2>&1 | tee "$results/$2.log" && return

  mkdir -p "$failures"
  cp -R "$results/$2".* "$failures/"
  # Apps in the Simulator save their crash reports on the Mac. There may be none.
  cp ~/Library/Logs/DiagnosticReports/Mumbo*.ips "$failures/" || true
  return 1
}

run_tests test first-run && exit
grep -q 'RPC timeout. Apparently deadlocked' "$results/first-run.log" || exit 1

echo "::warning title=iOS tests ran twice::The Simulator's audio server stopped answering. See the ios-test-failures artifact."
run_tests test-without-building second-run
