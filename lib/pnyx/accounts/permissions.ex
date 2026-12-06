defmodule Pnyx.Accounts.Permissions do
  @moduledoc """
  The Accounts permissions.

  Role model (owner ruling 2026-10-04, review/roleRedesignPlan-2026-10-04.md):

  - `admin` — the operator. Instance configuration only (halls, member
    roster, uncategorized review queue, legal pages, Oban dashboard).
    NO content-participation power: cannot vote, cannot edit any vote,
    opinion, or statement, cannot manage authors. Structurally absent
    from tallies.
  - `user` — the member. OIDC-authenticated with complete signup:
    opens questions, votes, delegates, comments, adds position quotes,
    authors own content only.
  - `creator` — retired 2026-10-04 (existed to drive the removed AI
    pipeline). Any legacy row is fixup-mapped to `user`.
  - `waiting_list`, `spam`, `blocked` — unchanged.

  There is no moderator role (dropped 2026-11-15, owner decision 3): the
  half-implemented `moderator` permission clauses never had a moderation
  capability or a provisioning path behind them. A legacy row still
  carrying the `moderator` value holds no content powers — it fails
  closed into the catch-all clauses below, exactly like any unknown
  role.
  """
  alias Pnyx.Accounts
  alias Pnyx.Accounts.User
  alias Pnyx.Statements.Statement

  @doc """
  Checks if the user can open a question (create a statement).

  Any signed-up member opens questions. A plain `"user"` needs a
  complete signup (email present and confirmed). The `"waiting_list"`
  role is the approval gate and is denied, as are `"spam"` and
  `"blocked"`. The operator configures the instance and does not
  participate in content.
  """
  @spec can_create_statement?(User.t() | nil) :: boolean()
  def can_create_statement?(%User{role: "user"} = user), do: Accounts.sign_up_complete?(user)
  def can_create_statement?(_), do: false

  @doc """
  Checks if the user can mint a new hall (category).

  Categories are instance configuration, not user content: the operator
  curates them. A plain member picks from the configured categories or
  the `uncategorized` escape hatch, and the operator reviews that
  queue. Letting every member create a hall fragments the taxonomy and
  hides the demand signal the review queue is meant to surface.
  """
  @spec can_create_hall?(User.t() | nil) :: boolean()
  def can_create_hall?(%User{role: "admin"}), do: true
  def can_create_hall?(_), do: false

  @doc """
  Checks if the user may change the voting period of a
  question (owner ruling 2026-12-05).

  Only the `admin` role. The member who posed the question chooses a
  longer period when posing it; once it is posed, only an operator moves
  the end date, and never below the two-week minimum.
  """
  @spec can_change_voting_period?(User.t() | nil) :: boolean()
  def can_change_voting_period?(%User{role: "admin"}), do: true
  def can_change_voting_period?(_), do: false

  @doc """
  Checks if the user can edit the given statement.

  Own statement only. No role override: the operator does not edit
  member content, and no role is a content author for others.
  """
  @spec can_edit_statement?(Statement.t(), User.t()) :: boolean()
  def can_edit_statement?(%{user_id: id}, %User{id: id}) when id != nil, do: true
  def can_edit_statement?(_, _), do: false

  @doc """
  Checks if the user can add an opinion (position quote) to a statement.

  Members contribute their own positions: the same completeness gate
  that opens questions applies here. The operator and gated roles are
  denied.
  """
  def can_add_opinion_to_statement?(%User{role: "user"} = user),
    do: Accounts.sign_up_complete?(user)

  def can_add_opinion_to_statement?(_), do: false

  @doc """
  Checks if the user can edit the given opinion. Own opinion only —
  no role overrides anyone else's opinion.
  """
  def can_edit_opinion?(%{user_id: id}, %User{id: id}), do: true
  def can_edit_opinion?(_opinion, _user), do: false

  @doc """
  Checks if the user can edit the given vote. Own vote only — no role
  may cast, change, or delete another member's vote.
  """
  def can_edit_vote?(%{author_id: id}, %User{author_id: id}) when id != nil, do: true
  def can_edit_vote?(_vote, _user), do: false

  @doc """
  Checks if the user can mark opinions as human-verified.

  ALWAYS FALSE since the 2026-10-04 role redesign: interactive
  verification belonged to the upstream dark AI-verification pipeline
  (public-figure machinery, retired with the creator role). The
  verification DISPLAY stays — histories, aggregate badges, and
  author-self endorsements (`Endorsements`, the author's own voice) —
  but no role may set verification statuses through this gate. The
  function survives because the dark-layer context modules keep
  referencing it; keeping it false keeps those contexts inert without
  dead-code surgery in files that Stage 5 may retire wholesale.
  """
  def can_verify_opinion?(_user), do: false

  @doc """
  Checks if a user has a blocked role (spam or blocked).
  """
  @spec blocked?(User.t() | nil) :: boolean()
  def blocked?(%User{role: role}) when role in ["spam", "blocked"], do: true
  def blocked?(_), do: false
end
