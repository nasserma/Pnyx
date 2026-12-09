defmodule Pnyx.Tools.StringUtils do
  @moduledoc """
  String utilities.
  """

  def titleize(string) do
    string
    |> String.split("-")
    |> Enum.map_join(" ", fn word ->
      word
      |> String.capitalize()
      |> String.replace("Cern", "CERN")
      |> String.replace("For", "for")
      |> String.replace("Us", "US")
      |> String.replace("Eu", "EU")
      |> String.replace("Ai", "AI")
      |> String.replace("Uk", "UK")
    end)
  end

  def titleize_hall("us"), do: "US"
  def titleize_hall("ai"), do: "AI"
  def titleize_hall("eu"), do: "EU"
  def titleize_hall("agi"), do: "AGI"
  def titleize_hall("us-congress"), do: "the US Congress"
  def titleize_hall("congreso-es"), do: "the Spanish Congress"
  def titleize_hall("flf-epistack"), do: "FLF Epistack"
  def titleize_hall("covid-19-origins"), do: "COVID-19 Origins"
  def titleize_hall(hall_name), do: titleize(hall_name)

  @doc """
  Shows a stored category name to a reader: hyphens as spaces, the first
  letter capitalised and the rest unchanged, so `operations` reads as
  `Operations` and a stored `HR` stays `HR`. A nil or empty name is returned
  as it is.
  """
  @spec category_label(binary() | nil) :: binary() | nil
  def category_label(nil), do: nil
  def category_label(""), do: ""

  def category_label(name) when is_binary(name) do
    name
    |> String.replace("-", " ")
    |> capitalize_first()
  end

  defp capitalize_first(name) do
    case String.next_grapheme(name) do
      nil -> name
      {first, rest} -> String.upcase(first) <> rest
    end
  end
end
