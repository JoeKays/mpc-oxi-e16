# Modulares E16-Mapping, Schema v1 (Entwurf 4)

Eine JSON-Datei beschreibt das komplette Layout. Der Web-Editor schreibt sie, `OXIE16.lua` liest sie.
Ohne Datei verhält sich der Mixer exakt wie heute. Templates sind nur Startpunkte im Editor, keine
Sonderfälle zur Laufzeit. Eine E16-Seite, die nicht in der Datei steht, behält ihre heutige Funktion.

Umsetzung: `web/core.js` in mpc-live-web-e16 (Regeln, Simulation), `web/` dort (Editor), `src/mapping.lua` (Geräteseite, per
`tools/embed-libs.py` in `OXIE16.lua` eingebettet). Tests: `tests/test_web_core.js`, `tests/test_mapping.lua`,
`tests/test_mapped.lua` (MPC- und E16-Skript zusammen).

Auf der MPC liegt die Datei als `MPC Documents/Devices/OXIE16/mapping.json` (höchstens 64 KB). Änderungen
wirken nach spätestens zwei Sekunden, eine fehlerhafte Datei lässt das letzte gute Mapping in Kraft.

Grundregel: **alles, was ein Encoder tut, steht im Slot.** Seite und `defaults` liefern nur Vorgaben.
Auflösung pro Feld: Slot -> `page.defaults` -> `defaults` -> eingebauter Standard.

## 1. Datei

```json
{
  "format": "oxie16-mapping",
  "version": 1,
  "meta": { "name": "Mein Setup" },
  "defaults": { "display": "auto" },
  "titleBar": { "mixer": "turning", "seconds": 2 },
  "colors": { "sends": "#00F7FF" },
  "pages": []
}
```

## 2. Page

| Feld | Pflicht | Bedeutung |
| --- | --- | --- |
| `id` | ja | eindeutig |
| `e16page` | ja | 1..16, die Seite im E16-Picker; jede nur einmal |
| `title` | ja | max. 24 Zeichen (OLED), das Aufnahme-Zeichen zählt mit; Platzhalter `{send}` = aktiver Send der Gruppe `page` |
| `short` | nein | Kurzname in der Seitenwahl, etwa 5-6 Zeichen. Ohne Angabe der Titel. Braucht eine Launcher-Firmware mit `page.setPageName`, eine ältere zeigt die festen Namen der Szene |
| `sends` | nein | Sends, die `cycleSend` durchschaltet, Standard `[1,2,3,4]`; der erste ist der Startwert |
| `qlinkMode` | bei Q-Link-Slots | `project1`, `project2`, `track`, `screen`: aus welchem Modus die Q-Links der Seite kommen. Mit `fallback` muss es derselbe Modus sein, dann darf das Feld fehlen |
| `fallback` | nein | Hybrid der Seite, siehe unten |
| `titleBar` | nein | Titelzeile nur für diese Seite, siehe unten |
| `defaults` | nein | Vorgaben für alle Slots der Seite |
| `slots` | ja | 0..16 Slots; ein nicht aufgeführter Encoder ist dunkel |

### Send-Gruppen: was schaltet gemeinsam um

Jeder Slot mit `turn.param = "activeSend"` gehört zu einer Gruppe (`sendGroup`). Eine Gruppe hat genau
einen aktiven Send. `cycleSend` schaltet die Gruppe des Slots weiter, auf dem es ausgelöst wird.

| `sendGroup` | Wirkung |
| --- | --- |
| `"page"` (Standard) | alle Slots dieser Gruppe auf der Seite schalten gemeinsam um |
| `"encoder"` | nur dieser Encoder schaltet um |
| `"A"`..`"D"` | frei gewählte Gruppe, z. B. eine Zeile |

Volume- und Pan-Slots sind nie betroffen, können `cycleSend` aber auslösen (z. B. per Hold). Der aktive
Send lebt nur zur Laufzeit, bleibt beim Seitenwechsel erhalten und steht nicht in der Datei.

### titleBar: Titelzeile

Steht in der Datei für alle Seiten und kann pro Seite Feld für Feld überschrieben werden. Ohne Angabe wie heute.

| Feld | Standard | Bedeutung |
| --- | --- | --- |
| `align` | `left` | `left`, `center`, `right` |
| `recMaster`, `recStems`, `recBoth` | `M`, `T`, `TM` | Aufnahme-Zeichen, max. 6 Zeichen, leer = keins |
| `recPlace` | `before` | `before` oder `after` |
| `mixer`, `qlink` | `off`, `stay` | zuletzt bewegten Wert zeigen: `off`, `turning` (für `seconds`), `stay` (bis Seitenwechsel) |
| `seconds` | 2 | 1..10 |
| `format` | `{name} {param} {value}` | dazu `{title}`, `{short_name}` (wie im Encoder-Label) und `{short_param}` (aus `"params": { "volume": "Vol", "pan": "Pan", "send": "Snd", "mute": "Mute", "solo": "Solo" }`, max. 6 Zeichen, Sends mit Nummer); ist die Zeile zu lang, wird der Name gekürzt, nie der Wert |

### fallback: Hybrid pro Seite

`"fallback": { "type": "qlink", "mode": "project1" | "project2" | "track" | "screen" }`

Jeder Slot, dessen `source` im Projekt nicht existiert, zeigt den Q-Link an derselben Encoder-Position.
Ohne `fallback` bleibt er dunkel. Der Q-Link bringt Turn und Press selbst mit. Die MPC hat immer nur einen
aktiven Q-Link-Modus, deshalb gilt der Modus für die ganze Seite. Ein Slot kann sich mit
`"fallback": false` ausnehmen.

**Richtung** (unten links -> oben rechts oder oben links -> unten rechts): eine Füll- und
Umsortierfunktion im Editor, kein Laufzeitfeld. Die Datei nennt immer den physischen Encoder. Dadurch
sind beliebige Anordnungen möglich und das Gerät braucht keine zusätzliche Umrechnung.

## 3. Slot

```json
{
  "e16": 0,
  "source": { "type": "track", "index": 1 },
  "turn":  { "param": "volume" },
  "press": { "action": "toggleMute" },
  "hold":  { "action": "toggleSolo" },
  "display": "db",
  "valueLed": true,
  "meter": true,
  "label": "KICK",
  "color": "#FF0000"
}
```

* `e16`: physischer Encoder 0..15, 0 = unten links (gleiche Zählung wie `MATCHING.md` und MIDI-Kanal).
* `label`: Format mit max. 4 Zeichen, siehe unten. Standard `{name}`.
* `color`: `track` (Standard, Trackfarbe), `param` (feste Farbe je Parameter aus `colors`), Name aus
  `colors` oder `#RRGGBB`. `param` macht gemischte Seiten lesbar, weil Track 1 dort mehrfach vorkommt.
* `sendGroup`: siehe Abschnitt 2.
* `display`: `auto`, `db`, `pan`, `pct`, `none`.
* `valueLed`: weiße LED an der Reglerposition. `meter`: VU-Balken im Ring. Ohne Angabe beide an bei Volume, sonst aus
  (wie heute). Mit beiden zeigt der Ring den Pegel und die weiße LED den Regler; ohne Meter zeigt der farbige
  Bogen den Wert und die weiße LED seine Spitze.
* `MUTE` ersetzt das Label bei Volume-Encodern und überall, wo `toggleMute` liegt, `SOLO` nur, wo `toggleSolo` liegt.

### source: welcher Kanal

| `type` | `index` | auf der MPC |
| --- | --- | --- |
| `track` | 1..128 | normaler Track |
| `submix` | 1..8 | Submix |
| `return` | 1..4 | Return |
| `output` | 1..16 | Output-Paar; **1 = Out 1/2 = MAIN** |
| `qlink` | 1..16 | Q-Link dieser Nummer aus dem `qlinkMode` der Seite |

Ein Q-Link bringt Name, Wert, Farbe und Press (an/aus) selbst mit, `turn`, `display`, `label` und `color` gelten für ihn nicht.
`press` und `hold` dürfen dort nur `none` (Press: wie auf der MPC), `gotoPage` oder `recStems` sein. Das Auffüllen durch
`fallback` bleibt davon unberührt: ein fehlender Kanal zeigt weiter den Q-Link derselben Encoder-Position.

Kein eigener Typ `master`: Die MPC führt ihre Outputs intern als Master-Tracks, `output 1` ist der
Main-Ausgang. Kein `offset`: der Index steht direkt im Slot, Seiten sind frei mischbar.

### turn.param

`volume`, `pan`, `send1`..`send4`, `activeSend`, `none`. Outputs und Returns haben keine Sends.

### press.action / hold.action

Beide akzeptieren dieselbe Liste:

| Aktion | Wirkung |
| --- | --- |
| `none` | nichts |
| `toggleMute`, `toggleSolo` | an/aus |
| `toggleMinMax` | `turn.param`: über 0 -> 0 %, bei 0 -> 100 % (heutiges Send-Verhalten) |
| `setValue` | `turn.param` auf `value` (0..1), z. B. Pan-Mitte = 0.5 |
| `cycleSend` | aktiven Send der Seite weiterschalten |
| `gotoPage` | zu `page` (id) springen |
| `recStems`, `recMaster` | Aufnahme starten/stoppen |

Hold feuert nach 500 ms, dann entfällt Press. Ein Press feuert deshalb erst beim Loslassen.

### label: Format

Fester Text und Platzhalter, zusammen immer 4 Zeichen. `{name}` füllt den Platz, der übrig bleibt.
Endet ein Name auf eine Nummer, bleibt sie beim Kürzen erhalten: `TR12` wird mit `{name}{param}` zu `T12V`,
mit `{name}S{send}` zu `12S1`. 
Kanäle mit Standardnamen bekommen ein Kürzel: `TR1`, `Sub1`, `Ret1`, `O11` (`Out 11/12`). Änderbar über
`"names": { "track": "TR", "submix": "Sub", "return": "Ret", "output": "O", "record": "RO" }`, je max. 3 Zeichen;
`record` steht während der Master-Aufnahme vor der Output-Nummer: `RO1`, `RO11` (ein Submix auf 2 Zeichen wird `M1`, weil `S1` wie Send 1 aussähe). `{index}` ist bei Outputs ebenfalls die erste Nummer des Paars.

| Platzhalter | Inhalt | Länge |
| --- | --- | --- |
| `{name}` | gekürzter Trackname | Rest |
| `{send}` | Nummer des aktiven oder festen Sends | 1 |
| `{param}` | `V`, `P` oder `S` | 1 |
| `{index}` | Tracknummer | 1-3 |

| Format | "Kick", Send 2 |
| --- | --- |
| `{name}` | `Kick` |
| `{name}{send}` | `Kic2` |
| `{name}S{send}` | `KiS2` |
| `{name}{param}` | `KicV` |
| `T{index}S{send}` | `T1S2` (nur bis Track 9) |

Beim Umschalten eines Sends ändern sich Label, Wert und Ring aller Slots der Gruppe. Bei kurzen Namen
können zwei Tracks gleich aussehen (`Kick 1`, `Kick 2`); dafür gibt es `{index}`.

## 4. Regeln für den Validator

1. `e16page`, `id` und `e16` innerhalb einer Seite sind eindeutig, Indizes im erlaubten Bereich.
2. `cycleSend` verlangt, dass die Gruppe des Slots mindestens einen `activeSend`-Slot hat.
3. Kein Send-Parameter auf `output` oder `return`.
4. `{send}` im Label nur bei `activeSend` oder `send1`..`send4`, im Titel nur mit einer Gruppe `page`.
5. Festtext und Platzhalter passen in 4 Zeichen, `{name}` behält mindestens 1.
6. `gotoPage` zeigt auf eine vorhandene Seite.

## 5. Templates und Editor-Werkzeuge

| Template | Slots | turn | press | hold |
| --- | --- | --- | --- | --- |
| VOL A | Track 1-16, Seiten-Fallback Project 2 | volume | toggleMute | none |
| VOL B | Track 17-32 | volume | toggleMute | none |
| VOL M | Submix 1-8, Return 1-4, Output 1-4 | volume | toggleMute | `e16` 11 recStems, 12-15 recMaster |
| PAN | Track 1-16 | pan | setValue 0.5 | none |
| SEND | Track 1-16, Gruppe `page`, Titel `SEND {send}` | activeSend | cycleSend | toggleMinMax |
| SEND 1..4 | Track 1-16 | send1..4 | toggleMinMax | none |
| STRIP 4 | Zeilen: Volume, Pan, Send 1, Send 2 für Track 1-4 | je Zeile | je Zeile | none |
| VOL+SEND 8 | Volume 1-8, darunter Sends 1-8, Gruppe `page` | volume / activeSend | toggleMute / cycleSend | none |

VOL A, VOL M, PAN und SEND 1..4 entsprechen dem heutigen Verhalten (VOL M heißt heute VOL B).

Gemischte Seiten sollen ohne 16 Einzelklicks entstehen. Der Editor braucht dafür:

* **Bereich füllen:** Zeile, Spalte, Hälfte oder freie Auswahl; Kanaltyp, Startindex, Parameter, Richtung.
* **Mehrfachauswahl:** ein Feld für alle gewählten Slots auf einmal ändern.
* **Seite duplizieren mit Versatz:** aus STRIP 4 für Track 1-4 wird mit Versatz 4 die Seite für Track 5-8.

## 5a. Umsetzung auf dem Gerät

Die MPC rechnet alles, das E16 zeichnet pro Encoder nur, was ankommt. Nachrichten: `docs/PROTOCOL.md`,
Abschnitt "Mapped pages".

## 6. Trennung für den späteren Live-Mixer

Mapping (diese Datei) und Live-Zustand (Werte, Namen, Farben, Mute, Meter, aktiver Send) bleiben
getrennte Nachrichten. Der Browser adressiert Kanäle mit demselben `source`-Objekt wie die Datei. So
kann ein Tablet-Mixer später beliebig viele Kanäle zeigen, ohne vom E16-Layout abzuhängen.

## 7. Auf dem Gerät zu prüfen

* Solo: laut Dump gibt es `Solo`, `GetSolo`, `SetSolo` auf normalen und Master-Tracks; ungetestet.
* `gotoPage`: läuft im Test über `controller.setPage`, auf dem Gerät noch nicht geprüft.
* `track` über 16: Lesen von Namen läuft, Schreiben von Volume/Pan/Send noch nicht getestet.
