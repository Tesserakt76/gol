package main

import "core:encoding/json"
import "core:slice"
import "core:strings"
import rl "vendor:raylib"

FALLBACK_LANGUAGE :: "en"

// Eine Sprache = eine Datei lang/<code>.json mit flachen Schlüssel/Text-Paaren.
// Der Schlüssel "_name" enthält den Anzeigenamen der Sprache.
Language :: struct {
	code:  string,
	name:  cstring,
	texts: map[string]cstring,
}

I18n :: struct {
	languages:    [dynamic]Language,
	current:      int,
	fallback:     int,
	names_joined: cstring, // "Deutsch;English;…" für die Dropdown-Liste
}

i18n: I18n

// Lädt alle Sprachdateien aus dem Verzeichnis. Neue Sprachen brauchen nur eine neue Datei.
i18n_load :: proc(dir: string) -> bool {
	files := rl.LoadDirectoryFilesEx(strings.clone_to_cstring(dir, context.temp_allocator), ".json", false)
	defer rl.UnloadDirectoryFiles(files)

	for i in 0 ..< int(files.count) {
		path := string(files.paths[i])
		raw := rl.LoadFileText(files.paths[i])
		if raw == nil do continue
		defer rl.UnloadFileText(raw)

		entries: map[string]string
		defer {
			for k, v in entries {
				delete(k)
				delete(v)
			}
			delete(entries)
		}
		if err := json.unmarshal_string(string(cstring(raw)), &entries); err != nil do continue

		lang := Language {
			code = strings.clone(strings.trim_suffix(path[strings.last_index_any(path, "/\\") + 1:], ".json")),
		}
		for k, v in entries do lang.texts[strings.clone(k)] = strings.clone_to_cstring(v)
		lang.name = lang.texts["_name"] or_else strings.clone_to_cstring(lang.code)
		append(&i18n.languages, lang)
	}
	if len(i18n.languages) == 0 do return false

	slice.sort_by(i18n.languages[:], proc(a, b: Language) -> bool {return a.code < b.code})

	i18n.fallback = max(i18n_find(FALLBACK_LANGUAGE), 0)
	i18n.current = i18n.fallback

	names := make([]string, len(i18n.languages), context.temp_allocator)
	for l, i in i18n.languages do names[i] = string(l.name)
	i18n.names_joined = strings.clone_to_cstring(strings.join(names, ";", context.temp_allocator))
	return true
}

i18n_find :: proc(code: string) -> int {
	for l, i in i18n.languages do if l.code == code do return i
	return -1
}

i18n_set :: proc(code: string) -> bool {
	idx := i18n_find(code)
	if idx < 0 do return false
	i18n.current = idx
	return true
}

i18n_code :: proc() -> string {
	return i18n.languages[i18n.current].code
}

// Text zum Schlüssel; fehlt er, wird Englisch verwendet, sonst der Schlüssel selbst.
tr :: proc(key: string) -> cstring {
	if s, ok := i18n.languages[i18n.current].texts[key]; ok do return s
	if s, ok := i18n.languages[i18n.fallback].texts[key]; ok do return s
	return strings.clone_to_cstring(key, context.temp_allocator)
}

// Alle in den Sprachdateien vorkommenden Zeichen (plus ASCII) – für das Laden der Schrift.
i18n_codepoints :: proc(allocator := context.allocator) -> []rune {
	seen: map[rune]struct{}
	defer delete(seen)
	for r in rune(32) ..= 126 do seen[r] = {}
	for l in i18n.languages {
		for _, text in l.texts {
			for r in string(text) do seen[r] = {}
		}
	}
	runes := make([]rune, len(seen), allocator)
	i := 0
	for r in seen {
		runes[i] = r
		i += 1
	}
	return runes
}
