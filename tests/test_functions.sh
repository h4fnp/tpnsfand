#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# unit tests for tpnsfand functions (script sourced, main not run)
. "$(dirname "$0")/common.sh"
setup_env
. "$SCRIPT"

# --- update_mode: full hysteresis table (defaults: off 55, on 65, host 70, ec 75) ---
MODE=OFF;  update_mode 54; assert_eq "OFF below fan-off stays OFF"      OFF  "$MODE"
MODE=OFF;  update_mode 55; assert_eq "OFF at fan-off stays OFF"         OFF  "$MODE"
MODE=OFF;  update_mode 64; assert_eq "OFF below fan-on stays OFF"       OFF  "$MODE"
MODE=OFF;  update_mode 65; assert_eq "OFF at fan-on -> RAMP"            RAMP "$MODE"
MODE=OFF;  update_mode 74; assert_eq "OFF mid band -> RAMP"             RAMP "$MODE"
MODE=OFF;  update_mode 75; assert_eq "OFF at ctrl-ec -> EC"             EC   "$MODE"
MODE=OFF;  update_mode 90; assert_eq "OFF far above -> EC"              EC   "$MODE"
MODE=RAMP; update_mode 54; assert_eq "RAMP below fan-off -> OFF"        OFF  "$MODE"
MODE=RAMP; update_mode 55; assert_eq "RAMP at fan-off stays RAMP"       RAMP "$MODE"
MODE=RAMP; update_mode 64; assert_eq "RAMP below fan-on stays RAMP"     RAMP "$MODE"
MODE=RAMP; update_mode 74; assert_eq "RAMP mid band stays RAMP"         RAMP "$MODE"
MODE=RAMP; update_mode 75; assert_eq "RAMP at ctrl-ec -> EC"            EC   "$MODE"
MODE=EC;   update_mode 80; assert_eq "EC above ctrl-ec stays EC"        EC   "$MODE"
MODE=EC;   update_mode 70; assert_eq "EC at ctrl-host stays EC"         EC   "$MODE"
MODE=EC;   update_mode 69; assert_eq "EC below ctrl-host -> RAMP"       RAMP "$MODE"
MODE=EC;   update_mode 55; assert_eq "EC at fan-off -> RAMP"            RAMP "$MODE"
MODE=EC;   update_mode 54; assert_eq "EC below fan-off -> OFF"          OFF  "$MODE"

# --- update_speed (defaults: rpm 2000..4165 over 65..75C, reg clamped 80..248) ---
update_speed 65; assert_eq "ramp at fan-on"                 246 "$SPEED"
update_speed 70; assert_eq "ramp mid band"                  159 "$SPEED"
update_speed 75; assert_eq "ramp at ctrl-ec"                118 "$SPEED"
# temp below fan-on must clamp up, NOT go negative (negative would clamp to
# SPEED_MIN = full blast in this inverted register)
update_speed 55; assert_eq "ramp clamps temp below fan-on"  246 "$SPEED"
update_speed 90; assert_eq "ramp clamps temp above ctrl-ec" 118 "$SPEED"
assert_eq "reg clamped to SPEED_MAX" 248 \
  "$(TPNSFAND_RPM_LOW=1000 bash -c ". '$SCRIPT'; update_speed 65; echo \$SPEED")"
assert_eq "reg clamped to SPEED_MIN" 80 \
  "$(TPNSFAND_RPM_HIGH=999999 bash -c ". '$SCRIPT'; update_speed 75; echo \$SPEED")"

# --- update_temp ---
echo 51234 >"$TESTDIR/t1"
echo 63999 >"$TESTDIR/t2"
echo notanumber >"$TESTDIR/t3"
TEMP_PATHS=("$TESTDIR/t1" "$TESTDIR/t2" "$TESTDIR/t3" "$TESTDIR/missing")
update_temp
assert_eq "regtemp is max of valid sensors" 63 "$TEMP"
TEMP_PATHS=("$TESTDIR/t1")
update_temp
assert_eq "regtemp single sensor" 51 "$TEMP"
TEMP_PATHS=("$TESTDIR/t3" "$TESTDIR/missing")
update_temp
assert_eq "regtemp empty when no sensor readable" "" "$TEMP"

# --- update_reg / write_reg on the fake EC file ---
write_reg 147 20
write_reg 148 250
update_reg 147; assert_eq "ec round-trip reg 147"      20  "${REG[147]}"
update_reg 148; assert_eq "ec round-trip reg 148"      250 "${REG[148]}"
update_reg 146; assert_eq "ec neighbor byte untouched" 0   "${REG[146]}"
write_reg 147 4
update_reg 147; assert_eq "ec overwrite"               4   "${REG[147]}"

# --- the inlined in-process sleep: must actually block for the interval ---
# a broken fd (EOF) would make read return instantly and busy-loop the
# daemon -- the lower bound catches exactly that setup failure
exec {SLEEPFD}<> <(:)
t0=${EPOCHREALTIME/.}
read -rt 0.2 -u "$SLEEPFD" || :
t1=${EPOCHREALTIME/.}
dt=$(( (t1 - t0) / 1000 ))
[ "$dt" -ge 150 ]
assert_eq "sleep fd blocks read for the interval (${dt}ms)" 0 $?
exec {SLEEPFD}>&-

# --- die ---
out=$( (die "boom") 2>&1 )
rc=$?
assert_eq "die exit code"          1    "$rc"
assert_eq "die message on stderr"  boom "$out"
out=$( (die "boom") 2>/dev/null )
assert_eq "die writes nothing to stdout" "" "$out"

# --- find_temp_inputs against a fake hwmon tree ---
mkdir -p "$TPNSFAND_HWMON_PATH"/hwmon{0,1,2}
echo coretemp >"$TPNSFAND_HWMON_PATH/hwmon0/name"
echo "Package id 0" >"$TPNSFAND_HWMON_PATH/hwmon0/temp1_label"
echo 50000 >"$TPNSFAND_HWMON_PATH/hwmon0/temp1_input"
echo "Core 0" >"$TPNSFAND_HWMON_PATH/hwmon0/temp2_label"
echo 48000 >"$TPNSFAND_HWMON_PATH/hwmon0/temp2_input"
echo nvme >"$TPNSFAND_HWMON_PATH/hwmon1/name"
echo 41000 >"$TPNSFAND_HWMON_PATH/hwmon1/temp1_input"
echo acpitz >"$TPNSFAND_HWMON_PATH/hwmon2/name"
echo 30000 >"$TPNSFAND_HWMON_PATH/hwmon2/temp1_input"
TEMP_PATHS=()
find_temp_inputs
assert_eq "hwmon discovery: package + nvme only" \
  "$TPNSFAND_HWMON_PATH/hwmon0/temp1_input $TPNSFAND_HWMON_PATH/hwmon1/temp1_input" \
  "${TEMP_PATHS[*]}"

finish
