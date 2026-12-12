# Crash reports

When Piko crashes, the next launch sends one small report so the crash can be fixed. Users can turn this off in
Piko settings → Logging → "Send crash reports" (on by default). Turning it off also deletes any report still waiting.

## What a report contains

```json
{"v":1,"platform":"ios","app":"12.50","piko":"3.11.1-plus.22","os":"18.5","device":"iPhone16,2",
 "kind":"exception","name":"NSRangeException","reason":"index 3 beyond bounds [0 .. 2]",
 "frames":["0 CoreFoundation 0x? __exceptionPreprocess + 164", "..."],"day":"2026-12-12"}
```

Nothing else. The report has no account, handle, post text, cookies, tokens, device or install ID, IP address or
time of day. Redaction runs on the phone, then runs again in the Worker, so an old or modified app still can't
store anything personal. It replaces:

- URLs with `<url>`, emails with `<email>`, `@handles` with `@<user>`
- UUIDs with `<uuid>` and numbers of 5+ digits (post and user IDs) with `<n>`
- user file paths with `<path>`, memory addresses with `0x?` and IP addresses with `<ip>`
- long tokens in the message with `<token>`

The rules live in `worker/src/scrub.js`, `ios/Piko/PikoCrash.m` and `.../patches/CrashReports.java`.
`worker/test/parity.test.js` fails if the three copies differ.

## Security

- The Worker only accepts `POST /v1/crash` with JSON of at most 32 KB and the `X-Piko-Crash: 1` header. Every
  field is checked: unknown keys, wrong types and too-long values are rejected.
- Rate limits: 5 reports per minute per client and 300 per minute overall. The address is used only as the
  rate-limit key. It is never written anywhere, and the Worker has observability (request logs) turned off.
- The Worker can only write. It has no read endpoint.
- The R2 bucket `piko-crash-reports` is private: no public r2.dev URL and no custom domain. Only the account owner
  can read it. Objects expire after 90 days.
- Apps upload through an ephemeral session with no cookies. A failed upload is retried on later launches, for at
  most 7 days and 5 reports.

## Read reports

```sh
node crashreport/triage.mjs                               # everything, grouped by crash signature
node crashreport/triage.mjs reports/ios/3.11.1-plus.22/   # one platform/version
```

Reports are cached in `crashreport/reports/` (git-ignored).

## Deploy the Worker

```sh
cd crashreport/worker && npm ci && npm test && npx cf deploy
```

## Endpoint

The URL is set in two places: `PIKO_CRASH_URL` in `ios/Piko/Makefile` and `URL_` in `CrashReports.java`.
