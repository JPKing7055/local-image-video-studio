"""用內建 Python 建立本機測試影片，不需要 ComfyUI 伺服器。"""
import sys
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory

import av
import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from video import clean


def packets(path):
    with av.open(path) as source:
        return [bytes(p) for p in source.demux(video=0) if p.size]


class TestVideo(unittest.TestCase):
    def test_clean(self):
        with TemporaryDirectory() as folder:
            source, target, poster = [Path(folder) / name for name in ("raw.mp4", "clean.mp4", "poster.png")]
            with av.open(source, "w", options={"movflags": "use_metadata_tags"}) as out:
                out.metadata.update({"prompt": "studio-example-prompt", "workflow": "studio-example-workflow"})
                stream = out.add_stream("libx264", rate=16)
                stream.width, stream.height = 96, 64
                stream.pix_fmt = "yuv420p"
                for n in range(49):
                    pixels = np.full((64, 96, 3), n * 4, dtype=np.uint8)
                    out.mux(stream.encode(av.VideoFrame.from_ndarray(pixels, format="rgb24")))
                out.mux(stream.encode())
            clean(source, target, poster, 96, 64, 49)
            self.assertTrue(poster.exists())
            for tag in [b"studio-example-prompt", b"studio-example-workflow"]:
                self.assertIn(tag, source.read_bytes())
                self.assertNotIn(tag, target.read_bytes())
            self.assertEqual(packets(source), packets(target))
            with self.assertRaisesRegex(ValueError, "影格數"):
                clean(source, target, poster, 96, 64, 73)
            with self.assertRaisesRegex(ValueError, "時間軸"):
                clean(source, target, poster, 64, 96, 49)
            self.assertTrue(source.exists())


if __name__ == "__main__":
    unittest.main()
