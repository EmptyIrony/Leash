# Install leash-bridge from GitHub Releases (Windows x64).
# Usage:
#   irm https://github.com/<owner>/<repo>/releases/latest/download/install-bridge.ps1 | iex
# Environment overrides:
#   $env:LEASH_REPO         GitHub repo slug (owner/repo), pre-filled in release copies
#   $env:LEASH_VERSION      Release tag (e.g. v0.2.0); defaults to latest
#   $env:LEASH_INSTALL_DIR  Destination directory (defaults to %LOCALAPPDATA%\Leash\bin)

$ErrorActionPreference = 'Stop'

$DefaultRepo = ''
$Repo = if ($env:LEASH_REPO) { $env:LEASH_REPO } else { $DefaultRepo }
$Version = if ($env:LEASH_VERSION) { $env:LEASH_VERSION } else { 'latest' }
$InstallDir = if ($env:LEASH_INSTALL_DIR) { $env:LEASH_INSTALL_DIR } else { Join-Path $env:LOCALAPPDATA 'Leash\bin' }

if (-not $Repo) {
    throw 'LEASH_REPO is not set (example: $env:LEASH_REPO="owner/Leash"; .\install-bridge.ps1) or download install-bridge.ps1 from GitHub Releases.'
}

$Asset = 'leash-bridge-windows-x86_64.zip'
$BaseUrl = if ($Version -eq 'latest') {
    "https://github.com/$Repo/releases/latest/download"
} else {
    "https://github.com/$Repo/releases/download/$Version"
}

$TmpDir = Join-Path ([System.IO.Path]::GetTempPath()) ("leash-install-" + [System.Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $TmpDir -Force | Out-Null

try {
    $ZipPath = Join-Path $TmpDir $Asset
    Write-Host "Downloading $Asset from $Repo ($Version)..."
    Invoke-WebRequest -Uri "$BaseUrl/$Asset" -OutFile $ZipPath -UseBasicParsing

    $SumsPath = Join-Path $TmpDir 'SHA256SUMS.txt'
    try {
        Invoke-WebRequest -Uri "$BaseUrl/SHA256SUMS.txt" -OutFile $SumsPath -UseBasicParsing
        $ExpectedLine = Get-Content $SumsPath | Where-Object { $_ -match "\s\*?$([regex]::Escape($Asset))$" } | Select-Object -First 1
        if ($ExpectedLine) {
            $Expected = ($ExpectedLine -split '\s+')[0].ToLowerInvariant()
            $Actual = (Get-FileHash -Path $ZipPath -Algorithm SHA256).Hash.ToLowerInvariant()
            if ($Actual -ne $Expected) {
                throw "SHA-256 mismatch for $Asset (expected $Expected, got $Actual)"
            }
            Write-Host 'Verified SHA-256 checksum.'
        }
    } catch [System.Net.WebException] {
        # Checksum file is optional for custom builds
    }

    Expand-Archive -Path $ZipPath -DestinationPath $TmpDir -Force
    New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
    $TargetExe = Join-Path $InstallDir 'leash-bridge.exe'
    Copy-Item -Path (Join-Path $TmpDir 'leash-bridge.exe') -Destination $TargetExe -Force

    $UserPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    $PathParts = if ($UserPath) { $UserPath -split ';' | Where-Object { $_ } } else { @() }
    if ($PathParts -notcontains $InstallDir) {
        $NewPath = (@($PathParts) + $InstallDir) -join ';'
        [Environment]::SetEnvironmentVariable('Path', $NewPath, 'User')
        $env:Path = "$InstallDir;$env:Path"
        Write-Host "Added $InstallDir to your User PATH."
    }

    $InstalledVer = & $TargetExe --version 2>$null
    if (-not $InstalledVer) { $InstalledVer = 'leash-bridge' }
    Write-Host ""
    Write-Host "Installed $InstalledVer to $TargetExe"
    Write-Host ""
    Write-Host "Next steps (open a new terminal if PATH was just updated):"
    Write-Host "  leash-bridge doctor   # check agents, Node.js, and network"
    Write-Host "  leash-bridge          # start the bridge and print pairing details"
} finally {
    Remove-Item -Path $TmpDir -Recurse -Force -ErrorAction SilentlyContinue
}
