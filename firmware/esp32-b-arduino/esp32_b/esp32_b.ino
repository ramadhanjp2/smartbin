#include <Arduino.h>
#include <ArduinoJson.h>
#include <Adafruit_PN532.h>
#include <stdarg.h>
#include <WebSocketsClient.h>
#include <Wire.h>
#include <WiFi.h>
#include <esp_arduino_version.h>
#include <esp_system.h>
#include <mbedtls/md.h>
#include <time.h>

#include "broker_root_ca.h"
#include "secrets.h"

#if ESP_ARDUINO_VERSION < ESP_ARDUINO_VERSION_VAL(3, 0, 4)
#error "Gunakan Arduino-ESP32 core 3.0.4 atau lebih baru."
#endif

#if WEBSOCKETS_VERSION_MAJOR < 2
#error "Gunakan library WebSockets versi 2 atau lebih baru."
#endif

// Mode kartu simulasi (sementara, saat PN532 rusak/belum terpasang).
// Set di secrets.h:
//   #define SMARTBIN_MOCK_CARD 1
//   #define SMARTBIN_MOCK_CARD_UID_HEX "04A1B2C3"   // UID kartu yang SUDAH terdaftar
// Saat slot LOW, ESP2 menganggap kartu itu terbaca. UID tetap di-HMAC seperti biasa.
#ifndef SMARTBIN_MOCK_CARD
#define SMARTBIN_MOCK_CARD 0
#endif
#ifndef SMARTBIN_MOCK_CARD_UID_HEX
#define SMARTBIN_MOCK_CARD_UID_HEX ""
#endif
// Alternatif: langsung pakai uid_hash 64 hex yang sudah ada di backend.
//   #define SMARTBIN_MOCK_CARD_HASH "<64 karakter hex>"
#ifndef SMARTBIN_MOCK_CARD_HASH
#define SMARTBIN_MOCK_CARD_HASH ""
#endif

namespace {

constexpr char kDeviceId[] = "esp2";
constexpr char kBrokerHost[] = "mqtt-smartbin.ramadhanjp.my.id";
constexpr char kBrokerPath[] = "/mqtt";
constexpr uint16_t kBrokerPort = 443;
constexpr char kClientId[] = "smartbin-esp2";
constexpr char kStatusTopic[] = "smartbin/esp2/telemetry/status";
constexpr char kAuthTopic[] = "smartbin/esp2/telemetry/auth";
constexpr char kAuthReplyTopic[] = "smartbin/esp2/command/auth";

constexpr int kPn532SdaPin = 21;
constexpr int kPn532SclPin = 22;
constexpr int kCardSlotPin = 4;
constexpr int kUartRxPin = 16;
constexpr int kUartTxPin = 17;
constexpr int kPn532IrqUnusedPin = -1;
constexpr int kPn532ResetUnusedPin = -1;

constexpr uint32_t kHeartbeatIntervalMs = 10000;
constexpr uint32_t kCardSlotDebounceMs = 50;
constexpr uint32_t kAuthTimeoutMs = 5000;
constexpr uint32_t kMqttKeepAliveMs = 15000;
constexpr uint32_t kMqttPingTimeoutMs = 10000;
constexpr size_t kMqttPacketCapacity = 1400;
constexpr size_t kWebSocketPacketCapacity = 2048;

WebSocketsClient webSocket;
Adafruit_PN532 pn532(kPn532IrqUnusedPin, kPn532ResetUnusedPin, &Wire);

bool websocketConnected = false;
bool mqttConnected = false;
bool pn532Online = false;
uint32_t pn532Version = 0;
uint32_t lastPn532RetryMs = 0;
bool cardSlotPresent = false;
bool candidateSlotPresent = false;
bool candidateSlotInitialized = false;
bool cardActive = false;
bool authRequestPending = false;
bool authSent = false;
bool mqttPingPending = false;

char cardUidHash[65] = {};
char pendingRequestId[37] = {};
uint32_t slotCandidateSinceMs = 0;
uint32_t lastHeartbeatMs = 0;
uint32_t lastMqttPacketMs = 0;
uint32_t mqttPingStartedMs = 0;
uint32_t authStartedMs = 0;
uint16_t nextPacketId = 1;
uint8_t webSocketPacket[kWebSocketPacketCapacity] = {};
size_t webSocketPacketLength = 0;
bool collectingWebSocketFragments = false;
uint32_t lastSlotWaitLogMs = 0;

void debugLog(const char *message)
{
    if (message == nullptr) return;
    Serial.println(message);
}

void debugLogf(const char *format, ...)
{
    char message[192];
    va_list args;
    va_start(args, format);
    vsnprintf(message, sizeof(message), format, args);
    va_end(args);
    debugLog(message);
}

void sendEsp1Event(const char *event)
{
    if (event != nullptr) {
        Serial2.printf("E2 %s\n", event);
    }
}

bool elapsed(uint32_t now, uint32_t then, uint32_t interval)
{
    return static_cast<uint32_t>(now - then) >= interval;
}

bool makeTimestamp(char *output, size_t outputSize)
{
    const time_t now = time(nullptr);
    if (now < 1700000000 || output == nullptr || outputSize == 0) {
        return false;
    }

    struct tm utcTime;
    if (gmtime_r(&now, &utcTime) == nullptr) {
        return false;
    }
    return strftime(output, outputSize, "%Y-%m-%dT%H:%M:%SZ", &utcTime) > 0;
}

bool makeUuid(char output[37])
{
    uint8_t bytes[16];
    esp_fill_random(bytes, sizeof(bytes));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;

    const int written = snprintf(
        output,
        37,
        "%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-%02x%02x%02x%02x%02x%02x",
        bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6],
        bytes[7], bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13],
        bytes[14], bytes[15]);
    return written == 36;
}

bool makeUidHash(const uint8_t *uid, size_t uidLength, char output[65])
{
    static constexpr char kHex[] = "0123456789ABCDEF";
    char normalizedUid[21] = {};
    uint8_t digest[32];
    const mbedtls_md_info_t *sha256 =
        mbedtls_md_info_from_type(MBEDTLS_MD_SHA256);

    if (uid == nullptr || uidLength == 0 || uidLength > 10 || sha256 == nullptr) {
        return false;
    }
    for (size_t i = 0; i < uidLength; ++i) {
        normalizedUid[i * 2] = kHex[uid[i] >> 4];
        normalizedUid[i * 2 + 1] = kHex[uid[i] & 0x0f];
    }

    if (mbedtls_md_hmac(
            sha256,
            reinterpret_cast<const unsigned char *>(SMARTBIN_CARD_HMAC_SECRET),
            strlen(SMARTBIN_CARD_HMAC_SECRET),
            reinterpret_cast<const unsigned char *>(normalizedUid),
            uidLength * 2,
            digest) != 0) {
        return false;
    }

    for (size_t i = 0; i < sizeof(digest); ++i) {
        snprintf(&output[i * 2], 3, "%02x", digest[i]);
    }
    output[64] = '\0';
    memset(normalizedUid, 0, sizeof(normalizedUid));
    memset(digest, 0, sizeof(digest));
    return true;
}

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
    if (dataLength > capacity - length) {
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
    if (value == nullptr) {
        return false;
    }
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
    if (!websocketConnected || bodyLength > kMqttPacketCapacity - 5) {
        return false;
    }

    uint8_t packet[kMqttPacketCapacity];
    packet[0] = header;
    uint8_t encodedLength[4];
    const size_t encodedLengthSize = encodeRemainingLength(encodedLength, bodyLength);
    if (encodedLengthSize == 0) {
        return false;
    }

    size_t packetLength = 1;
    if (!appendBytes(
            packet, sizeof(packet), packetLength,
            encodedLength, encodedLengthSize) ||
        !appendBytes(packet, sizeof(packet), packetLength, body, bodyLength)) {
        return false;
    }

    return webSocket.sendBIN(packet, packetLength);
}

uint16_t reservePacketId()
{
    const uint16_t result = nextPacketId++;
    if (nextPacketId == 0) {
        nextPacketId = 1;
    }
    return result == 0 ? reservePacketId() : result;
}

bool sendMqttConnect()
{
    uint8_t body[512];
    size_t bodyLength = 0;
    constexpr uint8_t kConnectFlags =
        0x80 | 0x40 | 0x08 | 0x04 | 0x02;
    const char willMessage[] =
        "{\"schema_version\":1,\"device_id\":\"esp2\",\"state\":\"OFFLINE\"}";

    if (!appendMqttString(body, sizeof(body), bodyLength, "MQTT") ||
        !appendByte(body, sizeof(body), bodyLength, 4) ||
        !appendByte(body, sizeof(body), bodyLength, kConnectFlags) ||
        !appendByte(body, sizeof(body), bodyLength, 0) ||
        !appendByte(body, sizeof(body), bodyLength, 30) ||
        !appendMqttString(body, sizeof(body), bodyLength, kClientId) ||
        !appendMqttString(body, sizeof(body), bodyLength, kStatusTopic) ||
        !appendMqttString(body, sizeof(body), bodyLength, willMessage) ||
        !appendMqttString(body, sizeof(body), bodyLength, SMARTBIN_MQTT_USERNAME) ||
        !appendMqttString(body, sizeof(body), bodyLength, SMARTBIN_MQTT_PASSWORD)) {
        debugLog("[MQTT] Gagal menyusun CONNECT.");
        return false;
    }
    mqttConnected = false;
    return sendMqttPacket(0x10, body, bodyLength);
}

bool sendMqttSubscribe(const char *topic)
{
    uint8_t body[256];
    size_t bodyLength = 0;
    const uint16_t packetId = reservePacketId();
    if (!appendByte(body, sizeof(body), bodyLength, packetId >> 8) ||
        !appendByte(body, sizeof(body), bodyLength, packetId & 0xff) ||
        !appendMqttString(body, sizeof(body), bodyLength, topic) ||
        !appendByte(body, sizeof(body), bodyLength, 1)) {
        return false;
    }
    return sendMqttPacket(0x82, body, bodyLength);
}

bool sendMqttPublish(const char *topic, const char *payload, uint8_t qos = 1)
{
    if (!mqttConnected || topic == nullptr || payload == nullptr || qos > 1) {
        return false;
    }
    uint8_t body[kMqttPacketCapacity];
    size_t bodyLength = 0;
    if (!appendMqttString(body, sizeof(body), bodyLength, topic)) {
        return false;
    }
    if (qos == 1) {
        const uint16_t packetId = reservePacketId();
        if (!appendByte(body, sizeof(body), bodyLength, packetId >> 8) ||
            !appendByte(body, sizeof(body), bodyLength, packetId & 0xff)) {
            return false;
        }
    }

    const size_t payloadLength = strlen(payload);
    if (!appendBytes(
            body, sizeof(body), bodyLength,
            reinterpret_cast<const uint8_t *>(payload), payloadLength)) {
        return false;
    }
    return sendMqttPacket(qos == 1 ? 0x32 : 0x30, body, bodyLength);
}

bool publishStatus()
{
    char timestamp[25];
    if (!makeTimestamp(timestamp, sizeof(timestamp))) {
        debugLog("[STATUS] Waktu belum tersinkron; status belum dikirim.");
        return false;
    }

    JsonDocument document;
    document["schema_version"] = 1;
    document["device_id"] = kDeviceId;
    document["timestamp"] = timestamp;
    document["state"] = pn532Online ? "IDLE" : "GANGGUAN";
    document["pn532_online"] = pn532Online;
    document["ai_online"] = false;
    document["uptime_s"] = millis() / 1000;

    String payload;
    serializeJson(document, payload);
    if (!sendMqttPublish(kStatusTopic, payload.c_str())) {
        return false;
    }
    debugLog("[STATUS] Heartbeat terkirim.");
    lastHeartbeatMs = millis();
    return true;
}

void sendNetworkState(bool online)
{
    Serial2.printf("NET %d\n", online ? 1 : 0);
}

bool sendMqttAuthRequest()
{
    if (!mqttConnected || !cardActive || authSent) {
        return false;
    }
    char timestamp[25];
    if (!makeUuid(pendingRequestId) ||
        !makeTimestamp(timestamp, sizeof(timestamp))) {
        debugLog("[AUTH] Gagal membuat ID atau timestamp.");
        sendEsp1Event("AUTH_CLOCK_ERR");
        return false;
    }

    JsonDocument document;
    document["request_id"] = pendingRequestId;
    document["uid_hash"] = cardUidHash;
    document["timestamp"] = timestamp;
    String payload;
    serializeJson(document, payload);
    if (!sendMqttPublish(kAuthTopic, payload.c_str())) {
        debugLog("[AUTH] Publish gagal; akan dicoba ulang.");
        pendingRequestId[0] = '\0';
        return false;
    }

    authSent = true;
    authRequestPending = true;
    authStartedMs = millis();
    debugLog("[AUTH] Permintaan validasi dikirim (UID tidak dicatat).");
    sendEsp1Event("AUTH_SENT");
    return true;
}

void sendMqttAck(uint8_t packetType, uint16_t packetId)
{
    uint8_t body[] = {
        static_cast<uint8_t>(packetId >> 8),
        static_cast<uint8_t>(packetId & 0xff),
    };
    sendMqttPacket(packetType, body, sizeof(body));
}

bool handleAuthReply(const char *payload)
{
    JsonDocument reply;
    if (deserializeJson(reply, payload) != DeserializationError::Ok) {
        debugLog("[AUTH] Balasan bukan JSON valid.");
        return false;
    }
    const char *requestId = reply["request_id"] | "";
    if (!authRequestPending || strcmp(requestId, pendingRequestId) != 0) {
        debugLog("[AUTH] Balasan tidak cocok dengan permintaan aktif.");
        return false;
    }

    authRequestPending = false;
    pendingRequestId[0] = '\0';
    const bool found = reply["found"] | false;
    debugLog(found ? "[AUTH] Kartu terdaftar." : "[AUTH] Kartu belum terdaftar.");
    Serial2.printf("CARD_AUTH %d\n", found ? 1 : 0);
    sendEsp1Event(found ? "AUTH_FOUND" : "AUTH_NOT_FOUND");
    return true;
}

bool decodeRemainingLength(
    const uint8_t *packet,
    size_t packetLength,
    size_t &offset,
    size_t &remainingLength)
{
    remainingLength = 0;
    uint32_t multiplier = 1;
    for (uint8_t count = 0; count < 4; ++count) {
        if (offset >= packetLength) {
            return false;
        }
        const uint8_t digit = packet[offset++];
        remainingLength += (digit & 0x7f) * multiplier;
        if ((digit & 0x80) == 0) {
            return true;
        }
        multiplier *= 128;
    }
    return false;
}

bool readMqttString(
    const uint8_t *packet,
    size_t packetEnd,
    size_t &offset,
    char *output,
    size_t outputCapacity)
{
    if (offset + 2 > packetEnd) {
        return false;
    }
    const size_t length =
        (static_cast<size_t>(packet[offset]) << 8) | packet[offset + 1];
    offset += 2;
    if (length + 1 > outputCapacity || offset + length > packetEnd) {
        return false;
    }
    memcpy(output, packet + offset, length);
    output[length] = '\0';
    offset += length;
    return true;
}

void handleMqttPublish(
    uint8_t header,
    const uint8_t *packet,
    size_t packetEnd,
    size_t &offset)
{
    char topic[128];
    if (!readMqttString(packet, packetEnd, offset, topic, sizeof(topic))) {
        debugLog("[MQTT] PUBLISH dengan topic tidak valid.");
        return;
    }

    const uint8_t qos = (header >> 1) & 0x03;
    uint16_t packetId = 0;
    if (qos == 1) {
        if (offset + 2 > packetEnd) {
            return;
        }
        packetId = (static_cast<uint16_t>(packet[offset]) << 8) | packet[offset + 1];
        offset += 2;
    } else if (qos > 1) {
        debugLog("[MQTT] QoS 2 tidak didukung; koneksi ditutup.");
        webSocket.disconnect();
        return;
    }

    const size_t payloadLength = packetEnd - offset;
    if (payloadLength >= 1024) {
        debugLog("[MQTT] Payload melebihi batas ukuran.");
        if (qos == 1) {
            sendMqttAck(0x40, packetId);
        }
        return;
    }
    char payload[1024];
    memcpy(payload, packet + offset, payloadLength);
    payload[payloadLength] = '\0';

    if (strcmp(topic, kAuthReplyTopic) == 0) {
        handleAuthReply(payload);
    }
    if (qos == 1) {
        sendMqttAck(0x40, packetId);
    }
}

void processMqttPackets(const uint8_t *data, size_t dataLength)
{
    size_t offset = 0;
    while (offset < dataLength) {
        const uint8_t header = data[offset++];
        size_t remainingLength = 0;
        if (!decodeRemainingLength(data, dataLength, offset, remainingLength) ||
            remainingLength > dataLength - offset) {
            debugLog("[MQTT] Paket WebSocket bukan frame MQTT lengkap.");
            return;
        }
        const size_t packetEnd = offset + remainingLength;
        const uint8_t packetType = header >> 4;

        switch (packetType) {
        case 2:
            if (remainingLength != 2 || data[offset] != 0 ||
                data[offset + 1] != 0) {
                debugLog("[MQTT] Broker menolak CONNECT.");
                sendEsp1Event("MQTT_REJECT");
                mqttConnected = false;
                webSocket.disconnect();
                return;
            }
            mqttConnected = true;
            lastMqttPacketMs = millis();
            mqttPingPending = false;
            sendNetworkState(true);
            sendMqttSubscribe(kAuthReplyTopic);
            debugLog("[MQTT] WSS/MQTT tersambung.");
            publishStatus();
            if (cardActive) {
                sendMqttAuthRequest();
            }
            break;
        case 3:
            handleMqttPublish(header, data, packetEnd, offset);
            break;
        case 4:
            if (remainingLength != 2) {
                debugLog("[MQTT] PUBACK tidak valid.");
                return;
            }
            break;
        case 9:
            if (remainingLength < 3) {
                debugLog("[MQTT] SUBACK tidak valid.");
                return;
            }
            break;
        case 13:
            mqttPingPending = false;
            break;
        default:
            break;
        }

        offset = packetEnd;
        lastMqttPacketMs = millis();
    }
}

void appendWebSocketFragment(const uint8_t *data, size_t length, bool finish)
{
    if (data == nullptr || length > sizeof(webSocketPacket) - webSocketPacketLength) {
        webSocketPacketLength = 0;
        collectingWebSocketFragments = false;
        debugLog("[WSS] Fragment melebihi kapasitas; diabaikan.");
        return;
    }
    memcpy(webSocketPacket + webSocketPacketLength, data, length);
    webSocketPacketLength += length;
    if (finish) {
        processMqttPackets(webSocketPacket, webSocketPacketLength);
        webSocketPacketLength = 0;
        collectingWebSocketFragments = false;
    }
}

void webSocketEvent(WStype_t type, uint8_t *payload, size_t length)
{
    switch (type) {
    case WStype_CONNECTED:
        websocketConnected = true;
        mqttConnected = false;
        mqttPingPending = false;
        debugLog("[WSS] TLS/WebSocket tersambung; mengirim MQTT CONNECT.");
        if (!sendMqttConnect()) {
            debugLog("[MQTT] Gagal mengirim CONNECT.");
            webSocket.disconnect();
        }
        break;
    case WStype_DISCONNECTED:
        websocketConnected = false;
        mqttConnected = false;
        mqttPingPending = false;
        authRequestPending = false;
        authSent = false;
        pendingRequestId[0] = '\0';
        sendNetworkState(false);
        debugLog("[WSS] Terputus; akan mencoba menyambung ulang.");
        break;
    case WStype_BIN:
        processMqttPackets(payload, length);
        break;
    case WStype_FRAGMENT_BIN_START:
        webSocketPacketLength = 0;
        collectingWebSocketFragments = true;
        appendWebSocketFragment(payload, length, false);
        break;
    case WStype_FRAGMENT:
        if (collectingWebSocketFragments) {
            appendWebSocketFragment(payload, length, false);
        }
        break;
    case WStype_FRAGMENT_FIN:
        if (collectingWebSocketFragments) {
            appendWebSocketFragment(payload, length, true);
        }
        break;
    case WStype_ERROR:
        sendEsp1Event("WSS_ERROR");
        debugLog("[WSS] Error koneksi.");
        break;
    default:
        break;
    }
}

// Salin uid_hash (64 hex) dari konfigurasi; huruf besar diubah ke kecil.
bool readMockCardHash(char output[65])
{
    const char *hash = SMARTBIN_MOCK_CARD_HASH;
    if (strlen(hash) != 64) return false;
    for (size_t index = 0; index < 64; ++index) {
        const char value = hash[index];
        const bool isDigit = value >= '0' && value <= '9';
        const bool isLower = value >= 'a' && value <= 'f';
        const bool isUpper = value >= 'A' && value <= 'F';
        if (!isDigit && !isLower && !isUpper) return false;
        output[index] = isUpper ? static_cast<char>(value + 32) : value;
    }
    output[64] = '\0';
    return true;
}

bool readMockCardUid(uint8_t *uid, uint8_t *uidLength)
{
    const char *hex = SMARTBIN_MOCK_CARD_UID_HEX;
    const size_t length = strlen(hex);
    if (length == 0 || length % 2 != 0 || length / 2 > 10) return false;
    for (size_t index = 0; index < length / 2; ++index) {
        char pair[3] = {hex[index * 2], hex[index * 2 + 1], '\0'};
        char *end = nullptr;
        const long value = strtol(pair, &end, 16);
        if (end != pair + 2) return false;
        uid[index] = static_cast<uint8_t>(value);
    }
    *uidLength = static_cast<uint8_t>(length / 2);
    return true;
}

void pollCardReader()
{
    static uint8_t uid[10];
    uint8_t uidLength = 0;
    if (!cardSlotPresent || cardActive) {
        return;
    }

    bool hashReady = false;
    if (SMARTBIN_MOCK_CARD) {
        static uint32_t lastMockAttemptMs = 0;
        if (!elapsed(millis(), lastMockAttemptMs, 1000)) return;
        lastMockAttemptMs = millis();
        if (readMockCardHash(cardUidHash)) {
            hashReady = true;
        } else if (!readMockCardUid(uid, &uidLength)) {
            debugLog(
                "[SIM] Isi SMARTBIN_MOCK_CARD_HASH (64 hex) atau "
                "SMARTBIN_MOCK_CARD_UID_HEX di secrets.h.");
            return;
        }
        debugLog("[SIM] Kartu simulasi dipakai (PN532 dilewati).");
    } else {
        if (!pn532Online) return;
        if (!pn532.readPassiveTargetID(
                PN532_MIFARE_ISO14443A, uid, &uidLength, 600)) {
            return;
        }
    }
    if (!hashReady && !makeUidHash(uid, uidLength, cardUidHash)) {
        debugLog("[PN532] UID tidak valid atau HMAC gagal.");
        sendEsp1Event("CARD_ERR");
        memset(uid, 0, sizeof(uid));
        return;
    }

    cardActive = true;
    Serial2.printf("CARD_IN %s\n", cardUidHash);
    debugLog("[PN532] Kartu terbaca; UID mentah tidak dicatat.");
    sendEsp1Event("CARD_READ");
    if (!mqttConnected) {
        debugLog("[AUTH] Menunggu koneksi broker sebelum validasi kartu.");
    } else {
        sendMqttAuthRequest();
    }
    memset(uid, 0, sizeof(uid));
}

void updateCardSlot()
{
    const uint32_t now = millis();
    const bool rawPresent = digitalRead(kCardSlotPin) == LOW;
    if (!candidateSlotInitialized || rawPresent != candidateSlotPresent) {
        debugLogf(
            "[SLOT] Input berubah: GPIO%d=%s (LOW=KARTU)",
            kCardSlotPin,
            rawPresent ? "LOW" : "HIGH");
        candidateSlotPresent = rawPresent;
        slotCandidateSinceMs = now;
        candidateSlotInitialized = true;
        return;
    }
    if (rawPresent == cardSlotPresent ||
        !elapsed(now, slotCandidateSinceMs, kCardSlotDebounceMs)) {
        return;
    }

    cardSlotPresent = rawPresent;
    sendEsp1Event(cardSlotPresent ? "SLOT_LOW" : "SLOT_HIGH");
    debugLog(cardSlotPresent
        ? "[SLOT] Kartu/slot aktif setelah debounce."
        : "[SLOT] Kartu/slot tidak aktif setelah debounce.");
    if (!cardSlotPresent) {
        if (cardActive) {
            memset(cardUidHash, 0, sizeof(cardUidHash));
            cardActive = false;
        }
        authRequestPending = false;
        authSent = false;
        pendingRequestId[0] = '\0';
        Serial2.println("CARD_OUT");
        debugLog("[SLOT] KTP dikeluarkan.");
    }
}

void checkAuthTimeout()
{
    if (authRequestPending && elapsed(millis(), authStartedMs, kAuthTimeoutMs)) {
        authRequestPending = false;
        authSent = false;
        pendingRequestId[0] = '\0';
        debugLog("[AUTH] Waktu tunggu validasi habis.");
        sendEsp1Event("AUTH_TIMEOUT");
    }
}

void maintainMqttConnection()
{
    if (!mqttConnected) {
        return;
    }

    const uint32_t now = millis();
    if (mqttPingPending && elapsed(now, mqttPingStartedMs, kMqttPingTimeoutMs)) {
        debugLog("[MQTT] PINGRESP timeout; memutus koneksi.");
        webSocket.disconnect();
        return;
    }
    if (!mqttPingPending && elapsed(now, lastMqttPacketMs, kMqttKeepAliveMs)) {
        const uint8_t pingRequest[] = {0xC0, 0x00};
        if (webSocket.sendBIN(pingRequest, sizeof(pingRequest))) {
            mqttPingPending = true;
            mqttPingStartedMs = now;
        }
    }
}

void connectWifi()
{
    if (WiFi.status() == WL_CONNECTED) {
        return;
    }
    debugLog("[WiFi] Mencoba koneksi ESP2...");
    WiFi.mode(WIFI_STA);
    WiFi.setAutoReconnect(true);
    WiFi.begin(SMARTBIN_WIFI_SSID, SMARTBIN_WIFI_PASSWORD);
    const uint32_t started = millis();
    while (WiFi.status() != WL_CONNECTED && !elapsed(millis(), started, 30000)) {
        delay(250);
    }
    if (WiFi.status() == WL_CONNECTED) {
        debugLogf("[WiFi] Tersambung, IP %s",
                  WiFi.localIP().toString().c_str());
        sendEsp1Event("WIFI_OK");
    } else {
        debugLog("[WiFi] Belum tersambung; koneksi otomatis aktif.");
        sendEsp1Event("WIFI_ERR");
    }
}

void synchronizeClock()
{
    configTime(0, 0, "pool.ntp.org", "time.nist.gov");
    const uint32_t started = millis();
    while (time(nullptr) < 1700000000 &&
           !elapsed(millis(), started, 30000)) {
        delay(250);
    }
    if (time(nullptr) >= 1700000000) {
        debugLog("[NTP] Waktu UTC tersinkron.");
    } else {
        debugLog("[NTP] Belum tersinkron; timestamp belum bisa dipakai.");
        sendEsp1Event("NTP_ERR");
    }
}

void startSecureWebSocket()
{
    webSocket.onEvent(webSocketEvent);
    webSocket.setReconnectInterval(5000);
    webSocket.enableHeartbeat(15000, 3000, 2);
    webSocket.beginSslWithCA(
        kBrokerHost, kBrokerPort, kBrokerPath, kBrokerRootCa, "mqtt");
    debugLog("[WSS] Memulai koneksi TLS dengan verifikasi GTS Root R4.");
}

// Bebaskan bus I2C yang ditahan slave (SDA LOW) dengan 9 pulsa SCL + STOP.
void recoverI2cBus()
{
    // Open-drain: ESP hanya menarik LOW atau melepas, sehingga tidak melawan
    // slave yang menahan SCL (clock stretching / PN532 yang sedang boot).
    pinMode(kPn532SdaPin, OUTPUT_OPEN_DRAIN | PULLUP);
    pinMode(kPn532SclPin, OUTPUT_OPEN_DRAIN | PULLUP);
    digitalWrite(kPn532SdaPin, HIGH);
    digitalWrite(kPn532SclPin, HIGH);
    delayMicroseconds(10);
    for (uint8_t pulse = 0; pulse < 9; ++pulse) {
        digitalWrite(kPn532SclPin, LOW);
        delayMicroseconds(10);
        digitalWrite(kPn532SclPin, HIGH);
        delayMicroseconds(10);
    }
    digitalWrite(kPn532SdaPin, LOW);
    delayMicroseconds(10);
    digitalWrite(kPn532SclPin, HIGH);
    delayMicroseconds(10);
    digitalWrite(kPn532SdaPin, HIGH);
    delayMicroseconds(10);
    pinMode(kPn532SdaPin, INPUT_PULLUP);
    pinMode(kPn532SclPin, INPUT_PULLUP);
}

// Satu percobaan inisialisasi PN532. PN532 kadang menahan SCL LOW beberapa
// detik setelah daya naik, jadi pemanggil mengulang sampai berhasil.
bool tryInitializePn532(bool verbose)
{
    recoverI2cBus();
    Wire.end();
    Wire.begin(kPn532SdaPin, kPn532SclPin);
    Wire.setClock(100000);
    if (verbose) debugLog("[I2C] Memindai bus PN532...");
    bool foundI2cDevice = false;
    for (uint8_t address = 1; address < 127; ++address) {
        Wire.beginTransmission(address);
        if (Wire.endTransmission() == 0) {
            if (verbose) {
                debugLogf("[I2C] Perangkat terdeteksi pada 0x%02X.", address);
            }
            foundI2cDevice = true;
        }
    }
    if (!foundI2cDevice) {
        if (verbose) {
            debugLog("[I2C] Tidak ada perangkat pada SDA GPIO21/SCL GPIO22.");
        }
        return false;
    }
    pn532.begin();
    const uint32_t version = pn532.getFirmwareVersion();
    if (version == 0 || !pn532.SAMConfig()) {
        if (verbose) debugLog("[PN532] Ditemukan tetapi belum siap.");
        return false;
    }
    pn532Version = version;
    return true;
}

void initializePn532()
{
    constexpr uint8_t kBootAttempts = 8;
    for (uint8_t attempt = 1; attempt <= kBootAttempts; ++attempt) {
        if (tryInitializePn532(attempt == 1)) break;
        debugLogf("[PN532] Percobaan %u/%u belum berhasil; coba lagi...",
                  attempt, kBootAttempts);
        delay(1000);
    }
    const uint32_t version = pn532Version;
    if (version == 0) {
        debugLog("[PN532] Tidak terdeteksi; akan dicoba ulang otomatis tiap 5 detik.");
        sendEsp1Event("PN532_ERR");
        pn532Online = false;
        return;
    }
    // Retry terbatas: PN532 menjawab "0 kartu" lalu selesai, sehingga tidak ada
    // perintah InListPassiveTarget menggantung yang merusak pembacaan berikutnya.
    pn532.setPassiveActivationRetries(0x01);
    pn532Online = true;
    sendEsp1Event("PN532_OK");
    debugLogf("[PN532] Siap, firmware 0x%08lX.",
              static_cast<unsigned long>(version));
}

void retryPn532IfOffline()
{
    if (pn532Online || SMARTBIN_MOCK_CARD || cardActive) return;
    if (!elapsed(millis(), lastPn532RetryMs, 5000)) return;
    lastPn532RetryMs = millis();
    if (!tryInitializePn532(false)) return;
    pn532.setPassiveActivationRetries(0x01);
    pn532Online = true;
    sendEsp1Event("PN532_OK");
    debugLogf("[PN532] Pulih, firmware 0x%08lX.",
              static_cast<unsigned long>(pn532Version));
}

}  // namespace

void setup()
{
    Serial.begin(115200);
    Serial2.begin(115200, SERIAL_8N1, kUartRxPin, kUartTxPin);
    pinMode(kCardSlotPin, INPUT_PULLUP);

    debugLog("[BOOT] SmartBIN ESP32-B mulai.");
    sendEsp1Event("BOOT");
    debugLogf("[SLOT] Menunggu microswitch aktif LOW pada GPIO%d.", kCardSlotPin);
    debugLogf(
        "[UART] Event ringkas dikirim ke ESP1 melalui TX GPIO%d (115200 baud).",
        kUartTxPin);
    initializePn532();
    connectWifi();
    if (WiFi.status() == WL_CONNECTED) {
        synchronizeClock();
    }
    startSecureWebSocket();
}

void loop()
{
    webSocket.loop();
    updateCardSlot();
    retryPn532IfOffline();
    pollCardReader();
    checkAuthTimeout();
    maintainMqttConnection();

    if (mqttConnected && elapsed(millis(), lastHeartbeatMs, kHeartbeatIntervalMs)) {
        publishStatus();
    }
    if (cardActive && !authSent && mqttConnected) {
        sendMqttAuthRequest();
    }
    if (elapsed(millis(), lastSlotWaitLogMs, 2000)) {
        if (cardSlotPresent && !cardActive) {
            debugLog(pn532Online
                ? "[PN532] Slot aktif; menunggu kartu NFC-A."
                : "[PN532] Slot aktif, tetapi pembaca belum siap.");
        } else if (!cardSlotPresent) {
            debugLogf(
                "[CARD] Idle: slot GPIO%d=%s, PN532=%s, MQTT=%s.",
                kCardSlotPin,
                digitalRead(kCardSlotPin) == LOW ? "LOW" : "HIGH",
                pn532Online ? "READY" : "OFFLINE",
                mqttConnected ? "ONLINE" : "OFFLINE");
        }
        lastSlotWaitLogMs = millis();
    }
    delay(5);
}
