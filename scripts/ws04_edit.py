"""Create original 1080p24 ProRes footage and a trimmed, dissolved edit on macOS."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

SWIFT = r"""
import AVFoundation
import CoreGraphics

let width = 1920, height = 1080
func time(_ n: Int) -> CMTime { CMTime(value: Int64(n), timescale: 24) }
func url(_ name: String) -> URL { URL(fileURLWithPath: name + ".mov") }
let attributes = [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                  kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height]
func shoot(_ name: String, _ dusk: Bool) throws {
    let writer = try AVAssetWriter(outputURL: url(name), fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.proRes422, AVVideoWidthKey: width, AVVideoHeightKey: height])
    let adapter = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: attributes)
    writer.add(input)
    guard writer.startWriting() else { throw writer.error! }
    writer.startSession(atSourceTime: .zero)
    for index in 0..<48 {
        while !input.isReadyForMoreMediaData {
            if let error = writer.error { throw error }
            Thread.sleep(forTimeInterval: 0.005)
        }
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, adapter.pixelBufferPool!, &buffer) == 0 else {
            fatalError("pixel buffer allocation failed")
        }
        let frame = buffer!
        CVPixelBufferLockBaseAddress(frame, [])
        let canvas = CGContext(data: CVPixelBufferGetBaseAddress(frame), width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(frame),
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue |
                CGBitmapInfo.byteOrder32Little.rawValue)!
        canvas.setFillColor(red: dusk ? 0.82 : 0.05, green: 0.32, blue: dusk ? 0.12 : 0.78, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: width, height: height))
        canvas.setFillColor(red: 1, green: 0.9, blue: 0.52, alpha: 1)
        canvas.fillEllipse(in: CGRect(x: 150 + index * 27, y: 550 - index * 5, width: 240, height: 240))
        for ridge in 0..<3 {
            canvas.setFillColor(red: 0.03, green: CGFloat(0.24 - Double(ridge) * 0.06), blue: 0.19, alpha: 1)
            canvas.move(to: .zero)
            for x in stride(from: 0, through: width, by: 32) {
                let wave = sin(Double(x + index * (ridge + 1) * 4) / 210 + Double(ridge))
                canvas.addLine(to: CGPoint(x: CGFloat(x), y: CGFloat(400 - ridge * 105) + 72 * wave))
            }
            canvas.addLine(to: CGPoint(x: width, y: 0))
            canvas.fillPath()
        }
        CVPixelBufferUnlockBaseAddress(frame, [])
        guard adapter.append(frame, withPresentationTime: time(index)) else { throw writer.error! }
    }
    input.markAsFinished()
    let done = DispatchSemaphore(value: 0)
    writer.finishWriting { done.signal() }
    done.wait()
    if let error = writer.error { throw error }
}
func verify(_ name: String, _ count: Int) throws {
    let asset = AVURLAsset(url: url(name))
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: asset.tracks(withMediaType: .video).first!, outputSettings: attributes)
    reader.add(output)
    guard reader.startReading() else { throw reader.error! }
    var colors: [Int] = []
    while let sample = output.copyNextSampleBuffer() {
        precondition(CMSampleBufferGetPresentationTimeStamp(sample) == time(colors.count))
        let frame = CMSampleBufferGetImageBuffer(sample)!
        CVPixelBufferLockBaseAddress(frame, .readOnly)
        let bytes = CVPixelBufferGetBaseAddress(frame)!.assumingMemoryBound(to: UInt8.self)
        colors.append(Int(bytes[2]) - Int(bytes[0]))
        CVPixelBufferUnlockBaseAddress(frame, .readOnly)
    }
    precondition(reader.status == .completed && colors.count == count)
    if count == 60 {
        precondition(colors[0] < -80 && abs(colors[30]) < 60 && colors[59] > 80)
        print("WS04_READBACK", colors[0], colors[30], colors[59])
    }
}
try shoot("Coast", false)
try shoot("Sunset", true)
try verify("Coast", 48)
try verify("Sunset", 48)
let composition = AVMutableComposition()
let video = AVMutableVideoComposition()
video.renderSize = CGSize(width: width, height: height)
video.frameDuration = time(1)
var layers: [AVMutableVideoCompositionLayerInstruction] = []
for (index, name) in ["Coast", "Sunset"].enumerated() {
    let source = AVURLAsset(url: url(name))
    let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!
    try track.insertTimeRange(CMTimeRange(start: time(6), duration: time(36)),
        of: source.tracks(withMediaType: .video).first!, at: time(index * 24))
    layers.append(AVMutableVideoCompositionLayerInstruction(assetTrack: track))
}
layers[0].setOpacityRamp(fromStartOpacity: 1, toEndOpacity: 0, timeRange: CMTimeRange(start: time(24), duration: time(12)))
let instruction = AVMutableVideoCompositionInstruction()
instruction.timeRange = CMTimeRange(start: .zero, duration: time(60))
instruction.layerInstructions = layers
video.instructions = [instruction]
let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleProRes422LPCM)!
export.outputURL = url("Edit")
export.outputFileType = .mov
export.videoComposition = video
let done = DispatchSemaphore(value: 0)
export.exportAsynchronously { done.signal() }
done.wait()
guard export.status == .completed else { throw export.error! }
try verify("Edit", 60)
"""


def timeline(directory):
    root = ET.Element("fcpxml", version="1.10")
    resources = ET.SubElement(root, "resources")
    ET.SubElement(resources, "format", id="r1", name="FFVideoFormat1080p24",
                  frameDuration="1/24s", width="1920", height="1080")
    for index, name in enumerate(("Coast", "Sunset"), 2):
        asset = ET.SubElement(resources, "asset", id=f"r{index}", name=name, start="0s",
                              duration="2s", hasVideo="1", format="r1")
        ET.SubElement(asset, "media-rep", kind="original-media", src=(directory / f"{name}.mov").as_uri())
    project = ET.SubElement(ET.SubElement(ET.SubElement(root, "library"), "event", name="Coast"),
                            "project", name="Coast cuts")
    sequence = ET.SubElement(project, "sequence", duration="60/24s", format="r1", tcStart="0s", tcFormat="NDF")
    spine = ET.SubElement(sequence, "spine")
    for index in range(2):
        ET.SubElement(spine, "asset-clip", ref=f"r{index + 2}", offset=f"{index * 30}/24s",
                      start=f"{6 + index * 6}/24s", duration="30/24s")
    ET.indent(root)
    (directory / "Cuts.fcpxml").write_text('<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE fcpxml>\n'
                                           + ET.tostring(root, encoding="unicode"))


def edit_in_blender(directory):
    import bpy

    scene = bpy.context.scene
    render = scene.render
    render.resolution_x = 1920
    render.resolution_y = 1080
    render.resolution_percentage = 100
    render.fps = 24
    render.use_sequencer = True
    scene.frame_start, scene.frame_end = 1, 60
    editor = scene.sequence_editor_create()
    strips = editor.strips if hasattr(editor, "strips") else editor.sequences
    clips = []
    for index, name in enumerate(("Coast", "Sunset")):
        clip = strips.new_movie(name, str(directory / f"{name}.mov"), index + 1, 1 + index * 24 - 6)
        if clip.frame_duration != 48:
            raise ValueError("unexpected source duration")
        clip.frame_offset_start = 6
        clip.frame_offset_end = 6
        clips.append(clip)
    inputs = {"input1": clips[0], "input2": clips[1]} if hasattr(editor, "strips") else {
        "seq1": clips[0], "seq2": clips[1]}
    strips.new_effect("Dissolve", "CROSS", 3, 25, frame_end=37, **inputs)
    project = directory / "Coast.blend"
    if project.exists():
        raise FileExistsError(project)
    render.image_settings.file_format = "PNG"
    render.filepath = "//Preview.png"
    bpy.ops.wm.save_as_mainfile(filepath=str(project))
    # Save relative movie references so the test footage and project can move together.
    for clip in clips:
        clip.filepath = "//" + Path(clip.filepath).name
    bpy.context.preferences.filepaths.save_version = 0
    bpy.ops.wm.save_as_mainfile(filepath=str(project), relative_remap=False)

    def preview():
        result = []
        for frame in (1, 31, 60):
            bpy.context.scene.frame_set(frame)
            bpy.ops.render.render(write_still=True)
            image = bpy.data.images.load(str(directory / "Preview.png"))
            import numpy as np
            pixels = np.empty(len(image.pixels), dtype=np.float32)
            image.pixels.foreach_get(pixels)
            bpy.data.images.remove(image)
            result.append(hashlib.sha256(pixels).hexdigest())
        return result

    original = preview()
    bpy.ops.wm.open_mainfile(filepath=str(project))
    if preview() != original or len(set(original)) != 3:
        raise ValueError("reopened edit changed or repeated its previews")
    render = bpy.context.scene.render
    render.image_settings.file_format = "FFMPEG"
    render.ffmpeg.format = "MPEG4"
    render.ffmpeg.codec = "H264"
    render.filepath = str(directory / "Blender.mp4")
    bpy.ops.render.render(animation=True)
    output = directory / "Blender.mp4"
    if not output.is_file():
        raise ValueError("missing Blender export")
    editor = bpy.context.scene.sequence_editor
    strips = editor.strips if hasattr(editor, "strips") else editor.sequences
    decoded = strips.new_movie("Readback", str(output), 4, 1)
    if decoded.frame_duration != 60:
        raise ValueError("unexpected Blender export duration")
    print("WS04_BLENDER", bpy.app.version_string, original, decoded.frame_duration)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("directory", type=Path)
    parser.add_argument("--blender", type=Path)
    parser.add_argument("--existing", action="store_true", help="run Blender against previously generated footage")
    args = parser.parse_args()
    directory = args.directory.resolve()
    if args.existing and not args.blender:
        parser.error("--existing requires --blender")
    if args.existing:
        for name in ("Coast.blend", "Preview.png", "Blender.mp4"):
            target = directory / name
            if target.exists() or target.is_symlink():
                parser.error(f"refusing to replace {name}")
        if not all((directory / name).is_file() and not (directory / name).is_symlink()
                   for name in ("Coast.mov", "Sunset.mov")):
            parser.error("two generated movies required")
    else:
        directory.mkdir()
        with tempfile.TemporaryDirectory() as cache:
            result = subprocess.run(["xcrun", "swift", "-module-cache-path", cache, "-"],
                                    input=SWIFT, text=True, cwd=directory, stdout=subprocess.PIPE, check=True, timeout=150)
        print(result.stdout)
        if "WS04_READBACK" not in result.stdout:
            raise RuntimeError("missing decoded frame evidence")
        timeline(directory)
    if args.blender:
        subprocess.run([str(args.blender.resolve()), "-b", "-t", "4", "--factory-startup",
                        "--python-exit-code", "1", "-P", str(Path(__file__).resolve()), "--", str(directory)],
                       cwd=directory, timeout=180, check=True)
    hashes = {path.name: hashlib.sha256(path.read_bytes()).hexdigest()
              for path in directory.iterdir() if path.name in {
                  "Coast.mov", "Sunset.mov", "Edit.mov", "Cuts.fcpxml", "Preview.png", "Coast.blend", "Blender.mp4"}
              and path.is_file() and not path.is_symlink()}
    print(json.dumps(hashes))


if __name__ == "__main__":
    if "bpy" in sys.modules:
        edit_in_blender(Path(sys.argv[-1]))
    else:
        main()
