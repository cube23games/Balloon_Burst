#!/usr/bin/env bash
# Retry only transient Android/Gradle network failures on ephemeral CI runners.
# Permanent Dart, Kotlin or signing errors fail immediately.
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "Usage: bash tools/build_apk_with_network_retry.sh public|qa|qa-glow|qa-aura-v2|qa-frame-diag|qa-frame-phases|qa-android-presentation|qa-ui-build|qa-frame-scheduler|qa-wall-clock|qa-frame-request|qa-native-handoff|qa-clock-epoch|qa-app-frame|qa-paint-cost|qa-release-motion|qa-release-motion-aura|qa-release-motion-repaint|qa-benchmark|qa-benchmark-legacy|qa-benchmark-texture" >&2
  exit 64
fi
if [[ "$1" != public && "$1" != qa && "$1" != qa-glow && "$1" != qa-aura-v2 && "$1" != qa-frame-diag && "$1" != qa-frame-phases && "$1" != qa-android-presentation && "$1" != qa-ui-build && "$1" != qa-frame-scheduler && "$1" != qa-wall-clock && "$1" != qa-frame-request && "$1" != qa-native-handoff && "$1" != qa-clock-epoch && "$1" != qa-app-frame && "$1" != qa-paint-cost && "$1" != qa-release-motion && "$1" != qa-release-motion-aura && "$1" != qa-release-motion-repaint && "$1" != qa-benchmark && "$1" != qa-benchmark-legacy && "$1" != qa-benchmark-texture ]]; then
  echo "Usage: bash tools/build_apk_with_network_retry.sh public|qa|qa-glow|qa-aura-v2|qa-frame-diag|qa-frame-phases|qa-android-presentation|qa-ui-build|qa-frame-scheduler|qa-wall-clock|qa-frame-request|qa-native-handoff|qa-clock-epoch|qa-app-frame|qa-paint-cost|qa-release-motion|qa-release-motion-aura|qa-release-motion-repaint|qa-benchmark|qa-benchmark-legacy|qa-benchmark-texture" >&2
  exit 64
fi

mode="$1"
requested_backend=default
requested_surface=default
# One build-time rollback switch, independent of QA comparison variants.
release_texture_policy="${BB_RELEASE_TEXTURE_POLICY:-enabled}"
case "$release_texture_policy" in enabled|disabled) ;; *) echo "Invalid BB_RELEASE_TEXTURE_POLICY" >&2; exit 64 ;; esac
if [[ "$mode" == qa-benchmark-legacy ]]; then
  mode=qa-benchmark
  requested_backend=impellerDisabled
elif [[ "$mode" == qa-benchmark-texture ]]; then
  mode=qa-benchmark
  requested_surface=textureView
fi
: "${GITHUB_RUN_NUMBER:?A CI run number is required for monotonically increasing APK versionCode}"

command=(flutter build apk --release "--build-number=$GITHUB_RUN_NUMBER")
if [[ "$mode" == qa || "$mode" == qa-glow || "$mode" == qa-aura-v2 || "$mode" == qa-frame-diag || "$mode" == qa-frame-phases || "$mode" == qa-android-presentation || "$mode" == qa-ui-build || "$mode" == qa-frame-scheduler || "$mode" == qa-wall-clock || "$mode" == qa-frame-request || "$mode" == qa-native-handoff || "$mode" == qa-clock-epoch || "$mode" == qa-app-frame || "$mode" == qa-paint-cost ]]; then
  command+=(--dart-define=ENABLE_QA_AUTOTAP=true)
fi
if [[ "$mode" == qa-glow ]]; then
  command+=(--dart-define=TJ45B_GLOW_GRADIENT=true)
fi
if [[ "$mode" == qa-aura-v2 || "$mode" == qa-frame-diag || "$mode" == qa-frame-phases || "$mode" == qa-android-presentation || "$mode" == qa-ui-build || "$mode" == qa-frame-scheduler || "$mode" == qa-wall-clock || "$mode" == qa-frame-request || "$mode" == qa-native-handoff || "$mode" == qa-clock-epoch || "$mode" == qa-app-frame || "$mode" == qa-paint-cost ]]; then
  command+=(--dart-define=TJ45B_GLOW_AURA_V2=true)
fi
if [[ "$mode" == qa-frame-diag || "$mode" == qa-frame-phases || "$mode" == qa-android-presentation || "$mode" == qa-ui-build || "$mode" == qa-frame-scheduler || "$mode" == qa-wall-clock || "$mode" == qa-frame-request || "$mode" == qa-native-handoff || "$mode" == qa-clock-epoch || "$mode" == qa-app-frame || "$mode" == qa-paint-cost ]]; then
  command+=(--dart-define=TJ45D_FRAME_DIAG=true)
fi
if [[ "$mode" == qa-frame-phases || "$mode" == qa-android-presentation || "$mode" == qa-ui-build || "$mode" == qa-frame-scheduler || "$mode" == qa-wall-clock || "$mode" == qa-frame-request || "$mode" == qa-native-handoff || "$mode" == qa-clock-epoch || "$mode" == qa-app-frame || "$mode" == qa-paint-cost ]]; then
  command+=(--dart-define=TJ45E_FRAME_PHASES=true)
fi
if [[ "$mode" == qa-android-presentation || "$mode" == qa-ui-build || "$mode" == qa-frame-scheduler || "$mode" == qa-wall-clock || "$mode" == qa-frame-request || "$mode" == qa-native-handoff || "$mode" == qa-clock-epoch || "$mode" == qa-app-frame || "$mode" == qa-paint-cost ]]; then
  command+=(--dart-define=TJ45F_ANDROID_PRESENTATION=true)
fi
if [[ "$mode" == qa-ui-build || "$mode" == qa-frame-scheduler || "$mode" == qa-wall-clock || "$mode" == qa-frame-request || "$mode" == qa-native-handoff || "$mode" == qa-clock-epoch || "$mode" == qa-app-frame || "$mode" == qa-paint-cost ]]; then
  command+=(--dart-define=TJ45G_UI_BUILD=true)
fi
if [[ "$mode" == qa-frame-scheduler || "$mode" == qa-wall-clock || "$mode" == qa-frame-request || "$mode" == qa-native-handoff || "$mode" == qa-clock-epoch || "$mode" == qa-app-frame || "$mode" == qa-paint-cost ]]; then
  command+=(--dart-define=TJ45H_FRAME_SCHEDULER=true)
fi
if [[ "$mode" == qa-wall-clock || "$mode" == qa-frame-request || "$mode" == qa-native-handoff || "$mode" == qa-clock-epoch || "$mode" == qa-app-frame || "$mode" == qa-paint-cost ]]; then
  command+=(--dart-define=TJ45I_WALL_CLOCK_CORRELATION=true)
fi
if [[ "$mode" == qa-frame-request || "$mode" == qa-native-handoff || "$mode" == qa-clock-epoch || "$mode" == qa-app-frame || "$mode" == qa-paint-cost ]]; then
  command+=(--dart-define=TJ45K_FRAME_REQUEST=true)
fi
if [[ "$mode" == qa-native-handoff || "$mode" == qa-clock-epoch || "$mode" == qa-app-frame || "$mode" == qa-paint-cost ]]; then
  command+=(--dart-define=TJ45L_NATIVE_HANDOFF=true)
fi
if [[ "$mode" == qa-clock-epoch || "$mode" == qa-app-frame || "$mode" == qa-paint-cost ]]; then
  command+=(--dart-define=TJ45M_CLOCK_EPOCH=true)
fi
if [[ "$mode" == qa-app-frame ]]; then
  command+=(--dart-define=TJ45N_APP_FRAME_TRACE=true)
fi
if [[ "$mode" == qa-paint-cost ]]; then
  command+=(--dart-define=TJ45O_PAINT_COST=true)
fi

# Embed source provenance in the controlled benchmark and release-motion APKs.
# The release-motion control keeps public artwork and auto-tap settings;
# its aura challenger changes only the explicit V2 glow flag and variant ID;
# the independent benchmark retains its existing tight-aura diagnostics.
if [[ "$mode" == qa-benchmark || "$mode" == qa-release-motion || "$mode" == qa-release-motion-aura || "$mode" == qa-release-motion-repaint ]]; then
  # Identify the actual checkout, including a PR's synthetic merge commit,
  # rather than labeling a merge build with only the PR head SHA.
  # These are public CI identifiers, not signing credentials.
  : "${GITHUB_SHA:?Benchmark builds require a CI checkout SHA}"
  : "${GITHUB_RUN_ID:?Benchmark builds require a CI run ID}"
  : "${GITHUB_RUN_ATTEMPT:?Benchmark builds require a CI run attempt}"
  checkout_sha="$(git rev-parse --verify HEAD)"
  if [[ ! "$checkout_sha" =~ ^[0-9a-f]{40}$ || "$checkout_sha" != "$GITHUB_SHA" ]]; then
    echo "::error::Benchmark checkout SHA does not match CI source revision." >&2
    exit 1
  fi
  for ci_value in "$GITHUB_RUN_ID" "$GITHUB_RUN_NUMBER" "$GITHUB_RUN_ATTEMPT"; do
    if [[ ! "$ci_value" =~ ^[1-9][0-9]*$ ]]; then
      echo "::error::Invalid benchmark CI numeric identifier." >&2
      exit 1
    fi
  done
  command+=(
    "--dart-define=TJ45O_BUILD_COMMIT=$checkout_sha"
    "--dart-define=TJ45O_BUILD_RUN_ID=$GITHUB_RUN_ID"
    "--dart-define=TJ45O_BUILD_RUN_NUMBER=$GITHUB_RUN_NUMBER"
    "--dart-define=TJ45O_BUILD_RUN_ATTEMPT=$GITHUB_RUN_ATTEMPT"
    "--dart-define=TJ45O_BUILD_VARIANT=$mode"
  )
fi
if [[ "$mode" == qa-release-motion || "$mode" == qa-release-motion-aura || "$mode" == qa-release-motion-repaint ]]; then
  command+=(--dart-define=TJ45O_RELEASE_MOTION=true)
fi
if [[ "$mode" == qa-release-motion-aura ]]; then
  command+=(--dart-define=TJ45B_GLOW_AURA_V2=true)
fi
if [[ "$mode" == qa-release-motion-repaint ]]; then
  command+=(--dart-define=TJ45O_SCENE_REPAINT=true)
fi
if [[ "$mode" == qa-benchmark ]]; then
  command+=(
    "--dart-define=TJ45O_REQUESTED_RENDER_BACKEND=$requested_backend"
    "--dart-define=TJ45O_REQUESTED_RENDER_SURFACE=$requested_surface"
    --dart-define=ENABLE_QA_AUTOTAP=true
    --dart-define=TJ45O_BENCHMARK=true
    --dart-define=TJ45B_GLOW_AURA_V2=true
    --dart-define=TJ45D_FRAME_DIAG=true
    --dart-define=TJ45E_FRAME_PHASES=true
    --dart-define=TJ45O_PAINT_COST=true
  )
fi

# Avoid logging keystore passwords: Flutter receives them only through the
# existing GitHub Actions secret environment, not command-line arguments.
log="$(mktemp "${RUNNER_TEMP:-/tmp}/balloon-$mode-gradle.XXXXXXXX.log")"
manifest=android/app/src/main/AndroidManifest.xml
manifest_backup=""
cleanup() {
  local result=$?
  if [[ -n "$manifest_backup" ]]; then
    if ! cp "$manifest_backup" "$manifest"; then
      echo "::error::Could not restore source AndroidManifest.xml" >&2
      result=1
    else
      rm -f "$manifest_backup"
    fi
  fi
  rm -f "$log"
  exit "$result"
}
trap cleanup EXIT
release_surface_enabled=false
if [[ "$release_texture_policy" == enabled && ( "$mode" == public || "$mode" == qa-release-motion || "$mode" == qa-release-motion-aura || "$mode" == qa-release-motion-repaint ) ]]; then
  release_surface_enabled=true
fi
if [[ "$mode" == qa-benchmark || "$release_surface_enabled" == true ]]; then
  backup_candidate="$(mktemp "${RUNNER_TEMP:-/tmp}/balloon-manifest.XXXXXXXX.xml")"
  if ! cp "$manifest" "$backup_candidate"; then
    rm -f "$backup_candidate"
    exit 1
  fi
  manifest_backup="$backup_candidate"
fi
if [[ "$release_surface_enabled" == true ]]; then
  python3 tools/qa_render_surface_manifest.py release-opt-in "$manifest"
fi
if [[ "$mode" == qa-benchmark ]]; then
  # Declare the non-exported native probe ONLY in controlled benchmark APKs.
  # Restore the exact original bytes on success or failure.
  python3 tools/qa_native_probe_manifest.py add "$manifest"
  if [[ "$requested_backend" == impellerDisabled ]]; then
    python3 tools/qa_render_backend_manifest.py opt-out "$manifest"
  fi
  if [[ "$requested_surface" == textureView ]]; then
    python3 tools/qa_render_surface_manifest.py opt-in "$manifest"
  fi
fi

for attempt in 1 2 3; do
  echo "=== Balloon Burst $mode ($requested_backend, $requested_surface) signed build attempt $attempt/3 ==="
  if "${command[@]}" 2>&1 | tee "$log"; then
    echo "PASS: $mode APK compiled on attempt $attempt."
    exit 0
  fi

  # A failed compile, missing secret, or non-network configuration problem
  # should not be masked by retries.
  if ! grep -Eqi \
      'timeout|timed out|Gateway Time-out|HTTP (429|502|503|504)|Received status code (429|502|503|504)|HTTP response code: (429|502|503|504)|SocketTimeoutException|Connection reset|Could not GET|Network is unreachable|Temporary failure in name resolution|Downloading from .* failed' \
      "$log"; then
    echo "::error::Non-network $mode build failure: not retrying." >&2
    exit 1
  fi

  if (( attempt == 3 )); then
    echo "::error::Network download failure persisted across 3 $mode builds." >&2
    exit 1
  fi
  echo "::warning::Transient dependency download failure; retrying $mode build."
  sleep "$((attempt * 5))"
done
