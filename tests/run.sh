#!/bin/bash
# Functional tests for l2sur.sh: local file server, fake Mach9, nothing outside a temporary folder.
# usage: tests/run.sh [name filter]
set -uo pipefail
REPO=$(dirname "$(dirname "$(readlink -f "$0")")")
ROOT=$(readlink -f "$(mktemp -d)"); PASS=0; FAIL=0; SERVER=
trap '[ -n "$SERVER" ] && kill "$SERVER" 2>/dev/null; rm -rf "$ROOT"' EXIT

sha() { sha256sum < "$1" | cut -d' ' -f1; }
ok()  { if "${@:2}" >/dev/null 2>&1; then :; else printf '    FAILED: %s\n' "$1"; BAD=1; fi; }
no()  { if "${@:2}" >/dev/null 2>&1; then printf '    FAILED: %s\n' "$1"; BAD=1; fi; }
out_has() { ok "output has \"$1\"" grep -qF -- "$1" "$T/out"; }
runs() { cat "$T/wine.calls" 2>/dev/null | grep -c '^run'; }
runs_are() { ok "game started $1 times" [ "$(runs)" = "$1" ]; }
requests() { grep -vE 'files.xml|l2sur.sh' "$T/requests.log" 2>/dev/null; }

# ---- fixtures

fake_mach9() {
  local w=$T/fix/wine g=lib/wine/d3d9/mtld3d/aarch64-unix f
  mkdir -p "$w"/{bin,lib/wine/i386-windows,share/wine/fonts,$g} "$T/fonts"
  printf 'AA\x66\x0f\xd6\x04BB\n\x00CC\x66\x0f\xd6\x05DD' > "$w/lib/wine/i386-windows/kernel32.dll"
  printf 'AA\x90\x0f\x13\x04BB\n\x00CC\x90\x0f\x13\x05DD' > "$T/fix/kernel32.patched"
  head -c 12544 /dev/zero | tr '\0' '\314' > "$w/lib/wine/i386-windows/msctf.dll"
  { head -c 12256 "$w/lib/wine/i386-windows/msctf.dll"; printf '\xb8\x03\x40\x00\x80\xc2\x0c\x00'; head -c 77 "$w/lib/wine/i386-windows/msctf.dll"
    printf '\x83\x7c\x24\x0c\x00\x75\x06\xeb\xa2\xcc\xcc\xeb\xf3'; head -c 190 "$w/lib/wine/i386-windows/msctf.dll"; } > "$T/fix/msctf.patched"
  head -c 77824 /dev/zero | tr '\0' '\314' > "$w/lib/wine/i386-windows/ws2_32.dll"
  { head -c 376 "$w/lib/wine/i386-windows/ws2_32.dll"; printf '\x20\x12\x01\x00'; head -c 57396 "$w/lib/wine/i386-windows/ws2_32.dll"
    printf '\xe8\x3b\x40\x00\x00'; head -c 16443 "$w/lib/wine/i386-windows/ws2_32.dll"
    printf '\x51\x52\x83\xc4\x80\x68\x80\x00\x00\x00\x54\x8d\x44\x24\x08\x50\x51\xe8\x1a\x6c\xff\xff\x81\xc4\x84\x00\x00\x00\x5a\x59\x85\xc0\x0f\x84\xfa\x6e\xff\xff\xc3'
    head -c 3561 "$w/lib/wine/i386-windows/ws2_32.dll"; } > "$T/fix/ws2_32.patched"
  # A real library, so that signing it works as it does with Mach9.
  printf 'const char rcp[] = "x\\000\\016float4(1.0 / (\\300\\004).w)\\000y";\n' | cc -x c -dynamiclib -o "$w/$g/mtld3d.so" - || exit 1
  perl -0777 -pe 's{\x0efloat4\(1\.0 / \(\xc0\x04\)\.w\)\x00}{\x07min(1/(\xc0\x0b),FLT_MAX )\x00}' "$w/$g/mtld3d.so" > "$T/fix/mtld3d.patched"
  for f in tahoma arial times marlett; do echo "wine $f" > "$w/share/wine/fonts/$f.ttf"; done
  for f in Tahoma "Tahoma Bold" Arial "Arial Bold" "Times New Roman" "Times New Roman Bold"; do echo "mac $f" > "$T/fonts/$f.ttf"; done
  cat > "$w/bin/wine" <<'W'
#!/bin/bash
[ "$1 $2 $3" = "cmd /c L2.exe" ] || exit 9
echo "run $PWD $WINEDLLOVERRIDES lc=${LC_ALL-none}" >> "$FAKE_CALLS"
[ -z "${FAKE_HELPERS:-}" ] || { sleep "$FAKE_HELPERS" & } # helper processes that outlive the game and keep the lock
if [ -n "${FAKE_PLAY:-}" ]; then
  case ${FAKE_STUCK:-} in busy) (exec -a L2.exe perl -e 'alarm shift; 1 while 1' "$FAKE_PLAY") & ;; *) (exec -a L2.exe sleep "$FAKE_PLAY") & ;; esac
  mkdir -p mtld3d-logs; log=mtld3d-logs/L2-$!.log
  echo 'created Metal device' > "$log"
  case ${FAKE_STUCK:-} in
    '') ;;
    probe) echo 'destroyed Metal device' >> "$log" ;;
    clean) printf '%s Metal device\n' destroyed created destroyed >> "$log" ;;
    *) echo 'fault outside d3d9.dll' >> "$log" ;;
  esac
  case ${FAKE_STUCK:-} in late) echo 'window change occlusion state to 0x2000' >> "$log" ;; recovered) echo 'shaders: 1 compiled' >> "$log" ;; esac
  case ${FAKE_STUCK:-} in report*) sleep 1.1; touch L2_1.dmp; echo 'window change occlusion state to 0x2000' >> "$log" ;; esac
  [ "${FAKE_STUCK:-}" != report-closed ] || echo 'destroyed Metal device' >> "$log"
  wait $!; FAKE_EXIT=${FAKE_EXIT:-$?}
fi
exit "${FAKE_EXIT:-0}"
W
  cat > "$w/bin/wineboot" <<'W'
#!/bin/bash
mkdir -p "$WINEPREFIX"/drive_c/{windows/{syswow64,system32},users/yo}
touch "$WINEPREFIX/drive_c/windows/syswow64/kernel32.dll"
ln -sfn "$HOME" "$WINEPREFIX/drive_c/users/yo/Documents"
W
  printf '#!/bin/sh\n' > "$w/bin/wineserver"; chmod +x "$w"/bin/*
  tar -cJf "$T/www/mach9.tar.xz" -C "$T/fix" wine
}

put() { mkdir -p "$T/src/$(dirname "$1")"; printf '%s' "$2" > "$T/src/$1"; } # path content
drop() { rm -f "$T/src/$1" "$T/www/files/$1.bz2"; }
publish() { # builds files.xml and the .bz2 files from src/
  local f rel
  rm -rf "$T/www/files"; mkdir -p "$T/www/files"
  { echo '<?xml version="1.0" encoding="UTF-8"?>'; echo '<data>'
    while IFS= read -r -d '' f; do
      rel=${f#"$T"/src/}; mkdir -p "$T/www/files/$(dirname "$rel")"; bzip2 -c "$f" > "$T/www/files/$rel.bz2"
      printf '\t<critical path="%s" hash="%s" size="%s" />\n' "${rel//\//\\}" "$(md5sum < "$f" | cut -c1-32 | tr a-f A-F)" "$(stat -f %z "$T/www/files/$rel.bz2")"
    done < <(find "$T/src" -type f -print0 | sort -z); echo '</data>'; } > "$T/www/files/files.xml"
}

setup() {
  T=$ROOT/$1; G="$T/home/juego con espacios"; mkdir -p "$T"/{home,www,src,fix}; : > "$T/requests.log"
  fake_mach9
  put system/L2.exe exe1; put system/L2.ini ini1; put system/User.ini user1; put system/voice.ini voice1
  put "Maps/17 25.unr" mapa; put Textures/a.utx same; put Textures/b.utx same
  head -c 60000 /dev/urandom > "$T/src/Textures/big.utx"
  publish
  rm -f "$ROOT/port"; python3 "$REPO/tests/server.py" "$T" "$ROOT/port" & SERVER=$!
  while [ ! -f "$ROOT/port" ]; do sleep 0.05; done; URL=http://127.0.0.1:$(cat "$ROOT/port")
}

game() { # runs l2sur.sh with the fixtures; output in $T/out
  local w=$T/fix/wine/lib/wine
  env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin L2SUR_TOOLS="$T/bin" L2SUR_FULL_SIZE="${FULL:-0}" HOME="$T/home" LANG=es_CL.UTF-8 L2SUR_HOME="$G" \
    L2SUR_FILES_URL="$URL/files" L2SUR_SELF_URL="$URL/l2sur.sh" L2SUR_MACH9_VERSION="${MV:-1}" L2SUR_FONTS="$T/fonts" \
    L2SUR_MACH9_URL="$URL/mach9.tar.xz" L2SUR_MACH9_SHA="$(sha "$T/www/mach9.tar.xz")" \
    L2SUR_KERNEL32_SHA="${KERNEL32:-$(sha "$w/i386-windows/kernel32.dll")}" L2SUR_KERNEL32_PATCHED_SHA="$(sha "$T/fix/kernel32.patched")" \
    L2SUR_MTLD3D_SHA="${MTLD3D:-$(sha "$w/d3d9/mtld3d/aarch64-unix/mtld3d.so")}" L2SUR_MTLD3D_PATCHED_SHA="$(sha "$T/fix/mtld3d.patched")" \
    FAKE_CALLS="$T/wine.calls" L2SUR_MSCTF_SHA="$(sha "$w/i386-windows/msctf.dll")" L2SUR_MSCTF_PATCHED_SHA="$(sha "$T/fix/msctf.patched")" \
    L2SUR_WS2_32_SHA="$(sha "$w/i386-windows/ws2_32.dll")" L2SUR_WS2_32_PATCHED_SHA="$(sha "$T/fix/ws2_32.patched")" \
    FAKE_PLAY="${FAKE_PLAY:-}" FAKE_STUCK="${FAKE_STUCK:-}" FAKE_HELPERS="${FAKE_HELPERS:-}" FAKE_EXIT="${FAKE_EXIT:-}" \
    PATH="${EXTRA:+$EXTRA:}/usr/bin:/bin:/usr/sbin:/sbin" /bin/bash "${SCRIPT:-$REPO/l2sur.sh}" "$@" > "$T/out" 2>&1 < "${INPUT:-/dev/null}"
}
content() { [ "$(cat "$G/cliente/$1")" = "$2" ]; }
client_matches() { diff -r -x Option.ini "$T/src" "$G/cliente"; }

# ---- tests

t_install() {
  local m=$G/mach9-1-2/lib/wine fonts=$G/prefix/drive_c/windows/Fonts app="$T/home/Applications/L2 Sur.app/Contents"
  ok "exit 0" game; ok "client identical to the server" client_matches; runs_are 1
  ok "kernel32 patched" cmp "$T/fix/kernel32.patched" "$m/i386-windows/kernel32.dll"
  ok "msctf patched" cmp "$T/fix/msctf.patched" "$m/i386-windows/msctf.dll"
  ok "ws2_32 patched" cmp "$T/fix/ws2_32.patched" "$m/i386-windows/ws2_32.dll"
  ok "mtld3d patched" grep -q 'min(1/(' "$m/d3d9/mtld3d/aarch64-unix/mtld3d.so"; ok "mtld3d signed" codesign --verify "$m/d3d9/mtld3d/aarch64-unix/mtld3d.so"
  ok "real tahoma" grep -qx "mac Tahoma" "$fonts/tahoma.ttf"; ok "real bold times" grep -qx "mac Times New Roman Bold" "$fonts/timesbd.ttf"; ok "other fonts" grep -q wine "$fonts/marlett.ttf"
  no "no link to the home folder" test -L "$G/prefix/drive_c/users/yo/Documents"
  ok "options" grep -q PostProc=3 "$G/cliente/system/Option.ini"; ok "runs in system" grep -q "cliente/system mscoree" "$T/wine.calls"; ok "player language" grep -q "lc=none" "$T/wine.calls"
  ok "shortcut" grep -qxF "# $G/l2sur.sh" "$app/MacOS/l2sur"; ok "shortcut syntax" bash -n "$app/MacOS/l2sur"; ok "plist" plutil -lint "$app/Info.plist"
  ok "installed copy" cmp "$REPO/l2sur.sh" "$G/l2sur.sh"; ok "identical files fetched once" [ "$(requests | grep -c 'Textures/[ab].utx')" = 1 ]
}
t_no_changes() {
  game; : > "$T/requests.log"; ok "exit 0" game; runs_are 2
  ok "conditional request" grep -q "304 files/files.xml" "$T/requests.log"; ok "no downloads" [ -z "$(requests)" ]
}
t_update() {
  game; echo mine > "$G/cliente/system/User.ini"; echo mine > "$G/cliente/system/propio.txt"; : > "$T/requests.log"
  put system/L2.ini ini2; put system/User.ini user2; put Maps/new.unr nuevo; drop "Maps/17 25.unr"; publish
  ok "exit 0" game; runs_are 2
  ok "L2.ini updated" content system/L2.ini ini2; ok "new file" content Maps/new.unr nuevo; no "old file removed" test -e "$G/cliente/Maps/17 25.unr"
  ok "User.ini kept" content system/User.ini mine; ok "player file kept" content system/propio.txt mine
  ok "only 2 downloads" [ "$(requests | wc -l)" -eq 2 ]
  : > "$T/requests.log"; game; ok "nothing left to do" [ -z "$(requests)" ]
}
t_offline() {
  game; kill "$SERVER"; wait "$SERVER" 2>/dev/null; SERVER=; ok "exit 0" game; runs_are 2; out_has "se abre la versión instalada"
}
t_offline_first_time() { kill "$SERVER"; wait "$SERVER" 2>/dev/null; SERVER=; no "fails" game; runs_are 0; out_has "No se pudo descargar Mach9"; }
t_interrupted_update() {
  game; put system/L2.ini ini2; put system/L2.exe exe2; publish; echo "L2.exe 404" > "$T/faults"
  no "fails" game; runs_are 1; out_has "system/L2.exe"; ok "client untouched" content system/L2.ini ini1
  rm "$T/faults"; ok "resumes" game; runs_are 2; ok "L2.exe updated" content system/L2.exe exe2; ok "L2.ini updated" content system/L2.ini ini2
}
t_resume_partial_file() {
  echo "big.utx cut" > "$T/faults"; game; runs_are 0; rm "$T/faults"; ok "part kept" compgen -G "$G/descargas/*.part"
  : > "$T/requests.log"; ok "exit 0" game; ok "continued" grep -q "206 files/Textures/big.utx" "$T/requests.log"; ok "client identical" client_matches
}
t_corrupt_file() {
  echo "big.utx corrupt" > "$T/faults"; no "fails" game; runs_are 0; no "not installed" test -e "$G/cliente/Textures/big.utx"
  rm "$T/faults"; ok "recovers" game; ok "client identical" client_matches
}
t_power_cut_while_applying() {
  game; put system/L2.ini ini2; put system/L2.exe exe2; publish; echo "L2.exe 404" > "$T/faults"; L2=$(md5sum < "$T/src/system/L2.exe" | cut -c1-32 | tr a-f A-F)
  game; rm "$T/faults"; cp "$T/src/system/L2.exe" "$G/descargas/$L2"; H=$(md5sum < "$T/src/system/L2.ini" | cut -c1-32 | tr a-f A-F)
  cp "$T/src/system/L2.ini" "$G/descargas/$H"; cp "$G/estado/pendiente.tsv" "$G/estado/aplicar.tsv"
  mv "$G/descargas/$H" "$G/cliente/system/L2.ini" # moved, but the cut came before it was registered
  ok "starts" game --sin-actualizar; runs_are 2; ok "client identical" client_matches; no "plan finished" test -e "$G/estado/aplicar.tsv"
}
t_repair() {
  game; echo broken > "$G/cliente/Textures/big.utx"; rm "$G/cliente/Textures/a.utx"; echo mine > "$G/cliente/system/User.ini"; : > "$T/requests.log"
  ok "exit 0" game --reparar; ok "client identical" diff -r -x Option.ini -x '*.bak' "$T/src" "$G/cliente"; ok "backup" grep -q mine "$G/cliente/system/User.ini.bak"
  ok "only 3 downloads" [ "$(requests | wc -l)" -eq 3 ]
}
t_missing_file() { game; rm "$G/cliente/Textures/a.utx"; ok "exit 0" game; ok "restored" content Textures/a.utx same; }
t_repair_twice() { # the first copy of the settings survives
  game; for i in 1 2; do echo "mine$i" > "$G/cliente/system/User.ini"; echo "video$i" > "$G/cliente/system/Option.ini"; game --reparar; done
  ok "settings" grep -qx mine1 "$G/cliente/system/User.ini.bak"; ok "second settings" grep -rqx mine2 "$G/cliente/system"; ok "video copy" grep -qx video1 "$G/cliente/system/Option.ini.bak"; ok "video reset" grep -q PostProc=3 "$G/cliente/system/Option.ini"
}
t_repair_without_installation() { no "refused" game --reparar; out_has "No hay una instalación"; no "nothing written" test -e "$G"; }
t_broken_update_keeps_settings() {
  game; for f in User voice; do echo mine > "$G/cliente/system/$f.ini"; done; put system/L2.ini ini2; publish
  cp "$T/www/files/files.xml" "$G/estado/nuevo.xml"; printf '%s\t1\tsystem/L2.ini\n' "$(md5sum < "$T/src/system/L2.ini" | cut -c1-32 | tr a-f A-F)" | tee "$G/estado/aplicar.tsv" > "$G/estado/nuevo.tsv"
  ok "exit 0" game; out_has "quedó a medias"; ok "updated" content system/L2.ini ini2; ok "user settings" content system/User.ini mine; ok "voice settings" content system/voice.ini mine
}
t_settings_leave_the_list() { game; echo mine > "$G/cliente/system/User.ini"; drop system/User.ini; drop Textures/a.utx; publish; ok "exit 0" game; ok "kept" content system/User.ini mine; no "others removed" test -e "$G/cliente/Textures/a.utx"; }
t_network_drop() {
  echo "big.utx slow" > "$T/faults"; game & first=$!; sleep 3; kill "$SERVER"; wait "$SERVER" 2>/dev/null; rm "$T/faults"; sleep 9
  python3 "$REPO/tests/server.py" "$T" "$ROOT/port" "${URL##*:}" & SERVER=$!
  ok "finished" wait $first; runs_are 1; ok "client identical" client_matches
}
t_bad_manifest() {
  game; cp "$T/www/files/files.xml" "$T/good.xml"
  for bad in 's|Textures.a.utx|..\\..\\x|' 's|Textures.a.utx|\\etc\\x|' 's|Textures.a.utx|C:\\x|' '/L2.exe/d' 's|hash="[^"]*"|hash="zz"|' '$d'; do
    sed "$bad" "$T/good.xml" > "$T/www/files/files.xml"; ok "still starts: $bad" game; out_has "se abre la versión instalada"; ok "untouched: $bad" client_matches
  done
}
t_second_window() {
  game; put system/L2.ini ini2; publish; FAKE_PLAY=6 game & first=$!; sleep 3; put system/L2.ini ini3; publish
  ok "opens" game; out_has "otra ventana"; ok "not updated" content system/L2.ini ini2
  no "repair refused" game --reparar; out_has "Cierra el juego"; wait $first; runs_are 3
}
t_game_stuck_on_exit() { # the client never finishes by itself
  start=$SECONDS; FAKE_PLAY=40 FAKE_STUCK=idle ok "exit 0" game; ok "ended soon" [ $((SECONDS - start)) -lt 20 ]; no "not a crash" grep -q "se cerró al abrir" "$T/out"
}
t_running_game_with_a_fault() { start=$SECONDS; FAKE_PLAY=10 FAKE_STUCK=busy game; ok "left alone" [ $((SECONDS - start)) -ge 10 ]; }
t_clean_exit_stuck() { start=$SECONDS; FAKE_PLAY=40 FAKE_STUCK=clean ok "exit 0" game; ok "ended soon" [ $((SECONDS - start)) -lt 20 ]; }
t_lines_after_the_fault() { start=$SECONDS; FAKE_PLAY=40 FAKE_STUCK=late ok "exit 0" game; ok "ended soon" [ $((SECONDS - start)) -lt 20 ]; }
t_recovered_game() { start=$SECONDS; FAKE_PLAY=12 FAKE_STUCK=recovered game; ok "left alone" [ $((SECONDS - start)) -ge 12 ]; }
t_slow_start() { start=$SECONDS; FAKE_PLAY=12 FAKE_STUCK=probe game; ok "left alone" [ $((SECONDS - start)) -ge 12 ]; }
t_crash_report_open() { start=$SECONDS; FAKE_PLAY=10 FAKE_STUCK=report game; ok "left alone" [ $((SECONDS - start)) -ge 10 ]; }
t_crash_report_closed() { start=$SECONDS; FAKE_PLAY=40 FAKE_STUCK=report-closed game; ok "ended soon" [ $((SECONDS - start)) -lt 20 ]; }
t_reopen_at_once() { # Mach9 still closing: it waits and updates, it is not a second window
  FAKE_HELPERS=4 game; put system/L2.ini ini2; publish; ok "exit 0" game; no "not a second window" grep -q "otra ventana" "$T/out"; ok "updated" content system/L2.ini ini2
}
t_two_windows_wait() { # both opened while Mach9 closes: one updates, the other says so
  FAKE_HELPERS=4 game; put system/L2.ini ini2; publish; echo "L2.ini slow" > "$T/faults"; FAKE_PLAY=8 game & first=$!; sleep 0.3; FAKE_PLAY=8 game & second=$!; wait $first $second
  ok "updated" content system/L2.ini ini2; ok "one game" [ "$(runs)" -le 3 ]
}
t_report_survives_second_window() {
  game; FAKE_PLAY=25 FAKE_STUCK=report game & first=$!; sleep 8; FAKE_PLAY=1 game; sleep 7; ok "report still open" kill -0 $first; wait $first
}
t_other_game() { # a program of the same name in another folder, with the number of an old failed game
  game; mkdir -p "$G/cliente/system/mtld3d-logs"; (cd "$T"; exec -a L2.exe sleep 60) & other=$!; echo 'fault outside d3d9.dll' > "$G/cliente/system/mtld3d-logs/L2-$other.log"
  FAKE_PLAY=9 FAKE_HELPERS=12 game; ok "alive" kill -0 $other; put system/L2.ini ini2; publish; ok "exit 0" game; ok "updated" content system/L2.ini ini2; kill $other
}
t_script_killed() { # the watcher must not stay behind
  FAKE_PLAY=8 game & sleep 4; main=$(pgrep -f "$REPO/l2sur.sh" | head -n 1); kill -9 "$main"; sleep 8; no "nothing left" pgrep -f "$REPO/l2sur.sh"
}
t_two_installs() {
  echo "big.utx slow" > "$T/faults"; game & first=$!; sleep 2; mv "$T/out" "$T/out1"; no "refused" game; out_has "Ya hay otra ventana"; wait $first; runs_are 1
}
t_stop_download() {
  echo "big.utx slow" > "$T/faults"; game & first=$!; sleep 2.2; pkill -TERM -f "^/bin/bash $REPO/l2sur.sh\$"; wait $first; runs_are 0
  no "no download left running" pgrep -f "__worker"; rm "$T/faults"; ok "resumes" game; ok "client identical" client_matches
}
t_self_update() {
  sed 's/^VERSION=.*/VERSION=99.0/' "$REPO/l2sur.sh" > "$T/www/l2sur.sh"; ok "exit 0" game; out_has "a la versión 99.0"; runs_are 1; ok "player language" grep -q "lc=none" "$T/wine.calls"
  ok "installed" grep -q '^VERSION=99.0' "$G/l2sur.sh"; ok "repo copy untouched" [ "$(grep -c 99.0 "$REPO/l2sur.sh")" = 0 ]
  echo '<html>' > "$T/www/l2sur.sh"; ok "html ignored" game; printf '#!/bin/bash\nVERSION=100.0\nif\n' > "$T/www/l2sur.sh"; ok "broken script ignored" game; ok "still 99" grep -q '^VERSION=99.0' "$G/l2sur.sh"
}
t_self_update_redirect() {
  sed 's/^VERSION=.*/VERSION=99.0/' "$REPO/l2sur.sh" > "$T/www/l2sur.sh"; echo "l2sur.sh moved" > "$T/faults"
  ok "exit 0" game; ok "redirect followed" grep -q "302 l2sur.sh" "$T/requests.log"; ok "installed" grep -q '^VERSION=99.0' "$G/l2sur.sh"
}
t_default_update_url() { ok "domain" grep -qx 'SELF_URL=${L2SUR_SELF_URL:-https://l2sur.cl/mac.sh}' "$REPO/l2sur.sh"; }
t_mach9_upgrade() {
  game; touch "$G/cliente/system/mtld3d_shaders.bin"; MV=2 game; runs_are 2; ok "new mach9" test -d "$G/mach9-2-2"; no "old mach9 removed" test -d "$G/mach9-1-2"
  no "old shaders removed" test -e "$G/cliente/system/mtld3d_shaders.bin"; ok "client kept" client_matches
}
t_mach9_unavailable() { # a new Mach9 that cannot be downloaded does not stop the game
  game; mv "$T/www/mach9.tar.xz" "$T/kept.xz"; cp "$T/kept.xz" "$T/www/mach9.tar.xz"; echo "mach9 404" > "$T/faults"
  MV=2 ok "exit 0" game; out_has "versión anterior de Mach9"; runs_are 2; MV=2 ok "offline" game --sin-actualizar; runs_are 3
  rm "$T/faults"; MV=2 game; ok "upgraded later" test -d "$G/mach9-2-2"; no "old one removed" test -d "$G/mach9-1-2"
}
t_wrong_kernel32() { KERNEL32=$(sha "$T/fonts/Arial.ttf"); no "refused" game; runs_are 0; out_has "no es el esperado"; no "not installed" test -e "$G/mach9-1-2"; }
t_wrong_mtld3d() { MTLD3D=$(sha "$T/fonts/Arial.ttf"); no "refused" game; runs_are 0; out_has "no es el esperado"; no "not installed" test -e "$G/mach9-1-2"; }
t_renamed_case() { # the same file on a Mac disk: it must not be deleted as an old one
  game; mv "$T/src/Textures/a.utx" "$T/src/Textures/x"; mv "$T/src/Textures/x" "$T/src/Textures/A.UTX"; publish
  ok "exit 0" game; ok "file kept" content Textures/A.UTX same; : > "$T/requests.log"; game; ok "nothing left to do" [ -z "$(requests)" ]
}
t_case_collision() {
  game; sed 's|\(.*\)Textures.a.utx\(.*\)|&\'$'\n''\1TEXTURES\\A.UTX\2|' "$T/www/files/files.xml" > "$T/x"; ok "fixture" grep -q TEXTURES "$T/x"; cp "$T/x" "$T/www/files/files.xml"
  ok "still starts" game; out_has "se abre la versión instalada"; ok "untouched" client_matches
}
fake_tool() { mkdir -p "$T/bin"; printf '#!/bin/sh\n%s\n' "$2" > "$T/bin/$1"; chmod +x "$T/bin/$1"; }
t_old_macos() { fake_tool sw_vers 'echo 26.4'; no "refused" game; out_has "necesita macOS 27"; out_has "tiene 26.4"; no "nothing written" test -e "$G"; }
t_intel_mac() { fake_tool sysctl 'exit 1'; no "refused" game; out_has "Apple Silicon"; no "nothing written" test -e "$G"; }
t_newer_macos() { fake_tool sw_vers 'echo 28.0'; ok "accepted" game; runs_are 1; }
t_no_space() { fake_tool df 'echo h; echo "d 1 1 1000 1% /"'; no "refused" game; out_has "Falta espacio"; runs_are 0; }
t_moved_folder() { # the shortcut follows the folder of the last start
  game; G2="$T/home/otra carpeta"; mv "$G" "$G2"; G=$G2; ok "exit 0" game; ok "shortcut" grep -qxF "# $G2/l2sur.sh" "$T/home/Applications/L2 Sur.app/Contents/MacOS/l2sur"
}
t_trailing_slash() { P=$G; G="$P//"; game; G=$P; echo SI > "$T/in"; INPUT=$T/in game --desinstalar; no "shortcut removed" test -e "$T/home/Applications/L2 Sur.app"; }
t_accents() { G="$T/home/Música de José"; start=$SECONDS; FAKE_PLAY=40 FAKE_STUCK=idle ok "exit 0" game; ok "ended soon" [ $((SECONDS - start)) -lt 20 ]; ok "client identical" diff -r -x Option.ini -x mtld3d-logs "$T/src" "$G/cliente"; }
t_finder_file() {
  mkdir -p "$G"; touch "$G/.DS_Store"; ok "installs" game; touch "$G/.DS_Store"; echo SI > "$T/in"; INPUT=$T/in game --desinstalar; no "folder removed" test -e "$G"
}
t_foreign_app() {
  A="$T/home/Applications/L2 Sur.app"; mkdir -p "$A/Contents/data"; echo old > "$A/Contents/Info.plist"; ok "exit 0" game; out_has "otra aplicación"; ok "untouched" grep -qx old "$A/Contents/Info.plist"
  echo SI > "$T/in"; INPUT=$T/in game --desinstalar; ok "still there" test -d "$A/Contents/data"
}
t_browser_download() { cp "$REPO/l2sur.sh" "$T/l2sur.sh"; xattr -w com.apple.quarantine '0083;0;Safari;' "$T/l2sur.sh"; SCRIPT=$T/l2sur.sh game; ok "installed" test -f "$G/l2sur.sh"; no "no mark" xattr -p com.apple.quarantine "$G/l2sur.sh"; }
t_other_tools_first() { # as with Homebrew coreutils in front
  mkdir "$T/gnu"; printf '#!/bin/sh\nexit 1\n' | tee "$T/gnu/stat" > "$T/gnu/cp"; chmod +x "$T"/gnu/*; EXTRA=$T/gnu ok "exit 0" game; runs_are 1
}
t_no_space_at_the_start() { FULL=99000000000000000; no "refused" game; out_has "Falta espacio"; no "Mach9 not downloaded" grep -q mach9 "$T/requests.log"; }
t_crash_at_start() { FAKE_EXIT=5 game; out_has "código 5"; out_has "--log"; game --log; ok "diagnostic" test -s "$G/logs/diagnostico.txt"; no "no home path" grep -qF "$T/home" "$G/logs/diagnostico.txt"; }
t_uninstall() {
  game; echo mine > "$G/nota.txt"; echo no > "$T/in"; INPUT=$T/in game --desinstalar; ok "kept without SI" test -d "$G/cliente"
  echo SI > "$T/in"; INPUT=$T/in ok "exit 0" game --desinstalar; ok "only the foreign file is left" [ "$(ls -A "$G")" = nota.txt ]; no "shortcut removed" test -e "$T/home/Applications/L2 Sur.app"
}
t_foreign_folder() { mkdir -p "$G"; echo mine > "$G/x"; no "refused" game; out_has "otras cosas"; no "uninstall refused" game --desinstalar; ok "untouched" [ "$(ls -A "$G")" = x ]; }
t_installed_copy_knows_its_folder() { game; G2=$G; G=; SCRIPT="$G2/l2sur.sh" game --ayuda; out_has "Carpeta del juego: $G2 "; G=$G2; }

for name in $(declare -F | sed -nE 's/^declare -f t_//p'); do
  [[ $name == *${1:-}* ]] || continue
  BAD=0; unset MV FULL FAKE_STUCK FAKE_HELPERS FAKE_PLAY FAKE_EXIT INPUT SCRIPT KERNEL32 MTLD3D; setup "$name"; "t_$name"
  [ -n "$SERVER" ] && kill "$SERVER" 2>/dev/null; wait 2>/dev/null; SERVER=
  if [ $BAD = 0 ]; then PASS=$((PASS + 1)); echo "ok   $name"; else FAIL=$((FAIL + 1)); echo "FAIL $name"; sed 's/^/    | /' "$T/out" | tail -n 8; fi
done
echo "$PASS passed, $FAIL failed"
[ $FAIL = 0 ]
