# create-and-run-tsconfig.ps1
# Usage: open Powershell in your project root and run:
#   ./create-and-run-tsconfig.ps1

Set-StrictMode -Version Latest

$root = (Get-Location).Path
$tsconfigPath = Join-Path $root "tsconfig.electron.json"

$tsconfigContent = @'
{
  "extends": "./tsconfig.json",
  "compilerOptions": {
    "outDir": "dist",
    "module": "CommonJS",
    "target": "ES2020",
    "noImplicitAny": false,
    "skipLibCheck": true,
    "moduleResolution": "node",
    "esModuleInterop": true,
    "resolveJsonModule": true,
    "types": ["node"]
  },
  "include": ["electron/**/*", "sql/**/*"]
}
'@

# Write the file
Write-Host "Writing $tsconfigPath ..."
$tsconfigContent | Out-File -FilePath $tsconfigPath -Encoding utf8 -Force
Write-Host "Created tsconfig.electron.json"

# Compile electron TypeScript only
Write-Host "`nRunning TypeScript compile for Electron files..."
$tscCmd = "npx tsc -p `"$tsconfigPath`""
Write-Host "Executing: $tscCmd"
$tscResult = & npx tsc -p "$tsconfigPath"
$exitCode = $LASTEXITCODE

if ($exitCode -ne 0) {
    Write-Host ""
    Write-Host "TypeScript compilation failed with exit code $exitCode." -ForegroundColor Red
    Write-Host "Please inspect the errors above and fix them before starting Electron."
    Exit $exitCode
}

Write-Host "`nTypeScript compiled successfully."

# Check for the compiled main file
$distMain = Join-Path $root "dist\electron\main.js"
if (-Not (Test-Path $distMain)) {
    Write-Host "Compiled main.js not found at $distMain" -ForegroundColor Yellow
    Write-Host "Make sure your electron/main.ts compiles to dist/electron/main.js"
    Exit 1
}

# Start the Electron main (node)
Write-Host "`nStarting Electron main (node $distMain) ..."
# Run node in a new process so the script can finish if user wants it to.
Start-Process -NoNewWindow -FilePath "node" -ArgumentList "`"$distMain`"" -WorkingDirectory $root

Write-Host "Electron should be starting. If you don't see the window, check the terminal output for errors."
