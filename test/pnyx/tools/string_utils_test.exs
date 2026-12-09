defmodule Pnyx.Tools.StringUtilsTest do
  use ExUnit.Case, async: true

  alias Pnyx.Tools.StringUtils

  describe "category_label/1" do
    test "capitalises the first letter and leaves the rest of a stored name alone" do
      assert StringUtils.category_label("operations") == "Operations"
      assert StringUtils.category_label("operations and finance") == "Operations and finance"
    end

    test "keeps an already capitalised name as it is" do
      assert StringUtils.category_label("Governance") == "Governance"
    end

    test "keeps a name that is capitalised throughout as it is" do
      assert StringUtils.category_label("HR") == "HR"
      assert StringUtils.category_label("AI Safety") == "AI Safety"
    end

    test "returns a nil name as nil and an empty name as empty" do
      assert StringUtils.category_label(nil) == nil
      assert StringUtils.category_label("") == ""
    end

    test "shows stored hyphens as spaces" do
      assert StringUtils.category_label("local-gov") == "Local gov"
    end
  end
end
