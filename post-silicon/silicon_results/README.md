# Silicon test results: conv_filter_chip (5x5, NORM_WIDTH 16)

Every hardware run of the real chip on the PYNQ-Z2 tester (`make chip-test`,
`post-silicon/single-fpga-testbench-validation`), kept for fault modelling against
the gate-level netlist. Newest summary first; details per run below.

| Die | Symptom | Best-fit fault (explains every output pixel of every run) |
|---|---|---|
| **die1** (first die) | test_mode passes; every filter wrong by small/even amounts | Pixel **bit 1 stuck at 0** in the line buffer from some shift stage *s*, 5 ≤ s ≤ 128, onward (window rows 0–3 see bit 1 = 0; row 4 is correct). Confirmed by 78 targeted tests: every stage 128–516 reads bit 1 = 0 for every pattern (constant 1, toggling every pixel, opposite neighbour bits), stages 0–4 are correct, and bits 0 and 2–7 are never affected, i.e. a pure stuck-at-0 with no bridging or transition behaviour. Byte-identical at 2.5, 8.33, 12.5 and 25 MHz, and on 2026-11-04 and 2026-11-20 |
| **die2** (second die) | test_mode passes; every filter outputs 0x00 | Normalization register never written: the chip ignores `normalization_valid`. Logic analyzer at the chip pins: the 2-cycle strobe arrives with correct timing, but status never shows LOAD_NORM (2); kernel load (status 1, 24 cycles) works. Not a bridge to kernel_valid/pixel_valid (valid_hiz run) |

## Layout

```
silicon_results/
  README.md
  runs/<timestamp>_<die>_<label>/      one make chip-test run
      summary.txt                      settings line + PASS/FAIL per testcase
      <testcase>.hex8                  chip output as captured by the tester (one byte per line)
      <testcase>.sr                    logic analyzer capture (sigrok; open in PulseView)
      <testcase>.cycles.csv.gz         same capture, one row per link clock cycle
  targeted_tests/<name>/               generated testcases (stimulus + fault-free expected output)
```

- Golden testcase stimulus (`<testcase>` without a path) is `testcases/5x5/<testcase>/`
  in this repo: `input_image.hex`, `kernel.hex`, `config.yml`
  (NORMALIZATION_VALUE, TEST_MODE), `expected_output_image.hex`.
- Targeted testcases use the same layout under `targeted_tests/`.
- `*.hex8` outputs have 15867 values (16384 inputs − 517 window fill), except
  in `valid_hiz` runs (see below).
- `*.cycles.csv.gz` columns: `cycle, sample, time_us, <channel...>`. Each row
  holds the levels one analyzer sample before a rising `clk` edge, i.e. what the
  chip captures on that edge (`scripts/sr_to_cycles.py`). At 8.33 MHz the
  analyzer (24 MS/s) has only ~2.9 samples per cycle, so edge-adjacent values
  can be off by one cycle; the 2.5 MHz captures are clean.

## Stimulus sequence (identical for every run; `rtl/dut_sequencer.v`, `rtl/link_phy.v`)

Link clock `clk` = 25/H MHz (H=3: 8.33 MHz, H=10: 2.5 MHz). Tester inputs change
on the falling edge, so they are stable at the chip's rising edge.

1. `reset_n` low 8 cycles, then high 10 cycles (reset synchronizer settle)
2. `kernel_valid` 25 cycles: kernel bytes 0..24 in `kernel.hex` order (row-major, signed)
3. 1 idle cycle
4. `normalization_valid` 2 cycles: NORMALIZATION_VALUE **high byte first**, then low byte
5. 1 idle cycle
6. `pixel_valid` 16384 consecutive cycles: `input_image.hex` in order (128x128, row-major); `test_mode` held at TEST_MODE for the whole run
7. Outputs: `output_valid` with `dataout`, sampled by the tester at sample phase S=0 (the link rising edge; see `rtl/link_phy.v`)

## Logic analyzer mappings

8-channel fx2 analyzer, probes on the chip/PCB side of the cable unless noted.
The names are also inside each `.sr` file.

| Map | D0 | D1 | D2 | D3 | D4 | D5 | D6 | D7 |
|---|---|---|---|---|---|---|---|---|
| A | clk | reset_n | kernel_valid | norm_valid | pixel_valid | output_valid | status0 | dataout0 |
| B | clk | reset_n | datain4 | datain3 | pixel_valid | output_valid | dataout4 | dataout7 |
| C | clk | reset_n | kernel_valid | norm_valid | pixel_valid | output_valid | status0 | status1 |

Trigger: rising `reset_n`, 5% pre-trigger. Sample rate 24 MS/s, except 12 MS/s where noted.

## Tester bitstreams

- **Until 2026-11-11 13:15:** tester built 2026-10-28 from commit 67902ae (link drives all valids push-pull).
- **From 2026-11-11 13:20:** rebuilt with the `valid_hiz` CONFIG bit (`rtl/link_phy.v`), md5 `e99dd2f730f5aab4f70418efaecfc164`. With valid_hiz off it behaves identically (xsim regression passes).
- **valid_hiz=1:** idle valids are Hi-Z with the FPGA pull-down; release decays slowly, so valids stay high 0.5–3.5 cycles longer and output counts can be off by +2.

## Runs

| Run | Die | Settings | Result / notes |
|---|---|---|---|
| 20261104_214657_die1_cablefault_tm-id_LA-A | die1 | 8.33 MHz, test_mode + identity, LA map A | **Cable faults present** (datain[4] pin 21, dataout[4] pin 36, dataout[7] pin 40 open). test_mode = expected & ~0x90 |
| 20261104_214815_die1_cablefault_repeat | die1 | 8.33 MHz, repeat ×2, no LA | same as above, deterministic |
| 20261104_214839_die1_cablefault_all | die1 | 8.33 MHz, all 9 golden, no LA | cable faults + die1 fault combined |
| 20261104_215439_die1_cablefault_tm_LA-B | die1 | 2.5 MHz, test_mode, LA map B | located the 3 open wires |
| 20261104_221912_die1_tm_LA-B | die1 | 2.5 MHz, test_mode, LA map B | **wires fixed**: test_mode PASS; datain/dataout bits verified at chip pins |
| 20261104_221944_die1_all_8MHz_LA-B | die1 | 8.33 MHz, all 9 golden, LA map B | **reference die1 dataset**: 1/9 pass (test_mode) |
| 20261104_222052_die1_all_2p5MHz | die1 | 2.5 MHz, all 9 golden, no LA | byte-identical to 8.33 MHz → not timing |
| 20261111_121902_die2_all_8MHz | die2 | 8.33 MHz, all 9 golden, no LA | **reference die2 dataset**: test_mode PASS, all filters 0x00 |
| 20261111_122238_die2_id | die2 | 2.5 MHz, identity, no LA | all 0x00 |
| 20261111_122517_die2_id_capfail | die2 | 2.5 MHz, identity | capture failed (analyzer re-enumerating) |
| 20261111_122606_die2_id_LA-C | die2 | 2.5 MHz, identity, LA map C | **norm_valid present at pin, status never 2** |
| 20261111_130557_die2_id_noLA, _130647_die2_id_noLA2 | die2 | 2.5 MHz, identity | after reseating: still 0x00 (analyzer disconnected) |
| 20261111_130809/130851/131020_die2_id_capfail2-4 | die2 | 2.5 MHz, identity | captures failed: 24 MS/s streaming not sustained behind a USB hub |
| 20261111_131348_die2_id_LA-C_12MSps | die2 | 2.5 MHz, identity, LA map C, 12 MS/s | same as 122606 (reproduced after reseat) |
| 20261111_132021_die2_id_validhiz_LA-C_12MSps | die2 | 2.5 MHz, identity, **valid_hiz=1**, LA map C | still no LOAD_NORM, no ERROR; only sub-cycle crosstalk blips on floating kernel_valid → not bridged to another valid |
| 20261120_232214_die1_all_8MHz_recheck | die1 | 8.33 MHz, all 9 golden, no LA | die1 re-inserted: **byte-identical** to 20261104_221944 |
| 20261120_232537_die1_targeted_8MHz | die1 | 8.33 MHz, 78 targeted tests | 35/78 pass (all row-4 taps, test_mode, const 00/55/FD); **76/78 match the stuck-at model exactly**. pat_ramp_r0c0 (3 px) and box_prbs (2 px) also lost **bit 7** on single pixels: intermittent `dataout[7]` link wire (pin 40, repaired 11-04), not the die; see rerun |
| 20261120_232716_die1_targeted_rerun | die1 | 8.33 MHz, pat_ramp_r0c0 ×2, box_prbs ×2, pat_constFF_r4c4 | both now match the stuck-at model exactly (repeated names overwrite: files hold the last run) |
| 20261120_232806_die1_all_12p5MHz_S1 | die1 | 12.5 MHz, **S=1**, all 9 golden | wrong sample phase for the chip: test_mode fails too. Not a die effect |
| 20261120_232929 … 233020_die1_tm-id_<f>_S<n> | die1 | sample-phase sweep, test_mode + identity | 12.5 MHz: S=0 ✓, S=1 ✗, S=2 ✗ (count 15868), S=3 ✓. 25 MHz: S=0 ✓, S=1 ✗ (✓ = test_mode pass and identity = fault signature only). **The chip needs S=0 at H ≤ 2** (the DUT FPGA board needed S=1) |
| 20261120_233040_die1_all_12p5MHz_S0 | die1 | 12.5 MHz, S=0, all 9 golden | byte-identical to 8.33 MHz |
| 20261120_233051_die1_all_25MHz_S0 | die1 | 25 MHz, S=0, all 9 golden | byte-identical to 8.33 MHz: the fault is frequency independent up to the link maximum |

## Targeted tests (`targeted_tests/`, generated by `scripts/conv_model.py gen`)

Expected outputs are the fault-free model (`scripts/conv_model.py selfcheck`
reproduces every golden testcase exactly). With norm = 32768 and a single +1
kernel tap, the output *is* that window tap's pixel, so a test reads one shift
stage of the line buffer directly. Tap (r, c) is shift stage (4−r)·128 + (4−c).

| Tests | Purpose |
|---|---|
| `tap_r{r}c{c}_prbs` (25) | each window tap alone over a pseudo-random image: direct read of stages 0–4, 128–132, 256–260, 384–388, 512–516 |
| `pat_<pattern>_r{r}c{c}` (50) | patterns through taps (4,4) s0, (4,0) s4, (3,4) s128, (2,2) s258, (0,0) s516. Patterns: const 00/FF/02/FD/55/AA, alternating 00/FF, 00/02, FD/FF per pixel, ramp (i & 0xFF). These separate stuck-at-0/1 from bridging with bits 0/2 and from transition/data-dependent faults |
| `testmode_prbs` | test_mode passthrough (stage 0) on the PRBS image |
| `box_prbs`, `checker_prbs` | the fault through the full adder tree (all +1, norm 1311; ±1 checkerboard, norm 32768) |

Regenerate with `python3 scripts/conv_model.py gen <dir>` (deterministic). Run
with `make chip-test CHIP_GROUP=<abs path to targeted_tests>`.

### die1 targeted findings (20261120_232537 + rerun)

- **Stages 0–4** (row 4 taps), **test_mode**: correct for every pattern and the PRBS image.
- **Stages 128–516** (rows 0–3): output = input & 0xFD for every pattern:
  - const 0x02 → 0x00, const 0xFF → 0xFD, const 0xAA → 0xA8, 0x00/0x02 toggling → 0x00
  - const 0x00, 0x55 and 0xFD unchanged (bit 1 already 0)
- **No bridging**: bit 1 is lost whether bits 0 and 2 are both 0 (0x02), both 1 (0xFF) or alternating (0xAA, 0x55). So it is not an AND/OR bridge to a neighbouring bit.
- **No transition or data dependence**: bit 1 toggling every pixel (0x00/0x02, 0xFD/0xFF) gives the same stuck-0. No stage between 5 and 127 is observable (no window tap), so *s* can't be narrowed further from outside.
- **Gate-level fault simulation**: inject stuck-at-0 on bit 1 of each `line_buffer[s]` flop (D, Q, or the cells between stages) for s = 5..128. Every candidate should reproduce these outputs exactly.

### Sample phase for the real chip

Use **S = 0** at every link speed (`CHIP_SAMPLE=0`; it is already the default
for H ≥ 3). The `jtb_link` default of S = 1 for H ≤ 2 was measured on the FPGA
DUT board. The chip's outputs change earlier, so S = 1 lands on the transition.
