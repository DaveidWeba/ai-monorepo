"""Tests for safety guards: symlink/TOCTOU refusal, MDM/EDR/RMM protection, exclusions,
running apps, open SQLite handles, Time Machine/SMB snapshot blocks, and VPN DNS skip."""

from __future__ import annotations

from conftest import MockMacOS


def test_symlink_and_toctou_escape_refused_in_user_home(mock_macos: MockMacOS) -> None:
    """Symlink or intermediate directory symlink inside user home never touches external target."""
    mock_macos.set_tahoe_arm64()
    mock_macos.make_user("alice", uid=501)

    secret_file = mock_macos.make_old_file("/etc/secret", days_old=60, content="TOP_SECRET")
    secret_dir_file = mock_macos.make_old_file(
        "/etc/secret_dir/important.txt",
        days_old=60,
        content="KEEP_INTACT",
    )

    # Direct file symlink inside user's Caches pointing outside home.
    evil_link = mock_macos.path("/Users/alice/Library/Caches/evil_secret")
    evil_link.symlink_to(secret_file)

    # Intermediate directory symlink inside user's Caches pointing outside home.
    evil_dir_link = mock_macos.path("/Users/alice/Library/Caches/evil_dir")
    evil_dir_link.symlink_to(mock_macos.path("/etc/secret_dir"))

    # Also test a legitimate stale non-symlink cache file to prove cleanup still runs safely.
    legit_stale = mock_macos.make_old_file(
        "/Users/alice/Library/Caches/com.example.TempCache/stale.bin",
        days_old=30,
        content="clean-me",
    )

    res = mock_macos.run_maintenance(
        env={
            "maintenanceProfile": "Deep",
            "minAgeDays": "0",
            "dryRun": "false",
        },
        clear_calls=True,
    )

    assert res.returncode == 0, res.stderr + res.stdout
    assert secret_file.exists()
    assert secret_file.read_text(encoding="utf-8") == "TOP_SECRET"
    assert secret_dir_file.exists()
    assert secret_dir_file.read_text(encoding="utf-8") == "KEEP_INTACT"
    assert not legit_stale.exists()

    # Also verify `safe_remove_user_path` directly refuses symlink traversal.
    direct = mock_macos.run_bash_snippet(
        f"""
        safe_remove_user_path \
            "{mock_macos.path('/Users/alice/Library/Caches/evil_dir/important.txt')}" \
            "{mock_macos.path('/Users/alice')}" \
            501 "users" "test-escape"
        """,
    )
    assert direct.returncode != 0
    assert secret_dir_file.exists()


def test_enterprise_mdm_edr_rmm_safari_and_powerlog_preserved_under_deep(
    mock_macos: MockMacOS,
) -> None:
    """Protected MDM/EDR/RMM, system com.apple.Safari, Safari user data, and PowerLog stay safe."""
    mock_macos.set_tahoe_arm64()
    mock_macos.make_user("alice", uid=501)

    protected_system_paths = [
        "/Library/Caches/com.centrastage.aem/agent.cache",
        "/Library/Caches/com.datto.rmm/state.dat",
        "/Library/Caches/com.kaseya.agent/agent.db",
        "/Library/Caches/com.huntress.agent/telemetry.bin",
        "/Library/Caches/com.crowdstrike.falcon/sensor.cache",
        "/Library/Caches/com.sentinelone.agent/edr.cache",
        "/Library/Caches/com.jamf.management/policy.cache",
        "/Library/Caches/com.kandji.agent/mdm.cache",
        "/Library/Caches/com.apple.Safari/Cache.db",
        "/private/var/db/powerlog/CurrentPowerlog.PLSQL",
    ]
    protected_user_paths = [
        "/Users/alice/Library/Caches/com.centrastage.aem/tray.cache",
        "/Users/alice/Library/Caches/com.crowdstrike.falcon/ui.cache",
        "/Users/alice/Library/Safari/Bookmarks.plist",
        "/Users/alice/Library/Safari/History.db",
    ]

    created_protected = [
        mock_macos.make_old_file(p, days_old=90, content="protected")
        for p in protected_system_paths + protected_user_paths
    ]
    expendable = mock_macos.make_old_file(
        "/Library/Caches/com.vendor.Expendable/old.cache",
        days_old=90,
        content="expendable",
    )

    res = mock_macos.run_maintenance(
        env={
            "maintenanceProfile": "Deep",
            "minAgeDays": "0",
            "dryRun": "false",
        },
        clear_calls=True,
    )

    assert res.returncode == 0, res.stderr + res.stdout
    for path in created_protected:
        assert path.exists(), f"Protected path was unexpectedly deleted: {path}"
    assert not expendable.exists()


def test_custom_exclusions_protect_exact_and_ancestor_descendant_paths(
    mock_macos: MockMacOS,
) -> None:
    """`customExclusions` protects matching path plus ancestor/descendant overlap paths."""
    mock_macos.set_tahoe_arm64()
    mock_macos.make_user("alice", uid=501)

    kept_exact = mock_macos.make_old_file(
        "/Users/alice/Library/Caches/com.keep.Exact/item.bin",
        days_old=45,
        content="keep-exact",
    )
    kept_descendant = mock_macos.make_old_file(
        "/Users/alice/Library/Caches/com.keep.Exact/nested/deep.bin",
        days_old=45,
        content="keep-desc",
    )
    kept_parent_sibling = mock_macos.make_old_file(
        "/Library/Caches/com.parent.Vendor/sub/pinned/data.bin",
        days_old=45,
        content="keep-pinned",
    )
    kept_other_in_parent = mock_macos.make_old_file(
        "/Library/Caches/com.parent.Vendor/sub/pinned/extra.bin",
        days_old=45,
        content="keep-pinned-extra",
    )
    removed_unexcluded = mock_macos.make_old_file(
        "/Users/alice/Library/Caches/com.remove.Other/old.bin",
        days_old=45,
        content="delete-me",
    )

    exclusions = (
        "/Users/alice/Library/Caches/com.keep.Exact,"
        "/Library/Caches/com.parent.Vendor/sub/pinned"
    )
    res = mock_macos.run_maintenance(
        env={
            "maintenanceProfile": "Deep",
            "minAgeDays": "0",
            "customExclusions": exclusions,
            "dryRun": "false",
        },
        clear_calls=True,
    )

    assert res.returncode == 0, res.stderr + res.stdout
    assert kept_exact.exists()
    assert kept_descendant.exists()
    assert kept_parent_sibling.exists()
    assert kept_other_in_parent.exists()
    assert not removed_unexcluded.exists()


def test_running_process_and_open_sqlite_wal_protect_live_caches(
    mock_macos: MockMacOS,
) -> None:
    """Running apps (`Google Chrome`, `Slack`) and open `-wal` `lsof` handles protect caches."""
    mock_macos.set_tahoe_arm64()
    mock_macos.make_user(
        "alice",
        uid=501,
        home_files={
            "Library/Caches/Google/Chrome/Default/Cache/data_0": ("chrome-cache", 30),
            "Library/Caches/com.tinyspeck.slackmacgap/Cache/data_0": ("slack-cache", 30),
            "Library/Caches/Firefox/Profiles/default/cache2/entries/abc": ("ff-cache", 30),
            "Library/Caches/com.sqlite.LiveApp/state.db": ("sqlite-main", 30),
            "Library/Caches/com.sqlite.LiveApp/state.db-wal": ("sqlite-wal", 30),
            "Library/Caches/com.sqlite.LiveApp/state.db-shm": ("sqlite-shm", 30),
        },
    )
    mock_macos.configure(
        processes=["Google Chrome", "Slack"],
        open_paths=["/Users/alice/Library/Caches/com.sqlite.LiveApp/state.db-wal"],
    )

    chrome_cache = mock_macos.path("/Users/alice/Library/Caches/Google/Chrome/Default/Cache/data_0")
    slack_cache = mock_macos.path(
        "/Users/alice/Library/Caches/com.tinyspeck.slackmacgap/Cache/data_0"
    )
    firefox_cache = mock_macos.path(
        "/Users/alice/Library/Caches/Firefox/Profiles/default/cache2/entries/abc"
    )
    sqlite_db = mock_macos.path("/Users/alice/Library/Caches/com.sqlite.LiveApp/state.db")
    sqlite_wal = mock_macos.path("/Users/alice/Library/Caches/com.sqlite.LiveApp/state.db-wal")
    sqlite_shm = mock_macos.path("/Users/alice/Library/Caches/com.sqlite.LiveApp/state.db-shm")

    res = mock_macos.run_maintenance(
        env={
            "maintenanceProfile": "Standard",
            "minAgeDays": "7",
            "dryRun": "false",
        },
        clear_calls=True,
    )

    assert res.returncode == 0, res.stderr + res.stdout
    assert chrome_cache.exists()
    assert slack_cache.exists()
    assert sqlite_db.exists()
    assert sqlite_wal.exists()
    assert sqlite_shm.exists()
    assert not firefox_cache.exists()


def test_smb_mount_and_active_timemachine_block_snapshot_thinning(
    mock_macos: MockMacOS,
) -> None:
    """Mounted SMB share or running Time Machine blocks `tmutil thinlocalsnapshots`."""
    mock_macos.set_tahoe_arm64()
    mock_macos.make_user("alice", uid=501)

    # 1. Mounted SMB volume blocks snapshot thinning.
    mock_macos.configure(
        snapshots=["2026-12-07-010000", "2026-12-07-020000"],
        tm_running=False,
        mounts=[
            "/dev/disk3s1s1 on / (apfs, sealed, local, read-only, journaled)",
            "//alice@nas.local/Share on /Volumes/Share (smbfs, nodev, nosuid, mounted by alice)",
        ],
    )
    res_smb = mock_macos.run_maintenance(
        env={"maintenanceProfile": "Standard", "dryRun": "false"},
        clear_calls=True,
    )
    assert res_smb.returncode == 0, res_smb.stderr + res_smb.stdout
    assert not any("thinlocalsnapshots" in c for c in mock_macos.read_calls())

    # 2. Local mounts only, but Time Machine Running = 1 blocks snapshot thinning.
    mock_macos.configure(
        tm_running=True,
        mounts=[
            "/dev/disk3s1s1 on / (apfs, sealed, local, read-only, journaled)",
            "/dev/disk3s5 on /System/Volumes/Data (apfs, local, journaled, nobrowse)",
        ],
    )
    res_tm = mock_macos.run_maintenance(
        env={"maintenanceProfile": "Standard", "dryRun": "false"},
        clear_calls=True,
    )
    assert res_tm.returncode == 0, res_tm.stderr + res_tm.stdout
    assert not any("thinlocalsnapshots" in c for c in mock_macos.read_calls())

    # 3. Local mounts only and Time Machine idle -> `tmutil thinlocalsnapshots` executes.
    mock_macos.configure(tm_running=False)
    res_ok = mock_macos.run_maintenance(
        env={"maintenanceProfile": "Standard", "dryRun": "false"},
        clear_calls=True,
    )
    assert res_ok.returncode == 0, res_ok.stderr + res_ok.stdout
    assert any(
        c.startswith("tmutil thinlocalsnapshots / 10000000000")
        for c in mock_macos.read_calls()
    )


def test_active_vpn_controls_dns_flush_via_skip_dns_on_vpn(mock_macos: MockMacOS) -> None:
    """Active `utun3` with IPv4 skips DNS flush when `skipDnsOnVpn=true`, runs when `false`."""
    mock_macos.set_tahoe_arm64()
    mock_macos.make_user("alice", uid=501)
    mock_macos.configure(vpn_active=True)

    res_skip = mock_macos.run_maintenance(
        env={
            "maintenanceProfile": "Standard",
            "skipDnsOnVpn": "true",
            "dryRun": "false",
        },
        clear_calls=True,
    )
    assert res_skip.returncode == 0, res_skip.stderr + res_skip.stdout
    skip_calls = mock_macos.read_calls()
    assert not any(c.startswith("dscacheutil") for c in skip_calls)
    assert not any("mDNSResponder" in c for c in skip_calls)
    assert "DNS flush skipped (active VPN)" in (res_skip.stdout + res_skip.stderr)

    res_force = mock_macos.run_maintenance(
        env={
            "maintenanceProfile": "Standard",
            "skipDnsOnVpn": "false",
            "dryRun": "false",
        },
        clear_calls=True,
    )
    assert res_force.returncode == 0, res_force.stderr + res_force.stdout
    force_calls = mock_macos.read_calls()
    assert "dscacheutil -flushcache" in force_calls
    assert "killall -HUP mDNSResponder" in force_calls


def test_battery_power_and_active_installer_and_lock_guards(mock_macos: MockMacOS) -> None:
    """Battery skips diskutil verifyVolume, active installer protects app, stale lock recovers."""
    mock_macos.set_tahoe_arm64()
    mock_macos.make_user("alice", uid=501)
    installer = mock_macos.make_old_file(
        "/Applications/Install macOS Tahoe.app/Contents/Info.plist",
        days_old=30,
        content="plist",
    )
    mock_macos.configure(
        battery_present=True,
        ac_power=False,
        processes=["InstallAssistant"],
    )

    # Stale lock directory (dead PID) should be recovered cleanly.
    lock_dir = mock_macos.path("/var/run/datto-mac-maint.lock")
    lock_dir.mkdir(parents=True, exist_ok=True)
    (lock_dir / "pid").write_text("999999\n", encoding="utf-8")

    res = mock_macos.run_maintenance(
        env={
            "maintenanceProfile": "Conservative",
            "verifyDiskVolume": "true",
            "cleanMacOsInstallers": "true",
            "dryRun": "false",
        },
        clear_calls=True,
    )
    assert res.returncode == 0, res.stderr + res.stdout
    calls = mock_macos.read_calls()
    assert not any(c.startswith("diskutil ") for c in calls)
    assert installer.exists()
    assert not lock_dir.exists()

