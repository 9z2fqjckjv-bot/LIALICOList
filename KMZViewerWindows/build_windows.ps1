param(
    [switch]$SelfContained,
    [string]$Runtime = "win-x64"
)

$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$WorkspaceDir = Split-Path -Parent $ScriptDir
$OutputDir = Join-Path $WorkspaceDir "KMZViewer-$Runtime"
$AppProj = Join-Path $ScriptDir "src\KMZViewer.App\KMZViewer.App.csproj"
$TestProj = Join-Path $ScriptDir "tests\KMZViewer.Core.Tests\KMZViewer.Core.Tests.csproj"

Write-Host "==> Running KMZViewer.Core unit tests..." -ForegroundColor Cyan
dotnet test $TestProj -c Release

if (Test-Path $OutputDir) {
    Remove-Item -Recurse -Force $OutputDir
}

if ($SelfContained) {
    Write-Host "==> Publishing KMZViewer ($Runtime, Self-Contained Single-File)..." -ForegroundColor Cyan
    dotnet publish $AppProj `
        -c Release `
        -r $Runtime `
        --self-contained true `
        -p:PublishSingleFile=true `
        -p:IncludeNativeLibrariesForSelfExtract=true `
        -p:DebugType=None `
        -p:DebugSymbols=false `
        -o $OutputDir
} else {
    Write-Host "==> Publishing KMZViewer ($Runtime, Framework-Dependent)..." -ForegroundColor Cyan
    dotnet publish $AppProj `
        -c Release `
        -r $Runtime `
        --self-contained false `
        -p:DebugType=None `
        -p:DebugSymbols=false `
        -o $OutputDir
}

Write-Host "==> Successfully built $OutputDir\KMZViewer.exe" -ForegroundColor Green
