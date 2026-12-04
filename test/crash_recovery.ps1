param(
  [string]$Bin = "",
  [string]$Db = "",
  [string]$Out = ""
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
if (-not $Bin) { $Bin = Join-Path $root "_build/native/release/build/cmd/main/main.exe" }
if (-not $Db) { $Db = Join-Path $root "_build/crash-db" }
if (-not $Out) { $Out = Join-Path $root "submission/evidence/crash-recovery.json" }

if (Test-Path $Db) { Remove-Item -Recurse -Force $Db }
New-Item -ItemType Directory -Force (Split-Path -Parent $Out) | Out-Null

$process = Start-Process -FilePath $Bin -ArgumentList @("ingest", "--db", $Db, "--points", "100000") -PassThru -WindowStyle Hidden
Start-Sleep -Milliseconds 350
$forced = $false
if (-not $process.HasExited) {
  Stop-Process -Id $process.Id -Force
  $forced = $true
}
$process.WaitForExit()

$statsText = & $Bin stats --db $Db
$stats = $statsText | ConvertFrom-Json
if ($stats.stats.samples -le 0) { throw "crash test recovered no samples" }

$recoverText = & $Bin recover --db $Db
$recover = $recoverText | ConvertFrom-Json
if ($recover.stats.samples -ne $stats.stats.samples) { throw "snapshot recovery changed sample count" }

$afterText = & $Bin stats --db $Db
$after = $afterText | ConvertFrom-Json
if ($after.stats.samples -ne $stats.stats.samples) { throw "post-recovery stats differ" }

$evidence = [ordered]@{
  forced_termination = $forced
  recovered_samples = $stats.stats.samples
  recovered_series = $stats.stats.series
  wal_stopped_reason = $stats.wal_stopped_reason
  post_recover_samples = $after.stats.samples
  passed = $true
}
$evidence | ConvertTo-Json -Depth 8 | Set-Content -Encoding UTF8 $Out
Write-Output ($evidence | ConvertTo-Json -Depth 8)
