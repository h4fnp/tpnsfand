# Changelog

## Unreleased

### Added

- **RAMP deadband** (`TPNSFAND_RAMP_DEADBAND`, default 2 °C): while ramping, the fan
  speed is recomputed only once the temperature has moved `RAMP_DEADBAND` °C away
  from the temperature of the last recompute. Both temperature sources report
  whole degrees and dither ±1 °C at a ~1 s refresh, which previously caused up
  to one audible speed step per second at a steady temperature; the deadband
  absorbs that dither while leaving real temperature movement unaffected. The
  anchor is discarded whenever RAMP is entered or host control was interrupted,
  so mode changes always recompute immediately. Set `TPNSFAND_RAMP_DEADBAND=1` to
  restore the old always-recompute behavior.

## v0.2 — 2026-08-23

No configuration changes: all tunables, defaults, and the service unit are identical to 0.1. To update, just replace the daemon and restart the service.

### Added

- `EC.md`: register semantics, measured EC access costs, and quirks (suspend/resume reclaim, speed-byte behavior under EC control, temperature slew) collected from community reports and experiments.

### Changed

- **Idle CPU cost halved** (#2; measured: 24.3 s → 12.6 s CPU over 10 min idle at the default 0.5 s interval, low-power profile): the control loop is now fork-free — state lives in shell globals, sensors are read with the bash builtin, and the tick sleep runs in-process. The only remaining processes per tick belong to the single exact-byte EC read. The high CPU figures in #2 were caused by process spawning (~9 short-lived processes per tick), not by EC access.
- **Startup defers to the EC.** The daemon now starts in EC mode (matching the hardware) and takes the fan on the first threshold crossing. Starting between `TEMP_FAN_OFF` and `TEMP_FAN_ON` runs the fan at the ramp floor until the machine cools below `TEMP_FAN_OFF`; starting between `TEMP_CTRL_HOST` and `TEMP_CTRL_EC` leaves the EC in control until the temperature drops below `TEMP_CTRL_HOST`. 0.1 took host control immediately regardless of temperature.
- **Sensor outages are always logged**, once per outage: `temp sensor unreadable` / `temp sensor recovered at NC`. 0.1 stayed silent when the sensors died while the EC already controlled the fan. All mode transitions now use the same log line; fail-safe transitions with no readable temperature show `at ?C`.

- Internal cleanup: uniform naming scheme — `update_mode`, `update_speed`, `update_temp`, `update_reg` mutate the globals `MODE`, `SPEED`, `TEMP`, `REG[]` in place; `ec_write` renamed to `write_reg`; redundant intermediate variables dropped; comments trimmed to one-line style with parameter hints on every function.

### Removed

- The daemon exits at startup if process substitution is unavailable (required for the in-process sleep) instead of degrading silently.

## v0.1 — 2026-06-22

Initial release: observe-and-converge control loop over the non-standard EC fan registers (`0x93`/`0x94`), hysteresis state machine (OFF / RAMP / EC), fail-safe hand-back to the EC, systemd unit, read-only compatibility-report tool.
