# Smoke test of the Windows bundle, through the install script:
#   pwsh tests/smoke.ps1 DIST_DIR
# DIST_DIR holds the bundle and SHA256SUMS. Run it with no Python on the PATH. It changes the
# user Path (adds, then removes the test folder): meant for CI runners.
param([Parameter(Mandatory = $true)][string]$Dist)

$ErrorActionPreference = 'Stop'
$Dist = (Resolve-Path $Dist).Path
$install = Join-Path $PSScriptRoot '..\site\install.ps1'
$w = Join-Path ([System.IO.Path]::GetTempPath()) ("xfc-smoke-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $w | Out-Null
$env:XFC_DOWNLOAD_URL = $Dist

function Step([string]$Text) { Write-Host "`n==> $Text" }
function Check([bool]$Ok, [string]$Text) { if (-not $Ok) { throw "FAILED: $Text" } }
function Run([string]$Exe) {  # run, show the output, return the exit code
    # Windows PowerShell 5.1 turns redirected stderr lines into errors, which 'Stop' would throw
    $ErrorActionPreference = 'Continue'
    & $Exe @args 2>&1 | ForEach-Object { Write-Host "$_" }
    return $LASTEXITCODE
}

$python = Get-Command python, python3 -ErrorAction SilentlyContinue
if ($python) { Write-Host "note: a Python is on the PATH ($($python[0].Source)); the bundle must not use it" }

Step 'install with -Yes (adds the folder to the user Path)'
$dir = Join-Path $w 'apps\XFileConverter'
& $install -Dir $dir -Yes
$userPath = (Get-Item 'HKCU:\Environment').GetValue('Path', '', 'DoNotExpandEnvironmentNames')
Check (($userPath -split ';') -contains $dir) 'the folder is not in the user Path'
Check (-not (Get-ChildItem -LiteralPath (Split-Path $dir) -Force -Filter '.xfc-install-*')) 'the unpack folder was left behind'

Step 'a second install into the same folder is refused'
$refused = $false
try { & $install -Dir $dir -NoPath } catch { $refused = $true }
Check $refused 'the existing folder was overwritten'

Step 'install conv.pillow (it is not a default module)'
Copy-Item (Join-Path $PSScriptRoot 'sample.png') (Join-Path $w 'in.png')
Check ((Run 'xfc-cli' modules install --yes conv.pillow) -eq 0) 'modules install failed'

Step 'convert PNG -> WebP with xfc-cli.exe (found on the PATH)'
Check ((Run 'xfc-cli' convert (Join-Path $w 'in.png') -t webp) -eq 0) 'convert failed'
Check (Test-Path (Join-Path $w 'in.webp')) 'no WebP written'
Check ((Get-Command xfc-cli).Source -like '*.exe') 'xfc-cli resolves to the .cmd, not the .exe'

Step 'modules list / check'
Check ((Run "$dir\xfc-cli.exe" modules list) -eq 0) 'modules list failed'
Check ((Run "$dir\xfc-cli.exe" modules check) -eq 0) 'modules check failed'

Step 'exit codes are passed on (.exe and .cmd)'
$missing = Join-Path $w 'missing.png'
Check ((Run "$dir\xfc-cli.exe" convert $missing -t webp) -ne 0) 'exit code 0 from xfc-cli.exe'
Check ((Run "$dir\xfc-cli.cmd" convert $missing -t webp) -ne 0) 'exit code 0 from xfc-cli.cmd'

Step 'arguments with spaces and % reach the program unchanged'
$odd = Join-Path $w 'a b 50%.png'
Copy-Item (Join-Path $w 'in.png') $odd
Check ((Run "$dir\xfc-cli.exe" convert $odd -t gif) -eq 0) 'convert of an odd file name failed'
Check (Test-Path -LiteralPath (Join-Path $w 'a b 50%.gif')) 'no GIF for the odd file name'

Step 'move the folder (to a path with a space) and convert again'
$moved = Join-Path $w 'moved folder'
Move-Item -LiteralPath $dir -Destination $moved
$out = Join-Path $w 'out.bmp'
Check ((Run "$moved\xfc-cli.exe" convert (Join-Path $w 'in.png') -t bmp -o $out) -eq 0) 'convert after the move failed'
Check (Test-Path $out) 'no BMP written after the move'
Check ((Run "$moved\xfc-cli.cmd" --xfc-launcher status) -eq 0) 'status through the .cmd failed'
$status = & "$moved\xfc-cli.exe" --xfc-launcher status | Out-String
Check ($status -match 'uv [0-9]') "status names no uv version: $status"
Check ($status -match 'launcher [0-9]') "status names no launcher version: $status"

Step '-NoPath leaves the user Path alone'
$second = Join-Path $w 'second'
& $install -Dir $second -NoPath
$userPath = (Get-Item 'HKCU:\Environment').GetValue('Path', '', 'DoNotExpandEnvironmentNames')
Check (-not (($userPath -split ';') -contains $second)) '-NoPath changed the user Path'

Step 'irm | iex: options from XFC_* variables, nothing left behind in the session'
# a new process, so the script runs at the global scope, as when typed at the prompt
$iexDir = Join-Path $w 'iex'
$session = @'
$ErrorActionPreference = 'Continue'; $ProgressPreference = 'Continue'
Get-Content -LiteralPath $env:XFC_SMOKE_SCRIPT -Raw | Invoke-Expression
$left = @()
foreach ($v in 'Dir', 'NoPath', 'Yes', 'Version', 'Repo', 'tmp', 'base', 'name', 'archive', 'unpack') {
    if (Get-Variable -Name $v -ErrorAction SilentlyContinue) { $left += "variable $v" }
}
foreach ($f in 'Fail', 'Get-Asset') {
    if (Get-Command -Name $f -CommandType Function -ErrorAction SilentlyContinue) { $left += "function $f" }
}
if ($ErrorActionPreference -ne 'Continue') { $left += 'ErrorActionPreference' }
if ($ProgressPreference -ne 'Continue') { $left += 'ProgressPreference' }
if ($left) { Write-Host "left in the session: $($left -join ', ')"; exit 1 }
exit 0
'@
$env:XFC_SMOKE_SCRIPT = (Resolve-Path $install).Path
$env:XFC_DIR = $iexDir
$env:XFC_NO_PATH = '1'
$shell = (Get-Process -Id $PID).Path  # pwsh or Windows PowerShell, whichever runs this test
& $shell -NoProfile -NonInteractive -EncodedCommand ([Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($session)))
$code = $LASTEXITCODE
Remove-Item Env:XFC_SMOKE_SCRIPT, Env:XFC_DIR, Env:XFC_NO_PATH
Check (Test-Path -LiteralPath (Join-Path $iexDir 'xfc-cli.exe')) 'not installed through iex'
Check ($code -eq 0) 'the script left something behind in the session (see above)'

Step 'install onto another drive than %TEMP% (if there is one: the checkout, on CI runners)'
$tempDrive = [System.IO.Path]::GetPathRoot([System.IO.Path]::GetTempPath())
$otherParent = Join-Path (Split-Path $PSScriptRoot) ('.xfc-smoke-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
Write-Host "%TEMP% is on $tempDrive, the target on $([System.IO.Path]::GetPathRoot($otherParent))"
try {
    & $install -Dir (Join-Path $otherParent 'XFileConverter') -NoPath
    Check (Test-Path -LiteralPath (Join-Path $otherParent 'XFileConverter\xfc-cli.exe')) 'not installed'
    Check (-not (Get-ChildItem -LiteralPath $otherParent -Force -Filter '.xfc-install-*')) 'the unpack folder was left behind'
} finally {
    Remove-Item -LiteralPath $otherParent -Recurse -Force -ErrorAction SilentlyContinue
}

# clean up the user Path
$rest = ($userPath -split ';' | Where-Object { $_ -and $_ -ne $dir }) -join ';'
Set-ItemProperty -Path 'HKCU:\Environment' -Name 'Path' -Value $rest -Type ExpandString
Remove-Item -LiteralPath $w -Recurse -Force -ErrorAction SilentlyContinue
Write-Host "`nsmoke test passed"
