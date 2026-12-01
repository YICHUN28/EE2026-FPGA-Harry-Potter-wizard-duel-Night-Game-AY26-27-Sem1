set root [file normalize [file join [file dirname [info script]] ..]]
set project_dir [file join $root vivado_project]
if {[current_project -quiet] ne ""} {
    if {[file normalize [get_property DIRECTORY [current_project]]] ne $project_dir} {
        error "Please close the other Vivado project before creating this project."
    }
} elseif {[file exists [file join $project_dir cnn_mouse_oled.xpr]]} {
    open_project [file join $project_dir cnn_mouse_oled.xpr]
} else {
    create_project cnn_mouse_oled $project_dir -part xc7a35tcpg236-1
    set_property target_language Verilog [current_project]
    add_files -norecurse [glob [file join $root rtl *.v]]
    add_files -norecurse [glob [file join $root mem *.mem]]
    add_files -fileset constrs_1 -norecurse [list [file join $root constraints basys3.xdc]]
    add_files -fileset sim_1 -norecurse [glob [file join $root sim *.sv]]
    add_files -fileset sim_1 -norecurse [glob [file join $root sim *.vh]]
}
# Make the project use exactly the files in this folder ($root).
# - A copied or moved project can still point at an older copy somewhere else
#   (for example a download folder). Those entries are removed from the project
#   (the files on disk are not touched).
# - Files added to the folders later (rtl/vga_mirror.v, sim/tb_vga.sv, ...) are added.
proc in_folder {path folder} {
    set p [string tolower [file normalize $path]]
    set f [string tolower [file normalize $folder]]
    return [expr {[string first "$f/" $p] == 0}]
}
proc sync_files {fileset root paths} {
    set known {}
    foreach existing [get_files -quiet -of_objects [get_filesets $fileset]] {
        if {[in_folder $existing $root]} {
            lappend known [string tolower [file normalize $existing]]
        } elseif {![catch {remove_files -fileset $fileset [list $existing]}]} {
            puts "Removed from $fileset (file is outside $root): $existing"
        }
    }
    foreach path $paths {
        set path [file normalize $path]
        if {[lsearch -exact $known [string tolower $path]] < 0} {
            add_files -fileset $fileset -norecurse $path
            puts "Added to $fileset: $path"
        }
    }
}
set xdc [file normalize [file join $root constraints basys3.xdc]]
set fh [open $xdc r];set xdc_text [read $fh];close $fh
if {[regexp -line {^[ \t]*(for|foreach|while)[ \t]} $xdc_text]} {
    error "$xdc contains a Tcl loop. XDC files do not support loops, so led/seg/an would get no pins. Use the basys3.xdc from the latest zip."
}
# Files from earlier versions that are no longer used. Extracting a new zip over the
# folder does not delete them, so keep them out of the project.
set obsolete [list [file normalize [file join $root rtl vga_mirror.v]] \
                  [file normalize [file join $root rtl duel_demo.v]] \
                  [file normalize [file join $root sim tb_duel_demo.sv]] \
                  [file normalize [file join $root mem game_bg.mem]] \
                  [file normalize [file join $root mem game_witch.mem]] \
                  [file normalize [file join $root mem game_fx.mem]]]
foreach old $obsolete {
    foreach obsolete_fs {sources_1 sim_1} {
        foreach obsolete_f [get_files -quiet -of_objects [get_filesets $obsolete_fs]] {
            if {[string tolower [file normalize $obsolete_f]] eq [string tolower $old]} {
                catch {remove_files -fileset $obsolete_fs [list $obsolete_f]}
                puts "Removed obsolete file from $obsolete_fs: $obsolete_f"
            }
        }
    }
    if {[file exists $old]} { puts "NOTE: $old is no longer used and can be deleted." }
}
set rtl_files {}
foreach rtl_f [glob [file join $root rtl *.v]] {
    if {[lsearch -exact $obsolete [file normalize $rtl_f]] < 0} { lappend rtl_files $rtl_f }
}
set mem_files {}
foreach mem_f [glob [file join $root mem *.mem]] {
    if {[lsearch -exact $obsolete [file normalize $mem_f]] < 0} { lappend mem_files $mem_f }
}
sync_files sources_1 $root [concat $rtl_files $mem_files]
sync_files constrs_1 $root [list $xdc]
set sim_files {}
foreach sim_f [concat [glob [file join $root sim *.sv]] [glob [file join $root sim *.vh]]] {
    if {[lsearch -exact $obsolete [file normalize $sim_f]] < 0} { lappend sim_files $sim_f }
}
sync_files sim_1 $root $sim_files
puts "Using sources from:  $root"
puts "Using constraints:   [get_files -of_objects [get_filesets constrs_1]]"
# Files the bitstream needs: missing ones stop the script.
foreach relative {rtl/ui_support.v rtl/mouse_controller.v rtl/ps2_link.v rtl/drawing_canvas.v rtl/input_normalizer.v rtl/cnn_core.v rtl/oled_ui.v rtl/oled_rgb.v rtl/vga_display.v rtl/mp_cooldown.v rtl/game_ctrl.v rtl/defence_ctrl.v rtl/ui_ctrl.v rtl/basys3_cnn_top.v mem/conv_weights.mem mem/conv_biases.mem mem/fc_weights.mem mem/fc_biases.mem mem/game_bg0.mem mem/game_bg1.mem mem/game_bg2.mem mem/game_bg3.mem mem/game_bgpal.mem mem/game_sprite.mem mem/game_sprite_cov.mem mem/game_spritepal.mem mem/game_flight.mem mem/game_pal.mem mem/def_sprite.mem mem/def_spritepal.mem mem/text_rom.mem mem/menu_icons.mem mem/font16.mem mem/font16_w.mem mem/menu_title.mem mem/game_pal_ink.mem mem/pg_rom.mem test_vectors/oled/states.mem test_vectors/oled/frames.mem test_vectors/defence/events.mem test_vectors/defence/expect.mem test_vectors/vga/states.mem test_vectors/vga/images.mem test_vectors/vga/row_hash.mem test_vectors/vga/full_system_row_hash.mem} {
    if {![file isfile [file join $root $relative]]} {
        error "Required file missing: $root/$relative. Extract the complete project ZIP into this folder (not only a patch ZIP)."
    }
}
# Test vectors from earlier project versions, used only by tb_cnn_core and tb_normalizer.
# They are not in the v4/v5 ZIPs; copy test_vectors/ from an older complete folder if needed.
foreach relative {test_vectors/rounding_input.mem test_vectors/rounding_expected.mem test_vectors/stress_tie test_vectors/normalize_00} {
    if {![file exists [file join $root $relative]]} {
        puts "WARNING: $root/$relative is missing. tb_cnn_core / tb_normalizer will fail; synthesis and the other testbenches are not affected."
    }
}
file mkdir [file join $root reports]
set xsim_options [format {-testplusarg "ROOT=%s" -testplusarg "OUT=%s"} $root [file join $root reports]]
set_property -dict [list \
    include_dirs [list [file join $root sim]] \
    top tb_full_system \
    xsim.simulate.runtime all \
    xsim.simulate.xsim.more_options $xsim_options] [get_filesets sim_1]
set_property top basys3_cnn_top [get_filesets sources_1]
update_compile_order -fileset sources_1
update_compile_order -fileset sim_1
puts "Simulation data ROOT: $root"
puts "Ready: basys3_cnn_top / Basys3 / OLEDrgb on JB + VGA mirror. Run Behavioral Simulation, then Generate Bitstream."
