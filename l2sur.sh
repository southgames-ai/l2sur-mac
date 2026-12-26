#!/bin/bash
# L2 Sur for Mac: installs, updates and starts the game client with its own copy of Mach9 (Wine).
# https://github.com/southgames-ai/l2sur-mac - MIT License
VERSION=0.1.1

# Runs on the bash 3.2 of macOS: no associative arrays, no ${x,,}, and only tools every Mac has.
set -uo pipefail
umask 022
PLAYER_LC_ALL=${LC_ALL-}
export LC_ALL=C
PATH=${L2SUR_TOOLS:+$L2SUR_TOOLS:}/usr/bin:/bin:/usr/sbin:/sbin:$PATH # other versions of stat or cp take different options

SELF=$(readlink -f "${BASH_SOURCE[0]:-}" 2>/dev/null)
if [ -n "${L2SUR_HOME:-}" ]; then BASE=$L2SUR_HOME
elif [ -f "${SELF%/*}/estado/l2sur" ]; then BASE=${SELF%/*} # the installed copy knows its folder
else BASE="$HOME/Library/Application Support/l2sur"; fi
# One spelling of the folder: the shortcut is recognised by it.
BASE=$(printf '%s' "$BASE" | tr -s /); [ "$BASE" = / ] || BASE=${BASE%/}
case $BASE in /*) [ ! -d "$BASE" ] || BASE=$(cd "$BASE" && pwd -P) ;; esac
FILES_URL=${L2SUR_FILES_URL:-https://files.l2sur.cl/files}
# Our domain redirects to the latest GitHub release, so the source can move without breaking installed copies.
SELF_URL=${L2SUR_SELF_URL:-https://l2sur.cl/mac.sh}
JOBS=${L2SUR_JOBS:-4}

# Pinned components. Change them only together with their checksums.
MACH9_VERSION=${L2SUR_MACH9_VERSION:-0.8.0}
MACH9_URL=${L2SUR_MACH9_URL:-https://github.com/athei/mach9/releases/download/v0.8.0/wine-v0.8.0-macos-arm64.tar.xz}
MACH9_SHA=${L2SUR_MACH9_SHA:-59ad449a083849a3e08cd6211b73f41812b4a6764be35bd067bdaab1c39b440c}
KERNEL32_SHA=${L2SUR_KERNEL32_SHA:-ff11a40a3660081af3aed079a119f9d89f39bac1e26318136023a6de8b73ea80}
KERNEL32_PATCHED_SHA=${L2SUR_KERNEL32_PATCHED_SHA:-7594ee443fe59764332c2ee74894c5923ed715a1e7da5e4d05f829b27078937c}
MSCTF_SHA=${L2SUR_MSCTF_SHA:-466ce057fd79b67235176f4d6e02aae51912f9437934fd89ddc7e7e18b188ac7}
MSCTF_PATCHED_SHA=${L2SUR_MSCTF_PATCHED_SHA:-e59b374698f56cb48366beca54bd8f6b84a0eef44a4ea0fb36b4e02a587c6385}
WS2_32_SHA=${L2SUR_WS2_32_SHA:-def3a0317a211b4bc7047954bcbb895bc513939aad0db9ef5430a3d6baf96aee}
WS2_32_PATCHED_SHA=${L2SUR_WS2_32_PATCHED_SHA:-e5fcc6843169053a7baa20cfe9e65ba85ccb4e65174795314b1134a879d9465f}
MTLD3D_SHA=${L2SUR_MTLD3D_SHA:-16b3a3ca032fba593d844e067caeaab62ba089e8a9b5002d05f714a49a0544ed}
MTLD3D_PATCHED_SHA=${L2SUR_MTLD3D_PATCHED_SHA:-384079e459929ff894fafde1c8266180744e7dae8e508334b0fc3011ae5c359c} # before signing
PATCH_REVISION=2  # raise it when the patches change: reinstalls Mach9 and drops the translated shaders
PREFIX_REVISION=1
FONTS=${L2SUR_FONTS:-/System/Library/Fonts/Supplemental}

INSTALLED=$BASE/l2sur.sh
MACH9_DIR=$BASE/mach9-$MACH9_VERSION-$PATCH_REVISION
PREFIX=$BASE/prefix
CLIENT=$BASE/cliente
STATE=$BASE/estado
STAGE=$BASE/descargas
LOGS=$BASE/logs
REGISTRY=$STATE/instalado.tsv # "HASH<tab>path" of every installed file; the last line of a path wins
SHORTCUT="$HOME/Applications/L2 Sur.app"
TAB=$'\t'
FULL_SIZE=${L2SUR_FULL_SIZE:-26500000000} # the whole installation: client, Mach9 and its folder
REPAIR=0 # 1: the player asked for --reparar, which also restores the settings
VERIFY=0 # 1: check every file on disk
OLD_MACH9=0

say()  { printf '%s\n' "$*"; }
warn() { printf 'Aviso: %s\n' "$*" >&2; }
die()  { printf '\nError: %s\n' "$*" >&2; exit 1; }

sha_is() { [ -f "$1" ] && [ "$(sha256sum < "$1" | cut -d' ' -f1)" = "$2" ]; }
md5_is() { [ -f "$1" ] && [ "$(md5sum < "$1" | cut -d' ' -f1 | tr a-f A-F)" = "$2" ]; }
size_of() { stat -f %z "$1" 2>/dev/null || echo 0; }
mtime_of() { stat -f %m "$1" 2>/dev/null || echo 0; }
keep_copy() { # never replaces an earlier copy
  local copy=$1.bak
  [ -f "$1" ] || return 0
  [ ! -e "$copy" ] || copy=$1.bak-$(date +%Y%m%d-%H%M%S)
  cp -f "$1" "$copy"
}
lower() { printf '%s' "$1" | tr A-Z a-z; }
human() { awk -v b="$1" 'BEGIN{ if (b>=1e9) printf "%.1f GB", b/1e9; else printf "%.1f MB", b/1e6 }'; }

# ---------------------------------------------------------------- requirements

check_machine() {
  local tool system
  # uname reports x86_64 when the terminal itself runs under Rosetta.
  [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = 1 ] || die "Este juego necesita un Mac con Apple Silicon (M1 o posterior). Los Mac con Intel no son compatibles."
  system=$(sw_vers -productVersion 2>/dev/null)
  [ "${system%%.*}" -ge 27 ] 2>/dev/null || die "Este juego necesita macOS 27 o posterior, y este Mac tiene ${system:-una versión desconocida}. Actualízalo en Ajustes del Sistema > General > Actualización de software."
  for tool in curl bzip2 tar awk sed perl codesign md5sum sha256sum xargs lsof pgrep; do
    command -v "$tool" >/dev/null || die "Falta el programa \"$tool\", que viene con macOS. Avísanos para corregirlo."
  done
}

check_space() { # bytes needed
  local free; free=$(df -Pk "$BASE" | awk 'NR==2{printf "%.0f", $4*1024}')
  [ "$free" -ge "$1" ] || die "Falta espacio en disco: se necesitan $(human "$1") libres y hay $(human "$free") en $BASE. Para usar otro disco, define L2SUR_HOME con otra carpeta."
}

# ---------------------------------------------------------------- components

fetch_verified() { # url sha256 destination
  local url=$1 sha=$2 dest=$3 try rc progress=-sS
  sha_is "$dest" "$sha" && return 0
  [ -t 2 ] && progress=--progress-bar
  for try in 1 2; do
    curl -fL $progress --connect-timeout 15 --speed-limit 1024 --speed-time 60 --retry 2 -C - -o "$dest.part" "$url"; rc=$?
    if sha_is "$dest.part" "$sha"; then mv -f "$dest.part" "$dest"; return 0; fi
    # A finished or refused download with the wrong content can never be resumed.
    case $rc in 0|22|33|36) rm -f "$dest.part" ;; esac
  done
  return 1
}

patch_file() { # file, checksum before, checksum after, perl substitution
  sha_is "$1" "$2" || return 1
  perl -0777 -pe "BEGIN { binmode STDIN; binmode STDOUT } $4" < "$1" > "$1.new" || return 1
  sha_is "$1.new" "$3" || { rm -f "$1.new"; return 1; }
  chmod "$(stat -f %Lp "$1")" "$1.new" && mv -f "$1.new" "$1"
}

patch_mach9() { # folder
  local graphics=$1/lib/wine/d3d9/mtld3d/aarch64-unix/mtld3d.so
  # The client's protection misreads `movq m64,xmm` at the start of kernel32 functions
  # and the game crashes at login. `nop; movlps` stores the same 8 bytes.
  patch_file "$1/lib/wine/i386-windows/kernel32.dll" "$KERNEL32_SHA" "$KERNEL32_PATCHED_SHA" 's/\x66\x0f\xd6/\x90\x0f\x13/g' || return 1
  # On exit the client calls QueryInterface(iid, NULL), and msctf crashes before the game saves the
  # position of its windows. The function now answers E_POINTER, as Windows does.
  patch_file "$1/lib/wine/i386-windows/msctf.dll" "$MSCTF_SHA" "$MSCTF_PATCHED_SHA" '
    substr($_, 0x2fe0, 8) = "\xb8\x03\x40\x00\x80\xc2\x0c\x00";                              # mov eax, E_POINTER; ret 12
    substr($_, 0x3035, 13) = "\x83\x7c\x24\x0c\x00\x75\x06\xeb\xa2\xcc\xcc\xeb\xf3"; # cmp [esp+12], 0; jne; jmp 2fe0 | entry: jmp 3035
  ' || return 1
  # The client sends "VOLUME 100" on a TCP socket that was never connected. Windows fails at once, but
  # on macOS Mach9 waits forever and the game freezes (athei/mach9#610). send() now asks getpeername()
  # first, which fails with the same WSAENOTCONN. Remove this when Mach9 includes athei/wine 93324d2ce5.
  patch_file "$1/lib/wine/i386-windows/ws2_32.dll" "$WS2_32_SHA" "$WS2_32_PATCHED_SHA" '
    substr($_, 0x178, 4) = "\x20\x12\x01\x00";      # size of .text, which now includes the added code
    substr($_, 0xe1b0, 5) = "\xe8\x3b\x40\x00\x00"; # in send(): call the added code, not the internal send
    # push ecx, edx; getpeername(ecx, 128-byte buffer, &length); pop edx, ecx; on success jump to the internal send; ret
    substr($_, 0x121f0, 39) = "\x51\x52\x83\xc4\x80\x68\x80\x00\x00\x00\x54\x8d\x44\x24\x08\x50\x51\xe8\x1a\x6c\xff\xff" .
      "\x81\xc4\x84\x00\x00\x00\x5a\x59\x85\xc0\x0f\x84\xfa\x6e\xff\xff\xc3";
  ' || return 1
  # Direct3D 9 gives a finite 1/0, and the client's character shaders rely on it for the lights
  # they do not use. mtld3d gives infinity, which burns the colours of every character.
  # Same-length change of its `rcp` text: "float4(1.0 / (X).w)" -> "min(1/(X),FLT_MAX )".
  patch_file "$graphics" "$MTLD3D_SHA" "$MTLD3D_PATCHED_SHA" 's{\x0efloat4\(1\.0 / \(\xc0\x04\)\.w\)\x00}{\x07min(1/(\xc0\x0b),FLT_MAX )\x00}g' || return 1
  # macOS does not load a changed library until it is signed again.
  codesign --force --sign - --identifier mtld3d "$graphics" 2>> "$LOGS/mach9.log"
}

# The version the Mach9 folder was prepared with, if it is still complete.
previous_mach9() {
  local version patch rest
  IFS=/ read -r version patch rest 2>/dev/null < "$STATE/prefix" || return 1
  is_installed && [ -f "$BASE/mach9-$version-$patch/.listo" ] || return 1
  MACH9_DIR=$BASE/mach9-$version-$patch; OLD_MACH9=1
}

install_mach9() {
  [ -f "$MACH9_DIR/.listo" ] && return 0
  (download_mach9) && return 0
  previous_mach9 || exit 1
  warn "el juego se abre con la versión anterior de Mach9."
}

download_mach9() {
  local pkg=$STAGE/mach9.tar.xz tmp=$BASE/tmp/mach9
  check_space 2500000000
  say "Descargando Mach9 $MACH9_VERSION (unos 115 MB)..."
  fetch_verified "$MACH9_URL" "$MACH9_SHA" "$pkg" || die "No se pudo descargar Mach9. Revisa tu conexión y vuelve a intentarlo."
  rm -rf "$tmp"; mkdir -p "$tmp"
  tar -xJf "$pkg" -C "$tmp" --strip-components=1 || die "No se pudo descomprimir Mach9."
  patch_mach9 "$tmp" || die "El Mach9 descargado no es el esperado. Avísanos para corregirlo."
  touch "$tmp/.listo"
  rm -rf "$MACH9_DIR"; mv "$tmp" "$MACH9_DIR" || die "No se pudo instalar Mach9 en $MACH9_DIR."
  rm -f "$pkg"
}

setup_environment() {
  unset WINEARCH WINELOADER WINESERVER WINEDLLPATH
  export WINEPREFIX=$PREFIX WINEDEBUG=${L2SUR_WINEDEBUG:--all} PATH=$MACH9_DIR/bin:$PATH
  export WINEDLLOVERRIDES="mscoree,mshtml=;winemenubuilder.exe=d;d3dx9_40=n;d3dcompiler_47=n;d3dcompiler_43=n"
}

# Mach9 needs the player's language, not the plain one this script uses for its own tools.
localized() { if [ -n "$PLAYER_LC_ALL" ]; then LC_ALL=$PLAYER_LC_ALL "$@"; else (unset LC_ALL; exec "$@"); fi; }

copy_font() { [ ! -f "$FONTS/$1" ] || cp -f "$FONTS/$1" "$PREFIX/drive_c/windows/Fonts/$2"; }

prepare_prefix() {
  local stamp="$MACH9_VERSION/$PATCH_REVISION/$PREFIX_REVISION" win=$PREFIX/drive_c/windows link old
  [ $OLD_MACH9 = 0 ] || return 0
  [ "$(cat "$STATE/prefix" 2>/dev/null)" = "$stamp" ] && return 0
  say "Preparando Mach9 (puede tardar un minuto)..."
  localized wineboot -u > "$LOGS/prefix.log" 2>&1 9>&-
  wineserver -w 9>&-
  [ -f "$win/syswow64/kernel32.dll" ] || die "Mach9 no pudo preparar su carpeta. Detalles en $LOGS/prefix.log"
  # Keep the game out of the player's own folders.
  while IFS= read -r -d '' link; do rm -f "$link"; mkdir -p "$link"; done < <(find "$PREFIX/drive_c/users" -type l -print0)
  # The client opens C:\windows\Fonts\*.ttf directly and a new prefix has none. macOS includes the real ones.
  { mkdir -p "$win/Fonts" && cp -f "$MACH9_DIR"/share/wine/fonts/*.ttf "$win/Fonts/"; } || die "No se pudieron instalar las fuentes."
  { copy_font Tahoma.ttf tahoma.ttf && copy_font "Tahoma Bold.ttf" tahomabd.ttf &&
    copy_font Arial.ttf arial.ttf && copy_font "Arial Bold.ttf" arialbd.ttf &&
    copy_font "Times New Roman.ttf" times.ttf && copy_font "Times New Roman Bold.ttf" timesbd.ttf; } || die "No se pudieron instalar las fuentes."
  rm -f "$CLIENT"/system/mtld3d_shaders.bin* # shaders translated by another version
  printf '%s\n' "$stamp" > "$STATE/prefix"
  for old in "$BASE"/mach9-*; do [ "$old" = "$MACH9_DIR" ] || rm -rf "$old"; done
}

# ---------------------------------------------------------------- client files

# Files the game or the player changes: installed once, replaced only by --reparar.
is_once() {
  case "$(lower "$1")" in system/user.ini|system/voice.ini|system/l2compiledshader.bin) return 0 ;; esac
  return 1
}

# files.xml -> "HASH<tab>compressed size<tab>path". Refuses the whole list if anything looks wrong.
parse_manifest() {
  local xml=$1 out=$2
  grep -q '</data>' "$xml" || return 1
  perl -ne 'if (/<critical path="([^"]+)" hash="([0-9A-Fa-f]{32})" size="([0-9]+)"/) { ($p, $h, $s) = ($1, uc $2, $3); $p =~ tr{\\}{/}; print "$h\t$s\t$p\n" }' "$xml" > "$out"
  [ "$(grep -c '<critical' "$xml")" = "$(grep -c '' "$out")" ] || return 1
  # Two names that differ only in case are one file on a Mac disk.
  awk -F'\t' '
    $3 ~ /[^A-Za-z0-9 _.()+,=@\/-]/ || $3 ~ /^\// || $3 ~ /\/\// || $3 ~ /\/$/ || $3 ~ /(^|\/)\.\.?(\/|$)/ { bad=1 }
    seen[tolower($3)]++ { bad=1 }
    tolower($3) == "system/l2.exe" { exe=1 }
    END { exit (bad || !exe) }' "$out"
}

is_installed() { [ -f "$STATE/files.xml" ] && [ -f "$CLIENT/system/L2.exe" ]; }

# Installed files that the list no longer has, one per line.
list_orphans() { # list
  [ -f "$REGISTRY" ] || return 0
  awk -F'\t' 'NR==FNR { wanted[tolower($3)]=1; next } !(tolower($2) in wanted) && !seen[tolower($2)]++ { print $2 }' "$1" "$REGISTRY"
}

# Runs in its own process, one file per call. Only verified files get their final name.
worker() {
  local hash size path staged part try rc query= waits=0
  IFS=$TAB read -r hash size path <<< "$1"
  staged=$STAGE/$hash; part=$staged.bz2.part
  [ -f "$staged" ] && exit 0
  try=0
  while try=$((try + 1)); [ $try -le 3 ]; do
    [ "$(size_of "$part")" -gt "$size" ] && rm -f "$part"
    if [ "$(size_of "$part")" != "$size" ]; then
      curl -gfsS --connect-timeout 15 --speed-limit 1024 --speed-time 30 -C - -o "$part" "$FILES_URL/${path// /%20}.bz2$query" 2>> "$LOGS/descargas.log"; rc=$?
      if [ $rc != 0 ]; then
        case $rc in
          22|33|36) rm -f "$part" ;;
          # No connection: the file is fine, so wait up to 5 minutes for the network to return.
          5|6|7|28|35|52|56) waits=$((waits + 1)); [ $waits -gt 60 ] || { try=$((try - 1)); sleep 5; continue; } ;;
        esac
        sleep "$try"; continue
      fi
    fi
    if [ "$(size_of "$part")" = "$size" ] && bzip2 -dc < "$part" > "$staged.tmp" 2>> "$LOGS/descargas.log" && md5_is "$staged.tmp" "$hash"; then
      mv -f "$staged.tmp" "$staged" && rm -f "$part" && exit 0
    fi
    rm -f "$part" "$staged.tmp"
    query="?v=$hash" # skip a stale copy in the CDN
  done
  printf '%s\n' "$path" >> "$STAGE/fallidos"
  exit 255 # makes xargs stop; the next start resumes
}

progress() { # pending list, total bytes
  (cd "$STAGE" && find . -maxdepth 1 -type f -exec stat -f "%N$TAB%z" {} + 2>/dev/null) | awk -F'\t' -v total="$2" '
    NR==FNR { size[$1]=$2; next }
    { h=$1; sub(/^\.\//, "", h) }
    h in size { done+=size[h]; next }
    { if (sub(/\.bz2\.part$/, "", h) && h in size) done+=$2 }
    END { if (total<1) total=1; if (done>total) done=total; printf "%d%%  %.2f de %.2f GB", 100*done/total, done/1e9, total/1e9 }' "$1" -
}

download_all() { # pending list
  local list=$STATE/descargar.tsv total pid rc last= now
  awk -F'\t' '!seen[$1]++' "$1" > "$list"
  total=$(awk -F'\t' '{t+=$2} END{printf "%.0f", t}' "$list")
  rm -f "$STAGE/fallidos"; : > "$LOGS/descargas.log"
  say "Descargando $(grep -c '' "$list") archivos del juego ($(human "$total")). Puedes cerrar y seguir después."
  export L2SUR_HOME=$BASE L2SUR_FILES_URL=$FILES_URL
  set -m # gives the downloads their own process group, so they can be stopped together
  tr '\n' '\0' < "$list" | xargs -0 -n 1 -P "$JOBS" "$BASH" "$SELF" __worker > /dev/null 2>&1 &
  pid=$(jobs -p %%); set +m
  # shellcheck disable=SC2064
  trap "kill -- -$pid 2>/dev/null; echo; echo 'Descarga detenida. La próxima vez sigue desde aquí.'; exit 130" INT TERM HUP
  while kill -0 -- "-$pid" 2>/dev/null; do
    now=$(progress "$list" "$total")
    if [ -t 1 ]; then printf '\r  %s   ' "$now"; elif [ "${now%%%*}" != "$last" ]; then last=${now%%%*}; say "  $now"; fi
    sleep 1
  done
  wait %% 2>/dev/null; rc=$?
  trap - INT TERM HUP
  [ -t 1 ] && printf '\r  %s   \n' "$(progress "$list" "$total")"
  [ $rc = 0 ]
}

# Puts an already downloaded and verified update in place. Safe to repeat after a power cut.
finish_apply() {
  local plan=$STATE/aplicar.tsv hash uses path target
  [ -f "$plan" ] || return 0
  [ -f "$STATE/nuevo.tsv" ] && [ -f "$STATE/nuevo.xml" ] || return 1
  while IFS=$TAB read -r hash uses path; do
    target=$CLIENT/$path
    if [ -f "$STAGE/$hash" ]; then
      [ -d "${target%/*}" ] || mkdir -p "${target%/*}" || return 1
      case $path in *.[iI][nN][iI]) ! is_once "$path" || keep_copy "$target" ;; esac
      if [ "$uses" -gt 1 ]; then
        { cp -f "$STAGE/$hash" "$target.l2sur-new" && mv -f "$target.l2sur-new" "$target"; } || return 1
      else
        mv -f "$STAGE/$hash" "$target" || return 1
      fi
    else
      md5_is "$target" "$hash" || return 1
    fi
    printf '%s\t%s\n' "$hash" "$path" >> "$REGISTRY" || return 1
  done < <(awk -F'\t' 'NR==FNR { uses[$1]++; next } { print $1 "\t" uses[$1] "\t" $3 }' "$plan" "$plan")
  touch "$REGISTRY"
  while IFS= read -r path; do is_once "$path" || rm -f -- "$CLIENT/$path"; done < <(list_orphans "$STATE/nuevo.tsv")
  awk -F'\t' 'NR==FNR { name[tolower($3)]=$3; next } { hash[tolower($2)]=$1 } END { for (k in hash) if (k in name) print hash[k] "\t" name[k] }' \
    "$STATE/nuevo.tsv" "$REGISTRY" > "$REGISTRY.new" || return 1
  { mv -f "$REGISTRY.new" "$REGISTRY" && cp -f "$STATE/nuevo.xml" "$STATE/files.xml.new" && mv -f "$STATE/files.xml.new" "$STATE/files.xml"; } || return 1
  cp -f "$STATE/nuevo.etag" "$STATE/etag"
  rm -f "$plan" "$STATE"/nuevo.* "$STATE/pendiente.tsv" "$STATE/descargar.tsv"
  find "$STAGE" -maxdepth 1 -type f -delete
}

# Rebuilds the registry from what is really on disk.
verify_disk() {
  local hash size path
  say "Revisando todos los archivos del juego (puede tardar varios minutos)..."
  mkdir -p "$CLIENT"
  while IFS=$TAB read -r hash size path; do
    [ -f "$CLIENT/$path" ] && printf '%s\0' "$path"
  done < "$STATE/nuevo.tsv" > "$STATE/revisar.lst"
  (cd "$CLIENT" && xargs -0 -n 32 -P 4 md5sum -- < "$STATE/revisar.lst") |
    perl -ne 'print uc($1), "\t$2\n" if /^([0-9a-f]{32})  (.+)$/' > "$REGISTRY.new"
  # Files that left the list stay registered, so they are still removed.
  list_orphans "$STATE/nuevo.tsv" | sed "s/^/-$TAB/" >> "$REGISTRY.new"
  mv -f "$REGISTRY.new" "$REGISTRY"; rm -f "$STATE/revisar.lst"
}

# Returns 0 when the client can be started.
update_client() {
  local code headers=$STATE/nuevo.cabeceras etag=X-L2Sur: hash size path known need orphans
  finish_apply || { rm -f "$STATE/aplicar.tsv"; warn "la actualización anterior quedó a medias; se revisan todos los archivos."; VERIFY=1; }
  is_installed && [ $VERIFY = 0 ] && [ -s "$STATE/etag" ] && etag="If-None-Match: $(cat "$STATE/etag")"
  code=$(curl -sS --connect-timeout 10 --max-time 60 -H "$etag" -D "$headers" -o "$STATE/nuevo.xml" -w '%{http_code}' "$FILES_URL/files.xml" 2>> "$LOGS/descargas.log") || code=0
  case $code in
    304) cp -f "$STATE/files.xml" "$STATE/nuevo.xml"; cp -f "$STATE/etag" "$STATE/nuevo.etag" ;;
    200) tr -d '\r' < "$headers" | sed -nE 's/^[Ee][Tt][Aa][Gg]: *//p' | tail -n 1 > "$STATE/nuevo.etag" ;;
    *)   code=0 ;;
  esac
  rm -f "$headers"
  if [ "$code" = 0 ] || ! parse_manifest "$STATE/nuevo.xml" "$STATE/nuevo.tsv"; then
    rm -f "$STATE"/nuevo.*
    if is_installed && [ $VERIFY = 0 ]; then warn "no se pudo consultar las actualizaciones; se abre la versión instalada."; return 0; fi
    die "No se pudo consultar la lista de archivos del juego. Revisa tu conexión y vuelve a intentarlo."
  fi

  [ $VERIFY = 1 ] && verify_disk
  touch "$REGISTRY"
  while IFS=$TAB read -r hash size known path; do
    if [ -f "$CLIENT/$path" ]; then
      [ "$known" = "$hash" ] && continue
      [ $REPAIR = 0 ] && is_once "$path" && continue
    fi
    printf '%s\t%s\t%s\n' "$hash" "$size" "$path"
  done < <(awk -F'\t' 'FILENAME==ARGV[1] { have[tolower($2)]=$1; next } { k=tolower($3); print $1 "\t" $2 "\t" (k in have ? have[k] : "-") "\t" $3 }' "$REGISTRY" "$STATE/nuevo.tsv") > "$STATE/pendiente.tsv"
  orphans=$(list_orphans "$STATE/nuevo.tsv" | grep -c '')
  if [ "$orphans" -gt 50 ] && [ $((orphans * 2)) -gt "$(grep -c '' "$REGISTRY")" ]; then
    rm -f "$STATE"/nuevo.*
    warn "la lista de archivos del servidor parece incompleta; se abre la versión instalada."; return 0
  fi

  if [ -s "$STATE/pendiente.tsv" ]; then
    # Decompressed files take about twice their download size.
    need=$(awk -F'\t' '{t+=$2} END{printf "%.0f", t*2+500000000}' "$STATE/pendiente.tsv")
    need=$(( need - $(du -sk "$STAGE" | cut -f1) * 1024 )); [ $need -gt 0 ] && check_space "$need"
    download_all "$STATE/pendiente.tsv" || return 1
  fi
  { cp -f "$STATE/pendiente.tsv" "$STATE/aplicar.new" && mv -f "$STATE/aplicar.new" "$STATE/aplicar.tsv"; } || return 1
  finish_apply && is_installed || die "No se pudieron copiar los archivos del juego en $CLIENT."
}

write_options() {
  local ini=$CLIENT/system/Option.ini
  if [ $REPAIR = 1 ]; then keep_copy "$ini"; elif [ -f "$ini" ]; then return 0; fi
  printf '%s\r\n' '[Video]' 'GamePlayViewportX=1280' 'GamePlayViewportY=800' 'StartupFullScreen=False' \
    'UseBorderlessWindow=False' 'PostProc=3' 'GPUAnimation=True' > "$ini"
}

# ---------------------------------------------------------------- the script itself

script_version() { sed -nE 's/^VERSION=([0-9.]+)$/\1/p' "$1" 2>/dev/null | head -n 1; }
newer() { [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n 1)" = "$1" ]; }

# Keeps one copy in the game folder: the shortcut opens it and it is the one that updates itself.
adopt_script() {
  local own; own=$(script_version "$INSTALLED")
  if [ "$SELF" != "$INSTALLED" ] && { [ -z "$own" ] || newer "$VERSION" "$own"; }; then
    { cat "$SELF" > "$INSTALLED.new" && chmod 755 "$INSTALLED.new" && mv -f "$INSTALLED.new" "$INSTALLED"; } || die "No se pudo escribir en $BASE."
  fi
  # Terminal refuses to open a script that keeps the download mark of the browser.
  xattr -d com.apple.quarantine "$INSTALLED" 2>/dev/null
  return 0
}

update_script() {
  local new=$STAGE/l2sur.sh.new version
  [ -n "${L2SUR_UPDATED:-}${L2SUR_NO_SELF_UPDATE:-}" ] && return 0
  curl -fsSL --connect-timeout 10 --max-time 30 -o "$new" "$SELF_URL" 2>/dev/null || { rm -f "$new"; return 0; }
  version=$(script_version "$new")
  if [ -n "$version" ] && newer "$version" "$VERSION" && [ "$(head -c 11 "$new")" = '#!/bin/bash' ] && bash -n "$new" 2>/dev/null; then
    say "Actualizando este programa a la versión $version..."
    if chmod 755 "$new" && mv -f "$new" "$INSTALLED"; then
      if [ -n "$PLAYER_LC_ALL" ]; then LC_ALL=$PLAYER_LC_ALL; else unset LC_ALL; fi
      L2SUR_HOME=$BASE L2SUR_UPDATED=1 exec "$BASH" "$INSTALLED" "$@"
    fi
  fi
  rm -f "$new"
}

# A small app that opens the installed script in Terminal, where the player sees the progress.
write_shortcut() {
  local app=$SHORTCUT/Contents
  grep -qxF "# $INSTALLED" "$app/MacOS/l2sur" 2>/dev/null && return 0
  if [ -e "$SHORTCUT" ] && ! grep -q 'cl\.l2sur\.mac' "$app/Info.plist" 2>/dev/null; then
    warn "ya tienes otra aplicación en $SHORTCUT, así que no se creó el acceso directo. Para jugar, ejecuta: bash \"$INSTALLED\""; return 0
  fi
  mkdir -p "$app/MacOS" && printf '#!/bin/bash\n# %s\nexec /usr/bin/open -a Terminal %q\n' "$INSTALLED" "$INSTALLED" > "$app/MacOS/l2sur" && chmod 755 "$app/MacOS/l2sur" &&
    cat > "$app/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>l2sur</string>
  <key>CFBundleIdentifier</key><string>cl.l2sur.mac</string>
  <key>CFBundleName</key><string>L2 Sur</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>LSArchitecturePriority</key><array><string>arm64</string></array>
  <key>LSUIElement</key><true/>
</dict>
</plist>
EOF
}

diagnose() {
  local out=$LOGS/diagnostico.txt f
  [ -f "$STATE/l2sur" ] || die "No hay una instalación de L2 Sur en $BASE."
  mkdir -p "$LOGS"
  {
    echo "l2sur.sh $VERSION / Mach9 $MACH9_VERSION-$PATCH_REVISION"
    echo "Sistema: macOS $(sw_vers -productVersion) / $(sysctl -n machdep.cpu.brand_string) / $(human "$(sysctl -n hw.memsize)") de memoria"
    df -h "$BASE" | tail -n 1
    echo "Archivos instalados: $(grep -c '' "$REGISTRY")"
    for f in "$CLIENT"/system/*.dmp; do [ -f "$f" ] && echo "Caída: ${f##*/}"; done
    for f in "$LOGS"/*.log; do [ -f "$f" ] && { echo "== ${f##*/}"; tail -n 60 "$f"; }; done
    f=$(ls -t "$CLIENT"/system/mtld3d-logs/*.log | head -n 1); [ -f "$f" ] && { echo "== ${f##*/}"; tail -n 80 "$f"; }
  } 2>/dev/null | HOME_PATH=$HOME perl -pe 's/\Q$ENV{HOME_PATH}\E/~/g' > "$out"
  say "Diagnóstico guardado en: $out"
}

uninstall() {
  local answer
  say "Se va a borrar el juego completo, con su configuración: $BASE"
  read -r -p "Escribe SI para confirmar: " answer || answer=
  [ "$(lower "$answer")" = si ] || { say "No se borró nada."; exit 0; }
  rm -rf -- "$BASE"/mach9-* "$PREFIX" "$CLIENT" "$STAGE" "$LOGS" "$BASE/tmp" "$STATE" "$INSTALLED"
  grep -qxF "# $INSTALLED" "$SHORTCUT/Contents/MacOS/l2sur" 2>/dev/null && rm -rf -- "$SHORTCUT"
  rm -f "$BASE/.DS_Store"; rmdir "$BASE" 2>/dev/null
  say "L2 Sur fue desinstalado."
}

# Games of this installation, not other programs with the same name: they run inside its folder.
game_pids() {
  local pid folder; folder=$(cd "$CLIENT/system" 2>/dev/null && pwd -P) || return 0
  for pid in $(pgrep -f '^L2\.exe'); do
    LC_ALL=en_US.UTF-8 lsof -a -p "$pid" -d cwd -Fn 2>/dev/null | grep -qxF "n$folder" && echo "$pid"
  done
  return 0
}
cpu_time() { ps -o time= -p "$1" 2>/dev/null | awk -F'[:.]' 'NF{ printf "%d", (($(NF-2) * 60) + $(NF-1)) * 100 + $NF }'; } # hundredths of a second
started_at() { date -j -f '%a %b %e %T %Y' "$(ps -o lstart= -p "$1" 2>/dev/null | sed 's/ *$//')" +%s 2>/dev/null; }

# What the log of Mach9 says about the end of a game: "closed", "fault" or "alive".
# After a fault at the exit only notices about the window follow; a game that recovers goes on drawing.
# The client releases its graphics when it closes from inside the world, or after its crash report.
# The first device is only a test that the client makes while it starts.
log_state() {
  awk '/created Metal device/ { made++ }
    /destroyed Metal device/ { freed++; if (state == "fault") state = "closed"; next }
    /fault outside/ { state = "fault"; next }
    /occlusion state/ { next }
    { state = "alive" }
    END { if (made >= 2 && freed >= made) state = "closed"; print state }' "$1"
}

game_ended() { # pid
  local log=$CLIENT/system/mtld3d-logs/L2-$1.log start dump
  start=$(started_at "$1"); [ -n "$start" ] || return 1
  [ "$(stat -f %B "$log" 2>/dev/null || echo 0)" -ge "$start" ] || return 1 # from an older process with the same number
  case $(log_state "$log") in
    closed) return 0 ;;
    fault) # the player may be reading the crash report, which appears some 2 seconds after the fault
      for dump in "$CLIENT"/system/L2_*.dmp; do [ "$(mtime_of "$dump")" -lt "$start" ] || return 1; done ;;
    *) return 1 ;;
  esac
}

# The client never finishes its exit, with everything saved and its window already closed.
# It is ended after 5 idle seconds; a live game uses far more processor, even when hidden.
end_stuck_games() {
  local pid n before after
  for pid in $(game_pids); do
    for n in 1 2 3 4 5; do
      game_ended "$pid" || continue 2
      before=$(cpu_time "$pid"); sleep 1; after=$(cpu_time "$pid")
      [ -n "$before" ] && [ -n "$after" ] && [ "$after" -ge "$before" ] && [ $((after - before)) -lt 15 ] || continue 2
    done
    game_ended "$pid" || continue
    touch "$BASE/tmp/cerrado"; kill -9 "$pid" 2>/dev/null
  done
  return 0
}

# After the game ends, Mach9 takes some seconds to close, and it holds the lock meanwhile.
lock_exclusive() {
  local n
  lock x && return 0
  for n in 1 2 3 4 5 6 7 8 9 10; do
    lock s || return 1 # held by another installation, not by a game
    lock u # two windows that wait must not stop each other
    end_stuck_games
    [ -z "$(game_pids)" ] || return 1
    sleep 1; lock x && return 0
  done
  return 1
}

launch() {
  local start=$SECONDS rc watcher
  say "Abriendo L2 Sur..."
  cd "$CLIENT/system" || die "No se encuentra el juego en $CLIENT."
  # Started through cmd, macOS sees the game as an app: Dock icon, Cmd+Tab and Game Mode.
  rm -f "$BASE/tmp/cerrado"
  (while sleep 1 && kill -0 $$ 2>/dev/null; do end_stuck_games; done) 9>&- & watcher=$!
  localized wine cmd /c L2.exe > "$LOGS/wine.log" 2>&1; rc=$?
  kill $watcher 2>/dev/null; wait $watcher 2>/dev/null
  if [ $rc != 0 ] && [ ! -f "$BASE/tmp/cerrado" ] && [ $((SECONDS - start)) -lt 30 ]; then
    die "El juego se cerró al abrir (código $rc). Ejecuta \"$INSTALLED\" --log y envíanos el archivo que genera."
  fi
}

usage() {
  cat <<EOF
L2 Sur para Mac $VERSION

Uso: l2sur.sh [opción]
  (sin opción)       instala o actualiza el juego, y lo abre
  --sin-actualizar   abre el juego sin buscar actualizaciones
  --reparar          revisa todos los archivos, repone los dañados y restablece la configuración
  --log              guarda un diagnóstico para pedir ayuda
  --desinstalar      borra el juego y todo lo que instaló este programa
  --version, --ayuda

Carpeta del juego: $BASE  (se cambia con la variable L2SUR_HOME)
EOF
}

# flock(2) on descriptor 9, which this process keeps open: "x" exclusive, "s" shared.
lock() { perl -e 'open(my $f, ">&=", 9) or exit 1; exit(flock($f, {x => 2, s => 1, u => 8}->{$ARGV[0]} | 4) ? 0 : 1)' "$1"; } # exclusive, shared or unlock

main() {
  local action=play
  [ -f "$SELF" ] || die "Descarga el archivo l2sur.sh y ejecútalo; no funciona desde una tubería."
  case ${1:-} in
    __worker) worker "$2" ;;
    '') ;;
    --sin-actualizar) action=offline ;;
    --reparar) REPAIR=1; VERIFY=1 ;;
    --log) diagnose; exit 0 ;;
    --desinstalar) action=uninstall ;;
    --version) say "$VERSION"; exit 0 ;;
    --ayuda|--help|-h) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
  [ "$(id -u)" != 0 ] || die "No ejecutes este programa con sudo ni como root."
  case $BASE in /*) ;; *) die "L2SUR_HOME debe ser una ruta completa, que empiece con /." ;; esac
  if [ $action = play ]; then
    check_machine
    [ $REPAIR = 0 ] || [ -f "$STATE/l2sur" ] || die "No hay una instalación de L2 Sur en $BASE. Si está en otra carpeta, usa el l2sur.sh de esa carpeta."
    if [ ! -f "$STATE/l2sur" ] && [ -d "$BASE" ] && ls -A "$BASE" | grep -qvxE '\.DS_Store|\.localized'; then die "La carpeta $BASE ya tiene otras cosas. Elige una vacía con L2SUR_HOME."; fi
    { mkdir -p "$STATE" "$STAGE" "$LOGS" "$BASE/tmp" && touch "$STATE/l2sur"; } || die "No se pudo escribir en $BASE."
  else
    [ -f "$STATE/l2sur" ] || die "No hay una instalación de L2 Sur en $BASE."
  fi

  # Exclusive while installing, shared while playing. This process holds it until the game ends.
  exec 9> "$STATE/candado"
  if ! lock_exclusive; then
    lock s || die "Ya hay otra ventana instalando o actualizando el juego. Espera a que termine."
    if [ $action = uninstall ] || [ $REPAIR = 1 ] || ! is_installed; then die "Cierra el juego antes de continuar."; fi
    say "El juego ya está abierto: se abre otra ventana sin buscar actualizaciones."
    setup_environment; launch; exit 0
  fi
  if [ $action = uninstall ]; then uninstall; exit 0; fi
  if [ $action = play ]; then
    caffeinate -i -w $$ 9>&- & # a Mac that falls asleep would cut the download
    adopt_script
    update_script "$@"
    ln -sfn . "$BASE/tmp/enlace" 2>/dev/null || die "El disco de $BASE no admite enlaces. Usa una carpeta en un disco con formato de Mac (APFS) con L2SUR_HOME."
    rm -f "$BASE/tmp/enlace"
    # A first installation finds out now, not after downloading Mach9.
    is_installed || check_space $((FULL_SIZE - $(du -sk "$BASE" | cut -f1) * 1024))
    install_mach9; setup_environment; prepare_prefix
    update_client || die "La descarga no terminó ($(tail -n 1 "$STAGE/fallidos" 2>/dev/null || echo "se interrumpió")). Vuelve a abrir el juego para seguir desde donde quedó."
    write_options; write_shortcut || warn "no se pudo crear el acceso directo en $SHORTCUT."
  else
    { is_installed && [ -f "$STATE/prefix" ] && { [ -f "$MACH9_DIR/.listo" ] || previous_mach9; }; } || die "El juego todavía no está instalado."
    finish_apply || die "Hay una actualización a medias. Abre el juego sin --sin-actualizar."
    setup_environment
  fi
  lock s
  launch
}

main "$@"
exit 0
