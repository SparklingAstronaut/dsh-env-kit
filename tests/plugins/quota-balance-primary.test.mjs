import assert from "node:assert/strict";
import test from "node:test";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

// Test the plugin files extracted from the public payload by tools/run-plugin-tests.py.
const ROOT = process.env.DSH_KIT_PLUGIN_ROOT;
if (!ROOT) throw new Error("DSH_KIT_PLUGIN_ROOT must point to extracted payload plugins");
const INSTALLED = join(ROOT, "dsh-quota-dashboard");
const { shapeDeepSeekBalance } = await import(
  pathToFileURL(`${INSTALLED}/lib/data.js`).href + `?t=${Date.now()}`
);

function rawPayload(infos, isAvailable = true) {
  return {
    is_available: isAvailable,
    balance_infos: infos.map((info) => ({
      currency: info.currency,
      total_balance: info.total,
      granted_balance: info.granted ?? "0.00",
      topped_up_balance: info.toppedUp ?? info.total,
    })),
  };
}

const USD_ZERO = { currency: "USD", total: "0.00", granted: "0.00", toppedUp: "0.00" };
const CNY_FUNDED = { currency: "CNY", total: "50.49", granted: "0.00", toppedUp: "50.49" };

test("funded CNY wallet is primary when API returns USD zero wallet first", () => {
  const shaped = shapeDeepSeekBalance(rawPayload([USD_ZERO, CNY_FUNDED], true));
  assert.equal(shaped.ok, true);
  assert.equal(shaped.primary.currency, "CNY", "must pick the funded wallet, not blindly balance_infos[0]");
  assert.equal(shaped.primary.total, 50.49);
  assert.deepEqual(shaped.infos.map((info) => info.currency), ["USD", "CNY"], "preserve raw wallet list");
});

test("funded CNY wallet is primary when API returns CNY first", () => {
  const shaped = shapeDeepSeekBalance(rawPayload([CNY_FUNDED, USD_ZERO], true));
  assert.equal(shaped.primary.currency, "CNY");
  assert.equal(shaped.primary.total, 50.49);
});

test("all-zero wallets keep the first entry as fallback regardless of order", () => {
  const usdZero = { currency: "USD", total: "0.00" };
  const cnyZero = { currency: "CNY", total: "0.00" };
  const a = shapeDeepSeekBalance(rawPayload([usdZero, cnyZero], false));
  const b = shapeDeepSeekBalance(rawPayload([cnyZero, usdZero], false));
  assert.equal(a.primary.currency, "USD");
  assert.equal(b.primary.currency, "CNY");
  assert.equal(a.isAvailable, false);
  assert.equal(b.isAvailable, false);
});

test("negative-only wallet still shows signed balance and unavailable flag", () => {
  const shaped = shapeDeepSeekBalance(
    rawPayload([{ currency: "CNY", total: "-0.01", granted: "0.00", toppedUp: "-0.01" }], false),
  );
  assert.equal(shaped.primary.currency, "CNY");
  assert.equal(shaped.primary.total, -0.01);
  assert.equal(shaped.isAvailable, false);
});

test("a funded wallet wins over a negative wallet in either order", () => {
  const negative = { currency: "USD", total: "-0.01" };
  for (const infos of [[negative, CNY_FUNDED], [CNY_FUNDED, negative]]) {
    const shaped = shapeDeepSeekBalance(rawPayload(infos, true));
    assert.equal(shaped.primary.currency, "CNY");
    assert.ok(shaped.primary.total > 0);
  }
});

test("no balance_infos does not throw and keeps primary null", () => {
  const shaped = shapeDeepSeekBalance({ is_available: false, balance_infos: [] });
  assert.equal(shaped.ok, true);
  assert.equal(shaped.primary, null);
});
