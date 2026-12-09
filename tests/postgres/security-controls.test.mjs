import test from "node:test";
import assert from "node:assert/strict";
import { createDatabase } from "./harness.mjs";

const expensePayload = (payerId, participantIds, name = "Market") => ({
  name,
  cents: 12345,
  payerId,
  date: "2026-12-03",
  category: "market",
  participantIds,
});

test("a receipt belongs to its uploader, one expense, and is only removed after its last reference", async () => {
  const { db, as, call } = await createDatabase();
  try {
    await as(1);
    await call("setup_house", ["Receipt test", 100000]);
    const invite = await call("invite");
    await as(2);
    await call("workspace");
    await call("join", [invite.code]);
    await as(1);
    const workspace = await call("workspace");
    const [owner, member] = workspace.members.map((person) => person.id);
    const path = workspace.household.id + "/00000000-0000-4000-8000-000000000001.jpg";

    await db.exec("RESET ROLE");
    await db.query("INSERT INTO storage.objects(bucket_id,name) VALUES ('softhome-receipts',$1)", [path]);
    await db.query(
      "INSERT INTO public.softhome_receipt_objects(path,household_id,uploaded_by,state) VALUES ($1,$2,$3,'available')",
      [path, workspace.household.id, "00000000-0000-0000-0000-000000000001"],
    );
    await as(1);
    const first = await call("create_expense", [
      expensePayload(owner, [owner, member], "Receipt expense"),
      path,
      "image/jpeg",
    ]);
    await db.exec("RESET ROLE");
    const attached = (await db.query(
      "SELECT state,expense_id FROM public.softhome_receipt_objects WHERE path=$1",
      [path],
    )).rows[0];
    assert.equal(attached.state, "attached");
    assert.equal(attached.expense_id, first.id);

    await as(1);
    await assert.rejects(
      call("create_expense", [expensePayload(owner, [owner, member]), path, "image/jpeg"]),
      /Bu fatura fotoğrafını/,
    );
    await as(2);
    await assert.rejects(
      call("create_expense", [expensePayload(member, [member], "Stolen receipt"), path, "image/jpeg"]),
      /Bu fatura fotoğrafını/,
    );

    await as(1);
    const second = await call("create_expense", [expensePayload(owner, [owner, member], "Legacy shared path"), null, null]);
    await db.exec("RESET ROLE");
    await db.exec('ALTER TABLE public."Expenses" DISABLE TRIGGER softhome_track_receipt_update');
    await db.query(
      'UPDATE public."Expenses" SET "ReceiptStoragePath"=$1,"ReceiptContentType"=$2 WHERE "Id"=$3',
      [path, "image/jpeg", second.id],
    );
    await db.exec('ALTER TABLE public."Expenses" ENABLE TRIGGER softhome_track_receipt_update');

    await as(1);
    assert.equal((await call("receipt_info", [second.id])).canRemove, false);
    assert.deepEqual(await call("delete_expense", [first.id]), { path: null });
    await db.exec("RESET ROLE");
    assert.equal((await db.query(
      "SELECT state FROM public.softhome_receipt_objects WHERE path=$1",
      [path],
    )).rows[0].state, "attached");

    await as(1);
    assert.deepEqual(await call("delete_expense", [second.id]), { path });
    await db.exec("RESET ROLE");
    assert.equal((await db.query(
      "SELECT state FROM public.softhome_receipt_objects WHERE path=$1",
      [path],
    )).rows[0].state, "retired");
    await as(1);
    await assert.rejects(
      call("create_expense", [expensePayload(owner, [owner, member]), path, "image/jpeg"]),
      /Bu fatura fotoğrafını/,
    );
  } finally {
    await db.close();
  }
});

test("push claims allow one delivery per expense and cap an actor at ten per minute", async () => {
  const { db, as, call } = await createDatabase();
  try {
    await as(1);
    await call("setup_house", ["Push test", 100000]);
    const invite = await call("invite");
    await as(2);
    await call("workspace");
    await call("join", [invite.code]);
    await as(1);
    const workspace = await call("workspace");
    const [owner, member] = workspace.members.map((person) => person.id);
    const expenseIds = [];
    for (let i = 0; i < 11; i++) {
      const expense = await call("create_expense", [
        expensePayload(owner, [owner, member], "Push " + i),
        null,
        null,
      ]);
      expenseIds.push(expense.id);
    }

    assert.equal(await call("claim_expense_push", [expenseIds[0]]), "claimed");
    assert.equal(await call("claim_expense_push", [expenseIds[0]]), "duplicate");
    await db.exec("RESET ROLE");
    await db.exec("SET ROLE service_role");
    await db.query("SELECT public.softhome_finish_expense_push($1,true)", [expenseIds[0]]);
    await db.exec("RESET ROLE");
    await as(1);
    assert.equal(await call("claim_expense_push", [expenseIds[0]]), "duplicate");

    for (const id of expenseIds.slice(1, 10)) {
      assert.equal(await call("claim_expense_push", [id]), "claimed");
    }
    assert.equal(await call("claim_expense_push", [expenseIds[10]]), "rate_limited");

    await as(2);
    await assert.rejects(call("claim_expense_push", [expenseIds[0]]), /Bu harcama için bildirim/);
    await assert.rejects(
      call("finish_expense_push", [expenseIds[0], true]),
      /permission denied/i,
    );
    await assert.rejects(
      db.query("SELECT count(*) FROM softhome_private.expense_push_deliveries"),
      /permission denied/i,
    );
  } finally {
    await db.close();
  }
});
