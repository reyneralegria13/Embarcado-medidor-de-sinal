#include <Arduino.h>
#include <WiFi.h>
#include <ESP32Ping.h>
#include <Preferences.h>
#include <NimBLEDevice.h>
#include "heltec.h"
#include <math.h>

static const char* DEFAULT_WIFI_SSID = "YOUR_SSID";
static const char* DEFAULT_WIFI_PASS = "YOUR_PASSWORD";
static const char* DEFAULT_PING_HOST = "8.8.8.8";

const uint8_t PING_COUNT = 6;
const uint32_t PING_DELAY_MS = 150;
const uint32_t SAMPLE_INTERVAL_MS = 5000;

static const char* BLE_DEVICE_NAME = "Lora32-WiFi";
static const char* BLE_SERVICE_UUID = "8f2a1c10-8a9c-4b5d-a1b5-9b2a2bbf6f70";
static const char* BLE_METRICS_UUID = "8f2a1c11-8a9c-4b5d-a1b5-9b2a2bbf6f70";
static const char* BLE_CTRL_UUID = "8f2a1c12-8a9c-4b5d-a1b5-9b2a2bbf6f70";
static const char* BLE_SCAN_UUID = "8f2a1c13-8a9c-4b5d-a1b5-9b2a2bbf6f70";
static const char* BLE_STATUS_UUID = "8f2a1c14-8a9c-4b5d-a1b5-9b2a2bbf6f70";

static const char* PREF_NAMESPACE = "wifi";
static const char* PREF_SSID = "ssid";
static const char* PREF_PASS = "pass";
static const char* PREF_PING = "ping";

struct Metrics {
  bool valid;
  float latency_ms;
  float jitter_ms;
  float loss_pct;
  int rssi;
  int quality;
};

Preferences prefs;
String wifiSsid;
String wifiPass;
String pingHost = DEFAULT_PING_HOST;

NimBLECharacteristic* metricsChar = nullptr;
NimBLECharacteristic* scanChar = nullptr;
NimBLECharacteristic* statusChar = nullptr;

volatile bool bleConnected = false;
volatile bool scanRequested = false;

constexpr size_t CMD_BUFFER_LEN = 200;
char cmdBuffer[CMD_BUFFER_LEN];
volatile bool cmdReady = false;
portMUX_TYPE cmdMux = portMUX_INITIALIZER_UNLOCKED;

int qualityFromRssi(int rssi) {
  if (rssi <= -100) {
    return 0;
  }
  if (rssi >= -50) {
    return 100;
  }
  return 2 * (rssi + 100);
}

float mean(const float* values, size_t count) {
  if (count == 0) {
    return 0.0f;
  }
  float sum = 0.0f;
  for (size_t i = 0; i < count; ++i) {
    sum += values[i];
  }
  return sum / static_cast<float>(count);
}

float stddev(const float* values, size_t count) {
  if (count < 2) {
    return 0.0f;
  }
  float avg = mean(values, count);
  float sum = 0.0f;
  for (size_t i = 0; i < count; ++i) {
    float delta = values[i] - avg;
    sum += delta * delta;
  }
  return sqrtf(sum / static_cast<float>(count));
}

void drawConnecting(uint8_t dots) {
  Heltec.display->clear();
  String line = "Conectando";
  for (uint8_t i = 0; i < dots; ++i) {
    line += ".";
  }
  Heltec.display->drawString(0, 24, line);
  Heltec.display->display();
}

void drawNoWiFi() {
  Heltec.display->clear();
  Heltec.display->drawString(0, 24, "Sem WiFi");
  Heltec.display->display();
}

void sendStatus(const String& status) {
  if (!statusChar || !bleConnected) {
    return;
  }
  String line = status;
  if (!line.endsWith("\n")) {
    line += "\n";
  }
  statusChar->setValue(line.c_str());
  statusChar->notify();
}

void loadConfig() {
  prefs.begin(PREF_NAMESPACE, false);
  wifiSsid = prefs.getString(PREF_SSID, DEFAULT_WIFI_SSID);
  wifiPass = prefs.getString(PREF_PASS, DEFAULT_WIFI_PASS);
  pingHost = prefs.getString(PREF_PING, DEFAULT_PING_HOST);
  prefs.end();
}

void saveConfig() {
  prefs.begin(PREF_NAMESPACE, false);
  prefs.putString(PREF_SSID, wifiSsid);
  prefs.putString(PREF_PASS, wifiPass);
  prefs.putString(PREF_PING, pingHost);
  prefs.end();
}

void applyWiFiConfig() {
  if (wifiSsid.length() == 0) {
    return;
  }
  WiFi.mode(WIFI_STA);
  WiFi.setSleep(true);
  WiFi.disconnect(true);
  delay(50);
  WiFi.begin(wifiSsid.c_str(), wifiPass.c_str());
}

bool ensureWiFi() {
  static unsigned long lastAttempt = 0;
  static uint8_t dots = 0;

  if (wifiSsid.length() == 0) {
    return false;
  }

  if (WiFi.status() == WL_CONNECTED) {
    return true;
  }

  unsigned long now = millis();
  if (now - lastAttempt > 5000) {
    WiFi.mode(WIFI_STA);
    WiFi.setSleep(true);
    WiFi.begin(wifiSsid.c_str(), wifiPass.c_str());
    lastAttempt = now;
  }

  drawConnecting(dots);
  dots = (dots + 1) % 4;
  return false;
}

Metrics measureMetrics() {
  Metrics m = {};
  m.valid = false;

  if (WiFi.status() != WL_CONNECTED) {
    return m;
  }

  m.rssi = WiFi.RSSI();
  m.quality = qualityFromRssi(m.rssi);

  float samples[PING_COUNT];
  size_t okCount = 0;
  size_t lost = 0;

  for (uint8_t i = 0; i < PING_COUNT; ++i) {
    bool ok = Ping.ping(pingHost.c_str(), 1);
    if (ok) {
      samples[okCount++] = static_cast<float>(Ping.averageTime());
    } else {
      ++lost;
    }
    delay(PING_DELAY_MS);
  }

  if (okCount > 0) {
    m.latency_ms = mean(samples, okCount);
    m.jitter_ms = stddev(samples, okCount);
    m.valid = true;
  }

  m.loss_pct = (static_cast<float>(lost) * 100.0f) / static_cast<float>(PING_COUNT);
  return m;
}

void drawMetrics(const Metrics& m) {
  Heltec.display->clear();

  String ssid = WiFi.SSID();
  if (ssid.length() > 16) {
    ssid = ssid.substring(0, 16);
  }
  Heltec.display->drawString(0, 0, "SSID: " + ssid);

  char line1[24];
  snprintf(line1, sizeof(line1), "RSSI: %d dBm", m.rssi);
  Heltec.display->drawString(0, 16, line1);

  char line2[28];
  if (m.valid) {
    snprintf(line2, sizeof(line2), "Qual: %d%% Lat: %dms", m.quality, static_cast<int>(roundf(m.latency_ms)));
  } else {
    snprintf(line2, sizeof(line2), "Qual: %d%% Lat: --", m.quality);
  }
  Heltec.display->drawString(0, 32, line2);

  char line3[28];
  if (m.valid) {
    snprintf(line3, sizeof(line3), "Jitt: %dms Loss:%d%%", static_cast<int>(roundf(m.jitter_ms)), static_cast<int>(roundf(m.loss_pct)));
  } else {
    snprintf(line3, sizeof(line3), "Jitt: -- Loss:%d%%", static_cast<int>(roundf(m.loss_pct)));
  }
  Heltec.display->drawString(0, 48, line3);

  Heltec.display->display();
}

void notifyMetrics(const Metrics& m) {
  if (!metricsChar || !bleConnected) {
    return;
  }

  int latency = m.valid ? static_cast<int>(roundf(m.latency_ms)) : -1;
  int jitter = m.valid ? static_cast<int>(roundf(m.jitter_ms)) : -1;
  int loss = static_cast<int>(roundf(m.loss_pct));
  String ssid = WiFi.SSID();
  if (ssid.length() == 0) {
    ssid = "-";
  }

  char payload[160];
  snprintf(payload, sizeof(payload), "%lu,%d,%d,%d,%d,%d,%s\n",
           millis(), m.rssi, m.quality, latency, jitter, loss, ssid.c_str());
  metricsChar->setValue(payload);
  metricsChar->notify();
}

void sendScanLine(const String& line) {
  if (!scanChar || !bleConnected) {
    return;
  }
  String payload = line;
  if (!payload.endsWith("\n")) {
    payload += "\n";
  }
  scanChar->setValue(payload.c_str());
  scanChar->notify();
}

const char* encToString(wifi_auth_mode_t auth) {
  switch (auth) {
    case WIFI_AUTH_OPEN:
      return "OPEN";
    case WIFI_AUTH_WEP:
      return "WEP";
    case WIFI_AUTH_WPA_PSK:
      return "WPA";
    case WIFI_AUTH_WPA2_PSK:
      return "WPA2";
    case WIFI_AUTH_WPA_WPA2_PSK:
      return "WPA/WPA2";
    case WIFI_AUTH_WPA2_ENTERPRISE:
      return "WPA2-ENT";
    case WIFI_AUTH_WPA3_PSK:
      return "WPA3";
    case WIFI_AUTH_WPA2_WPA3_PSK:
      return "WPA2/WPA3";
    default:
      return "UNK";
  }
}

void handleScanRequest() {
  scanRequested = false;
  WiFi.mode(WIFI_STA);
  int count = WiFi.scanNetworks();
  if (count <= 0) {
    sendScanLine("SCAN_DONE|0");
    WiFi.scanDelete();
    return;
  }

  int limit = count > 15 ? 15 : count;
  for (int i = 0; i < limit; ++i) {
    String line = "SCAN|" + WiFi.SSID(i) + "|" + String(WiFi.RSSI(i)) + "|" +
                  String(WiFi.channel(i)) + "|" + encToString(WiFi.encryptionType(i));
    sendScanLine(line);
    delay(20);
  }
  sendScanLine("SCAN_DONE|" + String(limit));
  WiFi.scanDelete();
}

bool fetchCommand(String& out) {
  if (!cmdReady) {
    return false;
  }

  char local[CMD_BUFFER_LEN];
  portENTER_CRITICAL(&cmdMux);
  strncpy(local, cmdBuffer, CMD_BUFFER_LEN);
  local[CMD_BUFFER_LEN - 1] = '\0';
  cmdReady = false;
  portEXIT_CRITICAL(&cmdMux);

  out = String(local);
  out.trim();
  return out.length() > 0;
}

void handleCommand(const String& cmd) {
  if (cmd == "SCAN") {
    scanRequested = true;
    return;
  }

  if (cmd.startsWith("PING|")) {
    String host = cmd.substring(5);
    host.trim();
    if (host.length() > 0) {
      pingHost = host;
      saveConfig();
      sendStatus("PING_SET|" + pingHost);
    }
    return;
  }

  if (cmd.startsWith("WIFI|")) {
    int firstSep = cmd.indexOf('|');
    int secondSep = cmd.indexOf('|', firstSep + 1);
    if (secondSep < 0) {
      return;
    }
    String ssid = cmd.substring(firstSep + 1, secondSep);
    String pass = cmd.substring(secondSep + 1);
    ssid.trim();
    pass.trim();
    if (ssid.length() == 0) {
      return;
    }
    wifiSsid = ssid;
    wifiPass = pass;
    saveConfig();
    applyWiFiConfig();
    sendStatus("WIFI_SET|" + wifiSsid);
    return;
  }
}

class ServerCallbacks : public NimBLEServerCallbacks {
  void onConnect(NimBLEServer* pServer) override {
    bleConnected = true;
    sendStatus("BLE_CONNECTED");
  }

  void onDisconnect(NimBLEServer* pServer) override {
    bleConnected = false;
    pServer->startAdvertising();
  }
};

class ControlCallbacks : public NimBLECharacteristicCallbacks {
  void onWrite(NimBLECharacteristic* pCharacteristic) override {
    std::string value = pCharacteristic->getValue();
    if (value.empty()) {
      return;
    }
    size_t len = value.size();
    if (len >= CMD_BUFFER_LEN) {
      len = CMD_BUFFER_LEN - 1;
    }
    portENTER_CRITICAL(&cmdMux);
    memcpy(cmdBuffer, value.data(), len);
    cmdBuffer[len] = '\0';
    cmdReady = true;
    portEXIT_CRITICAL(&cmdMux);
  }
};

void setupBle() {
  NimBLEDevice::init(BLE_DEVICE_NAME);
  NimBLEDevice::setMTU(185);
  NimBLEDevice::setPower(ESP_PWR_LVL_P9);
  NimBLEServer* server = NimBLEDevice::createServer();
  server->setCallbacks(new ServerCallbacks());

  NimBLEService* service = server->createService(BLE_SERVICE_UUID);

  metricsChar = service->createCharacteristic(BLE_METRICS_UUID, NIMBLE_PROPERTY::NOTIFY);
  scanChar = service->createCharacteristic(BLE_SCAN_UUID, NIMBLE_PROPERTY::NOTIFY);
  statusChar = service->createCharacteristic(BLE_STATUS_UUID, NIMBLE_PROPERTY::READ | NIMBLE_PROPERTY::NOTIFY);
  NimBLECharacteristic* ctrlChar = service->createCharacteristic(BLE_CTRL_UUID, NIMBLE_PROPERTY::WRITE);
  ctrlChar->setCallbacks(new ControlCallbacks());

  statusChar->setValue("READY");
  service->start();

  NimBLEAdvertising* advertising = NimBLEDevice::getAdvertising();
  advertising->addServiceUUID(BLE_SERVICE_UUID);
  advertising->setScanResponse(true);
  advertising->start();
}

void setup() {
  Heltec.begin(true, false, true);
  Heltec.display->setFont(ArialMT_Plain_10);
  Serial.begin(115200);
  delay(200);

  Heltec.display->clear();
  Heltec.display->drawString(0, 24, "Inicializando");
  Heltec.display->display();

  loadConfig();
  setupBle();
  applyWiFiConfig();
}

void loop() {
  static unsigned long lastSample = 0;
  static bool wasConnected = false;

  String cmd;
  if (fetchCommand(cmd)) {
    handleCommand(cmd);
  }

  if (scanRequested) {
    handleScanRequest();
  }

  bool connected = ensureWiFi();
  if (!connected && wifiSsid.length() == 0) {
    drawNoWiFi();
  }

  if (connected && !wasConnected) {
    sendStatus("WIFI_CONNECTED|" + WiFi.SSID());
  }
  if (!connected && wasConnected) {
    sendStatus("WIFI_DISCONNECTED");
  }
  wasConnected = connected;

  unsigned long now = millis();
  if (connected && (now - lastSample >= SAMPLE_INTERVAL_MS)) {
    Metrics m = measureMetrics();
    drawMetrics(m);
    notifyMetrics(m);
    lastSample = now;
  }
}
