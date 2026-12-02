<#
.SYNOPSIS
  Verifies/prepares the Windows toolchain needed to configure and build MultiShip and ShipwreckCombo.

.DESCRIPTION
  Read-only checks first; changes only where noted:
    - installs CMake via winget (user scope) when missing
    - runs `git submodule update --init --recursive` in ShipwreckCombo when submodules are missing
    - runs the Visual Studio Installer modify command ONLY with -InstallVsWorkload AND an elevated shell;
      otherwise the exact command is printed as a USER ACTION.
  Never changes submodule pointers. Idempotent. Exit code 0 = everything ready, 1 = something to do.

.PARAMETER SkipSubmodules   Do not init submodules (only report their state).
.PARAMETER SkipInstall      Do not install anything (CMake); report only.
.PARAMETER InstallVsWorkload Run the VS Installer modify command if this shell is elevated.
#>
[CmdletBinding()]
param(
    [switch]$SkipSubmodules,
    [switch]$SkipInstall,
    [switch]$InstallVsWorkload
)

$ErrorActionPreference = 'Continue'
$script:Results = New-Object System.Collections.ArrayList
$script:UserActions = New-Object System.Collections.ArrayList

function Add-Result([string]$Name, [bool]$Ok, [string]$Detail) {
    [void]$script:Results.Add([pscustomobject]@{ Name = $Name; Ok = $Ok; Detail = $Detail })
}
function Add-UserAction([string]$Text) { [void]$script:UserActions.Add($Text) }

# Paths: script lives in <root>/ShipwreckCombo/scripts/multiship
$ShipwreckDir = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$ProjectRoot  = Split-Path $ShipwreckDir -Parent
$MultiShipDir = Join-Path $ProjectRoot 'MultiShip'
$PresetsFile  = Join-Path $MultiShipDir 'CMakePresets.json'

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

Write-Host "Project root : $ProjectRoot"
Write-Host "ShipwreckCombo: $ShipwreckDir"
Write-Host "MultiShip     : $MultiShipDir"
Write-Host "Elevated      : $isAdmin"
Write-Host ''

# ---- basic tools -----------------------------------------------------------
$git = Get-Command git -ErrorAction SilentlyContinue
Add-Result 'git' ([bool]$git) $(if ($git) { (& git --version) } else { 'not found (winget install Git.Git)' })
$py = Get-Command python -ErrorAction SilentlyContinue
if (-not $py) { $py = Get-Command py -ErrorAction SilentlyContinue }
Add-Result 'python 3' ([bool]$py) $(if ($py) { (& $py.Source --version 2>&1 | Out-String).Trim() } else { 'not found (winget install Python.Python.3.12)' })
$winget = Get-Command winget -ErrorAction SilentlyContinue
Add-Result 'winget' ([bool]$winget) $(if ($winget) { $winget.Source } else { 'not found (only needed for installing CMake)' })

# ---- CMake -----------------------------------------------------------------
function Find-CMake {
    $c = Get-Command cmake -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    $cands = @(
        (Get-ChildItem "$env:LOCALAPPDATA\Microsoft\WinGet\Packages" -Filter cmake.exe -Recurse -ErrorAction SilentlyContinue | Select-Object -ExpandProperty FullName),
        "$env:ProgramFiles\CMake\bin\cmake.exe",
        "$env:LOCALAPPDATA\Programs\CMake\bin\cmake.exe"
    )
    foreach ($p in $cands) { if ($p -and (Test-Path $p)) { return $p } }
    return $null
}
$cmake = Find-CMake
if (-not $cmake -and -not $SkipInstall -and $winget) {
    Write-Host 'Installing CMake via winget (user scope)...'
    & winget install --id Kitware.CMake -e --scope user --accept-package-agreements --accept-source-agreements | Out-Host
    $cmake = Find-CMake
}
$cmakeGenerators = ''
if ($cmake) {
    $ver = (& $cmake --version | Select-Object -First 1)
    $cmakeGenerators = (& $cmake --help | Out-String)
    # Make `cmake` resolvable for the rest of this session
    $env:Path = (Split-Path $cmake -Parent) + ';' + $env:Path
    Add-Result 'cmake' $true "$cmake ($ver)"
} else {
    Add-Result 'cmake' $false 'not found'
    Add-UserAction 'Install CMake: winget install --id Kitware.CMake -e --scope user (then open a new shell)'
}

# ---- Visual Studio ---------------------------------------------------------
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
$vsInstalls = @()
if (Test-Path $vswhere) {
    $vsInstalls = @(& $vswhere -all -prerelease -products * -include packages -format json | ConvertFrom-Json)
}
Add-Result 'vswhere' (Test-Path $vswhere) $(if (Test-Path $vswhere) { $vswhere } else { 'Visual Studio Installer not found' })

$usable = @()   # installs with C++ toolset
foreach ($vs in $vsInstalls) {
    $major = [int]($vs.installationVersion.Split('.')[0])
    $path = $vs.installationPath
    $ids = @($vs.packages | ForEach-Object { $_.id })
    $hasVc  = $ids -contains 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64'
    $hasSdk = [bool]($ids | Where-Object { $_ -match '^Microsoft\.VisualStudio\.Component\.Windows(10|11)SDK' })
    $hasCm  = $ids -contains 'Microsoft.VisualStudio.Component.VC.CMake.Project'
    $toolset = ''
    $msvcDir = Join-Path $path 'VC\Tools\MSVC'
    if (Test-Path $msvcDir) {
        $latest = Get-ChildItem $msvcDir -Directory | Sort-Object Name | Select-Object -Last 1
        if ($latest) {
            $mm = [version]$latest.Name
            $toolset = if ($mm.Minor -ge 50) { "v145 ($($latest.Name))" } elseif ($mm.Minor -ge 30) { "v143 ($($latest.Name))" } else { "v14x ($($latest.Name))" }
        }
    }
    $label = "VS $major ($($vs.installationVersion))"
    Add-Result "$label C++ x64 toolset" ($hasVc -and [bool]$toolset) $(if ($toolset) { $toolset } else { 'missing - Desktop development with C++ workload not installed' })
    Add-Result "$label Windows SDK" $hasSdk $(if ($hasSdk) { 'present' } else { 'missing' })
    Add-Result "$label VS CMake component (optional)" $true $(if ($hasCm) { 'present' } else { 'absent (standalone cmake is used)' })
    if ($hasVc -and $hasSdk -and $toolset) { $usable += [pscustomobject]@{ Major = $major; Path = $path } }
    else {
        $setup = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\setup.exe'
        $cmd = "& `"$setup`" modify --installPath `"$path`" --add Microsoft.VisualStudio.Workload.NativeDesktop --includeRecommended"
        if ($InstallVsWorkload -and $isAdmin) {
            Write-Host "Running VS Installer (elevated): $cmd"
            Invoke-Expression "$cmd --passive --norestart"
            Add-UserAction 'VS Installer was started; re-run this script when it has finished.'
        } else {
            Add-UserAction "Install the C++ workload (needs admin/UAC). In an ELEVATED PowerShell run:`n    $cmd`n  (or: Visual Studio Installer > Modify > 'Desktop development with C++'; add -InstallVsWorkload from an elevated shell to let this script do it)"
        }
    }
}
if ($vsInstalls.Count -eq 0) { Add-UserAction 'No Visual Studio found: winget install Microsoft.VisualStudio.2022.Community (elevated) and add the C++ workload.' }

# ---- Generator decision ----------------------------------------------------
$generator = $null; $generatorNote = ''
if ($cmake -and $usable.Count -gt 0) {
    $order = @(
        @{ Major = 18; Gen = 'Visual Studio 18 2026' },
        @{ Major = 17; Gen = 'Visual Studio 17 2022' }
    )
    foreach ($o in $order) {
        if ($usable | Where-Object { $_.Major -eq $o.Major }) {
            if ($cmakeGenerators -match [regex]::Escape($o.Gen)) { $generator = $o.Gen; break }
        }
    }
    if (-not $generator -and (Get-Command ninja -ErrorAction SilentlyContinue)) {
        $generator = 'Ninja'; $generatorNote = ' (run from a VS Developer shell / after vcvars64.bat)'
    }
}
Add-Result 'CMake generator' ([bool]$generator) $(if ($generator) { "$generator$generatorNote" } else { 'none usable until the C++ workload and CMake are present' })

# ---- MultiShip preset ------------------------------------------------------
if (Test-Path $PresetsFile) {
    $presets = Get-Content $PresetsFile -Raw | ConvertFrom-Json
    $primary = $presets.configurePresets | Where-Object { $_.name -eq 'windows-x64' }
    $present = [bool]$primary
    $supported = $present -and $cmake -and ($cmakeGenerators -match [regex]::Escape($primary.generator))
    $matchesVs = $present -and $generator -and ($primary.generator -eq $generator)
    Add-Result 'MultiShip preset windows-x64' ($supported -and $matchesVs) $(if ($present) { "generator '$($primary.generator)'" + $(if (-not $supported) { ' (not supported by this CMake)' } elseif (-not $matchesVs) { " (differs from detected '$generator')" } else { '' }) } else { 'preset missing' })
} else {
    Add-Result 'MultiShip preset windows-x64' $false "not found: $PresetsFile"
}

# ---- Submodules ------------------------------------------------------------
if ($git) {
    $st = @(& git -C $ShipwreckDir submodule status)
    if (($st | Where-Object { $_ -match '^-' }).Count -gt 0 -and -not $SkipSubmodules) {
        Write-Host 'Initializing ShipwreckCombo submodules (large download)...'
        & git -C $ShipwreckDir submodule update --init --recursive | Out-Host
        $st = @(& git -C $ShipwreckDir submodule status)
    }
    $missing = @($st | Where-Object { $_ -match '^-' })
    $drift = @($st | Where-Object { $_ -match '^\+' })
    Add-Result 'ShipwreckCombo submodules initialized' ($missing.Count -eq 0) $(if ($missing.Count -eq 0) { "$($st.Count) submodules" } else { ($missing -join '; ') })
    Add-Result 'Submodule pointers unchanged' ($drift.Count -eq 0) $(if ($drift.Count -eq 0) { 'ok' } else { ($drift -join '; ') })
}

# ---- Checklist -------------------------------------------------------------
Write-Host ''
Write-Host '=== Checklist ===' -ForegroundColor Cyan
foreach ($r in $script:Results) {
    if ($r.Ok) { Write-Host ('[ OK ] {0,-42} {1}' -f $r.Name, $r.Detail) -ForegroundColor Green }
    else       { Write-Host ('[FAIL] {0,-42} {1}' -f $r.Name, $r.Detail) -ForegroundColor Red }
}

if ($generator) {
    Write-Host ''
    Write-Host '=== Configure commands ===' -ForegroundColor Cyan
    Write-Host "MultiShip (preset; edit CMakePresets.json if the generator differs from '$generator'):"
    Write-Host "  cd `"$MultiShipDir`""
    Write-Host '  cmake --preset windows-x64'
    Write-Host '  cmake --build --preset windows-x64-release'
    Write-Host 'ShipwreckCombo:'
    if ($generator -like 'Visual Studio*') {
        $toolsetArg = if ($generator -like '*2026*') { '-T v145' } else { '-T v143' }
        Write-Host "  cd `"$ShipwreckDir`""
        Write-Host "  cmake -S . -B build/x64 -G `"$generator`" -A x64 $toolsetArg -DENABLE_MULTISHIP=ON"
        Write-Host '  cmake --build build/x64 --target GenerateSohOtr   # needs oot.o2r / ROM'
        Write-Host '  cmake --build build/x64 --config Release'
    } else {
        Write-Host "  cmake -S . -B build/x64 -G Ninja -DCMAKE_BUILD_TYPE=Release -DENABLE_MULTISHIP=ON"
    }
}

if ($script:UserActions.Count -gt 0) {
    Write-Host ''
    Write-Host '=== USER ACTION REQUIRED ===' -ForegroundColor Yellow
    $i = 1
    foreach ($a in $script:UserActions) { Write-Host "$i. $a" -ForegroundColor Yellow; $i++ }
}

$failed = @($script:Results | Where-Object { -not $_.Ok }).Count
Write-Host ''
if ($failed -eq 0) { Write-Host 'All checks passed.' -ForegroundColor Green; exit 0 }
else { Write-Host "$failed check(s) failed." -ForegroundColor Red; exit 1 }
