package main

import "core:c"
import "core:fmt"
import "core:math"
import "core:path/filepath"
import "core:strings"
import rl "vendor:raylib"
import "rle"
import "sim"

GRID_W :: 128
GRID_H :: 128

FONT_SIZE     :: 18
TOOLBAR_H     :: 44
STATUSBAR_H   :: 28
TITLE_H       :: 24 // Titelleiste eines raygui-Fensters
PAD           :: 8
CTRL_H        :: TOOLBAR_H - 2 * PAD
RANDOM_DENSITY :: 0.3

ZOOM_MIN      :: 0.5
ZOOM_MAX      :: 80.0
ZOOM_STEP     :: 1.15
GRID_MIN_ZOOM :: 4.0 // darunter wird das Gitter nicht gezeichnet

MAX_STEPS_PER_FRAME :: 2000

// Wählbare Geschwindigkeiten in Generationen pro Sekunde.
SPEEDS := [?]f64{1, 2, 5, 10, 20, 50, 100, 200, 500, 1000}

Tool :: enum c.int {
	Draw,
	Pan,
}

Colors :: struct {
	background: rl.Color,
	states:     [sim.State]rl.Color,
}

DEFAULT_COLORS :: Colors {
	background = rl.WHITE,
	states = {.Dead = rl.WHITE, .Nascent = rl.LIGHTGRAY, .Dying = rl.DARKGRAY, .Alive = rl.BLACK},
}

Modal :: enum {
	None,
	Confirm_Load,
	Message,
}

Panel :: struct {
	rect:     rl.Rectangle,
	open:     bool,
	dragging: bool,
}

App :: struct {
	world:      sim.World,
	rules:      sim.Rules,
	colors:     Colors,

	// Simulationstakt (unabhängig von der Bildrate)
	running:    bool,
	speed_idx:  int,
	acc:        f64,

	// Ansicht
	cam:        rl.Camera2D,
	show_grid:  bool,
	tex:        rl.Texture2D,
	pixels:     []rl.Color,
	dirty:      bool,
	font:       rl.Font,

	// Eingabe
	tool:       Tool,
	panning:    bool,
	painting:   bool,
	paint_with: sim.State,
	last_cell:  [2]int,

	// Konfigurationsfenster
	rules_win:  Panel,
	colors_win: Panel,
	color_sel:  int, // 0 = Hintergrund, 1..4 = Zustände 00..11
	lang_edit:  bool,
	lang_rect:  rl.Rectangle,

	// Laden/Speichern
	modal:      Modal,
	message:    cstring,
	dialog:     ^File_Dialog,
	last_dir:   string,
}

main :: proc() {
	rl.SetConfigFlags({.WINDOW_RESIZABLE, .VSYNC_HINT})
	rl.InitWindow(1280, 800, "gol")
	defer rl.CloseWindow()
	rl.SetWindowMinSize(1280, 600)
	rl.SetExitKey(.KEY_NULL)

	app_dir := string(rl.GetApplicationDirectory())
	if !i18n_load(strings.concatenate({app_dir, "lang"}, context.temp_allocator)) {
		fmt.eprintln("No language files found in", app_dir, "lang/")
		return
	}
	settings, settings_ok := settings_load()
	if !settings_ok || !i18n_set(settings.language) {
		i18n_set(system_language())
	}

	app := App {
		rules     = sim.CONWAY,
		colors    = DEFAULT_COLORS,
		show_grid = true,
		dirty     = true,
		rules_win = {rect = {40, TOOLBAR_H + 20, 0, 0}},
		colors_win = {rect = {560, TOOLBAR_H + 20, 0, 0}},
	}
	if settings_ok && len(settings.last_dir) > 0 {
		app.last_dir = settings.last_dir
	} else {
		app.last_dir = strings.concatenate({app_dir, "patterns"})
	}
	sim.world_init(&app.world, GRID_W, GRID_H)
	defer sim.world_destroy(&app.world)

	app.pixels = make([]rl.Color, GRID_W * GRID_H)
	defer delete(app.pixels)
	img := rl.GenImageColor(GRID_W, GRID_H, rl.WHITE)
	app.tex = rl.LoadTextureFromImage(img)
	rl.UnloadImage(img)
	defer rl.UnloadTexture(app.tex)

	codepoints := i18n_codepoints(context.temp_allocator)
	font_path := strings.concatenate({app_dir, "assets/fonts/DejaVuSans.ttf"}, context.temp_allocator)
	app.font = rl.LoadFontEx(
		strings.clone_to_cstring(font_path, context.temp_allocator),
		FONT_SIZE,
		raw_data(codepoints),
		c.int(len(codepoints)),
	)
	defer rl.UnloadFont(app.font)
	rl.GuiSetFont(app.font)
	rl.GuiSetStyle(.DEFAULT, c.int(rl.GuiDefaultProperty.TEXT_SIZE), FONT_SIZE)
	rl.GuiEnableTooltip()

	update_window_title()
	fit_view(&app)
	free_all(context.temp_allocator)

	for !rl.WindowShouldClose() {
		poll_file_dialog(&app)
		handle_input(&app)
		tick(&app)
		draw(&app)
		free_all(context.temp_allocator)
	}
}

update_window_title :: proc() {
	rl.SetWindowTitle(fmt.ctprintf("%s %s", tr("app.title"), VERSION))
}

// Ganze Welt mittig in den freien Bereich einpassen.
fit_view :: proc(app: ^App) {
	sw := f32(rl.GetScreenWidth())
	sh := f32(rl.GetScreenHeight()) - TOOLBAR_H - STATUSBAR_H
	app.cam.zoom = 0.9 * min(sw / GRID_W, sh / GRID_H)
	app.cam.target = {GRID_W / 2, GRID_H / 2}
	app.cam.offset = {sw / 2, TOOLBAR_H + sh / 2}
}

// ---------------------------------------------------------------------------
// Simulation: läuft mit eigener Rate, entkoppelt von der Bildwiederholrate.
// ---------------------------------------------------------------------------

tick :: proc(app: ^App) {
	if !app.running {
		app.acc = 0
		return
	}
	interval := 1.0 / SPEEDS[app.speed_idx]
	app.acc += f64(rl.GetFrameTime())
	steps := 0
	for app.acc >= interval && steps < MAX_STEPS_PER_FRAME {
		sim.step(&app.world, app.rules)
		app.acc -= interval
		steps += 1
	}
	if steps == MAX_STEPS_PER_FRAME do app.acc = 0
	if steps > 0 do app.dirty = true
}

// ---------------------------------------------------------------------------
// Eingabe in der Welt (Zeichnen, Verschieben, Zoomen)
// ---------------------------------------------------------------------------

mouse_over_ui :: proc(app: ^App) -> bool {
	m := rl.GetMousePosition()
	if m.y < TOOLBAR_H || m.y >= f32(rl.GetScreenHeight()) - STATUSBAR_H do return true
	if app.lang_edit do return true
	for p in ([]^Panel{&app.rules_win, &app.colors_win}) {
		if p.open && rl.CheckCollisionPointRec(m, p.rect) do return true
	}
	return false
}

// Fenster an der Titelleiste verschieben. Liefert true, solange ein Fenster gezogen wird.
drag_panels :: proc(app: ^App) -> bool {
	m := rl.GetMousePosition()
	sw := f32(rl.GetScreenWidth())
	sh := f32(rl.GetScreenHeight())
	// Oberstes (zuletzt gezeichnetes) Fenster zuerst
	panels := []^Panel{&app.colors_win, &app.rules_win}
	grabbed := false
	for p in panels {
		if !p.open {
			p.dragging = false
			continue
		}
		title := rl.Rectangle{p.rect.x, p.rect.y, p.rect.width - TITLE_H, TITLE_H}
		if !grabbed && rl.IsMouseButtonPressed(.LEFT) && rl.CheckCollisionPointRec(m, title) {
			p.dragging = true
			grabbed = true
		}
		if p.dragging {
			if rl.IsMouseButtonDown(.LEFT) {
				d := rl.GetMouseDelta()
				p.rect.x += d.x
				p.rect.y += d.y
			} else {
				p.dragging = false
			}
		}
		p.rect.x = clamp(p.rect.x, 0, max(0, sw - p.rect.width))
		p.rect.y = clamp(p.rect.y, TOOLBAR_H, max(TOOLBAR_H, sh - STATUSBAR_H - p.rect.height))
	}
	return app.rules_win.dragging || app.colors_win.dragging
}

mouse_cell :: proc(app: ^App) -> [2]int {
	w := rl.GetScreenToWorld2D(rl.GetMousePosition(), app.cam)
	return {int(math.floor(w.x)), int(math.floor(w.y))}
}

handle_input :: proc(app: ^App) {
	if app.modal != .None || app.dialog != nil do return
	if drag_panels(app) do return
	over_ui := mouse_over_ui(app)

	// Zoomen um die Mausposition
	if wheel := rl.GetMouseWheelMove(); wheel != 0 && !over_ui {
		m := rl.GetMousePosition()
		app.cam.target = rl.GetScreenToWorld2D(m, app.cam)
		app.cam.offset = m
		app.cam.zoom = clamp(app.cam.zoom * math.pow(f32(ZOOM_STEP), wheel), ZOOM_MIN, ZOOM_MAX)
	}

	// Verschieben: mittlere Taste immer, linke Taste mit dem Verschiebe-Werkzeug
	pan_button: rl.MouseButton = app.tool == .Pan ? .LEFT : .MIDDLE
	if !over_ui && (rl.IsMouseButtonPressed(.MIDDLE) || rl.IsMouseButtonPressed(pan_button)) {
		app.panning = true
	}
	if app.panning {
		if rl.IsMouseButtonDown(.MIDDLE) || rl.IsMouseButtonDown(pan_button) {
			app.cam.target -= rl.GetMouseDelta() / app.cam.zoom
		} else {
			app.panning = false
		}
	}

	// Zeichnen: links setzen (11), rechts löschen (00)
	if app.tool == .Draw && !app.panning {
		if !over_ui {
			if rl.IsMouseButtonPressed(.LEFT) {
				app.painting, app.paint_with = true, .Alive
				app.last_cell = mouse_cell(app)
			} else if rl.IsMouseButtonPressed(.RIGHT) {
				app.painting, app.paint_with = true, .Dead
				app.last_cell = mouse_cell(app)
			}
		}
		if app.painting {
			button: rl.MouseButton = app.paint_with == .Alive ? .LEFT : .RIGHT
			if rl.IsMouseButtonDown(button) {
				cell := mouse_cell(app)
				paint_line(app, app.last_cell, cell, app.paint_with)
				app.last_cell = cell
			} else {
				app.painting = false
			}
		}
	} else {
		app.painting = false
	}
}

// Bresenham-Linie, damit bei schnellen Mausbewegungen keine Lücken entstehen.
paint_line :: proc(app: ^App, a, b: [2]int, s: sim.State) {
	dx := abs(b.x - a.x)
	dy := -abs(b.y - a.y)
	sx := a.x < b.x ? 1 : -1
	sy := a.y < b.y ? 1 : -1
	err := dx + dy
	p := a
	for {
		if sim.in_bounds(&app.world, p.x, p.y) {
			sim.set_cell(&app.world, p.x, p.y, s)
			app.dirty = true
		}
		if p == b do break
		e2 := 2 * err
		if e2 >= dy {
			err += dy
			p.x += sx
		}
		if e2 <= dx {
			err += dx
			p.y += sy
		}
	}
}

// ---------------------------------------------------------------------------
// Rendering
// ---------------------------------------------------------------------------

update_texture :: proc(app: ^App) {
	w := &app.world
	for y in 0 ..< w.height {
		row := app.pixels[y * w.width:]
		for x in 0 ..< w.width do row[x] = app.colors.states[sim.get_cell(w, x, y)]
	}
	rl.UpdateTexture(app.tex, raw_data(app.pixels))
}

// Linienfarbe, die sich vom Farbton toter Zellen abhebt.
contrast_color :: proc(bg: rl.Color, alpha: u8) -> rl.Color {
	lum := 0.299 * f32(bg.r) + 0.587 * f32(bg.g) + 0.114 * f32(bg.b)
	return lum > 128 ? {0, 0, 0, alpha} : {255, 255, 255, alpha}
}

draw_world :: proc(app: ^App) {
	rl.BeginMode2D(app.cam)
	defer rl.EndMode2D()

	full := rl.Rectangle{0, 0, GRID_W, GRID_H}
	rl.DrawTexturePro(app.tex, full, full, {}, 0, rl.WHITE)

	if app.show_grid && app.cam.zoom >= GRID_MIN_ZOOM {
		tl := rl.GetScreenToWorld2D({0, 0}, app.cam)
		br := rl.GetScreenToWorld2D({f32(rl.GetScreenWidth()), f32(rl.GetScreenHeight())}, app.cam)
		x0 := clamp(int(math.floor(tl.x)), 0, GRID_W)
		x1 := clamp(int(math.ceil(br.x)), 0, GRID_W)
		y0 := clamp(int(math.floor(tl.y)), 0, GRID_H)
		y1 := clamp(int(math.ceil(br.y)), 0, GRID_H)
		col := contrast_color(app.colors.states[.Dead], 40)
		for x in x0 ..= x1 do rl.DrawLineV({f32(x), f32(y0)}, {f32(x), f32(y1)}, col)
		for y in y0 ..= y1 do rl.DrawLineV({f32(x0), f32(y)}, {f32(x1), f32(y)}, col)
	}

	// Rand der Welt, damit sie auch bei gleichen Farben erkennbar bleibt
	border := contrast_color(app.colors.background, 120)
	rl.DrawLineV({0, 0}, {GRID_W, 0}, border)
	rl.DrawLineV({0, GRID_H}, {GRID_W, GRID_H}, border)
	rl.DrawLineV({0, 0}, {0, GRID_H}, border)
	rl.DrawLineV({GRID_W, 0}, {GRID_W, GRID_H}, border)
}

draw :: proc(app: ^App) {
	if app.dirty {
		update_texture(app)
		app.dirty = false
	}

	rl.BeginDrawing()
	defer rl.EndDrawing()
	rl.ClearBackground(app.colors.background)
	draw_world(app)

	blocked := app.modal != .None || app.dialog != nil
	if app.lang_edit || blocked do rl.GuiLock()
	draw_toolbar(app)
	draw_statusbar(app)
	draw_rules_window(app)
	draw_colors_window(app)
	if !blocked do rl.GuiUnlock()
	draw_language_dropdown(app) // zuletzt, damit die Liste über allem liegt
	rl.GuiUnlock()
	draw_modal(app)
}

// ---------------------------------------------------------------------------
// Oberfläche
// ---------------------------------------------------------------------------

text_width :: proc(app: ^App, text: cstring) -> f32 {
	spacing := f32(rl.GuiGetStyle(.DEFAULT, c.int(rl.GuiDefaultProperty.TEXT_SPACING)))
	return rl.MeasureTextEx(app.font, text, FONT_SIZE, spacing).x
}

button_width :: proc(app: ^App, texts: ..cstring) -> f32 {
	w: f32 = 0
	for t in texts do w = max(w, text_width(app, t))
	return w + 2 * 12
}

draw_toolbar :: proc(app: ^App) {
	sw := f32(rl.GetScreenWidth())
	rl.GuiPanel({0, 0, sw, TOOLBAR_H}, nil)
	x: f32 = PAD
	y: f32 = PAD

	// Laden/Speichern
	rl.GuiSetTooltip(tr("tip.load"))
	if rl.GuiButton({x, y, CTRL_H, CTRL_H}, rl.GuiIconText(.ICON_FILE_OPEN, nil)) do request_load(app)
	x += CTRL_H + PAD
	rl.GuiSetTooltip(tr("tip.save"))
	if rl.GuiButton({x, y, CTRL_H, CTRL_H}, rl.GuiIconText(.ICON_FILE_SAVE, nil)) do start_file_dialog(app, .Save)
	rl.GuiSetTooltip(nil)
	x += CTRL_H + 2 * PAD

	// Start/Pause
	w := button_width(app, tr("btn.start"), tr("btn.pause"))
	if rl.GuiButton({x, y, w, CTRL_H}, app.running ? tr("btn.pause") : tr("btn.start")) {
		app.running = !app.running
	}
	x += w + PAD

	// Einzelschritt (nur im Pausenzustand)
	w = button_width(app, tr("btn.step"))
	if app.running do rl.GuiDisable()
	if rl.GuiButton({x, y, w, CTRL_H}, tr("btn.step")) {
		sim.step(&app.world, app.rules)
		app.dirty = true
	}
	rl.GuiEnable()
	x += w + 2 * PAD

	// Geschwindigkeit
	rl.GuiSetTooltip(tr("tip.slower"))
	if rl.GuiButton({x, y, CTRL_H, CTRL_H}, tr("btn.slower")) do app.speed_idx = max(app.speed_idx - 1, 0)
	x += CTRL_H + PAD
	w = text_width(app, fmt.ctprintf("%v %s", SPEEDS[len(SPEEDS) - 1], tr("unit.gps"))) + PAD
	rl.GuiSetTooltip(nil)
	rl.GuiLabel({x, y, w, CTRL_H}, fmt.ctprintf("%v %s", SPEEDS[app.speed_idx], tr("unit.gps")))
	x += w
	rl.GuiSetTooltip(tr("tip.faster"))
	if rl.GuiButton({x, y, CTRL_H, CTRL_H}, tr("btn.faster")) do app.speed_idx = min(app.speed_idx + 1, len(SPEEDS) - 1)
	rl.GuiSetTooltip(nil)
	x += CTRL_H + 2 * PAD

	// Werkzeug
	w = button_width(app, tr("tool.draw"), tr("tool.pan"))
	active := c.int(app.tool)
	rl.GuiToggleGroup({x, y, w, CTRL_H}, fmt.ctprintf("%s;%s", tr("tool.draw"), tr("tool.pan")), &active)
	app.tool = Tool(active)
	x += 2 * w + 2 + 2 * PAD

	// Gitter
	box: f32 = 20
	rl.GuiCheckBox({x, y + (CTRL_H - box) / 2, box, box}, tr("chk.grid"), &app.show_grid)
	x += box + text_width(app, tr("chk.grid")) + 2 * PAD

	// Welt leeren / zufällig füllen
	w = button_width(app, tr("btn.clear"))
	if rl.GuiButton({x, y, w, CTRL_H}, tr("btn.clear")) {
		sim.world_clear(&app.world)
		app.dirty = true
	}
	x += w + PAD
	w = button_width(app, tr("btn.random"))
	if rl.GuiButton({x, y, w, CTRL_H}, tr("btn.random")) {
		sim.world_randomize(&app.world, RANDOM_DENSITY)
		app.dirty = true
	}
	x += w + 2 * PAD

	// Konfigurationsfenster
	w = button_width(app, tr("btn.rules"))
	rl.GuiToggle({x, y, w, CTRL_H}, tr("btn.rules"), &app.rules_win.open)
	x += w + PAD
	w = button_width(app, tr("btn.colors"))
	rl.GuiToggle({x, y, w, CTRL_H}, tr("btn.colors"), &app.colors_win.open)

	// Sprache rechts außen (gezeichnet wird die Liste erst ganz zum Schluss)
	lw: f32 = 0
	for l in i18n.languages do lw = max(lw, text_width(app, l.name))
	lw += 48
	app.lang_rect = {sw - lw - PAD, y, lw, CTRL_H}
}

draw_language_dropdown :: proc(app: ^App) {
	active := c.int(i18n.current)
	if rl.GuiDropdownBox(app.lang_rect, i18n.names_joined, &active, app.lang_edit) {
		app.lang_edit = !app.lang_edit
	}
	if int(active) != i18n.current {
		i18n.current = int(active)
		save_settings(app)
		update_window_title()
	}
}

draw_statusbar :: proc(app: ^App) {
	sw := f32(rl.GetScreenWidth())
	y := f32(rl.GetScreenHeight()) - STATUSBAR_H
	info := fmt.ctprintf(
		"%s: %d    %s: %d    %s: %s    %s: %.1f    %s %s",
		tr("status.generation"), app.world.generation,
		tr("status.population"), sim.population(&app.world),
		tr("status.rule"), rle.rule_string(app.rules),
		tr("status.zoom"), app.cam.zoom,
		tr("status.version"), VERSION,
	)
	split := min(text_width(app, info) + 3 * PAD, sw / 2)
	rl.GuiStatusBar({0, y, split, STATUSBAR_H}, info)
	rl.GuiStatusBar({split, y, sw - split, STATUSBAR_H}, tr("status.help"))
}

rule_row :: proc(rule: ^sim.Rule, label: cstring, x, y: f32) {
	rl.GuiLabel({x, y, 420, 22}, label)
	for n in 0 ..= sim.MAX_NEIGHBORS {
		on := n in rule^
		rl.GuiCheckBox({x + f32(n) * 42, y + 28, 20, 20}, fmt.ctprintf("%d", n), &on)
		if on do rule^ += {n}
		else do rule^ -= {n}
	}
}

draw_rules_window :: proc(app: ^App) {
	p := &app.rules_win
	if !p.open do return
	p.rect.width = max(
		440,
		button_width(app, tr("rules.hint"), tr("rules.birth"), tr("rules.survival")) + 2 * PAD,
	)
	p.rect.height = TITLE_H + 200
	if rl.GuiWindowBox(p.rect, tr("win.rules")) == 1 {
		p.open = false
		return
	}
	x := p.rect.x + 2 * PAD
	y := p.rect.y + TITLE_H + PAD
	rl.GuiLabel({x, y, p.rect.width - 4 * PAD, 22}, tr("rules.hint"))
	y += 34
	rule_row(&app.rules.birth, tr("rules.birth"), x, y)
	y += 58
	rule_row(&app.rules.survival, tr("rules.survival"), x, y)
	y += 62
	if rl.GuiButton({x, y, button_width(app, tr("btn.conway")), 28}, tr("btn.conway")) {
		app.rules = sim.CONWAY
	}
}

color_ref :: proc(app: ^App, idx: int) -> ^rl.Color {
	if idx == 0 do return &app.colors.background
	return &app.colors.states[sim.State(idx - 1)]
}

draw_colors_window :: proc(app: ^App) {
	p := &app.colors_win
	if !p.open do return

	names := [5]cstring {
		tr("color.background"),
		tr("state.dead"),
		tr("state.nascent"),
		tr("state.dying"),
		tr("state.alive"),
	}
	list_w := button_width(app, ..names[:])
	swatch: f32 = 28
	picker: f32 = 200
	hue_bar: f32 = 24 // Farbtonleiste rechts neben dem Picker
	p.rect.width = 4 * PAD + list_w + PAD + swatch + 3 * PAD + picker + hue_bar
	p.rect.height = TITLE_H + PAD + picker + 2 * PAD + 28 + 2 * PAD

	if rl.GuiWindowBox(p.rect, tr("win.colors")) == 1 {
		p.open = false
		return
	}
	x := p.rect.x + 2 * PAD
	y := p.rect.y + TITLE_H + PAD

	for name, i in names {
		row_y := y + f32(i) * 36
		active := app.color_sel == i
		rl.GuiToggle({x, row_y, list_w, 28}, name, &active)
		if active do app.color_sel = i
		sw := rl.Rectangle{x + list_w + PAD, row_y, swatch, 28}
		rl.DrawRectangleRec(sw, color_ref(app, i)^)
		rl.DrawRectangleLinesEx(sw, 1, rl.GRAY)
	}

	col := color_ref(app, app.color_sel)
	before := col^
	rl.GuiColorPicker({x + list_w + PAD + swatch + 3 * PAD, y, picker, picker}, nil, col)
	col.a = 255
	if col^ != before do app.dirty = true

	by := y + picker + 2 * PAD
	if rl.GuiButton({x, by, button_width(app, tr("btn.default_colors")), 28}, tr("btn.default_colors")) {
		app.colors = DEFAULT_COLORS
		app.dirty = true
	}
}

save_settings :: proc(app: ^App) {
	settings_save({language = i18n_code(), last_dir = app.last_dir})
}

// ---------------------------------------------------------------------------
// Laden und Speichern (RLE)
// ---------------------------------------------------------------------------

request_load :: proc(app: ^App) {
	app.running = false
	if sim.population(&app.world) > 0 {
		app.modal = .Confirm_Load // Sicherheitsabfrage, da die Welt gelöscht wird
	} else {
		start_file_dialog(app, .Open)
	}
}

start_file_dialog :: proc(app: ^App, mode: Dialog_Mode) {
	title := mode == .Open ? tr("dlg.load_title") : tr("dlg.save_title")
	app.dialog = file_dialog_start(mode, string(title), string(tr("dlg.filter_rle")), string(tr("dlg.filter_all")), app.last_dir)
}

poll_file_dialog :: proc(app: ^App) {
	d := app.dialog
	if d == nil || !file_dialog_done(d) do return
	defer {
		file_dialog_destroy(d)
		app.dialog = nil
	}
	switch d.status {
	case .Chosen:
		delete(app.last_dir)
		app.last_dir = strings.clone(filepath.dir(d.path, context.temp_allocator))
		save_settings(app)
		if d.mode == .Open {
			load_pattern(app, d.path)
		} else {
			save_pattern(app, d.path)
		}
	case .Unavailable:
		show_error(app, tr("err.no_dialog"))
	case .Cancelled, .Pending:
	}
}

show_error :: proc(app: ^App, text: cstring) {
	app.message = text
	app.modal = .Message
}

save_pattern :: proc(app: ^App, path: string) {
	path := path
	if filepath.ext(path) == "" do path = strings.concatenate({path, ".rle"}, context.temp_allocator)
	cells := sim.occupied_cells(&app.world, context.temp_allocator)
	text := rle.write(cells[:], app.rules, VERSION, context.temp_allocator)
	ok := rl.SaveFileText(
		strings.clone_to_cstring(path, context.temp_allocator),
		([^]byte)(strings.clone_to_cstring(text, context.temp_allocator)),
	)
	if !ok do show_error(app, tr("err.write"))
}

// Löscht die Welt und setzt das Muster an seine gespeicherte Position (#R) oder mittig.
load_pattern :: proc(app: ^App, path: string) {
	raw := rl.LoadFileText(strings.clone_to_cstring(path, context.temp_allocator))
	if raw == nil {
		show_error(app, tr("err.read"))
		return
	}
	defer rl.UnloadFileText(raw)

	p, err := rle.parse(string(cstring(raw)))
	defer rle.pattern_destroy(&p)
	switch err {
	case .Format:
		show_error(app, tr("err.format"))
		return
	case .Rule:
		show_error(app, tr("err.rule"))
		return
	case .None:
	}

	w := &app.world
	if p.width > w.width || p.height > w.height {
		show_error(app, tr("err.too_large"))
		return
	}
	origin := p.has_offset ? p.offset : [2]int{(w.width - p.width) / 2, (w.height - p.height) / 2}
	sim.world_clear(w)
	for c in p.cells {
		// Torus: Koordinaten außerhalb werden umgebrochen
		x := ((origin.x + c.x) % w.width + w.width) % w.width
		y := ((origin.y + c.y) % w.height + w.height) % w.height
		sim.set_cell(w, x, y, .Alive)
	}
	app.rules = p.rules
	app.running = false
	app.dirty = true
}

draw_modal :: proc(app: ^App) {
	if app.modal == .None do return
	sw := f32(rl.GetScreenWidth())
	sh := f32(rl.GetScreenHeight())
	rl.DrawRectangleRec({0, 0, sw, sh}, rl.Fade(rl.BLACK, 0.3))

	title, text, buttons: cstring
	switch app.modal {
	case .Confirm_Load:
		title = tr("confirm.title")
		text = tr("confirm.load")
		buttons = fmt.ctprintf("%s;%s", tr("btn.yes"), tr("btn.no"))
	case .Message:
		title = tr("msg.error")
		text = app.message
		buttons = tr("btn.ok")
	case .None:
	}

	w := max(380, text_width(app, text) + 6 * PAD)
	h: f32 = 150
	result := rl.GuiMessageBox({(sw - w) / 2, (sh - h) / 2, w, h}, title, text, buttons)
	if result < 0 do return // noch offen

	confirmed := app.modal == .Confirm_Load && result == 1
	app.modal = .None
	if confirmed do start_file_dialog(app, .Open)
}
