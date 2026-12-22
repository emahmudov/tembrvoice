#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  cat <<'USAGE'
Usage: scripts/live-check.sh

Streams the recorded test sentences through Google's live dictation, the way a held key would,
and prints a score table: words wrong per 100, term hits, seconds from release to text, the
"Write in another language" delay, and whether cleanup keeps the meaning.

Needs the Google key in the Keychain item dictation-google; the test reads it and never prints it.
The recordings and sentences stay outside the repo. Settings, all optional:
  TEMBR_LIVE_DIR        folder with sentences.csv, terms.txt and results/voice.json
                        (default ~/Desktop/projects/dictation-app/test)
  TEMBR_LIVE_VOICE, TEMBR_LIVE_SENTENCES, TEMBR_LIVE_TERMS   single files instead
  TEMBR_LIVE_RUNS       smart-auto,smart-lang,exact-auto,exact-lang (default smart-auto,smart-lang)
  TEMBR_LIVE_LANGUAGE   language for the *-lang runs (default az-AZ)
  TEMBR_LIVE_MODEL      transcription model (default the app's)
  TEMBR_LIVE_LIMIT      only the first N recordings
  TEMBR_LIVE_PARALLEL   recordings at the same time (default 3)
  TEMBR_LIVE_TRANSLATE  recordings for the translation path (default 1,3,16,20,26)
USAGE
  exit 0
fi

SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
if [[ -z "${SDKROOT:-}" && -d "$SDK" ]]; then export SDKROOT="$SDK"; fi

mkdir -p build
rm -f build/live-check.txt
status=0
TEMBR_LIVE=1 scripts/test.sh --filter 'DictationLiveTests|LiveScoreTests' > build/live-check.log 2>&1 || status=$?
if [[ -f build/live-check.txt ]]; then cat build/live-check.txt; fi
sed -E 's/\x1b\[[0-9;]*m//g' build/live-check.log | grep -E '✘|↳ [a-zA-Z→ ]+(under|over|failed|changed|without|adds)' || true
echo "Full log: build/live-check.log"
exit "$status"
