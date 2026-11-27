# Schritt-für-Schritt-Anleitung (DE): `KindleFill` / `kindlefill`

Diese Anleitung erklärt auf Deutsch, **wozu** `kindle-mtp-filler` dient, **wie man die macOS-GUI (`KindleFill.app`) sowie die CLI-Tools benutzt** und **wie der Code intern funktioniert**.

---

## 1. Zweck & Hintergrund

Vor einem Jailbreak (z. B. *Sanctuary* auf dem Kindle Colorsoft) verhindert das Auffüllen des freien Speichers auf **~80 MB** (Empfehlung von [kindlemodding.org](https://kindlemodding.org/jailbreaking/prevent-auto-update/): 50–90 MB), dass der Kindle im WLAN automatisch ein vollständiges Firmware-Update (OTA) herunterlädt.

- **Warum MTP?** Kindles ab der 11. Generation (inkl. Colorsoft) nutzen **MTP** statt USB-Massenspeicher. Herkömmliche Shell-Skripte für gemountete Laufwerke funktionieren dort nicht.
- **Warum Ein-Session-Architektur?** Standard-`libmtp`-CLI-Befehle (`mtp-detect`, `mtp-sendfile`, `mtp-rm`) öffnen je Aufruf eine neue MTP-Session. Auf dem Kindle Colorsoft trennt das Gerät danach oft die USB-Verbindung und müsste für jede Datei neu angesteckt werden. `KindleFill` erledigt daher jede Aktion (**Füllen**, **Aufräumen**, **Prüfen**) in **einer einzigen MTP-Session**.

---

## 2. Voraussetzungen & Bauen (macOS 13+)

1. Xcode Command Line Tools und `libmtp` installieren:
   ```bash
   brew install libmtp
   ```

2. GUI-App (`KindleFill.app`) + CLI-Tools bauen:
   ```bash
   make app
   ```

3. App starten:
   ```bash
   open build/KindleFill.app
   ```

---

## 3. Praktische Anwendung mit der GUI (`KindleFill.app`)

1. **Konflikt-Apps beenden:** Schließe OpenMTP, Android File Transfer, MacDroid oder Send to Kindle. `KindleFill` prüft dies automatisch und bietet bei Bedarf einen **Quit**-Button direkt im Banner.
2. **Kindle frisch anstecken:** USB-Kabel abziehen, frisch anstecken, Display entsperren. Die App erkennt den Kindle passiv über das macOS-IORegistry (`VID 0x1949`), **ohne** vorab eine MTP-Session zu öffnen.
3. **Tab „Fill Storage" wählen:**
   - Zielspeicher wählen (Standard: **80 MB (Recommended)**, Presets 60 / 80 / 90 MB oder eigener Wert).
   - Chunk-Größe belassen (Standard: **512 MB**).
   - **Keep Mac awake (caffeinate)** aktiviert lassen (nutzt nativ macOS `IOPMAssertion`).
   - Auf **Fill Kindle Storage** klicken.
4. **Abwarten (~15 min am Colorsoft, ~20 MB/s):** Live-Fortschritt, Geschwindigkeit, Restzeit und Log werden angezeigt. Bei Abbruch einfach Kabel neu anstecken und erneut starten – `kindlefill` setzt die Nummerierung (`FILLER_001.dat`, `FILLER_002.dat`, …) automatisch fort.
5. **Nach dem Jailbreak aufräumen:** Sobald der Jailbreak und der OTA-Blocker aktiv sind, im Tab **Clean Up** erst optional **Preview (Dry Run)** ausführen und danach mit **Delete Filler & Updates** alle `FILLER_*.dat` sowie eventuelle `update*.bin` / `.partial`-Reste in einer Session entfernen.

---

## 4. Alternativ direkt im Terminal (CLI)

Alle drei C-Helfer stehen nach `make cli` oder `make app` auch direkt unter `build/` zur Verfügung:

```bash
# Speicher bis ~80 MB frei füllen (Mac bleibt wach)
caffeinate -is ./build/kindlefill --target-mb 80 --chunk-mb 512

# Root-Verzeichnis & Speicher prüfen
./build/kindlels

# Trockenlauf & Löschen nach dem Jailbreak
./build/kindleclean -n
./build/kindleclean
```

---

## 5. Wie der Kern (`mtp-core/kindlefill.c` & `kindle_common.h`) intern funktioniert

1. **Gerätesuche (`LIBMTP_Detect_Raw_Devices`):** Bis zu 8 Versuche im Abstand von 2 Sekunden.
2. **Uncached Session (`LIBMTP_Open_Raw_Device_Uncached`):** Öffnet den Kindle direkt ohne langwierigen Voll-Cache.
3. **Speicher & Bestand prüfen:** Liest `FreeSpaceInBytes` in MiB aus und scannt das Root-Verzeichnis (`parent_id = 0`) nach bestehenden `FILLER_NNN.dat`-Dateien (Fortsetzungslogik) sowie `update*.bin`-Resten.
4. **Sichere Chunk-Berechnung (`kf_next_chunk_mb`):**
   - Stoppt, sobald `remaining <= 8 MB` (`remaining = free_mb - target_free_mb`).
   - Schreibt sonst `min(chunk_mb, remaining - 4)`.
   - Beispiel (11.200 MB frei, Ziel 80 MB): 21 × 512 MB + 1 × 364 MB = 11.116 MB → **84 MB frei**.
5. **Sparse-Dateien (`kf_make_holey_file`):** Legt unter `/tmp/kindlefill_<pid>_FILLER_NNN.dat` per `open(..., O_CREAT|O_EXCL, 0600)` + `ftruncate()` eine Sparse-Datei an. Auf APFS belegt sie praktisch keinen lokalen Speicherplatz und ist sofort fertig; über USB streamt `libmtp` volle Null-Bytes, sodass der Kindle echten Speicherplatz belegt.
6. **Sauberer Abbruch:** Bei Klick auf **Stop** (oder `Ctrl+C`) setzt der Signal-Handler `g_cancelled = 1`, der Fortschritts-Callback gibt `1` an `libmtp` zurück, der Transfer bricht sauber ab und die temporäre Datei wird sofort gelöscht (`unlink`).

---

## 6. Exit-Codes im Überblick

| Code | Bedeutung | Lösung |
| :---: | --- | --- |
| `0` | Erfolgreich abgeschlossen | – |
| `1` | Kein MTP-Gerät gefunden | Kabel abziehen, frisch anstecken, sofort starten (kein `mtp-detect` vorher). |
| `2` | Gerät belegt / nicht öffenbar | OpenMTP / Android File Transfer / Image Capture beenden, neu anstecken. |
| `3` | Keine Storage-Info | Kindle-Bildschirm entsperren und neu anstecken. |
| `4` | Ungültiges Argument oder lokaler `/tmp`-Fehler | Argumente bzw. freien Platz auf `/tmp` prüfen. |
| `5` | Übertragungsfehler | Kabel neu anstecken und erneut starten (Nummerierung läuft weiter). |
| `130` | Vom Nutzer abgebrochen | Temporäre Datei wurde automatisch bereinigt. |
