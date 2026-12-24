#requires -Version 7.0
$ErrorActionPreference='Stop'
. "$PSScriptRoot\migrate-works.ps1"
. "$PSScriptRoot\..\api.ps1"

function Assert-True($condition,$label) {
    if (!$condition) { throw "測試失敗：$label" }
    Write-Host "通過　$label"
}
function Assert-Rejected([scriptblock]$action,$label) {
    $rejected=$false
    try { $null=& $action } catch { $rejected=$true }
    Assert-True $rejected $label
}

# 依舊專案的 HTTP 測試替身改寫，所有呼叫只在記憶體內處理。
function Test-ListeningPort { return $true }
function Read-LocalApi($url,$seconds) {
    switch -Wildcard ($url) {
        '*/api/ps' {return @{models=$loaded}}
        '*/api/tags' {return @{models=@(@{name=$promptModel;digest='local'})}}
        '*/system_stats' {return @{devices=@(@{type='cuda';torch_vram_total=0})}}
        '*/object_info' {return $nodes}
        '*/queue' {return @{queue_running=@();queue_pending=@($pendingIds)}}
        '*/history[?]max_items=1' { return $latestHistory }
        '*/history/*' {
            $id=$url.Split('/')[-1]
            if ($id -ne $submitted) {throw '任務編號不符'}
            if ($simulateOOM) { return @{$id=@{status=@{status_str='error';messages=@('CUDA out of memory')}}} }
            $file=@{filename=$id+'_00001_.png';subfolder='LocalStudio';type='output'}
            return @{$id=@{status=@{completed=$true};outputs=@{'7'=@{images=@($file)}}}}
        }
        default {throw '非預期呼叫'}
    }
}
function Send-LocalJson($url,$body,$timeout) {
    if ($url.EndsWith('/free')) { $script:releases++; return }
    if ($url.EndsWith('/api/chat')) {
        $script:lastChat=$body
        if ($body.format) {
            $script:relayCalls++
            return @{done=$true;message=@{content='{"still":"a red apple","motion":"slow zoom in"}'}}
        }
        if ($failChat) {throw '整理失敗'}
        Assert-True ($body.keep_alive -eq 0) '提示詞模型用完即釋放'
        return @{done=$true;message=@{content='a red apple'}}
    }
    if (!$url.EndsWith('/prompt')) {throw '非預期提交'}
    $script:submits++
    $script:submitted=$body.prompt_id
    $script:graph=$body.prompt
    Assert-True ($graph.'7'.inputs.filename_prefix -eq "LocalStudio/$submitted") '只寫入專屬輸出位置'
    $script:outputFile="$demo\ComfyUI\output\LocalStudio\$($submitted)_00001_.png"
    Write-Verified $outputFile $withText
    throw '模擬提交成功後回應遺失'
}

$demo=Join-Path ([IO.Path]::GetTempPath()) ("studio-"+[guid]::NewGuid())
$works=Join-Path $demo 'works'
$config=@{comfy=@{dir=$demo}}
$pendingIds=@()
$loaded=@()
$submits=0
$p=@{prompt='請畫 "蘋果"';source='';translate=$true;private=$false;final='';resolution=512;steps=12;seed=$null;decoder='tiled';base='qwen21';lora=$false;strength=1}
$nodes=@{}
foreach ($file in Get-ChildItem "$PSScriptRoot\..\workflows\comfyui\qwen*.json") {
    $graph=Get-Content $file -Raw|ConvertFrom-Json -AsHashtable
    foreach ($node in $graph.Values) {
        $fields=@{}
        foreach ($key in 'unet_name','clip_name','vae_name') {
            if ($node.inputs[$key]) { $fields[$key]=@(@($node.inputs[$key]),@{}) }
        }
        $nodes[$node.class_type]=@{input=@{required=$fields}}
    }
}
try {
    $bitmap=[Drawing.Bitmap]::new(12,12)
    $bitmap.SetPixel(4,4,[Drawing.Color]::Red)
    $stream=[IO.MemoryStream]::new()
    $bitmap.Save($stream,[Drawing.Imaging.ImageFormat]::Png)
    $raw=$stream.ToArray()
    $bitmap.Dispose()
    $stream.Dispose()
    $legacy=Join-Path $demo 'legacy'
    $paths=@('images\2025-01\a.png','imports\2025-02\b.png','videos\2025-02\demo.bin','history\entry.json')
    foreach ($relative in $paths) { Write-Verified "$legacy\$relative" $raw }
    Write-Verified "$legacy\general\history\entry.json" ([byte[]](1,2,3))
    Assert-Rejected {Move-LegacyWorks $legacy} '搬移前發現衝突時停止'
    Assert-True ((Get-Item "$legacy\general\history\entry.json").Length -eq 3 -and
        @(Get-ChildItem "$legacy" -Recurse -File).Count -eq 5 -and
        (Test-Path "$legacy\images\2025-01\a.png")) '同名檔案兩份都保留，其他來源未搬動'
    [IO.File]::Move("$legacy\general\history\entry.json","$legacy\general\history\existing.json")
    Move-LegacyWorks $legacy
    Move-LegacyWorks $legacy
    foreach ($relative in $paths) {
        $saved=[IO.File]::ReadAllBytes("$legacy\general\$relative")
        Assert-True ([Convert]::ToBase64String($saved) -ceq [Convert]::ToBase64String($raw)) "搬移後內容完整 $relative"
    }
    Assert-True (((Get-ChildItem $legacy -Force -Name | Sort-Object) -join ',') -eq 'general,private') '只移除原本的空目錄'
    $null=Initialize-Works $works
    foreach ($zone in 'general','private') {
        Assert-True (((Get-ChildItem "$works\$zone" -Directory -Name | Sort-Object) -join ',') -eq 'history,images,imports,videos') "$zone 子目錄一致"
    }
    $chunks=foreach ($type in 'tEXt','iTXt','zTXt') {
        [byte[]](0,0,0,3)+[Text.Encoding]::ASCII.GetBytes($type+'abc')+[byte[]](0,0,0,0)
    }
    $withText=[byte[]]($raw[0..32]+$chunks+$raw[33..($raw.Length-1)])
    Assert-True ([Convert]::ToBase64String((Remove-PngText $withText)) -ceq [Convert]::ToBase64String($raw)) '移除三種文字區塊，其餘位元組完全相同'
    Assert-Rejected {Remove-PngText $raw[0..40]} '拒絕截斷檔案'
    Assert-Rejected {Read-Work $works '..\other'} '拒絕路徑穿越'
    foreach ($bad in @(@{steps=41},@{resolution=1024},@{strength=[double]::NaN},@{workflow='other'},@{lora=$true})) {
        $invalid=$p.Clone()
        foreach($k in $bad.Keys){$invalid[$k]=$bad[$k]}
        Assert-Rejected {Assert-Settings $invalid} '拒絕不合規設定'
    }
    $loaded=@(@{name='gemma3:4b';size_vram=10})
    Assert-Rejected {Assert-OllamaFree} '保留其他專案 GPU 模型'
    $loaded=@()
    $failChat=$true
    $state=@{debug=$false}
    Invoke-ImageTask $works $config $p $state
    Assert-True ($state.retry -and !$submits) '整理失敗不自行提交'
    $failChat=$false
    $config.promptModel='test/custom:4b'
    $state=@{debug=$true}
    Invoke-ImageTask $works $config $p $state
    Assert-True ($lastChat.model -ceq $config.promptModel) '生圖整理使用本機指定的提示詞模型'
    Assert-True ($submits -eq 1 -and $state.result -and !(Test-Path $outputFile)) '回應遺失依原識別碼找回，只提交一次'
    $item=Read-Work $works $state.result
    Assert-True ((Test-Path "$works\general\history\$($item.id).json") -and
        (Test-Path "$works\general\images\*\$($item.id).png")) '一般成品及歷史存入 general'
    Assert-True ($item.settings.final -eq 'a red apple' -and $null -ne $item.settings.seed) '歷史讀回最終提示詞及種子'
    $import=Invoke-Api '/api/import' @{private=$true;ext='png';data=[Convert]::ToBase64String($raw)} $null
    $p.source=$import.id
    $p.translate=$false
    $p.final=''
    $other="$demo\ComfyUI\input\other.png"
    Write-Verified $other $raw
    $state=@{debug=$true}
    Invoke-ImageTask $works $config $p $state
    $edit=Read-Work $works $state.result
    Assert-True ((Test-Path "$works\private\imports\*\$($import.id).png") -and
        (Test-Path "$works\private\history\$($edit.id).json") -and
        (Test-Path "$works\private\images\*\$($edit.id).png")) '私人匯入、歷史與成品維持在 private'
    $null=Initialize-Works $works
    Assert-True (((Get-ChildItem $works -Name -Force | Sort-Object) -join ',') -eq 'general,private') '重新初始化不會重建舊目錄'
    $thumb=Get-Thumbnail $works $edit
    Test-PictureBytes $thumb png
    Assert-True ($thumb.Length -gt 0) '從作品資料夾產生歷史縮圖'
    Assert-True ($edit.private -and $edit.source -eq $import.id -and $edit.settings.final -eq $p.prompt) '私人來源強制繼承、中文直送'
    Assert-True (@(Get-WorkList $works $false).Count -eq 1 -and @(Get-WorkList $works $true).Count -eq 3) '預設隱藏私人作品，顯示後含原圖及各版本'
    Assert-True ((Test-Path $other) -and @(Get-ChildItem "$demo\ComfyUI\input").Count -eq 1) '只清理本次輸入'
    $p.base='nqa-v1';$p.lora=$true;$p.strength=0.7
    $g=New-ImageGraph $p 'demo' 'photo.png'
    Assert-True ($g.'1'.inputs.unet_name -eq 'NQA_V1_fp16.safetensors' -and $g.'9'.inputs.strength_model -eq 0.7 -and $g.'5'.inputs.model[0] -eq '9') '底模與 LoRA 連接'
    $p.base='qwen21';$p.lora=$false
    $blocked=Join-Path $demo 'blocked'
    Write-Verified $blocked $raw
    $p.source=''
    $p.private=$false
    $state=@{}
    Invoke-ImageTask $blocked $config $p $state
    Assert-True ($state.error -and (Test-Path $outputFile) -and (Test-Path $blocked)) '存檔失敗保留 ComfyUI 原檔，不覆寫其他檔案'
    $req=@{HttpMethod='POST';Headers=@{Origin='http://127.0.0.1:8795';'X-Studio'=$sessionId};
        ContentType='application/json';ContentLength64=2;InputStream=[IO.MemoryStream]::new([byte[]](123,125))}
    Assert-True ((Read-JsonRequest $req) -is [Collections.IDictionary]) '接受本機 JSON 請求'
    $req.Headers.Origin='https://other.invalid'
    Assert-Rejected {Read-JsonRequest $req} '拒絕其他網站'
    $req.InputStream.Dispose()
    $video=@{video=$true;frames=49;resolution=480;seed=123;steps=4;decoder='full';base='qwen21';
        translate=$true;private=$false;source='';strength=1;lora=$false;prompt='向右滾動';final='Roll to the right.'}
    Assert-Settings $video
    Assert-Rejected {New-ImageGraph $video 'demo' ''} '拒絕跳過接力起始圖'
    Assert-True (((Get-VideoSize 800 600 480) -join 'x') -eq '560x416') '橫向依比例取整'
    Assert-True (((Get-VideoSize 300 1200 480) -join 'x') -eq '336x672') '直向限制為 1:2'
    $video.source=$import.id
    $video.decoder='tiled'
    $video=Resolve-Settings $works $video
    $g=New-ImageGraph $video 'demo' 'start.png' $raw
    Assert-True ($video.private -and $g.'8'.inputs.image -eq 'start.png' -and $g.'10'.inputs.start_image[0] -eq '18' -and
        $g.'6'.class_type -eq 'VAEDecodeTiled' -and $g.'10'.inputs.length -eq 49 -and
        $g.'10'.inputs.width -eq 480 -and $g.'10'.inputs.height -eq 480 -and $g.'5'.inputs.steps -eq 4) '私人圖轉影片繼承設定並保留參考圖'
    Assert-True ($g.'14'.inputs.noise_seed -eq 123 -and $g.'14'.inputs.end_at_step -eq 2 -and
        $g.'5'.inputs.start_at_step -eq 2 -and $g.'5'.inputs.cfg -eq 1 -and $g.'11'.inputs.fps -eq 16 -and
        $g.'13'.inputs.strength_model -eq 1 -and $g.'16'.inputs.strength_model -eq 1) '固定雙階段 Turbo 4 步'
    $wide=[Drawing.Bitmap]::new(900,300)
    $bytes=[IO.MemoryStream]::new()
    try {
        $wide.Save($bytes,[Drawing.Imaging.ImageFormat]::Png)
        $crop=New-ImageGraph $video 'demo' 'wide.png' $bytes.ToArray()
        Assert-True ($crop.'19'.inputs.x -eq 150 -and $crop.'19'.inputs.y -eq 0 -and
            $crop.'19'.inputs.width -eq 600 -and $crop.'19'.inputs.height -eq 300 -and
            $crop.'18'.inputs.image[0] -eq '19' -and $crop.'10'.inputs.width -eq 672) '超寬圖先置中裁切為 2:1'
    } finally { $wide.Dispose(); $bytes.Dispose() }
    $large=$video.Clone()
    $large.resolution=640
    $large.frames=33
    Assert-Settings $large
    $long=$video.Clone()
    $long.frames=81
    Assert-Settings $long
    foreach ($bad in @(@{resolution=384;frames=81},@{resolution=640;frames=81},@{resolution=640;frames=49},@{steps=20},@{frames=50},@{resolution=768},@{lora=$true},@{frames='49'})) {
        $invalid=$video.Clone()
        foreach ($k in $bad.Keys) { $invalid[$k]=$bad[$k] }
        Assert-Rejected {Assert-Settings $invalid} '拒絕無效影片設定'
    }
    $clip=@{id=New-WorkId;private=$true;source=$import.id;settings=$video;kind='videos';ext='mp4'}
    $meta=Get-WorkPath $works $true $clip.id history json
    Write-Verified $meta ([Text.Encoding]::UTF8.GetBytes(($clip|ConvertTo-Json -Depth 6)))
    $again=Resolve-Settings $works @{revision=$clip.id;prompt='鏡頭拉近';final='';seed=400;private=$false;source='';steps=4}
    Assert-True ($again.private -and $again.source -eq $import.id -and $again.seed -eq 123 -and
        $again.steps -eq 4 -and $again.frames -eq 33 -and $again.resolution -eq 480 -and $again.prompt -eq '鏡頭拉近' -and !$again.final) '重做只換提示詞，忽略竄改的來源、種子、私人狀態與步數'
    $clip.id=New-WorkId
    $clip.source=''
    $clip.settings=$video.Clone()
    $clip.settings.source=''
    $clip.settings.steps=20
    $clip.settings.frames=121
    $clip.settings.resolution=512
    $meta=Get-WorkPath $works $true $clip.id history json
    Write-Verified $meta ([Text.Encoding]::UTF8.GetBytes(($clip|ConvertTo-Json -Depth 6)))
    $old=Resolve-Settings $works @{revision=$clip.id;prompt='飛過山脈';final=''}
    Assert-True ($old.private -and !$old.source -and $old.video -and $old.steps -eq 4 -and
        $old.resolution -eq 480 -and $old.frames -eq 33 -and $old.seed -eq 123) '無起始圖的舊影片重做採用接力預設'
    $clip.id=New-WorkId
    $clip.model='wan22-i2v-14b'
    $clip.source=$import.id
    $clip.settings=$video
    $meta=Get-WorkPath $works $true $clip.id history json
    Write-Verified $meta ([Text.Encoding]::UTF8.GetBytes(($clip|ConvertTo-Json -Depth 6)))
    $new=Resolve-Settings $works @{revision=$clip.id;prompt='拉近';final='';translate=$false}
    Assert-True ($new.frames -eq 49 -and $new.decoder -eq 'tiled' -and !$new.translate -and
        $new.source -eq $import.id -and $new.private -and $new.seed -eq 123) '新影片重做保留設定並可選直送'
    $changed=Resolve-Settings $works @{revision=$clip.id;newSeed=$true;prompt='拉近';final='Move closer.';seed=123;translate=$false}
    Assert-True ($changed.seed -ne 123 -and $changed.seed -ge 0 -and $changed.seed -le 2147483647 -and
        $changed.private -and $changed.source -eq $new.source -and $changed.frames -eq $new.frames -and
        $changed.decoder -eq $new.decoder -and (Read-Work $works $clip.id).settings.seed -eq 123) '換新種子保留其他設定，舊紀錄不變'
    Assert-Rejected {Resolve-Settings $works @{revision=$clip.id;newSeed='false';prompt='測試';final=''}} '種子選擇僅接受布林值'
    $promptModel='local-test'
    $null=Get-EnglishPrompt $video @{}
    $translation=$lastChat.messages[0].content
    Assert-True ($lastChat.options.temperature -eq 0 -and $translation -match 'faithfully' -and
        $translation -match '只有' -and $translation -notmatch 'one primary|motion-only|70 words') '影片忠實翻譯使用零溫度'
    $null=Get-EnglishPrompt $p @{}
    Assert-True ($lastChat.options.temperature -eq 0.2) '圖片整理溫度不變'
    $latestHistory=@{mine=@{status=@{completed=$true};prompt=@(0,'mine',$g)}}
    Assert-True (Test-SameModel @{job='mine'} $video) '最近的工作編號和高低噪聲模型一致'
    Assert-True (!(Test-SameModel @{job='mine'} $p)) '影片切換到圖片需要卸載'
    Assert-True (!(Test-SameModel @{job='other'} $video)) '外部任務或工作室重啟不可沿用'
    $latestHistory.mine.prompt[2].'15'.inputs.unet_name='unknown'
    Assert-True (!(Test-SameModel @{job='mine'} $video)) '不明模型不沿用'
    $nodes.VAEDecode=@{input=@{required=@{}}}
    $relayCalls=$releases=0
    $relay=$video.Clone()
    $relay.source=''
    $relay.final=''
    $state=@{}
    # 測試環境沒有影片執行檔，第一格成功後模擬第二段失敗。
    Invoke-ImageTask $works $config $relay $state
    Assert-True ($lastChat.model -ceq $config.promptModel) '影片接力使用本機指定的提示詞模型'
    Assert-True ($lastChat.options.temperature -eq 0 -and $lastChat.messages[0].content -match 'initial pose, orientation' -and
        $lastChat.messages[0].content.StartsWith($translation.Split(' Return only')[0])) '接力沿用忠實翻譯規則並指定起始姿勢和朝向'
    if (!$state.first) { throw $state.error }
    $still=Read-Work $works $state.first
    Assert-True ($relayCalls -eq 1 -and $releases -eq 2 -and $state.error -and $still.private -and
        $still.settings.final -eq 'a red apple' -and $state.motion -eq 'slow zoom in' -and
        $state.phase -eq '2/2 生成影片' -and $relay.source -eq $still.id) '一次整理兩段，影片失敗時保留私人第一格及動作'
    $pendingIds=@('busy')
    Assert-Rejected {Release-ComfyModels} '其他任務排隊時不釋放模型'
    $simulateOOM=$true
    $before=$submits
    $warned=$false
    try { Wait-Image $submitted @{} } catch { $warned=$_.Exception.Message -like '*顯存不足*分塊*' }
    Assert-True ($warned -and $before -eq $submits) '顯存不足時提示分塊解碼且不重送'
} finally {
    $folder=[IO.Path]::GetFullPath($demo)
    if ((Split-Path $folder) -eq ([IO.Path]::GetTempPath()).TrimEnd('\') -and
        (Split-Path $folder -Leaf) -match '^studio-[0-9a-f-]{36}$' -and (Test-Path $folder)) {
        Remove-Item -LiteralPath $folder -Recurse -Force
    }
}
