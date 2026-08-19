import importlib.machinery
import importlib.util
import unittest
from pathlib import Path


SCRIPT = Path(__file__).resolve().parents[1] / "Resources" / "Library" / "bin" / "gemini-asr"
LOADER = importlib.machinery.SourceFileLoader("ashell_gemini_asr", str(SCRIPT))
SPEC = importlib.util.spec_from_loader(LOADER.name, LOADER)
MODULE = importlib.util.module_from_spec(SPEC)
LOADER.exec_module(MODULE)


class GeminiAsrTests(unittest.TestCase):
    def test_youtube_url_detection_is_strict(self):
        self.assertTrue(MODULE.is_youtube_url("https://youtu.be/abc"))
        self.assertTrue(MODULE.is_youtube_url("https://m.youtube.com/watch?v=abc"))
        self.assertFalse(MODULE.is_youtube_url("https://youtube.com.evil.example/abc"))
        self.assertFalse(MODULE.is_youtube_url("https://example.com/audio.mp3"))

    def test_safe_name_removes_path_characters(self):
        self.assertEqual(MODULE.safe_name('a/b:c*?"<>|'), "a-b-c")

    def test_extract_text_joins_candidate_parts(self):
        response = {
            "candidates": [{"content": {"parts": [{"text": "第一段"}, {"text": "第二段"}]}}]
        }
        self.assertEqual(MODULE.extract_text(response), "第一段\n第二段")

    def test_parser_accepts_direct_url_after_subcommand(self):
        args = MODULE.build_parser().parse_args([
            "transcribe", "https://youtu.be/abc", "--direct-url"
        ])
        self.assertTrue(args.direct_url)
        self.assertEqual(args.command, "transcribe")


if __name__ == "__main__":
    unittest.main()
