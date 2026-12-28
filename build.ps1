# Build Seek.exe for x86_64-pc-windows-msvc.
# Requires Blood 0.0.25, the Windows SDK, and network access for the first run.
param(
    [switch]$VendorOnly
)
$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $Root

if (-not $VendorOnly -and -not (Get-Command blood -ErrorAction SilentlyContinue)) {
    Write-Error "Blood is not on PATH. Install 0.0.25 from https://github.com/anomalyco/blood and reopen the shell."
}

$SqliteVersion = "3470200"
$SqliteUrl = "https://www.sqlite.org/2024/sqlite-amalgamation-$SqliteVersion.zip"
$WebView2Version = "1.0.2903.40"
$WebView2Url = "https://www.nuget.org/api/v2/package/Microsoft.Web.WebView2/$WebView2Version"
$Vendor = Join-Path $Root "app\vendor"
$SqliteDir = Join-Path $Vendor "sqlite"
$WebViewDir = Join-Path $Vendor "webview2"
New-Item -ItemType Directory -Force -Path $SqliteDir, $WebViewDir | Out-Null

if (-not (Test-Path (Join-Path $SqliteDir "sqlite3.c"))) {
    Write-Host "Downloading SQLite amalgamation $SqliteVersion"
    $zip = Join-Path $Vendor "sqlite.zip"
    Invoke-WebRequest -Uri $SqliteUrl -OutFile $zip
    Expand-Archive -Path $zip -DestinationPath (Join-Path $Vendor "sqlite-src") -Force
    $found = Get-ChildItem -Recurse (Join-Path $Vendor "sqlite-src") -Filter "sqlite3.c" | Select-Object -First 1
    if (-not $found) { Write-Error "sqlite3.c was not in the amalgamation archive." }
    Copy-Item (Join-Path $found.DirectoryName "sqlite3.c") $SqliteDir
    Copy-Item (Join-Path $found.DirectoryName "sqlite3.h") $SqliteDir
}

$loader = Join-Path $WebViewDir "build\native\x64\WebView2Loader.dll"
$header = Join-Path $WebViewDir "build\native\include\WebView2.h"
if (-not (Test-Path $header) -or -not (Test-Path $loader)) {
    Write-Host "Downloading Microsoft.Web.WebView2 $WebView2Version"
    $nupkg = Join-Path $Vendor "webview2.nupkg"
    Invoke-WebRequest -Uri $WebView2Url -OutFile $nupkg
    $stage = Join-Path $Vendor "webview2-nupkg"
    if (Test-Path $stage) { Remove-Item -Recurse -Force $stage }
    Copy-Item $nupkg ($nupkg + ".zip")
    Expand-Archive -Path ($nupkg + ".zip") -DestinationPath $stage -Force
    if (Test-Path $WebViewDir) { Remove-Item -Recurse -Force $WebViewDir }
    New-Item -ItemType Directory -Force -Path $WebViewDir | Out-Null
    Copy-Item (Join-Path $stage "build") (Join-Path $WebViewDir "build") -Recurse
}

if ($VendorOnly) {
    Write-Host "Windows vendor dependencies are ready in app\vendor."
    return
}

function Get-WebView2Runtime {
    $id = "{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}"
    $keys = @(
        "HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\Clients\$id",
        "HKLM:\SOFTWARE\Microsoft\EdgeUpdate\Clients\$id",
        "HKCU:\SOFTWARE\Microsoft\EdgeUpdate\Clients\$id"
    )
    foreach ($key in $keys) {
        if (Test-Path $key) {
            $version = (Get-ItemProperty -Path $key -ErrorAction SilentlyContinue).pv
            if ($version -and $version -ne "0.0.0.0") { return $version }
        }
    }
    return $null
}

$runtime = Get-WebView2Runtime
if ($runtime) {
    Write-Host "WebView2 Evergreen Runtime $runtime is installed."
} else {
    Write-Host "WebView2 Evergreen Runtime is not installed. Downloading the bootstrapper."
    $setup = Join-Path $Root "build\MicrosoftEdgeWebview2Setup.exe"
    New-Item -ItemType Directory -Force -Path (Split-Path $setup) | Out-Null
    Invoke-WebRequest -Uri "https://go.microsoft.com/fwlink/p/?LinkId=2124703" -OutFile $setup
    Write-Host "Installing the runtime (silent). This may request administrator approval."
    $proc = Start-Process -FilePath $setup -ArgumentList "/silent", "/install" -PassThru -Wait
    $runtime = Get-WebView2Runtime
    if (-not $runtime) {
        Write-Host "The runtime is still missing (installer exit $($proc.ExitCode))."
        Write-Host "Install it by hand, then launch Seek.exe:"
        Write-Host "  $setup"
    }
}

blood pkg lock
blood check
blood test
New-Item -ItemType Directory -Force -Path (Join-Path $Root "build") | Out-Null
$exe = Join-Path $Root "build\Seek.exe"
blood build app.main --target x86_64-pc-windows-msvc -o $exe
Copy-Item $loader (Join-Path (Split-Path $exe) "WebView2Loader.dll") -Force
Write-Host "Built $exe"
Write-Host "WebView2Loader.dll is beside the executable. Data is stored in %APPDATA%\Seek."
Write-Host "Smoke launch: `$env:SEEK_SMOKE=1; & `"$exe`""
