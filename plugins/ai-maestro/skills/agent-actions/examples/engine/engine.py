# Inline-4 engine as 31 named parts -> engine.glb (+ hero still). Headless:
#   /Applications/Blender.app/Contents/MacOS/Blender -b -P engine.py -- OUTDIR
import bpy, sys, math
out = sys.argv[-1]
bpy.ops.wm.read_factory_settings(use_empty=True)
def mat(name, rgb, metal=.6, rough=.4, alpha=1.0):
    m = bpy.data.materials.new(name); m.use_nodes = True
    b = m.node_tree.nodes["Principled BSDF"]
    b.inputs["Base Color"].default_value = (*rgb, 1); b.inputs["Metallic"].default_value = metal
    b.inputs["Roughness"].default_value = rough; b.inputs["Alpha"].default_value = alpha
    return m
M = {"steel": mat("steel", (.55, .56, .6), .9, .35), "alu": mat("alu", (.75, .77, .8), .9, .3),
     "bronze": mat("bronze", (.8, .5, .2), .8, .3), "red": mat("red", (.75, .06, .05), .3, .3),
     "block": mat("block", (.3, .35, .45), .6, .5, .35), "dark": mat("dark", (.08, .08, .09), .5, .5),
     "gold": mat("gold", (.9, .75, .3), .9, .25)}
def part(name, kind, loc, size, material, group, rot=(0, 0, 0)):
    if kind == "box": bpy.ops.mesh.primitive_cube_add(size=1, location=loc); o = bpy.context.object; o.scale = size
    else: bpy.ops.mesh.primitive_cylinder_add(radius=size[0], depth=size[1], location=loc, rotation=rot, vertices=32); o = bpy.context.object
    o.name = name; o.data.materials.append(M[material]); o["group"] = group
    if kind == "cyl": bpy.ops.object.shade_smooth()
    return o
X = [-1.5, -.5, .5, 1.5]; HALF = math.pi / 2
part("block_1", "box", (0, 0, 1.1), (4.4, 1.2, 1.8), "block", "block")
part("oil_pan_1", "box", (0, 0, -.75), (4.4, 1.3, .55), "dark", "oil_pan")
part("crankshaft_1", "cyl", (0, 0, 0), (.14, 4.4), "steel", "crankshaft", (0, HALF, 0))
for i, x in enumerate(X, 1):
    part(f"crank_pin_{i}", "cyl", (x, 0, .0), (.2, .3), "steel", "crank_pin", (0, HALF, 0))
    part(f"conrod_{i}", "cyl", (x, 0, .55), (.07, 1.1), "steel", "conrod")
    part(f"piston_{i}", "cyl", (x, 0, 1.15), (.38, .5), "bronze", "piston")
    part(f"spark_plug_{i}", "cyl", (x, 0, 3.15), (.06, .55), "gold", "spark_plug")
    for j, dx in enumerate((-.2, .2), 1):
        part(f"valve_{i}_{j}", "cyl", (x + dx, 0, 2.05), (.045, .8), "alu", "valve")
part("head_1", "box", (0, 0, 2.3), (4.4, 1.2, .5), "alu", "head")
part("valve_cover_1", "box", (0, 0, 2.75), (4.2, 1.0, .4), "red", "valve_cover")
part("camshaft_1", "cyl", (0, 0, 2.55), (.09, 4.2), "steel", "camshaft", (0, HALF, 0))
part("intake_manifold_1", "cyl", (0, -.95, 2.35), (.22, 4.0), "alu", "intake_manifold", (0, HALF, 0))
sc = bpy.context.scene
bpy.ops.object.light_add(type='AREA', location=(5, -6, 8)); bpy.context.object.data.energy = 1500; bpy.context.object.data.size = 6
bpy.ops.object.light_add(type='AREA', location=(-6, -3, 3)); bpy.context.object.data.energy = 600; bpy.context.object.data.size = 5
bpy.ops.object.empty_add(location=(0, 0, 1.2)); tgt = bpy.context.object
bpy.ops.object.camera_add(location=(6.5, -8, 4.5)); cam = bpy.context.object
c = cam.constraints.new('TRACK_TO'); c.target = tgt; c.track_axis = 'TRACK_NEGATIVE_Z'; c.up_axis = 'UP_Y'; sc.camera = cam
sc.world = bpy.data.worlds.new("w"); sc.world.use_nodes = True; sc.world.node_tree.nodes["Background"].inputs[0].default_value = (.04, .045, .06, 1)
sc.render.engine = 'BLENDER_EEVEE'; sc.render.resolution_x, sc.render.resolution_y = 1280, 720
sc.render.filepath = out + "/engine_hero.png"; bpy.ops.render.render(write_still=True)
for o in list(bpy.data.objects):
    if o.type != 'MESH': bpy.data.objects.remove(o)
bpy.ops.export_scene.gltf(filepath=out + "/engine.glb", export_format='GLB', export_extras=True, use_selection=False)
print("PARTS", len([o for o in bpy.data.objects if o.type == 'MESH']))
