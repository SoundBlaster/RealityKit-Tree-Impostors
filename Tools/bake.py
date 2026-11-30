"""Bake a tracked TerrainKit part from upper-hemisphere views in Blender.

blender -b --factory-startup --python bake.py -- --kit DIR --out DIR
Output is experimental, not a game asset. Generator coordinates are Z-up.
"""
import argparse
import json
import math
import os
import sys

import bpy
import numpy as np
from mathutils import Vector

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from geometry import uv_to_direction, strip_bounds


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--kit', required=True)
    parser.add_argument('--out', required=True)
    parser.add_argument('--part', default='Terrain_Card_Pawcypress_A')
    parser.add_argument('--grid', type=int, default=8)
    parser.add_argument('--size', type=int, default=256)
    args = parser.parse_args(sys.argv[sys.argv.index('--') + 1:])
    if args.grid < 2 or args.size < 16:
        raise ValueError('grid >= 2 and size >= 16 required')
    os.makedirs(args.out, exist_ok=True)
    with open(os.path.join(args.kit, 'terrain_kit.json')) as f:
        kit = json.load(f)
    with open(os.path.join(args.kit, 'terrain_kit.bin'), 'rb') as f:
        raw = f.read()
    vertices = np.frombuffer(raw, dtype='<f4', count=kit['vertexCount'] * 8).reshape(-1, 8)
    indices = np.frombuffer(raw, dtype='<u4', count=kit['indexCount'], offset=kit['vertexCount'] * 32)
    bpy.ops.object.select_all(action='SELECT')
    bpy.ops.object.delete(use_global=False)
    objects = []
    for number, sub in enumerate(kit['parts'][args.part]):
        v = vertices[sub['vertexStart']:sub['vertexStart'] + sub['vertexCount']]
        idx = indices[sub['indexStart']:sub['indexStart'] + sub['indexCount']].reshape(-1, 3)
        mesh = bpy.data.meshes.new('source_mesh_' + str(number))
        mesh.from_pydata(v[:, :3].tolist(), [], idx.tolist())
        mesh.update()
        layer = mesh.uv_layers.new(name='UVMap')
        for loop in mesh.loops:
            layer.data[loop.index].uv = v[loop.vertex_index, 6:8]
        obj = bpy.data.objects.new('source_' + str(number), mesh)
        bpy.context.collection.objects.link(obj)
        objects.append(obj)
        source = kit['materials'][sub['material']]
        material = bpy.data.materials.new('kit_' + source['name'])
        bsdf = material.node_tree.nodes.get('Principled BSDF')
        bsdf.inputs['Base Color'].default_value = (*source['color'], 1)
        bsdf.inputs['Roughness'].default_value = source['roughness']
        if source['texture']:
            tex = material.node_tree.nodes.new('ShaderNodeTexImage')
            tex.image = bpy.data.images.load(os.path.join(args.kit, source['texture']), check_existing=True)
            # Bake the source albedo without scene lighting; otherwise the
            # directional light darkens back-facing cards before RealityKit
            # even receives the impostor. The viewer uses an unlit material.
            bsdf.inputs['Base Color'].default_value = (0, 0, 0, 1)
            material.node_tree.links.new(tex.outputs['Color'], bsdf.inputs['Emission Color'])
            bsdf.inputs['Emission Strength'].default_value = 1
            if source['alphaClip']:
                material.node_tree.links.new(tex.outputs['Alpha'], bsdf.inputs['Alpha'])
                material.surface_render_method = 'DITHERED'
                source_pixels = np.asarray(tex.image.pixels[:], dtype=np.float32).reshape(tex.image.size[1], tex.image.size[0], 4)
                source_mask = np.ones_like(source_pixels)
                source_mask[:, :, :3] = source_pixels[:, :, 3:4]
                mask = bpy.data.images.new('source_opacity', width=tex.image.size[0], height=tex.image.size[1], alpha=False)
                mask.pixels.foreach_set(source_mask.reshape(-1))
                mask.filepath_raw = os.path.join(args.out, 'source_opacity.png')
                mask.file_format = 'PNG'
                mask.save()
        mesh.materials.append(material)
    all_positions = np.vstack([vertices[s['vertexStart']:s['vertexStart'] + s['vertexCount'], :3]
                               for s in kit['parts'][args.part]])
    lower, upper = all_positions.min(axis=0), all_positions.max(axis=0)
    center = Vector(((lower[0] + upper[0]) / 2, (lower[1] + upper[1]) / 2, (lower[2] + upper[2]) / 2))
    radius = max((Vector(tuple(v)) - center).length for v in all_positions)
    scale = radius * 2.15
    bpy.ops.object.camera_add()
    camera = bpy.context.object
    camera.data.type = 'ORTHO'
    camera.data.ortho_scale = scale
    scene = bpy.context.scene
    scene.camera = camera
    scene.render.engine = 'CYCLES'
    scene.cycles.samples = 8
    scene.cycles.use_denoising = False
    scene.render.resolution_x = scene.render.resolution_y = args.size
    scene.render.resolution_percentage = 100
    scene.render.image_settings.file_format = 'PNG'
    scene.render.image_settings.color_mode = 'RGBA'
    scene.render.film_transparent = True
    scene.view_settings.view_transform = 'Standard'
    scene.world.color = (0.8, 0.8, 0.8)
    bpy.ops.object.light_add(type='SUN', location=(4, -5, 10))
    bpy.context.object.data.energy = 2.0
    bpy.context.object.rotation_euler = (0.4, -0.5, -0.4)
    atlas = np.zeros((args.grid * args.size, args.grid * args.size, 4), dtype=np.float32)
    frames = []
    for row in range(args.grid):
        for col in range(args.grid):
            u, v = (col + 0.5) / args.grid, (row + 0.5) / args.grid
            direction = Vector(uv_to_direction(u, v))
            camera.location = center + direction * (radius * 4 + 1)
            camera.rotation_euler = (center - camera.location).to_track_quat('-Z', 'Y').to_euler()
            scene.render.filepath = os.path.join(args.out, 'frame_%02d_%02d.png' % (row, col))
            bpy.ops.render.render(write_still=True)
            image = bpy.data.images.load(scene.render.filepath, check_existing=False)
            pixels = np.asarray(image.pixels[:], dtype=np.float32).reshape(args.size, args.size, 4)
            bpy.data.images.remove(image)
            atlas[row * args.size:(row + 1) * args.size, col * args.size:(col + 1) * args.size] = pixels
            bounds = strip_bounds(pixels[:, :, 3].tolist(), 8, threshold=0.05)
            # The camera-space origin anchors the card when elevation changes.
            root = camera.matrix_world.inverted() @ Vector((0, 0, 0))
            frames.append({'row': row, 'col': col, 'direction': list(direction),
                           'stripBoundsPixelsBottomUp': bounds,
                           'rootUV': [0.5 + root.x / scale, 0.5 + root.y / scale]})
            print('BAKED', row, col, flush=True)
    image = bpy.data.images.new('atlas', width=args.grid * args.size, height=args.grid * args.size, alpha=True)
    image.pixels.foreach_set(atlas.reshape(-1))
    image.filepath_raw = os.path.join(args.out, 'atlas.png')
    image.file_format = 'PNG'
    image.save()
    # RealityKit's opacity texture reads the red channel, not source alpha.
    mask = np.ones_like(atlas)
    mask[:, :, :3] = atlas[:, :, 3:4]
    mask_image = bpy.data.images.new('opacity', width=args.grid * args.size, height=args.grid * args.size, alpha=False)
    mask_image.pixels.foreach_set(mask.reshape(-1))
    mask_image.filepath_raw = os.path.join(args.out, 'opacity.png')
    mask_image.file_format = 'PNG'
    mask_image.save()
    with open(os.path.join(args.out, 'manifest.json'), 'w') as f:
        json.dump({'part': args.part, 'grid': args.grid, 'tileSize': args.size,
                   'frameOrigin': 'bottom-left', 'orthoScale': scale, 'centerHeight': center.z, 'frames': frames,
                   'sourceTriangles': sum(s['indexCount'] for s in kit['parts'][args.part]) // 3}, f, indent=2)
    print('ATLAS COMPLETE', args.out, flush=True)


if __name__ == '__main__':
    main()
