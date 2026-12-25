# 每輪只接收本頁的文字。角色、模型與網址由後端指定。
function New-DiscussionRequest($body) {
    $fixed=''
    if ($body.Contains('fixed')) { $fixed=$body.fixed }
    if ($fixed -isnot [string] -or $fixed.Length -gt 1200) { throw '固定設定最多 1200 字，請縮短後再試。' }
    if ($body.mode -isnot [string] -or $body.mode -cnotin 'chat','image','edit','video','motion' -or
        $body.turns -isnot [array] -or $body.turns.Count -gt 10 -or $body.text -isnot [string] -or
        $body.text.Length -gt 2000 -or ($body.mode -eq 'chat' -and !$body.text.Trim()) -or
        ($body.mode -ne 'chat' -and ($body.text -or (!$body.turns.Count -and !$fixed.Trim())))) { throw '請先送出討論內容，每則訊息限 2000 字。' }
    $split=$body.mode -in 'image','video' -and $fixed.Trim().Length -gt 0
    $chinese=$fixed -match '\p{IsCJKUnifiedIdeographs}'
    $translated=''
    if ($body.Contains('translated')) {
        $translated=$body.translated
        if ($translated -isnot [string] -or $translated.Length -gt 3000 -or
            ($translated -and (!$split -or !$chinese -or $translated -notmatch '[a-z]' -or $translated -match '[一-鿿]'))) {
            throw '固定設定譯文無效，請修改固定設定後再試。'
        }
    }
    $rules='固定設定是使用者已決定的內容，每次都有效。保留固定設定與對話已決定的所有細節、動作、限制和鏡頭要求，以最新決定為準，不採用未確認的提議，不自行添加或改動內容。人物的成年說明只能補充，不能取代人物描述。物品、動物、風景不可擬人化或加入人物。'
    $naming='人物一律以 woman 或 man 稱呼。「角色」「人物」依上下文性別譯為 woman 或 man。保留成年描述。 Keep the terms character sheet, character design and character reference intact. '
    $generate=$body.mode -in 'image','video'
    $details=' Preserve every specified gender, exact age, hairstyle, hair color, facial feature, expression, gaze direction, pose, framing and view. For a person of unspecified age use adult. Translate 角色設定圖 as character sheet when requested.'
    if ($body.mode -eq 'chat') {
        $rules+='你是圖影提示詞討論助手。全程只用繁體中文，限一至兩句短句，不列清單。先回答使用者的問題。需要釐清時，從主體、服裝、動作、鏡頭、光線與背景中只挑一項，最多問一個問題就停下等回答。不要重問已確定的事項。'
    } elseif ($body.mode -eq 'edit') {
        $rules='Output only concise English imperatives for explicitly requested changes to an existing image, under 550 characters. Fixed settings and pasted descriptions are reference only. Never translate or copy them. Do not describe unchanged people, clothing, setting or style. Mention gender only for a requested gender change. The application adds the preservation sentence. No commentary.'
    } else {
        $rules+=' Output only one final English prompt without commentary, labels or questions. For nonhuman subjects omit all references to characters, people and age. '
        $rules+=$naming+' Preserve gender, exact age, occupation, hairstyle, hair color, each garment with its color and the art style. '
        $rules+=switch ($body.mode) {
            image {'Describe one still image with the agreed subject, composition, lighting and setting.'}
            video {'Describe the starting scene and subject, followed by the requested action and camera motion for a video.'}
            motion {'Animate the supplied starting image. Preserve orientation, timing, stillness and camera constraints exactly. Do not invent movement.'}
        }
        if ($generate) { $rules+=$details }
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
    $userText=($body.turns | ForEach-Object { $_.user }) -join ' '
    $subject=Get-DiscussionSubject "$fixed $userText"
    if ($body.mode -eq 'edit') {
        $references=@($fixed)
        $changes=foreach ($turn in $body.turns) {
            if ($turn.user.Length -gt 600) { $references+=$turn.user }
            else { $turn.user }
        }
        $messages=@(@{role='system';content=$rules})
        $last="Reference only (ignore except for explicit edits): "+($references -join [Environment]::NewLine)+[Environment]::NewLine+
            "Requested edits: "+($changes -join [Environment]::NewLine)+[Environment]::NewLine+'Write only the requested changes. Omit all unchanged details.'
        $subject=''
        foreach ($change in $changes) {
            if ($change -match '(?:[改換變][成為]|性別設為|\b(?:change|turn|convert|make)\b.*?\b(?:to|into)\s+)\s*(?:一位|一個|an? )?(?:成年|adult )?(女性|男性|女人|男人|女生|男生|woman\b|man\b|female\b|male\b)') {
                $subject=Get-DiscussionSubject $Matches[1]
            }
        }
    } elseif ($split) {
        $rules='You are a literal translator. Translate ONLY the confirmed user text into English, preserving its level of detail. Never complete a description or add details. '+$naming
        $rules+=if ($body.mode -eq 'video') { 'Translate for video.' } else { 'Translate for a still image.' }
        if ($userText -match '角色設定圖') { $rules+=' Translate 角色設定圖 as character sheet.' }
        if ($userText -match '髮|眼|鼻|嘴|眉|臉|歲|hair|eyes|face') { $rules+=' Retain specified age, hairstyle, hair color and every facial feature.' }
        if ($userText -match '笑|看|望|視|姿|站|坐|躺|表情|smil|look|pose') { $rules+=' Retain specified expression, gaze direction, pose.' }
        # 最後一則助手回覆尚未經使用者確認，不能當作要翻譯的內容。
        if ($body.turns.Count) { $messages=$messages[0..($messages.Count-2)] }
        $rules+=' Combine all user decisions. Ignore unconfirmed suggestions. English translation only. No expansion.'
        $messages[0].content=$rules
    } elseif ($fixed.Trim()) {
        $last="【固定設定】" + $fixed + [Environment]::NewLine + "【本次要求】" + $last
    }
    if (!$split) { $messages+=@{role='user';content=$last} }
    $request=@{model=$promptModel;stream=$false;keep_alive='2m';messages=$messages
        options=@{temperature=0;num_predict=$predict;num_ctx=8192}}
    if ($body.mode -ne 'chat') {
        $fixedSubject=Get-DiscussionSubject $fixed
        if (!$fixedSubject -and $fixed -match '(角色|人物).*(髮|眼|穿|歲|名叫)') { $fixedSubject=$subject }
        $request.plan=@{split=$split;fixed=$fixed;translate=($split -and $chinese);translated=$translated;edit=($body.mode -eq 'edit');generate=$generate
            subject=$subject;fixedSubject=$fixedSubject;naming=$naming;hasTurns=($body.turns.Count -gt 0)}
    }
    return $request
}

function Get-DiscussionSubject($inputText) {
    $female=$inputText -match '女性|女士|女人|女子|女生|女主角|女角色|她|(?:性別|角色|人物)\s*[：:是為]?\s*女|\b(woman|female|she)\b'
    $male=$inputText -match '男性|男士|男人|男子|男生|男主角|男角色|(?<!其)他(?!人)|(?:性別|角色|人物)\s*[：:是為]?\s*男|\b(man|male|he)\b'
    if ($female -and !$male) { return 'woman' }
    if ($male -and !$female) { return 'man' }
    return ''
}

function Repair-DiscussionSubject([string]$text,$subject,[switch]$Verbatim) {
    if (!$subject) { return ($text -replace '\boriginal\s+(?=characters?\b)','') }
    $noun='\bcharacter\b(?![\s-]+(?:sheets?|designs?|references?)\b)'
    $text=$text -replace "\b([aA])n\s+(?=original\s+$noun)",'$1 '
    $text=$text -replace "\boriginal\s+$noun",$subject
    if (!$Verbatim) { $text=$text -replace $noun,$subject }
    return $text
}

function Add-DiscussionAge([string]$text) {
    if ($text -match '\badults?\b|\b\d{1,3}[\s-]*(?:years?|yrs?|yo)\b|\baged?\s+\d+|\bin (?:her|his|their) \w*[- ]?\d{2}s\b') { return $text }
    $person='\b(?:woman|man|person|people|women|men|human|character(?![\s-]+(?:sheets?|designs?|references?)\b))\b'
    return ([regex]::new($person,'IgnoreCase').Replace($text,'adult $0',1) -replace '\b([aA]) adult\b','$1n adult')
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

function Invoke-PromptPart($request,$model,$cache,$cancel,$state,$retry,$subject,$prefix,[switch]$Translation) {
    $plan=$request.plan
    $part=if ($Translation) { '固定設定翻譯' } else { '提示詞整理' }
    $messages=$request.messages
    if ($Translation) {
        $messages=@(
            @{role='system';content=$plan.naming+' Translate only the supplied fixed settings faithfully into English. Preserve exact age, occupation, hairstyle, hair color, clothing, art style and all other details. No additions. Output only the translation.'}
            @{role='user';content=$plan.fixed}
        )
    }
    $seed=Get-Random -Maximum 2147483646
    for ($attempt=0;$attempt -le 1;$attempt++) {
        $cancel.Token.ThrowIfCancellationRequested()
        $wire=$request.Clone()
        $wire.Remove('plan')
        $wire.options=$request.options.Clone()
        $wire.options.seed=$seed+$attempt
        $wire.messages=$messages.Clone()
        $instruction=''
        if ($subject -and $prefix -notmatch "\b$subject\b") { $instruction+=" Use the exact word $subject for the subject." }
        if ($attempt) {
            $wire.options.temperature=0.5
            $instruction+=if ($plan.edit) { ' Shorten further to under 400 characters. Only list changes, no repetition.' }
                else { ' Keep the response within 1500 characters. State each detail only once, without repetition.' }
        }
        $wire.messages[0]=@{role='system';content=$messages[0].content+$instruction}
        $state.step=if ($attempt) { "${part}重試中" } else { "${part}中" }
        $null=Get-DiscussionModel $cache
        $cache.chat=$null
        try { $reply=Send-Discussion $wire $cancel }
        finally {
            try { Save-DiscussionModel $cache $model $cancel }
            catch { $cache.chat=$null }
        }
        $cancel.Token.ThrowIfCancellationRequested()
        $text=Repair-DiscussionSubject ([string]$reply.message.content).Trim() $subject
        $combined=if ($prefix) { "$prefix $text" } else { $text }
        if ($plan.edit) {
            $text=($text -replace '(?i)\s*keep (?:everything else|all other (?:details|elements)) unchanged[.!]?$','').Trim()
            $combined=$text.TrimEnd('.')+'. Keep everything else unchanged.'
        } elseif ($plan.generate -and !$Translation) {
            $combined=Add-DiscussionAge $combined
        }
        $issue=if (!$reply.done -or !$text -or $reply.done_reason -eq 'length') {
            "$part 回覆不完整，請縮短固定設定或刪去對話中重複的描述。"
        } elseif ($plan.edit -and $combined.Length -gt 600) {
            '改圖提示詞超過 600 字元，請減少本次修改項目或分次改圖。'
        } elseif ($combined.Length -gt 3000) {
            "$part 超過 3000 字元，請縮短固定設定，並精簡本次場景與動作。"
        } elseif ($subject -and $combined -notmatch "\b$subject\b") {
            "$part 缺少 $subject，請在固定設定或對話中明確標明人物性別，並移除互相矛盾的描述。"
        } elseif ($text -notmatch '[a-z]' -or $text -match '[一-鿿]') {
            "$part 含未翻譯的內容，請簡化中文描述或將專有名詞改成英文。"
        }
        if (!$issue) { return $combined }
        if ($retry.used) { throw "已重試一次。$issue" }
        $retry.used=$true
    }
}

function Invoke-PromptCompilation($request,$model,$cache,$cancel,$state) {
    $plan=$request.plan
    $retry=@{used=$false}
    $prefix=''
    if ($plan.split) {
        $prefix=$plan.fixed
        if ($plan.translate) {
            $prefix=$plan.translated
            if (!$prefix) {
                $prefix=Invoke-PromptPart $request $model $cache $cancel $state $retry $plan.fixedSubject '' -Translation
            }
            $state.translated=$prefix
        }
        $prefix=Repair-DiscussionSubject $prefix $plan.subject -Verbatim:(!$plan.translate)
        if (!$plan.hasTurns) {
            $result=Add-DiscussionAge $prefix
            if ($result.Length -gt 3000) { throw '提示詞超過 3000 字元，請縮短固定設定。' }
            return $result
        }
    }
    return Invoke-PromptPart $request $model $cache $cancel $state $retry $plan.subject $prefix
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
        if ($mode -ne 'chat') {
            $state.answer=Invoke-PromptCompilation $request $model $cache $cancel $state
            return
        }
        $state.step='討論中'
        $cache.chat=$null
        try { $reply=Send-Discussion $request $cancel }
        finally {
            try { Save-DiscussionModel $cache $model $cancel }
            catch { $cache.chat=$null }
        }
        $text=([string]$reply.message.content).Trim()
        if (!$reply.done -or !$text -or $reply.done_reason -eq 'length' -or $text.Length -gt 1000) {
            throw 'Ollama 回覆不完整，請縮短內容後再試。'
        }
        # 小模型偶爾仍列出多個問題，只呈現並保留到第一個問號。
        $end=$text.IndexOfAny([char[]]'？?')
        if ($end -ge 0) { $text=$text.Substring(0,$end+1) }
        $state.answer=$text
    } catch {
        $state.error=if ($_.Exception -is [Management.Automation.RuntimeException] -and $_.Exception.Message -match '[一-龥]') {
            $_.Exception.Message
        } else { '無法完成討論，請確認 ComfyUI 與 Ollama 服務狀態。' }
    }
}
