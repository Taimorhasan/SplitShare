# Builds a release APK and opens GitHub's "new release" page, ready to publish.
#
# Usage (from the project folder, in PowerShell):
#   1. Raise `version:` in pubspec.yaml, e.g. 1.1.0+2  ->  1.1.1+3
#      (the first number set is what friends see; the +number must go up too)
#   2. .\tool\release.ps1
#   3. On the GitHub page that opens: drag the APK it names into
#      "Attach binaries", write what changed, press "Publish release".
#
# Every installed copy of SplitShare checks GitHub on start and offers the
# update. The APK must be signed with the same key as before (this PC's
# debug key, %USERPROFILE%\.android\debug.keystore) or Android refuses to
# install it over the old one - keep a backup of that file.

$ErrorActionPreference = 'Stop'
Set-Location (Split-Path $PSScriptRoot -Parent)

$line = Select-String -Path pubspec.yaml -Pattern '^version:\s*(\S+)' | Select-Object -First 1
if (-not $line) { throw 'No version: line in pubspec.yaml' }
$full = $line.Matches[0].Groups[1].Value          # e.g. 1.1.0+2
$version = $full.Split('+')[0]                    # e.g. 1.1.0
Write-Host "Building SplitShare $full ..." -ForegroundColor Cyan

flutter build apk --release
if ($LASTEXITCODE -ne 0) { throw 'flutter build failed' }

$out = "build\app\outputs\flutter-apk\SplitShare-v$version.apk"
Copy-Item "build\app\outputs\flutter-apk\app-release.apk" $out -Force
Write-Host "APK ready: $out" -ForegroundColor Green

$url = "https://github.com/Taimorhasan/SplitShare/releases/new?tag=v$version&title=SplitShare%20$version"
Start-Process $url
explorer.exe /select,"$((Resolve-Path $out).Path)"
Write-Host 'GitHub opened: attach the APK (the folder is open), write what changed, Publish release.'
