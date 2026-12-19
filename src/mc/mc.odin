// Paket mc: Lesen von Mustern im Macrocell-Format von Golly (Hashlife-Quadtree).
package mc

import "core:strconv"
import "core:strings"
import "../rle"
import "../sim"

HEADER    :: "[M2]"
LEAF_SIZE :: 8 // Blätter (Zeilen aus . * $) sind 8×8 Zellen, also Ebene 3
LEAF_LEVEL :: 3
MAX_LEVEL :: 62 // Kantenlänge 2^62 passt noch in int

// Ein Knoten der Ebene k ist ein Quadrat mit Kantenlänge 2^k.
Node :: struct {
	level: int,
	leaf:  bool,
	rows:  [LEAF_SIZE]u8, // nur Blätter: Bit x = Zelle in Spalte x
	kids:  [4]int, // nw, ne, sw, se; Ebene 1: Zellzustände, sonst Knotennummern (0 = leer)
}

Macrocell :: struct {
	nodes: [dynamic]Node, // nodes[0] ist der leere Knoten, die Wurzel ist der letzte
	rules: sim.Rules,
}

Error :: enum {
	None,
	Format,
	Rule,
}

is_macrocell :: proc(text: string) -> bool {
	return strings.has_prefix(strings.trim_left_space(text), HEADER)
}

destroy :: proc(m: ^Macrocell) {
	delete(m.nodes)
	m^ = {}
}

parse :: proc(text: string, allocator := context.allocator) -> (m: Macrocell, err: Error) {
	m.nodes = make([dynamic]Node, allocator)
	append(&m.nodes, Node{}) // Knoten 0: leer
	m.rules = sim.CONWAY

	it := text
	header := false
	for raw_line in strings.split_lines_iterator(&it) {
		line := strings.trim_space(raw_line)
		if len(line) == 0 do continue

		if !header {
			if !strings.has_prefix(line, HEADER) do return m, .Format
			header = true
			continue
		}

		switch line[0] {
		case '#':
			if strings.has_prefix(line, "#R") {
				rules, ok := rle.parse_rule(strings.trim_space(line[2:]))
				if !ok do return m, .Rule
				m.rules = rules
			}
		case '.', '*', '$':
			n := Node {
				level = LEAF_LEVEL,
				leaf  = true,
			}
			x, y := 0, 0
			for ch in line {
				switch ch {
				case '.':
					x += 1
				case '*':
					if x >= LEAF_SIZE || y >= LEAF_SIZE do return m, .Format
					n.rows[y] |= 1 << uint(x)
					x += 1
				case '$':
					x = 0
					y += 1
				case:
					return m, .Format
				}
			}
			append(&m.nodes, n)
		case:
			fields := strings.fields(line, context.temp_allocator)
			if len(fields) != 5 do return m, .Format
			n: Node
			ok: bool
			n.level, ok = strconv.parse_int(fields[0])
			if !ok || n.level < 1 || n.level > MAX_LEVEL do return m, .Format
			for i in 0 ..< 4 {
				n.kids[i], ok = strconv.parse_int(fields[i + 1])
				if !ok || n.kids[i] < 0 do return m, .Format
				if n.level == 1 {
					// Ebene 1 enthält direkt Zellzustände; mehr als zwei Zustände gibt es hier nicht.
					if n.kids[i] > 1 do return m, .Rule
				} else if n.kids[i] != 0 {
					// Kinder müssen vorher definiert sein und genau eine Ebene tiefer liegen.
					if n.kids[i] >= len(m.nodes) || m.nodes[n.kids[i]].level != n.level - 1 do return m, .Format
				}
			}
			append(&m.nodes, n)
		}
	}
	if !header || len(m.nodes) < 2 do return m, .Format
	return m, .None
}

root :: proc(m: ^Macrocell) -> int {
	return len(m.nodes) - 1
}

// Linke obere Ecke der Wurzel: Golly legt den Ursprung in die Mitte des Wurzelquadrats.
origin :: proc(m: ^Macrocell) -> [2]int {
	half := (1 << uint(m.nodes[root(m)].level)) / 2
	return {-half, -half}
}

// Anzahl der Kacheln, die das Muster in der Kachelwelt belegt (ohne Ränder), über
// gemeinsame Teilbäume zwischengespeichert. Für eine Größenprüfung vor dem Laden.
tile_count :: proc(m: ^Macrocell) -> u64 {
	memo := make([]u64, len(m.nodes), context.temp_allocator)
	known := make([]bool, len(m.nodes), context.temp_allocator)
	count :: proc(m: ^Macrocell, id: int, memo: []u64, known: []bool) -> u64 {
		if id == 0 do return 0
		if known[id] do return memo[id]
		n := &m.nodes[id]
		c: u64
		if n.level <= sim.TILE_SHIFT {
			c = 1 // liegt vollständig in einer Kachel (Wurzel ist auf Kachelgrenzen ausgerichtet)
		} else {
			for k in n.kids do c += count(m, k, memo, known)
		}
		memo[id], known[id] = c, true
		return c
	}
	return count(m, root(m), memo, known)
}

// Setzt alle lebenden Zellen des Musters in die Welt.
place :: proc(m: ^Macrocell, w: ^sim.World) {
	o := origin(m)
	place_node(m, w, root(m), o.x, o.y)
}

@(private)
place_node :: proc(m: ^Macrocell, w: ^sim.World, id, x, y: int) {
	if id == 0 do return
	n := &m.nodes[id]
	switch {
	case n.leaf:
		for bits, row in n.rows {
			b := bits
			for col in 0 ..< LEAF_SIZE {
				if b & 1 != 0 do sim.set_cell(w, x + col, y + row, .Alive)
				b >>= 1
			}
		}
	case n.level == 1:
		for k, i in n.kids {
			if k != 0 do sim.set_cell(w, x + i % 2, y + i / 2, .Alive)
		}
	case:
		half := 1 << uint(n.level - 1)
		place_node(m, w, n.kids[0], x, y)
		place_node(m, w, n.kids[1], x + half, y)
		place_node(m, w, n.kids[2], x, y + half)
		place_node(m, w, n.kids[3], x + half, y + half)
	}
}
