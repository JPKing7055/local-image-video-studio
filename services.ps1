$studioUrl = 'http://127.0.0.1:8795/'
$endpoints = [ordered]@{ Ollama='http://127.0.0.1:11434'; ComfyUI='http://127.0.0.1:8189' }

. "$PSScriptRoot\ownership.ps1"

function Initialize-Works($path) {
    if ($path -notmatch '^[a-z]:[\\/]') { throw '請將 worksDir 設為本機磁碟的完整路徑。' }
    $root = [IO.Path]::GetFullPath($path)
    $month = Get-Date -Format yyyy-MM
    $parts = foreach ($zone in 'general','private') {
        "$zone\history"
        foreach ($kind in 'images','videos','imports') { "$zone\$kind\$month" }
    }
    foreach ($part in $parts) {
        $target = [IO.DirectoryInfo]::new([IO.Path]::Combine($root,$part))
        for ($p = $target; $p; $p = $p.Parent) {
            if ($p.FullName.TrimEnd('\') -eq $PSScriptRoot -or
                ($p.Exists -and ($p.Attributes -band [IO.FileAttributes]::ReparsePoint))) {
                throw '作品必須存放在專案之外。請將 worksDir 指向專案外的實體資料夾，避開目錄連結。'
            }
        }
        try { $target.Create() } catch { throw "無法建立作品資料夾 $target，請檢查磁碟及寫入權限。" }
    }
    return $root
}

function Read-LocalApi($url, $seconds=3) {
    Invoke-RestMethod -Uri $url -NoProxy -MaximumRedirection 0 -TimeoutSec $seconds -ErrorAction Stop
}

function Test-ServiceReady($name) {
    $base = $endpoints[$name]
    try {
        if ($name -eq 'Ollama') { return [bool](Read-LocalApi "$base/api/version").version }
        return [bool](Read-LocalApi "$base/system_stats").system
    } catch { return $false }
}

function Test-ListeningPort($port) {
    $listeners = [Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners()
    return $port -in $listeners.Port
}

function Start-LocalService($name, $config, $owned) {
    if (Test-ServiceReady $name) { return }
    $port = ([uri]$endpoints[$name]).Port
    if ($owned[$name] -or (Test-ListeningPort $port)) {
        Write-Host "$name 的連接埠 $port 使用中，等待既有服務回應。"
    } else {
        $spec = $config.ollama
        $exe = $spec.exe
        if ($name -eq 'ComfyUI') {
            $spec = $config.comfy
            $exe = Join-Path $spec.dir $spec.exe
            if (!(Test-Path -LiteralPath "$($spec.dir)\ComfyUI\main.py" -PathType Leaf)) {
                throw '找不到 ComfyUI\main.py，請檢查 config.local.json 的 comfy.dir。'
            }
        }
        if (!(Test-Path -LiteralPath $exe -PathType Leaf)) {
            throw "找不到 $name 執行檔 $exe，請修正 config.local.json。"
        }
        $info = [Diagnostics.ProcessStartInfo]::new($exe)
        $info.UseShellExecute = $false
        $info.CreateNoWindow = $true
        foreach ($arg in $spec.args) { $info.ArgumentList.Add($arg) }
        if ($name -eq 'ComfyUI') {
            $info.WorkingDirectory = $spec.dir
        } else {
            $info.Environment['OLLAMA_HOST'] = $endpoints.Ollama
            $info.Environment['OLLAMA_NO_CLOUD'] = '1'
        }
        try {
            $owned[$name] = [Diagnostics.Process]::Start($info)
            Save-ServiceOwner $name $owned[$name] $exe
        }
        catch { throw "無法執行 $name，請檢查 $exe 的路徑和執行權限。" }
    }
    $limit = [datetime]::UtcNow.AddSeconds(300)
    do {
        if (Test-ServiceReady $name) { return }
        if ($owned[$name] -and $owned[$name].HasExited) { break }
        Start-Sleep -Milliseconds 700
    } while ([datetime]::UtcNow -lt $limit)
    throw "$name 啟動失敗。請確認連接埠 $port 沒有被其他程式占用，並檢查 config.local.json 的啟動參數。"
}

function Get-Workflows($nodes, $dir) {
    $files = [ordered]@{'文字生圖'='qwen-image21-text'; '改圖'='qwen-image21-edit'; '圖片轉影片'='wan22-i2v'; '文字生影片'='wan22-t2v'}
    $folders = @{unet_name='diffusion_models'; clip_name='text_encoders'; vae_name='vae'}
    foreach ($label in $files.Keys) {
        $file = "$PSScriptRoot\workflows\comfyui\$($files[$label]).api.json"
        try { $graph = Get-Content -Raw -LiteralPath $file | ConvertFrom-Json -AsHashtable }
        catch { throw "無法讀取「$label」工作流，請還原 $file。" }
        $missing = foreach ($node in $graph.Values) {
            $type = $node.class_type
            $definition = $nodes.$type
            if (!$definition) { "缺少節點 $type，請檢查 ComfyUI 版本與節點安裝。"; continue }
            foreach ($key in $folders.Keys) {
                $model = $node.inputs[$key]
                if (!$model) { continue }
                $field = $definition.input.required.$key
                $choices = $field[0]
                if ($choices -is [string]) { $choices = $field[1].options }
                if ($model -notin $choices) {
                    "找不到 $model，請放入 $dir\ComfyUI\models\$($folders[$key])\"
                }
            }
        }
        if ($label -eq '文字生影片' -and !$nodes.Wan22ImageToVideoLatent.input.optional.start_image) {
            $missing = @($missing) + '此版本不支援省略起始圖，無法文字生影片。'
        }
        [pscustomobject]@{ Name=$label; Missing=@($missing | Sort-Object -Unique) }
    }
}
