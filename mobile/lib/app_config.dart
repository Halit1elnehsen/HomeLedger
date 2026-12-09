// The URL and publishable key are public client configuration, not secrets.
// They can be overridden at build time without changing app code.
const supabaseUrl = String.fromEnvironment(
  'SUPABASE_URL',
  defaultValue: 'https://stcvyvqejczrlbbbzsxm.supabase.co',
);
const supabasePublishableKey =
    String.fromEnvironment(
  'SUPABASE_PUBLISHABLE_KEY',
  defaultValue: 'sb_publishable_56wMnyojH4Wvt3unQO9vjw_CVPMAojK',
);
