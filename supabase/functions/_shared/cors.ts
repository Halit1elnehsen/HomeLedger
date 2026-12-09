const nativeWebViewOrigin = "https://appassets.androidplatform.net";
const localDevelopmentOrigin = /^http:\/\/(localhost|127\.0\.0\.1):\d+$/;

export function configuredHttpsOrigins(value: string): Set<string> {
  return new Set(
    value
      .split(",")
      .map((origin) => origin.trim())
      .filter((origin) => {
        try {
          const parsed = new URL(origin);
          return parsed.protocol === "https:" && parsed.origin === origin;
        } catch {
          return false;
        }
      }),
  );
}

export function isAllowedOrigin(
  origin: string,
  configuredOrigins: Set<string>,
  allowMissing = false,
): boolean {
  if (!origin) return allowMissing;
  return origin === nativeWebViewOrigin ||
    localDevelopmentOrigin.test(origin) ||
    configuredOrigins.has(origin);
}
