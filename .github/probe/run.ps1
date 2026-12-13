$ErrorActionPreference = 'Continue'
function Run-Spec($name, $spec, $noRedirect, $secs) {
  Write-Host "===== $name"
  $st = Join-Path $env:RUNNER_TEMP "st-$name"
  New-Item -ItemType Directory -Force -Path $st, "$st\tmp", "$st\cache" | Out-Null
  $env:XDG_STATE_HOME = $st
  $env:XDG_CACHE_HOME = "$st\cache"
  $env:TEMP = "$st\tmp"; $env:TMP = "$st\tmp"; $env:TMPDIR = "$st\tmp"; $env:XYNO_TEST_TMP = "$st\tmp"
  $env:XYNO_SPEC = $spec
  $env:XYNO_STEPS = "$st\steps.log"
  if ($noRedirect) { $env:XYNO_NO_REDIRECT = '1' } else { Remove-Item Env:XYNO_NO_REDIRECT -ErrorAction SilentlyContinue }
  $p = Start-Process nvim -ArgumentList '--headless', '-S', 'tests/runner.lua' -PassThru -NoNewWindow -RedirectStandardOutput "$st\out.log" -RedirectStandardError "$st\err.log"
  if (-not $p.WaitForExit($secs * 1000)) {
    Write-Host "PROBE TIMEOUT after $secs s; processes:"
    Get-CimInstance Win32_Process | Where-Object { $_.Name -match 'nvim|codelldb|lldb|nextest|failing|alpha|cargo|rust-analyzer|conhost' } | ForEach-Object { "$($_.ProcessId) $($_.ParentProcessId) $($_.CommandLine)" }
    taskkill /T /F /PID $p.Id
  }
  Write-Host "--- out"; Get-Content "$st\out.log" -ErrorAction SilentlyContinue
  Write-Host "--- err"; Get-Content "$st\err.log" -Tail 40 -ErrorAction SilentlyContinue
  Write-Host "--- steps"; Get-Content "$st\steps.log" -Tail 200 -ErrorAction SilentlyContinue
  $dl = Get-ChildItem -Path $st -Recurse -Filter dap.log -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($dl) { Write-Host "--- dap.log $($dl.FullName)"; Get-Content $dl.FullName -Tail 80 | ForEach-Object { if ($_.Length -gt 600) { $_.Substring(0, 600) } else { $_ } } }
}
Run-Spec 'redirect' 'tests/test-nextest_spec.lua' $false 420
Run-Spec 'plain' 'tests/test-nextest_spec.lua' $true 420
Run-Spec 'lens' 'tests/ui-community_spec.lua' $false 600
