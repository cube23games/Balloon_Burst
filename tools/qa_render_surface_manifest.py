#!/usr/bin/env python3
"""QA-only texture selection and fail-closed compiled manifest checks."""
import sys
import tempfile
from pathlib import Path
from xml.etree import ElementTree as ET
from qa_render_backend_manifest import ANDROID, compiled_value

KEY = "com.cube23.balloonburst.QaTextureView"


def opt_in(path):
    text = path.read_text(encoding="utf-8")
    root = ET.fromstring(text)
    if len(root.findall("application")) != 1 or KEY in text or text.count("</application>") != 1:
        raise ValueError("Unexpected source manifest; refuse texture mutation")
    text = text.replace("</application>",
        f'<meta-data android:name="{KEY}" android:value="true" />\n    </application>')
    ET.fromstring(text)
    path.write_text(text, encoding="utf-8")


def verify(mode, text):
    actual = compiled_value(text, KEY)
    if mode == "textureView":
        if actual is not True:
            raise ValueError("Texture APK lacks compiled true setting")
    elif mode == "default":
        if actual is not None:
            raise ValueError("Texture setting must be absent from other APKs")
    else:
        raise ValueError("Unknown surface configuration")
    print(f"PASS: compiled render surface {mode}, QaTextureView={actual}")


def self_test():
    base = "E: manifest (line=1)\n  E: application (line=2)\n"
    meta = (f'    E: meta-data (line=3)\n'
            f'      A: android:name(0x01010003)="{KEY}" (Raw: "{KEY}")\n'
            '      A: android:value(0x01010024)=(type 0x12)0xffffffff\n')
    verify("default", base)
    verify("textureView", base + meta)
    for mode, invalid in [
        ("default", base + meta), ("textureView", base),
        ("textureView", base + meta.replace("0xffffffff", "0x0")),
        ("textureView", base + meta + meta),
        ("textureView", base + meta.replace("(type 0x12)0xffffffff", '"true"')),
        ("textureView", base + "    E: activity (line=3)\n" + "\n".join("  " + x for x in meta.splitlines())),
        ("default", ""),
    ]:
        try:
            verify(mode, invalid)
        except ValueError:
            pass
        else:
            raise AssertionError("Invalid surface manifest accepted")
    with tempfile.TemporaryDirectory() as directory:
        path = Path(directory) / "AndroidManifest.xml"
        path.write_text('<manifest xmlns:android="http://schemas.android.com/apk/res/android">'
                        '<application></application></manifest>')
        opt_in(path)
        node = ET.parse(path).getroot().find("application/meta-data")
        assert node.get(ANDROID + "name") == KEY
        assert node.get(ANDROID + "value") == "true"
        try:
            opt_in(path)
        except ValueError:
            pass
        else:
            raise AssertionError("Duplicate opt-in accepted")
    print("PASS: QA render surface manifest self-test")


if __name__ == "__main__":
    if sys.argv[1:] == ["self-test"]:
        self_test()
    elif len(sys.argv) == 3 and sys.argv[1] == "opt-in":
        opt_in(Path(sys.argv[2]))
    elif len(sys.argv) == 4 and sys.argv[1] == "verify":
        verify(sys.argv[2], Path(sys.argv[3]).read_text(encoding="utf-8"))
    else:
        raise SystemExit("Usage: self-test | opt-in MANIFEST | verify MODE AAPT_DUMP")
