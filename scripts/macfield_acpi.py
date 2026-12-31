"""Read only enabled ACPI/Add tables in an offline OpenCore tree. Never run AML."""
from contextlib import ExitStack
import hashlib
import os
from pathlib import Path
import re
import stat

MAX_TABLE = 1024 * 1024
HEADER = 36


def _read_table(oc, path):
    if not isinstance(path, str) or len(path) > 1024 or ':' in path or '\0' in path:
        return 'acpi-path-unsafe'
    parts = path.replace('\\', '/').split('/')
    if len(parts) > 32 or any(part in ('', '.', '..') for part in parts):
        return 'acpi-path-unsafe'
    # Anchor each lookup to its opened parent. Reject links even within ACPI.
    with ExitStack() as stack:
        parent = None
        for directory in (oc, 'ACPI', *parts[:-1]):
            parent = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW,
                             dir_fd=parent)
            stack.callback(os.close, parent)
        info = os.stat(parts[-1], dir_fd=parent, follow_symlinks=False)
        if not stat.S_ISREG(info.st_mode):
            return 'acpi-path-unsafe'
        if info.st_size > MAX_TABLE:
            return 'acpi-table-oversize'
        fd = os.open(parts[-1], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=parent)
        stack.callback(os.close, fd)
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            return 'acpi-path-unsafe'
        with os.fdopen(fd, 'rb', closefd=False) as stream:
            data = stream.read(MAX_TABLE + 1)
        return 'acpi-table-oversize' if len(data) > MAX_TABLE else data


def inspect_acpi(config: dict, oc: Path) -> list[str]:
    """Report structural findings only. A valid header says nothing about board fit."""
    acpi = config.get('ACPI', {})
    rows = acpi.get('Add', []) if isinstance(acpi, dict) else None
    if not isinstance(rows, list) or len(rows) > 512:
        return ['acpi-add-invalid']
    findings, seen = [], set()
    for row in rows:
        if not isinstance(row, dict) or type(row.get('Enabled')) is not bool:
            findings.append('acpi-add-invalid')
            continue
        if not row['Enabled']:
            continue
        try:
            table = _read_table(oc, row.get('Path'))
        except FileNotFoundError:
            findings.append('acpi-table-missing')
            continue
        except (OSError, UnicodeError):
            findings.append('acpi-table-unreadable')
            continue
        if isinstance(table, str):
            findings.append(table)
            continue
        digest = hashlib.sha256(table).digest()
        if digest in seen:
            findings.append('acpi-table-duplicate')
            continue
        seen.add(digest)
        if len(table) < HEADER or not re.fullmatch(rb'[A-Za-z_][A-Za-z0-9_! ]{3}', table[:4]):
            findings.append('acpi-header-invalid')
        elif int.from_bytes(table[4:8], 'little') != len(table):
            findings.append('acpi-length-invalid')
        elif sum(table) % 256:
            findings.append('acpi-checksum-invalid')
    return list(dict.fromkeys(findings))
