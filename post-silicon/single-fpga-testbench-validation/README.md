# FPGA testbench for conv_filter_chip (PYNQ-Z2)

A PYNQ-Z2 tester drives the chip over the Raspberry Pi header and checks its
output against the golden testcases in `testcases/5x5/`. Everything is
controlled over JTAG (JTAG-to-AXI) from a Vivado Tcl shell or from batch
`make` targets. The same bitstream can also run the chip RTL inside the FPGA
(no chip needed) and show a live HDMI demo.

All commands run from this directory. `make help`-style notes are at the top
of the `Makefile`.

## Setup

- Vivado 2026.1. By default the Makefile runs it in a distrobox container
  called `vivado`. With a native install:
  `make <target> DISTROBOX= XILINX_SETTINGS=/path/to/Vivado/2026.1/settings64.sh`
- Generated RTL (ignored by git), needed once on a fresh checkout:
  ```
  python3 scripts/gen_kernel_rom.py ../../testcases/5x5 rtl/kernel_rom.v
  python3 scripts/gen_font.py rtl/font_rom.v
  ```
- With two boards connected, run `make list-boards` and put the JTAG serials in
  `boards.local.tcl` (not in git):
  ```
  set tester_serial 1234-dut
  set dut_serial    1234-tul
  ```
- Board switches: **sw[0] down** (up holds the clocks in reset and JTAG
  can't reach the design), **sw[1] down** for testing (up turns on HDMI live mode).

## Build and program the tester

```
make fetch-ip      # once: Digilent HDMI sources into third_party/
make ip            # once: vendor IP into ip/
make bit           # tester bitstream -> build/tester/testbench.bit (~10 min)
make program       # program the tester board
```

Program again after every power cycle. If `make chip-test` or `make hw` says
`no hw_axi found`, the board lost its bitstream or sw[0] is up.

## Run testcases on the chip (batch)

```
make chip-test                                  # all 9 golden testcases at 8.33 MHz
make chip-test CHIP_TESTS=identity,test_mode    # a subset
make chip-test CHIP_HALF=1 CHIP_SAMPLE=0        # 25 MHz
make chip-test CHIP_GROUP=/abs/path/to/dir      # every testcase directory under dir
```

| Variable | Default | Meaning |
|---|---|---|
| `CHIP_HALF` | 3 | link clock = 25/H MHz (1: 25, 2: 12.5, 3: 8.33, 10: 2.5) |
| `CHIP_SAMPLE` | auto | tester sample phase, 20 ns steps. **Use 0 for the real chip at every speed**: the auto value at H ≤ 2 (1) was measured on the FPGA DUT board and samples the chip's outputs mid-transition |
| `CHIP_GROUP` | 5x5 | testcase group under `testcases/`, or an absolute directory |
| `CHIP_TESTS` | all | comma-separated testcase names |
| `CHIP_LA` | 1 | logic analyzer capture per run if an fx2 analyzer is plugged in (0: off) |
| `CHIP_LA_MHZ` | 24 | analyzer sample rate; use 12 if it is behind a USB hub |
| `CHIP_VALID_HIZ` | 0 | 1: idle valids Hi-Z (finds bridged valid lines; output counts can be off by +2) |

Results go to `build/chip_test/<timestamp>/`: `summary.txt`, one `<testcase>.hex8`
output per test, and `<testcase>.sr` analyzer captures. The PASS/FAIL detail
(first mismatch) is in `build/chip_test.log`. Copy runs worth keeping to
`../silicon_results/runs/` and note them in its README.

A testcase is a directory with `config.yml` (`NORMALIZATION_VALUE=`,
`TEST_MODE=`), `kernel.hex` (25 signed bytes, row-major), `input_image.hex`
(128x128 bytes) and `expected_output_image.hex` (15867 bytes).
`scripts/conv_model.py gen <dir>` writes the targeted single-tap and
bit-pattern tests; `scripts/conv_model.py selfcheck` checks the model against
the golden testcases.

Analyzer channels are set in `ct::la_channels` at the top of `tcl/chip_test.tcl`;
change the names there when you move probes. `scripts/sr_to_cycles.py
capture.sr` converts a capture to one CSV row per link clock.

## Run testcases interactively

```
make hw            # Vivado Tcl shell, connected to the tester
```

```
jtb_id                              ;# C0F10005 = tester bitstream
jtb_config -ext 1                   ;# use the chip over the link (0: RTL inside the FPGA)
jtb_link -half 3 -sample 0          ;# 8.33 MHz, sample phase 0
jtb_run_testcase 5x5/emboss         ;# PASS/FAIL with the first mismatch
jtb_run_testcase 5x5/emboss out.hex8   ;# also save the output
jtb_run_all 5x5                     ;# every testcase in the group
jtb_status                          ;# busy/done, capture count, chip status, config
jtb_sweep_sample 5x5/test_mode      ;# PASS/FAIL at every sample phase (timing eye)
```

Lower level: `jtb_set_kernel`, `jtb_set_norm`, `jtb_write_image`, `jtb_start`,
`jtb_wait_done`, `jtb_read_capture`. They are listed at the top of `tcl/hw_access.tcl`.

Without a chip, `jtb_config -ext 0` runs the same testcases on the chip RTL
inside the FPGA. Every testcase should pass; this checks the tester itself.
`make sim` runs the full xsim regression of the tester.

## HDMI live demo

Laptop to HDMI IN (it appears as a 1280x720 display called "CONV FILTER"), monitor to
HDMI OUT, then sw[1] up or `jtb_live on`. BTN0/BTN1 or `jtb_kernel_select <name>`
pick the filter. With the chip: `jtb_config -ext 1`, `jtb_link -half 3 -sample 0`,
then `jtb_live on`. `jtb_video_status` shows HDMI lock and frame rates.

## Cable check (before connecting a chip)

Checks a tester-to-chip-PCB cable with a multimeter. Chip PCB **unpowered and
chip removed**, or the cable's far end unplugged.

```
make bit-pintest program-pintest
make hw-pintest
pt_walk            ;# automatic short check, then a guided walk through every wire
```

Other commands: `pt_shorts`, `pt_high <pin|name>`, `pt_blink <pin|name>`,
`pt_float`, `pt_info`. `make cable-table` prints a paper checklist. Reprogram the
tester bitstream (`make program`) afterwards.

## Two-board mode

The chip RTL on a second PYNQ-Z2 instead of the chip: `make bit-dut program-dut`,
wire header pin N to pin N (see `make pinout` / `docs/two_fpga_pinout.pdf`),
then the same `jtb_config -ext 1` flow.
