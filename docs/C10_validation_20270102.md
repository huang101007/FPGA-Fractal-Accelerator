# C10 多核心亂序與資料完整性驗證紀錄

日期：2027-01-02｜C 組員｜Vivado 2023.2 / XSim

**C10 技術驗證結果：PASS（T5、T6，69,096 筆，零錯誤）。**

## 1. 基準與重現

- 共同分支：`integration/multi-core`。提供的 GitHub ZIP 註解為 commit `fcee5b283a4cfdfb4d0b7bb8e0e6f65c422583b5`。非即時遠端 HEAD。
- 本機實測：使用真 Top、Scheduler、Core、Arbiter、FIFO 與 BRAM Sink；未新增 RTL 或額外功能。
- 從該專案根目錄執行：

```powershell
python -m scripts.verify.multicore system
python -m sim.testbench.c.replay evidence.sim/system evidence.sim/c_replay
```

以上兩步為本次 C10 本機實測指令。離線驗證可在證據副本中執行（會重寫 summary 與 conflicts CSV）：

```powershell
python -m sim.testbench.c.replay --analyze-only evidence.sim/system evidence.sim/c_replay
```

## 2. 實測結果

| Run | 幀 | 像素 | 仲裁競爭週期 | FIFO 同拍讀寫 | 相鄰 ID 下降 | peak q | 最大被略過授權 |
|---|---:|---:|---:|---:|---:|---:|---:|
| n1_d2 | 4 | 466 | 0 | 0 | 0 | 1 | 0 |
| n1_d64 | 4 | 466 | 0 | 0 | 0 | 1 | 0 |
| n2_d2 | 4 | 466 | 5 | 39 | 22 | 1 | 1 |
| n2_d64 | 4 | 466 | 5 | 39 | 22 | 1 | 1 |
| n4_d2 | 4 | 466 | 18 | 150 | 60 | 1 | 1 |
| n4_d64 | 4 | 466 | 18 | 150 | 60 | 1 | 1 |
| long_7 | 100 | 22,100 | 632 | 8,348 | 2,073 | 1 | 3 |
| long_42 | 100 | 22,100 | 642 | 8,075 | 2,006 | 1 | 3 |
| long_2026 | 100 | 22,100 | 648 | 8,513 | 2,219 | 1 | 3 |
| 合計 / 最大值 | 324 | 69,096 | 1,968 | 25,314 | 6,462 | 1 | 3 |

```text
PASS suite=c case=T5 seed=N/A expected=2796 observed=2796 errors=0
PASS suite=c case=T6 seed=7,42,2026 expected=66300 observed=66300 errors=0
```

T5 為 N=1/2/4、D=2/64，各四幀（grid12 與 17×13 各測 static/dynamic）；T6 為 N=4、D=2，三個 seed 各 100 幀，17×13 隨機配置、static/dynamic 交替。每一組 System 與 Replay 均為零錯誤。

## 3. 驗收內容與界線

- Replay 逐筆驗證 task、core valid/ready 與保持資料、Round-Robin 指標與授權、結果 golden、FIFO pop 順序、BRAM 位址及資料、計數守恆、排空與 done。
- 302/324 幀有相鄰 ID 下降，45 幀最大 ID 非最後寫入；此為真多核亂序覆蓋，不是一般逆序對數。
- 每核持續有效請求被其他成功授權略過的最大次數 N=1/2/4 為 0/1/3，符合 N−1。不是等待時脈數。
- T5 每個 N 的 D=2/64 追蹤 CSV 逐位元組一致。324 幀 peak q=1、首筆 FIFO 延遲=1 cycle。T6 只測 D=2；固定可收 BRAM Sink 不造成 FIFO 滿載，不代表真多核滿載背壓驗證；C06 單元背壓證據另計。

## 4. C11 個人資料流初步分析（模擬數據）

T5 每個 N 取 D=2 的四幀加總，D=64 同刺激一致。假設 100 MHz 模擬時脈；不含 PS 控制或板上讀回。

| N | cycles | 時間 (μs) | M pixels/s | 相對加速 | 平行效率 |
|---:|---:|---:|---:|---:|---:|
| 1 | 8,246 | 82.46 | 5.65 | 1.00× | 100.00% |
| 2 | 4,188 | 41.88 | 11.13 | 1.97× | 98.45% |
| 4 | 2,242 | 22.42 | 20.79 | 3.68× | 91.95% |

既有 12/31 獨立合成：D=2/64 的 LUT=61/111、FF=4/19、WNS=+7.272/+6.692 ns。這不是本次整合版本的重新合成。現有固定可收 Sink 下 D=2 已足夠；保留預設 D=64，不自行變更 RTL。

## 5. 原始證據複核

- `C10_evidence_20270102.zip`：2,086 個 ZIP 項目，CRC 檢查通過。
- `system/` 與 `c_replay/`：各九份原始 run Log、編譯與 elaboration Log、命令及 vectors；Replay 另有九份逐拍 CSV、九份 conflicts CSV、summary.csv。
- 在獨立證據副本使用原版 `replay.py` `--analyze-only`，T5/T6 再次 PASS；原始 ZIP 未修改。
- 909 個 vectors 檔案在兩個資料夾一致；重算 summary 與 ZIP 原始及單獨上傳版本逐位元組一致；九份 conflicts CSV 換行正規化後一致。
- 原始證據沒有當時 RTL SHA-256 manifest，不能將來源快照的 commit 視為已獨立證實的本機編譯內容。

SHA-256（提供的檔案本身）：

- `C10_evidence_20270102.zip`: `840a0d0ab4184a4cc705c78a0960d8d0c9c6c77e54913e646b699b840b76f9c6`
- `FPGA-Fractal-Accelerator-integration-multi-core.zip`: `8ccd03dce242c7d740c2c853a59c337799ad8ea99de66a75093031bc07e49ecb`

## 6. 本次完成事項與測試範圍

- 完成 C10 真多核心 System Regression 與 C Replay 驗證：T5、T6 均為 PASS，共 324 幀、69,096 筆像素，零錯誤。
- 完成亂序、Round-Robin 仲裁公平性、FIFO 資料完整性、BRAM 寫入及 done 的逐筆驗證，並整理原始 Log、CSV、vectors 與重現指令。
- 完成 C11 個人資料流初步分析：核心數量、吞吐量、FIFO 深度與既有獨立合成資源比較；不宣稱 C11 正式驗收完成。
- 本次成果為 XSim RTL 模擬及既有紀錄的離線複核，未進行新的合成、Implementation 或實體板測；未修改 RTL、未新增功能。
