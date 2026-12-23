#requires -Version 7.0
param([int]$StudioId, [long]$Started)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\services.ps1"
try {
    $studio = [Diagnostics.Process]::GetProcessById($StudioId)
    if ($studio.StartTime.ToFileTimeUtc() -eq $Started) { $studio.WaitForExit() }
} catch [ArgumentException] { }

# 在服務啟動途中關窗時，等它開始監聽再判斷是否閒置。
# 只重試尚未監聽的程序，已判定忙碌的服務留給下次啟動。
$limit = [datetime]::UtcNow.AddSeconds(300)
$pending = @($endpoints.Keys)
do {
    # 若另一個工作室已啟動，清理責任由新視窗接手。
    try { $lock = Open-SessionLock } catch [IO.IOException] { return }
    try {
        if (!$lock.Length) { return }
        $config = Get-Content -Raw "$PSScriptRoot\config.local.json" | ConvertFrom-Json
        $ready = @{}
        $pending = @(foreach ($name in $pending) {
            $process = Find-ServiceOwner $name $config
            if (!$process) { continue }
            if (Test-ListeningPort ([uri]$endpoints[$name]).Port) {
                $ready[$name] = $process
            } else { $name }
        })
        Stop-OwnedServices $ready $config
    } finally { $lock.Dispose() }
    if (!$pending.Count) { return }
    Start-Sleep -Seconds 1
} while ([datetime]::UtcNow -lt $limit)
