jailNixCfg@{
  pkgs,
  additionalCombinators ? _: { },
  basePermissions ? import ./base-permissions.nix pkgs,
  bubblewrapPackage ? pkgs.bubblewrap,
  ...
}:
let
  inherit (pkgs) lib;

  builtinCombinators = (import ./combinators.nix jailNixCfg jailExecutable).combinators;

  allCombinators = builtinCombinators // additionalCombinators builtinCombinators;

  normalizePermissionsToList =
    combinators:
    let
      t = builtins.typeOf combinators;
    in
    if t == "lambda" then
      combinators allCombinators
    else if t == "list" then
      combinators
    else if t == "null" then
      [ ]
    else
      throw "Unknown combinator type ${t}. Must be a function, list, or null";

  buildJail =
    {
      name,
      entry,
      permissions,
    }:
    let
      initialState = {
        name = name;
        cmd = lib.getExe bubblewrapPackage;
        entry = entry;
        argv = "\"$@\"";
        runtime = "";
        newSession = true;
        dieWithParent = true;
        hostname = "jail";
        env = { };
        namespaces = { };
        includedOnce = [ ]; # See include-once combinator
        cleanup = [ ]; # See cleanup combinator
        deferredPermissions = [ ]; # See defer combinator
        additionalRuntimeClosures = [ ]; # See bind-nix-store-runtime-closure
        dbusPermissions = [ ]; # See dbus combinator
        seccompPermissions = [ ]; # See add-seccomp combinator
        inherit initialState; # See reset combinator
      };
    in
    lib.pipe initialState (
      # Permissions shared by all invocations of jail
      (normalizePermissionsToList basePermissions)

      # Permissions for this specific jail
      ++ (normalizePermissionsToList permissions)

      # Permissions wrapped in `defer` combinator
      ++ [ (s: builtinCombinators.compose s.deferredPermissions s) ]

      # Finalize everything remaining in state into bwrap args
      ++ (with builtinCombinators; [
        (
          s:
          # See `--unshare-*` in BWRAP(1)
          lib.pipe
            [ "user" "ipc" "pid" "net" "uts" "cgroup" ]
            [
              (lib.filter (ns: !(s.namespaces.${ns} or false)))
              (map (ns: "--unshare-${ns}"))
              (builtins.concatStringsSep " ")
              unsafe-add-raw-args
            ]
            s
        )
        (s: if s.newSession then unsafe-add-raw-args "--new-session" s else s)
        (s: if s.dieWithParent then unsafe-add-raw-args "--die-with-parent" s else s)
        (
          s:
          lib.foldr (
            envVar:
            assert pkgs.lib.isValidPosixName envVar;
            unsafe-add-raw-args "--setenv ${envVar} ${s.env.${envVar}}"
          ) s (builtins.attrNames s.env)
        )
      ])

      # Build jailed app from state
      ++ [
        (state: ''
          RUNTIME_ARGS=()
          ${
            if builtins.length state.cleanup > 0 then
              ''
                function cleanup {
                  ${lib.concatStringsSep "\n" state.cleanup}
                }
                trap cleanup EXIT
              ''
            else
              ""
          }
          ${state.runtime}
          ${
            if builtins.length state.cleanup > 0 then "" else "exec "
          }${state.cmd} "''${RUNTIME_ARGS[@]}" -- ${state.entry} ${state.argv}
        '')
        (
          text:
          pkgs.writeShellApplication {
            inherit name text;
            runtimeInputs = [ pkgs.coreutils ];
          }
        )
      ]
    );

  forwardPropsToJailedDrv =
    {
      originalPkg,
      jailedPkg,
      override,
      forwardMainProgram ? false,
    }:
    jailedPkg
    # forward man pages
    // lib.optionalAttrs (originalPkg ? man) { inherit (originalPkg) man; }

    # forward `shellPath`
    // lib.optionalAttrs (originalPkg ? shellPath) { inherit (originalPkg) shellPath; }

    # forward `override`
    // lib.optionalAttrs (originalPkg ? override) { inherit override; }

    # forward `meta.mainProgram`
    // lib.optionalAttrs (forwardMainProgram && originalPkg ? meta.mainProgram) {
      meta = jailedPkg.meta // {
        mainProgram = originalPkg.meta.mainProgram;
      };
    };

  jailExecutable =
    name: strOrPkg: permissions:
    if builtins.typeOf strOrPkg == "string" then
      buildJail {
        inherit name permissions;
        entry = lib.escapeShellArg strOrPkg;
      }
    else
      forwardPropsToJailedDrv {
        originalPkg = strOrPkg;
        jailedPkg = buildJail {
          inherit name permissions;
          entry = lib.getExe strOrPkg;
        };
        override = overrideArg: jailExecutable name (strOrPkg.override overrideArg) permissions;
      };

  jailPackage =
    pkg: permissions:
    let
      pkgName = lib.getName pkg;
      pkgBinOutput = lib.getBin pkg;
      jailed = buildJail {
        name = "${pkgName}-jailed";
        entry = ''${pkgBinOutput}/bin/"$JAIL_NIX_ENTRY_NAME"'';
        inherit permissions;
      };
    in
    forwardPropsToJailedDrv {
      originalPkg = pkg;
      jailedPkg = pkgs.runCommand pkg.name { nativeBuildInputs = [ pkgs.makeShellWrapper ]; } ''
        shopt -s nullglob

        # generate wrappers for each bin
        bins=(${pkgBinOutput}/bin/*)
        if ! (( ''${#bins[@]} )); then
          echo "jail.package: ${pkgName} has no binaries in ${pkgBinOutput}" >&2
          exit 1
        fi
        for bin in "''${bins[@]}"; do
          name=$(basename "$bin")
          makeWrapper ${lib.getExe jailed} "$out/bin/$name" --set JAIL_NIX_ENTRY_NAME "$name"
        done

        # link man pages
        if [ -d ${pkgBinOutput}/share/man ]; then
          mkdir -p "$out/share"
          ln -s ${pkgBinOutput}/share/man "$out/share/man"
        fi
      '';
      override = overrideArg: jailPackage (pkg.override overrideArg) permissions;
      forwardMainProgram = true;
    };

in
{
  combinators = allCombinators;
  exe = jailExecutable;
  package = jailPackage;
  __functor = _: jailExecutable;
}
