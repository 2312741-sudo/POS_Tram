import path from "node:path";
import { describe, expect, it } from "vitest";
import {
  buildProductStoragePath,
  computeScaledDimensions,
  resolveProductImageSrc,
} from "../lib/product-image";
import { DEFAULT_PAYMENT_BOT_APK_URL, resolvePaymentBotApkUrl } from "../lib/release-links";
import {
  buildFirebaseDownloadUrl,
  isPathInsideDir,
  parseBase64Image,
  planStoreMigration,
  sanitizeStorageSlug,
} from "../../scripts/lib/product_image_migration_helpers.mjs";

describe("web product-image helpers", () => {
  it("prioritizes imageUrl over imageBase64 with fallback", () => {
    expect(resolveProductImageSrc(null)).toBe("");
    expect(resolveProductImageSrc({ imageBase64: "data:image/jpeg;base64,AAA" })).toBe(
      "data:image/jpeg;base64,AAA",
    );
    expect(
      resolveProductImageSrc({
        imageUrl: "https://firebasestorage.googleapis.com/a.jpg",
        imageBase64: "data:image/jpeg;base64,AAA",
      }),
    ).toBe("https://firebasestorage.googleapis.com/a.jpg");
  });

  it("scales dimensions proportionally to <=800px", () => {
    expect(computeScaledDimensions(640, 480, 800)).toEqual({ width: 640, height: 480 });
    expect(computeScaledDimensions(1600, 1200, 800)).toEqual({ width: 800, height: 600 });
    expect(computeScaledDimensions(900, 1800, 800)).toEqual({ width: 400, height: 800 });
  });

  it("builds safe Storage object paths & resolves APK release URL", () => {
    expect(buildProductStoragePath("TRAM01", "SP001", 1700000000, "webp")).toBe(
      "stores/TRAM01/products/sp001_1700000000.webp",
    );
    expect(resolvePaymentBotApkUrl("")).toBe(DEFAULT_PAYMENT_BOT_APK_URL);
    expect(resolvePaymentBotApkUrl("https://github.com/org/repo/releases/download/v1/bot.apk")).toBe(
      "https://github.com/org/repo/releases/download/v1/bot.apk",
    );
  });
});

describe("product_image_migration_helpers", () => {
  it("guards against writing backups inside repo root", () => {
    const repo = path.resolve("/tmp/sample-repo");
    expect(isPathInsideDir("/tmp/sample-repo", repo)).toBe(true);
    expect(isPathInsideDir("/tmp/sample-repo/backups", repo)).toBe(true);
    expect(isPathInsideDir("/tmp/outside-backup", repo)).toBe(false);
  });

  it("parses raw & data-URI base64 and generates slugs & URLs", () => {
    const rawBytes = Buffer.from("0123456789abcdef").toString("base64");
    expect(parseBase64Image(`data:image/png;base64,${rawBytes}`)?.mimeType).toBe("image/png");
    expect(parseBase64Image(rawBytes)?.buffer.length).toBe(16);
    expect(parseBase64Image("")).toBeNull();
    expect(sanitizeStorageSlug("Trà Ô Long - Đá!")).toBe("tra_o_long_-_da");
    expect(buildFirebaseDownloadUrl("bkt", "stores/TRAM01/products/a.jpg", "tok-1")).toBe(
      "https://firebasestorage.googleapis.com/v0/b/bkt/o/stores%2FTRAM01%2Fproducts%2Fa.jpg?alt=media&token=tok-1",
    );
  });

  it("plans store migration skipping already-migrated products unless forced", () => {
    const b64 = Buffer.from("hello-world-image-bytes").toString("base64");
    const planDefault = planStoreMigration("TRAM01", {
      p1: { name: "Món 1", code: "SP01", imageBase64: b64 },
      p2: { name: "Món 2", code: "SP02", imageBase64: b64, imageUrl: "https://example.com/2.jpg" },
      p3: { name: "Món 3", code: "SP03" },
    });
    expect(planDefault.totalProducts).toBe(3);
    expect(planDefault.withBase64).toBe(2);
    expect(planDefault.alreadyMigrated).toBe(1);
    expect(planDefault.toMigrate.map((x) => x.productKey)).toEqual(["p1"]);

    const planForced = planStoreMigration(
      "TRAM01",
      {
        p1: { name: "Món 1", imageBase64: b64 },
        p2: { name: "Món 2", imageBase64: b64, imageUrl: "https://example.com/2.jpg" },
      },
      { force: true },
    );
    expect(planForced.toMigrate.map((x) => x.productKey)).toEqual(["p1", "p2"]);
  });
});
