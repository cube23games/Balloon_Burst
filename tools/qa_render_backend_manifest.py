#!/usr/bin/env python3
"""QA-only manifest mutation and compiled-manifest verification.

A manifest opt-out is configuration evidence, not a runtime renderer ID.
The build script restores original manifest bytes with its exit trap.
"""
import re
import sys
import tempfile
from pathlib import Path
from xml.etree import ElementTree as ET

KEY = "io.flutter.embedding.android.EnableImpeller"
ANDROID = "{http://schemas.android.com/apk/res/android}"


def opt_out(path):
    text = path.read_text(encoding="utf-8")
    root = ET.fromstring(text)
    apps = root.findall("application")
    if len(apps) != 1 or any(
        m.get(ANDROID + "name") == KEY for m in apps[0].findall("meta-data")
    ) or text.count("</application>") != 1:
        raise ValueError("Unexpected source manifest; refuse opt-out mutation")
    tag = f'<meta-data android:name="{KEY}" android:value="false" />'
    text = text.replace("</application>", f"    {tag}\n    </application>")
    ET.fromstring(text)
    path.write_text(text, encoding="utf-8")


def compiled_value(text, key=KEY):
    # aapt dump xmltree lists each element and its typed attributes.
    # Require the exact application-level meta-data name and boolean value.
    stack = []
    blocks = []
    active = None
    for line in text.splitlines():
        elem = re.match(r"^(\s*)E: ([\w.-]+)\b", line)
        if elem:
            indent = len(elem.group(1))
            while stack and stack[-1][0] >= indent:
                stack.pop()
            active = None
            if elem.group(2) == "meta-data" and [e[1] for e in stack] == [
                "manifest", "application"
            ]:
                active = []
                blocks.append(active)
            stack.append((indent, elem.group(2)))
        elif active is not None:
            active.append(line.strip())
    found = []
    for block in blocks:
        name = re.compile(r'^A: android:name\(0x[0-9a-fA-F]+\)="'
                          + re.escape(key) + r'"(?:\s|$)')
        if not any(name.match(line) for line in block):
            continue
        values = [re.fullmatch(
            r"A: android:value\(0x[0-9a-fA-F]+\)=\(type 0x12\)0x([0-9a-fA-F]+)(?:\s.*)?",
            line) for line in block if line.startswith("A: android:value(")]
        if len(values) != 1 or values[0] is None:
            raise ValueError("Expected a typed boolean manifest value")
        found.append(int(values[0].group(1), 16) != 0)
    if len(found) > 1:
        raise ValueError("Duplicate application renderer settings")
    if key in text and not found:
        raise ValueError("Renderer setting exists but is not recognized")
    if not re.search(r"(?m)^\s*E: manifest\b", text) or not re.search(
        r"(?m)^\s*E: application\b", text
    ):
        raise ValueError("Missing manifest/application in aapt output")
    return found[0] if found else None


def verify(requested, text):
    actual = compiled_value(text)
    if requested == "default":
        if actual is False:
            raise ValueError("Default APK unexpectedly disables Impeller")
    elif requested == "impellerDisabled":
        if actual is not False:
            raise ValueError("Opt-out APK lacks compiled false setting")
    else:
        raise ValueError("Unknown requested renderer configuration")
    print(f"PASS: compiled manifest {requested}, EnableImpeller={actual}")


def self_test():
    base = "E: manifest (line=1)\n  E: application (line=2)\n"
    meta = (f'    E: meta-data (line=3)\n'
            f'      A: android:name(0x01010003)="{KEY}" (Raw: "{KEY}")\n'
            '      A: android:value(0x01010024)=(type 0x12)0x0\n')
    verify("default", base)
    verify("default", base + meta.replace("0x12)0x0", "0x12)0xffffffff"))
    verify("impellerDisabled", base + meta)
    for requested, invalid in [
        ("default", base + meta),
        ("impellerDisabled", base),
        ("impellerDisabled", base + meta + meta),
        ("impellerDisabled", base + meta.replace("(type 0x12)0x0", '"false"')),
        ("default", ""),
    ]:
        try:
            verify(requested, invalid)
        except ValueError:
            pass
        else:
            raise AssertionError("Invalid manifest accepted")
    with tempfile.TemporaryDirectory() as directory:
        path = Path(directory) / "AndroidManifest.xml"
        path.write_text('<manifest xmlns:android="http://schemas.android.com/apk/res/android">'
                        '<application></application></manifest>')
        opt_out(path)
        node = ET.parse(path).getroot().find("application/meta-data")
        assert node.get(ANDROID + "name") == KEY
        assert node.get(ANDROID + "value") == "false"
        try:
            opt_out(path)
        except ValueError:
            pass
        else:
            raise AssertionError("Duplicate opt-out accepted")
    print("PASS: QA renderer manifest self-test")


if __name__ == "__main__":
    if sys.argv[1:] == ["self-test"]:
        self_test()
    elif len(sys.argv) == 3 and sys.argv[1] == "opt-out":
        opt_out(Path(sys.argv[2]))
    elif len(sys.argv) == 4 and sys.argv[1] == "verify":
        verify(sys.argv[2], Path(sys.argv[3]).read_text(encoding="utf-8"))
    else:
        raise SystemExit("Usage: self-test | opt-out MANIFEST | verify MODE AAPT_DUMP")
