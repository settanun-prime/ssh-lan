. (Join-Path $PSScriptRoot 'assert.ps1')
$root = Join-Path $env:TEMP ("ssh lan ทดสอบ " + [guid]::NewGuid().ToString('n').Substring(0, 8))
New-Item -ItemType Directory -Force (Join-Path $root 'scripts'), (Join-Path $root 'assets'), (Join-Path $root 'data') | Out-Null
foreach ($f in 'VERSION', 'assets\ssh-lan.ico', 'scripts\launcher.cs', 'scripts\build-launcher.ps1', 'scripts\app.manifest') { Copy-Item -LiteralPath (Join-Path $TestRoot $f) -Destination (Join-Path $root $f) }
$exe = Join-Path $root 'SSH LAN.exe'
$out = Join-Path $root 'data\said.txt'
try {
    & (Join-Path $root 'scripts\build-launcher.ps1') | Out-Null
    Assert-Equal (Get-Item -LiteralPath $exe).VersionInfo.FileVersion ((Get-Content (Join-Path $root 'VERSION') -TotalCount 1).Trim() + '.0') 'the .exe carries the version of the code'

    # what the app really gets when the .exe is double-clicked, in a folder with a space and Thai letters in its name
    Set-Content -LiteralPath (Join-Path $root 'scripts\app.ps1') -Encoding UTF8 -Value '"$([Runtime.GCSettings]::LatencyMode)|$([Threading.Thread]::CurrentThread.GetApartmentState())|$(Get-ExecutionPolicy)" | Set-Content -LiteralPath (Join-Path $env:SSH_LAN_DATA_DIR "said.txt")'
    Start-Process -FilePath $exe -ArgumentList '--data-dir', ('"' + (Join-Path $root 'data') + '"') -Wait
    for ($i = 0; $i -lt 100 -and -not (Test-Path -LiteralPath $out); $i++) { Start-Sleep -Milliseconds 200 }
    Start-Sleep -Milliseconds 300
    # Batch is powershell.exe's own setting: every collection of memory stops the window. Interactive is the one for apps with a window
    Assert-Equal "$(Get-Content -LiteralPath $out -TotalCount 1)" 'Interactive|STA|Bypass' 'the launcher starts the app with memory collected beside the window'

    # an .exe left over from the version before is built again; one that is up to date is left alone
    . (Join-Path $TestRoot 'scripts\shortcut.ps1')
    $was = (Get-Item -LiteralPath $exe).LastWriteTimeUtc
    Update-SshLanLauncher $root
    Assert-Equal (Get-Item -LiteralPath $exe).LastWriteTimeUtc $was 'the same version is not built again'
    Set-Content -LiteralPath (Join-Path $root 'VERSION') -Value '9.8.7' -Encoding ASCII
    Update-SshLanLauncher $root
    Assert-Equal (Get-Item -LiteralPath $exe).VersionInfo.FileVersion '9.8.7.0' 'an older .exe is built again'
    # a build that fails keeps the .exe that works
    Set-Content -LiteralPath (Join-Path $root 'VERSION') -Value '9.8.8' -Encoding ASCII
    Set-Content -LiteralPath (Join-Path $root 'scripts\launcher.cs') -Value 'not C#' -Encoding ASCII
    Update-SshLanLauncher $root
    Assert-Equal (Get-Item -LiteralPath $exe).VersionInfo.FileVersion '9.8.7.0' 'a build that fails leaves the old .exe in place'
} finally { Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue }
