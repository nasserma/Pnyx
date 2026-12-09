defmodule PnyxWeb.StatementLive.HallsInputComponentTest do
  use PnyxWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias PnyxWeb.StatementLive.HallsInputComponent

  # HallsInputComponent is a live_component rendered inside the statement
  # form. `render_component/2` mounts and renders it without a parent view,
  # so its events (pick_uncategorized, add_typed_hall) cannot be driven
  # here; those flows run through the statement-form LiveView tests. This
  # file pins the render: the uncategorized chip is always offered and the
  # search input is present for members and admins alike.

  defp render_input(extra \\ []) do
    statement = %Pnyx.Statements.Statement{title: "", halls: [], halls_statements: []}
    changeset = Pnyx.Statements.change_statement(statement)
    form = Phoenix.HTML.FormData.to_form(changeset, as: :statement)

    assigns = Keyword.merge([id: "halls-input", form: form, statement: statement], extra)

    render_component(HallsInputComponent, assigns)
  end

  test "always renders the uncategorized chip" do
    html = render_input()

    assert html =~ "Uncategorized"
    assert html =~ ~s(id="uncategorized-chip")
    assert html =~ ~s(phx-click="pick_uncategorized")
  end

  # A member is never offered a control that creates a category: the search
  # input and the add button exist only for an account allowed to create one.
  test "renders no search input and no add button" do
    html = render_input()

    refute html =~ ~s(id="hall-search-input")
    refute html =~ ~s(id="add-hall-button")
  end

  # Shown only where the parent asks for it: the new-question form.
  test "renders the requested category field and its button when asked" do
    html = render_input(category_request?: true)

    assert html =~ ~s(id="requested-category-input")
    assert html =~ ~s(id="request-category-button")
  end

  test "member copy explains the uncategorized escape hatch" do
    html = render_input()

    assert html =~ "or use Uncategorized if nothing fits"
  end
end