#!/usr/bin/env python3
"""Checks the PSU pins of gen_peri.py (PSU_PINS: card net, pad) against the ordered card itself: each net traced in
efinix_soc_board's PCB (kicad/ti135_card.kicad_pcb, every pad's net) from J3 (the power board, J3 pin n = J11 pin n),
J5 (LCD and touch), the ADC U1303 or its mux U1301, through the SN74AXC8T245 translators (A1..A8 = pins 3..10,
B n = pin 22 - n) and series resistors, to its FPGA ball (U501); the pad's ball from the package pinout
(reference/ti135n484_pinout.csv, the same for the Tz100N484). Also the translators' direction (DIR1 high, DIR2 low:
A to B) and their OE on j3_oe_n.

    python3 check_card_pins.py [path to efinix_soc_board]     default ~/dev/efinix_soc_board
"""
import collections
import csv
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
BOARD = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/dev/efinix_soc_board")
POWER = {"GND", "/1V8", "/3V3", "/5V0", "/VCORE", "/1V1", "/0V85", "/3V3_analog", "1V8", "3V3"}


def footprints(path):
    """(reference, value, pad number, net) of every pad of the PCB"""
    text = open(path).read()
    for m in re.finditer(r'\n\t\(footprint "', text):
        depth, j = 0, m.start() + 2       # at the footprint's opening parenthesis
        while True:
            depth += {"(": 1, ")": -1}.get(text[j], 0)
            if depth == 0:
                break
            j += 1
        body = text[m.start():j]
        ref = re.search(r'\(property "Reference" "([^"]+)"', body)
        value = re.search(r'\(property "Value" "([^"]+)"', body)
        for pad in re.split(r"\n\t\t\(pad ", body)[1:]:
            net = re.search(r'\(net (?:\d+ )?"([^"]*)"\)', pad)
            yield ref.group(1) if ref else "?", value.group(1) if value else "", \
                re.match(r'"([^"]*)"', pad).group(1), net.group(1) if net else ""


def main():
    by_net, by_ref, value = collections.defaultdict(list), collections.defaultdict(dict), {}
    for ref, val, number, net in footprints(os.path.join(BOARD, "kicad", "ti135_card.kicad_pcb")):
        value[ref] = val
        if net:
            by_net[net].append((ref, number))
            by_ref[ref][number] = net

    def neighbours(net):
        for ref, number in by_net[net]:
            if "SN74AXC8T245" in value[ref] and number.isdigit():
                n = int(number)
                other = str(22 - (n - 2)) if 3 <= n <= 10 else str(24 - n) if 14 <= n <= 21 else None
                if other:
                    yield by_ref[ref].get(other)
            elif ref.startswith("R") and len(by_ref[ref]) == 2:
                yield next(by_ref[ref][p] for p in by_ref[ref] if p != number)

    def ball_of(net):
        seen, frontier = {net}, [net]
        while frontier:
            following = []
            for n in frontier:
                for ref, number in by_net[n]:
                    if ref == "U501":
                        return number
                for m in neighbours(n):
                    if m and m not in seen and m not in POWER:
                        seen.add(m)
                        following.append(m)
            frontier = following
        return None

    # the card nets as the PCB names them at J3, J5, the ADC and its mux, without the hierarchy and _3v3 suffix
    card_nets = {}
    for ref in ("J3", "J5", "U1303", "U1301"):
        for net in by_ref[ref].values():
            if net and net not in POWER:
                name = re.sub(r"_r$", "", net.split("/")[-1])
                name = re.sub(r"_3v3$", "", name)
                card_nets[name] = net

    pinout = {}
    for row in csv.reader(open(os.path.join(BOARD, "reference", "ti135n484_pinout.csv"))):
        if len(row) >= 2:
            pinout[row[1]] = row[0]

    def ball_of_pad(pad):
        found = [ball for name, ball in pinout.items() if name == pad or name.startswith(pad + "_")]
        return found[0] if len(found) == 1 else None

    source = open(os.path.join(HERE, "gen_peri.py")).read()
    table = source[source.index("PSU_PINS = ["):]
    pins = re.findall(r'\("(\w+)",\s*"(\w+)",\s*"(in|out)"\)', table[:table.index("\n]\n")])
    problems = 0
    # the baseboard's flywire (gen_peri.py): Q7 on the card's t_irq net
    flywires = {"pwm_q7_flywire": "t_irq"}
    for name, pad, _ in pins:
        net = card_nets.get(flywires.get(name, name))
        card_ball = ball_of(net) if net else None
        pad_ball = ball_of_pad(pad)
        ok = card_ball is not None and card_ball == pad_ball
        problems += not ok
        print(f"{'ok' if ok else 'WRONG':5} {name:26} pad {pad:12} ball {pad_ball}  card {net} -> {card_ball}")

    for u in ("U1201", "U1202", "U1203", "U1204"):
        pins_of = by_ref[u]
        wiring = (pins_of.get("2"), pins_of.get("11"), pins_of.get("22"))
        ok = wiring in (("/1V8", "GND", "/j3_oe_n"), ("1V8", "GND", "/j3_oe_n"))
        problems += not ok
        print(f"{'ok' if ok else 'WRONG':5} {u} DIR1 {wiring[0]}, DIR2 {wiring[1]}, OE {wiring[2]}")
    print(f"{len(pins)} pins, {problems} problems")
    sys.exit(1 if problems else 0)


if __name__ == "__main__":
    main()
