-- Keep lazy account linking compatible with the explicit create-or-join screen.
CREATE OR REPLACE FUNCTION softhome_private.actor()
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE uid uuid:=softhome_private.identity(); account record; me public."Users"%ROWTYPE; hid integer; display_name text; house_name text;
BEGIN
 PERFORM pg_advisory_xact_lock(hashtextextended(uid::text, 0));
 SELECT * INTO me FROM public."Users" WHERE "AuthUserId"=uid;
 IF FOUND THEN
  IF me."AccountDeletionPending" THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Hesap silme işlemi sürüyor. Tekrar dene.'; END IF;
  RETURN me."Id";
 END IF;
 SELECT email, raw_user_meta_data INTO account FROM auth.users WHERE id=uid;
 SELECT * INTO me FROM public."Users" WHERE "AuthUserId" IS NULL AND lower("Email")=lower(account.email) ORDER BY "Id" LIMIT 1 FOR UPDATE;
 IF FOUND THEN
  UPDATE public."Users" SET "AuthUserId"=uid,"NormalizedEmail"=upper(trim(account.email)),"EmailConfirmed"=true,
    "VerificationTokenHash"=NULL,"VerificationExpiresAt"=NULL,"FailedLogins"=0,"LockedUntil"=NULL WHERE "Id"=me."Id";
 ELSE
  display_name:=left(coalesce(nullif(trim(account.raw_user_meta_data->>'name'),''),'Ev arkadaşı'),80);
  INSERT INTO public."Users" ("Username","Email","NormalizedEmail","PasswordHash","EmailConfirmed","FailedLogins","AuthUserId")
    VALUES (display_name,account.email,upper(trim(account.email)),'',true,0,uid) RETURNING * INTO me;
 END IF;
 IF me."HouseholdId" IS NULL THEN
  house_name:=left(coalesce(nullif(trim(account.raw_user_meta_data->>'householdName'),''),'Evim'),80);
  INSERT INTO public."Households" ("Name","OwnerId","MonthlyBudget","SetupCompleted")
    VALUES (house_name,me."Id",30000,false) RETURNING "Id" INTO hid;
  UPDATE public."Users" SET "HouseholdId"=hid WHERE "Id"=me."Id";
 END IF;
 RETURN me."Id";
END $fn$;

-- Acquire the per-user actor lock before household locks to match the lock order
-- used by normal workspace/payment calls and avoid a delete-vs-payment deadlock.
CREATE OR REPLACE FUNCTION softhome_private.account_deletion_receipts()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE uid uuid:=softhome_private.identity(); mid integer; hid integer; pending boolean; finalized boolean; others integer; paths jsonb:='[]'::jsonb;
BEGIN
 SELECT "AccountDeletionPending","AccountDeletionFinalized" INTO pending,finalized
  FROM public."Users" WHERE "AuthUserId"=uid;
 IF NOT FOUND OR NOT pending THEN PERFORM softhome_private.actor(); END IF;
 SELECT "Id","HouseholdId" INTO mid,hid FROM public."Users" WHERE "AuthUserId"=uid;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Hesap bulunamadı.'; END IF;
 IF hid IS NOT NULL THEN
  PERFORM 1 FROM public."Households" WHERE "Id"=hid FOR UPDATE;
  PERFORM 1 FROM public."Users" WHERE "HouseholdId"=hid ORDER BY "Id" FOR UPDATE;
 END IF;
 SELECT "Id","HouseholdId","AccountDeletionPending","AccountDeletionFinalized" INTO mid,hid,pending,finalized
  FROM public."Users" WHERE "AuthUserId"=uid FOR UPDATE;
 IF finalized THEN RETURN jsonb_build_object('paths',paths); END IF;
 IF hid IS NOT NULL THEN
  PERFORM 1 FROM public."Households" WHERE "Id"=hid FOR UPDATE;
  SELECT count(*) INTO others FROM public."Users" WHERE "HouseholdId"=hid AND "Id"<>mid AND "EmailConfirmed" AND NOT "AccountDeletionPending";
  IF others=0 THEN
   SELECT coalesce(jsonb_agg("ReceiptStoragePath"),'[]'::jsonb) INTO paths
    FROM public."Expenses" WHERE "HouseholdId"=hid AND "ReceiptStoragePath" IS NOT NULL;
  END IF;
 END IF;
 UPDATE public."Users" SET "AccountDeletionPending"=true WHERE "Id"=mid AND NOT "AccountDeletionFinalized";
 RETURN jsonb_build_object('paths',paths);
END $fn$;

NOTIFY pgrst,'reload schema';
