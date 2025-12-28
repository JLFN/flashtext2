# PRIMP Build Scripts

Build scripts for creating Python wheels from the PRIMP Rust extension.

## Quick Start

```bash
# Linux/WSL
./build.sh

# macOS
./build-macos.sh
```

## Scripts

| Script | Platform | Description |
|--------|----------|-------------|
| `build.sh` | Linux | Builds for x86_64 and ARM64 Linux with cross-compilation support |
| `build-macos.sh` | macOS | Builds for Intel and Apple Silicon Macs |

---

## Linux Build (`build.sh`)

### Supported Targets

| Platform | Rust Target |
|----------|-------------|
| `x64` | `x86_64-unknown-linux-gnu` |
| `arm64` | `aarch64-unknown-linux-gnu` |

### Usage

```bash
# Native build (auto-detect)
./build.sh

# Specify platform
./build.sh -p x64
./build.sh -p arm64

# Release with artifacts
./build.sh -c Release --artifacts

# Clean build
./build.sh --clean
```

### Cross-Compilation Prerequisites

```bash
# x64 → arm64
sudo apt-get install gcc-aarch64-linux-gnu

# arm64 → x64
sudo apt-get install gcc-x86-64-linux-gnu
```

---

## macOS Build (`build-macos.sh`)

### Supported Targets

| Platform | Rust Target | Min macOS |
|----------|-------------|-----------|
| `x64` | `x86_64-apple-darwin` | 10.12 |
| `arm64` | `aarch64-apple-darwin` | 11.0 |

### Usage

```bash
# Auto-detect architecture
./build-macos.sh

# Specify platform
./build-macos.sh -p arm64    # Apple Silicon
./build-macos.sh -p x64      # Intel Mac

# Clean build with artifacts
./build-macos.sh --clean --artifacts
```

### Prerequisites

```bash
# Install Xcode Command Line Tools
xcode-select --install

# Optional: Homebrew dependencies
brew install cmake llvm
```

---

## Common Options

| Option | Description | Default |
|--------|-------------|---------|
| `-c, --configuration` | `Debug` or `Release` | `Release` |
| `-p, --platform` | Target platform | Auto-detect |
| `-v, --python-version` | Python version (3.11+) | Auto-detect |
| `--clean` | Clean before building | `false` |
| `--coverage` | Enable test coverage | `false` |
| `--artifacts` | Collect build artifacts | `false` |
| `--verbose` | Verbose output | `false` |
| `--fail-fast` | Stop on first test failure | `false` |
| `-h, --help` | Show help | - |

## Output

- **Wheels**: `target/wheels/*.whl`
- **Artifacts**: `artifacts/` (when `--artifacts` is used)
- **Reports**: `build-output/`

## Requirements

- **Python**: 3.11+
- **Rust**: Latest stable (auto-installed)
- **maturin**: 1.5.0+ (auto-installed in venv)
