#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  cat <<'USAGE'
Usage: scripts/live-check.sh

Streams the recorded test sentences through Google's live dictation, the way a held key would,
and prints a score table: words wrong per 100, term hits, seconds from release to text, the
"Write in another language" delay, and whether cleanup keeps the meaning. Every run is also
saved under build/live-checks/ as live-check-<date>-<time>.txt (the table, with the commit and
settings it ran with) and .log (the full test output), so its numbers can be checked later.

Needs the Google key in the Keychain item dictation-google; the test reads it and never prints it.
The recordings and sentences stay outside the repo, so say where they are:
  TEMBR_LIVE_DIR        folder with sentences.csv, terms.txt and results/voice.json
  TEMBR_LIVE_VOICE, TEMBR_LIVE_SENTENCES, TEMBR_LIVE_TERMS   single files instead
Other settings, all optional:
  TEMBR_LIVE_RUNS       smart-auto,smart-lang,exact-auto,exact-lang (default smart-auto,smart-lang)
  TEMBR_LIVE_LANGUAGE   language for the *-lang runs (default az-AZ)
  TEMBR_LIVE_MODEL      transcription model (default the app's)
  TEMBR_LIVE_LIMIT      only the first N recordings
  TEMBR_LIVE_PARALLEL   recordings at the same time (default 3)
  TEMBR_LIVE_TRANSLATE  recordings for the translation path (default 1,3,16,20,26)
USAGE
  exit 0
fi

if [[ -z "${TEMBR_LIVE_DIR:-}" && ( -z "${TEMBR_LIVE_VOICE:-}" || -z "${TEMBR_LIVE_SENTENCES:-}" || -z "${TEMBR_LIVE_TERMS:-}" ) ]]; then
  echo "Set TEMBR_LIVE_DIR to the folder with the recordings and sentences (scripts/live-check.sh --help)." >&2
  exit 2
fi

SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
if [[ -z "${SDKROOT:-}" && -d "$SDK" ]]; then export SDKROOT="$SDK"; fi

mkdir -p build/live-checks
rm -f build/live-check.txt
stamp=$(date +%Y%m%d-%H%M%S)
started=$(date '+%Y-%m-%d %H:%M:%S %z')
commit=$(git rev-parse --short HEAD 2>/dev/null || echo unknown)
if ! git diff --quiet HEAD -- Sources Tests scripts 2>/dev/null; then commit="$commit with uncommitted changes"; fi
status=0
TEMBR_LIVE=1 scripts/test.sh --filter 'DictationLiveTests|LiveScoreTests' > build/live-check.log 2>&1 || status=$?
saved="build/live-checks/live-check-$stamp"
{
  echo "Live check started $started, finished $(date '+%Y-%m-%d %H:%M:%S %z'), commit $commit, exit $status"
  env | grep -E '^TEMBR_LIVE_[A-Z_]+=' | grep -v '^TEMBR_LIVE_KEYCHAIN=' | sort || true
  echo
  if [[ -f build/live-check.txt ]]; then cat build/live-check.txt; else echo "No table: the tests stopped before writing it."; fi
  echo
  sed -E 's/\x1b\[[0-9;]*m//g' build/live-check.log | grep -E '✘|↳ [a-zA-Z→ ]+(under|over|failed|changed|without|adds|stayed|past)' || true
} > "$saved.txt"
cp build/live-check.log "$saved.log"
cat "$saved.txt"
echo "Saved: $saved.txt and $saved.log"
exit "$status"
