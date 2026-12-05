# 🧟 HOTD2-Remake-AMD-TDR-Fix

[![Build](https://github.com/IPOleksenko/HOTD2-Remake-AMD-TDR-Fix/actions/workflows/build.yml/badge.svg)](https://github.com/IPOleksenko/HOTD2-Remake-AMD-TDR-Fix/actions/workflows/build.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](./LICENSE)
[![BepInEx](https://img.shields.io/badge/BepInEx-5.4.23.2-orange.svg)](https://github.com/BepInEx/BepInEx/releases/tag/v5.4.23.2)

A lightweight BepInEx 5 plugin for **THE HOUSE OF THE DEAD 2: Remake** (Steam AppID `3376690`, Unity `2022.3.62f3` HDRP) that fixes startup freezes, GPU driver timeouts (TDR), and Direct3D 11 `0x887A0005` Unity crashes on Windows.

---

## 🚨 Problems Fixed

This plugin resolves the following startup and rendering failures:

- **Freeze or Crash During Startup**: Game stalls indefinitely or crashes while initializing the Main Menu (`UnityCrashHandler64.exe`).
- **AMD Driver Timeout Dialog**: *"AMD software detected that a driver timeout has occurred on your system"*.
- **Windows GPU Watchdog Reset (`TDR`)**: Exceeding the Windows WDDM GPU Timeout Detection and Recovery limit (`LiveKernelEvent 141` / `WATCHDOG` hardware errors).
- **Direct3D 11 Device Removal (`0x887A0005`)**: Prevents `DXGI_ERROR_DEVICE_REMOVED` resets and cascading `Player.log` errors:
  - `D3D11: Failed to create RenderTexture (..., error 0x887a0005)`
  - `WindowsVideoMedia error 0x887a0005 ... Context: Failed opening shared handle with ID3D11Device`

---

## 🔍 Root Cause

On affected Windows systems — particularly on AMD Radeon GPUs (integrated or discrete, across Windows and driver versions) — compiling large HDRP shader batches in one step can exceed Windows WDDM's 2-second GPU Timeout Detection and Recovery (TDR) threshold:

1. Unlike the first remake (`Unity 2020.3`), **THE HOUSE OF THE DEAD 2: Remake** (`Unity 2022.3.62f3`) warms shaders via `MP_ShaderCollectionWarmUper+<Start>d__1.MoveNext`, calling `ShaderVariantCollection.WarmUpProgressively(100)` on `variantCollection_MainHDRP` (`748` shader variants across `82` shaders).
2. Warming up `100` HDRP shader variants in a single frame batch stalls the GPU driver past the 2-second WDDM TDR threshold (`LiveKernelEvent 141` / `WATCHDOG` dump).
3. Once Windows resets the Direct3D 11 device (`0x887A0005`), Unity loses access to render targets and media playback handles, resulting in a freeze or crash during Main Menu initialization.

---

## 🛠️ How the Fix Works

Instead of modifying any original game files (`Assembly-CSharp.dll`, `boot.config`, or assets), `Hotd2ShaderWarmupFix.dll` uses **BepInEx 5 + Harmony** to intercept batched shader warmup in memory:

| Patched Method | Action | Reason |
| --- | --- | --- |
| `UnityEngine.ShaderVariantCollection.WarmUpProgressively(int)` | Sets `__result = true`, returns `false` | Skips `step=100` HDRP warmup batches (`variantCollection_MainHDRP`, 748 variants) while returning `true` so `MP_ShaderCollectionWarmUper` finishes cleanly without an infinite coroutine loop. |
| `UnityEngine.ShaderVariantCollection.WarmUp()` | Skipped (`return false`) | Guards against any synchronous collection warmup calls in later stages. |
| `UnityEngine.Shader.WarmupAllShaders()` | Skipped (`return false`) | Guards against synchronous full-shader warmup calls on scene loads. |

Unity then compiles only the shader variants actually needed per frame on demand, and the GPU driver caches them automatically (for example in `%LOCALAPPDATA%\AMD\DxCache` on AMD drivers).

### ⚖️ Trade-offs & Notes
- Original game binaries and Steam depot files remain completely untouched; Steam **"Verify integrity of game files"** will not overwrite or flag the mod.
- Because shader warmup is deferred to first draw, you may notice brief micro-stutters the first time a new scene or effect renders until your GPU shader cache is populated.

---

## 📦 Requirements

- **THE HOUSE OF THE DEAD 2: Remake** (Steam PC / Mono x64 build, Unity `2022.3.62f3`)
- **[BepInEx 5.4.23.2 (win_x64)](https://github.com/BepInEx/BepInEx/releases/tag/v5.4.23.2)**
- Windows (64-bit) with Direct3D 11
- *(Building from source only)* Windows C# compiler (`csc.exe` from `.NET Framework 4+` or Visual Studio Build Tools — auto-detected by `build.ps1`)

---

## 🚀 Installation (Players)

1. Download **BepInEx `5.4.23.2` (`BepInEx_win_x64_5.4.23.2.zip`)** from the official GitHub releases page:
   https://github.com/BepInEx/BepInEx/releases/download/v5.4.23.2/BepInEx_win_x64_5.4.23.2.zip
2. Extract BepInEx directly into your game root folder (`<SteamLibrary>\steamapps\common\THE HOUSE OF THE DEAD 2 Remake\`), alongside `THE HOUSE OF THE DEAD 2 Remake.exe`.
3. Download the latest `HOTD2-Remake-AMD-TDR-Fix-windows-x64-*.zip` from **[Releases](https://github.com/IPOleksenko/HOTD2-Remake-AMD-TDR-Fix/releases)** and extract `BepInEx\plugins\Hotd2ShaderWarmupFix.dll` into the game folder *(or build it from source with `.\build.ps1 -Install`)*.
4. Launch the game once to generate `BepInEx\config\BepInEx.cfg`, then open `BepInEx\config\BepInEx.cfg` and set:
   - Under `[Chainloader]`: `HideManagerGameObject = true` (recommended for Unity `2022.3` scene loads)
   - Under `[Logging.Console]`: `Enabled = false` (default, keeps console window hidden)
5. Launch the game normally through Steam. You can confirm the plugin is active in `BepInEx\LogOutput.log`:
   ```text
   [Info   :HOTD2 Remake AMD TDR Fix] Loaded HOTD2 Remake AMD TDR Fix (skipping shader collection warmup).
   [Info   :HOTD2 Remake AMD TDR Fix] Skipped ShaderVariantCollection.WarmUpProgressively(variantCollection_MainHDRP, step=100, variants=748).
   ```

### 🧹 Uninstallation
Delete `winhttp.dll`, `doorstop_config.ini`, `.doorstop_version`, `changelog.txt`, and the `BepInEx\` folder from the game directory.

---

## ⚙️ Compilation Commands

### 🔨 Build Commands

#### Build DLL Only (`./build.ps1`)
Auto-detects `csc.exe` and the Steam installation directory (via Windows Registry + `libraryfolders.vdf` + `appmanifest_3376690.acf`), then compiles `src/Hotd2ShaderWarmupFix.cs` into `build\Hotd2ShaderWarmupFix.dll`:
```powershell
.\build.ps1
```

#### Build and Install into Steam Game Folder (`./build.ps1 -Install`)
Compiles `build\Hotd2ShaderWarmupFix.dll` and copies it straight to `<GameDir>\BepInEx\plugins\`:
```powershell
.\build.ps1 -Install
```

#### Build without Local Game Files (`./build.ps1 -FetchDeps`)
Downloads `UnityEngine.Modules` (`2022.3.62`) and `BepInEx` (`5.4.23.2`) into `.ci-deps/` and compiles without requiring Steam or local game files (also used by GitHub Actions CI):
```powershell
.\build.ps1 -FetchDeps
```

#### Custom Game or Compiler Path
Pass `-GameDir`, `-ManagedDir`, `-BepInExCoreDir`, or `-CscPath` to override auto-detection:
```powershell
.\build.ps1 -GameDir "<PathToGame>" -CscPath "<PathToCscExe>" -Install
```

---

## 🤖 GitHub Actions CI

The workflow in [.github/workflows/build.yml](.github/workflows/build.yml) automatically builds `Hotd2ShaderWarmupFix.dll` on `windows-latest` using `.\build.ps1 -FetchDeps` for every push/PR to `main`, uploads a packaged ZIP artifact, and publishes the latest release on pushes to `main`.

---

## 📂 Project Structure

```text
HOTD2-Remake-AMD-TDR-Fix/
├── .github/
│   └── workflows/
│       └── build.yml            # GitHub Actions CI & release workflow
├── src/
│   └── Hotd2ShaderWarmupFix.cs  # BepInEx + Harmony plugin source
├── build.ps1                    # Local & CI csc.exe build/install script
├── .gitignore
├── LICENSE
└── README.md
```

---

## 🧑‍💻 Authors

- [IPOleksenko](https://github.com/IPOleksenko) (owner) — Developer and creator of the idea.

---

# 📜 License

This project is licensed under the [MIT License][license].

[license]: ./LICENSE
