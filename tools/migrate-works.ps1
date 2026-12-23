#requires -Version 7.0
# 僅在升級舊版目錄時執行，平時啟動不搬動檔案。
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\services.ps1"

function Move-LegacyWorks($path) {
    $root = Initialize-Works $path
    $general = Join-Path $root 'general'
    $directories = [Collections.Generic.List[string]]::new()
    $files = [Collections.Generic.List[object]]::new()
    foreach ($kind in 'images','imports','videos','history') {
        $source = Join-Path $root $kind
        if (!(Test-Path -LiteralPath $source)) { continue }
        $top = Get-Item -LiteralPath $source -Force
        if (!$top.PSIsContainer -or ($top.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "舊目錄格式異常，停止搬移：$source"
        }
        $directories.Add($top.FullName)
        foreach ($entry in Get-ChildItem -LiteralPath $source -Recurse -Force) {
            $relative = [IO.Path]::GetRelativePath($root,$entry.FullName)
            $target = Join-Path $general $relative
            if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "不可搬移連結：$relative" }
            if ($entry.PSIsContainer) {
                $directories.Add($entry.FullName)
                if ((Test-Path -LiteralPath $target) -and
                    (![IO.Directory]::Exists($target) -or ([IO.File]::GetAttributes($target) -band [IO.FileAttributes]::ReparsePoint))) {
                    throw "目的目錄異常，停止搬移：$relative"
                }
            } else {
                if (Test-Path -LiteralPath $target) { throw "已有同名檔案，停止搬移：$relative" }
                $files.Add(@{source=$entry.FullName;target=$target;hash=(Get-FileHash -LiteralPath $entry.FullName).Hash})
            }
        }
    }
    foreach ($file in $files) {
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($file.target))
        [IO.File]::Move($file.source,$file.target,$false)
        if ((Get-FileHash -LiteralPath $file.target).Hash -ne $file.hash) {
            throw "檔案驗證失敗，已停止清理，請檢查 $($file.target)"
        }
    }
    foreach ($dir in $directories | Sort-Object Length -Descending) {
        if ([IO.Directory]::GetFileSystemEntries($dir).Length -eq 0) {
            [IO.Directory]::Delete($dir,$false)
        }
    }
    Write-Host "已搬移並核對 $($files.Count) 個檔案。"
}

if ($MyInvocation.InvocationName -ne '.') {
    $config = Get-Content -Raw "$PSScriptRoot\..\config.local.json" | ConvertFrom-Json
    $lock = Open-SessionLock
    try { Move-LegacyWorks $config.worksDir } finally { $lock.Dispose() }
}
