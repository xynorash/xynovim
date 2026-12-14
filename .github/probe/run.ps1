$ErrorActionPreference = 'Continue'
$cdb = "${env:ProgramFiles(x86)}\Windows Kits\10\Debuggers\x64\cdb.exe"
Write-Host "cdb: $(Test-Path $cdb)"
$nvimDir = Split-Path (Get-Command nvim).Source
Get-ChildItem $nvimDir -Filter *.pdb | ForEach-Object { Write-Host "pdb: $($_.Name)" }
function Run-Spec($name, $spec, $secs) {
  Write-Host "===== $name"
  $st = Join-Path $env:RUNNER_TEMP "st-$name"
  New-Item -ItemType Directory -Force -Path $st, "$st\tmp", "$st\cache" | Out-Null
  $env:XDG_STATE_HOME = $st
  $env:XDG_CACHE_HOME = "$st\cache"
  $env:TEMP = "$st\tmp"; $env:TMP = "$st\tmp"; $env:TMPDIR = "$st\tmp"; $env:XYNO_TEST_TMP = "$st\tmp"
  $env:XYNO_SPEC = $spec
  $env:XYNO_STEPS = "$st\steps.log"
  if ($name -match '[1-5]$') { $env:XYNO_HOOK = '1' } else { Remove-Item Env:XYNO_HOOK -ErrorAction SilentlyContinue }
  $p = Start-Process nvim -ArgumentList '--headless', '-S', 'tests/runner.lua' -PassThru -NoNewWindow -RedirectStandardOutput "$st\out.log" -RedirectStandardError "$st\err.log"
  $sw = [Diagnostics.Stopwatch]::StartNew()
  while (-not $p.HasExited -and $sw.Elapsed.TotalSeconds -lt $secs) {
    Start-Sleep -Seconds 2
    if (Select-String -Path "$st\out.log" -Pattern 'XYNO_RESULT' -Quiet) { Start-Sleep -Seconds 3; break }
  }
  $done = Select-String -Path "$st\out.log" -Pattern 'XYNO_RESULT' -Quiet
  Get-Content "$st\out.log" -ErrorAction SilentlyContinue | Select-String -Pattern 'FAIL|XYNO_RESULT'
  if (-not $done) {
    Write-Host "PROBE HANG $name"
    $all = Get-CimInstance Win32_Process
    $mine = @($p.Id)
    for ($k = 0; $k -lt 4; $k++) { $mine += @($all | Where-Object { $mine -contains $_.ParentProcessId } | ForEach-Object { [int]$_.ProcessId }) }
    $mine = $mine | Sort-Object -Unique
    $all | Where-Object { $mine -contains $_.ProcessId } | ForEach-Object { "$($_.ProcessId) $($_.ParentProcessId) $($_.CommandLine)" }
    Get-Process -Id $mine -ErrorAction SilentlyContinue | ForEach-Object { "cpu1 $($_.Id) $($_.ProcessName) $($_.CPU)" }
    Start-Sleep -Seconds 10
    Get-Process -Id $mine -ErrorAction SilentlyContinue | ForEach-Object { "cpu2 $($_.Id) $($_.ProcessName) $($_.CPU)" }
    foreach ($proc in $all | Where-Object { $mine -contains $_.ProcessId -and ($_.Name -eq 'nvim.exe' -or $_.Name -eq 'codelldb.exe') }) {
      Write-Host "--- stacks of $($proc.ProcessId) $($proc.Name)"
      if ($proc.Name -eq 'nvim.exe' -and $proc.CommandLine -match 'runner') {
        & $cdb -pv -p $proc.ProcessId -y $nvimDir -lines -c '!runaway; ~0s; k 80; g; qd' 2>&1 | Select-Object -Last 130
        & $cdb -pv -p $proc.ProcessId -y $nvimDir -c '~0s; k 80; qd' 2>&1 | Select-Object -Last 90
      }
    }
    Write-Host "--- steps"; Get-Content "$st\steps.log" -ErrorAction SilentlyContinue | ForEach-Object { if ($_ -match 'event_output|config \{') { } else { $_ } } | Select-Object -Last 220
  }
  if (-not $p.HasExited) { taskkill /T /F /PID $p.Id | Out-Null }
}
git apply --3way .github/probe/debug.patch
if ($LASTEXITCODE -ne 0) { throw 'patch' }
foreach ($i in 1..8) { Run-Spec "dbg$i" 'tests/test-nextest_spec.lua' 120 }
