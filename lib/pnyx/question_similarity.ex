defmodule Pnyx.QuestionSimilarity do
  @moduledoc """
  The similarity check run on a new question (owner ruling 2026-12-05).

  A question is compared with earlier questions using the database's
  trigram similarity function (`pg_trgm`); no AI and no network call are
  involved. When the best score reaches the threshold, the question waits
  for an operator's approval instead of opening for voting.

  0.45 is the starting threshold. It is an application setting,
  `:question_similarity_threshold` under the `:pnyx` application, which
  the production configuration reads from `QUESTION_SIMILARITY_THRESHOLD`.
  An absent or malformed value keeps the default.
  """

  @default_threshold 0.45

  # A configured threshold below this is malformed, not a choice: every
  # question sharing any three letters would be held for approval.
  @minimum_threshold 0.2

  # The score comes from the database's `similarity()`, which returns a
  # single-precision `real`: a score that is exactly the threshold arrives
  # a hair below it (0.45 reads back as 0.44999998807907104), so an exact
  # boundary would not hold. The comparison allows that rounding.
  @threshold_tolerance 1.0e-6

  # Invisible formatting characters (zero-width space, the word joiner,
  # the byte-order mark, soft hyphens) and the control characters that are
  # not whitespace: none of them carries meaning in a question, and any of
  # them defeats a trigram comparison. The two joiners are KEPT: U+200C
  # (zero-width non-joiner) and U+200D (zero-width joiner) carry meaning in
  # Persian, Arabic-script and Devanagari text, and split every emoji ZWJ
  # sequence when removed. Whitespace runs collapse to one space, so a line
  # break or a doubled space cannot split a trigram either.
  @format_characters ~r/[\p{Cf}\p{Cc}]/u
  @joiners ["\u200C", "\u200D"]
  @whitespace ~r/\s+/u

  @doc "The starting threshold when nothing overrides it."
  @spec default_threshold() :: float()
  def default_threshold, do: @default_threshold

  @doc """
  The form of a question's text that is stored: invisible formatting
  characters removed, whitespace collapsed, characters in their composed
  form (NFKC).

  The two zero-width joiners (U+200C, U+200D) are kept, because they carry
  meaning in Persian, Arabic-script and Devanagari text and hold every
  emoji ZWJ sequence together. Text that is not valid UTF-8 is returned
  unchanged; the changeset reports it as a form error on the title.

  Case is kept, because this is the text a member reads; the comparison
  folds it.
  """
  @spec normalize_text(binary() | nil) :: binary() | nil
  def normalize_text(nil), do: nil

  def normalize_text(text) when is_binary(text) do
    if String.valid?(text) do
      text
      |> composed_form()
      |> then(&Regex.replace(@whitespace, &1, " "))
      |> then(&strip_format_characters/1)
      |> String.trim()
    else
      text
    end
  end

  def normalize_text(text), do: normalize_text(to_string(text))

  @doc """
  The form of a question's text that the comparison uses on both sides:
  `normalize_text/1` plus case folding.
  """
  @spec normalize(binary() | nil) :: binary() | nil
  def normalize(nil), do: nil

  def normalize(text) do
    text = normalize_text(text)
    if String.valid?(text), do: String.downcase(text), else: text
  end

  defp composed_form(text) do
    case :unicode.characters_to_nfkc_binary(text) do
      normalized when is_binary(normalized) -> normalized
      _ -> text
    end
  end

  # Removes every format and control character except the two joiners,
  # which are meaningful in the scripts that use them.
  defp strip_format_characters(text) do
    Regex.replace(@format_characters, text, fn character ->
      if character in @joiners, do: character, else: ""
    end)
  end

  @doc """
  True when `score` reaches the threshold, allowing for the single-precision
  rounding of the database's similarity function.

  A score that is exactly the threshold holds: `similarity()` returns a
  `real`, so 9/20 = 0.45 arrives as 0.44999998807907104.
  """
  @spec at_or_above_threshold?(number(), float()) :: boolean()
  def at_or_above_threshold?(score, threshold \\ nil)

  def at_or_above_threshold?(score, nil) when is_number(score),
    do: at_or_above_threshold?(score, threshold())

  def at_or_above_threshold?(score, threshold) when is_number(score) and is_number(threshold),
    do: score >= threshold - @threshold_tolerance

  @doc """
  The threshold in force: the configured setting when it is a fraction
  between 0.2 and 1, the default otherwise.

  A value below 0.2 is treated as malformed (owner ruling 2026-12-05): at
  that point any three letters in common would hold a question, so the
  setting is almost certainly a mistake and the default is used instead.
  """
  @spec threshold() :: float()
  def threshold do
    case Application.get_env(:pnyx, :question_similarity_threshold, @default_threshold) do
      value when is_float(value) and value >= @minimum_threshold and value <= 1.0 -> value
      _ -> @default_threshold
    end
  end

  @doc """
  Parses the `QUESTION_SIMILARITY_THRESHOLD` value for the production
  configuration. A missing, malformed, below-0.2 or above-1 value keeps
  the default.
  """
  @spec threshold_from_env(nil | binary()) :: float()
  def threshold_from_env(nil), do: @default_threshold

  def threshold_from_env(raw) when is_binary(raw) do
    case Float.parse(String.trim(raw)) do
      {value, ""} when value >= @minimum_threshold and value <= 1.0 -> value
      _ -> @default_threshold
    end
  end

  def threshold_from_env(_raw), do: @default_threshold
end
