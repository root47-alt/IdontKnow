"""Renders the exported game world (tools/export_scene.luau) with Blender Cycles.

Makes the store art from the game's real models: no paid image generation.

    blender -b --factory-startup -P tools/render/render_scene.py -- \
        --scene build/scene.json --shot overview --out build/renders/overview.png \
        [--size 1920x1080] [--samples 96] [--font path/to/font.ttf]

Shots: factory, upgrade, rebirth, friends, weekend, icon.
--view "x,y,z, x,y,z, lens" (Plot 1 coordinates: camera, target) tries a new
camera without editing this file.
Roblox axes (Y up, -Z forward) are converted to Blender's (Z up).
"""

import argparse
import json
import math
import os
import sys

import bmesh
import bpy
from mathutils import Matrix, Vector

# ---------------------------------------------------------------------------
# Arguments
# ---------------------------------------------------------------------------

argv = sys.argv[sys.argv.index("--") + 1 :] if "--" in sys.argv else []
parser = argparse.ArgumentParser()
parser.add_argument("--scene", default="build/scene.json")
parser.add_argument("--shot", default="overview")
parser.add_argument("--out", default="build/renders/overview.png")
parser.add_argument("--size", default="1920x1080")
parser.add_argument("--samples", type=int, default=96)
parser.add_argument("--font", default="")
parser.add_argument("--view", default="")
args = parser.parse_args(argv)

width, height = (int(v) for v in args.size.lower().split("x"))

with open(args.scene, "r", encoding="utf-8") as f:
    scene_data = json.load(f)

# Roblox -> Blender: (x, y, z) -> (x, -z, y)
C = Matrix(((1, 0, 0), (0, 0, -1), (0, 1, 0)))
CT = C.transposed()


def to_blender(p):
    return Vector((p[0], -p[2], p[1]))


def rotation_from(r):
    m = Matrix(((r[0], r[1], r[2]), (r[3], r[4], r[5]), (r[6], r[7], r[8])))
    return C @ m @ CT


def plot_point(name, local):
    """Plot-local Roblox coordinates (Catalog space) -> Blender world."""
    pt = scene_data["points"][name]
    rot = Matrix(((pt["r"][0], pt["r"][1], pt["r"][2]), (pt["r"][3], pt["r"][4], pt["r"][5]), (pt["r"][6], pt["r"][7], pt["r"][8])))
    world = rot @ Vector(local) + Vector(pt["p"])
    return to_blender(world)


# What each shot shows besides the world itself: (camera, target, lens) and the
# staged groups from the export (players, the icon's mascot...).
# Camera and target are in Plot 1's own coordinates (Catalog space: X along
# the belts, Z from the back wall to the gate at +60, Y up).
SHOTS = {
    # 1. The whole fully built factory, filling the frame.
    "factory": ((18, 25, 53), (-8, 6.5, -4), 16.5, {"players"}),
    # 2. Down on the third belt: slime changes colour under the x2 and x3
    # upgraders and sells for the "+$" pop-up.
    "upgrade": ((6, 6, -24), (20, 8, -40), 20, set()),
    # 3. The rebirth reward: the Slime Rocket up close with its owner.
    "rebirth": ((-17, 4.5, 52), (-39, 9.5, 30), 25, {"rebirth"}),
    # 4. Friends on the path between two neighbouring built factories.
    "friends": ((-8.5, 4.5, 143), (-55, 15, 58), 17, {"friends"}),
    # 5. Event art: slime pouring into the three sellers.
    "weekend": ((24, 7, 30), (40, 7.5, -20), 22, set()),
    # Icon: Gloopy in front of the conveyors, from far away with a long lens so
    # the slime behind stays big enough to read at 150 pixels.
    "icon": ((46.4, 63.6, 126.3), (28, 6.5, 22), 160, {"icon"}),
    # Pictures the badges are cut from (tools/render/badges.py).
    "machines": ((-14, 11, 32), (8, 3, 6), 26, {"players"}),
    "hub": ((-22, 11.7, 163), (9, 13.7, 202), 30, {"players"}),
    "aerial": ((-95, 149.7, -80), (10, -0.3, 125), 26, {"players"}),
    "mascot": ((-7, 17.2, 181), (0, 15.3, 205), 50, {"players"}),
}
if args.shot not in SHOTS:
    raise SystemExit(f"Unknown shot {args.shot}")
cam_from, cam_to, cam_lens, groups = SHOTS[args.shot]
if args.view:
    v = [float(x) for x in args.view.split(",")]
    cam_from, cam_to, cam_lens = tuple(v[0:3]), tuple(v[3:6]), v[6]


def visible(entry):
    return entry.get("g") is None or entry["g"] in groups


# ---------------------------------------------------------------------------
# Fresh scene
# ---------------------------------------------------------------------------

bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene
collection = bpy.data.collections.new("Game")
scene.collection.children.link(collection)

# ---------------------------------------------------------------------------
# Unit meshes (Roblox part shapes)
# ---------------------------------------------------------------------------


def mesh_from_bmesh(name, bm):
    mesh = bpy.data.meshes.new(name)
    bm.to_mesh(mesh)
    bm.free()
    return mesh


def make_block():
    bm = bmesh.new()
    bmesh.ops.create_cube(bm, size=1.0)
    return mesh_from_bmesh("Block", bm)


def make_ball():
    bm = bmesh.new()
    bmesh.ops.create_uvsphere(bm, u_segments=40, v_segments=20, radius=0.5)
    for face in bm.faces:
        face.smooth = True
    return mesh_from_bmesh("Ball", bm)


def make_cylinder():
    # Roblox cylinders run along the part's X axis.
    bm = bmesh.new()
    bmesh.ops.create_cone(bm, cap_ends=True, cap_tris=False, segments=40, radius1=0.5, radius2=0.5, depth=1.0)
    bmesh.ops.rotate(bm, verts=bm.verts, cent=(0, 0, 0), matrix=Matrix.Rotation(math.radians(90), 3, "Y"))
    for face in bm.faces:
        # Side faces are smooth; the two caps stay flat with sharp rims.
        face.smooth = abs(face.normal.x) < 0.5
    for edge in bm.edges:
        faces = edge.link_faces
        if len(faces) == 2 and faces[0].smooth != faces[1].smooth:
            edge.smooth = False
    return mesh_from_bmesh("Cylinder", bm)


def make_wedge():
    # Roblox wedge: tall face at the back (+Z), slope down to the front (-Z).
    # In Blender local axes (Roblox -Z -> +Y): back is -Y.
    bm = bmesh.new()
    pts = []
    for x in (-0.5, 0.5):
        pts.append(bm.verts.new((x, 0.5, -0.5)))  # bottom front
        pts.append(bm.verts.new((x, -0.5, -0.5)))  # bottom back
        pts.append(bm.verts.new((x, -0.5, 0.5)))  # top back
    l0, l1, l2, r0, r1, r2 = pts
    bm.faces.new((l0, l2, l1))
    bm.faces.new((r0, r1, r2))
    bm.faces.new((l0, l1, r1, r0))  # bottom
    bm.faces.new((l1, l2, r2, r1))  # back
    bm.faces.new((l2, l0, r0, r2))  # slope
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
    return mesh_from_bmesh("Wedge", bm)


MESHES = {
    "Block": make_block(),
    "Ball": make_ball(),
    "Cylinder": make_cylinder(),
    "Wedge": make_wedge(),
}
for _mesh in MESHES.values():
    _mesh.materials.append(None)  # one slot; each object fills it with its own material

# ---------------------------------------------------------------------------
# Materials: one per Roblox material; each part's colour comes from the
# object colour (Object Info node), so thousands of parts share a few materials.
# ---------------------------------------------------------------------------


def new_material(name):
    mat = bpy.data.materials.new(name)
    mat.use_nodes = True
    nt = mat.node_tree
    nt.nodes.clear()
    out = nt.nodes.new("ShaderNodeOutputMaterial")
    info = nt.nodes.new("ShaderNodeObjectInfo")
    return mat, nt, out, info


def principled_material(name, roughness, metallic=0.0, specular=0.5, transmission=0.0, noise=0.0, coat=0.0):
    mat, nt, out, info = new_material(name)
    bsdf = nt.nodes.new("ShaderNodeBsdfPrincipled")
    bsdf.inputs["Roughness"].default_value = roughness
    bsdf.inputs["Metallic"].default_value = metallic
    bsdf.inputs["Specular IOR Level"].default_value = specular
    if transmission > 0:
        bsdf.inputs["Transmission Weight"].default_value = transmission
        bsdf.inputs["IOR"].default_value = 1.45
    if coat > 0:
        bsdf.inputs["Coat Weight"].default_value = coat
        bsdf.inputs["Coat Roughness"].default_value = 0.15
    color_socket = info.outputs["Color"]
    if noise > 0:
        # Subtle colour variation (grass, ground) so big flat areas aren't dead.
        tex = nt.nodes.new("ShaderNodeTexNoise")
        tex.inputs["Scale"].default_value = 0.08
        tex.inputs["Detail"].default_value = 6.0
        ramp = nt.nodes.new("ShaderNodeMapRange")
        ramp.inputs["To Min"].default_value = 1.0 - noise
        ramp.inputs["To Max"].default_value = 1.0 + noise * 0.5
        nt.links.new(tex.outputs["Fac"], ramp.inputs["Value"])
        mix = nt.nodes.new("ShaderNodeVectorMath")
        mix.operation = "SCALE"
        nt.links.new(info.outputs["Color"], mix.inputs[0])
        nt.links.new(ramp.outputs["Result"], mix.inputs["Scale"])
        color_socket = mix.outputs["Vector"]
        bump = nt.nodes.new("ShaderNodeBump")
        bump.inputs["Strength"].default_value = 0.15
        fine = nt.nodes.new("ShaderNodeTexNoise")
        fine.inputs["Scale"].default_value = 3.0
        nt.links.new(fine.outputs["Fac"], bump.inputs["Height"])
        nt.links.new(bump.outputs["Normal"], bsdf.inputs["Normal"])
    nt.links.new(color_socket, bsdf.inputs["Base Color"])
    # Object alpha = 1 - Roblox Transparency.
    nt.links.new(info.outputs["Alpha"], bsdf.inputs["Alpha"])
    nt.links.new(bsdf.outputs["BSDF"], out.inputs["Surface"])
    return mat


def neon_material(name, strength):
    mat, nt, out, info = new_material(name)
    emission = nt.nodes.new("ShaderNodeEmission")
    emission.inputs["Strength"].default_value = strength
    nt.links.new(info.outputs["Color"], emission.inputs["Color"])
    transparent = nt.nodes.new("ShaderNodeBsdfTransparent")
    mix = nt.nodes.new("ShaderNodeMixShader")
    nt.links.new(info.outputs["Alpha"], mix.inputs["Fac"])
    nt.links.new(transparent.outputs["BSDF"], mix.inputs[1])
    nt.links.new(emission.outputs["Emission"], mix.inputs[2])
    nt.links.new(mix.outputs["Shader"], out.inputs["Surface"])
    return mat


MATERIALS = {
    "SmoothPlastic": principled_material("SmoothPlastic", 0.32, specular=0.45, coat=0.15),
    "Plastic": principled_material("Plastic", 0.5, specular=0.4),
    "Neon": neon_material("Neon", 1.6),
    "Glass": principled_material("Glass", 0.04, specular=0.5, transmission=0.95),
    "Grass": principled_material("Grass", 0.95, specular=0.2, noise=0.12),
    "DiamondPlate": principled_material("DiamondPlate", 0.35, metallic=1.0),
    "Foil": principled_material("Foil", 0.18, metallic=1.0),
    "Metal": principled_material("Metal", 0.3, metallic=1.0),
    "Wood": principled_material("Wood", 0.7, specular=0.3, noise=0.08),
    "WoodPlanks": principled_material("WoodPlanks", 0.7, specular=0.3, noise=0.08),
    "Concrete": principled_material("Concrete", 0.9, specular=0.3, noise=0.06),
    "Slate": principled_material("Slate", 0.85, specular=0.3, noise=0.06),
    "Brick": principled_material("Brick", 0.9, specular=0.3, noise=0.06),
    "Sand": principled_material("Sand", 0.95, specular=0.2, noise=0.08),
    "Ice": principled_material("Ice", 0.1, specular=0.5, transmission=0.6),
}

# Upgraded slime is Neon in the game. Plain emission burns out to white in a
# close-up, so the blobs get a shaded, glowing material that keeps their colour.
GLOWING_SLIME = principled_material("GlowingSlime", 0.3, specular=0.45, coat=0.2)
_gs = GLOWING_SLIME.node_tree
_gs_bsdf = next(n for n in _gs.nodes if n.type == "BSDF_PRINCIPLED")
_gs_info = next(n for n in _gs.nodes if n.type == "OBJECT_INFO")
_gs.links.new(_gs_info.outputs["Color"], _gs_bsdf.inputs["Emission Color"])
_gs_bsdf.inputs["Emission Strength"].default_value = 0.35

# ---------------------------------------------------------------------------
# Parts
# ---------------------------------------------------------------------------

for i, part in enumerate(scene_data["parts"]):
    if not visible(part):
        continue
    shape = part["s"]
    mesh = MESHES.get(shape) or MESHES["Block"]
    sx, sy, sz = part["z"]
    if shape == "Ball":
        d = min(sx, sy, sz)
        sx = sy = sz = d
    elif shape == "Cylinder":
        d = min(sy, sz)
        sy = sz = d
    obj = bpy.data.objects.new(f"{part.get('n') or shape}_{i}", mesh)
    rot = rotation_from(part["r"]).to_4x4()
    # Blender local axes: X = Roblox X, Y = Roblox -Z, Z = Roblox Y.
    scale = Matrix.Diagonal((sx, sz, sy, 1.0))
    obj.matrix_world = Matrix.Translation(to_blender(part["p"])) @ rot @ scale
    c = part["c"]
    transparency = part.get("t", 0)
    obj.color = (c[0], c[1], c[2], 1.0 - transparency)
    collection.objects.link(obj)
    # The mesh is shared by thousands of parts, so the material lives on the object.
    slot = obj.material_slots[0]
    slot.link = "OBJECT"
    slot.material = MATERIALS.get(part["m"]) or MATERIALS["Plastic"]
    if part["m"] == "Neon" and part.get("n") == "Slime":
        slot.material = GLOWING_SLIME
    if part["m"] == "Neon" or transparency >= 0.5:
        obj.visible_shadow = False

# ---------------------------------------------------------------------------
# Signs (SurfaceGui text)
# ---------------------------------------------------------------------------

font = None
if args.font and os.path.exists(args.font):
    font = bpy.data.fonts.load(args.font)

FACES = {
    # face: (normal, text right, text up) in Roblox part-local axes
    "Front": ((0, 0, -1), (-1, 0, 0), (0, 1, 0)),
    "Back": ((0, 0, 1), (1, 0, 0), (0, 1, 0)),
    "Right": ((1, 0, 0), (0, 0, -1), (0, 1, 0)),
    "Left": ((-1, 0, 0), (0, 0, 1), (0, 1, 0)),
    "Top": ((0, 1, 0), (1, 0, 0), (0, 0, -1)),
    "Bottom": ((0, -1, 0), (1, 0, 0), (0, 0, 1)),
}

sign_material = bpy.data.materials.new("Sign")
sign_material.use_nodes = True
snt = sign_material.node_tree
snt.nodes.clear()
s_out = snt.nodes.new("ShaderNodeOutputMaterial")
s_info = snt.nodes.new("ShaderNodeObjectInfo")
s_bsdf = snt.nodes.new("ShaderNodeBsdfPrincipled")
s_bsdf.inputs["Roughness"].default_value = 0.4
s_bsdf.inputs["Emission Strength"].default_value = 0.6
snt.links.new(s_info.outputs["Color"], s_bsdf.inputs["Base Color"])
snt.links.new(s_info.outputs["Color"], s_bsdf.inputs["Emission Color"])
snt.links.new(s_bsdf.outputs["BSDF"], s_out.inputs["Surface"])

outline_material = bpy.data.materials.new("SignOutline")
outline_material.use_nodes = True
outline_material.node_tree.nodes["Principled BSDF"].inputs["Base Color"].default_value = (0.02, 0.015, 0.04, 1)

bpy.context.view_layer.update()
for sign in scene_data["texts"]:
    face = FACES.get(sign["face"])
    if not face or not visible(sign):
        continue
    normal, right, up = (Vector(v) for v in face)
    size = Vector(sign["z"])
    half_normal = abs(normal.x) * size.x / 2 + abs(normal.y) * size.y / 2 + abs(normal.z) * size.z / 2
    face_w = abs(right.x) * size.x + abs(right.y) * size.y + abs(right.z) * size.z
    face_h = abs(up.x) * size.x + abs(up.y) * size.y + abs(up.z) * size.z
    rot_r = Matrix(((sign["r"][0], sign["r"][1], sign["r"][2]), (sign["r"][3], sign["r"][4], sign["r"][5]), (sign["r"][6], sign["r"][7], sign["r"][8])))
    center_r = Vector(sign["p"]) + rot_r @ (normal * (half_normal + 0.03))
    right_w = C @ (rot_r @ right)
    up_w = C @ (rot_r @ up)
    normal_w = C @ (rot_r @ normal)

    curve = bpy.data.curves.new(f"Sign_{sign['text']}", type="FONT")
    curve.body = sign["text"]
    curve.align_x = "CENTER"
    curve.align_y = "CENTER"
    curve.extrude = 0.02
    if font:
        curve.font = font
    obj = bpy.data.objects.new(curve.name, curve)
    collection.objects.link(obj)
    obj.data.materials.append(sign_material)
    c = sign["c"]
    obj.color = (c[0], c[1], c[2], 1)
    bpy.context.view_layer.update()
    dims = obj.dimensions
    if dims.x <= 0 or dims.y <= 0:
        continue
    fit = min(face_w * 0.86 / dims.x, face_h * 0.62 / dims.y)
    basis = Matrix((right_w, up_w, normal_w)).transposed().to_4x4()
    obj.matrix_world = Matrix.Translation(to_blender(center_r)) @ basis @ Matrix.Scale(fit, 4)

# ---------------------------------------------------------------------------
# World, sun and render settings
# ---------------------------------------------------------------------------

SKY_TOP = (0.22, 0.48, 0.95)
SKY_HORIZON = (0.72, 0.86, 1.0)

world = bpy.data.worlds.new("Sky")
scene.world = world
world.use_nodes = True
wnt = world.node_tree
wnt.nodes.clear()
w_out = wnt.nodes.new("ShaderNodeOutputWorld")
coords = wnt.nodes.new("ShaderNodeTexCoord")
separate = wnt.nodes.new("ShaderNodeSeparateXYZ")
wnt.links.new(coords.outputs["Generated"], separate.inputs["Vector"])
ramp = wnt.nodes.new("ShaderNodeValToRGB")
ramp.color_ramp.elements[0].position = 0.0
ramp.color_ramp.elements[0].color = (*SKY_HORIZON, 1)
ramp.color_ramp.elements[1].position = 0.55
ramp.color_ramp.elements[1].color = (*SKY_TOP, 1)
wnt.links.new(separate.outputs["Z"], ramp.inputs["Fac"])
background = wnt.nodes.new("ShaderNodeBackground")
background.inputs["Strength"].default_value = 1.0
wnt.links.new(ramp.outputs["Color"], background.inputs["Color"])
# The camera sees the bright sky; the scene is lit by a dimmer version so the
# sun still casts clear shadows.
fill = wnt.nodes.new("ShaderNodeBackground")
fill.inputs["Color"].default_value = (0.55, 0.7, 1.0, 1)
fill.inputs["Strength"].default_value = 0.45
light_path = wnt.nodes.new("ShaderNodeLightPath")
sky_mix = wnt.nodes.new("ShaderNodeMixShader")
wnt.links.new(light_path.outputs["Is Camera Ray"], sky_mix.inputs["Fac"])
wnt.links.new(fill.outputs["Background"], sky_mix.inputs[1])
wnt.links.new(background.outputs["Background"], sky_mix.inputs[2])
wnt.links.new(sky_mix.outputs["Shader"], w_out.inputs["Surface"])

sun_data = bpy.data.lights.new("Sun", type="SUN")
sun_data.energy = 4.2
sun_data.angle = math.radians(2.5)
sun_data.color = (1.0, 0.96, 0.9)
sun = bpy.data.objects.new("Sun", sun_data)
collection.objects.link(sun)
sun.rotation_euler = (math.radians(42), 0, math.radians(-38))

scene.render.engine = "CYCLES"
scene.cycles.device = "CPU"
scene.cycles.samples = args.samples
scene.cycles.use_adaptive_sampling = True
scene.cycles.use_denoising = True
scene.cycles.max_bounces = 6
scene.cycles.diffuse_bounces = 2
scene.cycles.glossy_bounces = 2
scene.cycles.transmission_bounces = 6
scene.cycles.transparent_max_bounces = 8
scene.cycles.caustics_reflective = False
scene.cycles.caustics_refractive = False
scene.render.resolution_x = width
scene.render.resolution_y = height
scene.render.resolution_percentage = 100
scene.render.film_transparent = False
scene.render.image_settings.file_format = "PNG"
scene.render.image_settings.color_mode = "RGB"
# Standard keeps Roblox's bright, saturated colours (AgX/Filmic wash them out).
scene.view_settings.view_transform = "Standard"
try:
    scene.view_settings.look = "Medium High Contrast"
except TypeError:
    pass
scene.view_settings.exposure = -0.4

# ---------------------------------------------------------------------------
# Camera
# ---------------------------------------------------------------------------

cam_data = bpy.data.cameras.new("Camera")
camera = bpy.data.objects.new("Camera", cam_data)
collection.objects.link(camera)
scene.camera = camera


def aim(position, target, lens):
    camera.location = position
    direction = Vector(target) - Vector(position)
    camera.rotation_euler = direction.to_track_quat("-Z", "Y").to_euler()
    cam_data.lens = lens
    cam_data.clip_start = 0.5
    cam_data.clip_end = 4000


shot = args.shot
aim(plot_point("Plot1", cam_from), plot_point("Plot1", cam_to), cam_lens)

# Floating "+$" texts (BillboardGuis in the game): outlined text that faces
# the camera.
bpy.context.view_layer.update()
float_material = bpy.data.materials.new("Float")
float_material.use_nodes = True
fnt = float_material.node_tree
fnt.nodes.clear()
f_out = fnt.nodes.new("ShaderNodeOutputMaterial")
f_info = fnt.nodes.new("ShaderNodeObjectInfo")
f_emit = fnt.nodes.new("ShaderNodeEmission")
f_emit.inputs["Strength"].default_value = 1.0
fnt.links.new(f_info.outputs["Color"], f_emit.inputs["Color"])
fnt.links.new(f_emit.outputs["Emission"], f_out.inputs["Surface"])
facing = camera.matrix_world.to_3x3().to_4x4()
for label in scene_data.get("floats", []):
    if not visible(label):
        continue
    for layer, offset, color in ((0, 0.0, label["c"]), (1, 0.05, (0.02, 0.05, 0.03))):
        curve = bpy.data.curves.new(f"Float_{label['text']}_{layer}", type="FONT")
        curve.body = label["text"]
        curve.align_x = "CENTER"
        curve.align_y = "CENTER"
        curve.offset = offset
        if font:
            curve.font = font
        obj = bpy.data.objects.new(curve.name, curve)
        collection.objects.link(obj)
        obj.data.materials.append(float_material)
        obj.color = (color[0], color[1], color[2], 1)
        obj.visible_shadow = False
        bpy.context.view_layer.update()
        fit = label["size"] / max(obj.dimensions.x, 0.01)
        # The dark copy sits just behind the coloured text, a little lower,
        # like the game's text stroke.
        back = facing @ Vector((0.05 * fit * layer, -0.07 * fit * layer, -0.05 * layer))
        obj.matrix_world = Matrix.Translation(to_blender(label["p"]) + back) @ facing @ Matrix.Scale(fit, 4)

# ---------------------------------------------------------------------------
# Compositor: soft bloom for neon (like Roblox's Bloom) and distance haze
# (like Roblox's Atmosphere).
# ---------------------------------------------------------------------------

scene.view_layers[0].use_pass_mist = True
scene.world.mist_settings.start = 400 if shot in ("icon", "mascot") else 160
scene.world.mist_settings.depth = 900
scene.world.mist_settings.falloff = "QUADRATIC"

scene.use_nodes = True
cnt = scene.node_tree
cnt.nodes.clear()
layers = cnt.nodes.new("CompositorNodeRLayers")
haze = cnt.nodes.new("CompositorNodeMixRGB")
haze.blend_type = "MIX"
haze.inputs[2].default_value = (*SKY_HORIZON, 1)
haze_strength = cnt.nodes.new("CompositorNodeMath")
haze_strength.operation = "MULTIPLY"
haze_strength.inputs[1].default_value = 0.4
cnt.links.new(layers.outputs["Mist"], haze_strength.inputs[0])
cnt.links.new(haze_strength.outputs["Value"], haze.inputs["Fac"])
cnt.links.new(layers.outputs["Image"], haze.inputs[1])
glare = cnt.nodes.new("CompositorNodeGlare")
glare.glare_type = "FOG_GLOW"
glare.quality = "HIGH"
glare.threshold = 0.9
glare.size = 7
glare.mix = -0.35
cnt.links.new(haze.outputs["Image"], glare.inputs["Image"])
composite = cnt.nodes.new("CompositorNodeComposite")
cnt.links.new(glare.outputs["Image"], composite.inputs["Image"])

os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
scene.render.filepath = os.path.abspath(args.out)
bpy.ops.render.render(write_still=True)
print(f"Rendered {shot} to {args.out}")
