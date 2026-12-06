defmodule PnyxWeb.MCPServer.AuthorAnonymizer do
  @moduledoc false

  # Single choke point for author attribution on the READ-ONLY MCP surface.
  #
  # Discriminator: an author is an ACCOUNT-HOLDING MEMBER when a `users` row
  # exists with `users.author_id == authors.id`. Members are represented by a
  # stable, non-identifying label ("Member N", keyed to the author id so the
  # same member keeps the same label across quotes and conversations) and their
  # profile text is withheld. Authors without a user account (public figures
  # quoted from sources, `has_user = false`) keep their attribution: verifiable
  # public quotes are the product.

  import Ecto.Query

  alias Pnyx.Accounts.User
  alias Pnyx.Authors.Author
  alias Pnyx.Repo

  @doc """
  Returns the set of author ids linked to a user account, i.e. the authors that
  must be anonymized. One query per serialization, not one per author.
  """
  def member_author_ids(author_ids) when is_list(author_ids) do
    author_ids
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> case do
      [] ->
        MapSet.new()

      ids ->
        User
        |> where([u], u.author_id in ^ids)
        |> select([u], u.author_id)
        |> Repo.all()
        |> MapSet.new()
    end
  end

  @doc "Stable, non-identifying label for an account-holding member."
  def label(author_id), do: "Member #{author_id}"

  @doc """
  Returns the attribution fields for an author:
  `:author` (display name) and `:author_biography`.

  Members get the label and no biography; public figures keep their name and
  biography.
  """
  def attribution(%Author{id: author_id} = author, member_author_ids) do
    if member?(author_id, member_author_ids) do
      %{author: label(author_id), author_biography: nil}
    else
      %{author: author.name, author_biography: author.bio}
    end
  end

  def attribution(_author, _member_author_ids), do: %{author: nil, author_biography: nil}

  @doc "True when the author id belongs to an account-holding member."
  def member?(author_id, member_author_ids) do
    is_integer(author_id) and MapSet.member?(member_author_ids, author_id)
  end
end
