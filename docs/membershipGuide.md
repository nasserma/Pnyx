*Pnyx is derived from the [YouCongress](https://github.com/youcongress/youcongress) upstream project, used under the MIT licence; the licence text is in [LICENSE](../LICENSE).*

# Membership usage guide (Pnyx)

How to participate. Plain flows only; if a control described here is not
on your screen, it is operator-gated or retired — nothing else.

The in-app copy of this guide is the Help page at `/help`; edit the two
together.

## Signing in and joining

Sign in with your organization's identity provider (e.g. ORCID). There
are no passwords. Your first sign-in creates your account, and joining
then takes three steps:

1. **Add your email.** The provider does not hand your email to the
   instance, so you are asked for it after signing in.
2. **Confirm it with a code.** The instance emails you a six-digit
   code; enter it on the same page. The code is valid for 24 hours —
   if no email arrives, use the "Send a new code" link on that page.
3. **Wait for admission.** Once your email is confirmed, the instance's
   admission gate runs. You either land directly in the deliberation
   space as a member, or your registration is placed on a waiting list
   and an operator decides whether to approve it — approval is a
   person's decision, and you may have to sign in again later to find
   out. Until approved, you cannot participate.

## Asking a question

New questions can be opened by any member (button top right). Give the
question a clear title; pick a category (hall) that fits, or
`uncategorized` when nothing fits — an operator reviews the
uncategorized queue and files questions into proper categories. Every
question has a permanent address, `/question/<number>`, where the
number is a random nine-digit number: it carries no meaning and cannot
be used to count or guess the instance's questions.

Note: some listing surfaces rank questions by recent position activity
(a question with no positions can sit low in the ranking regardless of
recency). With the small closed group, tell colleagues directly —
quiet questions stay quiet.

Every question has a voting period of at least two weeks. The person who
poses it may choose a longer one, and the question page shows the end
date. When the period ends the question is frozen: nothing on it can be
added, changed or removed — no vote, no position, no like — and the
question text stays as it is. Only an administrator can change the end
time; moving it into the future opens the question for writing again.

When you submit a question, its text is compared with earlier questions.
If it closely resembles one, the question is saved as waiting for an
operator's approval and is not open for voting yet; the page says
"Waiting for approval" and names the earlier question it matched. If an
operator declines it, the page says "Not approved" — change the text and
submit it again from that page, and it opens if the new text no longer
resembles an earlier question. The comparison is a text-similarity check
run by the instance's database; nothing is sent anywhere.

## Position-taking: votes and positions

- Vote For / Against / Abstain on a question. Your vote is counted in
  the question's tallies; your name appears on the question page next
  to your vote when you add a position to it — a bare vote shows in the
  tallies only. You can change or clear your vote until the voting
  period ends; after that it stays as it is.
- Take a position on a question after voting: one position per member
  per question, stating where you stand and why. Links to sources can
  be included in your position text like any ordinary link. Pnyx is not
  a fact-checking platform.
- Threads/replies are off: positions are single statements, not debates.

## Delegation

Delegation lets your voting weight on questions follow a member you
trust, while you keep full control. An operator can switch delegation off
for the whole instance; if the controls below are not on your screen,
delegation is off — nothing else.

Delegation is standing (all questions): from another member's profile the
"Delegate" button makes them your delegate; on that profile the button
then reads "Remove delegate".
Standing delegation runs for a fixed term (4 months) and the term re-sets
when you delegate again or press Renew on your Profile page, which lists
who you delegate to under "My delegates" (with the renewal term and a
Remove control) and who delegates to you under "Who delegates to you";
/delegations redirects there. There is no per-question delegation: to
override your delegate on a single question, just vote on it yourself.

Rules you can rely on:

- **Your own vote always wins.** On any question you vote on directly —
  For, Against, or Abstain — it counts as yours and your delegate's vote
  does not count for you there.
- **Weight is one level.** A delegate carries the weight of the members
  who delegated to them and did not vote on that question themselves; a
  second hop never reaches you (if your delegate has their own delegate,
  that vote does not pass on to you).
- **Delegating away drops the people who trusted you.** If others have
  delegated to you and you choose to delegate onward, their
  delegations to you are cancelled outright — they are not passed to your
  new delegate. You are warned first: "Delegating will cancel the N
  people who delegated to you."
- **Re-delegating replaces, it does not stack.** Setting a new delegation
  cancels the previous one automatically.

On results, question pages show both numbers: the headcount line ("N cast
directly") and a "Weighted result (N with delegation)" line, where a
delegate's vote carries a weight badge (shown as "via delegates (x<N>)"
and "x<N>"). A line reads "N of M members represented — below half" (or
"— at or above half"): that is an indication only, not a threshold that
blocks anything.

## Your profile

Profile page: display name, position/affiliation, country. Identity
provenance (e.g. ORCID) shows on your profile and contributions
depending on the provider you used. Account removal or changes to your
roles go through the operators.

On your own profile page, the section Email and account shows the address
the site uses for mail and lets you change it. Enter a new address, then
enter the six-digit code sent to that new address. The old address stays
in use until the code is confirmed. An address that another account
already uses is refused.

The same section holds your choices for email about questions. No email is
sent until you choose a frequency: daily, weekly or biweekly. Each email
lists the questions whose voting is still open, by activity, by closing
date, or both, as you choose. You can also choose to include the
questions whose voting ended since the previous email, each with its
outcome.

## Using Pnyx on your phone

Both ways show the same pages and the same sign-in. The bookmark suits most members
and is the only way on iPhone; Pnyx Participate suits Android members who prefer an app.

### Install from the browser

On Android, in Chrome:

1. Open the address of your organization's instance.
2. Open the browser menu.
3. Choose "Add to Home screen" or "Install app", then confirm.

On iPhone, in Safari:

1. Open the address of your organization's instance.
2. Tap the Share button.
3. Choose "Add to Home Screen", then confirm.

The site then opens full-screen from its own icon. Menu names differ slightly
between phone models, and nothing is installed from outside the browser.

### Pnyx Participate for Android

Pnyx Participate is an Android app that shows the same pages and has no
operator screens. Your operator gives you the app file when you want the app:
open the file and follow the prompts on your phone, which asks once for
permission to install from that source. On first open, type the address of
your organization's instance once, and the app remembers it. The overflow menu
has one action, Change instance, which forgets the address and the session.
The app is still being built.

A sign-out on your phone signs you out only there. Changing or losing your
phone loses nothing, because everything is stored by the instance.

## Getting help

Two independent things are configurable here — where the `/contact` form
delivers, and which address the instance displays:

- **Form delivery** is on only when the instance sets a contact inbox
  (`ORCID_MAIL`, or the legacy `CONTACT_EMAIL`). With one set, messages sent
  through `/contact` reach the operators. With none, the form refuses to
  deliver and the page says so — by design, not a bug.
- **A displayed contact address** comes from a separate setting
  (`LEGAL_CONTACT`): when set, the footer, the FAQ, and the blocked-account
  notices show it as a mailto fallback. It does not turn the form on, and a
  working form does not display an address.

If neither is configured, reach the person who runs the instance for your
organization out-of-band (account removal, role changes, and corrections to
content you cannot edit yourself go through the same channel).

## Reading outcome numbers

Counts and tallies on question pages are indicative, not binding —
they inform discussion and record the membership's sense, period.