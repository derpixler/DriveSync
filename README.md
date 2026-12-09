# DriveSync

Eine kleine Menüleisten-App für macOS, die Google-Drive-Ordner dauerhaft mit Ordnern auf dem Mac
abgleicht – in beide Richtungen. Google Docs, Sheets und Slides liegen auf dem Mac als echte
Word-, Excel- und PowerPoint-Dateien, nicht als Verknüpfungen.

Gebaut für alle, denen „Google Drive für Desktop“ nicht reicht, weil sie ihre Dokumente lokal als
richtige Dateien brauchen – zum Durchsuchen, Archivieren, Weiterverarbeiten oder zum Arbeiten mit
Word und Excel.

## Inhalt

- [Was DriveSync kann](#was-drivesync-kann)
- [Sicherheitsregeln](#sicherheitsregeln)
- [Voraussetzungen](#voraussetzungen)
- [Installation](#installation)
  - [1. Entwicklerwerkzeuge installieren](#1-entwicklerwerkzeuge-installieren)
  - [2. DriveSync bauen und installieren](#2-drivesync-bauen-und-installieren)
  - [3. Google-Zugang anlegen](#3-google-zugang-anlegen)
  - [4. DriveSync einrichten](#4-drivesync-einrichten)
- [Bedienung](#bedienung)
- [Wie der Abgleich funktioniert](#wie-der-abgleich-funktioniert)
- [Dateien und Speicherorte](#dateien-und-speicherorte)
- [Aktualisieren und Deinstallieren](#aktualisieren-und-deinstallieren)
- [Fehlerbehebung](#fehlerbehebung)
- [Bekannte Grenzen](#bekannte-grenzen)
- [Datenschutz](#datenschutz)

## Was DriveSync kann

- **Mehrere Ordnerpaare** – jeweils ein Drive-Ordner (oder „Meine Ablage“ komplett) mit einem
  Ordner auf dem Mac. Jedes Paar lässt sich einzeln anstoßen, pausieren und mit eigenem
  Prüfintervall betreiben.
- **Echte Office-Dateien** – Google Docs → `.docx`, Sheets → `.xlsx`, Slides → `.pptx`,
  Zeichnungen → `.pdf`. Änderst du eine solche Datei auf dem Mac, wird die Änderung in dasselbe
  Google-Dokument zurückgespielt.
- **Abgleich in beide Richtungen** – neue, geänderte, umbenannte, verschobene und gelöschte
  Dateien und Ordner.
- **Schnelle Reaktion** – lokale Änderungen werden ca. 10 Sekunden nach dem Speichern abgeglichen,
  Drive wird im eingestellten Intervall geprüft.
- **Nachvollziehbar** – ein Protokoll pro Ordnerpaar und automatische Backups vor jeder
  zerstörerischen Änderung.

## Sicherheitsregeln

DriveSync ist bewusst vorsichtig. Diese Regeln gelten immer:

1. **Nichts wird ungefragt gelöscht.** Wurde auf einer Seite etwas gelöscht (Datei oder Ordner),
   erscheint es im Fenster **„Bitte entscheiden“**:
   - *Bestätigen* löscht es auch auf der anderen Seite (Papierkorb auf dem Mac bzw. in Drive).
   - *Ablehnen* holt es von der anderen Seite zurück.
2. **Nichts Neues wird ungefragt hochgeladen.** Neue Dateien und Ordner auf dem Mac erscheinen
   ebenfalls dort:
   - *Bestätigen* lädt sie nach Drive hoch.
   - *Ablehnen* behält sie nur auf dem Mac – DriveSync fragt danach nicht mehr (bei einem Ordner
     gilt das auch für alles, was später darin landet).
3. **Nichts wird ohne Backup gelöscht oder überschrieben.** Vorher wird die alte Fassung nach
   `~/Library/Application Support/DriveSync/Backups/` kopiert – auch Fassungen aus Drive, die
   dafür heruntergeladen werden. Scheitert das Backup, unterbleibt die Änderung. Backups werden
   nie automatisch gelöscht.
4. **Konflikte gehen nie verloren.** Wurde eine Datei auf beiden Seiten geändert, gewinnt die
   Drive-Fassung; deine lokale Fassung bleibt als `… (Konflikt <Datum>).ext` erhalten und wird
   dir zum Hochladen angeboten.
5. **Fehlt ein lokaler Ordner** (z. B. externe Festplatte nicht angeschlossen), hält der Abgleich
   dieses Paars an, statt das als „alles gelöscht“ zu deuten.

Geänderte Dateien werden ohne Rückfrage abgeglichen – mit Backup der überschriebenen Fassung.

## Voraussetzungen

- macOS 14 (Sonoma) oder neuer
- Die Xcode Command Line Tools (kostenlos, ca. 1–2 GB). Xcode selbst wird **nicht** benötigt.
- Ein Google-Konto (privat oder Google Workspace)
- Ca. 15 Minuten für die einmalige Einrichtung

## Installation

DriveSync wird aus dem Quellcode gebaut. Das klingt aufwendiger, als es ist: Es sind ein paar
Befehle im Terminal. Öffne dazu die App **Terminal** (Programme → Dienstprogramme → Terminal).

### 1. Entwicklerwerkzeuge installieren

```bash
xcode-select --install
```

Es öffnet sich ein Dialog – auf **Installieren** klicken und warten. Kommt die Meldung
„command line tools are already installed“, ist alles schon da.

Prüfen:

```bash
swift --version
```

Es sollte eine Swift-Version ab 5.10 erscheinen.

### 2. DriveSync bauen und installieren

```bash
git clone https://github.com/derpixler/DriveSync.git
cd DriveSync
./build.sh --install
```

Das dauert beim ersten Mal ca. eine Minute. Danach liegt die App unter
`~/Applications/DriveSync.app`. Starten:

```bash
open ~/Applications/DriveSync.app
```

In der Menüleiste oben rechts erscheint eine Wolke. DriveSync hat kein Dock-Symbol – das ist
gewollt.

### 3. Google-Zugang anlegen

DriveSync spricht direkt mit der Google-Drive-API. Dafür braucht jede Installation einen eigenen
OAuth-Zugang aus der Google Cloud Console. Das ist kostenlos und einmalig.

1. **Projekt anlegen**
   [console.cloud.google.com](https://console.cloud.google.com) öffnen und mit dem Google-Konto
   anmelden, dessen Drive abgeglichen werden soll. Oben links auf die Projektauswahl klicken →
   **Neues Projekt** → Name z. B. `DriveSync` → **Erstellen**. Danach das Projekt oben auswählen.

2. **Drive API aktivieren**
   Menü → **APIs & Dienste → Bibliothek** → nach „Google Drive API“ suchen → **Aktivieren**.

3. **Zustimmungsbildschirm einrichten**
   Menü → **APIs & Dienste → OAuth-Zustimmungsbildschirm** (heißt teils „Google Auth Platform“)
   → **Los gehts**:
   - **App-Name:** `DriveSync`
   - **Support-E-Mail:** die eigene Adresse
   - **Zielgruppe:** **Intern**, falls angeboten (nur bei Google-Workspace-Konten), sonst **Extern**
   - **Kontakt-E-Mail:** die eigene Adresse
   - Richtlinie bestätigen → **Erstellen**

   > **Wichtig:** Kein **Logo** hochladen und keine **App-Domain** eintragen. Beides ist optional,
   > würde aber eine Prüfung durch Google erzwingen.

4. **Nur bei Zielgruppe „Extern“: App veröffentlichen**
   Unter **Zielgruppe** auf **App veröffentlichen** klicken und bestätigen.

   Warum? Im Status „Testen“ verfallen Googles Anmeldungen nach 7 Tagen, der Abgleich würde dann
   jede Woche abbrechen. Eine Prüfung durch Google ist für die eigene Nutzung nicht nötig.

5. **Zugangsdaten erstellen**
   **Clients** (bzw. **Anmeldedaten → Anmeldedaten erstellen → OAuth-Client-ID**):
   - **Anwendungstyp:** **Desktop-App**
   - **Name:** `DriveSync`
   - **Erstellen**

   Es erscheinen **Client-ID** und **Clientschlüssel** – beide werden gleich gebraucht. Sie
   stehen auch in der JSON-Datei, die man dort herunterladen kann (`client_id`,
   `client_secret`).

> Die Zugangsdaten gehören nur dir. Nicht weitergeben und nicht in ein Git-Repository einchecken
> (`client_secret_*.json` ist in diesem Repository bereits per `.gitignore` ausgeschlossen).

### 4. DriveSync einrichten

1. Auf die Wolke in der Menüleiste klicken → **Einstellungen …**
2. Unter **Google-Zugang** Client-ID und Clientschlüssel eintragen → **Bei Google anmelden**.
3. Im Browser das Google-Konto wählen. Bei der Warnung **„Google hat diese App nicht überprüft“**
   auf **Erweitert → Weiter zu DriveSync** klicken (das ist deine eigene App) und den Zugriff
   auf Google Drive **erlauben**.
4. Unter **Ordnerpaare** auf **Ordnerpaar hinzufügen …** klicken:
   - **Drive-Ordner:** **Wählen …** → durch den Drive klicken → **„… synchronisieren“**.
     Ganz oben „Meine Ablage“ zu wählen gleicht den kompletten Drive ab.
   - **Lokaler Ordner:** **Wählen …** → am besten einen **neuen, leeren Ordner** anlegen.
   - **Drive prüfen:** wie oft Drive auf Änderungen geprüft wird.
   - **Übernehmen**, dann **Speichern**.
5. Optional: **Beim Anmelden am Mac starten** einschalten.

Der erste Abgleich lädt den Drive-Ordner komplett herunter. Bei großen Ordnern dauert das – der
Fortschritt steht unten im Einstellungsfenster.

## Bedienung

### Menüleiste

Das Symbol zeigt den Gesamtzustand:

| Symbol | Bedeutung |
|---|---|
| Wolke | alles in Ordnung |
| Kreispfeile | ein Abgleich läuft |
| Fragezeichen | Entscheidungen offen (siehe „Bitte entscheiden“) |
| Wolke mit Ausrufezeichen | ein Fehler ist aufgetreten |

Im Menü steht jedes Ordnerpaar mit seinem Zustand (✓ aktuell, ⟳ läuft, … wartet,
? Entscheidung offen, ⚠︎ Fehler, ⏸ pausiert). Im Untermenü eines Paars:

- Status, letzter Abgleich, Fehler, Prüfintervall
- **Jetzt synchronisieren** – nur dieses Paar
- **Ordner öffnen** / **Protokoll öffnen**

Außerdem: **Alle synchronisieren**, **Abgleich abbrechen** (bereits Erledigtes bleibt erhalten),
**Backups öffnen**, **App-Protokoll öffnen**, **Einstellungen …**.

### Fenster „Bitte entscheiden“

Öffnet sich von selbst, sobald etwas Neues zu entscheiden ist, und ist sonst über das Menü
erreichbar. Einträge auswählen (oder **Alle auswählen**) und **Bestätigen** oder **Ablehnen**
klicken. Was du offen lässt, wird beim nächsten Mal wieder gezeigt. Was „Bestätigen“ und
„Ablehnen“ jeweils bedeuten, steht über jeder Gruppe.

### Ordnerpaare verwalten

In den Einstellungen unter **Ordnerpaare**:

- **Schalter** links: Paar pausieren / fortsetzen
- **Ändern …**: Drive-Ordner, lokalen Ordner oder Prüfintervall ändern
- **⊖**: Paar entfernen – beendet nur den Abgleich, es wird **nichts gelöscht**

Paare dürfen sich nicht überschneiden: weder derselbe oder ein verschachtelter Drive-Ordner noch
ineinanderliegende lokale Ordner. Solange „Meine Ablage“ komplett abgeglichen wird, sind daher
keine weiteren Paare möglich.

## Wie der Abgleich funktioniert

DriveSync merkt sich pro Paar, wie beide Seiten beim letzten Abgleich aussahen. Bei jedem Lauf
vergleicht es beide Seiten mit diesem Stand:

| Situation | Was passiert |
|---|---|
| Datei auf dem Mac geändert | hochladen (vorher Backup der Drive-Fassung) |
| Datei in Drive geändert | herunterladen (vorher Backup der Mac-Fassung) |
| auf beiden Seiten geändert | Drive gewinnt, Mac-Fassung bleibt als Konflikt-Kopie |
| neu auf dem Mac | Rückfrage: hochladen? |
| neu in Drive | herunterladen |
| auf einer Seite gelöscht | Rückfrage: auch auf der anderen Seite löschen? |
| umbenannt/verschoben | auf der anderen Seite nachziehen, ohne neu zu übertragen |

**Auslöser:**

- **Änderungen auf dem Mac** – DriveSync überwacht die lokalen Ordner und gleicht ca. 10 Sekunden
  nach der letzten Änderung ab. Was während eines laufenden Abgleichs gespeichert wird, kommt
  direkt danach dran.
- **Änderungen in Drive** – im Prüfintervall des Paars (Standard: 15 Minuten), beim Start der App
  und bei jedem Abgleich, den eine lokale Änderung auslöst.
- **Von Hand** – „Jetzt synchronisieren“ bzw. „Alle synchronisieren“.

Paare laufen immer nacheinander, nie gleichzeitig. Downloads laufen mit bis zu 6 Dateien
parallel.

## Dateien und Speicherorte

| Was | Wo |
|---|---|
| App | `~/Applications/DriveSync.app` |
| Einstellungen | `~/Library/Application Support/DriveSync/config.json` |
| Google-Anmeldung (nur für deinen Benutzer lesbar) | `~/Library/Application Support/DriveSync/tokens.json` |
| Sync-Stand je Paar | `~/Library/Application Support/DriveSync/state*.json` |
| Backups | `~/Library/Application Support/DriveSync/Backups/<Zeitpunkt>/<Paar>/Mac|Drive/…` |
| Protokoll je Paar | `~/Library/Logs/DriveSync/<Paar> [<Kennung>].log` |
| App-Protokoll | `~/Library/Logs/DriveSync.log` |

Protokolle werden ab 5 MB rotiert (höchstens zwei Dateien je Protokoll). Backups wachsen mit
jeder Änderung und werden nie automatisch aufgeräumt – gelegentlich selbst hineinschauen.

### Kommandozeile

Für Tests und Skripte (bei beendeter App verwenden):

```bash
~/Applications/DriveSync.app/Contents/MacOS/DriveSync --sign-in    # Google-Anmeldung
~/Applications/DriveSync.app/Contents/MacOS/DriveSync --sync-once  # alle aktiven Paare einmal abgleichen
```

`--sync-once` trifft keine Entscheidungen: Löschungen und neue lokale Dateien werden nur als
„offen“ aufgelistet.

## Aktualisieren und Deinstallieren

**Aktualisieren:**

```bash
cd DriveSync
git pull
./build.sh --install
open ~/Applications/DriveSync.app
```

Einstellungen, Anmeldung und Sync-Stand bleiben erhalten.

**Deinstallieren:**

1. Menü → **DriveSync beenden**
2. In den Einstellungen vorher ggf. **Beim Anmelden am Mac starten** ausschalten
3. Löschen:
   ```bash
   rm -rf ~/Applications/DriveSync.app
   rm -rf ~/Library/Application\ Support/DriveSync   # Achtung: enthält auch die Backups
   rm -rf ~/Library/Logs/DriveSync ~/Library/Logs/DriveSync.log*
   ```
4. Google-Zugriff widerrufen: [myaccount.google.com/permissions](https://myaccount.google.com/permissions)

Deine abgeglichenen Dateien auf dem Mac und in Drive bleiben dabei unberührt.

## Fehlerbehebung

| Problem | Lösung |
|---|---|
| „Zugriff blockiert … App wird gerade getestet“ | Zustimmungsbildschirm → Zielgruppe → **App veröffentlichen** (oder dich als Testnutzer eintragen) |
| „Anmeldung abgelaufen oder widerrufen“ | App steht noch auf „Testen“ (7-Tage-Grenze) → veröffentlichen, dann neu anmelden |
| „Für das Hochladen bitte neu anmelden“ | Menü → **Neu bei Google anmelden** (die Anmeldung hat nur Leserechte) |
| Nichts passiert | Ist das Paar pausiert (⏸)? Protokoll des Paars ansehen |
| Neue Datei wird nicht hochgeladen | Wartet auf Bestätigung → Menü → **Entscheidung(en) offen …** |
| „Zielordner fehlt“ | Lokaler Ordner gelöscht/umbenannt oder Laufwerk nicht verbunden |
| `swift: command not found` | Schritt 1 wiederholen: `xcode-select --install` |

## Bekannte Grenzen

- **Google-Dokumente zurückspielen ist nicht verlustfrei.** Kommentare, Änderungsvorschläge und
  manche Formatierungen eines Google Docs können verloren gehen, wenn die `.docx`-Fassung vom Mac
  zurückgespielt wird. Die vorherige Fassung liegt im Backup und im Versionsverlauf von Google.
- Nicht unterstützt: **„Für mich freigegeben“** und **geteilte Ablagen**, Google Forms, Sites und
  Verknüpfungen (werden übersprungen).
- Bei jedem Lauf wird die komplette Ordnerstruktur des Paars in Drive gelesen. Bei sehr großen
  Ordnern (z. B. „Meine Ablage“ komplett) dauert jeder Lauf entsprechend.
- Dateien, die gerade noch geschrieben werden (in den letzten 5 Sekunden geändert), werden erst
  beim nächsten Lauf berücksichtigt.
- Die App ist nur lokal signiert. Auf einen anderen Mac kopiert, blockiert macOS sie – dort
  ebenfalls aus dem Quellcode bauen.

## Datenschutz

DriveSync spricht ausschließlich mit Google (Anmeldung und Drive-API). Es gibt keinen eigenen
Server, keine Telemetrie und keine Weitergabe von Daten. Zugangsdaten und Anmeldung liegen nur auf
deinem Mac.

Die Berechtigung „Google Drive ansehen, bearbeiten, erstellen und löschen“ gilt technisch für
deinen ganzen Drive; DriveSync arbeitet aber nur in den Ordnern, die du als Paar eingerichtet hast.

## Entwicklung

```bash
swift build             # Debug-Build
./build.sh              # App-Bundle nach build/DriveSync.app
./build.sh --install    # zusätzlich nach ~/Applications
```

| Datei | Inhalt |
|---|---|
| `SyncEngine.swift` | Abgleichslogik, Entscheidungen, Backups |
| `DriveAPI.swift` | Google-Drive-API (lesen, exportieren, hochladen) |
| `OAuth.swift` | Google-Anmeldung (Loopback + PKCE) |
| `SyncController.swift` | Warteschlange, Zeitpläne, Dateiüberwachung |
| `App.swift` | Menü, Einstellungen, Kommandozeile |
| `DecisionWindow.swift` | Fenster „Bitte entscheiden“ |
| `DriveFolderPicker.swift` | Drive-Ordnerauswahl |
| `FolderWatcher.swift` | Überwachung lokaler Ordner (FSEvents) |
| `Config.swift` | Einstellungen, Pfade, Protokolle |
