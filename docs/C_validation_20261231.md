# C 資料流驗證紀錄 — 2026-12-31

分支：`dev/dataflow-integration`（C04 更新：`4e42faa`）  
環境：Vivado/XSim 2023.2、PYNQ-Z2、S1.0 RC1 協作版 3。

## C01–C08 回歸測試

五個 Testbench 全部通過，以下各項 errors=0。

| Stage | 實測結果 |
|---|---|
| C01 | 12/12 |
| C02 | 65,804/65,804 |
| C03 | 2/2 |
| C04 | 1/2/4 核、4 個 seed 各 4096 筆，Reset 通過；max_wait=0/1/3 |
| C05 | 3/3 |
| C06 | FIFO 深度 2/64、3 個 seed；空滿、繞回、同拍讀寫及 Reset 覆蓋命中 |
| C07 | 7/7，負向監視器命中 1 次 |
| C08 | 3 幀各 50,000 筆，共 150,000/150,000 |

C08 使用替身結果來源，來源交付、push、pop、BRAM 寫入數量及逐筆資料一致。三幀 FIFO 最大占用均為 1，滿載與背壓由 C06 單測驗證。

## 獨立模組合成

器件：xc7z020clg400-1；目標時脈：100 MHz（10 ns）。五組合成成功。

| 模組 | LUT | FF | DSP | BRAM | WNS (ns) |
|---|---:|---:|---:|---:|---:|
| coord_gen | 135 | 217 | 0 | 0 | +3.566 |
| result_arbiter (N=4) | 88 | 5 | 0 | 0 | +6.269 |
| result_fifo (D=2) | 61 | 4 | 0 | 0 | +7.272 |
| result_fifo (D=64) | 111 | 19 | 0 | 0 | +6.692 |
| result_sink (USE_DMA=0) | 1 | 0 | 0 | 0 | N/A |

以上為獨立合成估計，非完整系統實作或板測時序。FIFO 使用 LUT memory；Sink 無內部 FF。

## C09 本機單核心整合（LOCAL PASS）

使用真實 Top、運算核心及 BRAM 模型，NUM_CORES=1、FIFO_DEPTH=64、USE_DMA=0。

| 測資 | 任務 | Push | Pop | 寫入 | Errors |
|---|---:|---:|---:|---:|---:|
| grid12 (4×3) | 12 | 12 | 12 | 12 | 0 |
| 17×13 | 221 | 221 | 221 | 221 | 0 |
| 合計 | 233 | 233 | 233 | 233 | 0 |

正式 golden 向量逐筆比對一致；BRAM 位址、資料及 done 檢查通過。PL word 5 對應 PS byte offset 20（模型驗證）。

## 測試紀錄與重現

在專案根目錄執行以下本機腳本；原始報告及輔助測試檔另行保留，可供重現。

| 本機命令 | 原始紀錄 ZIP |
|---|---|
| `run_c_tests.bat` | `run_10183_12887.zip` |
| Vivado Tcl：`source synth_c_modules.tcl` | `synth_20261231_204528.zip` |
| `run_c09_local_top.bat`（含 `tb_c09_local_top.sv`） | `c09_local_13527_9207.zip` |

目前 C01–C08 模擬與獨立合成、C09 本機整合已通過；正式階段驗收、C10、C11 及板測尚未完成。此次未修改 C 的 RTL，僅同步 C04 測試程式。
