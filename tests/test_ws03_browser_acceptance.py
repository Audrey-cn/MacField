"""Offline checks for the browser acceptance boundary."""
import tempfile
import time
import threading
import unittest
from types import SimpleNamespace
from unittest.mock import patch
from pathlib import Path

from scripts.ws03_browser_acceptance import Chrome, passes, run_browser, video_recovered


class BrowserAcceptance(unittest.TestCase):
    def test_return_requires_a_new_visible_frame(self):
        result = dict(pause_resume_recovered=True, monotonic_frames=True,
                      tab_resume_recovered=True, return_frame=12, return_ms=550, return_time=1.0,
                      visibility_events=[dict(state='hidden'), dict(state='visible')],
                      recovery_frame=dict(frame=13, at_ms=580, media_time=1.05, non_black_pixels=128))
        self.assertTrue(video_recovered(result))
        self.assertFalse(video_recovered(dict(result, visibility_events=[dict(state='hidden')])))
        for key, value in [('frame', 12), ('at_ms', 549), ('media_time', 1.0), ('non_black_pixels', 0)]:
            with self.subTest(key=key):
                frame = dict(result['recovery_frame'], **{key: value})
                self.assertFalse(video_recovered(dict(result, recovery_frame=frame)))

    def test_missing_or_wrong_compute_must_fail(self):
        gl = dict(context_loss_recovered=True, frames=list(range(45)), ok=True)
        gpu = dict(supported=True, device_recovery_ok=True, compute_values=[11, 22, 33, 44],
                   recovery_values=[11, 22, 33, 44], ok=True)
        record = dict(errors=[], tabs=dict(webgpu=gpu, webgl=gl))
        self.assertTrue(passes(record, True))
        self.assertFalse(passes(record))
        for change in (dict(supported=False), dict(recovery_values=[0]*4), dict(device_recovery_ok=False)):
            self.assertFalse(passes(dict(record, tabs=dict(webgl=gl, webgpu=dict(gpu, **change))), True))

    def test_graphics_only_rejects_running_safari(self):
        args = SimpleNamespace(graphics_only=True, timeout=2)
        server = SimpleNamespace(server_port=1, run_id='test', reports={}, lock=threading.Lock())
        with patch('scripts.ws03_browser_acceptance.subprocess.run') as run:
            run.return_value = SimpleNamespace(returncode=0, stderr=b'')
            result = run_browser(server, 'safari', args, set())
            run.assert_called_once()
        self.assertFalse(result['passed'])
        self.assertEqual(set(result['tabs']), {'webgl', 'webgpu'})

    def test_private_pipe_ignores_events_and_cleans_profile(self):
        with tempfile.TemporaryDirectory() as directory:
            app = Path(directory)
            binary = app / 'Contents/MacOS/Google Chrome'
            binary.parent.mkdir(parents=True)
            binary.write_text("""#!/usr/bin/env python3
import os
import json
while data := os.read(3, 4096):
    request = json.loads(data.rstrip(b'\\0'))
    if request['method'] == 'Browser.close':
        break
    os.write(4, b'{"method":"event"}\\0')
    response = dict(id=request['id'], result=request['params'])
    os.write(4, json.dumps(response).encode()+b'\\0')
""")
            binary.chmod(0o700)
            chrome = Chrome(app, time.monotonic()+5)
            try:
                self.assertEqual(chrome.command('Target.createTarget', url='about:blank'),
                                 {'url': 'about:blank'})
            finally:
                chrome.close()
            self.assertFalse(Path(chrome.profile).exists())


if __name__ == '__main__':
    unittest.main()
