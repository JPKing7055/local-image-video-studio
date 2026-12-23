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
        foreach ($key in 'unet_name','clip_name','vae_name') {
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
Assert-Result ($flows.Count -eq 3 -and !$flows.Missing) '三個工作流皆可核對'
$nodes.VAELoader.input.required.vae_name[0] = @('wan2.2_vae.safetensors')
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
