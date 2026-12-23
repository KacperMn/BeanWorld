@tool
class_name ContentFootprint
extends RefCounted
## The ground a content item (a tree, a house) occupies, and what it does there. This is how
## contents affect the terrain and its decorators without either knowing the other: contents
## publish footprints through WorldContents, the terrain reads them (get_footprints()) and
## rebuilds what they touch when they change (footprints_changed).
## Read-only once published, so workers may read it.

## What a footprint does to the area it covers. Combine as bit flags.
enum Effect {
	CLEAR_DECORATORS = 1, ## No grass (or other decorators) inside.
	FLATTEN = 2, ## The ground is levelled to flatten_height inside, blending back outside.
	BLOCK_CONTENTS = 4, ## Generated contents (e.g. trees) don't grow inside.
}

enum Shape {CIRCLE, RECTANGLE}

## Stable id of the content item this belongs to (see WorldContents.remove()).
var id: String = ""
var effects: int = Effect.CLEAR_DECORATORS
var shape: Shape = Shape.CIRCLE
var center: Vector2 = Vector2.ZERO ## In the world's space (GameWorld's local XZ).
var radius: float = 0.0 ## Shape.CIRCLE.
var half_size: Vector2 = Vector2.ZERO ## Shape.RECTANGLE: half its sides, before turning.
var angle: float = 0.0 ## Shape.RECTANGLE: turn about the vertical axis, radians.
var flatten_height: float = 0.0 ## Effect.FLATTEN: ground height inside, metres.
## Effect.FLATTEN: the ground blends back to its own height over this many metres outside.
var flatten_falloff: float = 4.0


static func circle(item_id: String, at: Vector2, circle_radius: float, footprint_effects: int) -> ContentFootprint:
	var footprint: ContentFootprint = ContentFootprint.new()
	footprint.id = item_id
	footprint.center = at
	footprint.radius = circle_radius
	footprint.effects = footprint_effects
	return footprint


static func rectangle(item_id: String, at: Vector2, size: Vector2, turn: float,
		footprint_effects: int) -> ContentFootprint:
	var footprint: ContentFootprint = ContentFootprint.new()
	footprint.id = item_id
	footprint.shape = Shape.RECTANGLE
	footprint.center = at
	footprint.half_size = size * 0.5
	footprint.angle = turn
	footprint.effects = footprint_effects
	return footprint


func has_effect(effect: int) -> bool:
	return effects & effect != 0


## Distance from `point` to the shape's edge: negative inside.
func signed_distance(point: Vector2) -> float:
	var offset: Vector2 = point - center
	if shape == Shape.CIRCLE:
		return offset.length() - radius
	var local: Vector2 = offset.rotated(-angle).abs() - half_size
	return Vector2(maxf(local.x, 0.0), maxf(local.y, 0.0)).length() + minf(maxf(local.x, local.y), 0.0)


## True if `point` is inside the shape grown by `margin` metres.
func contains(point: Vector2, margin: float = 0.0) -> bool:
	if shape == Shape.CIRCLE:
		var reach: float = radius + margin
		return point.distance_squared_to(center) < reach * reach
	return signed_distance(point) < margin


## Axis-aligned bounds of everything it affects (the flatten falloff included).
func get_bounds() -> Rect2:
	var reach: float = radius
	if shape == Shape.RECTANGLE:
		var turned: Vector2 = Vector2(
				absf(cos(angle)) * half_size.x + absf(sin(angle)) * half_size.y,
				absf(sin(angle)) * half_size.x + absf(cos(angle)) * half_size.y)
		reach = maxf(turned.x, turned.y)
		if has_effect(Effect.FLATTEN):
			turned += Vector2.ONE * flatten_falloff
		return Rect2(center - turned, turned * 2.0)
	if has_effect(Effect.FLATTEN):
		reach += flatten_falloff
	return Rect2(center - Vector2.ONE * reach, Vector2.ONE * reach * 2.0)


## `height` (the ground's own height at `point`) levelled by this footprint: flatten_height
## inside, blending back over flatten_falloff outside. Unchanged without Effect.FLATTEN.
func flatten(point: Vector2, height: float) -> float:
	if not has_effect(Effect.FLATTEN):
		return height
	var distance: float = signed_distance(point)
	if distance <= 0.0:
		return flatten_height
	if distance >= flatten_falloff:
		return height
	return lerpf(flatten_height, height, smoothstep(0.0, flatten_falloff, distance))


## True if any of `footprints` contains `point` (grown by `margin`).
static func any_contains(footprints: Array[ContentFootprint], point: Vector2, margin: float) -> bool:
	for footprint: ContentFootprint in footprints:
		if footprint.contains(point, margin):
			return true
	return false


## `height` levelled by every flattening footprint of `footprints`, in order.
static func flatten_all(footprints: Array[ContentFootprint], point: Vector2, height: float) -> float:
	for footprint: ContentFootprint in footprints:
		height = footprint.flatten(point, height)
	return height
