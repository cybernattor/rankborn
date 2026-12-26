extends CanvasLayer

## HUD оружия: прицел в точке прицеливания, патроны, индикатор перезарядки, hit marker.
## Подключается к WeaponManager, а не напрямую к оружию.

@onready var crosshair: Control = $UILayer/Crosshair
@onready var cross_top: ColorRect = $UILayer/Crosshair/CrossTop
@onready var cross_bottom: ColorRect = $UILayer/Crosshair/CrossBottom
@onready var cross_left: ColorRect = $UILayer/Crosshair/CrossLeft
@onready var cross_right: ColorRect = $UILayer/Crosshair/CrossRight
@onready var dot: Panel = $UILayer/Crosshair/Dot
@onready var ammo_label: Label = $UILayer/BottomRight/AmmoLabel
@onready var reload_bar: ProgressBar = $UILayer/BottomRight/ReloadBar
@onready var hit_marker: Control = $UILayer/HitMarker

var _weapon_manager: WeaponManager
var _player: Node3D

# Crosshair spread
const BASE_GAP := 3.0
const ARM_LENGTH := 4.0
var _current_spread := 0.0
var _target_spread := 0.0
const SPREAD_SPEED := 16.0

# Hit marker
var _hit_marker_tween: Tween

## На тач-экране патроны — сверху по центру: справа внизу стик прицела и кнопки.
const TOUCH_AMMO_MARGIN_TOP := 12.0
## Счётчик кадров (настройка «Показывать FPS»): FPS, пресет графики, рендерер и разрешение
## 3D — чтобы тестеры называли цифры вместе с условиями, а не просто «40».
var _fps_label: Label
const RENDERER_NAMES := {"mobile": "Vulkan Mobile", "forward_plus": "Vulkan Forward+", "gl_compatibility": "OpenGL (Compatibility)"}
var _touch_layout: bool = false
## Туман войны: видит ли нас кто-нибудь (VisibilityManager.is_seen) — глаз над солдатом.
var _seen_marker: SeenMarker
## Склад базы: виден только на своей базе, где он и нужен.
var _stock_label: Label
## Высота значка над ногами солдата, м.
const SEEN_MARKER_HEIGHT := 2.6
const STOCK_SIZE := Vector2(260, 24)
## Отладочные цифры мелкие и тусклые: это не часть игры.
const DEBUG_FONT_SIZE := 13
const DEBUG_COLOR := Color(1, 1, 1, 0.6)


func _ready() -> void:
	visible = false
	if reload_bar:
		reload_bar.visible = false
	if hit_marker:
		hit_marker.visible = false
	# Прицел и хитмаркер стоят не в центре экрана, а там, куда целится игрок
	# (камера сверху): позицию задаём сами, от левого верхнего угла.
	for marker: Control in [crosshair, hit_marker]:
		marker.set_anchors_preset(Control.PRESET_TOP_LEFT)
	_fps_label = Label.new()
	_fps_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_fps_label.position = Vector2(12, 8)
	_fps_label.add_theme_font_size_override("font_size", DEBUG_FONT_SIZE)
	_fps_label.add_theme_color_override("font_color", DEBUG_COLOR)
	_fps_label.add_theme_color_override("font_outline_color", Color.BLACK)
	_fps_label.add_theme_constant_override("outline_size", 3)
	$UILayer.add_child(_fps_label)
	_seen_marker = SeenMarker.new()
	$UILayer.add_child(_seen_marker)
	_stock_label = Label.new()
	_stock_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_stock_label.size = STOCK_SIZE
	_stock_label.add_theme_color_override("font_outline_color", Color.BLACK)
	_stock_label.add_theme_constant_override("outline_size", 4)
	$UILayer.add_child(_stock_label)
	NetworkManager.stock_changed.connect(_update_stock_label)
	_update_stock_label()


func _update_stock_label() -> void:
	var stock := NetworkManager.team_stock
	_stock_label.text = "" if stock.is_empty() else "Склад базы: %d обойм" % stock.clips


# Под патронами и здоровьем: на ПК — справа внизу, на таче — сверху по центру.
func _place_stock_label() -> void:
	_stock_label.visible = _player != null and _player.is_in_own_base() and not _stock_label.text.is_empty()
	var view := get_viewport().get_visible_rect().size
	if _touch_layout:
		_stock_label.position = Vector2((view.x - STOCK_SIZE.x) * 0.5, 96.0)
		_stock_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	else:
		_stock_label.position = Vector2(view.x - STOCK_SIZE.x - 20.0, view.y - 132.0)
		_stock_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT


func setup(weapon_mgr: WeaponManager) -> void:
	_weapon_manager = weapon_mgr
	visible = true
	_player = _find_player()

	# Подключаемся к текущему оружию
	_connect_weapon_signals()

	# Следим за сменой оружия
	_weapon_manager.weapon_changed.connect(_on_weapon_changed)


func _on_weapon_changed(_weapon: WeaponBase) -> void:
	_connect_weapon_signals()


func _connect_weapon_signals() -> void:
	var weapon := _get_weapon()
	if not weapon:
		return
	# Отключаем старые, подключаем новые
	if weapon.fired.is_connected(_on_fired):
		return  # уже подключены
	weapon.fired.connect(_on_fired)
	weapon.reloaded.connect(_on_reloaded)
	weapon.hit_confirmed.connect(_on_hit_confirmed)


func _get_weapon() -> WeaponBase:
	if _weapon_manager:
		return _weapon_manager.get_current_weapon()
	return null


func _process(delta: float) -> void:
	_update_touch_layout()
	_update_seen_marker()
	_place_stock_label()
	_fps_label.visible = GameSettings.show_fps or GameSettings.show_debug
	if _fps_label.visible:
		_fps_label.text = _fps_text()
	var weapon := _get_weapon()
	if not weapon:
		return

	_update_ammo()

	if weapon.is_reloading and reload_bar:
		reload_bar.visible = true
		var elapsed: float = weapon.reload_time - weapon.reload_timer.time_left
		reload_bar.value = (elapsed / weapon.reload_time) * 100.0
	elif reload_bar:
		reload_bar.visible = false

	crosshair.visible = not _player or not _player.has_method("show_aim_indicators") or _player.show_aim_indicators()
	_update_crosshair_position()
	# Динамический прицел
	_update_crosshair_spread(delta)


func _update_crosshair_position() -> void:
	if not _player or not "aim_point" in _player:
		return
	var screen_pos: Vector2 = _player.camera.unproject_position(_player.get_aim_ground())
	crosshair.position = screen_pos
	hit_marker.position = screen_pos


func _update_crosshair_spread(delta: float) -> void:
	if not _player or not cross_top:
		return

	_target_spread = _calculate_spread()

	# Экспоненциальное сглаживание: коэффициент всегда < 1, поэтому при просадке
	# FPS (delta > 1/SPREAD_SPEED) прицел не раскачивается и не улетает за экран.
	_current_spread = lerpf(_current_spread, _target_spread, 1.0 - exp(-SPREAD_SPEED * delta))
	if abs(_current_spread - _target_spread) < 0.01:
		_current_spread = _target_spread

	var gap := BASE_GAP + _current_spread

	cross_top.offset_top = -gap - ARM_LENGTH
	cross_top.offset_bottom = -gap

	cross_bottom.offset_top = gap
	cross_bottom.offset_bottom = gap + ARM_LENGTH

	cross_left.offset_left = -gap - ARM_LENGTH
	cross_left.offset_right = -gap

	cross_right.offset_left = gap
	cross_right.offset_right = gap + ARM_LENGTH


func _calculate_spread() -> float:
	if not _player:
		return 0.0

	var weapon := _get_weapon()
	if not weapon:
		return 0.0

	if not weapon is Rifle:
		return 0.0
	# Радиус конуса разброса на дальности прицела, переведённый в пиксели экрана.
	var camera: Camera3D = _player.camera
	var aim: Vector3 = _player.get_aim_ground()
	var distance: float = ((aim - _player.global_position) * Vector3(1, 0, 1)).length()
	var side: Vector3 = _player.get_aim_direction().cross(Vector3.UP).normalized()
	var edge := aim + side * distance * tan(weapon.get_spread_angle())
	var radius := camera.unproject_position(aim).distance_to(camera.unproject_position(edge))
	return maxf(0.0, radius - BASE_GAP)


func _update_touch_layout() -> void:
	var touch := GameSettings.is_touch_device()
	if touch == _touch_layout:
		return
	_touch_layout = touch
	var ammo_box: Control = $UILayer/BottomRight
	if touch:
		ammo_box.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP, Control.PRESET_MODE_KEEP_SIZE, int(TOUCH_AMMO_MARGIN_TOP))
	else:
		ammo_box.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_RIGHT, Control.PRESET_MODE_KEEP_SIZE, 20)


func _update_ammo() -> void:
	var weapon := _get_weapon()
	if not weapon or not ammo_label:
		return
	var reserve: int = weapon.reserve_ammo if weapon is Rifle else weapon.magazine_size
	ammo_label.text = "%d / %d" % [weapon.current_ammo, reserve]


func _on_fired() -> void:
	if ammo_label:
		ammo_label.modulate = Color(1, 0.8, 0.3)
		var tw := ammo_label.create_tween()
		tw.tween_property(ammo_label, "modulate", Color.WHITE, 0.15)


func _on_reloaded() -> void:
	if ammo_label:
		ammo_label.modulate = Color(0.3, 1, 0.3)
		var tw := ammo_label.create_tween()
		tw.tween_property(ammo_label, "modulate", Color.WHITE, 0.3)


func _on_hit_confirmed(is_headshot: bool, is_kill: bool) -> void:
	if not hit_marker:
		return
	if _hit_marker_tween and _hit_marker_tween.is_valid():
		_hit_marker_tween.kill()

	var color: Color
	var duration: float

	if is_kill:
		color = Color(1.0, 0.2, 0.2, 1.0)
		duration = 0.25
	elif is_headshot:
		color = Color(1.0, 0.2, 0.2, 0.9)
		duration = 0.2
	else:
		color = Color(1.0, 1.0, 1.0, 0.9)
		duration = 0.15

	for child in hit_marker.get_children():
		if child is ColorRect:
			child.color = color

	hit_marker.visible = true
	hit_marker.modulate = Color.WHITE

	_hit_marker_tween = hit_marker.create_tween()
	_hit_marker_tween.tween_interval(duration)
	_hit_marker_tween.tween_property(hit_marker, "modulate:a", 0.0, 0.05)
	_hit_marker_tween.tween_callback(func(): hit_marker.visible = false)


func _find_player() -> Node3D:
	var node: Node = self
	while node:
		if node is CharacterBody3D:
			return node
		node = node.get_parent()
	return null


func _fps_text() -> String:
	var text := "FPS %d" % Engine.get_frames_per_second()
	if not GameSettings.show_debug:
		return text
	var quality: String = GameSettings.QUALITY_NAMES[GameSettings.get_quality()]
	if GameSettings.is_auto_quality():
		quality += " (авто)"
	var method := RenderingServer.get_current_rendering_method()
	var vp := get_viewport()
	var render_size := Vector2(vp.size) * vp.scaling_3d_scale
	return "%s · %s · %s · %d×%d%s" % [text, quality, RENDERER_NAMES.get(method, method),
			render_size.x, render_size.y, " · debug" if OS.is_debug_build() else ""]


func _update_seen_marker() -> void:
	var scene := get_tree().current_scene
	var manager: Node = scene.get_node_or_null("VisibilityManager") if scene else null
	_seen_marker.visible = manager != null and _player != null
	if not _seen_marker.visible:
		return
	_seen_marker.seen = manager.is_seen
	_seen_marker.position = _player.camera.unproject_position(_player.global_position + Vector3.UP * SEEN_MARKER_HEIGHT)
