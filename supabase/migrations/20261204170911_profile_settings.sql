-- Allow a signed-in household member to update only their own display name.
CREATE OR REPLACE FUNCTION softhome_private.update_profile_name(profile_name text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=''
AS $fn$
DECLARE mid integer := softhome_private.actor();
        clean_name text := trim(profile_name);
BEGIN
  IF clean_name IS NULL OR clean_name = '' OR char_length(clean_name) > 80 THEN
    RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Ad soyad 1–80 karakter arasında olmalı.';
  END IF;

  UPDATE public."Users"
  SET "Username" = clean_name
  WHERE "Id" = mid;

  PERFORM softhome_private.activity(mid, 'profil adını güncelledi.');
END
$fn$;

REVOKE ALL ON FUNCTION softhome_private.update_profile_name(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION softhome_private.update_profile_name(text) TO authenticated;

CREATE OR REPLACE FUNCTION public.softhome_update_profile_name(profile_name text)
RETURNS void
LANGUAGE sql
SECURITY INVOKER
SET search_path=''
AS 'SELECT softhome_private.update_profile_name(profile_name)';

REVOKE ALL ON FUNCTION public.softhome_update_profile_name(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.softhome_update_profile_name(text) TO authenticated;

-- Keep the legacy workspace projection in sync after Supabase confirms a new email.
CREATE OR REPLACE FUNCTION softhome_private.sync_confirmed_auth_email()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=''
AS $fn$
BEGIN
  IF NEW.email_confirmed_at IS NOT NULL AND NEW.email IS DISTINCT FROM OLD.email THEN
    UPDATE public."Users"
    SET "Email" = NEW.email,
        "NormalizedEmail" = upper(trim(NEW.email)),
        "EmailConfirmed" = true
    WHERE "AuthUserId" = NEW.id;
  END IF;
  RETURN NEW;
END
$fn$;

REVOKE ALL ON FUNCTION softhome_private.sync_confirmed_auth_email() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS softhome_sync_confirmed_auth_email ON auth.users;
CREATE TRIGGER softhome_sync_confirmed_auth_email
AFTER UPDATE OF email, email_confirmed_at ON auth.users
FOR EACH ROW
EXECUTE FUNCTION softhome_private.sync_confirmed_auth_email();

NOTIFY pgrst, 'reload schema';
