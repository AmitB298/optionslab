# dev-runner.ps1 (robust runner for renderer + electron + DB check)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Root detection
$scriptPath = $MyInvocation.MyCommand.Path
$root = if ($scriptPath) { Split-Path -Parent $scriptPath } else { (Get-Location).Path }

# Paths
$rendererDir = Join-Path $root 'renderer'
$logsDir     = Join-Path $root 'logs'
$dataDir     = Join-Path $root 'data'
$electronLog = Join-Path $logsDir 'electron.log'
$viteLog     = Join-Path $logsDir 'vite.log'
$dbDuck      = Join-Path $dataDir 'trading.duckdb'
$dbSqlite    = Join-Path $dataDir 'trading.db'

# Ensure directories exist
New-Item -ItemType Directory -Force -Path $logsDir   | Out-Null
New-Item -ItemType Directory -Force -Path $dataDir   | Out-Null

function Wait-For-Url {
  param($url, $timeout=60)
  $sw = [Diagnostics.Stopwatch]::StartNew()
  while ($sw.Elapsed.TotalSeconds -lt $timeout) {
    try {
      $r = Invoke-WebRequest -Uri $url -UseBasicParsing -Method GET -TimeoutSec 2 -ErrorAction Stop
      if ($r.StatusCode -ge 200 -and $r.StatusCode -lt 400) { return $true }
    } catch { Start-Sleep -Milliseconds 300 }
  }
  return $false
}

function Get-LastLines {
  param([string]$file, [int]$n=40)
  if (-not (Test-Path $file)) { return @() }
  try {
    $lines = Get-Content -Path $file -Tail $n -ErrorAction Stop
    if ($null -eq $lines) { return @() }
    if ($lines -is [string]) { return ,$lines } else { return $lines }
  } catch { return @() }
}

function Get-DB-RowCount {
  # Prefer DuckDB via node, otherwise sqlite3 CLI if available
  $nodeExe = Get-Command node -ErrorAction SilentlyContinue
  if ((Test-Path $dbDuck) -and ($null -ne $nodeExe)) {
    # create a small Node script (avoid inline regex literal parsing problems)
    $tmp = Join-Path $env:TEMP ("duck_count_{0}.js" -f (Get-Random))
    $content = @"
const duckdb = require('duckdb');
const dbPath = process.argv[2];
const db = new duckdb.Database(dbPath);
const c = db.connect();
c.all('SELECT count(*) AS cnt FROM ticks', (err, rows) => {
  if (err) { console.error('DUCKDB_ERR', err && err.message ? err.message : err); process.exit(2); }
  console.log(rows && rows[0] ? rows[0].cnt : 0);
  process.exit(0);
});
"@
    $content | Out-File -FilePath $tmp -Encoding utf8 -Force
    try {
      $out = & node $tmp $dbDuck 2>&1
      $rc = $LASTEXITCODE
      Remove-Item $tmp -Force -ErrorAction SilentlyContinue
      if ($rc -ne 0) { Write-Host "[db-check][duckdb] node returned error: $out"; return $null }
      $num = ($out | Select-String -Pattern '\d+' | ForEach-Object { $_.Matches[0].Value } | Select-Object -First 1)
      if ($num) { return [int]$num } else { return 0 }
    } catch {
      Remove-Item $tmp -Force -ErrorAction SilentlyContinue
      Write-Host "[db-check] duckdb node error: $_"
      return $null
    }
  } elseif (Test-Path $dbSqlite) {
    $sqlite3 = Get-Command sqlite3 -ErrorAction SilentlyContinue
    if ($sqlite3) {
      try {
        $q = "SELECT COUNT(*) FROM ticks;"
        $out = & sqlite3 $dbSqlite $q 2>&1
        if ($LASTEXITCODE -ne 0) { Write-Host "[db-check][sqlite] sqlite3 error: $out"; return $null }
        return [int]$out
      } catch {
        Write-Host "[db-check] sqlite error: $_"; return $null
      }
    } else {
      Write-Host "[db-check] sqlite DB present, but sqlite3 CLI not found."
      return $null
    }
  } else {
    return $null
  }
}

# Ensure renderer tsconfig.json exists for JSX support
$rendererTs = Join-Path $rendererDir 'tsconfig.json'
if (-not (Test-Path $rendererTs)) {
  $json = @{
    compilerOptions = @{
      target = "ES2020"
      module = "ESNext"
      jsx = "react-jsx"
      moduleResolution = "bundler"
      esModuleInterop = $true
      skipLibCheck = $true
      resolveJsonModule = $true
      types = @("vite/client")
    }
    include = @("src/**/*.ts","src/**/*.tsx","src/**/*.jsx","src/**/*.js")
  } | ConvertTo-Json -Depth 6
  $json | Out-File -FilePath $rendererTs -Encoding utf8 -Force
  Write-Host "[renderer] wrote renderer/tsconfig.json"
}

# Try to install @types (non-fatal)
if (Test-Path $rendererDir) {
  Push-Location $rendererDir
  try { npm install --no-audit --no-fund --save-dev @types/react @types/react-dom | Out-Null } catch { Write-Host "[renderer] npm install @types failed (non-fatal)." }
  Pop-Location
}

# Start renderer in new powershell terminal and pipe output to vite.log
$startRenderer = "cd `"$rendererDir`"; npm run dev 2>&1 | Tee-Object -FilePath `"$viteLog`""
Start-Process -FilePath pwsh -ArgumentList "-NoExit","-NoProfile","-Command",$startRenderer -WindowStyle Normal
Write-Host "[renderer] started; logs -> $viteLog"

# Probe ports 5173..5177 for renderer to become reachable
$rendererUrl = $null
for ($p=5173; $p -le 5177; $p++) {
  $probe = "http://localhost:$p/"
  Write-Host "[probe] $probe ..."
  if (Wait-For-Url -url $probe -timeout 8) { $rendererUrl = $probe.TrimEnd('/'); break }
}
if ($null -eq $rendererUrl) {
  Write-Host "[probe] renderer not reachable (timed out). Will still start Electron but it may fail to load remote URL."
} else {
  Write-Host "[probe] renderer reachable at $rendererUrl"
}

# Ensure tsconfig.electron.json exists
$tsElect = Join-Path $root 'tsconfig.electron.json'
if (-not (Test-Path $tsElect)) {
  $cfg = @{
    extends = "./tsconfig.json"
    compilerOptions = @{
      outDir = "dist"
      module = "CommonJS"
      target = "ES2020"
      noImplicitAny = $false
      skipLibCheck = $true
      moduleResolution = "node"
      esModuleInterop = $true
      resolveJsonModule = $true
      types = @("node")
    }
    include = @("electron/**/*","sql/**/*")
  } | ConvertTo-Json -Depth 6
  $cfg | Out-File -FilePath $tsElect -Encoding utf8 -Force
  Write-Host "[tsc] wrote tsconfig.electron.json"
}

# Compile electron TS
Write-Host "[tsc] compiling electron TypeScript..."
& npx tsc -p $tsElect 2>&1 | Tee-Object -FilePath (Join-Path $logsDir 'tsc.log')
Write-Host "[tsc] compile finished."

# Make sure logs file can be written to (try to release lock if needed)
$maxAttempts = 6
$attempt = 0
while ($attempt -lt $maxAttempts) {
  try {
    # If file exists, try append; else create
    if (Test-Path $electronLog) {
      Add-Content -Path $electronLog -Value "$(Get-Date -Format o) - runner: log-check"
    } else {
      # Try to create/rotate electron.log, but tolerate file lock:
$maxAttempts = 6
$ok = $false
for ($i=0; $i -lt $maxAttempts; $i++) {
  try {
    "" | Out-File -FilePath $electronLog -Encoding utf8 -Force
    $ok = $true
    break
  } catch {
    Start-Sleep -Milliseconds (200 * ($i + 1))
  }
}
if (-not $ok) {
  Write-Host "[runner] WARNING: cannot create/rotate $electronLog (locked). Continuing; electron will create its own log."
}
    }
    break
  } catch {
    Write-Host "[runner] cannot write electron.log (attempt $attempt) - will retry..."
    Start-Sleep -Seconds 1
    $attempt++
  }
}
if ($attempt -ge $maxAttempts) { Write-Host "[runner] WARNING: electron.log still locked. Continuing (electron process will create its own log if possible)." }

# Stop leftover electron/node processes (best-effort)
Write-Host "[process] stopping old electron/node processes (best-effort)"
Get-Process -Name electron,node -ErrorAction SilentlyContinue | ForEach-Object {
  try { Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue; Write-Host "Stopped PID $($_.Id) $($_.ProcessName)" } catch {}
}

# Start Electron (in hidden pwsh) and redirect logs to electron.log
$electronStart = "npx electron . 2>&1 | Tee-Object -FilePath `"$electronLog`""
Start-Process -FilePath pwsh -ArgumentList "-NoProfile","-Command",$electronStart -WindowStyle Hidden
Write-Host "[electron] started; logs -> $electronLog"

# Monitor: tail electron log and DB check every 5s
Write-Host "[monitor] tailing electron log and checking DB every 5s. Ctrl+C to stop."
while ($true) {
  Start-Sleep -Seconds 5
  $lines = Get-LastLines -file $electronLog -n 40
  if ($lines -and $lines.Length -gt 0) {
    $lines | Select-Object -Last 10 | ForEach-Object { Write-Host "[ELOG] $_" }
  } else {
    Write-Host "[ELOG] (no lines yet)"
  }
  $count = Get-DB-RowCount
  if ($null -ne $count) {
    Write-Host "[DB] ticks count: $count"
  } else {
    if ((Test-Path $dbDuck) -or (Test-Path $dbSqlite)) {
      Write-Host "[DB] DB exists but could not query (maybe missing table or missing sqlite3/node+duckdb)."
    } else {
      Write-Host "[DB] No DB file found yet."
    }
  }
}



