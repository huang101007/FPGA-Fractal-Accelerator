# 單核上板驗收

| 階段 | 狀態 | 實測依據 |
|---|---|---|
| D-09 | PASS | V1 逐點與 V2 批次的三組輸出各自逐點符合定點參考。連續換幀、V2 完整圖比對通過。 |
| A-11 | PASS | 單核 Overlay 三件組 SHA-256 與板端紀錄一致。時脈、位址、ABI、INFO、完成筆數及結果吻合。 |

[原始板測包](evidence_20260910_113102.zip) 內含環境、manifest、逐次暫存器快照、計時、原始 uint16 陣列、定點參考與圖像。[板端 Notebook](single_core_test.ipynb) 保留 MMIO 回讀及比對輸出，供查閱。單核模擬見 [B-08](../core_notes.md) 與 [C-09](../C_validation_20261231.md)。

## 硬體與回讀

- 單核建置 `22104dd6c244a42a66650e71fb31758e3db865eb`，Vivado 2023.2，xc7z020clg400-1。N=1、W=24、FIFO 深度 64、BRAM 輸出，FCLK0 回讀 100 MHz。
- PynqLinux 3.0、pynq 3.0.1、Python 3.10.4、NumPy 1.21.5、GCC 11.2.0。HWH 與 manifest 的控制窗為 `0x40000000`（4 KiB），BRAM 窗為 `0x42000000`（256 KiB）。
- ABI（`0x58`）為 `0x4D420100`，INFO（`0x0C`）為 `0x00801801`。初始與清除後 STATUS、ERROR 皆為 0。單點設定 `0x10…0x2C` 每 4 bytes 依序讀回 1、1、1048576、0、0、0、8、0。結果為 3。
- 下表 V2 皆為 STATUS = `0x06`、ERROR = 0，issued、completed、jobs 及讀回字數均等於像素數。grid12 末筆為 2（BRAM 相對位址 `0x2C`）。

## 逐點比對與計時

| 案例 | 像素 | V1 | V2 | V2 週期 | PL 時間 |
|---|---:|---|---|---:|---:|
| 單點 | 1 | PASS | PASS | 14 | 0.14 µs |
| grid12（4×3） | 12 | PASS | PASS | 209 | 2.09 µs |
| rectangle（17×13） | 221 | PASS | PASS | 3,914 | 39.14 µs |
| overview（256×192，M=128） | 49,152 | 無紀錄 | PASS | 5,166,829 | 51.66829 ms |

連續兩幀由 rectangle 切換至 grid12，完成筆數分別為 221、12，兩幀有效區各自逐點一致，未見舊值殘留。詳見 `restart_report.json` 與 `restart_frame_a/b.npy`。快照只記錄完成狀態，未直接記錄舊 done 清除的瞬間。

overview 的 PL 吞吐量約 951,299 pixels/s，核心工作 5,068,524 拍、排程停頓 5,117,667 拍，核心等待、FIFO 滿及輸出停頓均為 0。控制端設定、等待、讀回分別約 0.877、52.539、1,556.336 ms。PL 時間按週期與 FCLK 換算，與控制端等待重疊。以上是本次單次紀錄，未作正式效能評比。
