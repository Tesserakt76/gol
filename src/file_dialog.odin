package main

import os2 "core:os/os2"
import "core:strings"
import "core:thread"

// Nativer Dateidialog über zenity (Fallback: kdialog). Läuft in einem eigenen Thread,
// damit das Hauptfenster weiter gezeichnet wird.

Dialog_Mode :: enum {
	Open,
	Save,
}

Dialog_Status :: enum {
	Pending,
	Chosen,
	Cancelled,
	Unavailable, // weder zenity noch kdialog gefunden
}

File_Dialog :: struct {
	mode:        Dialog_Mode,
	title:       string,
	filter_name: string,
	filter_glob: string, // z. B. "*.rle *.mc"
	filter_all:  string,
	start_dir:   string,
	path:        string,
	status:      Dialog_Status,
	thread:      ^thread.Thread,
}

file_dialog_start :: proc(mode: Dialog_Mode, title, filter_name, filter_glob, filter_all, start_dir: string) -> ^File_Dialog {
	d := new(File_Dialog)
	d.mode = mode
	d.title = strings.clone(title)
	d.filter_name = strings.clone(filter_name)
	d.filter_glob = strings.clone(filter_glob)
	d.filter_all = strings.clone(filter_all)
	d.start_dir = strings.clone(start_dir)
	d.thread = thread.create_and_start_with_poly_data(d, file_dialog_run)
	return d
}

file_dialog_done :: proc(d: ^File_Dialog) -> bool {
	return thread.is_done(d.thread)
}

file_dialog_destroy :: proc(d: ^File_Dialog) {
	thread.destroy(d.thread)
	delete(d.title)
	delete(d.filter_name)
	delete(d.filter_glob)
	delete(d.filter_all)
	delete(d.start_dir)
	delete(d.path)
	free(d)
}

@(private = "file")
file_dialog_run :: proc(d: ^File_Dialog) {
	a := context.temp_allocator
	zenity := make([dynamic]string, a)
	append(
		&zenity,
		"zenity",
		"--file-selection",
		strings.concatenate({"--title=", d.title}, a),
		strings.concatenate({"--filename=", d.start_dir, "/"}, a),
		strings.concatenate({"--file-filter=", d.filter_name, " | ", d.filter_glob}, a),
		strings.concatenate({"--file-filter=", d.filter_all, " | *"}, a),
	)
	if d.mode == .Save do append(&zenity, "--save")

	kdialog := []string {
		"kdialog",
		"--title",
		d.title,
		d.mode == .Open ? "--getopenfilename" : "--getsavefilename",
		d.start_dir,
		strings.concatenate({d.filter_glob, "|", d.filter_name, "\n*|", d.filter_all}, a),
	}

	d.status = .Unavailable
	for cmd in ([][]string{zenity[:], kdialog}) {
		state, stdout, _, err := os2.process_exec({command = cmd}, a)
		if err != nil do continue // Programm nicht vorhanden
		path := strings.trim_space(string(stdout))
		if state.exit_code == 0 && len(path) > 0 {
			d.path = strings.clone(path)
			d.status = .Chosen
		} else {
			d.status = .Cancelled
		}
		break
	}
	free_all(a)
}
