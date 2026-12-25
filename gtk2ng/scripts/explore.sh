#!/bin/bash
# Exploration run for the gtk2-ng line: on ONE target (the container it runs in)
# it finds out how the distro's own GTK2 is packaged and how far gtk2-ng gets
# with that packaging. Nothing here is meant to be published; it writes a
# report (REPORT_DIR) and keeps going after a failed step, so one run shows
# everything that has to be handled for the target.
#
#   GTK2NG_URL  git URL of gtk2-ng        (default: Kiyoshi's fork, whose master mirrors Devuan's)
#   GTK2NG_REF  branch, tag or commit      (default: master for ng, x-density for king)
#   FLAVOR      ng (the mirror of Devuan's gtk2-ng) or king (the fork's own changes); names the packages
#   NG_REV      revision of the same source (1, 2, ...; gives ...-1ng1, ...-1ng2)
#   BUILD_ARCH  package architecture (default: native; i386 cross-builds for multilib)
#   REPORT_DIR  where the report goes      (default: ./gtk2ng-report)
set -uo pipefail
export DEBIAN_FRONTEND=noninteractive

GTK2NG_URL="${GTK2NG_URL:-https://github.com/kiyoshispreclerg/gtk2-ng.git}"
FLAVOR="${FLAVOR:-ng}"
# The flavor is only the package naming; the source is the ref. Default the
# ref from the flavor so king cannot silently build the ng source (master)
# under king package names, or the other way round.
if [ -z "${GTK2NG_REF:-}" ]; then
    case "$FLAVOR" in
        king) GTK2NG_REF=x-density ;;
        *)    GTK2NG_REF=master ;;
    esac
fi
NG_REV="${NG_REV:-1}"
BUILD_ARCH="${BUILD_ARCH:-$(dpkg --print-architecture)}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPORT_DIR="$(realpath -m "${REPORT_DIR:-$PWD/gtk2ng-report}")"
WORK="${WORK:-$PWD/gtk2ng-work}"
. /etc/os-release
TARGET="${ID}${VERSION_ID}"
mkdir -p "$REPORT_DIR" "$WORK"
R="$REPORT_DIR/summary.md"
# Exit code: the run goes on after a failed step so the report is complete, but it ends
# non-zero if a patch did not apply, the build or the packaging failed: a green job must
# mean that every package was built from the whole set of patches
RC=0
: > "$R"

say()  { printf '%s\n' "$*" | tee -a "$R"; }
step() { printf '\n==== %s\n' "$*"; say ""; say "## $*"; }
code() { say '```'; cat >> "$R"; say '```'; }   # stdin into a code block of the report

step "Target: $TARGET ($PRETTY_NAME)"
say "gtk2-ng: $GTK2NG_URL @ $GTK2NG_REF (flavor: $FLAVOR)"
say "package architecture: \`$BUILD_ARCH\`"

step "Tools and deb-src"
if [ "$BUILD_ARCH" != "$(dpkg --print-architecture)" ]; then
    dpkg --add-architecture "$BUILD_ARCH"
fi
for f in /etc/apt/sources.list.d/*.sources; do
    [ -e "$f" ] && sed -i 's/^Types: deb$/Types: deb deb-src/' "$f"
done
if [ -f /etc/apt/sources.list ]; then
    sed -n 's/^deb /deb-src /p' /etc/apt/sources.list > "$WORK/deb-src.list"
    cat "$WORK/deb-src.list" >> /etc/apt/sources.list
fi
apt-get update -qq
if apt-get install -y -qq --no-install-recommends \
    build-essential dpkg-dev devscripts fakeroot git ca-certificates patch \
    autoconf automake libtool pkg-config gettext debhelper dh-autoreconf python3 >/dev/null
then say "ok"; else say "FAILED installing tools"; fi
if [ "$BUILD_ARCH" != "$(dpkg --print-architecture)" ]; then
    if apt-get install -y -qq --no-install-recommends "crossbuild-essential-$BUILD_ARCH" >/dev/null
    then say "cross compiler for $BUILD_ARCH: ok"; else say "FAILED installing cross compiler for $BUILD_ARCH"; fi
fi

step "Stock gtk+2.0 source package"
cd "$WORK" || exit 1
if apt-get source --download-only -qq gtk+2.0 >/dev/null 2>&1; then
    dpkg-source -x ./gtk+2.0_*.dsc stock >/dev/null 2>&1
    STOCK_VER="$(dpkg-parsechangelog -l stock/debian/changelog -S Version)"
    say "version: \`$STOCK_VER\`  (source format: $(cat stock/debian/source/format))"
    say ""; say "Binary packages (name, and what each Provides/Replaces/Conflicts/Breaks):"
    ( cd stock/debian && grep -E '^(Package|Provides|Replaces|Conflicts|Breaks|Architecture):' control ) | code
    say "Upstream patches (series):"
    code < stock/debian/patches/series
    say "debian/rules (configure flags):"
    grep -nE 'configure|--(enable|disable|with|without)-|dh_' stock/debian/rules | code
else
    say "FAILED: no gtk+2.0 source in this suite (apt-get source)"; RC=1
    STOCK_VER=""
fi

step "Stock binaries (to compare against)"
mkdir -p stock-bin && cd stock-bin || exit 1
while read -r p; do
    if apt-get download -qq "$p:$BUILD_ARCH" 2>/dev/null; then echo "downloaded $p:$BUILD_ARCH" >> "$R"; fi
done < <(grep -E '^Package:' ../stock/debian/control 2>/dev/null | awk '{print $2}')
cd "$WORK" || exit 1
find stock-bin -name '*.deb' -printf '%f\n' | sort | code

step "gtk2-ng source"
if git clone -q "$GTK2NG_URL" ng && git -C ng checkout -q "$GTK2NG_REF"; then
    say "commit: \`$(git -C ng rev-parse --short HEAD)\`, tracked configure: $(git -C ng ls-files configure | wc -l)"
else
    say "FAILED to clone/checkout gtk2-ng"; exit 1
fi

step "Do the distro's patches apply to gtk2-ng?"
# gtk2ng/patches/skip.txt: patches left out, with the reason; gtk2ng/patches/replace/<name>:
# the same patch refreshed for gtk2-ng, applied instead of the distro's
PATCHES="$HERE/patches"
mkdir -p good
: > good/series
if [ -n "$STOCK_VER" ]; then
    while read -r p _; do
        case "$p" in ''|'#'*) continue ;; esac
        base="$(basename "$p")"
        skip="$(grep -F "$base |" "$PATCHES/skip.txt" | head -1 | sed 's/^[^|]*| *//')"
        if [ -n "$skip" ]; then say "- skipped: $p ($skip)"; continue; fi
        src="stock/debian/patches/$p"
        origin="distro's"
        if [ -f "$PATCHES/replace/$base" ]; then src="$PATCHES/replace/$base"; origin="refreshed"; fi
        # applied for real, in series order, so each one is tried on top of the previous ones
        if patch -d ng -p1 -N -s --dry-run < "$src" >/dev/null 2>&1; then
            patch -d ng -p1 -N -s < "$src" >/dev/null
            say "- applies ($origin): $p"; echo "$p" >> good/series
        elif patch -d ng -p1 -R -s --dry-run < "$src" >/dev/null 2>&1; then
            say "- already in gtk2-ng: $p"
        else
            say "- FAILS ($origin): $p"; RC=1
        fi
    done < stock/debian/patches/series
fi

step "Build dependencies"
if apt-get build-dep -y gtk+2.0 >"$REPORT_DIR/build-dep.log" 2>&1; then
    say "native build tools and dependencies: ok"
else
    say "FAILED: apt-get build-dep gtk+2.0"
    tail -n 30 "$REPORT_DIR/build-dep.log" | code
    RC=1
fi
# gtk2-ng needs fribidi; list what its configure asks for beyond the stock list
say "gtk2-ng configure.ac requirements:"
grep -nE 'PKG_CHECK_MODULES|_required_version=|AM_PATH|--with-|--enable-' ng/configure.ac | grep -ciE 'fribidi' | sed 's/^/fribidi mentions: /' | code
if apt-get install -y -qq "libfribidi-dev:$BUILD_ARCH" >/dev/null 2>&1; then say "libfribidi-dev:$BUILD_ARCH: ok"; else say "FAILED: libfribidi-dev:$BUILD_ARCH"; fi
if [ "$BUILD_ARCH" != "$(dpkg --print-architecture)" ]; then
    if apt-get install -y -qq --no-install-recommends libgtk2.0-bin >/dev/null 2>&1 \
        && command -v gtk-update-icon-cache >/dev/null; then
        say "native gtk-update-icon-cache: ok"
    else
        say "FAILED: installing native gtk-update-icon-cache"
        RC=1
    fi
fi

if [ "$BUILD_ARCH" != "$(dpkg --print-architecture)" ]; then
    # Keep build tools (such as Python) native; only the -dev dependencies need the
    # target architecture, since apt-get build-dep -a incorrectly requests python3:i386.
    mapfile -t TARGET_DEV_DEPS < <(python3 - "$WORK/stock/debian/control" "$BUILD_ARCH" <<'PY'
import re
import subprocess
import sys

control, arch = sys.argv[1:]
source = next(p for p in open(control).read().split("\n\n") if p.startswith("Source:"))
fields = {}
current = None
for line in source.splitlines():
    if line[:1] in (" ", "\t") and current:
        fields[current] += " " + line.strip()
    else:
        current, _, value = line.partition(":")
        fields[current] = value.strip()

packages = set()
native_tool_deps = {"libgirepository1.0-dev"}
for field in ("Build-Depends", "Build-Depends-Arch"):
    value = fields.get(field, "")
    parts, depth, start = [], 0, 0
    for i, char in enumerate(value):
        if char == "(":
            depth += 1
        elif char == ")":
            depth -= 1
        elif char == "," and depth == 0:
            parts.append(value[start:i])
            start = i + 1
    parts.append(value[start:])
    for part in parts:
        for alternative in part.split("|"):
            alternative = re.sub(r"\[[^]]+\]|<[^>]+>", "", alternative)
            match = re.match(r"\s*([a-z0-9][a-z0-9+.-]*)", alternative)
            if match and match.group(1).endswith("-dev") and match.group(1) not in native_tool_deps:
                name = match.group(1)
                metadata = subprocess.run(
                    ["apt-cache", "show", f"{name}:{arch}"],
                    capture_output=True, text=True, check=False
                ).stdout
                if any(
                    paragraph.startswith(f"Package: {name}\n")
                    and f"\nArchitecture: {arch}\n" in f"\n{paragraph}\n"
                    for paragraph in metadata.split("\n\n")
                ):
                    packages.add(f"{name}:{arch}")
print("\n".join(sorted(packages)))
PY
    )
    say "target development dependencies ($BUILD_ARCH):"
    printf '%s\n' "${TARGET_DEV_DEPS[@]}" | code
    # Ubuntu 24.04 cannot install libglib2.0-dev:i386: it depends on
    # libglib2.0-dev-bin:i386 and libglib2.0-dev-bin-linux:i386 at its exact
    # version, dev-bin is Multi-Arch: foreign (so the i386 build cannot sit
    # next to the native one the native dev package needs) and -linux is only
    # a virtual package provided by dev-bin. The whole install fails and no
    # target dependency lands. So: try the install plain first (every other
    # target), and only if it fails, put empty Architecture: all dummies of
    # both tool packages at the right version, which satisfy the native and
    # the i386 dev package alike, restore the native tool files the dev-bin
    # dummy replaced (they are what actually runs), and try again.
    install_target_deps() {
        apt-get install -y --no-install-recommends "${TARGET_DEV_DEPS[@]}" \
            >"$REPORT_DIR/target-deps.log" 2>&1
    }
    if [ "${#TARGET_DEV_DEPS[@]}" -gt 0 ] && install_target_deps; then
        say "target development dependencies ($BUILD_ARCH): ok"
    else
        GLIB_DEV_VER="$(apt-cache show "libglib2.0-dev:$BUILD_ARCH" 2>/dev/null | awk '/^Version:/{print $2; exit}')"
        if [ -n "$GLIB_DEV_VER" ]; then
            for tool in libglib2.0-dev-bin libglib2.0-dev-bin-linux; do
                ( cd "$WORK" && apt-get download -qq "$tool" >/dev/null 2>&1 )
                for darch in "$(dpkg --print-architecture)" "$BUILD_ARCH"; do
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
                say "dummy $tool $GLIB_DEV_VER installed for both architectures (native tools restored)"
            done
        fi
        if [ "${#TARGET_DEV_DEPS[@]}" -gt 0 ] && install_target_deps; then
            say "target development dependencies ($BUILD_ARCH): ok (after dummies)"
        else
            say "FAILED installing target development dependencies ($BUILD_ARCH)"
            tail -n 30 "$REPORT_DIR/target-deps.log" | code
            RC=1
        fi
    fi
fi
# Installing the i386 dependencies can remove native build tools (on Ubuntu
# 24.04 the i386 gir packages conflict with the native ones and apt removes
# gnome-pkg-tools, devscripts, dh-python, gtk-doc-tools, gobject-introspection
# and the native libglib2.0-dev along the way). Put back whatever the build
# needs natively; losing i386 gir packages in exchange is fine, they are not
# built or used in the cross-build.
if [ "$BUILD_ARCH" != "$(dpkg --print-architecture)" ]; then
    missing=()
    for tool in gnome-pkg-tools devscripts dh-python gtk-doc-tools \
            gobject-introspection libgirepository1.0-dev libglib2.0-dev; do
        dpkg-query -W -f='${Status}' "$tool" 2>/dev/null | grep -q 'install ok installed' \
            || missing+=("$tool")
    done
    if [ "${#missing[@]}" -gt 0 ]; then
        say "reinstalling native build tools removed by the $BUILD_ARCH dependencies: ${missing[*]}"
        if apt-get install -y --no-install-recommends "${missing[@]}" \
            >"$REPORT_DIR/native-tools.log" 2>&1; then
            say "native build tools: ok"
        else
            say "FAILED reinstalling native build tools"
            tail -n 20 "$REPORT_DIR/native-tools.log" | code
            RC=1
        fi
    fi
fi

step "Build gtk2-ng with the distro's debian/ directory"
# Version: <upstream>+git<date of the commit>-1<flavor><N>~<target>, e.g.
# 2.24.33+git20261105-1ng1~ubuntu22.04 (the date, not the hash: it sorts)
UP_VER="$(sed -n 's/^m4_define(\[gtk_\(major\|minor\|micro\)_version\], \[\([0-9]*\)\])/\2/p' ng/configure.ac | head -3 | paste -sd.)"
NG_COMMIT="$(git -C ng rev-parse --short=9 HEAD)"
NG_DATE="$(git -C ng show -s --format=%cd --date=format:%Y%m%d HEAD)"
NG_VER="${UP_VER}+git${NG_DATE}-1${FLAVOR}${NG_REV}~${TARGET}"
say "version: \`$NG_VER\` (gtk2-ng $NG_COMMIT)"
if [ -n "$STOCK_VER" ]; then
    # gtk2-ng carries an old debian/ of its own (gtk+-cvs, 1998): replace it
    rm -rf ng/debian
    cp -a stock/debian ng/debian
    if [ "$BUILD_ARCH" != "$(dpkg --print-architecture)" ]; then
        # The gir package is not built for the cross architecture (the dev
        # package keeps depending on the distro's), but dh_girepository still
        # scans the .gir files in the dev package and fails the build when it
        # cannot find the typelibs in a package being built (Debian 13).
        printf '\noverride_dh_girepository:\n' >> ng/debian/rules
        # The doc packages are not built either, but Ubuntu 24.04's rules make
        # dh_install-indep depend on debian/*.devhelp files that clean deletes
        # and nothing regenerates without the doc build.
        sed -i 's| debian/gtk-faq.devhelp debian/gtk-tutorial.devhelp||' ng/debian/rules
    fi
    CROSS_ENV=()
    if [ "$BUILD_ARCH" != "$(dpkg --print-architecture)" ]; then
        HOST_GNU_TYPE="$(dpkg-architecture -a "$BUILD_ARCH" -qDEB_HOST_GNU_TYPE)"
        HOST_MULTIARCH="$(dpkg-architecture -a "$BUILD_ARCH" -qDEB_HOST_MULTIARCH)"
        CROSS_ENV=("CC=$HOST_GNU_TYPE-gcc" "CXX=$HOST_GNU_TYPE-g++"
            "PKG_CONFIG_LIBDIR=/usr/lib/$HOST_MULTIARCH/pkgconfig:/usr/lib/$(dpkg-architecture -qDEB_HOST_MULTIARCH)/pkgconfig:/usr/lib/pkgconfig:/usr/share/pkgconfig")
    fi
    ( cd ng || exit 1
      # The distro's rules ship README, which `make dist` generates from README.in
      [ -e README ] || cp README.md README
      # The patches that fit are already applied (previous step): empty series
      : > debian/patches/series
      dch -b -v "$NG_VER" -D unstable --force-distribution "gtk2-$FLAVOR build of $NG_COMMIT for $TARGET (the distro's packaging is ${STOCK_VER})" 2>/dev/null
      # The -doc packages ship HTML that the upstream tarball has pre-generated and a git
      # tree does not (first run: only dh_install of libgtk2.0-doc/libgail-doc failed): skip them
      # New symbols in libgtk2.0-0 are only reported (the check level is 4 in the distro's
      # rules, which fails the build): the diff stays in build.log, and it is the ABI result
      DH_OPTIONS="-Nlibgtk2.0-doc -Nlibgail-doc"
      if [ "$BUILD_ARCH" != "$(dpkg --print-architecture)" ] \
          && grep -q '^Package: gir1.2-gtk-2.0$' debian/control; then
          DH_OPTIONS="$DH_OPTIONS -Ngir1.2-gtk-2.0"
      fi
      env "${CROSS_ENV[@]}" DPKG_GENSYMBOLS_CHECK_LEVEL=0 DH_OPTIONS="$DH_OPTIONS" \
          dpkg-buildpackage -a "$BUILD_ARCH" -b -uc -us -d >"$REPORT_DIR/build.log" 2>&1 )
    BUILD_RC=$?
    say "dpkg-buildpackage exit code: $BUILD_RC (full log: build.log)"
    [ "$BUILD_RC" = 0 ] || RC=1
    tail -n 40 "$REPORT_DIR/build.log" | code
else
    BUILD_RC=1
fi

step "ABI and contents compared with the distro's binaries"
if [ "$BUILD_RC" = 0 ]; then
    mkdir -p cmp/stock cmp/ng
    for d in stock-bin/*.deb; do dpkg -x "$d" cmp/stock; done
    for d in ./*.deb; do dpkg -x "$d" cmp/ng; done
    for lib in gtk gdk; do
        for side in stock ng; do
            f="$(find "cmp/$side" -name "lib$lib-x11-2.0.so.0.*" | head -1)"
            [ -n "$f" ] && nm -D --defined-only "$f" | awk '{print $3}' | sort -u > "cmp/$lib.$side"
        done
        say "lib$lib symbols the distro exports and gtk2-ng does not:"
        comm -23 "cmp/$lib.stock" "cmp/$lib.ng" | code
        say "lib$lib symbols only gtk2-ng exports: $(comm -13 "cmp/$lib.stock" "cmp/$lib.ng" | wc -l)"
    done
    say "Files the distro ships and the gtk2-ng build does not (per path):"
    ( cd cmp/stock && find . -type f -o -type l | sort ) > cmp/files.stock
    ( cd cmp/ng && find . -type f -o -type l | sort ) > cmp/files.ng
    comm -23 cmp/files.stock cmp/files.ng | grep -vE '/share/(doc|man|locale|gtk-doc)/' | code
    step "Packages: renamed to gtk2-$FLAVOR, with the metapackage"
    # The stock version the i386 archive actually carries, which on
    # Ubuntu lags the amd64 source version; ngify needs it so the i386
    # packages provide the version libgtk2.0-dev:i386 depends on.
    STOCK_VER_I386=""
    if [ "$BUILD_ARCH" = i386 ]; then
        STOCK_VER_I386="$(apt-cache policy libgtk2.0-0t64:i386 libgtk2.0-0:i386 2>/dev/null \
            | awk '/Candidate:/ && $2 != "(none)" {print $2; exit}')"
        say "stock version on i386: \`$STOCK_VER_I386\`"
    fi
    if python3 "$HERE/scripts/ngify.py" --flavor "$FLAVOR" --stock-ver "$STOCK_VER" \
            --stock-ver-i386 "$STOCK_VER_I386" --commit "$NG_COMMIT" \
            --out "$WORK/ngdebs" ./*.deb >"$REPORT_DIR/ngify.log" 2>&1; then
        find "$WORK/ngdebs" -name '*.deb' -printf '%f\n' | sort | code
        cp "$WORK"/ngdebs/*.deb "$REPORT_DIR/"
        say "Provides, Conflicts and Replaces of the library:"
        dpkg-deb -f "$WORK"/ngdebs/libgtk2-"$FLAVOR"-0_*.deb Provides Conflicts Replaces | code
    else
        say "FAILED: ngify (ngify.log)"; RC=1; tail -n 15 "$REPORT_DIR/ngify.log" | code
    fi
else
    say "skipped: the build failed"
fi

step "Done"
if [ "$RC" = 0 ]; then say "no failures"; else say "**failures above: the job fails**"; fi
exit "$RC"
