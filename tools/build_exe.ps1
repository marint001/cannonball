# Builds dist\CambodiaCannonball.exe. Started by build.bat.
#
# The first run downloads Godot and its Windows export template from the official Godot release
# (about 107 MB) into tools\.godot. Nothing is installed. Later runs work offline.
# To move to a new Godot version, update every value in the block below.

$ErrorActionPreference = 'Stop'
$release = 'https://github.com/godotengine/godot/releases/download/4.8-stable'
$zipName = 'Godot_v4.8-stable_win64.exe.zip'
$consoleName = 'Godot_v4.8-stable_win64_console.exe'
$zipSha512 = '77434f7784af1cdec189904028a8ba1fe491c101d95eed480f9fe09d960eb33c06bd1115b03f5ad70a644315973b869296eb1cc9b8be45940b0acce4a0dd9b7a'
# The template package is 1.35 GB. Only this part of it is needed: windows_release_x86_64.exe
$templatePackage = 'Godot_v4.8-stable_export_templates.tpz'
$partStart = 1313683665
$partEnd = 1351034594
$templateSha256 = '582330ed96d4981bc408e6db5cf2c46033c5e46c43254f229a6ab1ee1711f9eb'

$root = Split-Path -Parent $PSScriptRoot
$bin = Join-Path $PSScriptRoot '.godot'
$godot = Join-Path $bin $consoleName
$template = Join-Path $bin 'windows_release_x86_64.exe'
$dist = Join-Path $root 'dist'
$exe = Join-Path $dist 'CambodiaCannonball.exe'

function Get-Part([string]$url, [string]$out, [string[]]$options) {
    & curl.exe --location --fail --retry 3 --progress-bar @options --output $out $url
    if ($LASTEXITCODE -ne 0) { throw "Download failed: $url" }
}

function Test-Hash([string]$path, [string]$algorithm, [string]$expected) {
    (Test-Path -LiteralPath $path) -and
        ((Get-FileHash -LiteralPath $path -Algorithm $algorithm).Hash -eq $expected)
}

function Expand-Template([string]$part, [string]$out) {
    $source = [IO.File]::OpenRead($part)
    try {
        $header = New-Object byte[] 30
        [void]$source.Read($header, 0, 30)
        $skip = [BitConverter]::ToUInt16($header, 26) + [BitConverter]::ToUInt16($header, 28)
        $source.Position = 30 + $skip
        $inflate = New-Object IO.Compression.DeflateStream($source, [IO.Compression.CompressionMode]::Decompress)
        $target = [IO.File]::Create($out)
        try { $inflate.CopyTo($target) } finally { $target.Dispose() }
    } finally { $source.Dispose() }
}

try {
    if (-not [Environment]::Is64BitOperatingSystem) { throw 'This needs 64-bit Windows.' }
    New-Item -ItemType Directory -Force -Path $bin, $dist | Out-Null

    if (-not (Test-Path -LiteralPath $godot)) {
        Write-Host 'Downloading Godot 4.8 (70 MB, first time only)...'
        $zip = Join-Path $bin $zipName
        Get-Part "$release/$zipName" $zip @()
        if (-not (Test-Hash $zip 'SHA512' $zipSha512)) { Remove-Item -LiteralPath $zip; throw 'The Godot download is damaged. Try again.' }
        Expand-Archive -LiteralPath $zip -DestinationPath $bin -Force
        Remove-Item -LiteralPath $zip
    }
    if (-not (Test-Hash $template 'SHA256' $templateSha256)) {
        Write-Host 'Downloading the Windows export template (37 MB, first time only)...'
        $part = Join-Path $bin 'template.part'
        Get-Part "$release/$templatePackage" $part @('--range', "$partStart-$partEnd", '--max-filesize', '40000000')
        Expand-Template $part $template
        Remove-Item -LiteralPath $part
        if (-not (Test-Hash $template 'SHA256' $templateSha256)) { Remove-Item -LiteralPath $template; throw 'The template download is damaged. Try again.' }
    }

    if (Test-Path -LiteralPath $exe) {
        try { Remove-Item -LiteralPath $exe } catch { throw 'Close the game first, then build again.' }
    }
    Write-Host 'Preparing the project...'
    & $godot --quiet --headless --path $root --import
    if ($LASTEXITCODE -ne 0) { throw 'Godot could not import the project.' }
    Write-Host 'Building the exe...'
    & $godot --quiet --headless --path $root --export-release 'Windows' $exe
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $exe)) { throw 'Godot could not build the exe.' }
    Copy-Item -LiteralPath (Join-Path $root 'CREDITS.md'), (Join-Path $root 'LICENSE') -Destination $dist
    Write-Host ''
    Write-Host ('Done: {0} ({1:N0} MB)' -f $exe, ((Get-Item -LiteralPath $exe).Length / 1MB))
    exit 0
} catch {
    Write-Host ''
    Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
