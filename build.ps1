param(
    [string]$GameDir = "",
    [string]$ManagedDir = "",
    [string]$BepInExCoreDir = "",
    [string]$CscPath = "",
    [string]$OutDir = "build",
    [switch]$FetchDeps,
    [switch]$Install
)

$ErrorActionPreference = "Stop"

$UnityModulesVersion = "2022.3.62"
$BepInExVersion = "5.4.23.2"

function Find-CscCompiler {
    param([string]$ExplicitPath)

    if ($ExplicitPath) {
        if (-not (Test-Path $ExplicitPath)) {
            throw "Specified csc.exe not found: $ExplicitPath"
        }
        return (Resolve-Path $ExplicitPath).Path
    }

    $candidates = New-Object System.Collections.Generic.List[string]

    $runtimeCsc = Join-Path ([System.Runtime.InteropServices.RuntimeEnvironment]::GetRuntimeDirectory()) "csc.exe"
    if (Test-Path $runtimeCsc) {
        $candidates.Add($runtimeCsc)
    }

    $fx64Root = Join-Path $env:SystemRoot "Microsoft.NET\Framework64"
    if (Test-Path $fx64Root) {
        Get-ChildItem -Path $fx64Root -Directory -Filter "v*" -ErrorAction SilentlyContinue |
            Sort-Object Name -Descending |
            ForEach-Object {
                $p = Join-Path $_.FullName "csc.exe"
                if (Test-Path $p) { $candidates.Add($p) }
            }
    }

    $cmd = Get-Command "csc.exe" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd -and $cmd.Source) {
        $candidates.Add($cmd.Source)
    }

    $vsInstallDir = ${env:ProgramFiles(x86)}
    if ($vsInstallDir) {
        $vswhere = Join-Path $vsInstallDir "Microsoft Visual Studio\Installer\vswhere.exe"
        if (Test-Path $vswhere) {
            $vsInstalls = & $vswhere -latest -products * -requires Microsoft.Component.MSBuild -property installationPath 2>$null
            foreach ($inst in $vsInstalls) {
                if (-not $inst) { continue }
                $roslyn = Get-ChildItem -Path (Join-Path $inst "MSBuild") -Filter "csc.exe" -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($roslyn) { $candidates.Add($roslyn.FullName) }
            }
        }
    }

    $found = $candidates | Select-Object -Unique | Where-Object { Test-Path $_ } | Select-Object -First 1
    if (-not $found) {
        throw "Could not auto-detect csc.exe. Pass -CscPath explicitly."
    }
    return $found
}

function Find-SteamGameDir {
    param(
        [string]$ExplicitDir,
        [string]$AppId,
        [string]$DefaultFolderName,
        [string]$MarkerRelativePath
    )

    if ($ExplicitDir) {
        if (-not (Test-Path (Join-Path $ExplicitDir $MarkerRelativePath))) {
            throw "Game directory invalid (missing '$MarkerRelativePath'): $ExplicitDir"
        }
        return (Resolve-Path $ExplicitDir).Path
    }

    $steamRoots = New-Object System.Collections.Generic.List[string]
    foreach ($reg in @(
        @{ Path = "HKCU:\Software\Valve\Steam"; Name = "SteamPath" },
        @{ Path = "HKLM:\SOFTWARE\WOW6432Node\Valve\Steam"; Name = "InstallPath" },
        @{ Path = "HKLM:\SOFTWARE\Valve\Steam"; Name = "InstallPath" }
    )) {
        $val = (Get-ItemProperty -Path $reg.Path -Name $reg.Name -ErrorAction SilentlyContinue).($reg.Name)
        if ($val -and (Test-Path $val)) {
            $steamRoots.Add([System.IO.Path]::GetFullPath($val))
        }
    }

    foreach ($pf in @(${env:ProgramFiles(x86)}, $env:ProgramFiles)) {
        if (-not $pf) { continue }
        $fallback = Join-Path $pf "Steam"
        if (Test-Path $fallback) {
            $steamRoots.Add([System.IO.Path]::GetFullPath($fallback))
        }
    }

    $libraries = New-Object System.Collections.Generic.List[string]
    foreach ($root in ($steamRoots | Select-Object -Unique)) {
        $libraries.Add($root)
        $vdf = Join-Path $root "steamapps\libraryfolders.vdf"
        if (Test-Path $vdf) {
            $content = Get-Content -Path $vdf -Raw -ErrorAction SilentlyContinue
            foreach ($m in [regex]::Matches($content, '"path"\s+"([^"]+)"')) {
                $libPath = $m.Groups[1].Value -replace '\\\\', '\'
                if ($libPath -and (Test-Path $libPath)) {
                    $libraries.Add([System.IO.Path]::GetFullPath($libPath))
                }
            }
        }
    }

    Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue |
        Where-Object { $_.Root -match '^[A-Z]:\\$' } |
        ForEach-Object {
            foreach ($sub in @("Steam", "SteamLibrary", "Games\Steam", "Program Files (x86)\Steam")) {
                $p = Join-Path $_.Root $sub
                if (Test-Path $p) { $libraries.Add($p) }
            }
        }

    foreach ($lib in ($libraries | Select-Object -Unique)) {
        $acf = Join-Path $lib "steamapps\appmanifest_$AppId.acf"
        if (Test-Path $acf) {
            $acfRaw = Get-Content -Path $acf -Raw -ErrorAction SilentlyContinue
            if ($acfRaw -match '"installdir"\s+"([^"]+)"') {
                $cand = Join-Path $lib ("steamapps\common\" + $matches[1])
                if (Test-Path (Join-Path $cand $MarkerRelativePath)) {
                    return $cand
                }
            }
        }

        $direct = Join-Path $lib ("steamapps\common\" + $DefaultFolderName)
        if (Test-Path (Join-Path $direct $MarkerRelativePath)) {
            return $direct
        }
    }

    throw "Could not auto-detect '$DefaultFolderName' (AppID $AppId). Pass -GameDir explicitly or use -FetchDeps."
}

function Fetch-CIDependencies {
    param([string]$DepsRoot)

    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $unityDir = Join-Path $DepsRoot "unity"
    $bepDir = Join-Path $DepsRoot "bepinex"
    New-Item -ItemType Directory -Path $unityDir, $bepDir -Force | Out-Null

    $unityMarker = Join-Path $unityDir "lib\net45\UnityEngine.CoreModule.dll"
    if (-not (Test-Path $unityMarker)) {
        $nupkgZip = Join-Path $DepsRoot "unityengine.modules.$UnityModulesVersion.zip"
        $unityUrl = "https://nuget.bepinex.dev/v3/package/unityengine.modules/$UnityModulesVersion/unityengine.modules.$UnityModulesVersion.nupkg"
        Write-Host "Downloading UnityEngine.Modules $UnityModulesVersion..."
        Invoke-WebRequest -UseBasicParsing -Uri $unityUrl -OutFile $nupkgZip
        Expand-Archive -Path $nupkgZip -DestinationPath $unityDir -Force
    }

    $bepMarker = Join-Path $bepDir "BepInEx\core\BepInEx.dll"
    if (-not (Test-Path $bepMarker)) {
        $bepZip = Join-Path $DepsRoot "BepInEx_win_x64_$BepInExVersion.zip"
        $bepUrl = "https://github.com/BepInEx/BepInEx/releases/download/v$BepInExVersion/BepInEx_win_x64_$BepInExVersion.zip"
        Write-Host "Downloading BepInEx $BepInExVersion..."
        Invoke-WebRequest -UseBasicParsing -Uri $bepUrl -OutFile $bepZip
        Expand-Archive -Path $bepZip -DestinationPath $bepDir -Force
    }

    return @{
        Managed = (Join-Path $unityDir "lib\net45")
        BepCore = (Join-Path $bepDir "BepInEx\core")
    }
}

$csc = Find-CscCompiler -ExplicitPath $CscPath

if ($FetchDeps) {
    $deps = Fetch-CIDependencies -DepsRoot (Join-Path $PSScriptRoot ".ci-deps")
    if (-not $ManagedDir) { $ManagedDir = $deps.Managed }
    if (-not $BepInExCoreDir) { $BepInExCoreDir = $deps.BepCore }
}

if (-not $ManagedDir -or -not $BepInExCoreDir) {
    $GameDir = Find-SteamGameDir `
        -ExplicitDir $GameDir `
        -AppId "3376690" `
        -DefaultFolderName "THE HOUSE OF THE DEAD 2 Remake" `
        -MarkerRelativePath "THE HOUSE OF THE DEAD 2 Remake_Data\Managed\UnityEngine.CoreModule.dll"

    if (-not $ManagedDir) {
        $ManagedDir = Join-Path $GameDir "THE HOUSE OF THE DEAD 2 Remake_Data\Managed"
    }
    if (-not $BepInExCoreDir) {
        $BepInExCoreDir = Join-Path $GameDir "BepInEx\core"
    }
}

if (-not (Test-Path $BepInExCoreDir)) {
    throw "BepInEx core directory not found at: $BepInExCoreDir (install BepInEx 5 x64 or pass -FetchDeps)"
}

Write-Host "Using csc.exe : $csc"
Write-Host "Using managed : $ManagedDir"
Write-Host "Using BepInEx : $BepInExCoreDir"

$outFull = Join-Path $PSScriptRoot $OutDir
New-Item -ItemType Directory -Path $outFull -Force | Out-Null
$outDll = Join-Path $outFull "Hotd2ShaderWarmupFix.dll"
$srcFile = Join-Path $PSScriptRoot "src\Hotd2ShaderWarmupFix.cs"

$useLocalManagedBcl = Test-Path (Join-Path $ManagedDir "mscorlib.dll")
$cscArgs = New-Object System.Collections.Generic.List[string]
$cscArgs.AddRange([string[]]@("/nologo", "/target:library", "/optimize+", "/nowarn:1684"))

if ($useLocalManagedBcl) {
    $cscArgs.AddRange([string[]]@(
        "/noconfig",
        "/nostdlib",
        "/r:$ManagedDir\mscorlib.dll",
        "/r:$ManagedDir\System.dll",
        "/r:$ManagedDir\System.Core.dll",
        "/r:$ManagedDir\netstandard.dll"
    ))
} else {
    $fxDir = Join-Path $env:SystemRoot "Microsoft.NET\Framework64\v4.0.30319"
    $nsDll = Join-Path $fxDir "netstandard.dll"
    if (Test-Path $nsDll) {
        $cscArgs.Add("/r:$nsDll")
    }
}

$cscArgs.AddRange([string[]]@(
    "/r:$BepInExCoreDir\BepInEx.dll",
    "/r:$BepInExCoreDir\0Harmony.dll",
    "/r:$ManagedDir\UnityEngine.dll",
    "/r:$ManagedDir\UnityEngine.CoreModule.dll",
    "/out:$outDll",
    "$srcFile"
))

& $csc @cscArgs
if ($LASTEXITCODE -ne 0) {
    throw "Compilation failed with exit code $LASTEXITCODE"
}

Write-Host "Built: $outDll"

if ($Install) {
    if (-not $GameDir) {
        $GameDir = Find-SteamGameDir `
            -ExplicitDir "" `
            -AppId "3376690" `
            -DefaultFolderName "THE HOUSE OF THE DEAD 2 Remake" `
            -MarkerRelativePath "THE HOUSE OF THE DEAD 2 Remake_Data\Managed\UnityEngine.CoreModule.dll"
    }
    $pluginsDir = Join-Path $GameDir "BepInEx\plugins"
    New-Item -ItemType Directory -Path $pluginsDir -Force | Out-Null
    $dest = Join-Path $pluginsDir "Hotd2ShaderWarmupFix.dll"
    Copy-Item -Path $outDll -Destination $dest -Force
    Write-Host "Installed: $dest"
}
