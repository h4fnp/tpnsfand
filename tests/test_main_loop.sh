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
# the read() override (shadowing the builtin) is the iteration clock:
# main's inlined sleep is the only read with -u, so that pattern advances
# the sequence, runs an optional per-tick hook (external interference), and
# ends the run; every other read (ws check, find_temp_inputs, ...) is
# forwarded to the real builtin.
# EC writes are recorded as "<tick>:<reg>=<val>", one per line; boot state
# is EC in control (147=4) unless a control byte is given.
run_main() {  # <temps: space-separated, _ = sensor read failure> [<hook>] [<ctrl>]
  local temps=($1) HOOK=${2:-:}
  declare -A EC=([147]=${3:-4} [148]=0)
  TICK=0
  update_reg() { REG[$1]=${EC[$1]}; }
  write_reg()   { EC[$1]=$2; echo "$TICK:$1=$2" >>"$TESTDIR/writes"; }
  update_temp() { TEMP=${temps[TICK]}; [ "$TEMP" = _ ] && TEMP=""; :; }
  read() {
    case " $* " in
      *" -u "*)
        TICK=$((TICK + 1))
        eval "$HOOK"
        [ "$TICK" -ge "${#temps[@]}" ] && exit 0
        : ;;
      *) builtin read "$@" ;;
    esac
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
0:148=255
2:148=186
4:147=4
6:147=20
6:148=186
7:147=4
8:147=20
8:148=255
9:147=4" \
  "$(cat "$TESTDIR/writes")"
assert_in_log "mode OFF -> RAMP at 68C"
assert_in_log "mode RAMP -> EC at 80C"
assert_in_log "mode EC -> RAMP at 68C"
assert_in_log "temp sensor unreadable"
assert_in_log "mode RAMP -> EC at ?C"
assert_in_log "temp sensor recovered at 40C"
assert_in_log "mode EC -> OFF at 40C"
assert_in_log "control returned to EC"
# boot starts in EC (the hardware truth), so the cool boot itself is the
# first logged transition, and the same line recurs after the sensor outage
assert_eq "EC->OFF logged at boot and after outage" 2 \
  "$(grep -cF "mode EC -> OFF at 40C" "$TESTDIR/log")"

# --- external interference: ctrl register clobbered while fan is off ---
# tick 2 must retake control AND rewrite the speed (cached value is stale)
run_main "40 40 40 40" '[ "$TICK" = 2 ] && EC[147]=99; :'
assert_eq "self-heal write trace" \
"0:147=20
0:148=255
2:147=20
2:148=255
4:147=4" \
  "$(cat "$TESTDIR/writes")"

# --- sensor dead from the start, EC already in control: log once, no writes ---
run_main "_ _"
assert_eq "dead-sensor write trace (restore only)" "2:147=4" "$(cat "$TESTDIR/writes")"
assert_eq "dead-sensor outage logged once" 1 \
  "$(grep -cF "temp sensor unreadable" "$TESTDIR/log")"
assert_not_in_log "mode"

# --- sensor dies while the EC already controls: the outage is still logged ---
# (the old register-coupled log stayed silent here -- daemon blind, no trace)
run_main "80 _ _"
assert_eq "blind-in-EC write trace (restore only)" "3:147=4" "$(cat "$TESTDIR/writes")"
assert_eq "blind-in-EC outage logged once" 1 \
  "$(grep -cF "temp sensor unreadable" "$TESTDIR/log")"

# --- flapping sensor: one log line per outage, one per recovery ---
run_main "_ _ 40 _"
assert_eq "flapping write trace" \
"2:147=20
2:148=255
3:147=4
4:147=4" \
  "$(cat "$TESTDIR/writes")"
assert_eq "two outages logged" 2 "$(grep -cF "temp sensor unreadable" "$TESTDIR/log")"
assert_eq "one recovery logged" 1 "$(grep -cF "temp sensor recovered at 40C" "$TESTDIR/log")"
assert_in_log "mode OFF -> EC at ?C"

# --- warm boot (70..74C): defer to the EC instead of grabbing mid-band ---
# boot mode is EC and 72C is inside the takeover hysteresis, so the daemon
# only observes until the temperature crosses a threshold
run_main "72 72"
assert_eq "warm-boot write trace (restore only)" "2:147=4" "$(cat "$TESTDIR/writes")"
assert_not_in_log "mode EC"

# --- lukewarm boot (55..64C): EC start lands in RAMP, one cool-down cycle ---
# accepted trade-off of the EC boot mode: a restart at a warm idle plateau
# runs the fan at the ramp floor until t < TEMP_FAN_OFF instead of staying off
run_main "60 60"
assert_eq "lukewarm-boot write trace" \
"0:147=20
0:148=246
2:147=4" \
  "$(cat "$TESTDIR/writes")"
assert_in_log "mode EC -> RAMP at 60C"

# --- EC keeps bit 7 (0x84) across the takeover and drops it later ---
# 0x94 counts as host control like 0x14: nothing is rewritten while bit 7
# lasts; its drop at tick 3 changes the control byte, so the speed is re-sent
run_main "40 40 40 40 40" \
  '[ "$TICK" -lt 3 ] && EC[147]=$((EC[147] | 128)); [ "$TICK" = 3 ] && EC[147]=$((EC[147] & 127)); :' 132
assert_eq "bit-7 takeover write trace" \
"0:147=20
0:148=255
3:148=255
5:147=4" \
  "$(cat "$TESTDIR/writes")"

# --- 0x84 while the EC is meant to have the fan: nothing to write ---
run_main "72 72 72" 'EC[147]=$((EC[147] | 128)); :' 132
assert_eq "bit-7 EC-mode write trace (restore only)" "3:147=4" "$(cat "$TESTDIR/writes")"

# --- hand-back at TEMP_CTRL_EC with bit 7 set: one write, then 0x84 is EC ---
run_main "40 40 80 80" 'EC[147]=$((EC[147] | 128)); :' 132
assert_eq "bit-7 hand-back write trace" \
"0:147=20
0:148=255
2:147=4
4:147=4" \
  "$(cat "$TESTDIR/writes")"

# --- control byte unreadable for one tick: re-assert control and speed ---
run_main "40 40 40" '[ "$TICK" = 1 ] && EC[147]=""; :'
assert_eq "unreadable-ctrl write trace" \
"0:147=20
0:148=255
1:147=20
1:148=255
3:147=4" \
  "$(cat "$TESTDIR/writes")"

finish
