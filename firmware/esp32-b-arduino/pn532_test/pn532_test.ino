// Sketsa diagnostik PN532 (I2C) untuk ESP32-B. Tidak memakai WiFi/MQTT.
// Upload sketsa ini sendiri, buka Serial Monitor 115200 baud.
//
// Yang dilakukan:
//   1. Cek level SDA/SCL (harus HIGH karena pull-up).
//   2. Scan I2C di beberapa pasangan pin (termasuk SDA/SCL tertukar).
//   3. Inisialisasi PN532 dan cetak versi firmware.
//   4. Loop baca kartu NFC-A; hanya panjang UID yang dicetak.
//
// Mode PN532: pastikan switch di board diset ke I2C (umumnya SEL0=ON, SEL1=OFF).

#include <Wire.h>
#include <Adafruit_PN532.h>

namespace {

struct PinPair {
    int sda;
    int scl;
    const char *label;
};

constexpr PinPair kPinPairs[] = {
    {21, 22, "SDA=21 SCL=22 (default proyek)"},
    {22, 21, "SDA=22 SCL=21 (tertukar)"},
    {25, 26, "SDA=25 SCL=26"},
    {26, 25, "SDA=26 SCL=25 (tertukar)"},
    {32, 33, "SDA=32 SCL=33"},
    {33, 32, "SDA=33 SCL=32 (tertukar)"},
};

constexpr uint8_t kPn532Address = 0x24;
constexpr int kProjectSda = 21;
constexpr int kProjectScl = 22;

Adafruit_PN532 pn532(-1, -1, &Wire);
bool pn532Ready = false;

void releaseBus(int sda, int scl)
{
    // 9 pulsa SCL + STOP untuk membebaskan slave yang menahan SDA.
    pinMode(sda, INPUT_PULLUP);
    pinMode(scl, OUTPUT);
    digitalWrite(scl, HIGH);
    for (uint8_t i = 0; i < 9; ++i) {
        digitalWrite(scl, LOW);
        delayMicroseconds(10);
        digitalWrite(scl, HIGH);
        delayMicroseconds(10);
    }
    pinMode(sda, OUTPUT);
    digitalWrite(sda, LOW);
    delayMicroseconds(10);
    digitalWrite(scl, HIGH);
    delayMicroseconds(10);
    digitalWrite(sda, HIGH);
    delayMicroseconds(10);
    pinMode(sda, INPUT_PULLUP);
    pinMode(scl, INPUT_PULLUP);
}

void printLevels(int sda, int scl)
{
    pinMode(sda, INPUT_PULLUP);
    pinMode(scl, INPUT_PULLUP);
    delay(5);
    Serial.printf(
        "    level pin: SDA(GPIO%d)=%s SCL(GPIO%d)=%s\n",
        sda, digitalRead(sda) ? "HIGH" : "LOW",
        scl, digitalRead(scl) ? "HIGH" : "LOW");
}

// Mengembalikan jumlah perangkat; menyetel foundPn532 bila 0x24 ditemukan.
int scanPair(const PinPair &pair, bool &foundPn532)
{
    Serial.printf("\n[SCAN] %s\n", pair.label);
    printLevels(pair.sda, pair.scl);
    releaseBus(pair.sda, pair.scl);
    Wire.end();
    Wire.begin(pair.sda, pair.scl);
    Wire.setClock(100000);
    int count = 0;
    for (uint8_t address = 1; address < 127; ++address) {
        Wire.beginTransmission(address);
        if (Wire.endTransmission() == 0) {
            ++count;
            Serial.printf("    perangkat di 0x%02X%s\n", address,
                          address == kPn532Address ? "  <-- PN532" : "");
            if (address == kPn532Address) foundPn532 = true;
        }
    }
    if (count == 0) Serial.println("    tidak ada perangkat.");
    return count;
}

bool startPn532()
{
    Wire.end();
    Wire.begin(kProjectSda, kProjectScl);
    Wire.setClock(100000);
    pn532.begin();
    const uint32_t version = pn532.getFirmwareVersion();
    if (version == 0) {
        Serial.println("[PN532] getFirmwareVersion gagal.");
        return false;
    }
    Serial.printf(
        "[PN532] Chip PN5%02X, firmware %u.%u\n",
        static_cast<unsigned>((version >> 24) & 0xFF),
        static_cast<unsigned>((version >> 16) & 0xFF),
        static_cast<unsigned>((version >> 8) & 0xFF));
    if (!pn532.SAMConfig()) {
        Serial.println("[PN532] SAMConfig gagal.");
        return false;
    }
    pn532.setPassiveActivationRetries(0x01);
    Serial.println("[PN532] Siap. Tempelkan kartu NFC-A ke antena.");
    return true;
}

void printSummary(bool anyDevice, bool pn532OnProjectPins)
{
    Serial.println("\n==== RINGKASAN ====");
    if (pn532OnProjectPins) {
        Serial.println("PN532 ditemukan di SDA21/SCL22. Wiring dan mode I2C benar.");
    } else if (anyDevice) {
        Serial.println("Ada perangkat I2C, tapi bukan 0x24 di pin proyek.");
        Serial.println("Cek pasangan pin yang menemukan perangkat di atas.");
    } else {
        Serial.println("Tidak ada perangkat I2C sama sekali di semua pasangan pin.");
        Serial.println("Cek berurutan:");
        Serial.println(" 1. LED daya PN532 menyala? Ukur VCC (3.3V/5V sesuai board).");
        Serial.println(" 2. GND PN532 tersambung ke GND ESP32.");
        Serial.println(" 3. Switch mode board PN532 = I2C (SEL0=ON, SEL1=OFF).");
        Serial.println(" 4. Kabel SDA/SCL tidak putus; coba ganti kabelnya.");
        Serial.println(" 5. Bila level pin LOW: kemungkinan short atau modul rusak.");
    }
}

}  // namespace

void setup()
{
    Serial.begin(115200);
    delay(1500);
    Serial.println("\n=== Diagnostik PN532 (I2C) ===");

    bool pn532OnProjectPins = false;
    bool anyDevice = false;
    for (const PinPair &pair : kPinPairs) {
        bool foundPn532 = false;
        const int count = scanPair(pair, foundPn532);
        if (count > 0) anyDevice = true;
        if (foundPn532 && pair.sda == kProjectSda && pair.scl == kProjectScl) {
            pn532OnProjectPins = true;
        }
    }
    printSummary(anyDevice, pn532OnProjectPins);

    if (pn532OnProjectPins) {
        Serial.println();
        pn532Ready = startPn532();
    }
}

void loop()
{
    static uint32_t lastRetryMs = 0;
    static uint32_t lastWaitLogMs = 0;

    if (!pn532Ready) {
        if (millis() - lastRetryMs >= 5000) {
            lastRetryMs = millis();
            Serial.println("[PN532] Belum ditemukan; scan ulang dengan pin proyek...");
            releaseBus(kProjectSda, kProjectScl);
            bool found = false;
            scanPair({kProjectSda, kProjectScl, "retry SDA=21 SCL=22"}, found);
            if (found) pn532Ready = startPn532();
        }
        return;
    }

    uint8_t uid[10];
    uint8_t uidLength = 0;
    if (pn532.readPassiveTargetID(PN532_MIFARE_ISO14443A, uid, &uidLength, 600)) {
        Serial.printf("[KARTU] Terbaca; panjang UID=%u byte.\n", uidLength);
        delay(1000);
    } else if (millis() - lastWaitLogMs >= 3000) {
        lastWaitLogMs = millis();
        Serial.println("[KARTU] Menunggu kartu...");
    }
}
