#!/usr/bin/env bash
#
# Installs the netspeed mod on a RuneScape: Dragonwilds dedicated server (Linux).
#
#   sudo bash install.sh /path/to/RSDragonwilds
#
# It shows what it's going to do and asks before changing anything. It never restarts the server.
#
#   1. Sets MaxClientRate and MaxInternetClientRate in OnlineSubsystemRedpointEOS.ini.
#   2. Makes the server load the mod when it starts:
#        - run by systemd: copies netspeed.so to /opt and adds a small drop-in file to the service
#        - anything else:  puts netspeed.so and a start script in the server's folder
#
set -euo pipefail

SPEED=1000000
SERVICE=""
ACTION=install
ASK=1
TARGET=""

EXE=Binaries/Linux/RSDragonwildsServer-Linux-Shipping
SECTION='[/Script/RedpointEOSNetworking.RedpointEOSNetDriver]'
OPT_DIR=/opt/dragonwilds-netspeed
UNIT_DIR=/etc/systemd/system
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

usage() {
    cat <<'EOF'
Usage: sudo bash install.sh [options] /path/to/RSDragonwilds

Options:
  --speed N        bytes per second for each player (default 1000000)
  --service NAME   the systemd service that runs the server, if it isn't found by itself
  --uninstall      remove the mod and its settings
  --yes            don't ask before making changes
  --help           show this help
EOF
}

die() { echo "Error: $*" >&2; exit 1; }

while [ $# -gt 0 ]; do
    case $1 in
        --speed)     SPEED=${2:?--speed needs a number}; shift ;;
        --service)   SERVICE=${2:?--service needs a name}; shift ;;
        --uninstall) ACTION=uninstall ;;
        --yes|-y)    ASK=0 ;;
        --help|-h)   usage; exit 0 ;;
        -*)          usage >&2; die "unknown option $1" ;;
        *)           [ -z "$TARGET" ] || die "give just one server folder (put quotes around paths with spaces)"
                     TARGET=$1 ;;
    esac
    shift
done

[ -n "$TARGET" ] || { usage >&2; exit 1; }
if ! [[ $SPEED =~ ^[1-9][0-9]{0,8}$ ]] || [ "$SPEED" -lt 100000 ]; then
    die "--speed must be a whole number from 100000 (the game's default) to 999999999"
fi

# ---------------------------------------------------------------- find the server

[ -d "$TARGET" ] || die "there's no folder at $TARGET (if it's another user's folder, try sudo)"
GAME=$(cd "$TARGET" && pwd -P)
[ -f "$GAME/$EXE" ] || GAME=$GAME/RSDragonwilds         # also accept the folder above it
if [ ! -f "$GAME/$EXE" ]; then
    if [ -d "$GAME/Binaries/Win64" ] || [ -d "$(dirname "$GAME")/Binaries/Win64" ]; then
        die "this is the Windows server. The mod only works with the Linux one."
    fi
    die "no Dragonwilds server in $TARGET (looked for $EXE)"
fi
ROOT=$(dirname "$GAME")
INI=$GAME/Saved/Config/LinuxServer/OnlineSubsystemRedpointEOS.ini

# Does this unit file mention the server's folder? (/srv/game must not match /srv/game2)
mentions_server() {
    sed 's/$/ /' "$1" | awk -v p="$ROOT" '
        /^[ \t]*[#;]/ { next }
        { s = $0
          while (i = index(s, p)) {
              if (substr(s, i + length(p), 1) ~ /[\/ "\047]/) ok = 1
              s = substr(s, i + 1)
          } }
        END { exit !ok }'
}

# The systemd service that runs this server: the running one if there is one, otherwise search.
find_service() {
    local exe unit file found=()
    for exe in /proc/[0-9]*/exe; do
        [ "$(readlink "$exe" 2>/dev/null)" = "$GAME/$EXE" ] || continue
        unit=$(sed -n 's|^0::/system\.slice/\(.*/\)\?\([^/]*\.service\)$|\2|p' "${exe%exe}cgroup" 2>/dev/null)
        [ -z "$unit" ] || { echo "$unit"; return; }
    done
    for file in "$UNIT_DIR"/*.service /usr/local/lib/systemd/system/*.service /usr/lib/systemd/system/*.service; do
        if [ -f "$file" ] && mentions_server "$file"; then found+=("$(basename "$file")"); fi
    done
    [ ${#found[@]} -le 1 ] || die "more than one service uses this server (${found[*]}). Pick one with --service NAME."
    echo "${found[0]:-}"
}

if command -v systemctl >/dev/null 2>&1; then
    if [ -z "$SERVICE" ]; then
        SERVICE=$(find_service)
    else
        SERVICE=${SERVICE%.service}.service
        systemctl cat "$SERVICE" >/dev/null 2>&1 || die "there's no systemd service called $SERVICE"
    fi
elif [ -n "$SERVICE" ]; then
    die "--service needs systemd, and this machine doesn't have it"
fi

DROPIN=$UNIT_DIR/$SERVICE.d/netspeed.conf
STARTER=$ROOT/start-with-netspeed.sh
LOCAL_DIR=$ROOT/netspeed

[ -z "$SERVICE" ] || [ "$(id -u)" = 0 ] || die "changing the $SERVICE service needs admin rights. Run this with sudo."
[ -w "$ROOT" ] || die "can't write to $ROOT. Run this with sudo, or as the user that owns the server."

# ---------------------------------------------------------------- helpers

confirm() {
    [ "$ASK" = 1 ] || return 0
    local answer=""
    printf '\nGo ahead? [y/N] '
    read -r answer || true
    case $answer in
        [Yy]|[Yy][Ee][Ss]) ;;
        *) echo "Nothing was changed."; exit 1 ;;
    esac
}

# New files and folders get the same owner as the server's own files.
own() { [ "$(id -u)" != 0 ] || chown --reference="$GAME" "$@"; }
make_dirs() {
    [ ! -d "$1" ] || return 0
    make_dirs "$(dirname "$1")"
    mkdir "$1"
    own "$1"
}

# Print the .ini with our two settings replaced ("set") or taken out ("remove"). The rest is kept.
edit_ini() {
    awk -v mode="$1" -v section="$SECTION" -v speed="$SPEED" '
        function settings() {
            if (mode == "set" && !done) {
                print "MaxClientRate=" speed
                print "MaxInternetClientRate=" speed
                done = 1
            }
        }
        { line = $0; gsub(/^[ \t]+|[ \t\r]+$/, "", line) }
        line ~ /^\[/ { inside = (tolower(line) == tolower(section)); print; if (inside) settings(); next }
        inside && tolower(line) ~ /^(maxclientrate|maxinternetclientrate)[ \t]*=/ { next }
        { print }
        END { if (mode == "set" && !done) { if (NR) print ""; print section; settings() } }
    ' "$2"
}

# Write stdin to a file in one step, so it's never left half written.
replace_file() {
    local tmp
    tmp=$(mktemp "$1.XXXXXX")
    cat > "$tmp"
    if [ -e "$1" ]; then
        chmod --reference="$1" "$tmp"
        [ "$(id -u)" != 0 ] || chown --reference="$1" "$tmp"
    else
        chmod 644 "$tmp"
        own "$tmp"
    fi
    mv -f "$tmp" "$1"
}

# ---------------------------------------------------------------- uninstall

if [ "$ACTION" = uninstall ]; then
    echo "This will remove the netspeed mod from:"
    echo "  Server:   $GAME"
    [ -z "$SERVICE" ] || echo "  Service:  $SERVICE"
    echo "  Settings: $INI"
    confirm
    if [ -n "$SERVICE" ] && [ -f "$DROPIN" ]; then
        rm -f "${DROPIN:?}"
        systemctl daemon-reload
    fi
    # Other servers on this machine might still use the shared copy.
    if [ "$(id -u)" = 0 ] && ! grep -rqsF "$OPT_DIR/" "$UNIT_DIR"; then
        rm -f /opt/dragonwilds-netspeed/netspeed.so
    fi
    rm -f "${STARTER:?}" "${LOCAL_DIR:?}/netspeed.so"
    if [ -f "$INI" ]; then
        left=$(edit_ini remove "$INI")
        if [ -z "$(printf '%s\n' "$left" | tr -d '\r' | grep -vixF "$SECTION" | tr -d '[:space:]')" ]; then
            rm -f "${INI:?}"
        else
            printf '%s\n' "$left" | replace_file "$INI"
        fi
    fi
    echo "Removed. Restart the server to finish."
    exit 0
fi

# ---------------------------------------------------------------- get netspeed.so ready

WORK=$(mktemp -d)
trap 'rm -f "${WORK:?}/netspeed.so"; rmdir "${WORK:?}"' EXIT

# Does it load on this machine without any complaints?
loads() { [ "$(LD_PRELOAD="$1" /bin/echo ok 2>&1)" = ok ]; }

[ "$(uname -m)" = x86_64 ] || die "the mod only works on 64-bit x86 machines, and this one is $(uname -m)"
SOURCE=""
if [ -f "$HERE/netspeed.so" ]; then
    install -m 755 "$HERE/netspeed.so" "$WORK/netspeed.so"
    if loads "$WORK/netspeed.so"; then SOURCE="the netspeed.so next to this script"; fi
fi
if [ -z "$SOURCE" ]; then
    if [ ! -f "$HERE/netspeed.c" ] || ! command -v gcc >/dev/null 2>&1; then
        die "no netspeed.so that works on this machine. Install gcc and run this again to build it, or download a release."
    fi
    gcc -O2 -fPIC -shared -Wall -o "$WORK/netspeed.so" "$HERE/netspeed.c" || die "couldn't build netspeed.c"
    loads "$WORK/netspeed.so" || die "built netspeed.so, but it doesn't load on this machine"
    SOURCE="built from netspeed.c"
fi

# Keep any other LD_PRELOAD libraries the service already uses.
PRELOAD=$OPT_DIR/netspeed.so
if [ -n "$SERVICE" ]; then
    current=$(systemctl show -p Environment --value "$SERVICE" 2>/dev/null | tr ' ' '\n' |
              sed -n 's/^"\{0,1\}LD_PRELOAD=\([^"]*\).*/\1/p' | tail -1)
    IFS=: read -ra libs <<< "$current"
    for lib in "${libs[@]}"; do
        [ -z "$lib" ] || [ "$(basename "$lib")" = netspeed.so ] || PRELOAD=$PRELOAD:$lib
    done
fi

# ---------------------------------------------------------------- show the plan, then do it

echo "Dragonwilds server: $GAME"
echo "Mod:                $SOURCE"
echo
echo "This will:"
echo "  1. Set the network speed to $SPEED bytes per second in"
echo "     $INI"
if [ -n "$SERVICE" ]; then
    echo "  2. Copy the mod to $OPT_DIR/netspeed.so"
    echo "  3. Make $SERVICE load it, by adding"
    echo "     $DROPIN"
else
    echo "  2. Copy the mod to $LOCAL_DIR/netspeed.so"
    echo "  3. Create a start script that loads it:"
    echo "     $STARTER"
    echo "     (No systemd service was found for this server. If there is one, add --service NAME.)"
fi
confirm

make_dirs "$(dirname "$INI")"
if [ -f "$INI" ]; then
    [ -e "$INI.before-netspeed" ] || cp -p "$INI" "$INI.before-netspeed"
    edit_ini set "$INI" | replace_file "$INI"
else
    edit_ini set /dev/null | replace_file "$INI"
fi

if [ -n "$SERVICE" ]; then
    # /opt and not the server's folder: parts of a service can run as root, so only root should be
    # able to change what it loads.
    install -d -m 755 "$OPT_DIR" "$UNIT_DIR/$SERVICE.d"
    install -m 755 "$WORK/netspeed.so" "$OPT_DIR/netspeed.so.new"
    mv -f "$OPT_DIR/netspeed.so.new" "$OPT_DIR/netspeed.so"
    printf '[Service]\nEnvironment="LD_PRELOAD=%s"\n' "$PRELOAD" > "$DROPIN"
    chmod 644 "$DROPIN"
    systemctl daemon-reload
else
    make_dirs "$LOCAL_DIR"
    install -m 755 "$WORK/netspeed.so" "$LOCAL_DIR/netspeed.so.new"
    own "$LOCAL_DIR/netspeed.so.new"
    mv -f "$LOCAL_DIR/netspeed.so.new" "$LOCAL_DIR/netspeed.so"
    replace_file "$STARTER" <<'EOF'
#!/usr/bin/env bash
# Starts the Dragonwilds server with the netspeed mod. Takes the same options as the normal start script.
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# LD_PRELOAD can't handle spaces in a path, so give it just the file name and say where to look.
export LD_LIBRARY_PATH="$here/netspeed${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export LD_PRELOAD="netspeed.so${LD_PRELOAD:+:$LD_PRELOAD}"
if [ -f "$here/RSDragonwildsServer.sh" ]; then
    exec bash "$here/RSDragonwildsServer.sh" "$@"
fi
exec "$here/RSDragonwilds/Binaries/Linux/RSDragonwildsServer-Linux-Shipping" RSDragonwilds "$@"
EOF
    chmod 755 "$STARTER"
fi

echo
echo "Installed. It turns on the next time the server starts."
echo
if [ -n "$SERVICE" ]; then
    echo "1. Have everyone leave the game, then restart the server:"
    echo "     sudo systemctl restart $SERVICE"
    echo "2. After a minute or two, check that it says ON:"
    echo "     sudo journalctl -u $SERVICE -b -o cat | grep netspeed-mod | tail -1"
else
    echo "1. Have everyone leave the game, stop the server, and start it with this from now on:"
    echo "     $STARTER"
    echo "2. Look for this line as it starts:"
    echo "     [netspeed-mod] ON: every player gets the server's network speed."
fi
echo "3. Join the game, then check that this says $SPEED:"
echo "     sudo grep -ao 'Client netspeed is [0-9]*' '$GAME/Saved/Logs/RSDragonwilds.log' | tail -1"
