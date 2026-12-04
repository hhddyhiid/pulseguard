# PulseGuard v2 — 交付報告（DoraHacks Reactive Omni，Build 52451，截止 2026-12-06 04:00 HKT）
> 註（同日稍晚的收尾輪）：本報告寫的是第一輪（3 筆付款、2 筆拒絕）。之後又跑了一輪，把紀錄推進到
> **5 筆付款、19,941.38 mUSDC、5 位持有者、4 筆鏈上拒絕、1 條規則仍 armed**，並重錄了 110 秒的 v8 影片。
> 最新且完整的紀錄請看 `docs/RUN-V2.md` 與看板；本檔保留為第一輪的歷史報告。


## 一句話

「第二場所只在 Lasna 驗」這個 3/3 共同扣分點，已在**合約層**補上並用鏈上事件證明：新合約雙鏈重部署、
3 筆實盤含一個全新 EOA、1 筆 `CORROBORATION_LOST` 拒賣加 128 秒後同版本成交、6/6 合約 Sourcify exact match、
167 tests、226/226 mutants、CI 綠、看板與 Build 52451 描述已更新（**只存檔、未 Submit**）。
盲測分數維持在 16 附近（16.4 → 16.0–16.2）——**工程缺口補上了，剩下的分數鎖在「真錢＋真用戶」，不是技術能買的**。

---

## 1. 合約與重部署

`PositionGuard` 新增第二個 immutable 比較池與交付時重驗；`PulsePool` 每次儲備變動蓋 `lastSyncAt`。
`protect()` 在賣出前重讀兩池：見證池必須在 `COMPARISON_TTL = 300 s` 內發布過、且兩池仍在 10% 頻帶內，
否則 `CORROBORATION_LOST(COMPARISON_STALE | COMPARISON_UNAVAILABLE | VENUES_DIVERGE)`——不賣、押金不動、
規則保持 armed、消耗一次嘗試（共 5 次）。

| 合約 | 鏈 | 地址 | 驗證 |
| --- | --- | --- | --- |
| `PulseGuardReactive` | Lasna 5318007 | `0x07c6db8ea22714b2d5ee7fcb0eed19cc1b240cd6` | Sourcify **exact match** |
| `PositionGuard` | Base Sepolia 84532 | `0x0a9e3Ce20C4c839e52217869fAB95D8E19Cc1330` | Sourcify exact · Blockscout |
| `PulsePool` ALPHA | Base Sepolia | `0x06eF45976A98F943370CAa3ECD997ebc3e3d0ba2` | Sourcify exact · Blockscout |
| `PulsePool` BETA | Base Sepolia | `0xDa98452b24DDdA3978d5370C4cbcADf0C86a399e` | Sourcify exact · Blockscout |
| `TestAsset` mUSDC / mWETH | Base Sepolia | `0x20A510b0…6e940` / `0xb1A1bb0F…8F51d` | Sourcify exact · Blockscout |

v1 部署完整保留在 `docs/run5/`，看板上標為前代對照。

## 2. 鏈上實績（同一 guard、同一 reactive，中途未重部署）

| # | 事件 | 錢包 | 數字 | tx |
| --- | --- | --- | --- | --- |
| 1 | **`CORROBORATION_LOST(COMPARISON_STALE)`** 交付時拒賣，砸盤後 1 秒，什麼都沒賣 | `0xe924…6842` | ALPHA 2,322.80 / BETA 2,500.00，attempt 1 | `0x23664f12f0031f4307b2bbbef9ae6e350c0224f8e16e6a6804b0a7fa59b15ed9`（block 67,081,739） |
| 2 | 同一規則版本 128 秒後保護成功 | `0xe924…6842` | 2.00 mWETH → 4,522.99 mUSDC @2,322.80，attempt 2，1.00 s | `0x9fa9240db0e1a7eb19799761e5af9661b57ca722ea36946ec050f2c08063fad4` |
| 3 | 一次**真的失敗**的交付（relayer 只轉 ~72k gas，`protect()` OutOfGas，guard 零事件） | `0x1886…64AC` | — | `0xdb39c04646b8be87b960e46a454c200067edb48abb12c0f3b337088783a13ef4` |
| 4 | 修好後重試成交 | `0x1886…64AC` | 1.50 mWETH → 3,585.77 mUSDC @2,442.00，attempt 2 | `0x763af787c9333ee94dd002b64ceb788f16a2b9045cd930d29fa1f05155f4d4a9` |
| 5 | **全新 EOA**（本輪生成，兩鏈皆無歷史）attempt 1 成交 | `0xb9e8…c3d8` | 1.00 mWETH → 2,354.15 mUSDC @2,390.00，**1.20 s** | `0xbada66fb7f087dab542251ad02083d5145c886134241f77f7c2e12617adb1a34` |
| 6 | 留存 **Armed** 規則（stop 2,380 / 2.5 mWETH / 250 bps，從未觸發） | `0x3177…D4Ed` | arm `0x020aefec…977e` | — |

合計：**3 筆自動付款、10,462.92 mUSDC、3 個獨立所有者、2 筆鏈上拒絕、1 條 armed**。

## 3. 工程證據

- `forge test` **167 passed / 0 failed**（新增 8 個針對交付時重驗的測試，含「拒賣→重試→成交」同一版本）。
- `script/mutants.py` **226 個單點變異、226 killed、0 survived、0 invalid**（新增 6 個針對新檢查的變異）。
- `ops/verify_chain.py` **51 項檢查全過、0 mismatch**，純 Python 3、無金鑰。
- `docs/REPRODUCE.md`：在乾淨 clone 跑 `./verify.sh` + `verify_chain.py`，兩份完整日誌入庫。
- 回放升級：7 天真實 Base 主網 173,693 + 46,198 swaps；2% 停損勝過抱單 **+1.78 pts**、兩池最大背離 3.29%；
  新增**價格衝擊表**（2 WETH 0.02%、25 WETH 0.27%）與**三明治邊界**（1.5% 容忍度下最佳前跑 63,993 USDC，
  攻擊者 +318.63、所有者 −455.95，容忍度即損失上限）。

## 4. 對外同步

- GitHub `hhddyhiid/pulseguard`：`de9b7cd`（HEAD），tag **`buildathon-2026-12-04-v2`**；**CI（fmt / build / 167 tests / 226 mutants）全綠**
  （ecc95f0 與 de9b7cd 兩個 run 都 success；中途 GitHub 一度停擺約一小時，不是程式問題）。
- 看板 <https://check.amerb.com/pulseguard/dashboard/> HTTP 200，瀏覽器實測渲染：3 付款／10,462.92 mUSDC／2 拒絕／
  4 rules · 5 crossings／1.20·1.00 s／新合約地址／CORROBORATION_LOST 段／回放與 impact·sandwich 表全部正常。
  只動了 `/pulseguard/`，其他站台未觸碰。
- **DoraHacks Build 52451：描述與簡介已改成 v2 並按 Save（"Successfully updated Build."），沒有按 Submit**，
  狀態仍是 Under Review——要不要送交，留給主代理與用戶決定。

## 5. 盲測複審（HK 機 `codex exec` / `gpt-6.1-sol` / 三角色 / 去識別案卷）

| 輪次 | J1 安全 | J2 投資 | J3 生態 | 平均 |
| --- | --- | --- | --- | --- |
| 補齊前 | 15.8 | 16.7 | 16.7 | **16.4** |
| 補齊後（第一輪） | 16.1 | 15.7 | 16.8 | **16.2** |
| 補齊後（第二輪，文件一致化後） | 16.4 | 15.6 | 16.1 | **16.0** |

- **Execution 4.30 → 4.47**、Integration 4.27 → 4.30：要修的那格真的修好了，三位都獨立去讀鏈上回執。
- **Usefulness 3.30 → 3.05**：三人一致扣在「沒有獨立第三方用真錢／keeper 也做得到」，這是選擇題不是技術題。
- **Craft 4.53 → 4.25**：掉分全部來自文件殘留舊數字（J2 抓 README/看板、J3 抓 JUDGE_GUIDE 的 2.5 mWETH→5,738.15），
  已逐條依回執改正。**這一輪的 16.0 才是「細看之後」的真實分數**，報告在 `build/bounties/pulseguard-audit-2026-12-04/REPORT-V2.md`。

## 6. 過程中修掉的真缺陷（含我的疏失）

- `script/mutants.py` 用 `git checkout --` 回滾 `src/`，把我**未提交**的 v2 合約改動整批洗掉。靠 Sourcify 上
  verified source 原封還原（反而確保與鏈上一致），並已讓腳本在 dirty tree 前拒絕執行。這是我的疏失，已記錄。
- `docs/REPRODUCE.md` 原寫「回放 cache 已入庫」是錯的（32 MB 原始 swaps 不入庫），J1 因此卡在 `missing cache`；已改正並在 `REPLAY.md` 說明回放只模擬鏡像端一小時窗、不含 300 秒交付檢查。
- `JUDGE_GUIDE` 正文引用舊部署的事件金額；已用 v2c 回執重新解碼改成 1.00 mWETH / 2,354.15 / minOut 2,330.61 / 2,390.00 / nonce 1 / attempt 1。
- README、SECURITY、COST、看板的 v1 數字（159 tests、16,740.50 mUSDC、0.80 s、舊 gas 表、220 mutants）全部換成 v2。
- CI 的 `forge fmt --check test/` 未過：已對 test/、script/ 格式化；`src/` 刻意不動，以免 metadata hash 變動破壞 Sourcify exact match。

## 7. 尚未完成 / 需要你決定

1. **Build 52451 要不要按 Submit**——我只存檔。截止 2026-12-06 04:00 HKT，狀態仍是 Under Review。
2. **盲測分數無法再靠工程拉高**：要突破 16 分，唯一的路是「真人用自有資金跑一條規則」（例如找群友存一點測試幣或小額主網），
   或接真實 DEX。兩者都涉及錢或第三方，超出本輪授權。
3. lREACT 幾乎見底（錢包 0.0074、儲備 0.00007），**無法再跑任何新成交**；若要追加實盤，需第三次水龍頭（Base + Sepolia 各 0.005）。
   先前第三次請求未獲回覆，已按「3 筆收尾」完成。
4. 影片 `pulseguard-demo-v7.mp4` 仍是 v1 部署的畫面（流程與 UI 相同、地址不同），已在校正後的看板與 Build 描述中明講；
   若要重錄，需要新一輪成交畫面。
