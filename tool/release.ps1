# Builds a release APK and publishes it as a GitHub Release, fully automatic.
#
# Usage (from the project folder, in PowerShell):
#   1. Raise `version:` in pubspec.yaml, e.g. 1.1.0+2  ->  1.1.1+3
#      (the first number set is what friends see; the +number must go up too)
#   2. .\tool\release.ps1 "What changed in this version"
#
# It builds the APK, creates the release `v<version>` on GitHub and uploads
# SplitShare-v<version>.apk plus latest.json (what the app reads to find
# updates). Every installed copy offers the update the next time it opens.
#
# GitHub access comes from the login git already uses for `git push`.
# The APK must be signed with the same key every time (this PC's debug key,
# %USERPROFILE%\.android\debug.keystore; a backup is in OneDrive\Documents\
# SplitShare signing key) or phones refuse to install it over the old app.

param([string]$Notes = '')

$ErrorActionPreference = 'Stop'
Set-Location (Split-Path $PSScriptRoot -Parent)
$repo = 'Taimorhasan/SplitShare'

$line = Select-String -Path pubspec.yaml -Pattern '^version:\s*(\S+)' | Select-Object -First 1
if (-not $line) { throw 'No version: line in pubspec.yaml' }
$full = $line.Matches[0].Groups[1].Value          # e.g. 1.1.1+3
$version = $full.Split('+')[0]                    # e.g. 1.1.1
$tag = "v$version"

# GitHub login from git's credential store (never printed).
$cred = "protocol=https`nhost=github.com`n`n" | git credential fill
$token = ($cred | Where-Object { $_ -like 'password=*' }) -replace '^password=', ''
if (-not $token) { throw 'No GitHub login found. Run git push once to sign in.' }
$headers = @{ Authorization = "Bearer $token"; Accept = 'application/vnd.github+json'; 'User-Agent' = 'SplitShare-release' }

$existing = $null
try {
    $existing = Invoke-RestMethod -Headers $headers "https://api.github.com/repos/$repo/releases/tags/$tag"
} catch { }
if ($existing) { throw "Release $tag already exists. Raise version: in pubspec.yaml first." }

Write-Host "Building SplitShare $full ..." -ForegroundColor Cyan
flutter build apk --release
if ($LASTEXITCODE -ne 0) { throw 'flutter build failed' }
$apkName = "SplitShare-$tag.apk"
$apk = "build\app\outputs\flutter-apk\$apkName"
Copy-Item 'build\app\outputs\flutter-apk\app-release.apk' $apk -Force

if (-not $Notes) { $Notes = "SplitShare $version" }
$release = Invoke-RestMethod -Method Post -Headers $headers `
    -Uri "https://api.github.com/repos/$repo/releases" `
    -Body (@{ tag_name = $tag; target_commitish = 'main'; name = "SplitShare $version"; body = $Notes } | ConvertTo-Json) `
    -ContentType 'application/json'

$upload = "https://uploads.github.com/repos/$repo/releases/$($release.id)/assets"
Invoke-RestMethod -Method Post -Headers $headers -Uri "${upload}?name=$apkName" `
    -InFile $apk -ContentType 'application/vnd.android.package-archive' | Out-Null

$manifest = "build\app\outputs\flutter-apk\latest.json"
@{ version = $version; notes = $Notes; apk = "https://github.com/$repo/releases/download/$tag/$apkName" } |
    ConvertTo-Json | ForEach-Object { [IO.File]::WriteAllText((Join-Path $PWD $manifest), $_) }  # UTF-8, no BOM
Invoke-RestMethod -Method Post -Headers $headers -Uri "${upload}?name=latest.json" `
    -InFile $manifest -ContentType 'application/json' | Out-Null

Write-Host "Published $tag : https://github.com/$repo/releases/tag/$tag" -ForegroundColor Green
