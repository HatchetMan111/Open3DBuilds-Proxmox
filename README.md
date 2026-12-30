# 🧊 Open3DBuilds – Proxmox VE Installer

Ein-Klick-Installer (LXC, Community-Scripts-Stil) für **[open3dbuilds](https://github.com/open3dbuilds/open3dbuilds)** (MIT) – eine quelloffene, modell-agnostische **AI-CAD-Werkbank** im Browser: beschreibe ein Bauteil in Text (oder hänge ein Foto an), bekomme eine echte parametrische 3D-Konstruktion (Replicad/OpenCASCADE B-Rep + Manifold-3D WASM), teste sie in einer MuJoCo-WASM-Physiksandbox, prüfe sie gegen **28 echte FDM-Drucker** und exportiere **3MF, STL, STEP AP242, 1:1-Vorlagen, MP4** oder ein selbsttragendes Offline-`kit.zip`.

Die App ist **komplett zustandslos**: kein Login, keine Datenbank, kein serverseitiges Speichern. Der KI-Schlüssel (BYOK – 18 Anbieter oder lokales Ollama/LM Studio/vLLM) liegt nur im Browser (`localStorage`) und wird pro Anfrage weitergereicht. Alles, was keinen LLM braucht – Beispiele, Slider, Replicad-Code-Editor, Physik, Druckprüfung, Import/Export – funktioniert ohne Key.

Der Installer legt einen unprivilegierten Debian-13-LXC an, installiert Node.js 22 LTS + pnpm 10, klont das aktuelle Upstream-Release-Tag nach `/opt/open3dbuilds`, baut die App mit **lokalem WASM** (kein jsDelivr-CDN) und betreibt sie als systemd-Unit auf Port **8805**.

![Vorschaubild der Web-UI von open3dbuilds](docs/preview.png)

<details>
<summary>Mobile Ansicht (390 × 844)</summary>

![Mobile Ansicht von open3dbuilds](docs/preview-mobile.png)

</details>

> **Wichtig:** open3dbuilds hat **kein Login und keine Rechteverwaltung**. Betreibe die Instanz nur im LAN und stelle sie **nicht** ungeschützt ins Internet. Der Agent-Bridge-Endpoint (`/api/bridge/session`) ist standardmäßig auf localhost beschränkt (von LAN-IPs antwortet er mit HTTP 403) – der Installer prüft das bei jeder Installation.

## Installation (One-Liner)

Auf dem **Proxmox-VE-Host als root** (Proxmox-Shell oder `sudo -i`):

```bash
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/Open3DBuilds-Proxmox/main/install/open3dbuilds.sh)"
```

Mit Optionen (direkt hinter dem schließenden Anführungszeichen oder mit `--`):

```bash
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/Open3DBuilds-Proxmox/main/install/open3dbuilds.sh)" -- --non-interactive --id 150
```

**Was das Script tut:** Community-Check (kein offizielles Script) → wählt Storage (Thin-Pool mit Reserve → Thin-Pool mit min. 5 GB Rest → dir/lvm mit Platz, sonst Abbruch) und Template → legt einen unprivilegierten Debian-13-LXC (Fallback Debian 12, Hostname `open3dbuilds`, `nesting=1,keyctl=1`, `onboot=1`) an → installiert Node.js 22 LTS (NodeSource) + pnpm 10 → klont `open3dbuilds/open3dbuilds` am neuesten Release/Tag (Fallback `1.0.0`) nach `/opt/open3dbuilds` → patcht den Overlap-Worker, damit er dem `NEXT_PUBLIC_WASM_CDN=local`-Schalter folgt → `pnpm install --frozen-lockfile` + `pnpm build` (WASM lokal, `NEXT_TELEMETRY_DISABLED=1`) → legt den Dienstuser `open3dbuilds` an, schreibt die systemd-Unit `open3dbuilds.service` (Next.js `next start`, `-H 0.0.0.0`, Port 8805, Sandbox-Optionen) → Verifikation: `systemctl is-active`, `GET /` = 200, `/wasm/manifold.wasm` + `/wasm/replicad_single.wasm` = 200, Agent-Bridge von LAN-IP = 403.

### Ressourcen

| Lastprofil | vCPU | RAM | Disk | Hinweis |
|---|---|---|---|---|
| Standard (empfohlen) | 2 | 4096 MB | 8 GB | Build braucht ~1,7 GB RAM-Spitze (lokal gemessen), `node_modules` ~650 MB + `.next` ~420 MB; live belegt: 2,2 GB von 8 GB |
| Knapp | 2 | 2048–3072 MB | 6 GB | Build kann bei 2 GB RAM in Swap laufen (2 GB Swap default); danach Idle-RAM ~150–300 MB |
| Komfort | 4 | 4096 MB | 12–16 GB | Schnellerer Build (2–4 Min.), mehr Reserve (z. B. bei vielen Updates/Logs) |

Default: **2 vCPU, 4096 MB RAM, 2048 MB Swap, 8 GB Disk**, unprivileged, `onboot: 1`, DHCP auf `vmbr0`, Web-Port **8805**. Storage automatisch in drei Stufen: ① Thin-Pool (`lvmthin`/`zfspool`/`btrfs`) mit voller Reserve (25 % der Pool-Größe, min. 5 GB) → ② Thin-Pool, wenn nach der Disk noch mind. 5 GB frei sind (Warnung; vermeidet die Host-Root-Platte, wichtig auf > 90 % vollen Pools wie ProxSmartHome) → ③ `dir`/`lvm` mit genug Platz → sonst Abbruch vor `pct create`. Explizit `--storage NAME` überschreibt die Wahl (mit Reserve-Warnung).

### Optionen

| Option | Bedeutung | Default |
|---|---|---|
| `--id ID` | Container-ID | `pvesh get /cluster/nextid` (CT- und VM-IDs beachtet) |
| `--storage NAME` | Storage für rootfs | automatisch (Thin-Pool mit Reserve zuerst) |
| `--template-storage S` | Template-Storage | `local` |
| `--disk GB` | Root-Disk | `8` |
| `--cores N` | vCPUs | `2` |
| `--memory MB` | RAM | `4096` |
| `--swap MB` | Swap | `2048` |
| `--bridge BR` | Netzwerk-Bridge | `vmbr0` |
| `--ip CIDR` / `--gateway IP` | statische IP statt DHCP | `dhcp` |
| `--ct-password PW` / `--password PW` | Root-Passwort des CT | automatisch generiert (Summary) |
| `--privileged` | privilegierten CT statt unprivileged | unprivileged |
| `--version TAG` | Upstream-Release-Tag (z. B. `1.0.0`) | letztes GitHub-Release, sonst höchster Tag, Fallback `1.0.0` |
| `--update` | Upstream auf neuestes Tag aktualisieren (neu bauen), Konfiguration erhalten | – |
| `--status` | CT, Dienst, HTTP-Health, Version anzeigen | – |
| `--uninstall [--yes]` | Container inkl. App löschen (`--purge`) | – |
| `--force` | bestehenden eigenen CT löschen + neu installieren (braucht `--yes` bzw. Rückfrage) | – |
| `--non-interactive` | keine Rückfragen (Defaults / Env-Vars) | – |
| `--debug` | Bash-Trace (`set -x`) | – |

Umgebungsvariablen: `CTID CPU RAM MEMORY DISK SWAP STORAGE TEMPLATE_STORAGE BRIDGE UNPRIV STATIC_IP GATEWAY CT_PASSWORD APP_VERSION`.

## Update / Status / Deinstall

```bash
# Auf neuestes Upstream-Tag aktualisieren (Rebuild; .env bleibt erhalten, Browser-Daten bleiben ohnehin lokal)
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/Open3DBuilds-Proxmox/main/install/open3dbuilds.sh)" -- --update --id 150

# Status (CT-Zustand, systemd, HTTP, Version)
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/Open3DBuilds-Proxmox/main/install/open3dbuilds.sh)" -- --status --id 150

# Entfernen
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/Open3DBuilds-Proxmox/main/install/open3dbuilds.sh)" -- --uninstall --id 150 --yes
```

`--update` ist idempotent: Läuft bereits das Ziel-Tag mit vorhandenem Build, wird nur der Dienst sichergestellt (kein Neubau). Steht der CT, wird er vorher gestartet.

## Selbsthosting-Anpassungen (dokumentiert)

- **WASM lokal statt jsDelivr:** Beim Build wird `NEXT_PUBLIC_WASM_CDN=local` gesetzt. Damit lädt der CAD-Kernel (`public/wasm/manifold.wasm`, `public/wasm/replicad_single.wasm`) ausschließlich aus dem eigenen CT.
- **Overlap-Worker-Patch:** Upstream prüft in `src/workers/overlap.worker.ts` nur `localhost`, nicht den `NEXT_PUBLIC_WASM_CDN`-Schalter und lädt sonst zuerst von jsDelivr (mit Fallback `/wasm`). Der Installer patcht diese eine Zeile idempotent (perl), damit auch die Interferenzprüfung ausschließlich lokales WASM nutzt.
- **Keine Telemetrie/Analytics:** Umami ist nur aktiv, wenn `UMAMI_UPSTREAM_URL` + `UMAMI_WEBSITE_ID` gesetzt sind (Standard: aus). `NEXT_TELEMETRY_DISABLED=1` ist gesetzt. Schriften (Inter, JetBrains Mono) werden von `next/font` beim Build heruntergeladen und danach selbst gehostet.
- **Agent-Bridge:** `/api/bridge/session` bleibt auf localhost beschränkt (HTTP 403 von LAN-IP) – außer man setzt bewusst `OPEN3DBUILDS_ALLOW_PUBLIC_BRIDGE=1`.

### Optionale `.env`

Die App liest optional `/opt/open3dbuilds/.env` (Next.js lädt sie beim Start; nicht vom Installer angelegt). Beispiele:

```ini
# Agent-Bridge auch von LAN-IPs erlauben (nur in vertrauenswürdigem Netz!)
OPEN3DBUILDS_ALLOW_PUBLIC_BRIDGE=
# Optionales Analytics (standardmäßig aus)
UMAMI_UPSTREAM_URL=
UMAMI_WEBSITE_ID=
```

Nach Änderungen: `systemctl restart open3dbuilds` im CT (`pct enter <ID>`). `--update` erhält die Datei (Hash-Prüfung).

## Offline-Verhalten, PWA und HTTPS

- **Online-only mit lokalem Kern:** Der Server liefert nur die App; CAD-Kernel, Physik, Druckprüfung, Import/Export und der Offline-`kit.zip`-Export laufen vollständig im Browser. Ohne Netz zum Server lädt die App nicht (kein Service Worker/Offline-Cache im Upstream). Exportierte Kits (`<projekt>-kit.zip`, `index.html`) funktionieren dagegen komplett offline per `file://`.
- **PWA-Bausteine:** Upstream liefert ein Web-Manifest (`/manifest.webmanifest`, `display: standalone`) mit SVG-Icon und OG-PNG, aber **keine 192/512-PNG-Icons, kein Apple-Touch-Icon und keinen Service Worker** → im LAN-HTTP ohnehin kein Secure Context. „Zum Home-Bildschirm“ ist auf iOS/Android als Lesezeichen möglich, eine vollständige Installierbarkeit/Offline-Fähigkeit gibt es upstream nicht. Das ist eine Upstream-Eigenschaft, keine Installer-Einschränkung.
- **KI-Funktionen:** Die BYOK-Anfragen gehen vom Server des CT an den gewählten Anbieter (oder an ein erreichbares lokales Ollama/LM Studio/vLLM – Base-URL in der UI konfigurierbar). Dafür braucht der CT Internetzugang (oder Zugriff auf den lokalen LLM-Host); ohne Key und ohne Netz funktionieren alle Beispiele, Slider, Physik, Prüfungen und Exporte.
- **HTTPS:** Die App setzt keine Secure-Cookies und hat kein Login; `http://<CT-IP>:8805` ist voll nutzbar (auch `crypto.randomUUID` hat Fallback). Für Zugriff von außerhalb des LANs: Reverse Proxy mit HTTPS/TLS und vorgeschalteter Authentifizierung (z. B. Caddy/nginx + Basic Auth oder VPN/Tailscale), da die App selbst keine Benutzerverwaltung besitzt.

## Produktiv nutzen – Schritt für Schritt

1. **Vorbereiten:** Auf dem Proxmox-Host `pvesm status` prüfen (freier Platz/Reserve). Bei bestehenden CTs/VMs vorher Backup/Snapshot ziehen; der Installer legt einen neuen CT an und fasst keine fremden CTs an.
2. **Installieren:** One-Liner oben ausführen (oder mit `--id`, `--ip`, `--memory`). Am Ende erscheint die Summary mit URL, CT-ID, Version, Root-Passwort (falls generiert) und Update-/Status-/Entfernen-Kommandos.
3. **Erster Aufruf:** `http://<CT-IP>:8805/` im Browser öffnen. Kein Login. Beispielkarte anklicken oder Prompt eingeben.
4. **KI-Key setzen (optional):** Oben rechts **API Key** → Anbieter wählen (18 Presets inkl. OpenRouter, DeepSeek, OpenAI, Anthropic, Gemini, Ollama/LM Studio mit Base-URL) → Key + Modell → **Test & Save** (macht einen echten Mini-Call und zeigt Latenz). Der Key liegt nur in diesem Browser (`localStorage`) und wird pro Anfrage an den Anbieter weitergegeben.
5. **Netzwerk/Firewall:** Port 8805 nur im LAN erreichbar lassen. Kein Port-Forwarding ins Internet. Für Fernzugriff VPN (z. B. Tailscale/WireGuard) oder Reverse Proxy mit HTTPS + Auth nutzen. Falls du einen Host-Firewall/Proxmox-Firewall nutzt: TCP 8805 von deinem LAN freigeben.
6. **Konfigurieren (optional):** `.env` im CT unter `/opt/open3dbuilds/.env` (siehe oben), danach `systemctl restart open3dbuilds`. Global bleibt alles in den Browserprofilen (Projekte in IndexedDB, Backup als `.o3d.json`-Export pro Projekt).
7. **Backup & Restore-Test:** CT-Backup (vzdump/PBS) deckt den Server-Build ab – Nutzerprojekte liegen **im Browser** (IndexedDB/localStorage)! Exportiere wichtige Projekte regelmäßig als `.o3d.json` (Backup) bzw. `.zip`/STL/STEP. Browserprofil-Backup oder ein Test-Import einer `.o3d.json` in einem anderen Browser verifiziert die Wiederherstellung. `.env` (falls genutzt) mitsichern.
8. **Updates:** `--update` (siehe oben). Vorher Snapshot/Backup ziehen. Nach dem Update Seite neu laden (Browser-Cache leeren, falls alte Chunks geladen sind).
9. **Monitoring/Reboot:** `--status` prüfen; `pct reboot <ID>` testen (Dienst startet dank `onboot: 1` und systemd `Restart=always` wieder). Bei Problemen: `pct exec <ID> -- journalctl -u open3dbuilds -n 100 --no-pager`.
10. **Sicherheit:** Kein Login → nur LAN. Root-Passwort des CT nach dem ersten `pct enter` ändern (`passwd`), wenn es in der Summary sichtbar war. Agent-Bridge nicht öffentlich setzen. Keine fremden API-Keys im Browser geteilter Benutzerkonten.
11. **Deinstallation:** `--uninstall --id <ID> --yes` entfernt Container inkl. Build und App. Browserdaten (Projekte/Keys) bleiben im jeweiligen Browserprofil und müssen dort gelöscht werden (Site-Daten löschen).
12. **Rechtliches:** siehe nächster Abschnitt – Lizenzhinweise, Datenschutz, Haftung.

## Rechtliches

- **Lizenz:** Upstream `open3dbuilds/open3dbuilds` steht unter **MIT** (Copyright © open3dbuilds contributors). Dieser Installer und die Doku stehen ebenfalls unter MIT (siehe `LICENSE`). Der Upstream-Lizenztext wird mitgeklont (`/opt/open3dbuilds/LICENSE`).
- **Drittkomponenten (Auszug, Stand Upstream 1.0.0):** Next.js (MIT), React (MIT), Three.js / React Three Fiber / drei (MIT), Replicad (MIT), replicad-opencascadejs / OpenCASCADE (LGPL-2.1 mit Ausnahme, als WASM über npm eingebunden), Manifold-3D (Apache-2.0), MuJoCo (Apache-2.0), Zustand (MIT), Zod (MIT), Tailwind CSS (MIT), lucide-react (ISC), fflate (MIT), Vercel AI SDK (Apache-2.0). Schriften Inter und JetBrains Mono stehen unter SIL Open Font License 1.1 und werden beim Build selbst gehostet. Die vollständigen Lizenztexte liegen in den jeweiligen Paketen unter `/opt/open3dbuilds/node_modules`.
- **Datenschutz-Kurzfassung:** Der Server speichert keine Projekte, keine Konten, keine Adressen und keine API-Keys (alles Browser-`localStorage`/IndexedDB). Analytics ist standardmäßig aus (nur per `UMAMI_*` in `.env` aktivierbar). Beim Nutzen der KI-Funktionen werden Prompt/Geo-Daten und dein API-Key an den von dir gewählten Anbieter gesendet – es gilt dessen Datenschutzerklärung. Bei lokalem Ollama/LM Studio bleibt alles im eigenen Netz. Server-Logs (`journalctl`) können IP-Adressen enthalten; Aufbewahrung selbst regeln.
- **Betrieb/Haftung:** Die App liefert technische Schätzungen (Masse, Sicherheitsfaktor, Durchbiegung, Druckbarkeit) – keine geprüfte FEA und keine Konstruktionsfreigabe. Bauteile vor tragender Nutzung fachlich prüfen lassen. Betrieb ohne Login nur in vertrauenswürdigen Netzen; öffentlicher/gewerblicher Betrieb erfordert eigene Impressums-/DSGVO-/Sicherheitsmaßnahmen (keine Rechtsberatung).
- **Keine Markenrechte Dritter:** „Claude“ ist eine Marke von Anthropic; das Upstream-Projekt ist ausdrücklich nicht mit Anthropic verbunden. Der Installer verwendet nur den Projektnamen `open3dbuilds`.

## Bekannte Stolpersteine

| Thema | Verhalten | Umgang |
|---|---|---|
| Kein Login | Jeder im LAN kann die Instanz nutzen und eigene Keys im eigenen Browser setzen | Nur LAN / VPN / Reverse Proxy mit Auth |
| Browserdaten | Projekte + BYOK-Key liegen im Browserprofil, nicht auf dem Server | `.o3d.json`-Export als Backup; Browserprofil sichern |
| Build-Aufwand | `pnpm install` + `next build` brauchen ~2–4 Min. und ~1,7 GB RAM-Spitze | Default 4 GB RAM + 2 GB Swap; bei OOM `--memory 4096 --swap 2048` |
| jsDelivr | Ohne den Local-Patch/Env würde WASM vom CDN geladen | Installer setzt `NEXT_PUBLIC_WASM_CDN=local` + patcht den Overlap-Worker |
| Kein Service Worker | App ist offline nicht ladbar; PWA-Icons unvollständig | Upstream-Stand; Offline nur über exportiertes `kit.zip` |
| Update | `--update` baut neu; Browser lädt evtl. alte Chunks aus dem Cache | Nach Update Hard-Reload (Strg+F5) |
| KI ohne Key | Prompt-KI braucht BYOK-Key | Beispiele, Slider, Physik, Exporte funktionieren ohne Key |
| Fonts beim Build | `next/font` lädt Inter/JetBrains Mono beim Build von Google Fonts | CT braucht beim Install/Update einmal Internet; danach lokal |

## Tests / Live-Nachweis

**Live-Tests am 29./30.12.2026 auf ProxSmartHome (PVE 9.1.1, Kernel 6.17.2-2-pve, `root@10.120.1.11`)** – Installer-Commit `e8177b8`, Upstream `open3dbuilds/open3dbuilds` Tag `v1.0.0` (Commit `0019011f`):

| Prüfung | Ergebnis |
|---|---|
| Erst-Install (veröffentlichter One-Liner) | `-- --non-interactive --id 123 --disk 8 --storage local-lvm` → **Exit 0** (Start 29.12. 22:21:44, CT 123, App-Build 1,1 GB in `/opt/open3dbuilds`) |
| Ressourcen-CT (real) | `hostname: open3dbuilds`, `unprivileged: 1`, `onboot: 1`, `features: nesting=1,keyctl=1`, 2 vCPU, 4096 MB RAM, 2048 MB Swap, `rootfs: local-lvm:vm-123-disk-0,size=8G` (2,2 GB belegt, 5,2 GB frei) |
| Laufzeit | Node **v22.24.0**, pnpm **10.33.2**, Version-Datei `OPEN3DBUILDS_VERSION=1.0.0` |
| Dienst | `systemctl is-active open3dbuilds` = `active`, `User=open3dbuilds`, `FragmentPath=/etc/systemd/system/open3dbuilds.service` |
| HTTP-Verifikation | `GET http://10.120.1.61:8805/` = **200**, `/wasm/manifold.wasm` = 200, `/wasm/replicad_single.wasm` = 200, `POST /api/bridge/session` von LAN-IP = **403** (nur localhost) |
| **Default-Install** (nur `--id 125`, sonst keine Flags) | **Exit 0**: Storage automatisch **`local-lvm`** über Stufe 2 („Thin-Pool-Reserve von 25 % ist nicht mehr verfügbar – nach 8 GB bleiben 5,8 GB frei (mind. 5 GB). Host-Root-Storage (dir) wird vermieden.“; Pool hatte 13,8 GB frei), CT 125 @ 10.120.1.95, 2 vCPU / 4096 MB / 8 GB, Health 200, WASM 200, Bridge 403; `pct reboot 125` nach 1×2 s wieder grün; `--update` (gleiche Version) Exit 0; `--status --id 125` Exit 0 |
| Wiederholter Default-Aufruf ohne `--id` | findet den bestehenden CT 123 per Hostname → **Update-Flow** (idempotent), Exit 0, „Bereits auf Version 1.0.0 – kein Neubau nötig“ |
| **`--uninstall --yes`** (live, CT 125) | **Exit 0**, „Container 125 (open3dbuilds) entfernt.“, `pct status 125` danach nicht mehr vorhanden; CT 123 unberührt (HTTP 200). Dabei gefunden: **PVE 9 kennt bei `pct stop` kein `--timeout`** (Exit 255 „Unknown option: timeout“) → Fix `e8177b8` (`pct stop` + Warteschleife) |
| **`--force --yes`** (live, CT 125) | **Exit 0**: „Alter Container 125 entfernt – Neuinstallation folgt.“, Neu-Install inkl. Build (neue DHCP-IP 10.120.1.210), Storage Stufe 2, Health/WASM/Bridge grün; anschließend per `--uninstall --id 125 --yes` entfernt (Exit 0). Test-CT 125 damit abgeräumt; **Live-Instanz bleibt CT 123** |
| Reboot-Test | `pct reboot 123` → nach 2×2 s wieder `service=active`, HTTP 200, IP unverändert 10.120.1.61/24; nach dem Update erneut grün |
| Update (gleiche Version) | `-- --update --id 123` → Exit 0, „Bereits auf Version 1.0.0 – kein Neubau nötig“, Dienst neu gestartet, HTTP 200 |
| Update mit Neubau | `.next/BUILD_ID` entfernt + `.env`-Marker angelegt → erster Lauf **fand Bug**: `git fetch` als root scheiterte an `safe.directory` (Exit 128, `detected dubious ownership`, da `/opt/open3dbuilds` dem Dienstuser gehört) → Fix `a6864d6` gepusht → zweiter Lauf über den veröffentlichten One-Liner: **Exit 0**, „Update-Build fertig“, **`.env`-Hash vorher = nachher** (`b554737d…`), `BUILD_ID` wieder da, Service active, HTTP 200 |
| Status | `-- --status` (ohne `--id`) findet CT 123 per Hostname automatisch → `running`, `active`, `HTTP 200`, `Version 1.0.0`, Exit 0 |
| UI-Check (Playwright/Chromium, Live-Instanz) | **45 grün, 0 Probleme, 40 Upstream-Hinweise** (auf CT 123 und CT 125): Landing + Workbench über Desktop 768/1024/1280/1440/1920 px und Mobile 320/360/375/390/414/430 px ohne horizontales Scrollen/Überläufer; Beispiel „Adjustable Phone Stand“ lädt im Headless-Browser (3D-Canvas gerendert, WASM lokal geladen, **keine jsDelivr-Requests**); keine 404/JS-Fehler |
| PWA-Basis | `/manifest.webmanifest` = 200 (`display: standalone`, `name`, `short_name`), `/icon.svg` = 200; **Upstream-Hinweise:** keine 192/512-Icons, kein Apple-Touch-Icon, kein Service Worker (online-only), `<textarea>` 14,5 px (iOS-Auto-Zoom möglich), `overflow-x: visible`/`overscroll-behavior-x: auto`, COOP/COEP-Header werden über LAN-HTTP ignoriert (App nutzt kein SharedArrayBuffer – funktional harmlos) |
| Vorschaubilder | `docs/preview.png` (1440×900, Workbench mit Telefonständer, Live-Instanz), `docs/preview-mobile.png` (390×844, Landing) |
| Mock-Harness | `bash harness/run.sh` → **227 Assertions grün, 0 fehlgeschlagen (43 Cases)** inkl. interaktivem Enter-Durchlauf, striktem `pct stop`-Mock (lehnt `--timeout` wie PVE 9 ab) und Storage-Stufen; `bash -n` + `shellcheck -S warning` sauber |

Hinweis zum Test-Lauf: ProxSmartHome war während der Tests knapp (Thin-Pool ~12–14 GB frei bei 157,5 GiB Poolgröße, `local`-dir ~8,3–10,1 GB). Die Default-Disk von **8 GB** passt real problemlos (belegt 2,2 GB); die Storage-Wahl greift auf Stufe 2 (Thin-Pool mit mind. 5 GB Rest, mit Warnung) statt die Host-Root-Platte zu füllen. Am 30.12. lief der Host unter hoher Fremdlast (Load ~20–40), daher dauerten `pnpm install`/`next build` beim `--force`-Test ~8 Min. statt ~2 Min. – funktional grün. Nach allen Tests: CT 125 entfernt, **Live-Instanz CT 123 @ http://10.120.1.61:8805/** läuft.

## Lizenz

MIT – siehe [LICENSE](LICENSE). Upstream: [open3dbuilds/open3dbuilds](https://github.com/open3dbuilds/open3dbuilds) (MIT).
