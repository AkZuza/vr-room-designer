extends Control
## Step 1 of the VR Room Designer: show the laptop webcam as a live backdrop.
##
## Verified working on: Godot 4.7.2, Arch Linux, Logitech C270 (/dev/video0).
## The Linux camera backend exposes this feed as a single RGB image, so a plain
## CameraTexture -> TextureRect is enough (no YCbCr conversion shader needed).
##
## Controls:
##   Esc  quit
##   Space  toggle the camera feed on/off
##   C  cycle to the next camera feed (if more than one is present)

const PREFERRED_WIDTH := 640
const PREFERRED_HEIGHT := 480

var _feed: CameraFeed
var _feed_index := 0
var _cam_tex: CameraTexture
var _backdrop: TextureRect
var _status: Label
var _active := false


func _ready() -> void:
	_build_ui()
	# The camera server enumerates devices asynchronously; ask it to start and
	# then poll a few times before giving up. (We intentionally do NOT connect to
	# camera_feed_added/removed: those signals fire on the capture thread, so
	# touching scene nodes from them triggers cross-thread errors.)
	CameraServer.set_monitoring_feeds(true)
	_try_start_camera()


func _build_ui() -> void:
	_backdrop = TextureRect.new()
	_backdrop.set_anchors_preset(Control.PRESET_FULL_RECT)
	_backdrop.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	# COVERED fills the window, cropping overflow, so the feed never letterboxes.
	_backdrop.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	# A webcam shows you a mirror image; flip horizontally so it feels natural.
	_backdrop.flip_h = true
	add_child(_backdrop)

	var panel := PanelContainer.new()
	panel.set_anchors_preset(Control.PRESET_TOP_LEFT)
	panel.position = Vector2(16, 16)
	panel.modulate = Color(1, 1, 1, 0.85)
	add_child(panel)

	_status = Label.new()
	_status.text = "Starting camera..."
	_status.add_theme_color_override("font_color", Color.WHITE)
	_status.add_theme_constant_override("outline_size", 4)
	_status.add_theme_color_override("font_outline_color", Color.BLACK)
	panel.add_child(_status)


func _try_start_camera(retries: int = 10) -> void:
	var count := CameraServer.get_feed_count()
	if count == 0:
		if retries > 0:
			await get_tree().create_timer(0.3).timeout
			_try_start_camera(retries - 1)
		else:
			_set_status("No camera found.\nIs a webcam connected and not in use by another app?")
		return
	_open_feed(clampi(_feed_index, 0, count - 1))


func _open_feed(index: int) -> void:
	# Deactivate any previous feed cleanly.
	if _feed != null:
		_feed.set_active(false)

	_feed_index = index
	_feed = CameraServer.get_feed(index)
	if _feed == null:
		_set_status("Could not open camera feed %d." % index)
		return

	var fmt_index := _pick_format(_feed)
	# Godot 4.7 requires a format to be set before the feed can be activated.
	_feed.set_format(fmt_index, {})
	_feed.set_active(true)
	_active = true

	_cam_tex = CameraTexture.new()
	_cam_tex.camera_feed_id = _feed.get_id()
	# FEED_RGBA_IMAGE (== 0) is the single RGB plane this backend fills.
	_cam_tex.which_feed = CameraServer.FEED_RGBA_IMAGE
	_backdrop.texture = _cam_tex

	var fmts := _feed.get_formats()
	var f: Dictionary = fmts[fmt_index] if fmt_index < fmts.size() else {}
	_set_status("Camera: %s\nFeed %d/%d  |  %sx%s\nSpace: toggle   C: next cam   Esc: quit" % [
		_feed.get_name(), index + 1, CameraServer.get_feed_count(),
		str(f.get("width", "?")), str(f.get("height", "?"))])


## Choose a format near our preferred resolution with the highest frame rate.
func _pick_format(feed: CameraFeed) -> int:
	var formats := feed.get_formats()
	if formats.is_empty():
		return 0
	var best := -1
	var best_fps := -1.0
	for i in range(formats.size()):
		var f: Dictionary = formats[i]
		if int(f.get("width", 0)) == PREFERRED_WIDTH and int(f.get("height", 0)) == PREFERRED_HEIGHT:
			var fps := float(f.get("frame_denominator", 1)) / float(f.get("frame_numerator", 1))
			if fps > best_fps:
				best_fps = fps
				best = i
	return best if best >= 0 else 0


func _set_status(text: String) -> void:
	if _status != null:
		_status.text = text


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		match event.keycode:
			KEY_ESCAPE:
				get_tree().quit()
			KEY_SPACE:
				_toggle_feed()
			KEY_C:
				_cycle_feed()


func _toggle_feed() -> void:
	if _feed == null:
		return
	_active = not _active
	_feed.set_active(_active)
	_backdrop.visible = _active


func _cycle_feed() -> void:
	var count := CameraServer.get_feed_count()
	if count <= 1:
		return
	_open_feed((_feed_index + 1) % count)


func _exit_tree() -> void:
	if _feed != null:
		_feed.set_active(false)
