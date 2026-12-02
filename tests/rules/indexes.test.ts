import { describe, it, expect, beforeAll, afterAll, beforeEach } from "vitest";
import { initializeTestEnvironment, RulesTestEnvironment, assertSucceeds } from "@firebase/rules-unit-testing";
import * as fs from "fs";
import * as path from "path";

const rulesPath = path.resolve(__dirname, "../../database.rules.json");
const rulesContent = fs.readFileSync(rulesPath, "utf8");
const parsedRules = JSON.parse(rulesContent);

function resolveEmulatorHost(): { host: string; port: number } {
  const env = process.env.FIREBASE_DATABASE_EMULATOR_HOST;
  if (env && env.includes(":")) {
    const idx = env.lastIndexOf(":");
    return { host: env.substring(0, idx), port: Number(env.substring(idx + 1)) };
  }
  return { host: "127.0.0.1", port: 9000 };
}

let testEnv: RulesTestEnvironment;

beforeAll(async () => {
  const { host, port } = resolveEmulatorHost();
  testEnv = await initializeTestEnvironment({
    projectId: "demo-tram-pos",
    database: { rules: rulesContent, host, port },
  });
  await testEnv.clearDatabase();
}, 30_000);

afterAll(async () => {
  if (testEnv) await testEnv.cleanup();
});

beforeEach(async () => {
  await env().clearDatabase();
  await env().withSecurityRulesDisabled(async (context) => {
    const d = context.database();
    await d.ref("userIndex/cashier_uid/TRAM01").set(true);
    await d.ref("stores/TRAM01/users/cashier_uid").set({
      username: "cashier1",
      fullName: "Thu Ngân 1",
      roleId: "cashier",
      isActive: true,
    });
    await d.ref("stores/TRAM01/bills/b1").set({
      id: "b1",
      billCode: "HD-261203-0001",
      status: "PAID",
      createdAt: 1000,
      closedAt: 2000,
      timestamp: 2000,
      subTotal: 30000,
      finalAmount: 30000,
    });
    await d.ref("stores/TRAM01/bills/b2").set({
      id: "b2",
      billCode: "HD-261203-0002",
      status: "CANCELLED",
      createdAt: 1500,
      closedAt: 2500,
      cancelledAt: 5000,
      timestamp: 2500,
      subTotal: 20000,
      finalAmount: 20000,
    });
    await d.ref("stores/TRAM01/history/b1").set({
      id: "b1",
      billCode: "HD-261203-0001",
      status: "PAID",
      createdAt: 1000,
      closedAt: 2000,
      timestamp: 2000,
      subTotal: 30000,
      finalAmount: 30000,
    });
    await d.ref("stores/TRAM01/history/b2").set({
      id: "b2",
      billCode: "HD-261203-0002",
      status: "CANCELLED",
      createdAt: 1500,
      closedAt: 2500,
      cancelledAt: 5000,
      timestamp: 2500,
      subTotal: 20000,
      finalAmount: 20000,
    });
    await d.ref("stores/TRAM01/kitchen_orders/k1").set({
      tableName: "Bàn 1",
      itemsJson: "[]",
      timestamp: 3000,
      isDone: false,
    });
    await d.ref("stores/TRAM01/online_orders/o1").set({
      tableName: "Bàn 2",
      tableZone: "Trong",
      itemsJson: "[]",
      status: "PENDING",
      type: "ORDER",
      timestamp: 4000,
    });
    await d.ref("stores/TRAM01/staff_calls/c1").set({
      message: "Ra món",
      createdAt: 4500,
      timestamp: 4500,
    });
    await d.ref("stores/TRAM01/cash_shifts/s1").set({
      id: "s1",
      shiftCode: "CA1",
      staffUid: "cashier_uid",
      staffUsername: "cashier1",
      openedAt: 500,
      status: "OPEN",
    });
  });
});

function env(): RulesTestEnvironment {
  if (!testEnv) throw new Error("Database Emulator not initialized");
  return testEnv;
}

describe("RTDB .indexOn cho truy vấn giới hạn theo thời gian", () => {
  it("khai báo đủ .indexOn trên bills, history, kitchen_orders, online_orders, staff_calls, cash_shifts", () => {
    const store = parsedRules.rules.stores.$storeCode;
    expect(store.bills[".indexOn"]).toEqual(expect.arrayContaining(["createdAt", "timestamp", "cancelledAt", "closedAt"]));
    expect(store.history[".indexOn"]).toEqual(expect.arrayContaining(["createdAt", "timestamp", "cancelledAt"]));
    expect(store.kitchen_orders[".indexOn"]).toEqual(expect.arrayContaining(["timestamp"]));
    expect(store.online_orders[".indexOn"]).toEqual(expect.arrayContaining(["timestamp"]));
    expect(store.staff_calls[".indexOn"]).toEqual(expect.arrayContaining(["createdAt", "timestamp"]));
    expect(store.cash_shifts[".indexOn"]).toEqual(expect.arrayContaining(["openedAt"]));
  });

  it("truy vấn orderByChild().startAt().endAt() hoạt động trên emulator", async () => {
    const db = env().authenticatedContext("cashier_uid").database();

    const billsByTs = await assertSucceeds(db.ref("stores/TRAM01/bills").orderByChild("timestamp").startAt(1800).endAt(3000).get());
    expect(Object.keys(billsByTs.val() || {}).sort()).toEqual(["b1", "b2"]);

    const billsByCreated = await assertSucceeds(db.ref("stores/TRAM01/bills").orderByChild("createdAt").startAt(900).endAt(1200).get());
    expect(Object.keys(billsByCreated.val() || {})).toEqual(["b1"]);

    const billsByCancelled = await assertSucceeds(db.ref("stores/TRAM01/bills").orderByChild("cancelledAt").startAt(4000).endAt(6000).get());
    expect(Object.keys(billsByCancelled.val() || {})).toEqual(["b2"]);

    const histByTs = await assertSucceeds(db.ref("stores/TRAM01/history").orderByChild("timestamp").startAt(1800).endAt(3000).get());
    expect(Object.keys(histByTs.val() || {}).sort()).toEqual(["b1", "b2"]);

    const histByCancelled = await assertSucceeds(db.ref("stores/TRAM01/history").orderByChild("cancelledAt").startAt(4000).endAt(6000).get());
    expect(Object.keys(histByCancelled.val() || {})).toEqual(["b2"]);

    const kitchenSnap = await assertSucceeds(db.ref("stores/TRAM01/kitchen_orders").orderByChild("timestamp").startAt(2000).get());
    expect(Object.keys(kitchenSnap.val() || {})).toEqual(["k1"]);

    const onlineSnap = await assertSucceeds(db.ref("stores/TRAM01/online_orders").orderByChild("timestamp").startAt(3500).get());
    expect(Object.keys(onlineSnap.val() || {})).toEqual(["o1"]);

    const callsSnap = await assertSucceeds(db.ref("stores/TRAM01/staff_calls").orderByChild("createdAt").startAt(4000).get());
    expect(Object.keys(callsSnap.val() || {})).toEqual(["c1"]);

    const shiftsSnap = await assertSucceeds(db.ref("stores/TRAM01/cash_shifts").orderByChild("openedAt").startAt(400).endAt(600).get());
    expect(Object.keys(shiftsSnap.val() || {})).toEqual(["s1"]);
  });
});
