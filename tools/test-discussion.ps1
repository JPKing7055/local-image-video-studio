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
    Check ($request.messages[-1].content.Contains($fixedBody.fixed) -and $rules -match '\bwoman\b' -and
        $rules -match '\bman\b' -and $rules -match 'hairstyle, hair color' -and $rules -match 'art style') "$mode 保留固定設定與人物細節指示"
}

$fixedBody.fixed='女性'
$femaleRequest=New-DiscussionRequest $fixedBody
Reject {Assert-DiscussionSubject $femaleRequest.messages 'A person.'} '明確指定女性時拒絕人物泛稱'
Assert-DiscussionSubject $femaleRequest.messages 'A woman.'
$fixedBody.fixed=''
$fixedBody.turns=@(@{user='男性';reply='女性'})
$maleRequest=New-DiscussionRequest $fixedBody
Reject {Assert-DiscussionSubject $maleRequest.messages 'A woman.'} '男性須有獨立單字 man，且不採用助手的性別建議'
Assert-DiscussionSubject $maleRequest.messages 'A man.'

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
function Send-Discussion {
    if (!$released) { throw '尚未釋放' }
    $script:models=@(@{name=$promptModel;digest='local';expires_at=[datetimeoffset]::Now.AddMinutes(2)})
    return @{done=$true;message=@{content=$answer}}
}
function Send-LocalJson($url,$body) {
    if ($url -ne "$($endpoints.Ollama)/api/chat" -or $body.keep_alive -ne 0 -or $body.model -ne $promptModel) {throw '卸載錯誤'}
    $script:unloaded++
    $script:models=@()
}
$cache=@{job='x'}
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
$answer='An original character.'
$state=@{}
Invoke-Discussion $compile motion $state $cache $cancel
Check (!$state.answer -and $state.error -match '泛稱') '阻止整理結果含禁用泛稱'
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
