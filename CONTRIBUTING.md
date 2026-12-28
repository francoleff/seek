# Contributing to Seek

Thanks for helping improve Seek. Bug reports, documentation fixes, and pull requests are welcome.

By participating, you agree to follow the [Code of Conduct](CODE_OF_CONDUCT.md). Report security issues privately as described in [SECURITY.md](SECURITY.md).

## Prerequisites

- [Blood](https://github.com/anomalyco/blood) `0.0.25` (the version pinned by this repository)
- Git

### macOS

- Mac (Apple Silicon or Intel)
- macOS 15 or later
- Xcode Command Line Tools / Xcode with the macOS SDK

Install Blood:

```sh
curl -fsSLO https://github.com/anomalyco/blood/raw/HEAD/tools/install/install.sh &&
  sh install.sh --version 0.0.25
export PATH="$HOME/.blood/bin:$PATH"
blood --version
```

### Windows

Windows support is experimental and depends on the native `x86_64-pc-windows-msvc` build. You need:

- Windows 10/11 x86-64
- Visual Studio Build Tools with the C++ desktop workload and a Windows SDK
- LLVM/Clang 16+ and `lld-link.exe`
- Blood `0.0.25` from the `windows-x86_64` release archive

```powershell
Invoke-WebRequest https://raw.githubusercontent.com/anomalyco/blood/v0.0.25/tools/install/install.ps1 -OutFile install.ps1
pwsh -File install.ps1 -Version 0.0.25
blood --version
```

The installer downloads and verifies `blood-0.0.25-windows-x86_64.zip`.

See Blood's [Windows guide](https://github.com/anomalyco/blood/blob/v0.0.25/docs/windows-bootstrap.md) for toolchain details.

## Setup

```sh
git clone https://github.com/francoleff/seek.git
cd seek
```

## Tests

From the repository root:

```sh
blood check
blood test
```

The suite covers URL/search resolution, tab/space/profile state, snapshots, settings, persistence, importers/exporters, RSS/Atom parsing, content-blocking rules, and per-site CSS/developer flags.

## Build

### macOS

```sh
./build.sh
open build/Seek.app
```

`build.sh` locks packages, runs `blood check` and `blood test`, and compiles a Universal `build/Seek.app`.

Smoke-launch the window briefly:

```sh
SEEK_SMOKE=1 ./build/Seek.app/Contents/MacOS/Seek
```

### Windows

When `build.ps1` is present:

```powershell
.\build.ps1
```

That script builds `Seek.exe`. Until native Windows support lands, use `blood check` and `blood test` for the Blood packages.

## Pull requests

1. Fork the repository and create a branch from `main`.
2. Keep changes focused. Match the existing Blood style in `pkg/` and `app/`.
3. Add or update tests for behavior changes.
4. Run `blood check` and `blood test`. On macOS, also run `./build.sh`. On Windows, run `.\build.ps1` when that script is present.
5. Open a pull request against `main` and describe the change, the platforms you tested, and any UI impact.

CI runs the same Blood `0.0.25` checks on macOS and Windows for every pull request.

## Project layout

See [README.md](README.md#architecture) for the package map and [PARITY.md](PARITY.md) for the Search-to-Seek feature status.
