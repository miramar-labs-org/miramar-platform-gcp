"""The secret scan finds keys in files, in commits and at commit time, and stays quiet otherwise.

Fake keys are built at run time so this file does not trip the scan itself.
"""

import os
import random
import string
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parent.parent
SCAN = ROOT / "scripts/security/gitleaks.sh"
INSTALL = ROOT / "scripts/security/install-secret-hook.sh"

RNG = random.Random(7)


def chars(alphabet, n):
    return "".join(RNG.choice(alphabet) for _ in range(n))


ALNUM = string.ascii_letters + string.digits
HEX = "0123456789abcdef"
FAKE_KEYS = {
    "github-pat": "ghp_" + chars(ALNUM, 36),
    "huggingface-access-token": "hf_" + chars(string.ascii_lowercase, 34),
    "nvidia-api-key": "nvapi-" + chars(ALNUM + "-_", 63) + "x",
    "langsmith-api-key": "lsv2_pt_" + chars(HEX, 32) + "_" + chars(HEX, 10),
    "private-key": "-----BEGIN RSA " + "PRIVATE KEY-----\n"
    + "\n".join(chars(ALNUM, 64) for _ in range(4))
    + "\n-----END RSA PRIVATE KEY-----",
}


@pytest.fixture(scope="session", autouse=True)
def data_home(tmp_path_factory):
    """Download the scanner afresh, and keep the installer out of the real home folder."""
    with pytest.MonkeyPatch.context() as patch:
        patch.setenv("XDG_DATA_HOME", str(tmp_path_factory.mktemp("data")))
        yield


def run(*cmd, cwd):
    # A hook or CI step can export GIT_DIR and friends; the scratch repos must not inherit them.
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    return subprocess.run([str(c) for c in cmd], cwd=cwd, env=env, capture_output=True, text=True)


def git(repo, *args):
    result = run("git", "-c", "user.name=t", "-c", "user.email=t@example.com", *args, cwd=repo)
    assert result.returncode == 0, result.stderr
    return result


@pytest.fixture
def repo(tmp_path):
    git(tmp_path, "init", "-q")
    # Pin the hooks folder so a global core.hooksPath on this machine is neither used nor written.
    git(tmp_path, "config", "core.hooksPath", str(tmp_path / ".git/hooks"))
    (tmp_path / "ok.txt").write_text("token: ${{ secrets.HF_TOKEN }}\n")
    git(tmp_path, "add", ".")
    git(tmp_path, "commit", "-qm", "clean")
    return tmp_path


def assert_found(result, rule, key):
    output = result.stdout + result.stderr
    assert result.returncode == 1, output
    assert rule in output
    assert key not in output, "the scan printed the secret"


@pytest.mark.parametrize("rule", FAKE_KEYS)
def test_key_in_a_file_is_found_and_redacted(repo, rule):
    (repo / "leak.txt").write_text(FAKE_KEYS[rule] + "\n")
    assert_found(run(SCAN, "dir", ".", cwd=repo), rule, FAKE_KEYS[rule])


def test_allow_comment_does_not_silence_the_scan(repo):
    key = FAKE_KEYS["github-pat"]
    (repo / "leak.txt").write_text(f"{key} # gitleaks" + ":allow\n")
    assert_found(run(SCAN, "dir", ".", cwd=repo), "github-pat", key)


def test_key_added_then_removed_is_found_in_the_commit_range(repo):
    key = FAKE_KEYS["nvidia-api-key"]
    base = git(repo, "rev-parse", "HEAD").stdout.strip()
    (repo / "leak.txt").write_text(key + "\n")
    git(repo, "add", ".")
    git(repo, "commit", "-qm", "leak")
    git(repo, "rm", "-q", "leak.txt")
    git(repo, "commit", "-qm", "remove")
    assert run(SCAN, "dir", ".", cwd=repo).returncode == 0
    result = run(SCAN, "range", base, "HEAD", cwd=repo)
    assert_found(result, "nvidia-api-key", key)


def test_clean_range_passes_and_unknown_range_fails(repo):
    assert run(SCAN, "range", "HEAD", "HEAD", cwd=repo).returncode == 0
    assert run(SCAN, "range", "0" * 40, "HEAD", cwd=repo).returncode != 0


def test_hook_blocks_a_key_and_allows_a_clean_commit(repo):
    key = FAKE_KEYS["github-pat"]
    assert run(INSTALL, repo, cwd=repo).returncode == 0
    (repo / "fine.txt").write_text("hello\n")
    git(repo, "add", ".")
    git(repo, "commit", "-qm", "clean")
    (repo / "leak.txt").write_text(key + "\n")
    git(repo, "add", ".")
    result = run(
        "git", "-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-m", "x", cwd=repo
    )
    assert_found(result, "github-pat", key)
    assert "Commit blocked" in result.stderr


def test_installer_keeps_an_existing_hook(repo):
    hook = repo / ".git/hooks/pre-commit"
    hook.parent.mkdir(exist_ok=True)
    hook.write_text("#!/bin/sh\nexit 0\n")
    result = run(INSTALL, repo, cwd=repo)
    assert result.returncode == 1
    assert "SKIPPED" in result.stderr
    assert hook.read_text() == "#!/bin/sh\nexit 0\n"
