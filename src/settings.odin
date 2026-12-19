package main

import "core:encoding/json"
import "core:os"
import "core:strings"
import rl "vendor:raylib"

SETTINGS_FILE :: "settings.json"

// Dauerhaft gespeicherte Einstellungen.
Settings :: struct {
	language: string,
	last_dir: string, // zuletzt im Dateidialog verwendetes Verzeichnis
}

settings_path :: proc() -> cstring {
	return strings.clone_to_cstring(
		strings.concatenate({string(rl.GetApplicationDirectory()), SETTINGS_FILE}, context.temp_allocator),
		context.temp_allocator,
	)
}

settings_load :: proc() -> (s: Settings, ok: bool) {
	path := settings_path()
	if !rl.FileExists(path) do return
	raw := rl.LoadFileText(path)
	if raw == nil do return
	defer rl.UnloadFileText(raw)
	return s, json.unmarshal_string(string(cstring(raw)), &s) == nil
}

settings_save :: proc(s: Settings) {
	data, err := json.marshal(s, {pretty = true}, context.temp_allocator)
	if err != nil do return
	rl.SaveFileText(settings_path(), ([^]byte)(strings.clone_to_cstring(string(data), context.temp_allocator)))
}

// Sprache aus der Umgebung (z. B. LANG=de_DE.UTF-8 → "de").
system_language :: proc() -> string {
	for key in ([]string{"LC_ALL", "LC_MESSAGES", "LANG"}) {
		v := os.get_env(key, context.temp_allocator)
		if len(v) >= 2 && v != "C" && v != "POSIX" do return v[:2]
	}
	return FALLBACK_LANGUAGE
}
