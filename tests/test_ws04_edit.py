"""Check the interchange timeline against the generated source bounds."""
from fractions import Fraction
from pathlib import Path
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from ws04_edit import timeline


class TimelineTest(unittest.TestCase):
    def test_cuts(self):
        with tempfile.TemporaryDirectory(prefix="Coast & sunset ") as folder:
            directory = Path(folder).resolve()
            timeline(directory)
            root = ET.parse(directory / "Cuts.fcpxml")
            sequence = root.find(".//sequence")
            assets = {asset.get("id"): asset for asset in root.findall(".//asset")}
            clips = sequence.findall("spine/asset-clip")
            self.assertEqual(len(clips), 2)
            end = Fraction()
            for clip in clips:
                source = assets[clip.get("ref")]
                self.assertEqual(source.find("media-rep").get("src"),
                                 (directory / (source.get("name") + ".mov")).as_uri())
                start = Fraction(clip.get("start")[:-1])
                duration = Fraction(clip.get("duration")[:-1])
                self.assertEqual(Fraction(clip.get("offset")[:-1]), end)
                self.assertLessEqual(start + duration, Fraction(source.get("duration")[:-1]))
                end += duration
            self.assertEqual(end, Fraction(sequence.get("duration")[:-1]))
            self.assertEqual(end, Fraction(60, 24))


if __name__ == "__main__":
    unittest.main()
