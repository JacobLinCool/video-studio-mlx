#!/usr/bin/env bash
# Turnkey scene recorder — EXAMPLE for the Video Studio MLX app (the worked
# example only). A different target app needs its own recorder; this shows the
# pattern (crop to window, drive via AX, relaunch-to-state, emit interaction track).
# Run from the repo's demo/ dir (so footage/ lands beside narration/).
# Records "Capture screen 0" live-cropped to the window; drives the app via AX,
# using select-row for simple scenes and relaunch-to-state for the flaky ones.
#
#   bash record_scenes.sh setup s1 s2 s3 s4 s5 s6 s7 s8      # all
#   bash record_scenes.sh s4                                  # just one
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ET="$HERE/../scripts/emit_track.py"  # interaction-track emitter
cd "$(dirname "$0")" 2>/dev/null || true
DIR="${VSM_DEMO_DIR:-$PWD}"          # the repo's demo/ dir (has assets/, voice/)
APP="${VSM_APP:-$DIR/../dist/Video Studio MLX.app}"
SCREEN_DEV="${VSM_SCREEN_DEV:-6}"    # avfoundation "Capture screen 0"
CROP="crop=2560:1640:120:120"
FPS=30
now() { python3 -c 'import time;print(time.time())'; }
mkdir -p footage work

place() { osascript >/dev/null 2>&1 <<EOF
tell application "System Events" to tell process "Video Studio MLX"
  set frontmost to true
  set position of window 1 to {60, 60}
  set size of window 1 to {1280, 820}
end tell
EOF
}
sel() { osascript >/dev/null 2>&1 <<EOF
tell application "System Events" to tell process "Video Studio MLX"
  set frontmost to true
  select row $1 of (outline 1 of scroll area 1 of group 1 of splitter group 1 of group 1 of window 1)
end tell
EOF
}
press() { osascript >/dev/null 2>&1 <<EOF
tell application "System Events" to tell process "Video Studio MLX"
  set frontmost to true
  click button $1 of group 2 of splitter group 1 of group 1 of window 1
end tell
EOF
}
quit() { osascript -e 'tell application "Video Studio MLX" to quit' >/dev/null 2>&1; sleep 1; }
launch() { quit; eval "open $1 --env VSM_DEMO_DIR=\"$DIR\" \"$APP\""; sleep 3; place; sleep 1; }
rec() { TRACK="footage/$1.track.json"; rm -f "$TRACK"
  ffmpeg -y -hide_banner -loglevel error -f avfoundation -capture_cursor 0 \
  -framerate $FPS -i "$SCREEN_DEV" -t "$2" -vf "$CROP" -r $FPS -pix_fmt yuv420p \
  -c:v libx264 -preset fast -crf 18 "footage/$1.mp4" & FF=$!; REC_T0=$(now); }

# press an action button AND log it to the scene track (footage px = 2x of the
# window-relative logical rect; window is at 60,60). t is rec-start-relative.
press_track() { # $1 button idx, $2 label
  local btn="$1" label="${2:-}" r
  r=$(osascript 2>/dev/null <<EOF
tell application "System Events" to tell process "Video Studio MLX"
  set b to button $btn of group 2 of splitter group 1 of group 1 of window 1
  set p to position of b
  set s to size of b
  return ((item 1 of p) & " " & (item 2 of p) & " " & (item 1 of s) & " " & (item 2 of s))
end tell
EOF
)
  press "$btn"
  local t; t=$(python3 -c "print(max(0,$(now)-$REC_T0))")
  set -- $r   # $1..$4 = gx gy gw gh (global logical)
  python3 "$ET" "$TRACK" "$t" click $(( ($1-60)*2 )) $(( ($2-60)*2 )) $(( $3*2 )) $(( $4*2 )) "$label" 2>/dev/null || true
}

setup() { launch ""; sel 4; sleep 0.6; press 1; sleep 6;   # pre-run Transcribe
                     sel 5; sleep 0.6; press 1; sleep 7;   # pre-run Align (for scene6)
                     sel 2; sleep 1; echo setup; }
s1() { sel 2; sleep 0.6; rec scene1 5;  sleep 5;  wait $FF; echo s1; }   # hero
s2() { rec scene2 15; sleep 1.4; sel 4; sleep 2.2; sel 5; sleep 2.2;     # tool tour
       sel 6; sleep 2.2; sel 8; sleep 2.2; sel 2; sleep 2; wait $FF; echo s2; }
s3() { sel 2; sleep 0.5; rec scene3 7; sleep 1.6; press_track 2 Generate; sleep 4.5; wait $FF; echo s3; }
s4() { launch "--env VSM_DEFAULT_TOOL=Activity"            # Activity (relaunch-to-state)
       curl -s -X POST localhost:8100/studio/tts -H 'Content-Type: application/json' \
         -d '{"text":"Validating narration against the script.","max_attempts":2}' >/dev/null &
       rec scene4 14; sleep 14; wait $FF; echo s4; }
s5() { launch "--env VSM_DEMO_VOICE=reference"             # cloning (relaunch-to-state)
       rec scene5 13; sleep 2.0; press_track 2 Generate; sleep 9.5; wait $FF; echo s5; }
s6() { rec scene6 12; sleep 1.2; sel 4; sleep 4.0; sel 5; sleep 6.0; wait $FF; echo s6; }
s7() { launch "--env VSM_DEFAULT_TOOL=Denoise"
       rec scene7 12; sleep 1.6; press_track 1 Denoise; sleep 10; wait $FF; echo s7; }
s8() { launch ""; rec scene8 6; sleep 6; wait $FF; echo s8; }   # clean hero

for a in "$@"; do "$a"; done
