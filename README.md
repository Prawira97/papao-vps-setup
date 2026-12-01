# papao-vps-setup

Satu perintah untuk memasang **Hermes Telegram Gateway + FreeLLMAPI** di VPS
Ubuntu sebagai root — tanpa perlu SSH dari luar. VPS yang menarik (pull)
setup ini sendiri.

## Cara pakai

Jalankan di console VPS sebagai root. **Jangan pakai `curl | bash`** — stdin
harus bebas supaya prompt token/key bisa dibaca dari keyboard:

```bash
curl -fsSL -o /tmp/setup-vps.sh \
  https://raw.githubusercontent.com/Prawira97/papao-vps-setup/main/setup-vps.sh \
  && bash /tmp/setup-vps.sh
```

Script akan bertanya dua hal (diketik tanpa tampil di layar):

1. **Telegram bot token** — dari [@BotFather](https://t.me/BotFather)
2. **Gemini API key** — dari [Google AI Studio](https://aistudio.google.com/)

Keduanya disimpan `0600` di `/root/.hermes/.env`. Bila input kosong,
script berhenti dengan pesan jelas. Menjalankan ulang script aman
(idempotent): bagian yang sudah terinstal dilewati.

## Apa yang diinstal

| Bagian | Isi |
|---|---|
| Dasar | `apt update`, timezone `Asia/Makassar`, `ufw` (port 443 SSH + 22), `fail2ban`, swap 2 GB bila RAM < 2 GB |
| Runtime | Node.js 22 LTS, git, curl, python3 |
| Hermes Agent | Installer resmi [NousResearch/hermes-agent](https://github.com/NousResearch/hermes-agent), channel `stable`, model `gemini-3.5-flash-lite`, provider `gemini`, balasan Bahasa Indonesia (`display.language: id`) |
| FreeLLMAPI | Dari source [tashfeenahmed/freellmapi](https://github.com/tashfeenahmed/freellmapi) (`git clone` + `npm install` + `npm run dev`, tanpa Docker) — server `:3001`, dashboard `:5173` |
| Service | `hermes-gateway.service` + `freellmapi.service` (systemd, nyala saat boot, auto-restart) |
| Watchdog | Cron tiap 5 menit: restart service yang mati / FreeLLMAPI yang tidak merespons `/api/ping` |
| Verifikasi | Cek service `active`, `GET /api/ping`, dan bukti `Connected to Telegram` di log |

## Setelah selesai

1. Di Telegram, kirim `/start` ke bot kamu. Bila bot tidak membalas,
   jalankan `hermes gateway setup` dan ikuti panduannya.
2. FreeLLMAPI (opsional, multi-model): dari komputermu, buat terowongan
   `ssh -L 3001:localhost:3001 root@IP-VPS -p 443`, buka
   `http://localhost:3001`, tambah Gemini API key di halaman Keys, salin
   "unified API key", simpan sebagai `CUSTOM_API_KEY` di
   `/root/.hermes/.env`, lalu `systemctl restart hermes-gateway`.
   Untuk beralih ke rute FreeLLMAPI: ubah `model.provider` jadi `"custom"`
   dan `model.base_url` jadi `http://127.0.0.1:3001/v1` di
   `/root/.hermes/config.yaml`, lalu restart gateway.
3. Perintah berguna: `systemctl status hermes-gateway freellmapi`,
   `tail -f /root/.hermes/gateway.log`, `tail -f /var/log/freellmapi.log`.

## Keamanan

- Script ini **tidak berisi** token, key, atau password apa pun — semua
  rahasia diminta interaktif dan tidak pernah dicetak ke layar/log.
- FreeLLMAPI di-bind ke `127.0.0.1` saja (tidak terekspos ke internet).
