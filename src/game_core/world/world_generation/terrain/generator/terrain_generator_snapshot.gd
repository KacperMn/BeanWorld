@tool
class_name TerrainGeneratorSnapshot
extends RefCounted
## A private, already prepared copy of a TerrainGenerator for worker threads (see
## TerrainGenerator.duplicate_prepared()). Sampling is not thread safe on a shared generator,
## so each job samples its own snapshot; only one job uses a snapshot at a time.

var generator: TerrainGenerator
var busy: bool = false ## A job is sampling it. Main thread only.


func _init(source: TerrainGenerator) -> void:
	generator = source.duplicate_prepared()


## `count` snapshots of `source`, one per job that may run at the same time.
static func make_pool(source: TerrainGenerator, count: int) -> Array[TerrainGeneratorSnapshot]:
	var pool: Array[TerrainGeneratorSnapshot] = []
	for i: int in count:
		pool.append(TerrainGeneratorSnapshot.new(source))
	return pool


## The first snapshot of `pool` no job is using, or null if all are busy.
static func find_idle(pool: Array[TerrainGeneratorSnapshot]) -> TerrainGeneratorSnapshot:
	for snapshot: TerrainGeneratorSnapshot in pool:
		if not snapshot.busy:
			return snapshot
	return null
