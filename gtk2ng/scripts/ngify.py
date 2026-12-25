#!/usr/bin/env python3
"""Turn the .deb files built from a distro's gtk+2.0 packaging into the gtk2-ng
(or gtk2-king) packages: renamed, replacing the distro's, plus the metapackage.

  ngify.py --flavor ng --stock-ver 2.24.33-2ubuntu2.1 --out DIR a.deb b.deb ...

For each package: Package gets the new name; Provides, Conflicts and Replaces
list the distro's name(s) (Provides with the distro's exact version, so that
`libgtk2.0-0 (= 2.24.33-2ubuntu2.1)` in the distro's own packages is still met);
the dependencies on the other packages of the set follow the new names. The
shlibs/symbols files are left as they are on purpose: they name the distro's
package, so a program built against gtk2-ng can be installed with either.
`king` is the same set again (libgtk2-king-0, ...) and also provides, conflicts
with and replaces the `ng` names.
"""
import argparse, os, re, shutil, subprocess, sys, tempfile

# distro name(s) -> new name template (@F@ = ng or king). A library has two
# distro names, because Debian 13, Ubuntu 24.04 and 26.04 have the t64 one.
PACKAGES = [
    (["libgtk2.0-0", "libgtk2.0-0t64"], "libgtk2-@F@-0"),
    (["libgtk2.0-common"],              "libgtk2-@F@-common"),
    (["libgtk2.0-bin"],                 "libgtk2-@F@-bin"),
    (["libgtk2.0-dev"],                 "libgtk2-@F@-dev"),
    (["gtk2-engines-pixbuf"],           "gtk2-@F@-engines-pixbuf"),
    (["libgail18", "libgail18t64"],     "libgail-@F@-18"),
    (["libgail-common"],                "libgail-@F@-common"),
    (["libgail-dev"],                   "libgail-@F@-dev"),
    (["gir1.2-gtk-2.0"],                "gir1.2-gtk-2.0-@F@"),
    (["gtk2.0-examples"],               "gtk2-@F@-examples"),
]
DEP_FIELDS = ["Depends", "Pre-Depends", "Recommends", "Suggests", "Breaks", "Conflicts",
              "Replaces", "Enhances"]
# what the metapackage pulls in; the rest is suggested
META_RUNTIME = ["libgtk2.0-0", "libgtk2.0-common", "libgtk2.0-bin", "gtk2-engines-pixbuf",
                "libgail18", "libgail-common"]
MAINTAINER = "Kiyoshi Spreclerg <kiyoshi_pip@protonmail.com>"


def parse(text):
    fields, cur = [], None
    for line in text.rstrip("\n").split("\n"):
        if line[:1] in (" ", "\t") and cur is not None:
            cur[1].append(line)
        else:
            name, _, val = line.partition(":")
            cur = [name, [val.strip()]]
            fields.append(cur)
    return fields


def dump(fields):
    out = []
    for name, lines in fields:
        out.append("%s: %s" % (name, lines[0]))
        out.extend(lines[1:])
    return "\n".join(out) + "\n"


def get(fields, name):
    for f in fields:
        if f[0].lower() == name.lower():
            return "\n".join(f[1])
    return None


def put(fields, name, value, after=None):
    for f in fields:
        if f[0].lower() == name.lower():
            f[1] = value.split("\n")
            return
    new = [name, value.split("\n")]
    if after:
        for i, f in enumerate(fields):
            if f[0].lower() == after.lower():
                fields.insert(i + 1, new)
                return
    fields.append(new)


def split_deps(value):
    return [d.strip() for d in re.split(r",\s*", value.replace("\n", " ")) if d.strip()]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--flavor", choices=["ng", "king"], default="ng")
    ap.add_argument("--stock-ver", required=True, help="version of the distro's gtk+2.0 packages")
    ap.add_argument("--stock-ver-i386", default="",
                    help="stock version on i386 when it differs (Ubuntu's i386 archive lags)")
    ap.add_argument("--commit", default="", help="gtk2-ng commit the packages were built from")
    ap.add_argument("--out", required=True)
    ap.add_argument("debs", nargs="+")
    a = ap.parse_args()
    F = a.flavor
    os.makedirs(a.out, exist_ok=True)

    def newname(tmpl, flavor=F):
        return tmpl.replace("@F@", flavor)

    available = set()
    for deb in a.debs:
        if "dbgsym" not in os.path.basename(deb):
            available.add(subprocess.check_output(
                ["dpkg-deb", "-f", deb, "Package"], text=True
            ).strip())

    # Only rewrite dependencies for packages included in this build. This lets a
    # cross-build keep distro packages for components it intentionally omits.
    rename = {}
    for old, tmpl in PACKAGES:
        for o in old:
            if o in available:
                rename[o] = newname(tmpl)
    replaceable = {name for names, _ in PACKAGES for name in names}

    built = {}   # our name -> (old names, version, control fields)
    work = tempfile.mkdtemp()
    for deb in a.debs:
        if "dbgsym" in os.path.basename(deb):
            continue
        d = os.path.join(work, os.path.basename(deb)[:-4])
        subprocess.check_call(["dpkg-deb", "-R", deb, d])
        cpath = os.path.join(d, "DEBIAN", "control")
        fields = parse(open(cpath).read())
        pkg = get(fields, "Package")
        if pkg not in rename:
            print("ngify: skipping %s (not a GTK2 package we replace)" % pkg)
            shutil.rmtree(d)
            continue
        entry = next(e for e in PACKAGES if pkg in e[0])
        old_names, tmpl = entry
        new = newname(tmpl)
        version = get(fields, "Version")
        if get(fields, "Architecture") != "all":
            # The stock package of the other architecture may remain installed
            # (amd64 gtk2-ng next to stock i386, or the reverse). Shared docs
            # and lintian overrides have identical paths across architectures
            # but different contents, and Conflicts/Replaces are scoped to this
            # architecture, so dpkg refuses to overwrite the other arch's copy.
            # Drop them from every arch-specific package; the arch:all common
            # packages keep theirs.
            for rel in (os.path.join("usr/share/doc", pkg),
                        os.path.join("usr/share/lintian/overrides", pkg)):
                path = os.path.join(d, rel)
                if os.path.isdir(path) and not os.path.islink(path):
                    shutil.rmtree(path)
                elif os.path.lexists(path):
                    os.unlink(path)

        # dependencies on packages of the set follow the new names
        for fld in DEP_FIELDS:
            val = get(fields, fld)
            if val is None:
                continue
            out = []
            for dep in split_deps(val):
                if fld in ("Breaks", "Conflicts", "Replaces"):
                    # A name of the set that is not a real package in this
                    # target (e.g. libgtk2.0-0 where the stock package is the
                    # t64 one) only exists as a virtual Provides of the stock
                    # package, on every architecture: breaking/conflicting it,
                    # even architecture-qualified, also hits the other
                    # architecture's stock package. Drop those entries; the
                    # real stock name is conflicted below.
                    first = dep.split("|")[0].strip()
                    m0 = re.match(r"^([a-z0-9][a-z0-9+.\-]*)", first)
                    if m0 and m0.group(1) in replaceable and m0.group(1) not in available:
                        continue
                alts = []
                for alt in dep.split("|"):
                    alt = alt.strip()
                    m = re.match(r"^([a-z0-9][a-z0-9+.\-]*)(:[a-z0-9\-]+)?(.*)$", alt)
                    name = m.group(1)
                    rest = m.group(3)
                    if name in replaceable and name not in available:
                        rest = re.sub(
                            r"\(=\s*" + re.escape(version) + r"\)",
                            "(= %s)" % a.stock_ver,
                            rest,
                        )
                    qual = m.group(2) or ""
                    if (fld in ("Breaks", "Conflicts", "Replaces")
                            and name in replaceable and not qual
                            and get(fields, "Architecture") != "all"):
                        # Inherited from the distro packaging, e.g. the t64
                        # library Breaks the pre-t64 name. Unqualified, it also
                        # breaks the other architecture's stock package, which
                        # provides that name: scope it to this architecture,
                        # like the Conflicts/Replaces added below.
                        qual = ":" + get(fields, "Architecture")
                    alts.append(rename.get(name, name) + qual + rest)
                out.append(" | ".join(alts))
            put(fields, fld, ", ".join(out))

        # The pixbuf engine plugs into GTK but the distro's package has no dependency on the
        # library (its shlibdeps leaves it out), so nothing would remove ours when the distro's
        # library comes back: make it depend on our library, and it leaves with it
        if "gtk2-engines-pixbuf" in old_names:
            cur = split_deps(get(fields, "Depends") or "")
            put(fields, "Depends", ", ".join(cur + ["libgtk2-%s-0 (= %s)" % (F, version)]))

        # replaces the distro's package (and, for king, the ng one). Qualify
        # architecture-specific binaries so i386 and amd64 replacements coexist.
        stock = list(old_names)
        # The other flavor, either way: switching flavors must remove it on
        # every architecture before the new library unpacks. Scoped to this
        # architecture, apt may unpack the i386 library while the amd64 one
        # of the old flavor is still installed, and dpkg then refuses it:
        # the old amd64 package conflicts the distro name this architecture
        # provides, and a Provides is not architecture-scoped. An unqualified
        # Conflicts on the other flavor makes apt remove both first.
        others = [newname(tmpl, "ng" if F == "king" else "king")]
        provides = split_deps(get(fields, "Provides") or "")
        provides += ["%s (= %s)" % (n, a.stock_ver) for n in stock]
        # Ubuntu's i386 archive carries an older gtk+2.0 than amd64 (on
        # 26.04: libgtk2.0-0 2.24.33-6ubuntu1 against libgtk2.0-0t64
        # 2.24.33-10), and libgtk2.0-dev:i386 depends on that exact
        # version. Providing only the amd64 stock version leaves that
        # dependency unsatisfiable, so apt silently skips the
        # metapackage's i386 recommends and the stock library stays.
        if get(fields, "Architecture") == "i386" and a.stock_ver_i386 \
                and a.stock_ver_i386 != a.stock_ver:
            provides += ["%s (= %s)" % (n, a.stock_ver_i386) for n in stock]
        if F == "king":
            provides += ["%s (= %s)" % (n, version) for n in others]
        put(fields, "Provides", ", ".join(provides), after="Depends")
        arch = get(fields, "Architecture")
        # Only conflict/replace names that are real packages in this target:
        # the others are virtual names the stock package provides on every
        # architecture, and conflicting them blocks the other architecture.
        stock_replaced = [n if arch == "all" else "%s:%s" % (n, arch)
                          for n in stock if n in available]
        # Same lagging i386 archive: the real stock package there may be
        # the pre-t64 name, which this build does not produce, so it is
        # not in "available" and would escape Conflicts/Replaces.
        if arch == "i386" and a.stock_ver_i386 and a.stock_ver_i386 != a.stock_ver:
            stock_replaced += ["%s:i386" % n for n in stock
                               if "%s:i386" % n not in stock_replaced]
        others_replaced = [n if arch == "all" else "%s:%s" % (n, arch) for n in others]
        for fld in ("Conflicts", "Replaces"):
            cur = split_deps(get(fields, fld) or "")
            extra = stock_replaced + (others if fld == "Conflicts" else others_replaced)
            put(fields, fld, ", ".join(cur + extra), after="Provides")

        put(fields, "Package", new)
        put(fields, "Source", "gtk2-" + F)
        put(fields, "Maintainer", MAINTAINER)
        desc = get(fields, "Description").split("\n")
        desc[0] += " (gtk2-%s)" % F
        desc += [" .",
                 " This is the gtk2-%s build: a drop-in replacement for the distro's" % F,
                 " package of the same library, with the same ABI. It conflicts with it,",
                 " and installing the distro's package again switches back."]
        if a.commit:
            put(fields, "X-Gtk2ng-Commit", a.commit)
        put(fields, "Description", "\n".join(desc))
        open(cpath, "w").write(dump(fields))

        outname = "%s_%s_%s.deb" % (new, version.replace(":", "%3a"), get(fields, "Architecture"))
        subprocess.check_call(["dpkg-deb", "--root-owner-group", "-b", d, os.path.join(a.out, outname)],
                              stdout=subprocess.DEVNULL)
        built[new] = (old_names, version, fields)
        shutil.rmtree(d)
        print("ngify: %s -> %s" % (pkg, outname))

    if not built:
        sys.exit("ngify: no package to convert")

    # The metapackage: one name to install. It has NO Conflicts with the distro's names: the
    # libraries provide those names, and a package that conflicts with a name another package
    # provides makes apt refuse the pair (the libraries carry the Conflicts/Replaces that swap
    # the distro's packages). Installing the distro's library again removes the libraries and,
    # because it depends on them, the metapackage too.
    version = next(iter(built.values()))[1]
    meta = "gtk2-" + F
    present = {}
    for n, (old, _v, _f) in built.items():
        for o in old:
            present[o] = n
    runtime = sorted({n for n, (old, _v, _f) in built.items() if any(o in META_RUNTIME for o in old)})
    gir = sorted(n for n, (old, _v, _f) in built.items() if "gir1.2-gtk-2.0" in old)
    # On a multilib system the i386 libraries must switch in the same
    # transaction as the amd64 ones: leaving the other architecture's stock
    # or other-flavor library in place makes dpkg refuse the new one, which
    # provides and conflicts the distro's name across architectures.
    # Recommend the i386 runtime so a plain "apt install gtk2-<flavor>"
    # pulls it where i386 is enabled; where it is not, the recommendation
    # is simply not installable and apt skips it. Only Multi-Arch: same
    # packages can sit on both architectures (bin is foreign, common is
    # shared already).
    runtime_i386 = sorted(n for n in runtime
                          if get(built[n][2], "Architecture") != "all"
                          and get(built[n][2], "Multi-Arch") == "same")
    suggests = sorted(n for n, (old, _v, _f) in built.items()
                      if any(o in ("libgtk2.0-dev", "libgail-dev", "gtk2.0-examples") for o in old))
    md = os.path.join(work, meta, "DEBIAN")
    os.makedirs(md)
    c = [("Package", meta), ("Source", meta), ("Version", version), ("Architecture", "all"), ("Section", "libs"),
         ("Priority", "optional"), ("Maintainer", MAINTAINER),
         ("Depends", ", ".join("%s (= %s)" % (n, version) for n in runtime)),
         ("Recommends", ", ".join(["%s (= %s)" % (n, version) for n in gir]
                                  + ["%s:i386 (= %s)" % (n, version) for n in runtime_i386])),
         ("Suggests", ", ".join(suggests)),
         ("Conflicts", "gtk2-ng" if F == "king" else ""),
         ("Provides", "gtk2-ng" if F == "king" else ""),
         ("Replaces", "gtk2-ng" if F == "king" else "")]
    text = "".join("%s: %s\n" % (k, v) for k, v in c if v)
    text += ("Description: GTK2 %s: drop-in replacement for the distro's GTK2 libraries\n"
             " Installs the gtk2-%s libraries in place of the distro's GTK2. Applications\n"
             " that depend on the distro's package names keep working, because the\n"
             " gtk2-%s packages provide them. Installing the distro's libgtk2.0 again\n"
             " removes them and this package, and goes back to the distro's GTK2.\n") % (F, F, F)
    open(os.path.join(md, "control"), "w").write(text)
    outname = "%s_%s_all.deb" % (meta, version.replace(":", "%3a"))
    subprocess.check_call(["dpkg-deb", "--root-owner-group", "-b", os.path.dirname(md),
                           os.path.join(a.out, outname)], stdout=subprocess.DEVNULL)
    print("ngify: metapackage %s" % outname)
    shutil.rmtree(work)


main()
