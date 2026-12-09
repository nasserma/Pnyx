defmodule Pnyx.Repo.Migrations.CreateCategoryRequests do
  use Ecto.Migration

  # A member who finds no category that fits types the name they would want
  # on the question form. The question is posed in Uncategorized as before,
  # and the requested name is recorded here so the operator worklist can
  # show the demand. Rows are never deleted when the question is later
  # filed into a real category or declined: the record of what was asked
  # for is the point of the table.
  def change do
    create table(:category_requests) do
      add :name, :string, null: false
      add :name_key, :string, null: false
      add :statement_id, references(:statements, on_delete: :delete_all), null: false

      timestamps()
    end

    # One row per question and grouping key.
    create unique_index(:category_requests, [:statement_id, :name_key])
    create index(:category_requests, [:name_key])
  end
end
