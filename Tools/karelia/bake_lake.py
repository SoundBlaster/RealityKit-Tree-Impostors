"""Bake periodic deep-water waves for the Karelia summer material (metres, seconds)."""
import argparse
from pathlib import Path

import numpy as np
from PIL import Image


TILE, FRAMES = 64, 64
# Tile width, peak wavelength, loop duration, bearing in east/south axes, RMS slope.
BANDS = [(77.0, 14.5, 21.0, -0.46, 0.15),
         (17.0, 2.8, 10.0, 0.13, 0.16),
         (3.7, 0.56, 5.0, -0.75, 0.11)]


def slope_frames(index, band, frames):
    span, peak, duration, bearing, rms = band
    k = 2 * np.pi * np.fft.fftfreq(TILE, d=span / TILE)
    kx, kz = np.meshgrid(k, k)
    magnitude = np.hypot(kx, kz)
    safe = np.where(magnitude > 0, magnitude, 1)
    along = kx * np.cos(bearing) + kz * np.sin(bearing)
    log_frequency = np.log(safe * peak / (2 * np.pi))
    envelope = np.exp(-0.5 * (log_frequency / 0.45) ** 2) * (0.18 + 0.82 * (along / safe) ** 4)
    # Integer temporal harmonics keep both adjacent-frame interpolation and the loop continuous.
    harmonic = np.rint(np.sqrt(9.81 * magnitude) * duration / (2 * np.pi)) * np.sign(along)
    envelope[(magnitude == 0) | (np.abs(harmonic) >= FRAMES * 0.4)] = 0
    envelope[TILE // 2, :] = envelope[:, TILE // 2] = 0
    noise = np.random.default_rng(273 + index).standard_normal((TILE, TILE))
    spectrum = np.fft.fft2(noise) * envelope
    power = (np.abs(spectrum) / TILE ** 2) ** 2
    slope_scale = rms / np.sqrt((power * magnitude ** 2).sum())
    height_scale = 1 / (3.5 * np.sqrt(power.sum()))

    result = []
    for frame in frames:
        field = spectrum * np.exp(-2j * np.pi * harmonic * (frame % FRAMES) / FRAMES)
        slope = [np.fft.ifft2(1j * component * field).real * slope_scale for component in (kx, kz)]
        height = np.fft.ifft2(field).real * height_scale
        rgb = np.stack([slope[0], slope[1], height * 0.5], axis=-1)
        pixels = np.clip(np.rint(128 + 254 * rgb), 0, 255).astype(np.uint8)
        result.append(np.pad(pixels, ((1, 1), (1, 1), (0, 0)), mode='wrap'))
    return result


def pack_atlas():
    stride = TILE + 2
    atlas = np.empty((len(BANDS) * 8 * stride, 8 * stride, 3), dtype=np.uint8)
    for band_index, band in enumerate(BANDS):
        for frame, pixels in enumerate(slope_frames(band_index, band, range(FRAMES))):
            top = (band_index * 8 + frame // 8) * stride
            left = frame % 8 * stride
            atlas[top:top + stride, left:left + stride] = pixels
    return atlas


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output', type=Path)
    Image.fromarray(pack_atlas()).save(parser.parse_args().output)
