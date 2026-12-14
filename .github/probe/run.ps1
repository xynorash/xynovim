$ErrorActionPreference = 'Continue'
foreach ($i in 1..8) {
  Write-Host "===== dbg$i"
  nvim --clean -l scripts/test.lua --timeout 120 test-nextest
}
