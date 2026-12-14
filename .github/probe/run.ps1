$ErrorActionPreference = 'Continue'
function Run-Spec($name, $spec, $secs) {
  Write-Host "===== $name"
  $st = Join-Path $env:RUNNER_TEMP "st-$name"
  New-Item -ItemType Directory -Force -Path $st, "$st\tmp", "$st\cache" | Out-Null
  $env:XDG_STATE_HOME = $st
  $env:XDG_CACHE_HOME = "$st\cache"
  $env:TEMP = "$st\tmp"; $env:TMP = "$st\tmp"; $env:TMPDIR = "$st\tmp"; $env:XYNO_TEST_TMP = "$st\tmp"
  $env:XYNO_SPEC = $spec
  $env:XYNO_STEPS = "$st\steps.log"
  $p = Start-Process nvim -ArgumentList '--headless', '-S', 'tests/runner.lua' -PassThru -NoNewWindow -RedirectStandardOutput "$st\out.log" -RedirectStandardError "$st\err.log"
  $sw = [Diagnostics.Stopwatch]::StartNew()
  while (-not $p.HasExited -and $sw.Elapsed.TotalSeconds -lt $secs) {
    Start-Sleep -Seconds 2
    if (Select-String -Path "$st\out.log" -Pattern 'XYNO_RESULT' -Quiet) { Start-Sleep -Seconds 5; break }
  }
  $done = Select-String -Path "$st\out.log" -Pattern 'XYNO_RESULT' -Quiet
  if (-not $done) {
    Write-Host "PROBE HANG $name"
    Get-CimInstance Win32_Process | Where-Object { $_.Name -match 'nvim|codelldb|alpha|cargo|rust-analyzer' } | ForEach-Object { "$($_.ProcessId) $($_.ParentProcessId) $($_.Name)" }
  }
  if (-not $p.HasExited) { taskkill /T /F /PID $p.Id | Out-Null }
  Write-Host "--- out"; Get-Content "$st\out.log" -ErrorAction SilentlyContinue
  if (-not $done) {
    Write-Host "--- err"; Get-Content "$st\err.log" -Tail 40 -ErrorAction SilentlyContinue
    Write-Host "--- steps"; Get-Content "$st\steps.log" -Tail 60 -ErrorAction SilentlyContinue | ForEach-Object { if ($_.Length -gt 900) { $_.Substring(0, 900) } else { $_ } }
  }
}
if ($env:VARIANT -eq 'debugfix') {
  git apply --3way .github/probe/debug.patch
  if ($LASTEXITCODE -ne 0) { throw 'patch' }
}
if ($env:VARIANT -eq 'nextlock') {
  Copy-Item .github/probe/next-lock.json lazy-lock.json -Force
  nvim --headless "+Lazy! restore" +qa
  Run-Spec 'lens1' 'tests/ui-community_spec.lua' 420
  Run-Spec 'lens2' 'tests/ui-community_spec.lua' 420
} else {
  Run-Spec 'dbg1' 'tests/test-nextest_spec.lua' 240
  Run-Spec 'dbg2' 'tests/test-nextest_spec.lua' 240
  Run-Spec 'dbg3' 'tests/test-nextest_spec.lua' 240
  Run-Spec 'dbg4' 'tests/test-nextest_spec.lua' 240
}
