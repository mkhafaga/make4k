# Make4K - AI upscale an image to 4K (longest side 3840px) with Real-ESRGAN.
# Usage: Make4K.ps1 <image> [<image> ...]   (also called from the Explorer right-click menu)
param([Parameter(ValueFromRemainingArguments = $true)][string[]]$Paths)

$ErrorActionPreference = 'Stop'
$Target   = 3840
$Root     = Split-Path -Parent $MyInvocation.MyCommand.Path
$Engine   = Join-Path $Root 'engine\realesrgan-ncnn-vulkan.exe'
$Model    = 'realesrgan-x4plus'
$LogFile  = Join-Path $Root 'Make4K.log'

Add-Type -AssemblyName PresentationCore, WindowsBase, System.Drawing

function Write-Log($msg) {
    Write-Host $msg
    Add-Content -Path $LogFile -Value ("{0:yyyy-MM-dd HH:mm:ss}  {1}" -f (Get-Date), $msg)
}

# Decode any format Windows can read (jpg, png, bmp, tif, gif, webp, heic...), apply the
# camera rotation tag, and save as PNG so the AI engine gets an upright, lossless input.
function Convert-ToUprightPng($src, $dst) {
    $fs = [IO.File]::OpenRead($src)
    try {
        $dec = [Windows.Media.Imaging.BitmapDecoder]::Create($fs,
            [Windows.Media.Imaging.BitmapCreateOptions]::PreservePixelFormat,
            [Windows.Media.Imaging.BitmapCacheOption]::OnLoad)
        $frame = $dec.Frames[0]
        $orient = 1
        try { $o = $frame.Metadata.GetQuery('/app1/ifd/{ushort=274}'); if ($o) { $orient = [int]$o } } catch {}
        [Windows.Media.Imaging.BitmapSource]$bmp = $frame
        $angle = switch ($orient) { 3 { 180 } 6 { 90 } 8 { 270 } default { 0 } }
        if ($angle) {
            $bmp = New-Object Windows.Media.Imaging.TransformedBitmap($bmp, (New-Object Windows.Media.RotateTransform($angle)))
        }
        $enc = New-Object Windows.Media.Imaging.PngBitmapEncoder
        $enc.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bmp))
        $out = [IO.File]::Create($dst)
        try { $enc.Save($out) } finally { $out.Dispose() }
        return @{ W = $bmp.PixelWidth; H = $bmp.PixelHeight }
    } finally { $fs.Dispose() }
}

function Invoke-AI($in, $out) {
    $err = & $Engine -i $in -o $out -n $Model -s 4 -f png 2>&1
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $out)) { throw "AI engine failed: $($err | Out-String)" }
}

# High-quality final resize so the longest side is exactly $Target.
function Save-Resized($src, $dst, $isJpeg) {
    $img = [Drawing.Image]::FromFile($src)
    try {
        $scale = $Target / [Math]::Max($img.Width, $img.Height)
        $w = [int][Math]::Round($img.Width * $scale); $h = [int][Math]::Round($img.Height * $scale)
        $bmp = New-Object Drawing.Bitmap($w, $h, [Drawing.Imaging.PixelFormat]::Format32bppArgb)
        $g = [Drawing.Graphics]::FromImage($bmp)
        $g.InterpolationMode = 'HighQualityBicubic'; $g.SmoothingMode = 'HighQuality'
        $g.PixelOffsetMode = 'HighQuality'; $g.CompositingQuality = 'HighQuality'
        $attr = New-Object Drawing.Imaging.ImageAttributes
        $attr.SetWrapMode([Drawing.Drawing2D.WrapMode]::TileFlipXY)   # no dark edge halo
        $g.DrawImage($img, (New-Object Drawing.Rectangle(0, 0, $w, $h)), 0, 0, $img.Width, $img.Height, 'Pixel', $attr)
        $g.Dispose()
        if ($isJpeg) {
            $codec = [Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() | Where-Object MimeType -eq 'image/jpeg'
            $p = New-Object Drawing.Imaging.EncoderParameters(1)
            $p.Param[0] = New-Object Drawing.Imaging.EncoderParameter([Drawing.Imaging.Encoder]::Quality, [long]95)
            $flat = New-Object Drawing.Bitmap($w, $h, [Drawing.Imaging.PixelFormat]::Format24bppRgb)
            $g2 = [Drawing.Graphics]::FromImage($flat); $g2.Clear([Drawing.Color]::White); $g2.DrawImage($bmp, 0, 0, $w, $h); $g2.Dispose()
            $flat.Save($dst, $codec, $p); $flat.Dispose()
        } else {
            $bmp.Save($dst, [Drawing.Imaging.ImageFormat]::Png)
        }
        $bmp.Dispose()
        return "${w}x${h}"
    } finally { $img.Dispose() }
}

function Get-FreeName($dir, $base, $ext) {
    $p = Join-Path $dir "$base`_4K$ext"; $i = 2
    while (Test-Path -LiteralPath $p) { $p = Join-Path $dir "$base`_4K ($i)$ext"; $i++ }
    return $p
}

# Explorer starts one copy per selected file; this lock makes them take turns on the GPU.
$mutex = New-Object Threading.Mutex($false, 'Global\Make4K_GPU')
$failed = $false
try {
    [void]$mutex.WaitOne()
    foreach ($path in $Paths) {
        $tmp = Join-Path $env:TEMP ("Make4K_" + [guid]::NewGuid())
        New-Item -ItemType Directory -Path $tmp | Out-Null
        try {
            $file = Get-Item -LiteralPath $path
            $isJpeg = $file.Extension -match '^\.(jpe?g|jfif|heic|heif|webp)$'
            $outPath = Get-FreeName $file.DirectoryName $file.BaseName ($(if ($isJpeg) { '.jpg' } else { '.png' }))
            Write-Host "Make 4K: $($file.Name)"

            $cur = Join-Path $tmp 'in.png'
            $size = Convert-ToUprightPng $file.FullName $cur
            $long = [Math]::Max($size.W, $size.H)
            $passes = 0
            while ($long -lt $Target -and $passes -lt 2) {
                $passes++
                Write-Host "  AI pass $passes (4x) on the GPU..."
                $next = Join-Path $tmp "pass$passes.png"
                Invoke-AI $cur $next
                $cur = $next; $long *= 4
            }
            $final = Save-Resized $cur $outPath $isJpeg
            $how = if ($passes) { "$passes AI pass$(if ($passes -gt 1) {'es'})" } else { 'already 4K, resize only' }
            Write-Log ("{0}: {1}x{2} -> {3} ({4}) -> {5}" -f $file.Name, $size.W, $size.H, $final, $how, (Split-Path $outPath -Leaf))
        } catch {
            $failed = $true
            Write-Log "FAILED $path : $($_.Exception.Message)"
        } finally {
            Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
} finally {
    $mutex.ReleaseMutex(); $mutex.Dispose()
}
if ($failed) { Write-Host "`nSomething went wrong (details in $LogFile)."; Read-Host 'Press Enter to close' }
