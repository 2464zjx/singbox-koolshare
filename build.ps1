param(
    [string]$Go = "go",
    [string]$Python = "python",
    [string]$Output = "dist/singbox.tar.gz"
)

$ErrorActionPreference = "Stop"
$ProjectRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$HelperSource = Join-Path $ProjectRoot "tools/subconv"
$HelperTarget = Join-Path $ProjectRoot "plugin/singbox/bin/singbox-sub"
$OutputPath = Join-Path $ProjectRoot $Output

Push-Location $HelperSource
$OldCGOEnabled = $env:CGO_ENABLED
$OldGOOS = $env:GOOS
$OldGOARCH = $env:GOARCH
try {
    Remove-Item Env:CGO_ENABLED -ErrorAction SilentlyContinue
    Remove-Item Env:GOOS -ErrorAction SilentlyContinue
    Remove-Item Env:GOARCH -ErrorAction SilentlyContinue
    & $Go test -mod=vendor ./...
    if ($LASTEXITCODE -ne 0) { throw "go test failed" }
    & $Go vet -mod=vendor ./...
    if ($LASTEXITCODE -ne 0) { throw "go vet failed" }

    $env:CGO_ENABLED = "0"
    $env:GOOS = "linux"
    $env:GOARCH = "arm64"
    & $Go build -mod=vendor -buildvcs=false -trimpath -ldflags "-s -w" -o $HelperTarget .
    if ($LASTEXITCODE -ne 0) { throw "go build failed" }
}
finally {
    if ($null -eq $OldCGOEnabled) { Remove-Item Env:CGO_ENABLED -ErrorAction SilentlyContinue } else { $env:CGO_ENABLED = $OldCGOEnabled }
    if ($null -eq $OldGOOS) { Remove-Item Env:GOOS -ErrorAction SilentlyContinue } else { $env:GOOS = $OldGOOS }
    if ($null -eq $OldGOARCH) { Remove-Item Env:GOARCH -ErrorAction SilentlyContinue } else { $env:GOARCH = $OldGOARCH }
    Pop-Location
}

& $Python (Join-Path $ProjectRoot "tools/package.py") --output $OutputPath
if ($LASTEXITCODE -ne 0) { throw "package build failed" }
& $Python (Join-Path $ProjectRoot "tools/verify_package.py") $OutputPath
if ($LASTEXITCODE -ne 0) { throw "package validation failed" }

Get-FileHash $OutputPath -Algorithm SHA256
