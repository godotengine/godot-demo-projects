extends Control

const CAMERA_DEACTIVATION_DELAY := 0.1
const DISPLAY_PADDING := 40.0
const BASE_VIEWPORT_WIDTH := 720.0

enum ShaderMode { RGB = 0, YCBCR_SEP = 1, YCBCR = 2 }
enum MirrorMode { AUTO = 0, MIRROR = 1, NORMAL = 2 }

@onready var camera_display := $CameraDisplay
@onready var mirror_container := $CameraDisplay/MirrorContainer
@onready var rotation_container := $CameraDisplay/MirrorContainer/RotationContainer
@onready var aspect_container := $CameraDisplay/MirrorContainer/RotationContainer/AspectContainer
@onready var camera_preview := $CameraDisplay/MirrorContainer/RotationContainer/AspectContainer/CameraPreview
@onready var camera_list := $DrawerContainer/Drawer/DrawerContent/VBoxContainer/CameraList
@onready var format_list := $DrawerContainer/Drawer/DrawerContent/VBoxContainer/FormatList
@onready var mirror_list := $DrawerContainer/Drawer/DrawerContent/VBoxContainer/MirrorList
@onready var start_or_stop_button := $DrawerContainer/Drawer/DrawerContent/VBoxContainer/ButtonContainer/StartOrStopButton
@onready var reload_button := $DrawerContainer/Drawer/DrawerContent/VBoxContainer/ButtonContainer/ReloadButton

var camera_feed: CameraFeed
var _selection_revision := 0
var _initialized := false
var _applied_format: Dictionary = {}
var _cached_formats: Array = []
var _last_feed_transform: Transform2D
var _preview_quad_texture: ImageTexture
var _texture_initialized := false
var _is_mobile := false

func _ready() -> void:
	_is_mobile = _check_is_mobile()
	_adjust_ui()
	_setup_mirror_list()
	_reload_camera_list()
	_initialized = true


func _setup_mirror_list() -> void:
	mirror_list.clear()
	mirror_list.add_item("Auto", MirrorMode.AUTO)
	mirror_list.add_item("Mirror", MirrorMode.MIRROR)
	mirror_list.add_item("Normal", MirrorMode.NORMAL)
	mirror_list.select(MirrorMode.AUTO)


func _check_is_mobile() -> bool:
	var os_name := OS.get_name()
	if os_name in ["Android", "iOS"]:
		return true
	if os_name == "Web" and DisplayServer.is_touchscreen_available():
		return true
	return false


func _adjust_ui() -> void:
	_adjust_content_scale()
	camera_display.size = camera_display.get_parent_area_size() - Vector2.ONE * DISPLAY_PADDING

	var saved_mirror_scale: Vector2 = mirror_container.scale if mirror_container else Vector2.ONE

	if mirror_container:
		mirror_container.scale = Vector2.ONE
		mirror_container.pivot_offset = mirror_container.size / 2
		mirror_container.scale = saved_mirror_scale

	if rotation_container:
		_update_rotation_container_layout(rotation_container.rotation)


func _update_rotation_container_layout(target_rotation: float) -> void:
	if not mirror_container or not rotation_container:
		return

	var display_size: Vector2 = mirror_container.size
	var is_sideways: bool = absf(sin(target_rotation)) > absf(cos(target_rotation))
	var layout_size: Vector2 = Vector2(display_size.y, display_size.x) if is_sideways else display_size

	rotation_container.rotation = 0.0
	rotation_container.set_anchors_preset(Control.PRESET_TOP_LEFT, false)
	rotation_container.size = layout_size
	rotation_container.position = (display_size - layout_size) / 2.0
	rotation_container.pivot_offset = layout_size / 2.0
	rotation_container.rotation = target_rotation


func _adjust_content_scale() -> void:
	if not _is_mobile:
		return
	var screen_size := DisplayServer.screen_get_size()
	var shorter_edge := minf(screen_size.x, screen_size.y)
	var scale_factor := shorter_edge / BASE_VIEWPORT_WIDTH
	scale_factor = clampf(scale_factor, 1.0, 3.0)
	get_tree().root.content_scale_factor = scale_factor


func _reload_camera_list() -> void:
	camera_list.clear()
	format_list.clear()

	if OS.get_name() == "Android" and "android.permission.CAMERA" not in OS.get_granted_permissions():
		reload_button.disabled = true
		var granted := OS.request_permission("CAMERA")
		while not granted:
			var result = await get_tree().on_request_permissions_result
			if result[0] == "android.permission.CAMERA":
				granted = result[1]
				break
		reload_button.disabled = false
		if not granted:
			start_or_stop_button.disabled = true
			print("CAMERA permission not granted")
			return

	if CameraServer.is_monitoring_feeds:
		CameraServer.monitoring_feeds = false
		await get_tree().process_frame

	if not CameraServer.camera_feeds_updated.is_connected(_on_camera_feeds_updated):
		CameraServer.camera_feeds_updated.connect(_on_camera_feeds_updated, ConnectFlags.CONNECT_DEFERRED)

	CameraServer.monitoring_feeds = true


func _on_camera_feeds_updated() -> void:
	var feeds := CameraServer.feeds()

	if feeds.is_empty():
		if camera_list.disabled and camera_list.item_count == 1:
			return
		_clear_selected_feed()
		camera_list.clear()
		camera_list.add_item("No cameras found")
		camera_list.disabled = true
		format_list.add_item("No formats available")
		format_list.disabled = true
		start_or_stop_button.disabled = true
		return

	var same_list: bool = feeds.size() == camera_list.item_count
	if same_list:
		for i in feeds.size():
			if camera_list.get_item_metadata(i) != feeds[i]:
				same_list = false
				break
	if not same_list:
		camera_list.clear()
		for feed: CameraFeed in feeds:
			camera_list.add_item(feed.get_name(), feed.get_id())
			camera_list.set_item_metadata(camera_list.item_count - 1, feed)

	camera_list.disabled = false
	var selected_index := feeds.find(camera_feed)
	if selected_index >= 0:
		camera_list.select(selected_index)
		return

	camera_list.select(0)
	_on_camera_list_item_selected(0)


func _clear_selected_feed() -> void:
	_selection_revision += 1
	if camera_feed:
		if camera_feed.frame_changed.is_connected(_on_frame_changed):
			camera_feed.frame_changed.disconnect(_on_frame_changed)
		if camera_feed.format_changed.is_connected(_on_camera_format_changed):
			camera_feed.format_changed.disconnect(_on_camera_format_changed)
		camera_feed.feed_is_active = false
		camera_feed = null
	_applied_format = {}
	_cached_formats = []
	format_list.clear()
	camera_preview.texture = null
	camera_preview.rotation = 0
	_texture_initialized = false
	start_or_stop_button.text = "Start"


func _on_camera_list_item_selected(index: int) -> void:
	if index < 0 or index >= camera_list.item_count:
		return
	var feed := camera_list.get_item_metadata(index) as CameraFeed
	if not feed or not CameraServer.feeds().has(feed) or feed == camera_feed:
		return

	var was_active := camera_feed != null and camera_feed.feed_is_active
	_clear_selected_feed()
	camera_feed = feed
	if was_active:
		var revision := _selection_revision
		await get_tree().create_timer(CAMERA_DEACTIVATION_DELAY).timeout
		if not _selection_is_current(revision):
			return

	camera_feed.format_changed.connect(_on_camera_format_changed, ConnectFlags.CONNECT_DEFERRED)
	await _update_format_list()


func _selection_is_current(revision: int) -> bool:
	return revision == _selection_revision and camera_feed != null and CameraServer.feeds().has(camera_feed)


func _update_format_list() -> void:
	_rebuild_format_list()
	start_or_stop_button.disabled = false
	if format_list.disabled:
		var revision := _selection_revision
		await get_tree().process_frame
		if _selection_is_current(revision):
			_start_camera_feed()
	else:
		format_list.select(0)
		await _on_format_list_item_selected(0)


func _rebuild_format_list() -> void:
	format_list.clear()
	_cached_formats = camera_feed.get_formats()
	format_list.disabled = _cached_formats.is_empty()
	if format_list.disabled:
		_cached_formats = [{}]
		format_list.add_item("Default")
	else:
		for format: Dictionary in _cached_formats:
			format_list.add_item(_get_format_item_text(format))
		format_list.select(_cached_formats.find(_applied_format))
	_texture_initialized = false


func _find_unique_format_by_size(size: Vector2i) -> int:
	if size.x <= 0 or size.y <= 0:
		return -1

	var match_index := -1
	for index in _cached_formats.size():
		var candidate: Dictionary = _cached_formats[index]
		if candidate.get("width", 0) == size.x and candidate.get("height", 0) == size.y:
			# Frame dimensions alone cannot distinguish formats with the same size.
			if match_index >= 0:
				return -1
			match_index = index
	return match_index


func _get_format_item_text(format: Dictionary) -> String:
	var width: int = format.get("width", 0)
	var height: int = format.get("height", 0)
	var format_name: String = format.get("format", "Unknown")
	var item := "%s - %dx%d" % [format_name, width, height]

	var fps := _get_fps(format)
	if fps > 0:
		if is_equal_approx(fps, roundf(fps)):
			item += " @ %dfps" % int(fps)
		else:
			item += " @ %.2ffps" % fps
	return item


func _on_camera_format_changed() -> void:
	if not camera_feed:
		return
	_rebuild_format_list()


func _on_format_list_item_selected(index: int) -> void:
	if not camera_feed or index < 0 or index >= _cached_formats.size():
		return

	_selection_revision += 1
	var revision := _selection_revision
	var was_active := camera_feed.feed_is_active
	if was_active:
		camera_feed.feed_is_active = false
		await get_tree().create_timer(CAMERA_DEACTIVATION_DELAY).timeout

	if not _selection_is_current(revision):
		return
	if not camera_feed.set_format(index, {}):
		format_list.select(_cached_formats.find(_applied_format))
		if was_active:
			_start_camera_feed()
		return
	_applied_format = _cached_formats[index]

	await get_tree().process_frame
	if _selection_is_current(revision):
		_start_camera_feed()


func _start_camera_feed() -> void:
	if not camera_feed:
		return

	_texture_initialized = false
	_last_feed_transform = Transform2D()

	if not camera_feed.frame_changed.is_connected(_on_frame_changed):
		camera_feed.frame_changed.connect(_on_frame_changed)

	camera_feed.feed_is_active = true
	start_or_stop_button.text = "Stop" if camera_feed.feed_is_active else "Start"
	if not camera_feed.feed_is_active:
		camera_preview.texture = null


func _is_mobile_web() -> bool:
	return OS.get_name() == "Web" and DisplayServer.is_touchscreen_available()


func _update_scene_transform() -> void:
	if not camera_feed or not camera_feed.feed_is_active:
		return
	if _cached_formats.is_empty():
		return

	var mat: ShaderMaterial = camera_preview.material
	if not mat:
		return

	var preview_size := _get_preview_size(mat)
	if preview_size.round().x <= 0 or preview_size.round().y <= 0:
		return

	var should_mirror: bool
	match mirror_list.get_selected_id():
		MirrorMode.MIRROR:
			should_mirror = true
		MirrorMode.NORMAL:
			should_mirror = false
		_:  # AUTO
			var is_front_camera := camera_feed.get_position() == CameraFeed.FeedPosition.FEED_FRONT
			should_mirror = is_front_camera
	mirror_container.scale = Vector2(-1.0 if should_mirror else 1.0, 1.0)

	if OS.get_name() == "Web":
		_update_rotation_container_layout(0.0)
	else:
		var feed_rotation := camera_feed.feed_transform.get_rotation()
		_update_rotation_container_layout(feed_rotation)
	_update_preview_ratio(preview_size)


func _get_preview_size(mat: ShaderMaterial) -> Vector2:
	var datatype := camera_feed.get_datatype() as CameraFeed.FeedDataType
	match datatype:
		CameraFeed.FeedDataType.FEED_RGB:
			var texture: CameraTexture = mat.get_shader_parameter(&"rgb_texture")
			if texture:
				return texture.get_size()
		CameraFeed.FeedDataType.FEED_YCBCR_SEP:
			var texture: CameraTexture = mat.get_shader_parameter(&"y_texture")
			if texture:
				return texture.get_size()
		CameraFeed.FeedDataType.FEED_YCBCR:
			var texture: CameraTexture = mat.get_shader_parameter(&"ycbcr_texture")
			if texture:
				return texture.get_size()
	return Vector2.ZERO


func _update_preview_ratio(preview_size: Vector2) -> void:
	if preview_size.x > 0 and preview_size.y > 0:
		var ratio := preview_size.x / preview_size.y
		if not is_equal_approx(aspect_container.ratio, ratio):
			aspect_container.ratio = ratio


func _get_fps(format: Dictionary) -> float:
	var numerator: int = format.get("frame_numerator", 0)
	var denominator: int = format.get("frame_denominator", 0)
	if numerator <= 0 or denominator <= 0:
		return 0.0
	# Linux and Windows report the frame interval in seconds per frame.
	if OS.get_name() in ["Linux", "Windows"]:
		return float(denominator) / float(numerator)
	return float(numerator) / float(denominator)


func _on_frame_changed() -> void:
	if not camera_feed or not camera_feed.feed_is_active:
		return
	if _cached_formats.is_empty():
		return

	if not _texture_initialized:
		_setup_textures()
		_update_scene_transform()
	else:
		_update_preview_ratio(_get_preview_size(camera_preview.material))

	var current_transform := camera_feed.feed_transform
	if current_transform != _last_feed_transform:
		_last_feed_transform = current_transform
		_update_scene_transform()


func _setup_textures() -> void:
	var mat: ShaderMaterial = camera_preview.material
	var rgb_texture: CameraTexture = mat.get_shader_parameter(&"rgb_texture")
	var y_texture: CameraTexture = mat.get_shader_parameter(&"y_texture")
	var cbcr_texture: CameraTexture = mat.get_shader_parameter(&"cbcr_texture")
	var ycbcr_texture: CameraTexture = mat.get_shader_parameter(&"ycbcr_texture")

	rgb_texture.which_feed = CameraServer.FeedImage.FEED_RGBA_IMAGE
	y_texture.which_feed = CameraServer.FeedImage.FEED_Y_IMAGE
	cbcr_texture.which_feed = CameraServer.FeedImage.FEED_CBCR_IMAGE
	ycbcr_texture.which_feed = CameraServer.FeedImage.FEED_YCBCR_IMAGE

	var datatype := camera_feed.get_datatype() as CameraFeed.FeedDataType

	match datatype:
		CameraFeed.FeedDataType.FEED_RGB:
			rgb_texture.camera_feed_id = camera_feed.get_id()
			mat.set_shader_parameter(&"rgb_texture", rgb_texture)
			mat.set_shader_parameter(&"mode", ShaderMode.RGB)
		CameraFeed.FeedDataType.FEED_YCBCR_SEP:
			y_texture.camera_feed_id = camera_feed.get_id()
			cbcr_texture.camera_feed_id = camera_feed.get_id()
			mat.set_shader_parameter(&"y_texture", y_texture)
			mat.set_shader_parameter(&"cbcr_texture", cbcr_texture)
			mat.set_shader_parameter(&"mode", ShaderMode.YCBCR_SEP)
		CameraFeed.FeedDataType.FEED_YCBCR:
			ycbcr_texture.camera_feed_id = camera_feed.get_id()
			mat.set_shader_parameter(&"ycbcr_texture", ycbcr_texture)
			mat.set_shader_parameter(&"mode", ShaderMode.YCBCR)
		_:
			print("Skip formats that are not supported.")
			return

	if not format_list.disabled and format_list.selected < 0:
		var index := _find_unique_format_by_size(Vector2i(_get_preview_size(mat)))
		if index >= 0:
			_applied_format = _cached_formats[index]
			format_list.select(index)

	if not _preview_quad_texture:
		var image := Image.create_empty(1, 1, false, Image.FORMAT_RGBA8)
		image.fill(Color.WHITE)
		_preview_quad_texture = ImageTexture.create_from_image(image)
	camera_preview.texture = _preview_quad_texture

	_texture_initialized = true


func _on_start_or_stop_button_pressed() -> void:
	if camera_feed and camera_feed.feed_is_active:
		camera_feed.feed_is_active = false
		camera_preview.texture = null
		camera_preview.rotation = 0
		_texture_initialized = false
		start_or_stop_button.text = "Start"
	else:
		_start_camera_feed()


func _on_reload_button_pressed() -> void:
	_clear_selected_feed()
	_reload_camera_list()


func _on_mirror_list_item_selected(_index: int) -> void:
	_update_scene_transform()


func _notification(what: int) -> void:
	if not _initialized:
		return
	match what:
		NOTIFICATION_RESIZED, NOTIFICATION_WM_SIZE_CHANGED:
			_adjust_ui()
			_update_scene_transform()


func _exit_tree() -> void:
	if camera_feed and camera_feed.format_changed.is_connected(_on_camera_format_changed):
		camera_feed.format_changed.disconnect(_on_camera_format_changed)
	if camera_feed and camera_feed.feed_is_active:
		camera_feed.feed_is_active = false
