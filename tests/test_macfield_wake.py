"""Offline comparison of filtered MacField reports."""
from pathlib import Path
import runpy
import unittest

decide = runpy.run_path(str(Path(__file__).resolve().parents[1] /
                            'scripts/macfield_wake.py'))['decide']


def report(sleep, wake, dark):
    return {'sleep': dict(sleep=sleep, wake=wake, darkWake=dark)}


class Wake(unittest.TestCase):
    def test_missing(self):
        for current in ({}, report(1, 1, 0)):
            result = decide(current)
            self.assertEqual(result['status'], 'unknown')
            self.assertIn('不足', result['evidence'][-1])
            for field in ('first', 'stop', 'rollback', 'verify'):
                self.assertTrue(result[field])
            self.assertNotIn('SV9', result['first'])
            self.assertIn('黑边', decide(current, case='sv9')['first'])
            self.assertIn('投屏停测', decide(current, protected=True)['stop'])

    def test_counts(self):
        baseline = report(2, 1, 1)
        for current, expected in [
            (report(3, 2, 2), '整机唤醒候选'),
            (report(3, 1, 2), '后台唤醒计数增加'),
            (report(3, 2, 0), '回退'),
            (report(2, 2, 1), '未同时增加'),
            (report(3, 2, True), '不足'),
            (baseline, '无增量'),
        ]:
            with self.subTest(current=current):
                result = decide(current, baseline)
                self.assertIn(expected, result['evidence'][-1])
                self.assertEqual(result['status'], 'candidate' if '候选' in expected else 'unknown')

    def test_devices(self):
        baseline = dict(report(0, 0, 0), usb={'usbDevices': 3}, audio={'outputTransport': 'USB'})
        current = report(1, 1, 0)
        for details in ({'usb': {'usbDevices': 4}}, {'audio': {'outputTransport': 'HDMI'}},
                        {'radio': {'awdl': 'down'}}, {'audio': {'defaultOutput': 'offline'}}):
            with self.subTest(details=details):
                result = decide(dict(current, **details), dict(baseline, radio={'awdl':'running'}))
                self.assertEqual(result['status'], 'attention')
                self.assertIn('候选', result['evidence'][2])
        self.assertEqual(decide(current, baseline)['status'], 'candidate')


if __name__ == '__main__':
    unittest.main()
