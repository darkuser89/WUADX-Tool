# WUADX Tool · WudCompress

WudCompress converts Wii U disc images between WUD and WUX. The native macOS app also creates and extracts WUA archives for Cemu.

**[Download WudCompress 1.11 for Apple Silicon](https://github.com/darkuser89/WUADX-Tool/releases/tag/v1.11)** · [Xcode project](macOS/WudCompress.xcodeproj) · [Anleitung auf Deutsch](macOS/README.md)

Requires macOS 14 or later on an Apple Silicon Mac. The app is ad hoc signed and has not been notarized by Apple. macOS may block the downloaded build. To build from source, open `macOS/WudCompress.xcodeproj` in Xcode 16 or later, select **WudCompress** and **My Mac**, then press **⌘R**. Use **⌘U** to run the tests.

## English

Use the globe menu to select **English**, **Deutsch**, **Română** or automatic language selection. The app remembers your choice.

- **WUD ↔ WUX** converts files in sequence. Drag in files or folders, filter by format, and optionally select a destination to preserve the folder structure.
- **Create WUA** groups an extracted game, update and DLC by title ID and region. Each source title needs its own `code`, `content` and `meta` folders.
- **Extract WUA** verifies the archive and restores separate folders with the game name, type and title ID.

**New in 1.11** · After successful verification, you can keep the originals, move them to the Trash or delete them permanently. This applies to all three modes. Permanent deletion bypasses the Trash and requires confirmation once per batch. The default is **Keep**.

## Deutsch

Im Menü mit der Weltkugel kannst du die Sprache wählen. Die App merkt sich deine Auswahl.

- **WUD ↔ WUX** verarbeitet Dateien und ganze Ordner nacheinander. Bei einem anderen Ziel bleibt die Ordnerstruktur erhalten.
- **WUA erstellen** ordnet entpackte Spiele, Updates und DLCs anhand von Titel-ID und Region zu.
- **WUA entpacken** prüft das Archiv und stellt separate Ordner mit Spielname, Typ und Titel-ID wieder her.

**Neu in 1.11** · Nach erfolgreicher Prüfung kannst du die Originale in allen drei Modi behalten, in den Papierkorb verschieben oder endgültig löschen. Das endgültige Löschen umgeht den Papierkorb und erfordert eine Bestätigung pro Durchlauf. Voreingestellt ist **Behalten**.

## Română

Alege limba din meniul cu pictograma globului. Aplicația îți reține alegerea.

- **WUD ↔ WUX** convertește fișierele pe rând. Poți adăuga dosare întregi, filtra după format și păstra structura dosarelor la destinație.
- **Creează WUA** asociază jocul extras, actualizarea și DLC-ul după ID-ul titlului și regiune. Fiecare titlu trebuie să conțină dosarele `code`, `content` și `meta`.
- **Extrage WUA** verifică arhiva și creează dosare separate cu numele jocului, tipul și ID-ul titlului.

**Noutăți în 1.11** · După verificarea cu succes, în toate cele trei moduri poți păstra originalele, le poți muta în coș sau le poți șterge definitiv. Ștergerea definitivă ocolește coșul și necesită o singură confirmare pentru fiecare lot. Opțiunea implicită este **Păstrează**.

## Project files

- [macOS](macOS) contains the Swift app, command-line tool, tests and [third-party notices](macOS/ThirdPartyNotices.txt). The standalone command-line tool uses German. System dialogs follow macOS settings.
- [WudCompress](WudCompress) and [WudCompress.sln](WudCompress.sln) contain the original Windows project. The WUD/WUX format implementation is based on [cemu-project/WudCompress](https://github.com/cemu-project/WudCompress).

All conversions run locally. The downloads contain no games, updates, DLC or keys.
