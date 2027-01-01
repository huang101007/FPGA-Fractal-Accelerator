# 使用板卡提供的 DDR 與 MIO 設定，只把 PS 專用接腳接到外部。
create_bd_design fractal
set ps [create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7:5.5 ps]
apply_bd_automation -rule xilinx.com:bd_rule:processing_system7 \
    -config {make_external "FIXED_IO, DDR" apply_board_preset "1" Master "Disable" Slave "Disable"} $ps
set_property -dict [list CONFIG.PCW_USE_M_AXI_GP0 1 CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ 100] $ps
# 板卡預設值把 GP0 頻率固定成 10 MHz，改由實際接入的 FCLK 推導。
set_property CONFIG.PCW_M_AXI_GP0_FREQMHZ.VALUE_SRC DEFAULT $ps
if {[get_property CONFIG.PCW_DDR_RAM_HIGHADDR $ps] != 0x1fffffff} {
    error "Unexpected DDR range. Check the PYNQ-Z2 preset."
}

# GP0 同時連到控制暫存器和結果記憶體，互連負責 AXI 協定轉換。
set fabric [create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect:1.0 fabric]
set_property -dict [list CONFIG.NUM_SI 1 CONFIG.NUM_MI 2] $fabric
set accel [create_bd_cell -type module -reference mb_top accel]
set_property -dict [list CONFIG.NUM_CORES $n CONFIG.CORE_W $w CONFIG.FIFO_DEPTH $depth CONFIG.USE_DMA $dma] $accel
set ctrl [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_bram_ctrl:4.1 ram_ctrl]
set_property -dict [list CONFIG.SINGLE_PORT_BRAM 1 CONFIG.DATA_WIDTH 32 CONFIG.ECC_TYPE 0 \
    CONFIG.READ_LATENCY 1] $ctrl

connect_bd_intf_net [get_bd_intf_pins ps/M_AXI_GP0] [get_bd_intf_pins fabric/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins fabric/M00_AXI] [get_bd_intf_pins accel/s_axi]
connect_bd_intf_net [get_bd_intf_pins fabric/M01_AXI] [get_bd_intf_pins ram_ctrl/S_AXI]

# 兩個埠同鐘。關閉額外輸出暫存器，讓 A 埠的讀取延遲維持一拍。
set ram [create_bd_cell -type ip -vlnv xilinx.com:ip:blk_mem_gen:8.4 pixels]
set_property -dict [list CONFIG.EN_SAFETY_CKT false CONFIG.use_bram_block Stand_Alone \
    CONFIG.Memory_Type True_Dual_Port_RAM CONFIG.Assume_Synchronous_Clk true \
    CONFIG.Use_Byte_Write_Enable true CONFIG.Byte_Size 8 \
    CONFIG.Write_Width_A 32 CONFIG.Read_Width_A 32 CONFIG.Write_Depth_A 65536 \
    CONFIG.Write_Width_B 32 CONFIG.Read_Width_B 32 \
    CONFIG.Enable_A Use_ENA_Pin CONFIG.Enable_B Use_ENB_Pin \
    CONFIG.Register_PortA_Output_of_Memory_Primitives false \
    CONFIG.Register_PortB_Output_of_Memory_Primitives false] $ram

# A 埠的控制器輸出 byte address，每個 word 佔 4 bytes，只在此去掉最低兩位。
set slice [create_bd_cell -type ip -vlnv xilinx.com:ip:xlslice:1.0 word_index]
set_property -dict [list CONFIG.DIN_WIDTH 18 CONFIG.DIN_FROM 17 CONFIG.DIN_TO 2 CONFIG.DOUT_WIDTH 16] $slice
connect_bd_net [get_bd_pins ram_ctrl/bram_addr_a] [get_bd_pins word_index/Din]
connect_bd_net [get_bd_pins word_index/Dout] [get_bd_pins pixels/addra]
connect_bd_net [get_bd_pins ram_ctrl/bram_clk_a] [get_bd_pins pixels/clka]
connect_bd_net [get_bd_pins ram_ctrl/bram_en_a] [get_bd_pins pixels/ena]
connect_bd_net [get_bd_pins ram_ctrl/bram_we_a] [get_bd_pins pixels/wea]
connect_bd_net [get_bd_pins ram_ctrl/bram_wrdata_a] [get_bd_pins pixels/dina]
connect_bd_net [get_bd_pins pixels/douta] [get_bd_pins ram_ctrl/bram_rddata_a]

# B 埠由 PL 寫入。bram_addr 已是 word index，可直接接到記憶體。
connect_bd_net [get_bd_pins accel/bram_addr] [get_bd_pins pixels/addrb]
connect_bd_net [get_bd_pins accel/bram_en] [get_bd_pins pixels/enb]
connect_bd_net [get_bd_pins accel/bram_we] [get_bd_pins pixels/web]
connect_bd_net [get_bd_pins accel/bram_wdata] [get_bd_pins pixels/dinb]
set zero [create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant:1.1 zero]
set_property CONFIG.CONST_VAL 0 $zero
connect_bd_net [get_bd_pins zero/dout] [get_bd_pins accel/m_axis_tready]

# FCLK 是唯一的 PL 時鐘。PS 重置信號低有效，經同步釋放後才交給周邊。
set reset [create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 reset]
foreach pin {ps/M_AXI_GP0_ACLK fabric/aclk accel/clk ram_ctrl/s_axi_aclk pixels/clkb reset/slowest_sync_clk} {
    connect_bd_net [get_bd_pins ps/FCLK_CLK0] [get_bd_pins $pin]
}
connect_bd_net [get_bd_pins ps/FCLK_RESET0_N] [get_bd_pins reset/ext_reset_in]
connect_bd_net [get_bd_pins reset/interconnect_aresetn] [get_bd_pins fabric/aresetn]
connect_bd_net [get_bd_pins reset/peripheral_aresetn] [get_bd_pins ram_ctrl/s_axi_aresetn] [get_bd_pins accel/rst_n]

# 由 Address Editor 的實際配置取得基址，供後續發布使用。
set space [get_bd_addr_spaces ps/Data]
assign_bd_address -target_address_space $space -range 4K [get_bd_addr_segs accel/s_axi/reg0]
assign_bd_address -target_address_space $space -range 256K [get_bd_addr_segs ram_ctrl/S_AXI/Mem0]
validate_bd_design
save_bd_design

# 使用傳播後的設定檢查讀取延遲、地址範圍與同步重置極性。
set hz [expr {round([get_property CONFIG.PCW_ACT_FPGA0_PERIPHERAL_FREQMHZ $ps] * 1000000)}]
set ctrl_seg [get_bd_addr_segs ps/Data/SEG_accel_reg0]
set ram_seg [get_bd_addr_segs ps/Data/SEG_ram_ctrl_Mem0]
set ctrl_base [expr {[get_property OFFSET $ctrl_seg] + 0}]
set ctrl_bytes [expr {[get_property RANGE $ctrl_seg] + 0}]
set bram_base [expr {[get_property OFFSET $ram_seg] + 0}]
set bram_bytes [expr {[get_property RANGE $ram_seg] + 0}]
puts [format "MAP control 0x%08X (%d bytes), BRAM 0x%08X (%d bytes)" $ctrl_base $ctrl_bytes $bram_base $bram_bytes]
if {$ctrl_bytes != 4096 || $bram_bytes != 262144 ||
    ($ctrl_base < $bram_base + $bram_bytes && $bram_base < $ctrl_base + $ctrl_bytes)} {
    error "Invalid address map"
}
if {[get_property CONFIG.PCW_M_AXI_GP0_FREQMHZ $ps] != 100 ||
    $hz != 100000000 || [get_property CONFIG.C_EXT_RESET_HIGH $reset] != 0 ||
    [get_property CONFIG.MEM_DEPTH $ctrl] != 65536 || [get_property CONFIG.READ_LATENCY $ctrl] != 1} {
    error "Unexpected PS clock, reset polarity or RAM controller configuration"
}
