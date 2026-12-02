# Cinematic pool table in Blender (units: metres, Z up). Headless:
#   Blender -b -P pool_scene.py -- ENGINE OUTDIR [WIDTH HEIGHT SAMPLES]   ENGINE = BLENDER_EEVEE (preview) or CYCLES (final)
import bpy, bmesh, sys, math, random
from mathutils import Vector, Euler
args = sys.argv[sys.argv.index("--") + 1:]
ENGINE, OUT = args[0], args[1]
RW_, RH_, SAMPLES = (int(args[2]), int(args[3]), int(args[4])) if len(args) >= 5 else (1280, 720, 64)
SHOT = args[5] if len(args) >= 6 else 'close'     # 'close' = cue touching the cue ball, 'wide' = table and rack
bpy.ops.wm.read_factory_settings(use_empty=True)
sc = bpy.context.scene
W, H, R = 2.54, 1.27, 0.028575           # playing surface, ball radius
T, RAIL, RTOP = 0.062, 0.118, 0.052      # cushion depth, rail width, rail top height
random.seed(7)

# ---------- materials ----------
def mat(name, base, rough=.5, metal=0, **kw):
    m = bpy.data.materials.new(name); m.use_nodes = True; b = m.node_tree.nodes["Principled BSDF"]
    b.inputs["Base Color"].default_value = (*base, 1); b.inputs["Roughness"].default_value = rough; b.inputs["Metallic"].default_value = metal
    for k, v in kw.items(): b.inputs[k.replace("_", " ")].default_value = v
    return m, b
def add_bump(m, b, scale, strength, detail=8):
    n = m.node_tree.nodes; l = m.node_tree.links
    t = n.new("ShaderNodeTexNoise"); t.inputs["Scale"].default_value = scale; t.inputs["Detail"].default_value = detail
    bu = n.new("ShaderNodeBump"); bu.inputs["Strength"].default_value = strength; bu.inputs["Distance"].default_value = .002
    l.new(t.outputs["Fac"], bu.inputs["Height"]); l.new(bu.outputs["Normal"], b.inputs["Normal"])
felt, fb = mat("felt", (.004, .07, .03), 1.0, Sheen_Weight=.3, Sheen_Roughness=.5); fb.inputs["Sheen Tint"].default_value = (.08, .35, .18, 1); add_bump(felt, fb, 900, .35)
cush, cb = mat("cushion", (.003, .055, .024), 1.0, Sheen_Weight=.25, Sheen_Roughness=.5); add_bump(cush, cb, 700, .3)
wood, wb = mat("wood", (.09, .035, .014), .28, Coat_Weight=.8, Coat_Roughness=.08)
n = wood.node_tree.nodes; l = wood.node_tree.links
tc = n.new("ShaderNodeTexCoord"); mp = n.new("ShaderNodeMapping"); mp.inputs["Scale"].default_value = (1, 45, 1)
wv = n.new("ShaderNodeTexWave"); wv.inputs["Scale"].default_value = 6; wv.inputs["Distortion"].default_value = 2.2; wv.inputs["Detail"].default_value = 3
cr = n.new("ShaderNodeValToRGB"); cr.color_ramp.elements[0].color = (.03, .011, .004, 1); cr.color_ramp.elements[1].color = (.1, .04, .016, 1)
l.new(tc.outputs["Object"], mp.inputs["Vector"]); l.new(mp.outputs["Vector"], wv.inputs["Vector"]); l.new(wv.outputs["Color"], cr.inputs["Fac"]); l.new(cr.outputs["Color"], wb.inputs["Base Color"])
leather, lb = mat("leather", (.025, .014, .009), .55); add_bump(leather, lb, 400, .5)
brass, _ = mat("brass", (.85, .58, .22), .22, 1.0)
pearl, _ = mat("pearl", (.92, .9, .84), .25, Coat_Weight=1.0, Sheen_Weight=.6)
black, _ = mat("pocketblack", (.0, .0, .0), 1.0)
floor, _ = mat("floor", (.02, .016, .014), .6)
white, _ = mat("white", (.93, .93, .9), .08, Coat_Weight=1.0, Coat_Roughness=.03)
ink, _ = mat("ink", (.01, .01, .01), .3)
cuewood, _ = mat("cuewood", (.75, .52, .26), .3, Coat_Weight=1.0); cuedark, _ = mat("cuedark", (.04, .02, .012), .3, Coat_Weight=1.0)
chalk, _ = mat("chalk", (.1, .3, .85), .9)

def obj_from_bm(name, bm, material, smooth=False):
    me = bpy.data.meshes.new(name); bm.to_mesh(me); bm.free(); o = bpy.data.objects.new(name, me)
    bpy.context.collection.objects.link(o); o.data.materials.append(material)
    if smooth: [setattr(p, "use_smooth", True) for p in me.polygons]
    return o
def bevel(o, w, seg=3, ang=35):
    m = o.modifiers.new("bv", "BEVEL"); m.width = w; m.segments = seg; m.limit_method = "ANGLE"; m.angle_limit = math.radians(ang)
def boolean_diff(o, cutter):
    m = o.modifiers.new("cut", "BOOLEAN"); m.operation = "DIFFERENCE"; m.object = cutter; m.solver = "EXACT"
    bpy.context.view_layer.objects.active = o; bpy.ops.object.modifier_apply(modifier="cut"); bpy.data.objects.remove(cutter, do_unlink=True)
def rrect(w, h, r, seg=10):
    pts = []
    for cx, cy, a0 in ((w/2-r, h/2-r, 0), (-w/2+r, h/2-r, 90), (-w/2+r, -h/2+r, 180), (w/2-r, -h/2+r, 270)):
        for i in range(seg+1): a = math.radians(a0 + 90*i/seg); pts.append((cx + r*math.cos(a), cy + r*math.sin(a)))
    return pts
def prism(name, pts, z0, z1, material):
    bm = bmesh.new(); vs = [bm.verts.new((x, y, z0)) for x, y in pts]; f = bm.faces.new(vs)
    r = bmesh.ops.extrude_face_region(bm, geom=[f]); [setattr(v, "co", Vector((v.co.x, v.co.y, z1))) for v in r["geom"] if isinstance(v, bmesh.types.BMVert)]
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces); return obj_from_bm(name, bm, material)

CW, CH = W + 2*T, H + 2*T
pockets = [(-W/2, -H/2, .056), (0, -H/2, .05), (W/2, -H/2, .056), (-W/2, H/2, .056), (0, H/2, .05), (W/2, H/2, .056)]
def cutter(x, y, r, z0=-.2, z1=.2):
    bpy.ops.mesh.primitive_cylinder_add(radius=r, depth=z1-z0, location=(x, y, (z0+z1)/2), vertices=48); return bpy.context.object

# ---------- bed (felt) with pocket holes ----------
bed = prism("bed", [(-CW/2, -CH/2), (CW/2, -CH/2), (CW/2, CH/2), (-CW/2, CH/2)], -.05, 0, felt)
for x, y, r in pockets: boolean_diff(bed, cutter(x, y, r))
# ---------- wooden rail frame ----------
OW, OH = CW + 2*RAIL, CH + 2*RAIL
rail = prism("rail", rrect(OW, OH, .13), -.07, RTOP, wood)
inner = prism("inner", [(-CW/2, -CH/2), (CW/2, -CH/2), (CW/2, CH/2), (-CW/2, CH/2)], -.2, .2, wood)
boolean_diff(rail, inner)
for x, y, r in pockets: boolean_diff(rail, cutter(x, y, r + .012))
bevel(rail, .006, 3)
# ---------- mitred cushions ----------
prof = .0363
def cushion(x0, x1, sg, axis):                      # run along the edge from x0 to x1, nose at the playing edge
    m = T
    bm = bmesh.new()
    nose = [(x0 + m*(.55), 0), (x1 - m*(.55), 0)]
    back = [(x0, T), (x1, T)]
    def P(u, v, z):
        return (u, sg*(H/2 + v), z) if axis == "x" else (sg*(W/2 + v), u, z)
    v = [bm.verts.new(P(*nose[0], 0)), bm.verts.new(P(*nose[1], 0)), bm.verts.new(P(*back[1], 0)), bm.verts.new(P(*back[0], 0)),
         bm.verts.new(P(*nose[0], prof)), bm.verts.new(P(*nose[1], prof)), bm.verts.new(P(*back[1], RTOP-.004)), bm.verts.new(P(*back[0], RTOP-.004))]
    for f in ((0, 1, 2, 3), (4, 7, 6, 5), (0, 4, 5, 1), (1, 5, 6, 2), (2, 6, 7, 3), (3, 7, 4, 0)): bm.faces.new([v[i] for i in f])
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces); o = obj_from_bm("cushion", bm, cush); bevel(o, .004, 3); [setattr(p, "use_smooth", True) for p in o.data.polygons]
    return o
gc, gm = .075, .055
for sg in (-1, 1):
    cushion(-W/2 + gc, -gm, sg, "x"); cushion(gm, W/2 - gc, sg, "x"); cushion(-H/2 + gc, H/2 - gc, sg, "y")
# ---------- pockets: leather rim + cup, brass plates, diamonds ----------
for x, y, r in pockets:
    bpy.ops.mesh.primitive_torus_add(major_radius=r+.004, minor_radius=.011, location=(x, y, .004), major_segments=48, minor_segments=12); bpy.context.object.data.materials.append(leather)
    bpy.ops.mesh.primitive_cylinder_add(radius=r, depth=.12, location=(x, y, -.06), vertices=48, end_fill_type="NOTHING"); c = bpy.context.object; c.data.materials.append(black)
    if abs(x) > .1:                                  # brass corner caps
        for sx, sy in ((1 if x > 0 else -1, 1 if y > 0 else -1),):
            bpy.ops.mesh.primitive_cube_add(size=1, location=(x + sx*.075, y + sy*.075, RTOP+.001), rotation=(0, 0, math.radians(45*sx*sy))); p = bpy.context.object
            p.scale = (.16, .05, .004); p.data.materials.append(brass); bevel(p, .0015, 2)
dz = RTOP + .0035; off = T + RAIL/2
for k in (1, 2, 3):
    for sx in (-1, 1):
        for sy in (-1, 1):
            bpy.ops.mesh.primitive_cylinder_add(radius=.0085, depth=.004, location=(sx*k*W/8, sy*(H/2+off), dz), vertices=4, rotation=(0, 0, math.radians(0))); d = bpy.context.object; d.data.materials.append(pearl); bevel(d, .0007, 2)
for k in (-1, 0, 1):
    for sx in (-1, 1):
        bpy.ops.mesh.primitive_cylinder_add(radius=.0085, depth=.004, location=(sx*(W/2+off), k*H/4, dz), vertices=4); d = bpy.context.object; d.data.materials.append(pearl); bevel(d, .0007, 2)
# ---------- skirt, legs, floor ----------
sk = prism("skirt", rrect(OW-.05, OH-.05, .12), -.34, -.06, wood); bevel(sk, .01, 3)
for sx in (-1, 1):
    for sy in (-1, 1):
        bpy.ops.mesh.primitive_cylinder_add(radius=.085, depth=.7, location=(sx*(OW/2-.2), sy*(OH/2-.2), -.7), vertices=32); lg = bpy.context.object; lg.data.materials.append(wood); bevel(lg, .01, 3)
bpy.ops.mesh.primitive_plane_add(size=30, location=(0, 0, -1.05)); bpy.context.object.data.materials.append(floor)
# ---------- balls ----------
cols = [(.95, .75, .05), (.02, .18, .75), (.8, .03, .03), (.3, .06, .5), (.95, .35, .04), (.02, .45, .15), (.4, .02, .03)]
cam_loc = Vector((-0.86, -0.42, .105)) if SHOT == 'close' else Vector((-1.35, -0.95, .42)); balls = []
def ball(num, x, y):
    bpy.ops.mesh.primitive_uv_sphere_add(radius=R, location=(x, y, R), segments=64, ring_count=32); o = bpy.context.object; bpy.ops.object.shade_smooth()
    c = (.93, .93, .9) if num in (0,) else (.01, .01, .01) if num == 8 else cols[(num-1) % 7]
    m, b = mat(f"ball{num}", c, .05, Coat_Weight=1.0, Coat_Roughness=.02)
    if num > 8:                                      # stripe: white caps above and below the colour band
        nd = m.node_tree.nodes; lk = m.node_tree.links; tcx = nd.new("ShaderNodeTexCoord"); sp = nd.new("ShaderNodeSeparateXYZ"); ab = nd.new("ShaderNodeMath"); ab.operation = "ABSOLUTE"
        gt = nd.new("ShaderNodeMath"); gt.operation = "GREATER_THAN"; gt.inputs[1].default_value = .0; mix = nd.new("ShaderNodeMix"); mix.data_type = "RGBA"
        lk.new(tcx.outputs["Object"], sp.inputs[0]); lk.new(sp.outputs["Z"], ab.inputs[0]); ab.inputs[1].default_value = 0; sub = nd.new("ShaderNodeMath"); sub.operation = "SUBTRACT"; lk.new(ab.outputs[0], sub.inputs[0]); sub.inputs[1].default_value = R*.5
        lk.new(sub.outputs[0], gt.inputs[0]); lk.new(gt.outputs[0], mix.inputs["Factor"]); mix.inputs["A"].default_value = (*c, 1); mix.inputs["B"].default_value = (.93, .93, .9, 1); lk.new(mix.outputs["Result"], b.inputs["Base Color"])
    o.data.materials.append(m); balls.append((o, num))
    if num > 0:                                      # number patch facing the camera
        d = (cam_loc - o.location).normalized(); q = Vector((0, 0, 1)).rotation_difference(d)
        bpy.ops.mesh.primitive_cylinder_add(radius=R*.38, depth=.0006, location=o.location + d*R*.9985, vertices=40); dsc = bpy.context.object; dsc.rotation_mode = "QUATERNION"; dsc.rotation_quaternion = q; dsc.data.materials.append(white)
        bpy.ops.object.text_add(location=o.location + d*R*1.0115); t = bpy.context.object; t.data.body = str(num); t.data.align_x = "CENTER"; t.data.align_y = "CENTER"; t.data.size = R*.5; t.data.extrude = .0002
        t.rotation_mode = "QUATERNION"; t.rotation_quaternion = q; t.data.materials.append(ink)
ball(0, -W/4, 0)
rows = [[1], [9, 2], [10, 8, 3], [4, 11, 5, 12], [13, 6, 14, 7, 15]]; dx = math.sqrt(3)*R*1.002
for k, r in enumerate(rows):
    for j, nbr in enumerate(r): ball(nbr, W/4 + k*dx, (j - (len(r)-1)/2)*2*R*1.002)
# ---------- cue stick ----------
def cyl(name, r0, r1, length, material, start):
    bpy.ops.mesh.primitive_cone_add(radius1=r0, radius2=r1, depth=length, vertices=32, location=(0, 0, start + length/2)); o = bpy.context.object; o.name = name; o.data.materials.append(material); bpy.ops.object.shade_smooth(); return o
parts = [cyl("tip", .0065, .0065, .004, chalk, 0), cyl("ferrule", .0068, .0068, .02, white, .004), cyl("shaft", .0068, .0105, .75, cuewood, .024), cyl("butt", .0105, .0165, .70, cuedark, .774)]
cue = bpy.data.objects.new("cue", None); bpy.context.collection.objects.link(cue)
for p in parts: p.parent = cue
d = Vector((1, 0.012, 0)).normalized(); gap = .012 if SHOT == 'close' else .22
base = Vector((-W/4, 0, R)) - d*(R + gap)
cue.location = base + Vector((0, 0, gap*.06))
tilt = Vector((d.x, d.y, -.06)).normalized()      # tip end is the lowest; butt goes back and up
cue.rotation_mode = "QUATERNION"; cue.rotation_quaternion = Vector((0, 0, -1)).rotation_difference(tilt)
# our cue is built with the tip at local z=0 and the butt toward +z, so -z points forward
# ---------- lights, camera, world ----------
bpy.ops.object.light_add(type="SPOT", location=(-.2 if SHOT == "close" else .1, 0, 1.25), rotation=(0, 0, 0)); L = bpy.context.object; L.data.energy = 620; L.data.spot_size = math.radians(62); L.data.spot_blend = .85; L.data.color = (1, .83, .62); L.data.shadow_soft_size = .12
bpy.ops.object.light_add(type="AREA", location=(-1.6, -1.4, .7), rotation=(math.radians(70), 0, math.radians(-40))); R1 = bpy.context.object; R1.data.energy = 14; R1.data.size = 1.0; R1.data.color = (.55, .7, 1)
bpy.ops.object.light_add(type="AREA", location=(1.8, 1.2, .5), rotation=(math.radians(80), 0, math.radians(150))); R2 = bpy.context.object; R2.data.energy = 10; R2.data.size = 1.0; R2.data.color = (1, .6, .35)
sc.world = bpy.data.worlds.new("w"); sc.world.use_nodes = True; bg = sc.world.node_tree.nodes["Background"]; bg.inputs[0].default_value = (.008, .01, .014, 1); bg.inputs[1].default_value = 1.0
fo_loc, lk_loc = ((-W/4 - R - .02, 0, R), (-W/4 - .06, 0, .05)) if SHOT == 'close' else ((W/4 - .05, 0, R), (.15, 0, .04))
bpy.ops.object.empty_add(location=fo_loc); fo = bpy.context.object; bpy.ops.object.empty_add(location=lk_loc); lk = bpy.context.object
bpy.ops.object.camera_add(location=(cam_loc.x, cam_loc.y, cam_loc.z)); cam = bpy.context.object; sc.camera = cam
tr = cam.constraints.new("TRACK_TO"); tr.target = lk; tr.track_axis = "TRACK_NEGATIVE_Z"; tr.up_axis = "UP_Y"
cam.data.lens = 55 if SHOT == 'close' else 34; cam.data.dof.use_dof = True; cam.data.dof.focus_object = fo; cam.data.dof.aperture_fstop = 2.0 if SHOT == 'close' else 3.2
bpy.ops.mesh.primitive_cube_add(size=1, location=(0, 0, .7)); hz = bpy.context.object; hz.scale = (5, 4, 1.7)
hm = bpy.data.materials.new("haze"); hm.use_nodes = True; nt = hm.node_tree; [nt.nodes.remove(nd) for nd in list(nt.nodes) if nd.type != "OUTPUT_MATERIAL"]
pv = nt.nodes.new("ShaderNodeVolumePrincipled"); pv.inputs["Density"].default_value = .035; pv.inputs["Anisotropy"].default_value = .55; nt.links.new(pv.outputs["Volume"], nt.nodes["Material Output"].inputs["Volume"]); hz.data.materials.append(hm); hz.display_type = "WIRE"
# ---------- render ----------
sc.render.engine = ENGINE; sc.render.resolution_x, sc.render.resolution_y = RW_, RH_
sc.view_settings.view_transform = "AgX"; sc.view_settings.look = "AgX - High Contrast"
if ENGINE == "CYCLES":
    cy = sc.cycles; cy.samples = SAMPLES; cy.use_denoising = True; cy.device = "GPU"
    pr = bpy.context.preferences.addons["cycles"].preferences; pr.compute_device_type = "METAL"; pr.get_devices()
    for dv in pr.devices: dv.use = (dv.type != "CPU")
    print("CYCLES DEVICES", [(dv.name, dv.type, dv.use) for dv in pr.devices])
else:
    sc.eevee.taa_render_samples = 32
sc.render.image_settings.file_format = "PNG"; sc.render.filepath = f"{OUT}/pool_{SHOT}_{ENGINE}.png"
bpy.ops.render.render(write_still=True)
bpy.ops.wm.save_as_mainfile(filepath=f"{OUT}/pool_scene.blend")
print("DONE")
