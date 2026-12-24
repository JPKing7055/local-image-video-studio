#requires -Version 7.0
param([switch]$Check)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\services.ps1"
. "$PSScriptRoot\api.ps1"
$owned = @{}
$sessionLock = $null
$server = [Net.HttpListener]::new()
$failure = '請檢查 config.local.json 的格式及路徑。'

function Show-Status($context) {
    $response = $context.Response
    try {
        if ($context.Request.HttpMethod -ne 'GET' -or $context.Request.RawUrl -ne '/status') {
            $response.StatusCode = 404
            return
        }
        $response.ContentType = 'text/html; charset=utf-8'
        $response.Headers['Cache-Control'] = 'no-store'
        $response.Headers['Content-Security-Policy'] = "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'"
        $rows = foreach ($name in $endpoints.Keys) {
            $ready = Test-ServiceReady $name
            $detail = if (!$ready) { '無法連線，請確認服務已啟動後重新整理。' }
                      elseif ($owned.ContainsKey($name)) { '工作室啟動' } else { '沿用既有服務' }
            $state = if ($ready) { '已就緒' } else { '未連線' }
            "<div><b>$name</b><small>$detail</small><span data-ok='$ready'>$state</span></div>"
        }
        $models = foreach ($flow in $flows) {
            $ok = !$flow.Missing.Count
            $detail = ($flow.Missing | ForEach-Object { [Net.WebUtility]::HtmlEncode($_) }) -join '<br>'
            $state = if ($ok) { '模型齊全' } else { '需要檢查' }
            "<div><b>$($flow.Name)</b><small>$detail</small><span data-ok='$ok'>$state</span></div>"
        }
        $html = $template.Replace('{{services}}',($rows -join '')).Replace('{{models}}',($models -join '')).Replace('{{path}}',[Net.WebUtility]::HtmlEncode($works))
        $bytes = [Text.Encoding]::UTF8.GetBytes($html)
        $response.ContentLength64 = $bytes.Length
        $response.OutputStream.Write($bytes,0,$bytes.Length)
    } catch [Net.HttpListenerException] { } finally { $response.Close() }
}

try {
    if (!(Test-Path "$PSScriptRoot\config.local.json")) {
        throw '請複製 config.example.json 為 config.local.json，填入本機服務和作品資料夾路徑。'
    }
    $config = Get-Content -Raw "$PSScriptRoot\config.local.json" | ConvertFrom-Json
    $promptModel = Resolve-PromptModelName $config
    $works = Initialize-Works $config.worksDir
    $template = Get-Content -Raw "$PSScriptRoot\status.html"
    $server.Prefixes.Add($studioUrl)
    $failure = '工作室無法使用 8795，請確認連接埠未被占用。'
    try { $server.Start() } catch {
        $page = Invoke-WebRequest $studioUrl -NoProxy -TimeoutSec 10 -MaximumRedirection 0 -SkipHttpErrorCheck
        if ($page.Content -match '<title>本機圖影工作室</title>') {
            if (!$Check) { Start-Process $studioUrl }
            Write-Host '工作室已在執行。'
            return
        }
        throw $failure
    }
    $failure = '無法建立服務監控，請檢查專案資料夾權限。'
    for ($attempt = 0; $attempt -lt 100; $attempt++) {
        try { $sessionLock = Open-SessionLock; break }
        catch [IO.IOException] { Start-Sleep -Milliseconds 200 }
    }
    if (!$sessionLock) { throw '上次啟動仍在清理，請稍後再試。' }
    $sessionLock.SetLength(0)
    $sessionLock.WriteByte(1)
    $sessionLock.Flush()
    $failure = '無法整理影片縮圖，請檢查作品資料夾權限。'
    Move-VideoThumbnails $works
    Restore-Services $config $owned
    Start-ExitWatcher
    foreach ($name in $endpoints.Keys) {
        $failure = "請檢查 $name 的安裝位置和本機連接埠。"
        Write-Host "正在檢查 $name …"
        Start-LocalService $name $config $owned
    }
    $failure = '無法讀取 ComfyUI 模型及節點，請檢查 8189 服務及工作流檔案。'
    $nodes = Read-LocalApi "$($endpoints.ComfyUI)/object_info" 45
    $flows = @(Get-Workflows $nodes $config.comfy.dir)
    foreach ($flow in $flows) {
        if ($flow.Missing.Count) { Write-Host $flow.Name $flow.Missing }
        else { Write-Host "$($flow.Name) 模型齊全" }
    }
    $failure = "請手動開啟 $studioUrl"
    Write-Host "工作室已就緒 $studioUrl"
    if (!$Check) {
        try { Start-Process $studioUrl } catch { Write-Host $failure }
        Write-Host '請保留此視窗。在此按 Q 可關閉工作室。'
    }
    $pending = $server.GetContextAsync()
    if ($Check) {
        $secondLaunch = @{}
        try {
            foreach ($name in $endpoints.Keys) { Start-LocalService $name $config $secondLaunch }
            if ($secondLaunch.Count) { throw '重複啟動了本機服務。' }
            Write-Host '再次檢查時未重複啟動服務。'
        } finally { Stop-OwnedServices $secondLaunch $config }
        $client = [Net.Http.HttpClient]::new()
        $test = $client.GetStringAsync("${studioUrl}status")
        if (!$pending.Wait(10000)) { throw '狀態頁連線逾時，請檢查 8795。' }
        Show-Studio $pending.Result
        if ($test.Result -notmatch '本機圖影工作室' -or ($test.Result -split "data-ok='True'").Count -ne 6) {
            throw '狀態頁檢查未通過，請確認服務和模型。'
        }
        Write-Host '狀態頁檢查通過。'
        $client.Dispose()
    } else {
        while ($true) {
            if ($discussion) { Update-Worker }
            if (![Console]::IsInputRedirected -and [Console]::KeyAvailable -and [Console]::ReadKey($true).Key -eq 'Q') {
                Update-Worker
                if ($worker) { Write-Host '仍有任務，請等存檔完成後再按 Q。'; continue }
                try { Release-DiscussionModel $modelCache } catch { Write-Host '無法確認討論模型狀態，保留 Ollama。' }
                break
            }
            if ($pending.Wait(200)) {
                Show-Studio $pending.Result
                $pending = $server.GetContextAsync()
            }
        }
    }
} catch {
    if ($_.Exception -is [Management.Automation.RuntimeException] -and $_.Exception.Message -match '[一-龥]') {
        $failure = $_.Exception.Message
    }
    Write-Host "啟動失敗。$failure" -ForegroundColor Red
    exit 1
} finally {
    $server.Close()
    if ($sessionLock) {
        try {
            Stop-OwnedServices $owned $config
            $sessionLock.SetLength(0)
        } finally { $sessionLock.Dispose() }
    }
}
