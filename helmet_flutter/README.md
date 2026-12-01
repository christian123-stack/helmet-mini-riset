# Helmet Monitor Android app

This Flutter client uses the custom `best.pt` helmet model, runs TFLite inference
on camera frames or a video selected from the phone gallery. It displays YOLO
bounding boxes and uploads only `no_helmet` evidence to the API. MongoDB
credentials stay on the backend, not in the Android app.

## 1. Export the model

From the workspace root, run:

```powershell
python export_helmet_tflite.py
```

The script exports `best.pt` to a 320x320 float32 TFLite model and writes
`helmet_flutter/assets/models/helmet.tflite`. The model classes must be
`helmet` (class 0) and `no_helmet` (class 1).

## 2. Set up the backend

From `helmet_backend`, create a virtual environment, install dependencies, and
set the environment variables in PowerShell. Do not commit the Atlas URI or API
key. See [the backend README](../helmet_backend/README.md) for exact commands.
Start the server with:

```powershell
python -m pip install -r requirements.txt
python -m uvicorn main:app --host 0.0.0.0 --port 8000
```

The phone must be able to reach the backend. For production, use HTTPS and a
proper user-authentication flow. The shared API key option in this starter is
for development only; a value passed with `--dart-define` can be extracted from
an APK.

## 3. Run on an Android device

Start the backend first and connect the phone with USB debugging enabled.
For local USB testing, open a second PowerShell window and run:

```powershell
adb reverse tcp:8000 tcp:8000
```

Then from this folder run:

```powershell
flutter pub get
flutter devices
flutter run --dart-define=API_BASE_URL=http://127.0.0.1:8000 --dart-define=API_KEY=YOUR-DEV-API-KEY
```

The debug Android build allows cleartext HTTP for this local USB setup only.
For a release APK, use an HTTPS API URL and a production authentication design.
The API key is compiled into the app and is extractable.

The app starts in camera mode. Use **Pilih Video** to select a gallery video;
frames are sampled during playback on the phone and bounding boxes are overlaid
on the preview. Video files are not uploaded. Use **Lihat Data** to open the
latest 100 records; selecting one loads its evidence image from the API.
The history page also contains an A/B selector for the deletion interaction:
Prototype A asks for confirmation before deleting, while Prototype B removes
the record immediately and offers a five-second **Undo** SnackBar. Both use the
same records and API; deletion is soft so Undo can restore the record and its
evidence.

The camera mode samples every fourth frame. Video mode samples approximately
once every 700 ms. Both run inference in a TFLite isolate using two threads and
wait eight seconds between evidence uploads while a no-helmet detection persists.
The production API URL defaults to `https://helmet-backend.vercel.app`. To build
a release APK with the current API key configured, run:

```powershell
flutter build apk --release --dart-define=API_KEY=YOUR-DEV-API-KEY
```

## Limitations

- The APK build and TFLite inference have been verified; gallery playback and
  live MongoDB behavior still need testing on the target phone and configured API.
- The `.pt` and OpenVINO models are not loaded by the app; the exported
  `assets/models/helmet.tflite` file is required.
- The default class mapping assumes class 0 is `helmet` and class 1 is
  `no_helmet`; `export_helmet_tflite.py` validates this before export.
- Do not deploy the development API key as production authentication.
