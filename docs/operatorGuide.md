*Pnyx is derived from the [YouCongress](https://github.com/youcongress/youcongress) upstream project, used under the MIT licence; the licence text is in [LICENSE](../LICENSE).*

# Pnyx operator guide

Operator-facing reference for running a Pnyx instance. Operators configure
and curate; they do not participate. Members deliberate.

(The member-facing counterparts are the FAQ at `/faq` on a running
instance, the membership guide at `docs/membershipGuide.md`, and the
README's platform description.)

## Operating posture

- Private, closed-membership deliberation space: member content sits behind
  the content wall (`RequireLoginForContent`) and robots.txt disallows all
  crawling. What an anonymous visitor can reach is the door set only, never
  content: `/log_in`, `/waiting-list`, the auth routes (`/auth/*`,
  `/users/confirm`), `/account-completion/*`, and the informational/legal
  pages `/terms`, `/privacy-policy`, `/about`, `/faq`, `/contact`
  (owner decision 2026-11-15, R-20 — the anonymous nav and footer links must
  not be dead ends). Everything else redirects to `/log_in`.
- Vote outcomes and tallies are indicative, not binding decisions.
- The AI pipeline is removed, not merely dark: quote synthesis, AI
  verification, digital twins and Wikidata lookups (their workers, enqueue
  paths and feature flags) are gone from the tree (owner ruling 2026-12-05).
  Member-authored content with optional source links is the only content
  path. The legacy AI paths at question creation, hall classification and
  title suggestions are gone as well. A question is published in the
  member's own wording with the category picked on the form; categories
  are never inferred from the text, a question created without one lands
  in Uncategorized as its main hall, and the admin uncategorized worklist
  is where the operator re-files it. A question's address is
  `/question/<number>` with a
  random nine-digit number: the number carries no meaning and cannot be
  used to count the instance's questions.

## Accounts and roles

Roles are set by the deployment, never chosen by the member in the UI:

- **operator** (`admin`): configures and curates. Excluded from
  participation: cannot vote, delegate, take a position, or edit member content;
  not counted in registered-members denominators. Delegate pickers and
  vote submission are blocked at the changeset level for operators.
- **member** (`user`): the participant role. Own-content-only edits.
- `waiting_list` / `spam` / `blocked`: gate roles.

There is no moderator role (dropped 2026-11-15): the former
member-plus permission clauses never had a moderation capability or a
provisioning path. Member + operator is the whole role model.

Declaring the first operators:

    OPERATOR_OIDC_IDS=orcid, 0000-0002-0000-0000 ; another-provider, abc123

Set `OPERATOR_OIDC_IDS` on the server to one or more entries separated by
semicolons. Each entry is the name of a provider configured for the
instance, a comma, and that person's identifier at the provider. For the
`orcid` provider the identifier must be a valid ORCID iD (hyphens optional;
the final check character either case); for any other provider it is that
provider's subject identifier, written exactly as the provider presents it
(non-empty, no spaces).

When one of those people signs in, the account becomes an operator — a new
account and an existing one alike — when the account's sign-in provider and
its identifier at that provider match an entry. They confirm their email
like every member, and they are operators once it is confirmed. Adding an
entry takes effect at that person's next sign-in. Removing an entry does
not remove the role from an account that already holds it. An empty list in
production stops the server from starting.

Every provider named in the list must be configured and enabled. A name
that is not — a typo, or a provider left disabled — stops the server from
starting and names the unknown provider. The Operators page shows each
operator's sign-in provider and identifier, so the exact
`provider, identifier` text for a provider other than orcid can be copied
from there.

The list as it stood at the instance's **first production start** is kept
as the founding set, by provider and identifier. Those people are the
founding operators: their operator role can never be removed, neither on
the Operators page nor with the command-line task. Operators added later —
on the page, or by an entry added to the list afterwards — can be removed.

The command-line task stays for recovery:

    mix pnyx.set_operator <email> [--revoke]
    mix pnyx.set_operator --fixup-creator   # legacy creator rows -> member

An operator promotes or removes other operators on the Operators page
(`/admin/operators`, operator-only). The page lists every operator with
their name, email, sign-in provider and identifier, and whether the email
is confirmed. An operator
can search for a member by name, email or ORCID iD and make them an
operator, or remove the role from another operator who is neither a
founding operator nor still named in `OPERATOR_OIDC_IDS`. A declared
operator keeps the role because the next sign-in grants it again: the
durable removal is the deployment entry first, then the page, and the page
refuses the removal and states the reason while the entry is still there.
Nobody can remove their own role, so an instance cannot lock
itself out. A role change signs the
affected account out, and the change is written to the application log with
the operator who made it.

Only an approved member can be made an operator: the member search offers
accounts whose role is `user`, `Pnyx.Accounts.promote_operator/2` refuses a
`waiting_list` account with `{:error, :waiting_list}`, and the page states
that reason if a stale request targets one. The waiting list is the approval
gate, and removing the operator role writes the account back to `user` — so a
promotion made before approval would leave that person a full member without
ever passing the gate. Approve the account on the membership worklist first,
then promote it.

Accounts are created ONLY by self-signup through a configured OIDC
provider (owner ruling, Stage 4.2). There is no admin-created account
flow in the UI and no account-management UI at all: removing or
modifying an existing account's identity is an out-of-band operator
action; the operator role itself is managed on the Operators page.
Registration is gated at email confirmation; the
email-domain gate assigns member or `waiting_list` at confirmation
time (with `membership_approval_mode` on, every registration lands on
`waiting_list` — see below). Operator local accounts get credentials
out-of-band (there is no web signup, no password reset, no magic links).

## Authentication configuration

- Generic OIDC: `/auth/oidc/:provider` and
  `/auth/oidc/:provider/callback`, one button per configured provider.
- ORCID is a provider case with extras (employments fetch, affiliation
  recording, id-format validation).
- Providers are configured per instance (issuer/discovery URL,
  client id/secret, scopes, email-domain allowlist). The generic
  surface is the `OIDC_PROVIDERS` env JSON seeded idempotently by
  `Pnyx.Oidc.ensure_seeded/0` (see `docs/installGuide.md` §5 and
  `lib/pnyx/oidc.ex`); the legacy `ORCID_*` vars documented in
  `config/runtime.exs` cover only the single-ORCID case.
- Cloudflare Turnstile, when configured, fails closed.
- Password sign-in: if the instance holds an operator account with a
  password set out-of-band, the password form is hidden while a provider
  is enabled; reach it by typing `/log_in?local=1`.

## Membership approval (`:membership_approval_mode`, default off)

The membership gate at email-confirmation time has two modes, selected
by the `:membership_approval_mode` feature flag (default off). Enable it
per instance with `FEATURE_FLAGS=membership_approval_mode=true`.

- **Flag off (package default).** The historical email-domain rule: a
  confirmed registration becomes a full member only when the confirmed
  email's domain is on the provider's `email_domains` allowlist; every
  other registration lands on `waiting_list`. A nil email or a provider
  with no configured domains can never promote directly.
- **Flag on.** EVERY non-privileged OIDC registration lands
  `waiting_list` regardless of domain. The matched allowlisted domain is
  no longer a promotion path; it travels only as an informational signal
  on the worklist, telling an operator which registrations the old rule
  would have admitted. Admission is entirely an operator decision.

The page is Membership at `/admin/approvals` (operator-only), reached
from the Admin page at `/admin`. It lists every account of the instance
except a blocked one: the accounts sitting in `waiting_list` come first,
so an operator can act on them, and the members follow in alphabetical
order. A waiting account shows the ORCID identity and the matched
allowlisted domain where present, and offers **Approve** and
**Deny (block)** actions; an approved account shows the status Member and
no action.

Each row also shows the member's name and, beside it, the organisation
from the most recent entry in their cached public ORCID employments, next
to the email address. Both values are taken from the person's public
ORCID record when they first sign in with ORCID. Nothing verifies them
and nothing gates on them: they are display signals so that an operator
can recognise the person behind an address, never a reason to approve or
deny on their own.

**Approve or deny.** Approve promotes `waiting_list -> user`. Deny marks
the account `blocked` (owner ruling, roadmap §7.1) and is irreversible:
the denied account does not re-queue, and the member cannot re-enter
even if their email domain later matches a gate. Both actions refuse an
account that is not currently on the waiting list; there is no invented
third state.

Enforcement is at the handler, not the template. The route runs through
`:require_admin_user`; `UserAuth.required_live_access/1` pins the
connected socket to `:admin` so a connected socket cannot outlive the
role; and `handle_event/3` repeats the operator check for defense in
depth.

## Question Approvals

A member's new question is compared with earlier questions by the
database's trigram similarity function (`pg_trgm`; no network call). When
the closest earlier question scores at or above the threshold — 0.45
unless `QUESTION_SIMILARITY_THRESHOLD` overrides it — the question is
saved waiting for approval instead of opening, and its voting period has
not started. An operator's own questions are never checked.

The worklist is Question Approvals at `/admin/questions` (operator-only),
reached from the Admin page at `/admin`. Each entry shows the
question's text, who posed it and when, and the closest earlier questions
with their scores and links, computed when the page is shown. **Approve**
opens the question and starts its voting period at that moment, for the
period the member chose (never less than two weeks). **Decline** marks it
not approved; the member is told on the question page and can change the
text and submit it again, which runs the comparison again — still similar
means waiting again, no longer similar means it opens at that moment. A
question that is waiting or declined takes no vote, position or like, and
stays out of the question lists and counts; it is reachable by its own
address. Both decisions are enforced in the context with the acting user,
so a caller who is not an operator changes nothing.

## Halls (categories)

- There is no hall-administration page. The operator surfaces are the Admin
  page at `/admin`, which links to Question Approvals, Uncategorized,
  Membership and Operators, plus the `/oban` dashboard. Halls are
  created by an operator from the question
  form's hall input — free-text naming there is operator-only
  (`Halls.filter_creatable/2` strips a member-supplied new name) — or by the
  instance seeds.
- The Uncategorized queue (`/admin/uncategorized`, operator-only)
  lists questions filed to the catch-all `uncategorized` category and refiles
  each one into an **existing** hall; it cannot mint a category. A cluster of
  such questions is the demand signal for adding one, which is then done from
  the question form.

## Delegation model (ruled 2026-10-02, amended 2026-10-13)

Delegation is behind the `:delegation_enabled` feature flag and is OFF by
default (`FeatureFlags.default_flags/0` returns false); enable it per
instance with `FEATURE_FLAGS=delegation_enabled=true`. With the flag off no
delegation control renders, and every delegation write is refused **at the
context, not only in the UI**: `create_delegation/1`,
`create_statement_delegation/1`, `renew_delegation/2`, `update_delegation/2`
and both delete paths return `{:error, :delegation_disabled}`, so no caller
can mint, revive, re-stamp, or remove a row while the feature is off (R-14;
universal since `1ab518cd`). Reads are unaffected. With it on:

- One delegation type: **standing (global)** — a member delegates to one
  other member for all questions until removed. (Per-question assignment
  was ruled out 2026-10-13: schema columns remain in the data layer, inert;
  no scoped row is ever written. The question-by-question override is the
  member's own direct vote.)
- A delegator's direct vote on a question overrides their delegation
  there. An abstain counts as a direct vote and still suppresses the
  delegation; the member's own vote is what wins.
- Weight is one level deep and never composes: `A -> B -> C` sends A's
  weight to B only, never on to C. A delegate's weight is
  `1 + the number of members delegating to them who did not vote directly
  on that question`.
- Standing rows carry a 4-month expiry set at creation; delegating again
  or pressing Renew on the member's profile re-sets the window. Legacy
  rows created before the expiry machinery have NULL expiry and never
  lapse. A past-expiry row is left in place but inactive — it silently
  stops counting.
- Redelegating supersedes the prior standing row atomically (one active
  standing row per member: the create deletes the member's earlier rows —
  active and lapsed — and refreshes weights in the same transaction).
- R4 (delegate-asceticism): a member who holds incoming delegations and
  chooses to delegate onward cancels ALL of their incoming delegations
  outright — nothing is reassigned and the weight does not flow to the new
  delegate. The UI warns first ("Delegating will cancel the N people who
  delegated to you"). (R2 is the direct-vote override above, not this rule.)
- Operators cannot delegate at all.

## SMTP and email

- Default mailer is SMTP (`MAILER=smtp`); SendGrid exists as an opt-in
  adapter (`MAILER=sendgrid`). All confirmation and notification mail flows
  through it; `SMTP_*` is transport only — it is not a contact address.
- **Confirmation codes are stored as slow salted hashes.** Six digits have
  only a million possible values, so a plain SHA-256 digest would be reversible
  from a database dump in about a second. Each issued code is therefore stored
  in `users_tokens.token` as `pbkdf2-sha256$<iterations>$<salt>$<hash>` —
  PBKDF2-HMAC-SHA256 with a fresh 16-byte salt per code, at the iteration count
  of `config :pnyx, :confirmation_code_iterations` (roughly 0.1 s per
  derivation, so one million guesses cost days of CPU time). A code issued
  before this change sits in the old plain-digest form and no longer verifies;
  the member must use "Send a new code" — no migration rewrites outstanding
  rows.
- The **contact form's delivery inbox** is `ORCID_MAIL` (`CONTACT_EMAIL`
  accepted as a legacy alias). The form is configured-or-refuse: with no
  inbox set, `Contact.deliver/1` returns `{:error, :unconfigured}` and no
  mail is built, and the page shows a "not connected" notice instead of
  claiming delivery.
- `LEGAL_CONTACT` is a **separate, displayed address**: it is what the terms
  and privacy pages and member-facing "contact us" lines render (plain-text
  guidance when unset, never a dead mailto). Setting it does not configure
  form delivery, and configuring form delivery does not display an address.
- With neither set, a member has no in-product route to the operators and no
  address to fall back to — the form refuses and the legal pages render the
  neutral placeholder.

Operators receive one email that lists the actions waiting on them: the
accounts on Membership, the questions on Question Approvals and
the questions on Uncategorized, each section with its count and a link to
its page. It is sent at 07:00 in the instance's time zone
(`INSTANCE_TIME_ZONE`), daily or weekly as `OPERATOR_EMAIL_FREQUENCY`
sets (weekly when unset), and only when at least one of the three lists
has an item. Every operator account with a confirmed address receives it,
in addition to any member email that account chose. Operators cannot
switch it off.

## Members on phones

Members can use Pnyx on a phone in two ways: installed from their browser as a
home-screen bookmark, or through the Pnyx Participate app for Android. Both
show the same pages and the same sign-in. The steps are in the member guide
(`docs/membershipGuide.md`, and the Help page at `/help`).

The instance does not distribute the app. Pnyx Participate is still being
built; when a member wants it, the operator gives them the app file, and the
member opens it and follows the prompts on the phone, which asks once for
permission to install from that source. The operator also tells members the
address of the instance, because the app asks for it on first open and
remembers it afterwards; its single menu action, Change instance, forgets the
address and the session.

Nothing on the server changes for either way. The bookmark and the app both
open the same pages, and neither needs a setting, a worker or an account
change on the instance.

## Legal pages (4.6)

Terms and privacy pages are configuration-driven
(`LEGAL_HOST`, `LEGAL_CONTACT`, `LEGAL_JURISDICTION`,
`LEGAL_LOG_RETENTION_DAYS`, `LEGAL_BACKUP_RETENTION_DAYS`, all optional;
pages render neutral placeholders until set). The host owes these
values before a real trial.

## Operations

- Background jobs run on Oban; the dashboard is at `/oban`,
  admin-gated, in every environment. Scheduled jobs: rate-limit
  pruning and pending-registration pruning (nightly). No AI worker remains:
  the verification, synthesis, digital-twin and Wikidata workers and their
  enqueue paths were removed (owner ruling 2026-12-05).
- Data protection: pgvector extension must be created by the Postgres
  superuser in a fresh database before migrations; the application role
  cannot. After any `ecto.reset`:

      docker exec <db-container> psql -U <superuser> -d <db> \
        -c "CREATE EXTENSION IF NOT EXISTS vector; \
            GRANT ALL ON SCHEMA public TO <app-role>;"

  `<superuser>` is the role that initialized the cluster — `POSTGRES_USER`
  on a fresh official image init (default `postgres`), so it is whatever the
  container was created with, not always `postgres`.

- Dev server runs on the instance's configured bind address.
- Reverse proxy (remote-IP caveat): the app reads only
  `conn.remote_ip`, so behind a single proxy the per-IP rate-limit
  buckets are instance-wide shared budgets. Configure trusted-proxy
  remote-IP rewriting in front of the app, or rely on the per-account
  caps — see `docs/installGuide.md` §3 ("Reverse proxy and per-IP rate
  limiting") before the first real deploy.

## What is dark (installed but out of the product)

The provenance/verification data layer (verifications context, quote
schema affordances, `QuotesCsv` dataset counts) remains installed and
out of the participation product. Do not wire new UI onto it; the
condition for returning it to relevance is an owner decision to
re-activate source verification, which is explicitly not Pnyx's
positioning (not a source-verification platform).