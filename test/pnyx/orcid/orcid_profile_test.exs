defmodule Pnyx.Orcid.OrcidProfileTest do
  use ExUnit.Case, async: true

  alias Pnyx.Orcid.OrcidProfile

  describe "latest_organization_name/1" do
    test "prefers a current post over a finished one" do
      employments = [
        %{
          "start-date" => %{"year" => "2015"},
          "end-date" => %{"year" => "2019"},
          "organization" => %{"name" => "Old University"}
        },
        %{
          "start-date" => %{"year" => "2001"},
          "end-date" => nil,
          "organization" => %{"name" => "Current Institute"}
        }
      ]

      assert OrcidProfile.latest_organization_name(employments) == "Current Institute"
    end

    test "among finished posts the latest start year wins" do
      employments = [
        %{
          "start-date" => %{"year" => "1990"},
          "end-date" => %{"year" => "1995"},
          "organization" => %{"name" => "Earlier"}
        },
        %{
          "start-date" => %{"year" => "2010"},
          "end-date" => %{"year" => "2012"},
          "organization" => %{"name" => "Later"}
        }
      ]

      assert OrcidProfile.latest_organization_name(employments) == "Later"
    end

    test "ignores entries with no organisation name" do
      employments = [
        %{"role-title" => "Professor"},
        %{"organization" => %{"name" => "  "}},
        %{"start-date" => %{"year" => "2000"}, "organization" => %{"name" => "Named"}}
      ]

      assert OrcidProfile.latest_organization_name(employments) == "Named"
    end

    test "an empty or absent cache has no employer" do
      assert OrcidProfile.latest_organization_name([]) == nil
      assert OrcidProfile.latest_organization_name(nil) == nil
      assert OrcidProfile.latest_organization_name(%{}) == nil
    end
  end
end
