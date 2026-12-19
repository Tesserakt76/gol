package mc

import "core:testing"
import "../sim"

@(private = "file")
GLIDER_MC :: `[M2] (golly 4.2)
#R B3/S23
#C Gleiter im Viertel links unten
.*$..*$***$
4 0 0 1 0
`

@(test)
test_glider :: proc(t: ^testing.T) {
	testing.expect(t, is_macrocell(GLIDER_MC))
	m, err := parse(GLIDER_MC)
	defer destroy(&m)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, m.rules, sim.CONWAY)

	w: sim.World
	sim.world_init(&w)
	defer sim.world_destroy(&w)
	place(&m, &w)

	// Wurzel 16×16 mit Ursprung in der Mitte: linke obere Ecke (-8, -8), Viertel links unten bei (-8, 0)
	testing.expect_value(t, sim.population(&w), 5)
	for p in ([][2]int{{-7, 0}, {-6, 1}, {-8, 2}, {-7, 2}, {-6, 2}}) {
		testing.expect_value(t, sim.get_cell(&w, p.x, p.y), sim.State.Alive)
	}
}

@(test)
test_shared_subtrees :: proc(t: ^testing.T) {
	// Ein Blatt wird dreimal verwendet, der 16×16-Knoten darüber zweimal.
	text := `[M2]
**$**$
4 1 0 1 1
5 2 0 0 2
`
	m, err := parse(text)
	defer destroy(&m)
	testing.expect_value(t, err, Error.None)

	w: sim.World
	sim.world_init(&w)
	defer sim.world_destroy(&w)
	place(&m, &w)
	testing.expect_value(t, sim.population(&w), 2 * 3 * 4)
	testing.expect_value(t, sim.get_cell(&w, -16, -16), sim.State.Alive) // Blatt im ersten Viertel
	testing.expect_value(t, sim.get_cell(&w, 8, 8), sim.State.Alive) // Blatt im Viertel rechts unten, se-Kind
	testing.expect_value(t, tile_count(&m), 1)
}

@(test)
test_level_one_nodes :: proc(t: ^testing.T) {
	text := `[M2]
1 1 0 0 1
2 1 0 0 1
`
	m, err := parse(text)
	defer destroy(&m)
	testing.expect_value(t, err, Error.None)

	w: sim.World
	sim.world_init(&w)
	defer sim.world_destroy(&w)
	place(&m, &w)
	// Wurzel 4×4, linke obere Ecke (-2, -2); Diagonale aus zwei 2×2-Knoten
	testing.expect_value(t, sim.population(&w), 4)
	for p in ([][2]int{{-2, -2}, {-1, -1}, {0, 0}, {1, 1}}) {
		testing.expect_value(t, sim.get_cell(&w, p.x, p.y), sim.State.Alive)
	}
}

@(test)
test_errors :: proc(t: ^testing.T) {
	cases := []struct {
		text: string,
		want: Error,
	} {
		{"x = 3, y = 3\nbo$2bo$3o!", .Format}, // kein Macrocell
		{"[M2]\n4 0 0 7 0\n", .Format}, // Verweis auf unbekannten Knoten
		{"[M2]\n*$\n5 1 0 0 0\n", .Format}, // Kind auf falscher Ebene
		{"[M2]\n.........*$\n", .Format}, // Blattzeile zu lang
		{"[M2]\n#R B03/S23\n*$\n", .Rule}, // B0
		{"[M2]\n1 2 0 0 0\n", .Rule}, // mehr als zwei Zustände
		{"[M2]\n", .Format}, // keine Knoten
	}
	for c in cases {
		m, err := parse(c.text)
		destroy(&m)
		testing.expectf(t, err == c.want, "%q: erwartet %v, erhalten %v", c.text, c.want, err)
	}
}
