Get-Command cp, rm, sh -ErrorAction SilentlyContinue | Format-Table Name, Source
scripts\test.ps1 --timeout 600 -v zz-probe
