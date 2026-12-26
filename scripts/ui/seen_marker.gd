class_name SeenMarker
extends Control

## Значок над головой своего солдата: видит ли нас кто-нибудь (туман войны).
## «Видят» — яркий красный глаз, «скрыт» — тусклый перечёркнутый: заметен должен быть
## только тревожный случай.

const HALF_WIDTH := 13.0
const HALF_HEIGHT := 7.0
const SEEN_COLOR := Color(1.0, 0.35, 0.25)
const HIDDEN_COLOR := Color(1.0, 1.0, 1.0, 0.4)
const OUTLINE_COLOR := Color(0, 0, 0, 0.7)

var seen: bool = false:
	set(value):
		if seen == value:
			return
		seen = value
		queue_redraw()


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE


func _draw() -> void:
	# Веки — две дуги-параболы, зрачок — точка; тёмная подложка держит контраст на траве и песке.
	var lids := PackedVector2Array()
	for i in 17:
		var t := i / 8.0 - 1.0
		lids.append(Vector2(t * HALF_WIDTH, -HALF_HEIGHT * (1.0 - t * t)))
	for i in range(15, -1, -1):
		var t := i / 8.0 - 1.0
		lids.append(Vector2(t * HALF_WIDTH, HALF_HEIGHT * (1.0 - t * t)))
	var color := SEEN_COLOR if seen else HIDDEN_COLOR
	var outline := Color(OUTLINE_COLOR, OUTLINE_COLOR.a * color.a)
	draw_polyline(lids, outline, 5.0, true)
	draw_polyline(lids, color, 2.0, true)
	draw_circle(Vector2.ZERO, 3.5, color)
	if not seen:
		var from := Vector2(-HALF_WIDTH, HALF_HEIGHT)
		draw_line(from, -from, outline, 5.0, true)
		draw_line(from, -from, color, 2.0, true)
