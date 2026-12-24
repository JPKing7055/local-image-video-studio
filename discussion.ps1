# 每輪只接收本頁的文字。角色、模型與網址由後端指定。
function New-DiscussionRequest($body) {
    $fixed=''
    if ($body.Contains('fixed')) { $fixed=$body.fixed }
    if ($fixed -isnot [string] -or $fixed.Length -gt 1200) { throw '固定設定最多 1200 字，請縮短後再試。' }
    if ($body.mode -isnot [string] -or $body.mode -cnotin 'chat','image','edit','video','motion' -or
        $body.turns -isnot [array] -or $body.turns.Count -gt 10 -or $body.text -isnot [string] -or
        $body.text.Length -gt 2000 -or ($body.mode -eq 'chat' -and !$body.text.Trim()) -or
        ($body.mode -ne 'chat' -and ($body.text -or (!$body.turns.Count -and !$fixed.Trim())))) { throw '請先送出討論內容，每則訊息限 2000 字。' }
    $rules='固定設定是使用者已決定的內容，每次都有效。保留固定設定與對話已決定的所有細節、動作、限制和鏡頭要求，以最新決定為準，不採用未確認的提議，不自行添加或改動內容。人物的成年說明只能補充，不能取代人物描述。物品、動物、風景不可擬人化或加入人物。'
    if ($body.mode -eq 'chat') {
        $rules+='你是圖影提示詞討論助手。全程只用繁體中文，限一至兩句短句，不列清單。先回答使用者的問題。需要釐清時，從主體、服裝、動作、鏡頭、光線與背景中只挑一項，最多問一個問題就停下等回答。不要重問已確定的事項。'
    } else {
        $rules+=' Output only one final English prompt without commentary, labels or questions. For nonhuman subjects omit all references to characters, people and age. '
        $rules+='Preserve each specified fact from the fixed settings and conversation: gender, exact age, occupation, hairstyle, hair color, each garment with its color and the art style. For a female subject explicitly use the word woman, for a male subject use man. Never substitute character or person. If age is unspecified, adult may supplement the description. Never write "original character". '
        $rules+=switch ($body.mode) {
            image {'Describe one still image with the agreed subject, composition, lighting and setting.'}
            edit {'Write precise editing instructions for the existing image. Preserve all unchanged elements.'}
            video {'Describe the starting scene and subject, followed by the requested action and camera motion for a video.'}
            motion {'Animate the supplied starting image. Preserve orientation, timing, stillness and camera constraints exactly. Do not invent movement.'}
        }
    }
    $messages=@(@{role='system';content=$rules})
    $length=$body.text.Length+$fixed.Length
    foreach ($turn in $body.turns) {
        if ($turn -isnot [Collections.IDictionary] -or $turn.user -isnot [string] -or $turn.reply -isnot [string] -or
            !$turn.user.Trim() -or !$turn.reply.Trim() -or $turn.user.Length -gt 2000 -or $turn.reply.Length -gt 1000) {
            throw '討論內容格式不正確，請清除後再試。'
        }
        $length+=$turn.user.Length+$turn.reply.Length
        $messages+=@(@{role='user';content=$turn.user},@{role='assistant';content=$turn.reply})
    }
    if ($length -gt 4500) { throw '討論內容合計上限為 4500 字，請縮短後再試。' }
    $predict=if ($body.mode -eq 'chat') { 384 } else { 800 }
    $last=if ($body.mode -eq 'chat') { $body.text } else {
        'Translate every fixed detail literally into the English prompt, then integrate the agreed conversation details. For people state the occupation explicitly alongside the required gender noun, even if the setting implies the job. Preserve age, hairstyle, hair color, exact clothing and accessory types, their colors and art style. Do not generalize. Silently check each item for omissions. Output only the final prompt.'
    }
    if ($body.mode -ne 'chat' -and ($fixed -match '領結' -or $body.turns.user -match '領結')) {
        $last+=' Translate 領結 precisely as "bow tie".'
    }
    if ($fixed.Trim()) {
        $last="【固定設定】" + $fixed + [Environment]::NewLine + "【本次要求】" + $last
    }
    $messages+=@{role='user';content=$last}
    return @{model=$promptModel;stream=$false;keep_alive='2m';messages=$messages
        options=@{temperature=0;num_predict=$predict;num_ctx=8192}}
}

function Assert-DiscussionSubject($messages,$text) {
    if ($text -match '\boriginal\s+characters?\b') {
        throw '整理結果使用了不適當的人物泛稱，請重新整理成提示詞。'
    }
    # 只檢查使用者明確指定的單一性別，避免把助手提議或更改前後的兩種描述都當成要求。
    $inputText=($messages | Where-Object role -eq 'user').content -join "`n"
    $female=$inputText -match '女性|女士|女人|女子|女生|女主角|\b(woman|female)\b'
    $male=$inputText -match '男性|男士|男人|男子|男生|男主角|\b(man|male)\b'
    if ($female -and !$male -and $text -notmatch '\bwoman\b') { throw '整理結果缺少 woman，請重新整理成提示詞。' }
    if ($male -and !$female -and $text -notmatch '\bman\b') { throw '整理結果缺少 man，請重新整理成提示詞。' }
}

# /api/ps 沒有專案識別碼。只認領從空白狀態載入的模型，期限一旦變動就放棄所有權。
function Get-DiscussionModel($cache) {
    $psInfo=Read-LocalApi "$($endpoints.Ollama)/api/ps" 5
    if ($psInfo.models -isnot [array]) { throw '無法確認 Ollama 使用狀態。' }
    if (!$psInfo.models.Count) { $cache.chat=$null; return }
    $model=$psInfo.models[0]
    if ($psInfo.models.Count -ne 1 -or !$cache.chat -or $model.name -cne $promptModel -or
        $model.digest -cne $cache.chat.digest -or $model.expires_at -ne $cache.chat.expires_at) {
        $cache.chat=$null
        throw 'Ollama 有其他模型或使用狀態已改變，請等待釋放後再試。'
    }
    return $model
}

function Release-DiscussionModel($cache) {
    if (!$cache.chat) { return }
    if ((Get-PromptModel).digest -cne $cache.chat.digest) { throw '討論模型已變更，請等待釋放。' }
    if (!(Get-DiscussionModel $cache)) { return }
    $cache.chat=$null
    $null=Send-LocalJson "$($endpoints.Ollama)/api/chat" @{model=$promptModel;messages=@();stream=$false;keep_alive=0}
    for ($i=0;$i -lt 40;$i++) {
        try { Assert-OllamaFree; return } catch { Start-Sleep -Milliseconds 500 }
    }
    throw '討論模型尚未釋放，請稍後再試。'
}

function Send-Discussion($request,$cancel,$timeoutSeconds=120) {
    $handler=[Net.Http.HttpClientHandler]::new()
    $handler.AllowAutoRedirect=$handler.UseProxy=$false
    $client=[Net.Http.HttpClient]::new($handler)
    $client.Timeout=[Threading.Timeout]::InfiniteTimeSpan
    $deadline=[Threading.CancellationTokenSource]::CreateLinkedTokenSource($cancel.Token)
    $deadline.CancelAfter([TimeSpan]::FromSeconds($timeoutSeconds))
    $data=[Net.Http.StringContent]::new(($request|ConvertTo-Json -Depth 6 -Compress),[Text.Encoding]::UTF8,'application/json')
    try {
        $response=$client.PostAsync("$($endpoints.Ollama)/api/chat",$data,$deadline.Token).GetAwaiter().GetResult()
        $null=$response.EnsureSuccessStatusCode()
        return ($response.Content.ReadAsStringAsync().GetAwaiter().GetResult() | ConvertFrom-Json)
    } catch {
        if ($cancel.IsCancellationRequested) { throw '已停止討論。' }
        if ($deadline.IsCancellationRequested) { throw 'Ollama 回覆逾時，請縮短內容後再試。' }
        throw 'Ollama 無法回覆，請確認服務及模型狀態。'
    } finally {
        if ($response) { $response.Dispose() }
        $data.Dispose()
        $deadline.Dispose()
        $client.Dispose()
    }
}

function Save-DiscussionModel($cache,$model,$cancel) {
    # 取消 HTTP 後，Ollama 可能稍晚才更新到期時間。
    for ($i=0;$i -lt 6;$i++) {
        $loaded=(Read-LocalApi "$($endpoints.Ollama)/api/ps" 5).models
        if ($loaded.Count -ne 1 -or $loaded[0].name -cne $promptModel -or $loaded[0].digest -cne $model.digest) { return }
        if ($loaded[0].expires_at -and [Math]::Abs((([datetimeoffset]$loaded[0].expires_at)-[datetimeoffset]::Now).TotalSeconds-120) -lt 5) {
            $cache.chat=$loaded[0]
            return
        }
        if (!$cancel.IsCancellationRequested) { return }
        Start-Sleep -Milliseconds 150
    }
}

function Invoke-Discussion($request,$mode,$state,$cache,$cancel) {
    # 背景工作沿用主程式根據本機設定建立的請求，確保載入、核對及卸載使用同一名稱。
    $promptModel=$request.model
    try {
        if (!(Test-ServiceReady Ollama)) { throw 'Ollama 未啟動或沒有回應，請啟動本機 Ollama 後再試。' }
        $model=Get-PromptModel
        $null=Get-DiscussionModel $cache
        $cancel.Token.ThrowIfCancellationRequested()
        $cache.job=$null
        Release-ComfyModels
        $cancel.Token.ThrowIfCancellationRequested()
        $null=Get-DiscussionModel $cache
        $state.step=if ($mode -eq 'chat') { '討論中' } else { '整理成提示詞中' }
        $cache.chat=$null
        try { $reply=Send-Discussion $request $cancel }
        finally {
            try { Save-DiscussionModel $cache $model $cancel }
            catch { $cache.chat=$null }
        }
        $text=([string]$reply.message.content).Trim()
        if ($mode -ne 'chat' -and $text.Length -gt 3000) {
            throw '整理結果超過 3000 字元，請縮短討論內容後再試。'
        }
        if (!$reply.done -or !$text -or $reply.done_reason -eq 'length' -or ($mode -eq 'chat' -and $text.Length -gt 1000)) {
            throw 'Ollama 回覆不完整，請縮短內容後再試。'
        }
        if ($mode -ne 'chat') { Assert-DiscussionSubject $request.messages $text }
        if ($mode -ne 'chat' -and ($text -notmatch '[a-z]' -or $text -match '[一-龥]')) {
            throw '未取得英文提示詞，請重新整理成提示詞。'
        }
        # 小模型偶爾仍列出多個問題，只呈現並保留到第一個問號。
        if ($mode -eq 'chat') {
            $end=$text.IndexOfAny([char[]]'？?')
            if ($end -ge 0) { $text=$text.Substring(0,$end+1) }
        }
        $state.answer=$text
    } catch {
        $state.error=if ($_.Exception -is [Management.Automation.RuntimeException] -and $_.Exception.Message -match '[一-龥]') {
            $_.Exception.Message
        } else { '無法完成討論，請確認 ComfyUI 與 Ollama 服務狀態。' }
    }
}
