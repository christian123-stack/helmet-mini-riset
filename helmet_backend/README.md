# Helmet violation API

The API stores no-helmet evidence in MongoDB Atlas at
`traffic_violations.helmet_violations` by default. MongoDB credentials are read
only by this server from environment variables.

## Deploy to Railway

The backend can be deployed from this local folder with the Railway CLI; a Git
repository is not required. Install Node.js, then in PowerShell:

```powershell
npm install -g @railway/cli
cd D:\pola\helmet_backend
railway up
```

Sign in to Railway in the browser when prompted and create a project/service.
After the first deploy, add these variables in the Railway service's **Variables**
settings. Do not upload `.env` or paste secrets into chat:

- `MONGODB_URI`: the rotated Atlas connection string
- `MONGODB_DATABASE`: `traffic_violations`
- `MONGODB_COLLECTION`: `helmet_violations`
- `APP_API_KEY`: a new random API key

In the service's **Settings → Networking**, generate a public domain. Railway
provides HTTPS automatically. Set the healthcheck path to `/health`, redeploy if
needed, and verify `https://YOUR-RAILWAY-DOMAIN/health` returns
`{"status":"ok"}`. Add the Railway service's outbound IP to Atlas Network Access
if the cluster requires an IP allowlist; use Atlas's documented network option
if the service does not have a stable outbound IP.

Build the mobile APK using that exact Railway HTTPS domain and the same
`APP_API_KEY` value:

```powershell
cd D:\pola\helmet_flutter
flutter build apk --release --dart-define=API_BASE_URL=https://YOUR-RAILWAY-DOMAIN --dart-define=API_KEY=YOUR-APP-API-KEY
```

The API key is embedded in the APK and can be extracted, so this shared-key
approach is for a limited demo only. Use real user authentication before
distributing the app broadly.

## Run locally

In PowerShell, from this folder:

```powershell
python -m venv .venv
.\.venv\Scripts\Activate.ps1
python -m pip install -r requirements.txt
notepad .env
# Add the rotated MONGODB_URI, MONGODB_DATABASE, MONGODB_COLLECTION,
# and a new random APP_API_KEY, then save the file.
python -m uvicorn main:app --host 0.0.0.0 --port 8000
```

Keep the terminal running. The generated API key is for local development. Use
HTTPS and user authentication before exposing the API publicly. The development
key passed to a mobile app can be extracted from its APK.

For local USB testing, run `adb reverse tcp:8000 tcp:8000` and configure the
debug app with `http://127.0.0.1:8000`. The Flutter debug manifest allows
cleartext HTTP only for this local development setup. For production, deploy
behind HTTPS and configure the app with that public API URL.

`GET /health` checks that the API process is reachable. Helmet violation routes
require `X-API-Key`:

- `POST /api/helmet-violations` accepts multipart fields `location`,
  `confidence`, `captured_at`, and `evidence`.
- `GET /api/helmet-violations?limit=100` returns the latest records without
  embedding image data.
- `DELETE /api/helmet-violations/{id}` hides a record from the active history.
- `POST /api/helmet-violations/{id}/restore` restores a hidden record for the
  SnackBar Undo variant. Deletion is soft, so the record and evidence remain in
  MongoDB and can be restored.
- `GET /api/helmet-violations/{id}/evidence` returns a record's evidence image.
