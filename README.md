# gol – Conways Spiel des Lebens

Eine schlanke, schnelle Simulation von Conways *Game of Life* in [Odin](https://odin-lang.org/) mit [raylib](https://www.raylib.com/) und raygui.

Version 0.2.x arbeitet mit einer endlichen Welt von 128 × 128 Zellen auf einem Torus. Langfristig soll eine potenziell unendliche Welt dazukommen.

## Funktionen

- **Vier Zellzustände** mit je 2 Bit: tot `00`, entstehend `01`, sterbend `10`, lebend `11`. Die Zustände `10` und `11` gelten als besetzt.
- **Zweiphasige Generationen:** Beim Schritt von einer geraden zu einer ungeraden Generation wird berechnet, welche Zellen geboren werden, überleben oder sterben. Die Zwischenzustände sind sichtbar. Beim Schritt von ungerade zu gerade werden sterbende Zellen tot und entstehende Zellen lebendig.
- **Regeln frei einstellbar:** Geburt und Überleben für 0 bis 8 Nachbarn (Moore-Nachbarschaft). Voreingestellt ist Conways Regel B3/S23.
- **Farben frei einstellbar** für den Hintergrund und jeden der vier Zustände.
- **Bearbeiten mit der Maus:** Linke Taste setzt Zellen, rechte Taste löscht sie.
- **Ansicht:** Zoomen mit dem Mausrad, Verschieben mit dem Verschiebe-Werkzeug oder mit gedrückter mittlerer Maustaste. Das Gitternetz lässt sich ein- und ausblenden.
- **Simulation:** Start/Pause, Einzelschritt, Geschwindigkeit von 1 bis 1000 Generationen pro Sekunde.
- **Laden und Speichern** im RLE-Format, kompatibel zu Golly, LifeViewer und den Mustersammlungen auf [conwaylife.com](https://conwaylife.com/wiki/).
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

## Tests

```sh
odin test src/sim   # Simulation (Vergleich mit einer naiven Referenz, Gleiter auf dem Torus)
odin test src/rle   # RLE lesen und schreiben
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

Vor dem Laden fragt das Programm nach, ob die bestehende Welt gelöscht werden darf. Gelöscht wird sie erst, wenn du eine gültige Datei gewählt hast.

## Dateiformat (RLE)

```
#C gol 0.2.1
#R 46 59
x = 3, y = 3, rule = B3/S23
bo$2bo$3o!
```

- `#C` enthält die Spielversion, `#R x y` die Position der linken oberen Ecke in der Welt.
- `x`/`y` geben die Größe des Musters an, `rule` die Regel.
- Gespeichert werden alle besetzten Zellen (`10` und `11`).
- Beim Lesen versteht das Programm auch `#P`, die Regelschreibweisen `B3S23` und `23/3` sowie Dateien ohne Kopfzeile. Ein Muster ohne Positionsangabe landet in der Mitte der Welt.

Beispielmuster liegen in [`patterns/`](patterns/).

## Projektaufbau

```
src/
  main.odin         Hauptschleife, Eingabe, Rendering, Oberfläche
  i18n.odin         Sprachdateien laden, Texte nachschlagen
  settings.odin     Einstellungen (settings.json)
  file_dialog.odin  Nativer Dateidialog (zenity/kdialog) in eigenem Thread
  version.odin      Versionsnummer
  sim/              Simulation, ohne raylib-Abhängigkeit
  rle/              RLE-Format, ohne raylib-Abhängigkeit
lang/               Sprachdateien (de, en, eo)
assets/fonts/       DejaVu Sans (mit Lizenz)
patterns/           Beispielmuster
changelog.html      Änderungsprotokoll
```

### Speicherung und Berechnung

Jede Zelle belegt 2 Bit, ein 32-Bit-Wort fasst also 16 Zellen. Für 128 × 128 Zellen reichen damit 1.024 Wörter.

Für einen Generationsschritt zieht das Programm zuerst die „besetzt“-Bits zu einer Bitebene zusammen, mit 64 Zellen pro `u64`. Die Nachbarn werden dann bitparallel mit einem 4-Bit-Zähler aus Bitebenen gezählt, also 64 Zellen in einem Durchgang. Danach werden die Ergebnisse wieder in das 2-Bit-Format verteilt.

Rechnen und Rendern sind getrennt: Die Simulation läuft mit eigener Rate, unabhängig von der Bildrate. Gezeichnet wird über eine Textur mit einem Pixel pro Zelle.

## Neue Sprache hinzufügen

Lege eine neue Datei `lang/<code>.json` an, mit denselben Schlüsseln wie [`lang/en.json`](lang/en.json). Unter `_name` steht der Anzeigename der Sprache. Das Programm erkennt die Datei automatisch. Fehlende Schlüssel werden aus dem Englischen übernommen, und Sonderzeichen der neuen Sprache werden beim Laden der Schrift berücksichtigt.

## Lizenzen

Die mitgelieferte Schrift DejaVu Sans steht unter der in [`assets/fonts/DejaVu-LICENSE.txt`](assets/fonts/DejaVu-LICENSE.txt) genannten freien Lizenz.
