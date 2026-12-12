#!/usr/bin/env python3
"""QA-only texture selection and fail-closed compiled manifest checks."""
import sys
import tempfile
from pathlib import Path
from xml.etree import ElementTree as ET
from qa_render_backend_manifest import ANDROID, compiled_value

KEY = "com.cube23.balloonburst.QaTextureView"
RELEASE_KEY = "com.cube23.balloonburst.ReleaseTexturePolicy"


def opt_in(path, key=KEY):
    text = path.read_text(encoding="utf-8")
    root = ET.fromstring(text)
    if len(root.findall("application")) != 1 or key in text or text.count("</application>") != 1:
        raise ValueError("Unexpected source manifest; refuse texture mutation")
    text = text.replace("</application>",
        f'<meta-data android:name="{key}" android:value="true" />\n    </application>')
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


def verify_release(mode, text):
    actual = compiled_value(text, RELEASE_KEY)
    if mode == "enabled":
        if actual is not True or compiled_value(text, KEY) is not None:
            raise ValueError("Release policy must be true and separate from QA texture override")
    elif mode == "disabled":
        if actual is not None:
            raise ValueError("Release policy must be absent")
    else:
        raise ValueError("Unknown release surface policy")
    print(f"PASS: compiled release surface policy {mode}, ReleaseTexturePolicy={actual}")


def self_test():
    base = "E: manifest (line=1)\n  E: application (line=2)\n"
    meta = (f'    E: meta-data (line=3)\n'
            f'      A: android:name(0x01010003)="{KEY}" (Raw: "{KEY}")\n'
            '      A: android:value(0x01010024)=(type 0x12)0xffffffff\n')
    verify("default", base)
    verify("textureView", base + meta)
    release = meta.replace(KEY, RELEASE_KEY)
    verify_release("enabled", base + release)
    verify_release("disabled", base + meta)
    for mode, invalid in [("enabled", base), ("disabled", base + release),
                          ("enabled", base + release + meta),
                          ("enabled", base + release.replace("0xffffffff", "0x0"))]:
        try:
            verify_release(mode, invalid)
        except ValueError:
            pass
        else:
            raise AssertionError("Invalid release surface policy accepted")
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
        path.write_text('<manifest xmlns:android="http://schemas.android.com/apk/res/android">'
                        '<application></application></manifest>')
        opt_in(path, RELEASE_KEY)
        node = ET.parse(path).getroot().find("application/meta-data")
        assert node.get(ANDROID + "name") == RELEASE_KEY
        assert node.get(ANDROID + "value") == "true"
    print("PASS: QA render surface manifest self-test")


if __name__ == "__main__":
    if sys.argv[1:] == ["self-test"]:
        self_test()
    elif len(sys.argv) == 3 and sys.argv[1] == "opt-in":
        opt_in(Path(sys.argv[2]))
    elif len(sys.argv) == 3 and sys.argv[1] == "release-opt-in":
        opt_in(Path(sys.argv[2]), RELEASE_KEY)
    elif len(sys.argv) == 4 and sys.argv[1] == "verify-release":
        verify_release(sys.argv[2], Path(sys.argv[3]).read_text(encoding="utf-8"))
    elif len(sys.argv) == 4 and sys.argv[1] == "verify":
        verify(sys.argv[2], Path(sys.argv[3]).read_text(encoding="utf-8"))
    else:
        raise SystemExit("Usage: self-test | opt-in MANIFEST | release-opt-in MANIFEST | verify MODE AAPT_DUMP | verify-release MODE AAPT_DUMP")
