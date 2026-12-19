package main

import "core:c"
import "core:fmt"
import "core:math"
import "core:path/filepath"
import "core:strings"
import rl "vendor:raylib"
import "mc"
import "rle"
import "sim"

FONT_SIZE     :: 18
TOOLBAR_H     :: 44
STATUSBAR_H   :: 28
TITLE_H       :: 24 // Titelleiste eines raygui-Fensters
PAD           :: 8
CTRL_H        :: TOOLBAR_H - 2 * PAD
RANDOM_DENSITY :: 0.3
RANDOM_MAX     :: 512 // größte Kantenlänge des zufällig gefüllten Bereichs

ZOOM_MIN      :: 1.0 / 1024 // weit genug, um auch sehr große Muster ganz zu sehen
ZOOM_MAX      :: 80.0
ZOOM_START    :: 8.0
ZOOM_FIT_MAX  :: 20.0 // beim Einpassen kleiner Muster nicht weiter hineinzoomen
ZOOM_STEP     :: 1.15
GRID_MIN_ZOOM :: 4.0 // darunter wird das Gitter nicht gezeichnet

MAX_STEPS_PER_FRAME :: 2000
SIM_BUDGET          :: 0.025 // höchstens so viele Sekunden Rechenzeit pro Bild
TEXTURE_TTL         :: 120 // Bilder, nach denen eine nicht mehr sichtbare Kacheltextur freigegeben wird

MAX_LOAD_TILES      :: 200_000 // Schutz vor Mustern, die den Speicher sprengen (je Kachel etwa 1,6 KB)

FILTER_OPEN :: "*.rle *.RLE *.mc *.MC"
FILTER_SAVE :: "*.rle *.RLE"

// Wählbare Geschwindigkeiten in Generationen pro Sekunde.
SPEEDS := [?]f64{1, 2, 5, 10, 20, 50, 100, 200, 500, 1000}

Tool :: enum c.int {
	Draw,
	Pan,
}

// Farben der Zellzustände. Tote Zellen füllen den ganzen leeren Raum,
// ihre Farbe ist damit zugleich der Bildschirmhintergrund.
Colors :: [sim.State]rl.Color

DEFAULT_COLORS :: Colors {
	.Dead    = rl.WHITE,
	.Nascent = rl.LIGHTGRAY,
	.Dying   = rl.DARKGRAY,
	.Alive   = rl.BLACK,
}

// GPU-Textur einer Kachel (Darstellung ab 1 Pixel pro Zelle); wird nur neu befüllt,
// wenn sich Kachel oder Farben ändern.
Tile_Texture :: struct {
	tex:         rl.Texture2D,
	version:     u64,
	color_epoch: u64,
	last_used:   u64,
}

// Übersicht unter 1 Pixel pro Zelle: ein bildschirmgroßes Bild, auf der CPU gemalt.
Overview :: struct {
	tex:         rl.Texture2D,
	states:      []u8, // stärkster Zustand je Pixel
	pixels:      []rl.Color,
	// Stand des letzten Malens; neu gemalt wird nur bei Änderungen
	version:     u64,
	color_epoch: u64,
	cam:         rl.Camera2D,
	valid:       bool,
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
	cam:         rl.Camera2D,
	show_grid:   bool,
	textures:    map[[2]int]Tile_Texture,
	pixels:      [sim.TILE_SIZE * sim.TILE_SIZE]rl.Color,
	color_epoch: u64,
	frame:       u64,
	overview:    Overview,
	font:        rl.Font,

	// Eingabe
	tool:       Tool,
	panning:    bool,
	painting:   bool,
	paint_with: sim.State,
	last_cell:  [2]int,

	// Konfigurationsfenster
	rules_win:  Panel,
	colors_win: Panel,
	color_sel:  sim.State,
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
	icon := rl.LoadImage(strings.clone_to_cstring(strings.concatenate({app_dir, "assets/icon.png"}, context.temp_allocator), context.temp_allocator))
	if icon.data != nil {
		rl.SetWindowIcon(icon)
		rl.UnloadImage(icon)
	}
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
		rules_win = {rect = {40, TOOLBAR_H + 20, 0, 0}},
		colors_win = {rect = {560, TOOLBAR_H + 20, 0, 0}},
	}
	if settings_ok && len(settings.last_dir) > 0 {
		app.last_dir = settings.last_dir
	} else {
		app.last_dir = strings.concatenate({app_dir, "patterns"})
	}
	sim.world_init(&app.world)
	defer sim.world_destroy(&app.world)
	defer {
		for _, tt in app.textures do rl.UnloadTexture(tt.tex)
		delete(app.textures)
		overview_destroy(&app.overview)
	}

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
	reset_view(&app)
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

// Bildschirmbereich zwischen Werkzeug- und Statusleiste
view_area :: proc() -> rl.Rectangle {
	sw := f32(rl.GetScreenWidth())
	sh := f32(rl.GetScreenHeight())
	return {0, TOOLBAR_H, sw, sh - TOOLBAR_H - STATUSBAR_H}
}

// Ursprung (0, 0) mittig, Standardzoom.
reset_view :: proc(app: ^App) {
	a := view_area()
	app.cam.zoom = ZOOM_START
	app.cam.target = {0, 0}
	app.cam.offset = {a.x + a.width / 2, a.y + a.height / 2}
}

// Rechteck [lo, hi] (Zellkoordinaten, inklusive) mittig einpassen.
fit_view :: proc(app: ^App, lo, hi: [2]int) {
	a := view_area()
	size := [2]f32{f32(hi.x - lo.x + 1), f32(hi.y - lo.y + 1)}
	app.cam.zoom = clamp(0.8 * min(a.width / size.x, a.height / size.y), ZOOM_MIN, ZOOM_FIT_MAX)
	app.cam.target = {f32(lo.x) + size.x / 2, f32(lo.y) + size.y / 2}
	app.cam.offset = {a.x + a.width / 2, a.y + a.height / 2}
}

// Sichtbarer Ausschnitt in Zellkoordinaten (inklusive)
visible_cells :: proc(app: ^App) -> (lo, hi: [2]int) {
	a := view_area()
	tl := rl.GetScreenToWorld2D({a.x, a.y}, app.cam)
	br := rl.GetScreenToWorld2D({a.x + a.width, a.y + a.height}, app.cam)
	return {int(math.floor(tl.x)), int(math.floor(tl.y))}, {int(math.floor(br.x)), int(math.floor(br.y))}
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
	start := rl.GetTime()
	for app.acc >= interval && steps < MAX_STEPS_PER_FRAME {
		sim.step(&app.world, app.rules)
		app.acc -= interval
		steps += 1
		// Große Welten schaffen die eingestellte Rate evtl. nicht: Rückstand verwerfen statt einzufrieren.
		if rl.GetTime() - start > SIM_BUDGET {
			app.acc = 0
			break
		}
	}
	if steps == MAX_STEPS_PER_FRAME do app.acc = 0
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
		sim.set_cell(&app.world, p.x, p.y, s)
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

// Liefert die Textur einer Kachel und befüllt sie bei Bedarf neu.
tile_texture :: proc(app: ^App, t: ^sim.Tile) -> rl.Texture2D {
	tt, ok := app.textures[t.key]
	if !ok {
		img := rl.GenImageColor(sim.TILE_SIZE, sim.TILE_SIZE, rl.BLANK)
		tt.tex = rl.LoadTextureFromImage(img)
		rl.UnloadImage(img)
	}
	if !ok || tt.version != t.version || tt.color_epoch != app.color_epoch {
		// Wörter der Kachel liegen zeilenweise, je 16 Zellen à 2 Bit
		for word, i in t.cells {
			px := app.pixels[i * sim.CELLS_PER_WORD:][:sim.CELLS_PER_WORD]
			for j in 0 ..< sim.CELLS_PER_WORD {
				px[j] = app.colors[sim.State((word >> uint(j * sim.BITS_PER_CELL)) & sim.CELL_MASK)]
			}
		}
		rl.UpdateTexture(tt.tex, &app.pixels)
		tt.version, tt.color_epoch = t.version, app.color_epoch
	}
	tt.last_used = app.frame
	app.textures[t.key] = tt
	return tt.tex
}

// Stärkster Zustand einer Kachel (lebend > sterbend > entstehend > tot), bitweise über alle Wörter.
tile_max_state :: proc(t: ^sim.Tile) -> u8 {
	alive, dying, nascent: u32
	for w in t.cells {
		hi := (w >> 1) & sim.LO_BITS
		lo := w & sim.LO_BITS
		alive |= hi & lo
		dying |= hi & ~lo
		nascent |= ~hi & lo
	}
	switch {
	case alive != 0:
		return u8(sim.State.Alive)
	case dying != 0:
		return u8(sim.State.Dying)
	case nascent != 0:
		return u8(sim.State.Nascent)
	}
	return u8(sim.State.Dead)
}

overview_destroy :: proc(o: ^Overview) {
	if o.tex.id != 0 do rl.UnloadTexture(o.tex)
	delete(o.states)
	delete(o.pixels)
	o^ = {}
}

// Malt die sichtbaren Kacheln in ein Bild in Bildschirmauflösung. Jedes Pixel zeigt den
// stärksten Zustand der Zellen, die darauf fallen, damit auch dünne Muster sichtbar bleiben.
draw_overview :: proc(app: ^App, tiles: []^sim.Tile) {
	o := &app.overview
	a := view_area()
	w, h := int(a.width), int(a.height)
	if w <= 0 || h <= 0 do return

	if o.tex.id == 0 || int(o.tex.width) != w || int(o.tex.height) != h {
		overview_destroy(o)
		img := rl.GenImageColor(c.int(w), c.int(h), rl.BLANK)
		o.tex = rl.LoadTextureFromImage(img)
		rl.UnloadImage(img)
		o.states = make([]u8, w * h)
		o.pixels = make([]rl.Color, w * h)
	}

	if !o.valid || o.version != app.world.version || o.color_epoch != app.color_epoch || o.cam != app.cam {
		for &st in o.states do st = 0
		origin := rl.GetScreenToWorld2D({a.x, a.y}, app.cam)
		ox, oy := f64(origin.x), f64(origin.y)
		zoom := f64(app.cam.zoom)
		size :: sim.TILE_SIZE

		plot :: #force_inline proc(o: ^Overview, w, h, px, py: int, st: u8) {
			if px < 0 || py < 0 || px >= w || py >= h do return
			p := &o.states[py * w + px]
			p^ = max(p^, st)
		}
		for t in tiles {
			bx := f64(t.key.x * size) - ox
			by := f64(t.key.y * size) - oy
			if zoom * size <= 1 {
				// Ganze Kachel fällt auf ein Pixel
				if st := tile_max_state(t); st != 0 do plot(o, w, h, int(math.floor(bx * zoom)), int(math.floor(by * zoom)), st)
				continue
			}
			for word, i in t.cells {
				if word == 0 do continue
				ly := i / sim.WORDS_PER_ROW
				lx := (i % sim.WORDS_PER_ROW) * sim.CELLS_PER_WORD
				py := int(math.floor((by + f64(ly)) * zoom))
				wd := word
				for j in 0 ..< sim.CELLS_PER_WORD {
					if st := u8(wd & sim.CELL_MASK); st != 0 {
						plot(o, w, h, int(math.floor((bx + f64(lx + j)) * zoom)), py, st)
					}
					wd >>= sim.BITS_PER_CELL
					if wd == 0 do break
				}
			}
		}
		for st, i in o.states do o.pixels[i] = app.colors[sim.State(st)]
		rl.UpdateTexture(o.tex, raw_data(o.pixels))
		o.version, o.color_epoch, o.cam, o.valid = app.world.version, app.color_epoch, app.cam, true
	}
	rl.DrawTexture(o.tex, c.int(a.x), c.int(a.y), rl.WHITE)
}

// Texturen freigeben, deren Kachel länger nicht sichtbar war oder nicht mehr existiert.
evict_textures :: proc(app: ^App) {
	stale := make([dynamic][2]int, context.temp_allocator)
	for key, tt in app.textures {
		if app.frame - tt.last_used > TEXTURE_TTL || key not_in app.world.tiles do append(&stale, key)
	}
	for key in stale {
		rl.UnloadTexture(app.textures[key].tex)
		delete_key(&app.textures, key)
	}
}

// Linienfarbe, die sich vom Farbton toter Zellen abhebt.
contrast_color :: proc(bg: rl.Color, alpha: u8) -> rl.Color {
	lum := 0.299 * f32(bg.r) + 0.587 * f32(bg.g) + 0.114 * f32(bg.b)
	return lum > 128 ? {0, 0, 0, alpha} : {255, 255, 255, alpha}
}

draw_world :: proc(app: ^App) {
	lo, hi := visible_cells(app)
	tlo, thi := sim.tile_key(lo.x, lo.y), sim.tile_key(hi.x, hi.y)

	// Sichtbare Kacheln sammeln; je nachdem, was weniger ist: Kachelpositionen oder vorhandene Kacheln durchgehen
	tiles := make([dynamic]^sim.Tile, context.temp_allocator)
	visible := (thi.x - tlo.x + 1) * (thi.y - tlo.y + 1)
	if visible <= sim.tile_count(&app.world) {
		for ty in tlo.y ..= thi.y {
			for tx in tlo.x ..= thi.x {
				if t, ok := app.world.tiles[{tx, ty}]; ok do append(&tiles, t)
			}
		}
	} else {
		for t in app.world.list {
			if t.key.x >= tlo.x && t.key.x <= thi.x && t.key.y >= tlo.y && t.key.y <= thi.y do append(&tiles, t)
		}
	}

	if app.cam.zoom < 1 {
		draw_overview(app, tiles[:])
		return
	}

	// Ab 1 Pixel pro Zelle: eine Textur je Kachel
	rl.BeginMode2D(app.cam)
	defer rl.EndMode2D()
	size :: f32(sim.TILE_SIZE)
	for t in tiles {
		dest := rl.Rectangle{f32(t.key.x) * size, f32(t.key.y) * size, size, size}
		rl.DrawTexturePro(tile_texture(app, t), {0, 0, size, size}, dest, {}, 0, rl.WHITE)
	}

	if app.show_grid && app.cam.zoom >= GRID_MIN_ZOOM {
		col := contrast_color(app.colors[.Dead], 40)
		x0, y0 := f32(lo.x), f32(lo.y)
		x1, y1 := f32(hi.x + 1), f32(hi.y + 1)
		for x in lo.x ..= hi.x + 1 do rl.DrawLineV({f32(x), y0}, {f32(x), y1}, col)
		for y in lo.y ..= hi.y + 1 do rl.DrawLineV({x0, f32(y)}, {x1, f32(y)}, col)
	}
}

draw :: proc(app: ^App) {
	app.frame += 1
	rl.BeginDrawing()
	defer rl.EndDrawing()
	rl.ClearBackground(app.colors[.Dead])
	draw_world(app)
	evict_textures(app)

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
	rl.GuiSetTooltip(tr("status.help"))
	rl.GuiToggleGroup({x, y, w, CTRL_H}, fmt.ctprintf("%s;%s", tr("tool.draw"), tr("tool.pan")), &active)
	rl.GuiSetTooltip(nil)
	app.tool = Tool(active)
	x += 2 * w + 2 + 2 * PAD

	// Gitter
	box: f32 = 20
	rl.GuiCheckBox({x, y + (CTRL_H - box) / 2, box, box}, tr("chk.grid"), &app.show_grid)
	x += box + text_width(app, tr("chk.grid")) + 2 * PAD

	// Welt leeren / zufällig füllen
	w = button_width(app, tr("btn.clear"))
	if rl.GuiButton({x, y, w, CTRL_H}, tr("btn.clear")) do sim.world_clear(&app.world)
	x += w + PAD
	w = button_width(app, tr("btn.random"))
	if rl.GuiButton({x, y, w, CTRL_H}, tr("btn.random")) do randomize_view(app)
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
	mc := mouse_cell(app)
	info := fmt.ctprintf(
		"%s: %d    %s: %d    %s: %d    %s: %d, %d    %s: %s",
		tr("status.generation"), app.world.generation,
		tr("status.population"), sim.population(&app.world),
		tr("status.tiles"), sim.tile_count(&app.world),
		tr("status.position"), mc.x, mc.y,
		tr("status.rule"), rle.rule_string(app.rules),
	)
	rl.GuiStatusBar({0, y, sw, STATUSBAR_H}, info)
}

// Kontrollkästchen für die Nachbarzahlen first..8 (Spalten bleiben über beide Regeln ausgerichtet).
rule_row :: proc(rule: ^sim.Rule, label: cstring, x, y: f32, first: int) {
	rl.GuiLabel({x, y, 420, 22}, label)
	for n in first ..= sim.MAX_NEIGHBORS {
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
	rule_row(&app.rules.birth, tr("rules.birth"), x, y, 1) // B0 wird nicht angeboten
	y += 58
	rule_row(&app.rules.survival, tr("rules.survival"), x, y, 0)
	y += 62
	if rl.GuiButton({x, y, button_width(app, tr("btn.conway")), 28}, tr("btn.conway")) {
		app.rules = sim.CONWAY
	}
}

draw_colors_window :: proc(app: ^App) {
	p := &app.colors_win
	if !p.open do return

	names := [sim.State]cstring {
		.Dead    = tr("state.dead"),
		.Nascent = tr("state.nascent"),
		.Dying   = tr("state.dying"),
		.Alive   = tr("state.alive"),
	}
	list_w := button_width(app, names[.Dead], names[.Nascent], names[.Dying], names[.Alive])
	swatch: f32 = 28
	picker: f32 = 200
	hue_bar: f32 = 24 // Farbtonleiste rechts neben dem Picker
	p.rect.width = 4 * PAD + list_w + PAD + swatch + 3 * PAD + picker + hue_bar
	p.rect.height = TITLE_H + PAD + picker + 2 * PAD + 28 + 2 * PAD // Picker ist höher als die Liste

	if rl.GuiWindowBox(p.rect, tr("win.colors")) == 1 {
		p.open = false
		return
	}
	x := p.rect.x + 2 * PAD
	y := p.rect.y + TITLE_H + PAD

	for name, state in names {
		row_y := y + f32(state) * 36
		active := app.color_sel == state
		rl.GuiToggle({x, row_y, list_w, 28}, name, &active)
		if active do app.color_sel = state
		sw := rl.Rectangle{x + list_w + PAD, row_y, swatch, 28}
		rl.DrawRectangleRec(sw, app.colors[state])
		rl.DrawRectangleLinesEx(sw, 1, rl.GRAY)
	}

	col := &app.colors[app.color_sel]
	before := col^
	rl.GuiColorPicker({x + list_w + PAD + swatch + 3 * PAD, y, picker, picker}, nil, col)
	col.a = 255
	if col^ != before do app.color_epoch += 1

	by := y + picker + 2 * PAD
	if rl.GuiButton({x, by, button_width(app, tr("btn.default_colors")), 28}, tr("btn.default_colors")) {
		app.colors = DEFAULT_COLORS
		app.color_epoch += 1
	}
}

// Leert die Welt und füllt den sichtbaren Ausschnitt (höchstens RANDOM_MAX × RANDOM_MAX) zufällig.
randomize_view :: proc(app: ^App) {
	lo, hi := visible_cells(app)
	size := [2]int{min(hi.x - lo.x + 1, RANDOM_MAX), min(hi.y - lo.y + 1, RANDOM_MAX)}
	start := (lo + hi) / 2 - size / 2
	sim.world_randomize(&app.world, start.x, start.y, size.x, size.y, RANDOM_DENSITY)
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
	// Laden: RLE und Macrocell; gespeichert wird nur RLE.
	title, filter_name, filter_glob: cstring
	if mode == .Open {
		title, filter_name, filter_glob = tr("dlg.load_title"), tr("dlg.filter_patterns"), FILTER_OPEN
	} else {
		title, filter_name, filter_glob = tr("dlg.save_title"), tr("dlg.filter_rle"), FILTER_SAVE
	}
	app.dialog = file_dialog_start(
		mode,
		string(title),
		string(filter_name),
		string(filter_glob),
		string(tr("dlg.filter_all")),
		app.last_dir,
	)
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

// Lädt ein Muster (RLE oder Macrocell, erkannt an der Kopfzeile) und ersetzt damit die Welt.
load_pattern :: proc(app: ^App, path: string) {
	raw := rl.LoadFileText(strings.clone_to_cstring(path, context.temp_allocator))
	if raw == nil {
		show_error(app, tr("err.read"))
		return
	}
	defer rl.UnloadFileText(raw)
	text := string(cstring(raw))

	ok := mc.is_macrocell(text) ? load_macrocell(app, text) : load_rle(app, text)
	if !ok do return
	app.running = false
	if lo, hi, found := sim.bounds(&app.world); found do fit_view(app, lo, hi)
}

// RLE: Muster an seine gespeicherte Position (#R) oder in die Mitte der Ansicht setzen.
load_rle :: proc(app: ^App, text: string) -> bool {
	p, err := rle.parse(text)
	defer rle.pattern_destroy(&p)
	switch err {
	case .Format:
		show_error(app, tr("err.format"))
		return false
	case .Rule:
		show_error(app, tr("err.rule"))
		return false
	case .None:
	}

	origin := p.offset
	if !p.has_offset {
		lo, hi := visible_cells(app)
		origin = (lo + hi) / 2 - {p.width, p.height} / 2
	}
	sim.world_clear(&app.world)
	for c in p.cells do sim.set_cell(&app.world, origin.x + c.x, origin.y + c.y, .Alive)
	app.rules = p.rules
	return true
}

// Macrocell: Position wie in Golly (Ursprung in der Mitte des Wurzelquadrats).
load_macrocell :: proc(app: ^App, text: string) -> bool {
	m, err := mc.parse(text)
	defer mc.destroy(&m)
	switch err {
	case .Format:
		show_error(app, tr("err.format"))
		return false
	case .Rule:
		show_error(app, tr("err.rule"))
		return false
	case .None:
	}
	if mc.tile_count(&m) > MAX_LOAD_TILES {
		show_error(app, tr("err.too_large"))
		return false
	}

	sim.world_clear(&app.world)
	mc.place(&m, &app.world)
	app.rules = m.rules
	return true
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
