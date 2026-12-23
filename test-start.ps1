#requires -Version 7.0
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\services.ps1"

function Assert-Result($ok, $message) {
    if (!$ok) { throw $message }
    Write-Host "通過　$message"
}

$inside = $false
try { Initialize-Works "$PSScriptRoot\test\..\images" }
catch { $inside = $_.Exception.Message.Contains('專案之外') }
Assert-Result $inside '拒絕專案內的作品路徑'

$nodes = @{}
foreach ($file in Get-ChildItem "$PSScriptRoot\workflows\comfyui\*.api.json") {
    $graph = Get-Content $file -Raw | ConvertFrom-Json -AsHashtable
    foreach ($node in $graph.Values) {
        $type = $node.class_type
        if (!$nodes[$type]) { $nodes[$type] = @{input=@{required=@{}}} }
        foreach ($key in 'unet_name','clip_name','vae_name','lora_name') {
            $model = $node.inputs[$key]
            if ($model) {
                $fields = $nodes[$type].input.required
                if (!$fields[$key]) { $fields[$key] = @(@(),@{}) }
                $fields[$key][0] += $model
            }
        }
        if ($node.inputs.filename_prefix -and $node.inputs.filename_prefix -notlike 'LocalStudio/*') {
            throw '工作流輸出目錄錯誤。'
        }
    }
}
$flows = @(Get-Workflows $nodes 'D:\Demo')
Assert-Result ($flows.Count -eq 3 -and !$flows.Missing) '核對兩個圖片工作流及 14B 影片'
$loras=$nodes.LoraLoaderModelOnly.input.required.lora_name
$loras[0]=@($loras[0][0])
$flows = @(Get-Workflows $nodes 'D:\Demo')
Assert-Result ($flows[2].Missing -match 'lightx2v.*loras') '缺少加速 LoRA 時標示位置'
$loras[0]=@('wan2.2_i2v_lightx2v_4steps_lora_v1_high_noise.safetensors','wan2.2_i2v_lightx2v_4steps_lora_v1_low_noise.safetensors')
$nodes.VAELoader.input.required.vae_name[0] = @('wan_2.1_vae.safetensors')
$flows = @(Get-Workflows $nodes 'D:\Demo')
Assert-Result ($flows[0].Missing[0] -like '*qwen_image_2.1_vae_bf16.safetensors*models\vae*' -and !$flows[2].Missing.Count) '缺少模型時列出檔名與位置'
$nodes.Remove('LoadImage')
$flows = @(Get-Workflows $nodes 'D:\Demo')
Assert-Result ($flows[2].Missing -match 'LoadImage') '辨識缺少的節點'

function Test-ServiceReady { return $true }
$owned = @{}
foreach ($name in $endpoints.Keys) { Start-LocalService $name @{} $owned }
Assert-Result (!$owned.Count) '沿用已就緒的服務，不接管程序'

function Test-ServiceReady { return $false }
function Test-ListeningPort { return $false }
$failed = $false
try { Start-LocalService ComfyUI @{comfy=@{dir=$PSScriptRoot;exe='missing.exe'}} $owned }
catch { $failed = $_.Exception.Message -like '*找不到 ComfyUI*config.local.json*' }
Assert-Result $failed '啟動失敗說明服務與修正方法'

$bat = [IO.File]::ReadAllBytes("$PSScriptRoot\start.bat")
Assert-Result (!( $bat -gt 127 ) -and [Text.Encoding]::ASCII.GetString($bat) -notmatch '(?<!\r)\n|\r(?!\n)') '啟動檔只含 ASCII 且換行為 CRLF'
$helper = [IO.File]::ReadAllBytes("$PSScriptRoot\missing-pwsh.ps1")
Assert-Result (($helper[0..2] -join ',') -eq '239,187,191') '中文提示檔含 UTF-8 BOM'

$stateDir = [IO.Directory]::CreateDirectory("$PSScriptRoot\.studio\test-$PID").FullName
$self = [Diagnostics.Process]::GetCurrentProcess()
$config = @{ollama=@{exe=$self.MainModule.FileName}}
Save-ServiceOwner Ollama $self $config.ollama.exe
$restored = @{}
Restore-Services $config $restored
Assert-Result ($restored.Ollama.Id -eq $PID) '重新辨認同一個服務程序'
$file = "$stateDir\Ollama.json"
foreach ($field in 'started','path','id') {
    Save-ServiceOwner Ollama $self $config.ollama.exe
    $record = Get-Content -Raw $file | ConvertFrom-Json
    $record.$field = '0'
    $record | ConvertTo-Json | Set-Content $file
    Assert-Result (!(Find-ServiceOwner Ollama $config)) "拒絕身分不符的程序（$field）"
}
[IO.File]::Delete($file)
[IO.Directory]::Delete($stateDir)

function Read-LocalApi { return $mockState }
$mockState = @{ queue_running=@(1); queue_pending=@(); models=@(1) }
Assert-Result (!(Test-ServiceIdle ComfyUI) -and !(Test-ServiceIdle Ollama)) '保留忙碌服務'
$mockState = @{ queue_running=@(); queue_pending=@(1) }
Assert-Result (!(Test-ServiceIdle ComfyUI) -and !(Test-ServiceIdle Ollama)) '有排隊任務或狀態不明時保留服務'
$mockState = @{ queue_running=@(); queue_pending=@(); models=@() }
Assert-Result ((Test-ServiceIdle ComfyUI) -and (Test-ServiceIdle Ollama)) '辨識閒置服務'

# 以獨立測試程序模擬服務，確認重新啟動後仍能只清理自己的程序。
function Get-NetTCPConnection { return @{OwningProcess=$child.Id} }
$null = [IO.Directory]::CreateDirectory($stateDir)
$config = @{ollama=@{exe="$PSHOME\pwsh.exe"}; comfy=@{dir=$PSHOME;exe='pwsh.exe'}}
foreach ($name in 'ComfyUI','Ollama') {
    $child = Start-Process "$PSHOME\pwsh.exe" -WindowStyle Hidden -ArgumentList '-NoProfile -Command "Start-Sleep 60"' -PassThru
    try {
        Save-ServiceOwner $name $child "$PSHOME\pwsh.exe"
        Start-Sleep -Milliseconds 400
        $mockState = @{ queue_running=@(1); queue_pending=@(); models=@(1) }
        Stop-OwnedServices @{$name=$child} $config
        Assert-Result (!$child.HasExited) "$name 忙碌時保留測試程序"
        $next = @{}
        Restore-Services $config $next
        $mockState = @{ queue_running=@(); queue_pending=@(); models=@() }
        Stop-OwnedServices $next $config
        Assert-Result ($child.WaitForExit(2000) -and !(Test-Path "$stateDir\$name.json")) "$name 重新辨認後可在閒置時關閉測試程序"
    } finally {
        if (!$child.HasExited) { $child.Kill() }
    }
}
[IO.Directory]::Delete($stateDir)
