import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { JSDOM } from "jsdom";
const source = await readFile(
  new URL("../../frontend/js/supabase-api.js", import.meta.url),
  "utf8",
);
test("Recovery verifies a recovery OTP, retries password failure without reusing the OTP, and signs out all sessions", async () => {
  const dom = new JSDOM("", { runScripts: "outside-only" }),
    w = dom.window;
  let verify = 0,
    updates = 0,
    signouts = 0;
  w.SOFTHOME_CONFIG = {
    mode: "supabase",
    url: "https://example.invalid",
    publishableKey: "synthetic-public-key",
  };
  w.SoftHomeSupabase = {
    createClient: () => ({
      auth: {
        verifyOtp: async (body) => {
          verify++;
          assert.equal(body.type, "recovery");
          assert.equal(body.token, "123456");
          return { data: { session: { access_token: "synthetic-only" } } };
        },
        updateUser: async (body) => {
          updates++;
          assert.equal(body.password, "new-synthetic-password");
          return updates === 1
            ? { error: { code: "weak_password", status: 400 } }
            : { error: null };
        },
        signOut: async (body) => {
          signouts++;
          assert.equal(body.scope, "global");
          return { error: null };
        },
      },
    }),
  };
  try {
    w.eval(source);
    const options = {
      method: "POST",
      body: JSON.stringify({
        email: "synthetic@example.invalid",
        code: "123456",
        password: "new-synthetic-password",
      }),
    };
    await assert.rejects(
      w.SoftHomeRemote.request("/api/auth/reset-code", options),
    );
    assert.equal(signouts, 0);
    const result = await w.SoftHomeRemote.request(
      "/api/auth/reset-code",
      options,
    );
    assert.match(result.message, /Şifren yenilendi/);
    assert.equal(verify, 1);
    assert.equal(updates, 2);
    assert.equal(signouts, 1);
  } finally {
    w.close();
  }
});

test("Expense edit, expense delete and account deletion use the right private endpoints", async () => {
  const dom = new JSDOM("", { runScripts: "outside-only" }),
    w = dom.window,
    rpcCalls = [],
    fetchCalls = [];
  let signouts = 0;
  w.SOFTHOME_CONFIG = {
    mode: "supabase",
    url: "https://example.invalid",
    publishableKey: "synthetic-public-key",
    receiptFunction: "softhome-receipts",
  };
  w.fetch = async (url, options) => {
    fetchCalls.push([String(url), options.method]);
    return { ok: true, status: 204 };
  };
  w.SoftHomeSupabase = {
    createClient: () => ({
      auth: {
        getSession: async () => ({
          data: { session: { access_token: "synthetic-only" } },
          error: null,
        }),
        signOut: async (body) => {
          signouts++;
          assert.equal(body.scope, "local");
          return { error: null };
        },
      },
      rpc: async (name, args) => {
        rpcCalls.push([name, args]);
        return { data: null, error: null };
      },
    }),
  };
  try {
    w.eval(source);
    const payload = { name: "Market", cents: 1250, category: "market" };
    await w.SoftHomeRemote.request("/api/workspace/expenses/42", {
      method: "PUT",
      body: JSON.stringify(payload),
    });
    // JSON round-trip: the call arguments were built inside the JSDOM realm.
    assert.deepEqual(JSON.parse(JSON.stringify(rpcCalls)), [
      ["softhome_update_expense", { expense_id: 42, payload }],
    ]);
    await w.SoftHomeRemote.request("/api/workspace/expenses/42", {
      method: "DELETE",
    });
    assert.deepEqual(fetchCalls.at(-1), [
      "https://example.invalid/functions/v1/softhome-receipts?expenseId=42",
      "DELETE",
    ]);
    await w.SoftHomeRemote.request("/api/account", { method: "DELETE" });
    assert.deepEqual(fetchCalls.at(-1), [
      "https://example.invalid/functions/v1/softhome-receipts",
      "DELETE",
    ]);
    assert.equal(signouts, 1);
    await assert.rejects(
      w.SoftHomeRemote.request("/api/workspace/expenses/42", { method: "PATCH" }),
      /kullanılamıyor/,
    );
  } finally {
    w.close();
  }
});
