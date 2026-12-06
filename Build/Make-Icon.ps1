# -*- coding: utf-8 -*-
[CmdletBinding()]
param(
    [string]$OutputPath = ''
)

$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.Drawing

if (-not $OutputPath) { $OutputPath = Join-Path $PSScriptRoot 'App.ico' }

function New-BadgeBitmap([int]$Size) {
    $bmp = New-Object System.Drawing.Bitmap($Size, $Size, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
    $g.Clear([System.Drawing.Color]::Transparent)

    $pad = [math]::Max(1, [int]($Size * 0.08))
    $w = $Size - 2 * $pad
    $rect = New-Object System.Drawing.Rectangle($pad, $pad, $w, $w)
    $radius = [int]($Size * 0.22)

    # rounded rectangle path
    $path = New-Object System.Drawing.Drawing2D.GraphicsPath
    $d = $radius * 2
    $path.AddArc($rect.X, $rect.Y, $d, $d, 180, 90)
    $path.AddArc($rect.Right - $d, $rect.Y, $d, $d, 270, 90)
    $path.AddArc($rect.Right - $d, $rect.Bottom - $d, $d, $d, 0, 90)
    $path.AddArc($rect.X, $rect.Bottom - $d, $d, $d, 90, 90)
    $path.CloseFigure()

    $brush = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
        $rect,
        [System.Drawing.Color]::FromArgb(255, 31, 95, 191),
        [System.Drawing.Color]::FromArgb(255, 58, 141, 255),
        [System.Drawing.Drawing2D.LinearGradientMode]::Vertical)
    $g.FillPath($brush, $path)

    # subtle inner highlight
    $hl = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
        (New-Object System.Drawing.Rectangle($rect.X, $rect.Y, $rect.Width, [int]($rect.Height / 2))),
        [System.Drawing.Color]::FromArgb(70, 255, 255, 255),
        [System.Drawing.Color]::FromArgb(0, 255, 255, 255),
        [System.Drawing.Drawing2D.LinearGradientMode]::Vertical)
    $g.FillPath($hl, $path)

    # letter "W" (and a small "L" feel) — keep single glyph for clarity at small sizes
    $fontSize = [int]($Size * 0.62)
    $font = New-Object System.Drawing.Font('Segoe UI', $fontSize, [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel)
    $sf = New-Object System.Drawing.StringFormat
    $sf.Alignment = [System.Drawing.StringAlignment]::Center
    $sf.LineAlignment = [System.Drawing.StringAlignment]::Center
    $textBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::White)
    $g.DrawString('W', $font, $textBrush, (New-Object System.Drawing.RectangleF(0, 0, $Size, $Size)), $sf)

    $textBrush.Dispose(); $font.Dispose(); $sf.Dispose(); $hl.Dispose(); $brush.Dispose(); $path.Dispose(); $g.Dispose()
    return $bmp
}

$sizes = @(16, 32, 48, 256)
$images = @()
foreach ($s in $sizes) {
    $bmp = New-BadgeBitmap $s
    $ms = New-Object System.IO.MemoryStream
    $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
    $images += ,@{ Size = $s; Bytes = $ms.ToArray() }
    $ms.Dispose()
}

# Write ICO container manually (PNG-compressed entries, Vista+).
$fs = [System.IO.File]::Create($OutputPath)
$bw = New-Object System.IO.BinaryWriter($fs)

# ICONDIR header
$bw.Write([uint16]0)        # reserved
$bw.Write([uint16]1)        # type: icon
$bw.Write([uint16]$images.Count)

# compute offsets
$offset = 6 + 16 * $images.Count
$entries = @()
foreach ($img in $images) {
    $entries += @{ Img = $img; Offset = $offset }
    $offset += $img.Bytes.Length
}

foreach ($e in $entries) {
    $img = $e.Img
    $w = if ($img.Size -ge 256) { 0 } else { $img.Size }
    $h = $w
    $bw.Write([byte]$w)
    $bw.Write([byte]$h)
    $bw.Write([byte]0)          # color count
    $bw.Write([byte]0)          # reserved
    $bw.Write([uint16]1)        # planes
    $bw.Write([uint16]32)       # bit count
    $bw.Write([uint32]$img.Bytes.Length)
    $bw.Write([uint32]$e.Offset)
}

foreach ($e in $entries) {
    $bw.Write($e.Img.Bytes)
}

$bw.Flush()
$bw.Dispose()
$fs.Dispose()

Write-Host ('RESULT: OK  {0}  ({1:N0} bytes)' -f $OutputPath, (Get-Item -LiteralPath $OutputPath).Length)
foreach ($img in $images) { Write-Host ('  {0}x{0}  {1:N0} bytes' -f $img.Size, $img.Bytes.Length) }
