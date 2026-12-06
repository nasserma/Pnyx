# Install guide

> **DEFERRED-VERIFICATION DOCUMENT.** Written 2026-10-10. This recipe has
> **NOT** been executed end-to-end. The intended path and exact commands
> are below, but treat them as unverified until run. **SMTP deliverability
> and the ORCID production flow are still pending owner testing.** The
> verification checklist (§8) is the gate to confirm on the first real run.
>
> **2026-12-05 REHEARSAL, executed locally on the build host.** The Docker
> path was run end to end against a throwaway database: `docker build`
> (image 285 MB), `bin/migrate` from an empty database (all 109 migrations
> at that commit, 31 public tables, PostgreSQL 18.6), boot, and the page
> checks in §8. All passed.
> The ORCID button renders once `ORCID_CLIENT_ID` is set, the server
> refuses to start without `SECRET_KEY_BASE`, and the server plus database
> used about 300 MB of memory while idle. **Still not executed:** any run on
> the real server, TLS and the reverse proxy, the ORCID production round
> trip, and mail delivery. The step-by-step handoff for the deploying agent
> is kept with the operator's deployment records.

Operator-side recipe to stand up a fresh Pnyx instance from this tree.
Run commands from the repository root on the BUILD host (the dev machine
with the toolchain — the VPS lacks the RAM for a compile; ship the built
image: `docker save | ssh <vps> docker load`) unless noted.
Nothing here is pushed anywhere by this document (push gate stands).

## 0. Prerequisites

- Elixir/Erlang toolchain. `mix.exs` targets `elixir: "~> 1.18"`; the
  project's pinned toolchain is Elixir 1.19.4 / OTP 28 (via mise), which
  is also what the `Dockerfile` builds with.
- Postgres 15+ with the `pgvector` extension available. The dev loop's
  container runs 18.x. The `delegations` unique index uses
  `NULLS NOT DISTINCT`, which needs Postgres 15+.
- A domain with TLS termination, and an SMTP relay.
- For the release path: Docker, or a host with the toolchain.

## 1. Release build

The OTP application name is `:pnyx` (`mix.exs` `app:`); the
release therefore builds as `pnyx` and the binary is
`_build/prod/rel/pnyx/bin/pnyx`.

```bash
export MIX_ENV=prod
mix deps.get --only prod
mix assets.deploy          # tailwind + esbuild + phx.digest
mix compile
mix release                # -> _build/prod/rel/pnyx
```

**`mix assets.deploy` must run before `mix release`.** It builds the
Tailwind CSS and the esbuild bundle and writes the digested `priv/static`
tree, including `priv/static/cache_manifest.json`;
`config/prod.exs` sets `cache_static_manifest` to that file, so a release
built without the assets step has no manifest, and the endpoint fails at
start with `could not find static manifest at ... Run "mix phx.digest" ...`
(`phoenix/lib/phoenix/endpoint/supervisor.ex`). `phx.digest` on its own
digests what is already there; it does not rebuild the CSS or the JS.

The tracked `Dockerfile` does the whole build (build-arg `revision` is
stamped as `APP_REVISION`) and copies only
`_build/prod/rel/pnyx` into a slim runner image whose `CMD` is
`/app/bin/server`:

```bash
docker build --build-arg revision="$(git rev-parse --short HEAD)" -t pnyx .
```

The install image also carries the licence texts at `/app`: the MIT
licence (`LICENSE`), the third-party notices (`THIRD_PARTY_NOTICES.md`)
and the third-party licence texts (`licences/`).

Release boot scripts come from the `rel/overlays/bin` overlays:

- `bin/server` -> `PHX_SERVER=true exec ./pnyx start`
- `bin/migrate` -> `./pnyx eval Pnyx.Release.migrate`
  (`Pnyx.Release` in `lib/pnyx/release.ex`)

**2026-10-13 UPDATE — Fly coupling REMOVED.** The libcluster topology,
the `FLY_APP_NAME` boot raise, the cluster-guard plug, and the Fly-shaped
`rel/env.sh.eex` are gone (commit this batch): a plain VPS is the
supported host. The prod boot now requires `DATABASE_URL`,
`SECRET_KEY_BASE` and `PHX_HOST` (it drives `check_origin`, the canonical
www redirect, and is mandatory at boot — runtime.exs raises when missing).
`RELEASE_COOKIE` is
needed only if you deliberately run multi-node. The optional MCP Redis
session store keeps working; its namespace is no longer Fly-derived.

## 2. Database

There is **no `docker-compose.yml` in the tree.** The committed
`config/dev.exs` expects role `postgres` / password `postgres`, database
`pnyx_dev`, port 5432. (A local development instance may instead run a
container named `pnyx-db` on host port 5433 with role `pnyx`; that is a
local, uncommitted customization, not the shipped shape.) The equivalent
for a fresh instance:

```bash
docker run -d --name pnyx-db \
  -e POSTGRES_USER=pnyx \
  -e POSTGRES_PASSWORD='<db-password>' \
  -e POSTGRES_DB=pnyx_prod \
  -p 5432:5432 \
  -v pnyx-pgdata:/var/lib/postgresql \
  pgvector/pgvector:pg18
```

Two facts about this init and this image that the commands below depend on:

- **`POSTGRES_USER` is the cluster superuser**, and on a fresh official-image
  init it is the *only* role created — there is no `postgres` role unless you
  ask for one. `psql -U postgres` fails on such a container with
  `role "postgres" does not exist` (verified on a throwaway `pgvector/pgvector:pg18`
  init: `psql -U pnyx` reports `rolsuper = t`; on PostgreSQL 18 the
  column is `rolsuper`, not the older `usesuper`). Every `psql` step below
  therefore uses the role you configured.
- **The volume target is `/var/lib/postgresql`, not
  `/var/lib/postgresql/data`.** The image sets
  `PGDATA=/var/lib/postgresql/18/docker` and declares
  `/var/lib/postgresql` as its volume; mounting `.../data` puts the volume
  where the server never writes, so the cluster silently does not persist.
  (Cross-checked on the live container: `docker inspect` mount list and
  `echo $PGDATA`.)

**pgvector SUPERUSER step — run this BEFORE migrations.** The migration
`priv/repo/migrations/20260607120000_add_content_embedding_to_opinions.exs`
does `CREATE EXTENSION IF NOT EXISTS vector`, but the application role
cannot create an extension; only the Postgres superuser can. Run it once
against the fresh database (this is the recipe already in the operator
guide):

```bash
docker exec pnyx-db psql -U pnyx -d pnyx_prod \
  -c "CREATE EXTENSION IF NOT EXISTS vector; \
      GRANT ALL ON SCHEMA public TO pnyx;"
```

Then migrate. **The container has SSL off**, and a production-shaped
connection attempts TLS by default — `DATABASE_SSL_VERIFY=false` is *not*
enough, because the handshake still happens and fails with
`** (Postgrex.Error) ssl not available` (both arms run live against the
local container). Thread `DATABASE_SSL=false` into every command that points
at it:

```bash
# release path:
DATABASE_SSL=false _build/prod/rel/pnyx/bin/migrate
# or, from the toolchain against the prod DATABASE_URL:
MIX_ENV=prod DATABASE_SSL=false \
  DATABASE_URL='ecto://pnyx:<db-password>@127.0.0.1:5432/pnyx_prod' \
  mix ecto.migrate
```

The same `DATABASE_SSL=false` belongs on every later release start against
this container; a managed Postgres with TLS enabled needs neither variable.

## 3. Environment (.env shape)

Every variable below is read by `config/runtime.exs` (or, for the OIDC
vars, by `Pnyx.Oidc` at seeding time). None are invented, and this
table and `.env.example` are kept in step: the template carries this same
set plus `APP_REVISION` (a Docker build arg, not a runtime read) and
nothing else. Two sweeps keep it honest — 2026-10-11 removed the
previously-listed dead vars (`GOOGLE_*`, `AMPLITUDE_KEY`,
`OBAN_WEB_USERNAME`, `OBAN_WEB_PASSWORD`), and 2026-11-15 added the
runtime variables that were missing from the template (`DATABASE_SSL`,
`DATABASE_SSL_VERIFY`, `MAILER`, `SMTP_*`, `LEGAL_*`, `MCP_API_KEY`,
`PIN_EMBEDDINGS`, `OIDC_PROVIDERS`, the legacy
`ORCID_*` set).

Runtime-wide (all environments):

| Var | Purpose |
| --- | --- |
| `MCP_API_KEY` | Operator Bearer key for `/mcp`; fail-closed when unset/empty (401). |
| `LEGAL_HOST` / `LEGAL_CONTACT` / `LEGAL_JURISDICTION` | Legal-page text (optional; neutral placeholder when unset). |
| `LEGAL_LOG_RETENTION_DAYS` / `LEGAL_BACKUP_RETENTION_DAYS` | Retention windows, integer (optional). |
| `PHX_SERVER` | Set `true` to run the HTTP server in a release. |
| `TRUSTED_PROXIES` | The single address the proxy connects FROM (an exact IP, a /32 — see the caveat section below; the proxy must APPEND to `X-Forwarded-For`). Unset = `remote_ip` is the proxy's address for every client; set = per-IP limiter arms become per-client again. |
| `FEATURE_FLAGS` | Comma/semicolon `flag=value` overrides, e.g. `delegation_enabled=true,membership_approval_mode=true`. |
| `QUESTION_SIMILARITY_THRESHOLD` | Trigram similarity score (0–1) at which a member's new question is held for operator approval at `/admin/questions`; default `0.45`. Absent, malformed or out of range keeps the default. |
| `INSTANCE_TIME_ZONE` | The instance's time zone as a zone name (`Etc/UTC` is the default; `America/Toronto` is an example). The email about questions goes out at 07:00 in this zone, daylight saving included. A value that is not a known zone name stops the boot. |
| `PIN_EMBEDDINGS` | Set `openai` to opt into OpenAI embeddings; anything else keeps the Fake (no member text leaves the instance). |
| `BASE_URL` | Instance base URL used to derive OIDC redirect URIs. |
| `OPENAI_API_KEY` / `OPENAI_ORGANIZATION_KEY` | Read only by the opt-in embeddings adapter (`PIN_EMBEDDINGS=openai`); optional and otherwise unused. |

Prod-only (`config_env() == :prod`):

| Var | Purpose |
| --- | --- |
| `DATABASE_URL` | **Required.** `ecto://USER:PASS@HOST/DATABASE`. |
| `DATABASE_SSL` | Default `"true"`; set `"false"` to disable TLS entirely (no SSL attempt) — required for the local container in §2, which has SSL off. |
| `DATABASE_SSL_VERIFY` | Default `"true"`; set `"false"` to keep TLS but disable peer verification. |
| `POOL_SIZE` | DB pool size (default 10). |
| `SECRET_KEY_BASE` | **Required.** Generate with `mix phx.gen.secret`. |
| `PHX_HOST` | **Required in production — the real public host.** Drives the endpoint URL and `check_origin` (2026-10-13 fix — was pinned to pnyx.local). Mandatory at boot since the 2026-11-15 pre-deploy hardening batch: runtime.exs raises when it is unset (the old `example.com` silent fallback is gone). |
| `PORT` | HTTP listen port (default 4000). |
| `MAILER` | `smtp` (default) or `sendgrid`. |
| `SENDGRID_API_KEY` | Used when `MAILER=sendgrid`. |
| `SMTP_HOST` | SMTP relay host. |
| `SMTP_PORT` | Default 587. |
| `SMTP_USERNAME` / `SMTP_PASSWORD` | Relay credentials. |
| `SMTP_SSL` | `"true"` for implicit TLS (e.g. port 465). Also sets the STARTTLS policy to `never` unless `SMTP_TLS` is set. |
| `SMTP_TLS` | `always` (default) / `if_available` / `never`. |
| `SMTP_TLS_VERIFY` | Relay certificate verification, on by default; `false` relaxes verification only. The relay's certificate is checked against the CA bundle shipped in the release and against `SMTP_HOST`. |

Dev+prod block (`config_env() in [:dev, :prod]`):

| Var | Purpose |
| --- | --- |
| `ORCID_CLIENT_ID` / `ORCID_CLIENT_SECRET` / `ORCID_CALLBACK_URL` | Legacy ORCID provider path (also seeds the `orcid` provider — see §5). `ORCID_CALLBACK_URL` is the redirect URI registered at ORCID and is stored on the provider row by the seeding step. |
| `ORCID_SCOPES` | Scopes requested from ORCID, space or comma separated. Unset = `openid /authenticate`. Stored on the provider row by the seeding step (create and update). |
| `OPERATOR_OIDC_IDS` | Operators declared at deployment, as one or more `provider, identifier` entries separated by semicolons. The provider must be configured and enabled (lower-case name, as in the provider table; `orcid` for ORCID). For `orcid` the identifier is a valid ORCID iD (hyphens optional; final `x` either case); for any other provider it is that provider's subject identifier (non-empty, no spaces). A listed person becomes an operator at their next sign-in when both match. **Required in production**: an absent or empty list stops the boot, a malformed entry stops the boot naming the entry, and an unknown or disabled provider stops the boot naming the provider. |
| `ORCID_BASE_URL` | Default `https://orcid.org`. |
| `ORCID_API_BASE_URL` | ORCID Public API host used for the member's public record — default `https://pub.orcid.org`, or `https://pub.sandbox.orcid.org` when `ORCID_BASE_URL` points at `https://sandbox.orcid.org`; set it to point the Public API at a sandbox independently of the sign-in host. |
| `ORCID_MAIL` / `CONTACT_EMAIL` | From: address and contact inbox (`ORCID_MAIL` preferred; `CONTACT_EMAIL` legacy fallback). |
| `TURNSTILE_SITE_KEY` / `TURNSTILE_SECRET_KEY` | Cloudflare Turnstile; fails closed when configured. |

MCP Redis session store (optional; only active when
`MCP_SESSION_REDIS_URL` is set):

| Var | Purpose |
| --- | --- |
| `MCP_SESSION_REDIS_URL` | Enables a Redis-backed MCP session store. |
| `MCP_SESSION_TTL_MS` | Session TTL (default 7200000). |
| `MCP_SESSION_REDIS_POOL` | Pool size (default 5). |

Seeding-time (read by `Pnyx.Oidc.ensure_seeded/0`, not
`runtime.exs`):

- `OIDC_PROVIDERS` — JSON list of provider objects (see §5).
- The secret env var each provider names in `client_secret_env`
  (defaults to `OIDC_<NAME>_CLIENT_SECRET`).
- Legacy fallback `ORCID_CLIENT_ID` / `ORCID_CLIENT_SECRET` /
  `ORCID_BASE_URL` / `ORCID_CALLBACK_URL` / `ORCID_SCOPES` (see §5).

Multi-node only (ignored single-node): `RELEASE_DISTRIBUTION`,
`RELEASE_NODE`, `RELEASE_COOKIE` (see `rel/env.sh.eex` comments).

### Reverse proxy, per-IP rate limiting, and the fixed-window bound (caveats)

The intended deployment terminates TLS at an existing reverse proxy in
front of the app. The app itself reads only `conn.remote_ip`; by default
(no `TRUSTED_PROXIES`) there is no `X-Forwarded-For` handling, so behind a
single proxy every request arrives with the
proxy's address and the **per-IP rate-limit buckets degenerate into
instance-wide shared budgets** (the account-completion code-request and
confirm endpoints' per-IP arms, and any other per-IP limiter arm).
Coordinated enrollment — e.g. a council signing up together — can exhaust
the shared bucket and lock legitimate members out with "Too many attempts",
and the per-IP arm provides no per-attacker isolation at all.

**The fix (landed 2026-11-15).** `PnyxWeb.Plugs.TrustedProxyRemoteIP`
— installed in the endpoint pipeline before the router — rewrites
`conn.remote_ip` from the `X-Forwarded-For` chain **only when the direct
peer is listed in `TRUSTED_PROXIES`**. **List the SINGLE address the
proxy connects FROM — an exact IP, a /32 (`TRUSTED_PROXIES=203.0.113.10`),
not a LAN CIDR: a wider net additionally trusts every host on that LAN
as a valid chain hop. Never list public client ranges.**
**Precondition: the proxy must APPEND the client address to
`X-Forwarded-For`** (nginx:
`proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for`; Caddy's
`reverse_proxy` does it by default) — a proxy that strips or drops the
header leaves the plug with nothing to validate. Trust is fail-closed: an
unset/empty
`TRUSTED_PROXIES` is a pass-through — exactly the old behavior, every
request keeps the proxy's address — and a peer not in the list has its
`X-Forwarded-For` ignored entirely, so a spoofed header cannot move a
limiter arm. With the proxy listed, the chain is walked right-to-left past
trusted hops and `remote_ip` becomes the client the trusted chain
validates, making the per-IP arms per-client again. The **per-account arms
remain effective regardless**: they key on the account, not the address.

**Fixed-window boundary burst (accepted deviation E-2).** The limiter
(`Pnyx.RateLimiter`) is a fixed-window counter: the cap applies per
window bucket, and a caller who spends a full cap at the end of one window
and another at the start of the next can reach **up to 2x the cap** across
that boundary. That is the guaranteed bound — caps are not sliding-window
limits. Size caps for the boundary case, not just the steady-state rate.

## 4. Feature flags

Flags default to **off** (`Pnyx.FeatureFlags.default_flags/0`):
`delegation_enabled` and `membership_approval_mode` are both false. Turn one on
per instance through `FEATURE_FLAGS` (e.g. the trial's eventual set —
membership approval on, delegation still off pending its enablement
blocker):

```bash
FEATURE_FLAGS=membership_approval_mode=true,delegation_enabled=false
```

## 5. OIDC provider seeding

Providers are seeded by `Pnyx.Oidc.ensure_seeded/0`, invoked through the
release command:

```bash
bin/pnyx eval 'Pnyx.Release.seed_sign_in()'
```

Run it **once before the first start** on a fresh database, and again after
the server's provider settings change. The command starts the database
connection only for the call (`Ecto.Migrator.with_repo/2`, the same
mechanism `bin/migrate` uses) and stops it afterwards, so it works on a
release VM that has not started the application; it prints one line per
provider it wrote.

It sources providers from **`OIDC_PROVIDERS`** (JSON list) when set, and
otherwise falls back to the **legacy `ORCID_*` path**, which seeds a
single `orcid` provider when `ORCID_CLIENT_ID` is present
(issuer `ORCID_BASE_URL`, `client_secret_env` `ORCID_CLIENT_SECRET`,
`email_domains` empty, enabled). The orcid row takes its redirect URI from
**`ORCID_CALLBACK_URL`** and its scopes from **`ORCID_SCOPES`** (space or
comma separated). With `ORCID_SCOPES` unset the stored set is
`["openid", "/authenticate"]`, the set the pilot runs with: `openid` completes
the token exchange and `/authenticate` returns the ORCID iD. The
`/read-limited` employments capture is an advisory extra that degrades to an
empty list, never a blocker, so it is not requested by default.

Seeding is idempotent: matching names are updated, not duplicated. Both
`scopes` and `redirect_uri` are written on create AND on the update of an
existing row, so after changing `ORCID_CALLBACK_URL`, `ORCID_SCOPES`,
`BASE_URL` or an entry's `redirect_uri`/`scopes`, re-run the seeding step
against the running container and the stored row is brought in line. A blank
variable is treated as unset: the legacy update then leaves the redirect URI
already stored on the row alone.

**Boot refuses a provider with no usable redirect URI.** At start,
`Pnyx.Oidc.verify_seeded!/0` raises for every enabled provider whose
`redirect_uri/1` is nil or has no host, and for one whose URI is on the
provider's own host (the derived fallback did exactly that on the first fresh
instance, producing a URI no provider can match). The message names the
provider and the variable to set: `ORCID_CALLBACK_URL` (legacy ORCID path),
`BASE_URL`, or the entry's `redirect_uri`. An empty provider table while a
provider is configured is still a boot error.

Example `OIDC_PROVIDERS` value (from the seed file's own header):

```json
[{"name":"example-idp",
  "issuer":"https://sso.example.org",
  "client_id":"...",
  "client_secret_env":"EXAMPLE_IDP_CLIENT_SECRET",
  "email_domains":["example.org"],
  "scopes":["openid","email","profile"],
  "redirect_uri":"https://<instance-host>/auth/oidc/example-idp/callback"}]
```

Malformed entries are skipped rather than crashing boot. The generic login
door is `/auth/oidc/:provider`; ORCID also has the legacy
`/auth/orcid` door.

Against a running container the seeding call is:

```bash
docker exec <container> bin/pnyx eval 'Pnyx.Release.seed_sign_in()'
```

(`bin/pnyx` is the release script inside the image: the Dockerfile
copies the release to `/app` with `WORKDIR /app`, and `rel/overlays/bin/migrate`
runs `./pnyx eval ...` the same way.)

## 6. Operator provisioning

Operators are declared on the server. Set `OPERATOR_OIDC_IDS` in the
environment file to one or more entries separated by semicolons, each the
provider name, a comma, and that person's identifier at the provider. For
`orcid` the identifier is a valid ORCID iD; for any other configured
provider it is that provider's subject identifier (no spaces). When one of
those people signs in, the account becomes an operator if the account's
sign-in provider and identifier both match. They confirm their email like
every member, and they are operators once it is confirmed. Adding an entry
takes effect at that person's next sign-in. Removing an entry does not
remove the role from an account that already holds it. Every named provider
must be configured and enabled: an unknown or disabled provider stops the
boot naming it, and an empty list in production stops the server from
starting, so every instance names at least one operator here.

Example:

    OPERATOR_OIDC_IDS=orcid, 0000-0002-0000-0000 ; another-provider, abc123

The list at the first production start is kept as the founding set, by
provider and identifier; later changes to the list do not change it, and a
founding operator's role cannot be removed. The Operators page shows each
operator's provider and identifier, so the exact entry text for a provider
other than orcid can be copied from there.

An operator can also promote a member or remove another operator's role on
`/admin/operators` (operator-only). The command-line task stays for
recovery — it grants or revokes the role out-of-band (`admin` internal
token):

```bash
MIX_ENV=prod mix pnyx.set_operator <email>          # grant (email must already exist, role user/waiting_list)
MIX_ENV=prod mix pnyx.set_operator <email> --revoke  # back to "user"
```

The account must exist first (the task refuses unknown emails, and refuses
`spam`/`blocked`/`admin` rows). On a fresh instance, create the account by
signing in through an enabled provider (it will land `waiting_list` under
approval mode, or `user` if the domain matches — see the operator guide's
Membership approval section), then grant the role.

**Release caveat (unverified):** `mix pnyx.set_operator` is a Mix task and
Mix tasks do not run inside a release. Run it from the build host with the
toolchain pointed at the prod `DATABASE_URL`
(`MIX_ENV=prod DATABASE_URL=... mix pnyx.set_operator <email>`), or add a
release `eval` wrapper later. The same caveat applies to the seed scripts
in §7 unless run with the toolchain.

## 7. Instance seeds

Starting categories (halls) and the `uncategorized` review queue:

```bash
MIX_ENV=prod mix run priv/repo/instance/seeds.exs
```

Halls come from `config :pnyx, :initial_halls` (default
`governance`, `finance`, `policy`, `membership`, `operations`,
`communications`), plus `uncategorized`. Idempotent (get-or-create).

Base seeds `priv/repo/seeds.exs` (run by `mix ecto.setup`) create a
**local dev fixture** `admin@pnyx.local` with demo authors/statements/
votes. Decide per instance whether to run them in prod; they are not
required for a real instance and the operator grant (§6) is the supported
path to an operator account.

## 8. Verification checklist

**Battery green first** (this is the project's verification protocol):

```bash
MIX_ENV=test mix test        # expect at least 1003 tests (the count only grows), 0 failures, nothing excluded (run at seeds default, 0, 7777)
```

Then, on the fresh instance:

- [ ] Server up: `PHX_SERVER=true bin/pnyx start` (or `bin/server`)
  boots without raising (checks env completeness — `DATABASE_URL`,
  `SECRET_KEY_BASE` and `PHX_HOST` are all mandatory at boot;
  `PHX_HOST` drives check_origin).
- [ ] `/log_in` reachable while logged out (HTTP 200 — it is an
  allowlisted door past the content wall).
- [ ] ORCID button renders on `/log_in` ("Log in with ORCID") when
  `ORCID_CLIENT_ID` is set.
- [ ] MCP `/mcp` rejects without a key (401 when `MCP_API_KEY` is unset or
  wrong; fail-closed).
- [ ] `/terms` and `/privacy-policy` render (neutral placeholders until
  the `LEGAL_*` values are set).

Pending owner testing (do not treat as verified): confirm email
confirmation deliverability through the configured SMTP relay, and the
ORCID production authorize/callback round-trip end-to-end.
