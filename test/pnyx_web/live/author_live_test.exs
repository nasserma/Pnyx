defmodule PnyxWeb.AuthorLiveTest do
  use PnyxWeb.ConnCase

  import Phoenix.LiveViewTest
  import Pnyx.AuthorsFixtures
  import Pnyx.CountriesFixtures
  import Pnyx.AccountsFixtures
  import Pnyx.VotesFixtures
  import Pnyx.StatementsFixtures
  import Pnyx.OpinionsFixtures
  import Pnyx.HallsFixtures
  import Pnyx.DelegationsFixtures

  alias Pnyx.Opinions
  alias Pnyx.HallsStatements
  alias Pnyx.Accounts
  alias Pnyx.Accounts.User
  alias Pnyx.Authors
  alias Pnyx.Repo
  alias Pnyx.Statements

  defp create_author(_) do
    author = author_fixture(%{twitter_username: "whatever"})
    %{author: author}
  end

  describe "Show" do
    setup [:create_author]

    test "displays author", %{conn: conn, author: author} do
      conn = log_in_as_user(conn)
      {:ok, show_live, html} = live(conn, ~p"/x/#{author.twitter_username}")

      assert html =~ author.name
      assert html =~ author.bio

      assert has_element?(
               show_live,
               "a[aria-label='Open X profile for #{author.twitter_username}']"
             )

      assert has_element?(show_live, "a[href='https://x.com/#{author.twitter_username}']")
      assert has_element?(show_live, "img[src='/images/x.svg'][alt='X']")
      assert has_element?(show_live, "a[aria-label='Open Wikipedia page']")
      assert has_element?(show_live, "a[href='#{author.wikipedia_url}']")
      assert has_element?(show_live, "img[src='/images/wikipedia.svg'][alt='Wikipedia']")
      refute html =~ "X: @#{author.twitter_username}"
      refute has_element?(show_live, "a", "Wikipedia")
    end

    test "shows the member's ORCID iD as identity provenance when present", %{conn: conn} do
      conn = log_in_as_user(conn)
      unique = System.unique_integer([:positive])
      orcid_id = "0000-0002-1825-0097"

      {:ok, %{author: author}} =
        Accounts.orcid_register_user(
          %{"orcid_id" => orcid_id},
          %{
            name: "ORCID Member #{unique}",
            twitter_username: "orcid_member_#{unique}",
            bio: "ORCID member bio",
            twin_origin: false
          }
        )

      {:ok, show_live, html} = live(conn, ~p"/x/#{author.twitter_username}")

      assert has_element?(
               show_live,
               "[data-testid='author-orcid'] a[href='https://orcid.org/#{orcid_id}']"
             )

      assert html =~ "ORCID:"
      assert html =~ orcid_id
    end

    test "shows no ORCID line when the member has no ORCID iD", %{conn: conn, author: author} do
      conn = log_in_as_user(conn)
      {:ok, show_live, _html} = live(conn, ~p"/x/#{author.twitter_username}")

      refute has_element?(show_live, "[data-testid='author-orcid']")
      refute has_element?(show_live, "a[href^='https://orcid.org/']")
    end

    test "displays an author at their Pnyx username and prefers it for links", %{
      conn: conn
    } do
      conn = log_in_as_user(conn)

      author = author_fixture(%{username: "jane_congress", twitter_username: "janex"})

      {:ok, _show_live, html} = live(conn, ~p"/@jane_congress")

      assert html =~ author.name
      assert PnyxWeb.SEO.author_path(author) == "/@jane_congress"
    end

    test "suggests up to nine other authors with sourced quotes in the same halls", %{
      conn: conn,
      author: author
    } do
      conn = log_in_as_user(conn)

      hall = hall_fixture(%{name: "author-recommendations"})
      other_hall = hall_fixture(%{name: "unrelated-author-recommendations"})
      statement = statement_fixture(title: "Shared recommendation statement")
      other_statement = statement_fixture(title: "Unrelated recommendation statement")

      assert {:ok, _statement} =
               HallsStatements.sync!(statement.id, %{main_tag: hall.name, other_tags: []})

      assert {:ok, _statement} =
               HallsStatements.sync!(other_statement.id, %{
                 main_tag: other_hall.name,
                 other_tags: []
               })

      author_opinion = add_sourced_opinion(author, statement, "Original author quote")

      vote_fixture(%{
        statement_id: statement.id,
        author_id: author.id,
        opinion_id: author_opinion.id
      })

      related_authors =
        Enum.map(1..10, fn number ->
          number_label = number |> Integer.to_string() |> String.pad_leading(2, "0")

          related_author =
            author_fixture(%{
              name: "Related Author #{number_label}",
              twitter_username: "related_author_#{number_label}",
              bio: "Related bio #{number}",
              profile_image_url: "https://example.com/related-#{number}.jpg"
            })

          add_sourced_opinion(related_author, statement, "Related quote #{number}")
          related_author
        end)

      unrelated_author =
        author_fixture(%{
          name: "Unrelated Author",
          twitter_username: "unrelated_author"
        })

      add_sourced_opinion(unrelated_author, other_statement, "Unrelated quote")

      {:ok, show_live, html} = live(conn, ~p"/x/#{author.twitter_username}")

      assert html =~ "Other members"
      assert length(Regex.scan(~r/data-testid="other-author"/, html)) == 9

      Enum.each(Enum.take(related_authors, 9), fn related_author ->
        assert has_element?(
                 show_live,
                 "#other-authors a[href='/x/#{related_author.twitter_username}']",
                 related_author.name
               )

        assert has_element?(
                 show_live,
                 "#other-authors img[src='#{related_author.profile_image_url}']"
               )

        assert html =~ related_author.bio
      end)

      refute has_element?(
               show_live,
               "#other-authors a[href='/x/#{List.last(related_authors).twitter_username}']"
             )

      refute has_element?(
               show_live,
               "#other-authors a[href='/x/#{unrelated_author.twitter_username}']"
             )

      refute has_element?(show_live, "#other-authors a[href='/x/#{author.twitter_username}']")
    end

    test "lets visitors switch between an author's sourced quotes for a statement", %{conn: conn} do
      conn = log_in_as_user(conn)
      twitter_username = "multi_quote_author_#{System.unique_integer([:positive])}"
      author = author_fixture(%{twitter_username: twitter_username})
      statement = statement_fixture(title: "Author multi quote statement")

      older_opinion =
        opinion_fixture(%{
          author_id: author.id,
          content: "Older author page quote",
          source_url: "https://example.com/author-older",
          date: ~D[2023-01-01],
          date_precision: :year
        })

      newer_opinion =
        opinion_fixture(%{
          author_id: author.id,
          content: "Newer author page quote",
          source_url: "https://example.com/author-newer",
          date: ~D[2024-01-01],
          date_precision: :year
        })

      {:ok, _} = Opinions.add_opinion_to_statement(older_opinion, statement.id)
      {:ok, _} = Opinions.add_opinion_to_statement(newer_opinion, statement.id)

      vote =
        vote_fixture(%{
          statement_id: statement.id,
          author_id: author.id,
          opinion_id: newer_opinion.id,
          answer: :for
        })

      {:ok, view, html} = live(conn, ~p"/x/#{twitter_username}")

      assert html =~ statement.title
      assert html =~ "Newer author page quote"
      refute html =~ "Older author page quote"
      assert has_element?(view, "[data-testid='quote-position-#{vote.id}']", "1 of 2")

      view
      |> element("[data-testid='vote-card-#{vote.id}'] button[aria-label='Next quote']")
      |> render_click()

      html = render(view)
      assert html =~ "Older author page quote"
      assert has_element?(view, "[data-testid='quote-position-#{vote.id}']", "2 of 2")
    end

    test "orders cards by opinion date and opinion id", %{conn: conn} do
      conn = log_in_as_user(conn)
      unique = System.unique_integer([:positive])
      twitter_username = "recent_quote_author_#{unique}"
      author = author_fixture(%{twitter_username: twitter_username})

      older_statement = statement_fixture(title: "Older opinion statement #{unique}")
      lower_tie_statement = statement_fixture(title: "Lower tie opinion statement #{unique}")
      higher_tie_statement = statement_fixture(title: "Higher tie opinion statement #{unique}")

      lower_tie_opinion =
        opinion_fixture(%{
          author_id: author.id,
          content: "Lower tie author page quote",
          source_url: "https://example.com/author-lower-tie-#{unique}",
          date: ~D[2024-01-01],
          date_precision: :year
        })

      higher_tie_opinion =
        opinion_fixture(%{
          author_id: author.id,
          content: "Higher tie author page quote",
          source_url: "https://example.com/author-higher-tie-#{unique}",
          date: ~D[2024-01-01],
          date_precision: :year
        })

      older_opinion =
        opinion_fixture(%{
          author_id: author.id,
          content: "Older author page quote",
          source_url: "https://example.com/author-older-#{unique}",
          date: ~D[2023-01-01],
          date_precision: :year
        })

      {:ok, _} = Opinions.add_opinion_to_statement(older_opinion, older_statement.id)
      {:ok, _} = Opinions.add_opinion_to_statement(lower_tie_opinion, lower_tie_statement.id)
      {:ok, _} = Opinions.add_opinion_to_statement(higher_tie_opinion, higher_tie_statement.id)

      vote_fixture(%{
        statement_id: higher_tie_statement.id,
        author_id: author.id,
        opinion_id: higher_tie_opinion.id
      })

      vote_fixture(%{
        statement_id: lower_tie_statement.id,
        author_id: author.id,
        opinion_id: lower_tie_opinion.id
      })

      vote_fixture(%{
        statement_id: older_statement.id,
        author_id: author.id,
        opinion_id: older_opinion.id
      })

      {:ok, _view, html} = live(conn, ~p"/x/#{twitter_username}")

      indexes =
        [
          higher_tie_statement.title,
          lower_tie_statement.title,
          older_statement.title
        ]
        |> Enum.map(fn title ->
          case :binary.match(html, title) do
            {pos, _length} -> pos
            :nomatch -> flunk("Expected to find #{title} on author page")
          end
        end)

      assert indexes == Enum.sort(indexes)
    end

    test "like icon click changes from heart.svg to filled-heart.svg", %{conn: conn} do
      current_user = user_fixture()
      conn = log_in_user(conn, current_user)
      author = author_fixture(%{twitter_username: "asimov"})
      statement = statement_fixture()
      vote_fixture(%{statement_id: statement.id, author_id: author.id}, true)

      {:ok, view, _html} = live(conn, "/x/asimov")

      # We have a heart icon
      assert has_element?(view, "img[src='/images/heart.svg']")

      # We don't have a filled heart icon
      refute has_element?(view, "img[src='/images/filled-heart.svg']")

      # Like the author
      view
      |> element("img[src='/images/heart.svg']")
      |> render_click()

      # We have a filled heart icon
      assert has_element?(view, "img[src='/images/filled-heart.svg']")

      # We don't have a heart icon
      refute has_element?(view, "img[src='/images/heart.svg']")

      # Unlike the author
      view
      |> element("img[src='/images/filled-heart.svg']")
      |> render_click()

      # We have a heart icon
      assert has_element?(view, "img[src='/images/heart.svg']")

      # We don't have a filled heart icon
      refute has_element?(view, "img[src='/images/filled-heart.svg']")
    end

    test "casts a vote from voting buttons", %{conn: conn} do
      current_user = user_fixture()
      conn = log_in_user(conn, current_user)
      author = author_fixture(%{twitter_username: "asimov"})
      statement = statement_fixture()
      vote_fixture(%{statement_id: statement.id, author_id: author.id}, true)

      {:ok, show_live, _html} = live(conn, ~p"/x/asimov")

      # Vote For
      show_live
      |> element("button##{statement.id}-vote-for")
      |> render_click()

      assert show_live |> element("button##{statement.id}-vote-for") |> render() =~ "✓"
      assert show_live |> element("button##{statement.id}-vote-for") |> render() =~ "For"

      # Vote Against
      show_live
      |> element("button##{statement.id}-vote-against")
      |> render_click()

      assert show_live |> element("button##{statement.id}-vote-against") |> render() =~ "✓"
      assert show_live |> element("button##{statement.id}-vote-against") |> render() =~ "Against"

      # Vote Abstain
      show_live
      |> element("button##{statement.id}-vote-abstain")
      |> render_click()

      assert show_live |> element("button##{statement.id}-vote-abstain") |> render() =~ "✓"
      assert show_live |> element("button##{statement.id}-vote-abstain") |> render() =~ "Abstain"
    end

    test "loads country vote results on author page only after clicking by country", %{conn: conn} do
      unique = System.unique_integer([:positive])
      author_country = country_fixture(%{name: "Author Vote Country #{unique}"})
      voter_country = country_fixture(%{name: "Author Page Voter Country #{unique}"})

      current_user =
        user_fixture(%{}, %{
          name: "Author Page Voter #{unique}",
          twitter_username: "author_page_voter_#{unique}",
          bio: "Bio",
          wikipedia_url: "https://en.wikipedia.org/wiki/Author_Page_Voter_#{unique}",
          twin_origin: false,
          country_id: voter_country.id
        })

      conn = log_in_user(conn, current_user)
      author = author_fixture(%{twitter_username: "asimov", country_id: author_country.id})
      statement = statement_fixture()
      vote_fixture(%{statement_id: statement.id, author_id: author.id, answer: :against}, true)

      {:ok, show_live, html} = live(conn, ~p"/x/asimov")

      assert html =~ statement.title
      refute html =~ voter_country.name

      html =
        show_live
        |> element("button##{statement.id}-vote-for")
        |> render_click()

      assert html =~ "By country"
      refute html =~ voter_country.name

      html =
        show_live
        |> element("button##{statement.id}-results-by-country", "By country")
        |> render_click()

      assert html =~ voter_country.name
    end
  end

  # E-6 follow-up (2026-11-08): the profile's Renew control is rendered for
  # every expiry-bearing row, LAPSED ones included. Reviving a lapsed row while
  # another standing delegation is active is refused by the context; the page
  # must name the member's way back (a create-replace from the current
  # delegate's page) rather than the generic "Error renewing delegation."
  # R-3 (2026-11-15): a fresh create now supersedes the whole standing trail,
  # so the lapsed+active pair is seeded as LEGACY data — the active row via
  # the fixture, the lapsed row directly.
  describe "delegation renew refusal" do
    test "renewing a lapsed row while another delegate is active names the way out", %{
      conn: conn
    } do
      current_user = user_fixture()
      conn = log_in_user(conn, current_user)

      old_delegate = author_fixture(%{name: "Old Delegate"})
      new_delegate = author_fixture(%{name: "New Delegate"})

      delegation_fixture(%{
        deleguee_id: current_user.author_id,
        delegate_id: new_delegate.id
      })

      # A lapsed row to the older delegate — the pre-R-3 renewal-trail shape.
      Repo.insert!(
        Pnyx.Delegations.Delegation.changeset(
          %Pnyx.Delegations.Delegation{},
          %{
            deleguee_id: current_user.author_id,
            delegate_id: old_delegate.id,
            expires_at: DateTime.add(DateTime.utc_now(), -5, :day) |> DateTime.truncate(:second)
          }
        )
      )

      {:ok, view, _html} = live(conn, ~p"/a/#{current_user.author_id}")

      html =
        view
        |> element(
          "button[phx-click='renew-delegation'][phx-value-author_id='#{old_delegate.id}']"
        )
        |> render_click()

      assert html =~ "You already delegate to someone else"
      assert html =~ "re-delegate from their page"
      refute html =~ "Error renewing delegation."
      refute html =~ "Delegation renewed for another 4 months."
    end
  end

  describe "held questions" do
    setup do
      author =
        author_fixture(%{twitter_username: "held_#{System.unique_integer([:positive])}"})

      member = user_fixture_for_author(author)
      {:ok, member} = Accounts.confirm_user_email(member)
      %{author: author, member: member}
    end

    test "the author sees their own held question", %{
      conn: conn,
      author: author,
      member: member
    } do
      waiting = held_statement(member, "Should cities ban cars from the centre?", :waiting)
      declined = held_statement(member, "Should the city paint every bench green?", :declined)

      conn = log_in_user(conn, member)
      {:ok, _view, html} = live(conn, ~p"/x/#{author.twitter_username}")

      assert html =~ "Held questions"
      assert html =~ waiting.title
      assert html =~ ~s(href="/question/#{waiting.public_number}")
      assert html =~ "Waiting for approval"
      assert html =~ declined.title
      assert html =~ ~s(href="/question/#{declined.public_number}")
      assert html =~ "Declined"
    end

    test "another member viewing that author's page does not see the section", %{
      conn: conn,
      author: author,
      member: member
    } do
      held = held_statement(member, "Should cities ban cars from the centre?", :waiting)

      conn = log_in_user(conn, user_fixture())
      {:ok, _view, html} = live(conn, ~p"/x/#{author.twitter_username}")

      refute html =~ "Held questions"
      refute html =~ held.title
    end

    test "an empty list renders nothing", %{conn: conn, author: author, member: member} do
      conn = log_in_user(conn, member)
      {:ok, _view, html} = live(conn, ~p"/x/#{author.twitter_username}")

      refute html =~ "Held questions"
    end
  end

  defp held_statement(member, title, approval_state) do
    {:ok, statement} =
      Statements.create_statement(%{title: title, user_id: member.id}, member)

    statement
    |> Ecto.Changeset.change(approval_state: approval_state)
    |> Repo.update!()
  end

  defp add_sourced_opinion(author, statement, content) do
    opinion =
      opinion_fixture(%{
        author_id: author.id,
        content: content,
        source_url: "https://example.com/#{System.unique_integer([:positive])}"
      })

    {:ok, opinion} = Opinions.update_opinion(opinion, %{twin: false})
    {:ok, _opinion} = Opinions.add_opinion_to_statement(opinion, statement.id)
    opinion
  end
end
