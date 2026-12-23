@tool
class_name WorldWorkerJob
extends RefCounted
## One piece of world generation work run on the WorkerThreadPool: a terrain tile
## (TerrainTileBuilder), or a batch of grass or tree cells (ScatterLayer). Subclasses hold the job's inputs
## and outputs and override run().
## The contract that keeps it thread safe: inputs are set on the main thread before start();
## run() only reads them and writes the job's own outputs; the main thread reads the outputs
## only once is_finished(). Every started job must be waited for (wait()), which also frees its
## task, and then release()d.

var task: int = -1
## The build it belongs to. The owner bumps its own generation when it rebuilds or clears, so
## results of jobs from an older generation are recognised and dropped.
var generation: int = 0


## Queues run() on the WorkerThreadPool. High priority jumps ahead of other world work.
func start(high_priority: bool, description: String) -> void:
	task = WorkerThreadPool.add_task(run, high_priority, description)


func is_finished() -> bool:
	return WorkerThreadPool.is_task_completed(task)


## Blocks until run() returned. Call once per job, also when it is already finished.
func wait() -> void:
	WorkerThreadPool.wait_for_task_completion(task)


## Worker-thread entry point.
func run() -> void:
	pass


## Main thread, after wait(): gives back what the job borrowed (e.g. a generator snapshot).
func release() -> void:
	pass
