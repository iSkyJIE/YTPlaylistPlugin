#!/usr/bin/env python3
"""Verify the plugin tree is internally consistent (no Xcode needed).

Checks:
  1. Every .swift file referenced in project.pbxproj exists on disk, and
     every .swift file on disk is referenced (Sources/ only).
  2. Every L.string("...") key used in Sources/YTPlaylistPlugin exists
     in BOTH Localizable.strings files (zh-Hans + en).
  3. manifest.json parses; id / entryClass / binaryPath agree with
     GnoixPlugin-Info.plist and with the @objc entry class in source.
  4. Forbidden content: no googlevideo URLs, no Innertube API key
     literals, no hardcoded playlist/video ids in any .swift file.
     (Real playlist ids appear ONLY in README.md / VERIFICATION.md as
     documented test cases, never in code.)
  5. All Swift files have balanced braces/parens (coarse syntax sanity;
     the real compile check is `swift build` for the core).
"""
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
failures = []


def check(condition, message):
    print(("PASS " if condition else "FAIL ") + message)
    if not condition:
        failures.append(message)


# 1. pbxproj <-> disk
pbxproj = open(os.path.join(ROOT, "YTPlaylistPlugin.xcodeproj", "project.pbxproj")).read()
disk_swift = set()
for sub in ("Sources/YTPlaylistCore", "Sources/YTPlaylistPlugin"):
    for name in os.listdir(os.path.join(ROOT, sub)):
        if name.endswith(".swift"):
            disk_swift.add(name)
referenced = set(re.findall(r"(\S+\.swift) \*/ = \{isa = PBXFileReference; lastKnownFileType = sourcecode\.swift", pbxproj))
check(referenced == disk_swift, f"pbxproj references match disk ({len(referenced)} files)")
if referenced != disk_swift:
    print("  only in pbxproj:", sorted(referenced - disk_swift))
    print("  only on disk:", sorted(disk_swift - referenced))
sources_phase = set(re.findall(r"(\S+\.swift) in Sources", pbxproj))
check(sources_phase == disk_swift, "all Swift files are in the Sources build phase")

# 2. localization keys
used_keys = set()
for sub in ("Sources/YTPlaylistPlugin",):
    for name in os.listdir(os.path.join(ROOT, sub)):
        if name.endswith(".swift"):
            used_keys |= set(re.findall(r'L\.string\("([^"]+)"\)', open(os.path.join(ROOT, sub, name)).read()))
for lang in ("zh-Hans", "en"):
    path = os.path.join(ROOT, "Resources", f"{lang}.lproj", "Localizable.strings")
    text = open(path).read()
    defined = set(re.findall(r'^"([^"]+)" =', text, re.M))
    missing = used_keys - defined
    check(not missing, f"all L.string keys defined in {lang} ({len(used_keys)} keys)")
    if missing:
        print("  missing:", sorted(missing))

# 3. manifest <-> plist <-> source agreement
manifest = json.load(open(os.path.join(ROOT, "manifest.json")))
plist = open(os.path.join(ROOT, "GnoixPlugin-Info.plist")).read()
check(manifest["apiVersion"] == 1, "manifest apiVersion is 1")
check(re.search(r"<key>GnoixPluginID</key>\s*<string>%s</string>" % re.escape(manifest["id"]), plist) is not None,
      "plist GnoixPluginID matches manifest id")
check(re.search(r"<key>GnoixPluginEntryClass</key>\s*<string>%s</string>" % re.escape(manifest["entryClass"]), plist) is not None,
      "plist GnoixPluginEntryClass matches manifest entryClass")
entry_src = open(os.path.join(ROOT, "Sources/YTPlaylistPlugin/YTPlaylistPluginEntry.swift")).read()
check('@objc(%s)' % manifest["entryClass"] in entry_src, "@objc entry class matches manifest entryClass")
check(manifest["binaryPath"] == "YTPlaylistPlugin.framework/YTPlaylistPlugin", "manifest binaryPath is the framework binary")
check(re.search(r"<key>CFBundleIdentifier</key>\s*<string>com\.gnoix\.plugin\.ytplaylist</string>", plist) is not None,
      "plist bundle id is com.gnoix.plugin.ytplaylist")

# 4. forbidden content in Swift sources (and everywhere except docs)
swift_files = []
for dirpath, _, filenames in os.walk(os.path.join(ROOT, "Sources")):
    swift_files += [os.path.join(dirpath, f) for f in filenames if f.endswith(".swift")]
swift_files += [os.path.join(ROOT, "Package.swift")]
for path in swift_files:
    text = open(path).read()
    rel = os.path.relpath(path, ROOT)
    check("googlevideo" not in text, f"no googlevideo URL in {rel}")
    check("AIzaSy" not in text, f"no API key literal in {rel}")
# no real playlist ids in Swift: only synthetic TEST ids are allowed.
# (The pattern needs a long id after a known prefix; the short "PL" /
# "UU" prefix literals in PlaylistURLParser do not match it.)
id_pattern = re.compile(r"\b(PL|UU|OLAK|RD)[A-Za-z0-9_-]{8,}\b")
for path in swift_files:
    text = open(path).read()
    rel = os.path.relpath(path, ROOT)
    hits = [m for m in id_pattern.finditer(text) if "TEST" not in m.group(0)]
    check(not hits, f"no real playlist id in {rel}")
    if hits:
        print("  hits:", [h.group(0) for h in hits][:5])

# 5. brace balance
for path in swift_files:
    text = open(path).read()
    rel = os.path.relpath(path, ROOT)
    check(text.count("{") == text.count("}"), f"braces balanced in {rel}")
    check(text.count("(") == text.count(")"), f"parens balanced in {rel}")

# 6. Single-module rule for the Xcode target: core + plugin sources
# compile into ONE module, so plugin files must NOT import YTPlaylistCore
# (core symbols are visible without an import — importing it is the exact
# bug that broke the template's run #35). Plugin files that use host
# types must import GnoixPluginKit instead.
for name in os.listdir(os.path.join(ROOT, "Sources/YTPlaylistPlugin")):
    if not name.endswith(".swift"):
        continue
    text = open(os.path.join(ROOT, "Sources/YTPlaylistPlugin", name)).read()
    check("import YTPlaylistCore" not in text, f"no import YTPlaylistCore in plugin file {name}")
home = open(os.path.join(ROOT, "Sources/YTPlaylistPlugin/YTPlaylistHomeView.swift")).read()
check("import GnoixPluginKit" in home, "YTPlaylistHomeView imports GnoixPluginKit (GnoixModuleContext)")

print()
if failures:
    print(f"{len(failures)} FAILURES")
    sys.exit(1)
print("all project checks passed")
