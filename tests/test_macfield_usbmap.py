"""Offline USB map declarations only, never inspect live USB services."""
from pathlib import Path
import plistlib
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
from macfield_usbmap import inspect_usbmap


def controller(count):
    ports = {f"private{i}": {"port": i.to_bytes(4, "little"), "UsbConnector": 255 if i == 1 else 3}
             for i in range(1, count + 1)}
    return dict(IOClass="AppleUSBHostMergeProperties", IOProviderClass="AppleUSBXHCIPCI",
                IOProviderMergeProperties={"port-count": (24).to_bytes(4, "little"), "ports": ports})


class Maps(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.oc = Path(temp.name)
        self.entry = dict(BundlePath="private.kext", Enabled=True, PlistPath="Contents/Info.plist")
        self.config = {"Kernel": {"Add": [self.entry]}}
        self.file = self.oc / "Kexts/private.kext/Contents/Info.plist"
        self.file.parent.mkdir(parents=True)

    def inspect(self, target="25.6"):
        return inspect_usbmap(self.config, self.oc, target)

    def write(self, *controllers):
        self.file.write_bytes(plistlib.dumps(dict(CFBundleIdentifier="private",
            IOKitPersonalities={f"private{i}": item for i, item in enumerate(controllers)})))

    def test_scopes(self):
        hub = controller(16)
        hub["IOProviderClass"] = "AppleUSBHub"
        self.write(controller(10), controller(11), hub)
        self.assertEqual(self.inspect(), dict(mode="explicit", controllers=2, ports=21,
            maxPortsPerController=11, internal=2, external=19, unknownConnector=0, review=[]))
        self.write(controller(16))
        self.assertEqual(self.inspect()["review"], ["usb-map-over-15"])

    def test_conflicts(self):
        item = controller(3)
        props = item["IOProviderMergeProperties"]
        props["port-count"] = 2
        props["ports"]["private4"] = dict(port=1, UsbConnector=9)
        props["ports"]["private5"] = dict(port=True, UsbConnector=0)
        props["ports"]["private2"]["UsbConnector"] = False
        self.write(item)
        self.assertEqual(self.inspect(), dict(mode="explicit", controllers=1, ports=3,
            maxPortsPerController=3, internal=0, external=1, unknownConnector=2,
            review=["usb-map-description-mismatch", "usb-map-duplicate-port"]))

    def test_toolbox(self):
        item = controller(1)
        item.update(IOClass="USBToolBox", IOProviderClass="IOPCIDevice")
        self.write(item, dict(IOClass="USBToolBox", IOProviderClass="IOPCIDevice",
                              IOPCIClassMatch="0x0c030000&0xffff0000"))
        self.assertEqual(self.inspect()["review"], ["usb-map-missing-toolbox", "usb-map-mixed"])

    def test_filters(self):
        self.write(controller(3))
        self.entry.update(MinKernel="25.6", MaxKernel="25.6.0")
        self.assertEqual(self.inspect()["ports"], 3)
        for version in ("25.5.99", "25.6.1", "bad"):
            self.assertEqual(self.inspect(version)["mode"], "unknown")
        for change in (dict(Arch="i386"), dict(Arch="Any", Enabled=False)):
            self.entry.update(change)
            self.assertEqual(self.inspect()["mode"], "unknown")

    def test_bounds(self):
        for data in (b"bad", b"x" * (1024**2 + 1)):
            self.file.write_bytes(data)
            self.assertEqual(self.inspect()["mode"], "unknown")
        self.write(controller(1))
        self.file.rename(self.oc / "outside")
        self.file.symlink_to(self.oc / "outside")
        self.assertEqual(self.inspect()["mode"], "unknown")
        self.entry["PlistPath"] = "../../outside"
        self.assertEqual(self.inspect()["mode"], "unknown")


if __name__ == "__main__":
    unittest.main()
