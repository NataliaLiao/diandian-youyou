"""PocketBay entrypoint. One process owns live sockets; SQLite in /data owns authorization."""
import os
import uvicorn
from server.pocketbay.app import app

if __name__ == "__main__":
    uvicorn.run(app, host="0.0.0.0", port=int(os.environ.get("PORT", "8000")), access_log=False)
