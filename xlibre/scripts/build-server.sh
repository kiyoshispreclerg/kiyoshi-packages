#!/bin/bash
# build-server.sh stable | beta | xis
#
# stable, beta: xlibre-server from the official X11Libre/xserver tag (STABLE_REF,
#         BETA_REF in versions.sh: the newest 25.1.x / 25.3.x tag) inside the
#         vendored debian/ (xlibre/packaging/xlibre-server[-stable]). All its binary packages are published.
# xis:    xserver-xis-core, the XiS fork as a drop-in for xserver-xlibre-core of
#         $CHANNEL: the same packaging as that channel's server with the XiS tree
#         (tag xis-xserver-X.Y.Z of the fork, for the XLibre tag xlibre-xserver-X.Y.Z
#         of the channel) and the core package renamed. It Provides/Conflicts/Replaces xserver-xlibre-core, so
#         the user installs one or the other and the rest of XLibre (drivers,
#         xserver-xlibre, ...) is satisfied by either. The other binary packages
#         are built too (dh_missing requires it) but discarded; only
#         xserver-xis-core_*.deb is kept.
#
# Environment (xis): XIS_URL (versions.sh), XIS_REVISION (release number, default 1).
#
# A commit typed for the core of this channel (XLIBRE_<CHANNEL>_COMMIT /
# XIS_<CHANNEL>_COMMIT, with _REV; see core_input in lib.sh) is built instead of
# the tag: version 2:<meson version>-<rev>~<target> for xlibre, and
# 2:<meson version>-<packaging rev>xis<rev>~<target> for xis. The workflow's plan
# job has already checked that the commit descends from the tag (check_commit).
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
mode="${1:?usage: build-server.sh stable|beta|xis}"
src="$WORK/src/xlibre-server-$mode"
tree="$WORK/src/tree-$mode"
mkdir -p "$WORK/src"

case "$mode" in
stable|beta)
    [ "$CHANNEL" = "$mode" ] || die "$mode server only in the $mode channel"
    if [ "$mode" = stable ]; then uref="$STABLE_REF"; pkg=xlibre-server-stable; else uref="$BETA_REF"; pkg=xlibre-server; fi
    dest="$OUT/$mode/xlibre-server"
    use_packaging "$pkg" "$src"
    commit="$(core_input xlibre COMMIT)"
    tag="$(git_fetch "$tree" "$SERVER_URL" "${commit:-$uref}")"
    step "xlibre-server ($mode) = vendored $pkg + $tag"
    echo "xlibre-server($mode) packaging=vendored:$pkg code=xserver@$tag($(git -C "$tree" rev-parse HEAD))" >> "$WORK/BUILD-INFO"
    swap_tree "$src" "$tree"
    apply_patches "$src" "$mode"
    if [ -n "$commit" ]; then
        up="$(tree_version "$src")"
        [ -n "$up" ] || die "cannot read the version from the XLibre meson.build"
        swap_version "$src" "$up" "XLibre commit $commit" "$(core_input xlibre REV)"
    else
        swap_version "$src" "${tag##*-}" "XLibre $tag"
    fi
    profiles=""
    ;;
xis)
    if [ "$CHANNEL" = stable ]; then uref="$STABLE_REF"; pkg=xlibre-server-stable; else uref="$BETA_REF"; pkg=xlibre-server; fi
    dest="$OUT/$CHANNEL/xserver-xis-core"
    # the XLibre tag of this channel, and the same version in the fork
    xltag="$(resolve_ref "$SERVER_URL" "$uref")"
    xref="xis-${xltag#xlibre-}"
    commit="$(core_input xis COMMIT)"; xrev="${XIS_REVISION:-1}"
    if [ -n "$commit" ]; then xref="$commit"; xrev="$(core_input xis REV)"; fi
    if [ -z "$commit" ] && [ -z "$(git ls-remote --tags --refs "$XIS_URL" "$xref")" ]; then
        echo "::warning::no tag $xref in $XIS_URL: xserver-xis-core skipped ($CHANNEL)"
        exit 0
    fi
    use_packaging "$pkg" "$src"
    git_fetch "$tree" "$XIS_URL" "$xref" >/dev/null
    sha="$(git -C "$tree" rev-parse --short=7 HEAD)"
    step "xserver-xis-core ($CHANNEL) = vendored $pkg + XiS $xref ($XIS_URL)"
    echo "xserver-xis-core($CHANNEL) packaging=vendored:$pkg code=$XIS_URL@$xref($(git -C "$tree" rev-parse HEAD))" >> "$WORK/BUILD-INFO"
    swap_tree "$src" "$tree"
    # backports the fork's tag still lacks: xlibre/patches/xis-<channel> (none for beta)
    apply_patches "$src" "xis-$CHANNEL"

    up="$(tree_version "$src")"
    [ -n "$up" ] || die "cannot read the version from the XiS meson.build"

    # Rename the core package (not the udeb) in file names and contents.
    ( cd "$src/debian" || exit
      for f in xserver-xlibre-core.*; do
          [ -e "$f" ] && mv "$f" "xserver-xis-core.${f#xserver-xlibre-core.}"
      done
      grep -rlZ 'xserver-xlibre-core' . | xargs -0 perl -pi -e 's/xserver-xlibre-core(?!-udeb)/xserver-xis-core/g'
      perl -0pi -e '
          s{^Homepage: https://github.com/X11Libre[ \t]*$}{Homepage: https://github.com/kiyoshispreclerg/xserver}m;
          s/(Package: xserver-xis-core\n.*?)\nDescription: XLibre X server - core server\n/$1\nDescription: XiS X server - core server (fork of XLibre)\n XiS is a fork of the XLibre X server. This package is a drop-in replacement\n for xserver-xlibre-core: it provides, conflicts with and replaces it.\n .\n/s;
          s/(Package: xserver-xis-core\n.*?Provides:\n)/$1 xserver-xlibre-core (= \${binary:Version}),\n/s;
          s/(Package: xserver-xis-core\n.*?Conflicts:\n)/$1 xserver-xlibre-core,\n/s;
          s/(Package: xserver-xis-core\n.*?Replaces:\n)/$1 xserver-xlibre-core,\n/s;
          s/(Package: xserver-xis-core\n.*?) xserver-xlibre-common \(>= \$\{source:Version\}\)/$1 xserver-xlibre-common (>= 2:'"$up"')/s;
      ' control )

    # Version: 2:<upstream>-<packaging rev>xis<N>~<target>, e.g. 2:25.2.2-1xis2~jammy.
    # Same upstream version and Debian revision as xserver-xlibre-core, plus the
    # XiS revision N (XIS_REVISION, default 1): it sorts above the upstream package
    # of that version, rises with every N, and any later upstream version (25.2.3)
    # is above all of them.
    cur="$(dpkg-parsechangelog -l "$src/debian/changelog" -S Version)"
    prel="${cur##*-}"; prel="${prel%%[!0-9]*}"; prel="${prel:-1}"
    rev="${prel}xis${xrev}"
    ( cd "$src" && dch -b -v "2:${up}-${rev}~${TARGET}" -D unstable --force-distribution \
        "XiS ${xref} (${sha}) as xserver-xis-core" )
    profiles="noudeb"
    ;;
*) die "unknown mode $mode" ;;
esac

adapt_control "$src"
install_build_deps "$src"
( cd "$src" && DEB_BUILD_OPTIONS=nocheck DEB_BUILD_PROFILES="$profiles" dpkg-buildpackage -b -uc -us -d )

rm -rf "$dest"; mkdir -p "$dest"
if [ "$mode" = xis ]; then
    mv "$WORK"/src/xserver-xis-core_*.deb "$dest/" 2>/dev/null || die "xserver-xis-core .deb not produced"
    if [ "$CHANNEL" = beta ]; then
        # Namespace launcher wrapper, packaging only (no fork change):
        # the real server becomes usr/lib/xorg/Xorg.real and the wrapper
        # script takes usr/lib/xorg/Xorg, so every launch path (display
        # manager rootless, Xorg.wrap, startx) goes through it.  It is a
        # pass-through unless /etc/X11/namespace.conf exists, which the
        # config shipped in the core package below.
        step "xserver-xis-core: namespace launcher wrapper + config"
        core=$(ls "$dest"/xserver-xis-core_*.deb)
        tmp=$(mktemp -d)
        mkdir "$tmp/root"
        dpkg-deb -x "$core" "$tmp/root"
        mkdir "$tmp/root/DEBIAN"; chmod 755 "$tmp/root/DEBIAN"
        dpkg-deb -e "$core" "$tmp/root/DEBIAN"
        mv "$tmp/root/usr/lib/xorg/Xorg" "$tmp/root/usr/lib/xorg/Xorg.real"
        install -m 755 "$XLIBRE_DIR/packaging/xis-namespace/Xorg.wrapper" \
            "$tmp/root/usr/lib/xorg/Xorg"
        sed -i 's/^Depends: /Depends: xauth, /' "$tmp/root/DEBIAN/control"
        mkdir -p "$tmp/root/etc/X11"
        install -m 644 "$XLIBRE_DIR/packaging/xis-namespace/namespace.conf" \
            "$tmp/root/etc/X11/namespace.conf"
        echo "/etc/X11/namespace.conf" >> "$tmp/root/DEBIAN/conffiles"
        dpkg-deb --root-owner-group -b "$tmp/root" "$core" >/dev/null
        rm -rf "$tmp"
    fi
else
    find "$WORK/src" -maxdepth 1 -name '*-dbgsym_*' -delete
    find "$WORK/src" -maxdepth 1 -name '*.deb' -exec mv {} "$dest/" \;
fi
find "$WORK/src" -maxdepth 1 \( -name '*.deb' -o -name '*.ddeb' -o -name '*.udeb' -o -name '*.buildinfo' -o -name '*.changes' \) -delete
refresh_localrepo
ls -l "$dest"
