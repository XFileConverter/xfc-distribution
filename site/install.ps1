# XFileConverter installer for Windows.
#
#   irm https://xfileconverter.github.io/xfc-distribution/install.ps1 | iex
#
# With options:
#   & ([scriptblock]::Create((irm https://xfileconverter.github.io/xfc-distribution/install.ps1))) -Dir D:\Apps\XFileConverter -NoPath
#
# Downloads the portable bundle from the latest release of
# https://github.com/XFileConverter/xfc-distribution, checks its SHA-256 and unpacks it.
#   -Dir DIR          install into DIR (default: %LOCALAPPDATA%\XFileConverter); it must not exist yet
#   -NoPath           don't add the folder to your user Path
#   -Yes              don't ask (add it)
#   -Version vX.Y.Z   a given release instead of the latest
# The environment variables XFC_DIR, XFC_NO_PATH=1 and XFC_VERSION do the same (handy with iex);
# XFC_DOWNLOAD_URL replaces the download location (a URL or a local directory).
#
# Nothing is written outside the folder except its entry in your user Path. To uninstall,
# delete both. Documentation: https://xfileconverter.github.io/xfc-docs/installing/

# Everything runs in a script block of its own: with iex, nothing (variables, functions,
# preferences) is left behind in your session, and a download cut short runs nothing.

& {
param(
    [string]$Dir = $env:XFC_DIR,
    [switch]$NoPath = ($env:XFC_NO_PATH -eq '1'),
    [switch]$Yes,
    [string]$Version = $env:XFC_VERSION
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'  # Invoke-WebRequest is very slow with its progress bar
$Repo = 'https://github.com/XFileConverter/xfc-distribution'

function Fail([string]$Message) {
    Write-Host "xfc install: $Message" -ForegroundColor Red
    # 'exit' would close the window of someone who ran this with iex
    throw "XFileConverter was not installed."
}

# ---- the platform ----
$arch = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
switch ($arch) {
    'AMD64' { }
    'ARM64' { Write-Host 'Windows on Arm: installing the x86-64 version (it runs emulated).' }
    default { Fail "this processor ($arch) isn't supported" }
}
$name = 'xfileconverter-windows-x86_64.zip'

# ---- the folder ----
if (-not $Dir) { $Dir = Join-Path $env:LOCALAPPDATA 'XFileConverter' }
$Dir = [System.IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Dir))
if (Test-Path -LiteralPath $Dir) {
    if (Test-Path -LiteralPath (Join-Path $Dir 'xfc-cli.exe')) {
        Fail "XFileConverter is already installed in $Dir. To update it: & `"$Dir\xfc-cli.exe`" modules update"
    }
    Fail "$Dir already exists; choose another folder with -Dir (or XFC_DIR)"
}

# ---- download and check ----
if ($env:XFC_DOWNLOAD_URL) { $base = $env:XFC_DOWNLOAD_URL }
elseif ($Version) { $base = "$Repo/releases/download/$Version" }
else { $base = "$Repo/releases/latest/download" }

$tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("xfc-install-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $tmp | Out-Null
try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

    function Get-Asset([string]$File) {
        $dest = Join-Path $tmp $File
        if ($base -match '^https?://') {
            try { Invoke-WebRequest -Uri "$base/$File" -OutFile $dest -UseBasicParsing }
            catch { Fail "can't download $base/${File}: $($_.Exception.Message)" }
        } else {
            $src = Join-Path $base $File
            if (-not (Test-Path -LiteralPath $src)) { Fail "no $File in $base" }
            Copy-Item -LiteralPath $src -Destination $dest
        }
        return $dest
    }

    Write-Host "Downloading $name"
    $sums = Get-Asset 'SHA256SUMS'
    $archive = Get-Asset $name
    $expected = $null
    foreach ($line in Get-Content -LiteralPath $sums) {
        $parts = $line -split '\s+', 2
        if ($parts.Count -eq 2 -and $parts[1].TrimStart('*') -eq $name) { $expected = $parts[0].ToLower() }
    }
    if (-not $expected) { Fail "SHA256SUMS lists no $name" }
    $actual = (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLower()
    if ($actual -ne $expected) { Fail "$name doesn't match its SHA-256 checksum; nothing was installed" }

    # ---- unpack ----
    # next to the folder, on the same drive: Windows PowerShell can't move a folder from %TEMP%
    # to another drive
    Write-Host "Unpacking into $Dir"
    $parent = Split-Path -Parent $Dir
    $unpack = Join-Path $parent ('.xfc-install-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    try {
        $folder = [System.IO.Directory]::CreateDirectory($unpack)  # and $parent, if it is new
        $folder.Attributes = $folder.Attributes -bor [System.IO.FileAttributes]::Hidden
    } catch { Fail "can't create a folder in ${parent}: $($_.Exception.Message)" }
    try {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [System.IO.Compression.ZipFile]::ExtractToDirectory($archive, $unpack)
        $top = Join-Path $unpack 'XFileConverter'
        if (-not (Test-Path -LiteralPath (Join-Path $top 'xfc-cli.exe'))) { Fail "$name has an unexpected layout" }
        try { Move-Item -LiteralPath $top -Destination $Dir }
        catch { Copy-Item -LiteralPath $top -Destination $Dir -Recurse }  # still another drive (a junction)
    } finally {
        Remove-Item -LiteralPath $unpack -Recurse -Force -ErrorAction SilentlyContinue
    }
} finally {
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

# the first start fixes the folder for its new place; it must work before we go on
& (Join-Path $Dir 'xfc-cli.exe') modules list | Out-Null
if ($LASTEXITCODE -ne 0) { Fail "the installed folder doesn't start. Please report this: $Repo/issues" }

# ---- the PATH ----
$addPath = -not $NoPath
if ($addPath -and -not $Yes) {
    try {
        $answer = Read-Host "Add $Dir to your user Path, so xfc-cli works in any terminal? [Y/n]"
        if ($answer -match '^[nN]') { $addPath = $false }
    } catch { Write-Verbose 'no console to ask: adding it (the default)' }
}
$added = $false
if ($addPath) {
    # through the registry, so %VARIABLES% in the existing Path stay as they are
    $key = Get-Item -Path 'HKCU:\Environment'
    $userPath = $key.GetValue('Path', '', 'DoNotExpandEnvironmentNames')
    $entries = @($userPath -split ';' | Where-Object { $_ })
    if ($entries -notcontains $Dir) {
        $kind = if ($userPath -and $key.GetValueKind('Path') -eq 'String') { 'String' } else { 'ExpandString' }
        Set-ItemProperty -Path 'HKCU:\Environment' -Name 'Path' -Value (($entries + $Dir) -join ';') -Type $kind
        # tell running programs (Explorer, new terminals) that the environment changed
        [Environment]::SetEnvironmentVariable('XFC_INSTALL_REFRESH', '1', 'User')
        [Environment]::SetEnvironmentVariable('XFC_INSTALL_REFRESH', $null, 'User')
    }
    if (($env:Path -split ';') -notcontains $Dir) { $env:Path = "$env:Path;$Dir" }
    $added = $true
}

Write-Host ''
Write-Host "XFileConverter is installed in $Dir" -ForegroundColor Green
if ($added) {
    Write-Host 'Try: xfc-cli convert picture.png -t webp   (in a new terminal, if this one says it is unknown)'
    Write-Host "Updates: xfc-cli modules update. Uninstall: delete $Dir and remove it from your user Path."
} else {
    Write-Host "Try: & `"$Dir\xfc-cli.exe`" convert picture.png -t webp"
    Write-Host "Updates: xfc-cli modules update. Uninstall: delete $Dir."
}
} @args  # the options given to the script (none with iex)
