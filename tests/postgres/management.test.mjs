import test from "node:test";
import assert from "node:assert/strict";
import { createDatabase } from "./harness.mjs";

test("Expenses can be edited and deleted only by their creator or the house manager", async () => {
  const { db, as, call } = await createDatabase();
  try {
    await as(1);
    await call("setup_house", ["Test evi", 100000]);
    const invite = await call("invite");
    await as(2);
    await call("workspace");
    await call("join", [invite.code]);
    await as(3);
    await call("workspace");
    await as(1);
    const w = await call("workspace");
    const [owner, member] = w.members.map((m) => m.id);
    const base = { name: "Market", cents: 10001, payerId: owner, date: "2026-12-02", category: "market", participantIds: [owner, member] };
    const { id } = await call("create_expense", [base, null, null]);
    assert.equal((await call("workspace")).expenses[0].createdBy, owner);

    // A non-creator housemate cannot touch the expense; a stranger cannot even see it.
    await as(2);
    await assert.rejects(call("update_expense", [id, base]), /yalnızca kaydı ekleyen/);
    await assert.rejects(call("delete_expense", [id]), /yalnızca kaydı ekleyen/);
    await as(3);
    await assert.rejects(call("update_expense", [id, base]), /yalnızca kaydı ekleyen/);

    // The creator edits: amount, split and category are recalculated to the cent.
    await as(1);
    await call("update_expense", [id, { ...base, name: "Market 2", cents: 9999, category: "food", participantIds: [owner, member] }]);
    const edited = (await call("workspace")).expenses[0];
    assert.equal(edited.name, "Market 2");
    assert.equal(edited.cents, 9999);
    assert.equal(edited.category, "food");
    await db.exec("RESET ROLE");
    const owed = (await db.query('SELECT "OwedAmount" FROM "ExpenseParticipants" WHERE "ExpenseId"=$1 ORDER BY "Id"', [id])).rows.map((r) => Number(r.OwedAmount));
    assert.deepEqual(owed, [50, 49.99]);
    await as(1);
    await assert.rejects(call("update_expense", [id, { ...base, cents: 0 }]), /kontrol et/);
    await assert.rejects(call("update_expense", [id, { ...base, participantIds: [owner, owner] }]), /kontrol et/);

    // A member's expense can be deleted by the manager; housemates are notified.
    await as(2);
    const mine = await call("create_expense", [{ ...base, payerId: member }, null, null]);
    await as(1);
    const result = await call("delete_expense", [mine.id]);
    assert.equal(result.path, null);
    assert.equal((await call("workspace")).expenses.length, 1);
    await as(2);
    assert.match((await call("notifications")).items[0].message, /harcamasını sildi/);
  } finally {
    await db.close();
  }
});

test("Account deletion anonymises the person, hands over the house and erases a house left empty", async () => {
  const { db, as, call } = await createDatabase();
  try {
    await as(1);
    await call("setup_house", ["Test evi", 100000]);
    const invite = await call("invite");
    await as(2);
    await call("workspace");
    await call("join", [invite.code]);
    await as(1);
    const w = await call("workspace");
    const [owner, member] = w.members.map((m) => m.id);
    await call("create_expense", [{ name: "Kira", cents: 20000, payerId: owner, date: "2026-12-01", category: "home", participantIds: [owner, member] }, null, null]);

    // Owner leaves: ownership passes on, the old invite dies, records stay.
    assert.deepEqual(await call("delete_account"), { paths: [] });
    await db.exec("RESET ROLE");
    const gone = (await db.query('SELECT "Username","Email","AuthUserId","EmailConfirmed" FROM "Users" WHERE "Id"=$1', [owner])).rows[0];
    assert.equal(gone.Username, "Eski ev arkadaşı");
    assert.match(gone.Email, /^deleted-\d+@softhome\.invalid$/);
    assert.equal(gone.AuthUserId, null);
    assert.equal(gone.EmailConfirmed, false);
    await as(2);
    const after = await call("workspace");
    assert.equal(after.household.ownerId, member);
    assert.equal(after.members.length, 1);
    assert.equal(after.expenses.length, 1);
    assert.match((await call("notifications")).items[0].message, /hesabını sildi/);

    // Last member leaves: the house and all its records disappear.
    await db.exec("RESET ROLE");
    await db.query("INSERT INTO storage.objects(bucket_id,name) VALUES ('softhome-receipts','x/a.jpg')");
    await db.query('UPDATE "Expenses" SET "ReceiptStoragePath"=\'x/a.jpg\',"ReceiptContentType"=\'image/jpeg\'');
    await as(2);
    assert.deepEqual(await call("delete_account"), { paths: ["x/a.jpg"] });
    await db.exec("RESET ROLE");
    for (const table of ["Expenses", "ExpenseParticipants", "Payments", "HouseholdActivities"])
      assert.equal((await db.query(`SELECT count(*)::int n FROM "${table}"`)).rows[0].n, 0, table);
    assert.equal((await db.query('SELECT count(*)::int n FROM "Households" WHERE "Id"=$1', [w.household.id])).rows[0].n, 0);
  } finally {
    await db.close();
  }
});
