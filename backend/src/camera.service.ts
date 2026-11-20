import {
  BadGatewayException,
  Injectable,
  NotFoundException,
  ServiceUnavailableException,
} from "@nestjs/common";
import { ConfigService } from "@nestjs/config";

export interface CameraImage {
  data: Buffer;
  contentType: string;
}

/** Meneruskan kamera ai_service ke admin. Token ai_service hanya ada di backend. */
@Injectable()
export class CameraService {
  private static readonly SNAPSHOT_TIMEOUT_MS = 5_000;

  constructor(private readonly config: ConfigService) {}

  private target(path: string, query: Record<string, string | undefined>) {
    const base = this.config.get<string>("AI_SERVICE_URL");
    if (!base) {
      throw new ServiceUnavailableException({
        code: "CAMERA_NOT_CONFIGURED",
        message: "Kamera belum dikonfigurasi di server.",
      });
    }
    const url = new URL(path, base.endsWith("/") ? base : `${base}/`);
    for (const [key, value] of Object.entries(query)) {
      if (value !== undefined) url.searchParams.set(key, value);
    }
    const token = this.config.get<string>("AI_SERVICE_TOKEN");
    return {
      url,
      headers: token ? { Authorization: `Bearer ${token}` } : undefined,
    };
  }

  /** Hanya angka kecil yang diteruskan; selain itu diabaikan agar query bebas tidak sampai ke ai_service. */
  static cleanNumber(value: string | undefined, min: number, max: number) {
    if (value === undefined || !/^\d{1,4}$/.test(value)) return undefined;
    return String(Math.max(min, Math.min(max, Number(value))));
  }

  async image(
    path: "snapshot.jpg" | "last.jpg",
    query: Record<string, string | undefined>,
  ): Promise<CameraImage> {
    const { url, headers } = this.target(path, query);
    let response: Response;
    try {
      response = await fetch(url, {
        headers,
        signal: AbortSignal.timeout(CameraService.SNAPSHOT_TIMEOUT_MS),
      });
    } catch {
      throw new BadGatewayException({
        code: "CAMERA_UNREACHABLE",
        message: "Layanan kamera tidak dapat dihubungi.",
      });
    }
    if (response.status === 404) {
      throw new NotFoundException({
        code: "CAMERA_NO_IMAGE",
        message: "Belum ada gambar.",
      });
    }
    if (!response.ok) {
      throw new BadGatewayException({
        code: "CAMERA_ERROR",
        message: "Kamera tidak mengirim gambar.",
      });
    }
    return {
      data: Buffer.from(await response.arrayBuffer()),
      contentType: response.headers.get("content-type") ?? "image/jpeg",
    };
  }

  /** Kesehatan ai_service + klasifikasi terbaru (JSON apa adanya dari /info). */
  async info(): Promise<unknown> {
    const { url, headers } = this.target("info", {});
    try {
      const response = await fetch(url, {
        headers,
        signal: AbortSignal.timeout(CameraService.SNAPSHOT_TIMEOUT_MS),
      });
      if (!response.ok) throw new Error(String(response.status));
      return await response.json();
    } catch {
      throw new BadGatewayException({
        code: "CAMERA_UNREACHABLE",
        message: "Layanan kamera tidak dapat dihubungi.",
      });
    }
  }

  /** Membuka stream MJPEG; pemanggil wajib membatalkan `signal` saat klien putus. */
  async stream(
    query: Record<string, string | undefined>,
    signal: AbortSignal,
  ): Promise<Response> {
    const { url, headers } = this.target("stream.mjpg", query);
    let response: Response;
    try {
      response = await fetch(url, { headers, signal });
    } catch {
      throw new BadGatewayException({
        code: "CAMERA_UNREACHABLE",
        message: "Layanan kamera tidak dapat dihubungi.",
      });
    }
    if (!response.ok || !response.body) {
      throw new BadGatewayException({
        code: "CAMERA_ERROR",
        message: "Stream kamera tidak tersedia.",
      });
    }
    return response;
  }
}
