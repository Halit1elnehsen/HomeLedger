import { configuredHttpsOrigins, isAllowedOrigin } from "./cors.ts";

Deno.test("only exact configured HTTPS, WebView and local development origins pass", () => {
  const configured = configuredHttpsOrigins(
    "https://homeledger.example, http://homeledger.example, https://evil.example/path, https://second.example",
  );
  const checks: Array<[string, boolean]> = [
    ["https://homeledger.example", true],
    ["https://second.example", true],
    ["https://evil.example", false],
    ["https://evil.example.attacker.invalid", false],
    ["http://homeledger.example", false],
    ["https://appassets.androidplatform.net", true],
    ["http://localhost:4174", true],
    ["http://127.0.0.1:8080", true],
    ["http://localhost", false],
    ["", false],
  ];
  for (const [origin, expected] of checks) {
    if (isAllowedOrigin(origin, configured) !== expected) {
      throw new Error(
        "Unexpected origin decision for " + JSON.stringify(origin),
      );
    }
  }
  if (!isAllowedOrigin("", configured, true)) {
    throw new Error(
      "The push endpoint must allow native requests without an Origin header.",
    );
  }
});
