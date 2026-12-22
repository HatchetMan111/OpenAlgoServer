# OpenAlgo-Proxmox · OpenAlgo Proxmox-Installer

Selbstgehostetes **OpenAlgo** – die quelloffene Trading-Plattform für Algo-,
Options- und diskretionären Handel – als **unprivilegierter LXC-Container** auf
Proxmox VE, installiert per **Einzeiler**.

Upstream: [`marketcalls/openalgo`](https://github.com/marketcalls/openalgo)
(AGPL-3.0, Python/Flask + React 19, 39 Broker-Plugins).

## Installation (Proxmox-Host, root)

```bash
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenAlgo-Proxmox/main/install/openalgo.sh)"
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
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenAlgo-Proxmox/main/install/openalgo.sh)" -- --non-interactive --id 150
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
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenAlgo-Proxmox/main/install/openalgo.sh)" -- --update

# Status (findet den CT über Hostname oder --id)
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenAlgo-Proxmox/main/install/openalgo.sh)" -- --status

# Deinstallation (stoppt und löscht den CT inkl. Daten)
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenAlgo-Proxmox/main/install/openalgo.sh)" -- --uninstall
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

- **Mock-Harness** (`harness/run.sh`): **284 Assertions grün** – Host-Seite
  (Argumente/Validierung, Storage-/Template-Auswahl inkl. Reserve-Regel und
  Architektur, `pct create`-Argumente, Fehlerketten, Update/Status/Uninstall)
  und das In-Container-Script läuft **echt** in einem Mock-Root (apt/uv/git/
  nginx/systemctl gemockt): `.env`-Secrets, Rechte (600/700), systemd-Unit,
  nginx-Routing `/ws`→8765 und `/`→5000, PORT/VERSION, Update erhält
  Secrets/Broker-Keys/DB/Strategien und aktualisiert URL/Port.
- **ShellCheck** (`-S warning`): Host- und In-Container-Script sauber.
- **Live-Test** (ProxSmartHome, veröffentlichter One-Liner): wird nach dem
  Deployment hier mit Datum, CT-ID, IP, Exit-Codes, Reboot- und Update-Test
  sowie Mobile-Check eingetragen.

## Dateien

```
install/openalgo.sh          # Host-Installer (Ziel des One-Liners)
deploy/openalgo.service      # systemd-Unit (Referenz, Installer schreibt sie)
deploy/nginx-openalgo.conf   # nginx-Reverse-Proxy (Referenz)
deploy/env.reference         # .env-Felder, die der Installer setzt
harness/run.sh               # Mock-Harness (284 Assertions)
harness/ui_check.py          # Playwright-Mobile-Check gegen die Live-UI
```
