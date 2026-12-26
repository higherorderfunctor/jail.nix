{
  combinators,
  lib,
  pkgs,
  ...
}:
let
  inherit (combinators)
    compose
    fwd-env
    ;
in
{
  sig = "(String -> String) -> Permission";
  doc = ''
    Wraps the binary to be jailed in a bash script that will be the new
    entrypoint to the jail.

    This similar in spirit to the [add-runtime combinator](#add-runtime),
    except that this runs *inside* the jail, while `add-runtime` runs before
    the jail starts.

    Example:
    ```nix
    wrap-entry (entry: ${"''"}
      echo 'Inside the jail!'
      ''${entry}
      echo 'Cleaning up...'
    ${"''"})
    ```
  '';
  impl =
    getWrapper:
    compose [
      (
        # `jail.package` only knows the bin name at runtime provided by the
        # `JAIL_NIX_ENTRY_NAME` env var
        #
        # If the current entry includes it, then this is a jailed package, and
        # we need to expose the env var to the jail so that the original entry
        # (which is now embedded in the wrapper script) has access to the name
        #
        # Using `hasSuffix` is a brittle way of detecting this, but there are
        # tests covering this
        state:
        if lib.strings.hasSuffix ''"$JAIL_NIX_ENTRY_NAME"'' state.entry then
          fwd-env "JAIL_NIX_ENTRY_NAME" state
        else
          state
      )
      (
        state:
        state
        // {
          entry = lib.getExe (
            pkgs.writeShellApplication {
              name = "${state.name}-jail-wrapper";
              text = getWrapper "${state.entry} \"$@\"";
            }
          );
        }
      )
    ];
}
