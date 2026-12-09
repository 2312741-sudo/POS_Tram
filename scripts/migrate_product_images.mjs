#!/usr/bin/env node
import crypto from "node:crypto";
import fs from "node:fs";
import { createRequire } from "node:module";
import path from "node:path";
import { fileURLToPath } from "node:url";
import {
  buildFirebaseDownloadUrl,
  isPathInsideDir,
  parseBase64Image,
  planStoreMigration,
  sanitizeStorageSlug,
} from "./lib/product_image_migration_helpers.mjs";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = path.resolve(__dirname, "..");
const DEFAULT_DATABASE_URL = "https://tramapp-36f53-default-rtdb.asia-southeast1.firebasedatabase.app";
const DEFAULT_STORAGE_BUCKET = "tramapp-36f53.firebasestorage.app";

const requireFromFunctions = createRequire(path.join(REPO_ROOT, "functions/package.json"));
const requireFromWeb = createRequire(path.join(REPO_ROOT, "web/package.json"));
const admin = requireFromFunctions("firebase-admin");
const sharp = requireFromWeb("sharp");

function parseArgs(argv) {
  const args = {};
  for (let i = 0; i < argv.length; i++) {
    const token = argv[i];
    if (!token.startsWith("--")) continue;
    const key = token.slice(2);
    const next = argv[i + 1];
    if (!next || next.startsWith("--")) {
      args[key] = true;
    } else {
      args[key] = next;
      i++;
    }
  }
  return args;
}

function assertOutsideRepo(targetPath, flagName) {
  if (!targetPath) {
    throw new Error(`Thiếu tham số ${flagName} (phải là thư mục NẰM NGOÀI repo).`);
  }
  if (isPathInsideDir(targetPath, REPO_ROOT)) {
    throw new Error(`${flagName}="${targetPath}" nằm bên trong repo git. Hãy chọn đường dẫn nằm ngoài repo.`);
  }
}

function initFirebase(bucketName) {
  if (!admin.apps.length) {
    admin.initializeApp({
      credential: admin.credential.applicationDefault(),
      databaseURL: process.env.DATABASE_URL || DEFAULT_DATABASE_URL,
      storageBucket: bucketName || DEFAULT_STORAGE_BUCKET,
    });
  }
  return {
    db: admin.database(),
    bucket: admin.storage().bucket(bucketName || DEFAULT_STORAGE_BUCKET),
  };
}

async function compressWithSharp(rawBuffer, maxDim = 800, targetMaxBytes = 80 * 1024) {
  const base = sharp(rawBuffer)
    .rotate()
    .resize({ width: maxDim, height: maxDim, fit: "inside", withoutEnlargement: true });

  let best = await base.clone().jpeg({ quality: 78, mozjpeg: true }).toBuffer();
  for (const quality of [68, 58, 48]) {
    if (best.length <= targetMaxBytes) break;
    best = await base.clone().jpeg({ quality, mozjpeg: true }).toBuffer();
  }
  return best;
}

async function listTargetStores(db, storesFlag) {
  if (typeof storesFlag === "string" && storesFlag.trim()) {
    return storesFlag
      .split(",")
      .map((s) => s.trim())
      .filter(Boolean);
  }
  // firebase-admin không có shallow() → đọc danh sách chi nhánh qua REST ?shallow=true
  const databaseURL = process.env.DATABASE_URL || DEFAULT_DATABASE_URL;
  const { access_token: token } = await admin.app().options.credential.getAccessToken();
  const res = await fetch(`${databaseURL}/stores.json?shallow=true&access_token=${encodeURIComponent(token)}`);
  if (!res.ok) throw new Error(`Không đọc được danh sách chi nhánh (HTTP ${res.status}). Dùng --stores TRAM01,TRAM02…`);
  const val = await res.json();
  return val && typeof val === "object" ? Object.keys(val).sort() : [];
}

async function runBackup(db, outDir, storeCodes) {
  assertOutsideRepo(outDir, "--out");
  fs.mkdirSync(outDir, { recursive: true });
  const backupData = {
    createdAt: new Date().toISOString(),
    databaseURL: process.env.DATABASE_URL || DEFAULT_DATABASE_URL,
    stores: {},
  };

  for (const code of storeCodes) {
    const snap = await db.ref(`stores/${code}/products`).get();
    const products = snap.exists() ? snap.val() : {};
    const plan = planStoreMigration(code, products);
    backupData.stores[code] = products;
    console.log(
      `[BACKUP] ${code}: ${plan.totalProducts} món, ${plan.withBase64} có imageBase64 (${(plan.totalBase64Bytes / 1024 / 1024).toFixed(2)} MB)`,
    );
  }

  const filePath = path.join(outDir, `products_backup_${Date.now()}.json`);
  fs.writeFileSync(filePath, JSON.stringify(backupData, null, 2), "utf8");
  console.log(`[BACKUP] Đã lưu bản sao lưu tại: ${filePath}`);
  return { filePath, backupData };
}

async function headOk(url) {
  try {
    const res = await fetch(url, { method: "HEAD" });
    return res.ok;
  } catch {
    return false;
  }
}

async function main() {
  const args = parseArgs(process.argv.slice(2));
  const mode = String(args.mode || "").trim();
  const bucketName = String(args.bucket || DEFAULT_STORAGE_BUCKET).trim();

  if (!["backup", "migrate", "verify", "strip-base64", "restore"].includes(mode)) {
    console.error(
      "Cách dùng:\n" +
        "  --mode backup --out /path/outside/repo [--stores TRAM01,TRAM02]\n" +
        "  --mode migrate --backup-dir /path/outside/repo [--bucket BUCKET] [--stores TRAM01] [--dry-run] [--force]\n" +
        "  --mode verify --manifest /path/to/manifest.json\n" +
        "  --mode strip-base64 --manifest /path/to/manifest.json --confirm-verified [--dry-run]\n" +
        "  --mode restore --backup /path/to/products_backup.json [--clear-image-url] [--dry-run]",
    );
    process.exit(1);
  }

  const { db, bucket } = initFirebase(bucketName);

  if (mode === "backup") {
    const storeCodes = await listTargetStores(db, args.stores);
    await runBackup(db, String(args.out || ""), storeCodes);
    return;
  }

  if (mode === "migrate") {
    const backupDir = String(args["backup-dir"] || "");
    const dryRun = args["dry-run"] === true;
    const force = args.force === true;
    assertOutsideRepo(backupDir, "--backup-dir");

    const storeCodes = await listTargetStores(db, args.stores);
    const { filePath: backupFile, backupData } = await runBackup(db, backupDir, storeCodes);
    const manifest = {
      createdAt: new Date().toISOString(),
      bucket: bucketName,
      backupFile,
      dryRun,
      entries: [],
    };

    for (const code of storeCodes) {
      const products = backupData.stores[code];
      const plan = planStoreMigration(code, products, { force });
      console.log(
        `[MIGRATE] ${code}: tổng=${plan.totalProducts}, base64=${plan.withBase64}, đã_có_url=${plan.alreadyMigrated}, cần_chuyển=${plan.toMigrate.length}`,
      );

      for (const item of plan.toMigrate) {
        const rawRec = products[item.productKey];
        const parsed = parseBase64Image(rawRec.imageBase64);
        if (!parsed) {
          console.warn(`[SKIP] ${code}/${item.productKey}: base64 không hợp lệ`);
          continue;
        }
        const jpegBuffer = await compressWithSharp(parsed.buffer);
        const slug = sanitizeStorageSlug(item.hint || item.productKey);
        const objectPath = `stores/${code}/products/${slug}_${sanitizeStorageSlug(item.productKey)}.jpg`;
        const token = crypto.randomUUID();
        const imageUrl = buildFirebaseDownloadUrl(bucketName, objectPath, token);

        if (!dryRun) {
          await bucket.file(objectPath).save(jpegBuffer, {
            resumable: false,
            metadata: {
              contentType: "image/jpeg",
              cacheControl: "public, max-age=31536000, immutable",
              metadata: {
                firebaseStorageDownloadTokens: token,
              },
            },
          });
          await db.ref(`stores/${code}/products/${item.productKey}`).update({ imageUrl });
        }

        manifest.entries.push({
          storeCode: code,
          productKey: item.productKey,
          objectPath,
          imageUrl,
          originalBytes: parsed.buffer.length,
          compressedBytes: jpegBuffer.length,
        });
      }
    }

    const manifestPath = path.join(backupDir, `products_migration_manifest_${Date.now()}.json`);
    fs.writeFileSync(manifestPath, JSON.stringify(manifest, null, 2), "utf8");
    console.log(`[MIGRATE] Hoàn tất ${manifest.entries.length} ảnh (dryRun=${dryRun}). Manifest: ${manifestPath}`);
    return;
  }

  if (mode === "verify") {
    const manifestPath = String(args.manifest || "");
    if (!manifestPath || !fs.existsSync(manifestPath)) {
      throw new Error("Thiếu hoặc không tìm thấy file --manifest.");
    }
    const manifest = JSON.parse(fs.readFileSync(manifestPath, "utf8"));
    let okCount = 0;
    let failCount = 0;
    for (const entry of manifest.entries || []) {
      const ok = await headOk(entry.imageUrl);
      if (ok) okCount++;
      else {
        failCount++;
        console.error(`[VERIFY FAIL] ${entry.storeCode}/${entry.productKey}: ${entry.imageUrl}`);
      }
    }
    console.log(`[VERIFY] OK=${okCount}, FAIL=${failCount}`);
    if (failCount > 0) process.exit(2);
    return;
  }

  if (mode === "strip-base64") {
    if (args["confirm-verified"] !== true) {
      throw new Error("Phải truyền --confirm-verified sau khi đã kiểm tra ảnh trên app, web và /order.");
    }
    const manifestPath = String(args.manifest || "");
    if (!manifestPath || !fs.existsSync(manifestPath)) {
      throw new Error("Thiếu hoặc không tìm thấy file --manifest.");
    }
    const dryRun = args["dry-run"] === true;
    const manifest = JSON.parse(fs.readFileSync(manifestPath, "utf8"));
    let stripped = 0;

    for (const entry of manifest.entries || []) {
      const prodRef = db.ref(`stores/${entry.storeCode}/products/${entry.productKey}`);
      const snap = await prodRef.child("imageUrl").get();
      const liveUrl = snap.exists() ? String(snap.val() || "").trim() : "";
      if (!liveUrl) {
        console.warn(`[STRIP SKIP] ${entry.storeCode}/${entry.productKey}: chưa có imageUrl trong RTDB.`);
        continue;
      }
      const reachable = await headOk(liveUrl);
      if (!reachable) {
        throw new Error(`DỪNG KHẨN CẤP: ${entry.storeCode}/${entry.productKey} URL không trả HTTP 200 (${liveUrl}).`);
      }
      if (!dryRun) {
        await prodRef.update({ imageBase64: null });
      }
      stripped++;
    }
    console.log(`[STRIP] Đã xóa imageBase64 cho ${stripped} món (dryRun=${dryRun}).`);
    return;
  }

  if (mode === "restore") {
    const backupFile = String(args.backup || "");
    if (!backupFile || !fs.existsSync(backupFile)) {
      throw new Error("Thiếu hoặc không tìm thấy file --backup.");
    }
    const dryRun = args["dry-run"] === true;
    const clearImageUrl = args["clear-image-url"] === true;
    const backupData = JSON.parse(fs.readFileSync(backupFile, "utf8"));
    let restored = 0;

    for (const [storeCode, products] of Object.entries(backupData.stores || {})) {
      if (!products || typeof products !== "object") continue;
      for (const [productKey, raw] of Object.entries(products)) {
        if (!raw || typeof raw !== "object" || typeof raw.imageBase64 !== "string" || !raw.imageBase64.trim()) {
          continue;
        }
        const patch = { imageBase64: raw.imageBase64 };
        if (clearImageUrl) {
          patch.imageUrl = raw.imageUrl || null;
        }
        if (!dryRun) {
          await db.ref(`stores/${storeCode}/products/${productKey}`).update(patch);
        }
        restored++;
      }
    }
    console.log(`[RESTORE] Đã khôi phục imageBase64 cho ${restored} món (dryRun=${dryRun}).`);
  }
}

main().catch((err) => {
  console.error("[ERROR]", err instanceof Error ? err.message : err);
  process.exit(1);
});
