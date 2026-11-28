# ROOTKIT update helper (Windows). Ran by the game from the OS cache — the
# bundled copy is about to be deleted by the swap this performs. The game has
# already verified the archive (RSA-4096 signature + SHA-256); this only
# replaces the game directory and optionally relaunches it.
#
#   powershell -File windows.ps1 -Archive <zip> -Target <dir> [-Relaunch 1|0] [-State <file>]
#
# tar.exe (bsdtar) ships with Windows 10 1803+, so no unzip dependency.

param(
    [Parameter(Mandatory = $true)][string]$Archive,
    [Parameter(Mandatory = $true)][string]$Target,
    [int]$Relaunch = 0,
    [string]$State = ""
)
$ErrorActionPreference = "Stop"

# The game spawned us and then quits. Wait for it so the exe handle is gone.
$deadline = (Get-Date).AddSeconds(120)
while ((Get-Process -Name "ROOTKIT" -ErrorAction SilentlyContinue) -and (Get-Date) -lt $deadline) {
    Start-Sleep -Seconds 1
}

$parent = Split-Path -Parent $Target
if (-not $parent) { $parent = $env:TEMP }
$stamp = [guid]::NewGuid().ToString("N")
$stage = Join-Path $parent (".ROOTKIT-update-stage-" + $stamp)
$backup = Join-Path $parent (".ROOTKIT-update-backup-" + $stamp)
New-Item -ItemType Directory -Force -Path $stage | Out-Null
try {
    & tar -xf $Archive -C $stage
    if ($LASTEXITCODE -ne 0) { throw "unpack failed" }
    if (-not (Test-Path (Join-Path $stage "ROOTKIT.exe"))) { throw "no ROOTKIT.exe in the archive" }

    # Clean swap with rollback: move old contents aside into $backup, move new
    # contents in from $stage, and restore $backup if the swap fails.
    New-Item -ItemType Directory -Force -Path $backup | Out-Null
    Get-ChildItem -Path $Target -Force | Move-Item -Destination $backup -Force
    try {
        Get-ChildItem -Path $stage -Force | Move-Item -Destination $Target -Force
    } catch {
        Get-ChildItem -Path $Target -Force | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
        Get-ChildItem -Path $backup -Force | Move-Item -Destination $Target -Force -ErrorAction SilentlyContinue
        throw
    }
    Remove-Item -Recurse -Force $backup -ErrorAction SilentlyContinue
    Remove-Item -Recurse -Force $stage -ErrorAction SilentlyContinue
    if ($State -and (Test-Path $State)) { Remove-Item $State -Force }
    if (Test-Path $Archive) { Remove-Item $Archive -Force }
} catch {
    if (Test-Path $stage) { Remove-Item -Recurse -Force $stage -ErrorAction SilentlyContinue }
    throw
}

if ($Relaunch -eq 1) {
    Start-Process -FilePath (Join-Path $Target "ROOTKIT.exe")
}
