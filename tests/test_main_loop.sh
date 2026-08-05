#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# characterization tests for the main control loop: main() runs against a
# mocked EC and a scripted temperature sequence
. "$(dirname "$0")/common.sh"
setup_env

# minimal hwmon tree so find_temp_inputs succeeds (read_regtemp is mocked)
mkdir -p "$TPNSFAND_HWMON_PATH/hwmon0"
echo coretemp >"$TPNSFAND_HWMON_PATH/hwmon0/name"
echo "Package id 0" >"$TPNSFAND_HWMON_PATH/hwmon0/temp1_label"
echo 40000 >"$TPNSFAND_HWMON_PATH/hwmon0/temp1_input"

. "$SCRIPT"

# run main with mocked EC registers and a scripted temperature sequence.
# the sleep() override is the iteration clock: it advances the sequence,
# runs an optional per-tick hook (external interference), and ends the run.
# EC writes are recorded as "<tick>:<reg>=<val>", one per line; boot state
# is EC in control (147=4).
run_main() {  # <temps: space-separated, _ = sensor read failure> [<hook>]
  local temps=($1) HOOK=${2:-:}
  declare -A EC=([147]=4 [148]=0)
  TICK=0
  ec_read()  { echo "${EC[$1]}"; }
  ec_write() { EC[$1]=$2; echo "$TICK:$1=$2" >>"$TESTDIR/writes"; }
  read_regtemp() { local t=${temps[TICK]}; [ "$t" = _ ] && t=""; echo "$t"; }
  sleep() {
    TICK=$((TICK + 1))
    eval "$HOOK"
    [ "$TICK" -ge "${#temps[@]}" ] && exit 0
    :
  }
  : >"$TESTDIR/writes"
  ( main ) >"$TESTDIR/log" 2>&1
}

assert_in_log() {
  if grep -qF "$1" "$TESTDIR/log"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: log missing: [$1]" >&2
    sed 's/^/  log: /' "$TESTDIR/log" >&2
  fi
}

assert_not_in_log() {
  if grep -qF "$1" "$TESTDIR/log"; then
    FAIL=$((FAIL + 1))
    echo "FAIL: log unexpectedly contains: [$1]" >&2
  else
    PASS=$((PASS + 1))
  fi
}

# --- full lifecycle: off -> ramp -> EC handoff -> back -> sensor loss -> off ---
run_main "40 40 68 68 80 72 68 _ 40"
assert_eq "lifecycle write trace" \
"0:147=20
0:148=250
2:148=186
4:147=4
6:147=20
6:148=186
7:147=4
8:147=20
8:148=250
9:147=4" \
  "$(cat "$TESTDIR/writes")"
assert_in_log "mode OFF -> RAMP at 68C"
assert_in_log "mode RAMP -> EC at 80C"
assert_in_log "mode EC -> RAMP at 68C"
assert_in_log "sensor unreadable -> EC auto"
assert_in_log "mode EC -> OFF at 40C"
assert_in_log "control returned to EC"

# --- external interference: ctrl register clobbered while fan is off ---
# tick 2 must retake control AND rewrite the speed (cached value is stale)
run_main "40 40 40 40" '[ "$TICK" = 2 ] && EC[147]=99; :'
assert_eq "self-heal write trace" \
"0:147=20
0:148=250
2:147=20
2:148=250
4:147=4" \
  "$(cat "$TESTDIR/writes")"

# --- sensor dead from the start, EC already in control: stay silent ---
run_main "_ _"
assert_eq "dead-sensor write trace (restore only)" "2:147=4" "$(cat "$TESTDIR/writes")"
assert_not_in_log "sensor unreadable"

finish
