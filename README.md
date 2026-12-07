# Pnyx

Pnyx is a self-hosted, members-only web application that gives an
organization a clear and continuing record of its members' collective
views on the questions put to it. Members pose questions, vote on them
directly, state one position on a question they have voted on, and may
hand their voting weight to a colleague they trust on the questions they
leave to that colleague. The tallies are indicative. They are not
binding decisions. Everything that members write sits behind a sign-in.
An anonymous visitor can reach only the sign-in page and a few
information pages.

Pnyx makes liquid democracy work inside an organization. Liquid
democracy is a method of collective decision-making that combines two
things usually kept apart: direct voting, in which everyone votes on every
question, and representation, in which a few decide on behalf of the
rest. Every member may vote on every question. A member may also
delegate their vote to a colleague they trust, for the questions they do
not vote on themselves. The member remains in control: a delegation can
be changed at any time, and a direct vote always takes precedence over
it. The name comes from this idea: the weight of a vote can move between
members instead of remaining fixed in one place.

## Why an organization would use it

Most organizations consult their members rarely, and through few
channels: a survey, a meeting, or a vote at a general assembly. Between
those moments, the leadership learns little about which views its members
hold, and members have little reason to take part. Decisions then rest
on the most vocal people in a meeting, on the inertia of a committee, or
on no one in particular.

Liquid democracy offers a benefit to both sides. Members gain the reach
of representation without giving up their vote: a colleague who knows a
subject well can carry the weight of the members who trust that
judgement, and each member keeps a vote of their own on every question.
The organization gains a continuous and readable record of its members'
views. In Pnyx that record is built from questions, votes and positions
that every member can see and revisit.

Pnyx does not make decisions and does not replace the formal bodies of
an organization. It makes the members' views visible before a decision is
taken, so the decision can be taken on the evidence of what the members
think. Misaligned incentives can push a group toward an outcome that
none of its members wants; a visible record of views is one guard
against that.

## How it works

1. Open a question. Members open questions for the group and take
   positions on them. A position can link to a public source.
2. Vote, delegate or add your own position. Vote directly, or delegate
   to one colleague you trust. On a question you have not voted on
   yourself, your weight follows your delegate's vote. Casting your own
   vote (for, against or abstain) overrides the delegation there. Change
   your vote or your delegate until the voting period ends.
3. See the collective result. Pnyx reports how the members voted and
   what they wrote, so the group can read its shared preferences. It
   does not make decisions for anyone.

## How members take part

Members sign in through any standards-compliant OpenID Connect provider
that the instance has configured. There is no password sign-up. An
account is created when a person signs in for the first time, and the
member role is assigned when they confirm their email. By default the
confirmed address must be on a domain listed for the provider. With
`membership_approval_mode` switched on, every new account waits for an
operator's approval instead.

A member votes for, against or abstains on a question. After voting,
they may state one position on it: one position per member per question.
Positions stand on their own; there are no replies. A member may change
or clear their vote until the voting period ends.

Every question has a voting period of at least two weeks. The person who
poses it may choose a longer one. When the period ends the question is
frozen: nothing can be added to it or changed, and the text stays as it
is. Only an operator can move the end time.

The text of a question is locked once at least one vote or one position
exists on it. The author cannot edit or delete the question after that.

When a member submits a question, the database compares its text with
earlier questions by trigram similarity. If the best score reaches the
threshold, which is 0.45 by default, the question waits for an
operator's approval instead of opening for voting. The
`QUESTION_SIMILARITY_THRESHOLD` setting changes the threshold.

A member may delegate their voting weight to one other member. The
delegation is standing, lasts four months, and applies to the questions
the member did not vote on themselves; a direct vote always counts as
the member's own. Delegation is off by default, and an operator switches
it on with the `delegation_enabled` flag.

## Operators

Operators configure and curate the instance. They do not take part: an
operator cannot vote, delegate or state a position, and is not counted
in the participation figures.

Operators are declared at deployment with the `OPERATOR_OIDC_IDS`
setting, which `.env.example` documents and `Pnyx.Accounts` reads at
boot. Each entry names a configured sign-in provider, a comma, and that
person's identifier at the provider, and entries are separated by
semicolons. When a named person signs in and confirms their email, the
account holds the operator role. In production the setting may not be
empty, and every provider it names must be configured and enabled, or
the server refuses to start.

An operator can promote or remove other operators on the Operators page.
The people named when the instance first starts in production are kept
as the founding operators, and their role cannot be removed. The
`mix pnyx.set_operator` task remains for recovery.

## Licence and origin

Pnyx is derived from the open-source
[YouCongress](https://github.com/youcongress/youcongress) platform by
Hector Perez Arenas and contributors, used under the MIT licence, with
substantial modifications by Nasser Mohieddin Abukhdeir in 2026. The
[LICENSE](LICENSE) file carries the copyright notices for both.

## What it is built with

Pnyx is written in Elixir. The web interface is Phoenix LiveView, and
Ecto and Postgrex talk to the database. The database is Postgres with
the `pgvector` and `pg_trgm` extensions, which the migrations enable.
Bandit serves requests and Oban runs background jobs. The dependency
versions are in `mix.exs` and `mix.lock`.

## Running it on your own machine

### Database

The committed `config/dev.exs` connects to Postgres on `localhost` with
the role `postgres`, the password `postgres` and the database
`pnyx_dev`. The migrations create the `vector` and `pg_trgm`
extensions, so the role in `config/dev.exs` must be allowed to create
them. If your local server uses a different role, password or port,
change `config/dev.exs` to match.

### Toolchain

`.tool-versions` pins Elixir 1.19.4 and Erlang 28.3, and the
`Dockerfile` builds with the same versions. `mix.exs` requires Elixir
1.18 or later. `scripts/devserver.sh` and `scripts/battery.sh` put the
mise shims directory first on the `PATH`, so install the pinned
versions with mise, or put the matching `elixir` and `mix` on your
`PATH` some other way.

### Setup

Fetch the dependencies and set up the database with one command:

    mix setup

This creates and migrates `pnyx_dev`, runs the seed script in
`priv/repo/seeds.exs` (a local account and some sample content), and
installs and builds the assets. In development the runtime config
reads a `.env` file if there is one; `.env.example` lists every setting
with its meaning.

### Server

    mix phx.server

The server listens on port 4000 unless `PORT` is set. Open
http://localhost:4000 in a browser. `scripts/devserver.sh` runs the
same command with the mise shims on the `PATH`.

## Running the tests

    mix test

The `test` alias in `mix.exs` creates and migrates `pnyx_test` before
running, so a fresh clone needs only the database and toolchain above.
Leave `MIX_TEST_PARTITION` unset. The full check is three runs: the
default seed, then `--seed 0`, then `--seed 7777`. `scripts/battery.sh`
runs all three after a `mix compile --warnings-as-errors` gate and
writes the logs under `$PNYX_BATTERY_LOG_DIR`.

## Settings for your own instance

`.env.example` documents every setting and what it does. Most are read
by `config/runtime.exs`; `.env.example` names the few that are read
elsewhere. The settings that change how the instance behaves:

- `OIDC_PROVIDERS`: the sign-in providers, as a JSON list.
- `OPERATOR_OIDC_IDS`: the operators, described above.
- `QUESTION_SIMILARITY_THRESHOLD`: the similarity hold threshold.
- `FEATURE_FLAGS`: per-instance switches such as `delegation_enabled`
  and `membership_approval_mode`, both off by default.
- `PIN_EMBEDDINGS`: set to `openai` to send member text to OpenAI for
  search embeddings. By default a local stand-in is used and nothing
  leaves the instance.

The legal pages, the mailer, the database URL and the secret key base
are set the same way. In production the server refuses to start without
`PHX_HOST`, `SECRET_KEY_BASE` and `DATABASE_URL`.

## Where to read more

The operator guide at `docs/operatorGuide.md` covers deployment, roles,
approval queues and operations. The install guide at
`docs/installGuide.md` covers a fresh deploy on a server and says which
parts are still pending a first real run. The upgrade guide at
`docs/upgradeGuide.md` covers upgrades, the backup taken before an upgrade
and the restore after a failed upgrade. The feature flag list at
`docs/feature_flags.md` names each flag, its default and how to switch
one on for an instance. The membership guide at
`docs/membershipGuide.md` explains what members see and can do.
