import { Controller, Get, Query, Req, Res, UseGuards } from "@nestjs/common";
import { Throttle } from "@nestjs/throttler";
import type { Response as ExpressResponse } from "express";
import { Readable } from "node:stream";
import {
  AccessTokenGuard,
  AuthenticatedRequest,
} from "./auth/access-token.guard";
import { CameraService } from "./camera.service";
import { SmartbinService } from "./smartbin.service";

// Polling snapshot tiap 1 detik = 60 permintaan/menit; beri ruang di atas batas global (100/menit).
@Throttle({ default: { limit: 240, ttl: 60_000 } })
@UseGuards(AccessTokenGuard)
@Controller("admin/camera")
export class CameraController {
  constructor(
    private readonly camera: CameraService,
    private readonly service: SmartbinService,
  ) {}

  private sizeQuery(w?: string, q?: string) {
    return {
      w: CameraService.cleanNumber(w, 0, 1920),
      q: CameraService.cleanNumber(q, 20, 95),
    };
  }

  /** Status kamera/serial dan klasifikasi terbaru. */
  @Get("info")
  info(@Req() req: AuthenticatedRequest): Promise<unknown> {
    this.service.assertAdmin(req.user.role);
    return this.camera.info();
  }

  /** Satu foto live. */
  @Get("snapshot")
  async snapshot(
    @Req() req: AuthenticatedRequest,
    @Res() res: ExpressResponse,
    @Query("w") w?: string,
    @Query("q") q?: string,
  ): Promise<void> {
    this.service.assertAdmin(req.user.role);
    const image = await this.camera.image("snapshot.jpg", this.sizeQuery(w, q));
    res
      .set({ "Content-Type": image.contentType, "Cache-Control": "no-store" })
      .send(image.data);
  }

  /** Foto klasifikasi terakhir dengan label hasil. */
  @Get("last")
  async last(
    @Req() req: AuthenticatedRequest,
    @Res() res: ExpressResponse,
    @Query("w") w?: string,
    @Query("q") q?: string,
  ): Promise<void> {
    this.service.assertAdmin(req.user.role);
    const image = await this.camera.image("last.jpg", this.sizeQuery(w, q));
    res
      .set({ "Content-Type": image.contentType, "Cache-Control": "no-store" })
      .send(image.data);
  }

  /** Video live MJPEG (multipart/x-mixed-replace). */
  @Get("stream")
  async stream(
    @Req() req: AuthenticatedRequest,
    @Res() res: ExpressResponse,
    @Query("w") w?: string,
    @Query("q") q?: string,
    @Query("fps") fps?: string,
  ): Promise<void> {
    this.service.assertAdmin(req.user.role);
    const abort = new AbortController();
    res.on("close", () => abort.abort());
    const upstream = await this.camera.stream(
      { ...this.sizeQuery(w, q), fps: CameraService.cleanNumber(fps, 1, 15) },
      abort.signal,
    );
    res.set({
      "Content-Type":
        upstream.headers.get("content-type") ??
        "multipart/x-mixed-replace; boundary=frame",
      "Cache-Control": "no-store",
    });
    const body = Readable.fromWeb(
      upstream.body as import("node:stream/web").ReadableStream,
    );
    body.on("error", () => res.end());
    body.pipe(res);
  }
}
