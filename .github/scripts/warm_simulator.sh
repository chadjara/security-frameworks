#!/bin/bash
# Boots a simulator and gets it ready for UI tests: usage warm_simulator.sh <udid>
#
# A freshly booted simulator is so busy that the app can sit for a minute without getting any CPU,
# most of all when it opens the keyboard for the first time. UI queries then time out. This waits
# for the machine to settle (5 minutes at most) and opens the keyboard once. It never fails the
# job: the test it runs is run again, and has to pass, as part of the suite.
set -u
udid="$1"
xcrun simctl bootstatus "$udid" -b || true
for _ in $(seq 1 30); do
  load=$(sysctl -n vm.loadavg | awk '{print int($2)}')
  [ "$load" -lt 40 ] && break
  sleep 10
done
echo "Load average before warming up: $(sysctl -n vm.loadavg)"
xcodebuild test-without-building \
  -project FrameworkApp.xcodeproj -scheme FrameworkApp \
  -destination "id=$udid" -derivedDataPath build/DerivedData \
  -only-testing:FrameworkAppUITests/AppFlowTests/testEmptyStateAndCreateAssessment \
  -test-timeouts-enabled YES -maximum-test-execution-time-allowance 600 \
  CODE_SIGNING_ALLOWED=NO -quiet > /dev/null 2>&1
echo "Warm-up finished with status $?. Load average: $(sysctl -n vm.loadavg)"
exit 0
