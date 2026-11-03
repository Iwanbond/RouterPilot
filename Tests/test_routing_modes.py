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
        self.config = self.root / 'full.nft'
        self.pin = self.root / 'force'
        self.chain = self.root / 'chain'
        script = SOURCE.read_text().split('static let text = #"""\n', 1)[1].rsplit('\n"""#', 1)[0]
        for before, after in {
            '/etc/nftables.d/36-pilot-fullvpn.nft': str(self.config),
            '/etc/vpnsplit/force': str(self.pin),
            '/tmp/vpnsplit.active': str(self.root / 'active'),
            '/tmp/pilot': str(self.root / 'pilot'),
            '/etc/init.d/vpnfailover': str(self.root / 'watchdog'),
            '/sys/class/net': str(self.root / 'sys-net'),
        }.items():
            script = script.replace(before, after)
        self.helper = self.root / 'helper.sh'
        self.helper.write_text(script)
        (self.root / 'active').write_text('awg0\n')
        (self.root / 'watchdog').write_text('#!/bin/sh\nexit 0\n')
        (self.root / 'watchdog').chmod(0o755)
        mock = self.root / 'nft'
        mock.write_text('''#!/bin/sh
case "$1" in
list) test -f "$ROUTING_FIXTURE/chain" ;;
-f)
    if [ "$NFT_FAIL" = 1 ]; then echo 'nft rejected transaction' >&2; exit 1; fi
    if [ "$2" = - ]; then body=$(cat); else body=$(cat "$2"); fi
    case "$body" in
        *'delete chain'*) rm -f "$ROUTING_FIXTURE/chain" ;;
        *) printf '%s' "$body" > "$ROUTING_FIXTURE/chain" ;;
    esac ;;
*) exit 1 ;;
esac
''')
        mock.chmod(0o755)
        (self.root / 'sleep').write_text('#!/bin/sh\nexit 0\n')
        (self.root / 'sleep').chmod(0o755)
        (self.root / 'ps').write_text('#!/bin/sh\necho "/bin/sh /etc/vpnsplit/failover.sh"\n')
        (self.root / 'ps').chmod(0o755)
        self.env = dict(os.environ, PATH=str(self.root) + os.pathsep + os.environ['PATH'],
                        ROUTING_FIXTURE=str(self.root), NFT_FAIL='0')

    def run_mode(self, mode):
        return subprocess.run(['/bin/sh', str(self.helper), 'set-mode', mode],
                              capture_output=True, text=True, env=self.env, timeout=10)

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

    def test_full_without_tunnels_does_not_apply(self):
        self.pin.write_text('direct\n')
        (self.root / 'active').write_text('')
        result = self.run_mode('full')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('туннелей нет', result.stderr)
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


if __name__ == '__main__':
    unittest.main(verbosity=2)
