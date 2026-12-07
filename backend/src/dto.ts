import { Transform } from "class-transformer";
import {
  ArrayMaxSize,
  ArrayMinSize,
  IsArray,
  IsBoolean,
  IsEmail,
  IsEnum,
  IsInt,
  IsISO8601,
  IsOptional,
  IsString,
  Matches,
  Max,
  MaxLength,
  Min,
  MinLength,
} from "class-validator";

export class RegisterDto {
  @IsString()
  @Matches(/^\d{16}$/)
  nik!: string;

  @IsString()
  @MinLength(2)
  @MaxLength(120)
  name!: string;

  @IsEmail()
  @MaxLength(254)
  email!: string;

  @IsString()
  @MinLength(8)
  @MaxLength(72)
  password!: string;
}

export class LoginDto {
  @IsString()
  @MinLength(1)
  @MaxLength(254)
  identifier!: string;

  @IsString()
  @MinLength(1)
  @MaxLength(72)
  password!: string;
}

export class RefreshDto {
  @IsString()
  @MinLength(32)
  refreshToken!: string;
}

export class PushDeviceTokenDto {
  @IsString()
  @MinLength(1)
  @MaxLength(4096)
  token!: string;
}

export class UpdateMeDto {
  @IsOptional()
  @IsString()
  @MinLength(2)
  @MaxLength(120)
  name?: string;

  @IsOptional()
  @IsString()
  @MinLength(8)
  @MaxLength(72)
  oldPassword?: string;

  @IsOptional()
  @IsString()
  @MinLength(8)
  @MaxLength(72)
  newPassword?: string;
}

export class CardLinkDto {
  @IsString()
  @MinLength(4)
  @MaxLength(64)
  uid!: string;
}

export class UnlinkCardDto {
  @IsString()
  @MinLength(1)
  password!: string;
}

export class DepositQueryDto {
  @IsOptional()
  @IsEnum(["ORGANIK", "ANORGANIK", "RESIDU"])
  type?: "ORGANIK" | "ANORGANIK" | "RESIDU";

  @IsOptional()
  @IsISO8601()
  from?: string;

  @IsOptional()
  @IsISO8601()
  to?: string;

  @IsOptional()
  @Transform(({ value }) => Number(value))
  @IsInt()
  @Min(1)
  @Max(100)
  limit = 20;

  @IsOptional()
  @IsString()
  @MaxLength(256)
  cursor?: string;
}

export class AdminHistoryQueryDto {
  @IsOptional()
  @IsISO8601()
  from?: string;

  @IsOptional()
  @IsISO8601()
  to?: string;

  @IsOptional()
  @IsEnum(["ORGANIK", "ANORGANIK", "RESIDU"])
  type?: "ORGANIK" | "ANORGANIK" | "RESIDU";

  @IsOptional()
  @IsString()
  @MaxLength(100)
  machineId?: string;

  /** Pencarian bebas: nama pengguna, mesin, atau ID transaksi. */
  @IsOptional()
  @IsString()
  @MaxLength(100)
  q?: string;

  /** true = respons berhalaman `{ data, nextCursor }`; default tetap array agar APK lama kompatibel. */
  @IsOptional()
  @Transform(({ value }) => value === true || value === "true")
  @IsBoolean()
  paged?: boolean;

  @IsOptional()
  @IsString()
  @MaxLength(256)
  cursor?: string;

  @IsOptional()
  @Transform(({ value }) => Number(value))
  @IsInt()
  @Min(1)
  @Max(1000)
  limit = 500;
}

/**
 * Hapus riwayat setoran: pilih tepat satu dari `ids` (satu atau banyak) atau `all` (semua hasil filter;
 * tanpa filter berarti seluruh riwayat).
 */
export class DeleteHistoryDto {
  @IsOptional()
  @IsArray()
  @ArrayMinSize(1)
  @ArrayMaxSize(1000)
  @IsString({ each: true })
  @MaxLength(100, { each: true })
  ids?: string[];

  @IsOptional()
  @IsBoolean()
  all?: boolean;

  /** true = poin setoran yang dihapus ikut ditarik dari saldo pengguna; default saldo dipertahankan. */
  @IsOptional()
  @IsBoolean()
  reversePoints?: boolean;

  // Filter yang hanya berlaku bersama `all`, sama dengan filter daftar riwayat admin.
  @IsOptional()
  @IsISO8601()
  from?: string;

  @IsOptional()
  @IsISO8601()
  to?: string;

  @IsOptional()
  @IsEnum(["ORGANIK", "ANORGANIK", "RESIDU"])
  type?: "ORGANIK" | "ANORGANIK" | "RESIDU";

  @IsOptional()
  @IsString()
  @MaxLength(100)
  machineId?: string;

  @IsOptional()
  @IsString()
  @MaxLength(100)
  q?: string;
}

export class DepositStatsQueryDto {
  @IsOptional()
  @IsISO8601()
  from?: string;

  @IsOptional()
  @IsISO8601()
  to?: string;
}

export class IngestDepositDto {
  @IsString()
  @MinLength(1)
  @MaxLength(100)
  transactionId!: string;

  @IsString()
  @MinLength(4)
  @MaxLength(64)
  uid!: string;

  @IsEnum(["ORGANIK", "ANORGANIK", "RESIDU"])
  type!: "ORGANIK" | "ANORGANIK" | "RESIDU";

  @IsOptional()
  @IsString()
  @MaxLength(120)
  itemLabel = "";

  @IsInt()
  @Min(1)
  @Max(100_000)
  weightG!: number;

  @IsISO8601()
  deviceTime!: string;
}

export class UpdateRatesDto {
  @IsInt()
  @Min(0)
  @Max(1_000_000)
  organikPerKg!: number;

  @IsInt()
  @Min(0)
  @Max(1_000_000)
  anorganikPerKg!: number;
}

export class MachineStatusDto {
  @IsEnum(["IDLE", "SIBUK", "SIAP", "PENUH", "GANGGUAN", "OFFLINE"])
  status!: "IDLE" | "SIBUK" | "SIAP" | "PENUH" | "GANGGUAN" | "OFFLINE";

  @IsOptional()
  @IsInt()
  @Min(0)
  @Max(100)
  organicFill?: number;

  @IsOptional()
  @IsInt()
  @Min(0)
  @Max(100)
  inorganicFill?: number;

  @IsOptional()
  @IsInt()
  @Min(0)
  @Max(100)
  residuFill?: number;
}

export class CreateAdminUserDto {
  @IsString()
  @Matches(/^\d{16}$/)
  nik!: string;

  @IsString()
  @MinLength(2)
  @MaxLength(120)
  name!: string;

  @IsEmail()
  @MaxLength(254)
  email!: string;

  @IsString()
  @MinLength(8)
  @MaxLength(72)
  password!: string;

  @IsOptional()
  @IsEnum(["user", "admin"])
  role?: "user" | "admin";
}

export class UpdateAdminUserDto {
  @IsOptional()
  @IsString()
  @MinLength(2)
  @MaxLength(120)
  name?: string;

  @IsOptional()
  @IsEmail()
  @MaxLength(254)
  email?: string;

  @IsOptional()
  @IsEnum(["user", "admin"])
  role?: "user" | "admin";

  @IsOptional()
  @IsString()
  @MinLength(8)
  @MaxLength(72)
  password?: string;

  @IsOptional()
  @IsBoolean()
  active?: boolean;
}

export class UpdateMachineDto {
  @IsOptional()
  @IsString()
  @MinLength(1)
  @MaxLength(120)
  name?: string;

  @IsOptional()
  @IsString()
  @MinLength(1)
  @MaxLength(255)
  location?: string;
}
