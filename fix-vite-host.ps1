<#
.SYNOPSIS
  Fix Vite host binding (127.0.0.1 -> localhost or 0.0.0.0), update vite config and package.json, clear cache,
  optionally stop processes holding the requested port, start renderer dev server and dev-runner.

.DESCRIPTION
  Idempotent-ish. Makes backups. Shows clear status and does best-effort checks.

.PARAMETER Root
  Project root. Default: current directory.

.PARAMETER BindHost
  Host to bind Vite to. Default: 'localhost'. Use '0.0.0.0' to allow all interfaces.

.PARAMETER Port
  Port to use. Default: 5173.

.PARAMETER StopExisting
  If present, attempt to stop processes that are already listening on the port.

.EXAMPLE
  .\fix-vite-host.ps1 -Root "D:\optionslab" -BindHost localhost -Port 5173 -StopExisting
#>

param(
  [string]$Root = (Get-Location).Path,
  [string]$BindHost = "localhost",
  [int]$Port = 5173,
  [switch]$StopExisting
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Write-Note { param($m) Write-Host "[INFO] $m" -ForegroundColor Cyan }
function Write-Warn { param($m) Write-Host "[WARN] $m" -ForegroundColor Yellow }
function Write-Err  { param($m) Write-Host "[ERROR] $m" -ForegroundColor Red }

try {
  Write-Note "Root = $Root"
  if (-not (Test-Path $Root)) { throw "Root path not found: $Root" }

  Push-Location $Root

  # --- file paths
  $rendererDir = Join-Path $Root "renderer"
  if (-not (Test-Path $rendererDir)) {
    Write-Warn "renderer directory not found at $rendererDir — continuing but verify project structure."
  }

  $pkgPath = Join-Path $rendererDir "package.json"
  $viteTs = Join-Path $rendererDir "vite.config.ts"
  $viteJs = Join-Path $rendererDir "vite.config.js"
  $viteCache = Join-Path $rendererDir ".vite"
  $devRunner = Join-Path $Root "dev-runner.ps1"

  # --- backup helper
  function Backup-IfExists([string]$path) {
    if (Test-Path $path) {
      $bk = "$path.bak.$((Get-Date).ToString('yyyyMMdd_HHmmss'))"
      Copy-Item -Path $path -Destination $bk -Force
      Write-Note "Backed up $path -> $bk"
    }
  }

  # --- modify package.json safely (parse JSON)
  if (Test-Path $pkgPath) {
    Backup-IfExists $pkgPath
    $raw = Get-Content $pkgPath -Raw -ErrorAction Stop

    $json = $null
    try {
      $json = $raw | ConvertFrom-Json -ErrorAction Stop
    } catch {
      Write-Warn "package.json parse failed (invalid JSON). Will create a minimal package.json fallback."
      $json = $null
    }

    $desiredDev = "vite --host $BindHost --port $Port"

    if ($null -ne $json) {
      # Ensure scripts exists and is a plain hashtable we can edit
      $scriptsHash = @{}
      if ($json.PSObject.Properties['scripts']) {
        foreach ($p in $json.scripts.PSObject.Properties) { $scriptsHash[$p.Name] = $p.Value }
      }
      $scriptsHash["dev"] = $desiredDev
      if (-not $json.PSObject.Properties['build']) {
        $json | Add-Member -NotePropertyName build -NotePropertyValue "vite build"
      }

      # Replace scripts with the hashtable built
      $json.scripts = $scriptsHash

      $out = $json | ConvertTo-Json -Depth 10
      $out | Set-Content -Path $pkgPath -Encoding utf8
      Write-Note "Updated package.json scripts.dev -> '$desiredDev' and ensured build script."
    } else {
      # Safe fallback: write a minimal package.json containing scripts only.
      $projName = (Split-Path -Leaf $rendererDir)
      if (-not $projName) { $projName = "renderer" }
      $minimal = @{
        name = $projName
        version = "1.0.0"
        private = $true
        scripts = @{ dev = $desiredDev; build = "vite build" }
      } | ConvertTo-Json -Depth 6
      $minimal | Set-Content -Path $pkgPath -Encoding utf8
      Write-Note "Wrote minimal package.json fallback with dev -> $desiredDev"
    }
  } else {
    Write-Warn "package.json not found at $pkgPath — cannot update dev script automatically."
  }

  # --- update/create vite.config.ts (safe placeholder here-string)
  $tsTemplate = @'
import { defineConfig } from "vite";

export default defineConfig({
  server: {
    host: "__HOST__",
    port: __PORT__,
    strictPort: true
  }
});
'@

  # insert real host and port (no interpolation inside the here-string)
  $tsContent = $tsTemplate -replace "__HOST__", $BindHost -replace "__PORT__", $Port

  if (Test-Path $viteTs) {
    Backup-IfExists $viteTs
    try {
      $tsContent | Set-Content -Path $viteTs -Encoding utf8
      Write-Note "Wrote $viteTs with host $BindHost port $Port."
    } catch {
      $err = $_
      $msg = "Could not write $viteTs: $($err.ToString())"
      Write-Warn $msg
    }
    # remove vite.config.js if conflicting
    if (Test-Path $viteJs) {
      Backup-IfExists $viteJs
      try {
        Remove-Item $viteJs -Force -ErrorAction Stop
        Write-Note "Removed $viteJs to avoid config conflict (backup created)."
      } catch {
        $err = $_
        $msg = "Could not remove $viteJs: $($err.ToString()) (backup exists)."
        Write-Warn $msg
      }
    }
  } elseif (Test-Path $viteJs) {
    Backup-IfExists $viteJs
    # produce JS variant
    $jsTemplate = $tsContent -replace 'import { defineConfig } from "vite";', 'const { defineConfig } = require("vite");' -replace 'export default defineConfig', 'module.exports = defineConfig'
    try {
      $jsTemplate | Set-Content -Path $viteJs -Encoding utf8
      Write-Note "Wrote $viteJs with host $BindHost port $Port."
    } catch {
      $err = $_
      $msg = "Could not write $viteJs: $($err.ToString())"
      Write-Warn $msg
    }
  } else {
    try {
      $tsContent | Set-Content -Path $viteTs -Encoding utf8
      Write-Note "Created new $viteTs with host $BindHost port $Port."
    } catch {
      $err = $_
      $msg = "Could not create $viteTs: $($err.ToString())"
      Write-Warn $msg
    }
  }

  # --- Remove .vite cache if present
  if (Test-Path $viteCache) {
    try {
      Remove-Item -Path $viteCache -Recurse -Force -ErrorAction Stop
      Write-Note "Removed Vite cache directory $viteCache"
    } catch {
      $err = $_
      $msg = "Could not remove $viteCache: $($err.ToString()). Try deleting manually."
      Write-Warn $msg
    }
  } else {
    Write-Note "Vite cache directory not present: $viteCache"
  }

  # --- stop processes listening on the port (best-effort)
  try {
    $listeners = Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue
    if ($listeners) {
      foreach ($l in $listeners) {
        $pid = $l.OwningProcess
        if ($StopExisting) {
          try {
            Write-Note "Stopping process PID=$pid (owner of port $Port)"
            Stop-Process -Id $pid -Force -ErrorAction Stop
            Start-Sleep -Milliseconds 300
          } catch {
            $err = $_
            $msg = "Could not stop PID $pid: $($err.ToString())"
            Write-Warn $msg
          }
        } else {
          Write-Note "Port $Port is currently listened by PID $pid. Use -StopExisting to force stop."
        }
      }
    } else {
      Write-Note "No process is currently listening on port $Port (according to Get-NetTCPConnection)."
    }
  } catch {
    $err = $_
    $msg = "Could not inspect listeners: $($err.ToString())"
    Write-Warn $msg
  }

  # --- ensure node modules for renderer (if renderer exists)
  if (Test-Path $rendererDir) {
    try {
      Push-Location $rendererDir
      Write-Note "Running npm install in $rendererDir (may be quick if up-to-date)."
      & npm install 2>$null
      Pop-Location
      Write-Note "npm install completed (renderer)."
    } catch {
      $err = $_
      $msg = "npm install had an error: $($err.ToString())"
      Write-Warn $msg
      Pop-Location -ErrorAction SilentlyContinue
    }
  }

  # --- start renderer dev server in new window
  if (Test-Path $rendererDir) {
    $cmd = "cd `"$rendererDir`"; npm run dev"
    Write-Note "Starting renderer dev server in new PowerShell window (host=$BindHost,port=$Port)."
    Start-Process -FilePath pwsh -ArgumentList "-NoExit","-NoProfile","-Command",$cmd -WindowStyle Normal
  } else {
    Write-Warn "renderer dir missing — cannot start renderer automatically."
  }

  # --- start dev-runner in new window (optional)
  if (Test-Path $devRunner) {
    $cmd2 = "cd `"$Root`"; powershell -ExecutionPolicy Bypass -File `"$devRunner`""
    Start-Process -FilePath pwsh -ArgumentList "-NoExit","-NoProfile","-Command",$cmd2 -WindowStyle Hidden
    Write-Note "Started dev-runner.ps1 in background (hidden window)."
  } else {
    Write-Warn "dev-runner.ps1 not found at $devRunner — skipping starting it."
  }

  # --- wait and probe HTTP
  Write-Note "Waiting up to 15s for renderer to be reachable at http://$BindHost`:$Port/ ..."
  $ok = $false
  for ($i=0; $i -lt 15; $i++) {
    Start-Sleep -Seconds 1
    try {
      $r = Invoke-WebRequest -Uri "http://$BindHost`:$Port/" -UseBasicParsing -TimeoutSec 2 -ErrorAction Stop
      if ($r.StatusCode -ge 200 -and $r.StatusCode -lt 400) {
        Write-Note "Renderer responded: HTTP $($r.StatusCode). Success."
        $ok = $true
        break
      }
    } catch {
      # continue retrying silently
    }
  }

  if (-not $ok) {
    Write-Warn "Renderer did not become reachable at http://$BindHost`:$Port/ — check the renderer window for errors."
  } else {
    Write-Note "Complete. Renderer listening on http://$BindHost`:$Port/ and dev-runner started (if present)."
  }

} catch {
  $err = $_
  Write-Err "Fatal: $($err.ToString())"
} finally {
  Pop-Location -ErrorAction SilentlyContinue
}
