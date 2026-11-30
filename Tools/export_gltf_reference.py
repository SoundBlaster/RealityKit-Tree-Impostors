"""Export the normalized unlit glTF source to USDZ for RealityKit comparison."""
import argparse
import os
import sys

import bpy

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from bake import gltf_source

parser = argparse.ArgumentParser()
parser.add_argument('--gltf', required=True)
parser.add_argument('--out', required=True)
parser.add_argument('--pivot-xy', type=float, nargs=2, default=(0.0, 0.0), metavar=('X', 'Y'),
                    help='glTF ground pivot in imported Blender world coordinates')
parser.add_argument('--object', help='name of a single glTF mesh to export')
parser.add_argument('--alpha-mask', nargs=2, metavar=('MATERIAL', 'PNG'),
                    help='attach a grayscale opacity map to a named glTF material')
args = parser.parse_args(sys.argv[sys.argv.index('--') + 1:])
if not args.out.lower().endswith('.usdz'):
    raise ValueError('reference output must be a USDZ file')
bpy.ops.object.select_all(action='SELECT')
bpy.ops.object.delete(use_global=False)
objects, _, triangles = gltf_source(args.gltf, args.pivot_xy, args.object, args.alpha_mask)
for obj in objects:
    for slot in obj.material_slots:
        material = slot.material
        bsdf = next(node for node in material.node_tree.nodes if node.type == 'BSDF_PRINCIPLED')
        alpha = bsdf.inputs['Alpha']
        # glTF's RGB JPEG has no alpha channel. Blender's importer still
        # connects its Alpha output, which USD exporters can interpret as a
        # transparent material. Replace only this provably constant input.
        if alpha.is_linked:
            link = alpha.links[0]
            node = link.from_node
            if (node.type == 'TEX_IMAGE' and node.image and link.from_socket.name == 'Alpha'
                    and node.image.filepath.lower().endswith(('.jpg', '.jpeg'))):
                material.node_tree.links.remove(link)
                alpha.default_value = 1.0
                material.surface_render_method = 'DITHERED'
result = bpy.ops.wm.usd_export(filepath=os.path.abspath(args.out))
if result != {'FINISHED'}:
    raise RuntimeError(f'USD export failed: {result}')
print('REFERENCE_EXPORTED', args.out, 'objects', len(objects), 'triangles', triangles, flush=True)
