#!/usr/bin/env python3
"""Fault injection into the team's Python hardware model (Functional_Sim.ipynb),
checked against the die1 silicon outputs in runs/.

  fault_injection.py [path/to/Functional_Sim.ipynb]

The model is convolve_hardware_style() from the notebook's first cell, used
unmodified except for one inserted line: after each window pixel is read, it
goes through inject(value, stage), where stage = (K-1-row)*W + (K-1-col) is
the line-buffer shift stage that window tap reads (the RTL's
line_buffer[((K-1-row)*W) + (K-1-col)]).

A stuck flop at stage s, bit b corrupts every value at stages >= s, because
each later stage copies it. So inject() forces bit b at every tap whose stage
is >= s. FAULTS below is the die1 hypothesis.
"""
import json
import os
import re
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
NOTEBOOK = sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "../../Functional_Sim.ipynb")
TESTCASES = os.path.join(HERE, "../../testcases/5x5")
TARGETED = os.path.join(HERE, "targeted_tests")
RUNS = os.path.join(HERE, "runs")

# ---------------------------------------------------------------------------
# Load the notebook model, with the fault hook inserted
# ---------------------------------------------------------------------------
FAULTS = []          # list of (stage, bit, value); set per experiment


def inject(value, stage):
    for s, bit, v in FAULTS:
        if stage >= s:
            value = (value | (1 << bit)) if v else (value & ~(1 << bit))
    return value


nb = json.load(open(NOTEBOOK))
src = "".join(nb["cells"][0]["source"])
# Only numpy is needed by the model; the display/Colab imports are skipped
src = "\n".join(l for l in src.splitlines()
                if not re.match(r"\s*(import cv2|import matplotlib|from PIL|from google\.colab)", l))
hook_at = "                    window[row, col] = stream[idx]\n"
if src.count(hook_at) != 1:
    sys.exit("could not find the window read in convolve_hardware_style; notebook changed?")
src = src.replace(hook_at, hook_at +
                  "                    window[row, col] = inject(window[row, col], (kh - 1 - row) * w + (kw - 1 - col))\n")
model_ns = {"inject": inject}
exec(compile(src, NOTEBOOK + ":cell0", "exec"), model_ns)
convolve_hardware_style = model_ns["convolve_hardware_style"]


# ---------------------------------------------------------------------------
# Testcases and silicon outputs
# ---------------------------------------------------------------------------
def read_hex(path):
    return [int(t, 16) for t in open(path).read().split()]


def load_case(d):
    cfg = open(os.path.join(d, "config.yml")).read()
    norm = int(re.search(r"NORMALIZATION_VALUE=(\d+)", cfg).group(1))
    tmode = "TEST_MODE=1" in cfg
    k = [v - 256 if v > 127 else v for v in read_hex(os.path.join(d, "kernel.hex"))]
    kernel = np.array(k, dtype=np.int32).reshape(5, 5)
    img = np.array(read_hex(os.path.join(d, "input_image.hex")), dtype=np.int32).reshape(128, 128)
    if tmode:
        # The notebook has no test_mode; the RTL outputs window[4][4] (stage 0).
        # A single +1 at [4][4] with norm 1.0 gives exactly that value.
        kernel = np.zeros((5, 5), dtype=np.int32)
        kernel[4, 4] = 1
        norm = 32768
    return img, kernel, norm


def run_model(case_dir):
    img, kernel, norm = load_case(case_dir)
    r = convolve_hardware_style(img_nbit=img, kernel=kernel, norm_factor_int=norm,
                                normalize_width=16, bit_depth=8,
                                round_after_normalize=False, take_absolute_value=True,
                                pack_outputs_to_front=True)
    return r["sat_map"].reshape(-1)[:r["observed_output_count"]].tolist()


# die1 runs after the cable fix (2026-11-04 22:19 onward), every speed, S=0
DIE1_RUNS = [
    "20261104_221944_die1_all_8MHz_LA-B",
    "20261104_222052_die1_all_2p5MHz",
    "20261120_232214_die1_all_8MHz_recheck",
    "20261120_233040_die1_all_12p5MHz_S0",
    "20261120_233051_die1_all_25MHz_S0",
    "20261120_232537_die1_targeted_8MHz",
    "20261120_232716_die1_targeted_rerun",
]
# Pixels with a bit-7 drop from the intermittent dataout[7] link wire (pin 40),
# not the die (they match on rerun); see README
LINK_GLITCHES = {("20261120_232537_die1_targeted_8MHz", "pat_ramp_r0c0"): {144, 160, 162},
                 ("20261120_232537_die1_targeted_8MHz", "box_prbs"): {11014, 11015}}


def silicon_outputs():
    for run in DIE1_RUNS:
        for f in sorted(os.listdir(os.path.join(RUNS, run))):
            if not f.endswith(".hex8"):
                continue
            name = f[:-5]
            case = os.path.join(TESTCASES, name)
            if not os.path.isdir(case):
                case = os.path.join(TARGETED, name)
            yield run, name, case, read_hex(os.path.join(RUNS, run, f))


def main():
    global FAULTS
    cache = {}

    def model_for(case, faults):
        key = (case, tuple(faults))
        if key not in cache:
            global FAULTS
            FAULTS = list(faults)
            cache[key] = run_model(case)
        return cache[key]

    # 1. Fault-free model reproduces the golden expected outputs
    print("1. Notebook model, no fault, vs golden expected_output_image.hex")
    for name in sorted(os.listdir(TESTCASES)):
        d = os.path.join(TESTCASES, name)
        exp = read_hex(os.path.join(d, "expected_output_image.hex"))
        got = model_for(d, [])
        print(f"   {name:14s} {'match' if got == exp else f'{sum(a != b for a, b in zip(got, exp))} mismatches'}")

    # 2. Hypothesis vs every die1 silicon output, at both ends of the stage range
    #    and just outside it
    data = list(silicon_outputs())
    print(f"\n2. Fault hypotheses vs die1 silicon ({len(data)} outputs from {len(DIE1_RUNS)} runs)")
    for s in (4, 5, 128, 129):
        faults = [(s, 1, 0)]
        exact = 0
        worst = []
        for run, name, case, sil in data:
            pred = model_for(case, faults)
            skip = LINK_GLITCHES.get((run, name), set())
            bad = sum(1 for i, (a, b) in enumerate(zip(pred, sil)) if a != b and i not in skip)
            bad += abs(len(pred) - len(sil))
            if bad == 0:
                exact += 1
            else:
                worst.append((bad, f"{run[:15]}/{name}"))
        worst.sort(reverse=True)
        print(f"   bit 1 stuck-at-0 from stage {s:3d}: {exact}/{len(data)} outputs match exactly"
              + (f"; worst: {worst[:3]}" if worst else ""))

    # 3. No fault at all, for contrast
    exact = sum(1 for run, name, case, sil in data if model_for(case, []) == sil)
    print(f"   no fault:                          {exact}/{len(data)} outputs match exactly")


if __name__ == "__main__":
    main()
