#!/usr/bin/env bash
#
# xcbuild.sh — xcodebuild wrapper that neutralises a host-injected git setting
# so Swift Package Manager can resolve dependencies.
#
# WHY THIS EXISTS
# ---------------
# This project is developed inside the GitHub desktop/CLI app, which injects
# the following environment variables into every shell it spawns:
#
#     GIT_CONFIG_COUNT=1
#     GIT_CONFIG_KEY_0=safe.bareRepository
#     GIT_CONFIG_VALUE_0=explicit
#
# That forces `safe.bareRepository=explicit` onto *every* git invocation. Swift
# Package Manager stores its dependency checkouts (SDWebImage, etc.) as *bare*
# git repositories and operates on them by path, which that setting forbids. As
# a result `xcodebuild` fails during "Resolve Package Graph" with:
#
#     fatal: cannot use bare repository '…' (safe.bareRepository is 'explicit')
#
# These env vars are re-injected for each new shell, so they can't be unset
# permanently. This wrapper relaxes only that one value back to git's default
# ("all") for the build subprocess, which lets SPM resolve packages. Nothing is
# changed globally and no other injected config is touched.
#
# USAGE
# -----
#   ./tools/xcbuild.sh <any xcodebuild args>
#
#   e.g. ./tools/xcbuild.sh -project Strozz.xcodeproj -scheme Strozz \
#          -destination "platform=tvOS,id=$DEVICE_ID" build
#
set -euo pipefail

# Only override when the host injected exactly the key we know about, so we
# don't clobber any other GIT_CONFIG_* the environment may legitimately set.
if [[ "${GIT_CONFIG_KEY_0:-}" == "safe.bareRepository" ]]; then
  export GIT_CONFIG_VALUE_0=all
fi

_xcbuild_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

source "$_xcbuild_root/tools/lib/apple-build-lease.sh"
acquire_apple_build_shared_lease "strozz/xcbuild"
install_apple_build_lease_traps

# Non-fatal secrets sanity check. The app's Config/App.xcconfig pulls local
# build secrets in via `#include? "<name>.xcconfig.local"` lines (gitignored,
# per-worktree). When one of those files is missing or empty the include
# silently no-ops, the keys resolve empty, and dependent features quietly
# disappear or fail at runtime — with a green build
# and no error. Surface that here so a build "without the correct keys" is
# visible instead of silent. Warnings only; external contributors can build
# without secrets on purpose, so this never fails the build. All output goes to
# stderr so stdout (parsed by callers, e.g. -showBuildSettings) stays clean.
if [[ "$*" != *"-showBuildSettings"* ]]; then
  _xcbuild_app_xcconfig="$_xcbuild_root/Config/App.xcconfig"
  if [[ -f "$_xcbuild_app_xcconfig" ]]; then
    while IFS= read -r _inc; do
      _f="$_xcbuild_root/Config/$_inc"
      if [[ ! -f "$_f" ]]; then
        echo "xcbuild.sh: WARNING: Config/$_inc is missing; the secrets it provides will be empty and dependent features may be unavailable. Run ./tools/bootstrap-worktree.sh" >&2
      elif ! grep -Eq '^[[:space:]]*[A-Za-z0-9_]+[[:space:]]*=[[:space:]]*[^[:space:]]' "$_f"; then
        echo "xcbuild.sh: WARNING: Config/$_inc has no non-empty values; dependent features may be unavailable." >&2
      fi
    done < <(grep -oE '#include\? +"[^"]+\.xcconfig\.local"' "$_xcbuild_app_xcconfig" | sed -E 's/.*"([^"]+)".*/\1/')
  fi
fi

# Derive the build number from the git commit count and pass it as a build
# setting, so CFBundleVersion is the real monotonic count for BOTH the app and
# its Top Shelf extension. Doing it as a setting (rather than patching the built
# Info.plist afterwards) means the value is baked in during normal plist
# processing and can't be silently reverted to the project default of "1".
_xcbuild_build_number="$(git -C "$_xcbuild_root" rev-list --count HEAD 2>/dev/null || true)"
_xcbuild_extra=()
if [[ -n "$_xcbuild_build_number" && "$*" != *"CURRENT_PROJECT_VERSION="* ]]; then
  _xcbuild_extra+=("CURRENT_PROJECT_VERSION=$_xcbuild_build_number")
fi

# Query-only invocations bypass the host build slot queue and cache flags so
# callers parsing stdout (-showBuildSettings, -list, etc.) stay fast and clean.
_xcbuild_is_query=0
for _arg in "$@"; do
  case "$_arg" in
    -showBuildSettings|-list|-version|-showdestinations|-showsdks|-showBuildTimingSummary)
      _xcbuild_is_query=1
      break
      ;;
  esac
done

if [[ "$_xcbuild_is_query" == "1" ]]; then
  exec xcodebuild "$@" ${_xcbuild_extra[@]+"${_xcbuild_extra[@]}"}
fi

# Enable Xcode's shared compilation/module caches and disable index-store churn
# on local builds unless explicitly disabled or running in CI.
if [[ "${CI:-}" != "true" && "${GITHUB_ACTIONS:-}" != "true" \
      && "${STROZZ_DISABLE_SHARED_CACHE:-0}" != "1" \
      && "${PLOZZ_DISABLE_SHARED_CACHE:-0}" != "1" ]]; then
  _xcbuild_dd_root="$HOME/Library/Developer/Xcode/DerivedData"
  if [[ "$*" != *"COMPILATION_CACHE_ENABLE_CACHING="* ]]; then
    _xcbuild_extra+=(
      "COMPILATION_CACHE_ENABLE_CACHING=YES"
      "COMPILATION_CACHE_CAS_PATH=$_xcbuild_dd_root/CompilationCache.noindex"
      "COMPILATION_CACHE_LIMIT_SIZE=20480"
    )
  fi
  if [[ "$*" != *"MODULE_CACHE_DIR="* ]]; then
    _xcbuild_extra+=("MODULE_CACHE_DIR=$_xcbuild_dd_root/ModuleCache.noindex")
  fi
  if [[ "$*" != *"COMPILER_INDEX_STORE_ENABLE="* ]]; then
    _xcbuild_extra+=("COMPILER_INDEX_STORE_ENABLE=NO")
  fi
fi

# Share the host-wide 2-slot build queue (~/.local/state/plozz-build-slots) with
# Plozz and scale -jobs dynamically (10 solo, 6 when another slot is busy).
_xcbuild_has_jobs=0
for _arg in "$@"; do
  if [[ "$_arg" == "-jobs" ]]; then
    _xcbuild_has_jobs=1
    break
  fi
done
_xcbuild_jobs_args=()
_xcbuild_jobs_auto=0
if [[ "$_xcbuild_has_jobs" == "0" ]]; then
  if [[ -n "${PLOZZ_XCODE_JOBS:-}" ]]; then
    _xcbuild_jobs_args=(-jobs "$PLOZZ_XCODE_JOBS")
  else
    _xcbuild_jobs_args=(-jobs 10)
    _xcbuild_jobs_auto=1
  fi
fi

_xcbuild_slots_dir="${PLOZZ_BUILD_SLOTS_DIR:-$HOME/.local/state/plozz-build-slots}"
_xcbuild_max_slots="${PLOZZ_MAX_CONCURRENT_BUILDS:-2}"
if [[ "${CI:-}" == "true" || "${GITHUB_ACTIONS:-}" == "true" || "$_xcbuild_max_slots" == "0" ]]; then
  exec xcodebuild ${_xcbuild_jobs_args[@]+"${_xcbuild_jobs_args[@]}"} "$@" ${_xcbuild_extra[@]+"${_xcbuild_extra[@]}"}
fi

_xcbuild_slot_script='
import fcntl
import os
import signal
import subprocess
import sys
import time
from pathlib import Path

slots_dir = Path(sys.argv[1])
max_slots = max(1, int(sys.argv[2]))
auto_jobs = sys.argv[3] == "1"
sep = sys.argv.index("--")
cmd = list(sys.argv[sep + 1 :])

slots_dir.mkdir(parents=True, exist_ok=True)
lock_fh = None
my_slot = -1
announced = False
while lock_fh is None:
    for idx in range(max_slots):
        p = slots_dir / f"slot-{idx}.lock"
        fh = p.open("a+")
        try:
            fcntl.flock(fh.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
            lock_fh = fh
            my_slot = idx
            break
        except BlockingIOError:
            fh.close()
    if lock_fh is None:
        if not announced:
            print(f"Waiting for shared host build slot ({max_slots} active)...", file=sys.stderr, flush=True)
            announced = True
        time.sleep(0.5)

keep_fds = []
for name in ("APPLE_BUILD_LEASE_FD",):
    raw = os.environ.get(name)
    if raw:
        try:
            fd = int(raw)
            if fd >= 3:
                os.fstat(fd)
                keep_fds.append(fd)
        except (ValueError, OSError):
            pass

if auto_jobs and max_slots > 1:
    sibling_busy = False
    for idx in range(max_slots):
        if idx == my_slot:
            continue
        probe_fh = (slots_dir / f"slot-{idx}.lock").open("a+")
        try:
            fcntl.flock(probe_fh.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            sibling_busy = True
        finally:
            probe_fh.close()
        if sibling_busy:
            break
    if sibling_busy:
        for idx in range(len(cmd) - 1):
            if cmd[idx] == "-jobs" and cmd[idx + 1] == "10":
                cmd[idx + 1] = "6"
                break

proc = None

def _forward(signum, _frame):
    if proc is not None and proc.poll() is None:
        try:
            proc.send_signal(signum)
        except OSError:
            pass

for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
    signal.signal(sig, _forward)

try:
    proc = subprocess.Popen(cmd, pass_fds=tuple(keep_fds))
    sys.exit(proc.wait())
finally:
    lock_fh.close()
'

/usr/bin/python3 -c "$_xcbuild_slot_script" "$_xcbuild_slots_dir" "$_xcbuild_max_slots" "$_xcbuild_jobs_auto" -- \
  xcodebuild ${_xcbuild_jobs_args[@]+"${_xcbuild_jobs_args[@]}"} "$@" ${_xcbuild_extra[@]+"${_xcbuild_extra[@]}"}
