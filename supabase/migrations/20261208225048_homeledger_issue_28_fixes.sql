-- Additive production fixes for issue #28. Existing expense/payment rows remain in place.
ALTER TABLE public."Users"
  ADD COLUMN IF NOT EXISTS "AccountDeletionPending" boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS "AccountDeletionFinalized" boolean NOT NULL DEFAULT false;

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
  INSERT INTO public."Households" ("Name","OwnerId","MonthlyBudget") VALUES (house_name,me."Id",30000) RETURNING "Id" INTO hid;
  UPDATE public."Users" SET "HouseholdId"=hid WHERE "Id"=me."Id";
 END IF;
 RETURN me."Id";
END $fn$;

CREATE OR REPLACE FUNCTION softhome_private.current_household()
RETURNS integer LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $fn$
DECLARE uid uuid:=softhome_private.identity(); hid integer;
BEGIN
 SELECT "HouseholdId" INTO hid FROM public."Users" WHERE "AuthUserId"=uid AND "EmailConfirmed" AND NOT "AccountDeletionPending";
 RETURN hid;
END $fn$;

CREATE OR REPLACE FUNCTION softhome_private.workspace()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE mid integer:=softhome_private.actor(); me public."Users"%ROWTYPE; h public."Households"%ROWTYPE; revision integer;
BEGIN
 SELECT * INTO me FROM public."Users" WHERE "Id"=mid;
 SELECT coalesce(max("Id"),0) INTO revision FROM public."HouseholdActivities" WHERE "HouseholdId"=me."HouseholdId";
 SELECT * INTO h FROM public."Households" WHERE "Id"=me."HouseholdId";
 RETURN jsonb_build_object(
  'me',jsonb_build_object('id',mid,'name',me."Username",'email',me."Email"),
  'household',jsonb_build_object('id',h."Id",'name',h."Name",'ownerId',h."OwnerId",'budgetCents',(h."MonthlyBudget"*100)::bigint,'setupComplete',h."SetupCompleted"),
  'revision',revision,
  'members',coalesce((SELECT jsonb_agg(jsonb_build_object('id',u."Id",'name',u."Username") ORDER BY u."Id") FROM public."Users" u WHERE u."HouseholdId"=h."Id" AND u."EmailConfirmed"),'[]'::jsonb),
  'formerMembers',coalesce((SELECT jsonb_agg(jsonb_build_object('id',u."Id") ORDER BY u."Id")
    FROM public."Users" u WHERE u."HouseholdId"=h."Id" AND NOT u."EmailConfirmed"
      AND (EXISTS(SELECT 1 FROM public."Expenses" e WHERE e."HouseholdId"=h."Id" AND e."PayerId"=u."Id")
        OR EXISTS(SELECT 1 FROM public."ExpenseParticipants" ep JOIN public."Expenses" e ON e."Id"=ep."ExpenseId" WHERE e."HouseholdId"=h."Id" AND ep."UserId"=u."Id")
        OR EXISTS(SELECT 1 FROM public."Payments" p WHERE p."HouseholdId"=h."Id" AND (p."FromUserId"=u."Id" OR p."ToUserId"=u."Id")))),'[]'::jsonb),
  'expenses',coalesce((SELECT jsonb_agg(jsonb_build_object('id',e."Id",'name',e."Title",'cents',(e."TotalAmount"*100)::bigint,'category',e."Category",'payer',e."PayerId",'createdBy',e."CreatedById",'date',to_char(e."OccurredAt" AT TIME ZONE 'UTC','YYYY-MM-DD'),
    'split',coalesce((SELECT jsonb_agg(p."UserId" ORDER BY p."Id") FROM public."ExpenseParticipants" p WHERE p."ExpenseId"=e."Id"),'[]'::jsonb),
    'receiptPath',e."ReceiptStoragePath",'hasReceipt',e."ReceiptContentType" IS NOT NULL) ORDER BY e."Id") FROM public."Expenses" e WHERE e."HouseholdId"=h."Id"),'[]'::jsonb),
  'payments',coalesce((SELECT jsonb_agg(jsonb_build_object('id',p."Id",'from',p."FromUserId",'to',p."ToUserId",'cents',p."Cents",'month',p."Month") ORDER BY p."Id") FROM public."Payments" p WHERE p."HouseholdId"=h."Id"),'[]'::jsonb));
END $fn$;

CREATE OR REPLACE FUNCTION softhome_private.update_expense(expense_id integer, payload jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE mid integer:=softhome_private.actor(); hid integer; cents bigint; payer integer; old_payer integer; participants integer[]; old_participants integer[]; occurred date; title text; category text;
BEGIN
 SELECT "HouseholdId" INTO hid FROM public."Users" WHERE "Id"=mid;
 PERFORM 1 FROM public."Households" WHERE "Id"=hid FOR UPDATE;
 SELECT e."PayerId" INTO old_payer FROM public."Expenses" e JOIN public."Households" h ON h."Id"=e."HouseholdId"
  WHERE e."Id"=expense_id AND e."HouseholdId"=hid AND (e."CreatedById"=mid OR h."OwnerId"=mid) FOR UPDATE OF e;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Harcamayı yalnızca kaydı ekleyen kişi veya ev yöneticisi değiştirebilir.'; END IF;
 SELECT array_agg("UserId" ORDER BY "Id") INTO old_participants FROM public."ExpenseParticipants" WHERE "ExpenseId"=expense_id;
 cents:=(payload->>'cents')::bigint; payer:=(payload->>'payerId')::integer; title:=trim(payload->>'name'); category:=payload->>'category';
 IF jsonb_typeof(payload->'participantIds')<>'array' THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Paylaşacak kişileri seç.'; END IF;
 SELECT array_agg(value::integer ORDER BY ordinality) INTO participants FROM jsonb_array_elements_text(payload->'participantIds') WITH ORDINALITY;
 IF title IS NULL OR length(title) NOT BETWEEN 1 AND 80 OR cents IS NULL OR cents<=0 OR cents>100000000 OR category IS NULL OR category NOT IN ('home','market','bill','food','internet','other')
  OR participants IS NULL OR cardinality(participants) NOT BETWEEN 1 AND 100 OR cardinality(participants)<>(SELECT count(DISTINCT x) FROM unnest(participants) x)
  OR (payload->>'date') IS NULL OR (payload->>'date') !~ '^\d{4}-\d{2}-\d{2}$' THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Harcama açıklamasını, tutarı, tarihi ve paylaşacak kişileri kontrol et.'; END IF;
 occurred:=(payload->>'date')::date;
 IF NOT EXISTS(SELECT 1 FROM public."Users" WHERE "Id"=payer AND "HouseholdId"=hid AND "EmailConfirmed")
  AND payer IS DISTINCT FROM old_payer THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Yalnızca bu evin üyelerini seçebilirsin.'; END IF;
 IF EXISTS(SELECT 1 FROM unnest(participants) x WHERE NOT EXISTS(SELECT 1 FROM public."Users" WHERE "Id"=x AND "HouseholdId"=hid AND "EmailConfirmed")
    AND NOT (x=ANY(coalesce(old_participants,'{}'::integer[])))) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Yeni paylaşım için yalnızca bu evin etkin üyelerini seçebilirsin.'; END IF;
 IF EXISTS(SELECT 1 FROM unnest(coalesce(old_participants,'{}'::integer[])) x
    JOIN public."Users" u ON u."Id"=x AND u."HouseholdId"=hid
    WHERE NOT u."EmailConfirmed" AND NOT (x=ANY(participants))) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Geçmiş ev arkadaşının payı korunmalı.'; END IF;
 UPDATE public."Expenses" SET "Title"=title,"TotalAmount"=cents/100.0,"OccurredAt"=occurred::timestamp AT TIME ZONE 'UTC',"PayerId"=payer,"Category"=category WHERE "Id"=expense_id;
 DELETE FROM public."ExpenseParticipants" WHERE "ExpenseId"=expense_id;
 INSERT INTO public."ExpenseParticipants" ("ExpenseId","UserId","OwedAmount","IsPaid")
 SELECT expense_id,x,(cents/cardinality(participants)+CASE WHEN ordinality<=cents%cardinality(participants) THEN 1 ELSE 0 END)/100.0,false FROM unnest(participants) WITH ORDINALITY t(x,ordinality);
 PERFORM softhome_private.activity(mid,'“'||title||'” harcamasını düzenledi.');
END $fn$;

CREATE OR REPLACE FUNCTION softhome_private.payment(payload jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE mid integer:=softhome_private.actor(); hid integer; owner integer; sender integer; recipient integer; cents bigint; month text; req uuid; start_date date; end_date date; start_at timestamptz; end_at timestamptz; sender_net bigint; recipient_net bigint; previous public."Payments"%ROWTYPE;
BEGIN
 SELECT "HouseholdId" INTO hid FROM public."Users" WHERE "Id"=mid;
 SELECT "OwnerId" INTO owner FROM public."Households" WHERE "Id"=hid FOR UPDATE;
 sender:=(payload->>'fromUserId')::integer; recipient:=(payload->>'toUserId')::integer; cents:=(payload->>'cents')::bigint; month:=payload->>'month'; req:=(payload->>'requestId')::uuid;
 IF sender IS DISTINCT FROM mid AND owner IS DISTINCT FROM mid THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Yalnızca kendi ödemen veya ev yöneticisinin kaydı kabul edilir.'; END IF;
 IF cents IS NULL OR cents<=0 OR req IS NULL OR req='00000000-0000-0000-0000-000000000000' OR month IS NULL OR month!~'^\d{4}-\d{2}$' OR sender IS NULL OR recipient IS NULL OR sender=recipient THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Ödeme bilgilerini kontrol et.'; END IF;
 start_date:=(month||'-01')::date; end_date:=(start_date+interval '1 month')::date;
 start_at:=start_date::timestamp AT TIME ZONE 'UTC'; end_at:=end_date::timestamp AT TIME ZONE 'UTC';
 IF (SELECT count(*) FROM public."Users" WHERE "Id" IN (sender,recipient) AND "HouseholdId"=hid AND "EmailConfirmed")<>2 THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Ödeme yalnızca aynı evin etkin üyeleri arasında kaydedilebilir.'; END IF;
 SELECT * INTO previous FROM public."Payments" WHERE "HouseholdId"=hid AND "RequestId"=req;
 IF FOUND THEN
  IF previous."FromUserId"=sender AND previous."ToUserId"=recipient AND previous."Cents"=cents AND previous."Month"=month THEN RETURN; END IF;
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Bu ödeme isteğinin bilgileri değişmiş. Tekrar kontrol et.';
 END IF;
 WITH deltas AS (
  SELECT e."PayerId" AS uid,(e."TotalAmount"*100)::bigint AS delta FROM public."Expenses" e WHERE e."HouseholdId"=hid AND e."OccurredAt">=start_at AND e."OccurredAt"<end_at
  UNION ALL SELECT p."UserId",-(p."OwedAmount"*100)::bigint FROM public."ExpenseParticipants" p JOIN public."Expenses" e ON e."Id"=p."ExpenseId" WHERE e."HouseholdId"=hid AND e."OccurredAt">=start_at AND e."OccurredAt"<end_at
  UNION ALL SELECT "FromUserId","Cents" FROM public."Payments" WHERE "HouseholdId"=hid AND "Month"=month
  UNION ALL SELECT "ToUserId",-"Cents" FROM public."Payments" WHERE "HouseholdId"=hid AND "Month"=month
 ) SELECT coalesce(sum(delta) FILTER(WHERE uid=sender),0),coalesce(sum(delta) FILTER(WHERE uid=recipient),0) INTO sender_net,recipient_net FROM deltas;
 IF sender_net>=0 OR recipient_net<=0 OR cents>least(-sender_net,recipient_net) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Bakiyeler değişmiş. Güncel ödemeyi seçip tekrar dene.'; END IF;
 INSERT INTO public."Payments" ("HouseholdId","FromUserId","ToUserId","Cents","Month","RequestId","CreatedAt") VALUES (hid,sender,recipient,cents,month,req,now());
 PERFORM softhome_private.activity(mid,'bir ödeme kaydetti. Bakiyeler güncellendi.');
END $fn$;

CREATE OR REPLACE FUNCTION softhome_private.context()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE mid integer:=softhome_private.actor(); result jsonb;
BEGIN
 SELECT jsonb_build_object('id',"Id",'householdId',"HouseholdId") INTO result FROM public."Users" WHERE "Id"=mid;
 IF result IS NULL THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Oturumun sona erdi. Tekrar giriş yap.'; END IF;
 RETURN result;
END $fn$;

CREATE OR REPLACE FUNCTION softhome_private.account_deletion_receipts()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE uid uuid:=softhome_private.identity(); mid integer; hid integer; pending boolean; finalized boolean; others integer; paths jsonb:='[]'::jsonb;
BEGIN
 SELECT "Id","HouseholdId" INTO mid,hid FROM public."Users" WHERE "AuthUserId"=uid;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Hesap bulunamadı.'; END IF;
 IF hid IS NOT NULL THEN
  PERFORM 1 FROM public."Households" WHERE "Id"=hid FOR UPDATE;
  PERFORM 1 FROM public."Users" WHERE "HouseholdId"=hid ORDER BY "Id" FOR UPDATE;
 END IF;
 SELECT "Id","HouseholdId","AccountDeletionPending","AccountDeletionFinalized" INTO mid,hid,pending,finalized
  FROM public."Users" WHERE "AuthUserId"=uid FOR UPDATE;
 IF finalized THEN RETURN jsonb_build_object('paths',paths); END IF;
 IF NOT pending THEN PERFORM softhome_private.actor(); END IF;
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

CREATE OR REPLACE FUNCTION softhome_private.delete_account()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE uid uuid:=softhome_private.identity(); mid integer; hid integer; successor integer; others integer; pending boolean; finalized boolean; paths jsonb:='[]'::jsonb;
BEGIN
 SELECT "Id","HouseholdId" INTO mid,hid FROM public."Users" WHERE "AuthUserId"=uid;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Hesap bulunamadı.'; END IF;
 IF hid IS NOT NULL THEN
  PERFORM 1 FROM public."Households" WHERE "Id"=hid FOR UPDATE;
  PERFORM 1 FROM public."Users" WHERE "HouseholdId"=hid ORDER BY "Id" FOR UPDATE;
 END IF;
 SELECT "Id","HouseholdId","AccountDeletionPending","AccountDeletionFinalized" INTO mid,hid,pending,finalized
  FROM public."Users" WHERE "AuthUserId"=uid FOR UPDATE;
 IF finalized THEN RETURN jsonb_build_object('paths','[]'::jsonb); END IF;
 -- Keep the already-deployed Edge Function working during the migration/deploy handoff.
 -- The new Edge Function calls account_deletion_receipts() first; the old one calls
 -- delete_account() directly and expects receipt paths back after the DB cleanup.
 IF NOT pending THEN
  UPDATE public."Users" SET "AccountDeletionPending"=true WHERE "Id"=mid;
  IF hid IS NOT NULL THEN
   SELECT count(*) INTO others FROM public."Users" WHERE "HouseholdId"=hid AND "Id"<>mid AND "EmailConfirmed" AND NOT "AccountDeletionPending";
   IF others=0 THEN
    SELECT coalesce(jsonb_agg("ReceiptStoragePath"),'[]'::jsonb) INTO paths
     FROM public."Expenses" WHERE "HouseholdId"=hid AND "ReceiptStoragePath" IS NOT NULL;
   END IF;
  END IF;
 END IF;
 SELECT count(*) INTO others FROM public."Users" WHERE "HouseholdId"=hid AND "Id"<>mid AND "EmailConfirmed" AND NOT "AccountDeletionPending";
 IF others>0 THEN
  PERFORM softhome_private.activity(mid,'hesabını sildi ve evden ayrıldı.');
  SELECT "Id" INTO successor FROM public."Users" WHERE "HouseholdId"=hid AND "Id"<>mid AND "EmailConfirmed" AND NOT "AccountDeletionPending" ORDER BY "Id" LIMIT 1;
  UPDATE public."Households" SET "OwnerId"=successor,"InvitationHash"=NULL,"InvitationExpiresAt"=NULL WHERE "Id"=hid AND "OwnerId"=mid;
 ELSE
  DELETE FROM public."NotificationReadStates" WHERE "HouseholdId"=hid;
  DELETE FROM public."Payments" WHERE "HouseholdId"=hid;
  DELETE FROM public."HouseholdActivities" WHERE "HouseholdId"=hid;
  DELETE FROM public."ExpenseParticipants" WHERE "ExpenseId" IN (SELECT "Id" FROM public."Expenses" WHERE "HouseholdId"=hid);
  DELETE FROM public."Expenses" WHERE "HouseholdId"=hid;
  UPDATE public."Households" SET "OwnerId"=NULL WHERE "Id"=hid;
 END IF;
 DELETE FROM public."NotificationReadStates" WHERE "UserId"=mid;
 DELETE FROM public."PasswordRecoveries" WHERE "UserId"=mid;
 UPDATE public."Users" SET "Username"='Eski ev arkadaşı',"Email"='deleted-'||mid||'@softhome.invalid',"NormalizedEmail"='DELETED-'||mid||'@SOFTHOME.INVALID',
   "PasswordHash"='',"EmailConfirmed"=false,"AccountDeletionPending"=true,"AccountDeletionFinalized"=true,"VerificationTokenHash"=NULL,"VerificationExpiresAt"=NULL,
   "HouseholdId"=CASE WHEN others>0 THEN "HouseholdId" ELSE NULL END WHERE "Id"=mid;
 IF others=0 THEN
  UPDATE public."Users" SET "HouseholdId"=NULL WHERE "HouseholdId"=hid;
  DELETE FROM public."Households" WHERE "Id"=hid;
 END IF;
 RETURN jsonb_build_object('paths',paths);
END $fn$;

CREATE OR REPLACE FUNCTION public.softhome_account_deletion_receipts()
RETURNS jsonb LANGUAGE sql SECURITY INVOKER SET search_path='' AS 'SELECT softhome_private.account_deletion_receipts()';
REVOKE ALL ON FUNCTION softhome_private.account_deletion_receipts() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION softhome_private.account_deletion_receipts() TO authenticated;
REVOKE ALL ON FUNCTION public.softhome_account_deletion_receipts() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.softhome_account_deletion_receipts() TO authenticated;
NOTIFY pgrst,'reload schema';
