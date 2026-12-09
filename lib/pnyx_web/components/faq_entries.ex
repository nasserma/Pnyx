defmodule PnyxWeb.Components.FaqEntries do
  @moduledoc """
  The list of frequently asked questions with their answers, rendered on the
  public FAQ page and inside the Help page (owner ruling 2026-12-06: the FAQ
  lives in Help and is not a separate menu item).
  """

  use Phoenix.Component

  def faq_entries(assigns) do
    ~H"""
    <dl class="mt-10 space-y-8 divide-y divide-gray-900/10">
      <div id="what-is-pnyx" class="pt-8 lg:grid lg:grid-cols-12 lg:gap-8">
        <dt class="text-base font-semibold leading-7 text-gray-900 lg:col-span-5">
          What is Pnyx?
        </dt>
        <dd class="mt-4 lg:col-span-7 lg:mt-0">
          <p class="text-base leading-7 text-gray-600">
            Pnyx is the organization's space for internal deliberation. Members open questions,
            take positions, vote, and optionally delegate their vote to colleagues. It makes the
            group's preferences visible without turning them into binding decisions.
          </p>
          <p class="text-base leading-7 text-gray-600 pt-4">
            It is a fork of an open-source platform, adapted for organizational use
            (see the <.link href="/about" class="underline">About</.link> page for the
            derivation acknowledgement).
          </p>
        </dd>
      </div>

      <div id="what-can-i-do" class="pt-8 lg:grid lg:grid-cols-12 lg:gap-8">
        <dt class="text-base font-semibold leading-7 text-gray-900 lg:col-span-5">
          What can users do?
        </dt>
        <dd class="mt-4 lg:col-span-7 lg:mt-0">
          <p class="text-base leading-7 text-gray-600">
            As a member of the organization you can:
          </p>
          <ul class="list-disc pl-5 text-base leading-7 text-gray-600">
            <li>
              open questions for the group and take positions on them (your vote is counted in the question's tallies; your name shows on the question page next to your vote when you add a position to it).
            </li>
            <li>
              delegate your vote to a colleague you trust, so their position counts for you on questions you do not vote on directly.
            </li>
          </ul>
        </dd>
      </div>

      <div id="delegation" class="pt-8 lg:grid lg:grid-cols-12 lg:gap-8">
        <dt class="text-base font-semibold leading-7 text-gray-900 lg:col-span-5">
          What are Pnyx delegates?
        </dt>
        <dd class="mt-4 lg:col-span-7 lg:mt-0">
          <p class="text-base leading-7 text-gray-600">
            A delegate is a colleague whose position counts for you where you have not voted
            yourself. If you do not vote on a question, your weight in the tally follows your
            delegate's vote; if you cast any direct vote on a question — for, against, or
            abstain — your own vote counts and your delegation is set aside for that question.
            The delegation still holds on every other question.
          </p>
          <p class="text-base leading-7 text-gray-600 pt-4">
            There is one kind of delegation: <strong>standing</strong> — all questions, for a
            fixed term, renewable on your profile. There is no per-question delegation: to
            override your delegate on a single question, just vote on it yourself. Where your
            delegation is active, your delegate's vote carries its weight: the question pages
            show a weighted result alongside the straightforward count of members who voted,
            and a participation line ("N of M members represented").
          </p>
          <p class="text-base leading-7 text-gray-600 pt-4">
            Delegation is switched on per instance by the operators. If the delegate controls
            described here are not on your screen, delegation is off on your instance —
            nothing else.
          </p>
        </dd>
      </div>

      <div id="sourced-quotes" class="pt-8 lg:grid lg:grid-cols-12 lg:gap-8">
        <dt class="text-base font-semibold leading-7 text-gray-900 lg:col-span-5">
          How do positions work?
        </dt>
        <dd class="mt-4 lg:col-span-7 lg:mt-0">
          <p class="text-base leading-7 text-gray-600">
            After voting on a question you can state one position saying where you
            stand and why — links included in your text render as ordinary links.
            There are no reply threads: one position per member, not a debate.
          </p>
        </dd>
      </div>

      <div id="voting-period" class="pt-8 lg:grid lg:grid-cols-12 lg:gap-8">
        <dt class="text-base font-semibold leading-7 text-gray-900 lg:col-span-5">
          How long can I vote or take a position?
        </dt>
        <dd class="mt-4 lg:col-span-7 lg:mt-0">
          <p class="text-base leading-7 text-gray-600">
            Every question has a voting period of at least two weeks, and the question page
            shows the end date. After the period ends the question is frozen: no vote, position
            or like can be added, changed or removed, and the question text stays as it is.
            Only an administrator can move the end time, which opens the question again.
          </p>
        </dd>
      </div>

      <div id="verify-quotes" class="pt-8 lg:grid lg:grid-cols-12 lg:gap-8">
        <dt class="text-base font-semibold leading-7 text-gray-900 lg:col-span-5">
          What is the verification badge on some positions?
        </dt>
        <dd class="mt-4 lg:col-span-7 lg:mt-0">
          <p class="text-base leading-7 text-gray-600">
            Positions written by members on this instance are the members' own words; your account is the proof of who wrote them.
            The badge on a sourced position is inherited from the upstream public platform, where external quotes
            were checked before display: it renders the stored verification state (labels such as AI Verified or Unverified),
            but nothing on this instance can set or change it — verification writing is disabled for every role.
          </p>
        </dd>
      </div>

      <div id="my-profile" class="pt-8 lg:grid lg:grid-cols-12 lg:gap-8">
        <dt class="text-base font-semibold leading-7 text-gray-900 lg:col-span-5">
          How can I change/delete content attributed to me?
        </dt>
        <dd class="mt-4 lg:col-span-7 lg:mt-0">
          <p class="text-base leading-7 text-gray-600">
            If you find any quotes or content incorrectly attributed to you, or you want to change/delete content, please
            <%= if Pnyx.Legal.contact_configured?() do %>
              contact
              <a href={"mailto:" <> Pnyx.Legal.contact()} class="underline">
                {Pnyx.Legal.contact()}
              </a>
            <% else %>
              contact the instance administrator
            <% end %>
            and we'll address it promptly.
          </p>
        </dd>
      </div>

      <div id="who-is-behind" class="pt-8 lg:grid lg:grid-cols-12 lg:gap-8">
        <dt class="text-base font-semibold leading-7 text-gray-900 lg:col-span-5">
          Who is behind Pnyx?
        </dt>
        <dd class="mt-4 lg:col-span-7 lg:mt-0">
          <p class="text-base leading-7 text-gray-600">
            This instance is operated by the organization for its members. The software is a fork
            of an open-source platform adapted for organizational deliberation under its MIT
            licence (derivation acknowledged on the <.link href="/about" class="underline">About</.link>
            page).
          </p>
        </dd>
      </div>

      <div id="contribute" class="pt-8 lg:grid lg:grid-cols-12 lg:gap-8">
        <dt class="text-base font-semibold leading-7 text-gray-900 lg:col-span-5">
          How can I contribute?
        </dt>
        <dd class="mt-4 lg:col-span-7 lg:mt-0">
          <p class="text-base leading-7 text-gray-600">
            Open questions, take positions, and vote. That is what makes the tool useful to the
            group. If something seems broken or missing, contact an administrator.
          </p>
        </dd>
      </div>

      <div id="phone" class="pt-8 lg:grid lg:grid-cols-12 lg:gap-8">
        <dt class="text-base font-semibold leading-7 text-gray-900 lg:col-span-5">
          How do I use Pnyx on my phone?
        </dt>
        <dd class="mt-4 lg:col-span-7 lg:mt-0">
          <p class="text-base leading-7 text-gray-600">
            Install it from the browser on your phone. On Android, open the instance address in
            Chrome, open the browser menu and choose "Add to Home screen" or "Install app". On
            iPhone, open the address in Safari, tap the Share button and choose "Add to Home
            Screen". It then opens full-screen from its own icon, and nothing is installed from
            outside the browser.
          </p>
          <p class="text-base leading-7 text-gray-600 pt-4">
            Or use Pnyx Participate, an Android app for members who prefer an app. The operator
            of your instance gives you the app file: open it and follow the prompts on your
            phone, then type the address of your organization's instance once on first open, and
            the app remembers it. The app is still being built.
          </p>
          <p class="text-base leading-7 text-gray-600 pt-4">
            The member guide, in Help once you are signed in, gives both sets of steps in full.
          </p>
        </dd>
      </div>
    </dl>
    """
  end
end
