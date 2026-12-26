class_name WarState
extends RefCounted

## Состояние войны — всё, что должно пережить перезапуск матча. Единственный владелец —
## хост (NetworkManager.war). Склад, точки и постройки добавляются сюда разделами, а не
## лежат переменными в узлах: иначе сохранение придётся собирать по всей сцене.
##
## Новый раздел: поле здесь, строка в to_dict() и from_dict(), проверка в
## tests/war_state_check.gd. JSON не различает int и float и делает ключи словарей
## строками — from_dict() обязан приводить типы обратно.

## Версия формата сохранения: поднимать при несовместимых изменениях.
const VERSION := 1

## Две стороны войны: 0 — база на севере карты, 1 — на юге.
const TEAM_COUNT := 2
const TEAM_NAMES: Array[String] = ["Север", "Юг"]
## Цвет формы и флага базы: сверху своих и чужих различают только по нему.
const TEAM_COLORS: Array[Color] = [Color(0.22, 0.38, 0.58), Color(0.62, 0.27, 0.20)]
## Мест возрождения на базе: всё лобби (MAX_CLIENTS + 1). Стороны закрепляются за
## игроками, поэтому на одной могут собраться все.
const TEAM_SLOTS := 7
## Запас склада в начале войны, обойм.
const START_CLIPS := 30
## Сколько обойм боец берёт со склада сверх бесплатного минимума.
const MAX_EXTRA_CLIPS := 2

## Номер войны: после победы мир сбрасывается и начинается следующая.
var war_number: int = 1
## Склады баз, по одному на сторону: {"clips": int}.
var stocks: Array[Dictionary] = [{"clips": START_CLIPS}, {"clips": START_CLIPS}]
## Кто за какую сторону воюет: ключ игрока → сторона. Как в Foxhole — до конца войны.
var sides: Dictionary = {}


## Сторона игрока: закреплённая за ним раньше, иначе fallback — и она закрепляется.
## Пустой ключ — игрока не опознать, запоминать нечего.
func assign_side(key: String, fallback: int) -> int:
	if key.is_empty():
		return fallback
	if not sides.has(key):
		sides[key] = fallback
	return sides[key]


## Выдать обоймы со склада стороны: сколько просят, но не больше, чем есть.
func take_clips(team: int, wanted: int) -> int:
	var granted := clampi(wanted, 0, stocks[team].clips)
	stocks[team].clips -= granted
	return granted


func to_dict() -> Dictionary:
	return {
		"version": VERSION,
		"war_number": war_number,
		"stocks": stocks.duplicate(true),
		"sides": sides.duplicate(),
	}


## null — это не сохранение или оно другой версии: молча подставлять значения нельзя,
## иначе при следующей записи чужое или повреждённое сохранение будет затёрто.
static func from_dict(data: Variant) -> WarState:
	if not data is Dictionary or not _is_number(data.get("version")) or int(data.version) != VERSION:
		return null
	if not _is_number(data.get("war_number")) or int(data.war_number) < 1:
		return null
	var saved: Variant = data.get("stocks")
	if not saved is Array or saved.size() != TEAM_COUNT:
		return null
	var state := WarState.new()
	state.war_number = int(data.war_number)
	for team in TEAM_COUNT:
		var stock: Variant = saved[team]
		if not stock is Dictionary or not _is_number(stock.get("clips")) or int(stock.clips) < 0:
			return null
		state.stocks[team] = {"clips": int(stock.clips)}
	var saved_sides: Variant = data.get("sides")
	if not saved_sides is Dictionary:
		return null
	for key: Variant in saved_sides:
		var side: Variant = saved_sides[key]
		if not key is String or not _is_number(side) or int(side) < 0 or int(side) >= TEAM_COUNT:
			return null
		state.sides[key] = int(side)
	return state


func to_json() -> String:
	return JSON.stringify(to_dict(), "\t")


static func from_json(text: String) -> WarState:
	var json := JSON.new()
	if json.parse(text) != OK:
		return null
	return from_dict(json.data)


static func _is_number(value: Variant) -> bool:
	return value is int or value is float
