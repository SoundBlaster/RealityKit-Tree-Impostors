"""Run in Blender: blender -b --factory-startup -P Tools/test_bake_lighting.py."""
import os
import sys
import unittest

import bpy

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from bake import configure_material_lighting


class BakeLightingTests(unittest.TestCase):
    def make_material(self):
        material = bpy.data.materials.new('bake_lighting_test')
        bsdf = next(node for node in material.node_tree.nodes if node.type == 'BSDF_PRINCIPLED')
        color = material.node_tree.nodes.new('ShaderNodeRGB')
        material.node_tree.links.new(color.outputs['Color'], bsdf.inputs['Base Color'])
        return material, bsdf, color

    def test_unlit_moves_base_color_to_emission(self):
        material, bsdf, color = self.make_material()
        configure_material_lighting(material, bake_lighting=False)
        self.assertFalse(bsdf.inputs['Base Color'].is_linked)
        self.assertEqual(bsdf.inputs['Emission Color'].links[0].from_node, color)
        self.assertEqual(bsdf.inputs['Emission Strength'].default_value, 1)

    def test_lit_keeps_source_color_on_base(self):
        material, bsdf, color = self.make_material()
        configure_material_lighting(material, bake_lighting=True)
        self.assertEqual(bsdf.inputs['Base Color'].links[0].from_node, color)
        self.assertFalse(bsdf.inputs['Emission Color'].is_linked)


if __name__ == '__main__':
    result = unittest.TextTestRunner(verbosity=2).run(unittest.defaultTestLoader.loadTestsFromTestCase(BakeLightingTests))
    if not result.wasSuccessful():
        raise SystemExit(1)
