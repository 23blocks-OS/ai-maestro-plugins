# Headless Blender template: builds a scene, renders a still, exports model.glb into the current folder.
# Run: /Applications/Blender.app/Contents/MacOS/Blender -b -P blender-scene.py -- BLENDER_EEVEE
# EEVEE took ~8 s on an M4 Max. CYCLES took 166 s for the first small frame (mostly shader compilation): ask before using it. Render once, keep the result.
import bpy, sys
bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.mesh.primitive_ico_sphere_add(subdivisions=3, radius=1)
s = bpy.context.object
m = bpy.data.materials.new("m"); m.use_nodes = True
m.node_tree.nodes["Principled BSDF"].inputs["Base Color"].default_value = (0.23, 0.44, 0.88, 1)
s.data.materials.append(m)
bpy.ops.object.shade_smooth()
bpy.ops.object.light_add(type='AREA', location=(3, -3, 4)); bpy.context.object.data.energy = 600
bpy.ops.object.camera_add(location=(0, -5, 1.5), rotation=(1.35, 0, 0)); bpy.context.scene.camera = bpy.context.object
sc = bpy.context.scene
sc.render.resolution_x, sc.render.resolution_y = 960, 540
sc.render.image_settings.file_format = 'PNG'
sc.render.engine = sys.argv[-1]            # BLENDER_EEVEE or CYCLES
if sc.render.engine == 'CYCLES':
    sc.cycles.samples = 64; sc.cycles.device = 'GPU'
    p = bpy.context.preferences.addons['cycles'].preferences; p.compute_device_type = 'METAL'; p.get_devices()
    for d in p.devices: d.use = True
sc.render.filepath = f"//still_{sc.render.engine}.png"
bpy.ops.render.render(write_still=True)
bpy.ops.export_scene.gltf(filepath=bpy.path.abspath("//model.glb"), export_format='GLB')
