defmodule Pnyx.Embeddings.Fake do
  @moduledoc false

  @behaviour Pnyx.Embeddings

  @impl Pnyx.Embeddings
  def embed(_text), do: {:error, :embedding_disabled}
end
