import { ConfigService } from "@nestjs/config";
import { JwtService } from "@nestjs/jwt";
import { DataSource, Repository } from "typeorm";
import { CardEntity } from "./entities/card.entity";
import { DepositEntity } from "./entities/deposit.entity";
import { MachineEntity } from "./entities/machine.entity";
import { MachineDeviceEntity } from "./entities/machine-device.entity";
import { NotificationEntity } from "./entities/notification.entity";
import { PointLedgerEntity } from "./entities/point-ledger.entity";
import { RateEntity } from "./entities/rate.entity";
import { RefreshSessionEntity } from "./entities/refresh-session.entity";
import { UserEntity } from "./entities/user.entity";
import { CaptureStorageService } from "./capture-storage.service";
import { SmartbinService } from "./smartbin.service";

describe("SmartbinService token response", () => {
  it("returns both device roles while preserving the controller deviceId", async () => {
    const machines = {
      find: jest.fn().mockResolvedValue([
        {
          id: "machine-1",
          code: "bin-01",
          name: "SmartBIN Unit #01",
          location: "Lobby",
          devices: [
            { deviceId: "esp2", role: "CARD_READER" },
            { deviceId: "esp1", role: "CONTROLLER" },
          ],
        },
      ]),
    };
    const service = new SmartbinService(
      {} as Repository<UserEntity>,
      {} as Repository<CardEntity>,
      {} as Repository<DepositEntity>,
      {} as Repository<PointLedgerEntity>,
      machines as unknown as Repository<MachineEntity>,
      {} as Repository<MachineDeviceEntity>,
      {} as Repository<RateEntity>,
      {} as Repository<NotificationEntity>,
      {} as Repository<RefreshSessionEntity>,
      {} as DataSource,
      {} as JwtService,
      new ConfigService(),
      {} as CaptureStorageService,
      {} as never,
    );

    await expect(service.machines()).resolves.toEqual([
      {
        id: "machine-1",
        code: "bin-01",
        deviceId: "esp1",
        devices: [
          { deviceId: "esp2", role: "card_reader" },
          { deviceId: "esp1", role: "controller" },
        ],
        name: "SmartBIN Unit #01",
        location: "Lobby",
      },
    ]);
  });

  it("rejects MQTT messages from a device with the wrong registered role", async () => {
    const machineDevices = {
      findOneBy: jest
        .fn()
        .mockResolvedValue({ deviceId: "esp1", role: "CONTROLLER" }),
    };
    const service = new SmartbinService(
      {} as Repository<UserEntity>,
      {} as Repository<CardEntity>,
      {} as Repository<DepositEntity>,
      {} as Repository<PointLedgerEntity>,
      {} as Repository<MachineEntity>,
      machineDevices as unknown as Repository<MachineDeviceEntity>,
      {} as Repository<RateEntity>,
      {} as Repository<NotificationEntity>,
      {} as Repository<RefreshSessionEntity>,
      {} as DataSource,
      {} as JwtService,
      new ConfigService(),
      {} as CaptureStorageService,
      {} as never,
    );

    await expect(
      service.validateMqttDevice("esp1", "CARD_READER"),
    ).rejects.toThrow("not provisioned for role CARD_READER");
  });

  it("returns all admin deposits, including unlinked cards and residu", async () => {
    const deposits = {
      find: jest.fn().mockResolvedValue([
        {
          transactionId: "unlinked-test",
          userId: null,
          machine: { name: "SmartBIN Unit #01" },
          machineId: "machine-1",
          type: "RESIDU",
          weightG: 500,
          points: 0,
          deviceTime: new Date("2026-10-31T12:00:00.000Z"),
        },
      ]),
    };
    const service = new SmartbinService(
      {} as Repository<UserEntity>,
      {} as Repository<CardEntity>,
      deposits as unknown as Repository<DepositEntity>,
      {} as Repository<PointLedgerEntity>,
      {} as Repository<MachineEntity>,
      {} as Repository<MachineDeviceEntity>,
      {} as Repository<RateEntity>,
      {} as Repository<NotificationEntity>,
      {} as Repository<RefreshSessionEntity>,
      {} as DataSource,
      {} as JwtService,
      new ConfigService(),
      {} as CaptureStorageService,
      {} as never,
    );

    await expect(service.adminHistory({ limit: 500 })).resolves.toEqual([
      {
        id: "unlinked-test",
        userId: "-",
        userName: "Pengguna tidak diketahui",
        machine: "SmartBIN Unit #01",
        type: "Residu",
        weightKg: 0.5,
        points: 0,
        time: "2026-10-31T12:00:00.000Z",
      },
    ]);
    expect(deposits.find).toHaveBeenCalledWith({
      relations: { machine: true, user: true },
      where: undefined,
      order: { deviceTime: "DESC" },
      take: 500,
    });
  });

  it("includes the linked card when login or refresh issues tokens", async () => {
    const linkedAt = new Date("2026-10-31T12:00:00.000Z");
    const card = {
      userId: "user-1",
      uidHash: "a".repeat(60) + "9abc",
      linkedAt,
    } as CardEntity;
    const cards = {
      findOneBy: jest.fn().mockResolvedValue(card),
    };
    const sessions = {
      create: jest.fn((session) => session),
      save: jest.fn().mockResolvedValue(undefined),
    };
    const jwt = { signAsync: jest.fn().mockResolvedValue("access-token") };
    const config = new ConfigService();
    const configGet = jest.spyOn(config, "get").mockReturnValue(30);
    jest.spyOn(config, "getOrThrow").mockReturnValue("test-secret" as never);
    const service = new SmartbinService(
      {} as Repository<UserEntity>,
      cards as unknown as Repository<CardEntity>,
      {} as Repository<DepositEntity>,
      {} as Repository<PointLedgerEntity>,
      {} as Repository<MachineEntity>,
      {} as Repository<MachineDeviceEntity>,
      {} as Repository<RateEntity>,
      {} as Repository<NotificationEntity>,
      sessions as unknown as Repository<RefreshSessionEntity>,
      {} as DataSource,
      jwt as unknown as JwtService,
      config,
      {} as CaptureStorageService,
      {} as never,
    );
    const user = {
      id: "user-1",
      name: "Test User",
      email: "test@example.com",
      role: "user",
    } as UserEntity;

    const result = (await service["issueTokens"](user)) as {
      user: { card: { linkedAt: string; uidHashSuffix: string } | null };
    };

    expect(cards.findOneBy).toHaveBeenCalledWith({ userId: "user-1" });
    expect(result.user.card).toEqual({
      linkedAt: linkedAt.toISOString(),
      uidHashSuffix: "9abc",
    });
    expect(configGet).toHaveBeenCalledWith("JWT_REFRESH_DAYS", 30);
  });
});
