#!/usr/bin/env python3

import base64
import concurrent.futures
import fcntl
import hashlib
import os
from pathlib import Path
import plistlib
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import unittest


REPOSITORY = Path(__file__).resolve().parent.parent

# Resolve child python3 calls to the interpreter already running these tests
# when possible, avoiding a pyenv shim process launch per script helper call.
_PYTHON_BIN_DIR = Path(sys.executable).parent
if (_PYTHON_BIN_DIR / "python3").exists():
    os.environ["PATH"] = str(_PYTHON_BIN_DIR) + os.pathsep + os.environ["PATH"]

TEST_MESSAGE = "fixture-disk-image"
TEST_PUBLIC_KEY = "YLwQ19H61z4gE5jHGdvMaaA6cCLUqyGa060rOqyDJng="
TEST_WRONG_PUBLIC_KEY = "NEJLM7VIaGmlmjdaXiluh0dHuPq7WxaTdzZwTBkYqi0="
TEST_SIGNATURE = (
    "ANVQK/g7fLDRv8GY80nnflyAZRhPiiLvXo1rS1lnQ2d4VsGEdJZpLUou0H5zJDvE"
    "wDDgQX9VshrEfCoF5kYhCA=="
)
SOURCE_INFO = {
    "CFBundleShortVersionString": "26.11.22.1",
    "CFBundleVersion": "26.11.22.1",
    "SUFeedURL": "https://example.invalid/appcast.xml",
    "SUPublicEDKey": TEST_PUBLIC_KEY,
    "SUEnableAutomaticChecks": True,
    "SUAutomaticallyUpdate": False,
    "SUScheduledCheckInterval": 86400,
}


def write_executable(path, text):
    path.write_text(text)
    path.chmod(0o755)


def env_with_bin(bin_dir, **extra):
    return dict(
        os.environ,
        PATH=str(bin_dir) + os.pathsep + os.environ["PATH"],
        **extra,
    )


class ScriptFixtureTestCase(unittest.TestCase):
    fixture_prompt = "fixture system prompt\n"

    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="rusifikator-script-tests-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.scripts = self.root / "scripts"
        self.scripts.mkdir()
        for name in ("release-metadata.sh", "smoke-test-app.sh"):
            shutil.copy2(REPOSITORY / "scripts" / name, self.scripts / name)
        resources = self.root / "Sources/Rusifikator/Resources"
        resources.mkdir(parents=True)
        self.info_plist = resources / "Rusifikator-Info.plist"
        self.write_plist(self.info_plist, SOURCE_INFO)
        shutil.copy2(REPOSITORY / "Package.swift", self.root / "Package.swift")
        fixtures = self.root / "Tests/Fixtures"
        fixtures.mkdir(parents=True)
        (fixtures / "ExpectedSystemPrompt.txt").write_text(self.fixture_prompt)
        self.stub_swift_bin = self.root / "stub-swift-bin"
        self.stub_swift_bin.mkdir()
        write_executable(self.stub_swift_bin / "swift", "#!/bin/sh\nexit 0\n")
        self.real_swift = False

    def run_script(self, name, *arguments, env=None):
        if (
            name == "verify-release-artifacts.sh"
            and env is None
            and not self.real_swift
        ):
            env = env_with_bin(self.stub_swift_bin)
        return subprocess.run(
            ["/bin/zsh", str(self.scripts / name), *map(str, arguments)],
            cwd=self.root, env=env, text=True, capture_output=True, timeout=20,
        )

    @staticmethod
    def write_plist(path, values):
        path.write_bytes(plistlib.dumps(values))

    @staticmethod
    def read_plist(path):
        return plistlib.loads(path.read_bytes())

    def write_bundle_info(self, app, **overrides):
        values = self.read_plist(self.info_plist)
        values.update({
            "CFBundleIdentifier": "dev.gotacat.Rusifikator",
            "CFBundleDisplayName": "Русификатор",
            "CFBundleExecutable": "Rusifikator",
            "CFBundleIconFile": "Rusifikator.icns",
            "LSUIElement": True,
            "LSMinimumSystemVersion": "26.0",
        })
        values.update(overrides)
        self.write_plist(app / "Contents/Info.plist", values)

    @staticmethod
    def process_running(pid):
        result = subprocess.run(
            ["/bin/ps", "-p", str(pid), "-o", "stat="],
            text=True, capture_output=True,
        )
        state = result.stdout.strip()
        return result.returncode == 0 and bool(state) and not state.startswith("Z")

    def wait_not_running(self, pid, timeout=2):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if not self.process_running(pid):
                return True
            time.sleep(0.05)
        return not self.process_running(pid)


class ReleaseScriptTests(ScriptFixtureTestCase):
    dmg_name = "Rusifikator-26.11.22.1.dmg"

    @classmethod
    def setUpClass(cls):
        binaries = tempfile.TemporaryDirectory(prefix="rusifikator-stub-binaries-")
        cls.addClassCleanup(binaries.cleanup)
        cls.stub_binaries = {}
        source = b"int main(void) { return 0; }\n"
        for name, architecture in (
            ("arm64", "arm64"), ("x86_64", "x86_64"),
        ):
            binary = Path(binaries.name) / name
            subprocess.run(
                ["clang", "-arch", architecture, "-x", "c", "-", "-o", str(binary)],
                input=source, check=True, capture_output=True, timeout=30,
            )
            cls.stub_binaries[architecture] = binary

    def setUp(self):
        super().setUp()
        for name in (
            "release-checks.sh", "verify-release-artifacts.sh",
            "package-app.sh", "build-release-artifacts.sh", "make-dmg.sh",
        ):
            shutil.copy2(REPOSITORY / "scripts" / name, self.scripts / name)
        write_executable(self.scripts / "test-release-scripts.py", "#!/usr/bin/env python3\n")
        self.tools = self.root / ".build/artifacts/sparkle/Sparkle/bin"
        self.tools.mkdir(parents=True)
        write_executable(self.tools / "sign_update", f'''#!/bin/zsh
[[ "$1" == --verify && "$3" == '{TEST_SIGNATURE}' && "$(<"$2")" == '{TEST_MESSAGE}' ]]
''')

    def sign(self, app):
        result = subprocess.run(
            ["codesign", "--force", "--deep", "--sign", "-", "--timestamp=none", str(app)],
            text=True, capture_output=True, timeout=30,
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def new_bundle(self, name="Rusifikator", sign=True):
        app = self.root / "bundles" / f"{name}.app"
        contents = app / "Contents"
        framework = contents / "Frameworks/Sparkle.framework"
        (contents / "MacOS").mkdir(parents=True)
        (contents / "Resources").mkdir()
        (framework / "Versions/B/Resources").mkdir(parents=True)
        shutil.copyfile(self.stub_binaries["arm64"], contents / "MacOS/Rusifikator")
        (contents / "MacOS/Rusifikator").chmod(0o755)
        nested = framework / "Versions/B/Sparkle"
        shutil.copyfile(self.stub_binaries["arm64"], nested)
        nested.chmod(0o755)
        self.write_bundle_info(app)
        (contents / "Resources/SystemPrompt.txt").write_text(self.fixture_prompt)
        (contents / "Resources/Rusifikator.icns").write_bytes(b"fixture icon\n")
        (framework / "Versions/Current").symlink_to("B")
        (framework / "Sparkle").symlink_to("Versions/Current/Sparkle")
        (framework / "Resources").symlink_to("Versions/Current/Resources")
        self.write_plist(framework / "Versions/B/Resources/Info.plist", {
            "CFBundleIdentifier": "fixture.Sparkle",
            "CFBundleExecutable": "Sparkle",
            "CFBundlePackageType": "FMWK",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
        })
        if sign:
            self.sign(app)
        return app

    def run_static_smoke(self, app):
        return self.run_script(
            "smoke-test-app.sh", app,
            env=dict(os.environ, RUSIFIKATOR_SMOKE_STATIC_ONLY="1"),
        )

    def update_info(self, app, **changes):
        info = app / "Contents/Info.plist"
        values = self.read_plist(info)
        values.update(changes)
        self.write_plist(info, values)
        self.sign(app)

    def appcast_xml(self, directory, signature=TEST_SIGNATURE):
        length = (directory / self.dmg_name).stat().st_size
        url = (
            "https://github.com/xonika9/rusifikator-macos/releases/download/"
            "v26.11.22.1/Rusifikator-26.11.22.1.dmg"
        )
        return f'''<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Rusifikator</title>
    <link>https://github.com/xonika9/rusifikator-macos</link>
    <sparkle:releaseNotesLink>https://github.com/xonika9/rusifikator-macos/blob/main/CHANGELOG.md</sparkle:releaseNotesLink>
    <item>
      <title>Rusifikator 26.11.22.1</title>
      <sparkle:version>26.11.22.1</sparkle:version>
      <sparkle:shortVersionString>26.11.22.1</sparkle:shortVersionString>
      <enclosure url="{url}" length="{length}" type="application/octet-stream" sparkle:edSignature="{signature}" />
    </item>
  </channel>
</rss>
'''

    def write_checksums(self, directory, order=None):
        names = order or (self.dmg_name, "appcast.xml")
        paths = {
            self.dmg_name: directory / self.dmg_name,
            "appcast.xml": directory / "appcast.xml",
        }
        (directory / "SHA256SUMS").write_text("".join(
            hashlib.sha256(paths[name].read_bytes()).hexdigest() + "  " + name + "\n"
            for name in names
        ))

    def write_appcast(self, directory, xml):
        (directory / "appcast.xml").write_text(xml)
        self.write_checksums(directory)

    def make_artifacts(self, directory, signature=TEST_SIGNATURE):
        directory.mkdir(parents=True, exist_ok=True)
        (directory / self.dmg_name).write_text(TEST_MESSAGE)
        self.write_appcast(directory, self.appcast_xml(directory, signature=signature))
        return directory

    def make_downloaded(self, name="downloaded", **kwargs):
        return self.make_artifacts(self.root / name, **kwargs)

    def run_verify(self, *arguments, env=None):
        return self.run_script("verify-release-artifacts.sh", *arguments, env=env)

    def assert_verification_succeeds(self, *arguments, env=None):
        result = self.run_verify(*arguments, env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return result

    def assert_verification_fails(self, reason, *arguments, env=None):
        result = self.run_verify(*arguments, env=env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(reason, result.stderr)
        return result

    def artifact_modes(self):
        local = self.root / "dist/release"
        downloaded = self.root / "downloaded release"
        self.make_artifacts(local)
        (local / "RELEASE_NOTES.md").write_text("Fixture notes\n")
        self.make_artifacts(downloaded)
        return (
            ("local", local, ()),
            ("downloaded", downloaded, (downloaded,)),
        )

    def assert_verification_fails_in_both_modes(self, mutate, reason):
        for mode, directory, arguments in self.artifact_modes():
            with self.subTest(mode=mode):
                mutate(directory)
                self.assert_verification_fails(reason, *arguments)

    def prepare_release_check_repo(self, swift_script="#!/bin/sh\nexit 0\n",
                                   write_changelog=True):
        subprocess.run(["git", "init", "-q", str(self.root)], check=True)
        if write_changelog:
            (self.root / "CHANGELOG.md").write_text("## 26.11.22.1 — 2026-11-22\n\nFixture notes.\n")
        fake_bin = self.root / "bin"
        fake_bin.mkdir(exist_ok=True)
        write_executable(fake_bin / "swift", swift_script)
        for name in (
            "test-system-prompt.sh", "package-app.sh", "smoke-test-app.sh",
            "build-release-artifacts.sh",
        ):
            write_executable(self.scripts / name, "#!/bin/sh\nexit 0\n")
        return fake_bin

    def test_secret_scan_reports_files_without_disclosing_matching_text(self):
        build_marker = self.root / "build-ran"
        fake_bin = self.prepare_release_check_repo(swift_script='#!/bin/sh\ntouch "$BUILD_MARKER"\nexit 0\n')
        candidate = self.root / "candidate.txt"
        candidate.write_text("")
        subprocess.run(["git", "add", "candidate.txt"], cwd=self.root, check=True)
        env = env_with_bin(fake_bin, BUILD_MARKER=str(build_marker))
        for marker in (
            "sk-" + "A" * 24,
            "sk-proj-" + "A" * 24,
            "sk-ant-" + "B" * 24,
            "ghp_" + "B" * 24,
            "github_pat_" + "C" * 24,
            "-----BEGIN RSA " + "PRIVATE KEY-----",
        ):
            with self.subTest(prefix=marker[:3]):
                candidate.write_text(marker + "\n")
                result = self.run_script("release-checks.sh", env=env)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("candidate.txt", result.stderr)
                self.assertNotIn(marker, result.stdout + result.stderr)
                self.assertFalse(build_marker.exists())
        candidate.write_text("ordinary text\n")
        result = self.run_script("release-checks.sh", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue(build_marker.exists())

        build_marker.unlink()
        write_executable(fake_bin / "git", "#!/bin/sh\necho 'untrusted scanner diagnostic' >&2\nexit 2\n")
        result = self.run_script("release-checks.sh", env=env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("exit 2", result.stderr)
        self.assertNotIn("untrusted scanner diagnostic", result.stdout + result.stderr)
        self.assertFalse(build_marker.exists())

    def test_untracked_source_and_research_are_scanned_but_demo_and_ignored_pass(self):
        (self.root / ".gitignore").write_text(".build/\ndist/\n")
        build_marker = self.root / "build-ran"
        fake_bin = self.prepare_release_check_repo(swift_script='#!/bin/sh\ntouch "$BUILD_MARKER"\nexit 0\n')
        env = env_with_bin(fake_bin, BUILD_MARKER=str(build_marker))
        demo = self.root / "docs/research/2026-07-30-transcript-cleaner/interface-prototype.html"
        demo.parent.mkdir(parents=True)
        demo.write_text('<input value="' + "sk-" + "demo-not-a-real-key" + '">\n')
        subprocess.run(["git", "add", str(demo.relative_to(self.root))], cwd=self.root, check=True)
        (self.root / ".build").mkdir(exist_ok=True)
        (self.root / ".build/leak.txt").write_text("sk-" + "D" * 24 + "\n")
        (self.root / "dist").mkdir(exist_ok=True)
        (self.root / "dist/leak.txt").write_text("ghp_" + "E" * 24 + "\n")

        result = self.run_script("release-checks.sh", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue(build_marker.exists())

        for path_text in (
            "Sources/Rusifikator/NewFile.swift",
            "docs/research/2026-12-15-new/notes.md",
        ):
            with self.subTest(path=path_text):
                path = self.root / path_text
                path.parent.mkdir(parents=True, exist_ok=True)
                marker = "sk-proj-" + "F" * 24
                path.write_text(marker + "\n")
                build_marker.unlink(missing_ok=True)
                result = self.run_script("release-checks.sh", env=env)
                path.unlink()
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(path_text, result.stderr)
                self.assertNotIn(marker, result.stdout + result.stderr)
                self.assertFalse(build_marker.exists())

    def test_release_script_test_failure_blocks_continuation(self):
        build_marker = self.root / "build-ran"
        fake_bin = self.prepare_release_check_repo(swift_script='#!/bin/sh\ntouch "$BUILD_MARKER"\nexit 0\n')
        write_executable(
            self.scripts / "test-release-scripts.py",
            "#!/usr/bin/env python3\nimport sys\nsys.exit(7)\n",
        )
        result = self.run_script(
            "release-checks.sh",
            env=env_with_bin(fake_bin, BUILD_MARKER=str(build_marker)),
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(build_marker.exists())

    def test_release_script_regression_stage_runs_once(self):
        fake_bin = self.prepare_release_check_repo()
        counter = self.root / "release-tests-runs.txt"
        (self.scripts / "test-release-scripts.py").write_text(
            "#!/usr/bin/env python3\n"
            "from pathlib import Path\n"
            f"counter = Path({str(counter)!r})\n"
            "with counter.open('a') as stream:\n"
            "    stream.write('run\\n')\n"
        )
        result = self.run_script("release-checks.sh", env=env_with_bin(fake_bin))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(counter.read_text().splitlines(), ["run"])

    def check_version(self, short, canonical, heading):
        values = plistlib.loads(self.info_plist.read_bytes())
        values.update(CFBundleShortVersionString=short, CFBundleVersion=canonical)
        self.info_plist.write_bytes(plistlib.dumps(values))
        (self.root / "CHANGELOG.md").write_text(heading + "\n\nFixture notes.\n")
        return self.run_release_checks()

    def run_release_checks(self, extra_env=None):
        fake_bin = self.prepare_release_check_repo(write_changelog=False)
        env = env_with_bin(fake_bin)
        if extra_env:
            env.update(extra_env)
        return self.run_script("release-checks.sh", env=env)

    def test_release_checks_forces_live_smoke_test_when_static_only_inherited(self):
        fake_bin = self.prepare_release_check_repo(write_changelog=True)
        marker = self.root / "smoke-static-only.marker"
        write_executable(
            self.scripts / "smoke-test-app.sh",
            f'#!/bin/zsh\nprint -r -- "${{RUSIFIKATOR_SMOKE_STATIC_ONLY:-unset}}" > "{marker}"\n',
        )
        env = env_with_bin(fake_bin, RUSIFIKATOR_SMOKE_STATIC_ONLY="1")
        result = self.run_script("release-checks.sh", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(marker.read_text().strip(), "0")

    def test_release_checks_guards_only_runs_static_guards_without_build_version_or_smoke(self):
        ran = self.root / "ran.log"
        fake_bin = self.prepare_release_check_repo(
            swift_script=f'#!/bin/sh\necho swift >> "{ran}"\nexit 9\n',
            write_changelog=False,
        )
        write_executable(
            self.scripts / "test-release-scripts.py",
            f'#!/usr/bin/env python3\nfrom pathlib import Path\nwith Path({str(ran)!r}).open("a") as f: f.write("release-tests\\n")\n',
        )
        write_executable(
            self.scripts / "test-system-prompt.sh",
            f'#!/bin/sh\necho system-prompt >> "{ran}"\nexit 0\n',
        )
        for name in ("package-app.sh", "smoke-test-app.sh", "build-release-artifacts.sh"):
            write_executable(
                self.scripts / name,
                f'#!/bin/sh\necho {name} >> "{ran}"\nexit 9\n',
            )
        env = env_with_bin(fake_bin)
        result = self.run_script("release-checks.sh", "--guards-only", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(ran.read_text().splitlines(), ["release-tests", "system-prompt"])

        # Secret scan still blocks in --guards-only mode.
        leak = self.root / "untracked-leak.txt"
        marker = "sk-proj-" + "Z" * 24
        leak.write_text(marker + "\n")
        ran.unlink()
        result = self.run_script("release-checks.sh", "--guards-only", env=env)
        leak.unlink()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("untracked-leak.txt", result.stderr)
        self.assertNotIn(marker, result.stdout + result.stderr)
        self.assertFalse(ran.exists())

        # System prompt failure still blocks in --guards-only mode.
        write_executable(self.scripts / "test-system-prompt.sh", "#!/bin/sh\necho prompt drift >&2\nexit 1\n")
        result = self.run_script("release-checks.sh", "--guards-only", env=env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("prompt drift", result.stderr)

    def test_release_checks_rejects_unknown_flags(self):
        ran = self.root / "ran.log"
        fake_bin = self.prepare_release_check_repo(write_changelog=True)
        write_executable(
            self.scripts / "test-release-scripts.py",
            f'#!/usr/bin/env python3\nfrom pathlib import Path\nPath({str(ran)!r}).write_text("ran\\n")\n',
        )
        env = env_with_bin(fake_bin)
        for bad_args in (("--unknown",), ("--guards-only", "extra"), ("positional",)):
            with self.subTest(args=bad_args):
                result = self.run_script("release-checks.sh", *bad_args, env=env)
                self.assertEqual(result.returncode, 2)
                self.assertIn("Usage:", result.stderr)
                self.assertFalse(ran.exists())

    def test_run_with_timeout_propagates_status_and_validates_seconds(self):
        def call(snippet):
            return subprocess.run(
                ["/bin/zsh", "-c", f'source "{self.scripts / "release-metadata.sh"}"; {snippet}'],
                cwd=self.root, text=True, capture_output=True, timeout=20,
            )

        ok = call("run_with_timeout 5 probe /usr/bin/true")
        self.assertEqual(ok.returncode, 0, ok.stderr)

        fail = call('run_with_timeout 5 probe /bin/sh -c "exit 7"')
        self.assertEqual(fail.returncode, 7, fail.stderr)

        for bad in ("0", "-3", "abc"):
            with self.subTest(seconds=bad):
                res = call(f"run_with_timeout {bad} probe /usr/bin/true")
                self.assertEqual(res.returncode, 125, res.stderr)
                self.assertIn("positive integer", res.stderr)

    def test_run_with_timeout_kills_process_group_on_timeout(self):
        pids_dir = self.root / "timeout-pids"
        pids_dir.mkdir()
        spawner = self.root / "spawn-hang.py"
        write_executable(spawner, f'''#!/usr/bin/env python3
import os, subprocess, sys, time
from pathlib import Path
out = Path({str(pids_dir)!r})
grandchild = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(60)"])
(out / "child.pid").write_text(str(os.getpid()))
(out / "grandchild.pid").write_text(str(grandchild.pid))
time.sleep(60)
''')
        started = time.monotonic()
        result = subprocess.run(
            [
                "/bin/zsh", "-c",
                f'source "{self.scripts / "release-metadata.sh"}"; run_with_timeout 1 hang-probe "{spawner}"',
            ],
            cwd=self.root, text=True, capture_output=True, timeout=20,
        )
        elapsed = time.monotonic() - started
        self.assertEqual(result.returncode, 124, result.stdout + result.stderr)
        self.assertIn("Timed out waiting for hang-probe after 1s", result.stderr)
        self.assertIn("Keychain", result.stderr)
        self.assertLess(elapsed, 10.0)
        for name in ("child.pid", "grandchild.pid"):
            pid = int((pids_dir / name).read_text().strip())
            self.assertFalse(self.process_running(pid), f"{name} ({pid}) survived timeout")

    def test_run_with_timeout_kills_process_group_on_sigterm_and_sigint(self):
        for sig in (signal.SIGTERM, signal.SIGINT):
            with self.subTest(signal=sig.name):
                pids_dir = self.root / f"sig-pids-{sig.name}"
                pids_dir.mkdir()
                spawner = self.root / f"spawn-sig-{sig.name}.py"
                write_executable(spawner, f'''#!/usr/bin/env python3
import os, subprocess, sys, time
from pathlib import Path
out = Path({str(pids_dir)!r})
grandchild = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(60)"])
(out / "child.pid").write_text(str(os.getpid()))
(out / "grandchild.pid").write_text(str(grandchild.pid))
time.sleep(60)
''')
                with subprocess.Popen(
                    [
                        "/bin/zsh", "-c",
                        f'source "{self.scripts / "release-metadata.sh"}"; run_with_timeout 20 sig-probe "{spawner}"',
                    ],
                    cwd=self.root,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE,
                    text=True,
                    start_new_session=True,
                ) as proc:
                    deadline = time.monotonic() + 10
                    while time.monotonic() < deadline:
                        if (pids_dir / "grandchild.pid").exists():
                            break
                        time.sleep(0.05)
                    self.assertTrue((pids_dir / "grandchild.pid").exists(), "spawner did not start")
                    child_pid = int((pids_dir / "child.pid").read_text().strip())
                    grandchild_pid = int((pids_dir / "grandchild.pid").read_text().strip())
                    os.killpg(proc.pid, sig)
                    proc.wait(timeout=10)
                    self.assertNotEqual(proc.returncode, 0)
                wait_deadline = time.monotonic() + 5
                while time.monotonic() < wait_deadline and (
                    self.process_running(child_pid) or self.process_running(grandchild_pid)
                ):
                    time.sleep(0.05)
                self.assertFalse(self.process_running(child_pid), f"child {child_pid} survived {sig.name}")
                self.assertFalse(self.process_running(grandchild_pid), f"grandchild {grandchild_pid} survived {sig.name}")

    def test_sparkle_commands_honor_keychain_timeout(self):
        # 1) generate_appcast timeout in build-release-artifacts.sh
        write_executable(self.tools / "generate_appcast", "#!/bin/sh\nsleep 30\n")
        write_executable(self.scripts / "make-dmg.sh", '''#!/bin/zsh
source "${0:A:h}/release-metadata.sh"
print -r -- fixture-disk-image > "$dmg_path"
''')
        (self.root / "CHANGELOG.md").write_text("## 26.11.22.1 — 2026-11-22\n\nFixture notes.\n")
        env = dict(os.environ, RUSIFIKATOR_KEYCHAIN_TIMEOUT_SECONDS="1")
        build_result = self.run_script("build-release-artifacts.sh", env=env)
        self.assertEqual(build_result.returncode, 124, build_result.stdout + build_result.stderr)
        self.assertIn("Timed out waiting for generate_appcast after 1s", build_result.stderr)

        # 2) sign_update timeout in verify-release-artifacts.sh
        downloaded = self.make_artifacts(self.root / "downloaded-timeout")
        write_executable(self.tools / "sign_update", "#!/bin/sh\nsleep 30\n")
        verify_result = self.run_script("verify-release-artifacts.sh", downloaded, env=env)
        self.assertEqual(verify_result.returncode, 124, verify_result.stdout + verify_result.stderr)
        self.assertIn("Timed out waiting for sign_update after 1s", verify_result.stderr)

    def test_calendar_version_is_accepted_only_when_fields_and_changelog_agree(self):
        for version, date in (("26.11.22.1", "2026-11-22"), ("27.1.5.12", "2027-01-05")):
            with self.subTest(version=version):
                result = self.check_version(version, version, f"## {version} — {date}")
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        for short, canonical, date, message in (
            ("1.6", "1.6.0", "2026-11-22", "YY.M.D.N"),
            ("26.01.5.1", "26.01.5.1", "2026-01-05", "YY.M.D.N"),
            ("26.11.22.0", "26.11.22.0", "2026-11-22", "YY.M.D.N"),
            ("26.2.30.1", "26.2.30.1", "2026-02-30", "valid date"),
            ("26.11.22", "26.11.22.1", "2026-11-22", "disagree"),
            ("26.11.22.1", "26.11.22.1", "2026-11-21", "CHANGELOG.md"),
        ):
            with self.subTest(short=short, canonical=canonical, date=date):
                result = self.check_version(short, canonical, f"## {canonical} — {date}")
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)

    def test_build_release_artifacts_rejects_bad_changelog_before_touching_artifacts(self):
        write_executable(self.tools / "generate_appcast", '''#!/bin/zsh
print '<appcast/>' > "${@: -1}/appcast.xml"
''')
        write_executable(self.scripts / "make-dmg.sh", '''#!/bin/zsh
source "${0:A:h}/release-metadata.sh"
print -r -- fixture-disk-image > "$dmg_path"
''')
        write_executable(
            self.scripts / "verify-release-artifacts.sh", "#!/bin/sh\nexit 0\n"
        )
        artifacts = self.root / "dist/release"

        (self.root / "CHANGELOG.md").write_text(
            "## Unreleased\n\nUnreleased notes.\n\n"
            "## 26.11.22.1 — 2026-11-22\n\nFixture release notes.\n\n"
            "## 26.11.21.1 — 2026-11-21\n\nOlder notes.\n"
        )
        result = self.run_script("build-release-artifacts.sh")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        notes = (artifacts / "RELEASE_NOTES.md").read_text()
        self.assertIn("Fixture release notes.", notes)
        self.assertNotIn("Older notes.", notes)
        self.assertNotIn("Unreleased", notes)

        cases = (
            ("lookalike", "## 26x11x22x1 — 2026-11-22\n\nLookalike notes.\n", "CHANGELOG.md"),
            (
                "duplicate",
                "## 26.11.22.1 — 2026-11-22\n\nFirst.\n\n"
                "## 26.11.22.1 — 2026-11-22\n\nSecond.\n",
                "duplicate",
            ),
            ("wrong date", "## 26.11.22.1 — 2026-11-21\n\nWrong date notes.\n", "2026-11-22"),
            ("missing", "## 26.11.21.1 — 2026-11-21\n\nOlder notes.\n", "CHANGELOG.md"),
            (
                "empty",
                "## 26.11.22.1 — 2026-11-22\n\n"
                "## 26.11.21.1 — 2026-11-21\n\nOlder notes.\n",
                "empty",
            ),
        )
        for name, changelog, message in cases:
            with self.subTest(name=name):
                shutil.rmtree(artifacts, ignore_errors=True)
                artifacts.mkdir(parents=True)
                sentinel = artifacts / "sentinel.txt"
                sentinel.write_text("keep me\n")
                (self.root / "CHANGELOG.md").write_text(changelog)
                result = self.run_script("build-release-artifacts.sh")
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)
                self.assertEqual(sentinel.read_text(), "keep me\n")
                self.assertEqual(sorted(p.name for p in artifacts.iterdir()), ["sentinel.txt"])

    def test_next_version_continues_todays_sequence(self):
        shutil.copy2(REPOSITORY / "scripts/next-version.sh", self.scripts)
        git = ["git", "-C", str(self.root), "-c", "user.name=t", "-c", "user.email=t@example.invalid"]
        subprocess.run(["git", "init", "-q", str(self.root)], check=True)
        subprocess.run(git + ["commit", "-q", "--allow-empty", "-m", "t"], check=True)
        fake_bin = self.root / "bin"
        fake_bin.mkdir()
        write_executable(
            fake_bin / "date", '#!/bin/sh\n[ "$TZ" = UTC ] && echo 26.11.2\n')
        env = env_with_bin(fake_bin)

        def next_version():
            result = self.run_script("next-version.sh", env=env)
            self.assertEqual(result.returncode, 0, result.stderr)
            return result.stdout.strip()

        for tag in ("v1.5.0", "v26.11.1.4", "v26.11.22.7"):
            subprocess.run(git + ["tag", tag], check=True)
        self.assertEqual(next_version(), "26.11.2.1")
        for tag in ("v26.11.2.9", "v26.11.2.10"):
            subprocess.run(git + ["tag", tag], check=True)
        self.assertEqual(next_version(), "26.11.2.11")

    def test_missing_signature_tool_blocks_verification(self):
        artifacts = self.make_artifacts(self.root / "dist/release")
        (artifacts / "RELEASE_NOTES.md").write_text("Fixture notes\n")
        (self.tools / "sign_update").unlink()
        self.assert_verification_fails("sign_update")

    def test_signature_is_verified_against_the_trusted_public_key(self):
        self.real_swift = True
        downloaded = self.make_downloaded("downloaded")
        self.assert_verification_succeeds(downloaded)

        values = self.read_plist(self.info_plist)
        values["SUPublicEDKey"] = TEST_WRONG_PUBLIC_KEY
        self.write_plist(self.info_plist, values)
        self.assert_verification_fails("SUPublicEDKey", downloaded)

    def test_missing_public_key_verifier_blocks_verification(self):
        downloaded = self.make_downloaded("downloaded")
        fake_bin = self.root / "bin"
        fake_bin.mkdir()
        os.symlink(sys.executable, fake_bin / "python3")
        self.assert_verification_fails("swift", downloaded, env=dict(os.environ, PATH=str(fake_bin)))

    def test_secret_scan_rejects_private_key_candidates_without_disclosing_them(self):
        for label, secret in (
            ("32-byte", base64.b64encode(bytes(range(32))).decode()),
            ("96-byte", base64.b64encode(bytes(range(96))).decode()),
            ("assigned-32-byte", "KEY=" + base64.b64encode(bytes(range(32))).decode()),
            ("assigned-96-byte", "KEY=" + base64.b64encode(bytes(range(96))).decode()),
        ):
            for location in ("appcast", "release-notes"):
                with self.subTest(label=label, location=location):
                    directory = self.root / f"downloaded-{label}-{location}"
                    self.make_artifacts(directory)
                    if location == "appcast":
                        appcast = directory / "appcast.xml"
                        appcast.write_text(appcast.read_text() + f"<!-- {secret} -->\n")
                        self.write_checksums(directory)
                        artifact_name = "appcast.xml"
                    else:
                        (directory / "RELEASE_NOTES.md").write_text(
                            f"Fixture notes\n{secret}\n"
                        )
                        artifact_name = "RELEASE_NOTES.md"
                    result = self.assert_verification_fails(artifact_name, directory)
                    self.assertNotIn(secret.removeprefix("KEY="), result.stdout + result.stderr)

    def test_secret_scan_allows_public_key_and_checksums(self):
        downloaded = self.make_downloaded("downloaded")
        (downloaded / "RELEASE_NOTES.md").write_text(
            f"Fixture notes\nSUPublicEDKey: {TEST_PUBLIC_KEY}\n"
        )
        self.assert_verification_succeeds(downloaded)

    def test_invalid_downloaded_signature_is_rejected(self):
        self.real_swift = True
        downloaded = self.make_downloaded("downloaded", signature="invalid-signature")
        self.assert_verification_fails("signature", downloaded)

    def test_runner_errors_are_not_reported_as_signature_mismatch(self):
        downloaded = self.make_artifacts(self.root / "downloaded-runner-error")
        result = self.assert_verification_fails(
            "positive integer", downloaded,
            env=dict(os.environ, RUSIFIKATOR_KEYCHAIN_TIMEOUT_SECONDS="0"),
        )
        self.assertNotIn("does not match the published signature", result.stderr)

        write_executable(self.tools / "sign_update", "#!/nonexistent/interpreter\n")
        result = self.assert_verification_fails(
            "Could not run the signature verifier sign_update", downloaded
        )
        self.assertNotIn("does not match the published signature", result.stderr)

    def test_signal_exit_and_child_125_are_not_misdiagnosed(self):
        downloaded = self.make_artifacts(self.root / "downloaded-verifier-exit")
        for code, forbidden in (
            (130, "does not match the published signature"),
            (125, "Could not run the signature verifier sign_update"),
        ):
            with self.subTest(code=code):
                write_executable(self.tools / "sign_update", f"#!/bin/sh\nexit {code}\n")
                result = self.run_verify(downloaded)
                self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertNotIn(forbidden, result.stderr)

    def test_downloaded_checksums_are_checked(self):
        downloaded = self.make_downloaded("downloaded")
        (downloaded / "appcast.xml").write_text(
            (downloaded / "appcast.xml").read_text() + "<!-- changed after hashing -->\n"
        )
        self.assert_verification_fails("Checksums", downloaded)

    def test_default_verification_still_requires_local_notes(self):
        artifacts = self.make_artifacts(self.root / "dist/release")
        notes = artifacts / "RELEASE_NOTES.md"
        notes.write_text("Fixture notes\n")
        self.assert_verification_succeeds()
        notes.unlink()
        self.assert_verification_fails("Release notes")

    def assert_static_smoke_fails(self, app, *messages):
        result = self.run_static_smoke(app)
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("Static checks passed", result.stdout)
        for message in messages:
            self.assertIn(message, result.stderr)
        return result

    def assert_static_smoke_passes(self, app):
        result = self.run_static_smoke(app)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("Static checks passed", result.stdout)
        return result

    def test_bundle_static_checks_accept_valid_fixture(self):
        self.assert_static_smoke_passes(self.new_bundle())

    def test_bundle_rejects_missing_package_resource(self):
        app = self.new_bundle("missing-resource", sign=False)
        (app / "Contents/Resources/SystemPrompt.txt").unlink()
        self.sign(app)
        self.assert_static_smoke_fails(app, "Package.swift", "missing SystemPrompt.txt")

    def test_bundle_rejects_private_files_and_sparkle_headers(self):
        private_paths = (
            "Contents/Frameworks/Sparkle.framework/Versions/B/Resources/.claude/skills/release/SKILL.md",
            "Contents/Frameworks/Sparkle.framework/Versions/B/Resources/.agents/skills/release/SKILL.md",
        )
        for index, relative in enumerate(private_paths):
            with self.subTest(private=relative):
                app = self.new_bundle(f"private-{index}", sign=False)
                injected = app / relative
                injected.parent.mkdir(parents=True)
                injected.write_text("private\n")
                self.sign(app)
                self.assert_static_smoke_fails(
                    app, "private file", ".claude" if ".claude" in relative else ".agents"
                )
        with self.subTest(header=True):
            app = self.new_bundle("header", sign=False)
            header = app / "Contents/Frameworks/Sparkle.framework/Versions/B/Headers/Sparkle.h"
            header.parent.mkdir(parents=True)
            header.write_text("// fixture header\n")
            self.sign(app)
            self.assert_static_smoke_fails(app, "Sparkle header", "Headers")

    def test_bundle_rejects_non_arm64_binaries(self):
        for name, relative in (
            ("main", "Contents/MacOS/Rusifikator"),
            ("nested", "Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle"),
        ):
            with self.subTest(binary=name):
                app = self.new_bundle(f"architecture-{name}", sign=False)
                binary = app / relative
                shutil.copyfile(self.stub_binaries["x86_64"], binary)
                binary.chmod(0o755)
                self.sign(app)
                self.assert_static_smoke_fails(app, "arm64", "x86_64")

    def test_bundle_rejects_broken_or_unsafe_symlinks(self):
        outside = self.root / "outside-target"
        outside.write_text("outside\n")
        for name, target, message in (
            ("broken", "Missing", "broken"),
            ("absolute", "/tmp", "relative"),
            ("escaping", "../../../../../outside-target", "escapes"),
        ):
            with self.subTest(symlink=name):
                app = self.new_bundle(f"symlink-{name}")
                link = app / "Contents/Frameworks/Sparkle.framework/Resources"
                link.unlink()
                link.symlink_to(target)
                self.assert_static_smoke_fails(app, "symlink", message)

    def test_bundle_rejects_invalid_signature(self):
        app = self.new_bundle("bad-signature")
        icon = app / "Contents/Resources/Rusifikator.icns"
        icon.write_bytes(icon.read_bytes() + b"tampered")
        result = self.run_static_smoke(app)
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("Static checks passed", result.stdout)

    def test_bundle_rejects_mutated_sparkle_fields(self):
        cases = (
            ("feed-insecure", {"SUFeedURL": "http://insecure.invalid/appcast.xml"},
             ("SUFeedURL", "HTTPS")),
            ("feed-mismatch", {"SUFeedURL": "https://other.invalid/appcast.xml"},
             ("SUFeedURL", "does not match")),
            ("key-short", {"SUPublicEDKey": "fixture-public-key"},
             ("SUPublicEDKey", "32-byte", "base64")),
            ("key-invalid-base64", {"SUPublicEDKey": "!" * 43 + "="},
             ("SUPublicEDKey", "32-byte")),
            ("key-wrong-length", {"SUPublicEDKey": base64.b64encode(bytes(31)).decode()},
             ("SUPublicEDKey", "32-byte")),
            ("key-mismatch", {"SUPublicEDKey": base64.b64encode(b"\x01" * 32).decode()},
             ("SUPublicEDKey", "does not match")),
            ("automatic-checks", {"SUEnableAutomaticChecks": False},
             ("SUEnableAutomaticChecks", "true")),
            ("automatic-update", {"SUAutomaticallyUpdate": True},
             ("SUAutomaticallyUpdate", "false")),
            ("check-interval", {"SUScheduledCheckInterval": 60},
             ("SUScheduledCheckInterval", "does not match")),
            ("check-interval-zero", {"SUScheduledCheckInterval": 0},
             ("SUScheduledCheckInterval", "positive integer")),
        )
        for name, changes, messages in cases:
            with self.subTest(field=name):
                app = self.new_bundle(f"sparkle-{name}", sign=False)
                self.update_info(app, **changes)
                self.assert_static_smoke_fails(app, *messages)

    def test_varied_xml_formatting_and_checksum_order_pass_in_both_modes(self):
        for mode, directory, arguments in self.artifact_modes():
            length = (directory / self.dmg_name).stat().st_size
            formatted = f"""<?xml version='1.0' encoding='UTF-8'?>
<rss version='2.0'
     xmlns:sparkle='http://www.andymatuschak.org/xml-namespaces/sparkle'>
  <channel>
    <link>
      https://github.com/xonika9/rusifikator-macos
    </link>
    <item>
      <sparkle:shortVersionString>
        26.11.22.1
      </sparkle:shortVersionString>
      <sparkle:version>26.11.22.1</sparkle:version>
      <enclosure
        type='application/octet-stream'
        sparkle:edSignature='{TEST_SIGNATURE}'
        length='{length}'
        url='https://github.com/xonika9/rusifikator-macos/releases/download/v26.11.22.1/Rusifikator-26.11.22.1.dmg' />
    </item>
  </channel>
</rss>
"""
            self.write_appcast(directory, formatted)
            for order in (
                (self.dmg_name, "appcast.xml"),
                ("appcast.xml", self.dmg_name),
            ):
                with self.subTest(mode=mode, order=order):
                    self.write_checksums(directory, order=order)
                    self.assert_verification_succeeds(*arguments)

    def test_fields_split_across_two_items_are_rejected(self):
        def mutate(directory):
            xml = self.appcast_xml(directory).replace(
                "<enclosure ",
                "</item>\n    <item>\n      <enclosure ",
                1,
            )
            self.write_appcast(directory, xml)

        self.assert_verification_fails_in_both_modes(mutate, "exactly one update <item>")

    def test_false_match_inside_xml_comment_is_rejected(self):
        def mutate(directory):
            xml = self.appcast_xml(directory).replace(
                "<sparkle:version>26.11.22.1</sparkle:version>",
                "<!-- <sparkle:version>26.11.22.1</sparkle:version> -->\n"
                "      <sparkle:version>26.11.1.1</sparkle:version>",
                1,
            )
            self.write_appcast(directory, xml)

        self.assert_verification_fails_in_both_modes(mutate, "does not describe version 26.11.22.1")

    def test_malformed_appcast_xml_is_rejected(self):
        def mutate(directory):
            xml = self.appcast_xml(directory).replace("</channel>", "", 1)
            self.write_appcast(directory, xml)

        self.assert_verification_fails_in_both_modes(mutate, "not valid XML")

    def test_plain_http_links_are_rejected(self):
        def mutate_download(directory):
            xml = self.appcast_xml(directory).replace('url="https://', 'url="http://', 1)
            self.write_appcast(directory, xml)

        def mutate_release_notes(directory):
            xml = self.appcast_xml(directory).replace(
                "<sparkle:releaseNotesLink>https://",
                "<sparkle:releaseNotesLink>http://",
                1,
            )
            self.write_appcast(directory, xml)

        for label, mutate in (
            ("download", mutate_download),
            ("release notes", mutate_release_notes),
        ):
            with self.subTest(link=label):
                self.assert_verification_fails_in_both_modes(mutate, "plain HTTP address")

    def test_enclosure_url_and_byte_length_must_match_exactly(self):
        def mutate_url(directory):
            xml = self.appcast_xml(directory).replace(
                "/v26.11.22.1/Rusifikator-26.11.22.1.dmg",
                "/v26.11.22.2/Rusifikator-26.11.22.2.dmg",
                1,
            )
            self.write_appcast(directory, xml)

        def mutate_length(directory):
            length = (directory / self.dmg_name).stat().st_size
            xml = self.appcast_xml(directory).replace(f'length="{length}"', f'length="{length + 1}"', 1)
            self.write_appcast(directory, xml)

        for label, mutate, reason in (
            ("url", mutate_url, "does not point at"),
            ("length", mutate_length, "does not match disk image size"),
        ):
            with self.subTest(field=label):
                self.assert_verification_fails_in_both_modes(mutate, reason)

    def test_two_matching_enclosures_are_rejected(self):
        def mutate(directory):
            xml = self.appcast_xml(directory)
            start = xml.index("<enclosure ")
            end = xml.index("/>", start) + 2
            enclosure = xml[start:end]
            self.write_appcast(directory, xml.replace(enclosure, enclosure + "\n      " + enclosure, 1))

        self.assert_verification_fails_in_both_modes(mutate, "exactly one enclosure; found 2")

    def test_checksum_set_must_contain_exactly_the_expected_entries_in_both_modes(self):
        def without(name):
            def mutate(directory):
                checksums = directory / "SHA256SUMS"
                lines = checksums.read_text().splitlines()
                checksums.write_text("".join(
                    line + "\n" for line in lines if not line.endswith("  " + name)
                ))
            return mutate

        def extra(directory):
            checksums = directory / "SHA256SUMS"
            checksums.write_text(checksums.read_text() + "0" * 64 + "  extra.txt\n")

        def duplicate(directory):
            checksums = directory / "SHA256SUMS"
            lines = checksums.read_text().splitlines()
            checksums.write_text("\n".join(lines + [lines[0]]) + "\n")

        def malformed(directory):
            checksums = directory / "SHA256SUMS"
            lines = checksums.read_text().splitlines()
            lines[0] = "not-a-checksum  " + self.dmg_name
            checksums.write_text("\n".join(lines) + "\n")

        def wrong_digest(directory):
            checksums = directory / "SHA256SUMS"
            lines = checksums.read_text().splitlines()
            _, name = lines[0].split("  ", 1)
            lines[0] = "0" * 64 + "  " + name
            checksums.write_text("\n".join(lines) + "\n")

        for label, mutate, reason in (
            ("missing appcast", without("appcast.xml"), "missing an entry for: appcast.xml"),
            ("missing dmg", without(self.dmg_name), "missing an entry for: " + self.dmg_name),
            ("extra", extra, "unexpected extra entry: extra.txt"),
            ("duplicate", duplicate, "duplicate entry for: " + self.dmg_name),
            ("malformed", malformed, "malformed entry on line 1"),
            ("wrong digest", wrong_digest, "Checksums do not match the artifacts"),
        ):
            with self.subTest(case=label):
                self.assert_verification_fails_in_both_modes(mutate, reason)

    def test_checksum_entries_are_validated_before_shasum_runs(self):
        fake_bin = self.root / "fake-bin"
        fake_bin.mkdir()
        marker = self.root / "shasum-ran"
        write_executable(fake_bin / "shasum", f"#!/bin/sh\ntouch '{marker}'\nexit 0\n")
        env = env_with_bin(fake_bin)
        for mode, directory, arguments in self.artifact_modes():
            with self.subTest(mode=mode):
                (directory / "SHA256SUMS").write_text("not a checksum line\n")
                self.assert_verification_fails("malformed entry on line 1", *arguments, env=env)
                self.assertFalse(marker.exists())

    def prepare_package_fixture(self, include_autoupdate=True):
        shutil.copy2(REPOSITORY / "Package.swift", self.root / "Package.swift")
        fixtures = self.root / "Tests/Fixtures"
        fixtures.mkdir(parents=True, exist_ok=True)
        (fixtures / "ExpectedSystemPrompt.txt").write_text("fixture system prompt\n")
        resources = self.root / "Sources/Rusifikator/Resources"
        (resources / "SystemPrompt.txt").write_text("fixture system prompt\n")
        (resources / "Rusifikator.icns").write_bytes(b"fixture icon\n")
        info = plistlib.loads(self.info_plist.read_bytes())
        info.update({
            "CFBundleIdentifier": "dev.gotacat.Rusifikator",
            "CFBundleDisplayName": "Русификатор",
            "CFBundleExecutable": "Rusifikator",
            "CFBundleIconFile": "Rusifikator.icns",
            "LSUIElement": True,
            "LSMinimumSystemVersion": "26.0",
        })
        self.info_plist.write_bytes(plistlib.dumps(info))

        release_bin = self.root / "fake-release-bin"
        release_bin.mkdir(parents=True, exist_ok=True)
        app_exe = release_bin / "Rusifikator"
        shutil.copyfile(self.stub_binaries["arm64"], app_exe)
        app_exe.chmod(0o755)

        sparkle = release_bin / "Sparkle.framework"
        version_b = sparkle / "Versions/B"
        (version_b / "Resources").mkdir(parents=True)
        (version_b / "Headers").mkdir()
        (version_b / "Headers/Sparkle.h").write_text("// header\n")
        sparkle_bin = version_b / "Sparkle"
        shutil.copyfile(self.stub_binaries["arm64"], sparkle_bin)
        sparkle_bin.chmod(0o755)
        (version_b / "Resources/Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": "org.sparkle-project.Sparkle",
            "CFBundleExecutable": "Sparkle",
            "CFBundlePackageType": "FMWK",
            "CFBundleShortVersionString": "2.9.4",
            "CFBundleVersion": "2040",
        }))

        def write_helper_bundle(bundle_path, bundle_id, executable_name, package_type):
            (bundle_path / "Contents/MacOS").mkdir(parents=True)
            exe = bundle_path / "Contents/MacOS" / executable_name
            shutil.copyfile(self.stub_binaries["arm64"], exe)
            exe.chmod(0o755)
            (bundle_path / "Contents/Info.plist").write_bytes(plistlib.dumps({
                "CFBundleIdentifier": bundle_id,
                "CFBundleExecutable": executable_name,
                "CFBundlePackageType": package_type,
                "CFBundleShortVersionString": "2.9.4",
                "CFBundleVersion": "2040",
            }))

        write_helper_bundle(
            version_b / "XPCServices/Downloader.xpc",
            "org.sparkle-project.DownloaderService",
            "Downloader",
            "XPC!",
        )
        write_helper_bundle(
            version_b / "XPCServices/Installer.xpc",
            "org.sparkle-project.InstallerLauncher",
            "Installer",
            "XPC!",
        )
        write_helper_bundle(
            version_b / "Updater.app",
            "org.sparkle-project.Sparkle.Updater",
            "Updater",
            "APPL",
        )

        if include_autoupdate:
            autoupdate = version_b / "Autoupdate"
            shutil.copyfile(self.stub_binaries["arm64"], autoupdate)
            autoupdate.chmod(0o755)
            entitlements = self.root / "autoupdate.entitlements"
            entitlements.write_bytes(plistlib.dumps({
                "com.apple.application-identifier": "org.sparkle-project.Sparkle.Autoupdate",
            }))
            subprocess.run(
                [
                    "codesign", "--force", "--sign", "-", "--timestamp=none",
                    "--entitlements", str(entitlements), str(autoupdate),
                ],
                check=True, capture_output=True, text=True, timeout=30,
            )

        (sparkle / "Versions/Current").symlink_to("B")
        (sparkle / "Sparkle").symlink_to("Versions/Current/Sparkle")
        (sparkle / "Resources").symlink_to("Versions/Current/Resources")
        (sparkle / "Headers").symlink_to("Versions/Current/Headers")

        fake_bin = self.root / "pkg-bin"
        fake_bin.mkdir(exist_ok=True)
        write_executable(
            fake_bin / "swift",
            f'''#!/bin/sh
if [ "$*" = "build -c release --show-bin-path" ]; then
  echo "{release_bin}"
  exit 0
fi
if [ "$*" = "build -c release" ]; then
  exit 0
fi
echo "unexpected swift args: $*" >&2
exit 1
''',
        )
        return fake_bin

    def test_package_app_signs_inner_to_outer_and_preserves_autoupdate_entitlement(self):
        fake_bin = self.prepare_package_fixture()
        result = self.run_script("package-app.sh", env=env_with_bin(fake_bin))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

        app = self.root / "dist/Rusifikator.app"
        verify = subprocess.run(
            ["codesign", "--verify", "--deep", "--strict", "--verbose=2", str(app)],
            text=True, capture_output=True, timeout=30,
        )
        self.assertEqual(verify.returncode, 0, verify.stdout + verify.stderr)

        sparkle = app / "Contents/Frameworks/Sparkle.framework/Versions/B"
        autoupdate = sparkle / "Autoupdate"
        ent = subprocess.run(
            ["codesign", "-d", "--entitlements", "-", "--xml", str(autoupdate)],
            text=True, capture_output=True, timeout=30,
        )
        self.assertEqual(ent.returncode, 0, ent.stdout + ent.stderr)
        parsed = plistlib.loads(ent.stdout.encode("utf-8"))
        self.assertEqual(
            parsed.get("com.apple.application-identifier"),
            "org.sparkle-project.Sparkle.Autoupdate",
        )

        for helper in (
            sparkle / "XPCServices/Downloader.xpc",
            sparkle / "XPCServices/Installer.xpc",
            sparkle / "Updater.app",
            autoupdate,
        ):
            with self.subTest(helper=helper.name):
                dv = subprocess.run(
                    ["codesign", "-dv", str(helper)],
                    text=True, capture_output=True, timeout=30,
                )
                self.assertEqual(dv.returncode, 0, dv.stderr)
                self.assertIn("runtime", dv.stderr)

    def test_package_app_never_uses_deep_signing_and_supports_developer_id_identity(self):
        fake_bin = self.prepare_package_fixture()
        log_path = self.root / "codesign-calls.log"
        write_executable(
            fake_bin / "codesign",
            f'''#!/usr/bin/env python3
import json, os, sys
with open({str(log_path)!r}, "a") as handle:
    handle.write(json.dumps(sys.argv[1:]) + "\\n")
''',
        )
        write_executable(self.scripts / "smoke-test-app.sh", "#!/bin/sh\nexit 0\n")

        import json
        for label, identity, expect_timestamp, expect_outer_runtime in (
            ("adhoc", None, "--timestamp=none", False),
            ("devid", "Developer ID Application: Fixture (TEAM123456)", "--timestamp", True),
        ):
            with self.subTest(mode=label):
                log_path.unlink(missing_ok=True)
                env = env_with_bin(fake_bin)
                if identity is None:
                    env.pop("RUSIFIKATOR_SIGN_IDENTITY", None)
                else:
                    env["RUSIFIKATOR_SIGN_IDENTITY"] = identity
                result = self.run_script("package-app.sh", env=env)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

                calls = [json.loads(line) for line in log_path.read_text().splitlines()]
                self.assertEqual(len(calls), 7)
                sign_calls, verify_call = calls[:6], calls[6]

                expected_suffixes = [
                    "Versions/B/XPCServices/Downloader.xpc",
                    "Versions/B/XPCServices/Installer.xpc",
                    "Versions/B/Updater.app",
                    "Versions/B/Autoupdate",
                    "Frameworks/Sparkle.framework",
                    "Rusifikator.app",
                ]
                for call, suffix in zip(sign_calls, expected_suffixes):
                    self.assertNotIn("--deep", call)
                    self.assertIn("--force", call)
                    self.assertIn("--sign", call)
                    self.assertEqual(call[call.index("--sign") + 1], identity or "-")
                    self.assertIn(expect_timestamp, call)
                    self.assertTrue(call[-1].endswith(suffix), (call[-1], suffix))

                # All four Sparkle helpers get hardened runtime; Autoupdate preserves entitlements.
                for helper_call in sign_calls[:4]:
                    self.assertIn("--options", helper_call)
                    self.assertEqual(helper_call[helper_call.index("--options") + 1], "runtime")
                self.assertIn("--preserve-metadata=entitlements", sign_calls[3])

                for outer_call in sign_calls[4:]:
                    if expect_outer_runtime:
                        self.assertIn("--options", outer_call)
                        self.assertEqual(outer_call[outer_call.index("--options") + 1], "runtime")
                    else:
                        self.assertNotIn("--options", outer_call)

                self.assertEqual(verify_call[:4], ["--verify", "--deep", "--strict", "--verbose=2"])

    def test_package_app_fails_when_sparkle_helper_is_missing(self):
        fake_bin = self.prepare_package_fixture(include_autoupdate=False)
        result = self.run_script("package-app.sh", env=env_with_bin(fake_bin))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Sparkle helper is missing", result.stderr)
        self.assertIn("Autoupdate", result.stderr)

    def test_package_app_replaces_bundle_safely_and_cleans_up_staging(self):
        fake_bin = self.prepare_package_fixture()
        write_executable(self.scripts / "smoke-test-app.sh", "#!/bin/sh\nexit 0\n")
        dist = self.root / "dist"
        app = dist / "Rusifikator.app"
        app.mkdir(parents=True)
        sentinel = app / "sentinel.txt"
        sentinel.write_text("old bundle\n")
        dist_resolved = str(dist.resolve())
        app_resolved = str(app.resolve())

        mv_log = self.root / "mv-calls.log"
        write_executable(
            fake_bin / "mv",
            f'''#!/usr/bin/env python3
import json, os, subprocess, sys
args = sys.argv[1:]
with open({str(mv_log)!r}, "a") as handle:
    handle.write(json.dumps(args) + "\\n")
mode = os.environ.get("FAIL_MV_MODE", "")
if len(args) == 2:
    src, dst = args
    if mode == "replace" and ".rusifikator-package." in src and not src.endswith(".previous") and dst == {app_resolved!r}:
        print("simulated replacement failure", file=sys.stderr)
        sys.exit(1)
    if mode == "backup" and src == {app_resolved!r} and ".rusifikator-package." in dst:
        print("simulated backup failure", file=sys.stderr)
        sys.exit(1)
res = subprocess.run(["/bin/mv", *args])
sys.exit(res.returncode)
''',
        )

        import json
        for mode in ("replace", "backup"):
            with self.subTest(fail_mode=mode):
                mv_log.unlink(missing_ok=True)
                result = self.run_script(
                    "package-app.sh",
                    env=env_with_bin(fake_bin, FAIL_MV_MODE=mode),
                )
                self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertEqual(sentinel.read_text(), "old bundle\n")
                self.assertEqual(sorted(p.name for p in dist.iterdir()), ["Rusifikator.app"])
                calls = [json.loads(line) for line in mv_log.read_text().splitlines()]
                self.assertTrue(calls)
                for src, dst in calls:
                    if ".rusifikator-package." in src:
                        self.assertTrue(src.startswith(dist_resolved + "/.rusifikator-package."))
                    if ".rusifikator-package." in dst:
                        self.assertTrue(dst.startswith(dist_resolved + "/.rusifikator-package."))

        # Normal replacement succeeds and leaves no staging/backup directories behind.
        result = self.run_script("package-app.sh", env=env_with_bin(fake_bin))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse(sentinel.exists())
        self.assertTrue((app / "Contents/MacOS/Rusifikator").is_file())
        self.assertEqual(sorted(p.name for p in dist.iterdir()), ["Rusifikator.app"])

    def test_package_app_rejects_substring_arch_match_when_thinning(self):
        fake_bin = self.prepare_package_fixture()
        write_executable(
            fake_bin / "lipo",
            '''#!/usr/bin/env python3
import subprocess, sys
args = sys.argv[1:]
if len(args) == 2 and args[0] == "-archs":
    target = args[1]
    if target.endswith("/Contents/MacOS/Rusifikator"):
        print("arm64")
        sys.exit(0)
    if target.endswith("/Versions/B/Sparkle"):
        print("arm64e x86_64")
        sys.exit(0)
    sys.exit(1)
res = subprocess.run(["/usr/bin/lipo", *args])
sys.exit(res.returncode)
''',
        )
        result = self.run_script("package-app.sh", env=env_with_bin(fake_bin))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("No arm64 slice in", result.stderr)
        self.assertIn("Sparkle", result.stderr)

    def test_package_app_preserves_file_mode_when_thinning_sparkle(self):
        import stat
        fake_bin = self.prepare_package_fixture()
        sparkle_bin = self.root / "fake-release-bin/Sparkle.framework/Versions/B/Sparkle"
        fat_bin = self.root / "sparkle-fat"
        subprocess.run(
            [
                "/usr/bin/lipo", "-create",
                str(self.stub_binaries["arm64"]),
                str(self.stub_binaries["x86_64"]),
                "-output", str(fat_bin),
            ],
            check=True, capture_output=True, text=True, timeout=30,
        )
        shutil.copyfile(fat_bin, sparkle_bin)
        sparkle_bin.chmod(0o751)

        result = self.run_script("package-app.sh", env=env_with_bin(fake_bin))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

        packaged_sparkle = self.root / "dist/Rusifikator.app/Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle"
        archs = subprocess.run(
            ["/usr/bin/lipo", "-archs", str(packaged_sparkle)],
            check=True, capture_output=True, text=True, timeout=30,
        ).stdout.strip()
        self.assertEqual(archs, "arm64")
        self.assertEqual(stat.S_IMODE(packaged_sparkle.stat().st_mode), 0o751)

    def prepare_make_dmg_fixture(self):
        app = self.root / "dist/Rusifikator.app"
        app.mkdir(parents=True, exist_ok=True)
        (app / "marker.txt").write_text("fixture app\n")
        tmp_dir = self.root / "tmp"
        tmp_dir.mkdir(exist_ok=True)
        fake_bin = self.root / "dmg-bin"
        fake_bin.mkdir(exist_ok=True)
        log_path = self.root / "hdiutil-calls.log"
        ready_marker = self.root / "hdiutil-ready.marker"
        release_dir = self.root / "dist/release"
        dmg_path = release_dir / self.dmg_name

        write_executable(
            fake_bin / "hdiutil",
            f'''#!/usr/bin/env python3
import json, os, sys, time
from pathlib import Path

args = sys.argv[1:]
mode = os.environ.get("FAKE_HDIUTIL_MODE", "ok")
log_path = Path({str(log_path)!r})
ready_marker = Path({str(ready_marker)!r})
dmg_path = Path({str(dmg_path)!r})

subcmd = args[0] if args else ""
out_path = Path(args[-1]) if args else Path()
existing = dmg_path.read_text() if dmg_path.exists() else None
record = {{
    "subcmd": subcmd,
    "args": args,
    "existing_dmg": existing,
}}

if subcmd == "create":
    src = Path(args[args.index("-srcfolder") + 1])
    app_marker = src / "Rusifikator.app/marker.txt"
    apps_link = src / "Applications"
    record["staging_has_app"] = app_marker.is_file() and app_marker.read_text() == "fixture app\\n"
    record["staging_has_applications_link"] = (
        apps_link.is_symlink() and os.readlink(apps_link) == "/Applications"
    )
    if mode in ("fail_create", "hang_create"):
        out_path.write_text("partial dmg\\n")
    else:
        out_path.write_text("new dmg payload\\n")
    record["temp_exists"] = out_path.is_file()
    with log_path.open("a") as handle:
        handle.write(json.dumps(record) + "\\n")
    if mode == "fail_create":
        print("simulated hdiutil create failure", file=sys.stderr)
        sys.exit(1)
    if mode == "hang_create":
        ready_marker.write_text("ready\\n")
        time.sleep(30)
    sys.exit(0)

if subcmd == "verify":
    record["temp_exists"] = out_path.is_file()
    with log_path.open("a") as handle:
        handle.write(json.dumps(record) + "\\n")
    if mode == "hang_verify":
        ready_marker.write_text("ready\\n")
        time.sleep(30)
    if mode == "fail_verify":
        print("simulated hdiutil verify failure", file=sys.stderr)
        sys.exit(1)
    sys.exit(0 if out_path.is_file() else 1)

print(f"unexpected hdiutil args: {{args}}", file=sys.stderr)
sys.exit(2)
''',
        )
        return fake_bin, tmp_dir, log_path, ready_marker, release_dir, dmg_path

    def test_make_dmg_builds_verifies_and_replaces_atomically_without_leftovers(self):
        import json
        fake_bin, tmp_dir, log_path, _, release_dir, dmg_path = self.prepare_make_dmg_fixture()
        env = env_with_bin(fake_bin, TMPDIR=str(tmp_dir))

        result = self.run_script("make-dmg.sh", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn(f"Built {dmg_path.resolve()}", result.stdout)
        self.assertEqual(dmg_path.read_text(), "new dmg payload\n")
        self.assertEqual(sorted(p.name for p in release_dir.iterdir()), [self.dmg_name])
        self.assertEqual(list(tmp_dir.iterdir()), [])

        calls = [json.loads(line) for line in log_path.read_text().splitlines()]
        self.assertEqual([c["subcmd"] for c in calls], ["create", "verify"])
        create_call, verify_call = calls
        self.assertTrue(create_call["staging_has_app"])
        self.assertTrue(create_call["staging_has_applications_link"])
        self.assertTrue(create_call["temp_exists"])
        self.assertTrue(verify_call["temp_exists"])

        create_args = create_call["args"]
        self.assertEqual(create_args[create_args.index("-volname") + 1], "Русификатор 26.11.22.1")
        self.assertEqual(create_args[create_args.index("-fs") + 1], "HFS+")
        self.assertEqual(create_args[create_args.index("-format") + 1], "ULMO")
        self.assertIn("-quiet", create_args)
        staging = Path(create_args[create_args.index("-srcfolder") + 1])
        self.assertEqual(staging.parent.resolve(), tmp_dir.resolve())

        temp_dmg = Path(create_args[-1])
        self.assertNotEqual(temp_dmg, dmg_path.resolve())
        self.assertEqual(temp_dmg.name, self.dmg_name)
        self.assertEqual(temp_dmg.parent.parent, release_dir.resolve())
        self.assertEqual(verify_call["args"], ["verify", "-quiet", str(temp_dmg)])

        # Replacing an existing DMG leaves the old file intact until verify succeeds.
        log_path.unlink()
        dmg_path.write_text("previous valid dmg\n")
        result = self.run_script("make-dmg.sh", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        calls = [json.loads(line) for line in log_path.read_text().splitlines()]
        self.assertEqual([c["existing_dmg"] for c in calls], ["previous valid dmg\n", "previous valid dmg\n"])
        self.assertEqual(dmg_path.read_text(), "new dmg payload\n")
        self.assertEqual(sorted(p.name for p in release_dir.iterdir()), [self.dmg_name])
        self.assertEqual(list(tmp_dir.iterdir()), [])

    def test_make_dmg_preserves_existing_dmg_and_cleans_up_on_hdiutil_failure(self):
        import json
        fake_bin, tmp_dir, log_path, _, release_dir, dmg_path = self.prepare_make_dmg_fixture()
        release_dir.mkdir(parents=True, exist_ok=True)
        for mode, expected_subcmds in (
            ("fail_create", ["create"]),
            ("fail_verify", ["create", "verify"]),
        ):
            with self.subTest(mode=mode):
                log_path.unlink(missing_ok=True)
                dmg_path.write_text("previous valid dmg\n")
                env = env_with_bin(fake_bin, TMPDIR=str(tmp_dir), FAKE_HDIUTIL_MODE=mode)
                result = self.run_script("make-dmg.sh", env=env)
                self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                calls = [json.loads(line) for line in log_path.read_text().splitlines()]
                self.assertEqual([c["subcmd"] for c in calls], expected_subcmds)
                self.assertTrue(all(c["temp_exists"] for c in calls))
                self.assertTrue(all(c["args"][-1] != str(dmg_path.resolve()) for c in calls))
                self.assertEqual(dmg_path.read_text(), "previous valid dmg\n")
                self.assertEqual(sorted(p.name for p in release_dir.iterdir()), [self.dmg_name])
                self.assertEqual(list(tmp_dir.iterdir()), [])

    def test_make_dmg_cleans_up_and_preserves_dmg_on_signal(self):
        fake_bin, tmp_dir, log_path, ready_marker, release_dir, dmg_path = self.prepare_make_dmg_fixture()
        release_dir.mkdir(parents=True, exist_ok=True)
        cases = (
            (signal.SIGTERM, "hang_create"),
            (signal.SIGINT, "hang_create"),
            (signal.SIGHUP, "hang_create"),
            (signal.SIGTERM, "hang_verify"),
            (signal.SIGINT, "hang_verify"),
        )
        for sig, mode in cases:
            with self.subTest(signal=sig.name, mode=mode):
                log_path.unlink(missing_ok=True)
                ready_marker.unlink(missing_ok=True)
                dmg_path.write_text("previous valid dmg\n")
                env = env_with_bin(fake_bin, TMPDIR=str(tmp_dir), FAKE_HDIUTIL_MODE=mode)
                with subprocess.Popen(
                    ["/bin/zsh", str(self.scripts / "make-dmg.sh")],
                    cwd=self.root,
                    env=env,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE,
                    text=True,
                    start_new_session=True,
                ) as proc:
                    deadline = time.monotonic() + 10
                    while time.monotonic() < deadline and not ready_marker.exists():
                        time.sleep(0.05)
                    self.assertTrue(ready_marker.exists(), f"hdiutil did not start for {mode}")
                    self.assertTrue(list(tmp_dir.glob("rusifikator-dmg.*")))
                    self.assertTrue(list(release_dir.glob(".rusifikator-dmg.*")))
                    os.killpg(proc.pid, sig)
                    proc.wait(timeout=10)
                    self.assertEqual(proc.returncode, 128 + sig)
                self.assertEqual(dmg_path.read_text(), "previous valid dmg\n")
                self.assertEqual(sorted(p.name for p in release_dir.iterdir()), [self.dmg_name])
                self.assertEqual(list(tmp_dir.iterdir()), [])

    def test_build_release_artifacts_cleans_up_temp_files_on_failure(self):
        write_executable(
            self.scripts / "make-dmg.sh",
            '''#!/bin/zsh
source "${0:A:h}/release-metadata.sh"
print -r -- fixture-disk-image > "$dmg_path"
''',
        )
        (self.root / "CHANGELOG.md").write_text("## 26.11.22.1 — 2026-11-22\n\nFixture notes.\n")
        artifacts = self.root / "dist/release"
        sparkle_notes = artifacts / "Rusifikator-26.11.22.1.md"
        old_updates = artifacts / "old_updates"
        notes_seen = self.root / "notes-seen.marker"

        cases = (
            ("exit-error", 1, "exit 1", "5"),
            ("missing-appcast", 1, "exit 0", "5"),
            ("timeout", 124, "sleep 30", "1"),
        )
        for label, expected_code, tail, timeout_seconds in cases:
            with self.subTest(case=label):
                notes_seen.unlink(missing_ok=True)
                write_executable(
                    self.tools / "generate_appcast",
                    f'''#!/bin/zsh
release_dir="${{@: -1}}"
[[ -f "$release_dir/Rusifikator-26.11.22.1.md" ]] && print seen > "{notes_seen}"
mkdir -p "$release_dir/old_updates"
print stale > "$release_dir/old_updates/stale.dmg"
{tail}
''',
                )
                env = dict(os.environ, RUSIFIKATOR_KEYCHAIN_TIMEOUT_SECONDS=timeout_seconds)
                result = self.run_script("build-release-artifacts.sh", env=env)
                self.assertEqual(result.returncode, expected_code, result.stdout + result.stderr)
                self.assertTrue(notes_seen.exists(), "generate_appcast should see sparkle notes while running")
                self.assertFalse(sparkle_notes.exists())
                self.assertFalse(old_updates.exists())

    def test_build_release_artifacts_cleans_up_temp_files_on_signal(self):
        write_executable(
            self.scripts / "make-dmg.sh",
            '''#!/bin/zsh
source "${0:A:h}/release-metadata.sh"
print -r -- fixture-disk-image > "$dmg_path"
''',
        )
        (self.root / "CHANGELOG.md").write_text("## 26.11.22.1 — 2026-11-22\n\nFixture notes.\n")
        artifacts = self.root / "dist/release"
        sparkle_notes = artifacts / "Rusifikator-26.11.22.1.md"
        old_updates = artifacts / "old_updates"
        ready_marker = self.root / "appcast-ready.marker"

        write_executable(
            self.tools / "generate_appcast",
            f'''#!/bin/zsh
release_dir="${{@: -1}}"
mkdir -p "$release_dir/old_updates"
print stale > "$release_dir/old_updates/stale.dmg"
print ready > "{ready_marker}"
sleep 30
''',
        )
        env = dict(os.environ, RUSIFIKATOR_KEYCHAIN_TIMEOUT_SECONDS="20")
        for sig in (signal.SIGTERM, signal.SIGINT):
            with self.subTest(signal=sig.name):
                ready_marker.unlink(missing_ok=True)
                with subprocess.Popen(
                    ["/bin/zsh", str(self.scripts / "build-release-artifacts.sh")],
                    cwd=self.root,
                    env=env,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE,
                    text=True,
                    start_new_session=True,
                ) as proc:
                    deadline = time.monotonic() + 10
                    while time.monotonic() < deadline and not ready_marker.exists():
                        time.sleep(0.05)
                    self.assertTrue(ready_marker.exists(), "generate_appcast did not start")
                    self.assertTrue(sparkle_notes.exists())
                    self.assertTrue(old_updates.exists())
                    os.killpg(proc.pid, sig)
                    proc.wait(timeout=10)
                    self.assertEqual(proc.returncode, 128 + sig)
                self.assertFalse(sparkle_notes.exists())
                self.assertFalse(old_updates.exists())

    def test_build_and_verify_reject_mismatched_bundle_versions(self):
        values = self.read_plist(self.info_plist)
        values["CFBundleShortVersionString"] = "26.11.22"
        values["CFBundleVersion"] = "26.11.22.1"
        self.write_plist(self.info_plist, values)
        (self.root / "CHANGELOG.md").write_text("## 26.11.22.1 — 2026-11-22\n\nFixture notes.\n")
        write_executable(self.tools / "generate_appcast", "#!/bin/sh\nexit 0\n")
        write_executable(self.scripts / "make-dmg.sh", "#!/bin/sh\nexit 0\n")

        local = self.root / "dist/release"
        self.make_artifacts(local)
        (local / "RELEASE_NOTES.md").write_text("Fixture notes\n")
        sentinel = local / "sentinel.txt"
        sentinel.write_text("keep me\n")

        build_result = self.run_script("build-release-artifacts.sh")
        self.assertNotEqual(build_result.returncode, 0)
        self.assertIn("disagree", build_result.stderr)
        self.assertEqual(sentinel.read_text(), "keep me\n")

        self.assert_verification_fails("disagree")
        downloaded = self.make_artifacts(self.root / "downloaded-mismatch")
        self.assert_verification_fails("disagree", downloaded)


FAKE_APP_SCRIPT = r'''#!/usr/bin/env python3
import fcntl
import os
from pathlib import Path
import signal
import subprocess
import sys
import time

home = Path(os.environ["HOME"])
data_dir_env = os.environ.get("RUSIFIKATOR_DATA_DIR", "")
lock_dir = Path(data_dir_env) if data_dir_env else home / "Library/Application Support/Rusifikator"
lock_path = lock_dir / "dev.gotacat.Rusifikator.instance.lock"
state = Path(os.environ["FAKE_APP_STATE"])
scenario = os.environ.get("FAKE_APP_SCENARIO", "normal")
role = os.environ.get("FAKE_APP_ROLE", "launch")


def log(message):
    with open(state / "events.log", "a") as handle:
        handle.write("{} {}\n".format(os.getpid(), message))


def install_handlers():
    def handler(signum, frame):
        log("signal {}".format(signum))
        with open(state / "signal.marker", "a") as handle:
            handle.write("{} {}\n".format(os.getpid(), signum))
        if scenario == "ignore_term" and signum == signal.SIGTERM:
            return
        sys.exit(128 + signum)
    signal.signal(signal.SIGTERM, handler)
    signal.signal(signal.SIGINT, handler)


if role == "foreign_holder":
    os.makedirs(lock_dir, exist_ok=True)
    descriptor = os.open(lock_path, os.O_CREAT | os.O_RDWR, 0o600)
    fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
    install_handlers()
    (state / "foreign.pid").write_text("{}\n".format(os.getpid()))
    log("foreign_claimed")
    (state / "foreign.locked").write_text("locked\n")
    while True:
        time.sleep(1)

launches = state / "launches"
count = int(launches.read_text()) if launches.exists() else 0
count += 1
launches.write_text(str(count))
with open(state / "data_dirs.log", "a") as handle:
    handle.write("{}\n".format(data_dir_env))
log("launch {} {}".format(count, scenario))
if count == 1:
    (state / "primary.pid").write_text("{}\n".format(os.getpid()))
elif count == 2:
    (state / "second.pid").write_text("{}\n".format(os.getpid()))

if scenario == "concurrent_foreign":
    child_env = dict(os.environ, FAKE_APP_ROLE="foreign_holder")
    subprocess.Popen(
        [sys.executable, __file__],
        env=child_env,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
    )
    deadline = time.monotonic() + 5
    while not (state / "foreign.locked").exists():
        if time.monotonic() > deadline:
            log("foreign_start_timeout")
            sys.exit(2)
        time.sleep(0.02)
    log("foreign_ready")

if scenario == "hung_second" and count >= 2:
    install_handlers()
    log("second_hung")
    while True:
        time.sleep(1)

os.makedirs(lock_dir, exist_ok=True)
descriptor = os.open(lock_path, os.O_CREAT | os.O_RDWR, 0o600)
try:
    fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
except BlockingIOError:
    os.close(descriptor)
    log("secondary_exit")
    sys.exit(0)

install_handlers()
log("primary_claimed")
while True:
    time.sleep(1)
'''


class SmokeTestScriptTests(ScriptFixtureTestCase):
    def setUp(self):
        super().setUp()
        self.home = self.root / "home"
        self.home.mkdir()
        self.bin = self.root / "bin"
        self.bin.mkdir()
        write_executable(self.bin / "codesign", "#!/bin/sh\nexit 0\n")
        write_executable(self.bin / "lipo", "#!/bin/sh\necho arm64\n")
        self.state = self.root / "state"
        self.state.mkdir()
        self.addCleanup(self.cleanup_fixture_processes)

        self.app = self.root / "Path With Spaces/Rusifikator.app"
        contents = self.app / "Contents"
        (contents / "MacOS").mkdir(parents=True)
        (contents / "Resources").mkdir()
        (contents / "Frameworks/Sparkle.framework").mkdir(parents=True)
        (contents / "Resources/SystemPrompt.txt").write_text(self.fixture_prompt)
        (contents / "Resources/Rusifikator.icns").write_bytes(b"fixture icon")
        self.write_bundle_info(self.app)
        write_executable(contents / "MacOS/Rusifikator", FAKE_APP_SCRIPT)
        self.lock_path = (
            self.home / "Library/Application Support/Rusifikator"
            / "dev.gotacat.Rusifikator.instance.lock"
        )

    def run_smoke(self, scenario, extra_env=None):
        env = env_with_bin(
            self.bin,
            HOME=str(self.home),
            RUSIFIKATOR_SMOKE_STATIC_ONLY="0",
            FAKE_APP_SCENARIO=scenario,
            FAKE_APP_STATE=str(self.state),
        )
        env.pop("RUSIFIKATOR_DATA_DIR", None)
        if extra_env:
            env.update(extra_env)
        return subprocess.run(
            ["/bin/zsh", str(self.scripts / "smoke-test-app.sh"), str(self.app)],
            cwd=self.root, env=env, text=True, capture_output=True, timeout=30,
        )

    def assert_smoke_passes(self, scenario="normal", extra_env=None):
        result = self.run_smoke(scenario, extra_env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn(f"Smoke test passed: {self.app.resolve()}", result.stdout)
        return result

    def read_pid(self, name):
        path = self.state / name
        return int(path.read_text().strip())

    def cleanup_fixture_processes(self):
        for marker in self.state.glob("*.pid"):
            try:
                pid = int(marker.read_text().strip())
            except (OSError, ValueError):
                continue
            result = subprocess.run(
                ["/bin/ps", "-p", str(pid), "-o", "command="],
                text=True, capture_output=True,
            )
            if str(self.app) not in result.stdout and str(self.app.resolve()) not in result.stdout:
                continue
            try:
                os.kill(pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            self.wait_not_running(pid)

    def test_smoke_test_passes_for_bundle_path_with_spaces(self):
        self.assert_smoke_passes()
        events = (self.state / "events.log").read_text()
        self.assertIn("launch 1 normal", events)
        self.assertIn("primary_claimed", events)
        self.assertIn("launch 2 normal", events)
        self.assertIn("secondary_exit", events)
        data_dirs = (self.state / "data_dirs.log").read_text().splitlines()
        self.assertEqual(len(data_dirs), 2)
        self.assertEqual(data_dirs[0], data_dirs[1])
        self.assertTrue(data_dirs[0].startswith("/"))
        self.assertNotEqual(Path(data_dirs[0]), self.lock_path.parent)
        self.assertFalse(Path(data_dirs[0]).exists(), "temporary RUSIFIKATOR_DATA_DIR must be cleaned up")
        primary_pid = self.read_pid("primary.pid")
        second_pid = self.read_pid("second.pid")
        self.assertTrue(self.wait_not_running(primary_pid))
        self.assertTrue(self.wait_not_running(second_pid))
        signals = (self.state / "signal.marker").read_text()
        self.assertIn(f"{primary_pid} 15", signals)
        self.assertNotIn(f"{second_pid} ", signals)

    def test_smoke_test_passes_while_default_session_lock_is_held(self):
        self.lock_path.parent.mkdir(parents=True, exist_ok=True)
        descriptor = os.open(self.lock_path, os.O_CREAT | os.O_RDWR, 0o600)
        self.addCleanup(os.close, descriptor)
        fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)

        self.assert_smoke_passes()
        probe = os.open(self.lock_path, os.O_RDWR)
        self.addCleanup(os.close, probe)
        with self.assertRaises(BlockingIOError):
            fcntl.flock(probe, fcntl.LOCK_EX | fcntl.LOCK_NB)

    def test_smoke_test_detects_already_busy_session_without_launching(self):
        busy_dir = self.root / "explicit-data-dir"
        busy_lock = busy_dir / "dev.gotacat.Rusifikator.instance.lock"
        busy_dir.mkdir(parents=True, exist_ok=True)
        descriptor = os.open(busy_lock, os.O_CREAT | os.O_RDWR, 0o600)
        self.addCleanup(os.close, descriptor)
        fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)

        result = self.run_smoke("normal", extra_env={"RUSIFIKATOR_DATA_DIR": str(busy_dir)})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("dev.gotacat.Rusifikator", result.stderr)
        self.assertIn(str(busy_lock), result.stderr)
        self.assertIn("owns this user session", result.stderr)
        self.assertFalse((self.state / "events.log").exists())
        self.assertTrue(busy_dir.exists(), "caller-provided RUSIFIKATOR_DATA_DIR must not be removed")
        probe = os.open(busy_lock, os.O_RDWR)
        self.addCleanup(os.close, probe)
        with self.assertRaises(BlockingIOError):
            fcntl.flock(probe, fcntl.LOCK_EX | fcntl.LOCK_NB)

    def test_concurrent_foreign_launch_is_never_signaled(self):
        result = self.run_smoke("concurrent_foreign")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Application exited during smoke test", result.stderr)
        foreign_pid = self.read_pid("foreign.pid")
        self.assertTrue(self.process_running(foreign_pid))
        self.assertFalse((self.state / "signal.marker").exists())
        events = (self.state / "events.log").read_text()
        self.assertIn("foreign_claimed", events)
        self.assertIn("secondary_exit", events)
        self.assertTrue(self.wait_not_running(self.read_pid("primary.pid")))

    def test_hung_second_instance_times_out_and_cleans_up_owned_processes(self):
        started = time.monotonic()
        result = self.run_smoke("hung_second")
        elapsed = time.monotonic() - started
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Second instance did not exit within 5 seconds", result.stderr)
        self.assertGreaterEqual(elapsed, 4.0)
        self.assertLess(elapsed, 15.0)
        events = (self.state / "events.log").read_text()
        self.assertIn("second_hung", events)
        primary_pid = self.read_pid("primary.pid")
        second_pid = self.read_pid("second.pid")
        self.assertTrue(self.wait_not_running(primary_pid))
        self.assertTrue(self.wait_not_running(second_pid))
        self.assertIn(f"{primary_pid} signal 15", events)
        self.assertIn(f"{second_pid} signal 15", events)

    def test_unclear_ownership_aborts_without_signaling(self):
        ps_wrapper = self.bin / "ps"
        write_executable(ps_wrapper, '''#!/usr/bin/env python3
import os
import subprocess
import sys

args = sys.argv[1:]
marker = os.environ.get("FAKE_PS_STATE")
if marker and "-o" in args and any(arg.startswith("lstart") for arg in args):
    count = int(open(marker).read()) if os.path.exists(marker) else 0
    if count >= 1:
        print("Thu Jan  1 00:00:00 1970")
        sys.exit(0)
    with open(marker, "w") as handle:
        handle.write(str(count + 1))
result = subprocess.run(["/bin/ps", *args], text=True, capture_output=True)
sys.stdout.write(result.stdout)
sys.stderr.write(result.stderr)
sys.exit(result.returncode)
''')
        result = self.run_smoke(
            "unclear_ownership",
            extra_env={"FAKE_PS_STATE": str(self.state / "ps-lstart-count")},
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Cannot verify ownership", result.stderr)
        self.assertIn("Refusing to signal process", result.stderr)
        primary_pid = self.read_pid("primary.pid")
        self.assertTrue(self.process_running(primary_pid))
        self.assertFalse((self.state / "signal.marker").exists())

    def test_second_instance_exiting_between_ps_calls_is_treated_as_gone(self):
        ps_wrapper = self.bin / "ps"
        write_executable(ps_wrapper, '''#!/usr/bin/env python3
import os
import subprocess
import sys
import time

args = sys.argv[1:]
state_dir = os.environ.get("FAKE_APP_STATE")
second_pid_file = os.path.join(state_dir, "second.pid") if state_dir else None
if second_pid_file and os.path.exists(second_pid_file):
    second_pid = open(second_pid_file).read().strip()
    if "-p" in args and second_pid in args and any(arg.startswith("lstart") for arg in args):
        marker = os.path.join(state_dir, "delayed-second-lstart")
        if os.path.exists(marker):
            deadline = time.monotonic() + 2
            while time.monotonic() < deadline:
                probe = subprocess.run(["/bin/ps", "-p", second_pid, "-o", "stat="], text=True, capture_output=True)
                if probe.returncode != 0 or not probe.stdout.strip() or probe.stdout.strip().startswith("Z"):
                    break
                time.sleep(0.02)
        else:
            open(marker, "w").write("seen")
result = subprocess.run(["/bin/ps", *args], text=True, capture_output=True)
sys.stdout.write(result.stdout)
sys.stderr.write(result.stderr)
sys.exit(result.returncode)
''')
        self.assert_smoke_passes()

    def start_smoke_process(self, scenario, tmp_dir):
        env = env_with_bin(
            self.bin,
            HOME=str(self.home),
            TMPDIR=str(tmp_dir),
            RUSIFIKATOR_SMOKE_STATIC_ONLY="0",
            FAKE_APP_SCENARIO=scenario,
            FAKE_APP_STATE=str(self.state),
        )
        env.pop("RUSIFIKATOR_DATA_DIR", None)
        proc = subprocess.Popen(
            ["/bin/zsh", str(self.scripts / "smoke-test-app.sh"), str(self.app)],
            cwd=self.root,
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            start_new_session=True,
        )

        def stop_process():
            if proc.poll() is None:
                try:
                    os.killpg(proc.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                proc.wait(timeout=5)
            for pipe in (proc.stdout, proc.stderr):
                if pipe is not None:
                    pipe.close()

        self.addCleanup(stop_process)
        return proc

    def wait_for_file_contains(self, path, text, timeout=10):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if path.exists() and text in path.read_text():
                return True
            time.sleep(0.05)
        return False

    def assert_reentrant_signal_completes_cleanup(self, initial_sig, reentrant_sig):
        smoke_tmp = self.root / f"tmp-{initial_sig.name.lower()}-{reentrant_sig.name.lower()}"
        smoke_tmp.mkdir()
        proc = self.start_smoke_process("ignore_term", smoke_tmp)
        self.assertTrue(
            self.wait_for_file_contains(self.state / "events.log", "primary_claimed"),
            "fixture primary instance did not claim lock",
        )
        primary_pid = self.read_pid("primary.pid")
        data_dir = Path((self.state / "data_dirs.log").read_text().splitlines()[0])
        self.assertTrue(data_dir.exists())
        self.assertEqual(data_dir.parent.resolve(), smoke_tmp.resolve())

        os.kill(proc.pid, initial_sig)
        self.assertTrue(
            self.wait_for_file_contains(self.state / "signal.marker", f"{primary_pid} 15"),
            "cleanup_smoke_processes did not send SIGTERM to fixture primary",
        )
        self.assertIsNone(proc.poll(), "smoke-test-app.sh exited before cleanup escalation")
        os.kill(proc.pid, reentrant_sig)
        time.sleep(0.2)
        self.assertIsNone(proc.poll(), "re-entrant signal aborted cleanup mid-way")
        self.assertTrue(self.process_running(primary_pid))
        os.kill(proc.pid, reentrant_sig)

        stdout, stderr = proc.communicate(timeout=15)
        self.assertEqual(proc.returncode, 128 + initial_sig, stdout + stderr)
        self.assertTrue(self.wait_not_running(primary_pid))
        self.assertFalse(data_dir.exists(), "temporary RUSIFIKATOR_DATA_DIR must be cleaned up")
        self.assertEqual(list(smoke_tmp.iterdir()), [])

    def test_smoke_test_sighup_exits_129_and_cleans_up(self):
        smoke_tmp = self.root / "tmp-sighup"
        smoke_tmp.mkdir()
        proc = self.start_smoke_process("normal", smoke_tmp)
        self.assertTrue(
            self.wait_for_file_contains(self.state / "events.log", "primary_claimed"),
            "fixture primary instance did not claim lock",
        )
        primary_pid = self.read_pid("primary.pid")
        data_dir = Path((self.state / "data_dirs.log").read_text().splitlines()[0])
        self.assertTrue(data_dir.exists())
        self.assertEqual(data_dir.parent.resolve(), smoke_tmp.resolve())

        os.kill(proc.pid, signal.SIGHUP)
        stdout, stderr = proc.communicate(timeout=15)
        self.assertEqual(proc.returncode, 129, stdout + stderr)
        self.assertTrue(self.wait_not_running(primary_pid))
        self.assertIn(f"{primary_pid} 15", (self.state / "signal.marker").read_text())
        self.assertFalse(data_dir.exists(), "temporary RUSIFIKATOR_DATA_DIR must be cleaned up")
        self.assertEqual(list(smoke_tmp.iterdir()), [])

    def test_smoke_test_reentrant_sighup_does_not_abort_cleanup(self):
        self.assert_reentrant_signal_completes_cleanup(signal.SIGTERM, signal.SIGHUP)

    def test_smoke_test_reentrant_sigterm_does_not_abort_cleanup(self):
        self.assert_reentrant_signal_completes_cleanup(signal.SIGHUP, signal.SIGTERM)


class _ClassFixtureError:
    failureException = AssertionError

    def __init__(self, description):
        self.description = description

    def id(self):
        return self.description

    def shortDescription(self):
        return None

    def __str__(self):
        return self.description

    def __repr__(self):
        return f"<_ClassFixtureError description={self.description!r}>"


class _RecordingTestResult(unittest.TestResult):
    """Captures result callbacks for one test case for atomic main-thread replay."""

    def __init__(self, failfast=False, tb_locals=False):
        super().__init__()
        self.failfast = failfast
        self.tb_locals = tb_locals
        self.events = []

    def _record(self, method_name, *args):
        self.events.append((method_name, args))

    def startTest(self, test):
        super().startTest(test)
        self._record("startTest", test)

    def stopTest(self, test):
        self._record("stopTest", test)
        super().stopTest(test)

    def addError(self, test, err):
        super().addError(test, err)
        self._record("addError", test, err)

    def addFailure(self, test, err):
        super().addFailure(test, err)
        self._record("addFailure", test, err)

    def addSuccess(self, test):
        super().addSuccess(test)
        self._record("addSuccess", test)

    def addSkip(self, test, reason):
        super().addSkip(test, reason)
        self._record("addSkip", test, reason)

    def addExpectedFailure(self, test, err):
        super().addExpectedFailure(test, err)
        self._record("addExpectedFailure", test, err)

    def addUnexpectedSuccess(self, test):
        super().addUnexpectedSuccess(test)
        self._record("addUnexpectedSuccess", test)

    def addSubTest(self, test, subtest, err):
        super().addSubTest(test, subtest, err)
        self._record("addSubTest", test, subtest, err)

    def addDuration(self, test, elapsed):
        super().addDuration(test, elapsed)
        self._record("addDuration", test, elapsed)

    def replay(self, target):
        for method_name, args in self.events:
            callback = getattr(target, method_name, None)
            if callback is not None:
                callback(*args)


def _flatten_tests(suite):
    cases = []
    for item in suite:
        if isinstance(item, unittest.TestSuite):
            cases.extend(_flatten_tests(item))
        else:
            cases.append(item)
    return cases


def _run_class_setup(cls, cases, result):
    if getattr(cls, "__unittest_skip__", False):
        reason = getattr(cls, "__unittest_skip_why__", "")
        for case in cases:
            if result.shouldStop:
                break
            result.startTest(case)
            result.addSkip(case, reason)
            result.stopTest(case)
        return False
    set_up_class = getattr(cls, "setUpClass", None)
    if set_up_class is None:
        return True
    try:
        set_up_class()
    except unittest.SkipTest as error:
        result.addSkip(
            _ClassFixtureError(f"setUpClass ({cls.__qualname__})"),
            str(error),
        )
        _run_class_cleanups(cls, result)
        return False
    except Exception:
        result.addError(
            _ClassFixtureError(f"setUpClass ({cls.__qualname__})"),
            sys.exc_info(),
        )
        _run_class_cleanups(cls, result)
        return False
    return True


def _run_class_cleanups(cls, result):
    do_cleanups = getattr(cls, "doClassCleanups", None)
    if do_cleanups is None:
        return
    try:
        do_cleanups()
    except Exception:
        result.addError(
            _ClassFixtureError(f"doClassCleanups ({cls.__qualname__})"),
            sys.exc_info(),
        )
    for exc_info in getattr(cls, "tearDown_exceptions", ()):
        result.addError(
            _ClassFixtureError(f"addClassCleanup ({cls.__qualname__})"),
            exc_info,
        )


def _run_class_teardown(cls, result):
    tear_down_class = getattr(cls, "tearDownClass", None)
    try:
        if tear_down_class is not None:
            tear_down_class()
    except Exception:
        result.addError(
            _ClassFixtureError(f"tearDownClass ({cls.__qualname__})"),
            sys.exc_info(),
        )
    finally:
        _run_class_cleanups(cls, result)


class _ParallelTestSuite:
    """Runs isolated TestCase instances concurrently and replays results safely."""

    def __init__(self, cases, jobs):
        self.cases = list(cases)
        self.jobs = jobs

    def __call__(self, result):
        return self.run(result)

    def run(self, result):
        grouped = {}
        for case in self.cases:
            grouped.setdefault(type(case), []).append(case)

        started_classes = []
        scheduled_cases = []
        try:
            for cls, cases in grouped.items():
                if result.shouldStop:
                    break
                if _run_class_setup(cls, cases, result):
                    started_classes.append(cls)
                    scheduled_cases.extend(cases)
                if result.shouldStop:
                    break

            if result.shouldStop or not scheduled_cases:
                return result

            # Submit longer smoke-test cases first so they overlap with the
            # faster release-script fixtures instead of forming a tail.
            scheduled_cases.sort(key=lambda case: 0 if isinstance(case, SmokeTestScriptTests) else 1)

            stop_event = threading.Event()
            failfast = getattr(result, "failfast", False)
            tb_locals = getattr(result, "tb_locals", False)

            def execute(case):
                if stop_event.is_set():
                    return None
                local_result = _RecordingTestResult(failfast=failfast, tb_locals=tb_locals)
                case.run(local_result)
                return local_result

            with concurrent.futures.ThreadPoolExecutor(
                max_workers=min(self.jobs, len(scheduled_cases))
            ) as executor:
                futures = [executor.submit(execute, case) for case in scheduled_cases]
                try:
                    for future in concurrent.futures.as_completed(futures):
                        local_result = future.result()
                        if local_result is None:
                            continue
                        local_result.replay(result)
                        if result.shouldStop:
                            stop_event.set()
                            for pending in futures:
                                pending.cancel()
                            break
                except BaseException:
                    stop_event.set()
                    for pending in futures:
                        pending.cancel()
                    raise
        finally:
            for cls in reversed(started_classes):
                _run_class_teardown(cls, result)
        return result


class ParallelTextTestRunner(unittest.TextTestRunner):
    def __init__(self, *args, jobs=None, **kwargs):
        super().__init__(*args, **kwargs)
        self.jobs = _default_test_jobs() if jobs is None else jobs

    def run(self, test):
        cases = _flatten_tests(test) if isinstance(test, unittest.TestSuite) else [test]
        if self.jobs <= 1 or self.buffer or len(cases) <= 1:
            return super().run(test)
        return super().run(_ParallelTestSuite(cases, jobs=self.jobs))


def _default_test_jobs():
    return min(8, os.cpu_count() or 4)


def _parse_positive_int(raw, source):
    try:
        value = int(raw)
    except ValueError as error:
        raise ValueError(f"{source} must be a positive integer, got: {raw!r}") from error
    if value < 1:
        raise ValueError(f"{source} must be a positive integer, got: {raw!r}")
    return value


def _extract_jobs_arg(argv):
    env_raw = os.environ.get("RUSIFIKATOR_TEST_JOBS")
    jobs = (
        _parse_positive_int(env_raw, "RUSIFIKATOR_TEST_JOBS")
        if env_raw
        else _default_test_jobs()
    )
    remaining = [argv[0]]
    index = 1
    while index < len(argv):
        arg = argv[index]
        if arg == "--":
            remaining.extend(argv[index:])
            break
        if arg in ("-k", "--durations") and index + 1 < len(argv):
            remaining.extend(argv[index:index + 2])
            index += 2
            continue
        if arg in ("--jobs", "-j"):
            if index + 1 >= len(argv):
                raise ValueError(f"{arg} requires a positive integer")
            jobs = _parse_positive_int(argv[index + 1], arg)
            index += 2
            continue
        if arg.startswith("--jobs="):
            jobs = _parse_positive_int(arg.split("=", 1)[1], "--jobs")
            index += 1
            continue
        remaining.append(arg)
        index += 1
    return jobs, remaining


if __name__ == "__main__":
    try:
        _test_jobs, _remaining_argv = _extract_jobs_arg(sys.argv)
    except ValueError as _error:
        print(f"error: {_error}", file=sys.stderr)
        sys.exit(2)
    class _ConfiguredParallelRunner(ParallelTextTestRunner):
        def __init__(self, *args, **kwargs):
            kwargs.setdefault("jobs", _test_jobs)
            super().__init__(*args, **kwargs)

    unittest.main(
        argv=_remaining_argv,
        testRunner=_ConfiguredParallelRunner,
    )
