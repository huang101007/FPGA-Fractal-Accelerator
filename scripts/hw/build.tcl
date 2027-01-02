# 請在新的輸出目錄執行 vivado -mode batch -source <repo>/scripts/hw/build.tcl -tclargs 1 24 64 0
set repo [file normalize [file join [file dirname [info script]] ../..]]
if {[version -short] ne "2023.2" || $argv ni {{1 24 64 0} {2 24 64 0} {4 24 64 0}}} {
    error "Expected Vivado 2023.2 and arguments <1|2|4> 24 64 0"
}
lassign $argv n w depth dma
set part xc7z020clg400-1
set board tul.com.tw:pynq-z2:part0:1.0
set sha [exec git -C $repo rev-parse HEAD]
set root [file normalize build]
# 共用專案尚未忽略 build/，在專案內執行時改用獨立的短路徑。
if {[file normalize [pwd]] eq $repo} {
    set root [file normalize [file join $::env(TEMP) fractal_[pid] build]]
}
puts "Build directory: $root"
if {[file exists $root]} {error "Use a clean output directory: $root exists"}
file mkdir $root/reports
set_param general.maxThreads 4
create_project hw $root/proj -part $part
set_property board_part $board [current_project]

# 明列正式來源，模擬用的替身與測試程式不加入設計。
foreach source_file {
    control/axi_lite_regs.v control/render_ctrl.v scheduler/task_scheduler.v
    coord_gen/coord_gen.v core/mandelbrot_core.v arbiter/result_arbiter.v
    fifo/result_fifo.v fifo/result_sink.v top/mb_top.v
} {
    add_files -norecurse [file join $repo rtl $source_file]
}
source -encoding utf-8 $repo/vivado/create_bd.tcl

# 採用全設計合成，讓工具一起分析 IP 和自製 RTL 的跨模組路徑。
set bd [get_files fractal.bd]
set_property synth_checkpoint_mode None $bd
generate_target all $bd
add_files -norecurse [make_wrapper -files $bd -top]
set_property top fractal_wrapper [current_fileset]
update_compile_order -fileset sources_1
set reports $root/reports
report_ip_status -file $reports/ip_status.rpt
# 使用專案模式保留合成與實作結果，GUI 可直接開啟各 run。
set xdc [file normalize $repo/constraints/config_capture.xdc]
add_files -fileset constrs_1 -norecurse $xdc
set_property USED_IN_SYNTHESIS false [get_files $xdc]
set impl [get_runs impl_1]
set_property STEPS.PHYS_OPT_DESIGN.IS_ENABLED true $impl
set last_step route_design
if {$n > 1} {
    # 多核的命令解碼與派工扇出較大，佈局後及繞線後都做時序最佳化。
    set_property STEPS.PLACE_DESIGN.ARGS.DIRECTIVE Explore $impl
    set_property STEPS.PHYS_OPT_DESIGN.ARGS.DIRECTIVE AggressiveExplore $impl
    set_property STEPS.ROUTE_DESIGN.ARGS.DIRECTIVE Explore $impl
    set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.IS_ENABLED true $impl
    set last_step {phys_opt_design (Post-Route)}
}
launch_runs synth_1 -jobs 1
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} {error "Synthesis failed"}
open_run synth_1
report_utilization -hierarchical -file $reports/synth_hierarchy.rpt
report_utilization -file $reports/synth_utilization.rpt
write_checkpoint $root/synth.dcp

source -encoding utf-8 $repo/constraints/config_capture.xdc
puts "Configuration launch cells: [llength $settings], destination cells: [llength $consumers]"
# 兩個尺寸、四個座標欄位及迭代上限共 144 bits，另有三個 DSP 的設定副本。
if {[llength $settings] != 147 || ![llength $consumers]} {
    error "Check the configuration paths against the synthesized registers"
}
report_timing_summary -file $reports/synth_timing.rpt
report_timing -from $settings -to $consumers -max_paths 5 -file $reports/config_capture.rpt

close_design
launch_runs impl_1 -to_step $last_step -jobs 1
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} {error "Implementation failed"}
open_run impl_1
write_checkpoint $root/routed.dcp
report_exceptions -file $reports/exceptions.rpt
report_route_status -file $reports/route.rpt
report_utilization -file $reports/utilization.rpt
report_utilization -hierarchical -file $reports/hierarchy.rpt
report_clocks -file $reports/clocks.rpt
check_timing -verbose -file $reports/check_timing.rpt
report_drc -file $reports/drc.rpt
report_timing_summary -max_paths 10 -delay_type min_max -report_unconstrained -file $reports/timing.rpt

# 每份 overlay 都必須來自本次已繞線的設計。時序或 DRC 不合格就保留報告並停止。
set fd [open $reports/timing.rpt r]
set timing [read $fd]
close $fd
if {[string first "All user specified timing constraints are met." $timing] < 0} {
    error "Inspect timing.rpt before generating an overlay"
}
set fd [open $reports/check_timing.rpt r]
set checks [read $fd]
close $fd
if {![regexp {checking unconstrained_internal_endpoints \(0\)} $checks] ||
    ![regexp {checking no_clock \(0\)} $checks]} {
    error "Inspect check_timing.rpt for missing constraints"
}
if {[llength [get_drc_violations -quiet -filter {SEVERITY == "Error" || SEVERITY == "Critical Warning"}]]} {
    error "Inspect drc.rpt"
}
set overlay $root/overlay
file mkdir $overlay
write_bitstream $overlay/fractal.bit
set hwh [file join $root proj hw.gen sources_1 bd fractal hw_handoff fractal.hwh]
file copy $hwh $overlay/fractal.hwh

set fd [open $overlay/manifest.json w]
fconfigure $fd -encoding utf-8 -translation lf
puts $fd "{"
puts $fd "  \"git_sha\": \"$sha\","
puts $fd "  \"spec\": \"S1.0 RC1 \u00b7 \u5354\u4f5c\u7248 3\","
puts $fd "  \"vivado\": \"[version -short]\","
puts $fd "  \"part\": \"$part\","
puts $fd "  \"fclk_hz\": $hz,"
puts $fd "  \"num_cores\": $n,"
puts $fd "  \"core_w\": $w,"
puts $fd "  \"fifo_depth\": $depth,"
puts $fd "  \"use_dma\": $dma,"
puts $fd "  \"ctrl_base\": $ctrl_base,"
puts $fd "  \"ctrl_bytes\": $ctrl_bytes,"
puts $fd "  \"bram_base\": $bram_base,"
puts $fd "  \"bram_bytes\": $bram_bytes,"
puts $fd "  \"dma_name\": null"
puts $fd "}"
close $fd
puts "Overlay written to $overlay"
