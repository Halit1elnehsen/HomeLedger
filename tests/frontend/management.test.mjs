import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { randomUUID } from "node:crypto";
import { JSDOM } from "jsdom";

const html = await readFile(new URL("../../frontend/index.html", import.meta.url), "utf8");
const source = await readFile(new URL("../../frontend/js/app.js", import.meta.url), "utf8");
const until = async (predicate) => {
  for (let i = 0; i < 100; i++) {
    if (predicate()) return;
    await new Promise((r) => setTimeout(r, 10));
  }
  throw new Error("UI update did not complete");
};

async function openApp({ meId, createdBy }) {
  const dom = new JSDOM(html, { url: "https://softhome.test/", runScripts: "outside-only" });
  const w = dom.window;
  w.Headers = Headers;
  w.scrollTo = () => {};
  w.crypto.randomUUID = randomUUID;
  w.HTMLDialogElement.prototype.showModal = function () { this.open = true; };
  w.HTMLDialogElement.prototype.close = function () { this.open = false; this.dispatchEvent(new w.Event("close")); };
  const month = new Date().toISOString().slice(0, 7);
  const workspace = {
    me: { id: meId, name: meId === 11 ? "Yönetici" : "Üye", email: "me@example.org" },
    household: { id: 2, name: "Ev", ownerId: 11, budgetCents: 3000000, setupComplete: true },
    members: [{ id: 11, name: "Yönetici" }, { id: 12, name: "Üye" }],
    expenses: [{ id: 50, name: "Market", cents: 10001, category: "market", payer: 11, createdBy, date: month + "-05", split: [11, 12] }],
    payments: [],
  };
  const requests = [];
  w.fetch = async (path, options = {}) => {
    const method = options.method || "GET";
    if (path === "/api/auth/csrf") return Response.json({ token: "t" });
    if (path === "/api/workspace" && method === "GET") return Response.json(workspace);
    if (method === "GET") return Response.json({ householdId: 2, latestId: 0, unreadCount: 0, items: [] });
    requests.push({ path, method, body: options.body });
    return new Response(null, { status: 204 });
  };
  w.eval(source);
  await until(() => !w.document.querySelector("#app-shell").hidden);
  return { w, requests, month };
}

test("The creator or house manager can edit an expense and the form is prefilled", async () => {
  const { w, requests, month } = await openApp({ meId: 11, createdBy: 12 });
  try {
    w.document.querySelector("[data-detail='50']").click();
    await until(() => w.document.querySelector("[data-edit-expense]"));
    w.document.querySelector("[data-edit-expense]").click();
    assert.equal(w.document.querySelector("#expense-title").textContent, "Harcamayı düzenle");
    assert.equal(w.document.querySelector("#expense-name").value, "Market");
    assert.equal(w.document.querySelector("#expense-amount").value, "100,01");
    assert.equal(w.document.querySelector("#expense-date").value, month + "-05");
    assert.equal(w.document.querySelector(".receipt-field").hidden, false);
    w.document.querySelector("#expense-amount").value = "120,50";
    w.document.querySelector("#expense-form").dispatchEvent(new w.Event("submit", { cancelable: true, bubbles: true }));
    await until(() => requests.length === 1);
    assert.equal(requests[0].method, "PUT");
    assert.equal(requests[0].path, "/api/workspace/expenses/50");
    const body = JSON.parse(requests[0].body);
    assert.equal(body.cents, 12050);
    assert.deepEqual(body.participantIds, [11, 12]);
  } finally {
    w.close();
  }
});

test("Deleting an expense needs a confirmation; other housemates see no edit or delete controls", async () => {
  const manager = await openApp({ meId: 11, createdBy: 12 });
  try {
    manager.w.document.querySelector("[data-detail='50']").click();
    await until(() => manager.w.document.querySelector("[data-delete-expense]"));
    manager.w.document.querySelector("[data-delete-expense]").click();
    assert.equal(manager.requests.length, 0, "nothing is deleted before confirming");
    manager.w.document.querySelector("[data-confirm-delete]").click();
    await until(() => manager.requests.length === 1);
    assert.equal(manager.requests[0].method, "DELETE");
    assert.equal(manager.requests[0].path, "/api/workspace/expenses/50");
  } finally {
    manager.w.close();
  }
  const other = await openApp({ meId: 12, createdBy: 11 });
  try {
    other.w.document.querySelector("[data-detail='50']").click();
    await until(() => other.w.document.querySelector("#info-dialog").open);
    assert.equal(other.w.document.querySelector("[data-edit-expense]"), null);
    assert.equal(other.w.document.querySelector("[data-delete-expense]"), null);
  } finally {
    other.w.close();
  }
});

test("Profile offers in-app account deletion that explains the consequences first", async () => {
  const { w, requests } = await openApp({ meId: 11, createdBy: 11 });
  try {
    w.location.hash = "profile";
    w.dispatchEvent(new w.Event("hashchange"));
    await until(() => w.document.querySelector("[data-action='delete-account']"));
    w.document.querySelector("[data-action='delete-account']").click();
    assert.match(w.document.querySelector("#info-content").textContent, /kalıcı olarak silinir/);
    assert.equal(requests.length, 0);
    w.document.querySelector("[data-confirm-account-delete]").click();
    await until(() => requests.length === 1);
    assert.equal(requests[0].method, "DELETE");
    assert.equal(requests[0].path, "/api/account");
  } finally {
    w.close();
  }
});
