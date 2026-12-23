# 兩階段確認。瀏覽器只提供作品識別碼，實際路徑由歷史紀錄推導。
$script:pendingRemoval=$null

function Assert-RemovalIdle {
    Update-Worker
    if ($script:worker) { throw '生成任務進行中，請等任務完成再移除作品。' }
    Assert-IdleQueue
}

function Get-RemovalFile($path) {
    $file=Get-Item -LiteralPath $path -Force -ErrorAction Stop
    if ($file.PSIsContainer -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw '作品路徑異常，已停止移除。'
    }
    [ordered]@{path=$path;size=$file.Length;written=$file.LastWriteTimeUtc.Ticks;created=$file.CreationTimeUtc.Ticks}
}

function Get-RemovalPlan($root,$request) {
    if ($request.ids -isnot [array] -or !$request.ids.Count -or $request.show -isnot [bool] -or
        $request.mode -isnot [string] -or $request.mode -cnotin 'history','files' -or
        ($request.Keys | Where-Object { $_ -cnotin 'ids','show','mode' })) {
        throw '請重新選擇作品及移除方式。'
    }
    $selected=@{}
    $zones=@($false)
    if ($request.show) { $zones+=$true }
    $entries=foreach ($id in $request.ids) {
        if ($id -isnot [string] -or $selected.ContainsKey($id)) { throw '作品選取無效。' }
        $item=Read-Work $root $id $zones
        if ($item.private -isnot [bool] -or ($item.private -and !$request.show) -or
            $item.id -isnot [string] -or $item.kind -isnot [string] -or $item.ext -isnot [string] -or
            ($item.kind -eq 'images' -and $item.ext -ne 'png')) { throw '歷史紀錄異常，已停止移除。' }
        $selected[$id]=$item
        $paths=@()
        if ($item.kind -eq 'videos') {
            $paths+=Get-WorkPath $root $item.private $id thumbs png
        }
        if ($request.mode -eq 'files') {
            $paths+=Get-WorkPath $root $item.private $id $item.kind $item.ext
        }
        # 最後才移除索引，中途失敗時仍可在歷史中找到作品。
        $meta=Get-WorkPath $root $item.private $id history json
        $paths+=$meta
        $files=foreach ($path in $paths) {
            if ($path -ne $meta -and !(Test-Path -LiteralPath $path -ErrorAction Stop)) { continue }
            Get-RemovalFile $path
        }
        [ordered]@{id=$id;files=@($files)}
    }

    # 一般圖片也可能是私人影片的起始圖，隱藏時只回傳影響件數。
    $affected=foreach ($movie in Get-WorkList $root $true) {
        if ($movie.kind -eq 'videos' -and $movie.source -is [string] -and
            $selected.ContainsKey($movie.source) -and !$selected.ContainsKey($movie.id)) {
            [ordered]@{id=$movie.id;private=$movie.private;created=$movie.created}
        }
    }
    [ordered]@{entries=@($entries);affected=@($affected | Sort-Object {$_['id']})}
}

function Request-Removal($root,$body) {
    Assert-RemovalIdle
    $plan=Get-RemovalPlan $root $body
    $token=[guid]::NewGuid().ToString('N')
    $script:pendingRemoval=@{
        token=$token;request=$body;expires=[datetime]::UtcNow.AddMinutes(5)
        snapshot=($plan | ConvertTo-Json -Compress -Depth 8)
    }
    $visible=@($plan.affected | Where-Object { $body.show -or !$_.private })
    return @{token=$token;count=$plan.entries.Count;affected=$plan.affected.Count;movies=$visible}
}

function Send-ToRecycleBin($path) {
    if (!('Studio.RecycleOnly' -as [type])) { Add-Type -Path "$PSScriptRoot\RecycleOnly.cs" -ErrorAction Stop }
    [Studio.RecycleOnly]::Send($path)
}

function Confirm-Removal($root,$body) {
    $pending=$script:pendingRemoval
    if (!$pending -or $body.token -isnot [string] -or $body.token -cne $pending.token -or
        ($body.Keys | Where-Object { $_ -cnotin 'token','show' }) -or
        $body.show -isnot [bool] -or $body.show -ne $pending.request.show -or
        [datetime]::UtcNow -gt $pending.expires) { throw '確認已失效，請重新選取並確認。' }
    $script:pendingRemoval=$null
    Assert-RemovalIdle
    $plan=Get-RemovalPlan $root $pending.request
    if (($plan | ConvertTo-Json -Compress -Depth 8) -cne $pending.snapshot) {
        throw '作品或起始圖關聯已變更，請重新確認。'
    }
    $done=0
    $moved=0
    foreach ($entry in $plan.entries) {
        foreach ($file in $entry.files) {
            try {
                $now=Get-RemovalFile $file.path
                if ($file.size -ne $now.size -or $file.written -ne $now.written -or $file.created -ne $now.created) {
                    throw '檔案已變更。'
                }
                Send-ToRecycleBin $file.path
                $moved++
            } catch {
                throw "無法確認檔案已移入 Windows 資源回收筒，已停止。已完成 $done 件作品，共確認回收 $moved 個檔案。請檢查回收筒及檔案權限。"
            }
        }
        $done++
    }
    return @{count=$done}
}
