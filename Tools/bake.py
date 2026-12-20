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
from geometry import uv_to_direction, strip_bounds, ground_pivot_offset, anchor_camera_frame


def configure_material_lighting(material, bake_lighting=False):
    """Use the source PBR color for lit baking, or emit it for the legacy unlit atlas."""
    bsdf = next((n for n in material.node_tree.nodes if n.type == 'BSDF_PRINCIPLED'), None)
    if bsdf is None:
        raise ValueError('glTF material requires Principled BSDF')
    if not bake_lighting:
        base, emission = bsdf.inputs['Base Color'], bsdf.inputs['Emission Color']
        if base.is_linked:
            link = base.links[0]
            material.node_tree.links.new(link.from_socket, emission)
            material.node_tree.links.remove(link)
        else:
            emission.default_value = base.default_value
        bsdf.inputs['Base Color'].default_value = (0, 0, 0, 1)
        bsdf.inputs['Emission Strength'].default_value = 1
    return bsdf


def gltf_source(path, pivot_xy=(0.0, 0.0), object_name=None, alpha_mask=None, bake_lighting=False):
    """Import a multi-material glTF fixture without changing its source files."""
    bpy.ops.import_scene.gltf(filepath=os.path.abspath(path))
    objects = [obj for obj in bpy.context.scene.objects if obj.type == 'MESH']
    if not objects:
        raise ValueError('glTF contains no mesh')
    if object_name is not None:
        matching = [obj for obj in objects if obj.name == object_name]
        if len(matching) != 1:
            raise ValueError(f'expected exactly one glTF mesh named {object_name!r}')
        for obj in objects:
            if obj not in matching:
                bpy.data.objects.remove(obj, do_unlink=True)
        objects = matching
    bpy.context.view_layer.update()
    corners = [obj.matrix_world @ Vector(corner) for obj in objects for corner in obj.bound_box]
    lower = tuple(min(v[i] for v in corners) for i in range(3))
    upper = tuple(max(v[i] for v in corners) for i in range(3))
    offset = Vector(ground_pivot_offset(lower[2], pivot_xy))
    roots = set()
    mask_applied = False
    for obj in objects:
        root = obj
        while root.parent is not None:
            root = root.parent
        roots.add(root)
    for root in roots:
        root.location += offset
    bpy.context.view_layer.update()
    corners = [obj.matrix_world @ Vector(corner) for obj in objects for corner in obj.bound_box]
    for obj in objects:
        for slot in obj.material_slots:
            original = slot.material
            if original is None or original.node_tree is None:
                raise ValueError('glTF mesh requires node materials')
            material = original.copy()
            bsdf = configure_material_lighting(material, bake_lighting=bake_lighting)
            if alpha_mask and original.name == alpha_mask[0]:
                mask = material.node_tree.nodes.new('ShaderNodeTexImage')
                mask.image = bpy.data.images.load(os.path.abspath(alpha_mask[1]), check_existing=True)
                mask.image.colorspace_settings.name = 'Non-Color'
                material.node_tree.links.new(mask.outputs['Color'], bsdf.inputs['Alpha'])
                material.surface_render_method = 'DITHERED'
                mask_applied = True
            slot.material = material
    if alpha_mask and not mask_applied:
        raise ValueError(f'alpha mask material {alpha_mask[0]!r} not found in selected source')
    tris = sum(sum(len(face.vertices) - 2 for face in obj.data.polygons) for obj in objects)
    return objects, np.array([tuple(v) for v in corners]), tris


def main():
    parser = argparse.ArgumentParser()
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument('--kit')
    source.add_argument('--gltf', help='glTF 2.0 tree fixture; its dependent files must be present')
    parser.add_argument('--pivot-xy', type=float, nargs=2, default=(0.0, 0.0), metavar=('X', 'Y'),
                        help='glTF ground pivot in imported Blender world coordinates (default: authored origin)')
    parser.add_argument('--object', help='name of a single glTF mesh to bake')
    parser.add_argument('--alpha-mask', nargs=2, metavar=('MATERIAL', 'PNG'),
                        help='attach a grayscale opacity map to a named glTF material')
    parser.add_argument('--out', required=True)
    parser.add_argument('--part', default='Terrain_Card_Pawcypress_A')
    parser.add_argument('--grid', type=int, default=8)
    parser.add_argument('--size', type=int, default=256)
    parser.add_argument('--depth', action='store_true', help='also bake a normalized camera-depth atlas')
    parser.add_argument('--bake-lighting', action='store_true',
                        help='bake fixed sun and self-shadowing into a glTF color atlas')
    parser.add_argument('--samples', type=int, default=8, help='Cycles samples per view')
    parser.add_argument('--cycles-metal', action='store_true', help='require and use a Metal GPU for Cycles')
    parser.add_argument('--sun-energy', type=float, default=2.6, help='fixed sun strength for a lit atlas')
    parser.add_argument('--world-strength', type=float, default=1.0, help='sky fill strength for a lit atlas')
    args = parser.parse_args(sys.argv[sys.argv.index('--') + 1:])
    if (args.grid < 2 or args.size < 16 or not 1 <= args.samples <= 256
            or not 0 < args.sun_energy <= 10 or not 0 < args.world_strength <= 10):
        raise ValueError('invalid grid, size, samples or lighting strength')
    if args.bake_lighting and not args.gltf:
        raise ValueError('--bake-lighting currently requires --gltf')
    if not args.gltf and (args.object or args.alpha_mask):
        raise ValueError('--object and --alpha-mask require --gltf')
    os.makedirs(args.out, exist_ok=True)
    bpy.ops.object.select_all(action='SELECT')
    bpy.ops.object.delete(use_global=False)
    if args.gltf:
        objects, all_positions, source_triangles = gltf_source(
            args.gltf, args.pivot_xy, args.object, args.alpha_mask, bake_lighting=args.bake_lighting)
    else:
        with open(os.path.join(args.kit, 'terrain_kit.json')) as f:
            kit = json.load(f)
        with open(os.path.join(args.kit, 'terrain_kit.bin'), 'rb') as f:
            raw = f.read()
        vertices = np.frombuffer(raw, dtype='<f4', count=kit['vertexCount'] * 8).reshape(-1, 8)
        indices = np.frombuffer(raw, dtype='<u4', count=kit['indexCount'], offset=kit['vertexCount'] * 32)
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
        source_triangles = sum(s['indexCount'] for s in kit['parts'][args.part]) // 3
    lower, upper = all_positions.min(axis=0), all_positions.max(axis=0)
    if args.gltf:
        anchored_center, radius = anchor_camera_frame(lower, upper)
        center = Vector(anchored_center)
    else:
        center = Vector(((lower[0] + upper[0]) / 2, (lower[1] + upper[1]) / 2, (lower[2] + upper[2]) / 2))
        radius = max((Vector(tuple(v)) - center).length for v in all_positions)
    scale = radius * 2.15
    depth_materials = []
    if args.depth:
        for obj in objects:
            for slot in obj.material_slots:
                original = slot.material
                depth_mat = original.copy()
                nodes, links = depth_mat.node_tree.nodes, depth_mat.node_tree.links
                bsdf = next(node for node in nodes if node.type == 'BSDF_PRINCIPLED')
                geom = nodes.new('ShaderNodeNewGeometry')
                dot = nodes.new('ShaderNodeVectorMath')
                dot.operation = 'DOT_PRODUCT'
                encode = nodes.new('ShaderNodeMath')
                encode.operation = 'MULTIPLY_ADD'
                encode.inputs[1].default_value = 1 / scale
                emission = nodes.new('ShaderNodeEmission')
                transparent = nodes.new('ShaderNodeBsdfTransparent')
                mix = nodes.new('ShaderNodeMixShader')
                output = next(node for node in nodes if node.type == 'OUTPUT_MATERIAL')
                links.new(geom.outputs['Position'], dot.inputs[0])
                links.new(dot.outputs['Value'], encode.inputs[0])
                links.new(encode.outputs[0], emission.inputs['Color'])
                alpha = bsdf.inputs['Alpha']
                if alpha.is_linked:
                    links.new(alpha.links[0].from_socket, mix.inputs[0])
                else:
                    mix.inputs[0].default_value = alpha.default_value
                links.new(transparent.outputs[0], mix.inputs[1])
                links.new(emission.outputs[0], mix.inputs[2])
                links.new(mix.outputs[0], output.inputs['Surface'])
                depth_materials.append((slot, original, depth_mat, dot, encode))
    bpy.ops.object.camera_add()
    camera = bpy.context.object
    camera.data.type = 'ORTHO'
    camera.data.ortho_scale = scale
    scene = bpy.context.scene
    scene.camera = camera
    scene.render.engine = 'CYCLES'
    scene.cycles.samples = args.samples
    scene.cycles.use_denoising = args.bake_lighting
    if args.cycles_metal:
        preferences = bpy.context.preferences.addons['cycles'].preferences
        preferences.compute_device_type = 'METAL'
        preferences.get_devices()
        devices = [device for device in preferences.devices if device.type == 'METAL']
        if not devices:
            raise ValueError('--cycles-metal requested but no Metal device is available')
        for device in preferences.devices:
            device.use = device.type == 'METAL'
        scene.cycles.device = 'GPU'
        print('CYCLES METAL', ', '.join(device.name for device in devices), flush=True)
    scene.render.resolution_x = scene.render.resolution_y = args.size
    scene.render.resolution_percentage = 100
    scene.render.image_settings.file_format = 'PNG'
    scene.render.image_settings.color_mode = 'RGBA'
    scene.render.film_transparent = True
    scene.view_settings.view_transform = 'Standard'
    scene.world.color = (0.8, 0.8, 0.8)
    if args.bake_lighting:
        background = next(node for node in scene.world.node_tree.nodes if node.type == 'BACKGROUND')
        background.inputs['Color'].default_value = (0.8, 0.87, 1.0, 1.0)
        background.inputs['Strength'].default_value = args.world_strength
    bpy.ops.object.light_add(type='SUN', location=(4, -5, 10))
    bpy.context.object.data.energy = args.sun_energy if args.bake_lighting else 2.0
    bpy.context.object.rotation_euler = (0.4, -0.5, -0.4)
    if args.bake_lighting:
        bpy.context.object.data.color = (1.0, 0.93, 0.80)
        bpy.context.object.data.angle = math.radians(5)
    atlas = np.zeros((args.grid * args.size, args.grid * args.size, 4), dtype=np.float32)
    depth_atlas = np.zeros_like(atlas) if args.depth else None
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
            if args.depth:
                for slot, _, depth_mat, dot, encode in depth_materials:
                    dot.inputs[1].default_value = direction
                    encode.inputs[2].default_value = 0.5 - center.dot(direction) / scale
                    slot.material = depth_mat
                scene.view_settings.view_transform = 'Raw'
                scene.render.image_settings.color_depth = '16'
                depth_path = os.path.join(args.out, 'depth_%02d_%02d.png' % (row, col))
                scene.render.filepath = depth_path
                bpy.ops.render.render(write_still=True)
                depth_image = bpy.data.images.load(depth_path, check_existing=False)
                depth_image.colorspace_settings.name = 'Non-Color'
                depth_pixels = np.asarray(depth_image.pixels[:], dtype=np.float32).reshape(args.size, args.size, 4)
                bpy.data.images.remove(depth_image)
                depth_atlas[row * args.size:(row + 1) * args.size, col * args.size:(col + 1) * args.size] = depth_pixels
                for slot, original, _, _, _ in depth_materials:
                    slot.material = original
                scene.view_settings.view_transform = 'Standard'
                scene.render.image_settings.color_depth = '8'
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
    if args.depth:
        depth_image = bpy.data.images.new('depth_atlas', width=args.grid * args.size,
                                          height=args.grid * args.size, alpha=True, float_buffer=True)
        depth_image.colorspace_settings.name = 'Non-Color'
        depth_image.pixels.foreach_set(depth_atlas.reshape(-1))
        scene.view_settings.view_transform = 'Raw'
        scene.render.image_settings.color_depth = '16'
        depth_image.save_render(os.path.join(args.out, 'depth_atlas.png'), scene=scene)
    # RealityKit's opacity texture reads the red channel, not source alpha.
    mask = np.ones_like(atlas)
    mask[:, :, :3] = atlas[:, :, 3:4]
    mask_image = bpy.data.images.new('opacity', width=args.grid * args.size, height=args.grid * args.size, alpha=False)
    mask_image.pixels.foreach_set(mask.reshape(-1))
    mask_image.filepath_raw = os.path.join(args.out, 'opacity.png')
    mask_image.file_format = 'PNG'
    mask_image.save()
    manifest = {'part': os.path.basename(args.gltf) if args.gltf else args.part,
                'grid': args.grid, 'tileSize': args.size, 'frameOrigin': 'bottom-left',
                'orthoScale': scale, 'centerHeight': center.z, 'frames': frames,
                'sourceTriangles': source_triangles}
    if args.bake_lighting:
        manifest['bakedLighting'] = {'mode': 'fixed-sun', 'sunEuler': [0.4, -0.5, -0.4],
                                     'sunEnergy': args.sun_energy, 'sunColor': [1.0, 0.93, 0.80],
                                     'sunAngleDegrees': 5, 'worldStrength': args.world_strength,
                                     'samples': args.samples}
    if args.gltf:
        manifest['sourcePivotXY'] = list(args.pivot_xy)
        if args.object:
            manifest['sourceObject'] = args.object
    with open(os.path.join(args.out, 'manifest.json'), 'w') as f:
        json.dump(manifest, f, indent=2)
    print('ATLAS COMPLETE', args.out, flush=True)


if __name__ == '__main__':
    main()
