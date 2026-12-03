# Hardware Manager commands for the cable check (role "pintest").
# make hw-pintest connects to the tester_serial board and loads this file.
#
# SAFETY: run with the chip PCB UNPOWERED and the chip NOT installed, or with
# the cable's far end unplugged and probed at its connector. 3.3 V driven into
# an unpowered chip back-powers it through its ESD diodes, and on the chip's
# outputs (dataout, output_valid, status) it would fight the chip.
#
# Signals are named by PYNQ header pin (15) or short name (datain0, pixel_valid,
# norm_valid, status1). Full names need braces in Tcl: {chip_datain[0]}.
#   pt_info               signal / PYNQ pin / far-end table, current pin state
#   pt_float              all pins hi-Z (safe state; also the reset state)
#   pt_high <sig>         <sig> high, every other link pin low
#   pt_low <sig>          <sig> low, every other link pin high
#   pt_blink <sig>        <sig> toggles 1 s high / 1 s low, every other pin low
#   pt_read               pad levels of all pins (whatever is driving them)
#   pt_shorts             automatic check for wires shorted to each other or to a
#                         rail (no meter; cannot find opens)
#   pt_walk ?-from sig?   guided multimeter walk (cable_walk_order) over all signals, GND and the
#                         unused power pins; results -> build/pintest/cable_check_*.txt
#
# Far-end labels come from cable_far_end in tcl/link_pins.tcl.

source [file normalize [file dirname [info script]]]/hw_access.tcl
source [file normalize [file dirname [info script]]]/link_pins.tcl

namespace eval pt {
    variable ID_VALUE C0F1CAB1
    variable R_ID    0x00
    variable R_OE    0x04
    variable R_OUT   0x08
    variable R_BLINK 0x0C
    variable R_IN    0x10
    variable R_INFO  0x14
    variable outdir  [file normalize [file dirname [info script]]/../build/pintest]
    # Pin index i = i-th entry of $link_pins (the order of link_io in pintest.v)
    variable sigs {}
    variable hdrs {}
    foreach {sig gpio hdr pkg dir} $::link_pins {
        lappend sigs $sig
        lappend hdrs $hdr
    }
    variable n [llength $sigs]
    variable all [expr {(1 << $n) - 1}]
    variable safety "SAFETY: chip PCB unpowered and chip removed (or far end unplugged)."
}

proc pt::check_id {} {
    variable ID_VALUE
    set id [format %08X [jtb::read1 $pt::R_ID]]
    if {$id ne $ID_VALUE} { error "not the cable check bitstream (ID $id); run make program-pintest" }
}

# Short form of a signal name: chip_datain[0] -> datain0
proc pt::short {sig} {
    return [string map {chip_ "" \[ "" \] "" normalization_valid norm_valid} $sig]
}

# Index of a signal given by name, short name or header pin number
proc pt::index {sig} {
    variable sigs
    variable hdrs
    set i [lsearch -exact $sigs $sig]
    if {$i < 0 && [string is integer -strict $sig]} { set i [lsearch -exact $hdrs $sig] }
    if {$i < 0} {
        for {set j 0} {$j < [llength $sigs]} {incr j} {
            if {[pt::short [lindex $sigs $j]] eq [pt::short $sig]} { set i $j; break }
        }
    }
    if {$i < 0} { error "unknown link signal or header pin '$sig' (see pt_info)" }
    return $i
}

proc pt::set_pins {oe out blink} {
    jtb::write $pt::R_BLINK [list $blink]
    jtb::write $pt::R_OUT   [list $out]
    jtb::write $pt::R_OE    [list $oe]
}

proc pt::read_in {} { return [jtb::read1 $pt::R_IN] }

proc pt::label {i} {
    return [format "%s (PYNQ pin %s)" [lindex $pt::sigs $i] [lindex $pt::hdrs $i]]
}

# Signal indices sorted by header pin
proc pt::by_header {} {
    set rows {}
    for {set i 0} {$i < $pt::n} {incr i} { lappend rows [list [lindex $pt::hdrs $i] $i] }
    set order {}
    foreach r [lsort -integer -index 0 $rows] { lappend order [lindex $r 1] }
    return $order
}

# Signal indices in probing order (cable_walk_order in tcl/link_pins.tcl)
proc pt::walk_order {} {
    set order {}
    foreach r [cable_walk_pins] { lappend order [pt::index [lindex $r 0]] }
    return $order
}

proc pt_info {} {
    pt::check_id
    set oe  [jtb::read1 $pt::R_OE]
    set out [jtb::read1 $pt::R_OUT]
    set bl  [jtb::read1 $pt::R_BLINK]
    set in  [pt::read_in]
    puts "Cable check bitstream, $pt::n pins. $pt::safety"
    puts [format "%-26s %-9s %-22s %-7s %s" signal "PYNQ pin" "far end" drive "pad"]
    foreach i [pt::by_header] {
        set sig [lindex $pt::sigs $i]
        set hdr [lindex $pt::hdrs $i]
        if {!(($oe >> $i) & 1)} {
            set d hi-Z
        } elseif {($bl >> $i) & 1} {
            set d blink
        } else {
            set d [expr {($out >> $i) & 1}]
        }
        puts [format "%-26s %-9s %-22s %-7s %d" $sig $hdr [cable_far_end $sig $hdr] $d [expr {($in >> $i) & 1}]]
    }
}

proc pt_float {} {
    pt::check_id
    pt::set_pins 0 0 0
    puts "All link pins hi-Z"
}

proc pt_high {sig} {
    pt::check_id
    set i [pt::index $sig]
    pt::set_pins $pt::all [expr {1 << $i}] 0
    puts "[pt::label $i] HIGH, all other link pins low"
}

proc pt_low {sig} {
    pt::check_id
    set i [pt::index $sig]
    pt::set_pins $pt::all [expr {$pt::all & ~(1 << $i)}] 0
    puts "[pt::label $i] LOW, all other link pins high"
}

proc pt_blink {sig} {
    pt::check_id
    set i [pt::index $sig]
    pt::set_pins $pt::all 0 [expr {1 << $i}]
    puts "[pt::label $i] toggling 1 s high / 1 s low, all other link pins low"
}

proc pt_read {} {
    pt::check_id
    set in [pt::read_in]
    foreach i [pt::by_header] {
        puts [format "%-26s pin %-3s %d" [lindex $pt::sigs $i] [lindex $pt::hdrs $i] [expr {($in >> $i) & 1}]]
    }
}

# Drive each pin, one at a time, against its idle level (all others hi-Z with
# their pull-downs, or the board's I2C pull-ups on 3/5/27/28) and look for
# other pins that follow it. Returns the number of problems found.
proc pt_shorts {} {
    pt::check_id
    pt::set_pins 0 0 0
    after 10
    set base [pt::read_in]
    set pulled {}
    foreach i [pt::by_header] {
        if {($base >> $i) & 1} { lappend pulled [lindex $pt::hdrs $i] }
    }
    puts "Idle levels: high on pins [expr {[llength $pulled] ? [join $pulled {, }] : {none}}] (expected: 3, 5, 27, 28 from the on-board pull-ups)"

    set problems 0
    set seen {}
    foreach i [pt::by_header] {
        set want [expr {!(($base >> $i) & 1)}]
        pt::set_pins [expr {1 << $i}] [expr {$want << $i}] 0
        after 2
        set in [pt::read_in]
        if {(($in >> $i) & 1) != $want} {
            puts "  FAIL [pt::label $i]: driven $want but reads [expr {!$want}] (shorted to a rail or a strong net)"
            incr problems
        }
        set changed [expr {($in ^ $base) & ~(1 << $i)}]
        for {set j 0} {$j < $pt::n} {incr j} {
            if {!(($changed >> $j) & 1)} continue
            set key [lsort [list $i $j]]
            if {$key in $seen} continue
            lappend seen $key
            puts "  FAIL short: [pt::label $i] <-> [pt::label $j]"
            incr problems
        }
    }
    pt::set_pins 0 0 0
    if {$problems == 0} {
        puts "No shorts between link wires ($pt::n pins checked). Opens need the multimeter walk (pt_walk)."
    } else {
        puts "$problems problem(s) found. All pins hi-Z."
    }
    return $problems
}

proc pt::ask {prompt choices} {
    while 1 {
        puts -nonewline "$prompt \[[join $choices /]\] "
        flush stdout
        set a [string tolower [string trim [gets stdin]]]
        if {$a eq "" && "ok" in $choices} { return ok }
        foreach c $choices {
            if {$a eq $c || $a eq [string index $c 0]} { return $c }
        }
    }
}

# Guided multimeter walk. Each step: drive one signal high (all others low),
# probe the far end with the meter's black lead on GND.
proc pt_walk {args} {
    pt::check_id
    set from ""
    foreach {k v} $args {
        switch -- $k {
            -from   { set from $v }
            default { error "usage: pt_walk ?-from sig?" }
        }
    }
    puts $pt::safety
    puts "Step 1: automatic short check"
    if {[pt_shorts] > 0} {
        puts "Fix the shorts first (or re-run with the far end unplugged to tell cable from PCB)."
        return
    }

    file mkdir $pt::outdir
    set path $pt::outdir/cable_check_[clock format [clock seconds] -format %Y%m%d_%H%M%S].txt
    set log [open $path w]
    puts $log "Cable check [clock format [clock seconds]]"
    puts $log "Automatic short check: pass"

    set order [pt::walk_order]
    if {$from ne ""} { set order [lrange $order [lsearch -exact $order [pt::index $from]] end] }
    set total [llength $order]
    set results {}
    puts "\nStep 2: signals. Black meter lead on a far-end GND, red lead on the contact named."
    puts "Answers: ok (Enter), fail, skip, repeat (drive it again), blink (toggle it 1 s high/low)\n"
    set k 0
    foreach i $order {
        incr k
        set sig [lindex $pt::sigs $i]
        set hdr [lindex $pt::hdrs $i]
        set far [cable_far_end $sig $hdr]
        pt_high $sig
        puts [format "\[%d/%d\] %s  PYNQ pin %s -> probe %s: expect ~3.3 V; every other signal contact 0 V" \
            $k $total $sig $hdr $far]
        while 1 {
            set a [pt::ask "  result?" {ok fail skip repeat blink}]
            if {$a eq "repeat"} { pt_high $sig; continue }
            if {$a eq "blink"}  { pt_blink $sig; continue }
            break
        }
        lappend results [list $sig $hdr $far $a]
        puts $log [format "%-26s PYNQ %-3s -> %-22s %s" $sig $hdr $far $a]
        flush $log
    }
    pt::set_pins 0 0 0

    puts "\nStep 3: ground and power (meter on continuity/ohms; all pins are hi-Z now)."
    foreach hdr $::link_gnd_pins {
        set far [cable_far_end GND$hdr $hdr]
        set a [pt::ask "  GND: PYNQ pin $hdr <-> $far reads ~0 ohm?" {ok fail skip}]
        lappend results [list GND $hdr $far $a]
        puts $log [format "%-26s PYNQ %-3s -> %-22s %s" GND $hdr $far $a]
    }
    foreach hdr {1 2 4 17} {
        set far [cable_far_end PWR$hdr $hdr]
        set a [pt::ask "  3V3/5V: PYNQ pin $hdr <-> $far is OPEN (not connected)?" {ok fail skip}]
        lappend results [list 3V3/5V $hdr $far $a]
        puts $log [format "%-26s PYNQ %-3s -> %-22s %s" "3V3/5V (open)" $hdr $far $a]
    }

    set fails {}
    set skips {}
    foreach r $results {
        lassign $r sig hdr far a
        if {$a eq "fail"} { lappend fails "$sig (pin $hdr)" }
        if {$a eq "skip"} { lappend skips "$sig (pin $hdr)" }
    }
    set summary [format "%d checks: %d failed, %d skipped" [llength $results] [llength $fails] [llength $skips]]
    puts $log $summary
    if {[llength $fails]} { puts $log "Failed: [join $fails {, }]" }
    if {[llength $skips]} { puts $log "Skipped: [join $skips {, }]" }
    close $log

    puts "\n$summary"
    if {[llength $fails]} { puts "Failed: [join $fails {, }]" }
    if {[llength $skips]} { puts "Skipped: [join $skips {, }]" }
    puts "All link pins hi-Z. Results: $path"
    return [expr {[llength $fails] == 0}]
}
