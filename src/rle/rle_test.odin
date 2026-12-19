package rle

import "core:testing"
import "../sim"

@(test)
test_parse_glider_gun :: proc(t: ^testing.T) {
	text := `#N Gosper glider gun
x = 36, y = 9, rule = B3/S23
24bo$22bobo$12b2o6b2o12b2o$11bo3bo4b2o12b2o$2o8bo5bo3b2o$2o8bo3bob2o4b
obo$10bo5bo7bo$11bo3bo$12b2o!`
	p, err := parse(text)
	defer pattern_destroy(&p)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, p.width, 36)
	testing.expect_value(t, p.height, 9)
	testing.expect_value(t, len(p.cells), 36)
	testing.expect_value(t, p.rules, sim.CONWAY)
	testing.expect(t, !p.has_offset)
}

@(test)
test_round_trip :: proc(t: ^testing.T) {
	cells := [][2]int{{11, 20}, {12, 21}, {10, 22}, {11, 22}, {12, 22}, {40, 20}, {41, 20}, {42, 20}, {90, 70}}
	rules := sim.Rules{birth = {3, 6}, survival = {2, 3}}
	text := write(cells, rules, "0.2.0", context.temp_allocator)

	p, err := parse(text)
	defer pattern_destroy(&p)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, p.rules, rules)
	testing.expect(t, p.has_offset)
	testing.expect_value(t, p.offset, [2]int{10, 20})
	testing.expect_value(t, len(p.cells), len(cells))
	for c in cells {
		found := false
		for q in p.cells do if q + p.offset == c do found = true
		testing.expectf(t, found, "Zelle %v fehlt", c)
	}
}

@(test)
test_write_long_runs :: proc(t: ^testing.T) {
	cells: [dynamic][2]int
	defer delete(cells)
	for x in 0 ..< 100 do append(&cells, [2]int{x, 0})
	append(&cells, [2]int{0, 5})
	text := write(cells[:], sim.CONWAY, "0.2.0", context.temp_allocator)
	testing.expect_value(t, text, "#C gol 0.2.0\n#R 0 0\nx = 100, y = 6, rule = B3/S23\n100o5$o!\n")
}

@(test)
test_parse_rule :: proc(t: ^testing.T) {
	r, ok := parse_rule("B36/S23")
	testing.expect(t, ok && r == sim.Rules{birth = {3, 6}, survival = {2, 3}})
	r, ok = parse_rule("b3/s23")
	testing.expect(t, ok && r == sim.CONWAY)
	r, ok = parse_rule("23/3")
	testing.expect(t, ok && r == sim.CONWAY)
	r, ok = parse_rule("B3S23")
	testing.expect(t, ok && r == sim.CONWAY)
	_, ok = parse_rule("B39/S23")
	testing.expect(t, !ok)
	_, ok = parse_rule("B3/S23V")
	testing.expect(t, !ok)
	_, ok = parse_rule("B03/S23")
	testing.expect(t, !ok)
	_, ok = parse_rule("23/03")
	testing.expect(t, !ok)
}

@(test)
test_parse_errors :: proc(t: ^testing.T) {
	p, err := parse("x = 2, y = 1\n3o!")
	pattern_destroy(&p)
	testing.expect_value(t, err, Error.Format)
	p, err = parse("x = 3, y = 3, rule = B3/S23\nbo$2b?o!")
	pattern_destroy(&p)
	testing.expect_value(t, err, Error.Format)
	p, err = parse("x = 3, y = 3, rule = Life\nbo!")
	pattern_destroy(&p)
	testing.expect_value(t, err, Error.Rule)
}
