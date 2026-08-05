#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# unit tests for tpnsfand functions (script sourced, main not run)
. "$(dirname "$0")/common.sh"
setup_env
. "$SCRIPT"

# --- next_mode: full hysteresis table (defaults: off 55, on 65, host 70, ec 75) ---
assert_eq "OFF below fan-off stays OFF"      OFF  "$(next_mode OFF 54)"
assert_eq "OFF at fan-off stays OFF"         OFF  "$(next_mode OFF 55)"
assert_eq "OFF below fan-on stays OFF"       OFF  "$(next_mode OFF 64)"
assert_eq "OFF at fan-on -> RAMP"            RAMP "$(next_mode OFF 65)"
assert_eq "OFF mid band -> RAMP"             RAMP "$(next_mode OFF 74)"
assert_eq "OFF at ctrl-ec -> EC"             EC   "$(next_mode OFF 75)"
assert_eq "OFF far above -> EC"              EC   "$(next_mode OFF 90)"
assert_eq "RAMP below fan-off -> OFF"        OFF  "$(next_mode RAMP 54)"
assert_eq "RAMP at fan-off stays RAMP"       RAMP "$(next_mode RAMP 55)"
assert_eq "RAMP below fan-on stays RAMP"     RAMP "$(next_mode RAMP 64)"
assert_eq "RAMP mid band stays RAMP"         RAMP "$(next_mode RAMP 74)"
assert_eq "RAMP at ctrl-ec -> EC"            EC   "$(next_mode RAMP 75)"
assert_eq "EC above ctrl-ec stays EC"        EC   "$(next_mode EC 80)"
assert_eq "EC at ctrl-host stays EC"         EC   "$(next_mode EC 70)"
assert_eq "EC below ctrl-host -> RAMP"       RAMP "$(next_mode EC 69)"
assert_eq "EC at fan-off -> RAMP"            RAMP "$(next_mode EC 55)"
assert_eq "EC below fan-off -> OFF"          OFF  "$(next_mode EC 54)"

# --- ramp_reg (defaults: rpm 2000..4165 over 65..75C, reg clamped 80..248) ---
assert_eq "ramp at fan-on"                 246 "$(ramp_reg 65)"
assert_eq "ramp mid band"                  159 "$(ramp_reg 70)"
assert_eq "ramp at ctrl-ec"                118 "$(ramp_reg 75)"
# temp below fan-on must clamp up, NOT go negative (negative would clamp to
# SPEED_MIN = full blast in this inverted register)
assert_eq "ramp clamps temp below fan-on"  246 "$(ramp_reg 55)"
assert_eq "ramp clamps temp above ctrl-ec" 118 "$(ramp_reg 90)"
assert_eq "reg clamped to SPEED_MAX" 248 \
  "$(TPNSFAND_RPM_LOW=1000 bash -c ". '$SCRIPT'; ramp_reg 65")"
assert_eq "reg clamped to SPEED_MIN" 80 \
  "$(TPNSFAND_RPM_HIGH=999999 bash -c ". '$SCRIPT'; ramp_reg 75")"

# --- read_regtemp ---
echo 51234 >"$TESTDIR/t1"
echo 63999 >"$TESTDIR/t2"
echo notanumber >"$TESTDIR/t3"
TEMP_PATHS=("$TESTDIR/t1" "$TESTDIR/t2" "$TESTDIR/t3" "$TESTDIR/missing")
assert_eq "regtemp is max of valid sensors" 63 "$(read_regtemp)"
TEMP_PATHS=("$TESTDIR/t1")
assert_eq "regtemp single sensor" 51 "$(read_regtemp)"
TEMP_PATHS=("$TESTDIR/t3" "$TESTDIR/missing")
assert_eq "regtemp empty when no sensor readable" "" "$(read_regtemp)"

# --- ec_read / ec_write on the fake EC file ---
ec_write 147 20
ec_write 148 250
assert_eq "ec round-trip reg 147"    20  "$(ec_read 147)"
assert_eq "ec round-trip reg 148"    250 "$(ec_read 148)"
assert_eq "ec neighbor byte untouched" 0 "$(ec_read 146)"
ec_write 147 4
assert_eq "ec overwrite"             4   "$(ec_read 147)"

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
