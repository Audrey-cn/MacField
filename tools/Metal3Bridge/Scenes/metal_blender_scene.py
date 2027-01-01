"""Native Apple Silicon reference only. A780 on 25G342 is paused after a BCS reset."""
import json
import math
import os
from pathlib import Path
import sys
import time

if sys.platform != "darwin" or os.uname().machine != "arm64":
    raise SystemExit("Workbench reference requires native Apple Silicon. Intel runs are paused.")

import bpy
import gpu
from mathutils import Vector


def material(name, rgb, metallic=0.0, roughness=0.45):
    mat = bpy.data.materials.new(name)
    mat.diffuse_color = (*rgb, 1)
    mat.metallic = metallic
    mat.roughness = roughness
    return mat


def finish(name, mat, bevel):
    obj = bpy.context.object
    obj.name = name
    obj.data.materials.append(mat)
    # Workbench uses the active vertex color for both the dial and the floor.
    colors = obj.data.color_attributes.new(name="Col", type="FLOAT_COLOR", domain="POINT")
    colors.data.foreach_set("color", tuple(mat.diffuse_color) * len(obj.data.vertices))
    obj.data.color_attributes.active_color_index = 0
    if bevel:
        edge = obj.modifiers.new("Rounded edge", "BEVEL")
        edge.width = bevel
        edge.segments = 5
        edge.harden_normals = True
        obj.modifiers.new("Face normals", "WEIGHTED_NORMAL")
    return obj


def disc(name, mat, radius, bottom, height, bevel):
    bpy.ops.mesh.primitive_cylinder_add(vertices=192, radius=radius, depth=height,
                                        location=(0, 0, bottom + height / 2))
    obj = finish(name, mat, bevel)
    for face in obj.data.polygons:
        face.use_smooth = abs(face.normal.z) < 0.5


def mark(name, mat, radius, angle, z, length, width):
    bpy.ops.mesh.primitive_cube_add(location=(radius * math.cos(angle), radius * math.sin(angle), z),
                                    rotation=(0, 0, angle))
    obj = bpy.context.object
    obj.scale = (length / 2, width / 2, 0.009)
    bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
    finish(name, mat, 0.004)


def build(scene):
    # A continuous floor with a linear gradient from lilac to apricot.
    bpy.ops.mesh.primitive_plane_add(size=22)
    floor = bpy.context.object
    floor.name = "Studio floor"
    floor.data.materials.append(material("Paper", (1, 1, 1)))
    color = floor.data.color_attributes.new(name="Col", type="FLOAT_COLOR", domain="POINT")
    for vertex in floor.data.vertices:
        t = (vertex.co.y + 11) / 22
        color.data[vertex.index].color = (0.21 + 0.78*t, 0.29 + 0.29*t, 0.83 - 0.72*t, 1)
    floor.data.color_attributes.active_color_index = 0

    navy = material("Ink", (0.015, 0.035, 0.085), 0.25)
    silver = material("Aluminium", (0.72, 0.8, 0.92), 0.86, 0.23)
    coral = material("Coral", (1, 0.115, 0.045), 0.35, 0.29)
    mint = material("Sea glass", (0.025, 0.76, 0.61), 0.48, 0.29)
    ivory = material("Ivory", (1, 0.91, 0.62))
    disc("Foot", navy, 1.84, 0, 0.14, 0.04)
    disc("Housing", mint, 2, 0.14, 0.56, 0.09)
    disc("Rim", silver, 1.96, 0.7, 0.1, 0.04)
    disc("Scale", navy, 1.81, 0.8, 0.07, 0.025)
    for index in range(60):
        major = index % 5 == 0
        length = 0.21 if major else 0.105
        mark("Graduation", ivory if major else silver, 1.72 - length/2,
             math.tau*index/60, 0.879, length, 0.054 if major else 0.024)
    disc("Knob base", silver, 1.37, 0.87, 0.12, 0.035)
    disc("Knob", coral, 1.29, 0.99, 0.44, 0.085)
    disc("Inset", silver, 1.08, 1.43, 0.035, 0.016)
    disc("Face", coral, 1.01, 1.465, 0.045, 0.018)
    mark("Pointer", ivory, 0.69, math.pi/3, 1.519, 0.52, 0.075)
    disc("Hub", navy, 0.21, 1.51, 0.045, 0.018)
    disc("Cap", silver, 0.16, 1.555, 0.04, 0.018)
    for index in range(3):
        disc("Indicator", ivory, 0.045, 1.51, 0.022, 0.009)
        bpy.context.object.location.x = (index - 1) * 0.17
        bpy.context.object.location.y = -0.58

    bpy.ops.object.camera_add()
    scene.camera = bpy.context.object
    scene.camera.data.type = "ORTHO"
    scene.camera.data.ortho_scale = 7.2


def main():
    args = sys.argv[sys.argv.index("--") + 1:]
    if len(args) not in (1, 2):
        raise ValueError("Expected OUTDIR [label]")
    root = Path(args[0]).resolve()
    root.mkdir(parents=True, exist_ok=True)
    if bpy.app.version not in ((4, 2, 5), (4, 5, 17)):
        raise RuntimeError(bpy.app.version_string)
    bpy.ops.wm.read_factory_settings(use_empty=True)
    system = bpy.context.preferences.system
    if hasattr(system, "gpu_backend"):
        system.gpu_backend = "METAL"
    scene = bpy.context.scene
    render = scene.render
    render.engine = "BLENDER_WORKBENCH"
    render.resolution_x, render.resolution_y, render.resolution_percentage = 1280, 960, 100
    render.image_settings.file_format = "PNG"
    render.image_settings.color_mode = "RGB"
    render.dither_intensity = 0
    scene.display.render_aa = "16"
    shading = scene.display.shading
    shading.light = "STUDIO"
    shading.color_type = "VERTEX"
    shading.show_shadows = True
    shading.show_cavity = True
    shading.show_specular_highlight = True
    build(scene)
    result = dict(version=bpy.app.version_string, engine=render.engine,
                  backend_preference=getattr(system, "gpu_backend", None),
                  label=args[1] if len(args) == 2 else "", frames=[])
    target = Vector((0, 0, 0.78))
    for index, angle in enumerate((0, 7, 0), 1):
        azimuth = math.radians(24 + angle)
        offset = Vector((10 * math.sin(azimuth), -10 * math.cos(azimuth), 9))
        scene.camera.location = target + offset
        scene.camera.rotation_euler = (-offset).to_track_quat("-Z", "Y").to_euler()
        filename = f"{index:02d}.png"
        render.filepath = str(root / filename)
        start = time.monotonic_ns()
        status = bpy.ops.render.render(write_still=True)
        elapsed = time.monotonic_ns() - start
        if "FINISHED" not in status or not (root / filename).is_file():
            raise RuntimeError(f"Render failed: {filename}")
        result["frames"].append(dict(file=filename, angle_deg=angle, elapsed_ns=elapsed))
    for field in ("backend_type", "renderer", "vendor", "version"):
        try:
            result["gpu_version" if field == "version" else field] = getattr(gpu.platform, field + "_get")()
        except (AttributeError, RuntimeError) as exc:
            result[field + "_error"] = str(exc)
    (root / "result.json").write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
