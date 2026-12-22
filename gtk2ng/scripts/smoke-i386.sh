#!/bin/bash
# Verify that the i386 packages replace the distro's multilib GTK2 without
# disturbing its amd64 GTK2, and that an existing 32-bit GTK2 program still runs.
# Runs in a container of the target being tested, whichever it is.
set -uo pipefail
export DEBIAN_FRONTEND=noninteractive

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEBS="$(realpath "${DEBS:-$PWD/debs}")"
FLAVOR="${FLAVOR:-ng}"
REPORT_DIR="$(realpath -m "${REPORT_DIR:-$PWD/gtk2ng-smoke-i386}")"
WORK="${WORK:-$PWD/gtk2ng-smoke-i386-work}"
PKG_CONFIG_LIBDIR="/usr/lib/i386-linux-gnu/pkgconfig:/usr/lib/pkgconfig:/usr/share/pkgconfig"
export PKG_CONFIG_LIBDIR
mkdir -p "$REPORT_DIR" "$WORK"
R="$REPORT_DIR/summary.md"
: > "$R"
FAILS=0

say()  { printf '%s\n' "$*" | tee -a "$R"; }
step() { printf '\n==== %s\n' "$*"; say ""; say "## $*"; }
ok()   { say "- ok: $*"; }
bad()  { say "- **FAILED**: $*"; FAILS=$((FAILS + 1)); }
check() { local d="$1"; shift; if "$@" >>"$REPORT_DIR/smoke.log" 2>&1; then ok "$d"; else bad "$d"; fi; }
run_smoke() {
    local out rc
    out="$(G_DEBUG=fatal-criticals timeout 60 xvfb-run -a "$1" 2>&1)"; rc=$?
    printf '%s\n' "--- $2 (rc=$rc)" "$out" >> "$REPORT_DIR/smoke.log"
    if [ "$rc" = 0 ] && grep -q '^SMOKE OK' <<<"$out"; then ok "$2"
    else bad "$2 (exit $rc): $(tail -n 3 <<<"$out" | tr '\n' ' ')"; fi
}

. /etc/os-release
step "$PRETTY_NAME multilib GTK2 baseline"
dpkg --add-architecture i386
apt-get update -qq
# Ubuntu 24.04/26.04 and Debian 13 renamed the library for the 64-bit time_t
# transition; Ubuntu 22.04 and Debian 12 keep the old name
if apt-cache show libgtk2.0-0t64:amd64 >/dev/null 2>&1; then
    STOCKLIB=libgtk2.0-0t64
else
    STOCKLIB=libgtk2.0-0
fi
install_baseline() {
    apt-get install -y -qq --no-install-recommends \
        gcc-multilib pkg-config xvfb xauth "$STOCKLIB:amd64" libgtk2.0-dev:i386 \
        >"$REPORT_DIR/apt.log" 2>&1
}
if install_baseline; then
    ok "amd64 GTK2 and i386 development/runtime libraries installed"
else
    # Ubuntu 24.04 cannot install libglib2.0-dev:i386 (pulled in by
    # libgtk2.0-dev:i386): it depends on libglib2.0-dev-bin:i386 and
    # libglib2.0-dev-bin-linux:i386 at its exact version, dev-bin is
    # Multi-Arch: foreign (so the i386 build cannot sit next to the native
    # one) and -linux is only virtual, provided by dev-bin. Same fix as
    # explore.sh: empty Architecture: all dummies of both tool packages at
    # the right version, native tool files restored over them, then retry.
    GLIB_DEV_VER="$(apt-cache show libglib2.0-dev:i386 2>/dev/null | awk '/^Version:/{print $2; exit}')"
    if [ -n "$GLIB_DEV_VER" ]; then
        for tool in libglib2.0-dev-bin libglib2.0-dev-bin-linux; do
            ( cd "$WORK" && apt-get download -qq "$tool" >/dev/null 2>&1 )
            for darch in "$(dpkg --print-architecture)" i386; do
                dummy="$WORK/dummy-$tool-$darch"
                mkdir -p "$dummy/DEBIAN"
                chmod 755 "$dummy/DEBIAN"
                printf 'Package: %s\nVersion: %s\nArchitecture: %s\nMulti-Arch: same\nMaintainer: kiyoshi-packages\nDescription: dummy so libglib2.0-dev can install; tools run natively\n' \
                    "$tool" "$GLIB_DEV_VER" "$darch" > "$dummy/DEBIAN/control"
                dpkg-deb --root-owner-group -b "$dummy" "$WORK/$tool-dummy-$darch.deb" >>"$REPORT_DIR/dummy.log" 2>&1
                dpkg -i "$WORK/$tool-dummy-$darch.deb" >>"$REPORT_DIR/dummy.log" 2>&1
            done
            dpkg-query -W -f='${Package}:${Architecture} ${Version} ${Status}\n' "$tool" >>"$REPORT_DIR/dummy.log" 2>&1
            for deb in "$WORK"/"$tool"_*.deb; do
                [ -e "$deb" ] && dpkg-deb -x "$deb" /
            done
            say "- dummy $tool $GLIB_DEV_VER installed for both architectures (native tools restored)"
        done
    fi
    if install_baseline; then
        ok "amd64 GTK2 and i386 development/runtime libraries installed (after dummies)"
    else
        bad "installing amd64 GTK2 and i386 development/runtime libraries"
        tail -n 20 "$REPORT_DIR/apt.log" | tee -a "$R"
    fi
fi
read -r -a GTK_FLAGS <<<"$(pkg-config --cflags --libs gtk+-2.0 gtk+-unix-print-2.0)"
if gcc -m32 -o "$WORK/smoke-i386" "$HERE/smoke/smoke.c" \
    "${GTK_FLAGS[@]}" >>"$REPORT_DIR/smoke.log" 2>&1; then
    ok "32-bit GTK2 smoke program compiled"
else
    bad "compiling the 32-bit GTK2 smoke program"
fi
check "test binary is ELF32" bash -c \
    "readelf -h '$WORK/smoke-i386' | grep -q 'Class:.*ELF32'"
run_smoke "$WORK/smoke-i386" "baseline program with stock GTK2:i386"

step "Replace stock GTK2:i386"
# Ask for the amd64 stock library in the same transaction: without it apt
# happily removes it when the shared common package is replaced, even though
# the new common provides the stock name at the stock version. A multilib
# user installing only the i386 packages must keep their amd64 GTK2.
mapfile -t NG < <(find "$DEBS" -maxdepth 1 \( -name '*_i386.deb' -o -name '*_all.deb' \) \
    ! -name "gtk2-${FLAVOR}_*_all.deb" ! -name '*dbgsym*' | sort)
if [ "${#NG[@]}" = 0 ]; then
    bad "no gtk2-$FLAVOR i386 packages in $DEBS"
elif apt-get install -y --no-install-recommends "${NG[@]}" "$STOCKLIB:amd64" >"$REPORT_DIR/install.log" 2>&1; then
    ok "apt installed ${#NG[@]} i386/shared packages"
else
    bad "apt could not install the gtk2-$FLAVOR i386 packages"
    tail -n 20 "$REPORT_DIR/install.log" | tee -a "$R"
fi
check "stock $STOCKLIB:i386 was replaced" bash -c \
    "! dpkg-query -W -f='\${Status}' '$STOCKLIB:i386' 2>/dev/null | grep -q 'install ok installed'"
check "stock $STOCKLIB:amd64 remains installed" bash -c \
    "dpkg-query -W -f='\${Status}' '$STOCKLIB:amd64' 2>/dev/null | grep -q 'install ok installed'"
check "gtk2-$FLAVOR library is installed for i386" dpkg-query -W "libgtk2-$FLAVOR-0:i386"
LIBFILE="$(readlink -f "$(ldd "$WORK/smoke-i386" | awk '/libgtk-x11-2.0/{print $3}')")"
say "32-bit test program loads: \`$LIBFILE\`"
check "loaded GTK2 library belongs to gtk2-$FLAVOR:i386" \
    bash -c "dpkg -S '$LIBFILE' | grep -q '^libgtk2-$FLAVOR-0:i386:'"
run_smoke "$WORK/smoke-i386" "same 32-bit program with gtk2-$FLAVOR:i386"
check "dpkg is consistent" dpkg --audit
check "apt has nothing broken" apt-get check

step "Restore the distro's GTK2:i386"
if apt-get install -y "$STOCKLIB:i386" >"$REPORT_DIR/revert.log" 2>&1; then
    ok "stock GTK2:i386 restored"
else
    bad "restoring stock GTK2:i386"
    tail -n 20 "$REPORT_DIR/revert.log" | tee -a "$R"
fi
check "gtk2-$FLAVOR library:i386 was removed" bash -c \
    "! dpkg-query -W -f='\${Status}' libgtk2-$FLAVOR-0:i386 2>/dev/null | grep -q 'install ok installed'"
run_smoke "$WORK/smoke-i386" "same 32-bit program after restoring stock GTK2"
check "dpkg is consistent after restore" dpkg --audit

step "Result"
if [ "$FAILS" = 0 ]; then say "all checks passed"; else say "**$FAILS check(s) failed**"; fi
exit "$(( FAILS > 0 ))"
