CREATE TABLE IF NOT EXISTS machine_devices (
  device_id VARCHAR(80) NOT NULL,
  machine_id VARCHAR(36) NOT NULL,
  role ENUM('CONTROLLER', 'CARD_READER') NOT NULL,
  created_at DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  PRIMARY KEY (device_id),
  UNIQUE KEY uq_machine_devices_machine_role (machine_id, role),
  CONSTRAINT fk_machine_devices_machine
    FOREIGN KEY (machine_id) REFERENCES machines (id) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

INSERT INTO machine_devices (device_id, machine_id, role)
SELECT 'esp1', id, 'CONTROLLER'
FROM machines
WHERE code = 'bin-01'
ON DUPLICATE KEY UPDATE machine_id = VALUES(machine_id), role = VALUES(role);

INSERT INTO machine_devices (device_id, machine_id, role)
SELECT 'esp2', id, 'CARD_READER'
FROM machines
WHERE code = 'bin-01'
ON DUPLICATE KEY UPDATE machine_id = VALUES(machine_id), role = VALUES(role);
