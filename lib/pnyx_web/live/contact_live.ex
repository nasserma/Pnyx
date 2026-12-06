defmodule PnyxWeb.ContactLive do
  use PnyxWeb, :live_view

  alias Pnyx.Contact
  alias Pnyx.RateLimiter
  alias Pnyx.RateLimiter.RateLimit
  alias Pnyx.Repo
  alias Pnyx.Turnstile
  alias PnyxWeb.Plugs.TrustedProxyRemoteIP

  # Lane A P1-1 (adversarial review 2026-11-15): /contact is an anonymous
  # door and its delivery path (Contact.deliver/1) had no rate limiter
  # anywhere; with Turnstile unconfigured (its no-op shape when no secret
  # key is set) a deployment with a contact inbox set was an open relay to
  # the operator inbox. The submission is now rate-limited with the same
  # consume-on-proceed shape as the login POST: a per-IP arm (5 per
  # 3600-second window) and a global arm (60 per 3600-second window — the
  # relay cap that holds regardless of source). Fixed windows: a burst
  # spanning a window boundary can reach up to 2x each cap (accepted
  # deviation E-2).
  @contact_window_seconds 3_600
  @contact_ip_limit 5
  @contact_global_limit 60

  @impl true
  def render(assigns) do
    ~H"""
    <div class="mx-auto max-w-xl px-4 py-8 sm:px-6">
      <.header class="text-center">
        Contact us
        <:subtitle>Send a message to the Pnyx team.</:subtitle>
      </.header>

      <div
        :if={!@contact_configured}
        id="contact-unconfigured"
        class="mt-6 rounded-lg border border-amber-300 bg-amber-50 p-4 text-sm text-amber-900"
      >
        <p class="font-semibold">The contact form is not connected on this instance.</p>
        <p class="mt-1">
          Messages submitted here cannot be delivered.
          <%= if @legal_contact do %>
            Write to
            <a href={"mailto:" <> @legal_contact} class="underline">{@legal_contact}</a>
            instead.
          <% else %>
            Ask an instance administrator for a direct contact address.
          <% end %>
        </p>
      </div>

      <.simple_form
        for={@form}
        id="contact-form"
        phx-change="validate"
        phx-submit="send"
        class="mt-6"
      >
        <.input field={@form[:name]} type="text" label="Name" autocomplete="name" required />
        <.input field={@form[:email]} type="email" label="Email" autocomplete="email" required />
        <.input
          field={@form[:website]}
          type="url"
          label="Your website or social media link (optional)"
          placeholder="https://"
        />
        <.input field={@form[:subject]} type="text" label="Subject (optional)" />
        <.input field={@form[:body]} type="textarea" label="Message" rows="8" required />

        <div
          :if={@turnstile_site_key}
          id="turnstile-widget"
          phx-hook="Turnstile"
          data-sitekey={@turnstile_site_key}
          phx-update="ignore"
          class="mt-4"
        >
        </div>

        <:actions>
          <.button phx-disable-with="Sending..." class="w-full">Send message</.button>
        </:actions>
      </.simple_form>
    </div>
    """
  end

  @impl true
  def mount(params, session, socket) do
    socket = assign_current_user(socket, session["user_token"])
    current_user = socket.assigns.current_user

    attrs = %{
      "name" => current_user && current_user.author && current_user.author.name,
      "email" => current_user && current_user.email,
      "subject" => params["subject"],
      "body" => params["body"]
    }

    {:ok,
     socket
     |> assign(:page_title, "Contact us")
     |> assign(:contact_ip_key, contact_ip_key(socket))
     |> assign(:turnstile_site_key, Application.get_env(:pnyx, :turnstile_site_key))
     |> assign(:contact_configured, Contact.configured?())
     |> assign(
       :legal_contact,
       if(Pnyx.Legal.contact_configured?(), do: Pnyx.Legal.contact())
     )
     |> assign_form(Contact.changeset(%Contact{}, attrs))}
  end

  @impl true
  def handle_event("validate", %{"contact" => params}, socket) do
    changeset =
      %Contact{}
      |> Contact.changeset(params)
      |> Map.put(:action, :validate)

    {:noreply, assign_form(socket, changeset)}
  end

  def handle_event("send", %{"contact" => params} = event_params, socket) do
    changeset = Contact.changeset(%Contact{}, params)

    with {:contact, {:ok, contact}} <- {:contact, Ecto.Changeset.apply_action(changeset, :insert)},
         {:configured, :ok} <- {:configured, configured_guard()},
         # Pre-flight read-only: a refused (invalid, unconfigured or
         # CAPTCHA-failed) submission burns neither bucket; both are
         # consumed only once the request actually proceeds to delivery.
         {:rate_limit, :ok} <- {:rate_limit, within_contact_limits?(socket)},
         {:turnstile, {:ok, _}} <-
           {:turnstile, Turnstile.verify(event_params["cf-turnstile-response"])},
         {:delivery, {:ok, _}} <- {:delivery, consume_and_deliver(socket, contact)} do
      {:noreply,
       socket
       |> put_flash(:info, "Your message has been sent.")
       |> push_event("reset_turnstile", %{})
       |> assign_form(Contact.changeset(%Contact{}))}
    else
      {:contact, {:error, changeset}} ->
        {:noreply, assign_form(socket, changeset)}

      {:configured, :unconfigured} ->
        {:noreply,
         socket
         |> put_flash(
           :error,
           "The contact form is not connected on this instance, so your message was not sent."
         )
         |> assign_form(Map.put(changeset, :action, :validate))}

      {:rate_limit, {:error, :rate_limited}} ->
        {:noreply,
         socket
         |> put_flash(:error, "Too many messages have been sent. Please try again later.")
         |> assign_form(Map.put(changeset, :action, :validate))}

      {:turnstile, {:error, _reason}} ->
        {:noreply,
         socket
         |> put_flash(:error, "CAPTCHA verification failed. Please try again.")
         |> push_event("reset_turnstile", %{})
         |> assign_form(Map.put(changeset, :action, :validate))}

      {:delivery, {:error, _reason}} ->
        {:noreply,
         socket
         |> put_flash(:error, "Your message could not be sent. Please try again.")
         |> push_event("reset_turnstile", %{})
         |> assign_form(Map.put(changeset, :action, :validate))}
    end
  end

  defp configured_guard do
    if Contact.configured?(), do: :ok, else: :unconfigured
  end

  # -- Rate limiting (lane A P1-1) -----------------------------------------

  defp within_contact_limits?(socket) do
    buckets = contact_buckets(socket)

    if Enum.all?(buckets, &bucket_has_room?/1) do
      :ok
    else
      {:error, :rate_limited}
    end
  end

  # Both buckets are consumed only when the request is actually
  # proceeding to delivery (the changeset, configuration and CAPTCHA
  # checks all passed) — the same consume-on-proceed shape as the login
  # POST's buckets. A race between the pre-flight read and the consume
  # can admit one extra submission per window; the consume still enforces
  # the caps for every subsequent request, so the degradation is bounded
  # overshoot, never an unthrottled relay.
  defp consume_and_deliver(socket, contact) do
    Enum.each(contact_buckets(socket), fn {scope, key, limit, window} ->
      RateLimiter.check(scope, key, limit, window)
    end)

    Contact.deliver(contact)
  end

  # The global bucket is listed first, mirroring the login POST: a
  # concurrent race loses a shared slot rather than an address's own
  # quota.
  defp contact_buckets(socket) do
    [
      {:contact_global, :global, @contact_global_limit, @contact_window_seconds},
      {:contact_ip, socket.assigns.contact_ip_key, @contact_ip_limit, @contact_window_seconds}
    ]
  end

  # Per-IP key, resolved ONCE at connected mount (connect_info is
  # mount-only) and stored in the :contact_ip_key assign. A LiveView
  # socket's peer data bypasses the endpoint plug pipeline (sockets
  # connect via `socket "/live"`, not the router), so nothing ever
  # rewrote remote_ip for it: the trusted-proxy XFF resolution is re-run
  # here against the socket's connect info (endpoint `connect_info:
  # [:peer_data, :x_headers]`). Unconfigured proxies and unvalidatable
  # chains keep the peer address itself — behind a proxy without
  # TRUSTED_PROXIES the per-IP arm therefore keys on the proxy's
  # address, and the global arm carries the relay cap. The disconnected
  # render stores a placeholder: events only fire on connected sockets.
  defp contact_ip_key(socket) do
    if connected?(socket) do
      case Phoenix.LiveView.get_connect_info(socket, :peer_data) do
        %{address: address} when is_tuple(address) ->
          ip = TrustedProxyRemoteIP.rewritten_remote_ip(address, xff_lines(socket)) || address
          ip |> :inet.ntoa() |> to_string()

        _ ->
          "unknown"
      end
    else
      "unknown"
    end
  end

  defp xff_lines(socket) do
    case Phoenix.LiveView.get_connect_info(socket, :x_headers) do
      nil -> []
      headers -> for({"x-forwarded-for", value} <- headers, do: value)
    end
  end

  # The read-only half of the limiter's fixed window, mirroring
  # `RateLimiter.check/4`'s bucket arithmetic (same helper shape as the
  # login POST's): one row per (scope, hashed key, window bucket), and a
  # submission may proceed while the stored count is below the limit. If
  # this drifts from `check/4`, the pre-flight reads an empty bucket and
  # the consume in `consume_and_deliver/2` still enforces the cap, so the
  # degradation is a refused submission that burned nothing, never an
  # admitted over-limit one.
  defp bucket_has_room?({scope, key, limit, window_seconds}) do
    bucket_start =
      DateTime.utc_now()
      |> DateTime.truncate(:second)
      |> DateTime.to_unix()
      |> div(window_seconds)
      |> Kernel.*(window_seconds)
      |> DateTime.from_unix!()
      |> DateTime.to_naive()

    RateLimit
    |> Repo.get_by(
      scope: to_string(scope),
      key_hash: :crypto.hash(:sha256, RateLimiter.normalize_identity(key)),
      bucket_start: bucket_start
    )
    |> case do
      nil -> true
      %RateLimit{count: count} -> count < limit
    end
  end

  defp assign_form(socket, changeset) do
    assign(socket, :form, to_form(changeset, as: "contact"))
  end
end
