#!/usr/bin/env python3
"""The eMMC's timing at the card's pins in HS200, from the FPGA's reports: a model, not a measurement.

The host is Efinix's emmc_host_controller. Three clocks of one PLL, all 200 MHz (5 ns):
  clk_200m        CMD and DAT leave their pad registers on its falling edge
  clk_200m_shift  the clock pin's pad register, on its falling edge too; the driver shifts it by S steps
  clk_200m_cal    the pad registers that sample CMD and DAT coming in; the HS200 tuning shifts it by C steps
One step of the PLL's dynamic shift is half a period of its post-divided clock (Titanium Interfaces User Guide,
quoted in fpga/efinix_ess/docs/app/ug_emmc.md): 45 degrees with that clock at 800 MHz (Efinix's design, output
dividers 4), 15 degrees with this card's 2400 MHz (dividers 12, fpga/tz100_soc/gen_peri.py).

Assumed, not read from the source (the controller is encrypted): the clock pin rises on the same edge that CMD and
DAT change on, so the shift S is the card's hold time and the rest of the period its setup. It fits what the
bring-up found: with the clock pin on clk_200m itself the card had no hold time (gen_peri.py).

The card's needs in HS200 (JESD84-B51, device input timing; from memory, to be checked against the standard):
setup 1.40 ns, hold 0.80 ns. Its output is valid for at least 0.575 of the period (2.875 ns), anywhere in the period.

Pad and clock network delays: outflow_application/tz100_soc_application.pt_timing.rpt, minimum and maximum of the
timing model (C4, 0 to 85 C). The two ends of one chip move together, so the fast figures go with the fast ones.

The read side is placed by what the card showed, not by the delays: with S = 3 at 15 degree steps the tuning map
is 00011111 on every start read so far (2026-12-15), so the failing edge lies between C = 2 and C = 3.

  ./emmc_timing.py            the tables
"""
PERIOD = 5.0
T_SETUP, T_HOLD = 1.40, 0.80        # the card's inputs, HS200
T_VALID = 0.575 * PERIOD            # the card's output valid window, at the least
# (clock network, pad clock to out) fast and slow, ns
NET_BASE = (1.118, 1.727)           # clk_200m
NET_SHIFT = (1.145, 1.769)          # clk_200m_shift
TCO_DATA = (1.302, 2.226)           # CMD, DAT
TCO_CLOCK = (1.484, 2.226)          # the clock pin
# the read window's failing edge seen on the card, in ns of clk_200m_cal's shift, with the clock pin's shift below
SEEN_EDGE = (2 * PERIOD / 24, 3 * PERIOD / 24)
SEEN_WITH_SHIFT = 3 * PERIOD / 24


def card_inputs(shift_ns):
    """Setup and hold at the card's CMD and DAT inputs, (fast, slow): the clock pin rises shift_ns after the
    data's edge, later by what its own path is longer."""
    out = []
    for corner in (0, 1):
        skew = (NET_SHIFT[corner] + TCO_CLOCK[corner]) - (NET_BASE[corner] + TCO_DATA[corner])
        hold = shift_ns + skew
        out.append((PERIOD - hold, hold))
    return out


def read_margin(shift_ns, cal_ns):
    """The sampling point's distance from the failing edge below it and, at the least, from the one above it.
    The window moves with the clock pin's shift; None if the point is not surely inside."""
    lo = SEEN_EDGE[1] + (shift_ns - SEEN_WITH_SHIFT)      # the latest the lower edge can be
    hi = SEEN_EDGE[0] + (shift_ns - SEEN_WITH_SHIFT) + T_VALID  # the earliest the upper edge can be
    for wrap in (-PERIOD, 0.0, PERIOD):
        if lo + wrap <= cal_ns <= hi + wrap:
            return cal_ns - (lo + wrap), (hi + wrap) - cal_ns
    return None


def table(step_deg):
    step = PERIOD * step_deg / 360
    print(f"\n{step_deg} degree steps ({step * 1000:.0f} ps), the scan sees 0 to {7 * step:.2f} ns of {PERIOD} ns")
    print("  S  shift    card setup     card hold      read: the best C, below / above (ns), points surely inside")
    for s in range(8):
        (su_f, h_f), (su_s, h_s) = card_inputs(s * step)
        ok = "ok " if min(h_f, h_s) >= T_HOLD and min(su_f, su_s) >= T_SETUP else "!! "
        inside = [(c, read_margin(s * step, c * step)) for c in range(8)]
        inside = [(c, m) for c, m in inside if m]
        if inside:
            c, (below, above) = max(inside, key=lambda cm: min(cm[1]))
            read = f"C={c}  {below:.2f} / {above:.2f}   {''.join('1' if any(c == i for i, _ in inside) else '.' for c in range(8))}"
        else:
            read = "no point surely inside"
        print(f"  {s}  {s * step:.3f}  {su_s:.2f}..{su_f:.2f}  {ok}{h_s:.2f}..{h_f:.2f}   {read}")


if __name__ == "__main__":
    print(f"the card needs setup {T_SETUP} ns and hold {T_HOLD} ns; '!!' where the model does not give it both")
    table(15)
    table(45)
