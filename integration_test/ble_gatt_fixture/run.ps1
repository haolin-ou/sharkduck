param(
    [Parameter(Mandatory)][string]$OutputDirectory,
    [string]$ProjectRoot = (Join-Path $PSScriptRoot '../..'),
    [string]$GradleUserHome = $(if ($env:GRADLE_USER_HOME) { $env:GRADLE_USER_HOME } else { Join-Path $env:USERPROFILE '.gradle' }),
    [Parameter(Mandatory)][string]$Jdk
)

$ErrorActionPreference = 'Stop'
$project = (Resolve-Path -LiteralPath $ProjectRoot).Path
$gradle = (Get-ChildItem -LiteralPath (Join-Path $GradleUserHome 'wrapper/dists') -Recurse -File -Filter 'kotlin-compiler-embeddable-2.2.21.jar' |
    Select-Object -First 1).DirectoryName
if (-not $gradle) { throw 'Kotlin 2.2.21 was not found in the existing Gradle wrapper cache' }
$stdlib = Join-Path $gradle 'kotlin-stdlib-2.2.21.jar'
$java = Join-Path $Jdk 'bin/java.exe'
[IO.Directory]::CreateDirectory($OutputDirectory) | Out-Null
$output = (Resolve-Path -LiteralPath $OutputDirectory).Path
$native = Join-Path $project 'android/app/src/main/kotlin/com/sharkduck/sharkduck'
$files = @(Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot 'stubs') -Filter '*.kt' | Select-Object -ExpandProperty FullName)
$files += (Join-Path $PSScriptRoot 'DuckProvisioningContract.kt')
$files += @((Join-Path $native 'DuckProvisioningGatt.kt'), (Join-Path $native 'DuckAdvertisement.kt'))
$advertisementCases = Join-Path $project 'android/app/src/test/kotlin/com/sharkduck/sharkduck/DuckAdvertisementContract.kt'
$files += $advertisementCases
$jar = Join-Path $output 'kotlin-gatt.jar'
$log = Join-Path $output 'kotlin-gatt.log'
$commit = git -C $project rev-parse HEAD
if ($LASTEXITCODE) { exit $LASTEXITCODE }
"source=$commit" | Set-Content -LiteralPath $log
& $java -cp "$gradle/*" org.jetbrains.kotlin.cli.jvm.K2JVMCompiler -no-stdlib -no-reflect -classpath $stdlib -d $jar @files 2>&1 |
    Tee-Object -FilePath $log -Append
if ($LASTEXITCODE) { exit $LASTEXITCODE }
foreach ($case in 'DuckProvisioningContract', 'DuckAdvertisementContract') {
    & $java -cp "$jar;$stdlib" "com.sharkduck.sharkduck.$case" 2>&1 |
        Tee-Object -FilePath $log -Append
    if ($LASTEXITCODE) { exit $LASTEXITCODE }
}
