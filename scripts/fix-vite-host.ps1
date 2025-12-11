[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string]$RootPath = (Get-Location).Path,
    [string]$BindHost = "localhost",
    [int]$Port = 5173,
    [switch]$StopProcesses,
    [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# ---------------------------------------------------------
# LOG HELPERS (use Write-Verbose for Info; -Verbose when running)
# ---------------------------------------------------------
function Info([string]$msg)  { Write-Verbose $msg }
function Warn([string]$msg)  { Write-Warning $msg }
function Fail([string]$msg)  { Write-Error $msg }

# ---------------------------------------------------------
# BACKUP HELPERS (singular noun)
# ---------------------------------------------------------
function Backup-IfExist {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)][string]$Path
    )

    if (-not (Test-Path $Path)) { return $null }

    $ts = (Get-Date).ToString("yyyyMMdd_HHmmss")
    $bak = "$Path.bak.$ts"

    if ($PSCmdlet.ShouldProcess($Path, "Create backup -> $bak")) {
        try {
            Copy-Item -Path $Path -Destination $bak -Force -ErrorAction Stop
            Info "Backup created: $bak"
            return $bak
        } catch {
            Warn "Backup failed for $Path : $($_.Exception.Message)"
            return $null
        }
    } else {
        Info "[WhatIf] Would create backup: $bak"
        return $null
    }
}

# ---------------------------------------------------------
# JSON EDITOR — SAFE (NO REGEX) and supports ShouldProcess
# ---------------------------------------------------------
function Update-PackageJson-Safely {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)][string]$File,
        [Parameter(Mandatory = $true)][string]$DevScriptValue
    )

    if (-not (Test-Path $File)) {
        Warn "package.json not found: $File"
        return
    }

    Info "Updating package.json: $File"

    $jsonRaw = Get-Content -Raw $File -Encoding UTF8
    try {
        $json = $jsonRaw | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        Fail "JSON parse failed: $File : $($_.Exception.Message)"
        return
    }

    # Ensure scripts object exists
    if (-not ($json.PSObject.Properties.Name -contains "scripts")) {
        $json | Add-Member -Force -NotePropertyName "scripts" -NotePropertyValue (@{})
    }
    if ($null -eq $json.scripts) { $json.scripts = @{} }

    # If the current value already equals desired, nothing to do
    if ($json.scripts.dev -eq $DevScriptValue) {
        Info "package.json scripts.dev already set to desired value."
        return
    }

    # Prepare action description
    $action = "Update scripts.dev in $File to: $DevScriptValue"

    if ($PSCmdlet.ShouldProcess($File, $action)) {
        Backup-IfExist -Path $File | Out-Null

        if (-not $DryRun) {
            # ConvertTo-Json will reformat file — acceptable in most repos.
            $json.scripts.dev = $DevScriptValue
            $json | ConvertTo-Json -Depth 20 | Set-Content -Path $File -Encoding UTF8
            Info "Updated package.json scripts.dev"
        } else {
            Info "[DRYRUN] Would update package.json scripts.dev in: $File"
        }
    } else {
        Info "[WhatIf] $action"
    }
}

# ---------------------------------------------------------
# WRITE vite config SAFELY (TS or JS depending on file extension)
# ---------------------------------------------------------
function Write-ViteConfig {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)][string]$File
    )

    $ext = [System.IO.Path]::GetExtension($File).ToLowerInvariant()

    if ($ext -eq ".js") {
        $content = @'
const { defineConfig } = require("vite");

module.exports = defineConfig({
  server: {
    host: "' + $BindHost + '",
    port: ' + $Port + ',
    strictPort: true
  }
});
'@
    } else {
        # Default to TypeScript style
        $content = @'
import { defineConfig } from "vite";

export default defineConfig({
  server: {
    host: "' + $BindHost + '",
    port: ' + $Port + ',
    strictPort: true
  }
});
'@
    }

    $action = "Write vite config to $File (extension: $ext)"

    if ($PSCmdlet.ShouldProcess($File, $action)) {
        Backup-IfExist -Path $File | Out-Null
        if (-not $DryRun) {
            Set-Content -Path $File -Value $content -Encoding UTF8
            Info "Wrote vite config: $File"
        } else {
            Info "[DRYRUN] Would write vite config to: $File"
        }
    } else {
        Info "[WhatIf] $action"
    }
}

# ---------------------------------------------------------
# KILL PORT LISTENER (singular noun + ShouldProcess)
# ---------------------------------------------------------
function Stop-PortListener {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([Parameter(Mandatory = $true)][int]$PortNumber)

    Info "Checking processes listening on port $PortNumber..."

    $foundAny = $false
    try {
        $conns = Get-NetTCPConnection -LocalPort $PortNumber -State Listen -ErrorAction SilentlyContinue
        if ($conns) {
            foreach ($c in $conns) {
                $owning = $c.OwningProcess
                try {
                    $proc = Get-Process -Id $owning -ErrorAction Stop
                    $foundAny = $true
                    $action = "Stop process id $($proc.Id) ($($proc.ProcessName)) listening on port $PortNumber"
                    if ($PSCmdlet.ShouldProcess($proc.Id.ToString(), $action)) {
                        if (-not $DryRun) {
                            Stop-Process -Id $proc.Id -Force -ErrorAction Stop
                            Info "Stopped PID $($proc.Id) $($proc.ProcessName)"
                        } else {
                            Info "[DRYRUN] Would stop PID $($proc.Id) $($proc.ProcessName)"
                        }
                    } else {
                        Info "[WhatIf] $action"
                    }
                } catch {
                    Warn "Could not inspect/stop process $owning : $($_.Exception.Message)"
                }
            }
        }
    } catch {
        Warn "Get-NetTCPConnection failed: $($_.Exception.Message)"
    }

    if (-not $foundAny) {
        # fallback: netstat parse
        try {
            $lines = & netstat -ano 2>$null | Select-String "LISTENING" | Select-String ":$PortNumber\b"
            foreach ($ln in $lines) {
                $cols = ($ln -replace '^\s+','' -split '\s+') | Where-Object { $_ -ne '' }
                $foundPid = $cols[-1]
                if ($foundPid -and ($foundPid -as [int])) {
                    try {
                        $proc = Get-Process -Id [int]$foundPid -ErrorAction Stop
                        $action = "Stop process id $($proc.Id) ($($proc.ProcessName)) [netstat]"
                        if ($PSCmdlet.ShouldProcess($proc.Id.ToString(), $action)) {
                            if (-not $DryRun) {
                                Stop-Process -Id $proc.Id -Force -ErrorAction Stop
                                Info "Stopped (netstat) PID $($proc.Id) $($proc.ProcessName)"
                            } else {
                                Info "[DRYRUN] Would stop (netstat) PID $($proc.Id) $($proc.ProcessName)"
                            }
                        } else {
                            Info "[WhatIf] $action"
                        }
                    } catch {
                        Warn "Could not stop process $foundPid : $($_.Exception.Message)"
                    }
                }
            }
        } catch {
            Warn "Netstat fallback failed: $($_.Exception.Message)"
        }
    }
}

# ---------------------------------------------------------
# MAIN SCRIPT LOGIC
# ---------------------------------------------------------
Info "RootPath = $RootPath"
$Renderer = Join-Path $RootPath "renderer"

$PkgJson = Join-Path $Renderer "package.json"
$ViteTs   = Join-Path $Renderer "vite.config.ts"
$ViteJs   = Join-Path $Renderer "vite.config.js"
$CacheDir = Join-Path $Renderer ".vite"

Info "Using host '$BindHost' and port $Port"
$DevScript = "vite --host $BindHost --port $Port"

# 1) Update package.json
Update-PackageJson-Safely -File $PkgJson -DevScriptValue $DevScript

# 2) Update vite config
if (Test-Path $ViteTs) {
    Write-ViteConfig -File $ViteTs
    if (Test-Path $ViteJs) {
        Backup-IfExist -Path $ViteJs | Out-Null
        if ($PSCmdlet.ShouldProcess($ViteJs, "Remove conflicting vite.config.js")) {
            if (-not $DryRun) { Remove-Item -Path $ViteJs -Force -ErrorAction SilentlyContinue }
            Info "Removed conflicting vite.config.js"
        } else {
            Info "[WhatIf] Remove conflicting vite.config.js: $ViteJs"
        }
    }
}
elseif (Test-Path $ViteJs) {
    Write-ViteConfig -File $ViteJs
}
else {
    # prefer TypeScript config by default
    Write-ViteConfig -File $ViteTs
}

# 3) Remove cache
if (Test-Path $CacheDir) {
    $action = "Remove Vite cache folder $CacheDir"
    if ($PSCmdlet.ShouldProcess($CacheDir, $action)) {
        Backup-IfExist -Path $CacheDir | Out-Null
        if (-not $DryRun) { Remove-Item -Path $CacheDir -Recurse -Force -ErrorAction SilentlyContinue }
        Info "Removed Vite cache: $CacheDir"
    } else {
        Info "[WhatIf] $action"
    }
}

# 4) Optional port kill
if ($StopProcesses) {
    Stop-PortListener -PortNumber $Port
}

# 5) Start renderer dev server
$startAction = "Start renderer dev server in $Renderer (npm run dev)"
if ($PSCmdlet.ShouldProcess($Renderer, $startAction)) {
    if (-not $DryRun) {
        if (-not (Test-Path $Renderer)) {
            Warn "Renderer folder not found: $Renderer. Cannot start dev server."
        } else {
            $cmd = "npm run dev"
            Start-Process -FilePath pwsh -ArgumentList "-NoExit","-NoProfile","-Command","Set-Location -LiteralPath `"$Renderer`"; $cmd" -WindowStyle Normal
            Info "Started renderer dev server (window opened)."
        }
    } else {
        Info "[DRYRUN] Would start renderer dev server in: $Renderer"
    }
} else {
    Info "[WhatIf] $startAction"
}

# Final message (use Write-Output so it can be captured)
Write-Output "DONE — host & port fixed, renderer started (if not DryRun)."

