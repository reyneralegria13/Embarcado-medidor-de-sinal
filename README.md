# Medidor de Sinal WiFi (Heltec WiFi LoRa 32 V2)

Projeto com firmware PlatformIO + app Flutter. O embarcado mede RSSI, qualidade, latencia, jitter e perda usando ping, e envia as metricas via BLE para o app. O app coleta CSV e permite trocar a rede WiFi pelo BLE.

## Estrutura
- `src/` firmware (PlatformIO)
- `flutter_app/` app Flutter
- `platformio.ini` configuracao do projeto

## Firmware (PlatformIO)
Requisitos: PlatformIO CLI instalado.

Build:
```
C:/Users/reyne/AppData/Local/Microsoft/WindowsApps/python3.13.exe -m platformio run
```

Upload:
```
C:/Users/reyne/AppData/Local/Microsoft/WindowsApps/python3.13.exe -m platformio run -t upload
```

Config WiFi:
- Via app BLE (recomendado), ou
- Editar `DEFAULT_WIFI_SSID` e `DEFAULT_WIFI_PASS` em `src/main.cpp`.

## App (Flutter)
Requisitos: Flutter SDK e Android SDK.

Rodar:
```
cd flutter_app
flutter pub get
flutter run -d <ID_DO_DEVICE>
```

CSV:
- Use o botao "Salvar CSV" para exportar o arquivo.

## BLE Protocol
Service UUID: `8f2a1c10-8a9c-4b5d-a1b5-9b2a2bbf6f70`

Characteristics:
- Metrics (notify): `8f2a1c11-8a9c-4b5d-a1b5-9b2a2bbf6f70`
- Control (write): `8f2a1c12-8a9c-4b5d-a1b5-9b2a2bbf6f70`
- Scan (notify): `8f2a1c13-8a9c-4b5d-a1b5-9b2a2bbf6f70`
- Status (notify/read): `8f2a1c14-8a9c-4b5d-a1b5-9b2a2bbf6f70`

Payloads sao enviados como linhas terminadas em `\n`.

Metrics (CSV):
```
<device_ms>,<rssi>,<quality>,<latency_ms>,<jitter_ms>,<loss_pct>,<ssid>
```

Comandos (Control):
- `SCAN`
- `WIFI|<ssid>|<pass>`
- `PING|<host>`

## Release
Tag de release local recomendada:
```
git tag -a v0.1.0 -m "release: v0.1.0"
```

Para gerar APK release (requer assinatura no Android):
```
cd flutter_app
flutter build apk --release
```
