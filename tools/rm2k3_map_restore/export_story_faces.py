#!/usr/bin/env python3
"""Export missing RM2K story face sheets without optional image libraries.

Read-only source: XYZ / 8-bit BMP. Palette index zero stays transparent.
The 192x192, 4x4 face sheet is enlarged 2x with nearest-neighbour sampling.
"""
import argparse
import struct
import zlib
from pathlib import Path


def read_indexed(path):
    data = path.read_bytes()
    if data[:4] == b"XYZ1":
        width, height = struct.unpack_from("<HH", data, 4)
        payload = zlib.decompress(data[8:])
        palette, pixels = payload[:768], payload[768:]
    elif data[:2] == b"BM":
        offset = struct.unpack_from("<I", data, 10)[0]
        dib_size = struct.unpack_from("<I", data, 14)[0]
        width, signed_height, planes, depth, compression = struct.unpack_from("<iiHHI", data, 18)
        if depth != 8 or compression != 0 or planes != 1:
            raise ValueError("Only uncompressed 8-bit BMP is supported")
        height = abs(signed_height)
        colors = data[14 + dib_size:offset]
        palette = bytes(v for i in range(0, len(colors), 4) for v in (colors[i + 2], colors[i + 1], colors[i]))
        stride = (width + 3) & ~3
        rows = [data[offset + y * stride:offset + y * stride + width] for y in range(height)]
        if signed_height > 0:
            rows.reverse()
        pixels = b"".join(rows)
    else:
        raise ValueError("Unsupported face sheet format")
    if len(pixels) != width * height or len(palette) < 768:
        raise ValueError("Invalid indexed face sheet")
    return width, height, palette, pixels


def png_chunk(kind, payload):
    return struct.pack(">I", len(payload)) + kind + payload + struct.pack(">I", zlib.crc32(kind + payload) & 0xffffffff)


def export_face(source, target):
    width, height, palette, pixels = read_indexed(source)
    scanlines = bytearray()
    for y in range(height):
        row = bytearray()
        for x in range(width):
            idx = pixels[y * width + x]
            rgba = palette[idx * 3:idx * 3 + 3] + bytes([0 if idx == 0 else 255])
            row.extend(rgba * 2)
        scanlines.extend((b"\0" + row) * 2)
    image = b"\x89PNG\r\n\x1a\n"
    image += png_chunk(b"IHDR", struct.pack(">IIBBBBB", width * 2, height * 2, 8, 6, 0, 0, 0))
    image += png_chunk(b"IDAT", zlib.compress(scanlines, 9))
    image += png_chunk(b"IEND", b"")
    if target.exists():
        if target.read_bytes() != image:
            raise FileExistsError("Refusing to replace existing author asset: " + str(target))
        return
    target.write_bytes(image)
    print(str(target) + " : " + str(width * 2) + "x" + str(height * 2))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--source", default="E:/15.L3D/FaceSet")
    parser.add_argument("--output", default=str(Path(__file__).resolve().parents[2] / "art" / "Face"))
    args = parser.parse_args()
    source, output = Path(args.source), Path(args.output)
    if not output.is_dir():
        raise NotADirectoryError(output)
    for name, suffix in [("神成さん他", ".xyz"), ("主人公顔2", ".bmp"), ("サーシャ", ".xyz")]:
        original = source / (name.encode("cp932").decode("gbk") + suffix)
        export_face(original, output / (name + ".png"))


if __name__ == "__main__":
    main()
