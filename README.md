**English** · [Português](README.pt-BR.md)

# kiyoshi-packages

An apt repository with Kiyoshi's programs, XLibre (stable and beta) and the
libraries they need to run on older systems. Everything is built on GitHub for
each target, signed, and served from GitHub Pages.

## Supported systems

| System | Suite |
|---|---|
| Ubuntu 22.04<br>Linux Mint 21 | `jammy` |
| Ubuntu 24.04<br>Linux Mint 22 | `noble` |
| Ubuntu 26.04 | `resolute` |
| Debian 12<br>Devuan 5 (Daedalus) | `bookworm` |
| Debian 13<br>Devuan 6 (Excalibur)<br>LMDE 7 | `trixie` |

Architecture: `amd64`; GTK2-ng and GTK2-king also have `i386` builds for
multilib systems on every target.

## Use it

### Easy way: one package

Download [kiyoshi-packages-repo_all.deb](https://kiyoshispreclerg.github.io/kiyoshi-packages/kiyoshi-packages-repo_all.deb)
and install it (double-click, or `sudo apt install ./kiyoshi-packages-repo_all.deb`).
It installs the key and writes the apt source for your system (Ubuntu 22.04/24.04/26.04,
Linux Mint 21/22, Debian 12/13, Devuan 5/6, LMDE 7); then `sudo apt update`. It asks which XLibre channel to
enable (`beta`, the default, or `stable`); change it later with
`sudo dpkg-reconfigure kiyoshi-packages-repo`. Removing the package removes the
source and the key.

### Manually

```sh
sudo install -d -m 0755 /etc/apt/keyrings
sudo curl -fsSL -o /etc/apt/keyrings/kiyoshi-packages.gpg \
    https://kiyoshispreclerg.github.io/kiyoshi-packages/kiyoshi-packages.gpg

# SUITE: jammy, noble, resolute, bookworm or trixie
# COMPONENTS: "main" for the programs only; add "stable" or "beta" (one of them) for XLibre
echo "deb [signed-by=/etc/apt/keyrings/kiyoshi-packages.gpg] https://kiyoshispreclerg.github.io/kiyoshi-packages SUITE main beta" |
    sudo tee /etc/apt/sources.list.d/kiyoshi-packages.list

sudo apt update
```

## XLibre

The XLibre X server, built for all four systems from the official
[X11Libre](https://github.com/X11Libre) release tags, with the `debian/`
packaging of [NexusSfan](https://github.com/xlibre-debian) and the same package
names as theirs (`xserver-xlibre-core`, `xserver-xlibre-input-libinput`,
`xserver-xlibre-video-amdgpu`, `xlibre`, ...), plus a newer `x11proto-dev`.

| Component | Contents |
|---|---|
| `stable` | XLibre 25.1.x and its drivers |
| `beta` | XLibre 25.3.x and its drivers |
| `main` | what both share (`x11proto-dev`) and the programs below |

Enable **one** of `stable` and `beta`, not both. The default install from the
repository package enables `beta` (XLibre 25.3); it asks via debconf, so you can
choose `stable` instead, and switch any time with
`sudo dpkg-reconfigure kiyoshi-packages-repo`.

### xserver-xis-core

`xserver-xis-core` is the XiS server (Kiyoshi's XLibre fork) as a
drop-in replacement for `xserver-xlibre-core`, in both `stable` (based on XLibre
25.1) and `beta` (25.3). It provides, conflicts
with and replaces it, so you install the one you prefer and everything else
(drivers, `xserver-xlibre`) keeps working with either:

```sh
sudo apt install xserver-xlibre-core    # XLibre
sudo apt install xserver-xis-core        # XiS: replaces xserver-xlibre-core
```

## GTK2-ng

[gtk2-ng](https://git.devuan.org/Daemonratte/gtk2-ng) is the GTK2 revival
project (GTK 2.24.33 kept alive), built here for every system in the table as a
drop-in replacement for the distribution's GTK2: same library, same ABI, the
distribution's own packaging with the patches that still apply. The `gtk2-ng`
metapackage swaps the distribution's GTK2 packages for ours. Programs that need
`libgtk2.0-0` keep working, because our packages provide those names.

An alternative is **GTK2-king**, Kiyoshi's fork of gtk2-ng with `X-DENSITY` support
(`sudo apt install gtk2-king`), like XiS is to XLibre. Both packages are in the
`main` component.

```sh
sudo apt install gtk2-ng
# to go back to the distribution's GTK2 (libgtk2.0-0t64 on Ubuntu 24.04/26.04 and Debian 13):
sudo apt install libgtk2.0-0 libgtk2.0-common libgtk2.0-bin
```

Install and switch with `apt` on the command line, as above, not with
Synaptic: its resolver does not follow the versioned Provides/Conflicts
these packages use to replace the distribution's GTK2, and instead of
keeping the programs that depend on the old library it proposes removing
them. apt resolves the same transaction correctly, removing only the
distribution packages being replaced.

On a multilib system (i386 GTK2 installed), name both architectures in
the same command when installing. The metapackage only recommends the
i386 packages, and where the distribution's i386 archive lags behind
(Ubuntu 26.04), apt silently skips that recommendation and only the
amd64 side switches, leaving the stock i386 library in place. Naming
every runtime package for both architectures forces apt to solve the
whole transaction at once:

```sh
sudo apt install gtk2-ng libgtk2-ng-0:amd64 libgtk2-ng-0:i386 libgail-ng-18:amd64 libgail-ng-18:i386 libgail-ng-common:amd64 libgail-ng-common:i386 gtk2-ng-engines-pixbuf:amd64 gtk2-ng-engines-pixbuf:i386
# likewise for gtk2-king, with king in place of ng in every name
```

Switching flavor on a multilib system also has to name both
architectures in the same command. Installing only the amd64 side
leaves the other architecture's gtk2-ng/gtk2-king in place, and dpkg
then refuses the new library because the old one provides and conflicts the distribution's
package name across architectures:

```sh
sudo apt install gtk2-king libgtk2-king-0:i386 libgail-king-18:i386
# likewise for gtk2-ng; and to go back, name both architectures too:
sudo apt install libgtk2.0-0 libgtk2.0-0:i386 libgail18 libgail18:i386
```

The versions look like `2.24.33+git20260903-1ng1~ubuntu24.04`: the date is the
one of the gtk2-ng commit they were built from.

## Programs

| Package | |
|---|---|
| `kikarinhas` | [kikarinhas](https://github.com/kiyoshispreclerg/kikarinhas) |
| `kisnitch` | [kisnitch](https://github.com/kiyoshispreclerg/kisnitch) |
| `kiplay` | [kiplay](https://github.com/kiyoshispreclerg/kiplay) |
| `kisword` | [kisword](https://github.com/kiyoshispreclerg/kisword) |
| `kiremote`, `kiremote-gtk`, `kiremote-kidesktop` | [kiremote](https://github.com/kiyoshispreclerg/kiremote) |
| `kidisks` | [kidisks](https://github.com/kiyoshispreclerg/kidisks) |
| `kidesktop-core`, `kidesktop-base` | [kidesktop](https://github.com/kiyoshispreclerg/kidesktop) |
| `obs-studio` | [Kiyoshi's fork](https://github.com/kiyoshispreclerg/obs-studio) |

Package versions carry the target (for example `0.4.0~ubuntu22.04`), so each
system gets a package built on that system.

## How it works

Projects build their own `.deb` files on release; XLibre and XiS are built in
this repository. Every `.deb` is stored as an asset of the `pool` Release, and
the `Publish` workflow rebuilds the whole repository from it with `reprepro`,
signs it, and deploys it to GitHub Pages.

- `xlibre/`: build scripts for XLibre (stable, beta)
- `packages.yml`: projects whose releases are pulled in
- `scripts/`, `repo/`: ingest and publish
- `.github/workflows/`: CI

Design notes: [PLANO.md](PLANO.md) (Portuguese).
