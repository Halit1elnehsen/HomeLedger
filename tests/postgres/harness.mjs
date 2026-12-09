import { readFile } from "node:fs/promises";
import { PGlite } from "@electric-sql/pglite";
import { pgcrypto } from "@electric-sql/pglite/contrib/pgcrypto";

const read = async (rel) =>
  (await readFile(new URL(rel, import.meta.url), "utf8")).replace(/^﻿/, "");

// Builds a synthetic Supabase-like database with every SoftHome migration applied.
export async function createDatabase() {
  const db = new PGlite({ extensions: { pgcrypto } });
  await db.exec(await read("./fixtures/initial.sql"));
  await db.exec(
    `CREATE ROLE anon NOLOGIN; CREATE ROLE authenticated NOLOGIN; CREATE ROLE service_role NOLOGIN; CREATE SCHEMA extensions; CREATE EXTENSION pgcrypto WITH SCHEMA extensions;`,
  );
  await db.exec(await read("../../supabase/bootstrap/upgrade-existing-supabase.sql"));
  await db.exec(`
   CREATE SCHEMA auth; CREATE TABLE auth.users(id uuid PRIMARY KEY,email text,email_confirmed_at timestamptz,raw_user_meta_data jsonb);
   CREATE TABLE auth.sessions(id uuid PRIMARY KEY,user_id uuid,not_after timestamptz);
   CREATE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $$ SELECT coalesce(nullif(current_setting('request.jwt.claims',true),''),'{}')::jsonb $$;
   CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$ SELECT (auth.jwt()->>'sub')::uuid $$;
   CREATE SCHEMA storage; CREATE TABLE storage.buckets(id text PRIMARY KEY,name text,public boolean,file_size_limit bigint,allowed_mime_types text[]);
   CREATE TABLE storage.objects(id uuid DEFAULT gen_random_uuid(),bucket_id text,name text); ALTER TABLE storage.objects ENABLE ROW LEVEL SECURITY;
   CREATE FUNCTION storage.foldername(text) RETURNS text[] LANGUAGE sql AS $$ SELECT string_to_array($1,'/') $$;
   CREATE SCHEMA realtime; CREATE TABLE realtime.messages(topic text); ALTER TABLE realtime.messages ENABLE ROW LEVEL SECURITY;
   CREATE FUNCTION realtime.topic() RETURNS text LANGUAGE sql STABLE AS $$ SELECT current_setting('test.topic',true) $$;
   CREATE FUNCTION realtime.send(jsonb,text,text,boolean) RETURNS void LANGUAGE sql AS $$ SELECT 1 $$;
   GRANT USAGE ON SCHEMA public,storage,realtime TO anon,authenticated;
   GRANT SELECT ON ALL TABLES IN SCHEMA public,storage,realtime TO anon,authenticated;
   INSERT INTO auth.users SELECT ('00000000-0000-0000-0000-'||lpad(i::text,12,'0'))::uuid,'user'||i||'@example.invalid',now(),('{"name":"Kişi '||i||'"}')::jsonb FROM generate_series(1,3) i;
   INSERT INTO auth.sessions SELECT id,id,NULL FROM auth.users;
  `);
  for (const file of [
    "20261117173936_free_private_household.sql",
    "20261119184738_profile_house_onboarding.sql",
    "20261201201947_expense_management_and_account_deletion.sql",
    "20261204115405_android_push_notifications.sql",
    "20261204170911_profile_settings.sql",
    "20261208225048_homeledger_issue_28_fixes.sql",
    "20261208230739_preserve_house_onboarding_draft.sql",
    "20261209224315_receipt_ownership_and_push_abuse_controls.sql",
  ])
    await db.exec(await read("../../supabase/migrations/" + file));
  const as = async (i) => {
    await db.exec("RESET ROLE");
    const id = `00000000-0000-0000-0000-${String(i).padStart(12, "0")}`;
    await db.query("SELECT set_config('request.jwt.claims',$1,false)", [
      JSON.stringify({ sub: id, session_id: id }),
    ]);
    await db.exec("SET ROLE authenticated");
  };
  const call = async (name, args = []) =>
    (
      await db.query(
        `SELECT public.softhome_${name}(${args.map((_, i) => "$" + (i + 1)).join(",")}) AS data`,
        args,
      )
    ).rows[0].data;
  return { db, as, call };
}
