# PRIMP CI/CD Build Script - GitHub Actions Style
param(
    [ValidateSet("Debug", "Release")]
    [string]$Configuration = "Release",
    
    [ValidateSet("x64")]
    [string]$Platform = "x64",
    
    [ValidateSet("3.13", "3.14")]
    [string]$PythonVersion = "3.13",
    
    [switch]$Clean,
    [switch]$Coverage,
    [switch]$Artifacts,
    [switch]$Verbose,
    [switch]$FailFast = $false,
    
    [string]$OutputDir = "build-output",
    [string]$ArtifactsDir = "artifacts"
)

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"  # Speed up downloads

# Global variables
$Global:BuildStartTime = Get-Date
$Global:TestResults = @{
    Total   = 0
    Passed  = 0
    Failed  = 0
    Skipped = 0
    Errors  = @()
}

# Initialize directories
$ProjectRoot = Split-Path -Parent $PSScriptRoot
$VenvPath = Join-Path $ProjectRoot "venv"
$PythonExe = Join-Path $VenvPath "Scripts\python.exe"
$MaturinExe = Join-Path $VenvPath "Scripts\maturin.exe"
$WheelsDir = Join-Path $ProjectRoot "target\wheels"
$OutputPath = Join-Path $ProjectRoot $OutputDir
$ArtifactsPath = Join-Path $ProjectRoot $ArtifactsDir

# Create output directories
@($OutputPath, $ArtifactsPath) | ForEach-Object {
    if (-not (Test-Path $_)) {
        New-Item -ItemType Directory -Path $_ -Force | Out-Null
    }
}

# Logging functions
function Write-Section {
    param([string]$Title)
    $line = "=" * 80
    Write-Host $line -ForegroundColor Blue
    Write-Host "  $Title" -ForegroundColor White
    Write-Host $line -ForegroundColor Blue
}

function Write-Step {
    param([string]$Message)
    Write-Host "::group::$Message" -ForegroundColor Cyan
    Write-Host "> $Message" -ForegroundColor Green
}

function Write-EndStep {
    Write-Host "::endgroup::" -ForegroundColor Cyan
}

function Write-Warning {
    param([string]$Message)
    Write-Host "::warning::$Message" -ForegroundColor Yellow
}

function Write-Error {
    param([string]$Message)
    Write-Host "::error::$Message" -ForegroundColor Red
}

function Write-Notice {
    param([string]$Message)
    Write-Host "::notice::$Message" -ForegroundColor Blue
}

function Add-TestResult {
    param(
        [string]$TestName,
        [string]$Status,
        [string]$Message = "",
        [double]$Duration = 0
    )
    
    $Global:TestResults.Total++
    switch ($Status.ToLower()) {
        "passed" { $Global:TestResults.Passed++ }
        "failed" { 
            $Global:TestResults.Failed++
            $Global:TestResults.Errors += @{
                Test     = $TestName
                Message  = $Message
                Duration = $Duration
            }
        }
        "skipped" { $Global:TestResults.Skipped++ }
    }
}

# Utility function to check if command exists
function Test-Command {
    param([string]$Command)
    $null = Get-Command $Command -ErrorAction SilentlyContinue
    return $?
}

# Environment detection
function Get-EnvironmentInfo {
    $info = @{
        OS         = "$env:OS $env:PROCESSOR_ARCHITECTURE"
        PowerShell = $PSVersionTable.PSVersion.ToString()
        WorkingDir = $PWD.Path
        User       = $env:USERNAME
        Timestamp  = Get-Date -Format "yyyy-MM-dd HH:mm:ss UTC"
    }
    
    try {
        $info.Git = (git --version 2>$null) -replace "git version ", ""
    }
    catch {
        $info.Git = "Not installed"
    }
    
    return $info
}

# Main build function
function Invoke-Build {
    Write-Section "FlashText2 CI/CD Build Pipeline"
    
    $envInfo = Get-EnvironmentInfo
    Write-Host "Build Environment:" -ForegroundColor Cyan
    $envInfo.GetEnumerator() | Sort-Object Key | ForEach-Object {
        Write-Host "  $($_.Key): $($_.Value)" -ForegroundColor Gray
    }
    
    Write-Host ""
    Write-Host "Build Configuration:" -ForegroundColor Cyan
    Write-Host "  Configuration: $Configuration" -ForegroundColor Gray
    Write-Host "  Platform: $Platform" -ForegroundColor Gray
    Write-Host "  Python Version: $PythonVersion" -ForegroundColor Gray
    Write-Host "  Coverage: $Coverage" -ForegroundColor Gray
    Write-Host "  Artifacts: $Artifacts" -ForegroundColor Gray
    Write-Host "  Fail Fast: $FailFast" -ForegroundColor Gray
    
    # Save environment info to artifacts
    $envInfo | ConvertTo-Json | Out-File (Join-Path $ArtifactsPath "environment.json")
    
    try {
        # Build pipeline steps
        Step-ValidateEnvironment
        Step-SetupRust
        Step-SetupPython
        Step-InstallDependencies
        
        if ($Clean) {
            Step-Clean
        }
        
        Step-Build
        Step-CreateWheel
        Step-InstallWheel
        Step-RunTests
        
        if ($Artifacts) {
            Step-CollectArtifacts
        }
        
        Step-GenerateReport
        
    }
    catch {
        Write-Error "Build failed: $($_.Exception.Message)"
        $Global:TestResults.Errors += @{
            Test     = "Build Process"
            Message  = $_.Exception.Message
            Duration = 0
        }
        throw
    }
}

function Step-ValidateEnvironment {
    Write-Step "Validating Environment"
    
    try {
        # Check required files
        $requiredFiles = @("Cargo.toml")
        foreach ($file in $requiredFiles) {
            $filePath = Join-Path $ProjectRoot $file
            if (-not (Test-Path $filePath)) {
                throw "Required file not found: $file"
            }
            Write-Host "[OK] Found: $file" -ForegroundColor Green
        }
        
        # Check directory structure
        $requiredDirs = @("src", "tests")
        foreach ($dir in $requiredDirs) {
            $dirPath = Join-Path $ProjectRoot $dir
            if (-not (Test-Path $dirPath)) {
                Write-Warning "Recommended directory not found: $dir"
            }
            else {
                Write-Host "[OK] Found: $dir/" -ForegroundColor Green
            }
        }
    }
    catch {
        Write-Error "Environment validation failed: $_"
        throw
    }
    finally {
        Write-EndStep
    }
}

function Step-SetupRust {
    Write-Step "Setting up Rust Environment"
    
    try {
        $cargoPath = "$env:USERPROFILE\.cargo\bin"
        
        # Check if Rust is already installed
        if (Test-Path "$cargoPath\rustc.exe") {
            $env:Path = "$cargoPath;$env:Path"
            $rustVersion = & rustc --version
            Write-Host "[OK] Rust already installed: $rustVersion" -ForegroundColor Green
        }
        else {
            Write-Host "Installing Rust..." -ForegroundColor Yellow
            
            $rustupInit = "$env:TEMP\rustup-init.exe"
            try {
                # Download with progress
                Write-Host "Downloading Rust installer..." -ForegroundColor Gray
                Invoke-WebRequest -Uri "https://win.rustup.rs/x86_64" -OutFile $rustupInit -UseBasicParsing
                
                # Install Rust
                Write-Host "Installing Rust (this may take several minutes)..." -ForegroundColor Gray
                $process = Start-Process -FilePath $rustupInit -ArgumentList "-y", "--default-toolchain", "stable" -Wait -PassThru -NoNewWindow
                
                if ($process.ExitCode -ne 0) {
                    throw "Rust installation failed with exit code $($process.ExitCode)"
                }
                
                Remove-Item $rustupInit -Force -ErrorAction SilentlyContinue
                $env:Path = "$cargoPath;$env:Path"
                
                Write-Host "[OK] Rust installed successfully" -ForegroundColor Green
            }
            catch {
                throw "Failed to install Rust: $_"
            }
        }
        
        # Verify installation
        try {
            $rustVersion = & rustc --version
            $cargoVersion = & cargo --version
            Write-Host "[OK] rustc: $rustVersion" -ForegroundColor Green
            Write-Host "[OK] cargo: $cargoVersion" -ForegroundColor Green
            
            # Save Rust info
            @{
                rustc = $rustVersion
                cargo = $cargoVersion
            } | ConvertTo-Json | Out-File (Join-Path $ArtifactsPath "rust-info.json")
            
        }
        catch {
            throw "Failed to verify Rust installation: $_"
        }
    }
    catch {
        Write-Error "Rust setup failed: $_"
        throw
    }
    finally {
        Write-EndStep
    }
}

function Step-SetupPython {
    Write-Step "Setting up Python Environment"
    
    Push-Location $ProjectRoot
    try {
        # Create virtual environment
        if (-not (Test-Path $VenvPath)) {
            Write-Host "Creating Python virtual environment..." -ForegroundColor Gray
            python -m venv venv
            if ($LASTEXITCODE -ne 0) {
                throw "Failed to create Python virtual environment"
            }
        }
        
        # Verify Python executable
        if (-not (Test-Path $PythonExe)) {
            throw "Python executable not found: $PythonExe"
        }
        
        $pythonVersion = & $PythonExe --version
        Write-Host "[OK] $pythonVersion" -ForegroundColor Green
        
        # Upgrade pip
        Write-Host "Upgrading pip..." -ForegroundColor Gray
        & $PythonExe -m pip install --upgrade pip --quiet
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to upgrade pip"
        }
        
        $pipVersion = & $PythonExe -m pip --version
        Write-Host "[OK] $pipVersion" -ForegroundColor Green
        
        # Save Python info
        @{
            python     = $pythonVersion
            pip        = $pipVersion
            executable = $PythonExe
        } | ConvertTo-Json | Out-File (Join-Path $ArtifactsPath "python-info.json")
        
    }
    catch {
        Write-Error "Python setup failed: $_"
        throw
    }
    finally {
        Pop-Location
        Write-EndStep
    }
}

function Step-InstallDependencies {
    Write-Step "Installing Dependencies"
    
    Push-Location $ProjectRoot
    try {
        # Core build dependencies
        $buildDeps = @(
            "maturin>=1.5.0",
            "setuptools>=65.0.0",
            "wheel>=0.38.0"
        )
        
        Write-Host "Installing build dependencies..." -ForegroundColor Gray
        & $PythonExe -m pip install @buildDeps --quiet
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to install build dependencies"
        }
        
        # Test dependencies
        $testDeps = @(
            "pytest>=7.0.0",
            "pytest-asyncio>=0.21.0",
            "pytest-xdist>=3.0.0",
            "pytest-json-report>=1.5.0",
            "pytest-html>=3.1.0",
            "certifi>=2023.0.0"
        )
        
        if ($Coverage) {
            $testDeps += "pytest-cov>=4.0.0"
            $testDeps += "coverage[toml]>=7.0.0"
        }
        
        Write-Host "Installing test dependencies..." -ForegroundColor Gray
        & $PythonExe -m pip install @testDeps --quiet
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to install test dependencies"
        }
        
        # Install from requirements files if they exist
        $reqFiles = @("requirements.txt", "test-requirements.txt", "dev-requirements.txt")
        foreach ($reqFile in $reqFiles) {
            if (Test-Path $reqFile) {
                Write-Host "Installing from $reqFile..." -ForegroundColor Gray
                & $PythonExe -m pip install -r $reqFile --quiet
                if ($LASTEXITCODE -ne 0) {
                    Write-Warning "Some dependencies from $reqFile failed to install"
                }
            }
        }
        
        # Generate requirements snapshot
        Write-Host "Generating requirements snapshot..." -ForegroundColor Gray
        & $PythonExe -m pip freeze > (Join-Path $ArtifactsPath "requirements-snapshot.txt")
        
        Write-Host "[OK] Dependencies installed successfully" -ForegroundColor Green
        
    }
    catch {
        Write-Error "Dependencies installation failed: $_"
        throw
    }
    finally {
        Pop-Location
        Write-EndStep
    }
}

function Step-Clean {
    Write-Step "Cleaning Build Artifacts"
    
    Push-Location $ProjectRoot
    try {
        # Clean specific targets, but protect the 'build' folder
        $cleanTargets = @(
            "target",
            "dist",
            ".pytest_cache",
            "*.egg-info",
            "__pycache__",
            "Cargo.lock"
        )
        
        foreach ($target in $cleanTargets) {
            Get-ChildItem -Path $target -Recurse -Force -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
            Write-Host "[OK] Cleaned: $target" -ForegroundColor Gray
        }
        
        # Clean specific files in build directory but preserve important files
        $buildDir = Join-Path $ProjectRoot "build"
        if (Test-Path $buildDir) {
            Write-Host "Cleaning build directory (preserving scripts and requirements)..." -ForegroundColor Gray
            
            # Files to preserve in build directory
            $preservePatterns = @(
                "*.ps1",           # PowerShell scripts
                "*.bat",           # Batch files
                "*.cmd",           # Command files
                "*.sh",            # Shell scripts
                "*requirements*.txt", # Requirements files
                "*.toml",          # Config files
                "*.yml",           # YAML files
                "*.yaml",          # YAML files
                "*.json",          # JSON config files
                "*.md",            # Documentation
                "*.txt"            # Text files (including requirements)
            )
            
            # Get all files in build directory
            $allFiles = Get-ChildItem -Path $buildDir -Recurse -Force -File -ErrorAction SilentlyContinue
            
            # Filter out files to preserve
            $filesToDelete = $allFiles | Where-Object {
                $file = $_
                $shouldPreserve = $false
                
                foreach ($pattern in $preservePatterns) {
                    if ($file.Name -like $pattern) {
                        $shouldPreserve = $true
                        break
                    }
                }
                
                return -not $shouldPreserve
            }
            
            # Delete only the files we don't want to preserve
            foreach ($file in $filesToDelete) {
                try {
                    Remove-Item $file.FullName -Force -ErrorAction SilentlyContinue
                    Write-Host "  Removed: $($file.Name)" -ForegroundColor DarkGray
                }
                catch {
                    Write-Warning "Could not remove: $($file.Name)"
                }
            }
            
            # Show preserved files
            $preservedFiles = Get-ChildItem -Path $buildDir -Recurse -Force -File -ErrorAction SilentlyContinue
            if ($preservedFiles.Count -gt 0) {
                Write-Host "  Preserved files:" -ForegroundColor Cyan
                foreach ($file in $preservedFiles) {
                    Write-Host "    - $($file.Name)" -ForegroundColor Green
                }
            }
            
            Write-Host "[OK] Cleaned build directory (preserved important files)" -ForegroundColor Gray
        }
        
        # Clean Cargo specifically
        if (Test-Command "cargo") {
            Write-Host "Running cargo clean..." -ForegroundColor Gray
            & cargo clean
        }
        
        Write-Host "[OK] Clean completed" -ForegroundColor Green
        
    }
    catch {
        Write-Error "Clean failed: $_"
        throw
    }
    finally {
        Pop-Location
        Write-EndStep
    }
}

function Step-Build {
    Write-Step "Building Rust Extension"
    
    Push-Location $ProjectRoot
    try {
        # Set build environment
        $env:RUSTFLAGS = "-C target-cpu=native"
        $env:RUST_BACKTRACE = if ($Verbose) { "full" } else { "1" }
        
        # Verify maturin is available
        if (-not (Test-Path $MaturinExe)) {
            throw "Maturin not found: $MaturinExe"
        }
        
        $maturinVersion = & $MaturinExe --version
        Write-Host "[OK] Using: $maturinVersion" -ForegroundColor Green
        
        Write-Host "[OK] Environment configured" -ForegroundColor Green
        Write-Host "  RUSTFLAGS: $env:RUSTFLAGS" -ForegroundColor Gray
        Write-Host "  RUST_BACKTRACE: $env:RUST_BACKTRACE" -ForegroundColor Gray
        
    }
    catch {
        Write-Error "Build setup failed: $_"
        throw
    }
    finally {
        Pop-Location
        Write-EndStep
    }
}

function Step-CreateWheel {
    Write-Step "Creating Python Wheel"
    
    Push-Location $ProjectRoot
    try {
        # Build arguments
        $buildArgs = @("build")
        
        if ($Configuration -eq "Release") {
            $buildArgs += "--release"
        }
        
        $buildArgs += "--strip"  # Strip debug symbols for smaller wheels
        
        if ($Verbose) {
            $buildArgs += "--verbose"
        }
        
        Write-Host "Building wheel with: maturin $($buildArgs -join ' ')" -ForegroundColor Gray
        
        $buildStart = Get-Date
        & $MaturinExe @buildArgs
        $buildDuration = (Get-Date) - $buildStart
        
        if ($LASTEXITCODE -ne 0) {
            throw "Maturin build failed with exit code: $LASTEXITCODE"
        }
        
        Write-Host "[OK] Wheel built successfully in $($buildDuration.TotalSeconds.ToString('F1'))s" -ForegroundColor Green
        
        # List created wheels
        if (Test-Path $WheelsDir) {
            $wheels = Get-ChildItem -Path "$WheelsDir\*.whl"
            Write-Host "Created wheels:" -ForegroundColor Cyan
            foreach ($wheel in $wheels) {
                $size = [math]::Round($wheel.Length / 1MB, 2)
                Write-Host "  - $($wheel.Name) ($size MB)" -ForegroundColor Gray
            }
        }
        
    }
    catch {
        Write-Error "Wheel creation failed: $_"
        throw
    }
    finally {
        Pop-Location
        Write-EndStep
    }
}

function Step-InstallWheel {
    Write-Step "Installing FlashText2 Wheel"
    
    Push-Location $ProjectRoot
    try {
        # Find the latest wheel
        if (-not (Test-Path $WheelsDir)) {
            throw "Wheels directory not found: $WheelsDir"
        }
        
        $wheels = Get-ChildItem -Path "$WheelsDir\*.whl" | Sort-Object LastWriteTime -Descending
        if ($wheels.Count -eq 0) {
            throw "No wheel files found in $WheelsDir"
        }
        
        $latestWheel = $wheels[0]
        Write-Host "Installing wheel: $($latestWheel.Name)" -ForegroundColor Cyan
        
        # Install the wheel with force-reinstall (this will handle existing installations automatically)
        Write-Host "Installing/reinstalling wheel: $($latestWheel.Name)" -ForegroundColor Gray
        & $PythonExe -m pip install $latestWheel.FullName --force-reinstall --no-deps --quiet
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to install wheel: $($latestWheel.Name)"
        }
        
        # Verify installation
        $testScript = @"
try:
    import flashtext2
    version = getattr(flashtext2, '__version__', 'unknown')
    location = getattr(flashtext2, '__file__', 'unknown')
    print('[OK] FlashText2 {0} installed successfully'.format(version))
    print('Location: {0}'.format(location))
except ImportError as e:
    print('[ERROR] Failed to import FlashText2: {0}'.format(e))
    exit(1)
"@
        
        $result = & $PythonExe -c $testScript
        if ($LASTEXITCODE -ne 0) {
            throw "FlashText2 installation verification failed"
        }
        
        Write-Host $result -ForegroundColor Green
        
    }
    catch {
        Write-Error "Wheel installation failed: $_"
        throw
    }
    finally {
        Pop-Location
        Write-EndStep
    }
}

function Step-RunTests {
    Write-Step "Running Test Suite"
    
    Push-Location $ProjectRoot
    try {
        # Clean up existing pytest temp directories in system temp
        $userTemp = "$env:LOCALAPPDATA\Temp"
        $pytestTempPattern = "pytest-of-*"
        Get-ChildItem -Path $userTemp -Filter $pytestTempPattern -Directory -ErrorAction SilentlyContinue | 
        ForEach-Object { 
            try { 
                Remove-Item $_.FullName -Recurse -Force -ErrorAction SilentlyContinue
                Write-Host "Cleaned up system temp: $($_.Name)" -ForegroundColor Gray
            }
            catch { 
                Write-Warning "Could not clean system temp: $($_.Name)"
            }
        }

        $testsDir = "tests"
        if (-not (Test-Path $testsDir)) {
            Write-Warning "Tests directory not found: $testsDir"
            Add-TestResult -TestName "Test Discovery" -Status "skipped" -Message "No tests directory found"
            return
        }
        
        # Discover test files
        $testFiles = Get-ChildItem -Path $testsDir -Filter "test_*.py" -Recurse
        Write-Host "Discovered $($testFiles.Count) test files:" -ForegroundColor Cyan
        foreach ($file in $testFiles) {
            Write-Host "  - $($file.Name)" -ForegroundColor Gray
        }
        
        if ($testFiles.Count -eq 0) {
            Write-Warning "No test files found"
            Add-TestResult -TestName "Test Discovery" -Status "skipped" -Message "No test files found"
            return
        }
        
        # Set custom temp directory for pytest (pytest will create it automatically)
        $customTempDir = Join-Path $ProjectRoot "pytest-temp"
        
        # Prepare pytest arguments
        $pytestArgs = @(
            $testsDir,
            "-v",
            "--tb=short",
            "--strict-markers",
            "--basetemp=$customTempDir"  # pytest creates this automatically
        )
        
        # Add JSON report if pytest-json-report is available
        try {
            & $PythonExe -c "import pytest_jsonreport" 2>$null
            if ($LASTEXITCODE -eq 0) {
                $pytestArgs += "--json-report"
                $pytestArgs += "--json-report-file=$OutputPath\test-report.json"
            }
        }
        catch {}
        
        # Add HTML report if pytest-html is available
        try {
            & $PythonExe -c "import pytest_html" 2>$null
            if ($LASTEXITCODE -eq 0) {
                $pytestArgs += "--html=$OutputPath\test-report.html"
                $pytestArgs += "--self-contained-html"
            }
        }
        catch {}
        
        if ($Coverage) {
            $pytestArgs += @(
                "--cov=primp",
                "--cov-report=html:$OutputPath\coverage-html",
                "--cov-report=xml:$OutputPath\coverage.xml",
                "--cov-report=term-missing"
            )
        }
        
        if ($FailFast) {
            $pytestArgs += "-x"  # Stop on first failure
        }
        
        # Disable parallel execution to avoid temp directory permission issues
        # Comment out xdist to run tests sequentially
        # try {
        #     & $PythonExe -c "import xdist" 2>$null
        #     if ($LASTEXITCODE -eq 0) {
        #         $pytestArgs += "-n"
        #         $pytestArgs += "auto"  # Use all available cores
        #     }
        # } catch {}
        
        Write-Host "Running pytest with: $($pytestArgs -join ' ')" -ForegroundColor Gray
        
        $testStart = Get-Date
        & $PythonExe -m pytest @pytestArgs
        $testExitCode = $LASTEXITCODE
        $testDuration = (Get-Date) - $testStart
        
        Write-Host "[OK] Tests completed in $($testDuration.TotalSeconds.ToString('F1'))s" -ForegroundColor Green
        
        # Parse test results if JSON report exists
        $testReportPath = Join-Path $OutputPath "test-report.json"
        if (Test-Path $testReportPath) {
            try {
                $testReport = Get-Content $testReportPath | ConvertFrom-Json
                # Fix: Handle null/empty test result values properly
                $Global:TestResults.Total = if ($testReport.summary.total) { $testReport.summary.total } else { 0 }
                $Global:TestResults.Passed = if ($testReport.summary.passed) { $testReport.summary.passed } else { 0 }
                $Global:TestResults.Failed = if ($testReport.summary.failed) { $testReport.summary.failed } else { 0 }
                $Global:TestResults.Skipped = if ($testReport.summary.skipped) { $testReport.summary.skipped } else { 0 }
                
                Write-Host "Test Results:" -ForegroundColor Cyan
                Write-Host "  Total: $($Global:TestResults.Total)" -ForegroundColor White
                Write-Host "  Passed: $($Global:TestResults.Passed)" -ForegroundColor Green
                Write-Host "  Failed: $($Global:TestResults.Failed)" -ForegroundColor $(if ($Global:TestResults.Failed -eq 0) { 'Green' } else { 'Red' })
                Write-Host "  Skipped: $($Global:TestResults.Skipped)" -ForegroundColor Yellow
                
            }
            catch {
                Write-Warning "Could not parse test report: $_"
            }
        }
        
        # Clean up custom temp directory after tests
        if (Test-Path $customTempDir) {
            Remove-Item $customTempDir -Recurse -Force -ErrorAction SilentlyContinue
            Write-Host "Cleaned up pytest temp directory" -ForegroundColor Gray
        }
        
        # Handle test results
        if ($testExitCode -eq 0) {
            Write-Host "[OK] All tests passed!" -ForegroundColor Green
        }
        elseif ($testExitCode -eq 5) {
            Write-Warning "No tests were collected"
        }
        else {
            Write-Error "Tests failed with exit code: $testExitCode"
            if ($FailFast) {
                throw "Tests failed and fail-fast is enabled"
            }
        }
        
    }
    catch {
        Write-Error "Test execution failed: $_"
        throw
    }
    finally {
        Pop-Location
        Write-EndStep
    }
}

function Step-CollectArtifacts {
    Write-Step "Collecting Build Artifacts"
    
    try {
        # Copy wheels
        if (Test-Path $WheelsDir) {
            $wheels = Get-ChildItem -Path "$WheelsDir\*.whl"
            foreach ($wheel in $wheels) {
                Copy-Item $wheel.FullName $ArtifactsPath
                Write-Host "[OK] Collected: $($wheel.Name)" -ForegroundColor Green
            }
        }
        
        # Copy test reports (from OutputPath)
        $reports = @(
            "test-report.html",
            "test-report.json",
            "coverage.xml"
        )
        
        foreach ($report in $reports) {
            $reportPath = Join-Path $OutputPath $report
            if (Test-Path $reportPath) {
                Copy-Item $reportPath $ArtifactsPath
                Write-Host "[OK] Collected: $report" -ForegroundColor Green
            }
        }
        
        # Copy coverage HTML report
        $coverageHtml = Join-Path $OutputPath "coverage-html"
        if (Test-Path $coverageHtml) {
            $coverageArtifact = Join-Path $ArtifactsPath "coverage-html"
            Copy-Item $coverageHtml $coverageArtifact -Recurse -Force
            Write-Host "[OK] Collected: coverage-html/" -ForegroundColor Green
        }
        
        # Create build manifest
        $manifest = @{
            build_time     = $Global:BuildStartTime.ToString("yyyy-MM-dd HH:mm:ss UTC")
            configuration  = $Configuration
            platform       = $Platform
            python_version = $PythonVersion
            test_results   = $Global:TestResults
            artifacts      = (Get-ChildItem $ArtifactsPath | Select-Object Name, Length, LastWriteTime)
        }
        
        $manifest | ConvertTo-Json -Depth 3 | Out-File (Join-Path $ArtifactsPath "build-manifest.json")
        
        Write-Host "[OK] Build manifest created" -ForegroundColor Green
        
    }
    catch {
        Write-Warning "Failed to collect some artifacts: $_"
    }
    finally {
        Write-EndStep
    }
}

function Step-GenerateReport {
    Write-Step "Generating Build Report"
    
    try {
        $buildDuration = (Get-Date) - $Global:BuildStartTime
        
        $report = @"
# PRIMP Build Report

**Build Time:** $($Global:BuildStartTime.ToString("yyyy-MM-dd HH:mm:ss UTC"))
**Duration:** $($buildDuration.ToString("hh\:mm\:ss"))
**Configuration:** $Configuration
**Platform:** $Platform

## Test Results
- **Total Tests:** $($Global:TestResults.Total)
- **Passed:** $($Global:TestResults.Passed) [OK]
- **Failed:** $($Global:TestResults.Failed) $(if ($Global:TestResults.Failed -gt 0) { '[FAIL]' } else { '[OK]' })
- **Skipped:** $($Global:TestResults.Skipped) [SKIP]

## Build Status
$(if ($Global:TestResults.Failed -eq 0) { '[OK] **BUILD SUCCESSFUL**' } else { '[FAIL] **BUILD FAILED**' })

## Artifacts
$((Get-ChildItem $ArtifactsPath | ForEach-Object { "- $($_.Name)" }) -join "`n")

---
*Generated by PRIMP CI/CD Pipeline*
"@

        $report | Out-File (Join-Path $ArtifactsPath "BUILD-REPORT.md")
        
        Write-Host $report -ForegroundColor Cyan
        
    }
    catch {
        Write-Warning "Failed to generate build report: $_"
    }
    finally {
        Write-EndStep
    }
}

# Main execution
try {
    Invoke-Build
    
    if ($Global:TestResults.Failed -gt 0) {
        Write-Host "Build completed with test failures" -ForegroundColor Yellow
        exit 1
    }
    else {
        Write-Host "Build completed successfully!" -ForegroundColor Green
        exit 0
    }
    
}
catch {
    Write-Host "Build failed: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "Stack trace:" -ForegroundColor Gray
    Write-Host $_.ScriptStackTrace -ForegroundColor Gray
    exit 1
}
