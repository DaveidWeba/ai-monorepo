"""Tests for maintenance profiles, user targeting, Datto RMM UDF reporting, exit codes, and logs."""

from __future__ import annotations

import os
import re
import shlex
import xml.etree.ElementTree as ET
from pathlib import Path

import pytest
from conftest import MockMacOS


def _populate_all_cleanup_targets(mock_macos: MockMacOS) -> list[Path]:
    """Create representative aged artifacts across all cleanup categories for user `alice`."""
    mock_macos.make_user(
        "alice",
        uid=501,
        home_files={
            "Library/Caches/com.example.UserApp/cache.bin": ("user-cache", 30),
            "Library/Logs/com.example.UserApp/app.log": ("user-log", 30),
            "Library/Caches/Google/Chrome/Default/Cache/data_0": ("chrome", 30),
            "Library/Caches/com.tinyspeck.slackmacgap/Cache/data_0": ("slack", 30),
            "Library/Saved Application State/com.example.App.savedState/data.data": ("saved", 30),
            "Downloads/installer.crdownload": ("partial-dl", 30),
            "Downloads/archive.download/part": ("safari-dl", 30),
            "Downloads/file.part": ("part-dl", 30),
            "Library/Mail Downloads/attachment.pdf": ("mail-dl", 40),
            "Library/Developer/Xcode/DerivedData/Demo-abc/Build/out.o": ("xcode", 30),
            ".npm/_cacache/index-v5/item": ("npm-cache", 30),
            "Library/Caches/pip/wheels/pkg.whl": ("pip-cache", 30),
            ".cargo/registry/cache/index.crates.io/crate.crate": ("cargo-cache", 30),
            ".Trash/old_doc.txt": ("trash-old", 40),
        },
    )
    sys_cache = mock_macos.make_old_file(
        "/Library/Caches/com.vendor.SysCache/cache.bin",
        days_old=30,
        content="sys-cache",
    )
    sys_log = mock_macos.make_old_file(
        "/Library/Logs/com.vendor.SysLog/service.log",
        days_old=30,
        content="sys-log",
    )
    rosetta_pkg = mock_macos.make_old_file(
        "/Library/Apple/usr/share/rosetta/rosetta_update_bundle/update.pkg",
        days_old=30,
        content="rosetta",
    )
    return [
        sys_cache,
        sys_log,
        rosetta_pkg,
        mock_macos.path("/Users/alice/Library/Caches/com.example.UserApp/cache.bin"),
        mock_macos.path("/Users/alice/Library/Logs/com.example.UserApp/app.log"),
        mock_macos.path("/Users/alice/Library/Caches/Google/Chrome/Default/Cache/data_0"),
        mock_macos.path("/Users/alice/Library/Caches/com.tinyspeck.slackmacgap/Cache/data_0"),
        mock_macos.path(
            "/Users/alice/Library/Saved Application State/com.example.App.savedState/data.data"
        ),
        mock_macos.path("/Users/alice/Downloads/installer.crdownload"),
        mock_macos.path("/Users/alice/Downloads/file.part"),
        mock_macos.path("/Users/alice/Library/Mail Downloads/attachment.pdf"),
        mock_macos.path("/Users/alice/Library/Developer/Xcode/DerivedData/Demo-abc/Build/out.o"),
        mock_macos.path("/Users/alice/.npm/_cacache/index-v5/item"),
        mock_macos.path("/Users/alice/Library/Caches/pip/wheels/pkg.whl"),
        mock_macos.path("/Users/alice/.cargo/registry/cache/index.crates.io/crate.crate"),
        mock_macos.path("/Users/alice/.Trash/old_doc.txt"),
    ]


@pytest.mark.parametrize(
    ("profile", "dry_run"),
    [
        ("Deep", "true"),
        ("AuditOnly", "false"),
    ],
)
def test_dry_run_and_audit_only_make_zero_deletions(
    mock_macos: MockMacOS,
    profile: str,
    dry_run: str,
) -> None:
    """`dryRun=true` and `maintenanceProfile=AuditOnly` never delete files or mutate values.xml."""
    mock_macos.set_tahoe_arm64()
    mock_macos.set_fda(True)
    mock_macos.configure(snapshots=["2026-12-07-010000"])
    targets = _populate_all_cleanup_targets(mock_macos)
    xml_path = mock_macos.write_values_xml(entries={"Custom2": "untouched"})
    xml_before = xml_path.read_text(encoding="utf-8")

    res = mock_macos.run_maintenance(
        env={
            "maintenanceProfile": profile,
            "dryRun": dry_run,
            "cleanTrashDays": "30",
            "udfSlot": "15",
        },
        clear_calls=True,
    )

    assert res.returncode == 0, res.stderr + res.stdout
    assert "DRY-RUN" in res.stdout
    for path in targets:
        assert path.exists(), f"{profile} (dryRun={dry_run}) deleted {path}"
    assert xml_path.read_text(encoding="utf-8") == xml_before

    calls = mock_macos.read_calls()
    assert not any("thinlocalsnapshots" in c for c in calls)
    assert not any(c.startswith("dscacheutil") for c in calls)
    assert not any(c.startswith("lsregister") for c in calls)
    assert not any(c == "brew cleanup" for c in calls)


def test_target_users_filtering(mock_macos: MockMacOS) -> None:
    """`targetUsers` filters accurately across ALL, CONSOLE, NONE, and explicit usernames."""
    mock_macos.set_tahoe_arm64()

    def seed_two_users() -> tuple[Path, Path]:
        mock_macos.make_user(
            "alice",
            uid=501,
            home_files={"Library/Caches/com.example.App/cache.bin": ("a", 30)},
            set_console=True,
        )
        mock_macos.make_user(
            "bob",
            uid=502,
            home_files={"Library/Caches/com.example.App/cache.bin": ("b", 30)},
            set_console=False,
        )
        return (
            mock_macos.path("/Users/alice/Library/Caches/com.example.App/cache.bin"),
            mock_macos.path("/Users/bob/Library/Caches/com.example.App/cache.bin"),
        )

    # 1. NONE -> both preserved
    alice_f, bob_f = seed_two_users()
    res_none = mock_macos.run_maintenance(
        env={"maintenanceProfile": "Standard", "targetUsers": "NONE", "dryRun": "false"}
    )
    assert res_none.returncode == 0, res_none.stderr + res_none.stdout
    assert alice_f.exists()
    assert bob_f.exists()

    # 2. CONSOLE (alice) -> alice cleaned, bob preserved
    res_console = mock_macos.run_maintenance(
        env={"maintenanceProfile": "Standard", "targetUsers": "CONSOLE", "dryRun": "false"}
    )
    assert res_console.returncode == 0, res_console.stderr + res_console.stdout
    assert not alice_f.exists()
    assert bob_f.exists()

    # 3. Explicit "alice" -> alice cleaned, bob preserved
    alice_f, bob_f = seed_two_users()
    res_alice = mock_macos.run_maintenance(
        env={"maintenanceProfile": "Standard", "targetUsers": "alice", "dryRun": "false"}
    )
    assert res_alice.returncode == 0, res_alice.stderr + res_alice.stdout
    assert not alice_f.exists()
    assert bob_f.exists()

    # 4. ALL -> both cleaned
    alice_f, bob_f = seed_two_users()
    res_all = mock_macos.run_maintenance(
        env={"maintenanceProfile": "Standard", "targetUsers": "ALL", "dryRun": "false"}
    )
    assert res_all.returncode == 0, res_all.stderr + res_all.stdout
    assert not alice_f.exists()
    assert not bob_f.exists()


def test_profile_differentiation_conservative_standard_deep_developer(
    mock_macos: MockMacOS,
) -> None:
    """Profiles progressively enable browser/app/snapshots, Trash/Mail, and dev caches."""
    mock_macos.set_tahoe_arm64()
    mock_macos.set_fda(True)

    # Conservative: cleans aged system caches (>=14d) / logs (>=7d); keeps Chrome/Slack/Trash/Xcode.
    _populate_all_cleanup_targets(mock_macos)
    mock_macos.configure(snapshots=["2026-12-07-010000"])
    res_con = mock_macos.run_maintenance(
        env={"maintenanceProfile": "Conservative", "dryRun": "false"},
        clear_calls=True,
    )
    assert res_con.returncode == 0, res_con.stderr + res_con.stdout
    assert not mock_macos.path("/Library/Caches/com.vendor.SysCache/cache.bin").exists()
    assert not mock_macos.path("/Library/Logs/com.vendor.SysLog/service.log").exists()
    assert mock_macos.path(
        "/Users/alice/Library/Caches/Google/Chrome/Default/Cache/data_0"
    ).exists()
    assert mock_macos.path(
        "/Users/alice/Library/Caches/com.tinyspeck.slackmacgap/Cache/data_0"
    ).exists()
    assert mock_macos.path("/Users/alice/.Trash/old_doc.txt").exists()
    assert mock_macos.path(
        "/Users/alice/Library/Developer/Xcode/DerivedData/Demo-abc/Build/out.o"
    ).exists()
    assert not any("thinlocalsnapshots" in c for c in mock_macos.read_calls())

    # Standard: cleans Chrome, Slack, SavedState, incomplete downloads, snapshots;
    # leaves Trash, Mail Downloads, and Xcode untouched.
    _populate_all_cleanup_targets(mock_macos)
    res_std = mock_macos.run_maintenance(
        env={"maintenanceProfile": "Standard", "dryRun": "false"},
        clear_calls=True,
    )
    assert res_std.returncode == 0, res_std.stderr + res_std.stdout
    assert not mock_macos.path(
        "/Users/alice/Library/Caches/Google/Chrome/Default/Cache/data_0"
    ).exists()
    assert not mock_macos.path(
        "/Users/alice/Library/Caches/com.tinyspeck.slackmacgap/Cache/data_0"
    ).exists()
    assert not mock_macos.path(
        "/Users/alice/Library/Saved Application State/com.example.App.savedState/data.data"
    ).exists()
    assert not mock_macos.path("/Users/alice/Downloads/installer.crdownload").exists()
    assert not mock_macos.path("/Users/alice/Downloads/file.part").exists()
    assert any("thinlocalsnapshots" in c for c in mock_macos.read_calls())
    assert mock_macos.path("/Users/alice/.Trash/old_doc.txt").exists()
    assert mock_macos.path("/Users/alice/Library/Mail Downloads/attachment.pdf").exists()
    assert mock_macos.path(
        "/Users/alice/Library/Developer/Xcode/DerivedData/Demo-abc/Build/out.o"
    ).exists()

    # Deep: cleans Trash >= 30d (keeps < 30d) and Mail Downloads >= 30d (keeps < 30d).
    _populate_all_cleanup_targets(mock_macos)
    fresh_trash = mock_macos.make_old_file(
        "/Users/alice/.Trash/recent_doc.txt",
        days_old=5,
        content="keep-recent-trash",
    )
    fresh_mail = mock_macos.make_old_file(
        "/Users/alice/Library/Mail Downloads/recent.pdf",
        days_old=5,
        content="keep-recent-mail",
    )
    res_deep = mock_macos.run_maintenance(
        env={"maintenanceProfile": "Deep", "dryRun": "false"},
        clear_calls=True,
    )
    assert res_deep.returncode == 0, res_deep.stderr + res_deep.stdout
    assert not mock_macos.path("/Users/alice/.Trash/old_doc.txt").exists()
    assert not mock_macos.path("/Users/alice/Library/Mail Downloads/attachment.pdf").exists()
    assert fresh_trash.exists()
    assert fresh_mail.exists()

    # Developer: runs brew, Xcode DerivedData, xcrun simctl, npm/pip/cargo in user context.
    _populate_all_cleanup_targets(mock_macos)
    res_dev = mock_macos.run_maintenance(
        env={"maintenanceProfile": "Developer", "dryRun": "false"},
        clear_calls=True,
    )
    assert res_dev.returncode == 0, res_dev.stderr + res_dev.stdout
    calls = mock_macos.read_calls()
    assert any("brew cleanup" in c for c in calls)
    assert any("xcrun simctl delete unavailable" in c for c in calls)
    assert any(c.startswith("sudo -n -u #501 ") and "xcrun" in c for c in calls)
    assert not mock_macos.path(
        "/Users/alice/Library/Developer/Xcode/DerivedData/Demo-abc/Build/out.o"
    ).exists()
    assert not mock_macos.path("/Users/alice/.npm/_cacache/index-v5/item").exists()
    assert not mock_macos.path("/Users/alice/Library/Caches/pip/wheels/pkg.whl").exists()
    assert not mock_macos.path(
        "/Users/alice/.cargo/registry/cache/index.crates.io/crate.crate"
    ).exists()


def test_datto_udf_values_xml_lifecycle_and_xml_escaping(mock_macos: MockMacOS) -> None:
    """UDF writes preserve siblings, enforce <=255 chars, escape XML, and respect slot 1/dryRun."""
    mock_macos.set_tahoe_arm64()
    mock_macos.make_user("alice", uid=501)
    xml_path = mock_macos.write_values_xml(
        entries={"Custom2": "ransomware-keep", "Custom15": "stale-summary"}
    )
    baseline = xml_path.read_text(encoding="utf-8")

    # 1. udfSlot=1 rejected with warning; values.xml untouched.
    res_slot1 = mock_macos.run_maintenance(
        env={"maintenanceProfile": "Conservative", "udfSlot": "1", "dryRun": "false"}
    )
    assert res_slot1.returncode == 0, res_slot1.stderr + res_slot1.stdout
    assert "udfSlot=1" in (res_slot1.stdout + res_slot1.stderr)
    assert xml_path.read_text(encoding="utf-8") == baseline

    # 2. Empty udfSlot leaves values.xml untouched.
    res_empty = mock_macos.run_maintenance(
        env={"maintenanceProfile": "Conservative", "udfSlot": "", "dryRun": "false"}
    )
    assert res_empty.returncode == 0
    assert xml_path.read_text(encoding="utf-8") == baseline

    # 3. dryRun=true leaves values.xml untouched even with udfSlot=15.
    res_dry = mock_macos.run_maintenance(
        env={"maintenanceProfile": "Conservative", "udfSlot": "15", "dryRun": "true"}
    )
    assert res_dry.returncode == 0
    assert xml_path.read_text(encoding="utf-8") == baseline

    # 4. Live udfSlot=15 auto-discovers values.xml, updates Custom15, preserves Custom2.
    res_live = mock_macos.run_maintenance(
        env={"maintenanceProfile": "Conservative", "udfSlot": "15", "dryRun": "false"}
    )
    assert res_live.returncode == 0, res_live.stderr + res_live.stdout
    updated_text = xml_path.read_text(encoding="utf-8")
    tree = ET.fromstring(updated_text)
    vals = {elem.attrib["name"]: (elem.attrib.get("type"), elem.text or "") for elem in tree}
    assert vals["Custom2"] == ("string", "ransomware-keep")
    assert "Custom15" in vals
    assert vals["Custom15"][0] == "string"
    assert len(vals["Custom15"][1]) <= 255
    assert "macOS 26.1" in vals["Custom15"][1]
    assert "Conservative" in vals["Custom15"][1]
    assert updated_text.count('name="Custom15"') == 1

    # 5. DATTO_UDF_XML_PATH override works and `xml_escape` handles XML special characters.
    custom_xml = mock_macos.base_dir / "custom_values.xml"
    custom_xml.write_text(
        '<?xml version="1.0" encoding="utf-8"?>\n<values>\n'
        '  <value name="Custom3" type="string">keep</value>\n</values>\n',
        encoding="utf-8",
    )
    res_override = mock_macos.run_maintenance(
        env={
            "maintenanceProfile": "Conservative",
            "udfSlot": "20",
            "dryRun": "false",
            "DATTO_UDF_XML_PATH": str(custom_xml),
        }
    )
    assert res_override.returncode == 0
    override_tree = ET.fromstring(custom_xml.read_text(encoding="utf-8"))
    override_vals = {elem.attrib["name"]: (elem.text or "") for elem in override_tree}
    assert override_vals["Custom3"] == "keep"
    assert "Custom20" in override_vals

    raw_special = """A & B <tag> "dq" 'sq'"""
    esc_res = mock_macos.run_bash_snippet(f"xml_escape {shlex.quote(raw_special)}")
    assert esc_res.returncode == 0
    assert esc_res.stdout == "A &amp; B &lt;tag&gt; &quot;dq&quot; &apos;sq&apos;"

    # 6. End-to-end `write_datto_udf` escapes XML chars and truncates values strictly <= 255 chars.
    long_os = "26.1-" + ("A&<B>\"'" * 45)
    udf_res = mock_macos.run_bash_snippet(
        f"""
        CFG_UDF_SLOT=25
        CFG_DRY_RUN=0
        CFG_PROFILE_LABEL="Conservative"
        HOST_OS_VERSION={shlex.quote(long_os)}
        HOST_ARCH_HW="arm64"
        DISK_FREE_AFTER_KB=1048576
        STAT_WARNINGS=0
        STAT_TASKS_FAILED=0
        DATTO_UDF_XML_PATH={shlex.quote(str(custom_xml))}
        write_datto_udf
        """,
    )
    assert udf_res.returncode == 0, udf_res.stderr
    esc_tree = ET.fromstring(custom_xml.read_text(encoding="utf-8"))
    esc_vals = {elem.attrib["name"]: (elem.text or "") for elem in esc_tree}
    assert esc_vals["Custom3"] == "keep"
    assert len(esc_vals["Custom25"]) <= 255
    assert "A&<B>\"'" in esc_vals["Custom25"]


def test_exit_codes_and_cli_flags(mock_macos: MockMacOS) -> None:
    """Exit codes 0, 1, and 2 match invalid config, non-root live guard, and failOnWarning."""
    mock_macos.set_tahoe_arm64()
    mock_macos.make_user("alice", uid=501)

    # --help and --version exit 0 cleanly.
    assert mock_macos.run_maintenance(args=["--help"]).returncode == 0
    assert mock_macos.run_maintenance(args=["--version"]).returncode == 0

    # Invalid maintenanceProfile -> exit 1.
    res_bad_prof = mock_macos.run_maintenance(env={"maintenanceProfile": "Turbo"})
    assert res_bad_prof.returncode == 1

    # Invalid udfSlot (non-numeric or out-of-range) -> exit 1.
    assert mock_macos.run_maintenance(env={"udfSlot": "abc"}).returncode == 1
    assert mock_macos.run_maintenance(env={"udfSlot": "301"}).returncode == 1
    assert mock_macos.run_maintenance(env={"udfSlot": "0"}).returncode == 1

    # Non-root live mode -> exit 1; non-root dryRun -> exit 0.
    res_nonroot_live = mock_macos.run_maintenance(
        env={"RMM_TEST_MOCK_EUID": "501", "dryRun": "false"}
    )
    assert res_nonroot_live.returncode == 1
    res_nonroot_dry = mock_macos.run_maintenance(
        env={"RMM_TEST_MOCK_EUID": "501", "dryRun": "true"}
    )
    assert res_nonroot_dry.returncode == 0

    # failOnWarning=true with udfSlot=1 warning -> exit 2.
    res_warn2 = mock_macos.run_maintenance(
        env={
            "maintenanceProfile": "Conservative",
            "udfSlot": "1",
            "failOnWarning": "true",
            "dryRun": "false",
        }
    )
    assert res_warn2.returncode == 2


def test_local_log_creation_and_rotation_max_10(mock_macos: MockMacOS) -> None:
    """Local logs are written under RMM_LOCAL_LOG_DIR and rotated to keep at most 10 files."""
    mock_macos.set_tahoe_arm64()
    mock_macos.make_user("alice", uid=501)
    log_dir = mock_macos.path("/Library/Logs/DattoRMM-MacMaintenance")

    # Seed 12 older log files with monotonically increasing mtime.
    base_ts = 1700000000
    for idx in range(12):
        f = log_dir / f"maintenance-202601{idx + 1:02d}-000000.log"
        f.write_text(f"old log {idx}\n", encoding="utf-8")
        os.utime(f, (base_ts + idx * 100, base_ts + idx * 100))

    res = mock_macos.run_maintenance(
        env={
            "maintenanceProfile": "Conservative",
            "dryRun": "true",
            "writeLocalLog": "true",
        }
    )
    assert res.returncode == 0, res.stderr + res.stdout
    logs = sorted(log_dir.glob("*.log"))
    assert 1 <= len(logs) <= 10
    # Oldest log (index 00) must have been pruned.
    assert not (log_dir / "maintenance-20260101-000000.log").exists()
    # Latest run log contains the summary header and timestamped log entries.
    newest = max(logs, key=lambda p: p.stat().st_mtime)
    newest_text = newest.read_text(encoding="utf-8")
    assert re.search(r"\[\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}", newest_text)
    assert "Datto RMM macOS Maintenance Summary" in newest_text

    # writeLocalLog=false does not create an additional log file.
    before_count = len(list(log_dir.glob("*.log")))
    res_nolog = mock_macos.run_maintenance(
        env={
            "maintenanceProfile": "Conservative",
            "dryRun": "true",
            "writeLocalLog": "false",
        }
    )
    assert res_nolog.returncode == 0
    assert len(list(log_dir.glob("*.log"))) == before_count
