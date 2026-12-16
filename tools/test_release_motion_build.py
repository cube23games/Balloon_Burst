"""Exercise actual build-script arguments and manifest restoration without Flutter."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
from xml.etree import ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
KEY = "com.cube23.balloonburst.ReleaseTexturePolicy"
ANDROID = "{http://schemas.android.com/apk/res/android}"


def main():
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        (root / "tools").mkdir()
        for name in ("build_apk_with_network_retry.sh", "qa_render_backend_manifest.py",
                     "qa_render_surface_manifest.py", "qa_native_probe_manifest.py"):
            shutil.copyfile(ROOT / "tools" / name, root / "tools" / name)
        manifest = root / "android/app/src/main/AndroidManifest.xml"
        manifest.parent.mkdir(parents=True)
        original = (ROOT / "android/app/src/main/AndroidManifest.xml").read_bytes()
        manifest.write_bytes(original)
        subprocess.run(["git", "init", "-q"], cwd=root, check=True)
        subprocess.run(["git", "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                        "commit", "--allow-empty", "-qm", "fixture"], cwd=root, check=True)
        sha = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=root, text=True).strip()
        bin_dir = root / "bin"
        bin_dir.mkdir()
        mock = bin_dir / "flutter"
        mock.write_text("""#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
Path('captured.json').write_text(json.dumps(sys.argv[1:]))
Path('captured.xml').write_bytes(Path('android/app/src/main/AndroidManifest.xml').read_bytes())
sys.exit(int(os.environ.get('FIXTURE_FAIL', '0')))
""")
        mock.chmod(0o755)
        env = {**os.environ, "PATH": str(bin_dir) + os.pathsep + os.environ["PATH"],
               "RUNNER_TEMP": str(root), "GITHUB_SHA": sha, "GITHUB_RUN_ID": "123",
               "GITHUB_RUN_NUMBER": "7", "GITHUB_RUN_ATTEMPT": "1"}
        def run(mode, policy="enabled", fail=False):
            result = subprocess.run(["bash", "tools/build_apk_with_network_retry.sh", mode],
                                    cwd=root, env={**env, "BB_RELEASE_TEXTURE_POLICY": policy,
                                                   "FIXTURE_FAIL": "1" if fail else "0"},
                                    text=True, capture_output=True)
            assert result.returncode == (1 if fail else 0), result.stdout + result.stderr
            assert manifest.read_bytes() == original, "Source manifest not restored"
            args = json.loads((root / "captured.json").read_text())
            meta = {n.get(ANDROID + "name"): n.get(ANDROID + "value")
                    for n in ET.parse(root / "captured.xml").getroot().findall("application/meta-data")}
            return args, meta
        public, public_meta = run("public")
        assert public == ["build", "apk", "--release", "--build-number=7"], public
        assert public_meta[KEY] == "true"
        motion, motion_meta = run("qa-release-motion")
        expected = public + [
            "--dart-define=TJ45O_BUILD_COMMIT=" + sha,
            "--dart-define=TJ45O_BUILD_RUN_ID=123",
            "--dart-define=TJ45O_BUILD_RUN_NUMBER=7",
            "--dart-define=TJ45O_BUILD_RUN_ATTEMPT=1",
            "--dart-define=TJ45O_BUILD_VARIANT=qa-release-motion",
            "--dart-define=TJ45O_RELEASE_MOTION=true",
        ]
        assert motion == expected, motion
        assert motion_meta == public_meta, motion_meta
        aura, aura_meta = run("qa-release-motion-aura")
        assert aura == [arg.replace("TJ45O_BUILD_VARIANT=qa-release-motion",
                                   "TJ45O_BUILD_VARIANT=qa-release-motion-aura")
                        for arg in expected] + ["--dart-define=TJ45B_GLOW_AURA_V2=true"], aura
        assert aura_meta == motion_meta, aura_meta
        repaint, repaint_meta = run("qa-release-motion-repaint")
        assert repaint == [arg.replace("TJ45O_BUILD_VARIANT=qa-release-motion",
                                       "TJ45O_BUILD_VARIANT=qa-release-motion-repaint")
                           for arg in expected] + ["--dart-define=TJ45O_SCENE_REPAINT=true"], repaint
        assert repaint_meta == motion_meta
        _, repaint_rollback = run("qa-release-motion-repaint", "disabled")
        assert KEY not in repaint_rollback
        run("qa-release-motion-repaint", fail=True)
        _, aura_rollback = run("qa-release-motion-aura", "disabled")
        assert KEY not in aura_rollback
        run("qa-release-motion-aura", fail=True)
        _, rollback_meta = run("qa-release-motion", "disabled")
        assert KEY not in rollback_meta
        benchmark, benchmark_meta = run("qa-benchmark-texture")
        assert "--dart-define=TJ45O_RELEASE_MOTION=true" not in benchmark
        assert "--dart-define=TJ45O_BENCHMARK=true" in benchmark
        assert "--dart-define=TJ45B_GLOW_AURA_V2=true" in benchmark
        assert benchmark_meta["com.cube23.balloonburst.QaTextureView"] == "true"
        assert KEY not in benchmark_meta
        run("qa-release-motion", fail=True)
        legacy_aura, legacy_aura_meta = run("qa-aura-v2")
        assert legacy_aura == public + ["--dart-define=ENABLE_QA_AUTOTAP=true",
                                       "--dart-define=TJ45B_GLOW_AURA_V2=true"], legacy_aura
        assert KEY not in legacy_aura_meta
    print("PASS: public/motion exact flag isolation, aura-only and repaint-only deltas, benchmark control, rollback and failure restoration")


if __name__ == "__main__":
    main()
