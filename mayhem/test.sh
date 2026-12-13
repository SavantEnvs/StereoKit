#!/usr/bin/env bash
#
# mayhem/test.sh — upstream's C# test suite (Examples/StereoKitTest -test) plus a known-answer probe over
# StereoKit's asset loaders, both built by mayhem/build.sh.
# exit 0 = pass. EDIT per repo. PATCH-grade oracle: after an agent patches the source, the grader
# rebuilds (build.sh) then runs this. DELETE this file if the repo has no meaningful tests.
#
# IMPORTANT:
#  * Must assert BEHAVIOR/OUTPUT, not just exit status. The oracle has to check asserted values /
#    golden-output diffs / known-answer results — so a PATCH that "fixes" a bug by making the program
#    exit(0) (or any no-op) FAILS here. Running inputs and checking only "exit 0 / didn't crash" is
#    NOT a functional test (it's trivially reward-hackable) — use the project's real assertion suite.
#  * Do NOT build here — mayhem/build.sh already compiled the test suite (with the project's normal
#    flags). This script only RUNS the pre-built tests and reports counts. If the test runner is
#    missing, that's a build.sh bug — fail loudly rather than silently rebuilding.
#  * REQUIRED OUTPUT — a CTRF (https://ctrf.io) summary so Mayhem/the PATCH grader reads the counts:
#      - writes a CTRF JSON report to ${CTRF_REPORT:-$SRC/ctrf-report.json}, and
#      - prints a one-line `CTRF {...}` marker to stdout (same JSON, compact).
#    Only `results.summary` (with tests/passed/failed/pending/skipped/other) is required.
#    Use the emit_ctrf helper below; it computes tests = passed+failed+skipped and sets the exit
#    code (0 iff failed==0). Map your framework's output to passed/failed/skipped.
set -uo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH
: "${MAYHEM_JOBS:=$(nproc)}"   # build parallelism; env-overridable, falls back to nproc (use -j"$MAYHEM_JOBS")
cd "$SRC"

# emit_ctrf <tool> <passed> <failed> [skipped] [pending] [other]
# Writes a CTRF report (file + stdout `CTRF {...}` marker) and returns non-zero iff failed>0.
emit_ctrf() {
  local tool="$1" passed="$2" failed="$3" skipped="${4:-0}" pending="${5:-0}" other="${6:-0}"
  local tests=$(( passed + failed + skipped + pending + other ))
  cat > "${CTRF_REPORT:-$SRC/ctrf-report.json}" <<JSON
{
  "results": {
    "tool": { "name": "$tool" },
    "summary": {
      "tests": $tests,
      "passed": $passed,
      "failed": $failed,
      "pending": $pending,
      "skipped": $skipped,
      "other": $other
    }
  }
}
JSON
  printf 'CTRF {"results":{"tool":{"name":"%s"},"summary":{"tests":%d,"passed":%d,"failed":%d,"pending":%d,"skipped":%d,"other":%d}}}\n' \
    "$tool" "$tests" "$passed" "$failed" "$pending" "$skipped" "$other"
  [ "$failed" -eq 0 ]
}

# 1) Upstream's test suite: the C# Examples/StereoKitTest app in `-test` mode, as tools/Run-Tests.ps1 runs
#    it on Linux (`LIBGL_ALWAYS_SOFTWARE=1 ... -test -noscreens`), plus `-headless` (AppMode.Offscreen)
#    because the image has no X server. It runs every ITest scene (Demo*, Test*, Doc*) in turn and logs
#    "Starting Scene: <name>" for each; a scene fails when it logs "Test failed for <check>" /
#    "Test CRASHED for <check>" (Tests.Test) or an exception (Tests.Update). Each scene is one CTRF test.
#    Scenes that never ran (the app died early) count as failed; so does a run that never reached
#    upstream's own "Testing passed!/FAILED" verdict.
#
#    Two upstream checks cannot pass on this platform and are reported as skipped, not failed (and the
#    app's own failure count must then equal exactly those):
#      - TestAssetsFromMemory.LoadModel reads "Assets/clipboard.glb", but the repo ships
#        Examples/Assets/Clipboard.glb; it only passes on a case-insensitive filesystem (Windows).
#      - TestTextures.CheckArrayCubemap: Mesa llvmpipe's OpenGL ES rejects the cubemap-array upload
#        ("[sk_gpu] skg_tex_set_contents_arr creation err: 0x500", GL_INVALID_ENUM); needs a GPU driver.
KNOWN_SKIPS="LoadModel CheckArrayCubemap"
APPDIR="$SRC/bin/x64_Release/StereoKitTest"
if [ ! -f "$APPDIR/StereoKitTest.dll" ]; then
  echo "missing $APPDIR/StereoKitTest.dll (build.sh should have built it)" >&2; emit_ctrf stereokit-test 0 1; exit 1
fi
# Scenes the app has on Linux: every ITest class, minus the files compiled only for UWP.
expected_scenes=$(grep -rLZE --include='*.cs' --exclude-dir='StereoKitTest_*' '^.{0,3}#if WINDOWS_UWP' "$SRC/Examples/StereoKitTest" \
  | xargs -0 grep -hoE 'class[[:space:]]+[A-Za-z0-9_]+[[:space:]]*:[[:space:]]*ITest\b' | wc -l)
log="$(cd "$APPDIR" && LIBGL_ALWAYS_SOFTWARE=1 timeout 1800 dotnet StereoKitTest.dll -test -noscreens -headless 2>&1)"
rc=$?
log="$(sed 's/\x1b\[[0-9;]*m//g' <<<"$log")"
read -r t_pass t_fail t_skip t_ran app_fail known done < <(awk -v skips="$KNOWN_SKIPS" '
  function close_scene() {
    if (name == "") { if (bad) { f++; print "FAIL: startup\n" body > "/dev/stderr" } }
    else if (bad) { f++; print "FAIL: scene " name "\n" body > "/dev/stderr" }
    else if (skip) { s++; print "SKIP: scene " name " (known platform failure: " skip ")" > "/dev/stderr" }
    else p++
    body = ""; bad = 0; skip = "" }
  BEGIN { n = split(skips, sk, " "); for (i = 1; i <= n; i++) known_skip[sk[i]] = 1
          name = ""; p = f = s = ran = known = app_fail = done = 0; body = "" }
  /Starting Scene: / { close_scene(); sub(/.*Starting Scene: /, ""); name = $0; ran++ }
  { body = body "    " $0 "\n" }
  /Test (failed|CRASHED) for / {
    chk = $0; sub(/.*Test (failed|CRASHED) for /, "", chk); sub(/!.*/, "", chk)
    if (chk in known_skip) { known++; skip = chk } else bad = 1
    next }
  /\[SK error\].*Exception/ { bad = 1 }
  /Testing passed!/ { done = 1 }
  /Testing FAILED: [0-9]+ failures/ { done = 1; x = $0; sub(/.*FAILED: /, "", x); app_fail = x + 0 }
  END { if (!done) bad = 1; close_scene(); print p, f, s, ran, app_fail, known, done }' <<<"$log")
missing=$(( expected_scenes - t_ran )); [ "$missing" -gt 0 ] || missing=0
echo "StereoKitTest: exit $rc; $t_ran of $expected_scenes scenes ran: $t_pass passed, $t_fail failed, $t_skip skipped (known), $missing never ran"
t_fail=$(( t_fail + missing ))
# A non-zero exit is only accepted when it is upstream's verdict on exactly the known skips.
if [ "$rc" -ne 0 ] && ! { [ "$done" -eq 1 ] && [ "$app_fail" -eq "$known" ]; }; then
  echo "StereoKitTest exit $rc is not explained by the known skips ($known of $app_fail failures)"
  [ "$t_fail" -gt 0 ] || t_fail=1
fi

# 2) Known-answer probe (mayhem/sk_oracle, normal flags, same libStereoKitC.so): loads Examples/Assets
#    models/textures/sounds through the C API and prints counts/sizes; each line must equal
#    mayhem/oracle_expected.txt.
ORACLE="$SRC/mayhem/build-test/sk_oracle"
EXPECTED="$SRC/mayhem/oracle_expected.txt"
if [ ! -x "$ORACLE" ]; then echo "missing $ORACLE (build.sh should have built it)" >&2; emit_ctrf stereokit-test 0 1; exit 1; fi
actual="$("$ORACLE" "$SRC/Examples/Assets" 2>/dev/null | grep -v '^\[SK' || true)"
passed=0; failed=0
while IFS= read -r want; do
  [ -n "$want" ] || continue
  if grep -qxF -- "$want" <<<"$actual"; then passed=$((passed+1)); echo "PASS: $want"
  else failed=$((failed+1)); echo "FAIL: expected '$want'"; fi
done < "$EXPECTED"
emit_ctrf stereokit-test "$(( t_pass + passed ))" "$(( t_fail + failed ))" "$t_skip"
