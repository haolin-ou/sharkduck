param(
    [ValidateSet('debug', 'release')][string]$Mode = 'debug',
    [ValidateSet('zh', 'en')][string]$Language = 'zh',
    [string]$Toolchains = (Join-Path $PSScriptRoot '../../toolchains'),
    [string]$Jdk = $env:JAVA_HOME,
    [string[]]$Targets = @('android-arm64', 'android-x64')
)

$ErrorActionPreference = 'Stop'
$Project = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path
$Toolchains = (Resolve-Path -LiteralPath $Toolchains).Path
$Flutter = Join-Path $Toolchains 'flutter/bin/flutter.bat'
$AndroidSdk = Join-Path $Toolchains 'android'
if (-not (Test-Path -LiteralPath $Flutter -PathType Leaf)) {
    throw "Flutter was not found at $Flutter"
}
if (-not (Test-Path -LiteralPath (Join-Path $AndroidSdk 'platforms/android-36') -PathType Container)) {
    throw "Android SDK API 36 was not found at $AndroidSdk"
}
if (-not $Jdk) {
    $MicrosoftJava = Join-Path $env:LOCALAPPDATA 'Programs/Java'
    if (Test-Path -LiteralPath $MicrosoftJava -PathType Container) {
        $Jdk = Get-ChildItem -LiteralPath $MicrosoftJava -Directory -Filter 'Microsoft-JDK-17*' |
            Get-ChildItem -Directory | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'bin/java.exe') } |
            Sort-Object Name -Descending | Select-Object -First 1 -ExpandProperty FullName
    }
}
if (-not $Jdk -or -not (Test-Path -LiteralPath (Join-Path $Jdk 'bin/java.exe'))) {
    throw 'Supply the Java 17 installation via -Jdk or JAVA_HOME'
}
foreach ($folder in @('pub-cache', 'gradle', 'android-user', 'appdata', 'localappdata', 'home', 'temp')) {
    [IO.Directory]::CreateDirectory((Join-Path $Toolchains $folder)) | Out-Null
}
$env:JAVA_HOME = (Resolve-Path -LiteralPath $Jdk).Path
$env:GRADLE_USER_HOME = Join-Path $Toolchains 'gradle'
$env:PUB_CACHE = Join-Path $Toolchains 'pub-cache'
$env:ANDROID_HOME = $AndroidSdk
$env:ANDROID_USER_HOME = Join-Path $Toolchains 'android-user'
$env:APPDATA = Join-Path $Toolchains 'appdata'
$env:LOCALAPPDATA = Join-Path $Toolchains 'localappdata'
$env:TEMP = Join-Path $Toolchains 'temp'
$env:TMP = $env:TEMP
$env:JAVA_TOOL_OPTIONS = '-Duser.home=' + (Join-Path $Toolchains 'home')
$env:FLUTTER_SUPPRESS_ANALYTICS = 'true'
$env:DART_SUPPRESS_ANALYTICS = 'true'
$env:CI = 'true'
$env:PATH = (Join-Path $env:JAVA_HOME 'bin') + ';' + (Join-Path $AndroidSdk 'platform-tools') + ';' + $env:PATH

Push-Location -LiteralPath $Project
try {
    $TargetFlag = $Targets -join ','
    & $Flutter build apk "--$Mode" --flavor $Language --target-platform $TargetFlag
    if ($LASTEXITCODE) { exit $LASTEXITCODE }
    Get-FileHash -LiteralPath (Join-Path $Project "build/app/outputs/flutter-apk/app-$Language-$Mode.apk") -Algorithm SHA256
} finally {
    Pop-Location
}
