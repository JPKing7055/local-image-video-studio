. "$PSScriptRoot\generation.ps1"
. "$PSScriptRoot\removal.ps1"
$sessionId = [guid]::NewGuid().ToString('N')
$taskState = [hashtable]::Synchronized(@{})
$worker = $null
$modelCache = @{}
$discussion=$null
$chatCancel=$null

function Start-Discussion($body) {
    Update-Worker
    if ($script:worker) { throw '已有任務執行中，請等待完成。' }
    $request=New-DiscussionRequest $body
    $script:discussion=[hashtable]::Synchronized(@{
        token=[guid]::NewGuid().ToString('N');step='確認並釋放 ComfyUI 模型'
        expires=[datetime]::UtcNow.AddSeconds(30)
    })
    $script:chatCancel=[Threading.CancellationTokenSource]::new()
    $run=[PowerShell]::Create()
    $null=$run.AddScript({
        param($folder,$request,$mode,$state,$cache,$cancel)
        $ErrorActionPreference='Stop'
        . "$folder\services.ps1"
        . "$folder\generation.ps1"
        Invoke-Discussion $request $mode $state $cache $cancel
    }.ToString()).AddArgument($PSScriptRoot).AddArgument($request).AddArgument($body.mode).AddArgument($discussion).AddArgument($modelCache).AddArgument($chatCancel)
    $script:pendingTask=$run.BeginInvoke()
    $script:worker=$run
    return @{token=$discussion.token}
}

function Read-Discussion($body,$stop) {
    if (!$discussion -or $body.token -isnot [string] -or $body.token -cne $discussion.token) {
        throw '討論已結束，請重新送出。'
    }
    $discussion.expires=[datetime]::UtcNow.AddSeconds(30)
    if ($stop) {
        if ($chatCancel) { $chatCancel.Cancel() }
        $discussion.answer=$null
        $discussion.error='已停止討論。'
        return @{stopping=$true}
    }
    Update-Worker
    if ($chatCancel) { return @{busy=$true;step=$discussion.step} }
    $result=@{busy=$false;answer=$discussion.answer;error=$discussion.error}
    if ($discussion.translated) {
        $result.translated=$discussion.translated
    }
    $script:discussion=$null
    return $result
}

function Update-Worker {
    if ($discussion -and $discussion.expires -lt [datetime]::UtcNow) {
        if ($chatCancel) { $chatCancel.Cancel() } else { $script:discussion=$null }
    }
    if ($script:worker -and $script:pendingTask.IsCompleted) {
        try { $null = $script:worker.EndInvoke($script:pendingTask) }
        catch { if ($chatCancel) { $discussion.error='討論中斷，請重新送出。' } }
        finally { $script:worker.Dispose(); $script:worker=$null; $script:pendingTask=$null }
        if ($chatCancel) {
            if ($chatCancel.IsCancellationRequested) {
                $discussion.answer=$null
                $discussion.translated=$null
                $discussion.error='已停止討論。'
            }
            $chatCancel.Dispose()
            $script:chatCancel=$null
            return
        }
        if (!$taskState.finished) {
            $taskState.step='失敗'
            $taskState.error='生成程序中斷，請先查看 ComfyUI 任務狀態。'
            $taskState.finished=[datetimeoffset]::Now.ToUnixTimeMilliseconds()
        }
    }
}

function Resolve-Settings($root,$settings) {
    if ($settings.Contains('revision')) {
        $previous = Read-Work $root $settings.revision
        if ($previous.kind -ne 'videos' -or !$previous.settings.video) { throw '請先選取影片。' }
        if ($settings.Contains('newSeed') -and $settings.newSeed -isnot [bool]) { throw '請選擇是否沿用種子。' }
        $saved = $previous.settings
        if ($settings.newSeed) {
            $seed=Get-Random -Minimum 0 -Maximum 2147483647
            if ($seed -eq $saved.seed) { $seed=($seed+1) % 2147483647 }
            $saved.seed=$seed
        }
        $saved.source = $previous.source
        $saved.private = $previous.private
        $saved.prompt = $settings.prompt
        $saved.final = $settings.final
        $saved.translate = !$settings.Contains('translate') -or $settings.translate -eq $true
        if ($previous.model -ne 'wan22-i2v-14b') {
            $saved.steps=4
            $saved.resolution=480
            $saved.frames=33
            $saved.decoder='full'
        }
        $settings = $saved
    }
    Assert-Settings $settings
    if ($settings.source) {
        $source=Read-Work $root $settings.source
        if ($source.kind -eq 'videos') { throw '請使用影片的起始圖。' }
        $settings.private=$settings.private -or $source.private
    }
    return $settings
}

function Start-ImageWorker($settings) {
    Update-Worker
    if ($script:worker) { throw '已有任務執行中，請等待完成。' }
    $settings=Resolve-Settings $works $settings
    $script:pendingRemoval=$null
    $script:taskState = [hashtable]::Synchronized(@{
        token=[guid]::NewGuid().ToString('N');step='切換模型'
        started=[datetimeoffset]::Now.ToUnixTimeMilliseconds()
    })
    $run = [PowerShell]::Create()
    $null = $run.AddScript({
        param($folder,$root,$config,$settings,$state,$cache)
        $ErrorActionPreference='Stop'
        . "$folder\services.ps1"
        . "$folder\generation.ps1"
        Invoke-ImageTask $root $config $settings $state $cache
    }.ToString()).AddArgument($PSScriptRoot).AddArgument($works).AddArgument($config).AddArgument($settings).AddArgument($taskState).AddArgument($modelCache)
    $script:pendingTask=$run.BeginInvoke()
    $script:worker=$run
    return @{token=$taskState.token}
}

function Read-JsonRequest($request) {
    if ($request.HttpMethod -cne 'POST' -or $request.Headers['Origin'] -cne 'http://127.0.0.1:8795' -or
        $request.ContentType -notmatch '^application/json(?:;\s*charset=utf-8)?$' -or
        $request.Headers['X-Studio'] -cne $sessionId) { throw '請從工作室本機頁面操作。' }
    $length=$request.ContentLength64
    if ($length -lt 2 -or $length -gt 16777216) { throw '請求過大或內容長度不正確。' }
    $buffer=[byte[]]::new($length)
    $offset=0
    while ($offset -lt $length) {
        $n=$request.InputStream.Read($buffer,$offset,$length-$offset)
        if (!$n) { throw '請求內容不完整。' }
        $offset+=$n
    }
    $text=[Text.UTF8Encoding]::new($false,$true).GetString($buffer)
    if (!$text.TrimStart().StartsWith('{')) { throw '內容必須是 JSON 物件。' }
    return ($text | ConvertFrom-Json -AsHashtable -Depth 5)
}

function Invoke-Api($route,$body,$response) {
    switch -CaseSensitive ($route) {
        '/api/discuss' { return Start-Discussion $body }
        '/api/discuss-progress' { return Read-Discussion $body $false }
        '/api/discuss-stop' { return Read-Discussion $body $true }
        '/api/remove-preview' { return Request-Removal $works $body }
        '/api/remove-confirm' { return Confirm-Removal $works $body }
        '/api/history' {
            $showPrivate=$body.show -is [bool] -and $body.show
            if ($script:pendingRemoval -and $script:pendingRemoval.request.show -ne $showPrivate) {
                $script:pendingRemoval=$null
            }
            $list=@(Get-WorkList $works $showPrivate | Sort-Object {$_.created} -Descending)
            return @{items=$list}
        }
        '/api/image' {
            $item=Read-Work $works $body.id
            $response.ContentType=if ($item.ext -eq 'mp4') {'video/mp4'} elseif ($item.ext -eq 'jpg') {'image/jpeg'} else {'image/png'}
            return ,(Read-Picture $works $item)
        }
        '/api/thumb' {
            $response.ContentType='image/png'
            $item=Read-Work $works $body.id
            $python=if ($item.kind -eq 'videos') { Join-Path $config.comfy.dir $config.comfy.exe }
            return ,(Get-Thumbnail $works $item $python)
        }
        '/api/import' {
            if ($body.private -isnot [bool] -or $body.ext -isnot [string] -or $body.ext -cnotin 'jpg','png' -or
                $body.data -isnot [string]) { throw '請選擇 PNG 或 JPEG 圖片。' }
            $item=@{id=New-WorkId;private=$body.private;kind='imports';ext=$body.ext;source=''}
            Save-Work $works $item ([Convert]::FromBase64String($body.data))
            return $item
        }
        '/api/start' { return Start-ImageWorker $body }
        '/api/progress' {
            Update-Worker
            if (!$taskState.token -or $body.token -isnot [string] -or $body.token -cne $taskState.token) {
                return @{busy=[bool]$script:worker}
            }
            $snapshot=$taskState.Clone()
            if ($snapshot.first) { $snapshot.firstItem=Read-Work $works $snapshot.first }
            if ($snapshot.result) { $snapshot.item=Read-Work $works $snapshot.result }
            $snapshot.busy=[bool]$script:worker
            return $snapshot
        }
        default { throw '不支援此操作。' }
    }
}

function Show-Studio($context) {
    $request=$context.Request
    $response=$context.Response
    $route=$request.RawUrl
    $response.Headers['Cache-Control']='no-store'
    $response.Headers['Cross-Origin-Resource-Policy']='same-origin'
    $response.Headers['X-Content-Type-Options']='nosniff'
    $response.Headers['Content-Security-Policy']="default-src 'self'; img-src 'self' blob:; media-src blob:; frame-ancestors 'none'; base-uri 'none'; form-action 'none'; object-src 'none'"
    try {
        if ($request.Headers['Host'] -cne '127.0.0.1:8795' -or
            ($request.Headers['Origin'] -and $request.Headers['Origin'] -cne 'http://127.0.0.1:8795') -or
            $request.Headers['Sec-Fetch-Site'] -in 'cross-site','same-site') {
            $response.StatusCode=403
            return
        }
        if ($request.HttpMethod -ceq 'GET') {
            if ($route -ceq '/status') { Show-Status $context; return }
            $files=@{'/'=@('index.html','text/html');'/studio.css'=@('studio.css','text/css');'/studio.js'=@('studio.js','text/javascript')}
            if ($route -cnotin $files.Keys) { $response.StatusCode=404; return }
            $file,$mime=$files[$route]
            $response.ContentType="$mime; charset=utf-8"
            $text=[IO.File]::ReadAllText("$PSScriptRoot\$file").Replace('{{session}}',$sessionId)
            $bytes=[Text.Encoding]::UTF8.GetBytes($text)
        } else {
            $response.ContentType='application/json; charset=utf-8'
            try {
                $body=Read-JsonRequest $request
                $result=Invoke-Api $route $body $response
                if ($result -is [byte[]]) { $bytes=$result }
                else { $bytes=[Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $result -Compress -Depth 12)) }
            } catch {
                $response.StatusCode=400
                $response.ContentType='application/json; charset=utf-8'
                $message='操作失敗，請檢查輸入內容、檔案與本機設定。'
                if ($_.Exception.GetType() -eq [Management.Automation.RuntimeException] -and $_.Exception.Message -match '[一-龥]') { $message=$_.Exception.Message }
                $bytes=[Text.Encoding]::UTF8.GetBytes((@{error=$message}|ConvertTo-Json))
            }
        }
        $response.ContentLength64=$bytes.Length
        $response.OutputStream.Write($bytes,0,$bytes.Length)
    } catch { Write-Host '網頁連線中斷，請重新整理。' }
    finally { $response.Close() }
}
