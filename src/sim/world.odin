// Paket sim: reine Simulationslogik, ohne Abhängigkeit von raylib oder anderem Rendering.
package sim

import "base:intrinsics"
import "core:math/rand"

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

// Breite muss ein Vielfaches davon sein (Belegungsebene arbeitet mit u64).
WIDTH_ALIGN :: 64

LO_BITS :: u32(0x5555_5555) // niedrige Bits aller 16 Zellen
HI_BITS :: u32(0xAAAA_AAAA) // hohe Bits („besetzt“) aller 16 Zellen

// Moore-Nachbarschaft: höchstens 8 besetzte Nachbarn.
MAX_NEIGHBORS :: 8

// Menge der Nachbarzahlen 0..8, für die eine Regel greift.
Rule :: bit_set[0 ..= MAX_NEIGHBORS; u16]

Rules :: struct {
	birth:    Rule, // leere Zelle → entstehend
	survival: Rule, // lebende Zelle bleibt lebend, sonst → sterbend
}

CONWAY :: Rules {
	birth    = {3},
	survival = {2, 3},
}

// Endliche Welt auf einem Torus.
World :: struct {
	width, height:  int,
	words_per_row:  int, // u32-Wörter pro Zeile im Zellspeicher
	cells:          []u32,
	generation:     u64,
	// Arbeitsspeicher für den Rechenschritt: ein Bit „besetzt“ pro Zelle.
	occ:            []u64,
	occ_words_row:  int,
}

world_init :: proc(w: ^World, width, height: int, allocator := context.allocator) {
	assert(width > 0 && width % WIDTH_ALIGN == 0, "Breite muss ein Vielfaches von 64 sein")
	assert(height > 0)
	w.width = width
	w.height = height
	w.words_per_row = width / CELLS_PER_WORD
	w.occ_words_row = width / 64
	w.cells = make([]u32, w.words_per_row * height, allocator)
	w.occ = make([]u64, w.occ_words_row * height, allocator)
	w.generation = 0
}

world_destroy :: proc(w: ^World, allocator := context.allocator) {
	delete(w.cells, allocator)
	delete(w.occ, allocator)
	w^ = {}
}

world_clear :: proc(w: ^World) {
	for &c in w.cells do c = 0
	w.generation = 0
}

// Füllt die Welt zufällig mit lebenden Zellen (Dichte 0..1).
world_randomize :: proc(w: ^World, density: f32) {
	for y in 0 ..< w.height {
		for x in 0 ..< w.width {
			set_cell(w, x, y, rand.float32() < density ? .Alive : .Dead)
		}
	}
	w.generation = 0
}

in_bounds :: #force_inline proc(w: ^World, x, y: int) -> bool {
	return x >= 0 && y >= 0 && x < w.width && y < w.height
}

get_cell :: #force_inline proc(w: ^World, x, y: int) -> State {
	word := w.cells[y * w.words_per_row + x / CELLS_PER_WORD]
	shift := uint(x % CELLS_PER_WORD) * BITS_PER_CELL
	return State((word >> shift) & CELL_MASK)
}

set_cell :: #force_inline proc(w: ^World, x, y: int, s: State) {
	word := &w.cells[y * w.words_per_row + x / CELLS_PER_WORD]
	shift := uint(x % CELLS_PER_WORD) * BITS_PER_CELL
	word^ = (word^ & ~(u32(CELL_MASK) << shift)) | (u32(s) << shift)
}

// Anzahl besetzter Zellen (Zustand 10 oder 11).
population :: proc(w: ^World) -> int {
	n := 0
	for c in w.cells do n += int(intrinsics.count_ones(c & HI_BITS))
	return n
}

// Koordinaten aller besetzten Zellen (Zustand 10 oder 11).
occupied_cells :: proc(w: ^World, allocator := context.allocator) -> [dynamic][2]int {
	cells := make([dynamic][2]int, 0, population(w), allocator)
	for y in 0 ..< w.height {
		for x in 0 ..< w.width {
			if u8(get_cell(w, x, y)) & 0b10 != 0 do append(&cells, [2]int{x, y})
		}
	}
	return cells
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
settle :: proc(w: ^World) {
	// Das niedrige Bit bestimmt den neuen Zustand: x0 → 00, x1 → 11.
	for &c in w.cells {
		lo := c & LO_BITS
		c = lo | (lo << 1)
	}
}

@(private)
compute :: proc(w: ^World, rules: Rules) {
	// 1. Belegungsebene aufbauen: hohe Bits je 4 Wörter (64 Zellen) in ein u64.
	for y in 0 ..< w.height {
		src := w.cells[y * w.words_per_row:]
		dst := w.occ[y * w.occ_words_row:]
		for k in 0 ..< w.occ_words_row {
			b := k * 4
			dst[k] =
				u64(compress_hi(src[b + 0])) |
				u64(compress_hi(src[b + 1])) << 16 |
				u64(compress_hi(src[b + 2])) << 32 |
				u64(compress_hi(src[b + 3])) << 48
		}
	}

	// 2. Nachbarn bitparallel zählen (64 Zellen je Durchgang) und Regeln anwenden.
	n := w.occ_words_row
	for y in 0 ..< w.height {
		up := w.occ[((y + w.height - 1) % w.height) * n:][:n]
		mid := w.occ[y * n:][:n]
		dn := w.occ[((y + 1) % w.height) * n:][:n]
		out := w.cells[y * w.words_per_row:]

		for k in 0 ..< n {
			kl := (k + n - 1) % n
			kr := (k + 1) % n

			// 4-Bit-Zähler als Bitebenen c0..c3
			c0, c1, c2, c3: u64
			add(&c0, &c1, &c2, &c3, shift_left(up, k, kl))
			add(&c0, &c1, &c2, &c3, up[k])
			add(&c0, &c1, &c2, &c3, shift_right(up, k, kr))
			add(&c0, &c1, &c2, &c3, shift_left(mid, k, kl))
			add(&c0, &c1, &c2, &c3, shift_right(mid, k, kr))
			add(&c0, &c1, &c2, &c3, shift_left(dn, k, kl))
			add(&c0, &c1, &c2, &c3, dn[k])
			add(&c0, &c1, &c2, &c3, shift_right(dn, k, kr))

			occ := mid[k]
			born := match_rule(rules.birth, c0, c1, c2, c3)
			stay := match_rule(rules.survival, c0, c1, c2, c3)

			// hohes Bit bleibt (besetzt bleibt besetzt bis zum nächsten Schritt),
			// niedriges Bit: besetzt → überlebt?, leer → wird geboren?
			hi := occ
			lo := (occ & stay) | (~occ & born)

			b := k * 4
			for i in 0 ..< 4 {
				sh := uint(i * 16)
				h16 := u32(hi >> sh) & 0xFFFF
				l16 := u32(lo >> sh) & 0xFFFF
				out[b + i] = spread(l16) | (spread(h16) << 1)
			}
		}
	}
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

// Linker Nachbar von Zelle x ist Bit x-1: Wort nach links schieben, Übertrag aus dem Vorgängerwort.
@(private)
shift_left :: #force_inline proc(row: []u64, k, kl: int) -> u64 {
	return (row[k] << 1) | (row[kl] >> 63)
}

@(private)
shift_right :: #force_inline proc(row: []u64, k, kr: int) -> u64 {
	return (row[k] >> 1) | (row[kr] << 63)
}

// Liefert eine Maske aller Zellen, deren Nachbarzahl in der Regel enthalten ist.
@(private)
match_rule :: #force_inline proc(rule: Rule, c0, c1, c2, c3: u64) -> u64 {
	m: u64
	for n in 0 ..= MAX_NEIGHBORS {
		if n not_in rule do continue
		e := (n & 1 != 0 ? c0 : ~c0)
		e &= (n & 2 != 0 ? c1 : ~c1)
		e &= (n & 4 != 0 ? c2 : ~c2)
		e &= (n & 8 != 0 ? c3 : ~c3)
		m |= e
	}
	return m
}

// Hohe Bits der 16 Zellen eines Worts zu 16 aufeinanderfolgenden Bits zusammenziehen.
@(private)
compress_hi :: #force_inline proc(word: u32) -> u32 {
	x := (word >> 1) & LO_BITS
	x = (x | (x >> 1)) & 0x3333_3333
	x = (x | (x >> 2)) & 0x0F0F_0F0F
	x = (x | (x >> 4)) & 0x00FF_00FF
	x = (x | (x >> 8)) & 0x0000_FFFF
	return x
}

// Umkehrung: 16 Bits auf jede zweite Bitposition verteilen.
@(private)
spread :: #force_inline proc(x16: u32) -> u32 {
	x := x16 & 0xFFFF
	x = (x | (x << 8)) & 0x00FF_00FF
	x = (x | (x << 4)) & 0x0F0F_0F0F
	x = (x | (x << 2)) & 0x3333_3333
	x = (x | (x << 1)) & LO_BITS
	return x
}
