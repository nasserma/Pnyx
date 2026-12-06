defmodule PnyxWeb.OpinionLiveTest do
  use PnyxWeb.ConnCase

  import Phoenix.LiveViewTest
  import Mock
  import Pnyx.AuthorsFixtures
  import Pnyx.OpinionsFixtures
  import Pnyx.StatementsFixtures
  import Pnyx.VotesFixtures
  import Pnyx.AccountsFixtures
  import Pnyx.HallsFixtures

  alias Pnyx.HallsStatements
  alias Pnyx.Opinions
  alias Pnyx.OpinionsStatements
  alias Pnyx.OpinionStatementVerifications
  alias Pnyx.Votes
  alias Pnyx.VoteVerifications
  alias Pnyx.Verifications

  describe "Index" do
    test "replies are disabled: no reply form, and the context refuses a reply", %{conn: conn} do
      user = user_fixture()
      conn = log_in_user(conn, user)
      author1 = author_fixture(%{name: "Someone1"})
      statement = statement_fixture(%{author_id: author1.id})

      opinion =
        opinion_fixture(%{
          author_id: author1.id,
          content: "Opinion1",
          statement_id: statement.id,
          twin: false
        })

      {:ok, index_live, html} = live(conn, ~p"/c/#{opinion.id}")

      # The reply affordance is removed for members (Stage 1: no debates).
      refute html =~ "replying to"
      refute has_element?(index_live, "#opinion-form")

      # ...and a reply is refused at the context regardless of surface.
      assert {:error, :replies_disabled} =
               Opinions.create_comment(%{
                 content: "Opinion2",
                 author_id: user.author_id,
                 user_id: user.id,
                 ancestry: "#{opinion.id}",
                 twin: false
               })

      assert Opinions.list_opinions() |> Enum.map(& &1.content) == ["Opinion1"]
    end
  end

  describe "Show" do
    test "shows other opinions by the author and related authors", %{conn: conn} do
      conn = log_in_as_user(conn)

      author =
        author_fixture(%{
          name: "Featured Author",
          username: "featured_author",
          profile_image_url: "https://example.com/featured-author.jpg"
        })

      hall = hall_fixture(%{name: "opinion-page-recommendations"})
      current_statement = statement_fixture(title: "Current statement")

      assert {:ok, _statement} =
               HallsStatements.sync!(current_statement.id, %{
                 main_tag: hall.name,
                 other_tags: []
               })

      current_opinion =
        add_sourced_opinion(author, current_statement, "Current featured opinion", ~D[2025-01-01])

      vote_fixture(%{
        author_id: author.id,
        statement_id: current_statement.id,
        opinion_id: current_opinion.id,
        answer: :for
      })

      other_items =
        Enum.map(1..4, fn number ->
          statement = statement_fixture(title: "Other statement #{number}")

          opinion =
            add_sourced_opinion(
              author,
              statement,
              "Other opinion #{number}",
              Date.new!(2020 + number, 1, 1)
            )

          vote =
            vote_fixture(%{
              author_id: author.id,
              statement_id: statement.id,
              opinion_id: opinion.id,
              answer: if(number == 4, do: :against, else: :abstain)
            })

          %{opinion: opinion, statement: statement, vote: vote}
        end)

      newest_same_statement =
        add_sourced_opinion(
          author,
          List.last(other_items).statement,
          "Newest quote for other statement 4",
          ~D[2026-01-01]
        )

      suggested_authors =
        Enum.map(1..10, fn number ->
          number_label = number |> Integer.to_string() |> String.pad_leading(2, "0")

          suggested_author =
            author_fixture(%{
              name: "Suggested #{number_label}",
              twitter_username: "suggested_#{number_label}",
              profile_image_url: "https://example.com/suggested-#{number_label}.jpg"
            })

          add_sourced_opinion(
            suggested_author,
            current_statement,
            "Suggested opinion #{number_label}",
            ~D[2024-01-01]
          )

          suggested_author
        end)

      {:ok, view, html} = live(conn, ~p"/c/#{current_opinion.id}")
      other_opinions_html = view |> element("#other-opinions") |> render()

      assert html =~ "Other positions from Featured Author"
      assert length(Regex.scan(~r/data-testid="other-opinion"/, other_opinions_html)) == 3
      assert has_element?(view, "#other-opinions a[href='/@featured_author']", "See all")

      assert has_element?(
               view,
               "#other-opinions img[src='https://example.com/featured-author.jpg']"
             )

      assert html =~ "Other statement 4"
      assert html =~ "votes Against"
      assert other_opinions_html =~ newest_same_statement.content
      refute other_opinions_html =~ List.last(other_items).opinion.content
      assert length(Regex.scan(~r/Other statement 4/, other_opinions_html)) == 1

      expected_contents = [
        newest_same_statement.content,
        Enum.at(other_items, 2).opinion.content,
        Enum.at(other_items, 1).opinion.content
      ]

      positions =
        Enum.map(expected_contents, fn content ->
          {position, _length} = :binary.match(other_opinions_html, content)
          position
        end)

      assert positions == Enum.sort(positions)

      latest_item = %{opinion: newest_same_statement, vote: List.last(other_items).vote}
      opinion_scope = "#other-opinions [data-testid='vote-card-#{latest_item.vote.id}']"

      assert has_element?(
               view,
               "#{opinion_scope} a[href='#{latest_item.opinion.source_url}'][target='_blank']",
               "source"
             )

      assert has_element?(
               view,
               "#{opinion_scope} img[src='/images/heart.svg'][phx-click='like']"
             )

      assert has_element?(
               view,
               "#{opinion_scope} [data-testid='added-at-inline-#{latest_item.vote.id}']"
             )

      assert has_element?(
               view,
               "#{opinion_scope} a[href='/c/#{latest_item.opinion.id}']"
             )

      refute other_opinions_html =~ List.first(other_items).opinion.content

      assert html =~ "Other authors to follow"
      assert length(Regex.scan(~r/data-testid="other-author"/, html)) == 9

      Enum.each(Enum.take(suggested_authors, 9), fn suggested_author ->
        assert has_element?(
                 view,
                 "#other-authors a[href='/x/#{suggested_author.twitter_username}']",
                 suggested_author.name
               )
      end)

      refute has_element?(
               view,
               "#other-authors a[href='/x/#{List.last(suggested_authors).twitter_username}']"
             )
    end

    test "renders the source passage for a source_text-only quote", %{conn: conn} do
      conn = log_in_as_user(conn)
      author = author_fixture(%{name: "Book Author"})

      opinion =
        opinion_fixture(%{
          author_id: author.id,
          content: "A quote from a book.",
          source_url: nil,
          source_text: "Sapiens, Y. N. Harari, Harper, 2015, p. 241: the passage.",
          twin: false
        })

      {:ok, _view, html} = live(conn, ~p"/c/#{opinion.id}")

      assert html =~ "Sapiens, Y. N. Harari, Harper, 2015, p. 241"
      # No "source" link is rendered when there is no URL (the passage is shown instead).
      refute html =~ ">source</a>"
    end

    test "links the source passage to the URL when both are present", %{conn: conn} do
      conn = log_in_as_user(conn)
      author = author_fixture(%{name: "Book Author"})

      opinion =
        opinion_fixture(%{
          author_id: author.id,
          content: "A quote from a book.",
          source_url: "https://example.com/book",
          source_text: "Sapiens, Y. N. Harari, Harper, 2015, p. 241: the passage.",
          twin: false
        })

      {:ok, _view, html} = live(conn, ~p"/c/#{opinion.id}")

      # The passage itself links to the source URL...
      assert html =~ ~r|<a[^>]*href="https://example.com/book"[^>]*>\s*Sapiens|
      # ...and there is no separate "source" link.
      refute html =~ ">source</a>"
    end

    test "edit opinion from opinion show page", %{conn: conn} do
      # Create a user and author
      user = user_fixture()
      author = author_fixture(%{user_id: user.id, name: "Test Author"})
      conn = log_in_user(conn, user)

      # Create an opinion by this author
      opinion =
        opinion_fixture(%{
          author_id: author.id,
          user_id: user.id,
          content: "Original content",
          twin: false,
          source_url: "https://example.com/source"
        })

      # Visit the opinion show page
      {:ok, show_live, html} = live(conn, ~p"/c/#{opinion.id}")

      # Check that the opinion content is displayed
      assert html =~ "Original content"
      assert html =~ "Test Author"

      # Trigger the edit event directly (since menu is JS-controlled)
      _html = render_click(show_live, "edit", %{"opinion_id" => "#{opinion.id}"})

      # Check that the edit form is now displayed
      assert has_element?(show_live, "form[phx-target]")
      assert has_element?(show_live, "textarea[name='opinion[content]']")

      # Update the opinion content using the edit component form
      show_live
      |> form("form[phx-target]", %{
        opinion: %{
          content: "Updated content",
          date: "2023-01-01",
          date_precision: "year",
          source_url: "https://example.com/updated-source"
        }
      })
      |> render_submit()

      # Check that we get a success message
      assert render(show_live) =~ "Position updated successfully"

      # Verify the opinion was actually updated in the database
      updated_opinion = Opinions.get_opinion!(opinion.id)
      assert updated_opinion.content == "Updated content"
      assert updated_opinion.date == ~D[2023-01-01]
      assert updated_opinion.date_precision == :year
      assert updated_opinion.source_url == "https://example.com/updated-source"

      # Check that the edit form is hidden again
      refute has_element?(show_live, "form[phx-target]")
      assert render(show_live) =~ "Updated content"
    end

    test "edit opinion author from opinion show page", %{conn: conn} do
      # Create a user and two authors
      user = user_fixture()
      original_author = author_fixture(%{user_id: user.id, name: "Original Author"})
      new_author = author_fixture(%{user_id: user.id, name: "New Author"})
      conn = log_in_user(conn, user)

      # Create a statement and opinion by the original author
      statement = statement_fixture()

      opinion =
        opinion_fixture(%{
          author_id: original_author.id,
          user_id: user.id,
          content: "Original content",
          twin: false,
          source_url: "https://example.com/source"
        })

      # Create a vote for the original author on this statement with this opinion
      vote =
        vote_fixture(%{
          author_id: original_author.id,
          statement_id: statement.id,
          opinion_id: opinion.id
        })

      # Visit the opinion show page
      {:ok, show_live, html} = live(conn, ~p"/c/#{opinion.id}")

      # Check that the original author is displayed
      assert html =~ "Original Author"

      # Trigger the edit event directly (since menu is JS-controlled)
      _html = render_click(show_live, "edit", %{"opinion_id" => "#{opinion.id}"})

      # Check that the edit form is now displayed
      assert has_element?(show_live, "form[phx-target]")
      assert has_element?(show_live, "input[name='author_search']")

      # Open the author dropdown by clicking on the search input
      show_live
      |> element("input[name='author_search']")
      |> render_click()

      # Search for the new author to filter the list
      show_live
      |> element("input[name='author_search']")
      |> render_change(%{author_search: "New Author"})

      # Click on the new author from the dropdown
      show_live
      |> element("#author_option_#{new_author.id}")
      |> render_click()

      # Update the opinion content using the edit component form
      show_live
      |> form("form[phx-target]", %{
        opinion: %{
          content: "Updated content",
          date: "2023-01-01",
          date_precision: "year",
          source_url: "https://example.com/updated-source"
        }
      })
      |> render_submit()

      # Check that we get a success message
      assert render(show_live) =~ "Position updated successfully"

      # Verify the opinion was actually updated in the database
      updated_opinion = Opinions.get_opinion!(opinion.id, preload: [:author])
      assert updated_opinion.content == "Updated content"
      assert updated_opinion.date == ~D[2023-01-01]
      assert updated_opinion.date_precision == :year
      assert updated_opinion.source_url == "https://example.com/updated-source"
      assert updated_opinion.author_id == new_author.id
      assert updated_opinion.author.name == "New Author"

      # Verify that the vote's author_id was also updated to the new author
      updated_vote = Votes.get_vote!(vote.id)

      assert updated_vote.author_id == new_author.id,
             "Vote's author_id should be updated to match the new opinion author"

      # Check that the edit form is hidden again
      refute has_element?(show_live, "form[phx-target]")
      assert render(show_live) =~ "Updated content"
      assert render(show_live) =~ "New Author"
    end

    test "cancel edit opinion from opinion show page", %{conn: conn} do
      # Create a user and author
      user = user_fixture()
      author = author_fixture(%{user_id: user.id, name: "Test Author"})
      conn = log_in_user(conn, user)

      # Create an opinion by this author
      opinion =
        opinion_fixture(%{
          author_id: author.id,
          user_id: user.id,
          content: "Original content",
          twin: false
        })

      # Visit the opinion show page
      {:ok, show_live, _html} = live(conn, ~p"/c/#{opinion.id}")

      # Trigger the edit event directly (since menu is JS-controlled)
      render_click(show_live, "edit", %{"opinion_id" => "#{opinion.id}"})

      # Check that the edit form is displayed
      assert has_element?(show_live, "form[phx-target]")

      # Click cancel button on the edit component
      show_live
      |> element("button[phx-click='cancel'][phx-target]")
      |> render_click()

      # Check that the edit form is hidden again
      refute has_element?(show_live, "form[phx-target]")
      assert render(show_live) =~ "Original content"

      # Verify the opinion was not changed in the database
      unchanged_opinion = Opinions.get_opinion!(opinion.id)
      assert unchanged_opinion.content == "Original content"
    end

    test "edit child opinion from opinion show page", %{conn: conn} do
      # Create a user and author
      user = user_fixture()
      author = author_fixture(%{user_id: user.id, name: "Test Author"})
      conn = log_in_user(conn, user)

      # Create a parent opinion
      parent_opinion =
        opinion_fixture(%{
          author_id: author.id,
          user_id: user.id,
          content: "Parent opinion",
          twin: false
        })

      # Create a child opinion (comment)
      child_opinion =
        opinion_fixture(%{
          author_id: author.id,
          user_id: user.id,
          content: "Child comment",
          ancestry: "#{parent_opinion.id}",
          twin: false
        })

      # Visit the parent opinion show page
      {:ok, show_live, html} = live(conn, ~p"/c/#{parent_opinion.id}")

      # Check that both opinions are displayed
      assert html =~ "Parent opinion"
      assert html =~ "Child comment"

      # Trigger the edit event for the child opinion directly
      render_click(show_live, "edit", %{"opinion_id" => "#{child_opinion.id}"})

      # Update the child opinion content using the edit component form
      show_live
      |> form("form[phx-target]", %{
        opinion: %{content: "Updated child comment"}
      })
      |> render_submit()

      # Check that we get a success message
      assert render(show_live) =~ "Position updated successfully"

      # Verify the child opinion was updated
      updated_child = Opinions.get_opinion!(child_opinion.id)
      assert updated_child.content == "Updated child comment"

      # Verify the parent opinion was not changed
      unchanged_parent = Opinions.get_opinion!(parent_opinion.id)
      assert unchanged_parent.content == "Parent opinion"
    end
  end

  describe "remove-from-statement (A4: own-opinion only)" do
    test "member B cannot remove member A's sourced position; A's vote is untouched", %{
      conn: conn
    } do
      member_a = user_fixture()
      member_b = user_fixture()
      conn_b = log_in_user(conn, member_b)

      statement = statement_fixture()

      opinion =
        opinion_fixture(%{
          author_id: member_a.author_id,
          user_id: member_a.id,
          twin: false,
          source_url: "https://example.com/a-position"
        })

      {:ok, _} = Opinions.add_opinion_to_statement(opinion, statement.id)

      vote =
        vote_fixture(%{
          statement_id: statement.id,
          author_id: member_a.author_id,
          answer: :for,
          opinion_id: opinion.id
        })

      {:ok, show_live, _html} = live(conn_b, ~p"/c/#{opinion.id}")

      # The remove control is not even rendered for B.
      refute has_element?(show_live, "button[phx-click='remove-from-statement']")

      # The handler refuses even a direct event, and A's vote survives.
      render_click(show_live, "remove-from-statement", %{"statement_id" => "#{statement.id}"})

      assert render(show_live) =~ "permission to do this"
      assert Votes.get_vote!(vote.id) != nil
      assert Votes.get_vote!(vote.id).opinion_id == opinion.id

      %{statements: statements} = Opinions.get_opinion!(opinion.id, preload: [:statements])
      assert Enum.any?(statements, &(&1.id == statement.id))
    end

    test "the owner still removes their own position", %{conn: conn} do
      member_a = user_fixture()
      conn_a = log_in_user(conn, member_a)

      statement = statement_fixture()

      opinion =
        opinion_fixture(%{
          author_id: member_a.author_id,
          user_id: member_a.id,
          twin: false,
          source_url: "https://example.com/a-position"
        })

      {:ok, _} = Opinions.add_opinion_to_statement(opinion, statement.id)

      {:ok, show_live, _html} = live(conn_a, ~p"/c/#{opinion.id}")

      assert has_element?(show_live, "button[phx-click='remove-from-statement']")

      render_click(show_live, "remove-from-statement", %{"statement_id" => "#{statement.id}"})

      assert render(show_live) =~ "Position removed from question successfully."

      %{statements: statements} = Opinions.get_opinion!(opinion.id, preload: [:statements])
      assert statements == []
    end
  end

  defp add_sourced_opinion(author, statement, content, date) do
    opinion =
      opinion_fixture(%{
        author_id: author.id,
        content: content,
        source_url: "https://example.com/#{System.unique_integer([:positive])}",
        date: date,
        date_precision: :day
      })

    {:ok, opinion} = Opinions.update_opinion(opinion, %{twin: false})
    {:ok, _opinion} = Opinions.add_opinion_to_statement(opinion, statement.id)
    opinion
  end
end
