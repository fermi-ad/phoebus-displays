#!/usr/bin/env bash
# Starts Phoebus with the displays of the RFPI logic unit (kria IOC):
# PV naming macros of the system (systems/<SYSTEM>.ini next to this script)
# plus Channel Access settings for the IOC address, then opens
# RFPI_kria_main.bob. In a release directory (rfpi-fdr-sw-main-opi-<version>)
# it first checks the files against MANIFEST.sha256, so that a mix of displays
# of different versions does not start unnoticed.
#
# Usage: run-rfpi-logic-opi.sh [-S SYSTEM | -s SYSTEM_INI] [-a IOC_ADDR] [-p PHOEBUS] [-d DISPLAY.bob] [-k] [-- phoebus options]
#   -S SYSTEM      system whose PV names to use: dmcs, fnal, ssr2a, ssr2b
#                  (systems/<SYSTEM>.ini; default: $RFPI_SYSTEM)
#   -s SYSTEM_INI  own Phoebus settings file with the PV naming macros instead
#                  (default: $RFPI_SYSTEM_INI, or system.ini next to this script)
#   -a IOC_ADDR    address(es) of the IOC for EPICS_CA_ADDR_LIST, space separated
#                  (default: $RFPI_IOC_ADDR or 10.1.6.2)
#   -p PHOEBUS     Phoebus to run: its directory, phoebus.sh or the product .jar
#                  (default: $PHOEBUS, phoebus/phoebus.sh in PATH, ~/phoebus,
#                  /opt/phoebus, /Applications/phoebus*)
#   -d DISPLAY     display to open (default: RFPI_kria_main.bob next to this script)
#   -k             start even if the files do not match MANIFEST.sha256
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
IOC_ADDR=${RFPI_IOC_ADDR:-10.1.6.2}
PHOEBUS=${PHOEBUS:-}
DISPLAY_FILE=$HERE/RFPI_kria_main.bob
SYSTEM=${RFPI_SYSTEM:-}
SYSTEM_INI=${RFPI_SYSTEM_INI:-}
KEEP_GOING=0

die() { echo "run-rfpi-logic-opi: $*" >&2; exit 1; }
usage() { sed -n '2,22p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }
systems() { ls "$HERE/systems" 2>/dev/null | sed -n 's/\.ini$//p' | xargs; }

while getopts "S:s:a:p:d:kh" opt; do
    case $opt in
        S) SYSTEM=$OPTARG ;;
        s) SYSTEM_INI=$OPTARG ;;
        a) IOC_ADDR=$OPTARG ;;
        p) PHOEBUS=$OPTARG ;;
        d) DISPLAY_FILE=$OPTARG ;;
        k) KEEP_GOING=1 ;;
        h) usage 0 ;;
        *) usage 1 ;;
    esac
done
shift $((OPTIND - 1))

# Release directory: VERSION and MANIFEST.sha256 made by `make tar`
VERSION="(repository checkout, no VERSION)"
[ -f "$HERE/VERSION" ] && VERSION=$(cat "$HERE/VERSION")
if [ -f "$HERE/MANIFEST.sha256" ]; then
    if command -v sha256sum >/dev/null 2>&1; then sha=(sha256sum); else sha=(shasum -a 256); fi
    problems=$(cd "$HERE" && "${sha[@]}" -c MANIFEST.sha256 2>&1 | grep -v ': OK$' || true)
    # displays not in the manifest, e.g. copied in from another version
    extra=$(cd "$HERE" && find . -name '*.bob' | sed 's|^\./||' | while read -r f; do
        grep -q "  $f\$" MANIFEST.sha256 || echo "$f: not in MANIFEST.sha256"; done)
    problems=$(printf '%s\n%s' "$problems" "$extra" | sed '/^$/d')
    if [ -n "$problems" ]; then
        echo "run-rfpi-logic-opi: the displays in $HERE do not match release $VERSION:" >&2
        echo "$problems" | sed 's/^/  /' >&2
        [ "$KEEP_GOING" = 1 ] || die "install the release archive again (or start with -k)"
        echo "run-rfpi-logic-opi: -k: starting anyway" >&2
    fi
fi

if [ -z "$SYSTEM_INI" ]; then
    if [ -n "$SYSTEM" ]; then
        SYSTEM_INI=$HERE/systems/$SYSTEM.ini
        [ -f "$SYSTEM_INI" ] || die "no system $SYSTEM (systems: $(systems))"
    elif [ -f "$HERE/system.ini" ]; then
        SYSTEM_INI=$HERE/system.ini
    else
        die "give the system with -S <system> ($(systems)) or a settings file with -s"
    fi
fi
[ -f "$SYSTEM_INI" ] || die "$SYSTEM_INI not found"
[ -f "$DISPLAY_FILE" ] || die "display $DISPLAY_FILE not found"
DISPLAY_FILE=$(cd "$(dirname "$DISPLAY_FILE")" && pwd)/$(basename "$DISPLAY_FILE")

# Phoebus launcher: phoebus.sh of a product directory, or java -jar on its jar
launcher=()
phoebus_dir=
pick() {
    local p=$1 jar
    # absolute: the launcher is started from the installation directory
    if [ -d "$p" ]; then p=$(cd "$p" && pwd)
    elif [ -e "$p" ]; then p=$(cd "$(dirname "$p")" && pwd)/$(basename "$p")
    else return 1
    fi
    if [ -d "$p" ]; then
        phoebus_dir=$p
        if [ -x "$p/phoebus.sh" ]; then launcher=("$p/phoebus.sh"); return 0; fi
        jar=$(ls "$p"/product*.jar 2>/dev/null | head -1 || true)
        if [ -n "$jar" ]; then launcher=(java -jar "$jar"); return 0; fi
        return 1
    fi
    phoebus_dir=$(dirname "$p")
    case $p in
        *.jar) [ -f "$p" ] && launcher=(java -jar "$p") && return 0 ;;
        *)     [ -x "$p" ] && launcher=("$p") && return 0 ;;
    esac
    return 1
}
if [ -n "$PHOEBUS" ]; then
    pick "$PHOEBUS" || die "no Phoebus at $PHOEBUS (directory with phoebus.sh or product*.jar, phoebus.sh, or the .jar)"
else
    found=0
    for c in "$(command -v phoebus 2>/dev/null || true)" "$(command -v phoebus.sh 2>/dev/null || true)" \
             "$HOME/phoebus" /opt/phoebus /Applications/phoebus*; do
        [ -n "$c" ] && [ -e "$c" ] && pick "$c" && { found=1; break; }
    done
    [ "$found" = 1 ] || die "Phoebus not found -- give it with -p or PHOEBUS=<directory|phoebus.sh|product.jar>"
fi

# Settings: system.ini (PV naming macros) + Channel Access to the IOC.
# Kept (overwritten on every run), not a temporary file: phoebus.sh starts
# the UI in the background and returns at once, Phoebus reads the file later.
# The name needs the .ini extension (Phoebus reads .xml as XML).
settings=${RFPI_OPI_SETTINGS:-$HOME/.phoebus/rfpi-logic-opi-settings.ini}
mkdir -p "$(dirname "$settings")"
settings=$(cd "$(dirname "$settings")" && pwd)/$(basename "$settings")
{
    cat "$SYSTEM_INI"
    echo "org.phoebus.pv/default=ca"
    echo "org.phoebus.pv.ca/addr_list=$IOC_ADDR"
    echo "org.phoebus.pv.ca/auto_addr_list=false"
} > "$settings"

echo "Displays: $HERE, version $VERSION"
echo "Phoebus: ${launcher[*]}"
echo "IOC (CA addr_list): $IOC_ADDR"
echo "Macros: $(grep -o 'macros=.*' "$SYSTEM_INI" || echo '(none)')"
echo "Display: $DISPLAY_FILE"
echo "System: $SYSTEM_INI"
echo "Settings: $settings"
# phoebus.sh adds "-server 4918": with Phoebus already running, the display
# opens in that instance, which keeps its own settings (IOC address, macros).
if command -v nc >/dev/null 2>&1 && nc -z localhost 4918 2>/dev/null; then
    echo "Note: a Phoebus is already running (port 4918) -- the display opens there with its settings;"
    echo "      close it first for these settings to apply."
fi
# Run from the Phoebus installation directory: its launcher loads the bundled
# <install>/settings.ini by its bare name ("settings.ini"), relative to the
# current directory (seen in 4.7.4: "Unable to locate settings file:
# settings.ini" when started elsewhere). All paths given here are absolute.
cd "$phoebus_dir"
"${launcher[@]}" -settings "$settings" -resource "$DISPLAY_FILE" "$@"
