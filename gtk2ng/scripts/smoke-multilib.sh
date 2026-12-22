#!/bin/bash
# Verify that the amd64 and i386 packages together replace the distro's
# multilib GTK2, and that existing 64-bit and 32-bit GTK2 programs still run.
# One job per target, with both architectures' packages: testing each
# architecture alone misses conflicts between them (a package providing the
# stock name on one architecture against the other architecture's stock or
# replacement package). DEBS holds the amd64 (and shared) packages,
# DEBS_I386 the i386 ones. Runs in a container of the target being tested.
set -uo pipefail
export DEBIAN_FRONTEND=noninteractive

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEBS="$(realpath "${DEBS:-$PWD/debs}")"
FLAVOR="${FLAVOR:-ng}"
REPORT_DIR="$(realpath -m "${REPORT_DIR:-$PWD/gtk2ng-smoke-multilib}")"
WORK="${WORK:-$PWD/gtk2ng-smoke-multilib-work}"
DEBS_I386="$(realpath "${DEBS_I386:-$PWD/debs-i386}")"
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
        gcc-multilib pkg-config xvfb xauth libgtk2.0-dev:amd64 libgtk2.0-dev:i386 \
        >"$REPORT_DIR/apt.log" 2>&1
}
if install_baseline; then
    ok "amd64 and i386 GTK2 development/runtime libraries installed"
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
        ok "amd64 and i386 GTK2 development/runtime libraries installed (after dummies)"
    else
        bad "installing amd64 and i386 GTK2 development/runtime libraries"
        tail -n 20 "$REPORT_DIR/apt.log" | tee -a "$R"
    fi
fi
read -r -a GTK_FLAGS <<<"$(env -u PKG_CONFIG_LIBDIR pkg-config --cflags --libs gtk+-2.0 gtk+-unix-print-2.0)"
if gcc -m32 -o "$WORK/smoke-i386" "$HERE/smoke/smoke.c" \
    "${GTK_FLAGS[@]}" >>"$REPORT_DIR/smoke.log" 2>&1; then
    ok "32-bit GTK2 smoke program compiled"
else
    bad "compiling the 32-bit GTK2 smoke program"
fi
check "test binary is ELF32" bash -c \
    "readelf -h '$WORK/smoke-i386' | grep -q 'Class:.*ELF32'"
read -r -a GTK_FLAGS_AMD64 <<<"$(env -u PKG_CONFIG_LIBDIR pkg-config --cflags --libs gtk+-2.0 gtk+-unix-print-2.0)"
if gcc -o "$WORK/smoke-amd64" "$HERE/smoke/smoke.c" \
    "${GTK_FLAGS_AMD64[@]}" >>"$REPORT_DIR/smoke.log" 2>&1; then
    ok "64-bit GTK2 smoke program compiled"
else
    bad "compiling the 64-bit GTK2 smoke program"
fi
run_smoke "$WORK/smoke-i386" "baseline program with stock GTK2:i386"
run_smoke "$WORK/smoke-amd64" "baseline program with stock GTK2:amd64"

step "Replace stock GTK2 on both architectures"
mapfile -t NG < <(find "$DEBS" "$DEBS_I386" -maxdepth 1 -name '*.deb' \
    ! -name '*dbgsym*' | sort)
# Only Multi-Arch: same packages can sit on both architectures at once.
# The others exist for one architecture only (libgtk2-$FLAVOR-bin is
# foreign, gtk2-$FLAVOR-examples has no Multi-Arch at all), the native one
# serves both, and asking apt for the i386 one too makes the two conflict
# with each other.
NG_KEEP=()
for deb in "${NG[@]}"; do
    if [ "$(dpkg-deb -f "$deb" Architecture)" = i386 ] \
        && [ "$(dpkg-deb -f "$deb" Multi-Arch)" != same ]; then
        say "- skipping $(basename "$deb"): not Multi-Arch same, native one serves both"
        continue
    fi
    NG_KEEP+=("$deb")
done
NG=("${NG_KEEP[@]}")
if [ "${#NG[@]}" = 0 ]; then
    bad "no gtk2-$FLAVOR packages in $DEBS and $DEBS_I386"
elif apt-get install -y --no-install-recommends "${NG[@]}" >"$REPORT_DIR/install.log" 2>&1; then
    ok "apt installed ${#NG[@]} amd64/i386/shared packages"
else
    bad "apt could not install the gtk2-$FLAVOR packages"
    tail -n 20 "$REPORT_DIR/install.log" | tee -a "$R"
fi
for a in amd64 i386; do
    check "stock $STOCKLIB:$a was replaced" bash -c \
        "! dpkg-query -W -f='\${Status}' '$STOCKLIB:$a' 2>/dev/null | grep -q 'install ok installed'"
    check "gtk2-$FLAVOR library is installed for $a" dpkg-query -W "libgtk2-$FLAVOR-0:$a"
done
LIBFILE="$(readlink -f "$(ldd "$WORK/smoke-i386" | awk '/libgtk-x11-2.0/{print $3}')")"
say "32-bit test program loads: \`$LIBFILE\`"
check "loaded GTK2 library belongs to gtk2-$FLAVOR:i386" \
    bash -c "dpkg -S '$LIBFILE' | grep -q '^libgtk2-$FLAVOR-0:i386:'"
run_smoke "$WORK/smoke-i386" "same 32-bit program with gtk2-$FLAVOR:i386"
run_smoke "$WORK/smoke-amd64" "same 64-bit program with gtk2-$FLAVOR:amd64"
check "dpkg is consistent" dpkg --audit
check "apt has nothing broken" apt-get check

step "Restore the distro's GTK2 on both architectures"
if apt-get install -y "$STOCKLIB:amd64" "$STOCKLIB:i386" >"$REPORT_DIR/revert.log" 2>&1; then
    ok "stock GTK2 restored on both architectures"
else
    bad "restoring stock GTK2"
    tail -n 20 "$REPORT_DIR/revert.log" | tee -a "$R"
fi
for a in amd64 i386; do
    check "gtk2-$FLAVOR library:$a was removed" bash -c \
        "! dpkg-query -W -f='\${Status}' libgtk2-$FLAVOR-0:$a 2>/dev/null | grep -q 'install ok installed'"
done
run_smoke "$WORK/smoke-i386" "same 32-bit program after restoring stock GTK2"
run_smoke "$WORK/smoke-amd64" "same 64-bit program after restoring stock GTK2"
check "dpkg is consistent after restore" dpkg --audit

step "Result"
if [ "$FAILS" = 0 ]; then say "all checks passed"; else say "**$FAILS check(s) failed**"; fi
exit "$(( FAILS > 0 ))"
