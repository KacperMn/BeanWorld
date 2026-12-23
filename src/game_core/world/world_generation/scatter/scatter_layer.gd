@tool
class_name ScatterLayer
extends RefCounted
## Base for what is scattered over the ground in square cells on worker threads: decorators
## (TerrainGrass, run by Terrain) and generated contents (TreeLayer, run by WorldContents).
## Runs the cell life cycle they share:
## - update() (every GameWorld.TICK_INTERVAL): rebuilds when stale, then _update_cells()
##   picks the cells around the focus and fills _scatter_queue, nearest first.
## - process() (every frame): collects finished jobs (_on_cell_scattered() turns a result into
##   something drawn), starts new ones (_create_job()) and calls _update_view().
## - invalidate_area(): cells there are scattered again (e.g. a footprint changed), keeping
##   what they show until the new result is in.
## - clear() / wait_for_jobs(): drops everything; results of older jobs are recognised by their
##   generation and dropped.
## Subclasses decide which cells exist, what a job computes and how results are drawn. Their
## cells and jobs extend Cell and Job below. Main thread only; every job is waited for.

enum CellState {WAITING, RUNNING, DONE}


## One square cell. Subclasses add what they keep per cell.
class Cell extends RefCounted:
	var key: Vector2i ## Grid position.
	var origin: Vector2 ## Corner, in the world's space.
	var state: CellState = CellState.WAITING
	## Invalidated while its job was running: scattered again once that job is in.
	var rescatter: bool = false


## Scatters one or more cells on a worker. run() appends one result per cell to `results`, in
## the order of `cells`.
class Job extends WorldWorkerJob:
	var cells: Array[Cell] = []
	var results: Array = []


var _host: Node3D ## Parent of everything drawn (in the world's space).
var _video: VideoSettings ## How far and how detailed things are drawn.
var _cells: Dictionary[Vector2i, Cell] = {}
var _scatter_queue: Array[Cell] = [] ## Waiting cells, nearest first.
var _jobs: Array[Job] = []
var _cell_size: float = 1.0 ## Side of a cell in metres.
var _max_jobs: int = 2 ## Jobs running at the same time.
var _generation: int = 0
var _stale: bool = true


func _init(host: Node3D) -> void:
	_host = host


## Settings, materials or the world changed: everything is scattered again on the next update().
func mark_stale() -> void:
	_stale = true


## Every tick: rebuilds if stale, then updates the cells around the focus.
func update(center: Vector2, video: VideoSettings) -> void:
	_video = video
	if _stale:
		_stale = false
		_rebuild()
	if _is_active():
		_update_cells(center)


## Per frame: shows finished cells, starts new jobs and updates what is drawn.
func process(center: Vector2) -> void:
	_collect_finished_jobs(center)
	_start_jobs(center)
	_update_view(center)


## Cells overlapping `area` are scattered again; each keeps showing its old result until the
## new one replaces it (see _on_cell_scattered()).
func invalidate_area(area: Rect2) -> void:
	for cell: Cell in _cells.values():
		if not area.intersects(Rect2(cell.origin, Vector2.ONE * _cell_size), true):
			continue
		if cell.state == CellState.RUNNING:
			cell.rescatter = true
		elif cell.state == CellState.DONE:
			cell.state = CellState.WAITING
			_on_cell_invalidated(cell)
			_scatter_queue.push_front(cell)


## Blocks until every running job is done, then removes everything.
func wait_for_jobs() -> void:
	for job: Job in _jobs:
		job.wait()
		job.release()
	_jobs.clear()
	clear()


## Removes everything. Running jobs finish on their own; their results are dropped.
func clear() -> void:
	_generation += 1
	_on_clear()
	_cells.clear()
	_scatter_queue.clear()


## True once everything around `center` is scattered and shown (see GameWorld.is_loaded()).
func is_loaded(_center: Vector2) -> bool:
	return true


# --- For subclasses to override ----------------------------------------------------------

## Drops everything (clear() already did) and prepares the settings copy the workers read.
func _rebuild() -> void:
	pass


## Whether there is anything to scatter (settings exist and allow it).
func _is_active() -> bool:
	return false


## Adds and drops cells around the focus and refills _scatter_queue, nearest first.
func _update_cells(_center: Vector2) -> void:
	pass


## Whether jobs may start this frame (e.g. not while the ground near the player is built).
func _can_start_jobs(_center: Vector2) -> bool:
	return true


## The next job for the front of _scatter_queue, with its cells taken off the queue, or null to
## start nothing more this frame (nothing ready yet).
func _create_job() -> Job:
	return null


## `cell` was scattered in the current generation and is now DONE; `result` is its entry in
## the job's results. A cell scattered again (invalidate_area()) replaces what it showed.
func _on_cell_scattered(_cell: Cell, _result: Variant, _center: Vector2) -> void:
	pass


## `cell` (DONE) was invalidated and waits to be scattered again; it still shows its result.
func _on_cell_invalidated(_cell: Cell) -> void:
	pass


## Per frame, after jobs were collected and started: per-frame drawing updates.
func _update_view(_center: Vector2) -> void:
	pass


## Frees what the cells draw, before clear() empties them.
func _on_clear() -> void:
	pass


## Shown in profilers for this layer's worker tasks.
func _task_name() -> String:
	return "World scatter"


## Full detail up to this distance from the focus, in metres (from VideoSettings).
func _get_detail_distance() -> float:
	return INF


## The detail fades out over this many metres before _get_detail_distance().
func _get_detail_fade() -> float:
	return 0.0


# --- Jobs ----------------------------------------------------------------------------------

## Starts jobs for the nearest waiting cells.
func _start_jobs(center: Vector2) -> void:
	if not _is_active() or _scatter_queue.is_empty() or _jobs.size() >= _max_jobs \
			or not _can_start_jobs(center):
		return
	while _jobs.size() < _max_jobs and not _scatter_queue.is_empty():
		var job: Job = _create_job()
		if job == null:
			return
		job.generation = _generation
		for cell: Cell in job.cells:
			cell.state = CellState.RUNNING
			cell.rescatter = false
		job.start(false, _task_name())
		_jobs.append(job)


## Waits for (frees) finished jobs and hands their results to _on_cell_scattered().
func _collect_finished_jobs(center: Vector2) -> void:
	for job_index: int in range(_jobs.size() - 1, -1, -1):
		var job: Job = _jobs[job_index]
		if not job.is_finished():
			continue
		job.wait()
		job.release()
		_jobs.remove_at(job_index)
		if job.generation != _generation:
			continue
		for cell_index: int in job.cells.size():
			var cell: Cell = job.cells[cell_index]
			if _cells.get(cell.key) != cell:
				continue
			cell.state = CellState.DONE
			_on_cell_scattered(cell, job.results[cell_index], center)
			if cell.rescatter:
				cell.rescatter = false
				cell.state = CellState.WAITING
				_on_cell_invalidated(cell)
				_scatter_queue.push_front(cell)


## The front of _scatter_queue, after dropping cells that are no longer waiting or no longer
## part of the current scatter. Null when none is left.
func _peek_waiting_cell() -> Cell:
	while not _scatter_queue.is_empty():
		var cell: Cell = _scatter_queue.front()
		if cell.state == CellState.WAITING and _cells.get(cell.key) == cell:
			return cell
		_scatter_queue.pop_front()
	return null


## Like _peek_waiting_cell(), but takes the cell off the queue.
func _pop_waiting_cell() -> Cell:
	var cell: Cell = _peek_waiting_cell()
	if cell:
		_scatter_queue.pop_front()
	return cell


# --- Helpers -------------------------------------------------------------------------------

## Distance from `center` to the nearest point of the cell.
func _distance_to_cell(center: Vector2, cell: Cell) -> float:
	return WorldUtils.distance_to_square(center, cell.origin, _cell_size)


## Sets the detail distance on a material drawing this layer (shading/scatter_detail.gdshaderinc).
func _apply_detail_distance(material: ShaderMaterial) -> void:
	WorldShading.set_scatter_detail(material, _get_detail_distance(), _get_detail_fade())


## A MultiMesh of `mesh` drawn at every instance in `buffer` (see
## ScatterSettings.FLOATS_PER_INSTANCE). `aabb` are the instances' known bounds, so the engine
## doesn't scan the buffer for them.
static func make_multimesh(mesh: Mesh, buffer: PackedFloat32Array, aabb: AABB) -> MultiMesh:
	var multimesh: MultiMesh = MultiMesh.new()
	multimesh.transform_format = MultiMesh.TRANSFORM_3D
	multimesh.use_custom_data = true
	multimesh.custom_aabb = aabb
	multimesh.mesh = mesh
	@warning_ignore("integer_division")
	multimesh.instance_count = buffer.size() / ScatterSettings.FLOATS_PER_INSTANCE
	multimesh.buffer = buffer
	return multimesh


## Adds a MultiMeshInstance3D under the host. It has no owner, so it never gets saved into
## the .tscn.
func _add_multimesh_instance(node_name: String, multimesh: MultiMesh, aabb: AABB,
		position: Vector3 = Vector3.ZERO) -> MultiMeshInstance3D:
	var instance: MultiMeshInstance3D = MultiMeshInstance3D.new()
	instance.name = node_name
	instance.multimesh = multimesh
	instance.custom_aabb = aabb
	instance.position = position
	_host.add_child(instance)
	return instance
