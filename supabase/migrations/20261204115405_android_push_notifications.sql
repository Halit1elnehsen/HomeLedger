-- Private FCM registrations. Device tokens are never readable by client roles.
CREATE TABLE IF NOT EXISTS softhome_private.push_tokens (
  token text PRIMARY KEY CHECK (length(token) BETWEEN 20 AND 4096),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE softhome_private.push_tokens ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE softhome_private.push_tokens FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION softhome_private.register_push_token(device_token text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE uid uuid := softhome_private.identity();
BEGIN
  IF device_token IS NULL OR length(device_token) NOT BETWEEN 20 AND 4096 THEN
    RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Cihaz bildirim kaydı geçersiz.';
  END IF;
  INSERT INTO softhome_private.push_tokens(token,user_id,created_at,updated_at)
  VALUES (device_token,uid,now(),now())
  ON CONFLICT (token) DO UPDATE SET user_id=excluded.user_id,updated_at=now();
  DELETE FROM softhome_private.push_tokens
   WHERE user_id=uid AND token IN (
     SELECT token FROM softhome_private.push_tokens
      WHERE user_id=uid ORDER BY updated_at DESC OFFSET 5
   );
END $fn$;

CREATE OR REPLACE FUNCTION public.softhome_register_push_token(device_token text)
RETURNS void LANGUAGE sql SECURITY INVOKER SET search_path='' AS
'SELECT softhome_private.register_push_token(device_token)';

CREATE OR REPLACE FUNCTION softhome_private.unregister_push_token(device_token text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE uid uuid := softhome_private.identity();
BEGIN
  DELETE FROM softhome_private.push_tokens
   WHERE token=device_token AND user_id=uid;
END $fn$;

CREATE OR REPLACE FUNCTION public.softhome_unregister_push_token(device_token text)
RETURNS void LANGUAGE sql SECURITY INVOKER SET search_path='' AS
'SELECT softhome_private.unregister_push_token(device_token)';

-- Only the Edge Function's service role can read/delete device registrations.
CREATE OR REPLACE FUNCTION public.softhome_push_tokens(user_ids uuid[])
RETURNS TABLE(user_id uuid, token text)
LANGUAGE sql SECURITY DEFINER SET search_path=''
AS $fn$
  SELECT registration.user_id,registration.token
    FROM softhome_private.push_tokens registration
   WHERE registration.user_id=ANY(user_ids)
$fn$;

CREATE OR REPLACE FUNCTION public.softhome_delete_push_tokens(device_tokens text[])
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path=''
AS $fn$
  DELETE FROM softhome_private.push_tokens WHERE token=ANY(device_tokens)
$fn$;

REVOKE ALL ON FUNCTION softhome_private.register_push_token(text),
  softhome_private.unregister_push_token(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION softhome_private.register_push_token(text),
  softhome_private.unregister_push_token(text) TO authenticated;
REVOKE ALL ON FUNCTION public.softhome_register_push_token(text),
  public.softhome_unregister_push_token(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.softhome_register_push_token(text),
  public.softhome_unregister_push_token(text) TO authenticated;
REVOKE ALL ON FUNCTION public.softhome_push_tokens(uuid[]),
  public.softhome_delete_push_tokens(text[]) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.softhome_push_tokens(uuid[]),
  public.softhome_delete_push_tokens(text[]) TO service_role;

NOTIFY pgrst,'reload schema';
