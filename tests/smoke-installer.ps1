# Smoke test of the Windows installer (installer/xfc.iss):
#   pwsh tests/smoke-installer.ps1 SETUP_EXE
# Silent installs and uninstalls with the user Path task and a downloaded module; needs the network
# (the registry). It changes the user Path and the per-user uninstall entries: meant for CI runners.
param([Parameter(Mandatory = $true)][string]$Setup)

$ErrorActionPreference = 'Stop'
$Setup = (Resolve-Path $Setup).Path
$w = Join-Path ([System.IO.Path]::GetTempPath()) ("xfc-setup-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $w | Out-Null
$uninstallKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\XFileConverter_is1'
$logs = 0

function Step([string]$Text) { Write-Host "`n==> $Text" }
function Check([bool]$Ok, [string]$Text) { if (-not $Ok) { throw "FAILED: $Text" } }
function Run([string]$Exe) {  # run, show the output, return the exit code
    $ErrorActionPreference = 'Continue'
    & $Exe @args 2>&1 | ForEach-Object { Write-Host "$_" }
    return $LASTEXITCODE
}
function Install([string[]]$Options) {  # run the installer silently, show its log, return the exit code
    $script:logs++
    $log = Join-Path $w "setup-$script:logs.log"
    $all = @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', "/LOG=`"$log`"") + $Options
    $p = Start-Process -FilePath $Setup -ArgumentList $all -Wait -PassThru
    if (Test-Path $log) {
        # Inno Setup's own lines are many: show those of this script (its Log calls) and errors
        Get-Content $log | Where-Object { $_ -notmatch 'Dest filename:|Creating directory:' -and $_ -match 'xfc-cli|Problem|Exception|Error|Abort|Checking|Downloading|Preparing|Finishing|Newer' } |
            ForEach-Object { Write-Host "  log: $_" }
    }
    Write-Host "  installer exit code: $($p.ExitCode)"
    return $p.ExitCode
}
function UserPath { (Get-Item 'HKCU:\Environment').GetValue('Path', '', 'DoNotExpandEnvironmentNames') }
function Uninstall([string]$Dir) {
    $p = Start-Process -FilePath (Join-Path $Dir 'unins000.exe') -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART' -Wait -PassThru
    Check ($p.ExitCode -eq 0) "the uninstaller exited with $($p.ExitCode)"
    # the uninstaller copies itself to %TEMP% and returns at once: wait for the folder to go
    for ($i = 0; $i -lt 180 -and (Test-Path -LiteralPath $Dir); $i++) { Start-Sleep -Seconds 1 }
    Check (-not (Test-Path -LiteralPath $Dir)) "the folder $Dir is still there after uninstalling"
    for ($i = 0; $i -lt 30 -and (Test-Path $uninstallKey); $i++) { Start-Sleep -Seconds 1 }
    Check (-not (Test-Path $uninstallKey)) 'the uninstall entry is still there'
}

Step 'install with conv.pillow and the Path task (no update question)'
$dir = Join-Path $w 'apps\XFileConverter'
Check ((Install "/DIR=`"$dir`"", '/COMPONENTS=base,m_conv_pillow', '/TASKS=addpath', '/UPDATE=no') -eq 0) 'the installation failed'
Check (Test-Path (Join-Path $dir 'xfc-cli.exe')) 'no xfc-cli.exe in the folder'
Check (Test-Path $uninstallKey) 'no uninstall entry'
Check (((UserPath) -split ';') -contains $dir) 'the folder is not in the user Path'

Step 'convert PNG -> WebP with the downloaded conv.pillow'
Copy-Item (Join-Path $PSScriptRoot 'sample.png') (Join-Path $w 'in.png')
Check ((Run "$dir\xfc-cli.exe" convert (Join-Path $w 'in.png') -t webp) -eq 0) 'convert failed'
Check (Test-Path (Join-Path $w 'in.webp')) 'no WebP written'
Check ((Run "$dir\xfc-cli.exe" modules check --exit-code) -in 0, 10) 'modules check --exit-code failed'

Step 'a second installation is refused'
$other = Join-Path $w 'other'
Check ((Install "/DIR=`"$other`"", '/UPDATE=no') -ne 0) 'a second installation was not refused'
Check (-not (Test-Path (Join-Path $other 'xfc-cli.exe'))) 'the second installation wrote files'

Step 'uninstall: the folder, the uninstall entry and the Path entry go'
Uninstall $dir
Check (-not (((UserPath) -split ';') -contains $dir)) 'the folder is still in the user Path'

Step 'a folder that is not empty is refused, and its files stay'
$full = Join-Path $w 'full'
New-Item -ItemType Directory -Path $full | Out-Null
Set-Content -Path (Join-Path $full 'mine.txt') -Value 'keep me'
Check ((Install "/DIR=`"$full`"", '/UPDATE=no') -ne 0) 'the installation into a non-empty folder was not refused'
Check (Test-Path (Join-Path $full 'mine.txt')) 'a file in the chosen folder disappeared'
Check (-not (Test-Path (Join-Path $full 'xfc-cli.exe'))) 'files were installed into a non-empty folder'

Step 'install without Path and with updates (the default modules only), then uninstall'
$plain = Join-Path $w 'plain folder'
$before = UserPath
Check ((Install "/DIR=`"$plain`"", '/COMPONENTS=base', '/TASKS=', '/UPDATE=yes') -eq 0) 'the installation failed'
Check ((UserPath) -eq $before) 'the user Path changed without the Path task'
Check ((Run "$plain\xfc-cli.exe" modules check --exit-code) -eq 0) 'not up to date after installing with /UPDATE=yes'
Check ((Run "$plain\xfc-cli.exe" formats) -eq 0) 'xfc-cli formats failed'
Uninstall $plain

Remove-Item -LiteralPath $w -Recurse -Force -ErrorAction SilentlyContinue
Write-Host "`ninstaller smoke test passed"
