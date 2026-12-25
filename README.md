# 本機圖影工作室

在 Windows 上用瀏覽器討論提示詞、生成圖片、改圖和製作短片。工作室透過本機 Ollama 與 ComfyUI 執行模型，作品存放在專案外的資料夾。

## 安裝

### 1. 準備執行環境

- 系統需求為 Windows、PowerShell 7、6 GB 顯存與 32 GB 系統記憶體。以下步驟以 NVIDIA 顯示卡和 ComfyUI Windows 可攜版為例。較大尺寸或較長影片可能需要更多記憶體。
- 下載本專案並解壓縮，例如放在 `D:\Projects\local-image-video-studio`。以下 PowerShell 指令都在專案根目錄執行。
- 依 [Microsoft 安裝說明](https://learn.microsoft.com/zh-tw/powershell/scripting/install/install-powershell-on-windows)安裝 PowerShell 7。重新開啟終端機並執行 `pwsh -Version`，確認可找到第 7 版。Windows PowerShell 5.1 無法執行工作室。
- 安裝 [Ollama for Windows](https://ollama.com/download/windows)。本專案實測版本為 **ComfyUI 0.45.0**。請到 [ComfyUI v0.45.0 官方發行頁](https://github.com/Comfy-Org/ComfyUI/releases/tag/v0.45.0)的 **Assets** 下載適合硬體的可攜版。一般 Windows x64 搭配 NVIDIA 顯示卡可選 `ComfyUI_windows_portable_nvidia.7z`，再依[官方可攜版教學](https://docs.comfy.org/installation/comfyui_portable_windows)解壓縮。
- 較新版本可能移除 `--disable-dynamic-vram`。如果啟動錯誤指出無法辨識這個參數，請改用上述實測版，並將 `config.local.json` 的 `comfy.dir` 指向該版本的解壓縮目錄。

### 2. 準備 Ollama 提示詞模型

範例使用 [Ollama 官方模型庫的 `qwen3-vl:4b-instruct`](https://ollama.com/library/qwen3-vl:4b-instruct)。先啟動 Ollama，執行 `ollama list` 查看本機模型。若要使用範例模型且尚未安裝，可自行執行下列[下載指令](https://docs.ollama.com/cli)。

```powershell
ollama pull qwen3-vl:4b-instruct
```

Ollama 自行管理模型檔，不需複製至 ComfyUI。使用其他已安裝的本機模型時，請把 `ollama list` 顯示的完整名稱填入 `promptModel`。工作室不會自動下載模型。

### 3. 放置 ComfyUI 模型

**模型授權與商業使用**　本專案的 [MIT 授權](LICENSE)只適用於本專案程式碼，不涵蓋模型權重或第三方軟體。

- **Qwen-Image 2.1** 採用 [Qwen Research License](https://huggingface.co/Qwen/Qwen-Image-2.1/blob/main/LICENSE)，限非商業研究或評估使用。**商業用途須另向 Qwen 取得商業授權**，可依條款第 2(b) 項聯絡 `model-business@notice.qwencloud.com`。下表前三個檔案所在的 [Comfy-Org 封裝庫](https://huggingface.co/Comfy-Org/Qwen-Image-2.1)也標示此授權。文字生影片會先使用該模型生成第一格。
- 提示詞範例模型 [Qwen3-VL-4B-Instruct](https://huggingface.co/Qwen/Qwen3-VL-4B-Instruct) 標示為 [Apache License 2.0](https://www.apache.org/licenses/LICENSE-2.0)。若自行更換 `promptModel`，請查閱所選模型的授權。
- 下表六個影片檔案所在的 [Comfy-Org Wan 2.2 封裝庫](https://huggingface.co/Comfy-Org/Wan-2.2)標示為 Apache License 2.0。[Wan 2.2 I2V](https://huggingface.co/Wan-AI/Wan2.2-I2V-A14B)、[LightX2V LoRA](https://huggingface.co/lightx2v/Wan2.2-Distill-Loras)、[UMT5 XXL](https://huggingface.co/google/umt5-xxl) 與 [Wan 2.1](https://huggingface.co/Wan-AI/Wan2.1-I2V-14B-480P) 的官方模型頁也標示此授權。

下表的目錄均相對於 `<可攜版根目錄>\ComfyUI\models\`。開啟下載頁後下載同名檔案，放到指定子目錄，保留原檔名。連結來自 Comfy-Org 的 ComfyUI 封裝版本。只做圖片時準備前三個檔案即可。文字生影片會先生成第一格，因此需要圖片和影片兩組模型。

| 用途 | 檔名 | 子目錄 | 下載頁 |
|---|---|---|---|
| 圖片主模型 | `qwen_image_2.1_int8_convrot.safetensors` | `diffusion_models/` | [Comfy-Org](https://huggingface.co/Comfy-Org/Qwen-Image-2.1/blob/main/diffusion_models/qwen_image_2.1_int8_convrot.safetensors) |
| 圖片文字編碼器 | `qwen3vl_8b_w4a8.safetensors` | `text_encoders/` | [Comfy-Org](https://huggingface.co/Comfy-Org/Qwen-Image-2.1/blob/main/text_encoders/qwen3vl_8b_w4a8.safetensors) |
| 圖片 VAE | `qwen_image_2.1_vae_bf16.safetensors` | `vae/` | [Comfy-Org](https://huggingface.co/Comfy-Org/Qwen-Image-2.1/blob/main/vae/qwen_image_2.1_vae_bf16.safetensors) |
| 影片高噪聲主模型 | `wan2.2_i2v_high_noise_14B_fp8_scaled.safetensors` | `diffusion_models/` | [Comfy-Org](https://huggingface.co/Comfy-Org/Wan-2.2/blob/main/split_files/diffusion_models/wan2.2_i2v_high_noise_14B_fp8_scaled.safetensors) |
| 影片低噪聲主模型 | `wan2.2_i2v_low_noise_14B_fp8_scaled.safetensors` | `diffusion_models/` | [Comfy-Org](https://huggingface.co/Comfy-Org/Wan-2.2/blob/main/split_files/diffusion_models/wan2.2_i2v_low_noise_14B_fp8_scaled.safetensors) |
| 影片高噪聲加速 LoRA | `wan2.2_i2v_lightx2v_4steps_lora_v1_high_noise.safetensors` | `loras/` | [Comfy-Org](https://huggingface.co/Comfy-Org/Wan-2.2/blob/main/split_files/loras/wan2.2_i2v_lightx2v_4steps_lora_v1_high_noise.safetensors) |
| 影片低噪聲加速 LoRA | `wan2.2_i2v_lightx2v_4steps_lora_v1_low_noise.safetensors` | `loras/` | [Comfy-Org](https://huggingface.co/Comfy-Org/Wan-2.2/blob/main/split_files/loras/wan2.2_i2v_lightx2v_4steps_lora_v1_low_noise.safetensors) |
| 影片文字編碼器 | `umt5_xxl_fp8_e4m3fn_scaled.safetensors` | `text_encoders/` | [Comfy-Org](https://huggingface.co/Comfy-Org/Wan-2.2/blob/main/split_files/text_encoders/umt5_xxl_fp8_e4m3fn_scaled.safetensors) |
| 影片 VAE | `wan_2.1_vae.safetensors` | `vae/` | [Comfy-Org](https://huggingface.co/Comfy-Org/Wan-2.2/blob/main/split_files/vae/wan_2.1_vae.safetensors) |
| 選用的 NQA V1 底模 | `NQA_V1_fp16.safetensors` | `diffusion_models/` | 同名檔案來源與授權均未確認 |
| 選用的改圖 LoRA | `qwen21_edit_v1.safetensors` | `loras/` | 同名檔案來源與授權均未確認 |

沒有最後兩個選用檔案時，保留預設 Qwen-Image 2.1 底模，改圖 LoRA 選「不使用」。影片需要可攜版內建 Python 的 PyAV 支援無損封裝。若 ComfyUI 已在執行，放好模型後請先讓它重新載入模型清單。

### 4. 建立本機設定

首次使用時在專案根目錄執行下列指令。已有設定時會保留原檔。

```powershell
if (!(Test-Path -LiteralPath .\config.local.json)) {
    Copy-Item -LiteralPath .\config.example.json -Destination .\config.local.json
}
(Get-Command ollama.exe).Source
```

編輯 `config.local.json`，路徑可用正斜線，避免 JSON 反斜線跳脫問題。

| 欄位 | 填寫方式 |
|---|---|
| `worksDir` | 專案外的本機絕對路徑，例如 `D:/StudioWorks`，啟動時自動建立 |
| `promptModel` | 必填的頂層欄位，請填入已安裝的本機模型完整名稱，例如 `qwen3-vl:4b-instruct`。未設定或留白時，工作室會停止啟動並提示「請在 config.local.json 填入 promptModel」 |
| `ollama.exe` | 上方指令顯示的執行檔完整路徑 |
| `comfy.dir` | 同時包含 `ComfyUI` 與 `python_embeded` 的資料夾，例如 `D:/ComfyUI_windows_portable` |
| `comfy.exe` | 相對於 `comfy.dir` 的 `python_embeded/python.exe` |
| `ollama.args`、`comfy.args` | 一般可沿用範例。若服務已在執行，請確認連接埠符合下方說明 |

## 啟動與關閉

1. 確認已儲存本機設定。修改設定後請重新啟動工作室。
2. 點兩下 [start.bat](start.bat)，保留開啟的工作室視窗。工具會沿用已在執行的服務，啟動缺少的服務，然後開啟 [工作室](http://127.0.0.1:8795/)。可在[本機服務狀態](http://127.0.0.1:8795/status)檢查連線與工作流所需的模型。
3. 等任務完成並存檔後，在工作室終端機視窗按 **Q** 關閉。只關瀏覽器分頁不會停止工作室。按視窗右上角的 **X** 也會清理工作室啟動且閒置的服務。忙碌中的服務會保留，可在下次啟動後等任務結束再按 **Q**。原本已開啟的服務會繼續執行。

工作室只接受本機 `127.0.0.1:8795` 的操作。ComfyUI 使用連接埠 `8189`，Ollama 使用 `11434`。工具不會自動下載模型。

## 使用方式

| 模式 | 沒有起始圖 | 有起始圖 |
|---|---|---|
| 圖片 | 輸入文字生圖 | 拖入、貼上、選檔或從歷史選圖，接著修改 |
| 影片 | 自動生成並保存第一格，再以該圖生成影片 | 讓目前圖片動起來，送出前可預覽超出比例的裁切範圍 |

- 按「討論」可先和本機模型討論畫面。按「整理成提示詞」會依目前模式與起始圖填入進階區的英文最終提示詞。確認內容後再手動生成，主輸入框可以留白。
- 每則訊息最多 2000 字，一般聊天回覆最多 1000 字元。改圖提示詞最多 600 字元，其他模式最多 3000 字元。缺少必要的性別稱呼、結果過長或回覆不完整時，會提高取樣溫度、更換整理用的種子，自動重試一次。改圖會要求進一步精簡，其他模式要求在 1500 字元內完成且不重複。仍失敗時會說明修改方式，保留原本的最終提示詞。這不會重送生圖或影片任務。
- 展開「固定設定」可填入最多 1200 字。收合後仍有效。「清除對話」會保留固定設定和本頁已有的譯文。
- **改圖**只列出明確要求的修改，最後加上「其他保持不變」。固定設定和貼入的長提示詞只作參考，不整段翻譯或重述。只有要求改變人物性別時才檢查目標性別稱呼。
- **文字生圖和文字生影片**會把英文固定設定放在最前面。設定含中文時，會先單獨翻成英文並在本頁記憶體中重用，修改設定後才重新翻譯。只固定畫風時，整理仍會保留對話中的性別、年齡、髮型、髮色與五官。固定人物後也會保留本次指定的表情、視線與姿勢。未指定人物年齡時會補上 `adult`。圖片轉影片仍將設定和對話一起整理。
- 固定設定與對話只留在記憶體，重新整理或關閉頁面即清空。保留最近 10 輪，雙方對話與固定設定合計最多 4500 字。超限時只移除最早的完整對話輪次，並顯示「較早的內容已不再參考，重要設定請重新說明」。手動生成後，使用的提示詞仍會隨作品存入歷史。
- 「角色」「人物」依上下文稱為 `woman` 或 `man`。程式會修正 `original character`，未指定性別時只移除 `original`，並保留成年描述。`character sheet`、`character design`、`character reference` 中的 `character` 會保留。生成前可在「最終提示詞」核對細節。
- 討論與生成不能同時執行。討論模型保留兩分鐘，若偵測到其他模型或無法確認模型歸屬，請等 Ollama 釋放後再試。
- 從歷史選取任一版本即可繼續操作。影片可以循環播放、下載或回到起始圖。自動接力的影片步驟失敗時，已存好的第一格仍可單獨使用。
- 在作品歷史按「管理」可勾選多件或全選目前顯示的作品。「只從歷史移除」保留作品檔，「連同檔案刪除」會一併回收作品檔。兩者都會將歷史紀錄及影片縮圖移到 Windows 資源回收筒。移除起始圖的紀錄也會讓相關影片無法回到起始圖或重新產生，請先查看確認視窗的提醒。
- 影片下方顯示實際送出的提示詞。按「帶入最終提示詞」即可編輯，重新產生時預設沿用種子，也可換新種子。
- 「私人」每次啟動預設關閉。從私人作品接續生成會繼承私人狀態。歷史預設隱藏私人作品，勾選「顯示私人作品」才會列出。此開關只控制存放區和顯示，檔案沒有加密。

## 影片設定

影片使用 ComfyUI 隨附 Python 的 PyAV 重新封裝、驗證及擷取縮圖。預設為約 480 × 480 的像素面積、33 影格、16 FPS，約 2 秒。依起始圖比例調整寬高，超出 1:2 到 2:1 才置中裁切。Turbo 固定 4 步。

## 作品存放位置

實際位置見本機狀態頁或 `config.local.json` 的 `worksDir`。根目錄下的 `general` 和 `private` 兩區結構相同。

| 每區的相對路徑 | 內容 |
|---|---|
| `images/年-月/` | 生成、修改的 PNG 和自動接力的第一格 |
| `imports/年-月/` | 匯入的 PNG、JPEG 副本 |
| `videos/年-月/` | MP4 影片 |
| `history/` | 作品的 JSON 紀錄，含提示詞、來源、種子與設定 |
| `history/thumbs/` | 影片的 PNG 縮圖 |

啟動時，工具會將舊版影片目錄中有同名 MP4 及有效影片歷史的 PNG 移至同區縮圖目錄。遇到同名目的檔或缺少配對時保留原檔。讀取歷史時若缺少影片縮圖，會從影片第一格自動重建。備份時請保留整個作品目錄。

## 已知限制

- 本機使用 ComfyUI 0.45.0 與 comfy-aimdo 0.6.0 時曾發生 Windows 藍屏（`0x50`，`dxgmms2.sys`），疑似與動態顯存管理有關，原因尚未確認。為降低再次發生的風險，範例設定在 `comfy.args` 加入 `--disable-dynamic-vram`。停用動態顯存後，圖片流程已在本機實測正常，影片流程尚未驗證。
- 一次執行一個生成任務。較高解析度或較長影片需要更多時間和記憶體。顯存不足時可手動選較小尺寸或分塊解碼，分塊可能出現接縫。工具不會自動降設定或重送。
- 汽車跟拍的英文翻譯可能較籠統，可在影片下方核對並修改。影片也可能出現動作偏差、殘影或主體變形。

## 授權

工作室程式採用 [MIT 授權](LICENSE)。模型權重與第三方軟體各自適用其授權條款。
