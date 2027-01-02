# 動態負載平衡多核心分形渲染加速器

**Dynamic Load-Balanced Multi-Core Fractal Rendering Accelerator**

國立成功大學 資訊工程學系｜數位系統實驗期末專題｜甲班第 7 組

## 1. 專題簡介

本專題以 PYNQ-Z2 為開發平台，實作基於 FPGA 的 Mandelbrot 分形渲染加速器，探討如何透過軟硬體協同設計、多核心平行運算與動態任務排程，改善不規則運算負載下的系統效能。

Mandelbrot 集合的不同像素需要不同的迭代次數，即使像素數量平均分配，各核心的實際運算負載仍可能不均，導致部分核心提早完成並閒置。

本專題不只著重於分形圖形的生成，更希望透過逐步建立與比較不同硬體架構，分析運算核心、任務排程及資料傳輸對整體效能的影響。

## 2. 研究目標

- 設計可配置的定點數 Mandelbrot 運算核心（Processing Element, PE）。
- 建立由單核心擴展至多核心的平行運算架構。
- 比較靜態排程（Static Scheduling）與動態排程（Dynamic Scheduling）的效能差異。
- 降低核心閒置時間，改善核心使用率與平行效率。
- 探討硬體自主座標生成及批次資料傳輸對端到端效能的影響。
- 分析定點數精度、迭代延遲與 FPGA 硬體資源之間的取捨。

## 3. 核心演算法（Mandelbrot Set）

對每個像素對應的複數座標 $c=c_x+jc_y$，以 $z_0=0$ 開始進行迭代：

$$z_{n+1}=z_n^2+c$$

將複數運算拆解為實部與虛部：

$$x_{n+1}=x_n^2-y_n^2+c_x$$

$$y_{n+1}=2x_ny_n+c_y$$

當 $x_n^2+y_n^2>4$ 時，判定該序列逸出（Escape）；若達到最大迭代次數仍未逸出，則在本次有限迭代測試中視為集合內部。根據迭代結果進行像素著色。

各像素的計算互相獨立，適合平行化，但所需迭代次數不固定，因此也適合作為不規則負載平衡的測試案例。

## 4. 系統架構

### 4.1 PS / PL 軟硬體分工

以下為規劃中的多核心架構；基本版本先以 AXI4-Lite/MMIO 與 BRAM 批次回傳驗證，AXI DMA 為後續評估的傳輸優化方案。

```mermaid
flowchart TD
    subgraph PS["PS — ARM Cortex-A9"]
        SW["Python Control / Rendering"]
        CPU["CPU Baseline"]
        DDR["DDR3 Memory"]
    end
    subgraph PL["PL — FPGA"]
        REG["Control Registers"]
        CG["Coordinate Generator"]
        SCH["Task Scheduler"]
        C0["Mandelbrot Core 0"]
        C1["Mandelbrot Core 1"]
        CN["Mandelbrot Core N-1"]
        ARB["Result Arbiter"]
        FIFO["Result FIFO"]
        BRAM["BRAM / Result Buffer"]
        DMA["AXI DMA — Extension"]
        REG --> CG --> SCH
        SCH --> C0 & C1 & CN
        C0 & C1 & CN --> ARB --> FIFO --> BRAM
        FIFO -. AXI4-Stream .-> DMA
    end
    SW -->|AXI4-Lite / GP| REG
    BRAM -->|MMIO| SW
    DMA -. AXI HP .-> DDR
    DDR -. Results .-> SW
```

| 模組                  | 位置 | 功能                               |
| --------------------- | ---- | ---------------------------------- |
| Python Controller     | PS   | 設定參數、啟動運算、取得結果與繪圖 |
| CPU Baseline          | PS   | 建立軟體運算與效能比較基準         |
| Control Registers     | PL   | 儲存控制參數與回報運算狀態         |
| Coordinate Generator  | PL   | 產生像素 ID 與複數座標             |
| Task Scheduler        | PL   | 將像素任務分派至各運算核心         |
| Mandelbrot Core       | PL   | 執行定點數迭代及逸出判斷           |
| Result Arbiter / FIFO | PL   | 收集多核心結果、緩衝與控制資料流   |
| BRAM                  | PL   | 基礎版本的批次結果暫存             |
| AXI DMA（延伸）       | PL   | 將大量結果批次傳輸至 DDR3          |

### 4.2 控制與資料介面

- **AXI4-Lite / MMIO：** PS 設定解析度、座標範圍、最大迭代次數、Start / Reset，並讀取狀態。
- **Task Data：** `pixel_id`, `cx`, `cy`。
- **Result Data：** `pixel_id`, `iteration_count`。利用像素 ID 還原可能亂序完成的運算結果。
- **Valid / Ready：** 規劃用於模組間交握及回壓，避免接收端無法處理時遺失資料。
- **AXI4-Stream / AXI DMA（延伸）：** 將結果批次寫入 DDR3，降低 CPU 逐筆搬運的負擔。

## 5. 架構優化策略

| 優化方向                       | 設計方式                               | 研究目的                               |
| ------------------------------ | -------------------------------------- | -------------------------------------- |
| Multi-Core Architecture        | 多個獨立運算核心同時處理像素           | 提升平行吞吐量                         |
| Dynamic Load Balancing         | 空閒核心取得下一筆待處理任務           | 減少負載不均及核心閒置                 |
| Hardware Coordinate Generation | 由 PL 自主產生像素座標                 | 減少 PS 介入與逐像素控制開銷           |
| Fixed-Point Arithmetic         | 評估不同定點數位寬                     | 平衡數值精度及硬體成本                 |
| Iteration Latency              | 評估運算階段合併、暫存器與資料路徑安排 | 改善每次迭代所需週期與時脈表現         |
| DSP Utilization                | 評估定點乘法器的資源共享與平行配置     | 平衡核心速度、DSP 使用量及可擴展核心數 |
| Data Transfer Optimization     | 比較 BRAM/MMIO 與 AXI DMA 批次傳輸     | 分析資料搬移瓶頸與端到端延遲           |

上述優化均需透過 RTL 模擬、合成、時序分析及板上實測確認，不預設一定能獲得效能提升。

## 6. 驗證與效能評估

### 6.1 正確性驗證

1. 建立 CPU 浮點數參考模型（Floating-point Reference Model）。
2. 建立與 RTL 使用相同位寬、截位及溢位規則的定點數模型（Bit-accurate Reference Model）。
3. 使用 Testbench 逐筆比對定點數模型與 RTL 輸出，並測試邊界條件。
4. 檢查多核心結果的像素 ID、筆數及重複／遺失情況。
5. 於 PYNQ-Z2 上整合測試並產生實際分形影像。

### 6.2 架構比較

| 版本       | 架構                                 | 比較目的           |
| ---------- | ------------------------------------ | ------------------ |
| V0         | ARM CPU 軟體運算                     | CPU Baseline       |
| V1         | FPGA 單核心                          | 基礎硬體運算效能   |
| V2         | FPGA 單核心 + 硬體座標生成與批次回傳 | 控制及資料傳輸開銷 |
| V3         | FPGA 多核心 + 靜態排程               | 平行運算效能       |
| V4         | FPGA 多核心 + 動態排程               | 負載平衡效能       |
| V5（延伸） | 動態多核心 + AXI DMA                 | 資料傳輸最佳化     |

為了公平比較，實驗應控制解析度、座標範圍、最大迭代次數及數值精度；同時區分純運算時間與包含資料傳輸的端到端時間。

### 6.3 評估指標

| 指標                                | 意義                               |
| ----------------------------------- | ---------------------------------- |
| Execution Time / End-to-End Latency | 運算時間與整體完成時間             |
| Throughput                          | 每秒完成的像素數                   |
| Speedup                             | 相較基準版本的加速倍率             |
| Parallel Efficiency                 | 多核心平行運算效率                 |
| Core Utilization / Idle Cycles      | 核心忙碌比例及閒置週期             |
| Resource Utilization                | LUT、FF、DSP、BRAM 使用量          |
| Timing / Clock Frequency            | 時序是否滿足與可達運作時脈         |
| Numerical Accuracy                  | 迭代結果差異、MAE 與逸出分類一致率 |

單核 V1、V2 的板測結果見[單核上板驗收紀錄](docs/single_core/README.md)，包含逐點比對、連續兩幀與 PL 計時。

## 7. 開發環境

| 項目                         | 使用工具                         |
| ---------------------------- | -------------------------------- |
| Development Board            | PYNQ-Z2（Zynq-7000 SoC）         |
| Hardware Description         | Verilog RTL                      |
| Hardware Design & Simulation | AMD Xilinx Vivado                |
| Software Control             | Python / PYNQ / Jupyter Notebook |
| CPU Baseline                 | C / C++（規劃）                  |
| Version Control              | Git / GitHub / GitHub Desktop    |

## 8. 專案結構

以下為建議的目錄規劃，將依實作進度逐步建立。

```text

FPGA-Fractal-Accelerator/
├── rtl/
│   ├── top/
│   ├── core/
│   ├── scheduler/
│   ├── coord_gen/
│   ├── arbiter/
│   ├── fifo/
│   └── control/
├── sim/
│   ├── testbench/
│   └── stub/
├── python/
│   ├── baseline/
│   ├── rendering/
│   └── benchmark/
├── constraints/
├── vivado/
├── scripts/
├── docs/
├── .gitignore
└── README.md
```

Vivado 自動生成的暫存檔、快取及大型建置產物不納入日常版本控制。經驗證的 PYNQ Overlay（`.bit`、`.hwh`）可於後續版本發布時提供。

## 9. 開發進度

- [ ] **Stage 1 — Single Core：** CPU 參考模型、定點數模型、單核心 RTL 與模擬驗證。
- [ ] **Stage 2 — PS/PL Integration：** AXI4-Lite 介面、PYNQ Overlay、硬體座標生成與批次回傳。
- [ ] **Stage 3 — Multi-Core Architecture：** 靜態排程、多核心整合與效能測試。
- [ ] **Stage 4 — Dynamic Scheduling：** 動態負載平衡、結果仲裁與效能計數器。
- [ ] **Stage 5 — System Optimization：** 評估 DMA、精度及資源配置，完成最終實驗及展示。

## 10. 團隊分工

| 成員   | 負責項目                                                |
| ------ | ------------------------------------------------------- |
| 黃琦幃 | 系統架構、Task Scheduler、PS/PL 介面與系統整合          |
| 黃宇凱 | Mandelbrot Core、定點數運算、核心效能優化               |
| 鄭亞云 | Coordinate Generator、Result Arbiter、FIFO 與資料流管理 |
| 陳亞妤 | CPU Baseline、Python 控制、驗證及效能分析               |

團隊透過 GitHub Branch、Issues 與 Pull Requests 管理開發進度。各模組應完成基本測試後再合併至 `main` 分支，並持續保留開發過程的 Commit 紀錄。

## 11. 參考資源（References）

- [PYNQ Official Documentation](https://pynq.readthedocs.io/)
- [PYNQ GitHub Repository](https://github.com/Xilinx/PYNQ)
- [AMD Technical Documentation](https://docs.amd.com/)
- [NCKU CSIE Digital System Project](https://github.com/ukp66482/NCKU-CSIE-Digital-System-Proj)

---

National Cheng Kung University · Department of Computer Science and Information Engineering · Digital System Laboratory · Group 7
