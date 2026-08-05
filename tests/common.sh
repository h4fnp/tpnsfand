# SPDX-License-Identifier: GPL-2.0-only
# shared test helpers; source from a test_*.sh, then call setup_env and
# source "$SCRIPT", run asserts, end with finish
set -u

TESTDIR=$(mktemp -d)
trap 'rm -rf "$TESTDIR"' EXIT
SCRIPT=$(cd "$(dirname "$0")" && pwd)/../src/tpnsfand

PASS=0 FAIL=0

assert_eq() {  # <description> <expected> <actual>
  if [ "$2" = "$3" ]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: $1" >&2
    echo "  expected: [$2]" >&2
    echo "  actual:   [$3]" >&2
  fi
}

# point the script at a fake EC, hwmon tree and write_support flag
setup_env() {
  export TPNSFAND_EC_IO=$TESTDIR/ec_io
  export TPNSFAND_HWMON_PATH=$TESTDIR/hwmon
  export TPNSFAND_WS_PATH=$TESTDIR/write_support
  dd if=/dev/zero of="$TPNSFAND_EC_IO" bs=1 count=256 status=none
  echo Y >"$TPNSFAND_WS_PATH"
  mkdir -p "$TPNSFAND_HWMON_PATH"
}

finish() {
  echo "$PASS passed, $FAIL failed"
  [ "$FAIL" -eq 0 ]
}
