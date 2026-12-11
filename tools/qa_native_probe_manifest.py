#!/usr/bin/env python3
"""Declare a private native probe only in signed controlled benchmark APKs."""
import re
import sys
import tempfile
from pathlib import Path
from xml.etree import ElementTree as ET

NAME = "com.cube23.balloonburst.QaNativeGraphicsActivity"
ANDROID = "{http://schemas.android.com/apk/res/android}"


def add(path):
    source = path.read_text(encoding="utf-8")
    root = ET.fromstring(source)
    if len(root.findall("application")) != 1 or source.count("</application>") != 1:
        raise ValueError("Unexpected application manifest")
    if "QaNativeGraphicsActivity" in source:
        raise ValueError("Native probe must not be declared in baseline manifest")
    declaration = (
        f'    <activity android:name="{NAME}" android:exported="false"\n'
        '        android:hardwareAccelerated="true" android:screenOrientation="portrait"\n'
        '        android:theme="@android:style/Theme.Material.NoActionBar" />\n'
    )
    updated = source.replace("</application>", declaration + "    </application>")
    ET.fromstring(updated)
    path.write_text(updated, encoding="utf-8")


def verify(expected, dump):
    if expected not in ("absent", "private"):
        raise ValueError("Invalid expectation")
    stack = []
    blocks = []
    active = None
    for line in dump.splitlines():
        element = re.match(r"^(\s*)E: ([\w.-]+)\b", line)
        if element:
            indent = len(element.group(1))
            while stack and stack[-1][0] >= indent:
                stack.pop()
            active = None
            if element.group(2) == "activity" and [x[1] for x in stack] == [
                "manifest", "application"
            ]:
                active = []
                blocks.append(active)
            stack.append((indent, element.group(2)))
        elif active is not None:
            active.append(line.strip())
    if not re.search(r"(?m)^\s*E: application\b", dump):
        raise ValueError("Missing application in compiled manifest")
    names = re.compile(r'^A: android:name\(0x[0-9a-fA-F]+\)="'
                       + re.escape(NAME) + r'"(?:\s|$)')
    found = [block for block in blocks if any(names.match(x) for x in block)]
    if expected == "absent":
        if "QaNativeGraphicsActivity" in dump:
            raise ValueError("Unexpected native QA component")
    else:
        if len(found) != 1:
            raise ValueError("Expected one native QA Activity")
        for attr, value in (("exported", False), ("hardwareAccelerated", True)):
            values = [re.match(r"^A: android:" + attr +
                               r"\(0x[0-9a-fA-F]+\)=\(type 0x12\)0x([0-9a-fA-F]+)(?:\s|$)", x)
                      for x in found[0] if x.startswith("A: android:" + attr + "(")]
            if len(values) != 1 or not values[0] or (int(values[0].group(1), 16) != 0) != value:
                raise ValueError("Incorrect native QA " + attr)
    print("PASS: compiled native graphics component " + expected)


def self_test():
    base = "E: manifest (line=1)\n  E: application (line=2)\n"
    node = (f'    E: activity (line=3)\n      A: android:name(0x01010003)="{NAME}"\n'
            '      A: android:exported(0x01010010)=(type 0x12)0x0\n'
            '      A: android:hardwareAccelerated(0x010102d3)=(type 0x12)0xffffffff\n')
    verify("absent", base)
    verify("private", base + node)
    for expectation, invalid in [
        ("absent", base + node), ("private", base),
        ("private", base + node.replace("0x12)0x0", "0x12)0xffffffff")),
        ("private", base + node + node), ("private", ""),
    ]:
        try:
            verify(expectation, invalid)
        except ValueError:
            pass
        else:
            raise AssertionError("Invalid component accepted")
    with tempfile.TemporaryDirectory() as directory:
        path = Path(directory) / "AndroidManifest.xml"
        path.write_text('<manifest xmlns:android="http://schemas.android.com/apk/res/android">'
                        '<application></application></manifest>')
        add(path)
        activity = ET.parse(path).find("application/activity")
        assert activity.get(ANDROID + "name") == NAME
        assert activity.get(ANDROID + "exported") == "false"
        try:
            add(path)
        except ValueError:
            pass
        else:
            raise AssertionError("Duplicate native component accepted")
    print("PASS: native graphics manifest self-test")


if __name__ == "__main__":
    if sys.argv[1:] == ["self-test"]:
        self_test()
    elif len(sys.argv) == 3 and sys.argv[1] == "add":
        add(Path(sys.argv[2]))
    elif len(sys.argv) == 4 and sys.argv[1] == "verify":
        verify(sys.argv[2], Path(sys.argv[3]).read_text(encoding="utf-8"))
    else:
        raise SystemExit("Usage: self-test | add MANIFEST | verify MODE AAPT_DUMP")
