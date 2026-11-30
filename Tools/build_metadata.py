"""Pack root and strip bounds into a lossless linear RGBA8 metadata PNG."""
import json
import math
import os
import struct
import sys
import zlib


def metadata_rows(manifest):
    grid, size = manifest['grid'], manifest['tileSize']
    if len(manifest['frames']) != grid * grid or size <= 0:
        raise ValueError('invalid frame grid')
    center_height = manifest['centerHeight'] / manifest['orthoScale']
    if not 0 <= center_height <= 1:
        raise ValueError('center height must fit in metadata')
    encoded_center = round(center_height * 255)
    rows = []
    for index, frame in enumerate(manifest['frames']):
        if frame['row'] * grid + frame['col'] != index or len(frame['stripBoundsPixelsBottomUp']) != 8:
            raise ValueError('unexpected frame order or strip count')
        bounds = []
        for value in frame['stripBoundsPixelsBottomUp']:
            if value is None:
                bounds.append((255, 0, 0, 255))
            else:
                left, right = value
                if not 0 <= left <= right <= size:
                    raise ValueError('bounds outside tile')
                bounds.append((math.floor(left * 255 / size), math.ceil(right * 255 / size), 0, 255))
        root = tuple(max(0, min(255, round(v * 255))) for v in frame['rootUV'])
        direction_z = max(0, min(255, round(frame['direction'][2] * 255)))
        info = [(root[0], root[1], encoded_center, 255)] * 8
        info[7] = (direction_z, 0, encoded_center, 255)
        rows.extend((bounds, info))
    return rows


def png_bytes(rows):
    def chunk(kind, data):
        payload = kind + data
        return struct.pack('>I', len(data)) + payload + struct.pack('>I', zlib.crc32(payload) & 0xffffffff)
    width, height = 8, len(rows)
    raw = b''.join(b'\x00' + bytes(channel for pixel in row for channel in pixel) for row in rows)
    return (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', width, height, 8, 6, 0, 0, 0))
            + chunk(b'IDAT', zlib.compress(raw, 9)) + chunk(b'IEND', b''))


if __name__ == '__main__':
    folder = sys.argv[1]
    with open(os.path.join(folder, 'manifest.json')) as f:
        rows = metadata_rows(json.load(f))
    with open(os.path.join(folder, 'metadata.png'), 'wb') as f:
        f.write(png_bytes(rows))
    print('METADATA', len(rows), 'rows')
