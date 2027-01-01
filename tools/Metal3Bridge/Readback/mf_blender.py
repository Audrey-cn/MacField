"""Render an inclusive PNG frame range, then grade it in bounded batches.

blender -b --factory-startup --python-exit-code 1 --python /abs/mf_blender.py \
    -- /abs/mf-export auto color /abs/new-output 1 3

For a trusted scene, call export_frames(bpy.context.scene, ...) from Blender.
The output directory must be new. Originals stay in originals/ and graded
images in graded/. A failed batch retains its files for inspection.
"""
import os
import subprocess
import sys
from pathlib import Path

import bpy


def export_frames(scene, executable, output_dir, first, last, mode="auto", effect="color"):
    binary, root = Path(executable), Path(output_dir)
    if not binary.is_absolute() or not root.is_absolute():
        raise ValueError("Use absolute paths for mf-export and the output directory")
    if not binary.is_file() or not os.access(binary, os.X_OK):
        raise ValueError("Expected an executable mf-export")
    if mode not in ("auto", "verify", "legacy") or effect not in ("color", "mono"):
        raise ValueError("Expected auto|verify|legacy and color|mono")
    if not isinstance(first, int) or not isinstance(last, int) or first > last:
        raise ValueError("Expected an ascending inclusive integer frame range")
    render = scene.render
    if render.image_settings.file_format != "PNG" or render.use_multiview:
        raise ValueError("Select single-view PNG output in Blender")
    if scene.use_nodes and any(n.type == "OUTPUT_FILE" for n in scene.node_tree.nodes):
        raise ValueError("Disable compositor File Output nodes before exporting")

    root.mkdir()
    originals = root / "originals"
    originals.mkdir()
    inputs = []
    previous = render.filepath, render.use_file_extension
    frame, subframe = scene.frame_current, scene.frame_subframe
    try:
        render.use_file_extension = False
        for number in range(first, last + 1):
            scene.frame_set(number)
            if scene.frame_current != number:
                raise ValueError(f"Frame outside Blender range: {number}")
            path = originals / f"frame-{number:06d}.png"
            render.filepath = str(path)
            if render.filepath != str(path):
                raise ValueError("Blender truncated the output path")
            result = bpy.ops.render.render(scene=scene.name, write_still=True)
            if "FINISHED" not in result or not path.is_file():
                raise RuntimeError(f"Missing rendered PNG: {path}")
            inputs.append(path)
    finally:
        render.filepath, render.use_file_extension = previous
        scene.frame_set(frame, subframe=subframe)

    graded = root / "graded"
    # Bound the command line even with long macOS paths.
    for offset in range(0, len(inputs), 128):
        subprocess.run([binary, mode, effect, graded, *inputs[offset:offset+128]], check=True)
    outputs = [graded / f"{path.name}.{effect}.png" for path in inputs]
    for path in outputs:
        if not path.is_file():
            raise RuntimeError(f"Missing graded PNG: {path}")
    return outputs


if __name__ == "__main__":
    args = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
    if len(args) != 6:
        raise SystemExit("Expected -- /abs/mf-export MODE EFFECT /abs/new-output FIRST LAST")
    binary, mode, effect, root, first, last = args
    export_frames(bpy.context.scene, binary, root, int(first), int(last), mode, effect)
