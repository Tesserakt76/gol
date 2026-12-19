package sim

import "core:testing"

// Naive Referenz: zählt Nachbarn Zelle für Zelle im Rechteck um alle besetzten Zellen.
@(private = "file")
Reference :: struct {
	lo, hi: [2]int, // inklusive, ein Rand von 1 um die besetzten Zellen
	states: []State,
}

@(private = "file")
reference_compute :: proc(w: ^World, rules: Rules) -> (ref: Reference, ok: bool) {
	lo, hi := bounds(w) or_return
	ref.lo, ref.hi = lo - 1, hi + 1
	width := ref.hi.x - ref.lo.x + 1
	ref.states = make([]State, width * (ref.hi.y - ref.lo.y + 1), context.temp_allocator)
	occupied :: proc(w: ^World, x, y: int) -> bool {return u8(get_cell(w, x, y)) & 0b10 != 0}
	for y in ref.lo.y ..= ref.hi.y {
		for x in ref.lo.x ..= ref.hi.x {
			n := 0
			for dy in -1 ..= 1 {
				for dx in -1 ..= 1 {
					if (dx != 0 || dy != 0) && occupied(w, x + dx, y + dy) do n += 1
				}
			}
			s: State
			if occupied(w, x, y) {
				s = n in rules.survival ? .Alive : .Dying
			} else {
				s = n in rules.birth ? .Nascent : .Dead
			}
			ref.states[(y - ref.lo.y) * width + (x - ref.lo.x)] = s
		}
	}
	return ref, true
}

@(private = "file")
inside :: proc(ref: Reference, x, y: int) -> bool {
	return x >= ref.lo.x && y >= ref.lo.y && x <= ref.hi.x && y <= ref.hi.y
}

@(private = "file")
expected_state :: proc(ref: Reference, x, y: int) -> State {
	if !inside(ref, x, y) do return .Dead
	return ref.states[(y - ref.lo.y) * (ref.hi.x - ref.lo.x + 1) + (x - ref.lo.x)]
}

// Vergleicht alle Zellen im Referenzrechteck und stellt sicher, dass außerhalb nichts lebt.
@(private = "file")
check :: proc(t: ^testing.T, w: ^World, ref: Reference, settled: bool) -> bool {
	for y in ref.lo.y ..= ref.hi.y {
		for x in ref.lo.x ..= ref.hi.x {
			want := expected_state(ref, x, y)
			if settled do want = u8(want) & 1 != 0 ? .Alive : .Dead
			if !testing.expectf(t, get_cell(w, x, y) == want, "Abweichung bei (%d, %d)", x, y) do return false
		}
	}
	for tile in w.list {
		for ly in 0 ..< TILE_SIZE {
			for lx in 0 ..< TILE_SIZE {
				x, y := tile.key.x * TILE_SIZE + lx, tile.key.y * TILE_SIZE + ly
				if tile_get(tile, lx, ly) != .Dead && !inside(ref, x, y) {
					testing.expectf(t, false, "Zelle außerhalb bei (%d, %d)", x, y)
					return false
				}
			}
		}
	}
	return true
}

@(private = "file")
run_against_reference :: proc(t: ^testing.T, w: ^World, rules: Rules, pairs: int) -> bool {
	for _ in 0 ..< pairs {
		ref, ok := reference_compute(w, rules)
		step(w, rules) // gerade → ungerade
		if !ok {
			testing.expect_value(t, population(w), 0)
			step(w, rules)
			continue
		}
		check(t, w, ref, false) or_return
		step(w, rules) // ungerade → gerade
		check(t, w, ref, true) or_return
	}
	return true
}

@(test)
test_matches_reference :: proc(t: ^testing.T) {
	w: World
	world_init(&w)
	defer world_destroy(&w)

	// Zufallsfeld über mehrere Kachelgrenzen, auch im negativen Bereich
	world_randomize(&w, -70, -30, 150, 100, 0.35)
	if !run_against_reference(t, &w, CONWAY, 40) do return

	world_randomize(&w, -70, -30, 150, 100, 0.2)
	if !run_against_reference(t, &w, {birth = {3, 6}, survival = {2, 3}}, 10) do return

	world_randomize(&w, -20, -20, 40, 40, 0.1)
	run_against_reference(t, &w, {birth = {1, 8}, survival = {0, 4, 8}}, 5)
}

@(test)
test_parallel_matches_reference :: proc(t: ^testing.T) {
	w: World
	world_init(&w, threads = 4)
	defer world_destroy(&w)
	w.parallel_min = 1 // auch kleine Welten auf Threads verteilen

	world_randomize(&w, -300, -200, 600, 400, 0.3)
	if !run_against_reference(t, &w, CONWAY, 15) do return
	world_randomize(&w, -100, -100, 200, 200, 0.25)
	run_against_reference(t, &w, {birth = {3, 6}, survival = {2, 3}}, 5)
}

@(test)
test_glider_crosses_tiles :: proc(t: ^testing.T) {
	w: World
	world_init(&w)
	defer world_destroy(&w)

	glider := [][2]int{{1, 0}, {2, 1}, {0, 2}, {1, 2}, {2, 2}}
	for p in glider do set_cell(&w, p.x, p.y, .Alive)

	// Ein Gleiter wandert alle 4 Conway-Generationen (= 8 Schritte) um (1, 1).
	for _ in 0 ..< 3 * 64 * 4 * 2 do step(&w, CONWAY)

	testing.expect_value(t, population(&w), 5)
	for p in glider do testing.expect_value(t, get_cell(&w, p.x + 3 * 64, p.y + 3 * 64), State.Alive)
	// Leere Kacheln hinter dem Gleiter werden wieder freigegeben.
	testing.expectf(t, tile_count(&w) <= 4, "zu viele Kacheln: %d", tile_count(&w))
}

@(test)
test_rule_change_wakes_still_life :: proc(t: ^testing.T) {
	w: World
	world_init(&w)
	defer world_destroy(&w)

	// Block: unter Conway ein Stillleben, dessen Kachel nach kurzer Zeit ruht.
	for p in ([][2]int{{10, 10}, {11, 10}, {10, 11}, {11, 11}}) do set_cell(&w, p.x, p.y, .Alive)
	for _ in 0 ..< 6 do step(&w, CONWAY)
	testing.expect_value(t, population(&w), 4)

	// Ohne Überlebensregel muss der Block sterben, obwohl seine Kachel ruhte.
	no_survival := Rules{birth = {3}}
	step(&w, no_survival)
	step(&w, no_survival)
	testing.expect_value(t, population(&w), 0)
	testing.expect_value(t, tile_count(&w), 0)
}

@(test)
test_b0_is_ignored :: proc(t: ^testing.T) {
	w: World
	world_init(&w)
	defer world_destroy(&w)

	set_cell(&w, 0, 0, .Alive)
	step(&w, {birth = {0, 3}, survival = {2, 3}})
	step(&w, {birth = {0, 3}, survival = {2, 3}})
	testing.expect_value(t, population(&w), 0)
}

@(test)
test_edit_in_odd_generation :: proc(t: ^testing.T) {
	w: World
	world_init(&w)
	defer world_destroy(&w)

	step(&w, CONWAY) // ungerade Generation
	// Waagerechter Blinker, eingefügt in der ungeraden Generation
	for x in 0 ..< 3 do set_cell(&w, x, 5, .Alive)
	step(&w, CONWAY) // → gerade, Blinker bleibt stehen
	for x in 0 ..< 3 do testing.expect_value(t, get_cell(&w, x, 5), State.Alive)
	step(&w, CONWAY)
	step(&w, CONWAY) // Blinker steht jetzt senkrecht
	for y in 4 ..< 7 do testing.expect_value(t, get_cell(&w, 1, y), State.Alive)
	testing.expect_value(t, population(&w), 3)
}
