#!/usr/bin/env python3
"""Tests: BareMetalMind raw-sector SD writer/format/simulate.
Run: python3 -m unittest discover -s tests -v   (from package root)
Warnings as errors: python3 -W error -m unittest ..."""
import os, struct, sys, tempfile, unittest, zlib
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "tool"))
import baremetalmind_sd as b

REPO = os.path.expanduser("~/workspace/baremetalmind-repo")

class TestFormat(unittest.TestCase):
    def setUp(self):
        self.weights = b.load_weights(os.path.join(REPO, "model/weights.hex"))
        self.img = b.build_image(self.weights)

    def test_tiny_blob_size(self):
        self.assertEqual(len(self.weights), 4256)

    def test_header_compat_boot_dma(self):
        # first 24 bytes exactly what rtl/boot_dma.v parses
        magic, ws, wsec, fs, ts = struct.unpack_from("<4sIIII", self.img, 0)
        self.assertEqual((magic, ws, wsec, fs, ts), (b"PIR1", 1, 9, 10, 14))
        self.assertEqual(self.img[20], 2)          # model_id
        self.assertEqual(struct.unpack_from("<H", self.img, 22)[0], 512)

    def test_fixed_map_matches_existing_image(self):
        # regions byte-identical to make_sd_image.py output except the
        # v1 header extension (bytes 24..511 of sector 0)
        with open(os.path.join(REPO, "poc_sd.img"), "rb") as f:
            old = f.read()
        self.assertEqual(len(self.img), len(old))
        self.assertEqual(self.img[:24], old[:24])
        self.assertEqual(self.img[512:], old[512:])

    def test_verify_ok(self):
        h, problems = b.verify_image(self.img)
        self.assertEqual(problems, [])
        self.assertEqual(h["weights_bytes_exact"], 4256)
        self.assertEqual(h["task_sector"], 15)
        self.assertEqual((h["mem_a_sector"], h["mem_b_sector"],
                          h["log_sector"]), (16, 24, 32))

    def test_simulate_boot_loads_exact_blob(self):
        h, weights, font, tok = b.simulate_boot(self.img)
        self.assertEqual(weights, self.weights)
        self.assertEqual(len(font), 2048)
        self.assertEqual(tok[0x41], 0x41)

    def test_crc_catches_corruption(self):
        bad = bytearray(self.img); bad[1000] ^= 0xFF
        _, problems = b.verify_image(bytes(bad))
        self.assertTrue(any("CRC32" in p for p in problems))

    def test_bad_magic_refused(self):
        with self.assertRaises(ValueError):
            b.parse_header(bytes(512))

    def test_oversize_ddr_refused(self):
        with self.assertRaises(ValueError):
            b.build_image(b"x" * 2048, ddr_bytes=1024)

    def test_larger_model_shifts_regions_and_warns(self):
        img = b.build_image(b"y" * 20000, model_id=3)
        h, problems = b.verify_image(img)
        self.assertEqual(h["weights_sectors"], 40)
        self.assertTrue(any("md_memory" in p for p in problems))

    def test_write_card_guards_and_roundtrip(self):
        with tempfile.NamedTemporaryFile(delete=False) as f:
            path = f.name; f.write(bytes(len(self.img)))
        try:
            with self.assertRaises(ValueError):
                b.write_card(self.img, path, allow_file=True)
            n = b.write_card(self.img, path, confirmed=True, allow_file=True)
            self.assertEqual(n, len(self.img))
            with open(path, "rb") as f:
                self.assertEqual(f.read(), self.img)
        finally:
            os.unlink(path)

    def test_generate_exact_from_sd_blob(self):
        # model off SD answers: exact tile arithmetic on the SD-loaded blob
        sys.path.insert(0, os.path.join(REPO, "tools"))
        import tiny_model
        _, weights, _, _ = b.simulate_boot(self.img)
        self.assertEqual(tiny_model.generate_exact("hello", weights),
                         "hello jeff.")
        self.assertEqual(tiny_model.generate_exact("capital of wales",
                                                   weights), "cardiff.")

if __name__ == "__main__":
    unittest.main()
