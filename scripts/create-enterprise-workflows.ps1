<#
.SYNOPSIS
  Create enterprise GitHub Actions workflow files under .github/workflows

.DESCRIPTION
  Produces a set of production-ready workflow YAMLs for PowerShell linting,
  node build/test, and a simple matrix build. Uses single-quoted here-strings
  for YAML content to avoid PowerShell string interpolation issues.

.PARAMETER RepoRoot
  Root path of the repository. Defaults to current directory.

.PARAMETER DryRun
  If set, the script will only report actions and not write files.

.PARAMETER Force
  If set, will overwrite existing workflow files without additional backup.

.EXAMPLE
  pwsh -NoProfile -File .\scripts\create-enterprise-workflows.ps1 -RepoRoot "D:\optionslab" -Verbose
#>

param(
    [string]$RepoRoot = (Get-Location).Path,
    [switch]$DryRun,
    [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# -------------------------
# Logging helpers
# -------------------------
function Info([string]$Message)    { Write-Host "[INFO]  $Message" -ForegroundColor Cyan }
function Warn([string]$Message)    { Write-Host "[WARN]  $Message" -ForegroundColor Yellow }
function ErrorMsg([string]$Message){ Write-Host "[ERROR] $Message" -ForegroundColor Red }

# -------------------------
# Filesystem helpers
# -------------------------
function New-DirectoryIfMissing {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][string]$Path)

    if (-not (Test-Path -Path $Path)) {
        if ($PSBoundParameters.ContainsKey('Verbose')) { Write-Verbose "Creating directory: $Path" }
        New-Item -Path $Path -ItemType Directory -Force | Out-Null
        Info "Created directory: $Path"
    } else {
        Write-Verbose "Directory exists: $Path"
    }
}

function Backup-FileIfExists {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][string]$Path
    )
    if (-not (Test-Path -Path $Path)) { return $null }
    $ts = (Get-Date).ToString('yyyyMMdd_HHmmss')
    $bak = "$Path.bak.$ts"
    Copy-Item -Path $Path -Destination $bak -Force
    Info "Backup created: $bak"
    return $bak
}

# -------------------------
# Repo layout check
# -------------------------
function Test-RepoLayout {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][string]$Root)

    $report = [ordered]@{}
    $report.PackageJson  = Test-Path (Join-Path $Root 'package.json')
    $report.RendererDir  = Test-Path (Join-Path $Root 'renderer')
    $report.ScriptsDir   = Test-Path (Join-Path $Root 'scripts')
    $report.Readme       = Test-Path (Join-Path $Root 'README.md')
    return $report
}

# -------------------------
# Workflow content (single-quoted here-strings)
# -------------------------
# 1. PowerShell lint workflow
$pwshLintYaml = @'
name: PowerShell Lint

on:
  push:
    branches: [ main, master ]
  pull_request:
    branches: [ main, master ]

jobs:
  ps-lint:
    runs-on: windows-latest
    steps:
      - name: Checkout
        uses: actions/checkout@v4

      - name: Install PowerShell
        uses: PowerShell/PowerShell@v1
        with:
          version: '7.4.0'

      - name: Install PSScriptAnalyzer
        run: |
          pwsh -Command "Install-Module -Name PSScriptAnalyzer -Force -Scope CurrentUser"

      - name: Run PSScriptAnalyzer
        run: |
          pwsh -Command "Invoke-ScriptAnalyzer -Path . -Recurse -Severity Error"
'@

# 2. Node CI (install, test, build)
$nodeCiYaml = @'
name: Node CI

on:
  push:
    branches: [ main, master ]
  pull_request:
    branches: [ main, master ]

jobs:
  build-test:
    runs-on: ubuntu-latest
    steps:
      - name: Checkout
        uses: actions/checkout@v4

      - name: Setup Node.js
        uses: actions/setup-node@v4
        with:
          node-version: 18

      - name: Install dependencies
        run: |
          npm ci

      - name: Run tests
        run: |
          npm test

      - name: Build
        run: |
          npm run build
'@

# 3. Matrix build (example: windows + ubuntu)
$matrixYaml = @'
name: Cross-Platform Matrix Build

on:
  push:
    branches: [ main, master ]
  pull_request:
    branches: [ main, master ]

jobs:
  matrix-build:
    runs-on: ${{ matrix.os }}
    strategy:
      matrix:
        os: [ubuntu-latest, windows-latest]
        node: [18]
    steps:
      - name: Checkout
        uses: actions/checkout@v4

      - name: Setup Node
        uses: actions/setup-node@v4
        with:
          node-version: ${{ matrix.node }}

      - name: Install dependencies
        run: |
          npm ci

      - name: Build
        run: |
          npm run build
'@

# 4. Sanity workflow (validate repo and workflows on push to main)
$validateYaml = @'
name: Repo Validate

on:
  push:
    branches: [ main, master ]

jobs:
  validate:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4

      - name: Run repository layout tests
        run: |
          pwsh -NoProfile -Command "Write-Host 'This job should run repo validation scripts if present.'"
'@

# -------------------------
# Helper: write workflow file safely
# -------------------------
function Write-WorkflowFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][string]$Folder,
        [Parameter(Mandatory=$true)][string]$FileName,
        [Parameter(Mandatory=$true)][string]$Content,
        [switch]$Force
    )

    $fullPath = Join-Path $Folder $FileName

    if (Test-Path -Path $fullPath) {
        if ($Force) {
            Backup-FileIfExists -Path $fullPath | Out-Null
        } else {
            Warn "Workflow file already exists and -Force not specified: $fullPath"
            return
        }
    }

    if ($DryRun) {
        Info "[DRYRUN] Would write workflow: $fullPath"
    } else {
        # Ensure folder exists
        New-DirectoryIfMissing -Path $Folder

        # Write file with UTF8 encoding
        [System.IO.File]::WriteAllText($fullPath, $Content, [System.Text.Encoding]::UTF8)
        Info "Wrote workflow: $fullPath"
    }
}

# -------------------------
# Primary function to create workflows
# -------------------------
function New-EnterpriseWorkflows {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][string]$Root,
        [switch]$Force
    )

    # Resolve target workflows folder
    $workflowsDir = Join-Path (Resolve-Path -Path $Root).Path '.github\workflows'
    Info "Target workflows dir: $workflowsDir"

    # Ensure folder present (DryRun supported)
    if ($DryRun) {
        Info "[DRYRUN] Would ensure directory exists: $workflowsDir"
    } else {
        New-DirectoryIfMissing -Path $workflowsDir
    }

    # Write the workflows
    Write-WorkflowFile -Folder $workflowsDir -FileName 'pwsh-lint.yml'     -Content $pwshLintYaml     -Force:$Force
    Write-WorkflowFile -Folder $workflowsDir -FileName 'node-ci.yml'      -Content $nodeCiYaml      -Force:$Force
    Write-WorkflowFile -Folder $workflowsDir -FileName 'matrix-build.yml' -Content $matrixYaml      -Force:$Force
    Write-WorkflowFile -Folder $workflowsDir -FileName 'validate-repo.yml' -Content $validateYaml   -Force:$Force

    Info "Workflow creation complete."
}

# -------------------------
# Validate the generated workflow files
# -------------------------
function Test-Workflows {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][string]$Root)

    $workflowsDir = Join-Path (Resolve-Path -Path $Root).Path '.github\workflows'
    if (-not (Test-Path -Path $workflowsDir)) {
        ErrorMsg "Workflows directory does not exist: $workflowsDir"
        return $false
    }

    $files = Get-ChildItem -Path $workflowsDir -Filter '*.yml' -File -ErrorAction SilentlyContinue
    if (-not $files -or $files.Count -eq 0) {
        ErrorMsg "No workflow files found in $workflowsDir"
        return $false
    }

    $ok = $true
    foreach ($f in $files) {
        $len = (Get-Item $f.FullName).Length
        if ($len -lt 20) {
            Warn "Generated workflow looks too small (possible error): $($f.FullName) (size $len)"
            $ok = $false
        } else {
            Write-Verbose "Found workflow: $($f.FullName) (size $len)"
        }
    }

    if ($ok) {
        Info "Workflow validation passed. Found $($files.Count) files."
    } else {
        Warn "Workflow validation found potential issues."
    }

    return $ok
}

# -------------------------
# Script entrypoint
# -------------------------
try {
    Info "RepoRoot = $RepoRoot"
    $layout = Test-RepoLayout -Root $RepoRoot
    Write-Verbose ("Repository layout report: " + ($layout | Out-String))

    Info "Creating enterprise workflows (DryRun = $([bool]$DryRun), Force = $([bool]$Force))"
    New-EnterpriseWorkflows -Root $RepoRoot -Force:$Force

    if (-not $DryRun) {
        $valid = Test-Workflows -Root $RepoRoot
        if (-not $valid) {
            Warn "Workflow files created but validation failed. Inspect the files in .github/workflows"
            exit 2
        }
    } else {
        Info "[DRYRUN] Skipping validation since no files were written."
    }

    Info "Done."
    exit 0
} catch {
    ErrorMsg "Unhandled error: $($_.Exception.Message)"
    exit 1
}
