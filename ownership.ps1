$stateDir = Join-Path $PSScriptRoot '.studio'

function Open-SessionLock {
    $null = [IO.Directory]::CreateDirectory($stateDir)
    [IO.File]::Open("$stateDir\session.lock",'OpenOrCreate','ReadWrite','None')
}

function Get-ServiceExe($name, $config) {
    if ($name -eq 'ComfyUI') { return [IO.Path]::GetFullPath((Join-Path $config.comfy.dir $config.comfy.exe)) }
    return [IO.Path]::GetFullPath($config.ollama.exe)
}

function Save-ServiceOwner($name, $process, $exe) {
    $record = @{
        id = $process.Id
        path = [IO.Path]::GetFullPath($exe)
        started = $process.StartTime.ToFileTimeUtc().ToString()
    }
    $file = "$stateDir\$name.json"
    [IO.File]::WriteAllText("$file.tmp", ($record | ConvertTo-Json))
    [IO.File]::Move("$file.tmp", $file, $true)
}

function Find-ServiceOwner($name, $config) {
    try {
        $record = [IO.File]::ReadAllText("$stateDir\$name.json") | ConvertFrom-Json
        if ($record.path -ne (Get-ServiceExe $name $config)) { return }
        $process = [Diagnostics.Process]::GetProcessById($record.id)
        # 保持程序控制代碼，避免核對後編號被重用。
        $null = $process.Handle
        if ($process.Id -eq $record.id -and $process.MainModule.FileName -eq $record.path -and
            $process.StartTime.ToFileTimeUtc().ToString() -ceq $record.started -and !$process.HasExited) {
            return $process
        }
    } catch { return }
}

function Restore-Services($config, $owned) {
    foreach ($name in $endpoints.Keys) {
        $process = Find-ServiceOwner $name $config
        if ($process) { $owned[$name] = $process }
    }
}

function Test-ServiceIdle($name) {
    if ($name -eq 'ComfyUI') {
        $state = Read-LocalApi "$($endpoints.ComfyUI)/queue"
        return ($state.queue_running -is [array] -and !$state.queue_running.Count -and
                $state.queue_pending -is [array] -and !$state.queue_pending.Count)
    }
    $state = Read-LocalApi "$($endpoints.Ollama)/api/ps"
    return ($state.models -is [array] -and !$state.models.Count)
}

function Stop-OwnedServices($owned, $config) {
    foreach ($name in $owned.Keys) {
        try {
            $process = Find-ServiceOwner $name $config
            if (!$process -or $owned[$name].HasExited -or $process.Id -ne $owned[$name].Id) { continue }
            $port = ([uri]$endpoints[$name]).Port
            $listener = Get-NetTCPConnection -State Listen -LocalPort $port -LocalAddress 127.0.0.1 -ErrorAction Stop
            if ($listener.OwningProcess -ne $process.Id -or !(Test-ServiceIdle $name)) {
                Write-Host "$name 可能仍有任務或模型，已保留程式。"
                continue
            }
            $process.Kill()
            if ($process.WaitForExit(5000)) { [IO.File]::Delete("$stateDir\$name.json") }
        } catch { Write-Host "無法確認 $name 閒置，已保留程式。" }
    }
}

function Start-ExitWatcher {
    $info = [Diagnostics.ProcessStartInfo]::new("$PSHOME\pwsh.exe")
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    foreach ($arg in @('-NoProfile','-ExecutionPolicy','Bypass','-File',"$PSScriptRoot\watch-exit.ps1",
                       $PID, [Diagnostics.Process]::GetCurrentProcess().StartTime.ToFileTimeUtc())) {
        $info.ArgumentList.Add([string]$arg)
    }
    $null = [Diagnostics.Process]::Start($info)
}
