# Run every behavioral testbench in sim_1 and judge each one by its own
# simulate.log.
#
# Why launch_simulation is wrapped in catch:
# Vivado on Windows can print
#   ERROR: [Common 17-180] Spawn failed: The operation completed successfully.
# right after "Simulation top is ...". Compile, elaborate and simulate then
# run normally and the testbench prints PASS, but launch_simulation still
# returns a Tcl error ("failed due to earlier errors"), which used to abort
# this whole script. The error is intermittent (it hit a different testbench
# on each run) and is not caused by the HDL. So the launch error is only
# reported here, and pass/fail is decided by the freshly written
# simulate.log. If no new log appears, the launch is retried.
#
# Keep this file ASCII-only: Vivado on Chinese Windows reads .tcl files as
# GBK, so UTF-8 Chinese text in it turns into mojibake.

set root [file normalize [file join [file dirname [info script]] ..]]
source [file join $root scripts create_project.tcl]

set tops {tb_cnn_core tb_normalizer tb_mouse tb_oled tb_vga tb_full_system tb_mp_cooldown tb_game_ctrl tb_defence_ctrl tb_oled_ui tb_ui_ctrl}
set max_attempts 3
set sim_dir [file join [get_property DIRECTORY [current_project]] cnn_mouse_oled.sim sim_1 behav xsim]
set log [file join $sim_dir simulate.log]
set summary {}
set failed {}

foreach top $tops {
    set_property top $top [get_filesets sim_1]
    update_compile_order -fileset sim_1

    set saved [file join $root reports vivado_${top}.log]
    catch {file delete -force $saved}
    set have_log 0
    for {set attempt 1} {$attempt <= $max_attempts} {incr attempt} {
        # Delete the previous log so an old PASS can never be counted again.
        catch {file delete -force $log}
        set started [clock seconds]
        # create_project.tcl sets xsim.simulate.runtime=all, so
        # launch_simulation itself runs the testbench to $finish.
        if {[catch {launch_simulation -simset sim_1 -mode behavioral} launch_msg]} {
            puts "NOTE: launch_simulation returned an error for $top (attempt $attempt):"
            puts "      $launch_msg"
            puts "      Checking simulate.log to see whether the simulation itself ran."
        }
        catch {close_sim -force -quiet}
        if {[file exists $log] && [file mtime $log] >= $started} {
            set have_log 1
            break
        }
        puts "NOTE: $top wrote no new simulate.log on attempt $attempt."
        if {$attempt < $max_attempts} {
            puts "      Retrying in 3 s."
            after 3000
        }
    }

    if {!$have_log} {
        lappend failed $top
        lappend summary [format "%-16s NO LOG (launch failed %d times)" $top $max_attempts]
        continue
    }

    set fh [open $log r]
    set content [read $fh]
    close $fh
    file copy -force $log $saved

    if {[string first "PASS $top" $content] < 0 || [regexp -nocase {(^|\n)[ \t]*(fatal:|error:)} $content]} {
        lappend failed $top
        lappend summary [format "%-16s FAIL  see %s" $top $saved]
    } else {
        lappend summary [format "%-16s PASS" $top]
    }
}

puts "==================== simulation summary ===================="
foreach line $summary { puts $line }
puts "============================================================"
if {[llength $failed] > 0} {
    error "Simulation did not PASS: [join $failed {, }]. Inspect reports/vivado_<tb>.log and find the FIRST file-read warning or Fatal message."
}
puts "All [llength $tops] testbenches PASSED."
