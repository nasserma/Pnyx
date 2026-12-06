defmodule PnyxWeb.Layouts do
  @moduledoc """
  Define project layouts
  """
  use PnyxWeb, :html

  import PnyxWeb.TopHeaderComponent
  import PnyxWeb.Components.FooterComponent

  embed_templates "layouts/*"
end
