# WudCompress für Apple Silicon

Die macOS-App bündelt entpackte Wii-U-Spiele mit passenden Updates und DLCs als Cemu-Archive und kann diese wieder entpacken. Sie konvertiert außerdem WUD und WUX v1. Das Terminalwerkzeug unterstützt die Konvertierung zwischen WUD und WUX. Alle Daten werden lokal verarbeitet. Das Xcode-Projekt enthält die benötigten Archivbibliotheken als Quellcode.

## Sprache

Das Menü mit der Weltkugel wechselt zwischen Deutsch, Română und English. Die App speichert die Auswahl. **Automatisch** folgt der ersten unterstützten macOS-Sprache und verwendet sonst Englisch. Systemdialoge folgen den Systemeinstellungen. Die Ordnerkennzeichnungen `[Game]`, `[Update]` und `[DLC]` bleiben unverändert. Das separate Terminalwerkzeug verwendet weiterhin Deutsch.

## Warteschlange und Fortschritt ab Version 1.19

- **Liste wiederhergestellt** erscheint nach dem Neustart, wenn eine Liste gespeichert wurde. Die App speichert die drei Modi getrennt unter `~/Library/Application Support/WudCompress/Queues/`. Dort liegen lokale Auftragsdaten, Pfade, Einstellungen und Fehlermeldungen. Das Spiel selbst wird dort nicht gespeichert. **Liste leeren** entfernt die gespeicherte Liste des gewählten Modus.
- **Fortsetzen nach einem Neustart** erfolgt über die normale Starttaste. Die App überspringt gespeicherte fertige Aufträge. Ein unterbrochener Auftrag beginnt von vorn. Die Auswahl für Originale steht nach dem Neustart immer auf **Behalten**. Prüfe bei einem abrupten Stromausfall zuerst den Zielordner, da zwischen dem Speichern der Ausgabe und der lokalen Bestätigung ein kurzer Zeitraum liegt.
- **Pause** hält die Verarbeitung am nächsten sicheren Arbeitsschritt an. Offene Systemzugriffe können noch auslaufen. **Fortsetzen** führt im selben Durchlauf den aktuellen Auftrag weiter. **Abbrechen** während einer Pause löst diese und hält nach dem aktuellen Auftrag an.
- **Gesamt** zählt bearbeitete Aufträge einschließlich fehlgeschlagener Versuche und berücksichtigt den Fortschritt im laufenden Auftrag. Jeder Auftrag hat das gleiche Gewicht. Die Restzeit ist eine Schätzung aus der aktiven Laufzeit. Stark unterschiedliche Spielgrößen und längere Löschvorgänge können die Schätzung verändern. Die MB/s beziehen sich auf die in der aktuellen Phase verarbeiteten Nutzdaten.
- **Ruhezustand** bei Inaktivität wird während des Durchlaufs unterbunden. Bei manueller Pause oder am Ende gibt die App die Anforderung wieder frei. Das Display darf sich ausschalten. Manuelles Versetzen in den Ruhezustand und das Zuklappen eines MacBooks bleiben möglich.
- **Protokoll** zeigt Uhrzeit, Pfad und Meldung. Über **Als Text exportieren …** kannst du eine lokale Kopie speichern. Prüfe enthaltene Pfade, bevor du das Protokoll weitergibst. **Fehler erneut versuchen** wiederholt nur fehlgeschlagene, ausgewählte Konvertierungsaufträge. Hinweise zur Bereinigung lösen keine erneute Löschung aus.

Die gespeicherten Listen werden ab 1.19 angelegt. Eine laufende Warteschlange aus einer älteren Version kann die App nicht übernehmen.

## Warteschlange nach dem aktuellen Auftrag anhalten

Ab Version 1.18 beendet **Abbrechen** (Esc) den Durchlauf nach dem aktuellen Auftrag. Das gilt für WUD ↔ WUX sowie für das Erstellen und Entpacken von WUA-Archiven. Ein Spiel mit Update und DLC zählt beim Erstellen als ein Auftrag.

Die Anzeige **Stopp nach diesem Auftrag** bleibt neben dem Fortschrittsbalken sichtbar. Die App führt die vorgesehenen NAS-Wiederholungen, die eingestellte Prüfung und nach erfolgreicher Prüfung auch das gewählte Verschieben oder Löschen der Originale zu Ende. Schlägt der Auftrag fehl, zeigt die App den Fehler und hält ebenfalls an. Der nächste Auftrag startet erst, wenn du den Durchlauf erneut startest. Fertige Einträge bleiben in der Liste und werden übersprungen.

Eine laufende Suche kannst du weiterhin sofort stoppen. **WudCompress beenden** (⌘Q) fordert weiterhin den sofortigen Abbruch an. Lass das Fenster geöffnet, bis der aktuelle Auftrag abgeschlossen ist.

## Speichern auf einem NAS

### Verbindung und Übertragungsrate ab 1.19

Vor dem Auftrag und bei Netzwerkfehlern prüft die App die benötigten Freigaben. Fehlt eine Freigabe, wartet die Warteschlange und prüft nach jeweils drei Sekunden erneut. Sobald die ursprüngliche Freigabe unter demselben Pfad erreichbar ist, fährt die App automatisch fort. Falls macOS die Verbindung nicht selbst wiederherstellt, verbinde die Freigabe im Finder. **Abbrechen** während dieser Wartezeit lässt den Auftrag offen. Ein bereits laufender Systemaufruf kann erst nach seiner Rückkehr reagieren.

Die App passt die Zahl gleichzeitiger Zugriffe auf kleine Dateien an die gemessene Bearbeitungszeit an. Für das Lesen beim Packen und das Schreiben beim Entpacken verwendet sie ein bis sechs Zugriffe, beim Löschen höchstens vier. WUD und WUX verwenden auf Netzlaufwerken Übertragungsblöcke zwischen 512 KiB und 4 MiB. Die Sektorgröße des Dateiformats bleibt unverändert.

Ab Version 1.12 können Quelle und Ziel auf derselben SMB-Freigabe liegen, auch wenn sie das exklusive Umbenennen von macOS nicht unterstützt. Die App erkennt das beim Speichern automatisch. Das gilt für WUD und WUX sowie für das Erstellen und Entpacken von WUA-Dateien.

Die App legt die temporäre Ausgabe im Zielordner an. Unterstützt die Freigabe kein exklusives Umbenennen, reserviert die App den freien Zielnamen kurz mit einer leeren Datei oder einem leeren Ordner und ersetzt diesen Eintrag durch das fertige Ergebnis. Auf solchen Freigaben sind Reservierung und Umbenennen getrennte Schritte. Verändere den reservierten Eintrag währenddessen nicht. Für die Freigabe sind Schreib- und Umbenennungsrechte erforderlich.

### Optimierungen ab 1.13

WudCompress erkennt Netzlaufwerke automatisch. Beim Einlesen kann die App bis zu vier Titelordner oder zwei WUA-Vorschauen gleichzeitig laden. Die Konvertierung arbeitet weiter Spiel für Spiel.

Beim Packen liest die App kleine Quelldateien auf Netzlaufwerken voraus. Bis zu vier unabhängige Blöcke werden gleichzeitig komprimiert und in der ursprünglichen Reihenfolge geschrieben. Die App bündelt die Schreibzugriffe und prüft das Archiv weiterhin byteweise gegen die erneut gelesenen Originale.

Beim Entpacken erhält jeder Titelordner schon beim Anlegen seinen endgültigen Namen. Auf Netzlaufwerken kann die App bis zu sechs kleine Dateien gleichzeitig schreiben, zurücklesen und prüfen. Große Dateien verarbeitet sie abschnittsweise. Vor dem Abschließen oder Aufräumen wartet sie auf alle Schreibvorgänge.

Für WUD und WUX fasst die App benachbarte Sektoren für größere Übertragungen zusammen. Dateiformat und Duplikatprüfung bleiben gleich.

### Automatische Wiederholung ab 1.17

Bei einem vorübergehenden Verbindungs- oder Ein-/Ausgabefehler auf einem Netzlaufwerk versucht die App den aktuellen Auftrag bis zu dreimal erneut. Vor den Versuchen wartet sie 5, 15 und 30 Sekunden. Die Anzeige zählt die verbleibende Zeit herunter. Die Regel gilt beim Erstellen und Entpacken von WUA-Archiven sowie für die Konvertierung zwischen WUD und WUX in der App.

Jeder Versuch öffnet die Dateien neu und beginnt den betroffenen Auftrag von vorn. Die eingestellte Prüfung bleibt aktiv. Die App prüft vor der Wiederholung, ob dieselben Netzlaufwerke noch eingebunden sind. Sie verbindet getrennte Laufwerke nicht selbst. Bleibt der Fehler bestehen, markiert sie den Auftrag als fehlgeschlagen. Die Warteschlange läuft weiter, sofern kein Stopp angefordert wurde.

Bei fortbestehenden vorübergehenden NAS-Fehlern folgt nach den regulären Wiederholungen noch ein einzelner Versuch am Ende der Warteschlange. Dieser zusätzliche Versuch behält die Originale auch bei Erfolg. Ein angeforderter Stopp hat Vorrang.

Bei fehlenden Rechten, Platzmangel, ungültigen Daten oder einem bereits belegten Zielnamen greift die Wiederholung nicht. Das abschließende Umbenennen kann trotz einer Verbindungsstörung schon erfolgreich gewesen sein. Daher wiederholt die App diesen Schritt und das Entfernen der Originale nie automatisch. Wenn die Freigabe während der Bereinigung unerreichbar ist, kann dort ein temporärer Eintrag mit der Endung `.part` zurückbleiben.

## Originale nach der Prüfung

Ab Version 1.11 gibt es über der Starttaste drei Möglichkeiten. Die Auswahl gilt für einen Durchlauf.

- **Behalten** ist die Voreinstellung. Alle Originale bleiben erhalten.
- **In den Papierkorb** verschiebt die Originale in den macOS-Papierkorb. Ist dieser nicht verfügbar, bleibt die Quelle erhalten.
- **Endgültig löschen** entfernt die Originale direkt **ohne Papierkorb**. Vor dem Start zeigt die App die Pfade in einer Liste. Wenn du im Bestätigungsfenster **Abbrechen** wählst, bleibt ab Version 1.20 **Endgültig löschen** ausgewählt. Der Durchlauf startet erst nach deiner Bestätigung. Beim nächsten Startversuch zeigt die App die aktuell ausgewählten Pfade erneut an. Nach dem bestätigten Start wird die Auswahl für den nächsten Durchlauf auf **Behalten** zurückgesetzt. Das Löschen lässt sich nicht rückgängig machen.

Die App entfernt eine Quelle erst, wenn die zugehörige Ausgabe erfolgreich geprüft und am Ziel gespeichert wurde.

- **WUD ↔ WUX** erfordert die Option **Ergebnis überprüfen**. Nur die beim Start ausgewählten Dateien sind betroffen. Während der Verarbeitung hinzugefügte Dateien bleiben erhalten.
- **WUA erstellen** berücksichtigt ausschließlich die tatsächlich archivierten Titelordner von Spiel, Update und DLC. Der gemeinsame Sammelordner und übersprungene Versionen bleiben erhalten. Unverpackte Zusatzdateien im Titelordner schützen die gesamte Gruppe. Reguläre Finder-Dateien namens `.DS_Store` können zusammen mit ihrem Ordner entfernt werden.
- **WUA entpacken** betrifft das ursprüngliche WUA-Archiv. Die extrahierten Ordner bleiben am Ziel.

Ab Version 1.16 zeigen **Originale prüfen** und **Originale löschen** jeweils einen eigenen Fortschrittsbalken mit Prozentwert und Anzahl der Einträge. Die Anzeige zählt alle Dateien und Ordner des aktuellen Auftrags, einschließlich Update und DLC. Beim Verschieben in den Papierkorb zählt die App die ausgewählten Originaldateien oder Titelordner.

Auf Netzlaufwerken kann die App bis zu vier Dateien im selben Ordner gleichzeitig prüfen und endgültig löschen. Die Spiele werden weiterhin nacheinander verarbeitet. **Abbrechen** lässt die Bereinigung des aktuellen Auftrags vollständig durchlaufen. Das geprüfte Ergebnis bleibt erhalten.

Bei fehlgeschlagener Konvertierung, fehlender Prüfung oder während der Konvertierung geänderten Quelldaten bleiben die betroffenen Quellen erhalten. Ein Abbruch macht bereits abgeschlossene Löschungen nicht rückgängig. Bei einem Fehler während des Löschens können einzelne Dateien eines Ordners bereits entfernt sein. **Hinweise** zeigt die betroffenen Pfade und Fehler an.

## In Xcode starten

1. Auf einem Mac mit Apple Silicon und Xcode 16 oder neuer `WudCompress.xcodeproj` öffnen.
2. Das Schema **WudCompress** und **My Mac** auswählen.
3. Mit **⌘R** starten. Mit **⌘U** die Tests ausführen.

Das Deployment Target ist macOS 14.0. Beide Programme werden ausschließlich für arm64 gebaut. Die lokale Ad-hoc-Signatur benötigt kein Entwicklerkonto. Für eine öffentliche Verteilung sind Signierung und Notarisierung separat einzurichten.

Alternativ baut und startet `./script/build_and_run.sh` die Release-App. Mit `--verify` kontrolliert das Skript zusätzlich den Prozessstart.

## Spiel, Update und DLC zusammen als WUA speichern

1. In der App **WUA erstellen** wählen. Einen gemeinsamen Ordner oder mehrere einzelne Titelordner hineinziehen oder über **⌘O** öffnen. Der Ordnername ist beliebig. Entpackte Titel benötigen normalerweise die Verzeichnisse `code`, `content` und `meta`. Verschlüsselte Installationspakete und Disc-Abbilder sind keine Eingaben für diesen Modus.
2. Die Liste zeigt pro Grundspiel das Spielicon, die Region, Titel-ID und zugeordneten Versionen. Mit **Details** die Quellpfade kontrollieren und über die Häkchen die gewünschten Spiele auswählen. Die Versionsangabe **DLC v0** bezeichnet einen vorhandenen DLC mit Version null.
3. Zielordner außerhalb der Inhaltsverzeichnisse wählen und **WUA erstellen** anklicken. Die App erstellt jedes Archiv einzeln und liest es anschließend vollständig zurück. Vorhandene Dateien bleiben erhalten. Ein bereits belegter Ausgabename erhält einen Nummernzusatz.
4. Die fertige WUA-Datei in Cemu öffnen oder ihren Ordner der Spieleliste hinzufügen. Das [WUA-Format von Cemu](https://cemu.info/changelog.html) unterstützt mehrere zusammengehörige Titel in einem Archiv.

Das Spielicon stammt aus `meta/iconTex.tga` im Grundspiel. Fehlt es oder ist es unlesbar, nutzt die App das Icon des zugeordneten Updates. Andernfalls erscheint ein Controller-Symbol. Die Vorschau wird lokal geladen und ändert die Spieldaten nicht.

**Lost Reavers Notice** kann ab Version 1.14 auch ohne `content` gepackt werden. Die Ausnahme gilt ausschließlich für die Titel-IDs `00050000101f0a00` (Japan), `0005000010204f00` (USA) und `0005000010204500` (Europa) aus `code/app.xml`. Fehlt der Ordner, legt die App ihn nur im WUA-Archiv leer an und prüft ihn dort. Beim Entpacken erscheint er als leerer Ordner. Ein vorhandener `content`-Ordner wird wie gewohnt vollständig eingepackt.

Die App liest die ID und die hexadezimale Version aus `code/app.xml`. `meta/meta.xml` liefert Name und Region. Die Präfixe `00050000`, `0005000e` und `0005000c` stehen für Grundspiel, Update und DLC. Für die Zuordnung müssen die letzten acht Stellen übereinstimmen. Im Regelfall müssen bekannte Regionsmasken übereinstimmen oder sich überschneiden. Bei mehreren Versionen pro Typ wird die höchste verwendet. Fehlende Grundspiele und übersprungene Versionen erscheinen als Hinweise. Spielstände sind keine Bestandteile des Archivs.

**Runbow (Japan)** bekommt ab Version 1.15 auch den DLC mit der abweichenden Regionsangabe EUR. Die App prüft dafür die japanische Spiel-ID `00050000101dd700` mit Produktcode `WUP-P-ARNJ` und die DLC-ID `0005000c101dd700` mit Produktcode `WUP-M-ARNJ`. Die Regionsangaben und alle Originaldateien bleiben im Archiv unverändert. **Details** zeigt die Region jedes Bestandteils an.

Die interne Struktur folgt [Cemus Title Manager](https://github.com/cemu-project/Cemu/blob/fa7a265e0370d7d740917b1b5a23bae7978133c4/src/gui/wxgui/components/wxTitleManagerList.cpp#L489-L504). Jeder Titel bekommt ein eigenes Verzeichnis mit der 16-stelligen ID und dem Suffix `_v` gefolgt von der dezimalen Version. Die drei Verzeichnisse `code`, `content` und `meta` bleiben getrennt. Symbolische Links im Titel führen zum Abbruch, Finder-Metadaten werden übersprungen.

## WUA entpacken

1. Eine oder mehrere WUA-Dateien ins Fenster ziehen. Für ganze Ordner zuerst **WUA entpacken** wählen. Die App findet auch WUA-Dateien in Unterordnern. Alternativ mit **⌘O** auswählen.
2. In der Liste Spielicon und enthaltene Versionen prüfen. Standardmäßig erhält jedes Archiv einen eigenen Ordner neben der WUA-Datei. **Ändern…** wählt einen gemeinsamen Zielordner. Dabei bleibt die Ordnerstruktur ab dem hinzugefügten Quellordner erhalten. Belegte Namen erhalten eine Nummer.
3. **WUA entpacken** anklicken. Die App prüft die SHA-256-Prüfsumme des Archivs, entpackt alle Einträge in einen temporären Ordner und vergleicht die geschriebenen Daten byteweise mit dem entpackten Inhalt. Erst nach Erfolg wird der Ordner unter dem endgültigen Namen sichtbar. **Im Finder zeigen** öffnet die Ergebnisse. Die WUA-Datei bleibt standardmäßig erhalten.
4. Bei einem Fehler zeigt **Fehler** den Grund an. Ohne Stopp fährt die Warteschlange mit der nächsten WUA fort. **Abbrechen** lässt das laufende Archiv fertig entpacken. Bereits abgeschlossene Ausgaben bleiben erhalten.

Im Ausgabeordner benennt die App die Titelordner automatisch nach dem Muster `Spielname [Game] [0005000010144000]`, `Spielname [Update] [0005000e10144000]` und `Spielname [DLC] [0005000c10144000]`. Alle drei verwenden den Namen des zugehörigen Grundspiels, bevorzugt den englischen Langtitel aus `meta/meta.xml`. Fehlt der Name, prüft die App andere Namensfelder, die zugehörigen Zusatzinhalte und zuletzt den WUA-Dateinamen. Zeilenumbrüche und Sonderzeichen werden bereinigt. Die Titel-ID stammt jeweils aus dem Archivpfad. Bei mehreren Versionen derselben ID steht vor dem Typ zusätzlich die Version.

Die enthaltenen Dateien, Pfade und leeren Unterordner bleiben erhalten. Zum erneuten Packen den gemeinsamen Ausgabeordner in **WUA erstellen** ziehen.

Individuelle Schreibweisen der früheren Ordnernamen, Zeitstempel, Zugriffsrechte und Dateien außerhalb der archivierten Verzeichnisse lassen sich aus diesen WUA-Dateien nicht wiederherstellen. Das gilt auch für eine ursprüngliche WUD- oder WUX-Disc. Die Prüfsumme erkennt Beschädigungen und belegt keine Herkunft.

## WUD und WUX konvertieren

Ziehe eine beliebige Kombination aus Dateien und Ordnern aus dem Finder ins Fenster oder wähle sie mit **⌘O** aus. Die App sucht im Hintergrund in allen Unterordnern nach `.wud` und `.wux`. Die Groß- und Kleinschreibung spielt keine Rolle. Andere Formate und symbolische Links innerhalb der Ordner werden übersprungen. Mit **Suche stoppen** lässt sich eine laufende Suche beenden.

Für WUD und WUX nutzt die Warteschlange eine gleichnamige Bilddatei im selben Ordner, zum Beispiel `Spiel.png` für `Spiel.wud` oder `Spiel.wux`. Sie unterstützt PNG, JPG, JPEG und TGA. Ohne passende Datei bleibt das Statussymbol sichtbar. Die App entschlüsselt keine Disc-Abbilder.

Über **Aus Ordnern** wählst du den Dateityp für alle Ordner und Unterordner. **Beide** ist beim App-Start ausgewählt. **Nur WUD** nimmt Dateien mit der Endung `.wud` zum Komprimieren auf. **Nur WUX** nimmt Dateien mit der Endung `.wux` zum Entpacken auf.

Du kannst den Filter vor oder nach dem Einlesen ändern. Die Liste zeigt an, wie viele Dateien ausgeblendet sind. Einzeln hinzugefügte Dateien bleiben unabhängig vom Filter in der Warteschlange. Während einer laufenden Konvertierung ist die Auswahl gesperrt. Danach kannst du zum anderen Format wechseln. Bereits fertige Dateien werden beim Wechsel nicht erneut verarbeitet. **Liste leeren** entfernt auch ausgeblendete Einträge.

Die App sortiert die Treffer innerhalb jedes Ordners nach Pfad und übernimmt jeden Dateipfad nur einmal. Das gilt auch bei überlappenden Ordnern. Ist eine Datei unlesbar, erscheint der Fehler in ihrer Zeile. Die Konvertierung startet erst auf Knopfdruck, sofern die Warteschlange noch nicht läuft.

### Ausgabeordner

Ohne Zielauswahl bleibt jede Ausgabe neben ihrer Quelle. Mit **Ändern…** wählst du einen anderen Zielordner. Die App übernimmt den Namen jedes hinzugefügten Quellordners und die vollständige Struktur darunter. Aus `Spiele/Wii U/Titel.wud` wird bei Auswahl von `Ziel` die Datei `Ziel/Spiele/Wii U/Titel.wux`. Die Warteschlange zeigt unter jedem Namen den geplanten relativen Ausgabepfad. Mit **Zurücksetzen** wechselst du zurück zur Ausgabe neben der Quelle.

- Sobald die erste Datei eines Quellordners verarbeitet wird, legt die App auch dessen leere Unterordner an. Dateien anderer Formate werden nicht kopiert. Ein Abbruch kann bereits angelegte Ordner zurücklassen.
- Einzelne Dateien ohne zugehörigen Quellordner landen direkt im Ziel. Überlappen hinzugefügte Ordner, bestimmt der äußerste Ordner die Struktur. Wählst du den Quellordner selbst als Ziel, wird sein Name nicht doppelt angehängt.
- Dateien mit gleichem Namen in verschiedenen Unterordnern behalten ihren Namen. Ist eine Ausgabedatei im selben Zielpfad schon vorhanden, ergänzt die App eine Nummer. Symbolischen Links innerhalb der Zielstruktur folgt sie nicht.

### Konvertierung starten

1. Kontrolliere die angezeigten Zielpfade und die Auswahl unter **Aus Ordnern**.
2. Auf **Dateien konvertieren** klicken oder die Eingabetaste drücken. Bei einer einzelnen Datei heißt die Taste **Komprimieren** oder **Dekomprimieren**. Die App arbeitet die Liste von oben nach unten ab und schließt die optionale Prüfung vor der nächsten Konvertierung ab.
3. Weitere Dateien und Ordner lassen sich auch während der Verarbeitung hineinziehen. Doppelte Pfade werden innerhalb der Liste ignoriert. Fehler erscheinen in der betreffenden Zeile und halten die übrigen Dateien nicht auf.
4. **Abbrechen** hält die Warteschlange nach der laufenden Datei an. Bereits fertige Dateien bleiben erhalten und werden übersprungen. **Liste leeren** entfernt die Einträge und deren lokale Warteschlangendaten. Die konvertierten Dateien bleiben erhalten.

Die Prüfung ist anfangs eingeschaltet. Sie liest das Ergebnis erneut und vergleicht den entpackten Inhalt byteweise mit der Eingabe. Das prüft die Konvertierung. Schäden, die bereits in den Quelldaten vorliegen, lassen sich dadurch nicht zuverlässig erkennen. Bei einem Fehler vor dem Speichern versucht die App, die temporäre Datei zu entfernen. Das Original bleibt erhalten.

Beim Entpacken muss Platz für das vollständige Abbild vorhanden sein. Das WUX-Format speichert gleiche Sektoren nur einmal. Sind alle Sektoren verschieden, kann die WUX-Datei durch die zusätzliche Tabelle etwas größer als die WUD-Datei werden.

## Terminal

Das zweite Schema heißt **WudCompressCLI**. Im Projektordner lässt sich das Werkzeug so bauen und aufrufen:

```sh
xcodebuild -project WudCompress.xcodeproj -scheme WudCompressCLI \
  -configuration Release -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .build build

.build/Build/Products/Release/wudcompress "Abbild.wud"
.build/Build/Products/Release/wudcompress "Abbild.wux" -o "Kopie.wud"
```

Ohne `-o` ersetzt das Werkzeug die Endung im selben Ordner und bricht bei einem belegten Namen ab. `-noverify` oder `--no-verify` überspringt den abschließenden Vergleich. Mit **Ctrl+C** kann man abbrechen.

## Format und Tests

Die Swift-Implementierung orientiert sich am [WudCompress-Original von Exzap im Cemu-Projekt](https://github.com/cemu-project/WudCompress/tree/b0ab5f6b6a46a1972dbbd802b6d04d46de003aab/WudCompress). Das ursprüngliche Windows-Programm wird nicht benötigt.

- `Core/DiscImage.swift` liest den 32-Byte-Header mit den Ausrichtungsbytes der Originalstruktur. Ganzzahlen sind Little Endian. Die Indextabelle beginnt an Position 32.
- `Core/Converter.swift` schreibt Sektoren von 32 KiB. SHA-256 findet mögliche Duplikate, ein Bytevergleich bestätigt die Übereinstimmung. Den letzten Sektor füllt die App bei Bedarf mit Nullen auf. Beim Entpacken gilt die gespeicherte Originallänge.
- `Core/DiskFile.swift` nutzt 64-Bit-Dateipositionen und veröffentlicht das Ergebnis erst am Ende mit einer exklusiven Umbenennung. So bleibt auch eine zwischenzeitlich entstandene Zieldatei erhalten.
- Unterstützt werden Abbilder von 32 Byte bis 64 GiB mit höchstens 16.777.216 Tabelleneinträgen. Unbekannte WUX-Flags und ungültige Sektorverweise werden abgewiesen. Eine WUD-Datei wird als Rohdatenstrom verarbeitet.
- `Tests/ConverterTests.swift` prüft das Binärformat, Sektorgrenzen, abweichende Sektorgrößen, fehlerhafte Abbilder, Überschreibschutz, Abbruch und Datenänderungen während der Prüfung.

Die Tests in `Tests/QueueTests.swift` prüfen die rekursive Suche, überlappende Ordner, symbolische Links, den Suchabbruch, die Stapelverarbeitung, gemischte Formate, das Hinzufügen während der Verarbeitung, Namenskonflikte im Zielordner, das Fortfahren nach Fehlern und den Neustart nach Abbruch.

Die Kompatibilität wurde zusätzlich mit synthetischen Testdateien gegen die lokal kompilierte C++-Vorlage geprüft. Ein echtes Wii-U-Abbild wurde nicht verwendet.


## Archivbibliotheken und Tests

Die Oberfläche, die Titelerkennung und die Ablaufsteuerung sind in Swift 6 geschrieben. Für WUA bindet die App [ZArchive](https://github.com/Exzap/ZArchive/tree/965b66c8d67b6b7e30fd63b3b75aa91a99ff303b) und [Zstandard 1.5.7](https://github.com/facebook/zstd/tree/v1.5.7) über eine kleine C-Schnittstelle in `Native/ArchiveBridge.cpp` ein. Die mitgelieferten C- und C++-Quellen werden von Xcode für arm64 kompiliert. Zstandard wurde mit dem offiziellen Skript für die Ein-Datei-Bibliothek erzeugt. In ZArchive werden die Knoten des Schreibers beim Freigeben aufgeräumt und die Leselängen in 64 Bit verglichen. Der Leser prüft beim Öffnen außerdem die Tabellen und Verzeichniseinträge und unterstützt lange Dateinamen mit zweibytegroßem Längenfeld. Die Lizenzen stehen in `ThirdPartyNotices.txt` und im Ressourcenordner der App.

Die Tests in `Tests/WUATests.swift` decken die Trennung der Regionen, Versionsauswahl, fehlende Grundspiele, interne Pfade, SHA-256-Fußzeile, Schutz vor Überschreiben, Abbruch, Wiederherstellung, beschädigte Archive, ungültige Pfade und Stapelverarbeitung ab. Die vollständige Prüfung vergleicht alle gespeicherten Dateien mit den Quelldaten. Sie kann die Lauffähigkeit eines Spiels im Emulator nicht garantieren.
