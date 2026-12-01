# Helmet Mini Riset

Prototype Flutter untuk pemantauan pelanggaran helm dan backend FastAPI yang
menyimpan data ke MongoDB. Repository ini berisi:

- `helmet_flutter/`: aplikasi Android, inferensi model TFLite, dan halaman data
  pelanggaran.
- `helmet_backend/`: API FastAPI untuk menyimpan, membaca, menghapus, dan
  memulihkan data pelanggaran.

## Variasi interaksi

Halaman data pelanggaran menyediakan dua varian untuk eksperimen:

- **A · Dialog**: meminta konfirmasi sebelum menghapus data.
- **B · Undo**: menghapus data dari riwayat lalu menawarkan pemulihan melalui
  SnackBar selama lima detik.

Penghapusan bersifat soft delete sehingga data bukti dapat dipulihkan.

## Menjalankan aplikasi

Konfigurasikan backend sesuai `helmet_backend/README.md`, lalu jalankan Flutter
dari folder `helmet_flutter`:

```powershell
flutter pub get
flutter run --dart-define=API_KEY=ISI_KUNCI_LOKAL
```

URL production default adalah `https://helmet-backend.vercel.app`. Untuk
pengujian backend lokal, berikan `API_BASE_URL` melalui `--dart-define`.

Jangan commit `.env`, API key, URI MongoDB, atau kredensial lain ke repository.
File APK dan output build juga tidak disertakan; buat APK dengan perintah
Flutter sesuai kebutuhan pengujian.
