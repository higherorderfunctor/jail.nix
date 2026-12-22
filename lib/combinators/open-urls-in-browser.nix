{ combinators, ... }:
let
  inherit (combinators)
    compose
    run-on-host
    set-env
    ;
in
{
  sig = "Permission";
  doc = ''
    Allows access to open URLs in `$BROWSER`.

    This works by creating a pipe that is mounted into the jail that forwards
    all URLs to the `$BROWSER` outside of the jail. This way the jailed
    program can launch your browser, even if it has a subset of the
    permissions your browser has.

    Only URLs beginning with `http(s)://` will be forwarded.
  '';
  impl = compose [
    (set-env "BROWSER" "browser-on-host")
    (run-on-host "browser-on-host" ''
      if [[ "$1" =~ ^https://|^http:// ]]; then
        "$BROWSER" "$1" </dev/null >/dev/null 2>&1
      fi
    '')
  ];
}
