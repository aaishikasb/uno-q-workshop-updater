import os
from pathlib import Path
import pty
import shutil
import subprocess
import tempfile
import unittest


class EnrollmentTest(unittest.TestCase):
    def test_pattern_assigns_two_boards(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            script = root / 'uno-q-enroll.sh'
            shutil.copy(Path(__file__).resolve().parents[1] / script.name, script)
            adb = root / 'adb'
            adb.write_text("#!/bin/sh\nif [ \"$1\" = devices ]; then printf 'List of devices attached\\nA\\tdevice\\nB\\tdevice\\n'; fi\n")
            adb.chmod(0o755)
            master, slave = pty.openpty()
            try:
                os.write(master, b'SCL.UNOQxxx\n')
                subprocess.run([str(script), '2'], stdin=slave, check=True, timeout=5,
                               env={**os.environ, 'PATH': tmp + ':' + os.environ['PATH']})
            finally:
                os.close(master)
                os.close(slave)
            self.assertEqual((root / '.unoq-devices.tsv').read_text(),
                             'A\tSCL.UNOQ001\nB\tSCL.UNOQ002\n')


if __name__ == '__main__':
    unittest.main()
