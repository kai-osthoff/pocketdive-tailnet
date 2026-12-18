# Optionales App-VPN für macOS

Experimenteller Build für Apple Silicon ab macOS 14. Der normale Build bleibt unverändert. **Erst auf dem eigenen Mac mit unkritischen Daten prüfen.** Ein erfolgreicher WireGuard-Handshake bestätigt die Gegenstelle aus der ausgewählten Datei. Er beweist weder die Herkunft der Datei noch, dass alle App-Verbindungen im Tunnel landen.

## 1. Mac vorbereiten

Im Projektordner ausführen. Die erste Prüfung ändert keine Netzwerk- oder Signiereinstellungen. Eine gültig signierte App genügt. Auch eine ChatGPT.app mit der Bundle-ID com.openai.codex wird erkannt. Ohne gesetzte Profilpfade überspringt sie die Prüfung der Provisioning-Profile.

```bash
export GOTOOLCHAIN=auto
(cd AppVPN/Engine && go version)
bash AppVPN/check-mac.sh
bash AppVPN/verify-apple.sh
```

Bei einer älteren Go-Version ab Go 1.21 lädt Go bei Bedarf die im Modul angegebene Toolchain in seinen Cache. Die Einstellung gilt nur für diese Shell. Der letzte Befehl lädt Go-Abhängigkeiten, testet mit lokalen WireGuard-Testgeräten und baut beide Varianten der Mac-App, die Erweiterung und die iPhone-App ohne Provisionierung. Die temporären Build-Dateien werden nach dem Test entfernt. Er aktiviert kein VPN. Für den Build werden Xcode, Go ab 1.26.12 und Python 3 benötigt. Bei einem Fehler nur die Statuszeilen und bereinigte Fehlermeldungen teilen. Keine Konfigurationsdateien, Schlüssel, QR-Codes oder Profile posten.

## 2. Signierung für die Installation

Im [Apple Developer Portal](https://developer.apple.com/account/resources/identifiers/list) zwei explizite macOS-App-IDs im selben Team registrieren. Die Haupt-ID frei wählen, z. B. `de.example.pocketdive`. An die zweite ID `.appvpn` anhängen. Keine Platzhalter oder fremden IDs übernehmen.

| Ziel | Benötigte Rechte im Developer-ID-Profil |
| --- | --- |
| Menü-App | System Extension Install und Network Extensions mit App Proxy als System Extension |
| Erweiterung | Network Extensions mit App Proxy als System Extension |

Für beide IDs jeweils ein **Developer ID**-Provisioning-Profil herunterladen. Der Eintrag für Network Extensions muss `app-proxy-provider-systemextension` erlauben. Die lokale Developer-ID-Application-Identität braucht den dazugehörigen privaten Schlüssel im Schlüsselbund. Alle Pfade außerhalb des Repositorys halten.

### Profile mit Dateiauswahl prüfen und bauen

Im Projektordner zunächst die beiden Profile über die lokale Dateiauswahl prüfen. Zuerst das Profil der Menü-App und dann das der Erweiterung wählen. Das Skript sucht eine eindeutige Developer-ID-Identität, die in beiden Profilen enthalten ist. Es liest keinen privaten Schlüssel aus. Die Prüfung kann die Go-Toolchain herunterladen.

```bash
bash AppVPN/setup-signed.sh --check-only
```

Für den signierten Build den folgenden Befehl ausführen und die beiden Profile erneut wählen. Das Skript startet den lokalen Selbsttest. Es installiert weder die App noch die Erweiterung und aktiviert kein VPN.

```bash
bash AppVPN/setup-signed.sh
```

### Alternative mit expliziten Pfaden

Den eigenen Zertifikatsnamen lokal mit `security find-identity -v -p codesigning` ablesen.

```bash
export APPVPN_APP_PROFILE="$HOME/Profiles/Pocketdive.provisionprofile"
export APPVPN_EXTENSION_PROFILE="$HOME/Profiles/PocketdiveVPN.provisionprofile"
export POCKETDIVE_SIGNER='Developer ID Application: DEIN NAME (TEAMID)'
bash AppVPN/check-mac.sh
POCKETDIVE_APP_VPN=1 bash setup-mac.sh
```

Nur nach erfolgreichen Prüfungen fortfahren. Der Build übernimmt die Bundle-IDs aus den Profilen und signiert die Erweiterung vor der Menü-App. Lokaler Entwicklungsbuild ohne automatische Notarisierung. Gatekeeper und SIP aktiviert lassen. Andere Pocketdive-Kopien beenden. Die gebaute App nach Programme kopieren und starten. Die separate App-ID kann neue macOS-Berechtigungen erfordern.

## 3. VPN einschalten und ausschalten

1. Im [Nord Account ein manuelles WireGuard-Profil herunterladen](https://support.nordvpn.com/hc/en-us/articles/51499280685457-How-to-set-up-a-manual-NordVPN-connection-on-macOS-using-WireGuard). Das Land richtet sich nach dem Profil. Nur vertrauenswürdige Originaldateien verwenden. Die Datei enthält einen privaten Schlüssel. Kein Upload und kein paralleler Import in eine zweite VPN-App.
2. Unterstützt wird eine .conf bis 32 KiB mit einem Interface, einem Peer, Adressen mit Präfix, DNS-IP-Adressen, numerischer öffentlicher Endpoint-IP mit Port und Standardpräfix pro verwendeter Adressfamilie. Die Präfixe gelten ausschließlich im internen WireGuard-Netz. MTU und Keepalive sind auf 1280 und 25 Sekunden festgelegt. Keine Skripte oder Shell-Hooks. Ein Profil mit Hostnamen im Endpoint wird abgelehnt.
3. Tailscale eingeschaltet lassen. Für den Test einen eventuellen systemweiten NordVPN-Tunnel und einen Tailscale-Exit-Node ausschalten. Pocketdive ändert diese Einstellungen nicht selbst. Vor jedem Wechsel ChatGPT und Codex vollständig beenden, da bestehende Verbindungen nicht migriert werden. Eine aktive Skydive-Sprachsitzung vorher beenden.
4. Im Mac-Menü **Settings → NordVPN · ChatGPT & Codex** einschalten. Lokale .conf auswählen. Die Installation der Systemerweiterung und die Netzwerkkonfiguration in macOS bestätigen. Nur die eigene signierte Erweiterung zulassen. Je nach System ist ein Neustart nötig. Erst nach angezeigter Verbindung ChatGPT und Codex starten.
5. Zum Ausschalten beide Apps beenden, den Schalter deaktivieren und die Apps erneut starten. Die Erweiterung und die inaktive Konfiguration bleiben installiert. Bei erneuter Aktivierung die Datei wieder auswählen. Das Profil wird im Speicher über die Startoptionen an die Erweiterung übergeben. Der Code schreibt keine Schlüssel in die VPN-Einstellungen oder Protokolle.

## Grenzen und Testprotokoll

- Die Erweiterung prüft die Prozesssignatur und das umgebende, signierte Bundle der Mac-Apps ChatGPT oder Codex. Erwartete IDs sind `com.openai.chat` und `com.openai.codex` mit Apple-Team `2DC432GLL2`. Signierte eingebettete Helfer desselben Teams sind eingeschlossen. Eigenständiges Skydive, Terminal, separat installierte CLI und systemeigene Dienste sind nicht automatisch erfasst.
- Nur zugeordnete ausgehende TCP- und UDP-Verbindungen werden angenommen. Andere Verbindungen bleiben bei macOS. Ausnahmen für Loopback, lokale Netze und Tailscale erhalten die lokale Kommunikation. Bei einem weiteren VPN mit konkurrierenden Regeln ist das Zusammenspiel zu prüfen.
- Der Tunnel nutzt einen eigenen Netzwerkstack. Keine Änderungen an Standardrouten oder systemweitem DNS. Ein an den Stack übergebener Hostname wird über die DNS-Server im Tunnel aufgelöst. Anfragen, die macOS vor der Zuordnung über einen eigenen Systemprozess ausführt, können weiterhin den normalen DNS benutzen.
- Kein systemweiter Kill Switch. Der interne Stack versucht bei Fehlern keine direkte Ersatzverbindung. Während des Starts, nach Ausfall der Erweiterung oder bei fehlender Prozesszuordnung können Verbindungen regulär laufen. Die Statusanzeige ist keine kontinuierliche Prüfung der öffentlichen IP. Das Modul unterstützt keinen selbstständigen Wiederanlauf nach einem Neustart.

| Test auf dem Mac | Erwartung | Status |
| --- | --- | --- |
| Schalter aus | Browser und beide Apps nutzen die bisherige Internetverbindung. Pocketdive erreicht das iPhone. | Offen |
| Schalter ein, beide Apps neu starten | Neue Internetverbindungen beider Apps dem Proxy zuordnen. In macOS mit nettop Prozesse prüfen und über einen kontrollierten Testdienst oder Serverprotokolle den VPN-Ausgang je App bestätigen. Ein IP-Test im Browser allein genügt nicht. | Offen |
| Andere Programme | Safari, Terminal und sonstige Apps behalten den bisherigen Ausgang. Standardroute, DNS und lokale Freigaben bleiben unverändert. | Offen |
| Parallelbetrieb | Bildschirm und Rückkamera im Tailnet über WLAN und Mobilfunk testen. Skydive-Sprache, UDP/QUIC, IPv6 und DNS getrennt prüfen. | Offen |
| Falsches Profil und Tunnelverlust | Kein erfolgreicher Start ohne Handshake. Bei späterem Ausfall keine direkte Ersatzverbindung für bereits übernommene Datenströme. Kontrollieren, welche Prozesse macOS neu verbindet. | Offen |
| Ausschalten und Ruhezustand | Nach Aus und App-Neustart normaler Ausgang. Status nach Ruhezustand prüfen. Tailscale bleibt unabhängig. | Offen |

Linux-Prüfung mit synthetischen Testgeräten und ohne echte Zugangsdaten

```bash
(cd AppVPN/Engine && go test -race ./... && go vet ./...)
python3 -m unittest discover -s AppVPN
```
