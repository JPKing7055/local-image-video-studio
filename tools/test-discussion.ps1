#requires -Version 7.0
$ErrorActionPreference='Stop'
. "$PSScriptRoot\..\services.ps1"
. "$PSScriptRoot\..\api.ps1"

function Check($ok,$label) {
    if (!$ok) { throw "未通過 $label" }
    Write-Host "通過 $label"
}
function Reject($test,$label) {
    try { $null=& $test } catch { Check $true $label;return }
    throw "未拒絕 $label"
}

foreach ($json in '{}','{"promptModel":null}','{"promptModel":""}','{"promptModel":"  \t "}') {
    $message=$null
    try { $null=Resolve-PromptModelName ($json | ConvertFrom-Json) }
    catch { $message=$_.Exception.Message }
    Check ($message -ceq '請在 config.local.json 填入 promptModel') "提示詞模型缺漏時停止並提示 $json"
}
Reject {Resolve-PromptModelName @{promptModel=@('invalid')}} '拒絕非字串的模型設定'
$example=Get-Content -Raw "$PSScriptRoot\..\config.example.json" | ConvertFrom-Json
$promptModel=Resolve-PromptModelName $example
Check ($promptModel -ceq 'qwen3-vl:4b-instruct') '讀取範例的官方模型名稱'
$turn=@{user='x';reply='y'}
$body=@{mode='chat';turns=@($turn)*10;text='z'}
$req=New-DiscussionRequest $body
Check ($req.model -eq $promptModel -and $req.keep_alive -eq '2m' -and $req.messages.Count -eq 22) '十輪上下文、既有模型與兩分鐘保留'
Check ($req.messages[0].role -eq 'system' -and $req.messages[-1].role -eq 'user') '限制訊息角色'
Check ($req.options.num_predict -eq 384 -and $req.options.num_ctx -eq 8192) '一般討論保留原本預測及上下文長度'
$body.turns+=@($turn)
Reject {New-DiscussionRequest $body} '拒絕超過十輪'
$body.turns=@(@{user='x'*2000;reply='y'*500})
$body.text='z'*2000
Check ((New-DiscussionRequest $body).messages[-1].content.Length -eq 2000) '單則 2000 字且合計 4500 字可送出'
$body.turns[0].reply+='y'
Reject {New-DiscussionRequest $body} '拒絕合計 4501 字'
$body.turns=@()
$body.text+='z'
Reject {New-DiscussionRequest $body} '拒絕單則 2001 字'
$body.turns=@($turn)
$body.text=''
$rules=foreach($mode in 'image','edit','video','motion'){
    $body.mode=$mode
    $compile=New-DiscussionRequest $body
    Check ($compile.options.num_predict -eq 800 -and $compile.options.num_ctx -eq 8192) "$mode 整理使用 800 與 8192"
    $compile.messages[0].content
}
Check ((@($rules|Sort-Object -Unique)).Count -eq 4) '四種整理模式分別處理'
$body.mode='other'
Reject {New-DiscussionRequest $body} '拒絕任意模式'

$fixedBody=@{mode='chat';text='z'*2000;fixed='p'*1200;turns=@(@{user='x'*1000;reply='y'*300})}
$fixedRequest=New-DiscussionRequest $fixedBody
Check ($fixedRequest.messages[-1].content.Contains($fixedBody.fixed) -and
    !$fixedRequest.messages[0].content.Contains($fixedBody.fixed)) '固定設定以使用者內容送出，合計 4500 字'
$fixedBody.turns[0].reply+='y'
Reject {New-DiscussionRequest $fixedBody} '固定設定計入總長度'
$fixedBody.turns=@()
$fixedBody.fixed+='p'
Reject {New-DiscussionRequest $fixedBody} '拒絕 1201 字固定設定'
$fixedBody.fixed=@('x','y')
Reject {New-DiscussionRequest $fixedBody} '拒絕非字串固定設定'
$fixedBody.fixed='p'*1200
$fixedBody.text=''
foreach($mode in 'image','edit','video','motion'){
    $fixedBody.mode=$mode
    $request=New-DiscussionRequest $fixedBody
    $rules=$request.messages[0].content
    $split=$mode -in 'image','video'
    $names=($rules -match '\bwoman\b' -and $rules -match '\bman\b')
    Check ($request.plan.split -eq $split -and $request.messages[-1].content.Contains($fixedBody.fixed) -ne $split -and
        $names -eq ($mode -ne 'edit') -and $rules -notmatch 'original character') "$mode 依模式組合固定設定與稱呼指示"
}

$fixedBody.fixed='女性'
$femaleRequest=New-DiscussionRequest $fixedBody
Check ((Repair-DiscussionSubject 'An adult original character.' $femaleRequest.plan.subject) -ceq 'An adult woman.') '女性替換稱呼並保留成年描述'
$fixedBody.fixed=''
$fixedBody.turns=@(@{user='男性';reply='女性'})
$maleRequest=New-DiscussionRequest $fixedBody
Check ((Repair-DiscussionSubject 'An adult original character.' $maleRequest.plan.subject) -ceq 'An adult man.') '男性依使用者描述，忽略助手提議'
$byContext=New-DiscussionRequest @{mode='image';fixed='角色，短髮';text='';turns=@(@{user='人物為女性';reply='好'})}
Check ($byContext.plan.fixedSubject -eq 'woman') '固定設定未給性別時參考使用者對話'

# 僅連到測試用回環連接埠，不傳送真實對話。
$cancel=[Threading.CancellationTokenSource]::new()
$listener=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0)
$original=$endpoints.Ollama
try {
    $listener.Start()
    $endpoints.Ollama="http://127.0.0.1:$($listener.LocalEndpoint.Port)"
    try { $null=Send-Discussion @{} $cancel 0.3 } catch { $reason=$_.Exception.Message }
    Check ($reason -match '回覆逾時') '無回應時中止 HTTP 並以中文提示'
} finally { $listener.Stop();$endpoints.Ollama=$original }

function Test-ServiceReady { return $online }
function Read-LocalApi($url) {
    switch -Wildcard ($url) {
        '*/api/ps' { return @{models=$models} }
        '*/api/tags' { return @{models=@(@{name=$promptModel;digest='local'})} }
        default { throw '不應連線' }
    }
}
function Release-ComfyModels { $script:released=$true }
function Send-Discussion($payload) {
    if (!$released) { throw '尚未釋放' }
    $script:sent+=@($payload)
    $script:models=@(@{name=$promptModel;digest='local';expires_at=[datetimeoffset]::Now.AddMinutes(2)})
    if ($responses.Count) { return $responses.Dequeue() }
    return @{done=$true;message=@{content=$answer}}
}
function Send-LocalJson($url,$body) {
    if ($url -ne "$($endpoints.Ollama)/api/chat" -or $body.keep_alive -ne 0 -or $body.model -ne $promptModel) {throw '卸載錯誤'}
    $script:unloaded++
    $script:models=@()
}
$cache=@{job='x'}
$sent=@()
$responses=[Collections.Queue]::new()
$models=@()
$state=@{}
Invoke-Discussion $req chat $state $cache $cancel
Check ($state.error -match 'Ollama 未啟動') '服務離線時說明'
$online=$true
$answer='A？B？'
$state=@{}
$promptModel=$null
Invoke-Discussion $req chat $state $cache $cancel
Check ($cache.chat.name -ceq $example.promptModel) '獨立背景工作使用主程式選定的討論模型'
$promptModel=Resolve-PromptModelName $example
Check ($state.answer -ceq 'A？' -and $cache.chat -and !$cache.job) '只保留第一問並記錄本工具載入模型'
foreach ($size in 1501,3000,3001) {
    $answer='A'*$size
    $state=@{}
    Invoke-Discussion $compile motion $state $cache $cancel
    if ($size -le 3000) {
        Check ($state.answer -ceq $answer) "完整回傳 $size 字元英文提示詞"
    } else {
        Check (!$state.answer -and $state.error -match '3000 字元') '超過整理上限時提示且不截斷填入'
    }
}
$answer='A'*1001
$state=@{}
Invoke-Discussion $req chat $state $cache $cancel
Check (!$state.answer -and $state.error) '一般聊天仍限制 1000 字元'
$answer='The adult original character.'
$state=@{}
Invoke-Discussion $compile motion $state $cache $cancel
Check ($state.answer -ceq 'The adult character.') '未指定性別只移除 original'
$answer='A person.'
$sent=@()
$state=@{}
Invoke-Discussion $femaleRequest motion $state $cache $cancel
Check ($sent.Count -eq 2 -and $sent[1].options.seed -ne $sent[0].options.seed -and
    $sent[1].options.temperature -gt $sent[0].options.temperature -and $sent[1].messages[0].content -match '1500' -and
    $state.error -match 'woman' -and $state.error -match '固定設定') '缺少稱呼重試一次、更換參數並指出修改位置'
$answer='A man.'
$responses.Enqueue(@{done=$true;done_reason='length';message=@{content='cut'}})
$sent=@()
$state=@{}
Invoke-Discussion $maleRequest motion $state $cache $cancel
Check ($sent.Count -eq 2 -and $state.answer -ceq 'A man.') '回覆中斷自動重試成功'
$fixedBody.fixed='An adult man with silver hair.'
$fixedBody.mode='video'
$answer='Walking.'
$state=@{}
Invoke-Discussion (New-DiscussionRequest $fixedBody) video $state $cache $cancel
Check ($state.answer -ceq ($fixedBody.fixed+' Walking.')) '英文固定設定原文置前'
$fixedBody.fixed='角色是男性，銀髮。'
$fixedBody.mode='image'
$sent=@()
$state=@{}
$responses.Enqueue(@{done=$true;message=@{content='An adult original character with silver hair.'}})
Invoke-Discussion (New-DiscussionRequest $fixedBody) image $state $cache $cancel
Check ($sent.Count -eq 2 -and $sent[0].messages.Count -eq 2 -and $sent[0].messages[-1].content -ceq $fixedBody.fixed -and
    $state.translated -ceq 'An adult man with silver hair.' -and $state.answer -ceq ($state.translated+' Walking.')) '中文固定設定單獨翻譯並放在最前面'
$fixedBody.translated=$state.translated
$state=@{}
Invoke-Discussion (New-DiscussionRequest $fixedBody) image $state $cache $cancel
Check ($sent.Count -eq 3 -and $state.answer.StartsWith($fixedBody.translated)) '重複整理只呼叫一次模型'
Check (!($sent | Where-Object { $_.Contains('plan') -or $_.messages[0].content -match 'original character' })) '本機組合資料與禁用字詞不傳入模型規則'
$sent=@()
$responses.Enqueue(@{done=$true;message=@{content='x'*3000}})
$state=@{}
Invoke-Discussion (New-DiscussionRequest $fixedBody) image $state $cache $cancel
Check ($sent.Count -eq 2 -and $state.answer -ceq ($fixedBody.translated+' Walking.')) '合計超過上限只重試本次描述，保留固定譯文'
$fixedBody.Remove('translated')
$sent=@()
$responses.Enqueue(@{done=$false})
$responses.Enqueue(@{done=$true;message=@{content='A man.'}})
$responses.Enqueue(@{done=$true;done_reason='length';message=@{content='unfinished'}})
$state=@{}
Invoke-Discussion (New-DiscussionRequest $fixedBody) image $state $cache $cancel
Check ($sent.Count -eq 3 -and $state.error -match '回覆不完整' -and $state.error -match '縮短' -and
    $state.translated -eq 'A man.' -and !$state.answer) '固定翻譯與後段合計最多重試一次，失敗保留成功的翻譯'
$edit=@{mode='edit';fixed='女性，水彩畫';text='';turns=@(@{user=('A woman. '*200);reply='確認'},@{user='改袖口';reply='好'})}
$editRequest=New-DiscussionRequest $edit
Check (!$editRequest.plan.subject -and !$editRequest.plan.translate -and $editRequest.messages[-1].content -match 'Reference only.*女性' -and
    $editRequest.messages[-1].content -match 'Requested edits: 改袖口') '改圖區分長參考與修改要求，不強制補性別'
$ending='. Keep everything else unchanged.'
$answer='x'*(600-$ending.Length)
$sent=@()
$state=@{}
Invoke-Discussion $editRequest edit $state $cache $cancel
Check ($sent.Count -eq 1 -and $state.answer.Length -eq 600) '含保留指示剛好 600 字元不重試'
$answer+='x'
$sent=@()
$state=@{}
Invoke-Discussion $editRequest edit $state $cache $cancel
Check ($sent.Count -eq 2 -and $sent[1].messages[0].content -match 'Shorten' -and $state.error -match '600' -and !$state.answer) '改圖超限要求精簡且只重試一次'
$responses.Enqueue(@{done=$true;message=@{content=$answer}})
$answer='Shorten the cuffs.'+$ending.Substring(1)
$state=@{}
Invoke-Discussion $editRequest edit $state $cache $cancel
Check ($state.answer -ceq $answer) '改圖重試成功，保留指示只出現一次'
$edit.turns[-1].user='把人物改成男性'
Check ((New-DiscussionRequest $edit).plan.subject -eq 'man') '修改性別時只檢查目標性別'
foreach ($term in 'character sheet','character design','character reference') {
    Check ((Repair-DiscussionSubject "$term with a character" 'woman') -ceq "$term with a woman") "保留固定用語 $term"
}
$sheet=New-DiscussionRequest @{mode='image';fixed='A woman.';text='';turns=@(
    @{user='角色設定圖';reply='正面嗎？'},@{user='正面與背面全身';reply='好。'}
)}
Check (($sheet.messages.role -join ',') -eq 'system,user,assistant,user' -and
    $sheet.messages[-1].content -ceq '正面與背面全身') '保留討論脈絡，以最後的使用者要求結尾，不翻譯助手回覆'
$state=@{}
$answer='Character sheet, full-body front and back views.'
Invoke-Discussion $sheet image $state $cache $cancel
Check ($state.answer -ceq "An adult woman. $answer") '設定圖保留固定用語，僅替人物補上成年描述'
Check ((Add-DiscussionAge 'Character design of a robot.') -ceq 'Character design of a robot.') '非人物設定不補成年'
foreach ($mode in 'image','video') {
    $scene=@{mode=$mode;fixed='人物插畫風格';translated='Illustration style.';text='';turns=@(@{user='女性，32 歲，黑捲髮藍眼';reply='好'})}
    $request=New-DiscussionRequest $scene
    $answer='A 32-year-old woman with curly black hair and blue eyes.'
    $state=@{}
    Invoke-Discussion $request $mode $state $cache $cancel
    Check (!$request.plan.fixedSubject -and $request.messages[0].content -match 'facial feature' -and
        $state.answer -ceq ($scene.translated+' '+$answer)) "$mode 僅固定畫風，保留人物特徵及明確年齡"
    $scene.fixed='A woman.'
    $scene.Remove('translated')
    $scene.turns[0].user='站立，淺笑看向鏡頭'
    $answer='Standing, smiling slightly at the camera.'
    $state=@{}
    $request=New-DiscussionRequest $scene
    Invoke-Discussion $request $mode $state $cache $cancel
    Check ($request.messages[0].content -match 'expression, gaze direction, pose' -and $state.answer -ceq "An adult woman. $answer") "$mode 固定人物補成年，保留表情視線姿勢"
}
$own=$cache.chat
$models=@(@{name=$promptModel;digest='local';expires_at=[datetimeoffset]::Now.AddMinutes(8)})
Reject {Release-DiscussionModel $cache} '同一模型被接手時不卸載'
$models=@($own)
Reject {Get-DiscussionModel $cache} '不接手不明來源模型'
$cache.chat=$own
$models+=@(@{name='other'})
Reject {Release-DiscussionModel $cache} '其他模型已載入時不卸載'
Check (!$unloaded) '未送出卸載請求'
$models=@($own)
$cache.chat=$own
Release-DiscussionModel $cache
Check ($unloaded -eq 1 -and !$cache.chat -and !$models.Count) '生成前只卸載本工具模型並確認'
$script:discussion=@{token='test';expires=[datetime]::UtcNow.AddSeconds(30)}
$script:chatCancel=$cancel
Reject {Read-Discussion @{token='other'} $true} '拒絕他頁停止'
$null=Read-Discussion @{token='test'} $true
Check ($cancel.IsCancellationRequested -and $discussion.error -match '已停止') '停止會取消請求'
$cancel.Dispose()
$script:chatCancel=$null
$script:worker=$true
$script:pendingTask=@{IsCompleted=$false}
Reject {Start-ImageWorker @{}} '聊天期間禁止生成'
Reject {Start-Discussion $body} '生成期間禁止聊天'
