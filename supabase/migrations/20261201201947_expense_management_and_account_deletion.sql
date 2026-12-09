-- Expense editing/deletion and in-app account deletion (required by Google Play).
-- Every entry point re-validates the live Auth session through softhome_private.actor().

-- Workspace snapshot now also tells the client who created each expense, so the
-- UI can show edit/delete only to the creator or the house manager.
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
  'expenses',coalesce((SELECT jsonb_agg(jsonb_build_object('id',e."Id",'name',e."Title",'cents',(e."TotalAmount"*100)::bigint,'category',e."Category",'payer',e."PayerId",'createdBy',e."CreatedById",'date',to_char(e."OccurredAt" AT TIME ZONE 'UTC','YYYY-MM-DD'),
    'split',coalesce((SELECT jsonb_agg(p."UserId" ORDER BY p."Id") FROM public."ExpenseParticipants" p WHERE p."ExpenseId"=e."Id"),'[]'::jsonb),
    'receiptPath',e."ReceiptStoragePath",'hasReceipt',e."ReceiptContentType" IS NOT NULL) ORDER BY e."Id") FROM public."Expenses" e WHERE e."HouseholdId"=h."Id"),'[]'::jsonb),
  'payments',coalesce((SELECT jsonb_agg(jsonb_build_object('id',p."Id",'from',p."FromUserId",'to',p."ToUserId",'cents',p."Cents",'month',p."Month") ORDER BY p."Id") FROM public."Payments" p WHERE p."HouseholdId"=h."Id"),'[]'::jsonb));
END $fn$;

-- Shared validation for create-like payloads (used by update_expense).
CREATE OR REPLACE FUNCTION softhome_private.update_expense(expense_id integer, payload jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE mid integer:=softhome_private.actor(); hid integer; cents bigint; payer integer; participants integer[]; occurred date; title text; category text;
BEGIN
 SELECT "HouseholdId" INTO hid FROM public."Users" WHERE "Id"=mid;
 PERFORM 1 FROM public."Households" WHERE "Id"=hid FOR UPDATE;
 IF NOT EXISTS(SELECT 1 FROM public."Expenses" e JOIN public."Households" h ON h."Id"=e."HouseholdId"
               WHERE e."Id"=expense_id AND e."HouseholdId"=hid AND (e."CreatedById"=mid OR h."OwnerId"=mid)) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Harcamayı yalnızca kaydı ekleyen kişi veya ev yöneticisi değiştirebilir.'; END IF;
 cents:=(payload->>'cents')::bigint; payer:=(payload->>'payerId')::integer; title:=trim(payload->>'name'); category:=payload->>'category';
 IF jsonb_typeof(payload->'participantIds')<>'array' THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Paylaşacak kişileri seç.'; END IF;
 SELECT array_agg(value::integer ORDER BY ordinality) INTO participants FROM jsonb_array_elements_text(payload->'participantIds') WITH ORDINALITY;
 IF title IS NULL OR length(title) NOT BETWEEN 1 AND 80 OR cents IS NULL OR cents<=0 OR cents>100000000 OR category IS NULL OR category NOT IN ('home','market','bill','food','internet','other')
  OR participants IS NULL OR cardinality(participants) NOT BETWEEN 1 AND 100 OR cardinality(participants)<>(SELECT count(DISTINCT x) FROM unnest(participants) x)
  OR (payload->>'date') IS NULL OR (payload->>'date') !~ '^\d{4}-\d{2}-\d{2}$' THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Harcama açıklamasını, tutarı, tarihi ve paylaşacak kişileri kontrol et.'; END IF;
 occurred:=(payload->>'date')::date;
 IF NOT EXISTS(SELECT 1 FROM public."Users" WHERE "Id"=payer AND "HouseholdId"=hid AND "EmailConfirmed")
  OR EXISTS(SELECT 1 FROM unnest(participants) x WHERE NOT EXISTS(SELECT 1 FROM public."Users" WHERE "Id"=x AND "HouseholdId"=hid AND "EmailConfirmed")) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Yalnızca bu eve kayıtlı kişileri seçebilirsin.'; END IF;
 UPDATE public."Expenses" SET "Title"=title,"TotalAmount"=cents/100.0,"OccurredAt"=occurred::timestamp AT TIME ZONE 'UTC',"PayerId"=payer,"Category"=category WHERE "Id"=expense_id;
 DELETE FROM public."ExpenseParticipants" WHERE "ExpenseId"=expense_id;
 INSERT INTO public."ExpenseParticipants" ("ExpenseId","UserId","OwedAmount","IsPaid")
 SELECT expense_id,x,(cents/cardinality(participants)+CASE WHEN ordinality<=cents%cardinality(participants) THEN 1 ELSE 0 END)/100.0,false FROM unnest(participants) WITH ORDINALITY t(x,ordinality);
 PERFORM softhome_private.activity(mid,'“'||title||'” harcamasını düzenledi.');
END $fn$;

-- Returns the receipt path so the Edge Function can remove the stored photo
-- (direct deletes from storage tables are not allowed from SQL).
CREATE OR REPLACE FUNCTION softhome_private.delete_expense(expense_id integer)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE mid integer:=softhome_private.actor(); hid integer; e public."Expenses"%ROWTYPE;
BEGIN
 SELECT "HouseholdId" INTO hid FROM public."Users" WHERE "Id"=mid;
 PERFORM 1 FROM public."Households" WHERE "Id"=hid FOR UPDATE;
 SELECT x.* INTO e FROM public."Expenses" x JOIN public."Households" h ON h."Id"=x."HouseholdId"
  WHERE x."Id"=expense_id AND x."HouseholdId"=hid AND (x."CreatedById"=mid OR h."OwnerId"=mid);
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Harcamayı yalnızca kaydı ekleyen kişi veya ev yöneticisi silebilir.'; END IF;
 DELETE FROM public."ExpenseParticipants" WHERE "ExpenseId"=expense_id;
 DELETE FROM public."Expenses" WHERE "Id"=expense_id;
 PERFORM softhome_private.activity(mid,'“'||e."Title"||'” harcamasını sildi.');
 RETURN jsonb_build_object('path',e."ReceiptStoragePath");
END $fn$;

-- Account deletion, data part. The Edge Function removes returned storage files and
-- then deletes the Auth user. Shared house records stay for the remaining members and
-- show the person as "Eski ev arkadaşı"; a house with no other member is erased.
CREATE OR REPLACE FUNCTION softhome_private.delete_account()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE mid integer:=softhome_private.actor(); hid integer; successor integer; paths jsonb:='[]'::jsonb; others integer;
BEGIN
 SELECT "HouseholdId" INTO hid FROM public."Users" WHERE "Id"=mid;
 PERFORM 1 FROM public."Households" WHERE "Id"=hid FOR UPDATE;
 SELECT count(*) INTO others FROM public."Users" WHERE "HouseholdId"=hid AND "Id"<>mid AND "EmailConfirmed";
 IF others>0 THEN
  PERFORM softhome_private.activity(mid,'hesabını sildi ve evden ayrıldı.');
  SELECT "Id" INTO successor FROM public."Users" WHERE "HouseholdId"=hid AND "Id"<>mid AND "EmailConfirmed" ORDER BY "Id" LIMIT 1;
  UPDATE public."Households" SET "OwnerId"=successor,"InvitationHash"=NULL,"InvitationExpiresAt"=NULL WHERE "Id"=hid AND "OwnerId"=mid;
 ELSE
  SELECT coalesce(jsonb_agg("ReceiptStoragePath"),'[]'::jsonb) INTO paths FROM public."Expenses" WHERE "HouseholdId"=hid AND "ReceiptStoragePath" IS NOT NULL;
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
   "PasswordHash"='',"EmailConfirmed"=false,"AuthUserId"=NULL,"VerificationTokenHash"=NULL,"VerificationExpiresAt"=NULL,
   "HouseholdId"=CASE WHEN others>0 THEN "HouseholdId" ELSE NULL END WHERE "Id"=mid;
 IF others=0 THEN
  -- Earlier leavers stay as anonymised rows; detach them so the empty house can go.
  UPDATE public."Users" SET "HouseholdId"=NULL WHERE "HouseholdId"=hid;
  DELETE FROM public."Households" WHERE "Id"=hid;
 END IF;
 RETURN jsonb_build_object('paths',paths);
END $fn$;

CREATE OR REPLACE FUNCTION public.softhome_update_expense(expense_id integer,payload jsonb) RETURNS void LANGUAGE sql SECURITY INVOKER SET search_path='' AS 'SELECT softhome_private.update_expense(expense_id,payload)';
CREATE OR REPLACE FUNCTION public.softhome_delete_expense(expense_id integer) RETURNS jsonb LANGUAGE sql SECURITY INVOKER SET search_path='' AS 'SELECT softhome_private.delete_expense(expense_id)';
CREATE OR REPLACE FUNCTION public.softhome_delete_account() RETURNS jsonb LANGUAGE sql SECURITY INVOKER SET search_path='' AS 'SELECT softhome_private.delete_account()';

REVOKE ALL ON FUNCTION softhome_private.update_expense(integer,jsonb),softhome_private.delete_expense(integer),softhome_private.delete_account() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION softhome_private.update_expense(integer,jsonb),softhome_private.delete_expense(integer),softhome_private.delete_account() TO authenticated;
REVOKE ALL ON FUNCTION public.softhome_update_expense(integer,jsonb),public.softhome_delete_expense(integer),public.softhome_delete_account() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.softhome_update_expense(integer,jsonb),public.softhome_delete_expense(integer),public.softhome_delete_account() TO authenticated;
NOTIFY pgrst,'reload schema';
