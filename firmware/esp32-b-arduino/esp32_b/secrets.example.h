#pragma once

#define SMARTBIN_WIFI_SSID "your-wifi-ssid"
#define SMARTBIN_WIFI_PASSWORD "your-wifi-password"
#define SMARTBIN_MQTT_USERNAME "esp2"
#define SMARTBIN_MQTT_PASSWORD "your-esp2-mqtt-password"
#define SMARTBIN_CARD_HMAC_SECRET "same-value-as-backend-CARD_HMAC_SECRET"

// Opsional, sementara: lewati PN532 memakai UID kartu terdaftar (hex, tanpa spasi).
// #define SMARTBIN_MOCK_CARD 1
// #define SMARTBIN_MOCK_CARD_UID_HEX "04A1B2C3"
// Atau langsung uid_hash (64 hex) kartu terdaftar; menggantikan UID di atas:
// #define SMARTBIN_MOCK_CARD_HASH "0000000000000000000000000000000000000000000000000000000000000000"
