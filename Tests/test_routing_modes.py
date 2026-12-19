"""Offline routing-mode regressions; never connects to a router.

Run: python3 Tests/test_routing_modes.py
"""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

SOURCE = Path(os.environ.get('ROUTER_HELPER_SOURCE', str(
    Path(__file__).resolve().parents[1] / 'Sources/RouterPilotKit/Model/RouterHelperScript.swift')))


class RoutingModeTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='routerpilot-mode-')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.vpnsplit = self.root / 'vpnsplit'
        self.vpnsplit.mkdir(parents=True, exist_ok=True)
        self.nftables = self.root / 'nftables'
        self.nftables.mkdir(parents=True, exist_ok=True)
        self.services = self.root / 'services'
        self.services.mkdir(parents=True, exist_ok=True)
        self.dnsmasq_d = self.root / 'dnsmasq.d'
        self.dnsmasq_d.mkdir(parents=True, exist_ok=True)
        self.config = self.nftables / '36-pilot-fullvpn.nft'
        self.pin = self.vpnsplit / 'force'
        self.chain = self.root / 'chain'
        self.bypass = self.root / 'hotplug' / 'iface' / '30-pc-bypass'
        self.bypass.parent.mkdir(parents=True, exist_ok=True)
        self.bypass.write_text('BYPASS_IPS=""\n')
        self.ctl_rules = self.vpnsplit / 'device-rules'
        self.ctl_nft = self.nftables / '37-pilot-ctl.nft'
        (self.root / 'TZ').write_text('UTC0\n')
        (self.root / 'rc.common').write_text('#!/bin/sh\nexit 0\n')
        (self.root / 'rc.common').chmod(0o755)
        (self.services / 'dnsmasq').write_text('#!/bin/sh\nexit 0\n')
        (self.services / 'dnsmasq').chmod(0o755)
        (self.services / 'cron').write_text('#!/bin/sh\nexit 0\n')
        (self.services / 'cron').chmod(0o755)
        script = SOURCE.read_text().split('static let text = #"""\n', 1)[1].rsplit('\n"""#', 1)[0]
        for before, after in {
            '/etc/nftables.d/36-pilot-fullvpn.nft': str(self.config),
            '/etc/nftables.d/37-pilot-ctl.nft': str(self.ctl_nft),
            '/etc/nftables.d': str(self.nftables),
            '/usr/share/nftables.d': str(self.root / 'nftshare'),
            '/etc/vpnsplit/force': str(self.pin),
            '/etc/vpnsplit/device-rules': str(self.ctl_rules),
            '/etc/vpnsplit': str(self.vpnsplit),
            '/etc/hotplug.d/iface/30-pc-bypass': str(self.bypass),
            '/etc/hotplug.d': str(self.root / 'hotplug'),
            '/etc/init.d': str(self.services),
            '/etc/rc.common': str(self.root / 'rc.common'),
            '/etc/dnsmasq.d': str(self.dnsmasq_d),
            '/etc/crontabs/root': str(self.root / 'cron'),
            '/tmp/vpnsplit.active': str(self.root / 'active'),
            '/tmp/vpnsplit.dns-mode': str(self.root / 'dns-mode'),
            '/tmp/pilot': str(self.root / 'pilot'),
            '/sys/class/net': str(self.root / 'sys-net'),
            '/etc/TZ': str(self.root / 'TZ'),
            '/etc/sysupgrade.conf': str(self.root / 'sysupgrade.conf'),
        }.items():
            script = script.replace(before, after)
        self.helper = self.root / 'helper.sh'
        self.helper.write_text(script)
        (self.root / 'active').write_text('awg0\n')
        (self.root / 'uci').write_text('#!/bin/sh\nexit 0\n')
        (self.root / 'uci').chmod(0o755)
        (self.root / 'dnsmasq').write_text('#!/bin/sh\nexit 0\n')
        (self.root / 'dnsmasq').chmod(0o755)
        (self.root / 'ip').write_text('''#!/bin/sh
case "$*" in
    *route*show*) echo "default via 192.0.2.254 dev wan" ;;
esac
exit 0
''')
        (self.root / 'ip').chmod(0o755)
        mock = self.root / 'nft'
        mock.write_text('''#!/bin/sh
case "$1" in
list) test -f "$ROUTING_FIXTURE/chain" ;;
-c)
    if [ "$NFT_SYNTAX_FAIL" = 1 ]; then echo 'invalid nftables syntax' >&2; exit 1; fi
    exit 0 ;;
-f)
    if [ "$NFT_FAIL" = 1 ]; then echo 'nft rejected transaction' >&2; exit 1; fi
    if [ "$2" = - ]; then body=$(cat); else body=$(cat "$2"); fi
    case "$body" in
        *'delete chain'*) rm -f "$ROUTING_FIXTURE/chain" ;;
        *) printf '%s' "$body" > "$ROUTING_FIXTURE/chain" ;;
    esac ;;
*) exit 0 ;;
esac
''')
        mock.chmod(0o755)
        (self.root / 'sleep').write_text('#!/bin/sh\nexit 0\n')
        (self.root / 'sleep').chmod(0o755)
        self.env = dict(os.environ, PATH=str(self.root) + os.pathsep + os.environ['PATH'],
                        ROUTING_FIXTURE=str(self.root), NFT_FAIL='0')

    def run_mode(self, mode):
        return subprocess.run(['/bin/sh', str(self.helper), 'set-mode', mode],
                              capture_output=True, text=True, env=self.env, timeout=10)

    def run_cmd(self, *args, stdin=None):
        return subprocess.run(['/bin/sh', str(self.helper)] + list(args),
                              input=stdin, capture_output=True, text=True, env=self.env, timeout=10)

    def test_rejected_full_preserves_existing_pin_and_config(self):
        self.pin.write_text('direct\n')
        self.config.write_text('previous config\n')
        self.env['NFT_FAIL'] = '1'
        result = self.run_mode('full')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('nft rejected transaction', result.stderr)
        self.assertNotIn('mode=full', result.stdout)
        self.assertEqual(self.pin.read_text(), 'direct\n')
        self.assertEqual(self.config.read_text(), 'previous config\n')
        self.assertFalse(self.chain.exists())

    def test_full_without_vpns_does_not_apply(self):
        self.pin.write_text('direct\n')
        (self.root / 'active').write_text('')
        result = self.run_mode('full')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('VPN нет', result.stderr)
        self.assertNotIn('mode=full', result.stdout)
        self.assertEqual(self.pin.read_text(), 'direct\n')
        self.assertFalse(self.config.exists())
        self.assertFalse(self.chain.exists())

    def test_full_confirms_applied_policy_and_clears_pin(self):
        self.pin.write_text('direct\n')
        result = self.run_mode('full')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('mode=full\n', result.stdout)
        self.assertIn('state=awg0\n', result.stdout)
        self.assertFalse(self.pin.exists())
        self.assertTrue(self.config.exists())
        self.assertIn('counter meta mark set 0x0', self.chain.read_text())

    def test_rejected_removal_keeps_full_policy(self):
        self.assertEqual(self.run_mode('full').returncode, 0)
        self.env['NFT_FAIL'] = '1'
        result = self.run_mode('direct')
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue(self.config.exists())
        self.assertTrue(self.chain.exists())
        self.assertFalse(self.pin.exists())
        self.assertNotIn('mode=direct', result.stdout)

    def test_auto_removes_full_policy(self):
        self.assertEqual(self.run_mode('full').returncode, 0)
        result = self.run_mode('auto')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('mode=auto\n', result.stdout)
        self.assertFalse(self.config.exists())
        self.assertFalse(self.chain.exists())

    def test_unknown_mode_does_not_mutate_policy(self):
        self.pin.write_text('direct\n')
        result = self.run_mode('unknown')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.pin.read_text(), 'direct\n')
        self.assertFalse(self.config.exists())
        self.assertFalse(self.chain.exists())

    def test_device_policy_and_limits_invariance_across_mode_switches(self):
        # Section 7.5: Verify that global mode switches (full -> auto -> direct -> full)
        # preserve direct routing bypass list (/etc/hotplug.d/iface/30-pc-bypass)
        # and DeviceLimits rules.
        tun = self.root / 'sys-net' / 'awg0'
        tun.mkdir(parents=True, exist_ok=True)
        (tun / 'tun_flags').touch()

        initial_bypass = 'BYPASS_IPS="192.168.1.105 192.168.1.106"\n'
        self.bypass.write_text(initial_bypass)

        initial_rules = 'aa:bb:cc:dd:ee:01\t5000\t2000\t120\t21:00\t12345@09:00-18:00\tUTC0\tDeviceOne\n'
        self.ctl_rules.write_text(initial_rules)

        r_full1 = self.run_mode('full')
        self.assertEqual(r_full1.returncode, 0, r_full1.stderr)
        self.assertIn('mode=full', r_full1.stdout)
        self.assertEqual(self.bypass.read_text(), initial_bypass)
        self.assertEqual(self.ctl_rules.read_text(), initial_rules)

        r_auto = self.run_mode('auto')
        self.assertEqual(r_auto.returncode, 0, r_auto.stderr)
        self.assertIn('mode=auto', r_auto.stdout)
        self.assertEqual(self.bypass.read_text(), initial_bypass)
        self.assertEqual(self.ctl_rules.read_text(), initial_rules)

        r_direct = self.run_mode('direct')
        self.assertEqual(r_direct.returncode, 0, r_direct.stderr)
        self.assertIn('mode=direct', r_direct.stdout)
        self.assertEqual(self.bypass.read_text(), initial_bypass)
        self.assertEqual(self.ctl_rules.read_text(), initial_rules)

        r_full2 = self.run_mode('full')
        self.assertEqual(r_full2.returncode, 0, r_full2.stderr)
        self.assertIn('mode=full', r_full2.stdout)
        self.assertEqual(self.bypass.read_text(), initial_bypass)
        self.assertEqual(self.ctl_rules.read_text(), initial_rules)

    def test_ctl_set_dry_run_validation(self):
        # Section 7.6: ctl-set dry-run validation with nft -c -f
        res = self.run_cmd('ctl-set', '11:22:33:44:55:66', stdin='down=3000\nup=1500\n')
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn('11:22:33:44:55:66\t3000\t1500', self.ctl_rules.read_text())
        test_file = self.root / 'pilot_ctl_test.nft'
        self.assertFalse(test_file.exists(), "Dry-run test file must be cleaned up on success")

        # Syntax failure during dry-run is rejected and keeps previous rules
        prev_rules = self.ctl_rules.read_text()
        self.env['NFT_SYNTAX_FAIL'] = '1'
        res_fail = self.run_cmd('ctl-set', 'aa:bb:cc:dd:ee:ff', stdin='down=4000\nup=2000\n')
        self.assertNotEqual(res_fail.returncode, 0)
        self.assertIn('invalid nftables syntax', res_fail.stderr)
        self.assertEqual(self.ctl_rules.read_text(), prev_rules, "Rules must be rolled back on syntax error")
        self.assertFalse(test_file.exists(), "Dry-run test file must be cleaned up on failure")

    def test_legacy_force_migration_to_auto_in_settings_and_status(self):
        # Issue #17: Legacy force=awg0 or awg1 must be idempotently migrated:
        # /etc/vpnsplit/force removed, settings/status report mode=auto and migrated_from=awg0/awg1.
        self.pin.write_text('awg0\n')
        self.assertTrue(self.pin.exists())

        res_settings = self.run_cmd('settings')
        self.assertEqual(res_settings.returncode, 0, res_settings.stderr)
        self.assertIn('mode=auto\n', res_settings.stdout)
        self.assertIn('migrated_from=awg0\n', res_settings.stdout)
        self.assertFalse(self.pin.exists(), "Legacy force pin must be removed on router")

        # Subsequent status poll confirms empty force and reports migrated_from=awg0
        res_status = self.run_cmd('status')
        self.assertEqual(res_status.returncode, 0, res_status.stderr)
        self.assertIn('force=\n', res_status.stdout)
        self.assertIn('migrated_from=awg0\n', res_status.stdout)

        # Applying a mode clears migration state
        res_mode = self.run_mode('auto')
        self.assertEqual(res_mode.returncode, 0, res_mode.stderr)
        res_settings2 = self.run_cmd('settings')
        self.assertNotIn('migrated_from=', res_settings2.stdout)

        # Also test legacy awg1 migration
        self.pin.write_text('awg1\n')
        res_awg1 = self.run_cmd('settings')
        self.assertEqual(res_awg1.returncode, 0, res_awg1.stderr)
        self.assertIn('mode=auto\n', res_awg1.stdout)
        self.assertIn('migrated_from=awg1\n', res_awg1.stdout)
        self.assertFalse(self.pin.exists())

    def test_auto_mode_without_vpns_falls_back_to_direct(self):
        # Issue #15: When all vpns are absent/stopped in auto mode,
        # failover to provider ("Через провайдера") sets state=direct.
        (self.root / 'active').write_text('')
        result = self.run_mode('auto')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('mode=auto\n', result.stdout)
        self.assertIn('state=direct\n', result.stdout)
        self.assertFalse(self.pin.exists())
        self.assertEqual((self.root / 'active').read_text().strip(), 'direct')

    def test_auto_mode_with_stopped_vpns_falls_back_to_direct(self):
        # Issue #15: Even if a vpn was previously in active file,
        # if all vpns are stopped (no sysfs interface), set-mode auto routes directly via provider.
        (self.root / 'active').write_text('awg0\n')
        result = self.run_mode('auto')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('mode=auto\n', result.stdout)
        self.assertIn('state=direct\n', result.stdout)
        self.assertEqual((self.root / 'active').read_text().strip(), 'direct')

    def test_auto_mode_with_present_vpn_selects_vpn(self):
        # Issue #15: When a vpn is present in sysfs, set-mode auto selects that vpn.
        tun = self.root / 'sys-net' / 'awg0'
        tun.mkdir(parents=True, exist_ok=True)
        (tun / 'tun_flags').touch()
        (self.root / 'active').write_text('awg0\n')
        result = self.run_mode('auto')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('mode=auto\n', result.stdout)
        self.assertIn('state=awg0\n', result.stdout)
        self.assertEqual((self.root / 'active').read_text().strip(), 'awg0')


if __name__ == '__main__':
    unittest.main(verbosity=2)
