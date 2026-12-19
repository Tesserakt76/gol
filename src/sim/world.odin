// Paket sim: reine Simulationslogik, ohne Abhängigkeit von raylib oder anderem Rendering.
package sim

import "base:intrinsics"
import "core:math/rand"
import "core:mem"
import "core:sync"

// Zellzustände (2 Bit). Das hohe Bit bedeutet „besetzt“.
State :: enum u8 {
	Dead    = 0b00, // tot / morta
	Nascent = 0b01, // entstehend / naskota
	Dying   = 0b10, // sterbend / mortonta
	Alive   = 0b11, // lebend / viva
}

BITS_PER_CELL  :: 2
CELLS_PER_WORD :: 32 / BITS_PER_CELL // 16 Zellen pro u32
CELL_MASK      :: (1 << BITS_PER_CELL) - 1

LO_BITS :: u32(0x5555_5555) // niedrige Bits aller 16 Zellen
HI_BITS :: u32(0xAAAA_AAAA) // hohe Bits („besetzt“) aller 16 Zellen

// Kacheln: 64×64 Zellen, eine Zeile der Belegungsebene passt genau in ein u64.
TILE_SHIFT    :: 6
TILE_SIZE     :: 1 << TILE_SHIFT
TILE_MASK     :: TILE_SIZE - 1
WORDS_PER_ROW :: TILE_SIZE / CELLS_PER_WORD // 4 u32 pro Kachelzeile

// Moore-Nachbarschaft: höchstens 8 besetzte Nachbarn.
MAX_NEIGHBORS :: 8

// Menge der Nachbarzahlen 0..8, für die eine Regel greift.
Rule :: bit_set[0 ..= MAX_NEIGHBORS; u16]

// Die Geburtsregel enthält nie die 0: Mit B0 würde in einer unendlichen Welt
// der gesamte leere Raum auf einmal lebendig.
Rules :: struct {
	birth:    Rule, // leere Zelle → entstehend
	survival: Rule, // lebende Zelle bleibt lebend, sonst → sterbend
}

CONWAY :: Rules {
	birth    = {3},
	survival = {2, 3},
}

// Richtung i und 7 - i sind jeweils entgegengesetzt.
NEIGHBOR_DIRS :: [8][2]int{{-1, -1}, {0, -1}, {1, -1}, {-1, 0}, {1, 0}, {-1, 1}, {0, 1}, {1, 1}}
NW, N, NE, W, E, SW, S, SE :: 0, 1, 2, 3, 4, 5, 6, 7

Tile :: struct {
	key:     [2]int, // Kachelkoordinate (Zellkoordinate >> TILE_SHIFT)
	cells:   [TILE_SIZE * WORDS_PER_ROW]u32,
	occ:     [TILE_SIZE]u64, // Belegungsebene (hohe Bits), immer aktuell
	next:    [TILE_SIZE]u64, // niedrige Bits = Belegung der nächsten geraden Generation (gültig in ungeraden Generationen)
	version: u64, // ändert sich bei jeder Änderung der Zellen (für den Renderer)
	changed: bool, // Belegung seit der letzten Berechnung geändert
	active:  bool, // wird im laufenden Generationspaar berechnet
	empty:   bool, // nach dem letzten Aufräumen leer (Kandidat zum Freigeben)
	border:  u8, // Bit i: besetzte Randzellen in Richtung NEIGHBOR_DIRS[i]
	index:   int, // Position in World.list
	nb:      [8]^Tile, // Nachbarkacheln in Reihenfolge von NEIGHBOR_DIRS (nil = nicht vorhanden)
}

// Unendliche Welt aus Kacheln. Es existieren nur Kacheln, in denen etwas lebt
// oder in die hinein etwas geboren werden kann.
World :: struct {
	tiles:      map[[2]int]^Tile,
	list:       [dynamic]^Tile,
	pool:       [dynamic]^Tile, // freigegebene Kacheln zur Wiederverwendung
	generation: u64,
	version:    u64,
	last_rules: Rules,
	has_rules:  bool,
	allocator:  mem.Allocator,
	workers:    ^Workers, // nil: alles im aufrufenden Thread
	parallel_min: int, // ab so vielen aktiven Kacheln wird auf Threads verteilt
}

// threads = 0: so viele Threads wie Prozessorkerne; 1: kein Multithreading.
// Die Welt darf nach dem Initialisieren nicht mehr im Speicher verschoben werden.
world_init :: proc(w: ^World, allocator := context.allocator, threads := 0) {
	w^ = {
		tiles        = make(map[[2]int]^Tile, 64, allocator),
		list         = make([dynamic]^Tile, allocator),
		pool         = make([dynamic]^Tile, allocator),
		allocator    = allocator,
		parallel_min = PARALLEL_MIN,
	}
	workers_start(w, threads)
}

world_destroy :: proc(w: ^World) {
	workers_stop(w)
	for t in w.list do free(t, w.allocator)
	for t in w.pool do free(t, w.allocator)
	delete(w.tiles)
	delete(w.list)
	delete(w.pool)
	w^ = {}
}

world_clear :: proc(w: ^World) {
	for t in w.list do append(&w.pool, t)
	clear(&w.list)
	clear(&w.tiles)
	w.generation = 0
	w.version += 1 // Renderer soll das Leeren bemerken
}

// Leert die Welt und füllt das Rechteck zufällig mit lebenden Zellen (Dichte 0..1).
world_randomize :: proc(w: ^World, x, y, width, height: int, density: f32) {
	world_clear(w)
	for yy in y ..< y + height {
		for xx in x ..< x + width {
			if rand.float32() < density do set_cell(w, xx, yy, .Alive)
		}
	}
}

tile_key :: #force_inline proc(x, y: int) -> [2]int {
	return {x >> TILE_SHIFT, y >> TILE_SHIFT}
}

// Zustand einer Zelle innerhalb einer Kachel (lx, ly in 0..63).
tile_get :: #force_inline proc(t: ^Tile, lx, ly: int) -> State {
	word := t.cells[ly * WORDS_PER_ROW + lx / CELLS_PER_WORD]
	shift := uint(lx % CELLS_PER_WORD) * BITS_PER_CELL
	return State((word >> shift) & CELL_MASK)
}

get_cell :: proc(w: ^World, x, y: int) -> State {
	t, ok := w.tiles[tile_key(x, y)]
	if !ok do return .Dead
	return tile_get(t, x & TILE_MASK, y & TILE_MASK)
}

set_cell :: proc(w: ^World, x, y: int, s: State) {
	key := tile_key(x, y)
	t, ok := w.tiles[key]
	if !ok {
		if s == .Dead do return
		t = tile_new(w, key)
	}
	lx, ly := x & TILE_MASK, y & TILE_MASK
	word := &t.cells[ly * WORDS_PER_ROW + lx / CELLS_PER_WORD]
	shift := uint(lx % CELLS_PER_WORD) * BITS_PER_CELL
	updated := (word^ & ~(u32(CELL_MASK) << shift)) | (u32(s) << shift)
	if updated == word^ do return
	word^ = updated

	bit := u64(1) << uint(lx)
	if u8(s) & 0b10 != 0 {
		t.occ[ly] |= bit
	} else {
		t.occ[ly] &~= bit
	}
	if u8(s) & 0b01 != 0 {
		t.next[ly] |= bit
	} else {
		t.next[ly] &~= bit
	}
	any: u64
	for row in t.occ do any |= row
	update_border(t, any)
	t.changed = true
	t.version = next_version(w)
}

// Anzahl besetzter Zellen (Zustand 10 oder 11).
population :: proc(w: ^World) -> int {
	n := 0
	for t in w.list {
		for row in t.occ do n += int(intrinsics.count_ones(row))
	}
	return n
}

tile_count :: proc(w: ^World) -> int {
	return len(w.list)
}

// Koordinaten aller besetzten Zellen (Zustand 10 oder 11).
occupied_cells :: proc(w: ^World, allocator := context.allocator) -> [dynamic][2]int {
	cells := make([dynamic][2]int, 0, population(w), allocator)
	for t in w.list {
		base := t.key * TILE_SIZE
		for row, y in t.occ {
			r := row
			for r != 0 {
				x := int(intrinsics.count_trailing_zeros(r))
				append(&cells, base + {x, y})
				r &= r - 1
			}
		}
	}
	return cells
}

// Kleinstes Rechteck [lo, hi] (inklusive), das alle besetzten Zellen enthält.
bounds :: proc(w: ^World) -> (lo, hi: [2]int, ok: bool) {
	for t in w.list {
		base := t.key * TILE_SIZE
		for row, y in t.occ {
			if row == 0 do continue
			a := base + {int(intrinsics.count_trailing_zeros(row)), y}
			b := base + {TILE_SIZE - 1 - int(intrinsics.count_leading_zeros(row)), y}
			if !ok {
				lo, hi, ok = a, b, true
			} else {
				lo = {min(lo.x, a.x), min(lo.y, a.y)}
				hi = {max(hi.x, b.x), max(hi.y, b.y)}
			}
		}
	}
	return
}

// Ein Generationsschritt:
//   gerade → ungerade: Geburt/Überleben/Tod berechnen, Zwischenzustände setzen
//   ungerade → gerade: 10 → 00, 01 → 11
step :: proc(w: ^World, rules: Rules) {
	if w.generation % 2 == 0 {
		compute(w, rules)
	} else {
		settle(w)
	}
	w.generation += 1
}

@(private)
next_version :: #force_inline proc(w: ^World) -> u64 {
	w.version += 1
	return w.version
}

@(private)
tile_new :: proc(w: ^World, key: [2]int) -> ^Tile {
	t: ^Tile
	if len(w.pool) > 0 {
		t = pop(&w.pool)
		t^ = {}
	} else {
		t = new(Tile, w.allocator)
	}
	t.key = key
	t.changed = true
	t.index = len(w.list)
	t.version = next_version(w)
	append(&w.list, t)
	w.tiles[key] = t
	for d, i in NEIGHBOR_DIRS {
		if nb, ok := w.tiles[key + d]; ok {
			t.nb[i] = nb
			nb.nb[7 - i] = t
		}
	}
	return t
}

@(private)
tile_free :: proc(w: ^World, t: ^Tile) {
	delete_key(&w.tiles, t.key)
	for nb, i in t.nb do if nb != nil do nb.nb[7 - i] = nil
	last := pop(&w.list)
	if last != t {
		w.list[t.index] = last
		last.index = t.index
	}
	append(&w.pool, t)
}

// Randbits aus der Belegung neu bestimmen; any = ODER über alle Zeilen der Belegung.
@(private)
update_border :: #force_inline proc(t: ^Tile, any: u64) {
	LAST :: TILE_SIZE - 1
	top, bottom := t.occ[0], t.occ[LAST]
	b: u8
	if top & 1 != 0 do b |= 1 << NW
	if top != 0 do b |= 1 << N
	if top >> LAST != 0 do b |= 1 << NE
	if any & 1 != 0 do b |= 1 << W
	if any >> LAST != 0 do b |= 1 << E
	if bottom & 1 != 0 do b |= 1 << SW
	if bottom != 0 do b |= 1 << S
	if bottom >> LAST != 0 do b |= 1 << SE
	t.border = b
}

// Wird die Kachel gebraucht, weil ein Nachbar besetzte Zellen an der gemeinsamen Grenze hat?
@(private)
tile_needed :: proc(t: ^Tile) -> bool {
	for nb, i in t.nb {
		// Der Nachbar in Richtung i schaut in Richtung 7 - i auf diese Kachel.
		if nb != nil && nb.border & (1 << uint(7 - i)) != 0 do return true
	}
	return false
}

// Regel als Liste der Nachbarzahlen, damit nicht in jeder Zeile alle Zahlen 0..8 geprüft werden.
@(private)
Rule_List :: struct {
	n:   int,
	nums: [MAX_NEIGHBORS + 1]int,
}

@(private)
rule_list :: proc(r: Rule) -> (l: Rule_List) {
	for n in 0 ..= MAX_NEIGHBORS {
		if n in r {
			l.nums[l.n] = n
			l.n += 1
		}
	}
	return
}

@(private)
compute :: proc(w: ^World, rules: Rules) {
	rules := rules
	rules.birth -= {0}
	if !w.has_rules || rules != w.last_rules {
		// Neue Regeln: auch bisher ruhende Kacheln müssen neu berechnet werden.
		for t in w.list do t.changed = true
		w.last_rules, w.has_rules = rules, true
	}

	// 1. Aktiv ist jede geänderte Kachel samt ihren Nachbarn. Fehlende Nachbarn werden
	//    angelegt, wenn an der gemeinsamen Grenze besetzte Zellen liegen (dort sind Geburten möglich).
	n := len(w.list)
	for i in 0 ..< n {
		t := w.list[i]
		if !t.changed do continue
		t.active = true
		for d, j in NEIGHBOR_DIRS {
			if nb := t.nb[j]; nb != nil {
				nb.active = true
			} else if t.border & (1 << uint(j)) != 0 {
				tile_new(w, t.key + d).active = true
			}
		}
	}

	// 2. Nur aktive Kacheln rechnen; ruhende Kacheln liefern ohnehin dasselbe Ergebnis.
	birth, survival := rule_list(rules.birth), rule_list(rules.survival)
	run_parallel(w, .Compute, active_tiles(w), &birth, &survival)
	for t in w.list do t.changed = false
}

@(private)
active_tiles :: proc(w: ^World) -> []^Tile {
	active := make([dynamic]^Tile, 0, len(w.list), context.temp_allocator)
	for t in w.list do if t.active do append(&active, t)
	return active[:]
}

// Thread-sicher: mehrere Threads vergeben gleichzeitig Versionsnummern.
@(private)
next_version_atomic :: #force_inline proc(w: ^World) -> u64 {
	return sync.atomic_add(&w.version, 1) + 1
}

@(private)
settle :: proc(w: ^World) {
	active := active_tiles(w)
	run_parallel(w, .Settle, active)

	candidates := make([dynamic]^Tile, context.temp_allocator)
	for t in active {
		t.active = false
		if t.empty do append(&candidates, t)
	}

	// Leere Kacheln freigeben, in die hinein keine Geburt möglich ist.
	for t in candidates {
		if tile_needed(t) do continue
		if t.changed {
			// Die Nachbarn haben Nachbarzellen verloren und müssen neu rechnen.
			for nb in t.nb do if nb != nil do nb.changed = true
		}
		tile_free(w, t)
	}
}

// Das niedrige Bit bestimmt den neuen Zustand: x0 → 00, x1 → 11.
// Zeilen, deren Belegung gleich bleibt, sind schon in dieser Form.
@(private)
settle_tile :: proc(w: ^World, t: ^Tile) {
	changed := false
	any: u64
	for y in 0 ..< TILE_SIZE {
		lo := t.next[y]
		any |= lo
		if lo == t.occ[y] do continue
		t.occ[y] = lo
		changed = true
		row := t.cells[y * WORDS_PER_ROW:][:WORDS_PER_ROW]
		for i in 0 ..< WORDS_PER_ROW {
			l := spread(u32(lo >> uint(i * 16)) & 0xFFFF)
			row[i] = l | (l << 1)
		}
	}
	if changed {
		t.changed = true
		t.version = next_version_atomic(w)
		update_border(t, any)
	}
	t.empty = any == 0
}

@(private)
ZERO_ROWS: [TILE_SIZE]u64

@(private)
neighbor_occ :: #force_inline proc(t: ^Tile) -> ^[TILE_SIZE]u64 {
	return t != nil ? &t.occ : &ZERO_ROWS
}

// Zählt die Nachbarn bitparallel (64 Zellen je Zeile) und schreibt die Zwischenzustände.
@(private)
compute_tile :: proc(w: ^World, t: ^Tile, birth, survival: ^Rule_List) {
	nw := neighbor_occ(t.nb[NW])
	no := neighbor_occ(t.nb[N])
	ne := neighbor_occ(t.nb[NE])
	we := neighbor_occ(t.nb[W])
	ea := neighbor_occ(t.nb[E])
	sw := neighbor_occ(t.nb[SW])
	so := neighbor_occ(t.nb[S])
	se := neighbor_occ(t.nb[SE])
	LAST :: TILE_SIZE - 1

	changed := false
	for y in 0 ..< TILE_SIZE {
		// Jeweils die Zeile der Kachel plus das angrenzende Wort links und rechts
		up, up_l, up_r: u64
		if y > 0 {
			up, up_l, up_r = t.occ[y - 1], we[y - 1], ea[y - 1]
		} else {
			up, up_l, up_r = no[LAST], nw[LAST], ne[LAST]
		}
		dn, dn_l, dn_r: u64
		if y < LAST {
			dn, dn_l, dn_r = t.occ[y + 1], we[y + 1], ea[y + 1]
		} else {
			dn, dn_l, dn_r = so[0], sw[0], se[0]
		}
		mid, mid_l, mid_r := t.occ[y], we[y], ea[y]

		// Schnellweg: Ohne besetzte Zellen in der Umgebung hat jede Zelle 0 Nachbarn und
		// (ohne B0) bleibt die Zeile leer; ihre Zellen sind bereits alle 00.
		if up | mid | dn == 0 && ((up_l | mid_l | dn_l) >> 63) == 0 && ((up_r | mid_r | dn_r) & 1) == 0 {
			t.next[y] = 0
			continue
		}

		// 4-Bit-Zähler als Bitebenen c0..c3
		c0, c1, c2, c3: u64
		add(&c0, &c1, &c2, &c3, shift_left(up, up_l))
		add(&c0, &c1, &c2, &c3, up)
		add(&c0, &c1, &c2, &c3, shift_right(up, up_r))
		add(&c0, &c1, &c2, &c3, shift_left(mid, mid_l))
		add(&c0, &c1, &c2, &c3, shift_right(mid, mid_r))
		add(&c0, &c1, &c2, &c3, shift_left(dn, dn_l))
		add(&c0, &c1, &c2, &c3, dn)
		add(&c0, &c1, &c2, &c3, shift_right(dn, dn_r))

		born := match_rule(birth, c0, c1, c2, c3)
		stay := match_rule(survival, c0, c1, c2, c3)

		// hohes Bit bleibt (besetzt bleibt besetzt bis zum nächsten Schritt),
		// niedriges Bit: besetzt → überlebt?, leer → wird geboren?
		hi := mid
		lo := (mid & stay) | (~mid & born)
		t.next[y] = lo
		if lo == hi do continue // keine Änderung: Zeile steht schon als 00/11 da

		changed = true
		row := t.cells[y * WORDS_PER_ROW:][:WORDS_PER_ROW]
		for i in 0 ..< WORDS_PER_ROW {
			sh := uint(i * 16)
			row[i] = spread(u32(lo >> sh) & 0xFFFF) | (spread(u32(hi >> sh) & 0xFFFF) << 1)
		}
	}
	if changed do t.version = next_version_atomic(w)
}

// Addiert eine Bitebene x (je Zelle 0 oder 1) auf den bitparallelen 4-Bit-Zähler.
@(private)
add :: #force_inline proc(c0, c1, c2, c3: ^u64, x: u64) {
	carry := c0^ & x
	c0^ ~= x
	t := c1^ & carry
	c1^ ~= carry
	carry = c2^ & t
	c2^ ~= t
	c3^ |= carry
}

// Linker Nachbar von Zelle x ist Bit x-1; Bit 0 bekommt Bit 63 des linken Nachbarworts.
@(private)
shift_left :: #force_inline proc(row, left: u64) -> u64 {
	return (row << 1) | (left >> 63)
}

@(private)
shift_right :: #force_inline proc(row, right: u64) -> u64 {
	return (row >> 1) | (right << 63)
}

// Liefert eine Maske aller Zellen, deren Nachbarzahl in der Regel enthalten ist.
@(private)
match_rule :: #force_inline proc(rule: ^Rule_List, c0, c1, c2, c3: u64) -> u64 {
	m: u64
	for n in rule.nums[:rule.n] {
		e := (n & 1 != 0 ? c0 : ~c0)
		e &= (n & 2 != 0 ? c1 : ~c1)
		e &= (n & 4 != 0 ? c2 : ~c2)
		e &= (n & 8 != 0 ? c3 : ~c3)
		m |= e
	}
	return m
}

// 16 Bits auf jede zweite Bitposition verteilen (Bit i → Bit 2i).
@(private)
spread :: #force_inline proc(x16: u32) -> u32 {
	x := x16 & 0xFFFF
	x = (x | (x << 8)) & 0x00FF_00FF
	x = (x | (x << 4)) & 0x0F0F_0F0F
	x = (x | (x << 2)) & 0x3333_3333
	x = (x | (x << 1)) & LO_BITS
	return x
}
