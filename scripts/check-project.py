#!/usr/bin/env python3
"""Verify the plugin tree is internally consistent (no Xcode needed).

Checks:
  0. project.pbxproj parses as a strict OpenStep (old-style ASCII)
     plist — the format xcodebuild reads. A generator bug once emitted
     `,,` between list items (CI run 47773729733: "project is corrupt"),
     which regex checks cannot see, so the syntax is validated here.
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


# 0. Strict OpenStep plist parser (stdlib only; no Xcode, no pip package).
# The `pbxproj` pip package was tried and rejects even proven,
# Xcode-generated project files (YTDLP/MagicDD), so it cannot tell a good
# pbxproj from a corrupt one. This small parser is validated against
# those same known-good files: it accepts them and rejects `,,`.
class OpenStepError(Exception):
    pass


class _Tokenizer:
    def __init__(self, text):
        self.text = text
        self.i = 0
        self.n = len(text)

    def line(self, pos):
        return self.text.count("\n", 0, pos) + 1

    def skip_ws_comments(self):
        while self.i < self.n:
            c = self.text[self.i]
            if c in " \t\r\n":
                self.i += 1
            elif c == "/" and self.i + 1 < self.n and self.text[self.i + 1] == "/":
                j = self.text.find("\n", self.i)
                self.i = self.n if j == -1 else j + 1
            elif c == "/" and self.i + 1 < self.n and self.text[self.i + 1] == "*":
                j = self.text.find("*/", self.i + 2)
                if j == -1:
                    raise OpenStepError(f"line {self.line(self.i)}: unterminated /* comment")
                self.i = j + 2
            else:
                break

    def next_token(self):
        """(kind, value, pos); kind in { } ( ) = ; , string data EOF."""
        self.skip_ws_comments()
        if self.i >= self.n:
            return ("EOF", None, self.i)
        pos = self.i
        c = self.text[self.i]
        if c in "{}()=;,":
            self.i += 1
            return (c, c, pos)
        if c == '"':
            return ("string", self._quoted(), pos)
        if c == "<":
            j = self.text.find(">", self.i)
            if j == -1:
                raise OpenStepError(f"line {self.line(pos)}: unterminated <data>")
            val = self.text[self.i + 1:j]
            if not re.fullmatch(r"[0-9A-Fa-f \t\r\n]*", val):
                raise OpenStepError(f"line {self.line(pos)}: bad <data> contents")
            self.i = j + 1
            return ("data", val, pos)
        j = self.i
        while j < self.n:
            ch = self.text[j]
            if ch in " \t\r\n{}()=;,\"":
                break
            if ch == "/" and j + 1 < self.n and self.text[j + 1] in "/*":
                break
            j += 1
        if j == self.i:
            raise OpenStepError(f"line {self.line(pos)}: unexpected character {c!r}")
        val = self.text[self.i:j]
        self.i = j
        return ("string", val, pos)

    def _quoted(self):
        out = []
        i = self.i + 1
        while i < self.n:
            c = self.text[i]
            if c == '"':
                self.i = i + 1
                return "".join(out)
            if c == "\\" and i + 1 < self.n:
                nxt = self.text[i + 1]
                mapping = {"n": "\n", "t": "\t", "r": "\r", '"': '"', "\\": "\\"}
                if nxt in mapping:
                    out.append(mapping[nxt])
                    i += 2
                    continue
                if nxt in "Uu":
                    digits = 8 if nxt == "U" else 4
                    hexpart = self.text[i + 2:i + 2 + digits]
                    if len(hexpart) == digits and re.fullmatch(r"[0-9A-Fa-f]+", hexpart):
                        out.append(chr(int(hexpart, 16)))
                        i += 2 + digits
                        continue
                out.append(nxt)
                i += 2
                continue
            if c == "\n":
                raise OpenStepError(f"line {self.line(i)}: newline inside quoted string")
            out.append(c)
            i += 1
        raise OpenStepError(f"line {self.line(self.i)}: unterminated quoted string")


class _OpenStepParser:
    def __init__(self, text):
        self.tok = _Tokenizer(text)
        self.cur = self.tok.next_token()

    def error(self, msg):
        raise OpenStepError(f"line {self.tok.line(self.cur[2])}: {msg} (got {self.cur[0]} {self.cur[1]!r})")

    def eat(self, kind):
        if self.cur[0] != kind:
            self.error(f"expected {kind!r}")
        val = self.cur[1]
        self.cur = self.tok.next_token()
        return val

    def parse(self):
        value = self.parse_value()
        if self.cur[0] != "EOF":
            self.error("trailing data after top-level value")
        return value

    def parse_value(self):
        if self.cur[0] == "{":
            return self.parse_dict()
        if self.cur[0] == "(":
            return self.parse_array()
        if self.cur[0] in ("string", "data"):
            val = self.cur[1]
            self.cur = self.tok.next_token()
            return val
        self.error("expected a value")

    def parse_dict(self):
        self.eat("{")
        result = {}
        while self.cur[0] != "}":
            if self.cur[0] == "EOF":
                self.error("unterminated dict")
            if self.cur[0] != "string":
                self.error("expected a dict key")
            key = self.cur[1]
            self.cur = self.tok.next_token()
            self.eat("=")
            result[key] = self.parse_value()
            self.eat(";")
        self.eat("}")
        return result

    def parse_array(self):
        self.eat("(")
        result = []
        while self.cur[0] != ")":
            if self.cur[0] == "EOF":
                self.error("unterminated array")
            result.append(self.parse_value())
            if self.cur[0] == ",":
                self.cur = self.tok.next_token()
                continue
            if self.cur[0] == ")":
                break
            self.error("expected ',' or ')' in array")
        self.eat(")")
        return result


def parse_openstep(text):
    return _OpenStepParser(text).parse()


# 0. pbxproj is strict OpenStep plist (what xcodebuild reads).
try:
    _pbx = parse_openstep(open(os.path.join(ROOT, "YTPlaylistPlugin.xcodeproj", "project.pbxproj")).read())
    _pbx_ok = True
    _pbx_err = ""
except OpenStepError as _e:
    _pbx = None
    _pbx_ok = False
    _pbx_err = str(_e)
check(_pbx_ok, "project.pbxproj parses as strict OpenStep plist" + ("" if _pbx_ok else f" ({_pbx_err})"))
if _pbx is not None:
    _objects = _pbx.get("objects", {})
    _root = _objects.get(_pbx.get("rootObject", ""), {})
    check(_root.get("isa") == "PBXProject", "pbxproj rootObject is the PBXProject")
    _missing = set()
    def _walk(v):
        if isinstance(v, str) and len(v) == 24 and all(c in "0123456789ABCDEF" for c in v):
            if v not in _objects:
                _missing.add(v)
        elif isinstance(v, dict):
            for _x in v.values():
                _walk(_x)
        elif isinstance(v, list):
            for _x in v:
                _walk(_x)
    _walk(_pbx)
    check(not _missing, "all pbxproj object references resolve")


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

# 1b. The sound engine's C kernel (1.0.106): the .c must be in
# Sources and the header + module map referenced, or the plugin
# links without the DSP / Swift cannot import AlohaSoundC — both
# silent in the Swift-only checks above.
for c_name in ("MusicSound.c", "MusicSound.h", "module.modulemap"):
    check(os.path.exists(os.path.join(ROOT, "Sources/AlohaSoundC", c_name if c_name.endswith(".c") else "include/" + c_name)),
          f"{c_name} exists on disk")
    check(c_name in pbxproj, f"{c_name} is referenced in project.pbxproj")
check("MusicSound.c in Sources" in pbxproj, "MusicSound.c is in the Sources build phase")
check("Sources/AlohaSoundC/include" in pbxproj, "AlohaSoundC include path is on the header/swift search paths")

# 2. localization keys
# `L.string` keys are found by scanning to the call's matching
# close paren, so a key chosen by a ternary
# (`L.string(liked ? "favorites.unlike" : "favorites.like")`)
# is found like a plain literal (the old `L\.string\("..."\)`
# regex missed those four `music.import.*` keys). A variable
# argument (`L.string(errorKey)`) contributes no literal.
def lstring_keys(text):
    keys = set()
    for m in re.finditer(r"L\.string\(", text):
        i = m.end()
        depth = 1
        while i < len(text) and depth > 0:
            c = text[i]
            if c == '"':
                i += 1
                while i < len(text):
                    if text[i] == "\\":
                        i += 2
                        continue
                    if text[i] == '"':
                        i += 1
                        break
                    i += 1
                continue
            if c == "(":
                depth += 1
            elif c == ")":
                depth -= 1
            i += 1
        keys |= set(re.findall(r'"([^"]+)"', text[m.end():i - 1]))
    return keys


used_keys = set()
for sub in ("Sources/YTPlaylistPlugin",):
    for name in os.listdir(os.path.join(ROOT, sub)):
        if name.endswith(".swift"):
            used_keys |= lstring_keys(open(os.path.join(ROOT, sub, name)).read())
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
entry_src = open(os.path.join(ROOT, "Sources/YTPlaylistPlugin/AlohaPluginEntry.swift")).read()
check('@objc(%s)' % manifest["entryClass"] in entry_src, "@objc entry class matches manifest entryClass")
check(manifest["binaryPath"] == "AlohaPlugin.framework/AlohaPlugin", "manifest binaryPath is the framework binary")
check(re.search(r"<key>CFBundleIdentifier</key>\s*<string>com\.gnoix\.plugin\.aloha</string>", plist) is not None,
      "plist bundle id is com.gnoix.plugin.aloha")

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
# String literals (and comments, so a quote in a comment cannot
# start a phantom string) are stripped first: a verbatim Yingxia
# regex such as "[()]" carries a literal `)` that is not a code
# paren — MusicLocalLibrary.swift counted 489 `(` / 490 `)` until
# strings were stripped. Interpolation contents ARE code, so the
# parens inside `\(` ... `)` are kept and counted; the real syntax
# check is still `swift build` / `swiftc -parse`. Raw strings
# (`#"..."#`, `#"""..."""#`) and multiline strings are handled.
def strip_swift_strings_and_comments(text):
    out = []
    i, n = 0, len(text)
    # Stack frames: ("string", hashes, multiline) or ("interp", depth).
    stack = []
    while i < n:
        if not stack:
            c = text[i]
            if c == "/" and i + 1 < n and text[i + 1] == "/":
                j = text.find("\n", i)
                i = n if j == -1 else j
                continue
            if c == "/" and i + 1 < n and text[i + 1] == "*":
                depth = 1
                i += 2
                while i < n and depth:
                    if text.startswith("/*", i):
                        depth += 1
                        i += 2
                    elif text.startswith("*/", i):
                        depth -= 1
                        i += 2
                    else:
                        i += 1
                continue
            if c == '"':
                if text.startswith('"""', i):
                    stack.append(("string", 0, True))
                    i += 3
                else:
                    stack.append(("string", 0, False))
                    i += 1
                continue
            if c == "#":
                j = i
                while j < n and text[j] == "#":
                    j += 1
                if j < n and text[j] == '"':
                    hashes = j - i
                    if text.startswith('"""', j):
                        stack.append(("string", hashes, True))
                        i = j + 3
                    else:
                        stack.append(("string", hashes, False))
                        i = j + 1
                    continue
                out.append(c)
                i += 1
                continue
            out.append(c)
            i += 1
            continue
        if stack[-1][0] == "string":
            _, hashes, multiline = stack[-1]
            if text[i] == "\\":
                # Interpolation opener: \( (plain) or \#( (raw, hashes match).
                j = i + 1
                k = 0
                while j < n and text[j] == "#":
                    j += 1
                    k += 1
                if k == hashes and j < n and text[j] == "(":
                    out.append("(")
                    stack.append(("interp", 1))
                    i = j + 1
                    continue
                i += 2
                continue
            if multiline:
                if text.startswith('"""', i):
                    if hashes == 0 or text.startswith("#" * hashes, i + 3):
                        stack.pop()
                        i += 3 + hashes
                        continue
                i += 1
                continue
            if text[i] == '"':
                if hashes == 0 or text.startswith("#" * hashes, i + 1):
                    stack.pop()
                    i += 1 + hashes
                    continue
                i += 1
                continue
            if text[i] == "\n":
                stack.pop()
                out.append("\n")
                i += 1
                continue
            i += 1
            continue
        # Interpolation: code — copy it, tracking parens and nested strings.
        _, depth = stack[-1]
        c = text[i]
        if c == '"':
            if text.startswith('"""', i):
                stack.append(("string", 0, True))
                i += 3
            else:
                stack.append(("string", 0, False))
                i += 1
            continue
        if c == "#":
            j = i
            while j < n and text[j] == "#":
                j += 1
            if j < n and text[j] == '"':
                hashes = j - i
                if text.startswith('"""', j):
                    stack.append(("string", hashes, True))
                    i = j + 3
                else:
                    stack.append(("string", hashes, False))
                    i = j + 1
                continue
            out.append(c)
            i += 1
            continue
        if c == "(":
            stack[-1] = ("interp", depth + 1)
            out.append(c)
            i += 1
            continue
        if c == ")":
            if depth == 1:
                stack.pop()
            else:
                stack[-1] = ("interp", depth - 1)
            out.append(c)
            i += 1
            continue
        out.append(c)
        i += 1
    return "".join(out)


for path in swift_files:
    text = open(path).read()
    rel = os.path.relpath(path, ROOT)
    stripped = strip_swift_strings_and_comments(text)
    check(stripped.count("{") == stripped.count("}"), f"braces balanced in {rel}")
    check(stripped.count("(") == stripped.count(")"), f"parens balanced in {rel}")

# 6. Single-module rule for the Xcode target: core + plugin sources
# compile into ONE module, so plugin files must NOT import AlohaCore
# (core symbols are visible without an import — importing it is the exact
# bug that broke the template's run #35). Plugin files that use host
# types must import GnoixPluginKit instead.
for name in os.listdir(os.path.join(ROOT, "Sources/YTPlaylistPlugin")):
    if not name.endswith(".swift"):
        continue
    text = open(os.path.join(ROOT, "Sources/YTPlaylistPlugin", name)).read()
    check("import AlohaCore" not in text, f"no import AlohaCore in plugin file {name}")
home = open(os.path.join(ROOT, "Sources/YTPlaylistPlugin/AlohaHomeView.swift")).read()
check("import GnoixPluginKit" in home, "AlohaHomeView imports GnoixPluginKit (GnoixModuleContext)")

# 7. local playback mounts with start detection (1.0.89) — a
# STRUCTURAL pin, not a runtime test: the plugin target and
# AVFoundation cannot run on Linux, so these checks only prove
# the wiring is present in the source. The local tails arm the
# same status KVO + 10 s start watchdog the network tails have
# (1.0.86); the old code mounted local items bare, so a dead
# cached file faked "playing" forever. The download source is
# sniffed by content, never by the URL string. Two 1.0.88
# approaches are explicitly forbidden here: the shared
# `mountItem` across all three tails (it touched every
# playback path and is a prime suspect for the reverted
# version's breakage), the startup `pruneDeadFiles` sweep
# (it deleted files from `DownloadsStore.init`), and ANY
# dead-file deletion at all — the first 1.0.89 draft's lazy
# tap-time `removeDeadSavedFile` was invented, with no
# Yingxia source, and is gone. Yingxia never deletes a
# present-but-dead file: `localSelection` only refuses to
# select it, and `forgetMissing` only forgets entries whose
# file is gone. A dead file stays listed; the tap just plays
# it over the network instead.
pvm = open(os.path.join(ROOT, "Sources/YTPlaylistPlugin/PlayerViewModel.swift")).read()
check("func startLocalFile(selection: (url: URL, candidate: DownloadCandidate, probe: DownloadProbe), track: PlaylistTrack, resumePosition: Double? = nil, run: Int)" in pvm,
      "startLocalFile takes the run")
check(pvm.count("observeItemStatus(item, run: run)") >= 3,
      "observeItemStatus armed in startLocalFile + both network tails")
check(pvm.count("armStartWatch(run: run)") >= 3,
      "start watchdog armed in startLocalFile + both network tails")
check("observeItemStatus(item, run: playGeneration)" in pvm,
      "observeItemStatus armed in playLocalFile")
check("armStartWatch(run: playGeneration)" in pvm,
      "start watchdog armed in playLocalFile")
check("sniffDownloadSource(url: stream.url, headers: stream.headers)" in pvm,
      "downloadSource sniffs non-YouTube addresses by content")
check("stream.url.pathExtension.lowercased() == \"m3u8\"" not in pvm,
      "URL-string .m3u8 classification is gone from downloadSource")
check("stream.url.absoluteString.contains(\".m3u8\")" not in pvm,
      "URL-string .m3u8 substring check is gone from downloadSource")
check("mountItem(" not in pvm,
      "no shared mountItem across playback tails")
check("pruneDeadFiles" not in pvm,
      "no startup dead-file sweep in the player")
store = open(os.path.join(ROOT, "Sources/YTPlaylistCore/DownloadsStore.swift")).read()
check("removeDeadSavedFile" not in store,
      "no invented tap-time dead-file deletion in DownloadsStore")
check("pruneDeadFiles" not in store,
      "no startup dead-file sweep in DownloadsStore")
check("removeDeadSavedFile" not in pvm,
      "no invented tap-time dead-file deletion in the player")

print()
if failures:
    print(f"{len(failures)} FAILURES")
    sys.exit(1)
print("all project checks passed")
