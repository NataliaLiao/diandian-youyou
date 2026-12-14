# Portable sync service for PocketBay

The repository root `main.py` is the ASGI service entrypoint. The macOS application remains a native installed app; it is not a web frontend.

- Run `python main.py` after installing root `requirements.txt`.
- Listen on `0.0.0.0:$PORT`, one process only. Do not use multiple Uvicorn workers or replicas against one database. A file lock refuses a second process rather than splitting socket ownership.
- SQLite lives at `$POCKETBAY_DATA_DIR/petduo.sqlite` (PocketBay: `/data/petduo.sqlite`). The whole directory, including WAL files, must be persistent. Never put it inside a version/source directory.
- The application owns initial schema creation (`CREATE TABLE IF NOT EXISTS`). No external migration command is required; `pocketbay.yaml` declares `release: none`.
- Preserve `/data` on updates. Device ownership and revoked credentials survive process restarts.
- Expose HTTP and WebSocket upgrades on the same host. TLS is terminated by the platform; clients use HTTPS/WSS.
- Health: `GET /health`; protocol: `/v2/rooms/<32-hex-room>/bind`, `/transfer`, `/socket`.
- No request access logs, room identifiers, tokens, transfer codes or paper-note contents are logged by the application. Configure platform proxy logs accordingly; the platform remains a trusted operator.
- Bearer device credentials and all original v1.1 takeover checks are preserved. This is not the legacy unauthenticated Node relay.
- `python Tests/test-pocketbay.py` tests the portable runtime including a real native-client contract check when `.build/checks/SyncIntegration` is available.
- The Cloudflare adapter remains in the repository as an alternative, not a second deployed application. Do not launch it alongside this entrypoint.
