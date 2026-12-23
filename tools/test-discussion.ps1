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

$turn=@{user='x';reply='y'}
$body=@{mode='chat';turns=@($turn)*10;text='z'}
$req=New-DiscussionRequest $body
Check ($req.model -eq $promptModel -and $req.keep_alive -eq '2m' -and $req.messages.Count -eq 22) '十輪上下文、既有模型與兩分鐘保留'
Check ($req.messages[0].role -eq 'system' -and $req.messages[-1].role -eq 'user') '限制訊息角色'
$body.turns+=@($turn)
Reject {New-DiscussionRequest $body} '拒絕超過十輪'
$body.turns=@(@{user='x'*900;reply='y'*900})*2
Reject {New-DiscussionRequest $body} '限制總長度'
$body.turns=@($turn)
$body.text=''
$rules=foreach($mode in 'image','edit','video','motion'){
    $body.mode=$mode
    (New-DiscussionRequest $body).messages[0].content
}
Check ((@($rules|Sort-Object -Unique)).Count -eq 4) '四種整理模式分別處理'
$body.mode='other'
Reject {New-DiscussionRequest $body} '拒絕任意模式'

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
    return @{done=$true;message=@{content='A？B？'}}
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
$state=@{}
Invoke-Discussion $req chat $state $cache $cancel
Check ($state.answer -ceq 'A？' -and $cache.chat -and !$cache.job) '只保留第一問並記錄本工具載入模型'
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
