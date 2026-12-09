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
    const { id: expenseId } = await call("create_expense", [{ name: "Kira", cents: 20000, payerId: owner, date: "2026-12-01", category: "home", participantIds: [owner, member] }, null, null]);

    // Owner leaves: ownership passes on, the old invite dies, records stay.
    assert.deepEqual(await call("delete_account"), { paths: [] });
    await db.exec("RESET ROLE");
    const gone = (await db.query('SELECT "Username","Email","AuthUserId","EmailConfirmed" FROM "Users" WHERE "Id"=$1', [owner])).rows[0];
    assert.equal(gone.Username, "Eski ev arkadaşı");
    assert.match(gone.Email, /^deleted-\d+@softhome\.invalid$/);
    assert.equal(gone.AuthUserId, "00000000-0000-0000-0000-000000000001");
    assert.equal(gone.EmailConfirmed, false);
    await db.query("DELETE FROM auth.users WHERE id=$1", [gone.AuthUserId]);
    assert.equal((await db.query('SELECT "AuthUserId" FROM public."Users" WHERE "Id"=$1', [owner])).rows[0].AuthUserId, null);
    await as(2);
    const after = await call("workspace");
    assert.equal(after.household.ownerId, member);
    assert.equal(after.members.length, 1);
    assert.equal(after.expenses.length, 1);
    assert.deepEqual(after.formerMembers, [{ id: owner }]);
    assert.deepEqual(after.expenses[0].split, [owner, member]);
    assert.match((await call("notifications")).items[0].message, /hesabını sildi/);

    // A remaining housemate can edit the record without erasing the former member's share.
    await call("update_expense", [expenseId, { name: "Kira güncellendi", cents: 21000, payerId: owner, date: "2026-12-01", category: "home", participantIds: [owner, member] }]);
    const retained = await call("workspace");
    assert.equal(retained.expenses[0].name, "Kira güncellendi");
    assert.deepEqual(retained.expenses[0].split, [owner, member]);

    // Last member leaves: the house and all its records disappear.
    const path = w.household.id + "/00000000-0000-4000-8000-000000000001.jpg";
    await db.exec("RESET ROLE");
    await db.query("INSERT INTO storage.objects(bucket_id,name) VALUES ('softhome-receipts',$1)", [path]);
    await db.query(
      "INSERT INTO public.softhome_receipt_objects(path,household_id,uploaded_by,state) VALUES ($1,$2,$3,'available')",
      [path, w.household.id, "00000000-0000-0000-0000-000000000002"],
    );
    await as(2);
    await call("replace_receipt", [expenseId, path, "image/jpeg"]);
    assert.deepEqual(await call("delete_account"), { paths: [path] });    await db.exec("RESET ROLE");
    for (const table of ["Expenses", "ExpenseParticipants", "Payments", "HouseholdActivities"])
      assert.equal((await db.query(`SELECT count(*)::int n FROM "${table}"`)).rows[0].n, 0, table);
    assert.equal((await db.query('SELECT count(*)::int n FROM "Households" WHERE "Id"=$1', [w.household.id])).rows[0].n, 0);
  } finally {
    await db.close();
  }
});

test("Account deletion preflight can be retried before cleanup", async () => {
  const { db, as, call } = await createDatabase();
  try {
    await as(1);
    await call("setup_house", ["Tek kişilik ev", 100000]);
    const w = await call("workspace");
    const path = `${w.household.id}/00000000-0000-4000-8000-000000000001.jpg`;
    await db.exec("RESET ROLE");
    await db.query("INSERT INTO storage.objects(bucket_id,name) VALUES ('softhome-receipts',$1)", [path]);
    await db.query(
      "INSERT INTO public.softhome_receipt_objects(path,household_id,uploaded_by,state) VALUES ($1,$2,$3,'available')",
      [path, w.household.id, "00000000-0000-0000-0000-000000000001"],
    );
    await as(1);
    await call("create_expense", [{ name: "Kira", cents: 5000, payerId: w.me.id, date: "2026-12-01", category: "home", participantIds: [w.me.id] }, path, "image/jpeg"]);

    assert.deepEqual(await call("account_deletion_receipts"), { paths: [path] });
    await assert.rejects(call("workspace"), /Hesap silme işlemi sürüyor/);
    assert.deepEqual(await call("account_deletion_receipts"), { paths: [path] });
    assert.deepEqual(await call("delete_account"), { paths: [] });
    assert.deepEqual(await call("delete_account"), { paths: [] });

    await db.exec("RESET ROLE");
    const deleted = (await db.query('SELECT "AccountDeletionPending","AccountDeletionFinalized" FROM public."Users" WHERE "Id"=$1', [w.me.id])).rows[0];
    assert.equal(deleted.AccountDeletionPending, true);
    assert.equal(deleted.AccountDeletionFinalized, true);
    assert.equal((await db.query('SELECT count(*)::int n FROM public."Expenses"')).rows[0].n, 0);
    assert.equal((await db.query('SELECT count(*)::int n FROM public."Households"')).rows[0].n, 0);
  } finally {
    await db.close();
  }
});

test("Payments use UTC month boundaries and repeated request IDs do not double count", async () => {
  const { db, as, call } = await createDatabase();
  try {
    await as(1);
    await call("setup_house", ["Ortak ev", 100000]);
    const invite = await call("invite");
    await as(2);
    await call("workspace");
    await call("join", [invite.code]);
    await as(1);
    const w = await call("workspace");
    const [owner, member] = w.members.map((m) => m.id);
    const { id } = await call("create_expense", [{ name: "Market", cents: 10000, payerId: owner, date: "2026-12-01", category: "market", participantIds: [owner, member] }, null, null]);
    await db.exec("RESET ROLE");
    await db.query('UPDATE public."Expenses" SET "OccurredAt"=$1 WHERE "Id"=$2', ["2026-11-30T23:30:00Z", id]);
    await as(2);

    const december = { fromUserId: member, toUserId: owner, cents: 1, month: "2026-12", requestId: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa" };
    await assert.rejects(call("payment", [december]), /Bakiyeler/);
    const november = { ...december, cents: 5000, month: "2026-11" };
    await call("payment", [november]);
    await call("payment", [november]);
    assert.equal((await call("workspace")).payments.length, 1);
    await assert.rejects(call("payment", [{ ...november, cents: 4999 }]), /bilgileri değişmiş/);
  } finally {
    await db.close();
  }
});
