# Pocketdive – Tailnet Edition für das iPhone

[Optionales App-VPN für ChatGPT und Codex](AppVPN/README.md) · Separater, signierter macOS-Build. Der Schalter ist im Standardbuild ausgeblendet. Die Abnahme auf einem echten Mac steht aus.

Entwicklungsstand auf Basis von [Samraaj/Pocketdive](https://github.com/Samraaj/Pocketdive), Commit `8ed41e5`. Der native iPhone-Client zeigt den Hauptbildschirm des Mac. Auf Wunsch sendet er Sprache und Bilder der Rückkamera. Die Freigabe erfordert bei jeder Verbindung eine Bestätigung am Mac. **Der Praxistest mit Apple-Geräten steht aus.** Vorher nur mit unkritischen Inhalten testen.

## Installation

1. Verwende einen Apple-Silicon-Mac mit macOS 14 oder neuer, Xcode mit iOS-SDK, Go ab 1.26.12 und ein iPhone mit iOS 18 oder neuer. Installiere die [Tailscale-App für macOS](https://tailscale.com/download/mac) unter `/Applications/Tailscale.app` und die Tailscale-App auf dem iPhone. Verbinde beide mit demselben eigenen Tailnet. Auf dem Mac sollte `/Applications/Tailscale.app/Contents/MacOS/Tailscale status` das iPhone als online zeigen.
2. Erlaube im Tailnet für diesen Dienst nur die Verbindung vom ausgewählten iPhone zur Tailscale-IPv4 des Mac auf TCP 49721. Prüfe auch bestehende allgemeine Freigaben, da Tailscale-Regeln additiv wirken. Keine Router-Portfreigabe, kein Funnel und kein Serve. Eine Anmeldung bei Pocketdive ist unnötig.
3. Im entpackten Projektordner `bash setup-mac.sh` ausführen. Der Build lädt Go-Module und das signierte BlackHole-Paket zur Prüfung. Er installiert keinen Treiber. Nach erfolgreichem Selbsttest die erstellte **Pocketdive.app** in Programme übernehmen. Eine vorhandene Originalversion vorher sichern und beenden. Beide verwenden dieselbe Mac-App-Kennung. Gatekeeper eingeschaltet lassen.
4. Öffne `Pocketdive.xcodeproj` in Xcode. Im Ziel **Pocketdive → Signing & Capabilities** dein Apple-Team und eine eigene Bundle-ID wählen. Automatische Signierung aktivieren. iPhone als Ziel wählen, Entwicklermodus bei Bedarf aktivieren und mit ⌘R installieren. Bei einem kostenlosen Team kann erneutes Signieren nötig sein.
5. Am Mac Pocketdive starten und die Bildschirmaufnahme erlauben. Bei Bedarf neu starten. Für Sprache Skydive in ChatGPT öffnen, den BlackHole-Treiber nach Prüfung installieren und für die Mikrofonsteuerung die Bedienungshilfen erlauben. **Continue without voice** ermöglicht die erste Prüfung ohne Mikrofon. Andere Apps können das aktive Mac-Standardmikrofon mithören.

## Verbindung

1. Am Mac im Menü die Tailscale-IPv4 **des iPhone** eintragen, **Sharing** einschalten und **Pair iPhone app** wählen. Das Menü offen lassen.
2. Auf dem iPhone in Pocketdive über **+ → Scan QR code** den Code lesen. Mac-Namen und Tailscale-IP prüfen, **Save computer** wählen und den Mac antippen. Die normale iOS-Kamera öffnet keine Sitzung.
3. Nur die sechs Ziffern vom eigenen iPhone am Mac eingeben und **Connect my phone** wählen. Die Eingabe läuft nach einer Minute ab. Ein falscher Code erfordert einen neuen Start. Bei späteren Sitzungen ist kein erneuter Scan nötig, solange Schlüssel und Mac-IP unverändert sind.
4. Mikrofon und Kamera separat einschalten. Die Rückkamera sendet bis zu fünf Bilder pro Sekunde in fester Hochformat-Ausrichtung. Der Mac zeigt ein Vorschaufenster. Berührungen steuern ausschließlich die lokale Ansicht. Es gibt keinen Rückton vom Mac.
5. Zum Beenden **X** am iPhone oder **End session** am Mac wählen. Mikrofonstatus in Skydive und ursprünglichen Audioeingang prüfen. Mac-Sperre, Ruhezustand und App-Wechsel in den Hintergrund am iPhone beenden die Sitzung. Für unterwegs vorher koppeln und freigeben. Der Mac muss wach, entsperrt und physisch geschützt bleiben. Nach einer Trennung muss jemand am Mac erneut bestätigen.

## Sicherheitsgrenzen

- Das iPhone prüft vor dem Verbinden und danach jede Sekunde, ob eine passende VPN-Schnittstelle vorhanden und unverändert ist. Diese lokale Prüfung allein identifiziert keinen VPN-Anbieter.
- Der Mac prüft die lokale Tailscale-Statusausgabe, die IPv4-Adressen im Bereich 100.64.0.0/10, das ausgewählte iOS-Gerät und die aktive utun-Schnittstelle. Der TCP-Listener wird per IP_BOUND_IF an diese Schnittstelle gebunden. Andere Quelladressen werden vor TLS abgewiesen. Bei mehreren passenden Tunneln bleibt die Freigabe aus.
- Die Statusprüfung läuft alle zwei Sekunden mit zwei Sekunden Zeitlimit. Fehler, Gerätewechsel oder ein verschwundener Tunnel beenden den Helper samt Sitzungen. Bei ausbleibendem Datenverkehr greift zusätzlich ein Lesezeitlimit von acht Sekunden. Die Anzeige am iPhone kann bis zum eigenen Timeout stehen bleiben. Der Status des Tailscale-Kontrolldienstes kann verzögert sein.
- Die App nutzt eine TLS-1.3-WebSocket-Verbindung mit fest geprüftem Zertifikat, einem geheimen Schlüssel aus dem QR und lokaler Bestätigung. Sie erlaubt eine Sitzung. Die TN1-Einladung ist wiederverwendbar. Niemals teilen oder protokollieren. Bei Verlust Sharing beenden, das Gerät im Tailnet sperren und vor erneutem Koppeln den Mac-Schlüssel im Schlüsselbund unter `local.pocketdive.tailnet.host` (Account `identity`) widerrufen. **Forget** entfernt nur die lokale iPhone-Kopie.
- Kein öffentliches Pocketdive-Pairing, WebRTC, STUN oder TURN im aktiven App-Pfad. Tailscale nutzt seine Koordination und bei Bedarf verschlüsselte DERP-Relays. ChatGPT und Treiberdownloads brauchen eigene Internetverbindungen. Der originale Webquellcode ist als Referenz enthalten. Nicht deployen. Ältere Unterlagen zu Browser, R1 und Windows beziehen sich auf das Original.

## Abnahme auf echten Geräten

Für jeden Test Ergebnis und Systemversionen festhalten. Keine QR-Codes, Schlüssel oder Bildschirmdaten aufnehmen. Alle folgenden Fälle sind noch offen.

| Prüfung | Erwartung |
| --- | --- |
| WLAN, Tailscale aktiv | Vor Freigabe kein Bild. Nach Bestätigung Hauptbildschirm, Kamera ein/aus, Sprache und Stummschalten prüfen. |
| iPhone über Mobilfunk mit Tailscale | Bei ausgeschaltetem WLAN neu verbinden und alle drei Medien testen. Bei Netzwechsel darf kein anderer Transport aktiviert werden. |
| Tailscale am iPhone aus, gleiches WLAN | Keine Verbindung, auch über die LAN-Adresse des Mac. Bei laufender Sitzung keine neuen Bilder oder Audiodaten. |
| Tailscale am Mac aus | Sharing endet. Ein neuer Versuch bleibt gesperrt. |
| Zweites Tailnet-Gerät | Mit ausgeschaltetem Sharing zunächst die richtige iPhone-IP festlegen, dann Sharing aktivieren. Vom anderen Gerät ist kein TLS-Handshake auf Port 49721 möglich. Kein echtes QR-Geheimnis an das Testgerät weitergeben. |
| Falsche Ziffern, Abbruch, Timeout oder Sperre | Keine Freigabe beziehungsweise Sitzungsende, Kamera und Mikrofon aus. Audioeingang kontrollieren. |

## Entwicklung und Tests

Auf dem Mac im Ordner Host `go test -race ./...` und `go vet ./...` ausführen. Der Build über `bash setup-mac.sh` prüft die Mac-App zusätzlich mit simulierten Geräten. Der Simulator darf nur für synthetische Daten die Loopback-Ausnahme verwenden.

Unter Linux sind die Hardwarefunktionen im Testmodus deaktiviert.

```sh
(cd Host && go test -tags synthetic -race ./... && go vet -tags synthetic ./...)
python3 -m unittest discover -s scripts
```

Der Workflow in `.github/workflows/apple-build.yml` enthält die zusätzlichen Apple-Builds. Ein erfolgreicher Build ersetzt keinen Gerätetest.

## License

Pocketdive is free software under the [GNU General Public License, version 3 only](LICENSE) (`GPL-3.0-only`). It comes without warranty. If you distribute a build, include the license, retain notices and provide the corresponding source under the GPL.

The [host notices](ThirdParty.txt) and [web notices](Web/public/third-party.txt) cover third-party dependencies under their respective licenses. The optional [BlackHole driver](https://github.com/ExistentialAudio/BlackHole#license) is a separate download from its publisher. The app asks before installing it.

## Contributors

Built by [@akhchandan](https://github.com/akhchandan) and [@Samraaj](https://github.com/Samraaj).

Pocketdive is an independent beta. Skydive requires a supported Mac and ChatGPT account. No affiliation with OpenAI.
