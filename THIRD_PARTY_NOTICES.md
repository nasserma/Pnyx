# Third-party notices

Pnyx itself is distributed under the MIT licence; see `LICENSE` at the
repository root and in the installed image at `/app/LICENSE`.

This file records the third-party component whose licence is weaker than
MIT (it imposes obligations the MIT licence does not), its exact
provenance, and where the licence text travels with the software. The
licence texts themselves are in the `licences/` directory and in the
installed image at `/app/licences/`.

## anubis_mcp — GNU LGPL v3.0

- **Component:** `anubis_mcp` (Erlang/Elixir application `:anubis_mcp`;
  package version `1.0.0`, as declared in its `mix.exs`).
- **Pinned revision:** commit `da3fb5e665f0677a5a5376bd84466117b88c5dc2`,
  as recorded in this repository's `mix.lock`.
- **Licence:** GNU Lesser General Public License, version 3.0
  (`LGPL-3.0`; declared as `licenses: ["LGPL-3.0"]` in its `mix.exs`).
- **Copyright holder / author:** as stated in the component's own
  `LICENSE`: `Copyright (C) 2025 <zoey.spessanha@zeetech.io> aka
  zoedsoupe`.
- **Source:** https://github.com/hectorperez/anubis-mcp.git — the address
  recorded in `mix.lock` for this dependency. The upstream project of the
  same code declares its own source as
  https://github.com/zoedsoupe/anubis-mcp.
- **Use:** unmodified. The pinned checkout carries no local patches, the
  dependency is declared without a fork or `patch:` override, and the
  library is compiled into the same BEAM release as the application and
  runs in the same VM. It is not a separate program and is not
  dynamically linked, so it cannot be swapped for a modified build inside
  a running image; recipients can rebuild it by checking out the commit
  above and building this repository.
- **Licence text:** `licences/LGPL-3.0.txt`, copied verbatim from the
  component's own `LICENSE` file.

### The GPL v3.0 text that LGPL-3.0 refers to

LGPL-3.0 is written as additional permissions on top of the GNU GPL
version 3, and requires the GPL-3.0 text to be passed on together with
it. That text is included at `licences/GPL-3.0.txt`, copied verbatim
from the Free Software Foundation's canonical copy at
https://www.gnu.org/licenses/gpl-3.0.txt.

## Phoenix UI — MIT (one component)

`lib/pnyx_web/live/tools/tooltip.ex` is adapted from the Phoenix UI
project (https://github.com/keatz55/phoenix_ui, MIT licence). The
copyright notice and licence reference for that borrow are in that
file's module documentation; the project's MIT licence text is not
vendored in this repository.
