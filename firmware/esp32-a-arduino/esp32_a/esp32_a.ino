#include <Arduino.h>
#include <ArduinoJson.h>
#include <ESP32Servo.h>
#include <HX711.h>
#include <LiquidCrystal_I2C.h>
#include <WebSocketsClient.h>
#include <WiFi.h>
#include <Wire.h>
#include <esp_arduino_version.h>
#include <esp_system.h>
#include <time.h>

#include "broker_root_ca.h"
#include "config.h"
#include "secrets.h"

#if ESP_ARDUINO_VERSION < ESP_ARDUINO_VERSION_VAL(3, 0, 4)
#error "Gunakan Arduino-ESP32 core 3.0.4 atau lebih baru."
#endif

#if SMARTBIN_ENABLE_ACTUATORS && !SMARTBIN_MOCK_LOADCELL && \
    !SMARTBIN_HX711_CALIBRATION_CONFIGURED
#error "Kalibrasi load cell sebelum mengaktifkan aktuator (atau pakai simulasi)."
#endif

namespace {

constexpr char kBrokerHost[] = "mqtt-smartbin.ramadhanjp.my.id";
constexpr char kBrokerPath[] = "/mqtt";
constexpr uint16_t kBrokerPort = 443;
constexpr char kClientId[] = "smartbin-esp1";
constexpr char kStatusTopic[] = "smartbin/esp1/telemetry/status";
constexpr char kSensorTopic[] = "smartbin/esp1/telemetry/sensor";
constexpr char kDepositTopic[] = "smartbin/esp1/telemetry/deposit";
constexpr char kDepositReplyTopic[] = "smartbin/esp1/command/deposit";
constexpr char kControlTopic[] = "smartbin/esp1/command/control";

constexpr int kI2cSdaPin = 21;
constexpr int kI2cSclPin = 22;
constexpr int kLoadCellDataPin = 32;
constexpr int kLoadCellClockPin = 33;
constexpr int kDoorServoPin = 13;
constexpr int kPlatformServoPin = 23;
constexpr int kChuteServoPin = 18;
constexpr int kOrganicTrigPin = 25;
constexpr int kOrganicEchoPin = 34;
constexpr int kInorganicTrigPin = 26;
constexpr int kInorganicEchoPin = 35;
constexpr int kResiduTrigPin = 27;
constexpr int kResiduEchoPin = 39;
constexpr int kMetalSensorPin = 36;
constexpr int kDoorLimitPin = 15;
constexpr int kResetButtonPin = 0;
constexpr int kIdleLedPin = 4;
constexpr int kBusyLedPin = 14;
constexpr int kBuzzerPin = 19;
constexpr int kStripMosfetPin = 2;
constexpr int kUartRxPin = 16;
constexpr int kUartTxPin = 17;

constexpr uint32_t kHeartbeatIntervalMs = 10000;
constexpr uint32_t kSensorIntervalMs = 1000;
constexpr uint32_t kSensorPublishIntervalMs = 5000;
constexpr uint32_t kUltrasonicQuietTimeMs = 60;
constexpr uint32_t kAiPingIntervalMs = 5000;
constexpr uint32_t kAiTimeoutMs = 3000;
// CLASSIFY mengambil beberapa frame lalu voting, jadi butuh waktu lebih lama dari PING.
constexpr uint32_t kClassifyTimeoutMs = 10000;
constexpr uint32_t kAuthTimeoutMs = 5000;
constexpr uint32_t kWasteTimeoutMs = 30000;
constexpr uint32_t kMqttKeepAliveMs = 15000;
constexpr uint32_t kMqttPingTimeoutMs = 10000;
constexpr uint32_t kDoorTimeoutMs = 4000;
constexpr uint32_t kPlatformTiltMs = 1500;
// Batas menunggu berat kembali ke nol setelah platform datar lagi. Harus lebih
// besar dari interval sensor (1 detik) agar minimal dua pembacaan sempat terjadi.
constexpr uint32_t kDropVerifyMs = 4000;
constexpr uint32_t kChuteRotateMs = 2000;
constexpr uint32_t kDepositRetryIntervalMs = 5000;
constexpr float kMinimumWeightG = 5.0f;
constexpr float kZeroWeightG = 3.0f;
constexpr float kMaximumWeightG = 2000.0f;
constexpr float kMinimumAiConfidence = 0.60f;
constexpr size_t kMqttPacketCapacity = 1400;
constexpr size_t kWebSocketPacketCapacity = 2048;
constexpr size_t kUartLineCapacity = 96;

enum class MachineState {
    SafeLock,
    Idle,
    AuthPending,
    AiPending,
    AcceptingWaste,
    ClosingDoor,
    Classifying,
    RotatingChute,
    TiltingPlatform,
    VerifyingDrop,
    DepositPending,
    Fault,
};

struct Compartment {
    int trigPin;
    int echoPin;
    int emptyDistanceCm;
    int distanceCm;
};

WebSocketsClient webSocket;
HX711 loadCell;
Servo doorServo;
Servo platformServo;
Servo chuteServo;
LiquidCrystal_I2C lcd(SMARTBIN_LCD_I2C_ADDRESS, 16, 2);
Compartment compartments[] = {
    {kOrganicTrigPin, kOrganicEchoPin, SMARTBIN_EMPTY_ORGANIC_CM, 0},
    {kInorganicTrigPin, kInorganicEchoPin, SMARTBIN_EMPTY_INORGANIC_CM, 0},
    {kResiduTrigPin, kResiduEchoPin, SMARTBIN_EMPTY_RESIDU_CM, 0},
};

bool websocketConnected = false;
bool mqttConnected = false;
bool mqttPingPending = false;
bool aiOnline = false;
bool cardReaderOnline = false;
bool cardPresent = false;
bool mockWasteRequested = false;
bool metalDetected = false;
bool doorClosed = false;
bool scaleReady = false;
bool classificationReceived = false;
bool depositReplyReceived = false;
bool pendingDeposit = false;
bool doorOpenCommanded = false;
uint32_t doorCommandMs = 0;
float weightG = 0;
float classificationConfidence = 0;
float measuredDepositWeightG = 0;
char uidHash[65] = {};
char transactionId[37] = {};
char itemLabel[121] = {};
char wasteType[12] = "RESIDU";
char faultCode[40] = {};
char uartLine[kUartLineCapacity] = {};
size_t uartLineLength = 0;
bool uartLineOverflow = false;
uint32_t lastHeartbeatMs = 0;
uint32_t lastSensorMs = 0;
uint32_t lastSensorPublishMs = 0;
uint32_t lastAiPingMs = 0;
uint32_t lastMqttPacketMs = 0;
uint32_t mqttPingStartedMs = 0;
uint32_t stateStartedMs = 0;
uint32_t buttonPressedMs = 0;
uint32_t lastBuzzerMs = 0;
uint32_t lastDepositPublishMs = 0;
uint16_t nextPacketId = 1;
uint8_t webSocketPacket[kWebSocketPacketCapacity] = {};
size_t webSocketPacketLength = 0;
bool collectingWebSocketFragments = false;
MachineState state = MachineState::SafeLock;

bool elapsed(uint32_t now, uint32_t then, uint32_t interval)
{
    return static_cast<uint32_t>(now - then) >= interval;
}

const char *stateLabel(MachineState value)
{
    switch (value) {
    case MachineState::SafeLock: return "SAFE_LOCK";
    case MachineState::Idle: return "IDLE";
    case MachineState::AuthPending: return "AUTH_PENDING";
    case MachineState::AiPending: return "AI_PENDING";
    case MachineState::AcceptingWaste: return "ACCEPTING_WASTE";
    case MachineState::ClosingDoor: return "CLOSING_DOOR";
    case MachineState::Classifying: return "CLASSIFYING";
    case MachineState::RotatingChute: return "ROTATING_CHUTE";
    case MachineState::TiltingPlatform: return "TILTING_PLATFORM";
    case MachineState::VerifyingDrop: return "VERIFYING_DROP";
    case MachineState::DepositPending: return "DEPOSIT_PENDING";
    case MachineState::Fault: return "FAULT";
    }
    return "UNKNOWN";
}

void debugLog(const char *message)
{
    Serial.printf("[%10lu] %s\n", static_cast<unsigned long>(millis()), message);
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
    return snprintf(
               output, 37,
               "%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-%02x%02x%02x%02x%02x%02x",
               bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5],
               bytes[6], bytes[7], bytes[8], bytes[9], bytes[10], bytes[11],
               bytes[12], bytes[13], bytes[14], bytes[15]) == 36;
}

int fillPercentage(const Compartment &compartment)
{
    if (compartment.distanceCm <= 0 ||
        compartment.emptyDistanceCm <= SMARTBIN_FULL_CM) {
        return 0;
    }
    const float ratio =
        (compartment.emptyDistanceCm - compartment.distanceCm) *
        100.0f / (compartment.emptyDistanceCm - SMARTBIN_FULL_CM);
    return constrain(static_cast<int>(lroundf(ratio)), 0, 100);
}

void showMessage(const char *first, const char *second);
void processAiLine(const char *line);

bool appendByte(uint8_t *buffer, size_t capacity, size_t &length, uint8_t value)
{
    if (length >= capacity) return false;
    buffer[length++] = value;
    return true;
}

bool appendBytes(
    uint8_t *buffer, size_t capacity, size_t &length,
    const uint8_t *data, size_t dataLength)
{
    if (dataLength > capacity - length) return false;
    memcpy(buffer + length, data, dataLength);
    length += dataLength;
    return true;
}

bool appendMqttString(uint8_t *buffer, size_t capacity, size_t &length, const char *value)
{
    if (value == nullptr) return false;
    const size_t valueLength = strlen(value);
    if (valueLength > UINT16_MAX || capacity - length < valueLength + 2) return false;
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
        if (remainingLength > 0) digit |= 0x80;
        output[count++] = digit;
    } while (remainingLength > 0 && count < 4);
    return remainingLength == 0 ? count : 0;
}

bool sendMqttPacket(uint8_t header, const uint8_t *body, size_t bodyLength)
{
    if (!websocketConnected || bodyLength > kMqttPacketCapacity - 5) return false;
    uint8_t packet[kMqttPacketCapacity];
    packet[0] = header;
    uint8_t encodedLength[4];
    const size_t encodedLengthSize = encodeRemainingLength(encodedLength, bodyLength);
    if (encodedLengthSize == 0) return false;
    size_t packetLength = 1;
    return appendBytes(packet, sizeof(packet), packetLength, encodedLength, encodedLengthSize) &&
           appendBytes(packet, sizeof(packet), packetLength, body, bodyLength) &&
           webSocket.sendBIN(packet, packetLength);
}

uint16_t reservePacketId()
{
    const uint16_t result = nextPacketId++;
    if (nextPacketId == 0) nextPacketId = 1;
    return result == 0 ? reservePacketId() : result;
}

bool sendMqttConnect()
{
    uint8_t body[512];
    size_t length = 0;
    constexpr uint8_t kConnectFlags = 0x80 | 0x40 | 0x08 | 0x04 | 0x02;
    const char willMessage[] =
        "{\"schema_version\":1,\"device_id\":\"esp1\",\"state\":\"OFFLINE\"}";
    return appendMqttString(body, sizeof(body), length, "MQTT") &&
           appendByte(body, sizeof(body), length, 4) &&
           appendByte(body, sizeof(body), length, kConnectFlags) &&
           appendByte(body, sizeof(body), length, 0) &&
           appendByte(body, sizeof(body), length, 30) &&
           appendMqttString(body, sizeof(body), length, kClientId) &&
           appendMqttString(body, sizeof(body), length, kStatusTopic) &&
           appendMqttString(body, sizeof(body), length, willMessage) &&
           appendMqttString(body, sizeof(body), length, SMARTBIN_MQTT_USERNAME) &&
           appendMqttString(body, sizeof(body), length, SMARTBIN_MQTT_PASSWORD) &&
           sendMqttPacket(0x10, body, length);
}

bool sendMqttSubscribe(const char *topic)
{
    uint8_t body[256];
    size_t length = 0;
    const uint16_t packetId = reservePacketId();
    return appendByte(body, sizeof(body), length, packetId >> 8) &&
           appendByte(body, sizeof(body), length, packetId & 0xff) &&
           appendMqttString(body, sizeof(body), length, topic) &&
           appendByte(body, sizeof(body), length, 1) &&
           sendMqttPacket(0x82, body, length);
}

bool sendMqttPublish(const char *topic, const char *payload, uint8_t qos = 1)
{
    if (!mqttConnected || topic == nullptr || payload == nullptr || qos > 1) return false;
    uint8_t body[kMqttPacketCapacity];
    size_t length = 0;
    if (!appendMqttString(body, sizeof(body), length, topic)) return false;
    if (qos == 1) {
        const uint16_t packetId = reservePacketId();
        if (!appendByte(body, sizeof(body), length, packetId >> 8) ||
            !appendByte(body, sizeof(body), length, packetId & 0xff)) return false;
    }
    const size_t payloadLength = strlen(payload);
    return appendBytes(
               body, sizeof(body), length,
               reinterpret_cast<const uint8_t *>(payload), payloadLength) &&
           sendMqttPacket(qos == 1 ? 0x32 : 0x30, body, length);
}

void setState(MachineState next)
{
    if (state == next) return;
    Serial.printf(
        "[%10lu] [STATE] %s -> %s\n",
        static_cast<unsigned long>(millis()),
        stateLabel(state),
        stateLabel(next));
    state = next;
    stateStartedMs = millis();
    lastHeartbeatMs = stateStartedMs - kHeartbeatIntervalMs;
    if (next == MachineState::RotatingChute && SMARTBIN_ENABLE_ACTUATORS) {
        const int angle = strcmp(wasteType, "ORGANIK") == 0
            ? SMARTBIN_CHUTE_ORGANIC_DEG
            : strcmp(wasteType, "ANORGANIK") == 0
                ? SMARTBIN_CHUTE_INORGANIC_DEG
                : SMARTBIN_CHUTE_RESIDU_DEG;
        chuteServo.write(angle);
    } else if (next == MachineState::TiltingPlatform && SMARTBIN_ENABLE_ACTUATORS) {
        platformServo.write(SMARTBIN_PLATFORM_TILT_DEG);
    } else if (next == MachineState::VerifyingDrop && SMARTBIN_ENABLE_ACTUATORS) {
        platformServo.write(SMARTBIN_PLATFORM_FLAT_DEG);
    }
}

const char *stateName()
{
    if (WiFi.status() != WL_CONNECTED || !mqttConnected) return "OFFLINE";
    if (state == MachineState::Fault ||
        (!SMARTBIN_ENABLE_ACTUATORS && !SMARTBIN_SIMULATION_MODE)) {
        return "GANGGUAN";
    }
    switch (state) {
    case MachineState::Idle: return "IDLE";
    case MachineState::AcceptingWaste:
    case MachineState::ClosingDoor:
    case MachineState::Classifying:
    case MachineState::RotatingChute:
    case MachineState::TiltingPlatform:
    case MachineState::VerifyingDrop:
    case MachineState::DepositPending:
    case MachineState::AuthPending:
    case MachineState::AiPending: return "SIBUK";
    default: return "GANGGUAN";
    }
}

void publishStatus()
{
    lastHeartbeatMs = millis();
    char timestamp[25];
    if (!makeTimestamp(timestamp, sizeof(timestamp))) {
        showMessage("Waktu belum siap", "NTP belum sync");
        return;
    }
    JsonDocument document;
    document["schema_version"] = 1;
    document["device_id"] = "esp1";
    document["timestamp"] = timestamp;
    document["state"] = stateName();
    document["ai_online"] = aiOnline;
    document["card_reader_online"] = cardReaderOnline;
    document["uptime_s"] = millis() / 1000;
    document["actuators_enabled"] = SMARTBIN_ENABLE_ACTUATORS;
    document["simulation_mode"] = SMARTBIN_SIMULATION_MODE;
    document["loadcell_mock"] = SMARTBIN_MOCK_LOADCELL;
    document["proximity_mock"] = SMARTBIN_MOCK_PROXIMITY;
    document["ai_mock"] = SMARTBIN_MOCK_AI;
    document["scale_calibrated"] = SMARTBIN_HX711_CALIBRATION_CONFIGURED;
    if (!SMARTBIN_ENABLE_ACTUATORS && !SMARTBIN_SIMULATION_MODE) {
        document["fault_code"] = "ACTUATORS_DISABLED";
    }
    else if (faultCode[0] != '\0') document["fault_code"] = faultCode;
    JsonObject fills = document["compartments"].to<JsonObject>();
    fills["organik_fill_pct"] = fillPercentage(compartments[0]);
    fills["anorganik_fill_pct"] = fillPercentage(compartments[1]);
    fills["residu_fill_pct"] = fillPercentage(compartments[2]);
    JsonObject distances = document["sekat_cm"].to<JsonObject>();
    distances["organik"] = compartments[0].distanceCm;
    distances["anorganik"] = compartments[1].distanceCm;
    distances["residu"] = compartments[2].distanceCm;
    String payload;
    serializeJson(document, payload);
    if (sendMqttPublish(kStatusTopic, payload.c_str())) {
        lastHeartbeatMs = millis();
        debugLog("[MQTT] ESP1 heartbeat terkirim.");
    } else {
        debugLog("[MQTT] Gagal mengirim heartbeat ESP1.");
    }
}

void publishSensor()
{
    char timestamp[25];
    if (!makeTimestamp(timestamp, sizeof(timestamp))) return;
    JsonDocument document;
    document["schema_version"] = 1;
    document["device_id"] = "esp1";
    document["timestamp"] = timestamp;
    if (scaleReady) document["weight_g"] = weightG;
    else document["weight_g"] = nullptr;
    document["metal_detected"] = metalDetected;
    document["door_closed"] = doorClosed;
    JsonObject distances = document["sekat_cm"].to<JsonObject>();
    distances["organik"] = compartments[0].distanceCm;
    distances["anorganik"] = compartments[1].distanceCm;
    distances["residu"] = compartments[2].distanceCm;
    String payload;
    serializeJson(document, payload);
    if (sendMqttPublish(kSensorTopic, payload.c_str())) {
        debugLog("[MQTT] Telemetri sensor ESP1 terkirim.");
    } else {
        debugLog("[MQTT] Gagal mengirim telemetri sensor ESP1.");
    }
}

void showMessage(const char *first, const char *second)
{
    lcd.clear();
    lcd.setCursor(0, 0);
    lcd.print(first);
    lcd.setCursor(0, 1);
    lcd.print(second);
}

void setFault(const char *code)
{
    Serial.printf(
        "[%10lu] [FAULT] %s\n",
        static_cast<unsigned long>(millis()),
        code);
    strlcpy(faultCode, code, sizeof(faultCode));
    setState(MachineState::Fault);
    showMessage("Gangguan mesin", faultCode);
}

int readDistanceCm(int trigPin, int echoPin)
{
    digitalWrite(trigPin, LOW);
    delayMicroseconds(2);
    digitalWrite(trigPin, HIGH);
    delayMicroseconds(10);
    digitalWrite(trigPin, LOW);
    const unsigned long duration = pulseIn(echoPin, HIGH, 25000);
    if (duration == 0) return 0;
    const int distance = static_cast<int>(duration / 58);
    return distance > 0 && distance <= SMARTBIN_HCSR04_MAX_VALID_CM
        ? distance
        : 0;
}

void updateCompartmentDistances()
{
    const size_t count = sizeof(compartments) / sizeof(compartments[0]);
    for (size_t index = 0; index < count; ++index) {
        compartments[index].distanceCm = readDistanceCm(
            compartments[index].trigPin,
            compartments[index].echoPin);
        if (index + 1 < count) delay(kUltrasonicQuietTimeMs);
    }
}

void updateSensors()
{
    const uint32_t now = millis();
    if (elapsed(now, lastSensorMs, kSensorIntervalMs)) {
        lastSensorMs = now;
        updateCompartmentDistances();
        metalDetected = SMARTBIN_MOCK_PROXIMITY
            ? false
            : digitalRead(kMetalSensorPin) == LOW;
        doorClosed = SMARTBIN_MOCK_DOOR_LIMIT
            ? (!doorOpenCommanded &&
               elapsed(now, doorCommandMs, SMARTBIN_MOCK_DOOR_MOVE_MS))
            : digitalRead(kDoorLimitPin) == LOW;
        if (SMARTBIN_MOCK_LOADCELL) {
            scaleReady = true;
            if (state == MachineState::AcceptingWaste && mockWasteRequested &&
                elapsed(now, stateStartedMs, SMARTBIN_MOCK_INSERT_DELAY_MS)) {
                weightG = SMARTBIN_MOCK_WEIGHT_G;
            } else if (state == MachineState::ClosingDoor ||
                       state == MachineState::Classifying ||
                       state == MachineState::RotatingChute ||
                       state == MachineState::TiltingPlatform ||
                       (state == MachineState::VerifyingDrop &&
                        !elapsed(now, stateStartedMs, SMARTBIN_MOCK_DROP_DELAY_MS))) {
                weightG = SMARTBIN_MOCK_WEIGHT_G;
            } else {
                weightG = 0;
            }
        } else {
            scaleReady = loadCell.is_ready() && SMARTBIN_HX711_CALIBRATION_CONFIGURED;
            if (scaleReady) weightG = loadCell.get_units(3);
        }
        Serial.printf(
            "[%10lu] [SENSOR] HC-SR04 cm org=%d anorg=%d residu=%d; "
            "pintu=%s; proximity=%s; loadcell=%s %.1f g\n",
            static_cast<unsigned long>(now),
            compartments[0].distanceCm,
            compartments[1].distanceCm,
            compartments[2].distanceCm,
            doorClosed ? "TUTUP" : "TERBUKA",
            SMARTBIN_MOCK_PROXIMITY
                ? "MOCK"
                : (metalDetected ? "AKTIF" : "TIDAK_AKTIF"),
            SMARTBIN_MOCK_LOADCELL ? "MOCK" : (scaleReady ? "AKTIF" : "TIDAK_SIAP"),
            weightG);
    }
    if (mqttConnected && elapsed(now, lastSensorPublishMs, kSensorPublishIntervalMs)) {
        publishSensor();
        lastSensorPublishMs = now;
    }
}

void sendAiCommand(const char *command)
{
    if (SMARTBIN_MOCK_AI) {
        Serial.printf("[SIM] AI command: %s\n", command);
        return;
    }
    Serial.println(command);
}

void requestAiPing()
{
    lastAiPingMs = millis();
    if (SMARTBIN_MOCK_AI) {
        aiOnline = true;
        debugLog("[SIM] AI ping dijawab mock.");
        processAiLine("{\"ev\":\"pong\",\"cam\":true,\"conf\":0.6}");
        return;
    }
    sendAiCommand("PING");
}

void processAiLine(const char *line)
{
    JsonDocument document;
    if (deserializeJson(document, line) != DeserializationError::Ok) return;
    const char *event = document["ev"] | "";
    if (strcmp(event, "pong") == 0) {
        aiOnline = document["cam"] | false;
        if (state == MachineState::AiPending) {
            if (!aiOnline) {
                setFault("AI_OFFLINE");
                return;
            }
            if (!SMARTBIN_ENABLE_ACTUATORS && !SMARTBIN_SIMULATION_MODE) return;
            for (const Compartment &compartment : compartments) {
                if (SMARTBIN_SKIP_FULL_CHECK) break;
                if (compartment.distanceCm <= 0 ||
                    compartment.distanceCm <= SMARTBIN_FULL_CM) {
                    setFault("SEKAT_PENUH_ATAU_SENSOR");
                    return;
                }
            }
            if (!SMARTBIN_MOCK_LOADCELL) loadCell.tare();
            if (SMARTBIN_ENABLE_ACTUATORS) {
                doorServo.write(SMARTBIN_DOOR_OPEN_DEG);
            }
            doorOpenCommanded = true;
            doorCommandMs = millis();
            setState(MachineState::AcceptingWaste);
            mockWasteRequested = SMARTBIN_MOCK_LOADCELL && SMARTBIN_MOCK_AUTO_WASTE;
            showMessage(
                SMARTBIN_MOCK_LOADCELL && !SMARTBIN_MOCK_AUTO_WASTE
                    ? "Ketik SIM_WASTE" : "Silakan setor",
                SMARTBIN_MOCK_LOADCELL && !SMARTBIN_MOCK_AUTO_WASTE
                    ? "Serial Monitor" : "Masukkan sampah");
            return;
        }
    }
    if (strcmp(event, "result") == 0 && state == MachineState::Classifying) {
        const char *klass = document["kelas"] | "residu";
        const char *reason = document["reason"] | "";
        const char *label = document["item_label"] | "";
        classificationConfidence = document["confidence"] | 0.0f;
        strlcpy(itemLabel, label, sizeof(itemLabel));
        if (strcmp(reason, "ok") != 0 ||
            classificationConfidence < kMinimumAiConfidence ||
            (strcmp(klass, "organik") != 0 &&
             strcmp(klass, "anorganik") != 0 &&
             strcmp(klass, "residu") != 0)) {
            strlcpy(wasteType, "RESIDU", sizeof(wasteType));
        } else if (metalDetected || measuredDepositWeightG > kMaximumWeightG) {
            strlcpy(wasteType, "RESIDU", sizeof(wasteType));
        } else if (strcmp(klass, "organik") == 0) {
            strlcpy(wasteType, "ORGANIK", sizeof(wasteType));
        } else if (strcmp(klass, "anorganik") == 0) {
            strlcpy(wasteType, "ANORGANIK", sizeof(wasteType));
        } else {
            strlcpy(wasteType, "RESIDU", sizeof(wasteType));
        }
        classificationReceived = true;
        Serial.printf(
            "[%10lu] [AI] Klasifikasi=%s confidence=%.2f label=%s%s\n",
            static_cast<unsigned long>(millis()),
            wasteType,
            classificationConfidence,
            itemLabel,
            SMARTBIN_MOCK_AI ? " (mock)" : "");
    }
}

void readAiSerial()
{
    static char line[256];
    static size_t length = 0;
    while (Serial.available() > 0) {
        const char value = static_cast<char>(Serial.read());
        if (value == '\r') continue;
        if (value == '\n') {
            line[length] = '\0';
            if (SMARTBIN_MOCK_LOADCELL &&
                strcmp(line, "SIM_WASTE") == 0) {
                if (state == MachineState::AcceptingWaste) {
                    mockWasteRequested = true;
                    char weightText[17];
                    snprintf(
                        weightText, sizeof(weightText), "%d g",
                        SMARTBIN_MOCK_WEIGHT_G);
                    Serial.printf(
                        "[SIM] Beban mock %d g akan diterapkan.\n",
                        SMARTBIN_MOCK_WEIGHT_G);
                    showMessage("Berat simulasi", weightText);
                } else {
                    Serial.println(
                        "[SIM] SIM_WASTE hanya berlaku setelah kartu valid.");
                }
            } else {
                processAiLine(line);
            }
            length = 0;
        } else if (length + 1 < sizeof(line)) {
            line[length++] = value;
        } else {
            length = 0;
        }
    }
}

void clearCard()
{
    memset(uidHash, 0, sizeof(uidHash));
    cardPresent = false;
    if (state != MachineState::Fault &&
        (SMARTBIN_ENABLE_ACTUATORS || SMARTBIN_SIMULATION_MODE)) {
        setState(MachineState::Idle);
        showMessage(
            SMARTBIN_SIMULATION_MODE ? "MODE SIMULASI" : "SmartBIN siap",
            "Tempelkan kartu");
    }
}

void handleCardRemoved()
{
    cardPresent = false;
    if (state == MachineState::AuthPending) {
        memset(uidHash, 0, sizeof(uidHash));
        if (SMARTBIN_ENABLE_ACTUATORS || SMARTBIN_SIMULATION_MODE) {
            setState(MachineState::Idle);
            showMessage(
                SMARTBIN_SIMULATION_MODE ? "MODE SIMULASI" : "SmartBIN siap",
                "Tempelkan kartu");
        }
    } else if (state == MachineState::Idle ||
               state == MachineState::SafeLock ||
               state == MachineState::Fault) {
        memset(uidHash, 0, sizeof(uidHash));
    }
}

void handleCardAuthResult(bool found)
{
    if (!cardPresent || state != MachineState::AuthPending) {
        debugLog("[ESP2] Hasil auth diabaikan: kartu/status sudah berubah.");
        return;
    }
    if (!found) {
        debugLog("[AUTH] Kartu tidak terdaftar di backend.");
        setFault("KARTU_TIDAK_TERDAFTAR");
        return;
    }
    debugLog("[AUTH] Kartu terautentikasi oleh backend.");
    if (!SMARTBIN_ENABLE_ACTUATORS && !SMARTBIN_SIMULATION_MODE) {
        setState(MachineState::SafeLock);
        showMessage("Aktuator nonaktif", "Uji sebelum pakai");
        return;
    }
    setState(MachineState::AiPending);
    requestAiPing();
    showMessage("Memeriksa AI", "Mohon tunggu");
}

void handleBMessage(char *line)
{
    if (strncmp(line, "E2 ", 3) == 0) {
        Serial.printf(
            "[%10lu] [ESP2] %s\n",
            static_cast<unsigned long>(millis()),
            line + 3);
    } else if (strncmp(line, "CARD_IN ", 8) == 0) {
        const char *hash = line + 8;
        if (strlen(hash) != 64) {
            Serial.printf(
                "[%10lu] [ESP2] CARD_IN rusak: panjang hash=%u, diharapkan 64.\n",
                static_cast<unsigned long>(millis()),
                static_cast<unsigned>(strlen(hash)));
            return;
        }
        strlcpy(uidHash, hash, sizeof(uidHash));
        cardPresent = true;
        debugLog("[ESP2] CARD_IN diterima melalui UART; UID/hash tidak dicetak.");
        setState(MachineState::AuthPending);
        stateStartedMs = millis();
        showMessage("Memeriksa kartu", "Mohon tunggu");
    } else if (strcmp(line, "CARD_OUT") == 0) {
        debugLog("[ESP2] CARD_OUT diterima melalui UART.");
        handleCardRemoved();
    } else if (strcmp(line, "NET 1") == 0 ||
               strcmp(line, "NET online") == 0) {
        cardReaderOnline = true;
        debugLog("[ESP2] Status koneksi MQTT/Wi-Fi online.");
    } else if (strcmp(line, "NET 0") == 0 ||
               strcmp(line, "NET offline") == 0) {
        cardReaderOnline = false;
        debugLog("[ESP2] Status koneksi MQTT/Wi-Fi offline.");
    } else if (strcmp(line, "CARD_AUTH 1") == 0) {
        debugLog("[ESP2] Hasil autentikasi: terdaftar.");
        handleCardAuthResult(true);
    } else if (strcmp(line, "CARD_AUTH 0") == 0) {
        debugLog("[ESP2] Hasil autentikasi: tidak terdaftar.");
        handleCardAuthResult(false);
    } else if (line[0] != '\0') {
        const unsigned char firstByte = static_cast<unsigned char>(line[0]);
        Serial.printf(
            "[%10lu] [UART] Baris tidak dikenal: panjang=%u byte-awal=0x%02X "
            "(isi disembunyikan).\n",
            static_cast<unsigned long>(millis()),
            static_cast<unsigned>(strlen(line)),
            firstByte);
    }
}

void readEsp2Uart()
{
    while (Serial2.available() > 0) {
        const char value = static_cast<char>(Serial2.read());
        if (value == '\r') continue;
        if (value == '\n') {
            if (uartLineOverflow) {
                debugLog("[UART] Baris ESP2 terlalu panjang; dibuang.");
            } else {
                uartLine[uartLineLength] = '\0';
                if (uartLineLength > 0) handleBMessage(uartLine);
            }
            uartLineLength = 0;
            uartLineOverflow = false;
        } else if (uartLineLength + 1 < sizeof(uartLine)) {
            if (!uartLineOverflow) uartLine[uartLineLength++] = value;
        } else {
            uartLineLength = 0;
            uartLineOverflow = true;
        }
    }
}

void processControlCommand(const char *payload)
{
    JsonDocument command;
    if (deserializeJson(command, payload) != DeserializationError::Ok) return;
    const char *name = command["command"] | "";
    if (strcmp(name, "ping") == 0) {
        publishStatus();
    } else if (strcmp(name, "reset_gangguan") == 0) {
        if ((SMARTBIN_ENABLE_ACTUATORS || SMARTBIN_SIMULATION_MODE) &&
            state == MachineState::Fault &&
            doorClosed && scaleReady && weightG <= kZeroWeightG) {
            faultCode[0] = '\0';
            setState(MachineState::Idle);
            showMessage("SmartBIN siap", "Tempelkan kartu");
        }
    } else {
        showMessage("Perintah ditolak", "Belum didukung");
    }
    publishStatus();
}

void processDepositReply(const char *payload)
{
    JsonDocument reply;
    if (deserializeJson(reply, payload) != DeserializationError::Ok) {
        debugLog("[MQTT] Balasan setoran bukan JSON valid.");
        return;
    }
    const char *replyTransactionId = reply["transaction_id"] | "";
    if (!pendingDeposit || strcmp(replyTransactionId, transactionId) != 0) {
        debugLog("[MQTT] Balasan setoran tidak cocok dengan transaksi aktif.");
        return;
    }
    depositReplyReceived = true;
    pendingDeposit = false;
    Serial.printf(
        "[%10lu] [DEPOSIT] Backend menerima transaksi; poin=%d status=%s duplikat=%s\n",
        static_cast<unsigned long>(millis()),
        reply["points"] | 0,
        reply["status"] | "unknown",
        (reply["duplicate"] | false) ? "ya" : "tidak");
    char result[17];
    snprintf(result, sizeof(result), "%d poin", reply["points"] | 0);
    showMessage("Setoran tercatat", result);
    clearCard();
}

void sendMqttAck(uint8_t packetType, uint16_t packetId)
{
    uint8_t body[] = {static_cast<uint8_t>(packetId >> 8), static_cast<uint8_t>(packetId)};
    sendMqttPacket(packetType, body, sizeof(body));
}

bool decodeRemainingLength(const uint8_t *packet, size_t packetLength, size_t &offset, size_t &remainingLength)
{
    remainingLength = 0;
    uint32_t multiplier = 1;
    for (uint8_t count = 0; count < 4; ++count) {
        if (offset >= packetLength) return false;
        const uint8_t digit = packet[offset++];
        remainingLength += (digit & 0x7f) * multiplier;
        if ((digit & 0x80) == 0) return true;
        multiplier *= 128;
    }
    return false;
}

bool readMqttString(const uint8_t *packet, size_t packetEnd, size_t &offset, char *output, size_t outputCapacity)
{
    if (offset + 2 > packetEnd) return false;
    const size_t length = (static_cast<size_t>(packet[offset]) << 8) | packet[offset + 1];
    offset += 2;
    if (length + 1 > outputCapacity || offset + length > packetEnd) return false;
    memcpy(output, packet + offset, length);
    output[length] = '\0';
    offset += length;
    return true;
}

void handleMqttPublish(uint8_t header, const uint8_t *packet, size_t packetEnd, size_t &offset)
{
    char topic[128];
    if (!readMqttString(packet, packetEnd, offset, topic, sizeof(topic))) return;
    const uint8_t qos = (header >> 1) & 0x03;
    uint16_t packetId = 0;
    if (qos == 1) {
        if (offset + 2 > packetEnd) return;
        packetId = (static_cast<uint16_t>(packet[offset]) << 8) | packet[offset + 1];
        offset += 2;
    } else if (qos > 1) {
        webSocket.disconnect();
        return;
    }
    const size_t payloadLength = packetEnd - offset;
    if (payloadLength >= 1024) {
        if (qos == 1) sendMqttAck(0x40, packetId);
        return;
    }
    char payload[1024];
    memcpy(payload, packet + offset, payloadLength);
    payload[payloadLength] = '\0';
    if (strcmp(topic, kDepositReplyTopic) == 0) processDepositReply(payload);
    else if (strcmp(topic, kControlTopic) == 0) processControlCommand(payload);
    if (qos == 1) sendMqttAck(0x40, packetId);
}

void processMqttPackets(const uint8_t *data, size_t dataLength)
{
    size_t offset = 0;
    while (offset < dataLength) {
        const uint8_t header = data[offset++];
        size_t remainingLength = 0;
        if (!decodeRemainingLength(data, dataLength, offset, remainingLength) ||
            remainingLength > dataLength - offset) return;
        const size_t packetEnd = offset + remainingLength;
        switch (header >> 4) {
        case 2:
            if (remainingLength != 2 || data[offset] != 0 || data[offset + 1] != 0) {
                mqttConnected = false;
                webSocket.disconnect();
                return;
            }
            mqttConnected = true;
            lastMqttPacketMs = millis();
            mqttPingPending = false;
            debugLog("[MQTT] ESP1 tersambung ke broker.");
            sendMqttSubscribe(kDepositReplyTopic);
            sendMqttSubscribe(kControlTopic);
            publishStatus();
            break;
        case 3:
            handleMqttPublish(header, data, packetEnd, offset);
            break;
        case 4:
            if (remainingLength != 2) return;
            break;
        case 9:
            if (remainingLength < 3) return;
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
        debugLog("[WSS] TLS/WebSocket ESP1 tersambung; kirim MQTT CONNECT.");
        if (!sendMqttConnect()) {
            debugLog("[MQTT] Gagal mengirim CONNECT ESP1.");
            webSocket.disconnect();
        }
        break;
    case WStype_DISCONNECTED:
        websocketConnected = false;
        mqttConnected = false;
        mqttPingPending = false;
        debugLog("[WSS] ESP1 terputus; menunggu reconnect.");
        break;
    case WStype_ERROR:
        debugLog("[WSS] Error koneksi TLS/WebSocket ESP1.");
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
        if (collectingWebSocketFragments) appendWebSocketFragment(payload, length, false);
        break;
    case WStype_FRAGMENT_FIN:
        if (collectingWebSocketFragments) appendWebSocketFragment(payload, length, true);
        break;
    default:
        break;
    }
}

void maintainMqttConnection()
{
    if (!mqttConnected) return;
    const uint32_t now = millis();
    if (mqttPingPending && elapsed(now, mqttPingStartedMs, kMqttPingTimeoutMs)) {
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
    WiFi.mode(WIFI_STA);
    WiFi.setAutoReconnect(true);
    debugLog("[WiFi] Memulai koneksi ESP1...");
    WiFi.begin(SMARTBIN_WIFI_SSID, SMARTBIN_WIFI_PASSWORD);
    const uint32_t started = millis();
    debugLog("[WiFi] Menghubungkan ESP1...");
    while (WiFi.status() != WL_CONNECTED && !elapsed(millis(), started, 30000)) {
        delay(250);
    }
    if (WiFi.status() == WL_CONNECTED) {
        Serial.printf(
            "[%10lu] [WiFi] ESP1 online, IP %s\n",
            static_cast<unsigned long>(millis()),
            WiFi.localIP().toString().c_str());
    } else {
        debugLog("[WiFi] ESP1 belum tersambung; reconnect aktif.");
    }
}

void synchronizeClock()
{
    configTime(0, 0, "pool.ntp.org", "time.nist.gov");
    const uint32_t started = millis();
    while (time(nullptr) < 1700000000 && !elapsed(millis(), started, 30000)) delay(250);
    debugLog(time(nullptr) >= 1700000000
        ? "[NTP] Waktu tersinkron."
        : "[NTP] Waktu belum tersinkron.");
}

void startSecureWebSocket()
{
    webSocket.onEvent(webSocketEvent);
    webSocket.setReconnectInterval(5000);
    webSocket.enableHeartbeat(15000, 3000, 2);
    webSocket.beginSslWithCA(kBrokerHost, kBrokerPort, kBrokerPath, kBrokerRootCa, "mqtt");
    debugLog("[WSS] Memulai koneksi TLS ESP1.");
}

void initializeServos()
{
#if SMARTBIN_ENABLE_ACTUATORS
    doorServo.attach(kDoorServoPin, 500, 2400);
    platformServo.attach(kPlatformServoPin, 500, 2400);
    chuteServo.attach(kChuteServoPin, 500, 2400);
    doorServo.write(SMARTBIN_DOOR_CLOSED_DEG);
    platformServo.write(SMARTBIN_PLATFORM_FLAT_DEG);
    chuteServo.write(SMARTBIN_CHUTE_RESIDU_DEG);
#endif
    if (SMARTBIN_ENABLE_ACTUATORS || SMARTBIN_SIMULATION_MODE) {
        setState(MachineState::Idle);
    }
}

void startDeposit()
{
    pendingDeposit = true;
    depositReplyReceived = false;
    lastDepositPublishMs = millis() - kDepositRetryIntervalMs;
    Serial.printf(
        "[%10lu] [DEPOSIT] Mulai transaksi type=%s weight=%d g\n",
        static_cast<unsigned long>(millis()),
        wasteType,
        static_cast<int>(lroundf(measuredDepositWeightG)));
    setState(MachineState::DepositPending);
}

void processMachine()
{
    const uint32_t now = millis();
    switch (state) {
    case MachineState::AuthPending:
        if (elapsed(now, stateStartedMs, kAuthTimeoutMs)) setFault("AUTH_TIMEOUT");
        break;
    case MachineState::AiPending:
        if (elapsed(now, lastAiPingMs, kAiTimeoutMs)) setFault("AI_TIMEOUT");
        break;
    case MachineState::AcceptingWaste:
        if (scaleReady && weightG >= kMinimumWeightG) {
            measuredDepositWeightG = weightG;
            if (SMARTBIN_ENABLE_ACTUATORS) {
                doorServo.write(SMARTBIN_DOOR_CLOSED_DEG);
            }
            doorOpenCommanded = false;
            doorCommandMs = millis();
            setState(MachineState::ClosingDoor);
            showMessage("Sampah diterima", "Menutup pintu");
        } else if (elapsed(now, stateStartedMs, kWasteTimeoutMs)) {
            setFault("WAKTU_SETOR_HABIS");
        }
        break;
    case MachineState::ClosingDoor:
        if (doorClosed) {
            if (!makeUuid(transactionId)) {
                setFault("ID_TRANSAKSI_GAGAL");
                break;
            }
            char command[56];
            snprintf(command, sizeof(command), "CLASSIFY %s", transactionId);
            sendAiCommand(command);
            classificationReceived = false;
            setState(MachineState::Classifying);
        } else if (elapsed(now, stateStartedMs, kDoorTimeoutMs)) {
            setFault("PINTU_TIDAK_TERTUTUP");
        }
        break;
    case MachineState::Classifying:
        if (SMARTBIN_MOCK_AI && !classificationReceived &&
            elapsed(now, stateStartedMs, SMARTBIN_MOCK_AI_DELAY_MS)) {
            char mockResult[160];
            snprintf(
                mockResult, sizeof(mockResult),
                "{\"ev\":\"result\",\"kelas\":\"%s\",\"confidence\":%.2f,"
                "\"reason\":\"ok\",\"item_label\":\"%s\"}",
                SMARTBIN_MOCK_WASTE_CLASS,
                static_cast<double>(SMARTBIN_MOCK_CONFIDENCE),
                SMARTBIN_MOCK_ITEM_LABEL);
            processAiLine(mockResult);
            Serial.println("[SIM] AI klasifikasi mock diterapkan.");
        }
        if (classificationReceived) {
            if (metalDetected || measuredDepositWeightG > kMaximumWeightG) {
                strlcpy(wasteType, "RESIDU", sizeof(wasteType));
            }
            setState(MachineState::RotatingChute);
        } else if (elapsed(now, stateStartedMs, kClassifyTimeoutMs)) {
            strlcpy(wasteType, "RESIDU", sizeof(wasteType));
            setState(MachineState::RotatingChute);
        }
        break;
    case MachineState::RotatingChute:
        if (elapsed(now, stateStartedMs, kChuteRotateMs)) {
            setState(MachineState::TiltingPlatform);
        }
        break;
    case MachineState::TiltingPlatform:
        if (elapsed(now, stateStartedMs, kPlatformTiltMs)) {
            setState(MachineState::VerifyingDrop);
        }
        break;
    case MachineState::VerifyingDrop:
        if (scaleReady && weightG <= kZeroWeightG) {
            if (SMARTBIN_ENABLE_ACTUATORS) {
                chuteServo.write(SMARTBIN_CHUTE_RESIDU_DEG);
            }
            startDeposit();
        } else if (elapsed(now, stateStartedMs, kDropVerifyMs)) {
            setFault("SAMPAH_TIDAK_TURUN");
        }
        break;
    case MachineState::DepositPending:
        if (depositReplyReceived) {
            clearCard();
        } else if (mqttConnected &&
                   elapsed(now, lastDepositPublishMs, kDepositRetryIntervalMs)) {
            lastDepositPublishMs = now;
            JsonDocument document;
            document["transaction_id"] = transactionId;
            document["uid_hash"] = uidHash;
            document["type"] = wasteType;
            document["item_label"] = itemLabel;
            document["weight_g"] = static_cast<int>(lroundf(measuredDepositWeightG));
            document["confidence"] = classificationConfidence;
            char timestamp[25];
            if (makeTimestamp(timestamp, sizeof(timestamp))) {
                document["timestamp"] = timestamp;
                String payload;
                serializeJson(document, payload);
                if (!sendMqttPublish(kDepositTopic, payload.c_str())) {
                    debugLog("[DEPOSIT] Publish MQTT gagal; retry 5 detik.");
                    showMessage("Setoran tertunda", "Mengulang MQTT");
                } else {
                    Serial.printf(
                        "[%10lu] [DEPOSIT] Payload transaksi dikirim ke broker; "
                        "type=%s berat=%d g\n",
                        static_cast<unsigned long>(millis()),
                        wasteType,
                        static_cast<int>(lroundf(measuredDepositWeightG)));
                }
            } else {
                debugLog("[DEPOSIT] Belum bisa publish: waktu NTP belum siap.");
                showMessage("Setoran tertunda", "NTP belum sync");
            }
        }
        break;
    default:
        break;
    }
}

void updateButtonAndIndicators()
{
    const bool pressed = digitalRead(kResetButtonPin) == LOW;
    if (pressed) {
        if (buttonPressedMs == 0) buttonPressedMs = millis();
        if (state == MachineState::Fault && elapsed(millis(), buttonPressedMs, 3000) &&
            (SMARTBIN_ENABLE_ACTUATORS || SMARTBIN_SIMULATION_MODE) &&
            doorClosed && scaleReady &&
            weightG <= kZeroWeightG) {
            faultCode[0] = '\0';
            setState(MachineState::Idle);
            buttonPressedMs = millis();
        }
    } else {
        buttonPressedMs = 0;
    }
    digitalWrite(kIdleLedPin, state == MachineState::Idle && mqttConnected);
    digitalWrite(kBusyLedPin, state != MachineState::Idle && mqttConnected);
    digitalWrite(kStripMosfetPin, state == MachineState::AcceptingWaste && SMARTBIN_ENABLE_ACTUATORS);
    if (state == MachineState::Fault && elapsed(millis(), lastBuzzerMs, 1000)) {
        tone(kBuzzerPin, 1800, 100);
        lastBuzzerMs = millis();
    }
}

void setupPins()
{
    for (const Compartment &compartment : compartments) {
        pinMode(compartment.trigPin, OUTPUT);
        pinMode(compartment.echoPin, INPUT);
        digitalWrite(compartment.trigPin, LOW);
    }
    pinMode(kMetalSensorPin, INPUT);
    pinMode(kDoorLimitPin, INPUT_PULLUP);
    pinMode(kResetButtonPin, INPUT_PULLUP);
    pinMode(kIdleLedPin, OUTPUT);
    pinMode(kBusyLedPin, OUTPUT);
    pinMode(kBuzzerPin, OUTPUT);
    pinMode(kStripMosfetPin, OUTPUT);
    digitalWrite(kIdleLedPin, LOW);
    digitalWrite(kBusyLedPin, LOW);
    digitalWrite(kBuzzerPin, LOW);
    digitalWrite(kStripMosfetPin, LOW);
}

void scanI2cBus()
{
    bool configuredAddressFound = false;
    Serial.println("[I2C] Memindai alamat...");
    for (uint8_t address = 1; address < 127; ++address) {
        Wire.beginTransmission(address);
        if (Wire.endTransmission() == 0) {
            Serial.printf("[I2C] Perangkat ditemukan: 0x%02X\n", address);
            if (address == SMARTBIN_LCD_I2C_ADDRESS) {
                configuredAddressFound = true;
            }
        }
    }
    if (!configuredAddressFound) {
        Serial.printf(
            "[LCD] Alamat 0x%02X tidak ditemukan. Coba 0x27/0x3F dan cek SDA/SCL.\n",
            SMARTBIN_LCD_I2C_ADDRESS);
    }
}

}  // namespace

void setup()
{
    Serial.begin(115200);
    Serial2.setRxBufferSize(512);
    Serial2.begin(115200, SERIAL_8N1, kUartRxPin, kUartTxPin);
    debugLog("[BOOT] SmartBIN ESP32-A mulai; Serial Monitor 115200 baud.");
    Serial.printf(
        "[%10lu] [UART] ESP2 RX GPIO%d/TX GPIO%d, 115200 baud.\n",
        static_cast<unsigned long>(millis()),
        kUartRxPin,
        kUartTxPin);
    Wire.begin(kI2cSdaPin, kI2cSclPin);
    scanI2cBus();
    lcd.init();
    lcd.backlight();
    showMessage("LCD terdeteksi?", "Cek kontras/I2C");
    delay(1000);
    setupPins();
    loadCell.begin(kLoadCellDataPin, kLoadCellClockPin);
#if SMARTBIN_HX711_CALIBRATION_CONFIGURED
    loadCell.set_scale(SMARTBIN_HX711_CALIBRATION_FACTOR);
    loadCell.tare();
#endif
    initializeServos();
    if (SMARTBIN_SIMULATION_MODE) {
        showMessage("MODE SIMULASI", "Tempelkan kartu");
        Serial.printf(
            "[SIM] Mock aktif -> load cell:%s proximity:%s AI:%s limit pintu:%s\n",
            SMARTBIN_MOCK_LOADCELL ? "ya" : "tidak",
            SMARTBIN_MOCK_PROXIMITY ? "ya" : "tidak",
            SMARTBIN_MOCK_AI ? "ya" : "tidak",
            SMARTBIN_MOCK_DOOR_LIMIT ? "ya" : "tidak");
    } else if (SMARTBIN_ENABLE_ACTUATORS) {
        showMessage("SmartBIN siap", "Tempelkan kartu");
    } else {
        showMessage("SmartBIN ESP1", "Safe lock");
    }
    connectWifi();
    if (WiFi.status() == WL_CONNECTED) synchronizeClock();
    startSecureWebSocket();
    requestAiPing();
}

void loop()
{
    webSocket.loop();
    readEsp2Uart();
    readAiSerial();
    updateSensors();
    processMachine();
    maintainMqttConnection();
    updateButtonAndIndicators();
    const uint32_t now = millis();
    if (mqttConnected && elapsed(now, lastHeartbeatMs, kHeartbeatIntervalMs)) publishStatus();
    if (elapsed(now, lastAiPingMs, kAiPingIntervalMs)) requestAiPing();
    delay(5);
}
