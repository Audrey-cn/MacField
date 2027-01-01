extends Node

const ORIGIN := Vector3(3.8, 3.1, 5.4)
const TARGET := Vector3(0, 0.72, 0)
const CAPTURES := {10: "initial", 19: "moved", 30: "restored"}
var output := ""
var view := SubViewport.new()
var camera := Camera3D.new()
var start_us := Time.get_ticks_usec()
var frames: Array[int] = []
var first: PackedByteArray
var moved: PackedByteArray


func piece(mesh: Mesh, position: Vector3, color: Color, metallic := 0.0) -> MeshInstance3D:
    var material := StandardMaterial3D.new()
    material.albedo_color = color
    material.metallic = metallic
    material.roughness = 0.32
    var instance := MeshInstance3D.new()
    instance.mesh = mesh
    instance.material_override = material
    instance.position = position
    view.add_child(instance)
    return instance


func cylinder(radius: float, height: float, y: float, color: Color) -> void:
    var mesh := CylinderMesh.new()
    mesh.top_radius = radius
    mesh.bottom_radius = radius
    mesh.height = height
    piece(mesh, Vector3.UP * y, color, 0.55)


func build_scene() -> void:
    var env := Environment.new()
    env.background_mode = Environment.BG_COLOR
    env.background_color = Color("162439")
    env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
    env.ambient_light_color = Color("a6c6ff")
    env.ambient_light_energy = 0.55
    var world := WorldEnvironment.new()
    world.environment = env
    view.add_child(world)

    var sun := DirectionalLight3D.new()
    sun.rotation_degrees = Vector3(-52, -35, 0)
    sun.light_color = Color("fff1d9")
    sun.shadow_enabled = true
    view.add_child(sun)
    var glow := OmniLight3D.new()
    glow.position = Vector3(0, 1.1, 0)
    glow.light_color = Color("ffb45d")
    glow.light_energy = 2.0
    glow.omni_range = 3.5
    view.add_child(glow)

    var tiles := Image.create(256, 256, false, Image.FORMAT_RGB8)
    tiles.fill(Color("354a58"))
    for row in range(8):
        for col in range(8):
            var shade := Color("91b9bb") if (row + col) % 2 == 0 else Color("507581")
            tiles.fill_rect(Rect2i(col * 32 + 1, row * 32 + 1, 30, 30), shade)
    tiles.generate_mipmaps()
    var floor_mesh := PlaneMesh.new()
    floor_mesh.size = Vector2(12, 12)
    var floor_node := piece(floor_mesh, Vector3.ZERO, Color.WHITE)
    var tile_material := floor_node.material_override as StandardMaterial3D
    tile_material.albedo_texture = ImageTexture.create_from_image(tiles)

    var brass := Color("efb867")
    var enamel := Color("154e59")
    cylinder(1.4, 0.16, 0.08, enamel)
    cylinder(1.32, 0.06, 0.19, brass)
    cylinder(0.84, 0.13, 0.285, enamel)
    cylinder(0.79, 0.055, 1.92, brass)
    var roof := CylinderMesh.new()
    roof.bottom_radius = 0.93
    roof.top_radius = 0.18
    roof.height = 0.46
    piece(roof, Vector3.UP * 2.18, enamel, 0.48)
    cylinder(0.16, 0.16, 2.49, brass)
    var curl := TorusMesh.new()
    curl.inner_radius = 0.16
    curl.outer_radius = 0.21
    piece(curl, Vector3.UP * 2.72, brass, 0.7).rotation.x = PI / 2
    var rod := BoxMesh.new()
    rod.size = Vector3(0.052, 1.6, 0.052)
    for index in range(16):
        var angle := TAU * index / 16.0
        var point := Vector3(cos(angle) * 0.74, 1.12, sin(angle) * 0.74)
        piece(rod, point, brass, 0.62).rotation.y = -angle
    var bulb := SphereMesh.new()
    bulb.radius = 0.38
    bulb.height = 1.16
    var glass := piece(bulb, Vector3.UP * 1.12, Color("ffe7b3"))
    var lamp_material := glass.material_override as StandardMaterial3D
    lamp_material.emission_enabled = true
    lamp_material.emission = Color("ff9933")


func _ready() -> void:
    for arg in OS.get_cmdline_user_args():
        if arg.begins_with("--out="):
            output = arg.trim_prefix("--out=")
    if not output.is_absolute_path() or not DirAccess.dir_exists_absolute(output):
        push_error("Expected --out=/existing/directory")
        get_tree().quit(2)
        return
    view.size = Vector2i(800, 480)
    view.own_world_3d = true
    view.render_target_update_mode = SubViewport.UPDATE_ALWAYS
    add_child(view)
    build_scene()
    view.add_child(camera)
    camera.fov = 36
    camera.look_at_from_position(ORIGIN, TARGET)
    camera.make_current()
    RenderingServer.frame_post_draw.connect(after_draw)


func after_draw() -> void:
    frames.append(Time.get_ticks_usec() - start_us)
    var frame := frames.size()
    if CAPTURES.has(frame):
        var image := view.get_texture().get_image()
        if image.is_empty() or image.save_png(output.path_join(CAPTURES[frame] + ".png")) != OK:
            push_error("Capture failed")
            get_tree().quit(3)
            return
        if frame == 10:
            first = image.get_data()
        elif frame == 19:
            moved = image.get_data()
        else:
            finish(image.get_data())
            return
    if frame >= 10 and frame < 19:
        camera.look_at_from_position(ORIGIN.rotated(Vector3.UP, (frame - 9) * 0.07), TARGET)
    elif frame == 19:
        camera.look_at_from_position(ORIGIN, TARGET)


func finish(restored: PackedByteArray) -> void:
    var device := RenderingServer.get_rendering_device()
    var report := {
        "version": Engine.get_version_info().string,
        "driver": RenderingServer.call("get_current_rendering_driver_name") if RenderingServer.has_method("get_current_rendering_driver_name") else "unavailable",
        "method": RenderingServer.call("get_current_rendering_method") if RenderingServer.has_method("get_current_rendering_method") else "unavailable",
        "device": device.get_device_name() if device else "unavailable",
        "vendor": device.get_device_vendor_name() if device else "unavailable",
        "frame_us_from_start": frames,
        "moved_changed": first != moved,
        "restored_equal": first == restored,
    }
    var file := FileAccess.open(output.path_join("result.json"), FileAccess.WRITE)
    if file == null:
        get_tree().quit(4)
        return
    file.store_string(JSON.stringify(report, "  "))
    file.close()
    get_tree().quit(0 if first != moved and first == restored else 5)
