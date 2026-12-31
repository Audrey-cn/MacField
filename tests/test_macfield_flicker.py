"""Offline checks for the MacField display guidance."""
from pathlib import Path
import runpy
import unittest

decide = runpy.run_path(str(Path(__file__).resolve().parents[1] /
                            'scripts/macfield_flicker.py'))['decide']


class Flicker(unittest.TestCase):
    def test_missing_display_events(self):
        result = decide()
        self.assertEqual((result['id'], result['status']), ('flicker', 'unknown'))
        self.assertIn('缺少', result['evidence'][0])
        for term in ('Pipe Underrun occurred', 'VBlank Timeout', '唤醒', '稳态'):
            self.assertIn(term, result['verify'])
            self.assertNotIn(term, ''.join(result['evidence']))
        for term in ('退出 XeControl', '系统设置', '菜单栏', '1x', '2x', '刷新率'):
            self.assertIn(term, result['first'])
        self.assertIn('恢复原缩放档', result['rollback'])

    def test_stop(self):
        self.assertIn('GPU 重启', decide()['stop'])
        self.assertIn('投屏停测', decide(protected=True)['stop'])


if __name__ == '__main__':
    unittest.main()
