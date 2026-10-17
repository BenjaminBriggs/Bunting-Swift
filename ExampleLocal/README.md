# ExampleLocal — dev harness against a local admin

Unlike `Example/` (the feature showcase), this app is a development tool: it points at a
**locally running bunting-admin** and fetches, verifies, and evaluates real published
config end-to-end. No bundled seed, no codegen — a status list plus the Info/Debug views.

## Setup

1. Start the admin stack (in `../bunting-admin`):
   ```bash
   make setup && make dev
   ```
2. Log in at http://localhost:3000 (dex: `admin@bunting.dev` / `password`) and create an
   app with identifier **`local-demo`** (or any identifier — pass it to the script below).
   App creation publishes an initial config automatically.
3. Generate this app's bootstrap (reads the signing key from the admin's Postgres
   container and points the endpoint at the local MinIO bucket):
   ```bash
   ./scripts/local-bootstrap.sh                # app local-demo, host localhost
   ```
4. Open `ExampleLocal/BuntingExampleLocal.xcodeproj`, run on a simulator. Edit flags in
   the dashboard, publish, then tap **Refresh from local admin**.

## Notes

- The simulator shares the Mac's localhost, and App Transport Security exempts loopback,
  so plain-HTTP MinIO works without ATS exceptions. On a physical device, regenerate with
  your machine's IP (`./scripts/local-bootstrap.sh local-demo 192.168.x.x`) — and note
  ATS will block non-loopback HTTP unless you add an exception; a device is not the
  intended use of this harness.
- `BuntingConfig.plist` is generated per machine and gitignored. Until you run the
  script the app runs unconfigured (it serves call-site defaults and shows a hint).
