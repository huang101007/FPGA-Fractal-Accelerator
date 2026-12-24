# Mandelbrot Core 筆記（B）

## B00：運算規則

每個像素對應一個座標 c = (cx, cy)，從 x = y = 0 開始重複：

1. 已經算滿 `max_iter` 次 → 結束
2. x² + y² **大於** 4 → 逸出，結束（剛好等於 4 不算）
3. 否則 x' = x² − y² + cx，y' = 2xy + cy，次數 +1，回到步驟 1

輸出是「完成了幾次更新」。

### 手算測資（max_iter = 8）

| c | (x, y) 的變化 | 結束原因 | 答案 |
|---|---|---|---|
| 0 | 0 → 0 → 0 … | 算滿 | 8 |
| 1 | 0 → 1 → 2 → 5 | 25 > 4 | 3 |
| 2 | 0 → 2 → 6 | 36 > 4 | 2 |
| −2 | 0 → −2 → 2 → 2 … | 一直等於 4，不算逸出，算滿 | 8 |
| 2i | (0,0) → (0,2) → (−4,2) | 20 > 4 | 2 |
| 3+3i | (0,0) → (3,3) | 18 > 4 | 1 |

### 定點數 Q4.20

硬體沒有小數，所以把數字乘上 2^20 後當整數存，例如 1.0 存成 1048576。24 bit 可表示 −8 到將近 8。

兩個 Q4.20 相乘會有 40 位小數，要右移 20 位才變回來。**先相減、最後才右移**；如果先各自右移再相減，結果會差一點點，累積後次數就可能不同（測資 `cx=-1457521, cy=20971` 會從 46 變成 45）。

## 介面

| 訊號 | 方向 | 說明 |
|---|---|---|
| `max_iter[15:0]` | in | 最大迭代次數，至少為 1，收任務時存下來 |
| `task_valid` / `task_ready` | in / out | 任務握手 |
| `task_data[79:0]` | in | `{pixel_id[31:0], cx[23:0], cy[23:0]}`，同 A 的 `task_scheduler` |
| `result_valid` / `result_ready` | out / in | 結果握手 |
| `result_data[47:0]` | out | `{pixel_id[31:0], iteration_count[15:0]}`，**格式待與 C 確認** |

`cx`、`cy` 必須在 −3 到 3 之間，超出時內部可能溢位。

算 n 次的像素，從收下任務到結果出現要 n + 1 個 clock。

## 執行測試

在專案根目錄用 PowerShell：

```powershell
iverilog -g2012 -o $env:TEMP\tb_core.vvp sim/testbench/b/tb_mandelbrot_core.sv rtl/core/mandelbrot_core.v
vvp -n $env:TEMP\tb_core.vvp
```

要加跑大量測資，在第二行最後加 `+VEC=<檔案>`。每行四個 16 進位數：`cx cy max_iter expected`。

## 還沒做

- 每個 clock 做完整的一次迭代，100 MHz 跑不跑得到要等 Vivado 合成才知道（B07）
- 運算途中 Reset 的測試（B06）
