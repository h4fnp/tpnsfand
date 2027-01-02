# EC behavior notes (`TPACPI_FAN_NS` ThinkPads)

What we know about the embedded controller's fan interface on the affected models — register semantics, access costs, and measured behavior. Sources: community reports under `reports/`, targeted experiments on maintainer hardware, and reported issues. Everything here was measured, not assumed; where something is unknown, it says so.

## Registers

Byte offsets in the EC address space (`147`–`149` decimal for `dd`):

| Register | Role |
| --- | --- |
| `0x93` | control byte — bit 4 (`0x10`) set = host controls the fan: `0x04` = EC, `0x14` = host |
| `0x94` | speed command, inverse scale: `RPM ≈ 491520 / value`; `255` = off |
| `0x95` | tacho, read-only: `RPM ≈ 491520 / value`, saturates at `255` |

- A tacho of `255` (= 1927 RPM on the inverse scale) is the saturation floor and means **the fan is not running**.
- At idle under EC control, `0x94` has been observed at `255`; across S3 suspend/resume the EC resets it to `255`. It is also what the EC itself writes into `0x94` on any `0x93` write (see below) — `255` is the canonical off value.
- Under host control writing `0x94 = 255` stops the fan (tacho at the 1927 floor). It is the far end of the inverse scale, not a special command byte: a subsequent ramp command sticks normally. `tpnsfand` uses it as its off command.

## Who controls the fan (`0x93`)

- The EC **reclaims control across S3 suspend/resume**: `0x93` returns to `0x04` and `0x94` is reset to `255`. Drift is always *toward* the EC — the only writer of `0x14` is the host.
- `thinkpad_acpi` exposes the control byte read-only via `/proc/acpi/ibm/fan`: the driver looks at bit 4 only, so `level: auto` ⟺ bit 4 clear (`0x04`) and `level: unknown` ⟺ bit 4 set (the host's `0x14`). The `speed:` line is the tacho in RPM. This is a root-free way to see the fan's owner and speed.
- The `/proc` interface is uncached: a write to `0x93` is visible on the very next read — 13–17 ms round trip, zero stale reads across six measured flips.
- `thinkpad_acpi` names two bits (`FAN_NS_CTRL_STATUS = BIT(2)` "control enabled", `FAN_NS_CTRL = BIT(4)` "host controls") — but **the EC normalizes every write: readback is always `(written & 0x10) | 0x04`**. Only bit 4 is taken from the written value; every other bit is forced — bit 2 to 1, the rest (0, 1, 3, 5, 6, 7) to 0. Confirmed exhaustively: all 256 possible values written, every readback matched the formula — the register only ever reads `0x04` or `0x14`, no third state can be stored, and no value acts as a hidden command (`0x40`/`0x80`, the standard HFSP mode bits, are plain EC-mode values here). This was measured with bit 7 clear; a bit 7 the EC has set itself survives a host write (see below).
- **Every write to `0x93` resets `0x94` to `255`, stopping the fan — canonical values and redundant rewrites included**: repeating the current `0x14` with the fan spinning parks it. Under EC control the reset is moot — the EC re-maintains `0x94` immediately. Only a fresh `0x94` write restarts the fan. Consequence: after any `0x93` write the speed command must be re-sent before the fan will run — unless fan-off *is* the intended state, in which case the host-control write alone already is a complete "host + fan off" transition. `tpnsfand`'s rule of invalidating `last_speed` across any control-register event matches this behavior.
- Hazard: any foreign `0x93` write — even a redundant `0x14` — therefore stops the fan with no change visible in `0x93`; a controller that write-coalesces the speed byte on `0x93` observation alone will not notice until its next speed change. **Write nothing but `0x04` and `0x14` to `0x93`, never redundantly, and re-send `0x94` after a host-control write whenever the fan is meant to run.**
- The guess from the [ThinkPad E520 reverse engineering](https://github.com/rmoalic/ThinkPad-E520-fan-control) (an Edge-era machine with the same register family) that bit 1 of this byte is a fan-error flag is unresolved: on the write side it is masked like every other bit, and it has never been observed set in a readback — but all observations were made with a healthy fan, so an EC-*set* fault flag cannot be ruled out.
- Because the byte never reads `0x00`, `/proc/acpi/ibm/fan` never shows `status: disabled` on these machines (the driver prints "disabled" only for an all-zero byte).

## Bit 7 of the control byte (`0x84`, `0x94`)

On the `R10` (L390 Yoga) and `R15` (L13 Gen 1) firmware the EC sets bit 7 of `0x93` on its own. `R1F` and `N2U` machines have never shown it.

- While bit 7 is set the EC commands a fixed high speed regardless of temperature: `0x94 = 91` (5401–5522 RPM) on `R10`, `0x94 = 94` (5285–5342 RPM) on `R15`, at package temperatures of 35–54 °C.
- The EC sets and clears the bit by itself, and what triggers either is unknown: on `R15` it cleared 15 s into a load at 72 °C in one run and at 50 °C without load in another.
- On `R10` the bit coincides with the CPU clamped to 400 MHz: MSR `0x19c` and `0x1b1` show PROCHOT asserted from outside the CPU.
- `thinkpad_acpi` looks at bit 4 only: `0x84` reads `level: auto`, `0x94` reads `level: unknown`.
- **A host write keeps bit 7** (`R15`): writing `0x14` while the byte reads `0x84` gives `0x94`. The EC takes the host bit and keeps its own.
- **Host speed commands do not hold while bit 7 is set** (`R15`): with the byte at `0x94` and the host rewriting the speed byte twice a second, `0x94` read the EC's `94` in four of six samples taken 10 s apart, and the fan ran at 3963–4866 RPM, between the commanded speed and the EC's.
- **The EC clears bit 7 without touching bit 4**: `0x94` becomes `0x14`. From then on host commands hold: the speed byte keeps the commanded value and the tacho follows.
- Unknown: whether the EC sets bit 7 while the host has control, what the speed byte holds after the bit clears if the host does not rewrite it, and whether host writes shorten the state.
- Consequence: bit 4 alone tells who owns the fan. `tpnsfand` reads the owner from that bit, leaves every other bit to the EC, and re-sends its speed command when the control byte changes under host control.

## The speed byte under EC control (`0x94`)

- While the EC controls the fan it **actively maintains `0x94`**: in every report the byte tracks the tacho within a few counts.
- A host write to `0x94` while `0x93 = 0x04` **does not stick**: readback ~20 ms after the write already shows the EC's own value, and the fan speed does not react. Whether the write is rejected outright or overwritten within those 20 ms is unresolved.
- Consequence: no design may rely on such a write doing anything — nor on it doing nothing.

## Access costs

One EC byte transaction costs **~1.5–2 ms**, and the cost of any userspace access is simply *bytes transacted per call*:

| Access | Bytes transacted | Cost |
| --- | --- | --- |
| `dd bs=1 skip=N count=1` | 1 (dd seeks) | ~2 ms, at any offset |
| single-byte write via `dd seek=` | 1 | ~5 ms |
| `od -jN -N1` on the EC file | N (cannot seek: reads `0..N-1` first) | ~225 ms at N=147 |
| `cat` / `hexdump` | 256 | ~360 ms |

Measured side effects of the multi-byte variants at a 0.5 s poll cadence (240 ticks each under turbostat, AC): ~500 extra interrupts per tick, uncore held at 1200 instead of 900 MHz, C-states demoted, ≈ +1 W system power versus the `dd` variant — which itself is indistinguishable from a bare `sleep` loop.

**Rule: only ever access the EC file with exact-byte `dd`.** The stdio trap is what produced the earlier belief that "an EC register read blocks ~230 ms" (issue #2, corrected 2026-08-19); that figure described `od -j`'s read-to-skip, not a register read.

## Temperature slew

The package temperature can rise **more than 40 °C within one second** (report data: 50→97 °C on the X13 Yoga Gen 1, 59→89 °C on the L13 Yoga Gen 2, both at stress onset) — crossing the entire control range between two 0.5 s polls. Any fan-control poll interval is therefore a hard reaction-time bound; a low current temperature buys no headroom.
