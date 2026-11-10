import {
  Injectable,
  Logger,
  OnModuleDestroy,
  OnModuleInit,
} from "@nestjs/common";
import { ConfigService } from "@nestjs/config";
import { MongoClient, Collection, Document } from "mongodb";
import { MachineDeviceRole } from "./entities/machine-device.entity";
import mqtt, { MqttClient } from "mqtt";
import { Observable, Subject } from "rxjs";
import { SmartbinService } from "./smartbin.service";

export interface TelemetryMessage {
  data: Document;
}

@Injectable()
export class MachineTelemetryService implements OnModuleInit, OnModuleDestroy {
  private readonly logger = new Logger(MachineTelemetryService.name);
  private mongo?: MongoClient;
  private mqtt?: MqttClient;
  private readonly events = new Subject<TelemetryMessage>();

  constructor(
    private readonly config: ConfigService,
    private readonly smartbin: SmartbinService,
  ) {}

  get stream(): Observable<TelemetryMessage> {
    return this.events.asObservable();
  }

  async onModuleInit(): Promise<void> {
    await this.connectMongo();
    await this.connectMqtt();
  }

  async onModuleDestroy(): Promise<void> {
    if (this.mqtt?.connected) await this.disconnectMqtt();
    await this.mongo?.close();
  }

  private async connectMongo(): Promise<void> {
    const uri =
      this.config.get<string>("MONGO_URI") ?? this.buildMongoUriFromConfig();
    this.mongo = new MongoClient(uri);
    await this.mongo.connect();
    await this.createIndexes();
  }

  private buildMongoUriFromConfig(): string {
    const username = this.config.getOrThrow<string>("MONGO_USERNAME");
    const password = this.config.getOrThrow<string>("MONGO_PASSWORD");
    const database = this.config.get<string>(
      "MONGO_DATABASE",
      "smartbin_realtime",
    );
    return `mongodb://${encodeURIComponent(username)}:${encodeURIComponent(password)}@mongodb:27017/${encodeURIComponent(database)}?authSource=admin`;
  }

  private database() {
    const name = this.config.get<string>("MONGO_DATABASE", "smartbin_realtime");
    return this.mongo!.db(name);
  }

  private async createIndexes(): Promise<void> {
    const db = this.database();
    const deviceIds = await this.smartbin.mqttDeviceIds();
    await Promise.all([
      ...deviceIds.flatMap((deviceId) => [
        this.eventsCollection(db, deviceId).createIndex(
          { receivedAt: -1 },
          {
            expireAfterSeconds: Number(
              this.config.get("MONGO_TELEMETRY_TTL_SECONDS", 7776000),
            ),
          },
        ),
        this.eventsCollection(db, deviceId).createIndex({
          kind: 1,
          receivedAt: -1,
        }),
        this.eventsCollection(db, deviceId).createIndex({
          topic: 1,
          receivedAt: -1,
        }),
        this.latestCollection(db, deviceId).createIndex(
          { deviceId: 1 },
          { unique: true },
        ),
        this.latestCollection(db, deviceId).createIndex({ updatedAt: -1 }),
      ]),
      db
        .collection("machine_commands")
        .createIndex({ deviceId: 1, createdAt: -1 }),
      db
        .collection("machine_commands")
        .createIndex({ commandId: 1 }, { unique: true }),
    ]);
    await this.migrateLegacyTelemetry(deviceIds);
  }

  private async migrateLegacyTelemetry(deviceIds: string[]): Promise<void> {
    const db = this.database();
    const migrationId = "split_machine_telemetry_by_device_v1";
    const migrations = db.collection<{
      _id: string;
      completedAt: Date;
    }>("machine_telemetry_migrations");
    if (await migrations.findOne({ _id: migrationId })) return;

    for (const deviceId of deviceIds) {
      const eventCursor = db
        .collection("machine_events")
        .find({ deviceId })
        .batchSize(500);
      let eventBatch: Document[] = [];
      for await (const event of eventCursor) {
        eventBatch.push(event);
        if (eventBatch.length === 500) {
          await this.copyLegacyEvents(deviceId, eventBatch);
          eventBatch = [];
        }
      }
      if (eventBatch.length > 0)
        await this.copyLegacyEvents(deviceId, eventBatch);

      const latest = await db
        .collection("machine_latest")
        .findOne({ deviceId });
      if (latest) {
        const { _id, ...latestSnapshot } = latest;
        const target = this.latestCollection(db, deviceId);
        if (!(await target.findOne({ deviceId })))
          await target.updateOne(
            { deviceId },
            { $set: latestSnapshot },
            { upsert: true },
          );
      }
    }

    await migrations.updateOne(
      { _id: migrationId },
      { $setOnInsert: { completedAt: new Date() } },
      { upsert: true },
    );
  }

  private async copyLegacyEvents(
    deviceId: string,
    events: Document[],
  ): Promise<void> {
    const target = this.eventsCollection(this.database(), deviceId);
    await target.bulkWrite(
      events.map((event) => ({
        replaceOne: {
          filter: { _id: event._id },
          replacement: event,
          upsert: true,
        },
      })),
      { ordered: true },
    );
  }

  private eventsCollection(
    db: ReturnType<MongoClient["db"]>,
    deviceId: string,
  ): Collection<Document> {
    return db.collection(`machine_events_${this.collectionSuffix(deviceId)}`);
  }

  private latestCollection(
    db: ReturnType<MongoClient["db"]>,
    deviceId: string,
  ): Collection<Document> {
    return db.collection(`machine_latest_${this.collectionSuffix(deviceId)}`);
  }

  private collectionSuffix(deviceId: string): string {
    if (!/^[a-zA-Z0-9_-]{1,80}$/.test(deviceId))
      throw new Error("Invalid MQTT device ID.");
    return deviceId;
  }

  private async connectMqtt(): Promise<void> {
    const url = this.config.get<string>("MQTT_URL");
    if (!url) return;

    const options: mqtt.IClientOptions = {
      clientId: this.config.get(
        "MQTT_CLIENT_ID",
        `smartbin-api-${process.pid}`,
      ),
      username: this.config.get<string>("MQTT_USERNAME") || undefined,
      password: this.config.get<string>("MQTT_PASSWORD") || undefined,
      protocolVersion: 4,
      reconnectPeriod: 2000,
      connectTimeout: 15_000,
      clean: true,
    };

    this.mqtt = mqtt.connect(url, options);
    this.mqtt.on("connect", () => {
      this.logger.log(JSON.stringify({ event: "mqtt.connected" }), "MQTT");
      const topic = this.config.get(
        "MQTT_SUBSCRIBE_TOPIC",
        "smartbin/+/telemetry/#",
      );
      this.mqtt?.subscribe(topic, { qos: 1 }, (error) => {
        if (error)
          this.logger.error(
            JSON.stringify({ event: "mqtt.subscribe_failed", topic }),
            error.stack,
            "MQTT",
          );
        else
          this.logger.log(
            JSON.stringify({ event: "mqtt.subscribed", topic }),
            "MQTT",
          );
      });
    });
    this.mqtt.on("error", (error) =>
      this.logger.error(
        JSON.stringify({ event: "mqtt.connection_error" }),
        error.stack,
        "MQTT",
      ),
    );
    this.mqtt.on("message", (topic, payload) => {
      void this.handleMessage(topic, payload).catch((error: unknown) => {
        this.logger.error(
          JSON.stringify({ event: "mqtt.message_failed", topic }),
          error instanceof Error ? error.stack : String(error),
          "MQTT",
        );
      });
    });
  }

  private async disconnectMqtt(): Promise<void> {
    await new Promise<void>((resolve) => {
      this.mqtt!.end(false, {}, () => resolve());
    });
  }

  private async handleMessage(topic: string, payload: Buffer): Promise<void> {
    let body: Document;
    try {
      body = JSON.parse(payload.toString("utf8"));
    } catch {
      this.logger.warn(
        JSON.stringify({ event: "mqtt.invalid_json", topic }),
        "MQTT",
      );
      return;
    }

    const parts = topic.split("/");
    if (
      parts.length !== 4 ||
      parts[0] !== "smartbin" ||
      parts[2] !== "telemetry"
    ) {
      this.logger.warn(
        JSON.stringify({ event: "mqtt.unsupported_topic", topic }),
        "MQTT",
      );
      return;
    }
    const deviceId = parts[1];
    const kind = parts[3];
    if (!/^[a-zA-Z0-9_-]{1,80}$/.test(deviceId)) {
      this.logger.warn(
        JSON.stringify({ event: "mqtt.invalid_device_id", topic }),
        "MQTT",
      );
      return;
    }
    if (!["auth", "deposit", "sensor", "status"].includes(kind)) {
      this.logger.warn(
        JSON.stringify({ event: "mqtt.unsupported_kind", deviceId, kind }),
        "MQTT",
      );
      return;
    }
    const expectedRole: MachineDeviceRole | undefined =
      kind === "auth"
        ? "CARD_READER"
        : kind === "deposit" || kind === "sensor"
          ? "CONTROLLER"
          : undefined;
    await this.smartbin.validateMqttDevice(deviceId, expectedRole);
    if (kind === "auth") {
      const requestId = body.request_id;
      const uidHash = body.uid_hash;
      if (typeof requestId !== "string" || typeof uidHash !== "string") {
        this.logger.warn(
          JSON.stringify({ event: "mqtt.invalid_auth_request", deviceId }),
          "MQTT",
        );
        return;
      }
      const account = await this.smartbin.authenticateMqttCard(uidHash);
      await this.publish(`smartbin/${deviceId}/command/auth`, {
        request_id: requestId,
        ...account,
        timestamp: new Date().toISOString(),
      });
    } else if (kind === "deposit") {
      const result = await this.smartbin.ingestMqttDeposit(deviceId, body);
      await this.publish(`smartbin/${deviceId}/command/deposit`, {
        transaction_id: result.transactionId,
        points: result.points,
        balance: result.balance,
        status: result.status,
        duplicate: result.duplicate,
        timestamp: new Date().toISOString(),
      });
    }

    const deviceTime = this.parseDate(body.timestamp);
    const receivedAt = new Date();
    const safeBody = { ...body };
    delete safeBody.uid_hash;
    const document = {
      deviceId,
      kind,
      topic,
      deviceTime,
      receivedAt,
      payload: safeBody,
    };
    const latestDocument = { ...document, updatedAt: receivedAt };

    const db = this.database();
    try {
      const event = await this.eventsCollection(db, deviceId).insertOne(
        document,
      );
      if (kind === "status") {
        await this.latestCollection(db, deviceId).updateOne(
          { deviceId },
          {
            $set: latestDocument,
            $setOnInsert: { firstSeenAt: receivedAt },
          },
          { upsert: true },
        );
      }
      this.logger.log(
        JSON.stringify({
          event: "mqtt.telemetry_persisted",
          deviceId,
          kind,
          topic,
        }),
        "MQTT",
      );
      this.events.next({
        data: { ...document, _id: event.insertedId },
      });
    } catch (error) {
      this.logger.error(
        JSON.stringify({
          event: "mqtt.telemetry_persist_failed",
          deviceId,
          kind,
          topic,
        }),
        error instanceof Error ? error.stack : String(error),
        "MQTT",
      );
    }
  }

  private parseDate(value: unknown): Date | null {
    if (typeof value !== "string") return null;
    const date = new Date(value);
    return Number.isNaN(date.getTime()) ? null : date;
  }

  async latest(deviceId?: string, limit = 100): Promise<Document[]> {
    const db = this.database();
    if (deviceId) {
      const rows = await db
        .collection(`machine_events_${this.collectionSuffix(deviceId)}`)
        .find({ deviceId })
        .sort({ receivedAt: -1 })
        .limit(limit)
        .toArray();
      return rows;
    }
    const deviceIds = await this.smartbin.mqttDeviceIds();
    const latestByDevice = await Promise.all(
      deviceIds.map((id) =>
        this.latestCollection(db, id)
          .find({ kind: "status" })
          .sort({ updatedAt: -1 })
          .limit(limit)
          .toArray(),
      ),
    );
    return latestByDevice
      .flat()
      .sort(
        (left, right) =>
          new Date(right.updatedAt as Date).getTime() -
          new Date(left.updatedAt as Date).getTime(),
      )
      .slice(0, limit);
  }

  async latestStatuses(): Promise<Document[]> {
    const db = this.database();
    const deviceIds = await this.smartbin.mqttDeviceIds();
    const latestByDevice = await Promise.all(
      deviceIds.map((deviceId) =>
        this.latestCollection(db, deviceId).find({ kind: "status" }).toArray(),
      ),
    );
    return latestByDevice.flat();
  }

  async recordStatus(
    deviceId: string,
    payload: Record<string, unknown>,
  ): Promise<void> {
    await this.smartbin.validateMqttDevice(deviceId);
    const topic = `smartbin/${deviceId}/telemetry/status`;
    const receivedAt = new Date();
    const previous = await this.latestCollection(
      this.database(),
      deviceId,
    ).findOne({ deviceId, kind: "status" });
    const previousPayload =
      previous?.payload && typeof previous.payload === "object"
        ? (previous.payload as Document)
        : {};
    const mergedPayload = { ...previousPayload, ...payload };
    for (const field of ["compartments", "sekat_cm"]) {
      const current = previousPayload[field];
      const incoming = payload[field];
      if (
        current &&
        typeof current === "object" &&
        incoming &&
        typeof incoming === "object"
      ) {
        mergedPayload[field] = {
          ...(current as Document),
          ...(incoming as Document),
        };
      }
    }
    const document = {
      deviceId,
      kind: "status",
      topic,
      deviceTime: this.parseDate(payload.timestamp),
      receivedAt,
      payload,
    };
    const latestDocument = {
      ...document,
      payload: mergedPayload,
      updatedAt: receivedAt,
    };
    const db = this.database();
    const event = await this.eventsCollection(db, deviceId).insertOne(document);
    await this.latestCollection(db, deviceId).updateOne(
      { deviceId },
      {
        $set: latestDocument,
        $setOnInsert: { firstSeenAt: receivedAt },
      },
      { upsert: true },
    );
    this.logger.log(
      JSON.stringify({
        event: "mqtt.telemetry_persisted",
        deviceId,
        kind: "status",
        topic,
        source: "http",
      }),
      "MQTT",
    );
    this.events.next({ data: { ...document, _id: event.insertedId } });
  }

  async command(
    deviceId: string,
    commandId: string,
    command: string,
  ): Promise<void> {
    if (!this.mqtt?.connected) throw new Error("MQTT broker is not connected.");
    if (!/^[a-zA-Z0-9_-]{1,80}$/.test(deviceId))
      throw new Error("Invalid MQTT device ID.");
    if (
      !["reset_gangguan", "buka_pintu", "kalibrasi", "ping"].includes(command)
    )
      throw new Error("Unsupported machine command.");
    const body = {
      command_id: commandId,
      command,
      timestamp: new Date().toISOString(),
    };
    await dbCollection(this.database(), "machine_commands").insertOne({
      deviceId,
      commandId,
      command,
      createdAt: new Date(),
      delivered: false,
    });
    await new Promise<void>((resolve, reject) => {
      this.mqtt!.publish(
        `smartbin/${deviceId}/command/control`,
        JSON.stringify(body),
        { qos: 1 },
        (error) => {
          if (error) return reject(error);
          void dbCollection(this.database(), "machine_commands")
            .updateOne(
              { commandId },
              { $set: { delivered: true, deliveredAt: new Date() } },
            )
            .then(() => resolve())
            .catch(reject);
        },
      );
    });
  }

  private async publish(
    topic: string,
    body: Record<string, unknown>,
  ): Promise<void> {
    if (!this.mqtt?.connected) throw new Error("MQTT broker is not connected.");
    await new Promise<void>((resolve, reject) => {
      this.mqtt!.publish(topic, JSON.stringify(body), { qos: 1 }, (error) => {
        if (error) return reject(error);
        resolve();
      });
    });
  }
}

function dbCollection(
  database: ReturnType<MongoClient["db"]>,
  name: string,
): Collection<Document> {
  return database.collection(name);
}
