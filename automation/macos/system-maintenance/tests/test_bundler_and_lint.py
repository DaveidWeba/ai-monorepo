"""Unit tests for the Bash 3.2 compatibility/safety linter, bundler, and CLI."""

from __future__ import annotations

import hashlib
import json
import subprocess
from pathlib import Path

import pytest
from conftest import MockMacOS
from macos_maintenance_rmm.bash32_lint import (
    LintError,
    is_shellcheck_available,
    lint_all,
    lint_content,
    lint_file,
    run_shellcheck,
)
from macos_maintenance_rmm.bundler import (
    BUNDLE_FILENAME,
    COMPACT_BUNDLE_FILENAME,
    EXPECTED_PREFIXES,
    INPUT_VARIABLES,
    MAX_COMPACT_BYTES,
    MAX_RECOMMENDED_BYTES,
    SPEC_FILENAME,
    UPSTREAM_MOLE_COMMIT,
    VERSION,
    BundleError,
    build_bundle,
    build_component_spec,
    discover_modules,
    render_bundle,
    render_compact_bundle,
)
from macos_maintenance_rmm.cli import build_main, lint_main, resolve_project_dir

PROJECT_DIR = Path(__file__).resolve().parents[1]


def _make_minimal_shell_project(root: Path, *, extra_body: str = "") -> Path:
    """Create a minimal valid 10-module shell project under `root`."""
    shell_dir = root / "src" / "shell"
    shell_dir.mkdir(parents=True, exist_ok=True)
    for idx, prefix in enumerate(EXPECTED_PREFIXES):
        mod = shell_dir / f"{prefix}mod.sh"
        if idx == 0:
            content = "#!/bin/bash\nset -uo pipefail\nRMM_TEST=1\n"
        elif idx == len(EXPECTED_PREFIXES) - 1:
            content = f"#!/bin/bash\nmain() {{\n  return 0\n}}\n{extra_body}\n"
        else:
            content = f"#!/bin/bash\nfn_{prefix.rstrip('_')}() {{\n  return 0\n}}\n"
        mod.write_text(content, encoding="utf-8")
    return root


@pytest.mark.parametrize(
    ("snippet", "expected_rule"),
    [
        ("declare -A my_map\n", "bash4-associative-array"),
        ("typeset -A my_map\n", "bash4-associative-array"),
        ("local -A my_map\n", "bash4-associative-array"),
        ("declare -n ref=target\n", "bash4-nameref"),
        ("local -n ref=target\n", "bash4-nameref"),
        ("typeset -n ref=target\n", "bash4-nameref"),
        ("mapfile -t lines < file.txt\n", "bash4-mapfile"),
        ("readarray -t lines < file.txt\n", "bash4-mapfile"),
        ("echo ${var,,}\n", "bash4-case-modification"),
        ('echo "${var^^}"\n', "bash4-case-modification"),
        ("echo ${var,}\n", "bash4-case-modification"),
        ("echo ${var^}\n", "bash4-case-modification"),
        ("ls /tmp |& cat\n", "bash4-redirection"),
        ("echo hello &>> /tmp/out.log\n", "bash4-redirection"),
        ("case $x in\n  a) echo 1 ;&\n  b) echo 2 ;;&\nesac\n", "bash4-case-terminator"),
        ("wait -n\n", "bash4-wait-n"),
        ("shopt -s globstar\n", "bash4-globstar"),
        ("echo $EPOCHSECONDS\n", "bash5-epoch-var"),
        ("echo ${EPOCHREALTIME}\n", "bash5-epoch-var"),
        ("start=EPOCHSECONDS\n", "bash5-epoch-var"),
        ("echo ${arr[-1]}\n", "bash4-negative-array-index"),
        ("echo ${#arr[-1]}\n", "bash4-negative-array-index"),
        ("arr[-1]=last\n", "bash4-negative-array-index"),
    ],
)
def test_bash4_and_bash5_rules_flagged(snippet: str, expected_rule: str) -> None:
    """Every unsupported Bash 4+/5+ syntax construct is caught by `lint_content`."""
    errors = lint_content(snippet, filename="test.sh")
    rules = {err.rule for err in errors}
    assert expected_rule in rules, f"Expected {expected_rule} for {snippet!r}, got {errors}"


def test_valid_bash32_and_comments_do_not_false_positive() -> None:
    """Valid Bash 3.2 idioms, comments, and single-quoted strings pass without errors."""
    valid_script = """#!/bin/bash
# Comment mentioning declare -A, ${var,,}, |&, rm -rf /, Custom1, lsregister -kill
set -uo pipefail
foo="${bar:-default_val}"
baz="${qux:=fallback}"
arr=(one two three)
echo "${arr[@]}" 2>&1
echo "warning" >&2
echo "append" >> /tmp/test.log 2>&1
hint='declare -A x; ${var^^}; mapfile; EPOCHSECONDS; rm -rf /; lsregister -kill'
: <<'BLOCK_COMMENT'
declare -A ignored
${var,,}
name="Custom1"
BLOCK_COMMENT
cat <<'SINGLE_QUOTED'
declare -n ignored_here
echo "${arr[-1]}"
SINGLE_QUOTED
case "$foo" in
  a)
    echo "ok"
    ;;
esac
"""
    errors = lint_content(valid_script, filename="valid.sh")
    assert errors == []


@pytest.mark.parametrize(
    ("snippet", "expected_rule"),
    [
        ("rm -rf /\n", "unsafe-rm-root"),
        ("rm -fr /*\n", "unsafe-rm-root"),
        ("rm --recursive --force /\n", "unsafe-rm-root"),
        ("sudo rm -r -f //\n", "unsafe-rm-root"),
        ("lsregister -kill\n", "macos26-removed-lsregister-kill"),
        (
            "/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/"
            "LaunchServices.framework/Versions/A/Support/lsregister -kill -r -domain local\n",
            "macos26-removed-lsregister-kill",
        ),
        ('eval "$user_cmd"\n', "unsafe-eval"),
        ("eval $dynamic_cmd\n", "unsafe-eval"),
        ('echo \'<value name="Custom1" type="string">ok</value>\'\n', "datto-reserved-udf-custom1"),
        (
            'line="  <value name=\\"Custom1\\" type=\\"string\\">ok</value>"\n',
            "datto-reserved-udf-custom1",
        ),
    ],
)
def test_unsafe_rules_flagged(snippet: str, expected_rule: str) -> None:
    """Dangerous commands and Datto reserved UDF slot 1 writes are flagged."""
    errors = lint_content(snippet, filename="unsafe.sh")
    rules = {err.rule for err in errors}
    assert expected_rule in rules, f"Expected {expected_rule} for {snippet!r}, got {errors}"


def test_safe_rm_lsregister_gc_and_custom15_allowed() -> None:
    """Safe alternatives (`rm -rf` on subpaths, `lsregister -gc`, `Custom15`) are allowed."""
    lsreg = (
        "/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/"
        "LaunchServices.framework/Versions/A/Support/lsregister"
    )
    script = f"""#!/bin/bash
rm -rf "${{target:?}}"
rm -rf /tmp/safe-cache
{lsreg} -gc
echo '<value name="Custom15" type="string">OK</value>'
"""
    assert lint_content(script, filename="safe.sh") == []


def test_lint_error_str_and_bash_syntax_check(tmp_path: Path) -> None:
    """`lint_file` detects `bash -n` syntax errors and formats `LintError` cleanly."""
    bad = tmp_path / "broken.sh"
    bad.write_text("#!/bin/bash\nif [[ 1 -eq 1 ]]; then\n  echo missing fi\n", encoding="utf-8")

    errors = lint_file(bad)
    assert any(err.rule == "bash-syntax" for err in errors)
    formatted = str(errors[0])
    assert str(bad) in formatted
    assert f"[{errors[0].rule}]" in formatted

    good = tmp_path / "good.sh"
    good.write_text("#!/bin/bash\necho ok\n", encoding="utf-8")
    assert lint_file(good) == []

    # `run_shellcheck` should never raise regardless of shellcheck availability.
    assert isinstance(is_shellcheck_available(), bool)
    assert isinstance(run_shellcheck(good), list)
    assert isinstance(LintError("a.sh", 3, "rule", "msg").__str__(), str)


def test_lint_all_passes_on_project_shell_modules() -> None:
    """All `src/shell/*.sh` modules and `dist/*.sh` bundles pass `lint_all` and `--check`."""
    shell_dir = PROJECT_DIR / "src" / "shell"
    assert shell_dir.is_dir(), f"Expected shell source directory at {shell_dir}"
    modules = discover_modules(PROJECT_DIR)
    assert len(modules) >= len(EXPECTED_PREFIXES)
    assert lint_all(PROJECT_DIR) == []

    dist_bundle = PROJECT_DIR / "dist" / BUNDLE_FILENAME
    dist_compact = PROJECT_DIR / "dist" / COMPACT_BUNDLE_FILENAME
    dist_spec = PROJECT_DIR / "dist" / SPEC_FILENAME
    assert dist_bundle.is_file()
    assert dist_compact.is_file()
    assert dist_spec.is_file()

    assert lint_file(dist_compact) == []
    check_res = build_bundle(PROJECT_DIR, check_only=True)
    assert check_res.up_to_date
    assert not check_res.oversized
    assert check_res.size_bytes <= MAX_RECOMMENDED_BYTES
    assert not check_res.compact_oversized
    assert check_res.compact_size_bytes < MAX_COMPACT_BYTES
    assert check_res.compact_bundle_path == dist_compact.resolve()

    spec_data = json.loads(dist_spec.read_text(encoding="utf-8"))
    assert spec_data["bundle_file"] == BUNDLE_FILENAME
    assert spec_data["compact_bundle_file"] == COMPACT_BUNDLE_FILENAME


def test_discover_modules_and_render_determinism(tmp_path: Path) -> None:
    """`discover_modules` requires 10 prefixes; plain and compact renders are deterministic."""
    empty_proj = tmp_path / "empty_proj"
    empty_proj.mkdir()
    with pytest.raises(BundleError):
        discover_modules(empty_proj)

    partial_proj = tmp_path / "partial_proj"
    (partial_proj / "src" / "shell").mkdir(parents=True)
    (partial_proj / "src" / "shell" / "00_init.sh").write_text("#!/bin/bash\n", encoding="utf-8")
    with pytest.raises(BundleError, match="Missing required shell module prefix"):
        discover_modules(partial_proj)

    proj = _make_minimal_shell_project(tmp_path / "full_proj")
    modules = discover_modules(proj)
    assert [m.name[:3] for m in modules] == list(EXPECTED_PREFIXES)

    rendered_a, sha_a = render_bundle(modules)
    rendered_b, sha_b = render_bundle(modules)
    assert rendered_a == rendered_b
    assert sha_a == sha_b
    assert rendered_a.startswith("#!/bin/bash\n")
    assert f"# Build Version: {VERSION}" in rendered_a
    assert f"# Source SHA-256: {sha_a}" in rendered_a
    assert f"# Upstream Base: tw93/Mole @ {UPSTREAM_MOLE_COMMIT}" in rendered_a
    assert rendered_a.count("#!/bin/bash") == 1
    for mod in modules:
        assert f"# === MODULE: {mod.name} ===" in rendered_a

    # Verify SHA-256 matches the payload starting at the first module banner.
    payload = rendered_a[rendered_a.index("# === MODULE: ") :]
    assert hashlib.sha256(payload.encode("utf-8")).hexdigest() == sha_a

    # Compact bundle rendering must also be deterministic and Bash 3.2 clean.
    compact_a = render_compact_bundle(rendered_a, sha_a)
    compact_b = render_compact_bundle(rendered_b, sha_b)
    assert compact_a == compact_b
    assert compact_a.startswith("#!/bin/bash\n")
    assert f"# Source SHA-256: {sha_a}" in compact_a
    assert "__RMM_GZIP_B64_PAYLOAD__" in compact_a
    assert lint_content(compact_a, filename=COMPACT_BUNDLE_FILENAME) == []


def test_component_spec_has_all_23_variables() -> None:
    """`build_component_spec` includes compact_bundle_file and all 23 Datto RMM variables."""
    spec = build_component_spec("0" * 64)
    assert spec["version"] == VERSION
    assert spec["license"] == "GPL-3.0-or-later"
    assert spec["shell"] == "/bin/bash"
    assert spec["bundle_file"] == BUNDLE_FILENAME
    assert spec["compact_bundle_file"] == COMPACT_BUNDLE_FILENAME
    assert spec["exit_codes"] == {
        "0": spec["exit_codes"]["0"],
        "1": spec["exit_codes"]["1"],
        "2": spec["exit_codes"]["2"],
    }
    variables = spec["input_variables"]
    assert len(variables) == 23
    assert len(INPUT_VARIABLES) == 23

    expected_names = [
        "maintenanceProfile",
        "dryRun",
        "targetUsers",
        "minAgeDays",
        "cleanSystemCaches",
        "cleanBrowserCaches",
        "cleanAppCaches",
        "cleanDevCaches",
        "cleanTrashDays",
        "thinLocalSnapshots",
        "snapshotTargetGB",
        "flushDnsCache",
        "skipDnsOnVpn",
        "rebuildCachesAndLs",
        "resetFontCache",
        "verifyDiskVolume",
        "purgeMemory",
        "cleanMacOsInstallers",
        "customExclusions",
        "maxRuntimeSec",
        "udfSlot",
        "writeLocalLog",
        "failOnWarning",
    ]
    assert [v["name"] for v in variables] == expected_names
    by_name = {v["name"]: v for v in variables}
    assert by_name["maintenanceProfile"]["default"] == "Conservative"
    assert by_name["maintenanceProfile"]["options"] == [
        "AuditOnly",
        "Conservative",
        "Standard",
        "Deep",
        "Developer",
    ]
    assert by_name["dryRun"]["default"] is False
    assert by_name["targetUsers"]["default"] == "ALL"
    assert by_name["skipDnsOnVpn"]["default"] is True
    assert by_name["writeLocalLog"]["default"] is True
    assert by_name["failOnWarning"]["default"] is False


def test_build_bundle_and_check_mode(tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
    """`build_bundle` writes executable plain & compact bundles and verifies `--check` state."""
    assert MAX_COMPACT_BYTES == 65536
    assert COMPACT_BUNDLE_FILENAME == "datto-rmm-macos-maintenance.compact.sh"

    proj = _make_minimal_shell_project(tmp_path / "proj")

    with pytest.raises(BundleError, match="missing"):
        build_bundle(proj, check_only=True)

    result = build_bundle(proj)
    assert result.bundle_path == proj.resolve() / "dist" / BUNDLE_FILENAME
    assert result.compact_bundle_path == proj.resolve() / "dist" / COMPACT_BUNDLE_FILENAME
    assert result.spec_path == proj.resolve() / "dist" / SPEC_FILENAME
    assert result.bundle_path.is_file()
    assert result.compact_bundle_path.is_file()
    assert result.spec_path.is_file()
    assert (result.bundle_path.stat().st_mode & 0o777) == 0o755
    assert (result.compact_bundle_path.stat().st_mode & 0o777) == 0o755
    assert not result.oversized
    assert not result.compact_oversized
    assert result.compact_size_bytes == len(result.compact_bundle_path.read_bytes())
    assert result.compact_size_bytes < MAX_COMPACT_BYTES

    # Repeated build_bundle produces identical byte contents for all outputs.
    first_bundle_bytes = result.bundle_path.read_bytes()
    first_compact_bytes = result.compact_bundle_path.read_bytes()
    result_repeat = build_bundle(proj)
    assert result_repeat.bundle_path.read_bytes() == first_bundle_bytes
    assert result_repeat.compact_bundle_path.read_bytes() == first_compact_bytes

    spec_data = json.loads(result.spec_path.read_text(encoding="utf-8"))
    assert spec_data["source_sha256"] == result.source_sha256
    assert spec_data["compact_bundle_file"] == COMPACT_BUNDLE_FILENAME
    assert len(spec_data["input_variables"]) == 23

    check_res = build_bundle(proj, check_only=True)
    assert check_res.up_to_date
    assert check_res.source_sha256 == result.source_sha256
    assert check_res.compact_size_bytes == result.compact_size_bytes

    # Tampering or deleting the compact bundle invalidates `--check`.
    result.compact_bundle_path.write_text("#!/bin/bash\necho modified\n", encoding="utf-8")
    with pytest.raises(BundleError, match="out-of-date"):
        build_bundle(proj, check_only=True)
    result.compact_bundle_path.unlink()
    with pytest.raises(BundleError, match="missing"):
        build_bundle(proj, check_only=True)

    # Restore cleanly, then modify source module to verify `--check` catches source drift.
    build_bundle(proj)
    mod0 = proj / "src" / "shell" / "00_mod.sh"
    mod0.write_text(mod0.read_text(encoding="utf-8") + "EXTRA=1\n", encoding="utf-8")
    with pytest.raises(BundleError, match="out-of-date"):
        build_bundle(proj, check_only=True)

    # Oversized bundle emits stderr warning while succeeding.
    big_proj = _make_minimal_shell_project(
        tmp_path / "big_proj",
        extra_body="# " + ("x" * (MAX_RECOMMENDED_BYTES + 100)),
    )
    big_res = build_bundle(big_proj)
    assert big_res.oversized
    captured = capsys.readouterr()
    assert "WARNING:" in captured.err


def test_compact_bundle_executes_in_mock_macos(mock_macos: MockMacOS) -> None:
    """`dist/datto-rmm-macos-maintenance.compact.sh` executes `--version` and `AuditOnly`."""
    dist_plain = PROJECT_DIR / "dist" / BUNDLE_FILENAME
    dist_compact = PROJECT_DIR / "dist" / COMPACT_BUNDLE_FILENAME
    assert dist_plain.is_file()
    assert dist_compact.is_file()

    mock_macos.set_tahoe_arm64()
    mock_macos.make_user(
        "alice",
        uid=501,
        home_files={"Library/Caches/com.example.App/cache.bin": ("keep-me", 30)},
    )
    user_cache = mock_macos.path("/Users/alice/Library/Caches/com.example.App/cache.bin")

    # 1. `--version` output matches the plain-text bundle.
    plain_ver = mock_macos.run_maintenance(args=["--version"], use_dist=True)
    compact_ver = subprocess.run(
        ["/bin/bash", str(dist_compact), "--version"],
        env=mock_macos.build_env(),
        cwd=str(mock_macos.root),
        capture_output=True,
        text=True,
        timeout=30,
        check=False,
    )
    assert plain_ver.returncode == 0
    assert compact_ver.returncode == 0
    assert compact_ver.stdout == plain_ver.stdout

    # 2. `AuditOnly` run through compact wrapper succeeds with identical summary structure.
    audit_env = {"maintenanceProfile": "AuditOnly", "dryRun": "false"}
    plain_audit = mock_macos.run_maintenance(env=audit_env, use_dist=True)
    compact_audit = subprocess.run(
        ["/bin/bash", str(dist_compact)],
        env=mock_macos.build_env(audit_env),
        cwd=str(mock_macos.root),
        capture_output=True,
        text=True,
        timeout=30,
        check=False,
    )
    assert plain_audit.returncode == 0
    assert compact_audit.returncode == 0, compact_audit.stderr + compact_audit.stdout
    assert user_cache.exists()

    for expected_marker in (
        f"Datto RMM macOS Maintenance Summary (v{VERSION})",
        "OS              : macOS 26.1 (25B78)",
        "Architecture    : arm64 (native)",
        "Profile         : AuditOnly",
        "Mode            : DRY-RUN",
        "Full Disk Access: GRANTED",
        "Users Processed : 1 (alice)",
        "Task Outcomes   :",
        "Exit Status     : 0",
    ):
        assert expected_marker in plain_audit.stdout
        assert expected_marker in compact_audit.stdout


def test_cli_build_and_lint_exit_codes(tmp_path: Path) -> None:
    """`build_main` and `lint_main` return expected exit codes for clean/dirty inputs."""
    proj = _make_minimal_shell_project(tmp_path / "cli_proj")

    assert resolve_project_dir(proj) == proj.resolve()
    assert build_main(["--project-dir", str(proj), "--check"]) == 1
    assert build_main(["--project-dir", str(proj)]) == 0
    assert build_main(["--project-dir", str(proj), "--check"]) == 0
    assert lint_main(["--project-dir", str(proj)]) == 0

    bad_file = tmp_path / "bad_cli.sh"
    bad_file.write_text("#!/bin/bash\ndeclare -A bad\n", encoding="utf-8")
    assert lint_main([str(bad_file)]) == 1
    assert lint_main([str(tmp_path / "missing.sh")]) == 1

    # Breaking a module causes `build_main` to fail during lint step.
    mod1 = proj / "src" / "shell" / "10_mod.sh"
    mod1.write_text("#!/bin/bash\nmapfile -t arr < /etc/hosts\n", encoding="utf-8")
    assert build_main(["--project-dir", str(proj)]) == 1
