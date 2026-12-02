# MultiShip dev setup

`setup-dev.ps1` checks (read-only first) and prepares the Windows toolchain for building both
**MultiShip** (server) and **ShipwreckCombo** (SoH fork with the MultiShip client).

```powershell
powershell -ExecutionPolicy Bypass -File ShipwreckCombo\scripts\multiship\setup-dev.ps1
```

It checks git/python/winget, resolves CMake (installs `Kitware.CMake` via winget, user scope, if missing),
detects Visual Studio installs with vswhere (C++ x64 toolset v143/v145, Windows SDK), picks the CMake generator
(`Visual Studio 18 2026` > `Visual Studio 17 2022` > Ninja), validates the MultiShip preset, initializes the
ShipwreckCombo submodules (`git submodule update --init --recursive`, large) and prints a green/red checklist plus
the configure commands. Exit code 0 = ready, 1 = something left to do.

Anything needing admin rights is printed as **USER ACTION**, e.g. the VS C++ workload:

```powershell
# elevated PowerShell
& "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\setup.exe" modify --installPath "C:\Program Files\Microsoft Visual Studio\18\Community" --add Microsoft.VisualStudio.Workload.NativeDesktop --includeRecommended
```

Switches: `-SkipSubmodules`, `-SkipInstall` (no winget install), `-InstallVsWorkload` (run the VS Installer; only when elevated).
The script never changes submodule pointers and is safe to re-run.

## Configure commands

MultiShip (presets: `windows-x64` = VS 2026, `windows-x64-vs2022` = fallback):

```powershell
cd MultiShip
cmake --preset windows-x64
cmake --build --preset windows-x64-release
```

ShipwreckCombo (VS 2026 uses toolset v145; for VS 2022 use `-G "Visual Studio 17 2022" -T v143`):

```powershell
cd ShipwreckCombo
cmake -S . -B build/x64 -G "Visual Studio 18 2026" -A x64 -T v145 -DENABLE_MULTISHIP=ON
cmake --build build/x64 --config Release
```

Build trees, ROMs and `.o2r` files must never be committed.
