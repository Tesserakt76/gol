package sim

import "core:math/rand"
import "core:testing"

// Naive Referenz: zählt Nachbarn Zelle für Zelle auf dem Torus.
@(private = "file")
reference_compute :: proc(w: ^World, rules: Rules) -> []State {
	out := make([]State, w.width * w.height, context.temp_allocator)
	for y in 0 ..< w.height {
		for x in 0 ..< w.width {
			n := 0
			for dy in -1 ..= 1 {
				for dx in -1 ..= 1 {
					if dx == 0 && dy == 0 do continue
					nx := (x + dx + w.width) % w.width
					ny := (y + dy + w.height) % w.height
					if u8(get_cell(w, nx, ny)) & 0b10 != 0 do n += 1
				}
			}
			occupied := u8(get_cell(w, x, y)) & 0b10 != 0
			s: State
			if occupied {
				s = n in rules.survival ? .Alive : .Dying
			} else {
				s = n in rules.birth ? .Nascent : .Dead
			}
			out[y * w.width + x] = s
		}
	}
	return out
}

@(test)
test_matches_reference :: proc(t: ^testing.T) {
	w: World
	world_init(&w, 128, 128)
	defer world_destroy(&w)

	rule_sets := []Rules{CONWAY, {birth = {3, 6}, survival = {2, 3}}, {birth = {0, 1, 8}, survival = {0, 4, 8}}}
	for rules in rule_sets {
		world_randomize(&w, rand.float32())
		for _ in 0 ..< 10 {
			expected := reference_compute(&w, rules)
			step(&w, rules) // gerade → ungerade
			for y in 0 ..< w.height {
				for x in 0 ..< w.width {
					if !testing.expectf(t, get_cell(&w, x, y) == expected[y * w.width + x], "Abweichung bei (%d, %d)", x, y) {
						return
					}
				}
			}
			step(&w, rules) // ungerade → gerade
			for y in 0 ..< w.height {
				for x in 0 ..< w.width {
					s := get_cell(&w, x, y)
					testing.expect(t, s == .Dead || s == .Alive)
				}
			}
		}
	}
}

@(test)
test_glider_wraps_torus :: proc(t: ^testing.T) {
	w: World
	world_init(&w, 64, 64)
	defer world_destroy(&w)

	glider := [][2]int{{1, 0}, {2, 1}, {0, 2}, {1, 2}, {2, 2}}
	for p in glider do set_cell(&w, p.x, p.y, .Alive)

	// Ein Gleiter wandert alle 4 Conway-Generationen (= 8 Schritte) um (1, 1).
	// Nach 64 * 4 Conway-Generationen ist er wieder am Ausgangspunkt.
	for _ in 0 ..< 64 * 4 * 2 do step(&w, CONWAY)

	testing.expect_value(t, population(&w), 5)
	for p in glider do testing.expect_value(t, get_cell(&w, p.x, p.y), State.Alive)
}
