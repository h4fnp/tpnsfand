# EC behavior notes (`TPACPI_FAN_NS` ThinkPads)

What we know about the embedded controller's fan interface on the affected models — register semantics, access costs, and measured behavior. Sources: community reports under `reports/`, targeted experiments on maintainer hardware, and reported issues. Everything here was measured, not assumed; where something is unknown, it says so.

## Registers

Byte offsets in the EC address space (`147`–`149` decimal for `dd`):

| Register | Role |
| --- | --- |
| `0x93` | control byte — `0x04` = EC controls the fan, `0x14` = host controls |
| `0x94` | speed command, inverse scale: `RPM ≈ 491520 / value`; `250` = off |
| `0x95` | tacho, read-only: `RPM ≈ 491520 / value`, saturates at `255` |

- A tacho of `255` (= 1927 RPM on the inverse scale) is the saturation floor and means **the fan is not running**.
- At idle under EC control, `0x94` has been observed at `255`; across S3 suspend/resume the EC resets it to `255`.

## Who controls the fan (`0x93`)

- The EC **reclaims control across S3 suspend/resume**: `0x93` returns to `4` and `0x94` is reset to `255`. Drift is always *toward* the EC — the only writer of `0x14` is the host.
- `thinkpad_acpi` exposes the control byte read-only via `/proc/acpi/ibm/fan`: `level: auto` ⟺ `0x93 = 4`; any value the driver does not recognize (including the host's `0x14`) reads as `level: unknown`. The `speed:` line is the tacho in RPM. This is a root-free way to see the fan's owner and speed.
- The `/proc` interface is uncached: a write to `0x93` is visible on the very next read — 13–17 ms round trip, zero stale reads across six measured flips.

## The speed byte under EC control (`0x94`)

- While the EC controls the fan it **actively maintains `0x94`**: in every report the byte tracks the tacho within a few counts.
- A host write to `0x94` while `0x93 = 4` **does not stick**: readback ~20 ms after the write already shows the EC's own value, and the fan speed does not react. Whether the write is rejected outright or overwritten within those 20 ms is unresolved.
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
