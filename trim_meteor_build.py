#!/usr/bin/env python3
"""Cuts Meteor's Windows release script down to: fetch ncnn and FFmpeg, then cargo build.
Run from the Nightfall repository root. Writes meteor/tools/build_exe_only.ps1."""
import sys
path = "meteor/tools/build_windows_release.ps1"
text = open(path, encoding="utf-8").read()
start = text.index("foreach ($extension in @('param', 'bin'))")
resume = text.index("New-Item -ItemType Directory -Path $out -Force")
marker = 'if ($LASTEXITCODE -ne 0) { throw "cargo build failed ($LASTEXITCODE)" }'
end = text.index(marker) + len(marker)
if not start < resume < end:
    sys.exit("build_windows_release.ps1 no longer has the expected layout")
open("meteor/tools/build_exe_only.ps1", "w", encoding="utf-8").write(
    text[:start] + text[resume:end] + "\n} finally { Pop-Location }\nWrite-Host \"ncnn at $NcnnDir\"\n")
print("wrote meteor/tools/build_exe_only.ps1")
