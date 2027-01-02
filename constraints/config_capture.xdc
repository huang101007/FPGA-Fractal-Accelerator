# 設定在 idle 的寫入提交沿更新。即使 BREADY 永遠為 1，下一拍也只能收 B，
# 再下一拍才能收新的 AW/W，第三拍才可能提交 START 並採用新設定。
# 只給設定到啟動檢查與資料路徑兩拍，保留一拍餘裕。若改變 AXI 接收節奏須重新核對。
# AXI 讀回、寫入暫存、命令解碼的其他輸入及運算回授仍按單拍檢查。
# Vivado 會把部分尺寸與座標暫存器複製到設定檢查的 DSP 輸入端。
# 只納入 regs 內的這三顆 DSP，不包含 Mandelbrot Core 的任何乘法器。
# 展開四核時 Vivado 可能將面積乘法器命名為 total_pixels__0。
set settings [get_cells -hier -regexp {fractal_i/accel/inst/regs/((width|height|x_min|y_min|x_step|y_step|max_iter)_reg\[[0-9]+\]|axis_ok_return2(__0)?|total_pixels(__0)?)} -filter {IS_SEQUENTIAL == 1}]
# 多核的輪詢指標與仲裁鎖定只透過 START 看到上述設定，與座標產生器同拍初始化。
# 此處不包含 AXI 地址、命令、Ready 或授權邏輯的單拍回授。
set consumers [get_cells -hier -regexp {fractal_i/accel/inst/((coords|ctrl|lanes.*|fifo)/.*|(scheduler|arbiter)/(rr_ptr|locked|locked_sel)_reg(\[[0-9]+\])?|regs/error_code_reg\[[0-9]+\])} -filter {IS_SEQUENTIAL == 1}]
set_multicycle_path 2 -setup -from $settings -to $consumers
set_multicycle_path 1 -hold  -from $settings -to $consumers
