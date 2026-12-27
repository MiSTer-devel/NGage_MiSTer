"""ROM identification and Symbian imports shared by the CPU bench and QDBench."""

import hashlib
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / 'tools'))
import romhdr

ROM_BASE = romhdr.ROM_BASE_EKA1
IMAGES = {
    'be8b2ecdf5ff81f424b58838a8b93a1d1f65c0ae74890d2b96df8d5a7189b524': 'NEM-4',
    '8ae1f84ae5893a6e5d04649e684ae600b093efb432cd052458294d1db5c2ef2e': 'RH-29 4.10',
}
DLLS = ('EUser.dll', 'FbsCli.dll', 'MediaServerVideo.dll')


class Firmware:
    def __init__(self, path):
        self.data = path.read_bytes()
        self.sha256 = hashlib.sha256(self.data).hexdigest()
        if self.sha256 not in IMAGES:
            raise ValueError('Expected the decoded NEM-4 core.bin or the reference QD 4.10 boot0.rom')
        self.model = IMAGES[self.sha256]

        # Both images start at the Symbian ROM header. The first directory
        # tree and all three DLLs fit in the QD's first flash chip.
        header = romhdr.header(self.data, 0)
        roots = header['iRomRootDirectoryList'] - ROM_BASE
        root = romhdr.u32(self.data, roots + 8)
        entries = []
        romhdr.walk(self.data, 0, ROM_BASE, root, 'Z:', entries)
        files = {}
        for name, address, size, _ in entries:
            files.setdefault(name.rsplit('\\', 1)[-1].lower(), (address, size))
        self.dlls = {dll: files[dll.lower()] for dll in DLLS}

    def export(self, dll, ordinal, expected_offset):
        """Check the ordinal against the expected DLL-relative address, including the Thumb bit."""
        base, size = self.dlls[dll]
        image = romhdr.image_header(self.data, base - ROM_BASE)
        if not 1 <= ordinal <= image['iExportDirCount']:
            raise ValueError(f'{dll} has no export {ordinal}')
        slot = image['iExportDir'] - ROM_BASE + 4 * (ordinal - 1)
        target = romhdr.u32(self.data, slot)
        if target != base + expected_offset or not base <= target < base + size:
            raise ValueError(f'Unexpected {dll} export {ordinal} at {target:#x}')
        return target
