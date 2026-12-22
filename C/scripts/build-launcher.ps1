param([switch]$RegenerateIcon)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
$root = Split-Path -Parent $PSScriptRoot
$png = Join-Path $root 'assets\ssh-lan-logo.png'
$iconPath = Join-Path $root 'assets\ssh-lan.ico'
# assets\ssh-lan.ico is a designed file: 16, 24 and 32 px use a simplified small-size cut of the mark, which shrinking the
# 256 px PNG cannot give (the key's teeth turn to mush). So a build keeps it. Only a missing icon, or -RegenerateIcon
# (a plain shrink of the PNG, for a quick placeholder), writes one.
$makeIcon = $RegenerateIcon -or -not (Test-Path -LiteralPath $iconPath)
if ($makeIcon -and -not (Test-Path -LiteralPath $png)) { throw "Missing logo: $png" }
$source = if ($makeIcon) { [Drawing.Image]::FromFile($png) } else { $null }
$images = @()
if ($makeIcon) {
try {
    foreach ($size in @(16, 24, 32, 48, 64, 128, 256)) {
        $bitmap = New-Object Drawing.Bitmap($source, $size, $size)
        $stream = New-Object IO.MemoryStream
        try {
            $bitmap.Save($stream, [Drawing.Imaging.ImageFormat]::Png)
            $images += , [pscustomobject]@{ Size = $size; Bytes = $stream.ToArray() }
        } finally {
            $bitmap.Dispose()
            $stream.Dispose()
        }
    }
} finally { $source.Dispose() }
}

if ($makeIcon) {
$stream = [IO.File]::Create($iconPath)
$writer = New-Object IO.BinaryWriter($stream)
try {
    $writer.Write([uint16]0)
    $writer.Write([uint16]1)
    $writer.Write([uint16]$images.Count)
    $offset = 6 + 16 * $images.Count
    foreach ($item in $images) {
        $dimension = if ($item.Size -eq 256) { 0 } else { $item.Size }
        $writer.Write([byte]$dimension)
        $writer.Write([byte]$dimension)
        $writer.Write([uint16]0)
        $writer.Write([uint16]1)
        $writer.Write([uint16]32)
        $writer.Write([uint32]$item.Bytes.Length)
        $writer.Write([uint32]$offset)
        $offset += $item.Bytes.Length
    }
    foreach ($item in $images) { $writer.Write([byte[]]$item.Bytes) }
} finally {
    $writer.Dispose()
    $stream.Dispose()
}
}

$compiler = Join-Path ([Runtime.InteropServices.RuntimeEnvironment]::GetRuntimeDirectory()) 'csc.exe'
$manifestPath = Join-Path $PSScriptRoot 'app.manifest'
$outExe = Join-Path $root 'SSH LAN.exe'

# the version lives in one place: VERSION
$version = (Get-Content -LiteralPath (Join-Path $root 'VERSION') -TotalCount 1).Trim()
$versionCs = Join-Path ([IO.Path]::GetTempPath()) 'ssh-lan-version.cs'
Set-Content -LiteralPath $versionCs -Encoding ASCII -Value @(
    "[assembly: System.Reflection.AssemblyVersion(`"$version.0`")]",
    "[assembly: System.Reflection.AssemblyFileVersion(`"$version.0`")]",
    "[assembly: System.Reflection.AssemblyInformationalVersion(`"$version`")]"
)
# built beside, then put in place: a build that fails leaves the .exe that was there
$made = Join-Path (New-Item -ItemType Directory -Force -Path (Join-Path ([IO.Path]::GetTempPath()) ('ssh-lan-build-' + [guid]::NewGuid().ToString('n')))).FullName 'SSH LAN.exe'
try {
& $compiler /nologo /target:winexe /platform:anycpu /optimize+ /reference:System.Windows.Forms.dll `
    ("/win32icon:$iconPath") ("/win32manifest:$manifestPath") ("/out:$made") (Join-Path $PSScriptRoot 'launcher.cs') $versionCs
if ($LASTEXITCODE -ne 0) { throw 'SSH LAN launcher compilation failed.' }
Move-Item -LiteralPath $made -Destination $outExe -Force
} finally { Remove-Item -LiteralPath (Split-Path -Parent $made) -Recurse -Force -ErrorAction SilentlyContinue; Remove-Item -LiteralPath $versionCs -Force -ErrorAction SilentlyContinue }
Write-Host "Built: $outExe (v$version)" -ForegroundColor Green
