// Paket rle: Lesen und Schreiben von Mustern im RLE-Format (Golly, LifeViewer, conwaylife.com).
package rle

import "core:slice"
import "core:strconv"
import "core:strings"
import "../sim"

MAX_LINE   :: 70 // übliche maximale Zeilenlänge im RLE-Rumpf
MAX_EXTENT :: 1 << 24 // Schutz vor unsinnigen Laufzahlen in fremden Dateien

Pattern :: struct {
	width, height: int,
	offset:        [2]int, // linke obere Ecke (#R bzw. #P)
	has_offset:    bool,
	rules:         sim.Rules,
	cells:         [dynamic][2]int, // lebende Zellen relativ zur linken oberen Ecke
}

Error :: enum {
	None,
	Format,
	Rule,
}

pattern_destroy :: proc(p: ^Pattern) {
	delete(p.cells)
	p^ = {}
}

// Regel als „B3/S23“.
rule_string :: proc(r: sim.Rules, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_byte(&b, 'B')
	for n in 0 ..= sim.MAX_NEIGHBORS do if n in r.birth do strings.write_int(&b, n)
	strings.write_string(&b, "/S")
	for n in 0 ..= sim.MAX_NEIGHBORS do if n in r.survival do strings.write_int(&b, n)
	return strings.to_string(b)
}

// Versteht „B3/S23“, „b3/s23“, „B3S23“ und die alte Schreibweise „23/3“ (Überleben/Geburt).
// Regeln mit B0 werden abgelehnt.
parse_rule :: proc(s: string) -> (r: sim.Rules, ok: bool) {
	Mode :: enum {
		None,
		Birth,
		Survival,
	}
	lettered := strings.contains_any(s, "bBsS")
	mode := lettered ? Mode.None : Mode.Survival
	for ch in s {
		switch ch {
		case 'b', 'B':
			mode = .Birth
		case 's', 'S':
			mode = .Survival
		case '/':
			if !lettered do mode = .Birth
		case ' ', '\t':
		case '0' ..= '8':
			n := int(ch - '0')
			switch mode {
			case .Birth:
				r.birth += {n}
			case .Survival:
				r.survival += {n}
			case .None:
				return {}, false
			}
		case:
			return {}, false
		}
	}
	// B0 ist in einer unendlichen Welt nicht darstellbar.
	if 0 in r.birth do return {}, false
	return r, true
}

parse :: proc(text: string, allocator := context.allocator) -> (p: Pattern, err: Error) {
	p.cells = make([dynamic][2]int, allocator)
	p.rules = sim.CONWAY // RLE ohne Regelangabe meint Conway
	has_size := false

	body := strings.builder_make(context.temp_allocator)
	header_done := false
	it := text
	for raw_line in strings.split_lines_iterator(&it) {
		line := strings.trim_space(raw_line)
		if len(line) == 0 do continue

		if !header_done && line[0] == '#' {
			if len(line) < 2 do continue
			switch line[1] {
			case 'R', 'P':
				fields := strings.fields(line[2:], context.temp_allocator)
				if len(fields) >= 2 {
					x, ok1 := strconv.parse_int(fields[0])
					y, ok2 := strconv.parse_int(fields[1])
					if ok1 && ok2 {
						p.offset = {x, y}
						p.has_offset = true
					}
				}
			case 'r':
				rules, ok := parse_rule(strings.trim_space(line[2:]))
				if !ok do return p, .Rule
				p.rules = rules
			}
			continue
		}

		if !header_done && line[0] == 'x' {
			header_done = true
			for part in strings.split(line, ",", context.temp_allocator) {
				key, _, value := strings.partition(part, "=")
				key = strings.trim_space(key)
				value = strings.trim_space(value)
				switch key {
				case "x":
					v, ok := strconv.parse_int(value)
					if !ok || v < 0 do return p, .Format
					p.width = v
				case "y":
					v, ok := strconv.parse_int(value)
					if !ok || v < 0 do return p, .Format
					p.height = v
				case "rule":
					rules, ok := parse_rule(value)
					if !ok do return p, .Rule
					p.rules = rules
				}
			}
			has_size = true
			continue
		}

		header_done = true
		strings.write_string(&body, line)
	}

	// Rumpf: <Anzahl><Zeichen>, b/. = tot, andere Buchstaben = lebend, $ = Zeilenende, ! = Ende
	x, y, count := 0, 0, 0
	max_x, max_y := 0, 0
	body_loop: for ch in strings.to_string(body) {
		switch ch {
		case '0' ..= '9':
			count = count * 10 + int(ch - '0')
			if count > MAX_EXTENT do return p, .Format
			continue body_loop
		case ' ', '\t':
			continue body_loop
		case '!':
			break body_loop
		}
		n := max(count, 1)
		count = 0
		if x + n > MAX_EXTENT || y + n > MAX_EXTENT do return p, .Format
		switch ch {
		case 'b', '.':
			x += n
		case '$':
			y += n
			x = 0
		case 'a' ..= 'z', 'A' ..= 'Z':
			for _ in 0 ..< n {
				append(&p.cells, [2]int{x, y})
				x += 1
			}
			max_x = max(max_x, x)
			max_y = max(max_y, y + 1)
		case:
			return p, .Format
		}
	}

	if !has_size {
		p.width, p.height = max_x, max_y
	} else if max_x > p.width || max_y > p.height {
		return p, .Format
	}
	return p, .None
}

// Schreibt die Zellen (absolute Koordinaten) als RLE; die linke obere Ecke landet in #R.
write :: proc(cells: [][2]int, rules: sim.Rules, version: string, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, "#C gol ")
	strings.write_string(&b, version)
	strings.write_byte(&b, '\n')

	if len(cells) == 0 {
		strings.write_string(&b, "x = 0, y = 0, rule = ")
		strings.write_string(&b, rule_string(rules))
		strings.write_string(&b, "\n!\n")
		return strings.to_string(b)
	}

	sorted := slice.clone(cells, context.temp_allocator)
	slice.sort_by(sorted, proc(a, b: [2]int) -> bool {return a.y < b.y || (a.y == b.y && a.x < b.x)})
	lo, hi := sorted[0], sorted[0]
	for c in sorted {
		lo = {min(lo.x, c.x), min(lo.y, c.y)}
		hi = {max(hi.x, c.x), max(hi.y, c.y)}
	}

	strings.write_string(&b, "#R ")
	strings.write_int(&b, lo.x)
	strings.write_byte(&b, ' ')
	strings.write_int(&b, lo.y)
	strings.write_string(&b, "\nx = ")
	strings.write_int(&b, hi.x - lo.x + 1)
	strings.write_string(&b, ", y = ")
	strings.write_int(&b, hi.y - lo.y + 1)
	strings.write_string(&b, ", rule = ")
	strings.write_string(&b, rule_string(rules))
	strings.write_byte(&b, '\n')

	line_len := 0
	emit :: proc(b: ^strings.Builder, line_len: ^int, n: int, tag: byte) {
		buf: [24]byte
		tok := strings.builder_from_bytes(buf[:])
		if n > 1 do strings.write_int(&tok, n)
		strings.write_byte(&tok, tag)
		s := strings.to_string(tok)
		if line_len^ + len(s) > MAX_LINE {
			strings.write_byte(b, '\n')
			line_len^ = 0
		}
		strings.write_string(b, s)
		line_len^ += len(s)
	}

	row, col := lo.y, lo.x
	i := 0
	for i < len(sorted) {
		c := sorted[i]
		if c.y > row {
			emit(&b, &line_len, c.y - row, '$')
			row, col = c.y, lo.x
		}
		if c.x > col do emit(&b, &line_len, c.x - col, 'b')
		// Lauf lebender Zellen
		run := 1
		for i + run < len(sorted) && sorted[i + run].y == c.y && sorted[i + run].x == c.x + run do run += 1
		emit(&b, &line_len, run, 'o')
		col = c.x + run
		i += run
	}
	emit(&b, &line_len, 1, '!')
	strings.write_byte(&b, '\n')
	return strings.to_string(b)
}
