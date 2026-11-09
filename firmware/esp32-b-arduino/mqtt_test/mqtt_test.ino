#include <Arduino.h>
#include <WebSocketsClient.h>
#include <WiFi.h>
#include <esp_arduino_version.h>
#include <time.h>

#include "../esp32_b/broker_root_ca.h"
#include "secrets.h"

#if ESP_ARDUINO_VERSION < ESP_ARDUINO_VERSION_VAL(3, 0, 4)
#error "Gunakan Arduino-ESP32 core 3.0.4 atau lebih baru."
#endif

#if WEBSOCKETS_VERSION_MAJOR < 2
#error "Gunakan library WebSockets versi 2 atau lebih baru."
#endif

namespace {

constexpr char kBrokerHost[] = "mqtt-smartbin.ramadhanjp.my.id";
constexpr char kBrokerPath[] = "/mqtt";
constexpr char kDeviceId[] = "esp2";
constexpr char kTopic[] = "smartbin/esp2/telemetry/status";
constexpr char kClientId[] = "smartbin-esp2-test";
constexpr uint16_t kBrokerPort = 443;
constexpr uint32_t kPublishIntervalMs = 10000;
constexpr uint32_t kClockRetryIntervalMs = 30000;
constexpr char kTestState[] = "IDLE";
constexpr uint8_t kOrganicFillPct = 39;
constexpr uint8_t kInorganicFillPct = 65;
constexpr uint8_t kResiduFillPct = 12;
constexpr uint16_t kOrganicDistanceCm = 48;
constexpr uint16_t kInorganicDistanceCm = 28;
constexpr uint16_t kResiduDistanceCm = 52;

WebSocketsClient webSocket;
bool clockReady = false;
bool websocketReady = false;
bool mqttReady = false;
uint32_t lastClockAttemptMs = 0;
uint32_t lastPublishMs = 0;
uint32_t sequence = 0;

bool appendByte(uint8_t *buffer, size_t capacity, size_t &length, uint8_t value)
{
    if (length >= capacity) {
        return false;
    }
    buffer[length++] = value;
    return true;
}

bool appendBytes(
    uint8_t *buffer,
    size_t capacity,
    size_t &length,
    const uint8_t *data,
    size_t dataLength)
{
    if (length > capacity || dataLength > capacity - length) {
        return false;
    }
    memcpy(buffer + length, data, dataLength);
    length += dataLength;
    return true;
}

bool appendMqttString(
    uint8_t *buffer,
    size_t capacity,
    size_t &length,
    const char *value)
{
    const size_t valueLength = strlen(value);
    if (valueLength > UINT16_MAX || capacity - length < valueLength + 2) {
        return false;
    }
    buffer[length++] = static_cast<uint8_t>(valueLength >> 8);
    buffer[length++] = static_cast<uint8_t>(valueLength);
    memcpy(buffer + length, value, valueLength);
    length += valueLength;
    return true;
}

size_t encodeRemainingLength(uint8_t output[4], size_t remainingLength)
{
    size_t count = 0;
    do {
        uint8_t digit = static_cast<uint8_t>(remainingLength % 128);
        remainingLength /= 128;
        if (remainingLength > 0) {
            digit |= 0x80;
        }
        output[count++] = digit;
    } while (remainingLength > 0 && count < 4);
    return remainingLength == 0 ? count : 0;
}

bool sendMqttPacket(uint8_t header, const uint8_t *body, size_t bodyLength)
{
    uint8_t packet[512];
    uint8_t encodedLength[4];
    const size_t encodedLengthSize =
        encodeRemainingLength(encodedLength, bodyLength);
    if (encodedLengthSize == 0) {
        return false;
    }

    size_t packetLength = 0;
    if (!appendByte(packet, sizeof(packet), packetLength, header) ||
        !appendBytes(
            packet, sizeof(packet), packetLength,
            encodedLength, encodedLengthSize) ||
        !appendBytes(
            packet, sizeof(packet), packetLength, body, bodyLength)) {
        return false;
    }
    return webSocket.sendBIN(packet, packetLength);
}

bool sendMqttConnect()
{
    uint8_t body[256];
    size_t bodyLength = 0;
    constexpr uint8_t kConnectFlags = 0x80 | 0x40 | 0x02;

    if (!appendMqttString(body, sizeof(body), bodyLength, "MQTT") ||
        !appendByte(body, sizeof(body), bodyLength, 4) ||
        !appendByte(body, sizeof(body), bodyLength, kConnectFlags) ||
        !appendByte(body, sizeof(body), bodyLength, 0) ||
        !appendByte(body, sizeof(body), bodyLength, 30) ||
        !appendMqttString(body, sizeof(body), bodyLength, kClientId) ||
        !appendMqttString(
            body, sizeof(body), bodyLength, SMARTBIN_MQTT_USERNAME) ||
        !appendMqttString(
            body, sizeof(body), bodyLength, SMARTBIN_MQTT_PASSWORD)) {
        return false;
    }
    mqttReady = false;
    return sendMqttPacket(0x10, body, bodyLength);
}

bool publishTestMessage()
{
    if (!mqttReady) {
        return false;
    }

    char timestamp[25];
    const time_t now = time(nullptr);
    struct tm utcTime;
    if (now < 1700000000 || gmtime_r(&now, &utcTime) == nullptr ||
        strftime(timestamp, sizeof(timestamp), "%Y-%m-%dT%H:%M:%SZ", &utcTime) == 0) {
        Serial.println("[MQTT] Waktu belum siap; pesan belum dikirim.");
        return false;
    }

    char payload[384];
    const int payloadLength = snprintf(
        payload,
        sizeof(payload),
        "{\"schema_version\":1,\"device_id\":\"%s\",\"timestamp\":\"%s\","
        "\"state\":\"%s\",\"compartments\":{\"organik_fill_pct\":%u,"
        "\"anorganik_fill_pct\":%u,\"residu_fill_pct\":%u},"
        "\"sekat_cm\":{\"organik\":%u,\"anorganik\":%u,\"residu\":%u},"
        "\"ai_online\":false,\"uptime_s\":%lu,\"test_mode\":true}",
        kDeviceId,
        timestamp,
        kTestState,
        static_cast<unsigned>(kOrganicFillPct),
        static_cast<unsigned>(kInorganicFillPct),
        static_cast<unsigned>(kResiduFillPct),
        static_cast<unsigned>(kOrganicDistanceCm),
        static_cast<unsigned>(kInorganicDistanceCm),
        static_cast<unsigned>(kResiduDistanceCm),
        static_cast<unsigned long>(millis() / 1000));
    if (payloadLength <= 0 ||
        static_cast<size_t>(payloadLength) >= sizeof(payload)) {
        Serial.println("[MQTT] Gagal menyusun payload test.");
        return false;
    }

    uint8_t body[256];
    size_t bodyLength = 0;
    if (!appendMqttString(body, sizeof(body), bodyLength, kTopic) ||
        !appendBytes(
            body, sizeof(body), bodyLength,
            reinterpret_cast<const uint8_t *>(payload),
            static_cast<size_t>(payloadLength)) ||
        !sendMqttPacket(0x30, body, bodyLength)) {
        Serial.println("[MQTT] Gagal mengirim pesan test.");
        return false;
    }

    ++sequence;
    lastPublishMs = millis();
    Serial.printf("[MQTT] Status simulasi #%lu terkirim ke %s\n",
                  static_cast<unsigned long>(sequence), kTopic);
    return true;
}

void webSocketEvent(WStype_t type, uint8_t *payload, size_t length)
{
    switch (type) {
    case WStype_CONNECTED:
        websocketReady = true;
        mqttReady = false;
        Serial.println("[WSS] TLS tersambung; mengirim MQTT CONNECT.");
        if (!sendMqttConnect()) {
            Serial.println("[MQTT] Gagal mengirim CONNECT.");
            webSocket.disconnect();
        }
        break;
    case WStype_DISCONNECTED:
        websocketReady = false;
        mqttReady = false;
        Serial.println("[WSS] Terputus; mencoba menyambung ulang.");
        break;
    case WStype_BIN:
        if (length >= 4 && (payload[0] >> 4) == 2) {
            if (payload[3] == 0) {
                mqttReady = true;
                lastPublishMs = millis() - kPublishIntervalMs;
                Serial.println("[MQTT] Backend/broker menerima koneksi.");
                publishTestMessage();
            } else {
                Serial.printf("[MQTT] CONNECT ditolak, kode %u.\n", payload[3]);
                webSocket.disconnect();
            }
        }
        break;
    case WStype_ERROR:
        Serial.println("[WSS] Terjadi kesalahan koneksi.");
        break;
    default:
        break;
    }
}

void startSecureWebSocket()
{
    webSocket.onEvent(webSocketEvent);
    webSocket.setReconnectInterval(5000);
    webSocket.beginSslWithCA(
        kBrokerHost, kBrokerPort, kBrokerPath, kBrokerRootCa, "mqtt");
    Serial.println("[WSS] Menghubungkan ke broker dengan verifikasi CA.");
}

bool synchronizeClock()
{
    configTime(0, 0, "pool.ntp.org", "time.nist.gov");
    lastClockAttemptMs = millis();
    const uint32_t started = millis();
    while (time(nullptr) < 1700000000 &&
           static_cast<uint32_t>(millis() - started) < 20000) {
        delay(250);
    }
    clockReady = time(nullptr) >= 1700000000;
    Serial.println(clockReady
        ? "[NTP] Waktu tersinkron."
        : "[NTP] Sinkronisasi gagal; akan dicoba ulang.");
    return clockReady;
}

}  // namespace

void setup()
{
    Serial.begin(115200);
    WiFi.mode(WIFI_STA);
    WiFi.setAutoReconnect(true);
    WiFi.begin(SMARTBIN_WIFI_SSID, SMARTBIN_WIFI_PASSWORD);
    Serial.printf("[WiFi] Menyambung ke %s...\n", SMARTBIN_WIFI_SSID);

    while (WiFi.status() != WL_CONNECTED) {
        delay(500);
        Serial.print(".");
    }
    Serial.printf("\n[WiFi] Terhubung, IP %s\n",
                  WiFi.localIP().toString().c_str());

    if (synchronizeClock()) {
        startSecureWebSocket();
    }
}

void loop()
{
    if (WiFi.status() != WL_CONNECTED) {
        delay(100);
        return;
    }

    if (!clockReady &&
        static_cast<uint32_t>(millis() - lastClockAttemptMs) >=
            kClockRetryIntervalMs) {
        if (synchronizeClock()) {
            startSecureWebSocket();
        }
    }

    if (clockReady) {
        webSocket.loop();
    }
    if (websocketReady && mqttReady &&
        static_cast<uint32_t>(millis() - lastPublishMs) >=
            kPublishIntervalMs) {
        publishTestMessage();
    }
    delay(5);
}
