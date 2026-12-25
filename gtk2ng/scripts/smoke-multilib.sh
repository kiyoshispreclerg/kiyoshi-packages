#!/bin/bash
# Verify that the amd64 and i386 packages together replace the distro's
# multilib GTK2, and that existing 64-bit and 32-bit GTK2 programs still run.
# One job per target, with both architectures' packages: testing each
# architecture alone misses conflicts between them (a package providing the
# stock name on one architecture against the other architecture's stock or
# replacement package). DEBS holds the amd64 (and shared) packages,
# DEBS_I386 the i386 ones. Runs in a container of the target being tested.
#
# With SMOKE_INSTALL_PATHS=1 it instead covers the install paths a user
# actually takes, which installing an explicit list of .deb files does not
# prove: installing the metapackage alone from the published repository
# (recommends on, so the i386 runtime must follow on a multilib system),
# on multilib also installing from stock naming both architectures'
# packages in one apt command (the documented reliable path where the
# metapackage's i386 recommends are skipped, as on Ubuntu 26.04),
# upgrading that install to the packages built in this run, and switching
# flavor (ng -> king). That mode runs as its own job that does not gate
# the release: the published repository lags the build by one revision,
# so a fix to the metapackage can only turn this green after it has been
# released and published. It runs twice per target, once multilib and
# once with SMOKE_ARCH_MODE=amd64-only: most users have no i386 enabled,
# the resolver behaves differently there (no cross-architecture
# conflicts, and the metapackage's i386 recommends must simply not apply),
# and a system that has installed i386 packages can never go back to
# being amd64-only, so that variant needs its own container.
set -uo pipefail
export DEBIAN_FRONTEND=noninteractive

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEBS="$(realpath "${DEBS:-$PWD/debs}")"
FLAVOR="${FLAVOR:-ng}"
REPORT_DIR="$(realpath -m "${REPORT_DIR:-$PWD/gtk2ng-smoke-multilib}")"
WORK="${WORK:-$PWD/gtk2ng-smoke-multilib-work}"
DEBS_I386="$(realpath -m "${DEBS_I386:-$PWD/debs-i386}")"
# amd64-only only makes sense for the install-paths mode; the plain smoke
# test is multilib by definition.
if [ "${SMOKE_INSTALL_PATHS:-0}" = 1 ] && [ "${SMOKE_ARCH_MODE:-multilib}" = amd64-only ]; then
    MULTILIB=0
    ARCHES=(amd64)
else
    MULTILIB=1
    ARCHES=(amd64 i386)
fi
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

run_programs() {
    if [ "$MULTILIB" = 1 ]; then
        run_smoke "$WORK/smoke-i386" "32-bit program $1"
    fi
    run_smoke "$WORK/smoke-amd64" "64-bit program $1"
}

. /etc/os-release
if [ "$MULTILIB" = 1 ]; then
    step "$PRETTY_NAME multilib GTK2 baseline"
    dpkg --add-architecture i386
else
    step "$PRETTY_NAME amd64-only GTK2 baseline"
fi
apt-get update -qq
# Ubuntu 24.04/26.04 and Debian 13 renamed the library for the 64-bit time_t
# transition; Ubuntu 22.04 and Debian 12 keep the old name
if apt-cache show libgtk2.0-0t64:amd64 >/dev/null 2>&1; then
    STOCKLIB=libgtk2.0-0t64
else
    STOCKLIB=libgtk2.0-0
fi
install_baseline() {
    if [ "$MULTILIB" = 1 ]; then
        apt-get install -y -qq --no-install-recommends \
            gcc-multilib pkg-config xvfb xauth libgtk2.0-dev:amd64 libgtk2.0-dev:i386 \
            >"$REPORT_DIR/apt.log" 2>&1
    else
        apt-get install -y -qq --no-install-recommends \
            gcc pkg-config xvfb xauth libgtk2.0-dev:amd64 \
            >"$REPORT_DIR/apt.log" 2>&1
    fi
}
if install_baseline; then
    if [ "$MULTILIB" = 1 ]; then
        ok "amd64 and i386 GTK2 development/runtime libraries installed"
    else
        ok "amd64 GTK2 development/runtime libraries installed"
    fi
elif [ "$MULTILIB" != 1 ]; then
    bad "installing amd64 GTK2 development/runtime libraries"
    tail -n 20 "$REPORT_DIR/apt.log" | tee -a "$R"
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
if [ "$MULTILIB" = 1 ]; then
    read -r -a GTK_FLAGS <<<"$(env -u PKG_CONFIG_LIBDIR pkg-config --cflags --libs gtk+-2.0 gtk+-unix-print-2.0)"
    if gcc -m32 -o "$WORK/smoke-i386" "$HERE/smoke/smoke.c" \
        "${GTK_FLAGS[@]}" >>"$REPORT_DIR/smoke.log" 2>&1; then
        ok "32-bit GTK2 smoke program compiled"
    else
        bad "compiling the 32-bit GTK2 smoke program"
    fi
    check "test binary is ELF32" bash -c \
        "readelf -h '$WORK/smoke-i386' | grep -q 'Class:.*ELF32'"
fi
read -r -a GTK_FLAGS_AMD64 <<<"$(env -u PKG_CONFIG_LIBDIR pkg-config --cflags --libs gtk+-2.0 gtk+-unix-print-2.0)"
if gcc -o "$WORK/smoke-amd64" "$HERE/smoke/smoke.c" \
    "${GTK_FLAGS_AMD64[@]}" >>"$REPORT_DIR/smoke.log" 2>&1; then
    ok "64-bit GTK2 smoke program compiled"
else
    bad "compiling the 64-bit GTK2 smoke program"
fi
if [ "$MULTILIB" = 1 ]; then
    run_smoke "$WORK/smoke-i386" "baseline program with stock GTK2:i386"
fi
run_smoke "$WORK/smoke-amd64" "baseline program with stock GTK2:amd64"

if [ "$MULTILIB" = 1 ]; then
    mapfile -t NG < <(find "$DEBS" "$DEBS_I386" -maxdepth 1 -name '*.deb' \
        ! -name '*dbgsym*' | sort)
else
    mapfile -t NG < <(find "$DEBS" -maxdepth 1 -name '*.deb' \
        ! -name '*dbgsym*' ! -name '*_i386.deb' | sort)
fi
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
if [ "${SMOKE_INSTALL_PATHS:-0}" != 1 ]; then
step "Replace stock GTK2 on both architectures"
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

else
step "Add the published kiyoshi-packages repository"
# Only the main component: that is where the GTK2 packages live, and the
# XLibre channels (stable/beta) must not interfere with the resolver here.
REPO_URL="https://kiyoshispreclerg.github.io/kiyoshi-packages"
if apt-get install -y -qq --no-install-recommends curl \
        >"$REPORT_DIR/repo.log" 2>&1 \
    && install -d -m 0755 /etc/apt/keyrings \
    && curl -fsSL -o /etc/apt/keyrings/kiyoshi-packages.gpg \
        "$REPO_URL/kiyoshi-packages.gpg" \
    && printf 'deb [signed-by=/etc/apt/keyrings/kiyoshi-packages.gpg] %s %s main\n' \
        "$REPO_URL" "$VERSION_CODENAME" \
        > /etc/apt/sources.list.d/kiyoshi-packages.list \
    && apt-get update -qq >>"$REPORT_DIR/repo.log" 2>&1; then
    ok "published repository configured (suite $VERSION_CODENAME, component main)"
else
    bad "configuring the published repository (suite $VERSION_CODENAME)"
    tail -n 20 "$REPORT_DIR/repo.log" | tee -a "$R"
fi

step "Install only the metapackage from the published repository"
# The exact command a user runs, recommends explicitly on (the default a
# user has): on a multilib system the metapackage's i386 recommends are
# what must pull the 32-bit runtime along in the same transaction; on an
# amd64-only system those recommends must simply not apply, without
# enabling i386 or breaking the install.
if apt-get install -y -o APT::Install-Recommends=true "gtk2-$FLAVOR" \
        >"$REPORT_DIR/metapackage.log" 2>&1; then
    ok "apt install gtk2-$FLAVOR alone, from the published repository"
else
    bad "apt install gtk2-$FLAVOR alone, from the published repository"
    tail -n 20 "$REPORT_DIR/metapackage.log" | tee -a "$R"
fi
for a in "${ARCHES[@]}"; do
    check "stock $STOCKLIB:$a was replaced" bash -c \
        "! dpkg-query -W -f='\${Status}' '$STOCKLIB:$a' 2>/dev/null | grep -q 'install ok installed'"
    check "gtk2-$FLAVOR library is installed for $a" dpkg-query -W "libgtk2-$FLAVOR-0:$a"
done
if [ "$MULTILIB" != 1 ]; then
    check "i386 architecture was not enabled" bash -c \
        "! dpkg --print-foreign-architectures | grep -qx i386"
fi
run_programs "after metapackage-only install"
check "dpkg is consistent" dpkg --audit
check "apt has nothing broken" apt-get check

if [ "$MULTILIB" = 1 ]; then
# The metapackage's i386 recommends are weak: where swapping the i386
# library would break an exact-version dependency of the distro's i386
# archive (Ubuntu 26.04, whose i386 gtk+2.0 lags the amd64 one), apt
# skips the recommendation silently and only the amd64 side switches,
# which is what the scenario above reports. Naming both architectures'
# packages in one command is the documented reliable path there: the
# explicit request forces apt to solve the whole transaction or fail
# loudly. Exercise that exact command from stock on both architectures,
# like a multilib user starting out, so it proves the install itself
# and not a leftover of the metapackage scenario. The upgrade scenario
# below then starts from this published install, as before.
step "Restore stock GTK2 on both architectures"
if apt-get install -y "$STOCKLIB:amd64" "$STOCKLIB:i386" \
        >"$REPORT_DIR/restore-stock.log" 2>&1; then
    ok "stock GTK2 restored on both architectures"
else
    bad "restoring stock GTK2 on both architectures"
    tail -n 20 "$REPORT_DIR/restore-stock.log" | tee -a "$R"
fi
for a in amd64 i386; do
    check "stock $STOCKLIB:$a is installed again" bash -c \
        "dpkg-query -W -f='\${Status}' '$STOCKLIB:$a' 2>/dev/null | grep -q 'install ok installed'"
    check "gtk2-$FLAVOR library:$a was removed before the both-architectures install" bash -c \
        "! dpkg-query -W -f='\${Status}' 'libgtk2-$FLAVOR-0:$a' 2>/dev/null | grep -q 'install ok installed'"
done

step "Install gtk2-$FLAVOR naming both architectures in one command"
# Only the Multi-Arch: same runtime packages are named per architecture;
# libgtk2-$FLAVOR-bin is foreign and libgtk2-$FLAVOR-common is shared
# (Architecture: all), and the metapackage pulls those in. This is the
# same package set the metapackage recommends for i386, named explicitly
# for both sides instead of left to the resolver's recommends handling.
BOTH_ARCHES=("gtk2-$FLAVOR"
    "libgtk2-$FLAVOR-0:amd64" "libgtk2-$FLAVOR-0:i386"
    "libgail-$FLAVOR-18:amd64" "libgail-$FLAVOR-18:i386"
    "libgail-$FLAVOR-common:amd64" "libgail-$FLAVOR-common:i386"
    "gtk2-$FLAVOR-engines-pixbuf:amd64" "gtk2-$FLAVOR-engines-pixbuf:i386")
say "- apt-get install -y -o APT::Install-Recommends=true ${BOTH_ARCHES[*]}"
if apt-get install -y -o APT::Install-Recommends=true "${BOTH_ARCHES[@]}" \
        >"$REPORT_DIR/both-arches.log" 2>&1; then
    ok "apt install gtk2-$FLAVOR naming amd64 and i386 packages in one command"
else
    bad "apt install gtk2-$FLAVOR naming amd64 and i386 packages in one command"
    tail -n 20 "$REPORT_DIR/both-arches.log" | tee -a "$R"
fi
for a in amd64 i386; do
    check "stock $STOCKLIB:$a was replaced by the both-architectures install" bash -c \
        "! dpkg-query -W -f='\${Status}' '$STOCKLIB:$a' 2>/dev/null | grep -q 'install ok installed'"
    check "gtk2-$FLAVOR library is installed for $a after both-architectures install" bash -c \
        "dpkg-query -W -f='\${Status}' 'libgtk2-$FLAVOR-0:$a' 2>/dev/null | grep -q 'install ok installed'"
done
run_programs "after both-architectures install"
check "dpkg is consistent after both-architectures install" dpkg --audit
check "apt has nothing broken after both-architectures install" apt-get check
fi

step "Upgrade the published install to the packages built in this run"
PUBLISHED_VER="$(dpkg-query -W -f='${Version}' "libgtk2-$FLAVOR-0:amd64" 2>/dev/null || true)"
BUILT_LIB="$(find "$DEBS" -maxdepth 1 -name "libgtk2-$FLAVOR-0_*_amd64.deb" | sort | head -n 1)"
BUILT_VER=""
[ -n "$BUILT_LIB" ] && BUILT_VER="$(dpkg-deb -f "$BUILT_LIB" Version)"
say "- published libgtk2-$FLAVOR-0: ${PUBLISHED_VER:-not installed}; built in this run: ${BUILT_VER:-not found}"
if [ -z "$BUILT_VER" ] || [ "${#NG[@]}" = 0 ]; then
    bad "no built gtk2-$FLAVOR packages to upgrade to"
elif [ -n "$PUBLISHED_VER" ] \
    && dpkg --compare-versions "$BUILT_VER" lt "$PUBLISHED_VER"; then
    # Rebuilding an older revision than the published one is a legitimate
    # run; it just cannot prove the upgrade path, and downgrading the
    # published install would prove nothing either.
    say "- note: built version is older than the published one, upgrade not exercised"
elif apt-get install -y --no-install-recommends "${NG[@]}" \
        >"$REPORT_DIR/upgrade.log" 2>&1; then
    INSTALLED_VER="$(dpkg-query -W -f='${Version}' "libgtk2-$FLAVOR-0:amd64" 2>/dev/null || true)"
    if [ "$INSTALLED_VER" != "$BUILT_VER" ]; then
        bad "after upgrade libgtk2-$FLAVOR-0 is $INSTALLED_VER, expected $BUILT_VER"
    elif [ -n "$PUBLISHED_VER" ] \
        && dpkg --compare-versions "$BUILT_VER" gt "$PUBLISHED_VER"; then
        ok "upgraded libgtk2-$FLAVOR-0 $PUBLISHED_VER -> $BUILT_VER"
    else
        # Same revision rebuilt: the explicit .deb install replaces the
        # published packages, but apt sees no version increase, so this
        # does not prove a revision upgrade reaches existing installs.
        say "- note: built version equals the published one (same revision rebuilt), so no version upgrade was exercised"
        ok "built packages installed over the published ones at the same version"
    fi
    for a in "${ARCHES[@]}"; do
        check "gtk2-$FLAVOR library is installed for $a after upgrade" \
            dpkg-query -W "libgtk2-$FLAVOR-0:$a"
    done
    run_programs "after upgrade"
    check "dpkg is consistent after upgrade" dpkg --audit
else
    bad "upgrading to the built gtk2-$FLAVOR packages"
    tail -n 20 "$REPORT_DIR/upgrade.log" | tee -a "$R"
fi

# Switching flavor on a multilib system must name both architectures in
# one transaction: naming only the metapackage lets apt swap the amd64
# side, drop the other architecture's flavor packages and bring the stock
# i386 library back, which then conflicts across architectures. On an
# amd64-only system the user names only the metapackage, and that exact
# command is what must work there.
transition_to() {
    local prev="$1" other="$2" a
    local -a want=("gtk2-$other")
    if [ "$MULTILIB" = 1 ]; then
        step "Transition gtk2-$prev -> gtk2-$other naming both architectures"
        want+=("libgtk2-$other-0:i386" "libgail-$other-18:i386"
               "libgail-$other-common:i386" "gtk2-$other-engines-pixbuf:i386")
    else
        step "Transition gtk2-$prev -> gtk2-$other naming only the metapackage"
    fi
    if apt-get install -y -o APT::Install-Recommends=true "${want[@]}" \
            >"$REPORT_DIR/transition-$other.log" 2>&1; then
        ok "apt switched gtk2-$prev -> gtk2-$other in one transaction"
    else
        bad "apt could not switch gtk2-$prev -> gtk2-$other"
        tail -n 20 "$REPORT_DIR/transition-$other.log" | tee -a "$R"
    fi
    for a in "${ARCHES[@]}"; do
        check "gtk2-$other library is installed for $a" dpkg-query -W "libgtk2-$other-0:$a"
        check "gtk2-$prev library:$a was removed" bash -c \
            "! dpkg-query -W -f='\${Status}' libgtk2-$prev-0:$a 2>/dev/null | grep -q 'install ok installed'"
    done
    if [ "$MULTILIB" != 1 ]; then
        check "i386 architecture was not enabled by the transition" bash -c \
            "! dpkg --print-foreign-architectures | grep -qx i386"
    fi
    run_programs "after gtk2-$prev -> gtk2-$other"
    check "dpkg is consistent after transition" dpkg --audit
    check "apt has nothing broken after transition" apt-get check
}
# Always exercise ng -> king, whichever flavor this run built: a king run
# first switches back to the published ng, then to the published king.
if [ "$FLAVOR" = king ]; then
    transition_to king ng
    transition_to ng king
else
    transition_to ng king
fi
fi

step "Result"
if [ "$FAILS" = 0 ]; then say "all checks passed"; else say "**$FAILS check(s) failed**"; fi
exit "$(( FAILS > 0 ))"
