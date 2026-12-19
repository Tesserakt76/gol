# gol – Conways Spiel des Lebens

Eine schlanke, schnelle Simulation von Conways *Game of Life* in [Odin](https://odin-lang.org/) mit [raylib](https://www.raylib.com/) und raygui.

Die Welt ist potenziell unendlich: Sie besteht aus Kacheln von 64 × 64 Zellen, und Speicher und Rechenzeit fallen nur dort an, wo etwas lebt.

## Funktionen

- **Vier Zellzustände** mit je 2 Bit: tot `00`, entstehend `01`, sterbend `10`, lebend `11`. Die Zustände `10` und `11` gelten als besetzt.
- **Zweiphasige Generationen:** Beim Schritt von einer geraden zu einer ungeraden Generation wird berechnet, welche Zellen geboren werden, überleben oder sterben. Die Zwischenzustände sind sichtbar. Beim Schritt von ungerade zu gerade werden sterbende Zellen tot und entstehende Zellen lebendig.
- **Unendliche Welt** aus Kacheln. Ruhende Bereiche wie Stillleben werden nicht neu berechnet, und leere Kacheln werden wieder freigegeben.
- **Regeln frei einstellbar:** Geburt bei 1 bis 8 Nachbarn, Überleben bei 0 bis 8 Nachbarn (Moore-Nachbarschaft). Voreingestellt ist Conways Regel B3/S23. B0, also Geburt ohne Nachbarn, wird nicht angeboten: In einer unendlichen Welt würde damit der ganze leere Raum auf einmal lebendig.
- **Farben frei einstellbar** für jeden der vier Zustände. Die Farbe toter Zellen ist zugleich der Hintergrund.
- **Bearbeiten mit der Maus:** Linke Taste setzt Zellen, rechte Taste löscht sie.
- **Ansicht:** Zoomen mit dem Mausrad von 80 Pixeln bis 1/1024 Pixel pro Zelle, sodass auch sehr große Muster ganz auf den Bildschirm passen. Verschieben geht mit dem Verschiebe-Werkzeug oder mit gedrückter mittlerer Maustaste. Das Gitternetz lässt sich ein- und ausblenden.
- **Simulation:** Start/Pause, Einzelschritt, Geschwindigkeit von 1 bis 1000 Generationen pro Sekunde, Welt leeren, sichtbaren Ausschnitt zufällig füllen (höchstens 512 × 512 Zellen).
- **Statusleiste** mit Generation, Population, Zahl der Kacheln, Zellkoordinate unter dem Mauszeiger und aktueller Regel.
- **Laden** von RLE- und Macrocell-Dateien (`.mc`), **Speichern** im RLE-Format. Beide sind kompatibel zu Golly, RLE auch zu LifeViewer und den Mustersammlungen auf [conwaylife.com](https://conwaylife.com/wiki/).
- **Mehrsprachig:** Deutsch, Englisch, Esperanto, im laufenden Programm umschaltbar.

## Voraussetzungen

- Odin-Compiler (getestet mit `dev-2026-02`). raylib und raygui sind als `vendor:raylib` schon dabei.
- Linux. Für den Dateidialog wird `zenity` oder `kdialog` benötigt.

## Bauen und Starten

```sh
./build.sh
./gol
```

`build.sh` baut mit `-o:speed` in den Projektstamm. Das Programm sucht `lang/` und `assets/` im Verzeichnis der ausführbaren Datei.

### Im Anwendungsmenü anmelden

```sh
./install-desktop.sh            # legt ~/.local/share/applications/gol.desktop an
./install-desktop.sh --remove   # entfernt den Eintrag wieder
```

Danach erscheint gol mit Icon im Anwendungsmenü und im Dock. Unter GNOME/Wayland ist das der einzige Weg zum Icon, weil der Desktop das Symbol, das das Fenster selbst mitbringt, dort ignoriert. Die Pfade werden absolut eingetragen. Nach dem Verschieben des Projektordners führst du das Skript deshalb einfach erneut aus.

## Tests

```sh
odin test src/sim   # Simulation (naive Referenz, auch mit 4 Threads, Gleiter über Kachelgrenzen, Regelwechsel, B0)
odin test src/rle   # RLE lesen und schreiben
odin test src/mc    # Macrocell lesen
```

## Bedienung

| Aktion | Eingabe |
|---|---|
| Zelle setzen | linke Maustaste (Werkzeug „Zeichnen“), auch durch Ziehen |
| Zelle löschen | rechte Maustaste |
| Ansicht verschieben | mittlere Maustaste oder linke Maustaste mit Werkzeug „Verschieben“ |
| Zoomen | Mausrad (um den Mauszeiger) |
| Regeln, Farben | Knöpfe in der Werkzeugleiste. Die Fenster lassen sich an der Titelleiste verschieben. |
| Laden, Speichern | Symbole ganz links in der Werkzeugleiste |

Fährst du mit der Maus über „Zeichnen/Verschieben“, zeigt ein Tooltip die Mausbelegung.

Vor dem Laden fragt das Programm nach, ob die bestehende Welt gelöscht werden darf. Gelöscht wird sie erst, wenn du eine gültige Datei gewählt hast. Danach wird die Ansicht auf das geladene Muster ausgerichtet.

## Dateiformate

### RLE (Laden und Speichern)

```
#C gol 1.0.0
#R 46 59
x = 3, y = 3, rule = B3/S23
bo$2bo$3o!
```

- `#C` enthält die Spielversion, `#R x y` die Position der linken oberen Ecke in der Welt.
- `x`/`y` geben die Größe des Musters an, `rule` die Regel.
- Gespeichert werden alle besetzten Zellen (`10` und `11`).
- Beim Lesen versteht das Programm auch `#P`, die Regelschreibweisen `B3S23` und `23/3` sowie Dateien ohne Kopfzeile. Ein Muster ohne Positionsangabe landet in der Mitte der aktuellen Ansicht.
- Muster mit B0-Regeln werden abgelehnt.

### Macrocell (nur Laden)

Golly speichert mit diesem Format einen Hashlife-Quadtree. Jede Zeile definiert einen Knoten, nummeriert ab 1:

```
[M2] (golly 4.2)
#R B3/S23
.*$..*$***$
4 0 0 1 0
```

- **Blattzeilen** aus `.`, `*` und `$` beschreiben 8 × 8 Zellen.
- **Zeilen der Form `k nw ne sw se`** beschreiben ein Quadrat mit Kantenlänge 2^k aus vier früher definierten Knoten. `0` steht für ein leeres Viertel.
- Der letzte Knoten ist die Wurzel. Ihr Mittelpunkt liegt wie in Golly auf dem Ursprung (0, 0).
- Gleiche Teilbäume stehen nur einmal in der Datei. So passen sehr große Muster in wenig Platz.

gol erkennt das Format an der Kopfzeile `[M2]`. Beim Laden werden die Zellen in die Kachelwelt entpackt. Muster, die mehr als 200.000 Kacheln belegen würden (etwa 320 MB), werden abgelehnt.

Beispielmuster liegen in [`patterns/`](patterns/).

## Projektaufbau

```
src/
  main.odin         Hauptschleife, Eingabe, Rendering, Oberfläche
  i18n.odin         Sprachdateien laden, Texte nachschlagen
  settings.odin     Einstellungen (settings.json)
  file_dialog.odin  Nativer Dateidialog (zenity/kdialog) in eigenem Thread
  version.odin      Versionsnummer
  sim/              Simulation (Kachelwelt), ohne raylib-Abhängigkeit
  rle/              RLE-Format, ohne raylib-Abhängigkeit
  mc/               Macrocell-Format (nur Lesen), ohne raylib-Abhängigkeit
lang/               Sprachdateien (de, en, eo)
assets/icon.svg     App-Icon (Quelle, Pixel-Porträt von John H. Conway), gerendert als assets/icon.png
assets/icon-r-pentomino.svg  früheres App-Icon (R-Pentomino)
assets/fonts/       DejaVu Sans (mit Lizenz)
patterns/           Beispielmuster
changelog.html      Änderungsprotokoll
```

### Speicherung und Berechnung

Jede Zelle belegt 2 Bit, ein 32-Bit-Wort fasst also 16 Zellen. Eine Kachel von 64 × 64 Zellen braucht 256 Wörter, also 1 KB. Daneben hält jede Kachel eine Belegungsebene mit einem Bit pro Zelle und 64 Zellen pro `u64`.

Die Kacheln liegen in einer Hashtabelle, Schlüssel ist die Kachelkoordinate. Es gibt nur Kacheln, in denen etwas lebt oder an deren Rand ein Nachbar besetzte Zellen hat. Nur dort kann etwas geboren werden.

**Ablauf eines Generationspaars:**

Jede Kachel kennt ihre 8 Nachbarn direkt über Zeiger, damit beim Rechnen nichts in der Hashtabelle nachgeschlagen werden muss. Dazu hält sie 8 Randbits, die angeben, in welche Richtungen besetzte Randzellen liegen.

1. **Aktive Kacheln bestimmen:** Aktiv ist jede Kachel, deren Belegung sich seit der letzten Berechnung geändert hat, samt ihren 8 Nachbarn. Fehlende Nachbarn werden angelegt, wenn an der gemeinsamen Grenze besetzte Zellen liegen. Ruhende Kacheln liefern ohnehin dasselbe Ergebnis und werden übersprungen. Bei einem Regelwechsel werden alle Kacheln neu berechnet.
2. **Gerade → ungerade:** Für jede aktive Kachel zählt das Programm die Nachbarn bitparallel mit einem 4-Bit-Zähler aus Bitebenen, also 64 Zellen pro Zeile in einem Durchgang. Die Randbits kommen aus den Nachbarkacheln. Zeilen ohne besetzte Zellen in der Umgebung werden übersprungen. Die neue Belegung wird pro Zeile gemerkt, und das Ergebnis wird ins 2-Bit-Format verteilt.
3. **Ungerade → gerade:** Aus `10` wird `00`, aus `01` wird `11`. Geschrieben werden nur Zeilen, deren Belegung sich ändert.

Die Schritte 2 und 3 laufen ab 64 aktiven Kacheln parallel auf mehreren Threads, standardmäßig so vielen wie logische Prozessorkerne. Sperren braucht es dafür nicht: Jede Kachel schreibt nur ihre eigenen Zellen und liest von den Nachbarn nur die Belegung, die im selben Durchgang niemand ändert. Anlegen und Freigeben von Kacheln (Schritt 1 und das Ende von Schritt 3) bleiben sequenziell. Leere Kacheln, die kein Nachbar mehr braucht, wandern in einen Pool zur Wiederverwendung.

Rechnen und Rendern sind getrennt: Die Simulation läuft mit eigener Rate, unabhängig von der Bildrate. Pro Bild rechnet sie höchstens 25 ms. Schafft eine große Welt die eingestellte Geschwindigkeit nicht, wird der Rückstand verworfen, damit das Fenster bedienbar bleibt. Wie gezeichnet wird, hängt vom Zoom ab:

- **Ab 1 Pixel pro Zelle** ist jede sichtbare Kachel eine eigene 64 × 64-Textur. Sie wird nur neu befüllt, wenn sich die Kachel oder die Farben geändert haben, und nach einer Weile außer Sicht wieder freigegeben.
- **Darunter** malt das Programm den sichtbaren Ausschnitt auf der CPU in ein einziges bildschirmgroßes Bild. Jedes Pixel zeigt den stärksten Zustand der Zellen, die darauf fallen (lebend vor sterbend vor entstehend), damit auch dünne Muster sichtbar bleiben. Neu gemalt wird nur, wenn sich Welt, Kamera oder Farben geändert haben.

## Neue Sprache hinzufügen

Lege eine neue Datei `lang/<code>.json` an, mit denselben Schlüsseln wie [`lang/en.json`](lang/en.json). Unter `_name` steht der Anzeigename der Sprache. Das Programm erkennt die Datei automatisch. Fehlende Schlüssel werden aus dem Englischen übernommen, und Sonderzeichen der neuen Sprache werden beim Laden der Schrift berücksichtigt.

## Lizenzen

Die mitgelieferte Schrift DejaVu Sans steht unter der in [`assets/fonts/DejaVu-LICENSE.txt`](assets/fonts/DejaVu-LICENSE.txt) genannten freien Lizenz.
