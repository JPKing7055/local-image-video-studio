#requires -Version 7.0
param([switch]$RealRecycle)
$ErrorActionPreference='Stop'
. "$PSScriptRoot\..\services.ps1"
. "$PSScriptRoot\..\api.ps1"

function Assert-Case($condition,$label) {
    if (!$condition) { throw "測試失敗：$label" }
    Write-Host "通過　$label"
}
function Assert-Blocked([scriptblock]$test,$label) {
    try { $null=& $test } catch { Write-Host "通過　$label"; return }
    throw "未阻止：$label"
}
function Assert-IdleQueue { if ($queued) { throw '生成中' } }
function New-TestWork($kind,$private,$source='') {
    $id=New-WorkId
    $ext=if($kind -eq 'videos'){'mp4'}elseif($kind -eq 'imports'){'jpg'}else{'png'}
    $item=@{id=$id;kind=$kind;private=$private;source=$source;ext=$ext;created=123}
    $meta=Get-WorkPath $works $private $id history json
    $file=Get-WorkPath $works $private $id $kind $ext
    $poster=Get-WorkPath $works $private $id thumbs png
    Write-Verified $meta ([Text.Encoding]::UTF8.GetBytes(($item|ConvertTo-Json)))
    Write-Verified $file ([byte[]](1,2,3))
    if($kind -eq 'videos'){Write-Verified $poster ([byte[]](4,5))}
    return @{id=$id;meta=$meta;file=$file;poster=$poster}
}
function Preview($ids,$mode='history',$show=$false) {
    Invoke-Api '/api/remove-preview' @{ids=@($ids);mode=$mode;show=$show} $null
}
function Confirm-Test($plan,$show=$false) {
    Invoke-Api '/api/remove-confirm' @{token=$plan.token;show=$show} $null
}

$tmp=[IO.Directory]::CreateTempSubdirectory('studio-removal-')
try {
    $works=Initialize-Works (Join-Path $tmp.FullName 'works')
    $bin=[IO.Directory]::CreateDirectory((Join-Path $tmp.FullName 'test-bin')).FullName
    Add-Type -Path "$PSScriptRoot\..\RecycleOnly.cs"
    $sink=[Studio.RecycleOnly]::new()
    Assert-Case ($sink.PreDeleteItem(0,0) -lt 0 -and $sink.PreDeleteItem(128,0) -eq 0) 'Windows 未提供回收旗標時中止'
    if (!$RealRecycle) {
        function Send-ToRecycleBin($path) {
            if ($path -eq $failPath) { throw '無法回收' }
            [IO.File]::Move($path,(Join-Path $bin ([guid]::NewGuid().ToString())))
        }
    }
    $picture=New-TestWork images $false
    $video=New-TestWork videos $false $picture.id
    $hidden=New-TestWork videos $true $picture.id
    $import=New-TestWork imports $true
    $untracked=Get-WorkPath $works $false (New-WorkId) images png
    Write-Verified $untracked ([byte[]](7,8))
    Assert-Blocked {Preview $hidden.id files} '隱藏私人作品時拒絕指定私人識別碼'
    Assert-Blocked {Preview @($picture.id,$hidden.id) files} '混入私人作品整批拒絕'
    Assert-Blocked {Preview @($picture.id,$picture.id)} '拒絕重複識別碼'
    Assert-Blocked {Preview ([IO.Path]::GetFileNameWithoutExtension($untracked)) files} '沒有歷史的檔案不受理'
    Assert-Blocked {Preview '../other'} '拒絕自訂路徑'
    Assert-Blocked {Preview $video.id other} '拒絕未知模式'
    Assert-Blocked {Confirm-Test @{token='invalid'}} '沒有確認權杖不可執行'
    $queued=$true
    Assert-Blocked {Preview $picture.id} 'ComfyUI 有任務時不得開始移除'
    $queued=$false
    $plan=Preview $picture.id
    Assert-Case ($plan.affected -eq 2 -and $plan.movies.Count -eq 1 -and $plan.movies[0].id -eq $video.id -and
        ($plan|ConvertTo-Json) -notmatch $hidden.id) '兩種可見性均檢查起始圖依賴，隱藏影片不回傳資料'
    $script:worker=$true
    try { Assert-Blocked {Confirm-Test $plan} '確認前開始生成時拒絕移除' }
    finally { $script:worker=$null }
    $plan=Preview $hidden.id files $true
    Assert-Blocked {Confirm-Test $plan $false} '隱藏私人作品後不能沿用原確認'
    $null=Invoke-Api '/api/history' @{show=$false} $null
    Assert-Blocked {Confirm-Test $plan $true} '切換清單後即使重送原本的顯示狀態也不能確認'
    $plan=Preview $video.id files
    [IO.File]::AppendAllText($video.file,'changed')
    Assert-Blocked {Confirm-Test $plan} '檔案變更時先停止'
    Assert-Case ((Test-Path $video.meta) -and (Test-Path $video.poster)) '核對失敗時未開始搬移'
    $plan=Preview @($picture.id,$video.id)
    Assert-Case ($plan.count -eq 2 -and $plan.affected -eq 1 -and (Test-Path $picture.meta)) '預覽不移動，排除一併移除的影片'
    $result=Confirm-Test $plan
    Assert-Case ($result.count -eq 2 -and !(Test-Path $picture.meta) -and !(Test-Path $video.meta) -and
        !(Test-Path $video.poster) -and (Test-Path $picture.file) -and (Test-Path $video.file)) '只回收歷史及縮圖，保留圖片與影片'
    Assert-Blocked {Confirm-Test $plan} '不能重複使用確認權杖'
    $plan=Preview @($hidden.id,$import.id) files $true
    $result=Confirm-Test $plan $true
    Assert-Case ($result.count -eq 2 -and !(Test-Path $hidden.meta) -and !(Test-Path $hidden.poster) -and
        !(Test-Path $hidden.file) -and !(Test-Path $import.meta) -and !(Test-Path $import.file) -and
        (Test-Path $untracked)) '連同檔案回收，其他檔案保留'
    if (!$RealRecycle) {
        $one=New-TestWork images $false
        $two=New-TestWork images $false
        $failPath=$one.meta
        $plan=Preview @($one.id,$two.id) files
        Assert-Blocked {Confirm-Test $plan} '回收失敗時停止'
        Assert-Case ((Test-Path $one.meta) -and !(Test-Path $one.file) -and (Test-Path $two.meta) -and
            (Test-Path $two.file)) '保留尚未完成的紀錄且不處理後續作品'
    }
} finally { $tmp.Delete($true) }
