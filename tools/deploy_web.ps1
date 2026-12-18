# Builds Flutter web, cache-busts the entry scripts, and deploys Firebase Hosting.
#
# Flutter output names (main.dart.js, flutter_bootstrap.js, ...) never change
# between builds, so browsers that cached them keep running the old app.
# A per-deploy ?v= stamp on those URLs forces a fresh download.
#
# Usage:  powershell -ExecutionPolicy Bypass -File tools\deploy_web.ps1 [-SkipBuild] [-SkipDeploy]

param(
  [switch]$SkipBuild,
  [switch]$SkipDeploy
)

$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $PSScriptRoot
$WebDir = Join-Path $Root 'build\web'
$Flutter = 'C:\flutter\bin\flutter.bat'

# Node/firebase-tools on this Windows setup fails TLS without system CAs
# ("unable to verify the first certificate"). Keep deploy working locally.
if ([string]::IsNullOrWhiteSpace($env:NODE_OPTIONS)) {
  $env:NODE_OPTIONS = '--use-system-ca'
} elseif ($env:NODE_OPTIONS -notmatch 'use-system-ca') {
  $env:NODE_OPTIONS = "$($env:NODE_OPTIONS) --use-system-ca"
}

Push-Location $Root
try {
  if (-not $SkipBuild) {
    & $Flutter build web --release --no-wasm-dry-run
    if ($LASTEXITCODE -ne 0) { throw 'flutter build web failed' }
  }

  $stamp = Get-Date -Format 'yyyyMMddHHmmss'

  $indexPath = Join-Path $WebDir 'index.html'
  $index = [IO.File]::ReadAllText($indexPath)
  $index = [regex]::Replace(
    $index,
    'src="(flutter_bootstrap\.js|directions_bridge\.js)(\?v=[^"]*)?"',
    { param($m) 'src="' + $m.Groups[1].Value + '?v=' + $stamp + '"' }
  )
  [IO.File]::WriteAllText($indexPath, $index)

  $bootstrapPath = Join-Path $WebDir 'flutter_bootstrap.js'
  $bootstrap = [IO.File]::ReadAllText($bootstrapPath)
  # Flutter may emit JSON buildConfig and/or loader options with mainJsPath.
  $bootstrap = [regex]::Replace(
    $bootstrap,
    '"mainJsPath"\s*:\s*"main\.dart\.js(\?v=[^"]*)?"',
    ('"mainJsPath":"main.dart.js?v=' + $stamp + '"')
  )
  [IO.File]::WriteAllText($bootstrapPath, $bootstrap)

  # Re-read index after write in case earlier replace used a stale check.
  $index = [IO.File]::ReadAllText($indexPath)
  $bootstrap = [IO.File]::ReadAllText($bootstrapPath)
  if (-not $index.Contains("flutter_bootstrap.js?v=$stamp") -or
      -not $bootstrap.Contains("main.dart.js?v=$stamp")) {
    throw "Cache-bust stamp not applied (index.html / flutter_bootstrap.js format changed?). stamp=$stamp"
  }
  Write-Host "Cache-bust stamp: $stamp"

  # Firebase Spark forbids hosting executable/APK files. Keep APKs on GitHub
  # Releases and never ship them under build/web/downloads.
  $blockedApk = Join-Path $WebDir 'downloads\tripplanner.apk'
  $blockedApkLegacy = Join-Path $WebDir 'downloads\trip-planner.apk'
  if (Test-Path $blockedApkLegacy) {
    Remove-Item $blockedApkLegacy -Force
    Write-Host "Removed $blockedApkLegacy (Spark plan cannot host APKs)"
  }
  if (Test-Path $blockedApk) {
    Remove-Item $blockedApk -Force
    Write-Host "Removed $blockedApk (Spark plan cannot host APKs)"
  }

  if (-not $SkipDeploy) {
    # Node TLS on some Windows setups fails Firebase APIs without system CAs.
    $prevNodeOptions = $env:NODE_OPTIONS
    if ([string]::IsNullOrWhiteSpace($env:NODE_OPTIONS)) {
      $env:NODE_OPTIONS = '--use-system-ca'
    } elseif ($env:NODE_OPTIONS -notmatch '--use-system-ca') {
      $env:NODE_OPTIONS = "$env:NODE_OPTIONS --use-system-ca"
    }
    try {
      firebase deploy --only hosting
      if ($LASTEXITCODE -ne 0) { throw 'firebase deploy failed' }
    } finally {
      $env:NODE_OPTIONS = $prevNodeOptions
    }
  }
}
finally {
  Pop-Location
}
