$ErrorActionPreference = 'Continue'
function Run-Spec($name, $spec, $secs) {
  Write-Host "===== $name"
  $st = Join-Path $env:RUNNER_TEMP "st-$name"
  New-Item -ItemType Directory -Force -Path $st, "$st\tmp", "$st\cache" | Out-Null
  $env:XDG_STATE_HOME = $st
  $env:XDG_CACHE_HOME = "$st\cache"
  $env:TEMP = "$st\tmp"; $env:TMP = "$st\tmp"; $env:TMPDIR = "$st\tmp"; $env:XYNO_TEST_TMP = "$st\tmp"
  $env:XYNO_SPEC = $spec
  $p = Start-Process nvim -ArgumentList '--headless', '-S', 'tests/runner.lua' -PassThru -NoNewWindow -RedirectStandardOutput "$st\out.log" -RedirectStandardError "$st\err.log"
  $sw = [Diagnostics.Stopwatch]::StartNew()
  while (-not $p.HasExited -and $sw.Elapsed.TotalSeconds -lt $secs) {
    Start-Sleep -Seconds 2
    if (Select-String -Path "$st\out.log" -Pattern 'XYNO_RESULT' -Quiet) { Start-Sleep -Seconds 5; break }
  }
  if (-not $p.HasExited) { taskkill /T /F /PID $p.Id | Out-Null }
  Get-Content "$st\out.log" -ErrorAction SilentlyContinue | Select-String -Pattern 'FAIL|XYNO_RESULT|PROBE (lens|clients|status|env|late|lsplog)'
}
if ($env:VARIANT -like 'nextlock*') {
  Copy-Item .github/probe/next-lock.json lazy-lock.json -Force
  nvim --headless "+Lazy! restore" +qa
} elseif ($env:VARIANT -like 'cliponly*') {
  Copy-Item .github/probe/cliponly-lock.json lazy-lock.json -Force
  nvim --headless "+Lazy! restore" +qa
} elseif ($false) {
  Copy-Item ".github/probe/$($env:VARIANT)-lock.json" lazy-lock.json -Force
  nvim --headless "+Lazy! restore" +qa
}
Select-String -Path lazy-lock.json -Pattern 'xyno-rust|xyno-clipboard'
Run-Spec 'lens1' 'tests/ui-community_spec.lua' 480
Run-Spec 'lens2' 'tests/ui-community_spec.lua' 480
Run-Spec 'lens3' 'tests/ui-community_spec.lua' 480
