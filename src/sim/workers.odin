package sim

import "core:os"
import "core:sync"
import "core:thread"

// Feste Worker-Threads für die rechenintensiven Teile eines Schritts. Jede Kachel schreibt
// nur ihre eigenen Zellen und liest von den Nachbarn nur die Belegung, die im selben
// Durchgang niemand ändert – daher geht es ohne Sperren.

PARALLEL_MIN :: 64 // darunter lohnt sich die Verteilung auf Threads nicht
CHUNK        :: 16 // Kacheln, die sich ein Thread auf einmal nimmt

@(private)
Job_Kind :: enum {
	Compute,
	Settle,
}

@(private)
Workers :: struct {
	threads:  [dynamic]^thread.Thread,
	start:    sync.Barrier,
	done:     sync.Barrier,
	quit:     bool,
	// aktueller Auftrag
	kind:     Job_Kind,
	world:    ^World,
	tiles:    []^Tile,
	next:     int, // nächster zu vergebender Index (atomar)
	birth:    ^Rule_List,
	survival: ^Rule_List,
}

// threads = 0: so viele Threads wie Prozessorkerne (der aufrufende Thread zählt mit).
@(private)
workers_start :: proc(w: ^World, threads: int) {
	n := threads > 0 ? threads : os.processor_core_count()
	if n <= 1 do return
	ws := new(Workers, w.allocator)
	ws.world = w
	ws.threads = make([dynamic]^thread.Thread, w.allocator)
	sync.barrier_init(&ws.start, n)
	sync.barrier_init(&ws.done, n)
	for _ in 1 ..< n do append(&ws.threads, thread.create_and_start_with_poly_data(ws, worker_main))
	w.workers = ws
}

@(private)
workers_stop :: proc(w: ^World) {
	ws := w.workers
	if ws == nil do return
	sync.atomic_store(&ws.quit, true)
	sync.barrier_wait(&ws.start)
	for t in ws.threads do thread.destroy(t) // wartet auf das Ende des Threads
	delete(ws.threads)
	free(ws, w.allocator)
	w.workers = nil
}

@(private)
worker_main :: proc(ws: ^Workers) {
	for {
		sync.barrier_wait(&ws.start)
		if sync.atomic_load(&ws.quit) do return
		run_job(ws)
		sync.barrier_wait(&ws.done)
	}
}

@(private)
run_job :: proc(ws: ^Workers) {
	for {
		i := sync.atomic_add(&ws.next, CHUNK)
		if i >= len(ws.tiles) do return
		for t in ws.tiles[i:min(i + CHUNK, len(ws.tiles))] {
			switch ws.kind {
			case .Compute:
				compute_tile(ws.world, t, ws.birth, ws.survival)
			case .Settle:
				settle_tile(ws.world, t)
			}
		}
	}
}

// Bearbeitet alle Kacheln, bei genügend Arbeit verteilt auf die Worker-Threads.
@(private)
run_parallel :: proc(w: ^World, kind: Job_Kind, tiles: []^Tile, birth: ^Rule_List = nil, survival: ^Rule_List = nil) {
	ws := w.workers
	if ws == nil || len(tiles) < w.parallel_min {
		for t in tiles {
			switch kind {
			case .Compute:
				compute_tile(w, t, birth, survival)
			case .Settle:
				settle_tile(w, t)
			}
		}
		return
	}
	ws.kind, ws.tiles, ws.next = kind, tiles, 0
	ws.birth, ws.survival = birth, survival
	sync.barrier_wait(&ws.start) // Worker loslassen
	run_job(ws) // der aufrufende Thread hilft mit
	sync.barrier_wait(&ws.done)
}
