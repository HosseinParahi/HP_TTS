#!/bin/bash
# Run the built ReadAloud.app in its test modes, with a throwaway settings folder.
#   macos/scripts/test-app.sh [--no-sound] [--e2e] [--apps]
# --no-sound skips the speaking self-tests; --e2e also runs the hotkey -> capture -> speak test
# (needs Accessibility granted to dist/ReadAloud.app). Reports go to $T; exits non-zero on failure.
# Only processes started here are waited on; nothing else is touched.
set -uo pipefail
MAC=$(cd "$(dirname "$0")/.." && pwd)
APP=$MAC/dist/ReadAloud.app
T=$(mktemp -d /tmp/readaloud-test.XXXX)
FAIL=0
[[ -d $APP ]] || { echo "build it first: scripts/build-app.sh" >&2; exit 1; }

settings() { # dir voice keyCode modifiers   (Carbon modifiers: ⌃=4096 ⌥=2048 ⇧=512 ⌘=256)
  mkdir -p "$1"
  printf '{"hotkey":{"keyCode":%s,"modifiers":%s},"voice":"%s","kokoroVoice":"af_heart","speed":1}' "$3" "$4" "$2" > "$1/settings.json"
}
run() { # name settings-dir args...
  local name=$1 dir=$2; shift 2
  open -n -W --env READALOUD_SETTINGS_DIR="$dir" "$APP" --args "$@" --report "$T/$name.json"
}
check() { # name python-expression-on-d
  if /usr/bin/python3 -c "import json,sys; d=json.load(open('$T/$1.json')); sys.exit(0 if ($2) else 1)" 2>/dev/null; then
    echo "PASS  $1"
  else
    echo "FAIL  $1: $(cat "$T/$1.json" 2>/dev/null | tr -d '\n' | cut -c1-400)"; FAIL=1
  fi
}

# 1. Hotkey conflict checks, with a second instance holding ⌃⌥⇧F12 (a different app as far as macOS knows).
settings "$T/holder" kokoro 103 6400    # ⌃⌥⌘F11, so the instances do not fight over the shortcuts under test
settings "$T/checker" kokoro 15 6144    # ⌃⌥R
open -n --env READALOUD_SETTINGS_DIR="$T/holder" "$APP" --args --hold-hotkey --seconds 10 --report "$T/hold.json"
sleep 3
run check "$T/checker" --check-hotkey
c='d["checks"]'
check check "d['ok'] and $c['default']['worst']=='ok' and $c['free']['worst']=='ok' and $c['copy']['worst']=='warning' \
  and all($c[k]['worst']=='error' for k in ['spotlight','screenshot','no_modifier','shift_only','held_by_other_app'])"
sleep 8

# 2. Speak through AVAudioEngine with each voice.
if [[ ${1:-} != --no-sound ]]; then
  for v in kokoro piper; do
    settings "$T/$v" $v 15 6144
    run "selftest-$v" "$T/$v" --selftest
    check "selftest-$v" "d['ok'] and d['time_to_first_audio_s'] < 1.5"
  done
fi

# 3. End to end in the app's own window.
if [[ " $* " == *" --e2e "* ]]; then
  settings "$T/e2e" piper 109 6656    # ⌃⌥⇧F10, so it never clashes with a ReadAloud HP is running
  run e2e "$T/e2e" --e2e
  check e2e "d['ok'] and d['pasteboard_restored'] and d['captured_method']=='accessibility'"
fi

# 4. Real apps: TextEdit, Safari, Chrome, Brave, Firefox, VS Code (throwaway profiles), Terminal (Accessibility only).
if [[ " $* " == *" --apps "* ]]; then
  settings "$T/apps" kokoro 109 6656
  run apps "$T/apps" --app-capture ${APPS:+--apps "$APPS"}
  check apps "d['ok']"
  /usr/bin/python3 -c "
import json
for a in json.load(open('$T/apps.json')).get('apps', []):
    s = a.get('skipped') or ('PASS via ' + str(a.get('method')) if a.get('ok') else 'FAIL ' + str(a.get('error') or a.get('captured')))
    print('      %-9s %s%s' % (a['app'], s, '' if a.get('pasteboard_restored', True) else '  (pasteboard NOT restored)'))"
fi

echo "reports: $T"
exit $FAIL
