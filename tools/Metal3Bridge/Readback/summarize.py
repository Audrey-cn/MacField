"""Compare matching, complete readback runs. Run here with no arguments for the published sample."""
import json
import math
from pathlib import Path
from statistics import median
import sys


def summarize(runs):
    groups = {}
    for data in runs:
        header, *frames = data
        width, height = header['width'], header['height']
        mode, staged = header['mode'], header['staged']
        if (mode not in ('native', 'library') or type(staged) is not bool or
                (width, height) not in ((64, 32), (512, 512)) or
                header['bytes'] != width * height * 4 or
                (header['warmups'], header['samples'], len(frames)) != (3, 20, 23)):
            raise ValueError('Unexpected configuration or incomplete run')
        batch = groups.setdefault((width, height, staged), {'native': [], 'library': []})
        wall = []
        for i, frame in enumerate(frames):
            expected = ('direct' if mode == 'native' or width == 512
                        else 'allocated' if not i else 'reused')
            elapsed = frame['wall_us']
            if (frame['frame'] != i + 1 or frame['warmup'] is not (i < 3) or
                    frame['mismatches'] != 0 or frame['route'] != expected or
                    type(elapsed) not in (float, int) or not math.isfinite(elapsed) or elapsed <= 0):
                raise ValueError('Invalid timing, route, frame order or pixels')
            if i >= 3:
                wall.append(elapsed)
        batch[mode].extend(wall)
    if not groups:
        raise ValueError('No runs')
    for (width, height, staged), pair in sorted(groups.items()):
        count = len(pair['native'])
        if not count or count != len(pair['library']):
            raise ValueError('Supply both modes with an equal number of runs')
        native, library = median(pair['native']), median(pair['library'])
        yield dict(width=width, height=height, staged=staged, samples_per_mode=count,
                   native_us=round(native, 3), library_us=round(library, 3),
                   change_pct=round(100 * (library / native - 1), 2))


if __name__ == '__main__':
    paths = sys.argv[1:]
    try:
        if paths:
            runs = [[json.loads(line) for line in Path(p).read_text().splitlines()] for p in paths]
        else:
            runs = json.loads(Path(__file__).with_name('measurements.json').read_text())
        print(json.dumps(list(summarize(runs)), indent=2, allow_nan=False))
    except (OSError, ValueError, KeyError, TypeError, OverflowError) as error:
        sys.exit(f'Readback: {error}')
