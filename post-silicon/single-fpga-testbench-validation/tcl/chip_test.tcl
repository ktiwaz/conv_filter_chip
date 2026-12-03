# Batch test of the real chip over the RPi-header link (no HDMI live mode):
# every golden testcase at a fixed link clock, with an optional logic
# analyzer capture (fx2lafw, sigrok-cli) of each run.
#
#   make chip-test [CHIP_HALF=3] [CHIP_SAMPLE=S] [CHIP_GROUP=5x5] [CHIP_LA=1] [CHIP_TESTS=emboss,identity]
#   vivado -mode batch -source tcl/chip_test.tcl -tclargs ?-half H? ?-sample S? ?-group G? ?-la 0|1? ?-la_mhz M? ?-tests a,b?
# CHIP_VALID_HIZ=1: valids Hi-Z when low (finds valid lines bridged together:
# the DUT then sees two valids at once and reports ERROR).
# Analyzer sample rate (CHIP_LA_MHZ, default 24): use 12 behind a busy USB hub,
# where 24 MS/s streaming stops after a few packets
#
# The tester bitstream must be programmed (make program) and sw[1] down (sw[1]
# up turns HDMI live mode on). The link clock is 25/H MHz: H=3 -> 8.33 MHz.
#
# Results go to build/chip_test/<timestamp>/: summary.txt, <testcase>.hex8
# (captured output) and <testcase>.sr (open with PulseView).
#
# Logic analyzer: channels as wired (la_channels below), triggered on the
# reset_n rising edge at the start of each run, with 5% pre-trigger so the
# reset pulse is visible.

source [file normalize [file dirname [info script]]]/hw_access.tcl

namespace eval ct {
    variable la_channels {D0=clk D1=reset_n D2=kernel_valid D3=norm_valid
                          D4=pixel_valid D5=output_valid D6=status0 D7=status1}
    variable la_rate     24000000
    variable la_trigger  reset_n=r
    # Seconds between starting sigrok-cli and the run (firmware upload + arm)
    variable la_arm_s    2.5
    variable la_pid      ""
    variable la_t0       0
}

# sigrok-cli runs on the host; from inside the Vivado distrobox go through
# distrobox-host-exec
proc ct::sigrok {} {
    if {[file exists /run/.containerenv]} { return {distrobox-host-exec sigrok-cli} }
    return sigrok-cli
}

proc ct::la_present {} {
    if {[catch {exec {*}[ct::sigrok] --scan 2>@1} out]} { return 0 }
    return [string match *fx2lafw* $out]
}

# Long enough for reset + kernel + norm + all pixels + pipeline, twice over
proc ct::la_samples {half} {
    set cycles [expr {16384 + 2000}]
    set secs [expr {2.0 * $cycles * 2 * $half * 20e-9}]
    return [expr {int(ceil($secs * $ct::la_rate))}]
}

proc ct::la_start {path half log} {
    variable la_channels
    set cmd [list {*}[ct::sigrok] -d fx2lafw --channels [join $la_channels ,] \
        --config samplerate=[expr {$ct::la_rate / 1000000}]m:captureratio=5 \
        --samples [ct::la_samples $half] -t $ct::la_trigger -o $path]
    set ct::la_pid [exec {*}$cmd >& $log &]
    set ct::la_t0 [clock milliseconds]
}

# jtb::pre_start hook: make sure the analyzer has had time to arm
proc ct::la_wait_armed {} {
    set left [expr {int($ct::la_arm_s * 1000) - ([clock milliseconds] - $ct::la_t0)}]
    if {$left > 0} { after $left }
}

# Background children are never reaped by Tcl, so a finished one stays a zombie
proc ct::running {pid} {
    if {[catch {open /proc/$pid/stat r} f]} { return 0 }
    set stat [read $f]
    close $f
    return [expr {[lindex [string range $stat [expr {[string last ) $stat] + 2}] end] 0] ne "Z"}]
}

# Wait for sigrok-cli to finish (it exits after its sample count); 0 if it
# never triggered
proc ct::la_finish {{timeout_ms 10000}} {
    set t0 [clock milliseconds]
    while {[ct::running [lindex $ct::la_pid 0]]} {
        if {[clock milliseconds] - $t0 > $timeout_ms} {
            catch {exec kill {*}$ct::la_pid}
            # distrobox-host-exec doesn't forward the kill to the host process
            if {[file exists /run/.containerenv]} {
                catch {exec distrobox-host-exec pkill -f "sigrok-cli -d fx2lafw"}
            }
            after 500
            return 0
        }
        after 50
    }
    return 1
}

proc chip_test {args} {
    set half 3
    set sample ""
    set group 5x5
    set la 1
    set tests {}
    set vhiz 0
    foreach {k v} $args {
        switch -- $k {
            -half   { set half $v }
            -sample { set sample $v }
            -group  { set group $v }
            -la     { set la $v }
            -tests  { set tests [split $v ,] }
            -la_mhz { set ct::la_rate [expr {int($v * 1000000)}] }
            -valid_hiz { set vhiz $v }
            default { error "usage: chip_test ?-half H? ?-sample S? ?-group G? ?-la 0|1? ?-la_mhz M? ?-valid_hiz 0|1? ?-tests a,b,...?" }
        }
    }

    set id [format %08X [jtb::read1 $jtb::ID]]
    if {$id ne $jtb::ID_VALUE} { error "not the tester bitstream (ID $id); run make program" }

    set out [jtb::path build/chip_test/[clock format [clock seconds] -format %Y%m%d_%H%M%S]]
    file mkdir $out

    jtb_live off
    jtb_config -ext 1 -pattern 0 -valid_hiz $vhiz
    if {$sample eq ""} { jtb_link -half $half } else { jtb_link -half $half -sample $sample }
    set link [jtb::read1 $jtb::LINK]
    set mhz [expr {25.0 / $half}]
    set s [expr {($link >> 8) & 0xFF}]

    # The first scan after plugging in uploads the fx2lafw firmware and the
    # analyzer re-enumerates; scan again once it is back
    if {$la && (![ct::la_present] || [after 3000] ne "" || ![ct::la_present])} {
        puts "WARNING: no fx2lafw logic analyzer found (sigrok-cli --scan); running without captures"
        set la 0
    }

    if {[llength $tests] == 0} {
        set root [jtb::testcase_dir $group]
        foreach dir [lsort [glob -type d $root/*]] {
            if {[file exists $dir/config.yml]} { lappend tests $dir }
        }
    } else {
        set tests [lmap t $tests { expr {[string match */* $t] ? $t : "$group/$t"} }]
    }

    set sum [open $out/summary.txt w]
    puts $sum [format "Chip test %s: link %.2f MHz (H=%d), sample S=%d (%d ns), logic analyzer %s" \
        [clock format [clock seconds]] $mhz $half $s [expr {$s * 20}] \
        [expr {$la ? "on ([expr {$ct::la_rate / 1000000}] MS/s)" : "off"}]]
    if {$vhiz} { puts $sum "valid_hiz: kernel/normalization/pixel_valid Hi-Z (pull-down) when low" }

    set pass 0
    foreach t $tests {
        set name [file tail $t]
        if {$la} {
            ct::la_start $out/$name.sr $half $out/$name.sigrok.log
            set jtb::pre_start ct::la_wait_armed
        }
        if {[catch {jtb_run_testcase $t $out/$name.hex8} ok]} {
            puts "ERROR $name: $ok"
            set ok 0
        }
        set jtb::pre_start ""
        set cap ""
        if {$la} {
            if {![ct::la_finish]} {
                set cap "  capture: NO TRIGGER (check the reset_n probe)"
            } elseif {![file exists $out/$name.sr]} {
                set cap "  capture: FAILED (see $name.sigrok.log)"
            } else {
                set cap "  capture $name.sr"
            }
        }
        incr pass $ok
        puts $sum [format "%s %-20s%s" [expr {$ok ? "PASS" : "FAIL"}] $name $cap]
        flush $sum
        if {$cap ne ""} { puts $cap }
    }
    set line [format "%d / %d testcases passed at %.2f MHz" $pass [llength $tests] $mhz]
    puts $sum $line
    close $sum
    puts $line
    puts "Results: $out"
    return [expr {$pass == [llength $tests]}]
}

# make chip-test: connect, run with the -tclargs options, exit 1 on any failure
if {[info exists ::argv] && [lindex $::argv 0] eq "run"} {
    jtb_connect
    exit [expr {[chip_test {*}[lrange $::argv 1 end]] ? 0 : 1}]
}
