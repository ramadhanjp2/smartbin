import { ConfigService } from "@nestjs/config";
import { MongoClient, ObjectId } from "mongodb";
import { SmartbinService } from "./smartbin.service";
import { MachineTelemetryService } from "./machine-telemetry.service";

describe("MachineTelemetryService", () => {
  it("builds a MongoDB URI from mounted credentials when no URI is configured", () => {
    const service = new MachineTelemetryService(
      new ConfigService({
        MONGO_USERNAME: "smart bin",
        MONGO_PASSWORD: "pa:ss/word",
        MONGO_DATABASE: "smartbin_realtime",
      }),
      {} as unknown as SmartbinService,
    );

    expect(service["buildMongoUriFromConfig"]()).toBe(
      "mongodb://smart%20bin:pa%3Ass%2Fword@mongodb:27017/smartbin_realtime?authSource=admin",
    );
  });

  it("does not include the inserted event _id in the machine snapshot update", async () => {
    const insertedId = new ObjectId();
    const updateOne = jest.fn().mockResolvedValue({ acknowledged: true });
    const machineLatest = { updateOne };
    const machineEvents = {
      insertOne: jest.fn(async (document: Record<string, unknown>) => {
        document._id = insertedId;
        return { acknowledged: true, insertedId };
      }),
    };
    const database = {
      collection: jest.fn((name: string) =>
        name === "machine_events_esp1" ? machineEvents : machineLatest,
      ),
    };
    const mongo = { db: jest.fn(() => database) };
    const smartbin = {
      validateMqttDevice: jest.fn().mockResolvedValue(undefined),
    };
    const service = new MachineTelemetryService(
      new ConfigService(),
      smartbin as unknown as SmartbinService,
    );
    service["mongo"] = mongo as unknown as MongoClient;

    await service["handleMessage"](
      "smartbin/esp1/telemetry/status",
      Buffer.from('{"timestamp":"2026-10-31T09:30:00Z","state":"IDLE"}'),
    );

    const update = updateOne.mock.calls[0][1] as {
      $set: Record<string, unknown>;
    };
    expect(update.$set).not.toHaveProperty("_id");
    expect(update.$set).toHaveProperty("deviceId", "esp1");
    expect(machineEvents.insertOne).toHaveBeenCalledTimes(1);
    expect(database.collection).toHaveBeenCalledWith("machine_events_esp1");
    expect(database.collection).toHaveBeenCalledWith("machine_latest_esp1");
    expect(smartbin.validateMqttDevice).toHaveBeenCalledWith("esp1", undefined);
  });

  it("does not let non-status telemetry overwrite the latest machine snapshot", async () => {
    const validateMqttDevice = jest.fn().mockResolvedValue(undefined);
    const updateOne = jest.fn();
    const machineEvents = {
      insertOne: jest.fn().mockResolvedValue({
        acknowledged: true,
        insertedId: new ObjectId(),
      }),
    };
    const database = {
      collection: jest.fn((name: string) =>
        name === "machine_events_esp1"
          ? machineEvents
          : { updateOne, findOne: jest.fn() },
      ),
    };
    const service = new MachineTelemetryService(new ConfigService(), {
      validateMqttDevice,
    } as unknown as SmartbinService);
    service["mongo"] = {
      db: jest.fn(() => database),
    } as unknown as MongoClient;

    await service["handleMessage"](
      "smartbin/esp1/telemetry/sensor",
      Buffer.from('{"timestamp":"2026-10-31T09:30:00Z","distance_cm":48}'),
    );

    expect(machineEvents.insertOne).toHaveBeenCalledTimes(1);
    expect(updateOne).not.toHaveBeenCalled();
    expect(database.collection).toHaveBeenCalledWith("machine_events_esp1");
    expect(validateMqttDevice).toHaveBeenCalledWith("esp1", "CONTROLLER");
  });

  it("writes ESP2 status to its own event and latest collections", async () => {
    const collectionNames: string[] = [];
    const events = {
      insertOne: jest.fn().mockResolvedValue({ insertedId: new ObjectId() }),
    };
    const latest = {
      updateOne: jest.fn().mockResolvedValue({ acknowledged: true }),
    };
    const database = {
      collection: jest.fn((name: string) => {
        collectionNames.push(name);
        return name === "machine_events_esp2" ? events : latest;
      }),
    };
    const service = new MachineTelemetryService(new ConfigService(), {
      validateMqttDevice: jest.fn().mockResolvedValue(undefined),
    } as unknown as SmartbinService);
    service["mongo"] = {
      db: jest.fn(() => database),
    } as unknown as MongoClient;

    await service["handleMessage"](
      "smartbin/esp2/telemetry/status",
      Buffer.from(
        '{"timestamp":"2026-10-31T09:30:00Z","state":"IDLE","pn532_online":true}',
      ),
    );

    expect(collectionNames).toContain("machine_events_esp2");
    expect(collectionNames).toContain("machine_latest_esp2");
    expect(events.insertOne).toHaveBeenCalledTimes(1);
    expect(latest.updateOne).toHaveBeenCalledTimes(1);
  });

  it("requires the card-reader role for card authentication messages", async () => {
    const validateMqttDevice = jest
      .fn()
      .mockRejectedValue(new Error("Wrong device role"));
    const service = new MachineTelemetryService(new ConfigService(), {
      validateMqttDevice,
    } as unknown as SmartbinService);

    await expect(
      service["handleMessage"](
        "smartbin/esp2/telemetry/auth",
        Buffer.from('{"request_id":"request-1","uid_hash":"hash"}'),
      ),
    ).rejects.toThrow("Wrong device role");
    expect(validateMqttDevice).toHaveBeenCalledWith("esp2", "CARD_READER");
  });
});
