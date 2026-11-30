import json
from pathlib import Path
import struct
import unittest
import zlib

from build_metadata import metadata_rows
from prepare_fir_fixture import prepare


RESOURCES = Path(__file__).resolve().parent.parent / 'Resources'


def png_dimensions(name):
    data = (RESOURCES / name).read_bytes()
    if data[:8] != b'\x89PNG\r\n\x1a\n' or data[12:16] != b'IHDR':
        raise ValueError(f'{name} is not a PNG with an IHDR')
    return struct.unpack('>II', data[16:24])


def png_scanlines(name):
    data = (RESOURCES / name).read_bytes()
    offset, chunks = 8, []
    while offset < len(data):
        size = struct.unpack_from('>I', data, offset)[0]
        kind = data[offset + 4:offset + 8]
        payload = data[offset + 8:offset + 8 + size]
        if kind == b'IDAT':
            chunks.append(payload)
        offset += size + 12
        if kind == b'IEND':
            break
    return zlib.decompress(b''.join(chunks))


class ResourceTests(unittest.TestCase):
    def test_fir_fixture_selects_one_tree_and_rejects_unexpected_transforms(self):
        scene = {'nodes': [{'name': 'other'}, {'name': 'fir_tree_01_a_LOD0'}],
                 'scenes': [{'nodes': [0, 1]}]}
        result = prepare(scene)
        self.assertEqual(result['scenes'][0]['nodes'], [1])
        self.assertEqual(result['nodes'][1]['scale'], [0.24, 0.24, 0.24])
        with self.assertRaises(ValueError):
            prepare(result)

    def test_atlas_matches_shader_layout_and_metadata(self):
        manifest = json.loads((RESOURCES / 'manifest.json').read_text())
        self.assertEqual((manifest['grid'], manifest['tileSize']), (8, 256))
        self.assertEqual(len(manifest['frames']), 64)
        self.assertEqual(png_dimensions('atlas.png'), (2048, 2048))
        self.assertEqual(png_dimensions('opacity.png'), (2048, 2048))
        self.assertEqual(png_dimensions('metadata.png'), (8, 128))
        self.assertEqual(png_dimensions('depth_atlas.png'), (2048, 2048))
        # Depth is data, not a color texture: keep its precision and coverage.
        header = (RESOURCES / 'depth_atlas.png').read_bytes()[:26]
        self.assertEqual((header[24], header[25]), (16, 6))  # 16-bit RGBA
        # Compare uncompressed rows, independently of the zlib version.
        expected = b''.join(b'\x00' + bytes(channel for pixel in row for channel in pixel)
                            for row in metadata_rows(manifest))
        self.assertEqual(png_scanlines('metadata.png'), expected)

    def test_source_mesh_has_valid_local_indices(self):
        kit = json.loads((RESOURCES / 'terrain_kit.json').read_text())
        parts = kit['parts']['Terrain_Card_Pawcypress_A']
        self.assertEqual(len(parts), 1)
        part = parts[0]
        self.assertEqual((part['vertexStart'], part['indexStart'], part['material']), (0, 0, 0))
        self.assertEqual(kit['vertexCount'], part['vertexCount'])
        self.assertEqual(kit['indexCount'], part['indexCount'])
        self.assertEqual(kit['materials'][0]['texture'], 'card_paw.png')
        self.assertEqual(png_dimensions('card_paw.png'), png_dimensions('source_opacity.png'))
        raw = (RESOURCES / 'terrain_kit.bin').read_bytes()
        self.assertEqual(len(raw), kit['vertexCount'] * 32 + kit['indexCount'] * 4)
        indices = struct.unpack_from(f"<{kit['indexCount']}I", raw, kit['vertexCount'] * 32)
        self.assertTrue(all(index < kit['vertexCount'] for index in indices))


if __name__ == '__main__':
    unittest.main()
