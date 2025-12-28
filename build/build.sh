#!/bin/bash

# PRIMP CI/CD Build Script - GitHub Actions Style with Linux Cross-Compilation
set -euo pipefail

# Default values
CONFIGURATION="Release"
PLATFORM="x64"
CLEAN=false
COVERAGE=false
ARTIFACTS=false
VERBOSE=false
FAIL_FAST=false
OUTPUT_DIR="build-output"
ARTIFACTS_DIR="artifacts"

# Colors for output
readonly RED='\033[0;31m'
readonly GREEN='\033[0;32m'
readonly YELLOW='\033[1;33m'
readonly BLUE='\033[0;34m'
readonly CYAN='\033[0;36m'
readonly WHITE='\033[1;37m'
readonly GRAY='\033[0;37m'
readonly NC='\033[0m' # No Color

# Global variables
BUILD_START_TIME=$(date -u +"%Y-%m-%d %H:%M:%S UTC")
BUILD_START_EPOCH=$(date +%s)
declare -A TEST_RESULTS=(
    [total]=0
    [passed]=0
    [failed]=0
    [skipped]=0
)
declare -a TEST_ERRORS=()

# Utility functions
command_exists() {
    command -v "$1" >/dev/null 2>&1
}

# Platform to Rust target mapping (Linux only)
get_rust_target() {
    local platform="$1"
    case "$platform" in
        "x64")
            echo "x86_64-unknown-linux-gnu"
            ;;
        "arm64")
            echo "aarch64-unknown-linux-gnu"
            ;;
        *)
            echo "unknown"
            return 1
            ;;
    esac
}

# Get current platform
get_current_platform() {
    local arch
    arch=$(uname -m)
    case "$arch" in
        "x86_64")
            echo "x64"
            ;;
        "aarch64"|"arm64")
            echo "arm64"
            ;;
        *)
            echo "unknown"
            ;;
    esac
}

auto_detect_python_version() {
    local candidates=(
        "python3.13" "python3.12" "python3.11"
        "python3" "python"
    )
    
    for cmd in "${candidates[@]}"; do
        if command_exists "$cmd"; then
            local version
            version=$("$cmd" --version 2>&1 | grep -oE '[0-9]+\.[0-9]+' | head -1)
            if [[ -n "$version" ]]; then
                # Check if version meets minimum requirement (3.11+)
                local major minor
                major=$(echo "$version" | cut -d. -f1)
                minor=$(echo "$version" | cut -d. -f2)
                
                if [[ "$major" -eq 3 && "$minor" -ge 11 ]] || [[ "$major" -gt 3 ]]; then
                    echo "$version"
                    return 0
                fi
            fi
        fi
    done
    
    # Fallback to 3.11 if nothing suitable found
    echo "3.11"
}

# Auto-detect Python version
PYTHON_VERSION=$(auto_detect_python_version)

# Parse command line arguments
usage() {
    cat << EOF
Usage: $0 [OPTIONS]

Options:
    -c, --configuration CONF    Build configuration (Debug|Release) [default: Release]
    -p, --platform PLAT         Platform (x64|arm64) [default: x64]
    -v, --python-version VER    Python version (minimum: 3.11) [default: auto-detected]
    --clean                     Clean build artifacts before building
    --coverage                  Enable code coverage reporting
    --artifacts                 Collect build artifacts
    --verbose                   Enable verbose output
    --fail-fast                 Stop on first test failure
    --output-dir DIR            Output directory [default: build-output]
    --artifacts-dir DIR         Artifacts directory [default: artifacts]
    -h, --help                  Show this help message

Linux Cross-Compilation Examples:
    $0 -p arm64                 # Cross-compile for ARM64 Linux
    $0 -p x64                   # Compile for x86_64 Linux  
    $0 -p arm64 --clean         # Clean build for ARM64 Linux

Supported Linux Platforms:
    x64    - x86_64 Linux (x86_64-unknown-linux-gnu)
    arm64  - ARM64 Linux (aarch64-unknown-linux-gnu)

Prerequisites for Cross-Compilation:
    x64 -> arm64: gcc-aarch64-linux-gnu
    arm64 -> x64: gcc-x86-64-linux-gnu
EOF
}

# Parse arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        -c|--configuration)
            CONFIGURATION="$2"
            if [[ ! "$CONFIGURATION" =~ ^(Debug|Release)$ ]]; then
                echo -e "${RED}Error: Invalid configuration '$CONFIGURATION'. Must be Debug or Release.${NC}" >&2
                exit 1
            fi
            shift 2
            ;;
        -p|--platform)
            PLATFORM="$2"
            if [[ ! "$PLATFORM" =~ ^(x64|arm64)$ ]]; then
                echo -e "${RED}Error: Invalid platform '$PLATFORM'. Must be x64 or arm64 (Linux targets only).${NC}" >&2
                exit 1
            fi
            shift 2
            ;;
        -v|--python-version)
            PYTHON_VERSION="$2"
            # Validate format (x.y) and minimum version (3.11+)
            if [[ ! "$PYTHON_VERSION" =~ ^[0-9]+\.[0-9]+$ ]]; then
                echo -e "${RED}Error: Invalid Python version format '$PYTHON_VERSION'. Use format like '3.11' or '3.12'.${NC}" >&2
                exit 1
            fi
            
            major=$(echo "$PYTHON_VERSION" | cut -d. -f1)
            minor=$(echo "$PYTHON_VERSION" | cut -d. -f2)
            
            if [[ "$major" -lt 3 ]] || [[ "$major" -eq 3 && "$minor" -lt 11 ]]; then
                echo -e "${RED}Error: Python version '$PYTHON_VERSION' is too old. Minimum required: 3.11${NC}" >&2
                exit 1
            fi
            shift 2
            ;;
        --clean)
            CLEAN=true
            shift
            ;;
        --coverage)
            COVERAGE=true
            shift
            ;;
        --artifacts)
            ARTIFACTS=true
            shift
            ;;
        --verbose)
            VERBOSE=true
            shift
            ;;
        --fail-fast)
            FAIL_FAST=true
            shift
            ;;
        --output-dir)
            OUTPUT_DIR="$2"
            shift 2
            ;;
        --artifacts-dir)
            ARTIFACTS_DIR="$2"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo -e "${RED}Error: Unknown option '$1'${NC}" >&2
            usage >&2
            exit 1
            ;;
    esac
done

# Initialize directories
PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VENV_PATH="$PROJECT_ROOT/venv"
PYTHON_BIN="$VENV_PATH/bin/python"
MATURIN_BIN="$VENV_PATH/bin/maturin"
WHEELS_DIR="$PROJECT_ROOT/target/wheels"
OUTPUT_PATH="$PROJECT_ROOT/$OUTPUT_DIR"
ARTIFACTS_PATH="$PROJECT_ROOT/$ARTIFACTS_DIR"
DEP_DIR="$PROJECT_ROOT/../../dep"

# Create output directories
mkdir -p "$OUTPUT_PATH" "$ARTIFACTS_PATH" "$DEP_DIR"

# Logging functions
write_section() {
    local title="$1"
    local line=$(printf '=%.0s' {1..80})
    echo -e "${BLUE}$line${NC}"
    echo -e "${WHITE}  $title${NC}"
    echo -e "${BLUE}$line${NC}"
}

write_step() {
    local message="$1"
    echo -e "${CYAN}::group::$message${NC}"
    echo -e "${GREEN}> $message${NC}"
}

write_end_step() {
    echo -e "${CYAN}::endgroup::${NC}"
}

write_warning() {
    local message="$1"
    echo -e "${YELLOW}::warning::$message${NC}"
}

write_error() {
    local message="$1"
    echo -e "${RED}::error::$message${NC}"
}

write_notice() {
    local message="$1"
    echo -e "${BLUE}::notice::$message${NC}"
}

add_test_result() {
    local test_name="$1"
    local status="$2"
    local message="${3:-}"
    local duration="${4:-0}"
    
    ((TEST_RESULTS[total]++))
    case "${status,,}" in
        "passed")
            ((TEST_RESULTS[passed]++))
            ;;
        "failed")
            ((TEST_RESULTS[failed]++))
            TEST_ERRORS+=("$test_name: $message (${duration}s)")
            ;;
        "skipped")
            ((TEST_RESULTS[skipped]++))
            ;;
    esac
}

get_python_executable() {
    local version="$1"
    local major minor
    major=$(echo "$version" | cut -d. -f1)
    minor=$(echo "$version" | cut -d. -f2)
    
    local candidates=(
        "python$version"
        "python${major}.${minor}"
        "python${major}"
        "python"
    )
    
    for cmd in "${candidates[@]}"; do
        if command_exists "$cmd"; then
            local found_version
            found_version=$("$cmd" --version 2>&1 | grep -oE '[0-9]+\.[0-9]+' | head -1)
            if [[ -n "$found_version" ]]; then
                local found_major found_minor
                found_major=$(echo "$found_version" | cut -d. -f1)
                found_minor=$(echo "$found_version" | cut -d. -f2)
                
                # Check if found version matches requested version or is compatible
                if [[ "$found_version" == "$version"* ]] || 
                   [[ "$found_major" -eq "$major" && "$found_minor" -eq "$minor" ]]; then
                    echo "$cmd"
                    return 0
                fi
            fi
        fi
    done
    
    return 1
}

# Cross-compilation tool installation functions
install_linux_cross_tools() {
    local rust_target="$1"
    
    case "$rust_target" in
        "x86_64-unknown-linux-gnu")
            echo -e "${GRAY}Installing x86_64 cross-compilation tools...${NC}"
            install_x64_linux_tools
            ;;
        "aarch64-unknown-linux-gnu")
            echo -e "${GRAY}Installing ARM64 cross-compilation tools...${NC}"
            install_arm64_linux_tools
            ;;
        *)
            write_warning "Unknown target for cross-compilation setup: $rust_target"
            ;;
    esac
}

install_x64_linux_tools() {
    # For cross-compiling to x86_64 Linux (usually from ARM64)
    if command_exists apt-get; then
        echo -e "${YELLOW}Installing x86_64 Linux cross-compilation tools...${NC}"
        sudo apt-get update -qq
        sudo apt-get install -y gcc-x86-64-linux-gnu g++-x86-64-linux-gnu libc6-dev-amd64-cross
        
        # Set environment variables
        export CC_x86_64_unknown_linux_gnu="x86_64-linux-gnu-gcc"
        export CXX_x86_64_unknown_linux_gnu="x86_64-linux-gnu-g++"
        export AR_x86_64_unknown_linux_gnu="x86_64-linux-gnu-ar"
        export CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_LINKER="x86_64-linux-gnu-gcc"
        
    elif command_exists yum || command_exists dnf; then
        local pkg_manager="yum"
        command_exists dnf && pkg_manager="dnf"
        
        echo -e "${YELLOW}Installing x86_64 Linux cross-compilation tools via $pkg_manager...${NC}"
        sudo $pkg_manager install -y gcc-x86_64-linux-gnu binutils-x86_64-linux-gnu
        
        export CC_x86_64_unknown_linux_gnu="x86_64-linux-gnu-gcc"
        export CXX_x86_64_unknown_linux_gnu="x86_64-linux-gnu-g++"
        export AR_x86_64_unknown_linux_gnu="x86_64-linux-gnu-ar"
        export CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_LINKER="x86_64-linux-gnu-gcc"
        
    else
        write_warning "Could not install x86_64 cross-compilation tools automatically"
        echo -e "${GRAY}Please install gcc-x86-64-linux-gnu manually${NC}"
    fi
}

install_arm64_linux_tools() {
    # For cross-compiling to ARM64 Linux (usually from x86_64)
    if command_exists apt-get; then
        echo -e "${YELLOW}Installing ARM64 Linux cross-compilation tools...${NC}"
        sudo apt-get update -qq
        sudo apt-get install -y gcc-aarch64-linux-gnu g++-aarch64-linux-gnu libc6-dev-arm64-cross
        
        # Set environment variables
        export CC_aarch64_unknown_linux_gnu="aarch64-linux-gnu-gcc"
        export CXX_aarch64_unknown_linux_gnu="aarch64-linux-gnu-g++"
        export AR_aarch64_unknown_linux_gnu="aarch64-linux-gnu-ar"
        export CARGO_TARGET_AARCH64_UNKNOWN_LINUX_GNU_LINKER="aarch64-linux-gnu-gcc"
        
    elif command_exists yum || command_exists dnf; then
        local pkg_manager="yum"
        command_exists dnf && pkg_manager="dnf"
        
        echo -e "${YELLOW}Installing ARM64 Linux cross-compilation tools via $pkg_manager...${NC}"
        sudo $pkg_manager install -y gcc-aarch64-linux-gnu binutils-aarch64-linux-gnu
        
        export CC_aarch64_unknown_linux_gnu="aarch64-linux-gnu-gcc"
        export CXX_aarch64_unknown_linux_gnu="aarch64-linux-gnu-g++"
        export AR_aarch64_unknown_linux_gnu="aarch64-linux-gnu-ar"
        export CARGO_TARGET_AARCH64_UNKNOWN_LINUX_GNU_LINKER="aarch64-linux-gnu-gcc"
        
    else
        write_warning "Could not install ARM64 cross-compilation tools automatically"
        echo -e "${GRAY}Please install gcc-aarch64-linux-gnu manually${NC}"
    fi
}

# Environment detection
get_environment_info() {
    local os_info
    local git_version="Not installed"
    
    if [[ "$OSTYPE" == "linux-gnu"* ]]; then
        if command_exists lsb_release; then
            os_info="$(lsb_release -d | cut -f2) $(uname -m)"
        else
            os_info="Linux $(uname -r) $(uname -m)"
        fi
    else
        os_info="$OSTYPE $(uname -m)"
    fi
    
    if command_exists git; then
        git_version=$(git --version 2>/dev/null | sed 's/git version //')
    fi
    
    cat << EOF
{
    "OS": "$os_info",
    "Shell": "$BASH_VERSION",
    "WorkingDir": "$PWD",
    "User": "${USER:-$LOGNAME}",
    "Timestamp": "$BUILD_START_TIME",
    "Git": "$git_version"
}
EOF
}

# Main build function
invoke_build() {
    write_section "PRIMP CI/CD Build Pipeline - Linux Cross-Compilation"
    
    echo -e "${CYAN}Build Environment:${NC}"
    get_environment_info | jq -r 'to_entries[] | "  \(.key): \(.value)"' 2>/dev/null || {
        get_environment_info | sed 's/[{}",]//g' | grep -v '^$' | sed 's/^/  /'
    }
    
    echo ""
    echo -e "${CYAN}Build Configuration:${NC}"
    echo -e "${GRAY}  Configuration: $CONFIGURATION${NC}"
    echo -e "${GRAY}  Platform: $PLATFORM${NC}"
    echo -e "${GRAY}  Python Version: $PYTHON_VERSION (auto-detected)${NC}"
    echo -e "${GRAY}  Coverage: $COVERAGE${NC}"
    echo -e "${GRAY}  Artifacts: $ARTIFACTS${NC}"
    echo -e "${GRAY}  Fail Fast: $FAIL_FAST${NC}"
    
    # Save environment info to artifacts
    get_environment_info > "$ARTIFACTS_PATH/environment.json"
    
    # Build pipeline steps
    step_validate_environment
    step_setup_system     # <--- ADDED HERE
    step_setup_rust
    step_setup_python
    step_install_dependencies
    
    if [[ "$CLEAN" == "true" ]]; then
        step_clean
    fi
    
    step_build
    step_create_wheel
    step_install_wheel
    step_run_tests
    
    if [[ "$ARTIFACTS" == "true" ]]; then
        step_collect_artifacts
    fi
    
    step_generate_report
}

step_validate_environment() {
    write_step "Validating Environment"
    
    local required_files=("Cargo.toml")
    local required_dirs=("src" "tests")
    
    # Check required files
    for file in "${required_files[@]}"; do
        local file_path="$PROJECT_ROOT/$file"
        if [[ ! -f "$file_path" ]]; then
            write_error "Required file not found: $file"
            write_end_step
            exit 1
        fi
        echo -e "${GREEN}Found: $file${NC}"
    done
    
    # Check directory structure
    for dir in "${required_dirs[@]}"; do
        local dir_path="$PROJECT_ROOT/$dir"
        if [[ ! -d "$dir_path" ]]; then
            write_warning "Recommended directory not found: $dir"
        else
            echo -e "${GREEN}Found: $dir/${NC}"
        fi
    done
    
    write_end_step
}

# --- NEW FUNCTION START ---
step_setup_system() {
    write_step "Setting up System Dependencies"
    
    # Check for apt-get (Debian/Ubuntu)
    if command_exists apt-get; then
        echo -e "${YELLOW}Installing system dependencies (cmake, clang, build-essential)...${NC}"
        # Using sudo to install required build tools
        sudo apt-get update -qq
        sudo apt-get install -y cmake build-essential clang libclang-dev python3-venv python3-pip
        
        # Try to install version-specific python dependencies (e.g. python3.14-venv)
        if [[ -n "$PYTHON_VERSION" ]]; then
            echo -e "${YELLOW}Attempting to install python${PYTHON_VERSION}, python${PYTHON_VERSION}-venv and python${PYTHON_VERSION}-dev...${NC}"
            sudo apt-get install -y "python${PYTHON_VERSION}" "python${PYTHON_VERSION}-venv" "python${PYTHON_VERSION}-dev" 2>/dev/null || echo -e "${GRAY}Could not install specific python${PYTHON_VERSION} packages (might be already installed or named differently).${NC}"
        fi
    else
         echo -e "${GRAY}Not on Debian/Ubuntu, skipping automated system install.${NC}"
         if ! command_exists cmake; then
             write_warning "CMake not found. Build might fail."
         fi
         if ! command_exists clang; then
             write_warning "Clang not found. Build might fail."
         fi
    fi
    
    write_end_step
}
# --- NEW FUNCTION END ---

step_setup_rust() {
    write_step "Setting up Rust Environment"
    
    local cargo_env="$HOME/.cargo/env"
    local rustup_init_url="https://sh.rustup.rs"
    
    # Source cargo environment if it exists
    if [[ -f "$cargo_env" ]]; then
        source "$cargo_env"
    fi
    
    # Function to get installed Rust version
    get_rust_version() {
        if command_exists rustc; then
            rustc --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1
        else
            echo "none"
        fi
    }
    
	# Function to get latest stable Rust version
	get_latest_rust_version() {
		local version
		if command_exists curl; then
			version=$(curl -sSf https://static.rust-lang.org/dist/channel-rust-stable.toml 2>/dev/null | \
				grep '^version = ' | head -1 | sed -n 's/^version = "\\([0-9]\\+\\.[0-9]\\+\\.[0-9]\\+\\).*/\\1/p')
		elif command_exists wget; then
			version=$(wget -qO- https://static.rust-lang.org/dist/channel-rust-stable.toml 2>/dev/null | \
				grep '^version = ' | head -1 | sed -n 's/^version = "\\([0-9]\\+\\.[0-9]\\+\\.[0-9]\\+\\).*/\\1/p')
		else
			echo "unknown"
			return
		fi
		
		if [[ -n "$version" ]]; then
			echo "$version"
		else
			echo "unknown"
		fi
	}
    
    local current_version latest_version
    current_version=$(get_rust_version)
    latest_version=$(get_latest_rust_version)
    
    echo -e "${CYAN}Rust version check:${NC}"
    echo -e "${GRAY}  Current: ${current_version}${NC}"
    echo -e "${GRAY}  Latest:  ${latest_version}${NC}"
    
    local needs_install=false
    
    # Check if Rust needs installation or update
    if [[ "$current_version" == "none" ]]; then
        echo -e "${YELLOW}Rust not found. Installing...${NC}"
        needs_install=true
    elif [[ "$latest_version" != "unknown" && "$current_version" != "$latest_version" ]]; then
        echo -e "${YELLOW}Newer Rust version available. Updating from $current_version to $latest_version...${NC}"
        needs_install=true
    elif ! command_exists rustup; then
        echo -e "${YELLOW}rustup not found. Reinstalling Rust toolchain...${NC}"
        needs_install=true
    else
        echo -e "${GREEN}Rust is up to date: $current_version${NC}"
        
        # Verify rustup has a default toolchain configured
        if ! rustup default >/dev/null 2>&1; then
            echo -e "${YELLOW}No default toolchain configured. Setting up...${NC}"
            rustup default stable
        fi
    fi
    
    # Install or update Rust
    if [[ "$needs_install" == "true" ]]; then
        # Clean up old installation if it exists
        if [[ -d "$HOME/.cargo" ]] || [[ -d "$HOME/.rustup" ]]; then
            echo -e "${YELLOW}Removing old Rust installation...${NC}"
            rm -rf "$HOME/.cargo" "$HOME/.rustup"
            echo -e "${GREEN}Old installation removed${NC}"
        fi
        
        echo -e "${YELLOW}Installing Rust toolchain...${NC}"
        
        # Download and install Rust
        if command_exists curl; then
            curl --proto '=https' --tlsv1.2 -sSf "$rustup_init_url" | \
                sh -s -- -y --default-toolchain stable --profile minimal
        elif command_exists wget; then
            wget -qO- "$rustup_init_url" | \
                sh -s -- -y --default-toolchain stable --profile minimal
        else
            write_error "Neither curl nor wget found. Cannot install Rust."
            write_end_step
            exit 1
        fi
        
        # Source the cargo environment
        source "$cargo_env"
        
        echo -e "${GREEN}Rust installed successfully${NC}"
        
        # Verify installation
        current_version=$(get_rust_version)
        echo -e "${GREEN}Installed version: $current_version${NC}"
    fi
    
    # Ensure rustup has a default toolchain
    if command_exists rustup; then
        if ! rustup default >/dev/null 2>&1; then
            echo -e "${YELLOW}Setting default toolchain to stable...${NC}"
            rustup default stable
        fi
    fi
    
    # Get target information
    local rust_target
    rust_target=$(get_rust_target "$PLATFORM")
    
    if [[ "$rust_target" == "unknown" ]]; then
        write_error "Unsupported platform: $PLATFORM"
        write_end_step
        exit 1
    fi
    
    local current_platform
    current_platform=$(get_current_platform)
    
    echo -e "${CYAN}Target platform: $PLATFORM ($rust_target)${NC}"
    echo -e "${CYAN}Current platform: $current_platform${NC}"
    
    # Install target and cross-compilation tools if needed
    if [[ "$PLATFORM" != "$current_platform" ]]; then
        echo -e "${YELLOW}Cross-compilation detected. Installing target: $rust_target${NC}"
        rustup target add "$rust_target"
        
        # Install cross-compilation tools for Linux
        install_linux_cross_tools "$rust_target"
    else
        echo -e "${GREEN}Native compilation (no cross-compilation needed)${NC}"
        # Still add the target to be explicit
        rustup target add "$rust_target"
    fi
    
    # Verify installation
    local rust_version cargo_version
    rust_version=$(rustc --version)
    cargo_version=$(cargo --version)
    echo -e "${GREEN}rustc: $rust_version${NC}"
    echo -e "${GREEN}cargo: $cargo_version${NC}"
    
    # List installed targets
    echo -e "${CYAN}Installed Rust targets:${NC}"
    rustup target list --installed | sed 's/^/  - /'
    
    # Save Rust info
    cat > "$ARTIFACTS_PATH/rust-info.json" << EOF
{
    "rustc": "$rust_version",
    "cargo": "$cargo_version",
    "target": "$rust_target",
    "platform": "$PLATFORM",
    "cross_compile": $([ "$PLATFORM" != "$current_platform" ] && echo "true" || echo "false"),
    "updated": $([ "$needs_install" == "true" ] && echo "true" || echo "false")
}
EOF
    
    write_end_step
}

step_setup_python() {
    write_step "Setting up Python Environment"
    
    cd "$PROJECT_ROOT"
    
    # Find appropriate Python executable
    local python_cmd
    if ! python_cmd=$(get_python_executable "$PYTHON_VERSION"); then
        write_error "Python $PYTHON_VERSION not found. Please install Python $PYTHON_VERSION or newer."
        write_end_step
        exit 1
    fi
    
    # Create virtual environment
    local recreate_venv=false
    
    if [[ -d "$VENV_PATH" ]]; then
        # Check if existing venv matches requested version
        if [[ -f "$PYTHON_BIN" ]]; then
            local current_venv_version
            current_venv_version=$("$PYTHON_BIN" --version 2>&1 | grep -oE '[0-9]+\.[0-9]+' | head -1)
            
            # Extract major.minor from PYTHON_VERSION
            local requested_major_minor
            requested_major_minor=$(echo "$PYTHON_VERSION" | grep -oE '[0-9]+\.[0-9]+' | head -1)
            
            if [[ "$current_venv_version" != "$requested_major_minor"* ]]; then
                 echo -e "${YELLOW}Existing venv ($current_venv_version) does not match requested version ($requested_major_minor). Recreating...${NC}"
                 recreate_venv=true
            else
                 echo -e "${GREEN}Env matches requested version: $current_venv_version${NC}"
            fi
        else
            recreate_venv=true
        fi
    fi
    
    if [[ ! -d "$VENV_PATH" ]] || [[ "$recreate_venv" == "true" ]]; then
        rm -rf "$VENV_PATH"
        echo -e "${GRAY}Creating Python virtual environment...${NC}"
        "$python_cmd" -m venv venv
    fi
    
    # Check if pip is working
    if ! "$VENV_PATH/bin/python" -m pip --version >/dev/null 2>&1; then
        echo -e "${YELLOW}pip is missing or broken in venv. Attempting repair...${NC}"
        "$VENV_PATH/bin/python" -m ensurepip --upgrade --default-pip || {
             echo -e "${YELLOW}ensurepip failed. Attempting force re-creation of venv...${NC}"
             rm -rf "$VENV_PATH"
             "$python_cmd" -m venv venv
             "$VENV_PATH/bin/python" -m ensurepip --upgrade --default-pip
        }
    fi
    
    # Verify Python executable
    if [[ ! -f "$PYTHON_BIN" ]]; then
        write_error "Python executable not found: $PYTHON_BIN"
        write_end_step
        exit 1
    fi
    
    local python_version pip_version
    python_version=$("$PYTHON_BIN" --version)
    echo -e "${GREEN}$python_version${NC}"
    
    # Upgrade pip
    echo -e "${GRAY}Upgrading pip...${NC}"
    "$PYTHON_BIN" -m pip install --upgrade pip --quiet
    
    pip_version=$("$PYTHON_BIN" -m pip --version)
    echo -e "${GREEN}$pip_version${NC}"
    
    # Save Python info
    cat > "$ARTIFACTS_PATH/python-info.json" << EOF
{
    "python": "$python_version",
    "pip": "$pip_version",
    "executable": "$PYTHON_BIN"
}
EOF
    
    write_end_step
}

step_install_dependencies() {
    write_step "Installing Dependencies"
    
    cd "$PROJECT_ROOT"
    
    # Core build dependencies
    local build_deps=(
        "maturin>=1.5.0"
        "setuptools>=65.0.0"
        "wheel>=0.38.0"
    )
    
    echo -e "${GRAY}Installing build dependencies...${NC}"
    "$PYTHON_BIN" -m pip install "${build_deps[@]}" --quiet
    
    # Test dependencies
    local test_deps=(
        "pytest>=7.0.0"
        "pytest-asyncio>=0.21.0"
        "pytest-xdist>=3.0.0"
        "pytest-json-report>=1.5.0"
        "pytest-html>=3.1.0"
        "certifi>=2023.0.0"
    )
    
    if [[ "$COVERAGE" == "true" ]]; then
        test_deps+=(
            "pytest-cov>=4.0.0"
            "coverage[toml]>=7.0.0"
        )
    fi
    
    echo -e "${GRAY}Installing test dependencies...${NC}"
    "$PYTHON_BIN" -m pip install "${test_deps[@]}" --quiet
    
    # Install from requirements files if they exist
    local req_files=("requirements.txt" "test-requirements.txt" "dev-requirements.txt")
    for req_file in "${req_files[@]}"; do
        if [[ -f "$req_file" ]]; then
            echo -e "${GRAY}Installing from $req_file...${NC}"
            "$PYTHON_BIN" -m pip install -r "$req_file" --quiet || {
                write_warning "Some dependencies from $req_file failed to install"
            }
        fi
    done
    
    # Generate requirements snapshot
    echo -e "${GRAY}Generating requirements snapshot...${NC}"
    "$PYTHON_BIN" -m pip freeze > "$ARTIFACTS_PATH/requirements-snapshot.txt"
    
    echo -e "${GREEN}Dependencies installed successfully${NC}"
    
    write_end_step
}

step_clean() {
    write_step "Cleaning Build Artifacts"
    
    cd "$PROJECT_ROOT"
    
    # Clean specific targets, but protect important files
    local clean_targets=(
        "target"
        "dist"
        ".pytest_cache"
        "*.egg-info"
        "__pycache__"
    )
    
    for target in "${clean_targets[@]}"; do
        find . -name "$target" -type d -exec rm -rf {} + 2>/dev/null || true
        find . -name "$target" -type f -delete 2>/dev/null || true
        echo -e "${GRAY}Cleaned: $target${NC}"
    done
    
    # Clean only specific build artifacts, not the entire build directory
    local build_artifacts=(
        "Cargo.lock"
        "*.pyc"
        "*.pyo"
        "*.pyd"
        ".coverage"
        ".tox"
        ".cache"
    )
    
    for artifact in "${build_artifacts[@]}"; do
        find . -name "$artifact" -type f -delete 2>/dev/null || true
        echo -e "${GRAY}Cleaned: $artifact${NC}"
    done
    
    # Clean specific temporary directories only
    local temp_dirs=(
        "pytest-temp"
        ".mypy_cache"
        ".ruff_cache"
        "htmlcov"
    )
    
    for temp_dir in "${temp_dirs[@]}"; do
        if [[ -d "$temp_dir" ]]; then
            rm -rf "$temp_dir"
            echo -e "${GRAY}Cleaned: $temp_dir/${NC}"
        fi
    done
    
    # Clean Cargo specifically
    if command_exists cargo; then
        echo -e "${GRAY}Running cargo clean...${NC}"
        cargo clean
    fi
    
    # Clean only output directories we created
    if [[ -d "$OUTPUT_PATH" ]]; then
        echo -e "${GRAY}Cleaning output directory: $OUTPUT_PATH${NC}"
        rm -rf "$OUTPUT_PATH"/*
    fi
    
    echo -e "${GREEN}Clean completed${NC}"
    
    write_end_step
}

step_build() {
    write_step "Building Rust Extension"
    
    cd "$PROJECT_ROOT"
    
    # Set build environment
    export RUSTFLAGS="-C target-cpu=native"
    export RUST_BACKTRACE=$( [[ "$VERBOSE" == "true" ]] && echo "full" || echo "1" )
    
    # Verify maturin is available
    if [[ ! -f "$MATURIN_BIN" ]]; then
        write_error "Maturin not found: $MATURIN_BIN"
        write_end_step
        exit 1
    fi
    
    local maturin_version
    maturin_version=$("$MATURIN_BIN" --version)
    echo -e "${GREEN}Using: $maturin_version${NC}"
    
    echo -e "${GREEN}Environment configured${NC}"
    echo -e "${GRAY}  RUSTFLAGS: $RUSTFLAGS${NC}"
    echo -e "${GRAY}  RUST_BACKTRACE: $RUST_BACKTRACE${NC}"
    
    write_end_step
}

step_create_wheel() {
    write_step "Creating Python Wheel"
    
    cd "$PROJECT_ROOT"
    
    # Get target information
    local rust_target
    rust_target=$(get_rust_target "$PLATFORM")
    
    # Build arguments
    local build_args=("build")
    
    if [[ "$CONFIGURATION" == "Release" ]]; then
        build_args+=("--release")
    fi
    
    build_args+=("--strip")  # Strip debug symbols for smaller wheels
    
    # Always specify target for clarity
    build_args+=("--target" "$rust_target")

    # Explicitly specify the python interpreter to use
    build_args+=("--interpreter" "$PYTHON_BIN")
    
    local current_platform
    current_platform=$(get_current_platform)
    
    if [[ "$PLATFORM" != "$current_platform" ]]; then
        echo -e "${CYAN}Cross-compiling from $current_platform to $PLATFORM ($rust_target)${NC}"
    else
        echo -e "${CYAN}Native compilation for $PLATFORM ($rust_target)${NC}"
    fi
    
    if [[ "$VERBOSE" == "true" ]]; then
        build_args+=("--verbose")
    fi
    
    echo -e "${GRAY}Building wheel with: maturin ${build_args[*]}${NC}"
    
    local build_start build_end build_duration
    build_start=$(date +%s)
    "$MATURIN_BIN" "${build_args[@]}"
    build_end=$(date +%s)
    build_duration=$((build_end - build_start))
    
    echo -e "${GREEN}Wheel built successfully in ${build_duration}s${NC}"
    
    # List created wheels
    if [[ -d "$WHEELS_DIR" ]]; then
        echo -e "${CYAN}Created wheels:${NC}"
        find "$WHEELS_DIR" -name "*.whl" -exec sh -c '
            for wheel; do
                size=$(du -h "$wheel" | cut -f1)
                echo "  - $(basename "$wheel") ($size)"
            done
        ' sh {} +
        
        # Copy to dep folder
        echo -e "${CYAN}Copying wheels to dep folder ($DEP_DIR)...${NC}"
        cp "$WHEELS_DIR"/*.whl "$DEP_DIR/"
        echo -e "${GREEN}Wheels copied successfully${NC}"
    fi
    
    write_end_step
}

step_install_wheel() {
    write_step "Installing PRIMP Wheel"
    
    cd "$PROJECT_ROOT"
    
    # Find the latest wheel
    local search_dir="$WHEELS_DIR"
    
    # Check dep folder first
    if [[ -d "$DEP_DIR" ]] && [[ -n "$(ls -A "$DEP_DIR"/*.whl 2>/dev/null)" ]]; then
        search_dir="$DEP_DIR"
        echo -e "${CYAN}Found wheels in dep folder, using those...${NC}"
    elif [[ ! -d "$WHEELS_DIR" ]]; then
        write_error "Wheels directory not found: $WHEELS_DIR"
        write_end_step
        exit 1
    fi
    
    local latest_wheel
    latest_wheel=$(find "$search_dir" -name "*.whl" -printf '%T@ %p\n' 2>/dev/null | sort -n | tail -1 | cut -d' ' -f2-)
    
    if [[ -z "$latest_wheel" ]]; then
        write_error "No wheel files found in $search_dir"
        write_end_step
        exit 1
    fi
    
    echo -e "${CYAN}Installing wheel: $(basename "$latest_wheel")${NC}"
    
    # Install the wheel with force-reinstall
    echo -e "${GRAY}Installing/reinstalling wheel: $(basename "$latest_wheel")${NC}"
    "$PYTHON_BIN" -m pip install "$latest_wheel" --force-reinstall --no-deps --quiet
    
    # Verify installation
    local test_result
    test_result=$("$PYTHON_BIN" -c "
try:
    import primp
    version = getattr(primp, '__version__', 'unknown')
    location = getattr(primp, '__file__', 'unknown')
    print('PRIMP {0} installed successfully'.format(version))
    print('Location: {0}'.format(location))
except ImportError as e:
    print('Failed to import PRIMP: {0}'.format(e))
    exit(1)
" 2>&1)
    
    echo -e "${GREEN}$test_result${NC}"
    
    write_end_step
}

step_run_tests() {
    write_step "Running Test Suite"
    
    cd "$PROJECT_ROOT"
    
    # Clean up existing pytest temp directories
    find /tmp -name "pytest-of-*" -type d -user "$(whoami)" -exec rm -rf {} + 2>/dev/null || true
    
    local tests_dir="tests"
    if [[ ! -d "$tests_dir" ]]; then
        write_warning "Tests directory not found: $tests_dir"
        add_test_result "Test Discovery" "skipped" "No tests directory found"
        write_end_step
        return
    fi
    
    # Discover test files
    local test_files
    readarray -t test_files < <(find "$tests_dir" -name "test_*.py" -type f)
    
    echo -e "${CYAN}Discovered ${#test_files[@]} test files:${NC}"
    for file in "${test_files[@]}"; do
        echo -e "${GRAY}  - $(basename "$file")${NC}"
    done
    
    if [[ ${#test_files[@]} -eq 0 ]]; then
        write_warning "No test files found"
        add_test_result "Test Discovery" "skipped" "No test files found"
        write_end_step
        return
    fi
    
    # Set custom temp directory for pytest
    local custom_temp_dir="$PROJECT_ROOT/pytest-temp"
    
    # Prepare pytest arguments
    local pytest_args=(
        "$tests_dir"
        "-v"
        "--tb=short"
        "--strict-markers"
        "--basetemp=$custom_temp_dir"
    )
    
    # Add JSON report if pytest-json-report is available
    if "$PYTHON_BIN" -c "import pytest_jsonreport" 2>/dev/null; then
        pytest_args+=(
            "--json-report"
            "--json-report-file=$OUTPUT_PATH/test-report.json"
        )
    fi
    
    # Add HTML report if pytest-html is available
    if "$PYTHON_BIN" -c "import pytest_html" 2>/dev/null; then
        pytest_args+=(
            "--html=$OUTPUT_PATH/test-report.html"
            "--self-contained-html"
        )
    fi
    
    if [[ "$COVERAGE" == "true" ]]; then
        pytest_args+=(
            "--cov=primp"
            "--cov-report=html:$OUTPUT_PATH/coverage-html"
            "--cov-report=xml:$OUTPUT_PATH/coverage.xml"
            "--cov-report=term-missing"
        )
    fi
    
    if [[ "$FAIL_FAST" == "true" ]]; then
        pytest_args+=("-x")  # Stop on first failure
    fi
    
    echo -e "${GRAY}Running pytest with: ${pytest_args[*]}${NC}"
    
    local test_start test_end test_duration test_exit_code
    test_start=$(date +%s)
    "$PYTHON_BIN" -m pytest "${pytest_args[@]}" || test_exit_code=$?
    test_end=$(date +%s)
    test_duration=$((test_end - test_start))
    
    echo -e "${GREEN}Tests completed in ${test_duration}s${NC}"
    
    # Parse test results if JSON report exists
    local test_report_path="$OUTPUT_PATH/test-report.json"
    if [[ -f "$test_report_path" ]]; then
        if command_exists jq; then
            local summary
            summary=$(jq -r '.summary // {}' "$test_report_path" 2>/dev/null)
            TEST_RESULTS[total]=$(echo "$summary" | jq -r '.total // 0')
            TEST_RESULTS[passed]=$(echo "$summary" | jq -r '.passed // 0')
            TEST_RESULTS[failed]=$(echo "$summary" | jq -r '.failed // 0')
            TEST_RESULTS[skipped]=$(echo "$summary" | jq -r '.skipped // 0')
        else
            # Fallback parsing without jq
            local total passed failed skipped
            total=$(grep -o '"total":[^,}]*' "$test_report_path" | cut -d: -f2 | tr -d ' ' || echo 0)
            passed=$(grep -o '"passed":[^,}]*' "$test_report_path" | cut -d: -f2 | tr -d ' ' || echo 0)
            failed=$(grep -o '"failed":[^,}]*' "$test_report_path" | cut -d: -f2 | tr -d ' ' || echo 0)
            skipped=$(grep -o '"skipped":[^,}]*' "$test_report_path" | cut -d: -f2 | tr -d ' ' || echo 0)
            
            TEST_RESULTS[total]=${total:-0}
            TEST_RESULTS[passed]=${passed:-0}
            TEST_RESULTS[failed]=${failed:-0}
            TEST_RESULTS[skipped]=${skipped:-0}
        fi
        
        echo -e "${CYAN}Test Results:${NC}"
        echo -e "${WHITE}  Total: ${TEST_RESULTS[total]}${NC}"
        echo -e "${GREEN}  Passed: ${TEST_RESULTS[passed]}${NC}"
        echo -e "$( [[ ${TEST_RESULTS[failed]} -eq 0 ]] && echo "${GREEN}" || echo "${RED}" )  Failed: ${TEST_RESULTS[failed]}${NC}"
        echo -e "${YELLOW}  Skipped: ${TEST_RESULTS[skipped]}${NC}"
    fi
    
    # Clean up custom temp directory after tests
    [[ -d "$custom_temp_dir" ]] && rm -rf "$custom_temp_dir"
    echo -e "${GRAY}Cleaned up pytest temp directory${NC}"
    
    # Handle test results
    if [[ ${test_exit_code:-0} -eq 0 ]]; then
        echo -e "${GREEN}All tests passed!${NC}"
    elif [[ ${test_exit_code:-0} -eq 5 ]]; then
        write_warning "No tests were collected"
    else
        write_error "Tests failed with exit code: ${test_exit_code:-1}"
        if [[ "$FAIL_FAST" == "true" ]]; then
            write_end_step
            exit 1
        fi
    fi
    
    write_end_step
}

step_collect_artifacts() {
    write_step "Collecting Build Artifacts"
    
    # Copy wheels
    if [[ -d "$WHEELS_DIR" ]]; then
        find "$WHEELS_DIR" -name "*.whl" -exec cp {} "$ARTIFACTS_PATH/" \;
        for wheel in "$WHEELS_DIR"/*.whl; do
            [[ -f "$wheel" ]] && echo -e "${GREEN}Collected: $(basename "$wheel")${NC}"
        done
    fi
    
    # Copy test reports
    local reports=(
        "test-report.html"
        "test-report.json"
        "coverage.xml"
    )
    
    for report in "${reports[@]}"; do
        local report_path="$OUTPUT_PATH/$report"
        if [[ -f "$report_path" ]]; then
            cp "$report_path" "$ARTIFACTS_PATH/"
            echo -e "${GREEN}Collected: $report${NC}"
        fi
    done
    
    # Copy coverage HTML report
    local coverage_html="$OUTPUT_PATH/coverage-html"
    if [[ -d "$coverage_html" ]]; then
        cp -r "$coverage_html" "$ARTIFACTS_PATH/"
        echo -e "${GREEN}Collected: coverage-html/${NC}"
    fi
    
    # Create build manifest
    local artifacts_list
    artifacts_list=$(find "$ARTIFACTS_PATH" -type f -printf '{"name": "%f", "size": %s, "modified": "%TY-%Tm-%Td %TH:%TM:%TS"}\n' 2>/dev/null | 
                    sed 's/$/,/' | sed '$s/,$//' | sed '1i[' | sed '$a]')
    
    cat > "$ARTIFACTS_PATH/build-manifest.json" << EOF
{
    "build_time": "$BUILD_START_TIME",
    "configuration": "$CONFIGURATION",
    "platform": "$PLATFORM",
    "python_version": "$PYTHON_VERSION",
    "test_results": {
        "total": ${TEST_RESULTS[total]},
        "passed": ${TEST_RESULTS[passed]},
        "failed": ${TEST_RESULTS[failed]},
        "skipped": ${TEST_RESULTS[skipped]}
    },
    "artifacts": ${artifacts_list:-[]}
}
EOF
    
    echo -e "${GREEN}Build manifest created${NC}"
    
    write_end_step
}

step_generate_report() {
    write_step "Generating Build Report"
    
    local build_end_epoch build_duration_seconds build_duration_formatted
    build_end_epoch=$(date +%s)
    build_duration_seconds=$((build_end_epoch - BUILD_START_EPOCH))
    build_duration_formatted=$(printf '%02d:%02d:%02d' $((build_duration_seconds/3600)) $((build_duration_seconds%3600/60)) $((build_duration_seconds%60)))
    
    local build_status
    if [[ ${TEST_RESULTS[failed]} -eq 0 ]]; then
        build_status="BUILD SUCCESSFUL"
    else
        build_status="BUILD FAILED"
    fi
    
    local artifacts_list
    artifacts_list=$(find "$ARTIFACTS_PATH" -type f -printf '- %f\n' 2>/dev/null | sort)
    
    cat > "$ARTIFACTS_PATH/BUILD-REPORT.md" << EOF
# PRIMP Build Report

**Build Time:** $BUILD_START_TIME  
**Duration:** $build_duration_formatted  
**Configuration:** $CONFIGURATION  
**Platform:** $PLATFORM  

## Test Results
- **Total Tests:** ${TEST_RESULTS[total]}
- **Passed:** ${TEST_RESULTS[passed]}
- **Failed:** ${TEST_RESULTS[failed]}
- **Skipped:** ${TEST_RESULTS[skipped]}

## Build Status
$build_status

## Artifacts
$artifacts_list

---
*Generated by PRIMP CI/CD Pipeline with Linux Cross-Compilation Support*
EOF
    
    echo -e "${CYAN}"
    cat "$ARTIFACTS_PATH/BUILD-REPORT.md"
    echo -e "${NC}"
    
    write_end_step
}

# Main execution
main() {
    local exit_code=0
    
    # Trap for cleanup
    trap 'echo -e "\n${RED}Build interrupted!${NC}"; exit 130' INT TERM
    
    if ! invoke_build; then
        exit_code=1
    fi
    
    if [[ ${TEST_RESULTS[failed]} -gt 0 ]]; then
        echo -e "${YELLOW}Build completed with test failures${NC}"
        exit_code=1
    else
        echo -e "${GREEN}Build completed successfully!${NC}"
    fi
    
    exit $exit_code
}

# Run main function if script is executed directly
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
