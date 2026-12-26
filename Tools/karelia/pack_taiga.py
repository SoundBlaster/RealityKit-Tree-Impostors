"""Pack fixed-seed TreeGen Mobile GLBs and camera-matched canopy renders for Karelia."""
import argparse
import io
import json
from pathlib import Path
import struct
import subprocess
import sys

import numpy as np
from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from build_metadata import metadata_rows, png_bytes
from geometry import strip_bounds

SPECIES = ("pine", "spruce", "birch")


def array_text(rows):
    return ", ".join("(" + ",".join(f"{v:.7g}" for v in row) + ")" for row in rows)


def pack_mesh(glb, target, scratch):
    data = glb.read_bytes()
    length = struct.unpack_from("<I", data, 12)[0]
    meta = json.loads(data[20:20 + length])
    binary = memoryview(data)[28 + length:]

    def buffer(index):
        view = meta["bufferViews"][index]
        start = view.get("byteOffset", 0)
        return binary[start:start + view["byteLength"]]

    def attr(index):
        a = meta["accessors"][index]
        dtype = {5126: "<f4", 5123: "<u2", 5125: "<u4"}[a["componentType"]]
        return np.frombuffer(buffer(a["bufferView"]), dtype).reshape(a["count"], -1)

    positions, normals, coords, triangles = [], [], [], []
    vertex_count = 0
    for mesh in meta["meshes"]:
        for part in mesh["primitives"]:
            attrs = part["attributes"]
            p = attr(attrs["POSITION"])
            positions.append(p)
            normals.append(attr(attrs["NORMAL"]))
            uv = attr(attrs["TEXCOORD_0"]).copy()
            mat = meta["materials"][part["material"]]
            name = mat["name"]
            assert name in ("bark", "leaf", "Bark collars")
            # The bark repeats. A separate UV range selects its texture in the shader.
            if name != "leaf":
                uv[:, 0] -= 128
            uv[:, 1] = 1 - uv[:, 1]
            coords.append(uv)
            triangles.extend((attr(part["indices"]).ravel().astype(int) + vertex_count).tolist())
            vertex_count += len(p)
            # Junctions retain the original bark UV0. The runtime has one bark texture.
            if name == "Bark collars":
                continue
            tex = mat["pbrMetallicRoughness"]["baseColorTexture"]["index"]
            image = meta["images"][meta["textures"][tex]["source"]]
            rgba = Image.open(io.BytesIO(buffer(image["bufferView"]))).convert("RGBA")
            rgba.thumbnail((512, 512), Image.Resampling.LANCZOS)
            rgba.save(target.with_name(target.name + "-" + name + ".png"))
    pos = np.concatenate(positions)
    pos[:, 1] -= pos[:, 1].min()
    pos /= pos[:, 1].max()  # root at zero, unit height, Y up
    usda = scratch / (target.name + ".usda")
    usda.write_text('#usda 1.0\n(defaultPrim = "Tree"\nmetersPerUnit = 1\nupAxis = "Y")\n'
                    'def Mesh "Tree" {\n uniform token subdivisionScheme = "none"\n'
                    f'point3f[] points = [{array_text(pos)}]\n'
                    f'normal3f[] normals = [{array_text(np.concatenate(normals))}] (interpolation = "vertex")\n'
                    f'texCoord2f[] primvars:st = [{array_text(np.concatenate(coords))}] (interpolation = "vertex")\n'
                    f'int[] faceVertexCounts = [{",".join(["3"] * (len(triangles)//3))}]\n'
                    f'int[] faceVertexIndices = [{",".join(map(str,triangles))}]\n}}\n')
    subprocess.run(["usdcat", str(usda), "-o", str(target.with_suffix(".usdc"))], check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("work", type=Path)
    parser.add_argument("resources", type=Path)
    args = parser.parse_args()
    work, out = args.work, args.resources
    canopy = Image.new("RGBA", (3072, 1024))
    for i, key in enumerate(SPECIES):
        frame = Image.open(work / "canopy" / (key + "-canopy.png"))
        assert frame.size == (1024, 1024)
        canopy.paste(frame, (i * 1024, 0))
        pack_mesh(work / "review" / (key + "-mobile.glb"), out / ("taiga-" + key), work)
    canopy.save(out / "taiga-canopy.png")
    manifest = json.loads((work / "taiga-views.json").read_text())
    views = [{key: frame[key] for key in ("row", "col", "direction", "rootUV")} for frame in manifest["frames"]]
    (out / "taiga-views.json").write_text(json.dumps(views, indent=2) + "\n")
    manifest["tileSize"] = 128
    alpha = np.asarray(canopy.getchannel("A"))
    for frame in manifest["frames"]:
        x, y = frame["col"] * 128, (7 - frame["row"]) * 128
        union = np.maximum.reduce([alpha[y:y+128, i+x:i+x+128] for i in (0, 1024, 2048)])
        frame["stripBoundsPixelsBottomUp"] = strip_bounds(union[::-1].tolist(), threshold=1)
    (out / "taiga-metadata.png").write_bytes(png_bytes(metadata_rows(manifest)))
    shrubs = Image.new("RGBA", (512, 512))
    for x, key in enumerate(("heather", "dwarf-birch")):
        for y, view in enumerate(("side", "top")):
            frame = Image.open(work / "shrubs" / f"{key}-{view}.png")
            frame = frame.crop(frame.getbbox())
            frame.thumbnail((248, 248), Image.Resampling.LANCZOS)
            shrubs.paste(frame, (256*x + (256-frame.width)//2, 256*y + (252-frame.height if y == 0 else (256-frame.height)//2)))
    shrubs.save(out / "taiga-shrubs.png")


if __name__ == "__main__":
    main()
