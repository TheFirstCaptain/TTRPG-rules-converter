"""Exercise the real Swift PDFKit entry point in an isolated repository."""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

from converter.project import ROOT


def blank_pdf():
    objects = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Contents 4 0 R >>",
        b"<< /Length 0 >>\nstream\n\nendstream",
    ]
    pdf = b"%PDF-1.4\n"
    offsets = []
    for number, body in enumerate(objects, 1):
        offsets.append(len(pdf))
        pdf += f"{number} 0 obj\n".encode() + body + b"\nendobj\n"
    xref = len(pdf)
    pdf += b"xref\n0 5\n0000000000 65535 f \n"
    pdf += b"".join(f"{offset:010d} 00000 n \n".encode() for offset in offsets)
    pdf += f"trailer\n<< /Size 5 /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n".encode()
    return pdf


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("swift"), "macOS Swift required")
class PDFWorkflowTests(unittest.TestCase):
    def test_initialize_render_check_and_promoted_file(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory).resolve()
            tools = root / "tools"
            tools.mkdir()
            shutil.copyfile(ROOT / "tools/convert.swift", tools / "convert.swift")
            (root / "convert.swift").symlink_to("tools/convert.swift")
            project = root / "source-books" / "Fixture"
            project.mkdir(parents=True)
            (project / "Fixture.pdf").write_bytes(blank_pdf())
            cache = os.environ.get("RULEBOOK_TEST_MODULE_CACHE", str(root / "cache"))
            command = ["swift", "-module-cache-path", cache, str(root / "convert.swift")]

            def run(action, *args, check=True):
                return subprocess.run([*command, action, "Fixture", *args], cwd=root,
                                      capture_output=True, text=True, check=check)

            run("init")
            draft = project / "Fixture_Draft.md"
            output = project / "output" / "markdown-conversion"
            self.assertTrue(draft.is_file())
            self.assertTrue((project / "output" / "obsidian-conversion").is_dir())
            self.assertTrue((project / "source" / "Fixture_Initial_Extract.md").is_file())
            self.assertTrue((project / "Fixture_Validation_Checklist.md").is_file())
            run("check")
            renders = root / "renders"
            run("render", "1", "1", str(renders))
            self.assertTrue((renders / "page-1.png").read_bytes().startswith(b"\x89PNG"))
            draft.rename(output / "Fixture_Validated.md")
            run("check")
            self.assertNotEqual(run("init", check=False).returncode, 0)
