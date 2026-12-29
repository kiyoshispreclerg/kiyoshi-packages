#!/bin/bash
# test-install.sh DEBDIR
# In a clean container of the target (no build tools): install the XLibre
# packages from DEBDIR as a flat repository, check they work, switch to
# xserver-xis-core and back, and purge.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
debs="$(cd "${1:?usage: test-install.sh DEBDIR}" && pwd)"
fail() { echo "FAIL: $*" >&2; exit 1; }
# installed PKG: really installed (a removed package with config files left is not)
installed() { [ "$(dpkg-query -W -f='${db:Status-Status}' "$1" 2>/dev/null)" = installed ]; }
step() { printf '\n==== %s\n' "$*"; }

apt-get update -qq
apt-get install -y --no-install-recommends dpkg-dev ca-certificates curl jq >/dev/null

# A build from commits has only the cores: take the other packages of this
# channel and target from the published pool Release (never a package that was
# just built, whatever its version).
if [ "${FILL_FROM_POOL:-}" = true ]; then
    step "fill in the packages that were not rebuilt from the pool Release"
    . /etc/os-release
    tag="${ID}${VERSION_ID}_"    # asset names: ...<ver>.ubuntu24.04_amd64.deb (GitHub turns the ~ into a dot)
    # the artifact has one subdirectory per component (beta/, main/), so look in all of them
    built="$(find "$debs" -name '*.deb' -exec dpkg-deb -f {} Package \; | sort -u)"
    curl -fsSL ${GH_TOKEN:+-H "Authorization: Bearer $GH_TOKEN"} \
        "https://api.github.com/repos/${GITHUB_REPOSITORY:?}/releases/tags/pool" |
        jq -r '.assets[] | select(.name | endswith(".deb")) | "\(.name) \(.browser_download_url)"' |
    while read -r name url; do
        case "$name" in
            "${POOL_CHANNEL:?}--"*) ;;
            *--*) continue ;;   # the other channel
        esac
        case "$name" in *".$tag"*) ;; *) continue ;; esac
        tmp="$(mktemp)"; curl -fsSL -o "$tmp" "$url"
        grep -qxF "$(dpkg-deb -f "$tmp" Package)" <<<"$built" && { rm -f "$tmp"; continue; }
        mv "$tmp" "$debs/${name#*--}"
    done
fi
(cd "$debs" && dpkg-scanpackages --multiversion . > Packages 2>/dev/null)
echo "deb [trusted=yes] file:$debs ./" > /etc/apt/sources.list.d/kiyoshi-local.list
apt-get update -qq

step "install XLibre (xserver-xlibre-core + libinput + dummy + xvfb)"
apt-get install -y --no-install-recommends \
    xserver-xlibre-core xserver-xlibre-input-libinput xserver-xlibre-video-dummy \
    xserver-xlibre-xvfb x11-utils xauth
apt-get check >/dev/null || fail "apt-get check after install"
if dpkg --audit | grep .; then fail "dpkg --audit"; fi
Xorg -version 2>&1 | sed -n '1,3p'
test -x /usr/bin/Xorg || fail "no /usr/bin/Xorg"
if ldd /usr/bin/Xorg | grep 'not found'; then fail "Xorg has unresolved libraries"; fi
xvfb-run -a -s "-screen 0 1280x1024x24" xdpyinfo >/dev/null || fail "Xvfb/xdpyinfo"

# A real Xorg with the dummy driver; it needs no GPU. A failure here is a
# warning until it has proven stable in CI.
dummy_check() {
    cat > /tmp/dummy.conf <<'CONF'
Section "ServerFlags"
    Option "AutoAddDevices" "false"
    Option "AutoEnableDevices" "false"
EndSection
Section "Device"
    Identifier "d"
    Driver "dummy"
EndSection
Section "Screen"
    Identifier "s"
    Device "d"
EndSection
CONF
    Xorg :97 -config /tmp/dummy.conf -logfile /tmp/xorg.log -noreset -novtswitch -sharevts &
    local pid=$! ok=1
    for _ in $(seq 20); do
        DISPLAY=:97 xdpyinfo >/dev/null 2>&1 && { ok=0; break; }; sleep 0.5
    done
    kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true
    [ $ok -eq 0 ] || { tail -30 /tmp/xorg.log; echo "::warning::Xorg + dummy driver did not come up ($1)"; }
}
dummy_check xserver-xlibre-core

if [ -n "$(find "$debs" -name 'xserver-xis-core_*.deb' -print -quit)" ]; then
step "switch to xserver-xis-core"
apt-get install -y --no-install-recommends xserver-xis-core
if installed xserver-xlibre-core; then fail "xserver-xlibre-core still installed next to xserver-xis-core"; fi
installed xserver-xlibre-input-libinput || fail "driver removed by the switch"
apt-get check >/dev/null || fail "apt-get check after switch"
Xorg -version 2>&1 | sed -n '1,3p'
dummy_check xserver-xis-core

if [ -f /etc/X11/namespace.conf ]; then
step "namespace config in core: X-NAMESPACE active through the wrapper"
# A launcher cookie, like a display manager or xinit would hand over:
# the wrapper must declare it as the root token and switch the
# extension on.  xdpyinfo presenting that cookie must see it.
rm -f /tmp/ns-auth
xauth -f /tmp/ns-auth add :96 MIT-MAGIC-COOKIE-1 0123456789abcdef0123456789abcdef
Xorg :96 -config /tmp/dummy.conf -auth /tmp/ns-auth -logfile /tmp/xorg-ns.log -noreset -novtswitch -sharevts &
pid=$!
ok=1
# Older targets can take over 10s to accept clients here (dbus timeout
# during startup), so give the namespace check a longer window.
for _ in $(seq 60); do
    # No grep -q: it exits on the match, xdpyinfo dies of SIGPIPE
    # writing the rest, and pipefail turns the check into a failure.
    if DISPLAY=:96 XAUTHORITY=/tmp/ns-auth xdpyinfo 2>/dev/null | grep 'X-NAMESPACE' >/dev/null; then ok=0; break; fi
    sleep 0.5
done
if [ $ok -ne 0 ]; then
    # Diagnose while the server is still up: did xdpyinfo fail to
    # connect/authenticate, or connect without seeing the extension?
    echo "--- xdpyinfo with the launcher cookie:"
    DISPLAY=:96 XAUTHORITY=/tmp/ns-auth xdpyinfo 2>&1 | head -40 || true
    echo "--- xdpyinfo without auth:"
    DISPLAY=:96 XAUTHORITY=/dev/null xdpyinfo 2>&1 | head -40 || true
    echo "--- xauth list (hostname: $(hostname)):"
    xauth -f /tmp/ns-auth list || true
fi
kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true
[ $ok -eq 0 ] || { tail -30 /tmp/xorg-ns.log; fail "X-NAMESPACE not active with namespace.conf present"; }
echo "X-NAMESPACE active"
fi

step "switch back to xserver-xlibre-core"
apt-get install -y --no-install-recommends xserver-xlibre-core
if installed xserver-xis-core; then fail "xserver-xis-core still installed"; fi
apt-get check >/dev/null || fail "apt-get check after switching back"

fi

step "purge"
apt-get purge -y 'xserver-xlibre*' 'xlibre*' >/dev/null
apt-get autoremove -y >/dev/null
if dpkg --audit | grep .; then fail "dpkg --audit after purge"; fi
echo "OK"
