# OpenAlgoServer · OpenAlgo Proxmox-Installer

Selbstgehostetes **OpenAlgo** – die quelloffene Trading-Plattform für Algo-,
Options- und diskretionären Handel – als **unprivilegierter LXC-Container** auf
Proxmox VE, installiert per **Einzeiler**.

Upstream: [`marketcalls/openalgo`](https://github.com/marketcalls/openalgo)
(AGPL-3.0, Python/Flask + React 19, 39 Broker-Plugins).

## Installation (Proxmox-Host, root)

```bash
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenAlgoServer/main/install/openalgo.sh)"
```

Das Script:

- wählt die **nächste freie CT-ID** (oder `--id N`), das passende **Storage**
  (Thin-Pool nur mit 25 %/min. 5 GB Reserve, sonst `dir`) und ein
  **Debian-13/12-Template für die Host-Architektur** (amd64/arm64),
- legt einen **unprivilegierten LXC** `openalgo` an (2 vCPU, 2048 MB RAM,
  2048 MB Swap, 12 GB Disk, `onboot=1`, `nesting=1,keyctl=1`) und startet ihn,
- installiert im CT die Basis-Pakete (`nginx`, `git`, `curl`, `openssl`,
  `libopenblas0`, `libgomp1`, `libgfortran5`) und **uv** (offizieller
  Astral-Installer nach `/usr/local/bin`),
- klont `marketcalls/openalgo` (Branch `main`, Shallow-Clone) nach
  `/opt/openalgo` – der **React-Build ist im Repo enthalten**, Node.js wird
  im Container nicht benötigt,
- legt mit **uv** eine **Python-3.12-Umgebung** unter `/opt/openalgo/.venv` an
  und installiert `requirements-nginx.txt` (Flask, Gunicorn, Eventlet,
  pandas/duckdb/plotly, MCP, LiteLLM/Agno u. a.),
- erzeugt `.env` aus `.sample.env` mit **frischen Zufalls-Secrets**
  (`APP_KEY`, `API_KEY_PEPPER`, `FERNET_SALT`, je 64 Hex-Zeichen), leeren
  Broker-Feldern und den Host-Werten für die aktuelle CT-IP/den Port
  (`HOST_SERVER`, `WEBSOCKET_URL`, `CORS_ALLOWED_ORIGINS`,
  `TRUST_PROXY_HEADERS=TRUE`),
- richtet **Gunicorn/Eventlet** (1 Worker, `127.0.0.1:5000`) inklusive
  **WebSocket-Proxy** (Subprozess, `127.0.0.1:8765`) über den
  Upstream-Launcher `install/openalgo-gunicorn.sh` ein,
- konfiguriert **nginx** als Reverse Proxy auf `0.0.0.0:<PORT>` (Default
  `8080`): `/ws` und `/ws/` → WebSocket-Proxy, `/socket.io/` und `/` →
  Gunicorn; Webhook-URL-Geheimnisse werden nicht mitgeloggt,
  `client_max_body_size 100m`,
- injiziert über nginx `sub_filter` ein kleines Mobile-Schutz-CSS
  (`/__openalgo_mobile.css`: `overflow-x: clip`, `overscroll-behavior-x: none`,
  Touch-Ziele ≥ 40 px unter 768 px) in `index.html`,
- legt den Systembenutzer `openalgo` an (Dienst läuft **nicht** als root),
  setzt Rechte (`keys/` 700, `.env` 600, DB-Dateien 600),
  `openalgo.service` (`Restart=always`, `After=network-online.target`) und
  `nginx.service`,
- verifiziert: beide Services `active`, `/auth/check-setup` = HTTP 200 im CT
  und vom Host, Startseite liefert das OpenAlgo-Frontend.

Am Ende gibt der Installer **URL, CT-ID, Ressourcen, Root-Passwort** und die
Update-/Status-/Deinstall-Befehle aus.

### Optionen

Alles hinter dem schließenden Anführungszeichen (mit `--` als Trenner):

```bash
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenAlgoServer/main/install/openalgo.sh)" -- --non-interactive --id 150
```

| Option | Wirkung | Default |
|---|---|---|
| `--id ID`, `--ctid ID` | Container-ID | nächste freie ID (`pvesh nextid`) |
| `--hostname NAME` | CT-Hostname | `openalgo` |
| `--port PORT` | Web-UI-Port (nginx) | `8080` (1024–65535, nicht 5000/8765) |
| `--cores N` | vCPUs | `2` |
| `--memory MB` | RAM | `2048` (min. 1024) |
| `--rootfs GB` | Disk | `12` (min. 8) |
| `--swap MB` | Swap | `2048` |
| `--storage NAME` | rootfs-Storage | automatisch (Thin-Pool mit Reserve, sonst `dir`) |
| `--ip CIDR` / `--gateway GW` | statische IP statt DHCP | DHCP auf `vmbr0` |
| `--bridge BR` | Netzwerk-Bridge | `vmbr0` |
| `--password PW` | Root-Passwort des CT | automatisch generiert und angezeigt |
| `--privileged` / `--unprivileged` | Container-Typ | unprivileged |
| `--non-interactive` | keine Rückfragen, Defaults/Env verwenden | – |
| `--update` | Git-Stand + Abhängigkeiten aktualisieren, `.env`/Daten behalten | – |
| `--status` | CT, Services, HTTP-Check, Version/Commit anzeigen | – |
| `--uninstall` | CT stoppen und löschen (`--yes` überspringt Rückfrage) | – |
| `--debug` | `bash -x`-Trace auf dem Host | – |

Umgebungsvariablen: `CTID CPU RAM DISK SWAP UNPRIV BRIDGE STATIC_IP GATEWAY
STORAGE CT_PASSWORD PORT UPSTREAM_BRANCH`.

> **Hinweis Storage-Reserve:** Reicht der freie Platz nicht für die automatische
> Auswahl (z. B. `local` fast voll und `local-lvm` unter 25 % Reserve), bricht
> der Installer **vor** `pct create` mit klarer Meldung ab. Dann bewusst
> `--storage NAME` setzen, kleineres `--rootfs` wählen oder Platz schaffen.

### Ressourcen

| Lastprofil | vCPU | RAM | Disk |
|---|---|---|---|
| Standard (Web-UI, Broker-API, wenige Strategien) | 2 | 2048 MB | 12 GB |
| Viele Python-Strategien / Agent / Historify-DuckDB | 4 | 4096 MB | 20 GB |

Die Upstream-Vorgabe ist **mindestens 2 GB RAM** (0,5 GB nur mit Swap). Die
Disk-Basis: Debian + nginx (~0,5 GB), Repo mit Frontend-Build (~0,2–0,5 GB),
Python 3.12 + venv (~1,5–2 GB), uv-Cache (~0,2–0,5 GB); Laufzeitdaten
(SQLite-DBs, DuckDB, Strategien) wachsen mit der Nutzung.

## Was passiert nach dem Paste?

1. **Abfragen** (interaktiv): CT-ID, CPU, RAM, Disk, unprivileged, Web-Port,
   optional statische IP/Gateway, Root-Passwort. Mit `--non-interactive`
   entfallen die Fragen.
2. **Storage-/Template-Wahl**: `pvesm status` (Thin-Pool nur mit Reserve) und
   `pveam` (arch-bewusst, Debian 13 vor 12).
3. **Container**: `pct create … --unprivileged 1 --features nesting=1,keyctl=1
   --onboot 1 --start 1`, danach Start-, IP- und DNS-Prüfung (3× `getent`).
4. **Installation im CT**: Basis-Pakete, Dienstbenutzer, uv, Git-Clone,
   Python-3.12-venv + `requirements-nginx.txt`, `.env` mit Secrets,
   systemd-Unit, nginx-Konfiguration, Rechte, Services starten.
5. **Verifikation**: `openalgo` + `nginx` aktiv, `/auth/check-setup` = 200 im
   CT und vom Host, Startseite enthält das OpenAlgo-Frontend.
6. **Zusammenfassung** mit `http://<CT-IP>:8080/`, Erster-Start-Link,
   Root-Passwort, Version/Commit und Folge-Befehlen.

## Erster Start

- Web-UI öffnen: `http://<CT-IP>:8080/` → beim ersten Start `/setup`
  (**Admin-Konto** anlegen), danach `/login`.
- **Broker konfigurieren**: In der UI unter *Select Broker → Configure* die
  Broker-Keys (API Key/Secret) und die Callback-URL eintragen; die URL folgt
  dem Muster `http://<CT-IP>:8080/<broker>/callback`. `VALID_BROKERS` in
  `.env` enthält alle 39 Upstream-Broker.
- **Analyzer Mode** (Papierhandel, ₹1 Crore Sandbox) und **Python-Strategie-
  Host / Flow / Agent / Options-Tools** sind ohne weitere Installation nutzbar.
- Plattform-/Broker-Doku: [docs.openalgo.in](https://docs.openalgo.in).
- Hinweis: OpenAlgo ist für **einen Trader pro Instanz** gedacht (kein
  Multi-User-Modell). Indische Broker-Tokens laufen täglich ~3 Uhr IST ab; die
  App erzwingt dann einen Neulogin (Krypto-Broker wie Delta Exchange werden
  automatisch erkannt).

## Update / Status / Deinstall

```bash
# Update über denselben veröffentlichten One-Liner (Git + venv-Deps, Daten bleiben)
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenAlgoServer/main/install/openalgo.sh)" -- --update

# Status (findet den CT über Hostname oder --id)
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenAlgoServer/main/install/openalgo.sh)" -- --status

# Deinstallation (stoppt und löscht den CT inkl. Daten)
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenAlgoServer/main/install/openalgo.sh)" -- --uninstall
```

Beim `--update` bleiben `.env` (Secrets, Broker-Konfiguration), `db/`,
`strategies/` und `keys/` erhalten; `HOST_SERVER`, `WEBSOCKET_URL` und
`CORS_ALLOWED_ORIGINS` werden auf die aktuelle CT-IP/den Port gesetzt (bei
DHCP-Wechsel praktisch). Ein gespeicherter Custom-Port wird automatisch
erkannt; `--port` überschreibt ihn. Ein existierender `openalgo`-CT wird beim
normalen Install-Aufruf automatisch aktualisiert statt doppelt angelegt.

## Technische Hinweise & Stolpersteine auf LXC

- **Nativ statt Docker:** OpenAlgo läuft direkt im LXC (Gunicorn/Eventlet +
  WebSocket-Subprozess). Kein Docker, kein Node.js im Container nötig.
- **Python 3.12:** Debian 12 bringt 3.11 mit; der Installer lässt **uv** eine
  eigene Python-3.12-Runtime unter `/opt/uv-python` holen und legt die venv
  damit an. Das passt zur Upstream-Docker-Basis (Python 3.12) und vermeidet
  Abhängigkeitsüberraschungen.
- **Ports:** nginx lauscht auf `0.0.0.0:<PORT>` (Default 8080); Gunicorn
  (`127.0.0.1:5000`) und WebSocket-Proxy (`127.0.0.1:8765`) sind nur im
  Loopback erreichbar. `--port 5000` bzw. `8765` sind deshalb reserviert.
- **WebSocket:** Browser verbinden sich über `ws://<CT-IP>:<PORT>/ws` (nginx
  leitet an 8765); Socket.IO läuft über `/socket.io/`. `TRUST_PROXY_HEADERS`
  ist gesetzt, weil nginx die Client-IP-Header liefert.
- **HTTP nur im LAN:** Der Installer liefert bewusst kein TLS/Domain-Setup
  (kein Let's Encrypt, keine Cloudflare-Pflicht). Für Internetzugriff einen
  Reverse Proxy mit HTTPS (z. B. Caddy/nginx + Zertifikat, ggf. Cloudflare
  Tunnel) davorschalten und `HOST_SERVER`/`WEBSOCKET_URL` auf `https`/`wss`
  umstellen; dann greifen auch die Secure-Cookies der App automatisch.
- **Telegram `/chart`:** Plotly/Kaleido braucht einen headless Browser
  (Chrome/Chromium). Der Installer installiert absichtlich keinen (Disk/Zeit);
  bei Bedarf im CT `apt-get install -y chromium` nachrüsten – alles andere der
  App funktioniert ohne.
- **Secrets/Backup:** `.env` enthält `APP_KEY`, `API_KEY_PEPPER`, `FERNET_SALT`
  und ggf. Broker-/SMTP-Zugangsdaten (Rechte 600, Owner `openalgo`). Vor
  Updates/Neuinstallation sichern: `.env`, `db/`, `strategies/`, `keys/`
  (z. B. `pct exec <ID> -- tar czf - -C /opt/openalgo .env db strategies keys > openalgo-backup.tgz`).
- **Reboot:** `onboot: 1`; nach `pct reboot <ID>` starten `openalgo.service`
  und `nginx.service` automatisch wieder.
- **Deinstallation** löscht den gesamten CT (`pct destroy --purge`) – vorher
  Backup ziehen.

## Tests

- **Mock-Harness** (`harness/run.sh`): **296 Assertions grün** – Host-Seite
  (Argumente/Validierung, Storage-/Template-Auswahl inkl. Reserve-Regel und
  Architektur, `pct create`-Argumente, Fehlerketten, Update/Status/Uninstall)
  und das In-Container-Script läuft **echt** in einem Mock-Root (apt/uv/git/
  nginx/systemctl gemockt): `.env`-Secrets, Rechte (600/700), systemd-Unit,
  nginx-Routing `/ws`→8765 und `/`→5000, PORT/VERSION, Update erhält
  Secrets/Broker-Keys/DB/Strategien und aktualisiert URL/Port.
- **ShellCheck** (`-S warning`): Host- und In-Container-Script sauber.
- **Playwright-Mobile-Check** (`harness/ui_check.py`): Setup-, Login- und
  Home-Seite bei 320/360/375/390/414/430 px – kein horizontales Scrollen,
  `html/body overflow-x: clip`, `overscroll-behavior-x: none`, Inputs ≥ 16 px,
  Touch-Ziele ≥ 40 px, keine JS-Fehler.

### Live-Test-Nachweis

**Real auf Proxmox VE 9.1.1 getestet (2026-12-22, ProxSmartHome 10.120.1.11):**

- Frischer Install über den veröffentlichten One-Liner (`install/openalgo.sh`,
  v1.0.1, Commit `21afdfa`, Raw-URL HTTP 200, SHA-256 identisch) → **Exit 0**
- Storage `local` (Thin-Pool `local-lvm` unter 25-%-Reserve, daher `local`
  mit 16,3 GB frei), Template `debian-13-standard_13.6-1_amd64.tar.zst`
- CT **113** `openalgo`, `10.120.1.95:8080`, 2 vCPU / 2048 MB RAM / 12 GB Disk,
  `unprivileged: 1`, `onboot: 1`, `features: nesting=1,keyctl=1`
- OpenAlgo **2.0.4.4** (Upstream-Commit `3256a8b`), Installation ~4,5 min
  (uv: 209 Pakete, ~1,3 GB Repo+venv, 2,4 GB Disk belegt, ~470 MB RAM idle)
- `systemctl is-active openalgo` = `active`, `nginx` = `active`; Ports:
  `nginx 0.0.0.0:8080`, `gunicorn 127.0.0.1:5000`, `websocket_proxy 127.0.0.1:8765`
- `GET /` = `200` (OpenAlgo-Frontend), `GET /auth/check-setup` = `200`
  (`needs_setup: true`), Socket.IO-Handshake über nginx = `200`
  (`upgrades: ["websocket"]`), `/__openalgo_mobile.css` = `200 text/css`
- Rechte: `.env` `600 openalgo:openalgo`, `keys/` `700 openalgo:openalgo`
- **Reboot-Test** (`pct reboot 113`): nach 6 s wieder `active` + HTTP 200,
  IP `10.120.1.95` unverändert, `.env`-SHA-256 unverändert, `onboot: 1`
- **Update-Test** (`--update` über denselben veröffentlichten One-Liner):
  **Exit 0**, `.env`-SHA-256 und `db/openalgo.db` unverändert (Secrets, DB
  erhalten), Commit unverändert, Services + HTTP 200 grün
- **UI-Mobile-Check**: 0 Probleme bei 320/360/375/390/414/430 px auf
  `/setup`, `/login` und `/` (Screenshots 320/390 px geprüft)
- Die Live-Instanz bleibt auf CT 113 laufen; der erste Admin-Account wird
  unter `http://10.120.1.95:8080/setup` angelegt.

Live-Fixes aus den Testläufen (bereits in v1.0.1):
1. `9e6b4a9` – `/usr/local/bin` im inneren `PATH` ergänzen (`pct exec` liefert
   eine minimale PATH ohne uv-Verzeichnis → „uv konnte nicht installiert werden“).
2. `c45d5f8` – Mobile-Schutz-CSS per nginx `sub_filter` injiziert
   (`overflow-x: clip`, `overscroll-behavior-x: none`, Touch-Ziele ≥ 40 px);
   Readiness-Wartezeit auf 240 s erhöht (Erststart ~100 s durch Font-Cache/DB-Init).
3. `9861c01` – überflüssiges `sub_filter_types text/html` entfernt
   (Default, beseitigt nginx-Warnung „duplicate MIME type“).
4. `21afdfa` – Verifikation pollt transient `000` während der Worker-Init-Phase
   mit 10-s-Timeouts statt einmaligem 5-s-Check (Update-Test war dadurch
   zunächst rot, danach grün).

## Dateien

```
install/openalgo.sh          # Host-Installer (Ziel des One-Liners)
deploy/openalgo.service      # systemd-Unit (Referenz, Installer schreibt sie)
deploy/nginx-openalgo.conf   # nginx-Reverse-Proxy (Referenz)
deploy/env.reference         # .env-Felder, die der Installer setzt
deploy/mobile.css            # Mobile-Schutz-CSS (nginx sub_filter)
harness/run.sh               # Mock-Harness (296 Assertions)
harness/ui_check.py          # Playwright-Mobile-Check gegen die Live-UI
```
