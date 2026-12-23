#requires -Version 7.0
param([Parameter(Mandatory)][string]$Python)
$ErrorActionPreference='Stop'
. "$PSScriptRoot\..\services.ps1"
. "$PSScriptRoot\..\api.ps1"

function Assert-Thumb($ok,$label) {
    if (!$ok) { throw "測試失敗：$label" }
    Write-Host "通過　$label"
}

$temp=[IO.Directory]::CreateTempSubdirectory('studio-thumbs-')
try {
    $works=Initialize-Works (Join-Path $temp.FullName 'works')
    $config=@{comfy=@{dir=Split-Path $Python;exe=Split-Path $Python -Leaf}}
    $source=Join-Path $temp.FullName 'fixture.mp4'
    # 第一格與其餘影格顏色不同，方便比對重建結果。
    @'
import av, sys
from PIL import Image
with av.open(sys.argv[1], "w") as video:
    stream = video.add_stream("libx264", rate=16)
    stream.width, stream.height = 320, 160
    stream.pix_fmt = "yuv420p"
    for color in ("red", "green", "blue"):
        frame = av.VideoFrame.from_image(Image.new("RGB", (320, 160), color))
        video.mux(stream.encode(frame))
    video.mux(stream.encode())
'@ | & $Python -B -s - $source
    if ($LASTEXITCODE) { throw '無法建立測試影片。' }

    foreach ($private in $false,$true) {
        $zone=if ($private) {'private'} else {'general'}
        $id=New-WorkId
        $item=@{id=$id;private=$private;kind='videos';ext='mp4';width=320;height=160;settings=@{frames=3}}
        Save-Video $works $item $source $Python
        $poster="$works\$zone\history\thumbs\$id.png"
        $video=Get-WorkPath $works $private $id videos mp4
        $old=Get-WorkPath $works $private $id videos png
        $hash=(Get-FileHash $poster).Hash
        $mp4Hash=(Get-FileHash $video).Hash
        Assert-Thumb (@(Get-ChildItem "$works\$zone\videos" -File -Recurse).Count -eq 1 -and (Test-Path $video)) "$zone 新影片目錄只存 MP4"
        [IO.File]::Move($poster,$old)
        Move-VideoThumbnails $works
        Move-VideoThumbnails $works
        Assert-Thumb (!(Test-Path $old) -and (Get-FileHash $poster).Hash -eq $hash) "$zone 搬移後可重複啟動"
        Write-Verified $old ([byte[]](1,2,3))
        Move-VideoThumbnails $works
        Assert-Thumb ((Get-Item $old).Length -eq 3 -and (Get-FileHash $poster).Hash -eq $hash) "$zone 同名衝突保留兩份"
        [IO.File]::Delete($poster)
        $response=@{}
        $bytes=Invoke-Api '/api/thumb' @{id=$id} $response
        Test-PictureBytes $bytes png
        Assert-Thumb ($response.ContentType -eq 'image/png' -and (Get-FileHash $poster).Hash -eq $hash -and
            (Get-FileHash $video).Hash -eq $mp4Hash) "$zone 從影片第一格重建並直接回傳，影片不變"
        $cached=Get-Thumbnail $works $item 'missing.exe'
        Assert-Thumb ([Convert]::ToBase64String($cached) -eq [Convert]::ToBase64String($bytes)) "$zone 已有縮圖不再解碼"
    }
    foreach ($case in '缺影片','缺歷史','跨區歷史','紀錄不符','歷史損壞') {
        $id='20250101-010101-'+[guid]::NewGuid().ToString('N').Substring(0,12)
        $old=Get-WorkPath $works $false $id videos png
        Write-Verified $old $bytes
        if ($case -ne '缺影片') { [IO.File]::Copy($source,(Get-WorkPath $works $false $id videos mp4)) }
        if ($case -ne '缺歷史') {
            $hidden=$case -eq '跨區歷史'
            $record=@{id=$id;private=$hidden;kind='videos';ext='mp4'}
            if ($case -eq '紀錄不符') { $record.id=New-WorkId }
            $json=if ($case -eq '歷史損壞') {'{'} else {$record|ConvertTo-Json}
            Write-Verified (Get-WorkPath $works $hidden $id history json) ([Text.Encoding]::UTF8.GetBytes($json))
        }
        Move-VideoThumbnails $works
        Assert-Thumb ((Get-FileHash $old).Hash -eq $hash -and !(Test-Path "$works\general\history\thumbs\$id.png")) "$case 時不動原檔"
    }
} finally {
    $temp.Delete($true)
}
