#!/bin/sh
# Meldet gol beim Desktop an (Startmenü, Icon in Dock/Taskleiste).
# GNOME unter Wayland zeigt das Icon nur über eine .desktop-Datei, deren
# StartupWMClass zur Fensterklasse passt (bei gol: "gol").
#
#   ./install-desktop.sh           installieren bzw. aktualisieren
#   ./install-desktop.sh --remove  wieder entfernen
set -e
cd "$(dirname "$0")"
DIR="$(pwd)"
TARGET="${XDG_DATA_HOME:-$HOME/.local/share}/applications/gol.desktop"

if [ "$1" = "--remove" ]; then
	rm -f "$TARGET"
	echo "Entfernt: $TARGET"
else
	mkdir -p "$(dirname "$TARGET")"
	cat > "$TARGET" <<EOF
[Desktop Entry]
Type=Application
Name=gol
GenericName=Conway's Game of Life
GenericName[de]=Conways Spiel des Lebens
GenericName[eo]=Ludo de la Vivo de Conway
Comment=Cellular automaton with an infinite world
Comment[de]=Zellulärer Automat mit unendlicher Welt
Comment[eo]=Ĉela aŭtomato kun senfina mondo
Exec="$DIR/gol"
Path=$DIR
Icon=$DIR/assets/icon.png
Terminal=false
Categories=Science;Math;
StartupWMClass=gol
EOF
	echo "Installiert: $TARGET"
fi

if command -v update-desktop-database >/dev/null 2>&1; then
	update-desktop-database "$(dirname "$TARGET")" 2>/dev/null || true
fi
