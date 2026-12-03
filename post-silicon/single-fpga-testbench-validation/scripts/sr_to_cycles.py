#!/usr/bin/env python3
"""Convert a logic analyzer capture (sigrok .sr from make chip-test) to one CSV
row per link clock cycle, for comparison with a gate-level simulation.

  sr_to_cycles.py <capture.sr> [out.csv]      (default: <capture>.cycles.csv)

The channel named "clk" is the link clock. Each row holds every channel's
level one sample before a rising clk edge, i.e. what the chip's flops capture
on that edge. Columns: cycle, sample (index of the edge), time_us, <channels...>.
Needs sigrok-cli on PATH.
"""
import os
import subprocess
import sys
import tempfile


def channels_and_rate(sr):
    info = subprocess.run(["sigrok-cli", "-i", sr, "--show"], capture_output=True, text=True,
                          check=True).stdout
    rate = None
    names = []
    for line in info.splitlines():
        if line.startswith("Samplerate:"):
            rate = float(line.split()[1])
        elif line.startswith("- ") and line.endswith(": logic"):
            names.append(line[2:-len(": logic")])
    return names, rate


def main():
    if len(sys.argv) not in (2, 3):
        print(__doc__)
        sys.exit(2)
    sr = sys.argv[1]
    out = sys.argv[2] if len(sys.argv) == 3 else os.path.splitext(sr)[0] + ".cycles.csv"
    names, rate = channels_and_rate(sr)
    if "clk" not in names:
        sys.exit(f"{sr}: no channel named clk (channels: {names})")
    with tempfile.NamedTemporaryFile(suffix=".bin") as tmp:
        subprocess.run(["sigrok-cli", "-i", sr, "-O", "binary", "-o", tmp.name], check=True)
        data = open(tmp.name, "rb").read()
    ck = names.index("clk")
    rows = 0
    with open(out, "w") as f:
        f.write("cycle,sample,time_us," + ",".join(names) + "\n")
        for i in range(1, len(data)):
            if (data[i] >> ck) & 1 and not (data[i - 1] >> ck) & 1:
                v = data[i - 1]
                f.write(f"{rows},{i},{i / rate * 1e6:.3f}," +
                        ",".join(str((v >> b) & 1) for b in range(len(names))) + "\n")
                rows += 1
    print(f"{out}: {rows} cycles, {len(data)} samples at {rate / 1e6:g} MS/s, channels {names}")


if __name__ == "__main__":
    main()
