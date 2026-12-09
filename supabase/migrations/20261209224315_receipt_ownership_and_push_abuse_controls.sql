-- Bind each private receipt to the authenticated uploader and exactly one
-- expense. Legacy service-key uploads stay readable but cannot be re-attached.
CREATE TABLE public.softhome_receipt_objects (
  path text PRIMARY KEY CHECK (
    path ~ '^[0-9]+/[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\.(jpg|png|webp)$'
  ),
  household_id integer NOT NULL REFERENCES public."Households"("Id") ON DELETE CASCADE,
  uploaded_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  expense_id integer REFERENCES public."Expenses"("Id") ON DELETE SET NULL,
  state text NOT NULL CHECK (state IN ('available','attached','retired')),
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.softhome_receipt_objects ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.softhome_receipt_objects FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.softhome_receipt_objects TO service_role;
CREATE INDEX IF NOT EXISTS ix_expenses_receipt_path
  ON public."Expenses"("ReceiptStoragePath") WHERE "ReceiptStoragePath" IS NOT NULL;

CREATE TABLE softhome_private.expense_push_deliveries (
  expense_id integer PRIMARY KEY REFERENCES public."Expenses"("Id") ON DELETE CASCADE,
  actor_id integer NOT NULL REFERENCES public."Users"("Id") ON DELETE CASCADE,
  claimed_at timestamptz NOT NULL,
  delivered_at timestamptz
);

CREATE TABLE softhome_private.push_rate_windows (
  actor_id integer PRIMARY KEY REFERENCES public."Users"("Id") ON DELETE CASCADE,
  window_started_at timestamptz NOT NULL,
  request_count integer NOT NULL CHECK (request_count > 0)
);

ALTER TABLE softhome_private.expense_push_deliveries ENABLE ROW LEVEL SECURITY;
ALTER TABLE softhome_private.push_rate_windows ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE softhome_private.expense_push_deliveries,
  softhome_private.push_rate_windows FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION softhome_private.validate_receipt(hid integer, path text, mime text)
RETURNS void LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $fn$
BEGIN
 IF $2 IS NULL THEN
  IF mime IS NOT NULL THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Fatura bilgileri eksik.'; END IF;
  RETURN;
 END IF;
 IF mime IS NULL OR mime NOT IN ('image/jpeg','image/png','image/webp')
    OR $2 !~ ('^'||hid::text||'/[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\.(jpg|png|webp)$')
    OR NOT EXISTS(SELECT 1 FROM storage.objects o WHERE o.bucket_id='softhome-receipts' AND o.name=$2)
    OR NOT EXISTS(SELECT 1 FROM public.softhome_receipt_objects r
       WHERE r.path=$2 AND r.household_id=hid AND r.uploaded_by=softhome_private.identity()
         AND r.state='available' AND r.expense_id IS NULL) THEN
  RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Bu fatura fotoğrafını bu harcamada kullanamazsın.';
 END IF;
END $fn$;

CREATE OR REPLACE FUNCTION softhome_private.track_receipt_path()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE uid uuid := softhome_private.identity();
BEGIN
 IF TG_OP='UPDATE' THEN
  IF OLD."ReceiptStoragePath" IS NOT DISTINCT FROM NEW."ReceiptStoragePath" THEN RETURN NEW; END IF;
 END IF;
 IF NEW."ReceiptStoragePath" IS NOT NULL THEN
  UPDATE public.softhome_receipt_objects
     SET state='attached',expense_id=NEW."Id"
   WHERE path=NEW."ReceiptStoragePath" AND household_id=NEW."HouseholdId"
     AND uploaded_by=uid AND state='available' AND expense_id IS NULL;
  IF NOT FOUND THEN
   RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Bu fatura fotoğrafı başka bir kayda bağlı veya kullanım dışı.';
  END IF;
 END IF;
 IF TG_OP='UPDATE' THEN
  IF OLD."ReceiptStoragePath" IS NOT NULL THEN
   UPDATE public.softhome_receipt_objects r SET state='retired',expense_id=NULL
    WHERE r.path=OLD."ReceiptStoragePath" AND r.state='attached'
      AND (r.expense_id=OLD."Id" OR r.expense_id IS NULL)
      AND NOT EXISTS(SELECT 1 FROM public."Expenses" e WHERE e."ReceiptStoragePath"=OLD."ReceiptStoragePath");
  END IF;
 END IF;
 RETURN NEW;
END $fn$;

CREATE OR REPLACE FUNCTION softhome_private.retire_deleted_receipt()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
BEGIN
 IF OLD."ReceiptStoragePath" IS NOT NULL THEN
  UPDATE public.softhome_receipt_objects r SET state='retired',expense_id=NULL
   WHERE r.path=OLD."ReceiptStoragePath" AND r.state='attached'
     AND NOT EXISTS(SELECT 1 FROM public."Expenses" e WHERE e."ReceiptStoragePath"=OLD."ReceiptStoragePath");
 END IF;
 RETURN OLD;
END $fn$;

DROP TRIGGER IF EXISTS softhome_track_receipt_insert ON public."Expenses";
CREATE TRIGGER softhome_track_receipt_insert
  AFTER INSERT ON public."Expenses"
  FOR EACH ROW EXECUTE FUNCTION softhome_private.track_receipt_path();
DROP TRIGGER IF EXISTS softhome_track_receipt_update ON public."Expenses";
CREATE TRIGGER softhome_track_receipt_update
  AFTER UPDATE OF "ReceiptStoragePath" ON public."Expenses"
  FOR EACH ROW EXECUTE FUNCTION softhome_private.track_receipt_path();
DROP TRIGGER IF EXISTS softhome_retire_receipt_delete ON public."Expenses";
CREATE TRIGGER softhome_retire_receipt_delete
  AFTER DELETE ON public."Expenses"
  FOR EACH ROW EXECUTE FUNCTION softhome_private.retire_deleted_receipt();

CREATE OR REPLACE FUNCTION softhome_private.replace_receipt(expense_id integer, receipt_path text, receipt_mime text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE mid integer:=softhome_private.actor(); hid integer;
BEGIN
 SELECT "HouseholdId" INTO hid FROM public."Users" WHERE "Id"=mid;
 PERFORM 1 FROM public."Households" WHERE "Id"=hid FOR UPDATE;
 PERFORM e."Id" FROM public."Expenses" e
  JOIN public."Households" h ON h."Id"=e."HouseholdId"
  WHERE e."Id"=expense_id AND e."HouseholdId"=hid
    AND (e."CreatedById"=mid OR h."OwnerId"=mid) FOR UPDATE OF e;
 IF NOT FOUND THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Faturayı yalnızca kaydı ekleyen kişi veya ev yöneticisi değiştirebilir.';
 END IF;
 PERFORM softhome_private.validate_receipt(hid,receipt_path,receipt_mime);
 UPDATE public."Expenses" SET "ReceiptStoragePath"=receipt_path,"ReceiptContentType"=receipt_mime,"ReceiptData"=NULL
  WHERE "Id"=expense_id;
 PERFORM softhome_private.activity(mid,'bir fatura fotoğrafını güncelledi.');
END $fn$;

CREATE OR REPLACE FUNCTION softhome_private.receipt_info(expense_id integer)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE mid integer:=softhome_private.actor(); hid integer; e public."Expenses"%ROWTYPE;
BEGIN
 SELECT "HouseholdId" INTO hid FROM public."Users" WHERE "Id"=mid;
 SELECT * INTO e FROM public."Expenses" WHERE "Id"=expense_id AND "HouseholdId"=hid;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Bu faturaya erişilemiyor.'; END IF;
 RETURN jsonb_build_object(
  'path',e."ReceiptStoragePath",
  'data',CASE WHEN e."ReceiptStoragePath" IS NULL THEN encode(e."ReceiptData",'base64') ELSE NULL END,
  'mime',e."ReceiptContentType",
  'canEdit',e."CreatedById"=mid OR (SELECT "OwnerId"=mid FROM public."Households" WHERE "Id"=hid),
  'canRemove',e."ReceiptStoragePath" IS NOT NULL AND
    (SELECT count(*)=1 FROM public."Expenses" x WHERE x."ReceiptStoragePath"=e."ReceiptStoragePath"),
  'householdId',hid);
END $fn$;

CREATE OR REPLACE FUNCTION softhome_private.delete_expense(expense_id integer)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE mid integer:=softhome_private.actor(); hid integer; e public."Expenses"%ROWTYPE; removable_path text;
BEGIN
 SELECT "HouseholdId" INTO hid FROM public."Users" WHERE "Id"=mid;
 PERFORM 1 FROM public."Households" WHERE "Id"=hid FOR UPDATE;
 SELECT x.* INTO e FROM public."Expenses" x JOIN public."Households" h ON h."Id"=x."HouseholdId"
  WHERE x."Id"=expense_id AND x."HouseholdId"=hid AND (x."CreatedById"=mid OR h."OwnerId"=mid) FOR UPDATE OF x;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Harcamayı yalnızca kaydı ekleyen kişi veya ev yöneticisi silebilir.'; END IF;
 DELETE FROM public."ExpenseParticipants" WHERE "ExpenseId"=expense_id;
 DELETE FROM public."Expenses" WHERE "Id"=expense_id;
 IF e."ReceiptStoragePath" IS NOT NULL AND NOT EXISTS(
    SELECT 1 FROM public."Expenses" WHERE "ReceiptStoragePath"=e."ReceiptStoragePath") THEN
  removable_path:=e."ReceiptStoragePath";
 END IF;
 PERFORM softhome_private.activity(mid,'“'||e."Title"||'” harcamasını sildi.');
 RETURN jsonb_build_object('path',removable_path);
END $fn$;

CREATE OR REPLACE FUNCTION softhome_private.claim_expense_push(expense_id integer)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE mid integer:=softhome_private.actor(); hid integer; now_at timestamptz:=clock_timestamp();
        requested_id integer:=expense_id; row_count integer; old_claimed_at timestamptz;
        delivery softhome_private.expense_push_deliveries%ROWTYPE;
        attempt_count integer; inserted_claim boolean;
BEGIN
 SELECT "HouseholdId" INTO hid FROM public."Users" WHERE "Id"=mid;
 IF NOT EXISTS(SELECT 1 FROM public."Expenses" e WHERE e."Id"=requested_id
      AND e."HouseholdId"=hid AND e."CreatedById"=mid) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Bu harcama için bildirim gönderilemiyor.';
 END IF;
 INSERT INTO softhome_private.expense_push_deliveries(expense_id,actor_id,claimed_at)
  VALUES(requested_id,mid,now_at) ON CONFLICT DO NOTHING;
 GET DIAGNOSTICS row_count=ROW_COUNT;
 inserted_claim:=row_count=1;
 IF NOT inserted_claim THEN
  SELECT * INTO delivery FROM softhome_private.expense_push_deliveries d
   WHERE d.expense_id=requested_id FOR UPDATE;
  IF NOT FOUND OR delivery.actor_id<>mid THEN
   RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Bildirim yetkisi doğrulanamadı.';
  END IF;
  IF delivery.delivered_at IS NOT NULL OR delivery.claimed_at>now_at-interval '2 minutes' THEN
   RETURN 'duplicate';
  END IF;
  old_claimed_at:=delivery.claimed_at;
  UPDATE softhome_private.expense_push_deliveries SET claimed_at=now_at WHERE expense_id=requested_id;
 END IF;
 INSERT INTO softhome_private.push_rate_windows AS rate(actor_id,window_started_at,request_count)
  VALUES(mid,now_at,1)
  ON CONFLICT(actor_id) DO UPDATE SET
   window_started_at=CASE WHEN rate.window_started_at<=now_at-interval '1 minute' THEN now_at ELSE rate.window_started_at END,
   request_count=CASE WHEN rate.window_started_at<=now_at-interval '1 minute' THEN 1 ELSE rate.request_count+1 END
  RETURNING request_count INTO attempt_count;
 IF attempt_count>10 THEN
  IF inserted_claim THEN
   DELETE FROM softhome_private.expense_push_deliveries d WHERE d.expense_id=requested_id;
  ELSE
   UPDATE softhome_private.expense_push_deliveries d SET claimed_at=old_claimed_at
    WHERE d.expense_id=requested_id AND d.actor_id=mid;
  END IF;
  RETURN 'rate_limited';
 END IF;
 RETURN 'claimed';
END $fn$;

CREATE OR REPLACE FUNCTION softhome_private.finish_expense_push(expense_id integer, delivered boolean)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE requested_id integer:=expense_id;
BEGIN
 IF delivered THEN
  UPDATE softhome_private.expense_push_deliveries SET delivered_at=coalesce(delivered_at,clock_timestamp()),claimed_at=clock_timestamp()
   WHERE expense_push_deliveries.expense_id=requested_id;
 ELSE
  UPDATE softhome_private.expense_push_deliveries SET claimed_at=clock_timestamp()
   WHERE expense_push_deliveries.expense_id=requested_id AND delivered_at IS NULL;
 END IF;
END $fn$;

CREATE OR REPLACE FUNCTION public.softhome_claim_expense_push(expense_id integer)
RETURNS text LANGUAGE sql SECURITY INVOKER SET search_path='' AS
'SELECT softhome_private.claim_expense_push(expense_id)';

CREATE OR REPLACE FUNCTION public.softhome_finish_expense_push(expense_id integer, delivered boolean)
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path='' AS
'SELECT softhome_private.finish_expense_push(expense_id,delivered)';

REVOKE ALL ON FUNCTION softhome_private.track_receipt_path(),
  softhome_private.retire_deleted_receipt(),
  softhome_private.claim_expense_push(integer),
  softhome_private.finish_expense_push(integer,boolean) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION softhome_private.claim_expense_push(integer) TO authenticated;
GRANT EXECUTE ON FUNCTION softhome_private.finish_expense_push(integer,boolean) TO service_role;
REVOKE ALL ON FUNCTION public.softhome_claim_expense_push(integer),
  public.softhome_finish_expense_push(integer,boolean) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.softhome_claim_expense_push(integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.softhome_finish_expense_push(integer,boolean) TO service_role;

NOTIFY pgrst,'reload schema';
