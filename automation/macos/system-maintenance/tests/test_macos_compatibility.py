"""Tests for macOS 26 Tahoe / macOS 11 Big Sur, ARM64 / Rosetta 2 / Intel, and FDA handling."""

from __future__ import annotations

from conftest import MockMacOS


def test_tahoe_arm64_native_compatibility(mock_macos: MockMacOS) -> None:
    """macOS 26 Tahoe ARM64 native avoids periodic/lsregister -kill and handles brew & Rosetta."""
    mock_macos.set_tahoe_arm64()
    mock_macos.set_fda(True)
    mock_macos.make_user("alice", uid=501)
    rosetta_pkg = mock_macos.make_old_file(
        "/Library/Apple/usr/share/rosetta/rosetta_update_bundle/update.pkg",
        days_old=30,
        content="rosetta-installer",
    )

    res = mock_macos.run_maintenance(
        env={
            "maintenanceProfile": "Developer",
            "dryRun": "false",
        },
        clear_calls=True,
    )

    assert res.returncode == 0, res.stderr + res.stdout
    combined = res.stdout + "\n" + res.stderr
    assert "macOS 26.1" in combined
    assert "arm64 (native)" in combined
    assert "UNAVAILABLE" in combined or "periodic command not present" in combined

    calls = mock_macos.read_calls()
    assert not any(c.startswith("periodic") for c in calls)
    assert any(c.startswith("lsregister ") and "-gc" in c for c in calls)
    assert not any(c.startswith("lsregister ") and "-kill" in c for c in calls)
    assert any(c.startswith("brew cleanup") for c in calls)
    assert not rosetta_pkg.exists()


def test_tahoe_rosetta_bundle_cleaned_under_deep_profile(mock_macos: MockMacOS) -> None:
    """Deep profile also cleans stale Rosetta update bundle on ARM64 Tahoe."""
    mock_macos.set_tahoe_arm64()
    mock_macos.make_user("alice", uid=501)
    rosetta_pkg = mock_macos.make_old_file(
        "/Library/Apple/usr/share/rosetta/rosetta_update_bundle/payload.pkg",
        days_old=14,
        content="rosetta-deep",
    )

    res = mock_macos.run_maintenance(
        env={
            "maintenanceProfile": "Deep",
            "dryRun": "false",
        },
        clear_calls=True,
    )

    assert res.returncode == 0, res.stderr + res.stdout
    assert not rosetta_pkg.exists()


def test_tahoe_rosetta2_translation_detected(mock_macos: MockMacOS) -> None:
    """Rosetta 2 (`uname -m=x86_64`, `proc_translated=1`) is detected as `arm64 (rosetta)`."""
    mock_macos.set_tahoe_rosetta()
    mock_macos.make_user("alice", uid=501)
    rosetta_pkg = mock_macos.make_old_file(
        "/Library/Apple/usr/share/rosetta/rosetta_update_bundle/update.pkg",
        days_old=30,
        content="rosetta-bin",
    )

    res = mock_macos.run_maintenance(
        env={
            "maintenanceProfile": "Developer",
            "dryRun": "false",
        },
        clear_calls=True,
    )

    assert res.returncode == 0, res.stderr + res.stdout
    assert "arm64 (rosetta)" in res.stdout

    calls = mock_macos.read_calls()
    assert any(c.startswith("brew cleanup") for c in calls)
    assert any(
        "/opt/homebrew/bin/brew" in c for c in calls if c.startswith("sudo ")
    ) or any(c.startswith("brew cleanup") for c in calls)
    assert not rosetta_pkg.exists()


def test_big_sur_intel_periodic_runs_when_missing_or_stale_and_skips_rosetta(
    mock_macos: MockMacOS,
) -> None:
    """Big Sur Intel runs periodic when daily.out missing/stale, uses /usr/local brew."""
    mock_macos.set_big_sur_intel()
    mock_macos.make_user("alice", uid=501)
    rosetta_pkg = mock_macos.make_old_file(
        "/Library/Apple/usr/share/rosetta/rosetta_update_bundle/update.pkg",
        days_old=30,
        content="keep-on-intel",
    )

    # 1. Missing /var/log/daily.out -> periodic runs.
    res_missing = mock_macos.run_maintenance(
        env={
            "maintenanceProfile": "Developer",
            "dryRun": "false",
        },
        clear_calls=True,
    )
    assert res_missing.returncode == 0, res_missing.stderr + res_missing.stdout
    assert "macOS 11.7.10" in res_missing.stdout
    assert "x86_64" in res_missing.stdout

    calls = mock_macos.read_calls()
    assert "periodic daily weekly monthly" in calls
    assert any(c.startswith("brew cleanup") for c in calls)
    assert any("/usr/local/bin/brew" in c for c in calls if c.startswith("sudo "))
    # Rosetta bundle must remain untouched on Intel x86_64.
    assert rosetta_pkg.exists()

    # 2. Stale /var/log/daily.out (>= 7 days) -> periodic runs again.
    mock_macos.make_old_file("/var/log/daily.out", days_old=10, content="old periodic log")
    res_stale = mock_macos.run_maintenance(
        env={
            "maintenanceProfile": "Conservative",
            "dryRun": "false",
        },
        clear_calls=True,
    )
    assert res_stale.returncode == 0, res_stale.stderr + res_stale.stdout
    assert "periodic daily weekly monthly" in mock_macos.read_calls()

    # 3. Fresh /var/log/daily.out (< 7 days) -> periodic skipped cleanly (UNCHANGED).
    mock_macos.make_file("/var/log/daily.out", content="fresh periodic log")
    res_fresh = mock_macos.run_maintenance(
        env={
            "maintenanceProfile": "Conservative",
            "dryRun": "false",
        },
        clear_calls=True,
    )
    assert res_fresh.returncode == 0, res_fresh.stderr + res_fresh.stdout
    assert not any(c.startswith("periodic") for c in mock_macos.read_calls())
    assert "UNCHANGED" in (res_fresh.stdout + res_fresh.stderr)


def test_fda_denied_vs_granted_controls_containers_and_trash(mock_macos: MockMacOS) -> None:
    """Sandboxed containers and Trash skip gracefully on DENIED FDA and clean on GRANTED FDA."""
    mock_macos.set_tahoe_arm64()
    mock_macos.make_user(
        "alice",
        uid=501,
        home_files={
            "Library/Containers/com.example.SandboxApp/Data/Library/Caches/cache.dat": (
                "sandbox-cache",
                30,
            ),
            ".Trash/old_trash.txt": ("trash-data", 40),
            "Library/Caches/com.example.OpenApp/cache.dat": ("regular-cache", 30),
        },
    )

    sandbox_file = mock_macos.path(
        "/Users/alice/Library/Containers/com.example.SandboxApp/Data/Library/Caches/cache.dat"
    )
    trash_file = mock_macos.path("/Users/alice/.Trash/old_trash.txt")
    regular_file = mock_macos.path("/Users/alice/Library/Caches/com.example.OpenApp/cache.dat")

    # FDA Denied: sandboxed containers and Trash must remain untouched.
    mock_macos.set_fda(False)
    res_denied = mock_macos.run_maintenance(
        env={
            "maintenanceProfile": "Deep",
            "cleanTrashDays": "30",
            "dryRun": "false",
        },
        clear_calls=True,
    )
    assert res_denied.returncode == 0, res_denied.stderr + res_denied.stdout
    assert "Full Disk Access: DENIED" in res_denied.stdout
    assert sandbox_file.exists()
    assert trash_file.exists()
    assert not regular_file.exists()

    # Re-create regular file, grant FDA: sandboxed containers and Trash are now cleaned.
    mock_macos.make_old_file(
        "/Users/alice/Library/Caches/com.example.OpenApp/cache.dat",
        days_old=30,
        content="regular-cache",
    )
    mock_macos.set_fda(True)
    res_granted = mock_macos.run_maintenance(
        env={
            "maintenanceProfile": "Deep",
            "cleanTrashDays": "30",
            "dryRun": "false",
        },
        clear_calls=True,
    )
    assert res_granted.returncode == 0, res_granted.stderr + res_granted.stdout
    assert "Full Disk Access: GRANTED" in res_granted.stdout
    assert not sandbox_file.exists()
    assert not trash_file.exists()
    assert not regular_file.exists()
