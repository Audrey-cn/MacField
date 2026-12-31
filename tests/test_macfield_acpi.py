"""Offline ACPI checks against shipped tables and temporary damaged copies."""
import os
from pathlib import Path
import plistlib
import runpy
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
module = runpy.run_path(str(ROOT / 'scripts/macfield_acpi.py'))
inspect_acpi = module['inspect_acpi']
SV9 = ROOT / 'machines/cf-sv9-icl/efi/EFI/OC'
Z690 = ROOT / 'machines/z690-13900-rpl/efi/EFI/OC'
TABLE = (SV9 / 'ACPI/SSDT-PLUG.aml').read_bytes()


def check(oc, *paths):
    rows = [dict(Enabled=True, Path=p) for p in paths]
    return inspect_acpi({'ACPI': {'Add': rows}}, oc)


class OfflineTables(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.oc = Path(tmp.name) / 'OC'
        self.folder = self.oc / 'ACPI'
        self.folder.mkdir(parents=True)
        self.file = self.folder / 'PRIVATE.aml'

    def test_shipped(self):
        for oc in (SV9, Z690):
            config = plistlib.loads((oc / 'config.plist').read_bytes())
            self.assertTrue(any(row['Enabled'] for row in config['ACPI']['Add']))
            self.assertEqual(inspect_acpi(config, oc), [])

    def test_corruption(self):
        for data, code in [
                (TABLE[:32], 'acpi-header-invalid'),
                (b'\x00' * 4 + TABLE[4:], 'acpi-header-invalid'),
                (TABLE[:-1], 'acpi-length-invalid'),
                (TABLE + b'\x00', 'acpi-length-invalid'),
                (TABLE[:-1] + bytes([TABLE[-1] ^ 1]), 'acpi-checksum-invalid')]:
            self.file.write_bytes(data)
            self.assertEqual(check(self.oc, self.file.name), [code])

    def test_same_contents_and_missing(self):
        self.file.write_bytes(TABLE)
        (self.folder / 'copy').mkdir()
        (self.folder / 'copy/b.aml').write_bytes(TABLE)
        self.assertEqual(check(self.oc, self.file.name, r'copy\b.aml', 'copy/b.aml',
                               'PRIVATE-2', 'PRIVATE-3'),
                         ['acpi-table-duplicate', 'acpi-table-missing'])

    def test_disabled_and_malformed(self):
        for rows, expected in [([{'Enabled': False, 'Path': '../PRIVATE'}], []),
                               ([{}, None, {'Enabled': 1}], ['acpi-add-invalid']),
                               ({}, ['acpi-add-invalid'])]:
            self.assertEqual(inspect_acpi({'ACPI': {'Add': rows}}, self.oc), expected)

    def test_bounds(self):
        with self.file.open('wb') as stream:
            stream.truncate(module['MAX_TABLE'] + 1)
        self.assertEqual(check(self.oc, self.file.name), ['acpi-table-oversize'])
        (self.folder / 'link').symlink_to(self.file)
        os.mkfifo(self.folder / 'pipe')
        for path in ('link', 'pipe', '../PRIVATE', r'..\PRIVATE', '/PRIVATE',
                     r'C:\PRIVATE', 'a//b', 'x\0', None):
            self.assertEqual(check(self.oc, path), ['acpi-path-unsafe'])

    def test_directory_links(self):
        self.file.write_bytes(TABLE)
        (self.folder / 'link').symlink_to(self.folder)
        alias = self.oc.parent / 'alias'
        alias.symlink_to(self.oc)
        for root, path in [(alias, self.file.name), (self.oc, 'link/' + self.file.name)]:
            self.assertEqual(check(root, path), ['acpi-table-unreadable'])
        self.folder.rename(self.oc / 'moved')
        self.folder.symlink_to(self.oc / 'moved')
        self.assertEqual(check(self.oc, self.file.name), ['acpi-table-unreadable'])


if __name__ == '__main__':
    unittest.main()
