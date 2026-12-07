import {
  ConflictException,
  BadRequestException,
  ForbiddenException,
  Injectable,
  Logger,
  NotFoundException,
  OnModuleDestroy,
  OnModuleInit,
  UnauthorizedException,
} from "@nestjs/common";
import { ConfigService } from "@nestjs/config";
import { JwtService } from "@nestjs/jwt";
import { InjectRepository } from "@nestjs/typeorm";
import * as bcrypt from "bcrypt";
import { createHmac, randomBytes, timingSafeEqual } from "node:crypto";
import {
  DataSource,
  EntityManager,
  In,
  IsNull,
  LessThan,
  MoreThan,
  MoreThanOrEqual,
  Repository,
  SelectQueryBuilder,
} from "typeorm";
import { CardEntity } from "./entities/card.entity";
import { DepositEntity } from "./entities/deposit.entity";
import { MachineEntity } from "./entities/machine.entity";
import {
  MachineDeviceEntity,
  MachineDeviceRole,
} from "./entities/machine-device.entity";
import { NotificationEntity } from "./entities/notification.entity";
import { PointLedgerEntity } from "./entities/point-ledger.entity";
import { RateEntity } from "./entities/rate.entity";
import { RefreshSessionEntity } from "./entities/refresh-session.entity";
import { UserEntity, UserRole } from "./entities/user.entity";
import { calculatePoints } from "./points";
import { CaptureStorageService } from "./capture-storage.service";
import { PushNotificationService } from "./push-notification.service";
import {
  AdminHistoryQueryDto,
  DeleteHistoryDto,
  DepositQueryDto,
  DepositStatsQueryDto,
  IngestDepositDto,
  LoginDto,
  RegisterDto,
  UpdateMeDto,
  UpdateRatesDto,
  CreateAdminUserDto,
  UpdateAdminUserDto,
  UpdateMachineDto,
} from "./dto";

const RATES_CACHE_MS = 30_000;
const SESSION_PURGE_INTERVAL_MS = 6 * 60 * 60_000;
const REVOKED_SESSION_RETENTION_MS = 7 * 24 * 60 * 60_000;

@Injectable()
export class SmartbinService implements OnModuleInit, OnModuleDestroy {
  private readonly logger = new Logger(SmartbinService.name);
  private readonly failures = new Map<
    string,
    { count: number; until: number }
  >();
  private ratesCache?: { row: RateEntity; expiresAt: number };
  private purgeTimer?: NodeJS.Timeout;

  constructor(
    @InjectRepository(UserEntity)
    private readonly users: Repository<UserEntity>,
    @InjectRepository(CardEntity)
    private readonly cards: Repository<CardEntity>,
    @InjectRepository(DepositEntity)
    private readonly depositsRepo: Repository<DepositEntity>,
    @InjectRepository(PointLedgerEntity)
    private readonly ledger: Repository<PointLedgerEntity>,
    @InjectRepository(MachineEntity)
    private readonly machinesRepo: Repository<MachineEntity>,
    @InjectRepository(MachineDeviceEntity)
    private readonly machineDevicesRepo: Repository<MachineDeviceEntity>,
    @InjectRepository(RateEntity)
    private readonly ratesRepo: Repository<RateEntity>,
    @InjectRepository(NotificationEntity)
    private readonly notificationsRepo: Repository<NotificationEntity>,
    @InjectRepository(RefreshSessionEntity)
    private readonly sessions: Repository<RefreshSessionEntity>,
    private readonly dataSource: DataSource,
    private readonly jwt: JwtService,
    private readonly config: ConfigService,
    private readonly captures: CaptureStorageService,
    private readonly pushNotifications: PushNotificationService,
  ) {}

  async onModuleInit(): Promise<void> {
    const existing = await this.machinesRepo.findOne({
      where: { code: "bin-01" },
    });
    if (!existing) {
      await this.machinesRepo.save(
        this.machinesRepo.create({
          code: "bin-01",
          name: "SmartBIN Unit #01",
          location: "Lokasi pemasangan",
        }),
      );
    }
    void this.purgeSessions();
    this.purgeTimer = setInterval(
      () => void this.purgeSessions(),
      SESSION_PURGE_INTERVAL_MS,
    );
    this.purgeTimer.unref();
  }

  async registerPushDevice(
    userId: string,
    token: string,
  ): Promise<{ success: true }> {
    await this.pushNotifications.registerDevice(userId, token);
    return { success: true };
  }

  async unregisterPushDevice(
    userId: string,
    token: string,
  ): Promise<{ success: true }> {
    await this.pushNotifications.unregisterDevice(userId, token);
    return { success: true };
  }

  onModuleDestroy(): void {
    if (this.purgeTimer) clearInterval(this.purgeTimer);
  }

  /** Menghapus sesi kedaluwarsa dan sesi yang sudah lama dicabut agar tabel tidak tumbuh tanpa batas. */
  async purgeSessions(): Promise<void> {
    try {
      await this.sessions.delete({ expiresAt: LessThan(new Date()) });
      await this.sessions.delete({
        revokedAt: LessThan(
          new Date(Date.now() - REVOKED_SESSION_RETENTION_MS),
        ),
      });
    } catch (error) {
      this.logger.error(
        JSON.stringify({ event: "sessions.purge_failed" }),
        error instanceof Error ? error.stack : String(error),
      );
    }
  }

  async register(dto: RegisterDto): Promise<unknown> {
    const nikHash = this.nikHash(dto.nik);
    const email = dto.email.trim().toLowerCase();
    const exists = await this.users.findOne({
      where: [{ nikHash }, { email }],
    });
    if (exists)
      throw new ConflictException({
        code: "ACCOUNT_EXISTS",
        message: "NIK atau email sudah terdaftar.",
      });
    const user = this.users.create({
      nikHash,
      email,
      name: dto.name.trim(),
      passwordHash: await bcrypt.hash(dto.password, 12),
      role: "user",
    });
    await this.users.save(user);
    return this.issueTokens(user);
  }

  async login(dto: LoginDto): Promise<unknown> {
    const rawIdentifier = dto.identifier.trim();
    const isEmail = rawIdentifier.includes("@");
    const isNik = /^\d{16}$/.test(rawIdentifier);
    const identifier = isEmail
      ? rawIdentifier.toLowerCase()
      : rawIdentifier.toUpperCase();
    const lookupIdentifier = isNik ? this.nikHash(rawIdentifier) : identifier;
    const failureKey = isNik ? lookupIdentifier : identifier;
    const storedAttempt = this.failures.get(failureKey);
    if (storedAttempt && storedAttempt.until > Date.now()) {
      throw new UnauthorizedException({
        code: "LOGIN_LOCKED",
        message: "Terlalu banyak percobaan. Coba lagi beberapa menit.",
      });
    }
    const attempt =
      storedAttempt?.until && storedAttempt.until <= Date.now()
        ? undefined
        : storedAttempt;
    if (storedAttempt?.until && storedAttempt.until <= Date.now())
      this.failures.delete(failureKey);

    const user = await this.users
      .createQueryBuilder("user")
      .addSelect("user.passwordHash")
      .where("user.email = :identifier OR user.nikHash = :nikHash", {
        identifier,
        nikHash: isNik ? lookupIdentifier : "",
      })
      .getOne();
    const valid = user
      ? await bcrypt.compare(dto.password, user.passwordHash)
      : false;
    if (!user || !valid) {
      const count = (attempt?.count ?? 0) + 1;
      const max = Number(this.config.get("LOGIN_MAX_ATTEMPTS", 3));
      this.failures.set(failureKey, {
        count,
        until: count >= max ? Date.now() + 5 * 60_000 : 0,
      });
      throw new UnauthorizedException({
        code: "INVALID_CREDENTIALS",
        message: "NIK/email atau kata sandi salah.",
      });
    }
    if (!user.active) {
      throw new UnauthorizedException({
        code: "ACCOUNT_INACTIVE",
        message: "Akun dinonaktifkan. Hubungi administrator.",
      });
    }
    this.failures.delete(failureKey);
    return this.issueTokens(user);
  }

  async refresh(refreshToken: string): Promise<unknown> {
    const tokenHash = this.hashToken(refreshToken);
    const session = await this.sessions.findOne({ where: { tokenHash } });
    if (!session || session.revokedAt || session.expiresAt <= new Date()) {
      throw new UnauthorizedException({
        code: "INVALID_REFRESH_TOKEN",
        message: "Sesi berakhir. Silakan masuk kembali.",
      });
    }
    const user = await this.users.findOneBy({ id: session.userId });
    if (!user || !user.active)
      throw new UnauthorizedException({
        code: "INVALID_REFRESH_TOKEN",
        message: "Sesi berakhir. Silakan masuk kembali.",
      });
    const revoked = await this.sessions.update(
      { id: session.id, revokedAt: IsNull(), expiresAt: MoreThan(new Date()) },
      { revokedAt: new Date() },
    );
    if (!revoked.affected) {
      throw new UnauthorizedException({
        code: "INVALID_REFRESH_TOKEN",
        message: "Sesi berakhir. Silakan masuk kembali.",
      });
    }
    return this.issueTokens(user);
  }

  async logout(refreshToken: string): Promise<{ success: true }> {
    await this.sessions.update(
      { tokenHash: this.hashToken(refreshToken) },
      { revokedAt: new Date() },
    );
    return { success: true };
  }

  async me(userId: string): Promise<unknown> {
    const user = await this.users.findOne({
      where: { id: userId },
      relations: { card: true },
    });
    if (!user)
      throw new NotFoundException({
        code: "USER_NOT_FOUND",
        message: "Akun tidak ditemukan.",
      });
    return this.publicUser(user);
  }

  async updateMe(userId: string, dto: UpdateMeDto): Promise<unknown> {
    if (dto.newPassword && !dto.oldPassword) {
      throw new ConflictException({
        code: "OLD_PASSWORD_REQUIRED",
        message: "Kata sandi lama wajib diisi.",
      });
    }
    const user = await this.users
      .createQueryBuilder("user")
      .addSelect("user.passwordHash")
      .where("user.id = :userId", { userId })
      .getOne();
    if (!user)
      throw new NotFoundException({
        code: "USER_NOT_FOUND",
        message: "Akun tidak ditemukan.",
      });
    if (dto.newPassword) {
      if (!(await bcrypt.compare(dto.oldPassword!, user.passwordHash))) {
        throw new UnauthorizedException({
          code: "INVALID_PASSWORD",
          message: "Kata sandi lama tidak sesuai.",
        });
      }
      user.passwordHash = await bcrypt.hash(dto.newPassword, 12);
      await this.sessions.update({ userId }, { revokedAt: new Date() });
    }
    if (dto.name) user.name = dto.name.trim();
    await this.users.save(user);
    return this.me(userId);
  }

  async linkCard(userId: string, uid: string): Promise<unknown> {
    const uidHash = this.cardHash(uid);
    const existing = await this.cards.findOneBy({ uidHash });
    if (existing && existing.userId !== userId) {
      throw new ConflictException({
        code: "CARD_ALREADY_LINKED",
        message: "KTP sudah ditautkan ke akun lain.",
      });
    }
    let creditedPoints = 0;
    let creditedDeposits = 0;
    await this.dataSource.transaction(async (manager) => {
      const cards = manager.getRepository(CardEntity);
      const current = await cards.findOneBy({ userId });
      if (current?.uidHash === uidHash) return;
      if (current) await cards.remove(current);
      await cards.save(cards.create({ userId, uidHash }));

      const deposits = manager.getRepository(DepositEntity);
      const held = await deposits.find({
        where: { uidHash, status: "HELD" },
        order: { receivedAt: "ASC" },
      });
      creditedDeposits = held.length;
      if (!held.length) return;
      creditedPoints = held.reduce((sum, deposit) => sum + deposit.points, 0);
      await deposits.update(
        { id: In(held.map((deposit) => deposit.id)) },
        { userId, status: "CREDITED" },
      );
      const ledger = manager.getRepository(PointLedgerEntity);
      await ledger.save(
        ledger.create(
          held.map((deposit) => ({
            userId,
            delta: deposit.points,
            reason: "DEPOSIT" as const,
            referenceId: deposit.transactionId,
          })),
        ),
      );
      const notifications = manager.getRepository(NotificationEntity);
      await notifications.save(
        notifications.create({
          userId,
          kind: "deposit",
          title: "Setoran tertahan dikreditkan",
          body: `${held.length} setoran tertahan senilai ${creditedPoints} poin telah ditambahkan ke saldo Anda.`,
          referenceId: held.length === 1 ? held[0].transactionId : null,
        }),
      );
    });
    if (creditedDeposits > 0) {
      void this.pushNotifications.sendToUser(userId, {
        kind: "deposit",
        title: "Setoran tertahan dikreditkan",
        body: `${creditedDeposits} setoran tertahan senilai ${creditedPoints} poin telah ditambahkan ke saldo Anda.`,
      });
    }
    return { linked: true, creditedPoints, creditedDeposits };
  }

  async unlinkCard(
    userId: string,
    password: string,
  ): Promise<{ success: true }> {
    const user = await this.users
      .createQueryBuilder("user")
      .addSelect("user.passwordHash")
      .where("user.id = :userId", { userId })
      .getOne();
    if (!user || !(await bcrypt.compare(password, user.passwordHash))) {
      throw new UnauthorizedException({
        code: "INVALID_PASSWORD",
        message: "Kata sandi tidak sesuai.",
      });
    }
    await this.cards.delete({ userId });
    return { success: true };
  }

  async pointsSummary(userId: string): Promise<unknown> {
    const start = new Date();
    start.setUTCDate(1);
    start.setUTCHours(0, 0, 0, 0);
    const [balance, held, monthRows] = await Promise.all([
      this.balanceOf(userId),
      this.depositsRepo
        .createQueryBuilder("deposit")
        .select("COALESCE(SUM(deposit.points), 0)", "points")
        .addSelect("COUNT(*)", "count")
        .where("deposit.userId = :userId", { userId })
        .andWhere("deposit.status = :status", { status: "HELD" })
        .getRawOne<{ points: string; count: string }>(),
      this.depositsRepo
        .createQueryBuilder("deposit")
        .select("deposit.type", "type")
        .addSelect("COUNT(*)", "count")
        .addSelect("COALESCE(SUM(deposit.weightG), 0)", "weightG")
        .addSelect("COALESCE(SUM(deposit.points), 0)", "points")
        .where("deposit.userId = :userId", { userId })
        .andWhere("deposit.status = :status", { status: "CREDITED" })
        .andWhere("deposit.deviceTime >= :start", { start })
        .groupBy("deposit.type")
        .getRawMany<{
          type: "ORGANIK" | "ANORGANIK" | "RESIDU";
          count: string;
          weightG: string;
          points: string;
        }>(),
    ]);
    const byType = (type: "ORGANIK" | "ANORGANIK" | "RESIDU") => {
      const row = monthRows.find((item) => item.type === type);
      return {
        count: Number(row?.count ?? 0),
        weightG: Number(row?.weightG ?? 0),
        points: Number(row?.points ?? 0),
      };
    };
    const organic = byType("ORGANIK");
    const inorganic = byType("ANORGANIK");
    const residu = byType("RESIDU");
    return {
      balance,
      heldPoints: Number(held?.points ?? 0),
      heldDeposits: Number(held?.count ?? 0),
      month: start.toISOString(),
      organicG: organic.weightG,
      inorganicG: inorganic.weightG,
      organicCount: organic.count,
      inorganicCount: inorganic.count,
      organicPoints: organic.points,
      inorganicPoints: inorganic.points,
      residuG: residu.weightG,
      residuCount: residu.count,
      updatedAt: new Date().toISOString(),
    };
  }

  async deposits(userId: string, query: DepositQueryDto): Promise<unknown> {
    const builder = this.depositsRepo
      .createQueryBuilder("deposit")
      .leftJoinAndSelect("deposit.machine", "machine")
      .where("deposit.userId = :userId", { userId })
      .orderBy("deposit.deviceTime", "DESC")
      .addOrderBy("deposit.id", "DESC")
      .take(query.limit + 1);
    if (query.type)
      builder.andWhere("deposit.type = :type", { type: query.type });
    if (query.from)
      builder.andWhere("deposit.deviceTime >= :from", {
        from: new Date(query.from),
      });
    if (query.to)
      builder.andWhere("deposit.deviceTime <= :to", { to: new Date(query.to) });
    if (query.cursor) {
      const cursor = this.decodeCursor(query.cursor);
      builder.andWhere(
        "(deposit.deviceTime < :cursorTime OR (deposit.deviceTime = :cursorTime AND deposit.id < :cursorId))",
        { cursorTime: cursor.deviceTime, cursorId: cursor.id },
      );
    }
    const rows = await builder.getMany();
    const hasMore = rows.length > query.limit;
    const data = rows.slice(0, query.limit);
    return {
      data: await Promise.all(
        data.map((deposit) => this.publicDeposit(deposit)),
      ),
      nextCursor: hasMore ? this.encodeCursor(data[data.length - 1]) : null,
    };
  }

  async deposit(id: string, userId: string): Promise<unknown> {
    const deposit = await this.depositsRepo.findOne({
      where: [
        { id, userId },
        { transactionId: id, userId },
      ],
      relations: { machine: true },
    });
    if (!deposit)
      throw new NotFoundException({
        code: "DEPOSIT_NOT_FOUND",
        message: "Setoran tidak ditemukan.",
      });
    return this.publicDeposit(deposit);
  }

  async rates(): Promise<unknown> {
    const row = await this.getRates();
    return {
      organikPerKg: row.organikPerKg,
      anorganikPerKg: row.anorganikPerKg,
      updatedAt: row.updatedAt.toISOString(),
    };
  }

  async updateRates(dto: UpdateRatesDto): Promise<unknown> {
    const repo = this.ratesRepo;
    let row = await repo.findOneBy({ id: 1 });
    if (!row) row = repo.create({ id: 1 });
    row.organikPerKg = dto.organikPerKg;
    row.anorganikPerKg = dto.anorganikPerKg;
    await repo.save(row);
    this.ratesCache = undefined;
    return this.rates();
  }

  async adminUsers(): Promise<unknown> {
    const rows = await this.users.find({ order: { createdAt: "DESC" } });
    return rows.map((user) => ({
      id: user.id,
      name: user.name,
      email: user.email,
      role: user.role,
      active: user.active !== false,
    }));
  }

  async createAdminUser(dto: CreateAdminUserDto): Promise<unknown> {
    const nikHash = this.nikHash(dto.nik);
    const email = dto.email.trim().toLowerCase();
    const exists = await this.users.findOne({
      where: [{ nikHash }, { email }],
    });
    if (exists)
      throw new ConflictException({
        code: "ACCOUNT_EXISTS",
        message: "NIK atau email sudah digunakan.",
      });
    const user = this.users.create({
      nikHash,
      email,
      name: dto.name.trim(),
      passwordHash: await bcrypt.hash(dto.password, 12),
      role: dto.role ?? "user",
      active: true,
    });
    await this.users.save(user);
    return {
      id: user.id,
      name: user.name,
      email: user.email,
      role: user.role,
      active: true,
    };
  }

  async updateAdminUser(id: string, dto: UpdateAdminUserDto): Promise<unknown> {
    const user = await this.users.findOneBy({ id });
    if (!user)
      throw new NotFoundException({
        code: "USER_NOT_FOUND",
        message: "Pengguna tidak ditemukan.",
      });
    if (dto.name !== undefined) user.name = dto.name.trim();
    if (dto.email !== undefined) {
      const email = dto.email.trim().toLowerCase();
      const duplicate = await this.users.findOne({ where: { email } });
      if (duplicate && duplicate.id !== id)
        throw new ConflictException({
          code: "EMAIL_EXISTS",
          message: "Email sudah digunakan.",
        });
      user.email = email;
    }
    if (dto.role !== undefined) user.role = dto.role;
    if (dto.password !== undefined)
      user.passwordHash = await bcrypt.hash(dto.password, 12);
    if (dto.active !== undefined) user.active = dto.active;
    await this.users.save(user);
    if (dto.active === false || dto.password !== undefined)
      await this.sessions.update(
        { userId: id, revokedAt: IsNull() },
        { revokedAt: new Date() },
      );
    return {
      id: user.id,
      name: user.name,
      email: user.email,
      role: user.role,
      active: user.active !== false,
    };
  }

  async deleteAdminUser(
    id: string,
    currentUserId: string,
  ): Promise<{ success: true }> {
    if (id === currentUserId)
      throw new BadRequestException({
        code: "SELF_DELETE",
        message: "Tidak dapat menghapus akun yang sedang digunakan.",
      });
    const user = await this.users.findOneBy({ id });
    if (!user)
      throw new NotFoundException({
        code: "USER_NOT_FOUND",
        message: "Pengguna tidak ditemukan.",
      });
    await this.users.remove(user);
    return { success: true };
  }

  async adminHistory(query: AdminHistoryQueryDto): Promise<unknown> {
    if (query.paged) return this.adminHistoryPage(query);
    const rows = await this.depositsRepo.find({
      relations: { machine: true, user: true },
      where: query.from
        ? { deviceTime: MoreThanOrEqual(new Date(query.from)) }
        : undefined,
      order: { deviceTime: "DESC" },
      take: query.limit,
    });
    return rows.map((deposit) => this.adminRecord(deposit));
  }

  private applyAdminHistoryFilters(
    builder: SelectQueryBuilder<DepositEntity>,
    query: Pick<
      AdminHistoryQueryDto,
      "from" | "to" | "type" | "machineId" | "q"
    >,
  ): void {
    if (query.from)
      builder.andWhere("deposit.deviceTime >= :from", {
        from: new Date(query.from),
      });
    if (query.to)
      builder.andWhere("deposit.deviceTime <= :to", {
        to: new Date(query.to),
      });
    if (query.type) builder.andWhere("deposit.type = :type", { type: query.type });
    if (query.machineId)
      builder.andWhere("deposit.machineId = :machineId", {
        machineId: query.machineId,
      });
    const term = query.q?.trim();
    if (term) {
      const like = `%${term.replace(/[\\%_]/g, (char) => `\\${char}`)}%`;
      builder.andWhere(
        "(user.name LIKE :like OR machine.name LIKE :like OR deposit.transactionId LIKE :like)",
        { like },
      );
    }
  }

  private async adminHistoryPage(query: AdminHistoryQueryDto): Promise<{
    data: unknown[];
    nextCursor: string | null;
    summary?: { count: number; weightKg: number; points: number };
  }> {
    const builder = this.depositsRepo
      .createQueryBuilder("deposit")
      .leftJoinAndSelect("deposit.machine", "machine")
      .leftJoinAndSelect("deposit.user", "user")
      .orderBy("deposit.deviceTime", "DESC")
      .addOrderBy("deposit.id", "DESC")
      .take(query.limit + 1);
    this.applyAdminHistoryFilters(builder, query);
    if (query.cursor) {
      const cursor = this.decodeCursor(query.cursor);
      builder.andWhere(
        "(deposit.deviceTime < :cursorTime OR (deposit.deviceTime = :cursorTime AND deposit.id < :cursorId))",
        { cursorTime: cursor.deviceTime, cursorId: cursor.id },
      );
    }
    const rows = await builder.getMany();
    const page = rows.slice(0, query.limit);
    return {
      data: page.map((deposit) => this.adminRecord(deposit)),
      nextCursor:
        rows.length > query.limit
          ? this.encodeCursor(page[page.length - 1])
          : null,
      // Total mencakup seluruh hasil filter (bukan hanya halaman ini); dihitung sekali pada halaman pertama.
      summary: query.cursor ? undefined : await this.adminHistorySummary(query),
    };
  }

  private async adminHistorySummary(
    query: AdminHistoryQueryDto,
  ): Promise<{ count: number; weightKg: number; points: number }> {
    const builder = this.depositsRepo
      .createQueryBuilder("deposit")
      .leftJoin("deposit.machine", "machine")
      .leftJoin("deposit.user", "user")
      .select("COUNT(*)", "count")
      .addSelect("COALESCE(SUM(deposit.weightG), 0)", "weightG")
      .addSelect("COALESCE(SUM(deposit.points), 0)", "points");
    this.applyAdminHistoryFilters(builder, query);
    const row = await builder.getRawOne<{
      count: string;
      weightG: string;
      points: string;
    }>();
    return {
      count: Number(row?.count ?? 0),
      weightKg: Number((Number(row?.weightG ?? 0) / 1000).toFixed(3)),
      points: Number(row?.points ?? 0),
    };
  }

  /**
   * Hapus riwayat setoran (admin). Mengembalikan jumlah baris yang terhapus.
   * Saldo pengguna dipertahankan kecuali `reversePoints`; notifikasi setoran terkait dan foto ikut dibersihkan.
   */
  async deleteAdminHistory(
    dto: DeleteHistoryDto,
    adminId: string,
  ): Promise<{ deleted: number }> {
    const hasIds = dto.ids !== undefined;
    const all = dto.all === true;
    if (hasIds === all)
      throw new BadRequestException({
        code: "INVALID_DELETE_REQUEST",
        message: "Pilih tepat satu: daftar ID setoran atau seluruh riwayat.",
      });
    const photoIds: string[] = [];
    let deleted = 0;
    await this.dataSource.transaction(async (manager) => {
      const deposits = manager.getRepository(DepositEntity);
      const removeBatch = async (rows: DepositEntity[]): Promise<void> => {
        if (!rows.length) return;
        const transactionIds = rows.map((row) => row.transactionId);
        if (dto.reversePoints)
          await manager.getRepository(PointLedgerEntity).delete({
            reason: "DEPOSIT",
            referenceId: In(transactionIds),
          });
        await manager
          .getRepository(NotificationEntity)
          .delete({ kind: "deposit", referenceId: In(transactionIds) });
        await deposits.delete({ id: In(rows.map((row) => row.id)) });
        for (const row of rows) if (row.hasPhoto) photoIds.push(row.transactionId);
        deleted += rows.length;
      };
      if (hasIds) {
        const ids = [...new Set(dto.ids)];
        await removeBatch(await deposits.findBy({ transactionId: In(ids) }));
        return;
      }
      for (;;) {
        const builder = deposits
          .createQueryBuilder("deposit")
          .leftJoin("deposit.machine", "machine")
          .leftJoin("deposit.user", "user")
          .select(["deposit.id", "deposit.transactionId", "deposit.hasPhoto"])
          .orderBy("deposit.id", "ASC")
          .take(500);
        this.applyAdminHistoryFilters(builder, dto);
        const rows = await builder.getMany();
        if (!rows.length) break;
        await removeBatch(rows);
      }
    });
    // Foto dihapus setelah transaksi berhasil; kegagalan file tidak membatalkan penghapusan data.
    await this.captures.removeMany(photoIds).catch((error: unknown) => {
      this.logger.warn(`Gagal menghapus foto setoran: ${String(error)}`);
    });
    this.logger.warn(
      `Admin ${adminId} menghapus ${deleted} riwayat setoran (${all ? "semua hasil filter" : "pilihan"}, poin ${dto.reversePoints ? "ditarik" : "dipertahankan"}).`,
    );
    return { deleted };
  }

  private adminRecord(deposit: DepositEntity): Record<string, unknown> {
    return {
      id: deposit.transactionId,
      userId: deposit.userId ?? "-",
      userName: deposit.user?.name ?? "Pengguna tidak diketahui",
      machine: deposit.machine?.name ?? deposit.machineId,
      type:
        deposit.type === "ORGANIK"
          ? "Organik"
          : deposit.type === "RESIDU"
            ? "Residu"
            : "Anorganik",
      weightKg: Number((deposit.weightG / 1000).toFixed(3)),
      points: deposit.points,
      time: deposit.deviceTime.toISOString(),
    };
  }

  /** Berat sampah per hari (WIB, UTC+7) untuk grafik admin; hari tanpa setoran bernilai 0. */
  async adminDailyWeights(
    days: number,
  ): Promise<Array<{ date: string; depositCount: number; weightKg: number }>> {
    const wibOffsetMs = 7 * 60 * 60_000;
    const wibNow = new Date(Date.now() + wibOffsetMs);
    const firstDay = Date.UTC(
      wibNow.getUTCFullYear(),
      wibNow.getUTCMonth(),
      wibNow.getUTCDate() - (days - 1),
    );
    const rows = await this.depositsRepo
      .createQueryBuilder("deposit")
      .select(
        "DATE_FORMAT(DATE_ADD(deposit.deviceTime, INTERVAL 7 HOUR), '%Y-%m-%d')",
        "bucket",
      )
      .addSelect("COALESCE(SUM(deposit.weightG), 0)", "weightG")
      .addSelect("COUNT(*)", "depositCount")
      .where("deposit.deviceTime >= :since", {
        since: new Date(firstDay - wibOffsetMs),
      })
      .groupBy("bucket")
      .getRawMany<{ bucket: string; weightG: string; depositCount: string }>();
    const byDay = new Map(
      rows.map((row) => [
        row.bucket,
        {
          weightG: Number(row.weightG),
          depositCount: Number(row.depositCount),
        },
      ]),
    );
    return Array.from({ length: days }, (_, index) => {
      const date = new Date(firstDay + index * 24 * 60 * 60_000)
        .toISOString()
        .slice(0, 10);
      const daily = byDay.get(date);
      return {
        date,
        depositCount: daily?.depositCount ?? 0,
        weightKg: Number(((daily?.weightG ?? 0) / 1000).toFixed(3)),
      };
    });
  }

  /** Ringkasan riwayat pengguna untuk seluruh data (bukan hanya halaman yang termuat) agar angka layar tetap benar. */
  async depositStats(
    userId: string,
    query: DepositStatsQueryDto,
  ): Promise<
    Record<string, { count: number; weightG: number; points: number }>
  > {
    const builder = this.depositsRepo
      .createQueryBuilder("deposit")
      .select("deposit.type", "type")
      .addSelect("COUNT(*)", "count")
      .addSelect("COALESCE(SUM(deposit.weightG), 0)", "weightG")
      .addSelect(
        "COALESCE(SUM(CASE WHEN deposit.status = 'CREDITED' THEN deposit.points ELSE 0 END), 0)",
        "points",
      )
      .where("deposit.userId = :userId", { userId })
      .groupBy("deposit.type");
    if (query.from)
      builder.andWhere("deposit.deviceTime >= :from", {
        from: new Date(query.from),
      });
    if (query.to)
      builder.andWhere("deposit.deviceTime <= :to", {
        to: new Date(query.to),
      });
    const rows = await builder.getRawMany<{
      type: "ORGANIK" | "ANORGANIK" | "RESIDU";
      count: string;
      weightG: string;
      points: string;
    }>();
    const pick = (type: string) => {
      const row = rows.find((item) => item.type === type);
      return {
        count: Number(row?.count ?? 0),
        weightG: Number(row?.weightG ?? 0),
        points: Number(row?.points ?? 0),
      };
    };
    return {
      organik: pick("ORGANIK"),
      anorganik: pick("ANORGANIK"),
      residu: pick("RESIDU"),
    };
  }

  async updateMachine(id: string, dto: UpdateMachineDto): Promise<void> {
    const machine = await this.machinesRepo.findOneBy({ id });
    if (!machine)
      throw new NotFoundException({
        code: "MACHINE_NOT_FOUND",
        message: "Mesin tidak ditemukan.",
      });
    if (dto.name !== undefined) machine.name = dto.name;
    if (dto.location !== undefined) machine.location = dto.location;
    await this.machinesRepo.save(machine);
  }

  async machines(): Promise<Record<string, unknown>[]> {
    const rows = await this.machinesRepo.find({
      relations: { devices: true },
      order: { name: "ASC" },
    });
    return rows.map((machine) => {
      const devices = [...(machine.devices ?? [])].sort((a, b) =>
        a.role.localeCompare(b.role),
      );
      const controller = devices.find((device) => device.role === "CONTROLLER");
      return {
        id: machine.id,
        code: machine.code,
        deviceId: controller?.deviceId ?? null,
        devices: devices.map(({ deviceId, role }) => ({
          deviceId,
          role: role.toLowerCase(),
        })),
        name: machine.name,
        location: machine.location,
      };
    });
  }

  async resolveDeviceId(idOrCode: string): Promise<string> {
    const machine = await this.machinesRepo.findOne({
      where: [{ id: idOrCode }, { code: idOrCode }],
    });
    if (!machine)
      throw new NotFoundException({
        code: "MACHINE_NOT_FOUND",
        message: "Mesin tidak ditemukan.",
      });
    const device = await this.deviceForMachineRole(machine.code, "CONTROLLER");
    const deviceId = device?.deviceId;
    if (!deviceId)
      throw new ConflictException({
        code: "MACHINE_NOT_CONFIGURED",
        message: "ID perangkat MQTT belum dikonfigurasi untuk mesin ini.",
      });
    return deviceId;
  }

  async validateCaptureDevice(deviceId: string): Promise<void> {
    if (!(await this.machineDevicesRepo.findOneBy({ deviceId })))
      throw new NotFoundException({
        code: "MACHINE_NOT_FOUND",
        message: "Perangkat MQTT tidak terdaftar.",
      });
  }

  async validateMqttDevice(
    deviceId: string,
    expectedRole?: MachineDeviceRole,
  ): Promise<void> {
    const device = await this.machineDevicesRepo.findOneBy({ deviceId });
    if (!device)
      throw new NotFoundException(
        `MQTT device is not provisioned: ${deviceId}`,
      );
    if (expectedRole && device.role !== expectedRole)
      throw new ForbiddenException(
        `MQTT device ${deviceId} is not provisioned for role ${expectedRole}`,
      );
  }

  async mqttDeviceIds(): Promise<string[]> {
    const devices = await this.machineDevicesRepo.find({
      select: { deviceId: true },
      order: { deviceId: "ASC" },
    });
    return devices.map(({ deviceId }) => deviceId);
  }

  async resolveStatusDeviceId(
    machineId: string,
    machineKey: string | undefined,
  ): Promise<string> {
    this.assertMachineKey(machineKey);
    const deviceId = await this.resolveDeviceId(machineId);
    this.assertMachineKey(machineKey, deviceId);
    return deviceId;
  }

  async assertCaptureAccess(
    transactionId: string,
    userId: string,
    role: UserRole,
  ): Promise<void> {
    const deposit = await this.depositsRepo.findOneBy({ transactionId });
    if (!deposit || (role !== "admin" && deposit.userId !== userId))
      throw new NotFoundException({
        code: "CAPTURE_NOT_FOUND",
        message: "Foto setoran tidak ditemukan.",
      });
  }

  async ingestDeposit(
    machineId: string,
    machineKey: string | undefined,
    dto: IngestDepositDto,
  ): Promise<unknown> {
    this.assertMachineKey(machineKey);
    const machine = await this.machinesRepo.findOneBy({ id: machineId });
    if (!machine)
      throw new NotFoundException({
        code: "MACHINE_NOT_FOUND",
        message: "Mesin tidak ditemukan.",
      });
    const controller = await this.deviceForMachineRole(
      machine.code,
      "CONTROLLER",
    );
    if (!controller)
      throw new ConflictException({
        code: "MACHINE_NOT_CONFIGURED",
        message: "ESP1 controller belum ditautkan ke mesin ini.",
      });
    this.assertMachineKey(machineKey, controller.deviceId);
    const uidHash = this.cardHash(dto.uid);
    return this.createDeposit(
      machine,
      dto.transactionId,
      uidHash,
      dto.type,
      dto.itemLabel,
      dto.weightG,
      new Date(dto.deviceTime),
    );
  }

  async authenticateMqttCard(uidHash: string): Promise<{
    found: boolean;
    name: string | null;
    balance: number;
  }> {
    if (!/^[a-f\d]{64}$/i.test(uidHash))
      throw new BadRequestException("uid_hash harus berupa HMAC-SHA256 hex.");
    const card = await this.cards.findOneBy({ uidHash: uidHash.toLowerCase() });
    if (!card) return { found: false, name: null, balance: 0 };
    const user = await this.users.findOneBy({ id: card.userId });
    if (!user || !user.active) return { found: false, name: null, balance: 0 };
    return {
      found: true,
      name: user.name,
      balance: await this.balanceOf(user.id),
    };
  }

  async ingestMqttDeposit(
    deviceId: string,
    body: Record<string, unknown>,
  ): Promise<{
    transactionId: string;
    points: number;
    balance: number;
    status: string;
    duplicate: boolean;
  }> {
    const device = await this.machineDevicesRepo.findOne({
      where: { deviceId },
      relations: { machine: true },
    });
    if (!device)
      throw new NotFoundException(`MQTT device is not mapped: ${deviceId}`);
    if (device.role !== "CONTROLLER")
      throw new ForbiddenException(
        `MQTT device ${deviceId} cannot submit machine deposits`,
      );
    const machine = device.machine;
    const transactionId = body.transaction_id;
    const uidHash = body.uid_hash;
    const type = body.type;
    const weightG = body.weight_g;
    const timestamp = body.timestamp;
    const validType =
      type === "ORGANIK" || type === "ANORGANIK" || type === "RESIDU";
    if (
      typeof transactionId !== "string" ||
      !/^[\da-f]{8}-[\da-f]{4}-4[\da-f]{3}-[89ab][\da-f]{3}-[\da-f]{12}$/i.test(
        transactionId,
      ) ||
      typeof uidHash !== "string" ||
      !/^[a-f\d]{64}$/i.test(uidHash) ||
      !validType ||
      !Number.isInteger(weightG) ||
      Number(weightG) < 1 ||
      Number(weightG) > 100_000 ||
      typeof timestamp !== "string" ||
      Number.isNaN(Date.parse(timestamp))
    )
      throw new BadRequestException("Payload setoran MQTT tidak valid.");

    const result = await this.createDeposit(
      machine,
      transactionId,
      uidHash.toLowerCase(),
      type,
      typeof body.item_label === "string" ? body.item_label.trim().slice(0, 120) : "",
      Number(weightG),
      new Date(timestamp),
    );
    return {
      transactionId,
      points: result.points,
      balance: result.userId ? await this.balanceOf(result.userId) : 0,
      status: result.status,
      duplicate: result.duplicate,
    };
  }

  private async createDeposit(
    machine: MachineEntity,
    transactionId: string,
    uidHash: string,
    type: "ORGANIK" | "ANORGANIK" | "RESIDU",
    itemLabel: string,
    weightG: number,
    deviceTime: Date,
  ): Promise<{
    transactionId: string;
    points: number;
    status: string;
    duplicate: boolean;
    userId: string | null;
  }> {
    const [duplicate, card, rates, hasPhoto] = await Promise.all([
      this.depositsRepo.findOneBy({ transactionId }),
      this.cards.findOneBy({ uidHash }),
      this.getRates(),
      this.captures.exists(transactionId),
    ]);
    if (duplicate)
      return {
        transactionId: duplicate.transactionId,
        points: duplicate.points,
        status: duplicate.status,
        duplicate: true,
        userId: duplicate.userId,
      };
    const rate =
      type === "ORGANIK"
        ? rates.organikPerKg
        : type === "ANORGANIK"
          ? rates.anorganikPerKg
          : 0;
    const points = calculatePoints(weightG, rate);
    const status = card ? "CREDITED" : "HELD";
    try {
      const deposit = await this.dataSource.transaction(async (manager) => {
        const saved = await manager.getRepository(DepositEntity).save(
          manager.getRepository(DepositEntity).create({
            transactionId,
            machineId: machine.id,
            userId: card?.userId ?? null,
            uidHash,
            type,
            // Klasifikasi AI hanya mengirim kelas; beri label bawaan agar riwayat tidak kosong.
            itemLabel:
              itemLabel ||
              (type === "ORGANIK"
                ? "Sampah Organik"
                : type === "ANORGANIK"
                  ? "Sampah Anorganik"
                  : "Sampah Residu"),
            weightG,
            points,
            ratePerKg: rate,
            deviceTime,
            status,
            hasPhoto,
          }),
        );
        if (card) {
          await manager.getRepository(PointLedgerEntity).save(
            manager.getRepository(PointLedgerEntity).create({
              userId: card.userId,
              delta: points,
              reason: "DEPOSIT",
              referenceId: transactionId,
            }),
          );
          await manager.getRepository(NotificationEntity).save(
            manager.getRepository(NotificationEntity).create({
              userId: card.userId,
              kind: "deposit",
              title: "Setoran berhasil tercatat",
              body: `Setoran ${weightG} g ${type.toLowerCase()} memperoleh ${points} poin.`,
              referenceId: transactionId,
            }),
          );
        }
        return saved;
      });
      if (card) {
        void this.pushNotifications.sendToUser(card.userId, {
          kind: "deposit",
          title: "Setoran berhasil tercatat",
          body: `Setoran ${weightG} g ${type.toLowerCase()} memperoleh ${points} poin.`,
          depositId: transactionId,
        });
      }
      return {
        transactionId: deposit.transactionId,
        points: deposit.points,
        status: deposit.status,
        duplicate: false,
        userId: deposit.userId,
      };
    } catch (error) {
      if (this.isDuplicateKey(error)) {
        const duplicateDeposit = await this.depositsRepo.findOneBy({
          transactionId,
        });
        if (duplicateDeposit)
          return {
            transactionId,
            points: duplicateDeposit.points,
            status: duplicateDeposit.status,
            duplicate: true,
            userId: duplicateDeposit.userId,
          };
      }
      throw error;
    }
  }

  /** Dipanggil setelah foto tersimpan agar daftar riwayat tidak perlu memeriksa filesystem. */
  async markCaptureStored(transactionId: string): Promise<void> {
    await this.depositsRepo.update({ transactionId }, { hasPhoto: true });
  }

  private async balanceOf(
    userId: string,
    manager?: EntityManager,
  ): Promise<number> {
    const repo = manager
      ? manager.getRepository(PointLedgerEntity)
      : this.ledger;
    const row = await repo
      .createQueryBuilder("entry")
      .select("COALESCE(SUM(entry.delta), 0)", "balance")
      .where("entry.userId = :userId", { userId })
      .getRawOne<{ balance: string }>();
    return Number(row?.balance ?? 0);
  }

  async notifications(userId: string): Promise<unknown> {
    const rows = await this.notificationsRepo.find({
      where: { userId },
      order: { createdAt: "DESC" },
      take: 100,
    });
    return rows.map((notification) => ({
      id: notification.id,
      kind: notification.kind,
      title: notification.title,
      body: notification.body,
      createdAt: notification.createdAt.toISOString(),
      read: notification.isRead,
      depositId: notification.referenceId,
    }));
  }

  async markNotificationRead(
    userId: string,
    id: string,
  ): Promise<{ success: true }> {
    const result = await this.notificationsRepo.update(
      { id, userId },
      { isRead: true },
    );
    if (!result.affected)
      throw new NotFoundException({
        code: "NOTIFICATION_NOT_FOUND",
        message: "Notifikasi tidak ditemukan.",
      });
    return { success: true };
  }

  async markAllNotificationsRead(userId: string): Promise<{ success: true }> {
    await this.notificationsRepo.update(
      { userId, isRead: false },
      { isRead: true },
    );
    return { success: true };
  }

  assertAdmin(role: UserRole): void {
    if (role !== "admin")
      throw new ForbiddenException({
        code: "FORBIDDEN",
        message: "Akses khusus admin.",
      });
  }

  private async issueTokens(user: UserEntity): Promise<unknown> {
    user.card = await this.cards.findOneBy({ userId: user.id });
    const accessToken = await this.jwt.signAsync({
      sub: user.id,
      role: user.role,
    });
    const refreshToken = randomBytes(48).toString("base64url");
    const days = Number(this.config.get("JWT_REFRESH_DAYS", 30));
    await this.sessions.save(
      this.sessions.create({
        userId: user.id,
        tokenHash: this.hashToken(refreshToken),
        expiresAt: new Date(Date.now() + days * 24 * 60 * 60_000),
        revokedAt: null,
      }),
    );
    return {
      accessToken,
      refreshToken,
      tokenType: "Bearer",
      expiresIn: 900,
      user: this.publicUser(user),
    };
  }

  private publicUser(user: UserEntity): unknown {
    return {
      id: user.id,
      name: user.name,
      email: user.email,
      role: user.role,
      card: user.card
        ? {
            linkedAt: user.card.linkedAt.toISOString(),
            uidHashSuffix: user.card.uidHash.slice(-4),
          }
        : null,
    };
  }

  private nikHash(nik: string): string {
    return createHmac(
      "sha256",
      this.config.getOrThrow<string>("NIK_HMAC_SECRET"),
    )
      .update(nik.trim())
      .digest("hex");
  }

  private async publicDeposit(deposit: DepositEntity): Promise<unknown> {
    return {
      transactionId: deposit.transactionId,
      machineId: deposit.machineId,
      machineName: deposit.machine?.name ?? "",
      type: deposit.type,
      itemLabel: deposit.itemLabel,
      weightG: deposit.weightG,
      points: deposit.points,
      ratePerKg: deposit.ratePerKg,
      deviceTime: deposit.deviceTime.toISOString(),
      receivedAt: deposit.receivedAt.toISOString(),
      status: deposit.status,
      photoUrl: (await this.hasPhoto(deposit))
        ? `captures/${encodeURIComponent(deposit.transactionId)}`
        : null,
    };
  }

  private async hasPhoto(deposit: DepositEntity): Promise<boolean> {
    if (deposit.hasPhoto !== null && deposit.hasPhoto !== undefined)
      return deposit.hasPhoto;
    const exists = await this.captures.exists(deposit.transactionId);
    await this.depositsRepo.update({ id: deposit.id }, { hasPhoto: exists });
    return exists;
  }

  private async getRates(): Promise<RateEntity> {
    if (this.ratesCache && this.ratesCache.expiresAt > Date.now())
      return this.ratesCache.row;
    let row = await this.ratesRepo.findOneBy({ id: 1 });
    if (!row) {
      row = this.ratesRepo.create({
        id: 1,
        organikPerKg: 40,
        anorganikPerKg: 100,
      });
      row = await this.ratesRepo.save(row);
    }
    this.ratesCache = { row, expiresAt: Date.now() + RATES_CACHE_MS };
    return row;
  }

  private cardHash(uid: string): string {
    return createHmac(
      "sha256",
      this.config.getOrThrow<string>("CARD_HMAC_SECRET"),
    )
      .update(uid.trim().toUpperCase())
      .digest("hex");
  }

  private deviceForMachineRole(
    machineCode: string,
    role: MachineDeviceRole,
  ): Promise<MachineDeviceEntity | null> {
    return this.machineDevicesRepo.findOne({
      where: { machine: { code: machineCode }, role },
      relations: { machine: true },
    });
  }

  private hashToken(token: string): string {
    return createHmac(
      "sha256",
      this.config.getOrThrow<string>("JWT_ACCESS_SECRET"),
    )
      .update(token)
      .digest("hex");
  }

  /**
   * Memeriksa kunci mesin. `MACHINE_API_KEYS` (`esp1=kunci1,esp2=kunci2`) memberi kunci per perangkat:
   * perangkat yang punya kunci sendiri hanya menerima kunci itu (kunci bersama ditolak), sedangkan
   * perangkat tanpa kunci khusus tetap memakai `MACHINE_API_KEY`. Tanpa `deviceId`, kunci yang
   * valid untuk perangkat mana pun diterima (gerbang awal sebelum perangkat diketahui).
   */
  assertMachineKey(provided: string | undefined, deviceId?: string): void {
    const shared = this.config.getOrThrow<string>("MACHINE_API_KEY");
    const perDevice = this.perDeviceMachineKeys();
    let valid = false;
    if (provided) {
      if (deviceId === undefined)
        valid =
          this.safeEqual(provided, shared) ||
          [...perDevice.values()].some((key) => this.safeEqual(provided, key));
      else {
        const own = perDevice.get(deviceId);
        valid = this.safeEqual(provided, own ?? shared);
      }
    }
    if (!valid)
      throw new UnauthorizedException({
        code: "INVALID_MACHINE_KEY",
        message: "Kunci mesin tidak valid.",
      });
  }

  private perDeviceMachineKeys(): Map<string, string> {
    const keys = new Map<string, string>();
    const raw = this.config.get<string>("MACHINE_API_KEYS", "");
    for (const entry of raw.split(",")) {
      const separator = entry.indexOf("=");
      if (separator < 1) continue;
      const deviceId = entry.slice(0, separator).trim();
      const key = entry.slice(separator + 1).trim();
      if (deviceId && key) keys.set(deviceId, key);
    }
    return keys;
  }

  private safeEqual(a: string, b: string): boolean {
    const left = Buffer.from(a);
    const right = Buffer.from(b);
    return left.length === right.length && timingSafeEqual(left, right);
  }

  private isDuplicateKey(error: unknown): boolean {
    return (
      typeof error === "object" &&
      error !== null &&
      "code" in error &&
      error.code === "ER_DUP_ENTRY"
    );
  }

  private encodeCursor(deposit: DepositEntity): string {
    return Buffer.from(
      JSON.stringify({
        deviceTime: deposit.deviceTime.toISOString(),
        id: deposit.id,
      }),
    ).toString("base64url");
  }

  private decodeCursor(value: string): { deviceTime: Date; id: string } {
    try {
      const decoded: unknown = JSON.parse(
        Buffer.from(value, "base64url").toString("utf8"),
      );
      if (
        typeof decoded !== "object" ||
        decoded === null ||
        !("deviceTime" in decoded) ||
        !("id" in decoded) ||
        typeof decoded.deviceTime !== "string" ||
        typeof decoded.id !== "string"
      ) {
        throw new Error("Invalid cursor shape");
      }
      const deviceTime = new Date(decoded.deviceTime);
      if (Number.isNaN(deviceTime.getTime()))
        throw new Error("Invalid cursor time");
      return { deviceTime, id: decoded.id };
    } catch {
      throw new BadRequestException({
        code: "INVALID_CURSOR",
        message: "Cursor riwayat tidak valid.",
      });
    }
  }
}
