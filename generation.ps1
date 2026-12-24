. "$PSScriptRoot\storage.ps1"
function Resolve-PromptModelName($config) {
    $name=$config.promptModel
    if ($null -ne $name -and $name -isnot [string]) { throw 'config.local.json 的 promptModel 必須是 Ollama 模型名稱字串。' }
    if ([string]::IsNullOrWhiteSpace($name)) { return 'huihui_ai/qwen3-vl-abliterated:4b-instruct' }
    return $name.Trim()
}
$promptModel = Resolve-PromptModelName $null
. "$PSScriptRoot\discussion.ps1"

function Assert-Settings($p) {
    if ($p -isnot [System.Collections.IDictionary] -or
        ($p.Keys | Where-Object { $_ -cnotin 'prompt','final','source','private','resolution','steps','seed','decoder','base','lora','strength','translate','video','frames' }) -or
        ($p.Contains('video') -and $p.video -isnot [bool]) -or
        $p.prompt -isnot [string] -or !$p.prompt.Trim() -or $p.prompt.Length -gt 8000 -or
        $p.final -isnot [string] -or $p.final.Length -gt 8000 -or $p.source -isnot [string] -or
        $p.private -isnot [bool] -or $p.lora -isnot [bool] -or $p.translate -isnot [bool] -or
        $p.decoder -isnot [string] -or $p.decoder -cnotin 'full','tiled' -or
        $p.base -isnot [string] -or $p.base -cnotin 'qwen21','nqa-v1' -or ($p.lora -and !$p.source)) {
        throw '請檢查生成設定及提示詞（1 至 8000 字），LoRA 僅支援改圖。'
    }
    if ($null -eq $p.seed) { $p.seed = Get-Random -Minimum 0 -Maximum 2147483647 }
    foreach ($key in 'seed','resolution','steps','strength') {
        $n = $p[$key]
        if (($n -isnot [long] -and $n -isnot [int] -and $n -isnot [double]) -or
            ![double]::IsFinite($n) -or ($key -ne 'strength' -and $n -ne [Math]::Truncate([double]$n))) {
            throw '進階設定數字不正確。'
        }
    }
    if ($p.video) {
        if ($p.lora -or $p.base -ne 'qwen21' -or $p.steps -ne 4 -or $p.resolution -notin 384,480,640 -or
            ($p.frames -isnot [int] -and $p.frames -isnot [long]) -or $p.frames -notin 33,49,81 -or
            ($p.resolution -eq 640 -and $p.frames -ne 33) -or ($p.frames -eq 81 -and $p.resolution -ne 480)) {
            throw '請選擇支援的影片尺寸與長度，Turbo 固定 4 步。'
        }
    } elseif ($p.resolution -notin 512,768 -or $p.Contains('frames')) { throw '圖片尺寸可選 512 或 768。' }
    if ($p.steps -lt 4 -or $p.steps -gt 40 -or
        $p.seed -lt 0 -or $p.seed -gt 2147483647 -or $p.strength -lt 0 -or $p.strength -gt 2) {
        throw '步數 4 到 40，種子 0 到 2147483647，強度 0 到 2。'
    }
}

function Get-VideoSize($width,$height,$resolution) {
    $ratio=[Math]::Clamp([double]$width/$height,0.5,2.0)
    $long=[Math]::Sqrt([Math]::Max($ratio,1/$ratio))
    $shortSide=16*[Math]::Round($resolution/$long/16)
    $longSide=[Math]::Min(2.0*$shortSide,16*[Math]::Round($resolution*$long/16))
    if ($width -lt $height) { return [int]$shortSide,[int]$longSide }
    return [int]$longSide,[int]$shortSide
}

function New-ImageGraph($p,$jobId,$imageName,$picture) {
    if ($p.video) {
        if (!$p.source) { throw '影片需要起始圖。' }
        $graph = Get-Content -Raw "$PSScriptRoot\workflows\comfyui\wan22-i2v.api.json" | ConvertFrom-Json -AsHashtable
        $graph.'4'.inputs.text = $p.final
        $graph.'14'.inputs.noise_seed = $p.seed
        $graph.'7'.inputs.filename_prefix = "LocalStudio/$jobId"
        $graph.'8'.inputs.image = $imageName
        $stream=[IO.MemoryStream]::new($picture)
        try {
            $img=[Drawing.Image]::FromStream($stream)
            $w,$h=$img.Width,$img.Height
            if (274 -in $img.PropertyIdList -and $img.GetPropertyItem(274).Value[0] -in 5,6,7,8) { $w,$h=$h,$w }
        } finally { if ($img) { $img.Dispose() }; $stream.Dispose() }
        $width,$height=Get-VideoSize $w $h $p.resolution
        foreach ($id in '10','18') {
            $graph[$id].inputs.width=$width
            $graph[$id].inputs.height=$height
        }
        # 先裁切超出比例的部分，再調整至 16 倍數，避免節點自行二次裁切。
        if ($w -gt 2*$h -or $h -gt 2*$w) {
            $cw=[Math]::Min($w,2*$h)
            $ch=[Math]::Min($h,2*$w)
            $graph['19']=@{class_type='ImageCrop';inputs=@{image=@('8',0);width=$cw;height=$ch;x=[int][Math]::Floor(($w-$cw)/2);y=[int][Math]::Floor(($h-$ch)/2)}}
            $graph.'18'.inputs.image=@('19',0)
        }
        $graph.'10'.inputs.length = $p.frames
        if ($p.decoder -eq 'full') { $graph['6'] = @{class_type='VAEDecode';inputs=@{samples=@('5',0);vae=@('3',0)}} }
        return $graph
    }
    $mode = if ($p.source) { 'edit' } else { 'text' }
    $graph = Get-Content -Raw "$PSScriptRoot\workflows\comfyui\qwen-image21-$mode.api.json" | ConvertFrom-Json -AsHashtable
    if ($p.base -eq 'nqa-v1') { $graph.'1'.inputs.unet_name = 'NQA_V1_fp16.safetensors' }
    if ($p.lora) {
        $graph['9'] = @{class_type='LoraLoaderModelOnly';inputs=@{model=@('1',0);lora_name='qwen21_edit_v1.safetensors';strength_model=$p.strength}}
        $graph.'5'.inputs.model = @('9',0)
    }
    $graph.'4'.inputs.prompt = $p.final
    $graph.'4'.inputs.resolution = $p.resolution
    $graph.'5'.inputs.steps = $p.steps
    $graph.'5'.inputs.seed = $p.seed
    $graph.'7'.inputs.filename_prefix = "LocalStudio/$jobId"
    if ($p.source) {
        $graph.'8'.inputs.image = $imageName
        $graph.'4'.inputs.prompt = "Edit <image1> according to the following instruction: " + $p.final + " Preserve all details of <image1> that the instruction does not explicitly ask to change. Do not redesign or restyle unmentioned areas."
    }
    if ($p.decoder -eq 'full') { $graph['6'] = @{class_type='VAEDecode';inputs=@{samples=@('5',0);vae=@('3',0)}} }
    return $graph
}

function Send-LocalJson($url,$body,$timeout=30) {
    $json = $body | ConvertTo-Json -Compress -Depth 30
    Invoke-RestMethod -NoProxy -MaximumRedirection 0 -Uri $url -Method Post -ContentType 'application/json; charset=utf-8' -Body ([Text.Encoding]::UTF8.GetBytes($json)) -TimeoutSec $timeout
}

function Assert-IdleQueue {
    $q = Read-LocalApi "$($endpoints.ComfyUI)/queue" 10
    if ($q.queue_running -isnot [array] -or $q.queue_pending -isnot [array] -or
        $q.queue_running.Count -or $q.queue_pending.Count) { throw 'ComfyUI 正忙或佇列狀態不明，請稍後再試。' }
}

function Assert-OllamaFree([switch]$AllowOffline) {
    if ($AllowOffline -and !(Test-ListeningPort ([uri]$endpoints.Ollama).Port)) { return }
    $models = Read-LocalApi "$($endpoints.Ollama)/api/ps" 10
    if ($models.models -isnot [array]) { throw '無法確認 Ollama 使用狀態。' }
    if ($models.models.Count) { throw 'Ollama 尚有模型佔用記憶體，請等待釋放。' }
}

function Release-ComfyModels {
    $base = $endpoints.ComfyUI
    Assert-IdleQueue
    $null = Send-LocalJson "$base/free" @{unload_models=$true;free_memory=$true}
    # /free 只設定旗標，等工作執行緒處理後連續兩次確認，避免在卸載途中切換。
    $stable=0
    for ($i=0;$i -lt 60;$i++) {
        Start-Sleep -Milliseconds 500
        Assert-IdleQueue
        $stats = Read-LocalApi "$base/system_stats" 10
        $gpu = $stats.devices | Where-Object type -eq cuda | Select-Object -First 1
        if ($null -ne $gpu.torch_vram_total -and $gpu.torch_vram_total -le 134217728) {
            if (++$stable -ge 2) { break }
        } else { $stable=0 }
    }
    if ($i -eq 60) { throw 'ComfyUI 尚未釋放顯存，請稍後再試。' }
}

# 每個背景工作使用獨立 runspace，僅在同一工作室執行期間共用最後成功的提交編號。
function Test-SameModel($cache,$p) {
    if (!$cache.job) { return $false }
    try {
        $latest=Read-LocalApi "$($endpoints.ComfyUI)/history?max_items=1" 10
        $entry=$latest.($cache.job)
        if (!$entry.status.completed -or $entry.prompt[1] -ne $cache.job) { return $false }
        $graph=$entry.prompt[2]
        if ($p.video) {
            return $graph.'1'.inputs.unet_name -eq 'wan2.2_i2v_high_noise_14B_fp8_scaled.safetensors' -and
                   $graph.'15'.inputs.unet_name -eq 'wan2.2_i2v_low_noise_14B_fp8_scaled.safetensors'
        }
        return $graph.'1'.inputs.unet_name -in 'qwen_image_2.1_int8_convrot.safetensors','NQA_V1_fp16.safetensors'
    } catch { return $false }
}

function Get-PromptModel {
    $tags = Read-LocalApi "$($endpoints.Ollama)/api/tags" 10
    $model = $tags.models | Where-Object name -eq $promptModel
    $protected = @($tags.models | Where-Object name -in 'gemma3:4b','qwen3-embedding:0.6b')
    if (!$model -or $promptModel -match 'cloud' -or $model.remote_host -or $model.digest -in $protected.digest) {
        throw "請在 Ollama 確認本機提示詞模型 $promptModel 已安裝且未受保護。"
    }
    return $model
}

function Get-EnglishPrompt($p,$state) {
    Assert-OllamaFree
    $state.step = '整理提示詞'
    $ollama = $endpoints.Ollama
    $null=Get-PromptModel
    $instruction = 'Turn the supplied image description into one concise image prompt in English. Faithfully preserve the described subjects, colors, appearance, composition and background. Do not invent changes or missing details. Output only the prompt.'
    if ($p.source) { $instruction = 'Translate this image editing instruction into concise English. Preserve the requested change exactly. Return only the instruction.' }
    if ($p.video) {
        $instruction = 'Translate the entire user text faithfully into English, clause by clause, in the original order. Do not summarize, rewrite, embellish or add details. Preserve every subject, appearance, scene, posture, gaze, orientation, movement, speed, direction, camera instruction and constraint exactly as stated. ' +
            'Keep the scope of 始終 (the whole time), 保持 (remains), 不動 (still), 只有 (only), and all negatives. Prefer affirmative wording for sustained states: 背對鏡頭 means keeps its back to the camera, not a turning action. A fixed camera stays fixed. Never infer a movement or direction that the user did not specify. ' +
            'Translate temporal and relational words explicitly, even when they seem implied. Render 始終 as throughout or the whole time, and 跟著 as follows the subject, without specifying a type of camera movement. Silently check every clause against the source for omissions and inventions before answering.'
        if ($p.source) {
            $instruction += ' Return only the English translation.'
        } else {
            $instruction += ' Return JSON. motion: the complete faithful translation described above. still: an English description of the static first frame immediately before the action, matching the specified initial pose, orientation, gaze, position and setting. Do not add details.'
        }
    }
    $chat = @{
        model=$promptModel; stream=$false; keep_alive=0
        messages=@(@{role='system';content=$instruction},@{role='user';content=$p.prompt})
        options=@{temperature=0.2;num_predict=400;num_ctx=2048}
    }
    if ($p.video) { $chat.options.temperature=0 }
    $relay=$p.video -and !$p.source
    if ($relay) {
        $chat.format=@{type='object';required=@('still','motion');properties=@{still=@{type='string'};motion=@{type='string'}}}
    }
    $reply=Send-LocalJson "$ollama/api/chat" $chat 240
    $text = ([string]$reply.message.content).Trim()
    if (!$reply.done -or !$text -or $text.Length -gt 8000) { throw 'Ollama 沒有傳回完整提示詞。' }
    if ($relay) {
        $text=$text | ConvertFrom-Json -AsHashtable
        foreach ($key in 'still','motion') {
            if ($text[$key] -isnot [string] -or !$text[$key].Trim()) { throw '第一格或動作提示詞不完整。' }
        }
    }
    $state.step = '切換模型'
    for ($i=0;$i -lt 40;$i++) {
        try { Assert-OllamaFree; return $text } catch { Start-Sleep -Milliseconds 500 }
    }
    throw 'Ollama 尚未釋放顯存，請稍後再試。'
}

function Wait-Image($jobId,$state) {
    $base = $endpoints.ComfyUI
    $missing = 0
    $unreachable = 0
    while ($true) {
        Start-Sleep -Seconds 1
        try {
            $entry = (Read-LocalApi "$base/history/$jobId" 15).$jobId
            if (!$entry) { $queue = Read-LocalApi "$base/queue" 15 }
            $unreachable = 0
        } catch {
            $state.step = '等待 ComfyUI 回應（不重送）'
            if (++$unreachable -ge 20) { throw "無法確認任務 $jobId，未重送。請先檢查 ComfyUI 佇列與歷史。" }
            continue
        }
        if ($entry) {
            if ($entry.status.status_str -eq 'error' -or !$entry.status.completed) {
                if (($entry.status.messages | ConvertTo-Json -Depth 4 -WarningAction SilentlyContinue) -match 'out.of.memory|outofmemory|cuda.*alloc|not enough memory') {
                    throw '顯存不足，請在進階改用分塊解碼或較小尺寸。未自動降低設定或重送。'
                }
                throw 'ComfyUI 生成失敗或遭中斷，請檢查模型與顯存。'
            }
            return $entry.outputs.'7'.images[0]
        }
        if ($queue.queue_running | Where-Object { $_[1] -eq $jobId }) { $state.step = '生成中'; $missing=0 }
        elseif ($queue.queue_pending | Where-Object { $_[1] -eq $jobId }) { $state.step = '排隊'; $missing=0 }
        elseif (++$missing -ge 30) { throw "查不到任務 $jobId，未重送。請先確認 ComfyUI 佇列和歷史。" }
    }
}

function Invoke-ImageTask($root,$config,$p,$state,$cache=@{}) {
    $ErrorActionPreference='Stop'
    try {
        $promptModel=Resolve-PromptModelName $config
        Assert-Settings $p
        $relay=$p.video -and !$p.source
        if ($relay) { $state.phase='1/2 生成第一格' }
        Assert-IdleQueue
        Release-DiscussionModel $cache
        $needsChat=$relay -or (!$p.final.Trim() -and $p.translate)
        if ($needsChat -or !(Test-SameModel $cache $p)) {
            $cache.job=$null
            Release-ComfyModels
        }
        if ($needsChat) {
            try {
                $inputPrompt=$p
                if ($relay -and $p.final.Trim()) {
                    $inputPrompt=$p.Clone()
                    $inputPrompt.prompt=$p.final
                }
                $translated=Get-EnglishPrompt $inputPrompt $state
            }
            catch { $state.retry=$true; throw }
            if ($relay) {
                $first=@{prompt=$p.prompt;final=$translated.still;private=$p.private;source='';seed=$p.seed
                    resolution=512;steps=20;base='qwen21';decoder='full';translate=$true;lora=$false;strength=1}
                Invoke-GraphTask $root $config $first $state $cache
                if ($state.error) { return }
                $p.source=$state.result
                $state.first=$p.source
                $state.result=$null
                if (!$p.final.Trim()) { $p.final=$translated.motion }
                $state.motion=$p.final
                $state.phase='2/2 生成影片'
                $state.step='切換模型'
                $cache.job=$null
                Release-ComfyModels
            } else { $p.final=$translated }
        } elseif (!$p.final.Trim()) { $p.final=$p.prompt.Trim() }
        Invoke-GraphTask $root $config $p $state $cache
    } catch {
        $state.step='失敗'
        $state.error=if ($_.Exception -is [Management.Automation.RuntimeException] -and $_.Exception.Message -match '[一-龥]') { $_.Exception.Message } else { '無法整理提示詞或確認模型狀態，請檢查本機服務。' }
        if ($state.debug) { Write-Host $_.Exception.Message $_.ScriptStackTrace }
    } finally { $state.finished=[datetimeoffset]::Now.ToUnixTimeMilliseconds() }
}

function Invoke-GraphTask($root,$config,$p,$state,$cache) {
    $ErrorActionPreference='Stop'
    $base = $endpoints.ComfyUI
    $dir = Join-Path $config.comfy.dir 'ComfyUI'
    $jobId = [guid]::NewGuid().ToString()
    $state.job = $jobId
    $state.step = '切換模型'
    $state.retry = $false
    $failure = '請檢查本機服務與模型設定。'
    try {
        Assert-Settings $p
        $imageName = ''
        if ($p.source) {
            $source = Read-Work $root $p.source
            if ($source.kind -eq 'videos') { throw '請使用影片的起始圖。' }
            $p.private = $p.private -or $source.private
            $picture = Read-Picture $root $source
            Test-PictureBytes $picture $source.ext
            $imageName = "LocalStudio-$jobId.$($source.ext)"
        }
        $graph = New-ImageGraph $p $jobId $imageName $picture
        $info = Read-LocalApi "$base/object_info" 60
        if ($p.video) {
            $python=Join-Path $config.comfy.dir $config.comfy.exe
            & $python -B -s -c 'import av; assert hasattr(av.container.OutputContainer, "add_stream_from_template")' 2>$null
            if ($LASTEXITCODE) { throw '找不到支援無損封裝的內建 PyAV，已停止影片任務。' }
        }
        $folders = @{unet_name='diffusion_models';clip_name='text_encoders';vae_name='vae';lora_name='loras'}
        foreach ($node in $graph.Values) {
            $type=$node.class_type
            if (!$info.$type) { throw "缺少節點 $type，請檢查 ComfyUI 安裝。" }
            foreach ($key in $folders.Keys) {
                $name=$node.inputs[$key]
                if (!$name) { continue }
                $field=$info.$type.input.required.$key
                $choices=$field[0]
                if ($choices -is [string]) { $choices=$field[1].options }
                if ($name -notin $choices) { throw "缺少 $name，請放入 $dir\models\$($folders[$key])\" }
            }
        }
        Assert-OllamaFree -AllowOffline
        Assert-IdleQueue
        if ($imageName) {
            # 本機以不覆寫方式放入專屬檔案，避免上傳端重新命名。
            $inputPath = Join-Path "$dir\input" $imageName
            Write-Verified $inputPath $picture
        }
        $cache.job=$null
        $state.step='排隊'
        $failure="任務 $jobId 狀態不明，請先檢查 ComfyUI，未自動重送。"
        try {
            $reply = Send-LocalJson "$base/prompt" @{prompt_id=$jobId;client_id="studio-$jobId";prompt=$graph}
        } catch {
            if ($_.Exception.Response.StatusCode -eq 400) { throw 'ComfyUI 拒絕工作流，請確認節點、模型與尺寸。' }
            $state.step='確認提交結果（不重送）'
        }
        if ($reply.prompt_id -and $reply.prompt_id -ne $jobId) { throw 'ComfyUI 回傳的任務編號不符，已停止且未重送。' }
        $file = Wait-Image $jobId $state
        $cache.job=$jobId
        $state.step='存檔'
        $failure='存檔失敗，原檔保留在 ComfyUI，請檢查作品資料夾權限與空間。'
        $ext = if ($p.video) { 'mp4' } else { 'png' }
        if ($file.type -ne 'output' -or $file.subfolder -cne 'LocalStudio' -or
            $file.filename -cnotmatch "\A${jobId}_[0-9]+_\.$ext\z") { throw '成品路徑不符合任務，未清理任何檔案。' }
        $outputPath=Join-Path "$dir\output\LocalStudio" $file.filename
        $item=@{id=New-WorkId;kind='images';ext=$ext;private=$p.private;settings=$p;source=$p.source}
        if ($p.video) {
            $item.kind='videos'
            $item.model='wan22-i2v-14b'
            $item.width=$graph.'10'.inputs.width
            $item.height=$graph.'10'.inputs.height
            Save-Video $root $item $outputPath $python
        } else { Save-Work $root $item ([IO.File]::ReadAllBytes($outputPath)) }
        $state.result=$item.id
        try {
            [IO.File]::Delete($outputPath)
            if ($imageName) { [IO.File]::Delete($inputPath) }
            $state.step='完成'
        } catch { $state.step='已存檔，ComfyUI 暫存檔未完全清除。' }
    } catch {
        $state.step='失敗'
        $state.error = if ($_.Exception -is [Management.Automation.RuntimeException] -and $_.Exception.Message -match '[一-龥]') { $_.Exception.Message } else { $failure }
        if ($state.debug) { Write-Host $_.Exception.Message $_.ScriptStackTrace }
    }
}
