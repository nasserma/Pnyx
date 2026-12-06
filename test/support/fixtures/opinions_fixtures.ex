defmodule Pnyx.OpinionsFixtures do
  @moduledoc """
  This module defines test helpers for creating
  entities via the `Pnyx.Opinions` context.
  """

  alias Pnyx.{AccountsFixtures, AuthorsFixtures}

  @doc """
  Generate an opinion.
  """
  def opinion_fixture(attrs \\ %{}) do
    author_id = attrs[:author_id] || AuthorsFixtures.author_fixture().id

    # Legacy default: the user fixture chain runs as before (user row points
    # at a NEW author; the opinion's author stays effectively userless). Pass
    # attrs[:member] to instead register the opinion's author as an
    # account-holding member (user linked to the existing author), which makes
    # the serialization anonymize in tools tests.
    user_id =
      attrs[:user_id] ||
        if attrs[:member] do
          existing_user = Pnyx.Accounts.get_user_by_author_id(author_id)

          cond do
            existing_user -> existing_user.id
            true ->
              author = Pnyx.Authors.get_author!(author_id)

              AccountsFixtures.user_fixture_for_author(author).id
          end
        else
          AccountsFixtures.user_fixture(%{author_id: author_id}).id
        end

    {:ok, %{opinion: opinion}} =
      attrs
      |> Enum.into(%{
        content: "some content",
        source_url: Faker.Internet.url(),
        twin: attrs[:twin] || true,
        user_id: user_id,
        author_id: author_id
      })
      |> Pnyx.Opinions.create_opinion()

    # Reload from database to match what list_opinions() returns (no preloaded associations)
    Pnyx.Opinions.get_opinion!(opinion.id)
  end
end