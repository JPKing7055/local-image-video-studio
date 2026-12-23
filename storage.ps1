# 作品識別碼只由伺服器產生；不採用瀏覽器或歷史檔提供的路徑。
function New-WorkId {
    (Get-Date -Format 'yyyyMMdd-HHmmss-') + [guid]::NewGuid().ToString('N').Substring(0,12)
}

function Get-WorkPath($root, $hidden, $id, $kind, $ext) {
    if ($id -isnot [string] -or $id -cnotmatch '\A[0-9]{8}-[0-9]{6}-[a-f0-9]{12}\z' -or
        $kind -notin 'history','images','imports','videos','thumbs' -or $ext -notin 'png','jpg','json','mp4') {
        throw '作品識別碼或格式不正確。'
    }
    $zone = if ($hidden) { 'private' } else { 'general' }
    $parts = @($zone, $kind)
    if ($kind -eq 'thumbs') { $parts = @($zone,'history','thumbs') }
    elseif ($kind -ne 'history') { $parts += $id.Substring(0,4)+'-'+$id.Substring(4,2) }
    $parts += "$id.$ext"
    foreach ($part in $parts) {
        $root = Join-Path $root $part
        if ((Test-Path -LiteralPath $root) -and
            ([IO.File]::GetAttributes($root) -band [IO.FileAttributes]::ReparsePoint)) {
            throw '作品路徑不可使用連結。'
        }
    }
    return $root
}

function Read-Work($root, $id, $zones=@($false,$true)) {
    foreach ($hidden in $zones) {
        $path = Get-WorkPath $root $hidden $id history json
        if ([IO.File]::Exists($path)) {
            $item = [IO.File]::ReadAllText($path) | ConvertFrom-Json -AsHashtable
            if ($item.id -cne $id -or $item.private -ne $hidden -or
                !(($item.kind -in 'images','imports' -and $item.ext -in 'png','jpg') -or
                  ($item.kind -eq 'videos' -and $item.ext -eq 'mp4'))) { throw '歷史紀錄格式異常。' }
            return $item
        }
    }
    throw '找不到這件作品。'
}

function Get-WorkList($root, $includePrivate) {
    foreach ($hidden in $false,$true) {
        if ($hidden -and !$includePrivate) { continue }
        $dir = Split-Path (Get-WorkPath $root $hidden (New-WorkId) history json)
        if (![IO.Directory]::Exists($dir)) { continue }
        foreach ($file in [IO.Directory]::EnumerateFiles($dir,'*.json')) {
            try {
                $item = Read-Work $root ([IO.Path]::GetFileNameWithoutExtension($file))
                if ($item.private -eq $hidden) { $item }
            } catch { continue }
        }
    }
}

function Read-Picture($root, $item) {
    $path = Get-WorkPath $root $item.private $item.id $item.kind $item.ext
    return ,([IO.File]::ReadAllBytes($path))
}

function Move-VideoThumbnails($root) {
    $options = [IO.EnumerationOptions]::new()
    $options.RecurseSubdirectories = $true
    $options.MaxRecursionDepth = 1
    $options.AttributesToSkip = [IO.FileAttributes]::ReparsePoint
    foreach ($hidden in $false,$true) {
        $zone = if ($hidden) { 'private' } else { 'general' }
        $dir = Join-Path $root "$zone\videos"
        foreach ($file in [IO.Directory]::EnumerateFiles($dir,'*.png',$options)) {
            try {
                $id = [IO.Path]::GetFileNameWithoutExtension($file)
                if ($file -ne (Get-WorkPath $root $hidden $id videos png)) { continue }
                $target = Get-WorkPath $root $hidden $id thumbs png
                if ([IO.File]::Exists($target) -or ![IO.File]::Exists((Get-WorkPath $root $hidden $id videos mp4))) { continue }
                $item = Read-Work $root $id $hidden
                if ($item.kind -ne 'videos' -or $item.private -isnot [bool]) { continue }
                # 同區移動，目的檔若已存在，Move 會失敗並保留來源。
                [IO.File]::Move($file,$target)
            } catch {
                # 無法確認歸屬或檔案被鎖住時留在原位，不影響其他作品。
                continue
            }
        }
    }
}

function Get-Thumbnail($root,$item,$python) {
    if ($item.kind -eq 'videos') {
        $poster = Get-WorkPath $root $item.private $item.id thumbs png
        if (![IO.File]::Exists($poster)) {
            $video = Get-WorkPath $root $item.private $item.id videos mp4
            $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($poster))
            $temp = "$poster.$([guid]::NewGuid()).tmp"
            try {
                & $python -B -s "$PSScriptRoot\video.py" --thumbnail $video $temp 2>$null
                if ($LASTEXITCODE) { throw '無法解碼影片第一格。' }
                try { [IO.File]::Move($temp,$poster) }
                catch [IO.IOException] { if (![IO.File]::Exists($poster)) { throw } }
            } finally { [IO.File]::Delete($temp) }
        }
        return ,([IO.File]::ReadAllBytes($poster))
    }
    $stream=[IO.MemoryStream]::new((Read-Picture $root $item))
    $output=[IO.MemoryStream]::new()
    $original=$preview=$null
    try {
        $original=[Drawing.Image]::FromStream($stream)
        $scale=240.0/[Math]::Max($original.Width,$original.Height)
        $preview=[Drawing.Bitmap]::new($original,[Math]::Max(1,[int]($scale*$original.Width)),[Math]::Max(1,[int]($scale*$original.Height)))
        $preview.Save($output,[Drawing.Imaging.ImageFormat]::Png)
        return ,$output.ToArray()
    } finally {
        if ($preview) { $preview.Dispose() }
        if ($original) { $original.Dispose() }
        $stream.Dispose()
        $output.Dispose()
    }
}

function Test-PictureBytes([byte[]]$data, $ext) {
    $stream = [IO.MemoryStream]::new($data)
    $image = $null
    try {
        $image = [Drawing.Image]::FromStream($stream,$false,$true)
        $format = if ($ext -eq 'png') { [Drawing.Imaging.ImageFormat]::Png } else { [Drawing.Imaging.ImageFormat]::Jpeg }
        if ($image.RawFormat.Guid -ne $format.Guid -or [long]$image.Width*$image.Height -gt 32000000) { throw }
    } catch { throw '圖片損壞、格式不符或超過 3200 萬像素。' }
    finally { if ($image) { $image.Dispose() }; $stream.Dispose() }
}

function Remove-PngText([byte[]]$data) {
    if ($data.Length -lt 45 -or [BitConverter]::ToString($data,0,8) -ne '89-50-4E-47-0D-0A-1A-0A') { throw 'PNG 標頭錯誤。' }
    $output = [IO.MemoryStream]::new()
    try {
        $output.Write($data,0,8)
        for ($i=8; $i+12 -le $data.Length; $i+=$size) {
            $size = 12L + [Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt32($data,$i))
            if ($size -lt 12 -or $i+$size -gt $data.Length) { break }
            $type = [Text.Encoding]::ASCII.GetString($data,$i+4,4)
            # 原樣複製其他區塊（包括 IDAT 和 CRC），不重新編碼像素。
            if ($type -cnotin 'tEXt','iTXt','zTXt') { $output.Write($data,$i,$size) }
            if ($type -ceq 'IEND' -and $size -eq 12 -and $i+$size -eq $data.Length) {
                return ,$output.ToArray()
            }
        }
        throw 'PNG 區塊不完整。'
    } finally { $output.Dispose() }
}

function Write-Verified($path,[byte[]]$data) {
    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
    $temp = "$path.$([guid]::NewGuid()).tmp"
    try {
        [IO.File]::WriteAllBytes($temp,$data)
        $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($data))
        if ((Get-FileHash -LiteralPath $temp).Hash -ne $hash) { throw '存檔驗證失敗。' }
        [IO.File]::Move($temp,$path)
    } finally { [IO.File]::Delete($temp) }
}

function Save-Video($root,$item,$sourcePath,$python) {
    $path = Get-WorkPath $root $item.private $item.id videos mp4
    $poster = Get-WorkPath $root $item.private $item.id thumbs png
    $meta = Get-WorkPath $root $item.private $item.id history json
    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($poster))
    $temp = "$poster.$([guid]::NewGuid()).tmp"
    try {
        & $python -B -s "$PSScriptRoot\video.py" $sourcePath $temp "$temp.png" $item.width $item.height $item.settings.frames 2>$null
        if ($LASTEXITCODE) { throw '影片封裝或逐格驗證失敗，原檔保留在 ComfyUI。' }
        $item.created = [datetimeoffset]::Now.ToUnixTimeMilliseconds()
        [IO.File]::Move($temp,$path)
        try {
            [IO.File]::Move("$temp.png",$poster)
            try { Write-Verified $meta ([Text.Encoding]::UTF8.GetBytes(($item | ConvertTo-Json -Depth 10))) }
            catch { [IO.File]::Delete($poster); throw }
        } catch { [IO.File]::Delete($path); throw }
    } finally {
        [IO.File]::Delete($temp)
        [IO.File]::Delete("$temp.png")
    }
}

function Save-Work($root,$item,[byte[]]$data) {
    if ($item.kind -eq 'images') { $data = Remove-PngText $data }
    Test-PictureBytes $data $item.ext
    $item.created = [datetimeoffset]::Now.ToUnixTimeMilliseconds()
    $path = Get-WorkPath $root $item.private $item.id $item.kind $item.ext
    $meta = Get-WorkPath $root $item.private $item.id history json
    Write-Verified $path $data
    try { Write-Verified $meta ([Text.Encoding]::UTF8.GetBytes(($item | ConvertTo-Json -Depth 10))) }
    catch { [IO.File]::Delete($path); throw }
}
