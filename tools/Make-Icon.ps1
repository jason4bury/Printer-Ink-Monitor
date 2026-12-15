<#
.SYNOPSIS
    Draws Printer Ink Monitor's icon: a white printer with a cyan, magenta and yellow ink drop, on a solid rounded tile in the app's colour.

.DESCRIPTION
    Writes assets\Printer-Ink-Monitor.ico (16, 20, 24, 32, 40, 48 and 64 pixels as bitmaps, each drawn at its own
    size so small ones stay sharp, and 256 pixels as PNG) and assets\Printer-Ink-Monitor.png (256 pixels, for the
    README and About box). The tile fills the whole square, so the taskbar icon is full size and solid. Run it
    again with -Colour when the app's colour changes ($script:AccentColour in src\Printer-Ink-Monitor.ps1).

.EXAMPLE
    .\tools\Make-Icon.ps1 -Colour '#2F5DBA'

.NOTES
    Copyright (c) 2026 Jason Rhodes - MIT licence (see LICENSE)
#>

#Requires -Version 5.1
[CmdletBinding()]
param(
    [ValidatePattern('^#[0-9A-Fa-f]{6}$')][string]$Colour = '#2F5DBA',
    [string]$OutDir = '',   # empty: the repo's assets folder
    [string]$Name = 'Printer-Ink-Monitor'
)

$ErrorActionPreference = 'Stop'
if (-not $OutDir) { $OutDir = Join-Path (Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)) 'assets' }
Add-Type -AssemblyName System.Drawing

function New-RoundRect([float]$X, [float]$Y, [float]$W, [float]$H, [float]$R) {
    $p = New-Object Drawing.Drawing2D.GraphicsPath
    $d = 2 * $R
    $p.AddArc($X, $Y, $d, $d, 180, 90); $p.AddArc($X + $W - $d, $Y, $d, $d, 270, 90)
    $p.AddArc($X + $W - $d, $Y + $H - $d, $d, $d, 0, 90); $p.AddArc($X, $Y + $H - $d, $d, $d, 90, 90); $p.CloseFigure()
    return $p
}

function New-IconImage([int]$Size) {
    $bmp = New-Object Drawing.Bitmap $Size, $Size, ([Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'; $g.InterpolationMode = 'HighQualityBicubic'; $g.PixelOffsetMode = 'HighQuality'
    $g.Clear([Drawing.Color]::Transparent)
    $base = [Drawing.ColorTranslator]::FromHtml($Colour)
    $top = [Drawing.Color]::FromArgb(255, [Math]::Min(255, $base.R + 26), [Math]::Min(255, $base.G + 26), [Math]::Min(255, $base.B + 26))
    # The tile: the whole square, rounded corners (less rounded when tiny, so the corners stay filled).
    $r = if ($Size -le 24) { $Size * 0.16 } else { $Size * 0.2 }
    $tile = New-RoundRect 0 0 $Size $Size $r
    $g.FillPath((New-Object Drawing.Drawing2D.LinearGradientBrush (New-Object Drawing.RectangleF 0, 0, $Size, $Size), $top, $base, 90.0), $tile)
    # A white printer with a sheet of paper coming out of the top, and an ink drop (cyan, magenta and yellow) on its lower right.
    $ink = [Drawing.Color]::FromArgb(255, [int]($base.R * 0.55), [int]($base.G * 0.55), [int]($base.B * 0.55))
    $small = $Size -lt 32
    $bx = $Size * 0.12; $bw = $Size * 0.62; $by = $Size * 0.36; $bh = $Size * 0.34
    # Paper behind the body, and the tray sheet in front.
    $paper = New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(255, 226, 232, 242))
    $g.FillRectangle($paper, [float]($bx + $bw * 0.2), [float]($Size * 0.14), [float]($bw * 0.6), [float]($by - $Size * 0.14 + 1))
    $body = New-RoundRect $bx $by $bw $bh ([float][Math]::Max(1.5, $Size * 0.06))
    $g.FillPath([Drawing.Brushes]::White, $body)
    $g.FillRectangle($paper, [float]($bx + $bw * 0.2), [float]($by + $bh * 0.62), [float]($bw * 0.6), [float]($Size * 0.2))
    if (-not $small) {
        $lp = New-Object Drawing.Pen $ink, ([float][Math]::Max(1.0, $Size * 0.022))
        $g.DrawLine($lp, [float]($bx + $bw * 0.2), [float]($by + $bh * 0.62), [float]($bx + $bw * 0.8), [float]($by + $bh * 0.62))
        foreach ($k in 0..1) { $ly = $Size * (0.2 + 0.07 * $k); $g.DrawLine($lp, [float]($bx + $bw * 0.3), [float]$ly, [float]($bx + $bw * $(if ($k) { 0.55 } else { 0.7 })), [float]$ly) }
        $g.FillEllipse((New-Object Drawing.SolidBrush $base), [float]($bx + $bw * 0.08), [float]($by + $bh * 0.22), [float]($Size * 0.05), [float]($Size * 0.05))
    }
    # The drop: a circle with a point on top, in three stripes.
    $dw = $Size * $(if ($small) { 0.42 } else { 0.36 }); $dx = $Size * 0.92 - $dw; $dy = $Size * 0.92 - $dw * 1.35
    $drop = New-Object Drawing.Drawing2D.GraphicsPath
    $drop.AddArc([float]$dx, [float]($dy + $dw * 0.35), [float]$dw, [float]$dw, -30, 240)
    $drop.AddLine([float]($dx + $dw * 0.067), [float]($dy + $dw * 0.6), [float]($dx + $dw / 2), [float]$dy)
    $drop.CloseFigure()
    $state = $g.Save(); $g.SetClip($drop)
    $cols = @([Drawing.Color]::FromArgb(255, 0, 174, 239), [Drawing.Color]::FromArgb(255, 236, 0, 140), [Drawing.Color]::FromArgb(255, 255, 222, 0))
    for ($k = 0; $k -lt 3; $k++) { $g.FillRectangle((New-Object Drawing.SolidBrush $cols[$k]), [float]($dx + $dw * $k / 3), [float]$dy, [float]($dw / 3 + 1), [float]($dw * 1.4)) }
    $g.Restore($state)
    $g.DrawPath((New-Object Drawing.Pen ([Drawing.Color]::White), ([float][Math]::Max(1.0, $Size * 0.03))), $drop)
    $g.Dispose()
    return $bmp
}

function Get-DibBytes([Drawing.Bitmap]$Bmp) {
    <# A 32-bit bitmap .ico entry (BITMAPINFOHEADER, bottom-up BGRA rows, then the AND mask). #>
    $s = $Bmp.Width
    $ms = New-Object IO.MemoryStream; $w = New-Object IO.BinaryWriter $ms
    $w.Write([uint32]40); $w.Write([int32]$s); $w.Write([int32]($s * 2)); $w.Write([uint16]1); $w.Write([uint16]32)
    $w.Write([uint32]0); $w.Write([uint32]0); $w.Write([int32]0); $w.Write([int32]0); $w.Write([uint32]0); $w.Write([uint32]0)
    for ($y = $s - 1; $y -ge 0; $y--) { for ($x = 0; $x -lt $s; $x++) { $c = $Bmp.GetPixel($x, $y); $w.Write([byte]$c.B); $w.Write([byte]$c.G); $w.Write([byte]$c.R); $w.Write([byte]$c.A) } }
    $rowBytes = [int]([Math]::Ceiling($s / 32.0) * 4)
    for ($y = $s - 1; $y -ge 0; $y--) {
        $row = New-Object byte[] $rowBytes
        for ($x = 0; $x -lt $s; $x++) { if ($Bmp.GetPixel($x, $y).A -eq 0) { $row[[int][Math]::Floor($x / 8)] = $row[[int][Math]::Floor($x / 8)] -bor (0x80 -shr ($x % 8)) } }
        $w.Write($row)
    }
    $w.Flush()
    return , $ms.ToArray()
}

$sizes = 16, 20, 24, 32, 40, 48, 64, 256
$parts = foreach ($s in $sizes) {
    $img = New-IconImage $s
    if ($s -eq 256) {
        $ms = New-Object IO.MemoryStream
        $img.Save($ms, [Drawing.Imaging.ImageFormat]::Png)
        $img.Save((Join-Path $OutDir "$Name.png"), [Drawing.Imaging.ImageFormat]::Png)
        , $ms.ToArray()
    } else { , (Get-DibBytes $img) }
    $img.Dispose()
}
$out = New-Object IO.MemoryStream
$bw = New-Object IO.BinaryWriter $out
$bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]$sizes.Count)
$offset = 6 + 16 * $sizes.Count
for ($i = 0; $i -lt $sizes.Count; $i++) {
    $s = $sizes[$i]; $len = $parts[$i].Length
    $bw.Write([byte]($s % 256)); $bw.Write([byte]($s % 256)); $bw.Write([byte]0); $bw.Write([byte]0)
    $bw.Write([uint16]1); $bw.Write([uint16]32); $bw.Write([uint32]$len); $bw.Write([uint32]$offset)
    $offset += $len
}
foreach ($p in $parts) { $bw.Write($p) }
$bw.Flush()
[IO.File]::WriteAllBytes((Join-Path $OutDir "$Name.ico"), $out.ToArray())
Write-Output "$Name.ico ($($sizes -join ', ') px) and $Name.png in $OutDir, colour $Colour"



