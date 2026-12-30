#!/bin/zsh
# Only for finding a hang on GitHub: runs one group of tests and, if it isn't done in time, prints what every thread is doing.
cd "$(dirname "$0")"
./test.sh --skip-build --filter "$1" & run=$!
for i in {1..${2:-90}}; do sleep 1; kill -0 $run 2>/dev/null || { wait $run; exit $? }; done
echo "=== $1 hangs. What it is doing:"
for p in $(pgrep -f "swiftpm-testing-helper|xctest|swift-test"); do
  echo "=== process $p: $(ps -o command= -p $p | cut -c1-150)"
  sample $p 1 -mayDie 2>/dev/null | sed -n '/Call graph/,/Total number/p' | head -${3:-250}
done
pkill -f "swiftpm-testing-helper|ArrowcutPackageTests" ; kill $run 2>/dev/null
exit 1
