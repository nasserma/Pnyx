defmodule Pnyx.Repo.Migrations.AddStatementIdToDelegations do
  use Ecto.Migration

  @moduledoc """
  Lane D D1 (2026-10-03): per-question delegation.

  Adds `delegations.statement_id`, NULL for standing/global rows (every
  existing row) and set to the question id for a question-scoped row. The
  old two-column unique index is replaced by a NULLS NOT DISTINCT unique
  index on `(delegate_id, deleguee_id, statement_id)` so a member can hold
  BOTH a standing row (statement_id NULL) and a question-scoped row to the
  same delegate — Postgres would otherwise treat the two NULL `statement_id`
  values as distinct and allow duplicate standing rows.

  Postgres 18 (>= 15 required for NULLS NOT DISTINCT). The index keeps the
  existing name `delegations_delegate_id_deleguee_id_index` so the schema
  changeset's `unique_constraint` names stay identical to the real index
  (the B3 constraint-name-mismatch class fixed in Stage 3.5 S1).

  `on_delete: :delete_all` on the statement reference mirrors the
  author references on this table: deleting a statement deletes its
  question-scoped delegation rows (a scoped delegation is meaningless once
  its question is gone). Standing rows are untouched by a statement delete.
  """

  def up do
    alter table(:delegations) do
      add :statement_id, references(:statements, on_delete: :delete_all), null: true
    end

    drop index(:delegations, [:delegate_id, :deleguee_id])

    create unique_index(:delegations, [:delegate_id, :deleguee_id, :statement_id],
             name: :delegations_delegate_id_deleguee_id_index,
             nulls_distinct: false
           )
  end

  def down do
    drop index(:delegations, [:delegate_id, :deleguee_id, :statement_id],
           name: :delegations_delegate_id_deleguee_id_index
         )

    create unique_index(:delegations, [:delegate_id, :deleguee_id])

    alter table(:delegations) do
      remove :statement_id
    end
  end
end
