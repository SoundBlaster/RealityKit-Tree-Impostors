"""Run in background Blender with -- source.gltf output.usdc triangle_budget.

Bake a lightweight, single-mesh prototype for instancing. Coordinates are
Y-up, one unit per axis, centered horizontally, with the bottom at zero.
The long horizontal axis is local X so it can follow the shore tangent.
"""
import sys
from math import sqrt
from pathlib import Path

import bmesh
import bpy
from mathutils import Matrix
from pxr import Gf, Sdf, Usd, UsdGeom

source, output, budget = sys.argv[sys.argv.index("--") + 1:]
bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.gltf(filepath=str(Path(source).resolve()))
rock, = [obj for obj in bpy.context.scene.objects if obj.type == "MESH"]
bpy.context.view_layer.objects.active = rock
mesh = rock.data
mesh.transform(rock.matrix_world)
rock.matrix_world = Matrix.Identity(4)
bm = bmesh.new()
bm.from_mesh(mesh)
bmesh.ops.remove_doubles(bm, verts=bm.verts, dist=0.00005)
bm.to_mesh(mesh)
bm.free()
modifier = rock.modifiers.new("Close-range silhouette", "DECIMATE")
modifier.ratio = min(1, int(budget) / len(mesh.polygons))
modifier.use_collapse_triangulate = True
bpy.ops.object.modifier_apply(modifier=modifier.name)
mesh.calc_loop_triangles()
lo = [min(v.co[i] for v in mesh.vertices) for i in range(3)]
hi = [max(v.co[i] for v in mesh.vertices) for i in range(3)]
long_x = hi[0] - lo[0] >= hi[1] - lo[1]
points, normals = [], []
for vertex in mesh.vertices:
    x, y, z = [(vertex.co[i] - lo[i]) / (hi[i] - lo[i]) for i in range(3)]
    point = (x - .5, z, .5 - y) if long_x else (y - .5, z, x - .5)
    points.append(Gf.Vec3f(*point))
    # Inverse transpose of the normalization transform preserves the scan's smooth shading.
    nx, ny, nz = [vertex.normal[i] * (hi[i] - lo[i]) for i in range(3)]
    normal = (nx, nz, -ny) if long_x else (ny, nz, nx)
    length = sqrt(sum(n * n for n in normal)) or 1
    normals.append(Gf.Vec3f(*(n / length for n in normal)))

stage = Usd.Stage.CreateNew(str(Path(output).resolve()))
UsdGeom.SetStageUpAxis(stage, UsdGeom.Tokens.y)
UsdGeom.SetStageMetersPerUnit(stage, 1)
shape = UsdGeom.Mesh.Define(stage, "/ShoreRock")
stage.SetDefaultPrim(shape.GetPrim())
shape.CreatePointsAttr(points)
shape.CreateNormalsAttr(normals)
shape.SetNormalsInterpolation(UsdGeom.Tokens.vertex)
shape.CreateFaceVertexCountsAttr([3] * len(mesh.loop_triangles))
shape.CreateFaceVertexIndicesAttr([v for tri in mesh.loop_triangles for v in tri.vertices])
shape.CreateSubdivisionSchemeAttr(UsdGeom.Tokens.none)
uv = mesh.uv_layers.active.data
texcoords = UsdGeom.PrimvarsAPI(shape).CreatePrimvar("st", Sdf.ValueTypeNames.TexCoord2fArray,
                                                     UsdGeom.Tokens.faceVarying)
texcoords.Set([Gf.Vec2f(*uv[i].uv) for tri in mesh.loop_triangles for i in tri.loops])
shape.CreateExtentAttr([Gf.Vec3f(-.5, 0, -.5), Gf.Vec3f(.5, 1, .5)])
stage.GetRootLayer().Save()
print("SHORE_EXPORT", rock.name, len(mesh.loop_triangles), output)
