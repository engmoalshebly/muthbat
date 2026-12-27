[CmdletBinding()]
param(
  # Where the release is written. Defaults to <repo>\.local\release-<name>-<code>.
  [string]$OutDir,
  # 'all' is the universal APK and the AAB; the others are one-processor APKs.
  [ValidateSet('all', 'arm64', 'arm32')]
  [string[]]$Builds = @('all', 'arm64', 'arm32'),
  # Check every input and stop before building.
  [switch]$CheckOnly,
  # Try the script on uncommitted work. The result says so and is not a release.
  [switch]$AllowDirty,
  # Build without crash reporting. Nothing tells you when such a release crashes.
  [switch]$NoCrashReports
)

# Builds a signed production release with crash reporting on, and keeps the
# files needed to read a crash report from it (Dart symbols and R8 mapping).
# A release built without them cannot be diagnosed afterwards, so both are
# required unless -NoCrashReports says otherwise. See docs/release-build.md.

$ErrorActionPreference = 'Stop'

$mobile = Split-Path -Parent $PSScriptRoot
$repo = Split-Path -Parent $mobile
$android = Join-Path $mobile 'android'

function Stop-Release([string]$Message) { throw "Release not built: $Message" }

# Production settings. A release never points at the staging project.
$prodFile = Join-Path $mobile 'config\supabase.production.json'
if (-not (Test-Path $prodFile)) { Stop-Release "missing $prodFile" }
$prod = Get-Content -Raw -Encoding UTF8 $prodFile | ConvertFrom-Json
if ($prod.APP_ENV -ne 'prod') { Stop-Release "APP_ENV in supabase.production.json is not 'prod'." }
$staging = Get-Content -Raw -Encoding UTF8 (Join-Path $mobile 'config\supabase.cloud.json') | ConvertFrom-Json
if ($prod.SUPABASE_URL.TrimEnd('/') -eq $staging.SUPABASE_URL.TrimEnd('/')) {
  Stop-Release 'the production URL is the staging project.'
}

# Crash reporting key: the environment variable, else a git-ignored file.
$dsn = $null
if (-not $NoCrashReports) {
  $dsn = $env:SENTRY_DSN
  $dsnFile = Join-Path $mobile 'config\sentry.dsn'
  if ([string]::IsNullOrWhiteSpace($dsn) -and (Test-Path $dsnFile)) {
    $dsn = Get-Content -Raw -Encoding UTF8 $dsnFile
  }
  if ([string]::IsNullOrWhiteSpace($dsn)) {
    Stop-Release "no Sentry DSN. Put it in $dsnFile or in the SENTRY_DSN environment variable, or pass -NoCrashReports."
  }
  $dsn = $dsn.Trim()
  if ($dsn -notmatch '^https://[0-9a-zA-Z]+@[A-Za-z0-9.\-]+/\d+$') {
    Stop-Release 'the Sentry DSN is not in the form https://<key>@<host>/<project>.'
  }
}

foreach ($needed in @('key.properties', 'app\google-services.json', 'gradlew.bat', 'gradle\wrapper\gradle-wrapper.jar', 'local.properties')) {
  if (-not (Test-Path (Join-Path $android $needed))) { Stop-Release "missing android\$needed (git-ignored; copy it into this checkout)." }
}

# The version comes from pubspec.yaml; Gradle reads it from local.properties.
$versionLine = Get-Content (Join-Path $mobile 'pubspec.yaml') | Where-Object { $_ -match '^version:\s*\S' } | Select-Object -First 1
if ($versionLine -notmatch '^version:\s*([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]+)\s*$') {
  Stop-Release 'pubspec.yaml needs a version like 1.2.3+4.'
}
$versionName = $Matches[1]
$versionCode = $Matches[2]

# A release must be reproducible from a commit.
$dirty = & git -C $repo status --porcelain -- mobile/lib mobile/android mobile/pubspec.yaml mobile/pubspec.lock
if ($LASTEXITCODE -ne 0) { Stop-Release 'git status failed.' }
if ($dirty -and -not $CheckOnly -and -not $AllowDirty) { Stop-Release "uncommitted changes:`n$($dirty -join "`n")" }
$commit = (& git -C $repo rev-parse --short=8 HEAD).Trim()
if ($dirty) { $commit = "$commit-dirty" }

$localProperties = Join-Path $android 'local.properties'
$sdkLine = Get-Content $localProperties | Where-Object { $_ -match '^flutter\.sdk=' } | Select-Object -First 1
if (-not $sdkLine) { Stop-Release 'android\local.properties has no flutter.sdk.' }
$flutterSdk = ($sdkLine -replace '^flutter\.sdk=', '') -replace '\\\\', '\' -replace '\\:', ':'
$flutter = Join-Path $flutterSdk 'bin\flutter.bat'
$dart = Join-Path $flutterSdk 'bin\dart.bat'
if (-not (Test-Path $flutter)) { Stop-Release "no Flutter at $flutterSdk." }

if (-not $OutDir) { $OutDir = Join-Path $repo ".local\release-$versionName-$versionCode" }
if (Test-Path $OutDir) { Stop-Release "$OutDir already exists. A release is never written over." }

Write-Host "Muthbat $versionName+$versionCode from $commit -> $OutDir ($($Builds -join ', '))"
if ($dirty) { Write-Warning 'There are uncommitted changes: this cannot be released.' }
if ($NoCrashReports) { Write-Warning 'Crash reporting is OFF in this build.' }
if ($CheckOnly) { Write-Host 'Every input is present. Nothing was built.'; return }

$defines = [ordered]@{}
foreach ($property in $prod.PSObject.Properties) { $defines[$property.Name] = [string]$property.Value }
if ($dsn) { $defines['SENTRY_DSN'] = $dsn }
$defines['APP_RELEASE'] = "muthbat@$versionName+$versionCode-$commit"
$encoded = ($defines.GetEnumerator() | ForEach-Object {
    [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("$($_.Key)=$($_.Value)"))
  }) -join ','

$kept = Get-Content $localProperties | Where-Object { $_ -notmatch '^flutter\.version(Name|Code)=' }
Set-Content -Encoding ASCII -Path $localProperties -Value (@($kept) + "flutter.versionName=$versionName" + "flutter.versionCode=$versionCode")

# Java's AF_UNIX socket in the user's Temp folder is refused on some machines.
$socketTemp = Join-Path $repo '.java-unix-socket'
New-Item -ItemType Directory -Path $socketTemp -Force | Out-Null
$env:JAVA_TOOL_OPTIONS = "-Djdk.net.unixdomain.tmpdir=$socketTemp"

function Invoke-Checked([string]$Program, [string[]]$Arguments) {
  & $Program @Arguments
  if ($LASTEXITCODE -ne 0) { Stop-Release "$(Split-Path -Leaf $Program) failed with code $LASTEXITCODE." }
}

Push-Location $mobile
try {
  Invoke-Checked $flutter @('pub', 'get', '--offline')
  Invoke-Checked $dart @('tool/prepare_release_plugin_registrant.dart')
  New-Item -ItemType Directory -Path $OutDir -Force | Out-Null

  $platforms = @{ all = 'android-arm,android-arm64,android-x64'; arm64 = 'android-arm64'; arm32 = 'android-arm' }
  foreach ($build in $Builds) {
    $symbols = "build/symbols-$build"
    if (Test-Path $symbols) { Remove-Item -Recurse -Force $symbols }
    $tasks = @('assembleRelease')
    if ($build -eq 'all') { $tasks += 'bundleRelease' }
    Push-Location $android
    try {
      Invoke-Checked (Join-Path $android 'gradlew.bat') ($tasks + @(
          '--offline',
          "-Ptarget-platform=$($platforms[$build])",
          '-Ptarget=lib/main.dart',
          '-Pbase-application-name=android.app.Application',
          '-Pdart-obfuscation=true',
          '-Ptrack-widget-creation=true',
          '-Ptree-shake-icons=true',
          "-Psplit-debug-info=$symbols",
          "-Pdart-defines=$encoded"
        ))
    } finally { Pop-Location }

    if (-not (Get-ChildItem $symbols -Filter '*.symbols' -ErrorAction SilentlyContinue)) {
      Stop-Release "no Dart symbols in $symbols."
    }
    Copy-Item -Recurse $symbols (Join-Path $OutDir "symbols-$build")
    Copy-Item 'build\app\outputs\mapping\release\mapping.txt' (Join-Path $OutDir "mapping-$build.txt")
    $apk = if ($build -eq 'all') { "Muthbat-$versionName.apk" } else { "Muthbat-$versionName-$build.apk" }
    Copy-Item 'build\app\outputs\apk\release\app-release.apk' (Join-Path $OutDir $apk)
    if ($build -eq 'all') {
      Copy-Item 'build\app\outputs\bundle\release\app-release.aab' (Join-Path $OutDir "muthbat-$versionName-$versionCode.aab")
    }
  }

  $sums = Get-ChildItem $OutDir -File | Where-Object { $_.Extension -in '.apk', '.aab' } | ForEach-Object {
    "$((Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLower())  $($_.Name)"
  }
  Set-Content -Encoding ASCII -Path (Join-Path $OutDir 'SHA256SUMS.txt') -Value $sums
  Set-Content -Encoding ASCII -Path (Join-Path $OutDir 'BUILD.txt') -Value @(
    "version=$versionName+$versionCode", "commit=$commit", "builds=$($Builds -join ',')",
    "crash_reports=$(if ($dsn) { 'on' } else { 'off' })"
  )
} finally { Pop-Location }

Write-Host "Done. Keep the whole folder: the symbols are the only way to read this release's stack traces."
